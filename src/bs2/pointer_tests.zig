const std = @import("std");
const assert = std.debug.assert;
const Io = std.Io;
const testing = std.testing;

const elf_relocatable = @import("elf_relocatable");
const ir = @import("ir");
const memory = @import("memory");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "a local record stores a returned pointer to an optional slice pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var saved: usize = 0;
        \\fn get(T: type) error{Missing}!T {
        \\    var result: T = undefined;
        \\    fill(T, &result);
        \\    return result;
        \\}
        \\fn fill(T: type, out: *T) void { out.* = @ptrFromInt(@intFromPtr(&saved)); }
        \\export fn start() u8 {
        \\    const p = get(
    ;
    const middle =
        \\) catch return 1;
        \\    const Box = struct { a:
    ;
    const tail =
        \\ };
        \\    var box: Box = undefined;
        \\    box.a = p;
        \\    if (@intFromPtr(box.a) != @intFromPtr(&saved)) return 2;
        \\    if (box.a.* != null) return 3;
        \\    return 42;
        \\}
    ;
    const ty = "*const ?*const []const u8";
    try tests.checkSource(&s, head ++ ty ++ middle ++ ty ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*const ?*const []const u16" ++ middle ++ ty ++ tail, "start"));
    inline for (.{ "*?*const []const u8", "*const ?*[]const u8", "*const ?*const []u8" }) |dest| {
        try testing.expectError(error.UnsupportedSignature, s.begin(head ++ ty ++ middle ++ dest ++ tail, "start"));
    }
}

test "generic array pointer output slots retain the destination sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn fill(T: type, out: *T) void { out.* = "A*"; }
        \\fn get(T: type) u8 {
        \\    var result: T = undefined;
        \\    fill(T, &result);
        \\    const p = result;
        \\    return p[1] + p[2];
        \\}
        \\export fn start() u8 { return get(
    ;
    try tests.checkSource(&s, head ++ "*const [2:0]u8); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*const [2:1]u8); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*[2:0]u8); }", "start"));
}

test "optional row pointer copies preserve null and both const qualifiers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var a: usize = 0;
        \\var b: usize = 0;
        \\fn slot(T: type, comptime first: bool) error{Missing}!T {
        \\    var result: T = undefined;
        \\    fill(T, &result, first);
        \\    return result;
        \\}
        \\fn fill(T: type, out: *T, comptime first: bool) void {
        \\    if (first) out.* = @ptrFromInt(@intFromPtr(&a)) else out.* = @ptrFromInt(@intFromPtr(&b));
        \\}
        \\export fn start() u8 {
        \\    const p = slot(
    ;
    const middle =
        \\, true) catch return 1;
        \\    const q = slot(
    ;
    const tail =
        \\, false) catch return 2;
        \\    p.* = "A*";
        \\    q.* = p.*;
        \\    p.* = null;
        \\    if (q.* == null) return 3;
        \\    q.* = p.*;
        \\    if (q.* != null) return 4;
        \\    return 42;
        \\}
    ;
    const plain = head ++ "*?*const [2]u8" ++ middle;
    const terminated = head ++ "*?*const [2:0]u8" ++ middle;
    try tests.checkSource(&s, terminated ++ "*?*const [2:0]u8" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(terminated ++ "*?*const [2:1]u8" ++ tail, "start"));
    try tests.checkSource(&s, plain ++ "*?*const [2]u8" ++ tail, "start", 42);
    inline for (.{ "*?*const [3]u8", "*?*[2]u8", "*const ?*const [2]u8" }) |dest| {
        try testing.expectError(error.TypeMismatch, s.begin(plain ++ dest ++ tail, "start"));
    }
}

test "fallible vector pointers check byte alignment and const before writing" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn create(T: type, bytes: [*]";
    const tail =
        \\) error{Full}!*T {
        \\    const p: *align(@alignOf(T)) T = @ptrCast(bytes);
        \\    return p;
        \\}
        \\export fn start() u8 {
        \\    var bytes: [16]u8 align(16) = @splat(0);
        \\    const p = create(@Vector(4, u8), &bytes) catch return 1;
        \\    p.* = @as(@Vector(4, u8), .{ 9, 36, 7, 6 });
        \\    const v = p.*;
        \\    return v[1] + bytes[3];
        \\}
    ;
    try tests.checkSource(&s, head ++ "align(16) u8" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "align(4) u8" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "align(16) const u8" ++ tail, "start"));
}

test "a record initializer stores a writable record pointer bound by try" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const Box = struct { ptr: *Item, m: u8 };
        \\var item: Item = .{ .n = 3 };
        \\fn create(comptime T: type) error{Failed}!*T { return &item; }
        \\fn make() !Box {
        \\    const ptr = try create(Item);
        \\    ptr.* = .{ .n = 41 };
        \\    var box = Box{ .ptr = ptr, .m = 0 };
        \\    box.m += 1;
        \\    return box;
        \\}
        \\export fn start() u8 {
        \\    const box = make() catch return 0;
        \\    return box.ptr.n + box.m;
        \\}
    , "start", 42);
}

test "a nested record slice assignment recovers the defaulted field type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { x: u8 };
        \\const Box = struct { state: struct { current: []Item = &.{}, prev: []const Item = &.{} } = .{} };
        \\fn save(ptr: *Box) u8 {
        \\    ptr.state.prev = ptr.state.current;
        \\    return ptr.state.prev[0].x;
        \\}
        \\export fn start() u8 {
        \\    var data = [_]Item{.{ .x = 42 }};
        \\    var box: Box = .{ .state = .{ .current = &data } };
        \\    return save(&box);
        \\}
    , "start", 42);
}

test "a returned factory view points to a sibling record with methods" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        pub const View = struct { item: *const Item };
        \\        pub const Item = struct {
        \\            value: T,
        \\            pub fn init(value: T) Item { return .{ .value = value }; }
        \\            pub fn view(self: *const Item) !View { return .{ .item = self }; }
        \\        };
        \\    };
        \\}
        \\const Rows = Table(u16);
        \\export fn start() u16 {
        \\    var row = Rows.Item.init(17);
        \\    const view = row.view() catch return 1;
        \\    row.value = 513;
        \\    return view.item.value;
        \\}
    , "start", 513);
}

test "factory methods take mutable and const pointers to a sibling record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        pub const Item = struct {
        \\            value: T,
        \\            pub fn init(value: T) Item { return .{ .value = value }; }
        \\        };
        \\        pub const Copy = struct {
        \\            pub fn apply(dst: *Item, src: *const Item) void { dst.value = src.value; }
        \\        };
        \\    };
        \\}
        \\const Rows = Table(u16);
        \\export fn start() u16 {
        \\    var dst = Rows.Item.init(9);
        \\    const src = Rows.Item.init(514);
        \\    Rows.Copy.apply(&dst, &src);
        \\    return dst.value;
        \\}
    , "start", 514);
}

test "byte pointer cast follows an enclosing record alias across layout edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Outer = struct {
        \\    const Header = @import("data.zig").Header;
        \\    const Reader = struct {
        \\        fn read(bytes: []align(4) u8) u32 {
        \\            const h: *align(4) Header = @ptrCast(bytes.ptr);
        \\            return h.n;
        \\        }
        \\    };
        \\};
        \\export fn start() u32 {
        \\    var bytes: [8]u8 align(4) = .{ 13, 0, 0, 0, 29, 0, 0, 0 };
        \\    return Outer.Reader.read(&bytes);
        \\}
    };
    var data: Session.Source = .{ .path = "data.zig", .bytes = "pub const Header = extern struct { n: u32, x: u8 };" };
    try tests.checkFiles(&s, &.{ root, data }, "start", 13);
    data.bytes = "pub const Header = extern struct { x: u32, n: u32 };";
    try tests.checkFiles(&s, &.{ root, data }, "start", 29);
}

test "cast record arguments preserve identity, alignment and write access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Header = extern struct { n: u32 };
        \\const Other = extern struct { n: u32 };
        \\fn bump(h: *align(8) Header) void { h.n += 2; }
        \\fn read(h: *const Header) u32 { return h.n; }
        \\export fn start() u32 {
        \\    var bytes: [8]u8 align(8) = @splat(0);
        \\    bytes[0] = 23;
        \\    const h: *
    ;
    const tail =
        \\ = @ptrCast(&bytes);
        \\    bump(h);
        \\    return read(h) + bytes[0];
        \\}
    ;
    try tests.checkSource(&s, head ++ "align(8) Header" ++ tail, "start", 50);
    inline for (.{ "align(8) Other", "align(4) Header", "align(8) const Header", "align(8) allowzero Header" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ ty ++ tail, "start"));
    }
}

test "aligned pointer parameter follows a sibling import across declaring file edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Wire = struct {
        \\    const Header = @import("data.zig").Header;
        \\    fn read(h: *align(4) Header) u32 { return h.n; }
        \\};
        \\export fn start() u32 {
        \\    var h = @import("data.zig").Header{ .n = 23, .x = 5 };
        \\    return Wire.read(&h);
        \\}
    };
    var data: Session.Source = .{ .path = "data.zig", .bytes = "pub const Header = extern struct { n: u32, x: u8 };" };
    try tests.checkFiles(&s, &.{ root, data }, "start", 23);
    data.bytes = "pub const Header = extern struct { x: u32, n: u32 };";
    try tests.checkFiles(&s, &.{ root, data }, "start", 23);
}

test "specialized function takes a pointer to a fixed array of records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct {
        \\    id: u32,
        \\    code: u8,
        \\    fn read(items: *const [16]Entry, index: usize, comptime last: bool) u32 {
        \\        if (last) return items[items.len - 1].id;
        \\        return items[index].code;
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var items: [16]Entry = undefined;
        \\    items[3] = .{ .id = 9, .code = 5 };
        \\    items[15] = .{ .id = 37, .code = 1 };
        \\    return Entry.read(&items, 3, false) + Entry.read(&items, 3, true);
        \\}
    , "start", 42);
}

test "direct and reflected aligned pointer fields are writable even when the pointee is const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { v: *align(8) const u8 };
        \\fn replace(out: anytype, fresh: *align(8) u8) void {
        \\    if (@TypeOf(out.*) != *align(8) const u8) @compileError("wrong child");
        \\    fresh.* += out.*.*;
        \\    out.* = fresh;
        \\}
        \\fn update(s: *S, fresh: *align(8) u8, next: *align(8) u8) void {
        \\    inline for (@typeInfo(S).@"struct".field_names) |name| replace(&@field(s, name), fresh);
        \\    replace(&s.v, next);
        \\}
        \\export fn start() u32 {
        \\    const n: u8 align(8) = 34;
        \\    var x: u8 align(8) = 3;
        \\    var y: u8 align(8) = 5;
        \\    var s: S = .{ .v = &n };
        \\    update(&s, &x, &y);
        \\    return s.v.*;
        \\}
    , "start", 42);
}

test "a fallible record result preserves an aligned pointer to a qualified record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const boundary = 64;
        \\const Types = struct { const Item = extern struct { n: u32 }; };
        \\const View = struct { tag: u8, item: *align(boundary) Types.Item };
        \\fn pass(p: *align(boundary) Types.Item) !*align(boundary) Types.Item { return p; }
        \\fn make(p: *align(boundary) Types.Item) !View { return .{ .tag = 2, .item = p }; }
        \\export fn start() u32 {
        \\    var item: Types.Item align(boundary) = .{ .n = 40 };
        \\    const p = pass(&item) catch return 3;
        \\    const v = make(p) catch return 1;
        \\    return v.item.n + v.tag;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(
        \\const Types = struct { const Item = extern struct { n: u32 }; };
        \\const View = struct { item: *align(64) Types.Item };
        \\fn make(p: *align(8) Types.Item) !View { return .{ .item = p }; }
        \\export fn start() u32 {
        \\    var item: Types.Item align(8) = .{ .n = 40 };
        \\    const v = make(&item) catch return 1;
        \\    return v.item.n;
        \\}
    , "start"));
}

test "generic byte view borrows a slice parameter length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn view(p: anytype) *const [@sizeOf(usize)]u8 { return @ptrCast(@alignCast(p)); }
        \\fn read(bytes: []const u8) u8 { return bytes[0] + bytes[1]; }
        \\fn size(bytes: []const u8) u8 { return read(view(&bytes.len)); }
        \\export fn start() u8 { return size("hello") + size("ab"); }
    , "start", 7);
    try tests.checkSource(&s,
        \\fn shrink(p: anytype) void { p.* -= 1; }
        \\export fn start() usize { var x: []const u8 = "abc"; shrink(&x.len); return x.len; }
    , "start", 2);
    inline for (.{ "*usize", "*const u8" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin("fn take(p: " ++ ty ++ ") usize { return p.*; }\n" ++
            \\fn size(bytes: []const u8) usize { return take(&bytes.len); }
            \\export fn start() usize { return size("hello"); }
        , "start"));
    }
}

test "assign a declaration literal through a field pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Outer = struct {
        \\    buf: struct {
        \\        n: u16, counts: [30]u16,
        \\        pub const reset: @This() = .{ .n = 7, .counts = @splat(3) };
        \\    },
        \\    fn run(o: *Outer) void {
        \\        const p = &o.buf;
        \\        p.* =
    ;
    const tail =
        \\;
        \\    }
        \\};
        \\export fn start() u16 {
        \\    var o: Outer = .{ .buf = .{ .n = 1, .counts = @splat(2) } };
        \\    o.run();
        \\    return o.buf.n + o.buf.counts[29];
        \\}
    ;
    try tests.checkSource(&s, head ++ ".{ .n = 4, .counts = @splat(5) }" ++ tail, "start", 9);
    try tests.checkSource(&s, head ++ ".reset" ++ tail, "start", 10);
    const edited = try std.mem.replaceOwned(u8, testing.allocator, head ++ ".reset" ++ tail ++ "\x00", "@splat(3)", "@splat(8)");
    defer testing.allocator.free(edited);
    try tests.checkSource(&s, edited[0 .. edited.len - 1 :0], "start", 15);
    try testing.expectError(error.MissingMember, s.begin(head ++ ".missing" ++ tail, "start"));
}

test "assign a declaration literal through an incomplete field pointer" {
    const head =
        \\const size: u16 = 4;
        \\const Outer = struct {
        \\    stamp: i96,
        \\    buf: struct {
        \\        bytes: [@as(usize, size) * 3]u8,
        \\        n: u32,
        \\        counts: [3]u16,
        \\        pub const reset: @This() = .{ .bytes = undefined, .n = 17, .counts = @splat(6) };
        \\    },
        \\};
        \\fn edit(o: *
    ;
    const middle = "Outer) void { const p = &o.buf; p.* = .reset; } const Ops = struct { f: *const fn (*";
    const tail =
        \\Outer) void };
        \\export fn start() u8 { const ops = Ops{ .f = edit }; _ = ops; return 0; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(head ++ middle ++ tail, "start");
    const Buf = struct { bytes: [12]u8, n: u32, counts: [3]u16 };
    const Outer = struct { stamp: i96, buf: Buf };
    var cells: [512]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:edit", &mem);
    const ptr = try mem.alloc(@sizeOf(Outer), @alignOf(Outer));
    const buf = ptr + @offsetOf(Outer, "buf");
    try mem.store(buf + @offsetOf(Buf, "bytes"), 1, 99);
    var frames: [4]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    _ = try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 32 }, &mem);
    try testing.expectEqual(17, try mem.load(buf + @offsetOf(Buf, "n"), 4));
    try testing.expectEqual(6, try mem.load(buf + @offsetOf(Buf, "counts") + 4, 2));
    try testing.expectError(error.Uninitialized, mem.load(buf + @offsetOf(Buf, "bytes"), 1));
    try s.generate();
    testing.allocator.free(try s.finish());
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ middle ++ "const " ++ tail, "start"));
}

test "iterate an unaligned array pointer cast from const bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn read(bytes: *const [8]u8) u32 {
        \\    var total: u32 = 0;
        \\    for (@as(
    ;
    const tail =
        \\u32, @ptrCast(bytes)), 0..) |*word, i| {
        \\        total += word.* * @as(u32, @intCast(i + 1));
        \\    }
        \\    return total;
        \\}
        \\export fn start() u32 { return read(&.{ 2, 0, 0, 0, 20, 0, 0, 0 }); }
    ;
    try tests.checkSource(&s, head ++ "*align(1) const [2]" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*const [2]" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*align(1) [2]" ++ tail, "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ "*align(1) const [3]" ++ tail, "start"));
}

test "copy an extern header from a local byte view" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Header = extern struct { signature: [2]u8 align(1), count: u16 align(1) };
        \\fn read(n: u8) !Header {
        \\    var buf = [4]u8{ 1, 2, n, 0 };
        \\    const bytes = buf[0..];
        \\    const header: *align(1) Header = @ptrCast(bytes.ptr);
        \\    return header.*;
        \\}
        \\export fn start() u8 {
        \\    const h = read(40) catch return 0;
        \\    return @intCast(h.count + h.signature[1]);
        \\}
    , "start", 42);
}

test "ordinary optional addresses keep the optional at its declared depth" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn scalar(p: anytype) u8 {
        \\    if (@TypeOf(p) == *?u32 or @TypeOf(p) == *const ?u16) unreachable;
        \\    return @intCast(p.* orelse 7);
        \\}
        \\export fn start() u8 { return scalar(@as(*const ?u32, &null)) + scalar(@as(*const ?u32, &23)); }
    , "start", 30);
    try tests.checkSource(&s,
        \\fn outer(p: anytype) u8 { return if (p) |q| q.*.* else 1; }
        \\export fn start() u8 { return outer(@as(?*const *const u8, &&17)) + outer(@as(?*const *const u8, null)); }
    , "start", 18);
    try tests.checkSource(&s,
        \\fn middle(p: anytype) u8 { return if (p.*) |q| q.* else 2; }
        \\export fn start() u8 { return middle(@as(*const ?*const u8, &&31)) + middle(@as(*const ?*const u8, &null)); }
    , "start", 33);
    try tests.checkSource(&s,
        \\fn inner(p: anytype) u8 { return p.*.* orelse 3; }
        \\export fn start() u8 { return inner(@as(*const *const ?u8, &&43)) + inner(@as(*const *const ?u8, &&null)); }
    , "start", 46);
}

test "generic pointer results preserve float and boolean leaves across optional slots" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn view(comptime T: type, bytes: [*]align(4) u8) error{Bad}!*T {
        \\    const ptr: *T = @ptrCast(bytes);
        \\    return ptr;
        \\}
        \\fn check(comptime T: type) error{Bad}!T { return error.Bad; }
        \\export fn start() u32 {
        \\    var buf: [4]u8 align(4) = .{ 0, 0, 0, 0 };
        \\    const ptr = view(f32, &buf) catch return 1;
        \\    ptr.* = 1.5;
        \\    if (buf[2] != 192 or buf[3] != 63) return 2;
        \\    if (check(*const ?*const bool)) |_| return 3 else |_| {}
        \\    if (check(*const ?*const f32)) |_| return 4 else |_| {}
        \\    return 42;
        \\}
    , "start", 42);
}

test "ordinary optional addresses retain local record identity and nested borrows" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: anytype) u8 {
        \\    const P = @TypeOf(p);
        \\    const Ptr = @typeInfo(P).optional.child;
        \\    return visit(P, Ptr, p.?);
        \\}
        \\fn visit(comptime P: type, comptime Ptr: type, ptr: anytype) u8 {
        \\    const r = ptr.*;
        \\    if (P == Ptr or Ptr == @TypeOf(r)) unreachable;
        \\    const Fields = @typeInfo(@TypeOf(r)).@"struct".field_types;
        \\    if (Fields[0] != @TypeOf(r.first) or Fields[1] == Ptr) unreachable;
        \\    if (Fields[0] == Fields[1] or Fields[1] != @TypeOf(r.next)) unreachable;
        \\    if (r.next.* != null) return 1;
        \\    const item = r.first.*.?.*;
        \\    return item.text.*.?.*[1];
        \\}
        \\export fn start() u8 {
        \\    const Item = struct { text: *const ?*const []const u8 };
        \\    const Other = struct { text: *const ?*const []const u8 };
        \\    const List = struct { first: *const ?*const Item, next: *const ?*const Other };
        \\    const list: ?*const List = &.{ .first = &&.{ .text = &&"abc" }, .next = &null };
        \\    return read(list);
        \\}
    , "start", 'b');
}

test "ordinary optional addresses reject incompatible storage and writable literals" {
    inline for (.{ "@as(*?u32, &null)", "@as(*const ?u16, &@as(?u32, 1))", "@as(?*const *u8, &&17)", "@as(*const ?*u8, &&17)" }) |expr| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { const p = " ++ expr ++ "; _ = p; return 0; }", "start"));
    }
}

test "generic nested addresses preserve the pointer child" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: anytype) u8 {
        \\    if (@TypeOf(p) != *const *const u8) unreachable;
        \\    return p.*.*;
        \\}
        \\fn outer(p: anytype) u8 {
        \\    const types = [_]type{ @TypeOf(p), @TypeOf(p.*) };
        \\    if (types[0] == types[1] or @typeInfo(types[0]).pointer.child != types[1]) unreachable;
        \\    return read(p.*);
        \\}
        \\export fn start() u8 { return outer(&&&@as(u8, 73)); }
    , "start", 73);
}

test "nested pointer store replaces a defaulted factory record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pair(T: type) type { return struct { a: T, b: T }; }
        \\const Cell = Pair(u32);
        \\const initial: Cell = .{ .a = 9, .b = 11 };
        \\const Inner = struct { prefix: u32, cell: Cell = initial };
        \\const Outer = struct { guard: u32, inner: Inner };
        \\fn reset(p: *Outer) void {
        \\    const value = Cell{ .a = 17, .b = 25 };
        \\    p.inner.cell = value;
        \\}
        \\fn apply(raw: *anyopaque) void { reset(@ptrCast(@alignCast(raw))); }
        \\export fn start() u32 {
        \\    var words = [_]u32{ 15, 7, 1, 2 };
        \\    apply(&words);
        \\    if (words[0] != 15 or words[1] != 7 or words[2] != 17) return 1;
        \\    return words[2] + words[3];
        \\}
    , "start", 42);
}

test "indexed many pointer stores give ptrCast its destination type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Data = struct { words: [2]u16 };
        \\fn read(data: *
    ;
    const tail =
        \\Data) u8 {
        \\    var slots: [2][*]u8 = undefined;
        \\    slots[1] = @ptrCast(&data.words);
        \\    return slots[1][2];
        \\}
        \\export fn start() u8 {
        \\    var data: Data = .{ .words = .{ 13, 0x1234 } };
        \\    return read(&data);
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 0x34);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ tail, "start"));
}

test "a scalar payload address writes through the enclosing tagged field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const State = union(enum) { ready, remaining: u64 };
        \\const Reader = struct { prefix: u64, state: State };
        \\fn consume(r: *
    ;
    const tail =
        \\ Reader) void {
        \\    const p = &r.state.remaining;
        \\    const n = p.*;
        \\    p.* = n - 3;
        \\}
        \\export fn start() u64 {
        \\    var r = Reader{ .prefix = 5, .state = .{ .remaining = 40 } };
        \\    consume(&r);
        \\    return r.prefix + r.state.remaining;
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const" ++ tail, "start"));
}

test "a returned union lends scratch only through the matching slice capture" {
    const head =
        \\const Result = union(enum) { temp: []const u8, kept: []const u8 };
        \\const State = struct { input: []const u8, scratch: [2]u8 };
        \\fn read(s: *State) error{Empty}!Result {
        \\    if (s.input.len == 0) return .{ .temp = &s.scratch };
        \\    return .{ .kept =
    ;
    const tail =
        \\ };
        \\}
        \\fn filter(s: *State) error{Empty}!Result {
        \\    switch (try read(s)) {
        \\        .temp => return error.Empty,
        \\        .kept => |bytes| return .{ .kept = bytes },
        \\    }
        \\}
        \\fn forward(input: []const u8) error{Empty}!Result {
        \\    var state = State{ .input = input, .scratch = .{ 9, 7 } };
        \\    return filter(&state);
        \\}
        \\export fn start() u8 { return (forward("ab") catch return 0).kept[1]; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "s.input" ++ tail, "start", 'b');
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "&s.scratch" ++ tail, "start"));
}

test "forwarding a fallible tagged union checks the slice source after a helper edit" {
    const head =
        \\const Result = union(enum) { empty, bytes: []const u8 };
        \\const State = struct { input: []const u8, scratch: [2]u8 };
        \\fn read(s: *State) error{Empty}!Result {
        \\    if (s.input.len == 0) return error.Empty;
    ;
    const tail =
        \\}
        \\fn forward(input: []const u8) error{Empty}!Result {
        \\    var state = State{ .input = input, .scratch = .{ 9, 7 } };
        \\    return read(&state);
        \\}
        \\export fn start() u8 {
        \\    const result = forward("ab") catch return 0;
        \\    return result.bytes[1];
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "return .{ .bytes = s.input };" ++ tail, "start", 'b');
    const escape = head ++ "return .{ .bytes = &s.scratch };" ++ tail;
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    try testing.expectEqual(7, s.diagnostic.?.location.line);
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
}

test "nested methods bind enclosing vector aliases by address and by value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Grid = struct {
        \\    const Row = @Vector(4, u32);
        \\    const Cell = struct {
        \\        row: Row,
        \\        inline fn add(noalias dst: *Row, src: Row) void {
        \\            dst.* +%= src;
        \\        }
        \\        fn read(src: *const Row) u32 { return src.*[2]; }
        \\        inline fn copy(src: *const Cell) Row { return src.row; }
        \\        fn run() u8 {
        \\            var cell = Cell{ .row = .{ 2, 5, 11, 17 } };
        \\            add(&cell.row, cell.copy());
        \\            return @intCast(read(&cell.row));
        \\        }
        \\    };
        \\};
    ;
    inline for (.{ "", "comptime " }) |mode| {
        try tests.checkSource(&s, head ++ "export fn start() u8 { return " ++ mode ++ "Grid.Cell.run(); }", "start", 22);
    }
}

test "inline Zig calls bind noalias pointers and reject marked integers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Cell = struct { value: u8 };
        \\inline fn add(noalias dst: *Cell, n: u8, noalias src: *const Cell) void {
        \\    dst.value += n + src.value;
        \\}
        \\export fn start() u8 {
        \\    var a = Cell{ .value = 7 };
        \\    const b = Cell{ .value = 13 };
        \\    add(&a, 3, &b);
        \\    return a.value;
        \\}
    ;
    try tests.checkSource(&s, body, "start", 23);
    try testing.expectError(error.UnsupportedSignature, s.begin("inline fn bad(noalias _: u8) void {}\nexport fn start() u8 { bad(1); return 0; }", "start"));
}

test "byte array casts to writable extern record slice with array fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Table = struct {
        \\    const Row = extern struct { raw: [3]u8 };
        \\    const source: [6]u8 = .{ 3, 5, 7, 9, 11, 13 };
        \\    const Writer = struct {
        \\        fn write() u8 {
        \\            var bytes: [6]u8 = undefined;
        \\            const rows: []Row = @ptrCast(&bytes);
        \\            const input: []const Row = @ptrCast(&source);
        \\            rows[1].raw[1] = input[1].raw[1];
        \\            return bytes[4] + @as(u8, @intCast(rows.len));
        \\        }
        \\    };
        \\};
    ;
    inline for (.{ "", "comptime " }) |mode| {
        try tests.checkSource(&s, head ++ "export fn start() u8 { return " ++ mode ++ "Table.Writer.write(); }", "start", 13);
    }
}

test "comptime record argument views an integer through an extern pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Pair = extern struct { a: u8, b: u8 };
        \\fn read(p:
    ;
    const tail =
        \\) u8 { return p.b; }
        \\fn pick(word: *const u16) u8 { return read(@ptrCast(word)); }
        \\export fn start() u8 { return comptime pick(&0x2a17); }
    ;
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*Pair" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "*const Pair" ++ tail, "start", 42);
}

test "labeled argument gives each pointer cast the record parameter type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Pair = extern struct { a: u8, b: u8 };
        \\var saved: usize = 0;
        \\fn choose(first: bool) u8 {
        \\    var data = [4]u8{ 1, 7, 2, 31 };
        \\    return read(pick: {
        \\        if (first) {
        \\            data[1] += 2;
        \\            break :pick @ptrCast(data[0..2]);
        \\        } else {
        \\            data[3] += 3;
        \\            break :pick @ptrCast(data[2..4]);
        \\        }
        \\    });
        \\}
    ;
    const tail = "(choose(false) - choose(true)); } fn read(p: *const Pair) u8 { ";
    const start = source ++ "export fn start() u8 { return ";
    try tests.checkSource(&s, start ++ "comptime " ++ tail ++ "return p.b; }", "start", 25);
    try tests.checkSource(&s, start ++ tail ++ "return p.b; }", "start", 25);
    const escape = start ++ tail ++ "saved = @intFromPtr(p); return p.b; }";
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, start ++ tail ++ "return p.a; }", "start", 1);
}

test "recursive record slices use the declaring record as the element" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { children: []const @This(), n: usize };
        \\export fn start() usize {
        \\    const nodes = [_]Node{ .{ .children = &.{}, .n = 3 }, .{ .children = &.{}, .n = 42 } };
        \\    const root = Node{ .children = &nodes, .n = 1 };
        \\    return root.children[1].n + root.children[0].children.len;
        \\}
    , "start", 42);
}

test "recursive record literals relocate each immutable link" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Node = struct { next: ?*const @This(), n: u8 };
        \\fn read(node: Node) u8 {
        \\    const a = node.next orelse return 1;
        \\    const b = a.next orelse return 2;
        \\    if (b.next != null) return 3;
        \\    return a.n * 10 + b.n;
        \\}
        \\export fn start() u8 { return read(Node{ .n = 8, .next = &Node{ .n = 4, .next = &Node{ .n =
    ;
    const tail = ", .next = null } } }); }";
    try tests.checkSource(&s, head ++ "2" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "7" ++ tail, "start", 47);
}

test "a recursive pointer lends its enum array address to ptrCast" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Token = struct { pub const Tag = enum(u8) { first, last = 42 }; };
        \\const Node = struct { next: ?*Node, tags: [2]Token.Tag };
        \\fn read(p: *
    ;
    const tail =
        \\Node) u8 {
        \\    const bytes: [*]u8 = @ptrCast(&p.tags);
        \\    return bytes[1];
        \\}
        \\export fn start() u8 {
        \\    var n: Node = undefined;
        \\    n.tags[1] = .last;
        \\    return read(&n);
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ tail, "start"));
}

test "a computed array field on a recursive pointer lends its records to a writable slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { value: u16 };
        \\const Node = struct { next: ?*Node, left_buf: [2]Row, right_buf: [3]Row };
        \\fn fill(rows: []Row) error{Short}!void {
        \\    if (rows.len < 3) return error.Short;
        \\    rows[2].value = 42;
        \\}
        \\fn update(p: *Node, comptime side: []const u8) error{Small}!void {
        \\    fill(&@field(p, side ++ "_buf")) catch return error.Small;
        \\}
        \\export fn start() u16 {
        \\    var n: Node = undefined;
        \\    update(&n, "right") catch return 1;
        \\    update(&n, "left") catch return n.right_buf[2].value;
        \\    return 2;
        \\}
    , "start", 42);
}

test "a required record pointer field borrows a mutable local subobject" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Cell = extern struct { n: u32 };
        \\const Pair = extern struct { first: u32, second: Cell };
        \\const Ref = struct { cell: *Cell };
        \\export fn start() u32 {
        \\    var pair: Pair = .{ .first = 7, .second = .{ .n = 13 } };
        \\    const ref: Ref = .{ .cell = &pair.second };
        \\    ref.cell.n += 2;
        \\    return pair.first * 10 + pair.second.n;
        \\}
    , "start", 85);
}

test "discarded addresses check child reads and writes without loading the slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var p: *u16 = undefined;
        \\    _ = @as(*const *const u16, &p);
        \\    _ = @as(**align(2) u16, &p);
        \\    var e: error{B,A}!u32 = undefined;
        \\    _ = @as(*const anyerror!u32, &e);
        \\    _ = @as(*error{A,B}!u32, &e);
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    var e: error{A}!u32 = undefined;
        \\    _ = @as(*error{B,A}!u32, &e);
        \\    return 0;
        \\}
    , "start"));
    try testing.expectEqualStrings("'error.B' not a member of destination error set", s.diagnostic.?.notes[1].message);
}

test "field coercion checks the decoded string default when reflecting another field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn check(comptime name: anytype) void { if (name.len != 2) @compileError("wrong name"); }
        \\export fn start() u8 {
        \\    const Entry = struct { id: u8, text:
    ;
    const tail =
        \\ };
        \\    comptime check(@typeInfo(Entry).@"struct".field_names[0]);
        \\    return 42;
        \\}
    ;
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " []u8 = \"a\\n\"," ++ tail, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected type '[]u8', found '*const [2:0]u8'", d.reason.lowering);
    try testing.expectEqualStrings("cast discards const qualifier", d.notes[0].message);
    try tests.checkSource(&s, head ++ " []const u8 = \"a\\n\"," ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ " []u8 = \"\"," ++ tail, "start", 42);
}

test "field coercion preserves the constness of a record address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Node = struct { n: u8, link: *";
    const tail =
        \\Node };
        \\const node: Node = .{ .link = &node, .n = 42 };
        \\export fn start() u8 { return node.link.n; }
    ;
    try testing.expectError(error.TypeMismatch, s.begin(head ++ tail, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected type '*root.Node', found '*const root.Node'", d.reason.lowering);
    try testing.expectEqualStrings("cast discards const qualifier", d.notes[0].message);
    try tests.checkSource(&s, head ++ "const " ++ tail, "start", 42);
}

test "imported record array pointer uses the declaring field scope" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u8 {
        \\    return api.read(.{ .label = .none, .bytes = "ab*" });
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Stream = struct { n: u8 };
        \\pub const View = struct {
        \\    const size = 3;
        \\    label: union(enum) { none, pair: struct { x: u32, y: u32 } },
        \\    bytes: *const [size]u8,
        \\};
        \\pub fn read(v: View) u8 { return v.bytes[2]; }
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes =
        \\const api = @import("api.zig");
        \\const Box = struct {
        \\    n: u8,
        \\    fn create(out: *Box, stream: api.Stream) !*Box {
        \\        var buf: [3]u8 = .{ 11, 12, stream.n };
        \\        out.n = api.read(.{ .label = .none, .bytes = &buf });
        \\        return out;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var out: Box = undefined;
        \\    const box = Box.create(&out, .{ .n = 41 }) catch return 0;
        \\    return box.n;
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 41);
    files[0].bytes =
        \\const api = @import("api.zig");
        \\fn escape() api.View {
        \\    var buf: [3]u8 = .{ 1, 2, 41 };
        \\    return .{ .label = .none, .bytes = &buf };
        \\}
        \\export fn start() u8 { return api.read(escape()); }
    ;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "record with a sibling length constant bounds an array pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const H = struct {
        \\    const size = 16;
        \\    bytes: *const [size]u8,
        \\    fn read(h: H) !u8 { return h.bytes[3]; }
        \\};
        \\export fn start() u8 {
        \\    var bytes: [H.size]u8 = @splat(0);
        \\    bytes[3] = 42;
        \\    var h = H{ .bytes = &bytes };
        \\    return h.read() catch 0;
        \\}
    , "start", 42);
}

test "loop slice field assignment rechecks which argument backs a fallible result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const View = struct { bytes: []const u8 };
        \\fn build(bytes: []const u8) !View {
        \\    var view = View{ .bytes = bytes[0..0] };
        \\    var scratch = [_]u8{ 9, 8 };
        \\    for (bytes) |b| {
        \\        view.bytes = try choose(&scratch, bytes, b);
        \\    }
        \\    return view;
        \\}
        \\export fn start() u8 { return (build("*!") catch return 0).bytes[0]; }
        \\fn choose(tmp: []u8, bytes: []const u8, b: u8) ![]const u8 {
        \\    if (tmp.len != bytes.len or b == 0) return error.Bad;
    ;
    try tests.checkSource(&s, source ++ "return bytes; }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.compile(source ++ "return tmp; }", "start"));
}

test "nested writes through an embedded union check its active field before storing" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const R = struct { n: u8 };
        \\const U = union { val: R, other: u64 };
        \\const Q = struct { pad: u64, item: U };
        \\export fn start() u8 {
        \\    var q = make();
        \\    q.item.val.n = 42;
        \\    return if (q.pad == 3) q.item.val.n else 0;
        \\}
        \\fn make() Q { return .{ .pad =
    ;
    try tests.checkSource(&s, source ++ " 3, .item = U{ .val = .{ .n = 7 } } }; }", "start", 42);
    // Skip the payload read so only the write can trap.
    try tests.checkSource(&s, source ++ " 0, .item = U{ .other = 7 } }; }", "start", error.ReachedUnreachable);
}

test "a record stored in an embedded union borrows from the containing frame" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const View = struct { bytes: []const u8 };
        \\const R = struct { view: View, n: u8 };
        \\const U = union { val: R, other: u64 };
        \\const Q = struct { pad: u64, item: U };
        \\export fn start() u8 {
        \\    var q = make();
        \\    var buf = [_]u8{ 1, 2 };
        \\    q.item.val.view = View{ .bytes = &buf };
        \\    buf[1] = 32;
        \\    return if (q.pad == 3) q.item.val.n + q.item.val.view.bytes[1] else 0;
        \\}
        \\fn make() Q { return .{ .pad =
    ;
    try tests.checkSource(&s, source ++ " 3, .item = U{ .val = .{ .n = 10, .view = .{ .bytes = \"no\" } } } }; }", "start", 42);
    try tests.checkSource(&s, source ++ " 0, .item = U{ .other = 7 } }; }", "start", error.ReachedUnreachable);
}

test "a union write inside a nested record uses the immediate owner's layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const R = struct { n: u32, neighbor: u8 };
        \\const U = union { val: R, other: u64 };
        \\const Q = struct { pad: u64, item: U };
        \\const Box = struct { inner: Q, count: u64 };
        \\export fn start() u8 {
        \\    var box: Box = .{ .count = 1, .inner = make() };
    ;
    const tail =
        \\    if (box.count != 1 or box.inner.pad != 3) return 0;
        \\    return @intCast(box.inner.item.val.n + box.inner.item.val.neighbor);
        \\}
        \\fn make() Q { return .{ .pad =
    ;
    inline for (.{ "box.inner.item.val.n = 23;", "const p = &box.inner.item; p.val.n = 23;" }) |write| {
        const source = head ++ write ++ tail;
        try tests.checkSource(&s, source ++ " 3, .item = U{ .val = .{ .n = 7, .neighbor = 19 } } }; }", "start", 42);
        try tests.checkSource(&s, source ++ " 0, .item = U{ .other = 7 } }; }", "start", error.ReachedUnreachable);
    }
}

test "pointer field stores can link caller records but cannot publish a callee local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const S = struct { n: usize };
        \\const R = struct { p: *const usize = undefined };
        \\export fn start() u8 {
        \\    var r = R{};
        \\    var x = S{ .n = 41 };
        \\    link(&x, &r);
        \\    x.n += 1;
        \\    return @intCast(r.p.*);
        \\}
    ;
    try tests.checkSource(&s, head ++ "fn link(x: *S, r: *R) void { r.p = &x.n; }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "fn link(x: *S, r: *R) void { var n = x.n; n += 1; r.p = &n; }", "start"));
}

test "an indirect record store checks the backing address after a constructor edit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Source = struct { value: u8 };
        \\const Handle = struct { ptr: *const Source };
        \\const State = struct { pad: usize, handle: Handle };
        \\const Context = struct { state: *State };
        \\const shared = Source{ .value = 41 };
        \\fn install(ctx: Context) void {
        \\    var scratch = Source{ .value = 7 };
        \\    ctx.state.handle = make(&scratch);
        \\}
        \\export fn start() u8 {
        \\    var state: State = undefined;
        \\    state.pad = 1;
        \\    install(.{ .state = &state });
        \\    return state.handle.ptr.value + @as(u8, @intCast(state.pad));
        \\}
        \\fn make(p: *const Source) Handle {
    ;
    const good = source ++ "_ = p; return .{ .ptr = &shared }; }";
    try tests.checkSource(&s, good, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "return .{ .ptr = p }; }", "start"));
    try tests.checkSource(&s, good, "start", 42);
}

test "undefined pointer defaults keep the field writable and readable" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { p: *const usize = undefined };
        \\export fn start() u8 {
        \\    var r = R{};
        \\    const n: usize = 42;
        \\    r.p = &n;
        \\    return @intCast(r.p.*);
        \\}
    , "start", 42);
}

test "aligned byte offset returns a pointer to a fixed array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn row(ptr: [*]u8) *[2]usize {
        \\    return @ptrCast(@alignCast(ptr + 8));
        \\}
        \\export fn start() usize {
        \\    var data = [_]usize{ 4, 13, 29 };
        \\    const r = row(@ptrCast(&data));
        \\    return r[0] + r[1];
        \\}
    , "start", 42);
}

test "const record pointers in arguments borrow a mutable local without copying it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const View = struct { item: *const Item };
        \\fn read(v: View) u8 { return v.item.n; }
        \\export fn start() u8 {
        \\    var item: Item = .{ .n = 12 };
        \\    const v: View = .{ .item = &item };
        \\    item.n = 42;
        \\    return read(v);
        \\}
    , "start", 42);
}

test "forwarded slices of const pointers preserve the qualified pointee even when empty" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Cpu = struct { const Model = struct { n: u8 }; };
        \\const Other = struct { n: u8 };
    ;
    inline for (.{
        .{ "fn items() []const *const Cpu.Model { return &.{}; }", "items()" },
        .{ "fn items(comptime T: type) []const *const Cpu.Model { _ = T; return &.{}; }", "items(u8)" },
    }) |case| {
        const head = types ++ case[0] ++ "fn forward() []const *const ";
        const tail = " { return " ++ case[1] ++ "; } export fn answer() usize { return forward().len + 42; }";
        try tests.checkSource(&s, head ++ "Cpu.Model" ++ tail, "answer", 42);
        try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "answer"));
    }
}

test "a local array of const pointers checks its nominal pointee on store and read" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Cpu = struct { const Model = struct { n: u8 }; };
        \\const Other = struct { n: u8 };
        \\export fn start() u8 {
        \\    var array: [2]*const Cpu.Model = undefined;
        \\    const item:
    ;
    const store = " = .{ .n = 42 }; array[1] = &item;";
    const tail = "const copy = array; const other: Cpu.Model = .{ .n = 9 }; array[1] = &other; return copy[1].n; }";
    try tests.checkSource(&s, head ++ " Cpu.Model" ++ store ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " Other" ++ store ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " Cpu.Model" ++ store ++ "array[1].n = 3;" ++ tail, "start"));
}

test "a const pointer array literal follows imported members across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const members =
        \\pub const Cpu = struct { pub const Model = struct { n: u8 }; };
        \\const Other = struct { n: u8 };
        \\pub const list = struct {
        \\    pub const a: Cpu.Model = .{ .n = 10 };
        \\    pub const b:
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const M = @import("models.zig");
        \\export fn start() u8 {
        \\    const items = [_]*const M.Cpu.Model{ &M.list.a, &M.list.b };
        \\    var total: u8 = 0;
        \\    for (items) |item| total += item.n;
        \\    return total;
        \\}
        },
        .{ .path = "models.zig", .bytes = members ++ " Cpu.Model = .{ .n = 32 }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = members ++ " Cpu.Model = .{ .n = 17 }; };";
    try tests.checkFiles(&s, &files, "start", 27);
    files[1].bytes = members ++ " Other = .{ .n = 17 }; };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "reflected addresses preserve the member's type, value and initializer quota" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn ident(n: usize) usize { return n; }
        \\fn build(n: usize) u8 { var i: usize = 0; while (i < n) : (i = ident(i + 1)) {} return @truncate(i); }
        \\const R = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\fn run(comptime T: type) u8 {
        \\    const names = @typeInfo(T).@"struct".decl_names;
        \\    var ptrs: [names.len]*const R = undefined;
        \\    for (names, 0..) |name, i| ptrs[i] = &@field(T, name);
        \\    return ptrs[0].n - ptrs[1].n + ptrs[2].n;
        \\}
        \\export fn start() u8 { return comptime run(Items); }
        \\const Items = struct { pub const a: R = .{ .n = build(
    ;
    const tail = " = .{ .n = build(350) }; pub const c: R = .{ .n = build(351) }; };";
    try tests.checkSource(&s, head ++ "499) }; pub const b: R" ++ tail, "start", 244);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "499) }; pub const b: Other" ++ tail, "start"));
    try testing.expectError(error.BranchQuotaExceeded, s.begin(head ++ "500) }; pub const b: R" ++ tail, "start"));
}

test "returning a record after a helper call rechecks which local address the helper saves" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { n: u8 };
        \\const Choice = union(enum) { empty, value: *const Item };
        \\const Result = struct { choice: Choice = .empty, n: u8 = 0 };
        \\fn parse(n: u8) Result {
        \\    var i: Item = .{ .n = n };
        \\    var r: Result = .{};
        \\    update(&r, &i);
        \\    return r;
        \\}
        \\export fn start() u8 { return parse(42).n; }
        \\fn update(r: *Result, i: *Item) void { r.n = i.n;
    ;
    try tests.checkSource(&s, head ++ "}", "start", 42);
    const escape = head ++ "r.choice = .{ .value = i }; }";
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    try testing.expectEqual(8, s.diagnostic.?.location.line);
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, head ++ "}", "start", 42);
}

test "publishing a nested counter does not publish the neighboring slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Reader = struct { bytes: []u8, seek: usize };
        \\const Wrapper = struct { input: *Reader, buffer: []u8 };
        \\var saved: usize = 0;
        \\export fn start() u8 {
        \\    var data = [_]u8{ 5, 7 };
        \\    var input = Reader{ .bytes = &data, .seek = 35 };
        \\    var w = Wrapper{ .input = &input, .buffer = &data };
        \\    var out = [_]u8{0};
        \\    read(&w, &out);
        \\    return @intCast(saved + out[0]);
        \\}
        \\fn read(w: *Wrapper, out: []u8) void {
        \\    w.buffer = out;
        \\    out[0] = w.input.bytes[1];
        \\    saved =
    ;
    try tests.checkSource(&s, source ++ "35; }", "start", 42);
    try tests.checkSource(&s, source ++ "w.input.seek; }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "@intFromPtr(w.input.bytes.ptr); }", "start"));
}

test "aggregate assignment through a pointer checks which argument the result borrows" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const View = struct { bytes: []const u8 };
        \\const Box = struct { view: View };
    ;
    const body =
        \\fn write(out: *Box, input: []const u8) void {
        \\    var scratch = [_]u8{ 7, 9 };
        \\    out.* = .{ .view = choose(&scratch, input) };
        \\}
        \\export fn start() u8 {
        \\    var box: Box = undefined;
        \\    write(&box, "a*");
        \\    return box.view.bytes[1];
        \\}
    ;
    inline for (.{ "", "inline " }) |prefix| {
        const source = types ++ prefix ++ body;
        const safe = source ++ "fn choose(_: []const u8, input: []const u8) View { return .{ .bytes = input }; }";
        const escape = source ++ "fn choose(tmp: []const u8, _: []const u8) View { return .{ .bytes = tmp }; }";
        try tests.checkSource(&s, safe, "start", 42);
        try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
        try tests.checkSource(&s, safe, "start", 42);
    }
}

test "a slice stored through a pointer field belongs to the pointee" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Value = struct { bytes: []u8 };
        \\const Entry = struct { v: *Value };
        \\export fn start() usize {
        \\    var v = Value{ .bytes = &.{} };
        \\    var buf = [_]u8{ 8, 40 };
        \\    write(.{ .v = &v }, &buf);
        \\    return v.bytes[1] + v.bytes.len;
        \\}
    ;
    try tests.checkSource(&s, source ++ "fn write(e: Entry, xs: []u8) void { e.v.bytes = xs.ptr[0..xs.len]; }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "fn write(e: Entry, _: []u8) void { var tmp = [_]u8{ 0, 1 }; e.v.bytes = &tmp; }", "start"));
}

test "an indirect optional slice store cannot publish a local buffer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const IO = struct { const Status = enum(u32) { ready, busy }; };
        \\const Entry = struct {
        \\    result: *Result,
        \\    const Result = struct { status: IO.Status, bytes: ?[]u8 };
        \\};
        \\export fn start() usize {
        \\    var result: Entry.Result = undefined;
        \\    var buf = [_]u8{ 8, 40 };
        \\    write(.{ .result = &result }, &buf);
        \\    const bytes = result.bytes orelse return 1;
        \\    return bytes[1] + bytes.len;
        \\}
    ;
    try tests.checkSource(&s, head ++ "fn write(e: Entry, xs: []u8) void { e.result.bytes = xs; }", "start", 42);
    try tests.checkSource(&s, head ++ "fn write(e: Entry, _: []u8) void { e.result.bytes = null; }", "start", 1);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "fn write(e: Entry, _: []u8) void { var buf = [_]u8{ 1, 2 }; e.result.bytes = &buf; }", "start"));
}

test "a slice of tagged unions keeps its element type through an indirect store" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Context = struct { state: *State };
        \\const State = struct {
        \\    marker: usize,
        \\    items: []Action,
        \\    const Action = union(enum) { write: usize, close };
        \\};
        \\const Other = union(enum) { write: usize, close };
        \\export fn start() usize {
        \\    var state: State = undefined;
        \\    state.marker = 40;
        \\    var buf: [32]u8 align(8) = undefined;
        \\    install(.{ .state = &state }, &buf);
        \\    return state.marker + state.items.len;
        \\}
        \\fn install(c: Context, buf: []align(8) u8) void {
    ;
    try tests.checkSource(&s, head ++ "const items: []State.Action = @ptrCast(buf); c.state.items = items; }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "_ = buf; var a: [32]u8 align(8) = undefined; const items: []State.Action = @ptrCast(&a); c.state.items = items; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const items: []Other = @ptrCast(buf); c.state.items = items; }", "start"));
}

test "a nested pointer store replaces a whole record without borrowing its parent" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "", "items: []Op, const Op = union(enum) { put: u32, close };" }) |extra| {
        const source =
            \\const View = struct { text: []const u8, pos: usize };
            \\const Context = struct {
            \\    state: *State,
            \\    const State = struct { guard: usize, view: View,
        ++ extra ++
            \\    };
            \\};
            \\export fn start() usize {
            \\    var state: Context.State = undefined;
            \\    state.guard = 9;
            \\    reset(.{ .state = &state });
            \\    return state.guard + state.view.text[state.view.pos];
            \\}
            \\fn reset(c: Context) void {
        ;
        try tests.checkSource(&s, source ++ "c.state.view = View{ .text = \"a!\", .pos = 1 }; }", "start", 42);
        try testing.expectError(error.UnsupportedBody, s.begin(source ++ "var buf = [_]u8{1, 2}; c.state.view = View{ .text = &buf, .pos = 1 }; }", "start"));
    }
}

test "writing one slice to two fields leaves a third field independent" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Reader = struct { bytes: []u8, seek: usize };
        \\const Buffers = struct { input: *Reader, a: []u8, b: []u8, count: usize };
        \\var saved: usize = 0;
        \\export fn start() u8 {
        \\    var data = [_]u8{ 5, 7 };
        \\    var input = Reader{ .bytes = &data, .seek = 1 };
        \\    var pair = Buffers{ .input = &input, .a = &data, .b = &data, .count = 35 };
        \\    var out = [_]u8{7};
        \\    set(&pair, &out);
        \\    return @intCast(saved + pair.a[0]);
        \\}
        \\fn set(pair: *Buffers, out: []u8) void {
        \\    saved = pair.count;
        \\    pair.a = out;
        \\    out[0] = pair.input.bytes[1];
    ;
    try tests.checkSource(&s, source ++ "}", "start", 42);
    try tests.checkSource(&s, source ++ "pair.b = out; }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "saved = @intFromPtr(pair.input.bytes.ptr); }", "start"));
}

test "a helper may read but not publish a pointer loaded from a recovered parent" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Leaf = struct { n: u8 };
        \\const Wrap = struct { ptr: *Leaf, child: Leaf };
        \\var saved: usize = 0;
        \\fn use(x: *Leaf) u8 {
    ;
    const tail =
        \\    return x.n;
        \\}
        \\fn read(child: *Leaf) u8 {
        \\    const w: *Wrap = @alignCast(@fieldParentPtr("child", child));
        \\    const ptr = w.ptr;
        \\    return use(ptr);
        \\}
        \\export fn start() u8 {
        \\    var a: Leaf = .{ .n = 42 };
        \\    var w: Wrap = .{ .ptr = &a, .child = .{ .n = 9 } };
        \\    return read(&w.child);
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.compile(head ++ "saved = @intFromPtr(x);" ++ tail, "start"));
}

test "pointer address space survives reborrowing and optional unwrap" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const tail = " export fn start() u8 { _ = &convert; return 1; }";
    inline for (.{
        "fn convert(p: *addrspace(.fs) u16) *addrspace(.gs) u16 { return p; }",
        "fn convert(p: *addrspace(.fs) u16) *addrspace(.gs) u16 { return &p.*; }",
        "fn convert(p: ?*addrspace(.fs) u16) *addrspace(.gs) u16 { return p.?; }",
    }) |source| {
        try testing.expectError(error.TypeMismatch, s.begin(source ++ tail, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("address space 'fs' cannot cast into address space 'gs'", d.notes[0].message);
        try testing.expectEqualStrings("function return type declared here", d.notes[1].message);
    }
    try testing.expectError(error.UnsupportedSignature, s.begin("fn convert(p: *addrspace(.gs) u16) *addrspace(.gs) u16 { return p; }" ++ tail, "start"));
    try tests.checkSource(&s,
        \\fn convert(p: *u8) *const u8 { return &p.*; }
        \\var n: u8 addrspace(.generic) = 31;
        \\export fn start() u8 { return convert(&n).*; }
    , "start", 31);
}

test "undefined pointer casts require an address only for nonzero destinations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.Uninitialized, s.supply(
        \\comptime {
        \\    var p: *i32 = undefined;
        \\    const ptr: *i32 = @ptrCast(p);
        \\    _ = &p;
        \\    _ = ptr;
        \\}
    ));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("use of undefined value here causes illegal behavior", d.reason.lowering);
    try testing.expectEqual(3, d.location.line);
    try testing.expectEqual(32, d.location.column);

    _ = try s.request("obj.zig", null);
    _ = try s.supply(
        \\comptime {
        \\    var p: *i32 = undefined;
        \\    const copy: *const i32 = p;
        \\    const opt: ?*const u8 = @ptrCast(copy);
        \\    const zero: *allowzero u8 = @ptrCast(p);
        \\    _ = opt;
        \\    _ = zero;
        \\    var x: i32 = 1;
        \\    p = &x;
        \\    const valid: *i32 = @ptrCast(p);
        \\    _ = valid;
        \\}
    );
}

test "pointer operations diagnose the operator or projection before reading bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "export fn f(p: [*]const u16) void { _ = p * 2; }", "invalid pointer-integer arithmetic operator", 1 },
        .{ "export fn f(p: *u8) void { _ = p + p; }", "invalid pointer-pointer arithmetic operator", 1 },
        .{ "export fn f() void { const p: []u16 = undefined; _ = p - p; }", "invalid operands to binary expression: 'pointer' and 'pointer'", 0 },
        .{ "comptime { const p: *u32 = @ptrFromInt(8); const q: *u8 = @ptrFromInt(1); _ = p - q; }", "incompatible pointer arithmetic operands '*u32' and '*u8'", 0 },
        .{ "comptime { const p: *u0 = @ptrFromInt(8); _ = p - p; }", "pointer subtraction requires element type 'u0' to have runtime bits", 0 },
        .{ "export fn f() void { var a: [3]u16 = undefined; _ = &a + 2; }", "incompatible types: '*[3]u16' and 'comptime_int'", 2 },
        .{ "export fn f() void { const p: [*]u16 = undefined; _ = p.len; }", "type '[*]u16' does not support field access", 0 },
        .{ "export fn f(p: [*c]u16) void { _ = p.len; }", "type '[*c]u16' does not support field access", 0 },
        .{ "export fn f() void { const p: [*]const [7]u16 = undefined; _ = p.len; }", "type '[*]const [7]u16' does not support field access", 0 },
        .{ "const R = extern struct { n: u32 }; export fn f(p: [*]R) void { p.n += 2; }", "type '[*]tmp.R' does not support field access", 0 },
        .{ "export fn f() void { var s: []u16 = undefined; _ = s.*.len; _ = &s; }", "index syntax required to access runtime-known slice", 0 },
    }) |case| {
        _ = try s.request("tmp.zig", null);
        try testing.expectError(error.TypeMismatch, s.supply(case[0]));
        const d = s.diagnostic orelse return error.ExpectedDiagnostic;
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings(case[1], d.reason.lowering);
        try testing.expectEqual(case[2], d.notes.len);
    }
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    return comptime blk: {
        \\        const p: *u16 = @ptrFromInt(12);
        \\        const q: *const u16 = @ptrFromInt(4);
        \\        break :blk p - q;
        \\    };
        \\}
    , "start", 4);
}

test "compound update of a wide integer field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Bits = struct {
        \\    bits: u128,
        \\    fn trim(self: *Bits, n: u7) void {
        \\        const mask = (@as(u128, 1) << n) - 1;
        \\        self.bits &= mask;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var b = Bits{ .bits = 0x47_00000000_00000001 };
        \\    b.trim(66);
        \\    return if (b.bits == 0x03_00000000_00000001) 7 else 0;
        \\}
    , "start", 7);
}

test "for break returns a writable element pointer or exits on exhaustion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn take(a: *[2]u8) ?usize {
        \\    var i: usize = 0;
        \\    const p = for (a) |*v| {
        \\        if (v.* != 0) break v;
        \\        i += 1;
        \\    } else return null;
        \\    p.* = 0;
        \\    return i;
        \\}
        \\export fn start() usize {
        \\    var a = [_]u8{ 0, 9 };
        \\    const i = take(&a) orelse return 3;
        \\    if (take(&a) != null) return 4;
        \\    return i;
        \\}
    , "start", 1);
}

test "generic pointer parameters update both words of a wide integer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn mul(comptime T: type, x: *T, comptime base: u8) void {
        \\    x.* *%= base;
        \\    x.* +%= 1;
        \\}
        \\export fn run() u8 {
        \\    var x: u128 = 0x290000000000000001;
        \\    mul(u128, &x, 16);
        \\    return if (x == 0x2900000000000000011) 42 else 1;
        \\}
    , "run", 42);
}

test "pointer captures over pointer slices alias the slot and preserve both const levels" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const run =
        \\var b: u8 = 7;
        \\export fn start() u8 {
        \\    var a: u8 = 3;
        \\    var slots = [_]*u8{ &a, &a };
        \\    fill(&slots) catch return 1;
        \\    return slots[0].* + slots[1].* + a;
        \\}
    ;
    const write =
        \\    for (slots, 0..) |*item, i| {
        \\        item.* = try get();
        \\        item.*.* += @intCast(i + 1);
        \\    }
        \\}
    ;
    const get = "fn get() error{Oops}!*u8 { return &b; }";
    const fill = "fn fill(slots: []*u8) error{Oops}!void {";
    try tests.checkSource(&s, run ++ get ++ fill ++ write, "start", 23);
    try tests.checkSource(&s, run ++
        \\fn fill(slots: []const *u8) error{Oops}!void {
        \\    for (slots) |*item| { item.*.* += 1; }
        \\}
    , "start", 15);
    try testing.expectError(error.TypeMismatch, s.begin(run ++ get ++ "fn fill(slots: []const *u8) error{Oops}!void {" ++ write, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(run ++ "fn get() error{Oops}!*const u8 { return &b; }" ++ fill ++ write, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(run ++
        \\fn fill(slots: []*u8) error{Oops}!void {
        \\    var local: u8 = 7;
        \\    for (slots) |*item| { item.* = &local; }
        \\}
    , "start"));
}

test "pointer captures update both words of wide array elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pair(comptime T: type) type {
        \\    return struct {
        \\        items: [2]T,
        \\        const Self = @This();
        \\        pub const initial: Self = .{ .items = @splat(0x2a_00000000_00000007) };
        \\        fn change(self: *Self) void {
        \\            for (&self.items, 0..) |*word, i| {
        \\                word.* ^= i + 1;
        \\                word.* ^= 0x03_00000000_00000000;
        \\            }
        \\        }
        \\    };
        \\}
        \\fn run(comptime P: type) u8 {
        \\    var p = P.initial;
        \\    p.change();
        \\    if (p.items[0] != 0x29_00000000_00000006) return 1;
        \\    if (p.items[1] != 0x29_00000000_00000005) return 2;
        \\    return 0;
        \\}
        \\export fn start() u8 { return run(Pair(u128)); }
    , "start", 0);
}

test "const pointer diagnostics distinguish a borrowed slot, contextual literals and a C fallback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\comptime { const a: [][]const u8 = &.{"x"}; _ = a; }
        \\const R = struct { n: u8 };
        \\comptime { const r: *R = &.{ .n = 1 }; _ = r; }
        \\fn take(p: *[]const u8) void { _ = p; }
        \\export fn a1() void { const s: []const u8 = "x"; take(&s); }
        \\export fn a2(p: [*c]u8) void { var q: [*c]u8 = p; q = q orelse "abc"; }
    ));
    const messages = [_][]const u8{
        "expected type '[][]const u8', found '*const [1][]const u8'",
        "expected type '*obj.R', found '*const obj.R'",
        "expected type '*[]const u8', found '*const []const u8'",
        "expected type '[*c]u8', found '*const [3:0]u8'",
    };
    for (messages, 0..) |message, i| {
        const d = s.diagnosticAt(i) orelse return error.MissingDiagnostic;
        try testing.expectEqualStrings(message, d.reason.lowering);
        try testing.expectEqualStrings("cast discards const qualifier", d.notes[0].message);
    }
    try testing.expectEqualStrings("parameter type declared here", s.diagnosticAt(2).?.notes[1].message);
}

test "a const C pointer result accepts an array fallback on the null edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: [*c]const u8) u8 {
        \\    var q: [*c]const u8 = p;
        \\    q = q orelse "!";
        \\    return q[0];
        \\}
        \\export fn start() u8 { return read(null) + read("\x09"); }
    , "start", 42);
}

test "array pointer diagnostics preserve child notes and check exports after comptime failures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\export fn a(p: *const [2:7]u8) void { const x: *const [2:0]u8 = p; _ = x; }
        \\comptime { const p: *const [3:7]u8 = &@splat(1); const x: *const [2]u8 = p; _ = x; }
        \\export fn b(p: *const [2]u8) void { const x: [*]u8 = p; _ = x; }
        \\comptime { const x: [:1]const u8 = "abc"; _ = x; }
    ));
    const notes = [_][]const u8{
        "array sentinel '7' cannot cast into array sentinel '0'",
        "array of length 3 cannot cast into an array of length 2",
        "cast discards const qualifier",
        "pointer sentinel '0' cannot cast into pointer sentinel '1'",
    };
    for ([_]usize{ 2, 4, 1, 3 }, 0..) |line, i| {
        const d = s.diagnosticAt(i) orelse return error.MissingDiagnostic;
        try testing.expectEqual(line, d.location.line);
        try testing.expectEqualStrings(notes[line - 1], d.notes[if (line <= 2) 1 else 0].message);
    }
    try testing.expect(s.diagnosticAt(4) == null);
}

test "a method parameter supplies the array type for an addressed splat" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Reader = struct {
        \\    bias: u8,
        \\    fn read(self: Reader, out: *u8, bytes: *const [16]u8) void {
        \\        out.* = self.bias + bytes[0] + bytes[15];
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const reader = Reader{ .bias = 6 };
        \\    var a: u8 = 1;
        \\    var b: u8 = 2;
        \\    reader.read(&a, &@splat(0));
        \\    reader.read(&b, &@splat(15));
        \\    return a + b;
        \\}
    , "start", 42);
}

test "an addressed splat checks constness and lane range" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn read(p: *";
    const middle = "[3]u8) u8 { return p[2]; } export fn start() u8 { return read(&@splat(";
    const tail = ")); }";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ middle ++ "0" ++ tail, "start"));
    try testing.expectError(error.OutOfRange, s.begin(head ++ "const " ++ middle ++ "256" ++ tail, "start"));
}

test "a sentinel splat preserves its endpoint through a slice and can shed it through an array pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn view(p: *const [3:7]u8) [:7]const u8 { return p; }
        \\export fn start() u8 {
        \\    const p: *const [3:7]u8 = &@splat(35);
        \\    const q: *const [3]u8 = p;
        \\    const v = view(p);
        \\    return q[2] + v[v.len];
        \\}
    , "start", 42);
}

test "a returned record gives an indexed byte cast its pointer field type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const View = struct { word: *u32, bytes: []align(4) u8, bias: u32 = 7 };
        \\fn make(bytes: []align(4) u8, offset: usize) View {
        \\    return View{ .word = @ptrCast(
    ;
    const tail =
        \\    ), .bytes = bytes };
        \\}
        \\export fn start() u8 {
        \\    var bytes: [8]u8 align(4) = @splat(0);
        \\    const view = make(&bytes, 4);
        \\    view.word.* = 35;
        \\    return @intCast(view.bias + view.bytes[4]);
        \\}
    ;
    try tests.checkSource(&s, head ++ "@alignCast(&bytes[offset])" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "&bytes[offset]" ++ tail, "start"));
}

test "a pointer receiver updates indexed many-pointer fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Buffer = struct {
        \\    const Word = usize;
        \\    items: [*]
    ;
    const body =
        \\    fn fill(self: *const Buffer, n: usize, mask: usize) void {
        \\        self.items[n - 1] |= ~mask;
        \\    }
        \\};
        \\export fn start() usize {
        \\    var data = [_]usize{ 7, 2, 9 };
        \\    const b = Buffer{ .items = &data };
        \\    b.fill(2, ~@as(usize, 40));
        \\    return data[1];
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "Word," ++ body, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "const Word," ++ body, "start"));
}

test "a many pointer defaults to a sibling array view" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Buffer = struct {
        \\    const Word = usize;
        \\    length: usize = 0,
        \\    items: [*]Word = empty,
        \\    const data = [_]Word{ 13, 42, undefined };
        \\    const empty =
    ;
    const body =
        \\    fn reset(self: *Buffer) void { self.items = empty; }
        \\};
        \\export fn start() usize {
        \\    var b = Buffer{};
        \\    const first = b.items[0];
        \\    b.items = undefined;
        \\    b.reset();
        \\    return first + b.items[0];
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "@constCast(data[1..2]);" ++ body, "start", 84);
    try tests.checkSource(&s, prefix ++ "@constCast(data[0..2]);" ++ body, "start", 26);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "data[0..2];" ++ body, "start"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "@constCast(data[0..4]);" ++ body, "start"));
    try tests.checkSource(&s,
        \\const Buffer = struct {
        \\    items: [*]u16 = @constCast(data[1..]),
        \\    const data = [_]u16{ 9, 41 };
        \\};
        \\export fn start() u16 { const b = Buffer{}; return b.items[0]; }
    , "start", 41);
}

test "a value receiver copies a many pointer independently of its default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Buffer = struct {
        \\    const Word = usize;
        \\    const data = [_]Word{ 0, undefined };
        \\    const empty = @constCast(data[1..2]);
        \\    items: [*]Word =
    ;
    const body =
        \\    n: usize,
        \\    fn read(b: Buffer) usize { return b.n; }
        \\};
        \\export fn start() usize {
        \\    var b: Buffer = undefined;
        \\    b.n = 42;
        \\    return b.read();
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "empty," ++ body, "start", 42);
    try tests.checkSource(&s, prefix ++ "undefined," ++
        \\    n: usize,
        \\    fn read(b: Buffer) usize { return b.n + b.items[1]; }
        \\};
        \\export fn start() usize {
        \\    var words = [_]usize{ 9, 34 };
        \\    const b = Buffer{ .items = &words, .n = 8 };
        \\    return b.read();
        \\}
    , "start", 42);
}

test "generic borrow of an integer call result evaluates the call once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn next(n: *u32) u32 {
        \\    n.* += 1;
        \\    return n.* + 300;
        \\}
        \\fn read(ptr: anytype) u32 { return ptr.*; }
        \\export fn start() u32 {
        \\    var n: u32 = 6;
        \\    const result = read(&next(&n));
        \\    return result * 10 + n;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 3077);
}

fn expectPointerUnderflow(s: *Session, comptime prefix: []const u8, comptime suffix: [:0]const u8) !void {
    try testing.expectError(error.OutOfBounds, s.begin(prefix ++ suffix, "start"));
    const d = s.diagnostic.?;
    try testing.expect(d.reason == .pointer_underflow);
    try testing.expectEqual(prefix.len + 1, d.location.column);
    try testing.expectEqual(1, d.notes.len);
    try testing.expectEqual(d.location, d.notes[0].location);
    try testing.expectEqualStrings("resulting pointer exceeds bounds of containing value which may trigger overflow", d.notes[0].message);
}

test "constant pointer subtraction cannot precede the containing value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "export fn start() u32 { const x: u32 = 123; const p: [*]const u32 = @ptrCast(&x); ";
    try expectPointerUnderflow(&s, head ++ "_ = p ", "- 1; return x; }");
    try expectPointerUnderflow(&s, head ++ "_ = p + 1 ", "- 2; return x; }");
    try tests.checkSource(&s, head ++ "return @intFromBool(p - 0 == p); }", "start", 1);
    try tests.checkSource(&s, head ++ "return @intFromBool(p + 1 - 1 == p); }", "start", 1);
    try tests.checkSource(&s, head ++ "return @intFromBool(p + 2 - 1 == p + 1); }", "start", 1);
    try tests.checkSource(&s, head ++ "return (p + 1 - 1)[0]; }", "start", 123);
    try tests.checkSource(&s,
        \\fn read(p: [*]const u32) u32 { return (p - 1)[0]; }
        \\export fn start() u32 { var a = [_]u32{42,13}; return read(a[1..].ptr); }
    , "start", 42);
}

test "constant parent recovery cannot precede the containing value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "export fn start() u32 { const S = extern struct { x: u32, y: u32 }; ";
    try expectPointerUnderflow(&s, head ++ "const y: u32 = 123; const p: *const S = @fieldParentPtr(\"y\", ", "&y); _ = p; return y; }");
    try tests.checkSource(&s, head ++ "const y: u32 = 123; const p: *const S = @fieldParentPtr(\"x\", &y); _ = p; return y; }", "start", 123);
    try tests.checkSource(&s, head ++ "const a = S{ .x = 7, .y = 3 }; const p: *const S = @fieldParentPtr(\"y\", &a.y); return p.x; }", "start", 7);
}

test "comptime parent recovery keeps nominal field identity through a pointer binding" {
    const head =
        \\const Pair = struct { a: i32, b: i32 };
        \\const pair = Pair{ .a = 9, .b = 31 };
        \\comptime {
        \\    const member = &pair.b;
        \\    const parent: *const Pair = @fieldParentPtr(
    ;
    const tail =
        \\ , member);
        \\    if (parent.a != 9) @compileError("wrong owner");
        \\}
        \\export fn start() u8 { return 7; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "\"b\"" ++ tail, "start", 7);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "\"a\"" ++ tail, "start"));
    const d = s.diagnostic.?;
    try testing.expectStringStartsWith(d.reason.lowering, "field 'a' has index '0' but pointer value is index '1'");
    try testing.expectEqualStrings("struct declared here", d.notes[0].message);
}

test "comptime parent recovery inverts nested zero-byte projections one field at a time" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Root = struct { tag: u8, child: struct { a: void = {}, b: void = {} } = .{} };
        \\fn read() u8 {
        \\    const root = Root{ .tag = 43 };
        \\    const leaf = &root.child.b;
        \\    const child: @TypeOf(&root.child) = @fieldParentPtr(
    ;
    const tail =
        \\ , leaf);
        \\    const owner: *const Root = @fieldParentPtr("child", child);
        \\    return owner.tag;
        \\}
        \\export fn start() u8 { return comptime read(); }
    ;
    try tests.checkSource(&s, head ++ "\"b\"" ++ tail, "start", 43);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "\"a\"" ++ tail, "start"));
    try testing.expectStringStartsWith(s.diagnostic.?.reason.lowering, "field 'a' has index '0' but pointer value is index '1'");
}

test "reflecting a lazy pointer field requires a defined child type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "export fn start() u8 { comptime var T: type = undefined; _ = &T; ";
    const decl = "const S = struct { x: *T }; ";
    const body = "_ = @typeInfo(S); return 7; }";
    try testing.expectError(error.Uninitialized, s.begin(head ++ decl ++ body, "start"));
    try testing.expectEqual((head ++ "const S = struct { x: *").len + 1, s.diagnostic.?.location.column);
    try testing.expectError(error.Uninitialized, s.begin(head ++ decl ++ "T = u32; " ++ body, "start"));
    try testing.expectError(error.Uninitialized, s.begin(head ++ decl ++ "_ = @sizeOf(S); return 7; }", "start"));
    try tests.checkSource(&s, head ++ "T = u32; " ++ decl ++ body, "start", 7);
    try tests.checkSource(&s, head ++ decl ++ "_ = S; return 7; }", "start", 7);
}

test "the address of a pointer parameter names a stable slot holding the pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Footer = struct { value: usize };
        \\fn addr(p: *Footer) u8 {
        \\    const a = @intFromPtr(&p);
        \\    if (a == @intFromPtr(p)) return 1;
        \\    if (a != @intFromPtr(&p)) return 2;
        \\    const q: *const usize = @ptrFromInt(a);
        \\    return if (q.* == @intFromPtr(p)) 42 else 3;
        \\}
        \\export fn start() u8 {
        \\    var x: Footer = .{ .value = 4 };
        \\    return addr(&x);
        \\}
    , "start", 42);
}

test "an empty list initializer leaves its many pointer undefined without borrowing storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const List = struct {
        \\    bytes: [*]u8,
        \\    len: usize,
        \\    const empty: List = .{ .bytes = undefined, .len = 0 };
        \\};
        \\const State = struct { list: List, n: usize };
        \\fn init(n: usize) State {
        \\    return .{ .list = .empty, .n = n };
        \\}
        \\export fn start() u8 {
        \\    const state = init(42);
        \\    if (state.list.len != 0 or state.n != 42) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "forwarding a pointer slice through anytype preserves the table alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn inner(items: anytype) error{Full}!@TypeOf(items) { return items; }
        \\fn outer(items: anytype) error{Full}!@TypeOf(items) { return inner(items); }
        \\var first: i32 = 13;
        \\var second: i32 = 29;
        \\export fn start() u8 {
        \\    var table: [2]*i32 align(64) = undefined;
        \\    const slots: []align(64) *i32 = &table;
        \\    slots[0] = &first;
        \\    slots[1] = &second;
        \\    const result: []align(64) *i32 = outer(slots) catch return 1;
        \\    if (@intFromPtr(result.ptr) % 64 != 0 or result[0] != &first) return 2;
        \\    return @intCast(result[0].* + result[1].*);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "a wrapped allocator lends its buffer but not its handle to a pointer table" {
    const root_head =
        \\const mem = @import("std").mem;
        \\const A = mem.Allocator;
        \\var bytes: [8]usize = undefined;
        \\var saved: usize = 0;
        \\fn take(ctx: *anyopaque, n: usize, a: u8, ra: usize) ?[*]u8 {
        \\    _ = a; _ = ra;
    ;
    const root_tail =
        \\    const p: [*]u8 = @ptrCast(&bytes);
        \\    if (n == 16) return p;
        \\    const q: [*]u8 = @ptrCast(&bytes[5]);
        \\    return q;
        \\}
        \\fn use(base: A) !u8 {
        \\    var wrapper = mem.wrap(base);
        \\    const h = wrapper.handle();
        \\    var items = try h.table();
        \\    for (items) |*item| {
        \\        item.* = try h.create();
        \\        item.*.* = 42;
        \\    }
        \\    items = try h.refresh(items);
        \\    return items[0].*;
        \\}
        \\export fn start() u8 {
        \\    var pool: u8 = 0;
        \\    return use(.{ .ptr = &pool, .vtable = &.{ .alloc = take } }) catch 0;
        \\}
    ;
    const wrapper =
        \\pub const Allocator = @import("mem/Allocator.zig");
        \\const Wrapper = struct {
        \\    inner: Allocator,
        \\    pub fn handle(self: *Wrapper) Allocator { return .{ .ptr = self, .vtable = &.{ .alloc = take } }; }
        \\    fn take(ctx: *anyopaque, n: usize, a: u8, ra: usize) ?[*]u8 {
        \\        const w: *Wrapper = @ptrCast(@alignCast(ctx));
        \\        return w.inner.vtable.alloc(w.inner.ptr, n, a, ra);
        \\    }
        \\};
    ;
    const allocator =
        \\const A = @This();
        \\ptr: *anyopaque,
        \\vtable: *const VTable,
        \\pub const VTable = struct { alloc: *const fn (*anyopaque, usize, u8, usize) ?[*]u8 };
        \\pub fn table(a: A) error{Full}![]*u8 {
        \\    const raw = a.vtable.alloc(a.ptr, 16, 3, 0) orelse return error.Full;
        \\    const p: [*]*u8 = @ptrCast(@alignCast(raw));
        \\    return p[0..1];
        \\}
        \\pub fn create(a: A) error{Full}!*u8 {
        \\    const p = a.vtable.alloc(a.ptr, 1, 0, 0) orelse return error.Full;
        \\    return @ptrCast(p);
        \\}
        \\pub inline fn refresh(a: A, items: anytype) error{Full}!@TypeOf(items) {
        \\    if (items.len == 0) return a.table();
        \\    return items;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root_head ++ "_ = ctx;" ++ root_tail },
        .{ .path = "std:std.zig", .bytes = "pub const mem = @import(\"mem.zig\");" },
        .{ .path = "std:mem.zig", .bytes = wrapper },
        .{ .path = "std:mem/Allocator.zig", .bytes = allocator },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "", "inline " }) |modifier| {
        files[2].bytes = wrapper ++ "\npub " ++ modifier ++ "fn wrap(a: Allocator) Wrapper { return .{ .inner = a }; }";
        files[0].bytes = root_head ++ "_ = ctx;" ++ root_tail;
        try tests.checkFiles(&s, &files, "start", 42);
        files[0].bytes = root_head ++ "saved = @intFromPtr(ctx);" ++ root_tail;
        try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
    }

    // Unlike the validation wrapper, a failing allocator keeps counters
    // alongside the child handle. Its child may still publish a pointer.
    files[1].bytes = "pub const mem = @import(\"testing/FailingAllocator.zig\");";
    files[2] = .{ .path = "std:testing/FailingAllocator.zig", .bytes =
        \\pub const Allocator = @import("../mem/Allocator.zig");
        \\const Wrapper = @This();
        \\count: usize,
        \\inner: Allocator,
        \\pub fn wrap(a: Allocator) Wrapper { return .{ .count = 0, .inner = a }; }
        \\pub fn handle(self: *Wrapper) Allocator { return .{ .ptr = self, .vtable = &.{ .alloc = take } }; }
        \\fn take(ctx: *anyopaque, n: usize, a: u8, ra: usize) ?[*]u8 {
        \\    const w: *Wrapper = @ptrCast(@alignCast(ctx));
        \\    w.count += 1;
        \\    return w.inner.vtable.alloc(w.inner.ptr, n, a, ra);
        \\}
    };
    files[0].bytes = root_head ++ "_ = ctx;" ++ root_tail;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root_head ++ "saved = @intFromPtr(ctx);" ++ root_tail;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "a local pointer table follows its allocation through a wrapper edit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const setup =
        \\const A = @import("std").A;
        \\const Pool = struct {
        \\    bytes: []u8,
        \\    fn take(ctx: *anyopaque, n: usize, alignment: u8, ra: usize) ?[*]u8 {
        \\        _ = n; _ = alignment; _ = ra;
        \\        const self: *Pool = @ptrCast(@alignCast(ctx));
        \\        return self.bytes.ptr;
        \\    }
        \\    fn handle(self: *Pool) A {
        \\        return .{ .ptr = self, .vtable = &.{ .alloc = take, .other = take } };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var space: [16]u8 align(8) = undefined;
        \\    var pool = Pool{ .bytes = &space };
    ;
    const root = setup ++
        \\    const items = pool.handle().table(?[*:0]const u8) catch return 1;
        \\    var buf = [_]u8{42, 0};
        \\    items[1] = buf[0..1 :0].ptr;
        \\    return items[1].?[0];
        \\}
    ;
    const head =
        \\const Self = @This();
        \\ptr: *anyopaque,
        \\vtable: *const VTable,
        \\const VTable = struct {
        \\    alloc: *const fn (*anyopaque, usize, u8, usize) ?[*]u8,
        \\    other: *const fn (*anyopaque, usize, u8, usize) ?[*]u8,
        \\};
        \\pub fn table(a: Self, comptime T: type) error{Full}![]T { return a.make(T); }
        \\fn make(a: Self, comptime T: type) error{Full}![]T {
        \\    const p = a.vtable.
    ;
    const tail =
        \\(a.ptr, 16, 3, 0) orelse return error.Full;
        \\    @memset(p[0..16], undefined);
        \\    const q: [*]align(8) T = @ptrCast(@alignCast(p));
        \\    return q[0..2];
        \\}
    ;
    const allocation = head ++ "alloc" ++ tail;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "std:std.zig", .bytes = "pub const A = @import(\"mem/Allocator.zig\");" },
        .{ .path = "std:mem/Allocator.zig", .bytes = allocation },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = head ++ "other" ++ tail;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
    files[2].bytes = allocation;
    try tests.checkFiles(&s, &files, "start", 42);
    const table =
        \\    var items = pool.handle().table(?[*:0]const u8) catch return 1;
    ;
    const loop =
        \\    for (items) |*item| {
        \\        item.* = buf[0..1 :0].ptr;
        \\    }
    ;
    files[0].bytes = setup ++ "var buf = [_]u8{42, 0};" ++ table ++ loop ++ "items = items[1..]; return items[0].?[0]; }";
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = head ++ "other" ++ tail;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
    files[2].bytes = allocation;
    files[0].bytes = setup ++ table ++
        \\    items[1] = null;
        \\    items = items[1..];
        \\    for (items) |*item| { item.* = "ok"; }
        \\    return if (items[0] == null) 1 else items[0].?[1];
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 'k');
}

test "returning a method's success slice checks which storage survived the call" {
    const head =
        \\export fn start() u8 {
        \\    var dst = [_]u8{ 17, 8 };
        \\    const result = transform(&dst) catch return 1;
        \\    if (result.ptr != dst[0..].ptr) return 2;
        \\    return result[0];
        \\}
        \\fn transform(dst: []u8) ![]u8 {
        \\    var tmp = [_]u8{ 9, 42 };
        \\    const view = View{ .bytes = &tmp };
        \\    const formatted = try view.render(dst);
        \\    return formatted;
        \\}
        \\const View = struct {
        \\    bytes: []u8,
        \\    fn render(view: View, dst: []u8) error{Empty}![]u8 {
        \\        if (view.bytes.len == 0) return error.Empty;
        \\        dst[0] = view.bytes[1];
        \\        return
    ;
    const tail = "; } };";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ " dst" ++ tail, "start", 42);
    inline for (.{ " view.bytes", " view.bytes[1..]" }) |local| {
        const escape = head ++ local ++ tail;
        try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    try tests.checkSource(&s, head ++ " dst[0..1]" ++ tail, "start", 42);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "an inline caller checks the storage of a method's success slice" {
    const head =
        \\export fn start() u8 {
        \\    var dst = [_]u8{ 17, 8 };
        \\    const result = outer(&dst) catch return 1;
        \\    return result[0];
        \\}
        \\fn outer(dst: []u8) ![]u8 {
        \\    return transform(dst);
        \\}
        \\inline fn transform(dst: []u8) ![]u8 {
        \\    var tmp = [_]u8{ 9, 42 };
        \\    const view = View{ .bytes = &tmp };
        \\    const formatted = try view.render(dst);
        \\    return formatted;
        \\}
        \\const View = struct {
        \\    bytes: []u8,
        \\    fn render(view: View, dst: []u8) error{Empty}![]u8 {
        \\        if (view.bytes.len == 0) return error.Empty;
        \\        dst[0] = view.bytes[1];
        \\        return
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ " dst; } };", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ " view.bytes; } };", "start"));
}

test "an expanded call rechecks an arena handle store on replay" {
    const root =
        \\const std = @import("std");
        \\const Handle = struct { ptr: ?*anyopaque };
        \\const Reader = struct { bytes: []u8, prefix: [2]u8 };
        \\const Result = struct { bytes: []const u8, count: u8 };
        \\var saved: usize = 0;
        \\export fn start() u8 {
        \\    var arena = std.Arena{};
        \\    var buf = [_]u8{ 7, 19 };
        \\    var reader = makeReader(&buf);
        \\    put(arena.allocator());
        \\    const r = parse(.{ .ptr = null }, &reader) catch return 1;
        \\    return r.bytes[1] + r.count;
        \\}
        \\fn makeReader(bytes: []u8) Reader {
        \\    return .{ .bytes = bytes, .prefix = .{ 5, 16 } };
        \\}
        \\inline fn parse(h: Handle, reader: *Reader) error{Busy}!Result {
        \\    if (h.ptr != null) return error.Busy;
        \\    return .{ .bytes = view(reader), .count = reader.bytes[0] + reader.prefix[1] };
        \\}
        \\fn view(r: *Reader) []const u8 { return r.bytes; }
        \\fn put(a: std.A) void {
        \\    const slot: *usize = @ptrCast(@alignCast(a.make()));
        \\    slot.* = @intFromPtr(a.ptr);
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "}" },
        .{ .path = "std:std.zig", .bytes =
        \\pub const A = @import("mem/Allocator.zig");
        \\pub const Arena = @import("heap/ArenaAllocator.zig");
        },
        .{ .path = "std:heap/ArenaAllocator.zig", .bytes =
        \\const A = @import("../mem/Allocator.zig");
        \\space: [8]u8 align(8) = undefined,
        \\pub fn allocator(self: *@This()) A {
        \\    return .{ .ptr = self, .vtable = &.{ .alloc = take } };
        \\}
        \\fn take(ctx: *anyopaque, n: usize, alignment: u8, ra: usize) ?[*]u8 {
        \\    _ = n; _ = alignment; _ = ra;
        \\    const self: *@This() = @ptrCast(@alignCast(ctx));
        \\    return &self.space;
        \\}
        },
        .{ .path = "std:mem/Allocator.zig", .bytes =
        \\ptr: *anyopaque,
        \\vtable: *const VTable,
        \\const VTable = struct { alloc: *const fn (*anyopaque, usize, u8, usize) ?[*]u8 };
        \\pub fn make(a: @This()) [*]u8 {
        \\    return a.vtable.alloc(a.ptr, 8, 3, 0) orelse unreachable;
        \\}
        },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    for ([_][:0]const u8{
        root ++ "saved = @intFromPtr(a.ptr); }",
        root ++ "saved = @intFromPtr(slot); }",
    }) |escape| {
        files[0].bytes = escape;
        try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.beginFiles(&files, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    files[0].bytes = root ++ "slot.* = 0; }";
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expect(s.committed.?.reused > 0);
}

test "a fixed prefix of a fallible slice retains its backing lifetime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Handle = struct { ptr: *anyopaque };
        \\fn prefix(bytes: []const u8) error{Bad}!*const [2]u8 {
        \\    var n: u32 = 7;
        \\    const data = try select(.{ .ptr = &n }, bytes);
        \\    return data[0..2];
        \\}
        \\export fn start() u8 { return (prefix("a*b") catch return 1)[1]; }
        \\fn select(h: Handle, bytes: []const u8) error{Bad}![]const u8 {
    ;
    const safe = source ++ "_ = h; return bytes; }";
    try tests.checkSource(&s, safe, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "_ = bytes; const p: [*]const u8 = @ptrCast(h.ptr); return p[0..2]; }", "start"));
    try tests.checkSource(&s, safe, "start", 42);
}

test "local handle and external slice backing have distinct lifetimes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Handle = struct { ptr: *anyopaque };
        \\const Owner = struct {
        \\    child: Handle,
        \\    ready: u8,
        \\    fn handle(self: *Owner) Handle { return .{ .ptr = self }; }
        \\};
        \\const Section = struct { bytes: []const u8 };
        \\fn load(child: Handle, bytes: []const u8) Section {
        \\    var owner = Owner{ .child = child, .ready = 1 };
        \\    const s = inner(owner.handle(), bytes) catch unreachable;
        \\    return .{ .bytes = s.bytes };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 23;
        \\    return load(.{ .ptr = &n }, "*").bytes[0];
        \\}
        \\fn inner(h: Handle, bytes: []const u8) error{Bad}!Section {
        \\    return .{ .bytes = try select(bytes, h) };
        \\}
        \\fn select(bytes: []const u8, h: Handle) error{Bad}![]const u8 {
    ;
    try tests.checkSource(&s, source ++
        \\    const owner: *Owner = @ptrCast(@alignCast(h.ptr));
        \\    if (owner.ready == 0) return error.Bad;
        \\    return bytes;
        \\}
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "_ = bytes; const p: [*]const u8 = @ptrCast(h.ptr); return p[0..1]; }", "start"));
    try testing.expectEqual(10, s.diagnostic.?.location.line);
}

const handle_types =
    \\const Handle = struct { ptr: *anyopaque, ops: *const Ops };
    \\const Ops = struct { read: *const fn (*anyopaque) u8 };
    \\const Owner = struct {
    \\    child: Handle,
    \\    ready: u8,
    \\    fn handle(self: *Owner) Handle { return .{ .ptr = self, .ops = &.{ .read = read } }; }
    \\};
    \\const Section = struct { bytes: []const u8 };
    \\
;

test "test roots check earlier handle calls before borrowing a callback context" {
    const source = handle_types ++
        \\test {
        \\    var n: u8 = 1;
        \\    var owner = Owner{ .child = .{ .ptr = &n, .ops = &.{ .read = read } }, .ready = 21 };
        \\    const h = owner.handle();
        \\    try before(h);
        \\    const section = try load(h);
        \\    if (section.bytes[0] != 42) return error.Bad;
        \\}
        \\fn load(h: Handle) error{Bad}!Section {
        \\    if (h.ops.read(h.ptr) != 42) return error.Bad;
        \\    return .{ .bytes = "*" };
        \\}
        \\fn read(p: *anyopaque) u8 {
        \\    const owner: *Owner = @ptrCast(@alignCast(p));
        \\    return check(owner.ready << 1) catch 0;
        \\}
        \\fn check(n: u8) error{Bad}!u8 { if (n == 0) return error.Bad; return n; }
        \\var saved: []const u8 = "";
        \\fn before(h: Handle) error{Bad}!void {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(source ++ "if (h.ops.read(h.ptr) == 0) return error.Bad; }"));
    try s.generate();
    testing.allocator.free(try s.finish());
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.UnsupportedBody, s.supply(source ++ "const p: [*]const u8 = @ptrCast(h.ptr); saved = p[0..1]; }"));
}

const local_handle = handle_types ++
    \\fn load(child: Handle, bytes: []const u8) Section {
    \\    var owner = Owner{ .child = child, .ready = 1 };
    \\    const s = inner(owner.handle(), bytes) catch unreachable;
    \\    return .{ .bytes = s.bytes };
    \\}
    \\export fn start() u8 {
    \\    var n: u8 = 23;
    \\    return load(.{ .ptr = &n, .ops = &.{ .read = read } }, "*").bytes[0];
    \\}
    \\fn inner(h: Handle, bytes: []const u8) error{Bad}!Section {
;

test "a parser can copy a local handle but cannot publish its context" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source = local_handle ++
        \\    var parser = Parser{ .handle = h, .bytes = bytes };
        \\    return consume(&parser);
        \\}
        \\const Parser = struct { handle: Handle, bytes: []const u8 };
        \\fn read(p: *anyopaque) u8 {
        \\    const owner: *Owner = @ptrCast(@alignCast(p));
        \\    return owner.ready;
        \\}
        \\var saved: []const u8 = "";
        \\fn consume(p: *Parser) error{Bad}!Section {
        \\    if (p.handle.ops.read(p.handle.ptr) == 0) return error.Bad;
    ;
    const reader = source ++ "return .{ .bytes = p.bytes }; }";
    try tests.checkSource(&s, reader, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++
        \\    const raw: [*]const u8 = @ptrCast(p.handle.ptr);
        \\    return .{ .bytes = raw[0..1] };
        \\}
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(source ++
        \\    const raw: [*]const u8 = @ptrCast(p.handle.ptr);
        \\    saved = raw[0..1];
        \\    return .{ .bytes = p.bytes };
        \\}
    , "start"));
    try tests.checkSource(&s, reader, "start", 42);
}

test "a forwarded handle rechecks the callback before lending its local context" {
    const source = local_handle ++
        \\    if (dispatch(1, h) == 0) return error.Bad;
        \\    return .{ .bytes = bytes };
        \\}
        \\fn dispatch(n: u8, h: Handle) u8 { return n * h.ops.read(h.ptr); }
        \\var saved: []const u8 = "";
        \\fn read(p: *anyopaque) u8 {
    ;
    const reader = source ++
        \\    const owner: *Owner = @ptrCast(@alignCast(p));
        \\    return owner.ready;
        \\}
    ;
    const publisher = source ++
        \\    const raw: [*]const u8 = @ptrCast(p);
        \\    saved = raw[0..1];
        \\    return 1;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, reader, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(publisher, "start"));
    try testing.expectEqual(11, s.diagnostic.?.location.line);
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(publisher, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, reader, "start", 42);
}

test "a reused local handle checks earlier calls before resolving its callback" {
    const source =
        \\const Ops = struct { read: *const fn (*anyopaque) u8 };
        \\const Handle = struct { ptr: *anyopaque, ops: *const Ops };
        \\const Owner = struct {
        \\    child: Handle,
        \\    n: u8,
        \\    fn handle(self: *Owner) Handle { return .{ .ptr = self, .ops = &.{ .read = read } }; }
        \\};
        \\const Section = struct { bytes: []const u8 };
        \\export fn start() u8 {
        \\    var n: u8 = 23;
        \\    return run(.{ .ptr = &n, .ops = &.{ .read = read } });
        \\}
        \\fn run(child: Handle) u8 {
        \\    var owner = Owner{ .child = child, .n = 42 };
        \\    const h = owner.handle();
        \\    if (before(1, h) == 0) return 0;
        \\    const s = load(h) catch return 1;
        \\    return s.bytes[0];
        \\}
        \\fn load(h: Handle) error{Bad}!Section {
        \\    if (h.ops.read(h.ptr) != 42) return error.Bad;
        \\    return .{ .bytes = "*" };
        \\}
        \\fn read(p: *anyopaque) u8 {
        \\    const owner: *Owner = @ptrCast(@alignCast(p));
        \\    return owner.n;
        \\}
        \\var saved: []const u8 = "";
        \\fn before(n: u8, h: Handle) u8 {
    ;
    const reader = source ++ "return n * h.ops.read(h.ptr); }";
    const publisher = source ++ "const p: [*]const u8 = @ptrCast(h.ptr); saved = p[0..1]; return n; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, reader, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(publisher, "start"));
    try testing.expectEqual(17, s.diagnostic.?.location.line);
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(publisher, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, reader, "start", 42);
}

test "a callback can save the input bytes but not the local cursor address across edits" {
    const source =
        \\const Ops = struct { next: *const fn (*Cursor, *Row) u8 };
        \\const Cursor = struct { ops: *const Ops, bytes: []const u8, pos: usize };
        \\const Row = struct { source: ?*Cursor, bytes: []const u8 };
        \\fn init(bytes: []const u8) Cursor {
        \\    return .{ .ops = &.{ .next = next }, .bytes = bytes, .pos = 0 };
        \\}
        \\fn run(bytes: []const u8, row: *Row) u8 {
        \\    var c = init(bytes);
        \\    return read(&c, row);
        \\}
        \\export fn start() u8 {
        \\    var row: Row = undefined;
        \\    const value = run("*", &row);
        \\    if (row.bytes[0] != value) return 0;
        \\    return value;
        \\}
        \\fn read(c: *Cursor, row: *Row) u8 {
    ;
    const dispatch = source ++
        \\    return c.ops.next(c, row);
        \\}
        \\fn next(c: *Cursor, row: *Row) u8 {
    ;
    const reader = dispatch ++
        \\    row.bytes = c.bytes;
        \\    c.pos += 1;
        \\    return c.bytes[c.pos - 1];
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, reader, "start", 42);
    // Publish a reused caller and dispatcher before changing the callback.
    // Their proof and both edge lists must survive the old arena.
    try tests.checkSource(&s, dispatch ++ "row.bytes = c.bytes; return c.bytes[0]; }", "start", 42);
    try testing.expect(s.committed.?.reused >= 2);
    const publish = "row.source = c; return 1; }";
    try testing.expectError(error.UnsupportedBody, s.begin(dispatch ++ publish, "start"));
    try testing.expectEqual(9, s.diagnostic.?.location.line);
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(dispatch ++ publish, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, reader, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ publish ++ "fn next(_: *Cursor, _: *Row) u8 { return 1; }", "start"));
    try testing.expectEqual(9, s.diagnostic.?.location.line);
    try tests.checkSource(&s, reader, "start", 42);
}

test "a fallible writer forwards only the local handle beside another context" {
    const source =
        \\const Handle = struct { ptr: *anyopaque, ops: *const Ops };
        \\const Ops = struct { read: *const fn (*anyopaque) u8 };
        \\const Owner = struct {
        \\    child: Handle,
        \\    ready: u8,
        \\    fn handle(self: *Owner) Handle { return .{ .ptr = self, .ops = &.{ .read = read } }; }
        \\};
        \\const Output = struct { value: u8 };
        \\fn load(child: Handle) u8 {
        \\    var owner = Owner{ .child = child, .ready = 213 };
        \\    var out = Output{ .value = 0 };
        \\    fill(child, owner.handle(), &out) catch unreachable;
        \\    return out.value;
        \\}
        \\var n: u8 = 23;
        \\export fn start() u8 {
        \\    return load(.{ .ptr = &n, .ops = &.{ .read = read } });
        \\}
        \\fn read(p: *anyopaque) u8 {
        \\    const owner: *Owner = @ptrCast(@alignCast(p));
        \\    return owner.ready;
        \\}
        \\fn fill(other: Handle, h: Handle, out: *Output) error{Bad}!void {
        \\    try write(h, other, out);
        \\}
        \\var saved: usize = 0;
        \\fn write(h: Handle, other: Handle, out: *Output) error{Bad}!void {
        \\    out.value = ~h.ops.read(h.ptr);
    ;
    const safe = source ++ "saved = @intFromPtr(other.ptr); }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, safe, "start", 42);
    for ([_][:0]const u8{
        source ++ "_ = other; saved = ~@intFromPtr(h.ptr); }",
        source ++ "_ = other; saved = @intFromPtr(out); }",
    }) |retaining| {
        try testing.expectError(error.UnsupportedBody, s.begin(retaining, "start"));
        try testing.expectEqual(12, s.diagnostic.?.location.line);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(retaining, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
        try tests.checkSource(&s, safe, "start", 42);
    }
}

test "a nested default callback table resolves methods in the declaring record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ops = struct { get: *const fn (*Child) u8 };
        \\const Child = struct { ops: *const Ops, n: u8 };
        \\const Parent = struct {
        \\    n: u8,
        \\    child: Child = .{ .n = 42, .ops = &.{ .get = get } },
        \\    fn get(c: *Child) u8 { return c.n; }
        \\};
        \\fn init() Parent { return .{ .n = 1 }; }
        \\export fn start() u8 { var p = init(); return p.child.ops.get(&p.child); }
    , "start", 42);
}

test "a private copy checks the constructor and helpers reached through its embedded receiver" {
    const head = local_handle ++
        \\    return .{ .bytes = try use(h, bytes) };
        \\}
        \\fn read(p: *anyopaque) u8 {
        \\    const owner: *Owner = @ptrCast(@alignCast(p));
        \\    return owner.ready;
        \\}
        \\const Methods = struct { drain: *const fn (*Child) u8 };
        \\const Child = struct { methods: *const Methods, n: usize };
        \\const Buffer = struct { h: Handle, child: Child };
        \\fn create(h: Handle, n: usize) error{Bad}!Buffer {
    ;
    const setup =
        \\    return .{ .h = h, .child = .{ .methods = &.{ .drain = drain }, .n = n } };
        \\}
        \\fn use(h: Handle, bytes: []const u8) error{Bad}![]const u8 {
        \\    var buf = try create(h, 1);
    ;
    const run =
        \\    if (relay(&buf.child) == 0) return error.Bad;
        \\    return bytes;
        \\}
        \\fn relay(c: *Child) u8 { return c.methods.drain(c) * @as(u8, @intCast(c.n)); }
        \\fn drain(c: *Child) u8 {
        \\    const buf: *Buffer = @fieldParentPtr("child", c);
        \\    return consume(buf);
        \\}
        \\var saved: []const u8 = "";
        \\fn consume(buf: *Buffer) u8 {
    ;
    const body = setup ++ run;
    const tail = "return buf.h.ops.read(buf.h.ptr); }";
    const reader = head ++ body ++ tail;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, reader, "start", 42);
    inline for (.{
        head ++ "const p: [*]const u8 = @ptrCast(h.ptr); saved = p[0..1];" ++ body ++ tail,
        head ++ body ++ "const p: [*]const u8 = @ptrCast(buf.h.ptr); saved = p[0..1];" ++ tail,
        head ++ setup ++ "buf.child.methods = &.{ .drain = escape };" ++ run ++ tail ++
            \\fn escape(c: *Child) u8 {
            \\    const buf: *Buffer = @fieldParentPtr("child", c);
            \\    const p: [*]const u8 = @ptrCast(buf.h.ptr);
            \\    saved = p[0..1];
            \\    return 1;
            \\}
        ,
    }) |edit| {
        try testing.expectError(error.UnsupportedBody, s.begin(edit, "start"));
        try testing.expectEqual(11, s.diagnostic.?.location.line);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(edit, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
        try tests.checkSource(&s, reader, "start", 42);
    }
}

test "local handle and external section bytes beside an inline array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Handle = struct { ptr: *anyopaque };
        \\const Table = struct { tag: [2]u8, bytes: []const u8 };
        \\fn load(bytes: []const u8) []const u8 {
        \\    var n: u8 = 1;
        \\    const h = Handle{ .ptr = &n };
        \\    var t = Table{ .tag = .{ 4, 9 }, .bytes = bytes };
        \\    return read(h, &t) catch unreachable;
        \\}
        \\export fn start() u8 { return load("*")[0]; }
        \\fn read(h: Handle, t: *Table) error{Bad}![]const u8 {
        \\    _ = h;
        \\    t.tag[t.bytes.len] = 42;
        \\    if (t.tag[1] != 42) return error.Bad;
    ;
    try tests.checkSource(&s, source ++ "return t.bytes; }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "return &t.tag; }", "start"));
}

test "pointer identities retain nested qualifiers across type functions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Ptr(comptime T: type) type { return *T; }
        \\export fn start() u8 {
        \\    if (Ptr(Ptr(i16)) != **i16) return 1;
        \\    if (Ptr(*const i16) == *const *i16) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "pointer identities include enum array sentinel and nominal element" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const E = enum { a, b, c };
        \\    const F = enum { a, b, c };
        \\    const T = @TypeOf([_:.b]E{});
        \\    if (T != [0:.b]E) return 1;
        \\    if (T == [0:.a]E or T == [0:.b]F or T == [0]E) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "pointer identities preserve volatile array element access and offset alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const p = @as(*align(16) const volatile [4]u32, @ptrFromInt(32));
        \\    if (@TypeOf(&p[2]) != *align(8) const volatile u32) return 1;
        \\    return @intCast(@intFromPtr(&p[3]));
        \\}
    , "start", 44);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var a = [3]u16{ 4, 9, 11 };
        \\    const p = @as(*volatile [3]u16, @ptrFromInt(@intFromPtr(&a)));
        \\    p[1] = 37;
        \\    return @intCast(p[0] + p[1] + a[2]);
        \\}
    , "start", 52);
    try testing.expectError(error.IndexOutOfBounds, s.begin("export fn start() u8 { const p = @as(*volatile [2]u32, @ptrFromInt(16)); return @intCast(@intFromPtr(&p[2])); }", "start"));
    try testing.expectError(error.OutOfRange, s.begin("export fn start() u8 { const p = @as(*volatile [2]u32, @ptrFromInt(18)); return @intCast(@intFromPtr(&p[0])); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { const p = @as(*const volatile [2]u32, @ptrFromInt(16)); p[0] = 1; return 0; }", "start"));
}

test "aggregate pointer parameter resolves its inline struct at runtime and comptime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: *const struct { field: u32 }) u32 { return p.field; }
        \\export fn start() u32 { return read(&.{ .field = 17 }) + comptime read(&.{ .field = 25 }); }
    , "start", 42);
}

test "aggregate pointer defaults preserve nested static identity without reading undefined storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn equal(a: anytype, b: anytype) u8 { return if (a == b) 21 else 1; }
        \\export fn start() u8 {
        \\    const N = struct {
        \\        const S = struct {
        \\            s: *S = &S.instance,
        \\            var instance: S = undefined;
        \\            var other: S = undefined;
        \\        };
        \\        fn check() u8 {
        \\            var foo: S = .{};
        \\            _ = &foo;
        \\            if (&S.other == foo.s) return 0;
        \\            return equal(&S.instance, foo.s);
        \\        }
        \\    };
        \\    return N.check() + comptime N.check();
        \\}
    , "start", 42);
}

test "aggregate pointer field survives type erasure and repeated comptime callback calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Wrapper(comptime T: type, comptime update: fn (T, u32) void) type {
        \\    return struct {
        \\        context: T,
        \\        const Self = @This();
        \\        inline fn erase(self: *const Self) Handle { return .{ .ctx = @ptrCast(&self.context), .call = invoke }; }
        \\        fn invoke(ctx: *const anyopaque, n: u32) void {
        \\            const ptr: *const T = @ptrCast(@alignCast(ctx));
        \\            update(ptr.*, n);
        \\        }
        \\    };
        \\}
        \\const Handle = struct {
        \\    ctx: *const anyopaque,
        \\    call: *const fn (*const anyopaque, u32) void,
        \\    fn apply(h: Handle, n: u32) void { h.call(h.ctx, n); }
        \\};
        \\const A = struct {
        \\    before: u32, value: u32,
        \\    const W = Wrapper(*u32, add);
        \\    fn add(p: *u32, n: u32) void { p.* += n; }
        \\    fn get(a: *A) W { return .{ .context = &a.value }; }
        \\};
        \\fn run() u32 {
        \\    var a: A = .{ .before = 7, .value = 35 };
        \\    const w = a.get();
        \\    w.erase().apply(2);
        \\    w.erase().apply(5);
        \\    return a.value;
        \\}
        \\export fn start() u32 { return comptime run(); }
    , "start", 42);
}

test "aggregate pointer fields keep initialization and lifetime checks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Box = struct { ptr: *u32 };
        \\fn run() u32 {
        \\    var n: u32 = undefined;
        \\    const box = Box{ .ptr = &n };
    ;
    const tail = " return box.ptr.*; } export fn start() u32 { return comptime run(); }";
    try tests.checkSource(&s, head ++ " box.ptr.* = 42;" ++ tail, "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn Wrapper(comptime T: type) type { return struct { ptr: T }; }
        \\const A = struct {
        \\    const W = Wrapper(*u32);
        \\    fn bad() W { var n: u32 = 41; return .{ .ptr = &n }; }
        \\};
        \\export fn start() u32 { const w = A.bad(); return w.ptr.*; }
    , "start"));
}

test "erasing a borrowed context to bytes keeps the view local across a call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const State = struct { n: usize, consume: *const fn ([]const u8) usize };
        \\var saved: []const u8 = "";
        \\export fn start() usize {
        \\    var state = State{ .n = 34, .consume = consume };
        \\    return run(&state);
        \\}
        \\fn run(state: *State) usize {
        \\    const Context = struct { state: *State };
        \\    const context: Context = .{ .state = state };
        \\    return state.n + state.consume(@ptrCast(&context));
        \\}
        \\fn consume(bytes: []const u8) usize {
    ;
    const safe = head ++ "saved = \"static\"; return bytes.len; }";
    try tests.checkSource(&s, safe, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = bytes; return bytes.len; }", "start"));
    try testing.expectEqual(10, s.diagnostic.?.location.line);
    try tests.checkSource(&s, safe, "start", 42);
}

test "erasing a local record address to optional userdata preserves its identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct { x: u64 };
        \\const Handle = struct { userdata: ?*anyopaque };
        \\export fn start() u8 {
        \\    var a = State{ .x = 1 };
        \\    var b = State{ .x = 1 };
        \\    const h = Handle{ .userdata = &a };
        \\    if (h.userdata == null) return 1;
        \\    if (h.userdata != @as(?*anyopaque, &a)) return 2;
        \\    if (h.userdata == @as(?*anyopaque, &b)) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "optional many pointers erase to opaque without losing null or access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: ?[*]const u8) u8 {
        \\    const ctx: ?*const anyopaque = p;
        \\    if (ctx == null) return 9;
        \\    const pair: *const [2]u8 = @ptrCast(ctx);
        \\    return pair[1];
        \\}
        \\export fn start() u8 { return read(null) + read(&[2]u8{ 5, 33 }); }
    , "start", 42);
    const head = "export fn start() usize { const p: ?[*]const u8 = null; const ctx: ";
    const tail = " = p; return @intFromPtr(ctx); }";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "?*anyopaque" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "?*align(4) const anyopaque" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "?*const u8" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn erase(p: ?[*]allowzero const u8) usize { const ctx: ?*const anyopaque = p; return @intFromPtr(ctx); }
        \\export fn start() usize { return erase(null); }
    , "start"));
    try tests.checkSource(&s,
        \\fn unwrap(p: ?[*]const u8) u8 {
        \\    const ctx: ?*const anyopaque = p;
        \\    const pair: *const [2]u8 = @ptrCast(ctx);
        \\    _ = pair;
        \\    return 1;
        \\}
        \\export fn start() u8 { return unwrap(null); }
    , "start", error.ReachedUnreachable);
}

test "a dereferenced record snapshots and restores rows with a computed bound" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const depth = 2;
        \\const Page = struct { rows: [depth + 1][3]u8, value: u8 };
        \\const Other = struct { rows: [depth + 1][3]u8, value: u8 };
        \\fn edit(p: *Page) u8 {
        \\    const saved = p.*;
        \\    p.value = 9;
        \\    p.rows[1][2] = 4;
        \\    const result = saved.value + p.value + saved.rows[1][2];
        \\    p.* =
    ;
    const tail =
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    var page = Page{ .rows = undefined, .value = 16 };
        \\    page.rows[1][2] = 7;
        \\    const n = edit(&page);
        \\    return n + page.value + page.rows[1][2];
        \\}
    ;
    try tests.checkSource(&s, head ++ "saved;" ++ tail, "start", 55);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "Other{ .rows = undefined, .value = saved.value };" ++ tail, "start"));
}

test "an inferred record snapshots the pointee before either local changes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct { x: u8, y: u8 };
        \\    var a: S = .{ .x = 7, .y = 11 };
        \\    const p = &a;
        \\    var b = p.*;
        \\    const q = &b;
        \\    q.x = 2;
        \\    p.y = 3;
        \\    return a.x + b.y + q.x;
        \\}
    , "start", 20);
}

test "comptime casts preserve function identity across declarations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn f() void {}
        \\fn g() void {}
        \\const addr = @as(*const u8, @ptrCast(&f));
        \\export fn start() u8 {
        \\    const other = @as(*const u8, @ptrCast(&g));
        \\    const same = @as(*const u8, @ptrCast(&f));
        \\    if (comptime addr != same) return 1;
        \\    if (comptime addr == other) return 2;
        \\    return 3;
        \\}
    , "start", 3);
}

test "a comptime tuple field points to the selected literal pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    comptime {
        \\        const t = .{ &0, &7 };
        \\        const p = &t.@"1";
        \\        if (p.*.* != 7) @compileError("wrong field");
        \\    }
        \\    return 9;
        \\}
    , "start", 9);
}

test "a comptime anonymous variable reflects its literal pointer fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    comptime var st = .{ .foo = &1, .bar = &2 };
        \\    _ = &st;
        \\    return @typeInfo(@TypeOf(st)).@"struct".field_names.len;
        \\}
    , "start", 2);
}

test "intFromPtr addresses the immutable slice descriptor rather than the first element" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var data = [_]u16{ 31, 42 };
        \\    const xs: []u16 = &data;
        \\    const addr = @intFromPtr(&xs);
        \\    if (addr == @intFromPtr(xs.ptr)) return 1;
        \\    if (addr != @intFromPtr(&xs)) return 2;
        \\    return @intCast(xs[1]);
        \\}
    , "start", 42);
}

test "intFromPtr addresses the mutable record pointer slot across reassignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Footer = struct { n: u32 };
        \\fn check(first: ?*Footer, second: ?*Footer) u8 {
        \\    var footer = first.?;
        \\    const slot = @intFromPtr(&footer);
        \\    if (slot == @intFromPtr(footer)) return 1;
        \\    footer = second.?;
        \\    if (slot != @intFromPtr(&footer)) return 2;
        \\    if (@intFromPtr(footer) != @intFromPtr(second.?)) return 3;
        \\    return 4;
        \\}
        \\export fn start() u8 {
        \\    var a = Footer{ .n = 5 };
        \\    var b = Footer{ .n = 9 };
        \\    return check(&a, &b);
        \\}
    , "start", 4);
}

test "a conditional record field evaluates only the selected arm and tracks both borrows" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Child = struct { n: usize, m: usize };
        \\const R = struct { child: Child, tail: usize };
        \\fn build(xs: []usize) R {
        \\    return .{ .child = if (xs.len != 0) label: {
        \\        const n = xs[0];
        \\        const rest = xs[1..];
        \\        break :label .{ .n = n, .m = rest.len };
        \\    } else .{ .n = 7, .m = 3 }, .tail = 11 };
        \\}
        \\export fn start() usize {
        \\    var a = [_]usize{ 13, 8 };
        \\    const x = build(&a);
        \\    const y = build(a[0..0]);
        \\    return x.child.n + x.child.m + y.child.n + y.child.m + y.tail;
        \\}
    , "start", 35);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\const Child = struct { xs: []usize };
        \\const R = struct { child: Child };
        \\fn build(xs: []usize) R {
        \\    var tmp = [_]usize{ 13, 8 };
        \\    return .{ .child = if (xs.len != 0) .{ .xs = xs } else .{ .xs = &tmp } };
        \\}
        \\export fn start() usize { var a = [_]usize{ 2 }; return build(&a).child.xs.len; }
    , "start"));
}

test "the address of a mutable pointer stays fixed when the pointee changes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: usize, _: void align(8) = {} };
        \\var first: Item = undefined;
        \\var second: Item = undefined;
        \\fn check(input: ?*Item, next: ?*Item) bool {
        \\    var slot = input.?;
        \\    const address = @intFromPtr(&slot);
        \\    if (address == @intFromPtr(slot)) return false;
        \\    slot = next.?;
        \\    return @intFromPtr(slot) == @intFromPtr(&second) and address == @intFromPtr(&slot);
        \\}
        \\export fn start() u8 { return @intFromBool(check(&first, &second)); }
    , "start", 1);
}

test "a byte cursor past a padded header returns writable generic records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Index(comptime I: type) type { return extern struct { entry: I, distance: I }; }
        \\const Header = struct {
        \\    bits: u8 align(@alignOf(u32)),
        \\    fn length(self: Header) usize { return @as(usize, 1) << @as(u6, @intCast(self.bits)); }
        \\    fn indexes(h: *Header, comptime I: type) []Index(I) {
        \\        const p: [*]Index(I) = @ptrCast(@alignCast(@as([*]u8, @ptrCast(h)) + @sizeOf(Header)));
        \\        return p[0..h.length()];
        \\    }
        \\};
        \\export fn start() usize {
        \\    var words: [5]u32 = @splat(0);
        \\    const h: *Header = @ptrFromInt(@intFromPtr(&words));
        \\    h.bits = 2;
        \\    const items = h.indexes(u16);
        \\    items[2].distance = 53;
        \\    return (words[3] >> 16) + items.len + h.bits;
        \\}
    , "start", 59);
}

test "incoming records with slice fields swap through bounded byte views" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const R = struct { items: []u32, mark: usize };
        \\export fn start() usize {
        \\    var x = [_]u32{ 3, 7 };
        \\    var y = [_]u32{11};
        \\    var a = R{ .items = &x, .mark = 13 };
        \\    var b = R{ .items = &y, .mark = 17 };
        \\    swap(R, &a, &b);
        \\    if (a.mark != 17 or b.mark != 13 or a.items.len != 1 or b.items.len != 2) return 1;
        \\    a.items[0] += 1;
        \\    b.items[1] += 2;
        \\    return y[0] * 10 + x[1];
        \\}
        \\fn swap(comptime T: type, a: *T, b: *T) void {
    ;
    try tests.checkSource(&s, head ++
        \\    const left: []align(@alignOf(T)) u8 = @ptrCast(a);
        \\    const right: []align(@alignOf(T)) u8 = @ptrCast(b);
        \\    for (left, right) |*l, *r| {
        \\        const tmp = l.*;
        \\        l.* = r.*;
        \\        r.* = tmp;
        \\    }
        \\}
    , "start", 129);
    const tail = "; b.mark = bytes.len; }";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "var copy = a.*; const bytes: []u8 = @ptrCast(&copy)" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const p: *const T = a; const bytes: []u8 = @ptrCast(p)" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const bytes: []u32 = @ptrCast(a)" ++ tail, "start"));
}

test "an incoming record with a context can expose its allocation as bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Context = struct { ptr: *anyopaque };
        \\export fn start() usize {
        \\    var n: u8 = 9;
        \\    var c = Context{ .ptr = &n };
        \\    return size(&c);
        \\}
        \\fn size(p: *const Context) usize {
    ;
    const tail = "); return @intFromPtr(bytes[0..@sizeOf(Context)].ptr) - @intFromPtr(p) + @sizeOf(Context); }";
    try tests.checkSource(&s, head ++ "const bytes = @as([*]u8, @ptrCast(@constCast(p))" ++ tail, "start", 8);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const bytes = @as([*]u8, @ptrCast(p)" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "var copy = p.*; const bytes = @as([*]u8, @ptrCast(&copy)" ++ tail, "start"));
}

test "an aligned record pointer advances by whole words after a many pointer cast" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Header = struct {
        \\    data: Data,
        \\    const Data = packed struct(u16) { n: u16 };
        \\    fn tail(h: *
    ;
    const body =
        \\Header, n: usize) [*]usize {
        \\        return @as([*]usize, @ptrCast(h))[n..];
        \\    }
        \\};
        \\var words: [8]usize = undefined;
        \\export fn start() usize {
        \\    const h: *align(8) Header = @ptrFromInt(@intFromPtr(&words));
        \\    return @intFromPtr(h.tail(2)) - @intFromPtr(&words);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "align(8) " ++ body, "start", 16);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "align(8) const " ++ body, "start"));
    try tests.checkSource(&s,
        \\const Header = extern struct { count: usize };
        \\fn entries(h: *Header) []usize {
        \\    return @as([*]usize, @ptrCast(h))[1..1 + h.count];
        \\}
        \\export fn start() usize {
        \\    var words = [_]usize{ 3, 11, 17, 25 };
        \\    const h: *Header = @ptrFromInt(@intFromPtr(&words));
        \\    const items = entries(h);
        \\    items[2] += items[1];
        \\    return words[3] + items.len;
        \\}
    , "start", 45);
}

test "optional record result checks the byte slice alignment and mutability" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const R = struct { n: usize }; fn at(bytes: []";
    const body = "u8, off: usize) ?*R { return @ptrCast(";
    const tail =
        \\); }
        \\export fn start() usize {
        \\    var bytes: [16]u8 align(8) = undefined;
        \\    return @intFromPtr(at(&bytes, 8)) - @intFromPtr(&bytes);
        \\}
    ;
    const aligned = "@alignCast(bytes[off..])" ++ tail;
    try tests.checkSource(&s, prefix ++ body ++ aligned, "start", 8);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const " ++ body ++ aligned, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ body ++ "bytes[off..]" ++ tail, "start"));
}

test "separately rounded slice base and length still borrow the input" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Footer = struct { n: usize };
        \\fn down(mask: usize, addr: usize) usize { return addr & ~mask; }
        \\fn up(len: usize) usize { return (len + 7) & ~@as(usize, 7); }
        \\fn footer(user: []u8) *Footer {
        \\    const base = down(7, @intFromPtr(user.ptr));
        \\    return @ptrFromInt(base + up(user.len));
        \\}
    ;
    try tests.checkSource(&s, prefix ++
        \\export fn start() usize {
        \\    var bytes: [32]u8 align(8) = undefined;
        \\    return @intFromPtr(footer(bytes[1..10])) - @intFromPtr(&bytes);
        \\}
    , "start", 16);
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++
        \\fn leak() *Footer {
        \\    var bytes: [32]u8 align(8) = undefined;
        \\    return footer(bytes[1..10]);
        \\}
        \\export fn start() usize { return @intFromPtr(leak()); }
    , "start"));
}

test "rounded and advanced pointer results borrow the caller's storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Item = struct { n: usize };
        \\fn base(p: [*]u8, bits: u8) *Item {
        \\    return @ptrFromInt(@intFromPtr(p) >> @intCast(bits) << @intCast(bits));
        \\}
        \\fn next(p: *Item) *Item {
        \\    return @ptrFromInt(@intFromPtr(p) + @sizeOf(Item));
        \\}
    ;
    try tests.checkSource(&s, prefix ++
        \\export fn start() usize {
        \\    var bytes: [16]u8 align(16) = undefined;
        \\    const p = base(bytes[7..], 4);
        \\    return @intFromPtr(next(p)) - @intFromPtr(&bytes);
        \\}
    , "start", 8);
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++
        \\fn leak() *Item {
        \\    var bytes: [16]u8 align(16) = undefined;
        \\    return base(&bytes, 4);
        \\}
        \\export fn start() usize { return @intFromPtr(leak()); }
    , "start"));
}

test "row pointer arithmetic uses the byte displacement for known and runtime offsets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(p: [*]align(32) [6]u8, n: usize) usize {
        \\    const a = p + 12;
        \\    const b = p - 8;
        \\    const c = p + n;
        \\    if (@typeInfo(@TypeOf(a)).pointer.attrs.@"align" != 8) return 1;
        \\    if (@typeInfo(@TypeOf(b)).pointer.attrs.@"align" != 16) return 2;
        \\    if (@typeInfo(@TypeOf(c)).pointer.attrs.@"align" != 2) return 3;
        \\    return @intFromPtr(c) - @intFromPtr(b);
        \\}
        \\export fn start() usize { return check(@ptrFromInt(1024), 5); }
    , "start", 78);
}

test "an aligned singleton retains its declared address alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const S = struct {
        \\        a: u8, b: u8,
        \\        const value align(32) = @This(){ .a = 17, .b = 25 };
        \\    };
        \\    if (@intFromPtr(&S.value) % 32 != 0) return 1;
        \\    return @typeInfo(@TypeOf(&S.value)).pointer.attrs.@"align".?;
        \\}
    , "start", 32);
}

test "an aligned array pointer result preserves the record stride and field offsets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u16 {
        \\    const S = struct {
        \\        const A = extern struct { x: u16, y: u16 };
        \\        const B = extern struct { a: u16, b: u16 };
        \\        fn view(p: *align(2) [3]A) *align(1) [3]B {
        \\            return @alignCast(@as(*[3]B, @ptrCast(p)));
        \\        }
        \\    };
        \\    var items: [3]S.A = @splat(.{ .x = 11, .y = 13 });
        \\    const p = S.view(&items);
        \\    if (@typeInfo(@TypeOf(&p[2])).pointer.attrs.@"align" != 1) return 1;
        \\    items[2].y = 42;
        \\    return p[2].b;
        \\}
    , "start", 42);
}

test "slice pointer equality compares descriptor addresses even when the bytes are shared" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn same(a: *const []const u8, b: *const []const u8) bool {
        \\    return a == b;
        \\}
        \\fn check(bytes: []const u8) u8 {
        \\    var a = bytes;
        \\    var b = bytes;
        \\    const alias = &a;
        \\    if (same(alias, &b)) return 1;
        \\    if (!same(alias, &a)) return 2;
        \\    const view = @as([]const u8, "*");
        \\    const p = &view;
        \\    if (!same(p, p)) return 3;
        \\    return a[0];
        \\}
        \\export fn start() u8 { return check("*"); }
    , "start", 42);
}

test "an aligned cast of a byte slice cursor preserves its offset and access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Header = struct {
        \\    n: u32,
        \\    data: Data,
        \\    const Data = packed struct(u16) { a: u15, b: bool };
        \\};
        \\fn put(memory:
    ;
    const tail =
        \\, offset: usize) void {
        \\    const p: *Header = @ptrCast(@alignCast(memory[offset..].ptr));
        \\    p.n = 0x11223344;
        \\}
        \\export fn start() u8 {
        \\    var bytes: [12]u8 align(4) = @splat(3);
        \\    put(&bytes, 4);
        \\    return bytes[0] + bytes[6];
        \\}
    ;
    try tests.checkSource(&s, head ++ "[]u8" ++ tail, "start", 37);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "[]const u8" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "[]u8" ++ tail, "start", 37);
}

test "a pointer field follows an inline record and padded optional unions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Missing};
        \\const Section = enum { a, b };
        \\const Item = struct {
        \\    header: struct { id: Section, bytes: []const u8 },
        \\    cached: ?(E!Data),
        \\    lookup: ?union(enum) { direct: struct { a: usize, b: usize }, list: []usize },
        \\    status: enum { a, b, c, d },
        \\    marker: u8,
        \\    const Data = struct { n: usize };
        \\};
        \\fn put(memory: []u8) void {
        \\    const p: *Item = @ptrCast(@alignCast(memory.ptr));
        \\    p.marker = 42;
        \\}
        \\export fn start() u8 {
        \\    var bytes: [88]u8 align(8) = undefined;
        \\    bytes[81] = 3;
        \\    put(&bytes);
        \\    return bytes[81];
        \\}
    , "start", 42);
}

test "a named aggregate array keeps the field access on the caller's line" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Part = struct { n: usize };
        \\const Parts = [2]?Part;
        \\const Item = struct { cached: Parts, marker: u8 };
        \\fn put(memory: []u8) void {
        \\    const p: *Item = @ptrCast(@alignCast(memory.ptr));
        \\    p.marker = 42;
        \\}
        \\export fn start() u8 {
        \\    var bytes: [40]u8 align(8) = @splat(3);
        \\    put(&bytes);
        \\    return bytes[32];
        \\}
    , "start", 42);
}

test "tuple pointer aliases reserve one word for an address and two for a slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Row = struct { rows: Rows, marker: u8 };
        \\fn put(memory: []u8) void {
        \\    const p: *Row = @ptrCast(@alignCast(memory.ptr));
        \\    p.marker = 42;
        \\}
        \\export fn start() u8 {
        \\    var bytes: [32]u8 align(8) = @splat(3);
        \\    put(&bytes);
        \\    return bytes[16] + 2 * bytes[8];
        \\}
    ;
    try tests.checkSource(&s, "const Rows = []const struct { []const u8, []const u8 };" ++ body, "start", 48);
    try tests.checkSource(&s, "const Rows = *const struct { []const u8, []const u8 };" ++ body, "start", 87);
}

test "a qualified enum determines the payload layout of an optional tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Value = union(enum) { mode: Types.Mode, other: u8 };
        \\const State = struct { value: ?Value, marker: u8 };
        \\fn put(memory: []u8) void {
        \\    const p: *State = @ptrCast(@alignCast(memory.ptr));
        \\    p.marker = 42;
        \\}
        \\export fn start() u8 {
        \\    var bytes: [32]u8 align(8) = @splat(3);
        \\    put(&bytes);
        \\    return bytes[12] + 2 * bytes[24];
        \\}
    ;
    try tests.checkSource(&s, "const Types = struct { const Mode = enum(u32) { a, b }; };" ++ body, "start", 48);
    try tests.checkSource(&s, "const Types = struct { const Mode = enum(u64) { a, b }; };" ++ body, "start", 87);
}

test "forwarded factory fields bind the caller's recursive pointer and the wrapper's fixed arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root = "const lib = @import(\"lib.zig\");";
    const body =
        \\fn put(memory: []u8) void {
        \\    const p: *Node = @ptrCast(@alignCast(memory.ptr));
        \\    p.marker = 42;
        \\}
        \\export fn start() u8 {
        \\    var bytes: [32]u8 align(8) = @splat(3);
        \\    put(&bytes);
        \\    return bytes[24];
        \\}
    ;
    const lib =
        \\pub fn Table(comptime V: type) type { return Custom([]const u8, V, true); }
        \\pub fn Custom(comptime K: type, comptime V: type, comptime flag: bool) type {
        \\    return struct {
        \\        const Slice = []V;
        \\        const Key = if (flag) K else void;
        \\        items: Slice,
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const Node = struct { children: lib.Table(*Node), marker: u8 };" ++ body },
        .{ .path = "lib.zig", .bytes = lib ++ " count: usize, }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "const Flag = enum { a, b }; const Node = struct { children: lib.Table(Flag), marker: u8 };" ++ body;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "const Index = lib.Custom([]const u8, *Node, true); const Node = struct { children: Index, marker: u8 };" ++ body;
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = lib ++ " }; }";
    try tests.checkFiles(&s, &files, "start", 3);
}

test "mixed factory fields check imported scalar arguments before computing layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Key = enum(u32) { a, b };
        \\const Node = struct {
        \\    const Index = lib.Table(Key, void, struct {}, lib.limit);
        \\    table: Index, marker: u8,
        \\};
        \\fn put(memory: []u8) void {
        \\    const p: *Node = @ptrCast(@alignCast(memory.ptr));
        \\    p.marker = 42;
        \\}
        \\export fn start() u8 {
        \\    var bytes: [32]u8 align(8) = @splat(3);
        \\    put(&bytes);
        \\    return bytes[16];
        \\}
    ;
    const lib =
        \\pub fn Table(comptime K: type, comptime V: type, comptime C: type, comptime n: u8) type {
        \\    if (n <= 0 or n >= 100) @compileError("invalid limit");
        \\    return struct {
        \\        const Key = K;
        \\        const Value = V;
        \\        const Context = C;
        \\        items: []u8,
        \\        comptime { if (n == 10) @compileError("reserved limit"); }
        \\    };
        \\}
        \\pub const limit =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib ++ " 80;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    const field = comptime std.mem.find(u8, root, "table: Index").?;
    files[0].bytes = root[0..field] ++ "table: lib.Table(Key, void, struct {}, lib.limit)" ++ root[field + "table: Index".len ..];
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root;
    files[1].bytes = lib ++ " true;";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = lib ++ " 256;";
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "start"));
    files[1].bytes = lib ++ " 100;";
    try testing.expectError(error.ComptimeError, s.compileFiles(&files, "start"));
    try testing.expectEqualStrings("invalid limit", s.diagnostic.?.reason.lowering);
    files[1].bytes = lib ++ " 10;";
    try testing.expectError(error.ComptimeError, s.compileFiles(&files, "start"));
    try testing.expectEqualStrings("reserved limit", s.diagnostic.?.reason.lowering);
    files[1].bytes = lib ++ " 1;";
    try tests.checkFiles(&s, &files, "start", 42);

    const wrapper =
        \\const Context = struct {};
        \\pub fn Wrapped(comptime V: type) type { return Table([]const u8, V, Context, limit); }
    ;
    files[0].bytes = "const Value = struct { x: u8 };\n" ++ root[0..field] ++ "table: lib.Wrapped(Value)" ++ root[field + "table: Index".len ..];
    files[1].bytes = wrapper ++ lib ++ " 80;";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = wrapper ++ lib ++ " 100;";
    try testing.expectError(error.ComptimeError, s.compileFiles(&files, "start"));
    try testing.expectEqualStrings("invalid limit", s.diagnostic.?.reason.lowering);
    files[1].bytes = wrapper ++ lib ++ " 10;";
    try testing.expectError(error.ComptimeError, s.compileFiles(&files, "start"));
    try testing.expectEqualStrings("reserved limit", s.diagnostic.?.reason.lowering);
}

test "a field factory checks its returned namespace again after an imported edit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Item = struct {
        \\    list: lib.List(struct { n: usize }),
        \\    marker: u8,
        \\};
        \\fn put(memory: []u8) void {
        \\    const p: *Item = @ptrCast(@alignCast(memory.ptr));
        \\    p.marker = 42;
        \\}
        \\export fn start() u8 {
        \\    var bytes: [32]u8 align(8) = @splat(3);
        \\    put(&bytes);
        \\    return bytes[24];
        \\}
    ;
    const lib =
        \\const builtin = @import("builtin");
        \\pub fn List(comptime T: type) type {
        \\    return struct {
        \\        bytes: [*]u8 = undefined,
        \\        len: usize = 0,
        \\        capacity: usize = 0,
        \\        const Element = T;
        \\        comptime {
        \\            if (builtin.zig_backend == .stage2_llvm and !builtin.strip_debug_info) {
        \\                _ = &helper;
        \\            }
        \\        }
        \\        fn helper(_: Element) void {}
        \\        comptime { if (@import("flag.zig").bad) @compileError("invalid list"); }
        \\    };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib },
        .{ .path = "flag.zig", .bytes = "pub const bad = false;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "pub const bad = true;";
    try testing.expectError(error.ComptimeError, s.compileFiles(&files, "start"));
    try testing.expectEqualStrings("invalid list", s.diagnostic.?.reason.lowering);
    files[2].bytes = "pub const bad = false;";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "packed field assignments infer the enum backing width and preserve neighboring bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Header = struct {
        \\    n: u32,
        \\    data: Data,
        \\    const Data = packed struct(u16) {
        \\        a: A, b: bool,
        \\        const A = enum(u15) { _ };
        \\    };
        \\};
        \\fn put(memory: []u8, offset: usize) void {
        \\    const p:
    ;
    const tail =
        \\ Header = @ptrCast(@alignCast(memory[offset..].ptr));
        \\    p.data = .{ .a = @fromBackingInt(@intCast(offset + 0x1230)), .b = true };
        \\}
        \\export fn start() u8 {
        \\    var bytes: [12]u8 align(4) = @splat(3);
        \\    put(&bytes, 4);
        \\    if (bytes[7] != 3 or bytes[10] != 3 or bytes[8] != 0x34) return 0;
        \\    return bytes[9];
        \\}
    ;
    try tests.checkSource(&s, head ++ "*" ++ tail, "start", 0x92);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*const" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "*" ++ tail, "start", 0x92);
}

test "a slice parameter follows edits to its named alignment source" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn read(bytes: []align(@alignOf(Header)) u8) u8 { return bytes[1]; }
        \\export fn start() u8 {
        \\    var bytes: [2]u8 align(8) = .{ 4, 91 };
        \\    return read(&bytes);
        \\}
    ;
    const valid = "const Header = struct { x: u64 };\n" ++ body;
    try tests.checkSource(&s, valid, "start", 91);
    try testing.expectError(error.TypeMismatch, s.begin("const Header = struct { x: u128 };\n" ++ body, "start"));
    try tests.checkSource(&s, valid, "start", 91);
}

test "slice descriptor alignment is independent of the element pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn assert(ok: bool) void { if (!ok) unreachable; }
        \\fn check(p: *align(2) const []u32) usize {
        \\    comptime assert(@TypeOf(&p.ptr) == *align(2) const [*]u32);
        \\    comptime assert(@TypeOf(&p.len) == *align(2) const usize);
        \\    return p.len;
        \\}
        \\export fn start() usize {
        \\    var items: [7]u32 = @splat(11);
        \\    return check(&&items);
        \\}
    , "start", 7);
}

test "a many pointer counts rows while a row address counts scalars" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\export fn start() usize {
        \\    var grid = [4][3]u16{ .{ 2, 3, 5 }, .{ 7, 11, 13 }, .{ 17, 19, 23 }, .{ 29, 31, 37 } };
        \\    const first = &grid[0];
        \\    const rows: [*][3]u16 = @ptrCast(first);
        \\    const last = rows + 3;
        \\    const row: []u16 = &last[0];
        \\    const scalar_count = &row[1] - &grid[1][2];
        \\    return (last - rows) * 100 + scalar_count * 10 + row[2];
        \\}
    ;
    // Row 3, scalar positions 10 and 5, final element 37.
    try tests.checkSource(&s, source, "start", 387);
}

test "comptime distance cannot expose the placement of unrelated allocations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\export fn start() usize {
        \\    comptime {
        \\        var a: [3]u32 = undefined;
        \\        var b: [5]u32 = undefined;
        \\        const n = &b[3] - &a[1];
        \\        if (n == 0) unreachable;
        \\    }
        \\    return 0;
        \\}
    , "start"));
}

test "slice peers retain const and drop an unshared generic sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn compare(comptime T: type, x: T, y: T) bool { return x.ptr == y.ptr and x.len == y.len; }
        \\inline fn same(x: anytype, y: anytype) bool { return compare(@TypeOf(x, y), x, y); }
        \\fn check(comptime T: type, comptime end: T, first: bool) u8 {
        \\    var left: [:end]const T = @as(*const [2:end]T, @ptrFromInt(0x1000));
        \\    var right: []T = @as(*[3]T, @ptrFromInt(0x2000));
        \\    _ = .{ &left, &right };
        \\    const x = if (first) left else right;
        \\    const y = if (first) right else left;
        \\    const R = @TypeOf(x);
        \\    if (R != []const T or @TypeOf(right, left) != R) unreachable;
        \\    if (!same(@as(R, @as(*const [2:end]T, @ptrFromInt(0x1000))), x)) return 1;
        \\    if (!same(@as(R, @as(*const [3]T, @ptrFromInt(0x2000))), y)) return 2;
        \\    return 21;
        \\}
        \\export fn start() u8 { return check(u8, 7, true) + check(?*anyopaque, null, true); }
    , "start", 42);
}

test "slice peers preserve the sentinel and stride of each row" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(first: bool) u8 {
        \\    const a: [][2:7]u8 = &.{};
        \\    const b: []const [2:7]u8 = &.{ .{ 10, 20 }, .{ 15, 30 } };
        \\    const x = if (first) a else b;
        \\    const y = if (first) b else a;
        \\    comptime if (@TypeOf(x) != []const [2:7]u8 or @TypeOf(y) != @TypeOf(x)) unreachable;
        \\    if (x.len != 2 or y.len != 0 or x[0].len != 2) return 1;
        \\    return x[0][1] + x[0][2] + x[1][0];
        \\}
        \\export fn start() u8 { return pick(false); }
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    const a: [][2:7]u8 = &.{};
        \\    const b: []const [2:9]u8 = &.{};
        \\    return @sizeOf(@TypeOf(b, a));
        \\}
    , "start"));
}

test "optional pointer aliases keep the selected pointee across field copies" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const R = struct { n: u32 };
        \\const Other = struct { n: u32 };
        \\const Ptr = if (R == noreturn) noreturn else *const R;
        \\const Input = struct { p: ?Ptr = null };
        \\const Target =
    ;
    const tail =
        \\;
        \\const Output = struct { p: ?Target = null };
        \\fn check(o: Output) u8 { return if (o.p != null) 11 else 5; }
        \\fn forward(o: Input) u8 { return check(.{ .p = o.p }); }
        \\fn send(r: *const R) u8 { return forward(.{ .p = r }); }
        \\export fn start() u8 {
        \\    const r: R = .{ .n = 7 };
        \\    return send(&r) * 3 + forward(.{});
        \\}
    ;
    try tests.checkSource(&s, head ++ "*const R" ++ tail, "start", 38);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*const Other" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*R" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "Ptr" ++ tail, "start", 38);
}

test "optional parameter aliases preserve pointer identity and constness" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const R = struct { x: u32 };
        \\const Other = struct { x: u32 };
        \\const Ptr = if (R == noreturn) noreturn else
    ;
    const tail =
        \\;
        \\fn read(p: *const R) u32 { return p.x; }
        \\fn run(input: ?Ptr) u32 {
        \\    if (input) |p| return read(p);
        \\    return 3;
        \\}
        \\export fn start() u32 {
        \\    const r: R = .{ .x = 7 };
        \\    return run(&r) * 2 + run(null);
        \\}
    ;
    try tests.checkSource(&s, head ++ " *const R" ++ tail, "start", 17);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " *const Other" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " *R" ++ tail, "start"));
}

test "optional record captures pass the checked pointer without strengthening it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const R = struct { x: u32 };
        \\fn read(p: *const R) u32 { return p.x; }
        \\fn bump(p:
    ;
    const body =
        \\) void { p.x += 5; }
        \\fn run(input:
    ;
    const tail =
        \\) u32 {
        \\    if (input) |p| {
        \\        bump(p);
        \\        return read(p);
        \\    }
        \\    return 3;
        \\}
        \\export fn start() u32 {
        \\    var r: R = .{ .x = 7 };
        \\    const n = run(&r);
        \\    return n * 2 + r.x + run(null);
        \\}
    ;
    try tests.checkSource(&s, head ++ "*R" ++ body ++ "?*R" ++ tail, "start", 39);
    try tests.checkSource(&s, head ++ "*align(1) R" ++ body ++ "?*R" ++ tail, "start", 39);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*R" ++ body ++ "?*const R" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*align(16) R" ++ body ++ "?*R" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("const Other = struct { x: u32 };" ++ head ++ "*Other" ++ body ++ "?*R" ++ tail, "start"));
}

test "a call through an optional capture cannot return a field of an expired record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\const R = struct { x: u32 };
        \\fn field(p: *R) *u32 { return &p.x; }
        \\fn leak() *u32 {
        \\    var r: R = .{ .x = 12 };
        \\    const opt: ?*R = &r;
        \\    if (opt) |p| return field(p);
        \\    unreachable;
        \\}
        \\export fn start() u32 { return leak().*; }
    , "start"));
}

test "generic byte pointer casts check alignment and retain the self-link type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const node = "const Node = extern struct { self: *Node };";
    const cast =
        \\inline fn cast(comptime T: type, ptr: [*]u8) *T {
        \\    return @ptrCast(@alignCast(ptr));
        \\}
    ;
    const head = "fn write(area: []u8) u8 { const node = cast(Node, area.ptr + ";
    const tail =
        \\);
        \\    node.self = node;
        \\    return if (@intFromPtr(node.self) == @intFromPtr(area.ptr) + 8) 73 else 11;
        \\}
        \\export fn main() u8 {
        \\    var bytes: [24]u8 align(8) = undefined;
        \\    return write(&bytes);
        \\}
    ;
    try tests.checkSource(&s, node ++ cast ++ head ++ "8" ++ tail, "main", 73);
    try tests.checkSource(&s, node ++ cast ++ head ++ "9" ++ tail, "main", error.ReachedUnreachable);
    const other = "const Other = extern struct { self: *Other }; const Node = extern struct { self: *Other };";
    try testing.expectError(error.TypeMismatch, s.begin(other ++ cast ++ head ++ "8" ++ tail, "main"));
    const immutable = "inline fn cast(comptime T: type, ptr: [*]const u8) *T { return @ptrCast(@alignCast(ptr)); }";
    try testing.expectError(error.TypeMismatch, s.begin(node ++ immutable ++ head ++ "8" ++ tail, "main"));
}

test "a loop copies a child record by value and keeps its local slice with the parent" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Child = struct { tag: u8, data: []u8 };
        \\const Parent = struct { guard: u64, child: Child };
    ;
    try tests.checkSource(&s, types ++
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 7, 11 };
        \\    var out: Parent = .{ .guard = 17, .child = undefined };
        \\    var i: u8 = 0;
        \\    while (i < 2) : (i += 1) {
        \\        var item: Child = .{ .tag = i + 5, .data = &buf };
        \\        out.child = item;
        \\        item.tag = 99;
        \\        item.data[1] += 4;
        \\    }
        \\    return @as(u8, @intCast(out.guard)) + out.child.tag + out.child.data[1];
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(types ++
        \\const Other = struct { tag: u8, data: []u8 };
        \\export fn start() u8 {
        \\    var out: Parent = undefined;
        \\    const item: Other = .{ .tag = 9, .data = undefined };
        \\    out.child = item;
        \\    return out.child.tag;
        \\}
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(types ++
        \\fn save(out: *Parent) void {
        \\    var buf = [_]u8{ 7, 11 };
        \\    const item: Child = .{ .tag = 9, .data = &buf };
        \\    out.child = item;
        \\}
        \\export fn start() u8 {
        \\    var out: Parent = undefined;
        \\    save(&out);
        \\    return out.child.data[0];
        \\}
    , "start"));
}

test "a record copied across a back edge borrows the call input, not the result slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Entry = struct { tag: u8, bytes: []const u8 };
        \\const Context = struct { item: Entry };
        \\fn parse(bytes: []const u8, n: u8) error{Invalid}!?Entry {
        \\    if (n == 0) return null;
        \\    return .{ .tag = n, .bytes = bytes };
        \\}
        \\fn select(bytes: []const u8) error{Invalid}![]const u8 {
        \\    var ctx: Context = .{ .item = undefined };
        \\    var i: u8 = 0;
    ;
    const loop =
        \\    while (i < 3) : (i += 1) {
        \\        var next = (try parse(
    ;
    const tail =
        \\, i)) orelse continue;
        \\        if (i == 2) return ctx.item.bytes;
        \\        ctx.item = next;
        \\        next.tag = 19;
        \\    }
        \\    return error.Invalid;
        \\}
        \\export fn start() u8 {
        \\    const result = select("a*") catch return 1;
        \\    return result[1];
        \\}
    ;
    const good = head ++ loop ++ "bytes" ++ tail;
    try tests.checkSource(&s, good, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var buf = [_]u8{ bytes[0], 19 };" ++ loop ++ "&buf" ++ tail, "start"));
    try tests.checkSource(&s, good, "start", 42);
}

test "a loop carries the backing of a replacement record across earlier reads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const View = struct {
        \\    items: []const u8,
        \\    fn init(bytes: []const u8) View { return .{ .items = bytes }; }
        \\};
        \\export fn start() u8 { return read("!")[0]; }
        \\fn read(input: []const u8) []const u8 {
        \\    var view: View = undefined;
        \\    var i: u8 = 0;
    ;
    const loop = "while (i < 2) : (i += 1) {";
    const local = head ++ "var buf = [_]u8{ input[0], 42 };" ++ loop;
    const use = "if (i == 1 and view.items[1] == 42) return \"*\";";
    const lend = "if (i == 1) return view.items;";
    const end = "} return input; }";
    inline for (.{ ".init", "View.init" }) |init| {
        const assign = "view = " ++ init;
        try tests.checkSource(&s, local ++ use ++ assign ++ "(&buf);" ++ end, "start", 42);
        try testing.expectError(error.UnsupportedBody, s.begin(local ++ lend ++ assign ++ "(&buf);" ++ end, "start"));
        try tests.checkSource(&s, head ++ loop ++ lend ++ assign ++ "(input);" ++ end, "start", '!');
    }
}

test "a loop copies a fallible record result before the next iteration reads it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const View = struct { bytes: []const u8 };
        \\const Source = struct {
        \\    bytes: []const u8,
        \\    fn get(self: Source) error{Empty}!View { return parse(self.bytes); }
        \\};
        \\fn parse(bytes: []const u8) error{Empty}!View {
        \\    if (bytes.len == 0) return error.Empty;
        \\    return .{ .bytes = bytes };
        \\}
        \\export fn start() u8 { return (read("ab") catch return 1)[1]; }
        \\fn read(input: []const u8) error{Empty}![]const u8 {
        \\    var prev: View = undefined;
        \\    var i: u8 = 0;
    ;
    const loop = "while (i < 2) : (i += 1) {";
    const local = head ++ "var buf = [_]u8{ input[0], 42 };" ++ loop;
    const lend = "if (i == 1) return prev.bytes;";
    const end = "prev = next; } return error.Empty; }";
    inline for (.{
        "const source: Source = .{ .bytes = &buf }; const next = try source.get();",
        "const next = try parse(&buf);",
    }) |make| {
        try tests.checkSource(&s, local ++ make ++ "if (i == 1 and prev.bytes[1] == 42) return \"a*\";" ++ end, "start", 42);
        try testing.expectError(error.UnsupportedBody, s.begin(local ++ make ++ lend ++ end, "start"));
    }
    try tests.checkSource(&s, head ++ loop ++ "const next = try parse(input);" ++ lend ++ end, "start", 'b');
}

test "a nested record assignment updates both a prior alias and the original bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Node = struct { x: u32 };
        \\const Group = struct {
        \\    const Item = struct {
        \\        n: u32, node: Node, m: u32,
        \\        fn write(bytes:
    ;
    const body =
        \\u8) u32 {
        \\            const p: *
    ;
    const tail =
        \\Item = @ptrCast(@alignCast(bytes));
        \\            const alias: *const Item = @ptrCast(@alignCast(bytes));
        \\            p.* = .{ .node = undefined, .m = 31, .n = 17 };
        \\            return alias.n + alias.m * 2;
        \\        }
        \\    };
        \\};
        \\export fn start() u32 {
        \\    var bytes: [16]u8 align(4) = .{ 9, 0, 0, 0, 37, 0, 0, 0, 51, 0, 0, 0, 1, 0, 0, 0 };
        \\    const result = Group.Item.write(bytes[4..]);
        \\    return result + bytes[0] + bytes[4] * 3 + bytes[12];
        \\}
    ;
    inline for (.{ " []", " [*]" }) |kind| {
        try tests.checkSource(&s, head ++ kind ++ body ++ tail, "start", 170);
        try testing.expectError(error.TypeMismatch, s.begin(head ++ kind ++ body ++ "const " ++ tail, "start"));
        try testing.expectError(error.TypeMismatch, s.begin(head ++ kind ++ "const " ++ body ++ tail, "start"));
    }
}

test "a pointer field loaded from a holder keeps its pointee across a record write" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Link = struct { n: usize };
        \\const Holder = struct { ptr: *Link };
        \\const Group = struct {
        \\    const Item = struct {
        \\        link: *Link,
        \\        fn write(bytes: []u8, h: Holder) u32 {
        \\            const p: *Item = @ptrCast(@alignCast(bytes));
        \\            p.* = .{ .link = h.ptr };
        \\            return @intCast(p.link.n);
        \\        }
        \\    };
        \\};
        \\var link: Link = .{ .n = 63 };
        \\var buf: [1]usize = .{0};
        \\export fn start() u32 { return Group.Item.write(@ptrCast(&buf), .{ .ptr = &link }); }
    , "start", 63);
}

test "a packed constructor writes the specialized field into the backing slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const lib = @This();
        \\pub fn Value(comptime T: type) type {
        \\    return extern struct {
        \\        const Self = @This();
        \\        raw: T,
        \\        pub fn init(value: T) Self { return .{ .raw = value }; }
        \\    };
        \\}
        \\const Item = struct {
        \\    const Status = packed struct(u32) { lo: u8, hi: u24 };
        \\    status: lib.Value(Status),
        \\    fn write(bytes: []u8) void {
        \\        const p: *Item = @ptrCast(@alignCast(bytes));
        \\        p.* = .{ .status = .init(.{ .lo = 39, .hi = 7 }) };
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var bytes: [4]u8 align(4) = .{ 1, 2, 3, 4 };
        \\    Item.write(&bytes);
        \\    return bytes[0] + bytes[1] * 3;
        \\}
    , "start", 60);
}

test "casting a byte slice to a record checks the data address and retains const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "const Group = struct {", "" }, .{ "};", "" }, .{ "Group.Item", "Item" }) |open, close, name| {
        const head = open ++
            \\const Item = struct {
            \\    n: u32,
            \\    fn read(bytes: []
        ;
        const body =
            \\u8) u32 {
            \\        const p: *Item = @ptrCast(
        ;
        const tail =
            \\);
            \\        return p.n;
            \\    }
            \\};
        ++ close ++
            \\export fn start() u32 {
            \\    var bytes: [8]u8 align(4) = .{ 37, 0, 0, 0, 51, 0, 0, 0 };
            \\    return
        ++ " " ++ name ++ ".read(bytes[";
        const checked = body ++ "@alignCast(bytes)" ++ tail;
        try tests.checkSource(&s, head ++ checked ++ "4..]); }", "start", 51);
        try tests.checkSource(&s, head ++ checked ++ "1..]); }", "start", error.ReachedUnreachable);
        try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ checked ++ "4..]); }", "start"));
        try testing.expectError(error.TypeMismatch, s.begin(head ++ body ++ "bytes" ++ tail ++ "4..]); }", "start"));
    }
}

test "byte pointer casts follow an imported record alias and retain source qualifiers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const types = @import("types.zig");
        \\fn read(bytes: []
    ;
    const tail =
        \\u8) u32 {
        \\    const pair = @as(*types.Pair, @ptrCast(bytes.ptr));
        \\    return pair.right;
        \\}
        \\export fn start() u32 {
        \\    var bytes: [8]u8 align(8) = .{ 9, 0, 1, 0, 42, 0, 0, 0 };
        \\    return read(&bytes);
        \\}
    ;
    const types =
        \\const Wide = extern struct { left: u32, right: u32 };
        \\const Narrow = extern struct { left: u16, right: u16 };
        \\pub const Pair =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "align(8) " ++ tail },
        .{ .path = "types.zig", .bytes = types ++ "switch (@sizeOf(usize)) { 8 => Wide, else => Narrow };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = types ++ "Narrow;";
    try tests.checkFiles(&s, &files, "start", 1);
    files[0].bytes = head ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ "align(8) const " ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "aligned many byte pointers borrow record storage without gaining write access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Item = struct { n: u32 }; fn set(bytes: [*]";
    const tail =
        \\u8) void {
        \\    const item: *Item = @ptrCast(@alignCast(bytes));
        \\    item.n = 73;
        \\}
        \\export fn start() u8 {
        \\    var bytes: [8]u8 align(4) = @splat(0);
        \\    set(bytes[
    ;
    const end = "..].ptr); return bytes[4]; }";
    try tests.checkSource(&s, head ++ tail ++ "4" ++ end, "start", 73);
    try tests.checkSource(&s, head ++ tail ++ "1" ++ end, "start", error.ReachedUnreachable);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ tail ++ "4" ++ end, "start"));
}

test "a many byte pointer borrows incoming record elements without changing their identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { name: []const u8, count: usize, bytes: [16]u8 };
        \\const Other = struct { name: []const u8, count: usize, bytes: [16]u8 };
        \\export fn start() usize {
        \\    var a: [2]Item = undefined;
        \\    a[1].count = 37;
        \\    const p: [*]const u8 = @ptrCast(&a);
    ;
    const read = head ++
        \\    return read(p, 2);
        \\}
        \\fn read(bytes: [*]const u8, n: usize) usize {
    ;
    const cast = read ++ "const ptr: [*]const Item = @ptrCast(@alignCast(bytes));";
    const view = cast ++ "const items = ptr[0..n];";
    const result = "return items[1].count + items.len; }";
    try tests.checkSource(&s, view ++ result, "start", 39);
    try testing.expectError(error.TypeMismatch, s.begin(view ++ "items[1].count = 45;" ++ result, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(cast ++ "const items: []const Other = ptr[0..n];" ++ result, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(read ++ "const items: [*]Item = @ptrCast(@alignCast(bytes)); return items[n-1].count; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const items: [*]const Item = @ptrCast(@alignCast(p)); return items[1].count; }", "start"));
}

test "a many byte pointer can address records with mutable slices and scalar rows" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { bytes: []u8, unused: void, stack: [1][8]usize };
        \\fn distance(bytes: [*]
    ;
    const tagged =
        \\const Tag = enum(u6) { small, large, _ };
        \\const Item = struct { bytes: []u8, stack: [8]usize, tag: Tag };
        \\fn distance(bytes: [*]
    ;
    const tail =
        \\u8, off: usize) usize {
        \\    const ptr: [*]Item = @ptrCast(@alignCast(bytes + off));
        \\    return @intFromPtr(ptr) - @intFromPtr(bytes);
        \\}
        \\export fn start() usize {
        \\    var bytes: [256]u8 align(8) = undefined;
        \\    return distance(&bytes, 32);
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 32);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ tail, "start"));
    try tests.checkSource(&s, tagged ++ tail, "start", 32);
    try testing.expectError(error.TypeMismatch, s.begin(tagged ++ "const " ++ tail, "start"));
}

test "a nested receiver retains its alignment in a many-byte view" {
    const head =
        \\const Outer = struct {
        \\    const Inner = struct {
        \\        n: u32,
        \\        fn open() error{Busy}!*Inner { return error.Busy; }
        \\        fn read(p: *Inner) u8 {
        \\            const bytes: [*]align(
    ;
    const tail =
        \\) u8 = @ptrCast(p);
        \\            return bytes[1];
        \\        }
        \\    };
        \\};
        \\export fn run() u8 {
        \\    const p = Outer.Inner.open() catch return 17;
        \\    return p.read();
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "@alignOf(Inner)" ++ tail, "run", 17);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "8" ++ tail, "run"));
}

test "a lazy imported record can replace a byte slice with a caller-owned subslice" {
    const head =
        \\const M = @import("Message.zig");
        \\fn edit(m: *M) void {
    ;
    const tail =
        \\    m.* = .{ .pos = undefined, .control = control[1..] };
        \\}
        \\fn relay(raw: *anyopaque) void { const m: *M = @ptrCast(@alignCast(raw)); edit(m); }
        \\export fn start() u8 {
        \\    const Raw = struct { pad: u128, control: []u8 };
        \\    var bytes = [_]u8{ 9, 40, 2 };
        \\    var raw = Raw{ .pad = 0, .control = &bytes };
        \\    relay(&raw);
        \\    return raw.control[0] + @as(u8, @intCast(raw.control.len));
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "const control = m.control;" ++ tail },
        .{ .path = "Message.zig", .bytes = "pos: i96, control: []u8," },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "var control = [_]u8{ 1, 2 };" ++ tail;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "record pointer reassignment uses the edited target layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const lib = @import("lib.zig");
        \\const Entry = lib.Entry;
        \\fn hop(first: *lib.Entry) u8 {
        \\    var p = first;
        \\    while (p.next != 0) {
        \\        p =
    ;
    const suffix =
        \\    }
        \\    return first.code * 10 + p.code;
        \\}
        \\export fn start() u8 {
        \\    var a: [2]Entry = undefined;
        \\    a[0].next = @sizeOf(Entry);
        \\    a[0].code = 4;
        \\    a[1].next = 0;
        \\    a[1].code = 2;
        \\    return hop(&a[0]);
        \\}
    ;
    const kind = "const Kind = enum(u16) { a, b };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = prefix ++ "@ptrFromInt(@intFromPtr(p) + p.next);" ++ suffix },
        .{ .path = "lib.zig", .bytes = "pub const Entry = extern struct { next: u32, code: u8 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = kind ++ "pub const Entry = extern struct { next: u32, code: u8, marker: Kind };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = kind ++ "pub const Entry = extern struct { next: u64, code: u8, marker: Kind };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = prefix ++ "@ptrFromInt(4);" ++ suffix;
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "start"));
    files[0].bytes = "const Other = extern struct { next: u64, code: u8, marker: u16 }; var other: Other = undefined;" ++ prefix ++ "&other;" ++ suffix;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "a byte allocation can become a sentinel array pointer before initialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn create(comptime T: type, bytes: [*]u8) error{Full}!*T {
        \\    const p: *align(@alignOf(T)) T = @ptrCast(bytes);
        \\    return p;
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 1, 2, 3, 17 };
        \\    const text = "AZ";
        \\    const p = create(@TypeOf(text.*), &bytes) catch return 1;
        \\    p.* = text.*;
        \\    if (bytes[2] != 0 or bytes[3] != 17) return 2;
        \\    return p[1] - p[0] + bytes[3];
        \\}
    ;
    try tests.checkSource(&s, body, "start", 42);
}

test "a many pointer field gives ptrCast its sentinel and const access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const View = struct { data: [*:0]const u8 };
        \\fn read(v: View) u8 { return v.data[1]; }
        \\fn view(p: [*]const u8) u8 { return read(@as(View, .{ .data = @ptrCast(p) })); }
        \\export fn start() u8 { return view("a*"); }
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "fixed integer subarrays retain alignment and write access across pointer casts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn update(buf: ";
    const middle = ", i: usize) void { const p: ";
    const tail =
        \\ = @ptrCast(buf[i..][0..2]);
        \\    p.* ^= 0x00110022;
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u16{ 7, 0x1234, 0x5678, 9 };
        \\    update(&buf, 1);
        \\    if (buf[1] != 0x1216 or buf[2] != 0x5669) return 1;
        \\    return @intCast(buf[0] + buf[3]);
        \\}
    ;
    try tests.checkSource(&s, head ++ "[]u16" ++ middle ++ "*align(2) u32" ++ tail, "start", 16);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "[]u16" ++ middle ++ "*u32" ++ tail, "start"));
    try testing.expectEqualStrings("@ptrCast increases pointer alignment", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "[]const u16" ++ middle ++ "*align(2) u32" ++ tail, "start"));
    try testing.expectEqualStrings("@ptrCast discards const qualifier", s.diagnostic.?.reason.lowering);
}

test "explicit many pointer casts can promise a zero sentinel without gaining write access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn read(p: [*:0]const u8) u8 { return p[0] + p[1]; }
        \\fn offset(p: [*]const u8, n: usize) u8 {
    ;
    const suffix =
        \\}
        \\export fn start() u8 { return offset("!()", 1); }
    ;
    try tests.checkSource(&s, prefix ++ "return read(@as([*:0]const u8, @ptrCast(p + n)));" ++ suffix, "start", 81);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "return read(p + n);" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "return read(@as([*:0]u8, @ptrCast(p + n)));" ++ suffix, "start"));
}

test "a by-value record parameter lays out an anonymous tagged union field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct {
        \\    label: union(enum) { none, text: []const u8, pair: struct { x: u32, y: u32 } },
        \\    marker: u8,
        \\};
        \\fn read(opts: Options) u8 { return opts.marker; }
        \\export fn start() u8 {
        \\    return read(.{ .label = .{ .text = "hello" }, .marker = 42 });
        \\}
    , "start", 42);
}

test "a tagged union field and its by-value parameter both lend their address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Addr = union(enum) { v4: u16, v6: u32 };
        \\const Socket = struct { handle: u64, address: Addr };
        \\fn read(address: *const Addr) u16 { return address.v4; }
        \\fn forward(dest: Addr) !void {
        \\    if (read(&dest) != 42) return error.Bad;
        \\}
        \\export fn start() u16 {
        \\    const local: Socket = .{ .handle = 7, .address = .{ .v4 = 42 } };
        \\    forward(local.address) catch return 0;
        \\    return read(&local.address);
        \\}
    , "start", 42);
}

test "extern union field addresses keep the declared child and const access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const AF = struct { const Family = u16; };
        \\const Net = struct {
        \\    const Child = extern struct { family: AF.Family, port: u16 };
        \\    const Other = extern struct { family: AF.Family, port: u16 };
        \\};
        \\const U = extern union { addr: Net.Child, word: u32 };
        \\fn run(u: *const U) u16 { return read(&u.addr); }
        \\export fn main() u16 {
        \\    var u: U = undefined;
        \\    u = U{ .addr = .{ .family = 7, .port = 43 } };
        \\    return run(&u);
        \\}
        \\fn read(p:
    ;
    const tail = ") u16 { return p.port; }";
    const recover = head ++ " *const Net.Child) u16 { const u: ";
    const check = " = @alignCast(@fieldParentPtr(\"addr\", p)); return if (@intFromPtr(u) == @intFromPtr(p)) p.port else 0; }";
    try tests.checkSource(&s, recover ++ "*const U" ++ check, "main", 43);
    try testing.expectError(error.TypeMismatch, s.begin(recover ++ "*U" ++ check, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " *Net.Child" ++ tail, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " *const Net.Other" ++ tail, "main"));
}

test "forwarding a message element keeps caller storage and rejects a shorter frame" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Message = struct { data: []u8, control: []u8 };
        \\fn write(m: *Message, bytes: []u8) void {
        \\    m.data = bytes[1..];
        \\    m.control = m.control[2..];
        \\}
        \\fn relay(items: []Message, bytes: []u8) void { write(&items[1], bytes); }
        \\const Ops = struct { f: *const fn ([]Message, []u8) void };
        \\export fn start() u8 { const o = Ops{ .f = edit }; _ = o; return 0; }
        \\fn edit(items: []Message, input: []u8) void {
    ;
    try s.begin(head ++ "relay(items, input); }", "start");
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:edit", &mem);
    const items = try mem.alloc(64, 8);
    const data = try mem.alloc(9, 1);
    const control = try mem.alloc(13, 1);
    try mem.store(items, 8, 99);
    try mem.store(items + 48, 8, control);
    try mem.store(items + 56, 8, 13);
    var frames: [6]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    _ = try graph.execute(&.{ items, 2, data, 9 }, &frames, &scratch, .{ .blocks = 64 }, &mem);
    try testing.expectEqual(99, try mem.load(items, 8));
    try testing.expectEqual(data + 1, try mem.load(items + 32, 8));
    try testing.expectEqual(8, try mem.load(items + 40, 8));
    try testing.expectEqual(control + 2, try mem.load(items + 48, 8));
    try testing.expectEqual(11, try mem.load(items + 56, 8));
    s.cancel();
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var tmp = [_]u8{ input[0], 9 }; relay(items, &tmp); }", "start"));
}

test "many-pointer message forwarding keeps caller storage and rejects local views" {
    const head =
        \\const Message = struct { data: []u8, control: []u8 };
        \\fn direct(messages: [*]Message, bytes: []u8) void { messages[1].data = bytes[1..]; }
        \\fn write(m: *Message, bytes: []u8) void { m.control = m.control[2..]; m.data = bytes[2..]; }
        \\fn indirect(messages: [*]Message, bytes: []u8) void { write(&messages[1], bytes); }
    ;
    const many =
        \\const Ops = struct { f: *const fn ([]Message, []u8) void };
        \\export fn start() u8 { const o = Ops{ .f = wrapped }; _ = o; return 0; }
        \\fn wrapped(items: []Message, input: []u8) void { edit(items.ptr, input); }
        \\fn edit(messages: [*]Message, input: []u8) void {
    ;
    const view =
        \\const Ops = struct { f: *const fn ([]Message, []u8) void };
        \\export fn start() u8 { const o = Ops{ .f = edit }; _ = o; return 0; }
        \\fn edit(messages: []Message, input: []u8) void { const ptr: [*]Message = messages.ptr;
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(head ++ many ++ "direct(messages, input); indirect(messages, input); }", "start");
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:edit", &mem);
    const items = try mem.alloc(64, 8);
    const input = try mem.alloc(9, 1);
    const control = try mem.alloc(13, 1);
    try mem.store(items, 8, 77);
    try mem.store(items + 48, 8, control);
    try mem.store(items + 56, 8, 13);
    var frames: [6]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    _ = try graph.execute(&.{ items, input, 9 }, &frames, &scratch, .{ .blocks = 64 }, &mem);
    try testing.expectEqual(77, try mem.load(items, 8));
    try testing.expectEqual(input + 2, try mem.load(items + 32, 8));
    try testing.expectEqual(7, try mem.load(items + 40, 8));
    try testing.expectEqual(control + 2, try mem.load(items + 48, 8));
    try testing.expectEqual(11, try mem.load(items + 56, 8));
    s.cancel();
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ many ++ "var tmp = [_]u8{input[0], 9}; direct(messages, &tmp); }", "start"));
    s.cancel();
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ many ++ "var tmp = [_]u8{input[0], 9}; indirect(messages, &tmp); }", "start"));
    s.cancel();
    try s.begin(head ++ view ++ "direct(ptr, input); indirect(ptr, input); }", "start");
    s.cancel();
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ view ++ "var tmp = [_]u8{input[0], 9}; direct(ptr, &tmp); }", "start"));
    s.cancel();
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ view ++ "var tmp = [_]u8{input[0], 9}; indirect(ptr, &tmp); }", "start"));
}

test "forwarding a message element through a const receiver cannot save a local frame" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const R = @import("state.zig");
        \\const Ops = struct { f: *const fn (*const R) void };
        \\export fn start() u8 { const o = Ops{ .f = edit }; _ = o; return 0; }
        \\fn write(m: *@import("api.zig").Message, data: []u8) void { m.data = data; }
        \\fn relay(r: *const R, bytes: []u8) void { write(&r.items[0], bytes); }
        \\fn edit(r: *const R) void { var tmp = [_]u8{ 3, 9 }; relay(r, &tmp); }
    ;
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "state.zig", .bytes = "const api = @import(\"api.zig\"); stamp: i96, items: []api.Message," },
        .{ .path = "api.zig", .bytes = "pub const Message = struct { data: []u8, control: []u8 };" },
    };
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "a nested const receiver can forward caller bytes but not a local frame" {
    const head =
        \\const Message = struct { data: []u8, control: []u8 };
        \\const R = struct { inner: struct { items: []Message } };
        \\fn write(m: *Message, bytes: []u8) void { m.data = bytes; }
        \\fn relay(r: *const R, bytes: []u8) void { write(&r.inner.items[0], bytes); }
        \\const Ops = struct { f: *const fn (*const R, []u8) void };
        \\export fn start() u8 { const o = Ops{ .f = edit }; _ = o; return 0; }
        \\fn edit(r: *const R, bytes: []u8) void {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(head ++ "relay(r, bytes); }", "start");
    s.cancel();
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var tmp = [_]u8{bytes[0]}; relay(r, &tmp); }", "start"));
}

test "a const record slice can reach a writable descendant" {
    const head =
        \\const Message = struct { data: []u8, control: []u8 };
        \\const Inner = struct { items: []Message };
        \\fn write(m: *Message, bytes: []u8) void { m.data = bytes; }
        \\fn relay(outer: []const Inner, bytes: []u8) void { write(&outer[0].items[0], bytes); }
        \\const Ops = struct { f: *const fn ([]const Inner, []u8) void };
        \\export fn start() u8 { const o = Ops{ .f = edit }; _ = o; return 0; }
        \\fn edit(outer: []const Inner, bytes: []u8) void {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(head ++ "relay(outer, bytes); }", "start");
    s.cancel();
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var tmp = [_]u8{bytes[0]}; relay(outer, &tmp); }", "start"));
    s.cancel();
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var local = [_]Inner{.{ .items = outer[0].items }}; var tmp = [_]u8{bytes[0]}; relay(&local, &tmp); }", "start"));
}

test "whole-record replacement cannot retain a local frame" {
    const head =
        \\const Message = struct { data: []u8, control: []u8 };
        \\fn relay(m: *Message, bytes: []u8) void { m.* = .{ .data = bytes, .control = m.control }; }
        \\const Ops = struct { f: *const fn (*Message, []u8) void };
        \\export fn start() u8 { const o = Ops{ .f = edit }; _ = o; return 0; }
        \\fn edit(m: *Message, bytes: []u8) void {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(head ++ "relay(m, bytes); }", "start");
    try testing.expect(s.state.building.units.get("root.zig:relay").?.retention.stores_descriptor);
    s.cancel();
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var tmp = [_]u8{bytes[0]}; relay(m, &tmp); }", "start"));
}

test "deferred record replacement can forward caller bytes but not the receiver's inline array" {
    const head =
        \\const Result = struct { items: []u8, count: u8 };
        \\const Writer = struct {
        \\    scratch: [2]u8 = undefined,
        \\    items: []u8,
        \\    count: u8,
        \\    fn take(w: *Writer) Result {
        \\        return .{ .items =
    ;
    const tail =
        \\        , .count = w.count };
        \\    }
        \\};
        \\fn write(out: *Result) void {
        \\    var w: Writer = .{ .items = out.items[1..], .count = 0 };
        \\    defer out.count += 1;
        \\    defer out.* = w.take();
        \\    w.count = 40;
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 9, 1 };
        \\    var out: Result = .{ .items = &bytes, .count = 0 };
        \\    write(&out);
        \\    return out.count + out.items[0];
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "w.items" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "&w.scratch" ++ tail, "start"));
}

test "record replacement checks the method's extra slice argument across edits" {
    const head =
        \\const Result = struct { items: []u8, count: u8 };
        \\const Writer = struct {
        \\    scratch: [2]u8 = undefined,
        \\    count: u8,
        \\    fn take(w: *Writer, items: []u8) Result {
        \\        return .{ .items = items, .count = w.count };
        \\    }
        \\};
        \\fn write(out: *Result) void {
        \\    var w: Writer = .{ .count = 40 };
        \\    out.* = w.take(
    ;
    const tail =
        \\    );
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 9, 2 };
        \\    var out: Result = .{ .items = &bytes, .count = 0 };
        \\    write(&out);
        \\    return out.count + out.items[0];
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "out.items[1..]" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "&w.scratch" ++ tail, "start"));
}

test "deferred reset uses the destination factory specialization and requires writable storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const ns = @import("cell.zig");
        \\fn reset(comptime flag: bool, ptr: *ns.Box(u8, flag)) void {
        \\    defer ptr.* = .empty;
        \\}
        \\export fn start() u8 {
    ;
    const tail = " return b.n; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "var b = ns.Box(u8, true).init(); reset(true, &b);" ++ tail },
        .{ .path = "cell.zig", .bytes =
        \\pub fn Box(comptime T: type, comptime flag: bool) type {
        \\    return struct {
        \\        n: T,
        \\        const Self = @This();
        \\        pub const enabled = flag;
        \\        pub const empty: Self = .{ .n = 13 };
        \\        pub fn init() Self { return .{ .n = 41 }; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 13);
    files[0].bytes = head ++ "var b = ns.Box(u8, true).init(); reset(false, &b);" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ "const b = ns.Box(u8, true).init(); reset(true, &b);" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "deferred record replacement observes the writer on both exits of a mapped error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const ns = struct { const inner = struct { fn Result(comptime T: type, comptime _: bool) type { return T; } }; };
        \\fn Result(comptime _: type, comptime _: bool) type { return u8; }
        \\var log: u32 = 0;
        \\fn mark(n: u32) void { log = log * 10 + n; }
        \\fn limit(n: usize, comptime flag: bool) ns.inner.Result(usize, flag) { mark(3); return n; }
        \\const List = struct { items: []u8, capacity: usize };
        \\const Writer = struct {
        \\    buffer: []u8, end: usize,
        \\    fn print(w: *Writer, fail: bool) error{WriteFailed}!void {
        \\        mark(1);
        \\        w.end = 1;
        \\        if (fail) return error.WriteFailed;
        \\        w.end = 2;
        \\    }
        \\};
        \\const Owner = struct {
        \\    writer: Writer,
        \\    fn take(a: *Owner) List {
        \\        const w = &a.writer;
        \\        const result: List = .{ .items = w.buffer[0..limit(w.end, true)], .capacity = w.buffer.len };
        \\        w.buffer = &.{};
        \\        w.end = 0;
        \\        return result;
        \\    }
        \\};
        \\fn write(out: *List, fail: bool) error{OutOfMemory}!void {
        \\    var aw: Owner = .{ .writer = .{ .buffer = out.items, .end = 0 } };
        \\    defer mark(@intCast(out.items.len + 4));
        \\    defer out.* = aw.take();
        \\    defer mark(2);
        \\    return aw.writer.print(fail) catch |err| switch (err) {
        \\        error.WriteFailed => return error.OutOfMemory,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 9, 8 };
        \\    var out: List = .{ .items = &bytes, .capacity = 2 };
        \\    write(&out, false) catch return 1;
        \\    if (log != 1236) return 2;
        \\    write(&out, true) catch {
        \\        if (log != 12361235) return 3;
        \\        return out.items[0];
        \\    };
        \\    return 4;
        \\}
    , "start", 9);
}

test "a call borrows the indexed record from a slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { n: u32 };
        \\fn write(item: *Item) void { item.n = 40; }
        \\fn edit(items: []
    ;
    const tail =
        \\Item, i: usize) void { write(&items[i]); }
        \\export fn start() u32 {
        \\    var items = [_]Item{ .{ .n = 2 }, .{ .n = 7 } };
        \\    edit(&items, 1);
        \\    return items[0].n + items[1].n;
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ tail, "start"));
}

test "a for capture borrows a record but cannot retain loop-local bytes through a relay" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { data: []u8 };
        \\fn relay(item: *Item, bytes: []u8) void { leaf(item, bytes); }
        \\fn edit(items: []
    ;
    const body =
        \\Item) void {
        \\    var bytes = [_]u8{ 2, 7 };
        \\    for (items, 0..) |*item, i| relay(item, bytes[i..]);
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 10, 23 };
        \\    var items = [_]Item{ .{ .data = a[0..1] }, .{ .data = a[1..] } };
        \\    edit(&items);
        \\    return a[0] + a[1];
        \\}
        \\fn leaf(item: *Item, bytes: []u8) void {
    ;
    const update = "item.data[0] += bytes[0]; }";
    try tests.checkSource(&s, head ++ body ++ update, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ body ++ "const copy = item; copy.data = bytes; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ body ++ update, "start"));
}

test "generic pointer parameters follow the callee's imported file type across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const fields = "slice: []const u8, offset: usize, skipped: usize,";
    const take =
        \\pub fn take(comptime T: type, s: *Stream, n: usize) T {
        \\    s.offset += n;
        \\    return s.slice[s.offset];
        \\}
    ;
    const cursor = "const Stream = @import(\"Cursor.zig\");";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Stream = @import("Cursor.zig");
        \\const take = @import("use.zig").take;
        \\export fn start() u8 {
        \\    var s = Stream{ .slice = "abcd", .offset = 0, .skipped = 5 };
        \\    if (take(u16, &s, 2) != 'c' or s.offset != 2) return 1;
        \\    return take(u8, &s, 1);
        \\}
        },
        .{ .path = "use.zig", .bytes = cursor ++ take },
        .{ .path = "Cursor.zig", .bytes = fields },
        .{ .path = "Other.zig", .bytes = fields },
    };
    try tests.checkFiles(&s, &files, "start", 'd');
    files[1].bytes = "const Stream = @import(\"Other.zig\");" ++ take;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = cursor ++ take;
    try tests.checkFiles(&s, &files, "start", 'd');
}

test "many pointer parameters follow imported record aliases across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\pub const Item = extern struct { n: usize };
        \\pub const Other = extern struct { n: usize };
        \\export fn start() usize {
        \\    const items = [_]Item{ .{ .n = 3 }, .{ .n = 39 } };
        \\    return @import("sum.zig").sum(&items);
        \\}
    ;
    const head = "const Item = @import(\"root.zig\").Item; pub fn sum(p: ";
    const body = ") usize { return p[0].n + p[1].n; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "sum.zig", .bytes = head ++ "[*]const Item" ++ body },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = head ++ "[*]Item" ++ body;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = head ++ "[*]const @import(\"root.zig\").Other" ++ body;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "projected union tag aliases preserve the declaring union across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\const Pending = api.Op.Pending;
        \\const Raw = extern struct { tag: u8 };
        \\fn check(raw: *const anyopaque) u8 {
        \\    const p: *const Pending = @ptrCast(@alignCast(raw));
        \\    const Tag = @typeInfo(
    ;
    const tail =
        \\).@"union".tag_type.?;
        \\    if (p.tag == Tag.read) return 42;
        \\    return 1;
        \\}
        \\export fn start() u8 { const raw = Raw{ .tag = 1 }; return check(&raw); }
    ;
    const api = "pub const Op = union(enum) {";
    const members =
        \\    pub const Tag = @typeInfo(Op).@"union".tag_type.?;
        \\    pub const Pending = struct { tag: Tag };
        \\};
        \\pub const Other = union(enum) { idle, read: u32 };
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "api.Op" ++ tail },
        .{ .path = "api.zig", .bytes = api ++ "idle, read: u32," ++ members },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "api.Other" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = root ++ "api.Op" ++ tail;
    files[1].bytes = api ++ "read: u32, idle," ++ members;
    try tests.checkFiles(&s, &files, "start", 1);
}

test "tagged union field layout follows nested records with declarations across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\pub const State = struct { op: Op, marker: u8 };
        \\const Op = union(enum) {
        \\    idle, read: Read,
        \\    const Read = struct {
        \\        pub const Error = error{Closed};
        \\        data: []const u8,
    ;
    const tail = "}; };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const State = @import("api.zig").State;
        \\const Raw = extern struct { a: u64, b: u64, c: u64, d: u64, e: u64 };
        \\fn read(raw: *const anyopaque) u8 {
        \\    const p: *const State = @ptrCast(@alignCast(raw));
        \\    return p.marker;
        \\}
        \\export fn start() u8 {
        \\    const data = Raw{ .a = 0, .b = 0, .c = 0, .d = 37, .e = 42 };
        \\    return read(&data);
        \\}
        },
        .{ .path = "api.zig", .bytes = api ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 37);
    files[1].bytes = api ++ "offset: u64," ++ tail;
    try tests.checkFiles(&s, &files, "start", 42);

    const selected =
        \\const builtin = @import("builtin");
        \\pub const State = struct { op: Op, marker: u8 };
        \\const Op = union(enum) {
        \\    idle, read: Read,
        \\    const Read = switch (builtin.os.tag) {
        \\        .windows => noreturn,
    ;
    const fallback = "else => struct { data: []const u8, pub const Result = i32; }," ++ tail;
    files[1].bytes = selected ++ fallback;
    try tests.checkFiles(&s, &files, "start", 37);
    files[1].bytes = selected ++ ".linux => struct { data: []const u8, offset: u64 }," ++ fallback;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "nested union field selection preserves the declaration and mutable slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Options = @import("options.zig").Options;
        \\fn edit(p: *Options) u8 {
        \\    const old = p.stdin;
        \\    p.stdin = .ignore;
        \\    if (old != .pipe or p.stdin != .ignore) return 1;
        \\    p.stdout = old;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    var opts = Options{ .stdin = .pipe };
        \\    if (opts.stdout != .inherit) return 2;
        \\    const result = edit(&opts);
        \\    if (opts.stdout != .pipe or opts.stdin != .ignore) return 3;
        \\    return result;
        \\}
    ;
    const head =
        \\const File = struct { handle: i32 };
        \\pub const Options = struct {
        \\    stdin: StdIo = .inherit,
        \\    stdout: StdIo = .inherit,
        \\    pub const StdIo = union(enum) {
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "options.zig", .bytes = head ++ "inherit, file: File, ignore, pipe }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = head ++ "pipe, inherit, file: File, ignore }; };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes =
        \\const File = struct { handle: i32 };
        \\pub const Options = struct {
        \\    stdin: StdIo = .inherit,
        \\    stdout: Other = .inherit,
        \\    const StdIo = union(enum) { pipe, inherit, file: File, ignore };
        \\    const Other = union(enum) { pipe, inherit, file: File, ignore };
        \\};
    ;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "nested enum stores through an incomplete pointer keep the field's type and offset" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Storage = union { i: u32, j: u32 };
        \\const Raw = struct { pad: []u32, a: u32, b: u32 };
        \\const Index = enum(u32) { none = 0xffffffff, _ };
        \\const List = struct { head: Index, tail: Index };
        \\const Batch = struct { pad: []Storage, list: List };
        \\fn link(raw: *anyopaque) void {
        \\    const b: *Batch = @ptrCast(@alignCast(raw));
        \\    update(b);
        \\}
        \\export fn start() u32 {
        \\    var buf = [_]u32{ 1, 2 };
        \\    var data = Raw{ .pad = &buf, .a = 13, .b = 42 };
        \\    link(&data);
        \\    if (data.b != 0xffffffff or data.pad.len != 2) return 0;
        \\    return data.a;
        \\}
    ;
    try tests.checkSource(&s, source ++
        \\fn update(b: *Batch) void {
        \\    b.list.head = b.list.tail;
        \\    b.list.tail = .none;
        \\}
    , "start", 42);
    try tests.checkSource(&s, source ++
        \\fn update(b: *Batch) void {
        \\    b.list = .{ .head = b.list.tail, .tail = .none };
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++
        \\const Wrong = enum(u32) { none = 0xffffffff, _ };
        \\fn update(b: *Batch) void { b.list.head = Wrong.none; }
    , "start"));
}

test "a pointer initializes a record payload in an inline union field" {
    const source =
        \\const Item = struct { n: u32 };
        \\const State = struct { pad: i96, choice: union { other: u64, item: Item } };
        \\fn edit(p: *State) u32 {
        \\    const item = Item{ .n = 42 };
        \\    p.choice = .{ .item = item };
        \\    return p.choice.item.n;
        \\}
        \\const Ops = struct { f: *const fn (*State) u32 };
        \\export fn start() u8 { const o = Ops{ .f = edit }; _ = o; return 0; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "start");
    const State = struct { pad: i96, choice: union { other: u64, item: struct { n: u32 } } };
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:edit", &mem);
    const ptr = try mem.alloc(@sizeOf(State), @alignOf(State));
    try mem.store(ptr, 8, 29);
    var frames: [4]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    try testing.expectEqual(42, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem));
    try testing.expectEqual(29, try mem.load(ptr, 8));
}

test "an incomplete pointer stores a selected tagged union field" {
    const source =
        \\const Mode = union(enum) { off, on, unavailable: noreturn };
        \\const State = struct { pad: i96, mode: Mode, saved: Mode };
        \\fn edit(p: *State) void {
        \\    p.mode = .off;
        \\    const old = p.mode;
        \\    p.mode = .on;
        \\    p.saved = old;
        \\}
        \\const Ops = struct { f: *const fn (*State) void };
        \\export fn start() u8 { const o = Ops{ .f = edit }; _ = o; return 0; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "start");
    const Mode = union(enum) { off, on, unavailable: noreturn };
    const State = struct { pad: i96, mode: Mode, saved: Mode };
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:edit", &mem);
    const ptr = try mem.alloc(@sizeOf(State), @alignOf(State));
    try mem.store(ptr, 8, 29);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    _ = try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem);
    try testing.expectEqual(@backingInt(@as(Mode, .on)), try mem.load(ptr + @offsetOf(State, "mode"), 1));
    try testing.expectEqual(@backingInt(@as(Mode, .off)), try mem.load(ptr + @offsetOf(State, "saved"), 1));
    try testing.expectEqual(29, try mem.load(ptr, 8));
}

test "defaulted field reads use the live error union and optional slice" {
    const source =
        \\const Item = struct { n: u32 };
        \\const Fields = struct { path: ?[:0]const u8 = null, item: error{Other,Bad}!Item = error.Other };
        \\const State = struct { pad: u64, fields: Fields };
        \\fn get(ctx: ?*anyopaque) error{Bad,Other}!Item {
        \\    const p: *State = @ptrCast(@alignCast(ctx));
        \\    return p.fields.item;
        \\}
        \\fn read(ctx: ?*anyopaque) u32 {
        \\    const p: *State = @ptrCast(@alignCast(ctx));
        \\    const path = p.fields.path orelse return 11;
        \\    const item = get(ctx) catch |err| return if (err == error.Bad) 22 else 33;
        \\    return item.n + path[0];
        \\}
        \\const Ops = struct { f: *const fn (?*anyopaque) u32 };
        \\export fn start() u8 { const o = Ops{ .f = read }; _ = o; return 0; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "start");
    const Fields = struct { path: ?[:0]const u8, item: error{ Other, Bad }!struct { n: u32 } };
    const State = struct { pad: u64, fields: Fields };
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:read", &mem);
    const ptr = try mem.alloc(@sizeOf(State), @alignOf(State));
    const path = ptr + @offsetOf(State, "fields") + @offsetOf(Fields, "path");
    const item = ptr + @offsetOf(State, "fields") + @offsetOf(Fields, "item");
    var frames: [4]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    try mem.store(path, 8, 0);
    try testing.expectEqual(11, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 32 }, &mem));
    try mem.store(path, 8, try mem.input("A\x00", 1));
    try mem.store(path + 8, 8, 1);
    try mem.store(item + 4, 2, 1);
    try testing.expectEqual(33, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 32 }, &mem));
    try mem.store(item + 4, 2, 2);
    try testing.expectEqual(22, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 32 }, &mem));
    try mem.store(item + 4, 2, 0);
    try mem.store(item, 4, 1000);
    try testing.expectEqual(1065, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 32 }, &mem));
}

test "assignment label initializes both orders of an error union field" {
    const source =
        \\const Big = struct { handle: u32, flag: bool };
        \\const Small = struct { n: u8 };
        \\const State = struct { pad: i96, big: error{Other,Bad}!Big, small: error{Bad}!Small };
        \\fn parse(n: u32) error{Invalid}!u32 { if (n == 0) return error.Invalid; return n; }
        \\fn edit(p: *State, n: u32) void {
        \\    p.big = out: { break :out .{ .handle = parse(n) catch break :out error.Bad, .flag = true }; };
        \\    p.small = .{ .n = 67 };
        \\}
        \\const Ops = struct { f: *const fn (*State, u32) void };
        \\export fn start() u8 { const o = Ops{ .f = edit }; _ = o; return 0; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "start");
    const Big = struct { handle: u32, flag: bool };
    const Small = struct { n: u8 };
    const State = struct { pad: i96, big: error{ Other, Bad }!Big, small: error{Bad}!Small };
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:edit", &mem);
    const ptr = try mem.alloc(@sizeOf(State), @alignOf(State));
    for (0..@sizeOf(State)) |i| try mem.store(ptr + i, 1, 0xaa);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    const big = ptr + @offsetOf(State, "big");
    const small = ptr + @offsetOf(State, "small");
    _ = try graph.execute(&.{ ptr, 0 }, &frames, &scratch, .{ .blocks = 16 }, &mem);
    try testing.expectEqual(2, try mem.load(big + @sizeOf(Big), 2));
    try testing.expectEqual(0xaa, try mem.load(big + @offsetOf(Big, "flag"), 1));
    try testing.expectEqual(67, try mem.load(small + 2, 1));
    _ = try graph.execute(&.{ ptr, 1234 }, &frames, &scratch, .{ .blocks = 16 }, &mem);
    try testing.expectEqual(1234, try mem.load(big, 4));
    try testing.expectEqual(1, try mem.load(big + @offsetOf(Big, "flag"), 1));
    try testing.expectEqual(0, try mem.load(big + @sizeOf(Big), 2));
    try testing.expectEqual(0, try mem.load(small, 2));
    try testing.expectEqual(67, try mem.load(small + 2, 1));
    try testing.expectEqual(0xaa, try mem.load(ptr, 1));
}

test "reflected sentinel slice store preserves the selected descriptor and rejects unsafe writes" {
    const head =
        \\const Fields = struct { a: ?[:0]const u8 = null, b: ?[:0]const u8 = null };
        \\const State = struct { pad: i96, fields: Fields };
    ;
    const body =
        \\fn edit(p: *State, value: [:0]const u8) void {
        \\    inline for (@typeInfo(Fields).@"struct".field_names) |name| {
        \\        if (name[0] == 'b') @field(p.fields, name) = value;
        \\    }
        \\}
    ;
    const tail =
        \\fn call(p: *State) void { edit(p, "xyz"); }
        \\const Ops = struct { f: *const fn (*State) void };
        \\export fn start() u8 { const o = Ops{ .f = call }; _ = o; return 0; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(head ++ body ++ tail, "start");
    const Fields = struct { a: ?[:0]const u8, b: ?[:0]const u8 };
    const State = struct { pad: i96, fields: Fields };
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:edit", &mem);
    const bytes = try mem.input("xyz\x00", 1);
    const ptr = try mem.alloc(@sizeOf(State), @alignOf(State));
    const fields = ptr + @offsetOf(State, "fields");
    try mem.store(fields + @offsetOf(Fields, "a"), 8, 0);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    _ = try graph.execute(&.{ ptr, bytes, 3 }, &frames, &scratch, .{ .blocks = 16 }, &mem);
    try testing.expectEqual(0, try mem.load(fields + @offsetOf(Fields, "a"), 8));
    try testing.expectEqual(bytes, try mem.load(fields + @offsetOf(Fields, "b"), 8));
    try testing.expectEqual(3, try mem.load(fields + @offsetOf(Fields, "b") + 8, 8));
    s.cancel();
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\fn edit(p: *const State, value: [:0]const u8) void {
        \\    @field(p.fields, "b") = value;
        \\}
    ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\fn edit(p: *State, value: [:0]const u8) void {
        \\    const plain: []const u8 = value;
        \\    @field(p.fields, "b") = plain;
        \\}
    ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++
        \\fn edit(p: *State, value: [:0]const u8) void {
        \\    var buf: [1:0]u8 = .{value[0]};
        \\    @field(p.fields, "b") = &buf;
        \\}
    ++ tail, "start"));
}

test "tagged union field orelse tries recovery only on absence" {
    const source =
        \\const Mode = union(enum) {
        \\    off, on, unavailable: Payload,
        \\    const Payload = if (@import("builtin").os.tag == .linux) noreturn else u64;
        \\    fn detect(p: *State) error{Failed}!Mode {
        \\        p.calls += 1;
        \\        if (p.calls > 1) return error.Failed;
        \\        return .on;
        \\    }
        \\};
        \\const State = struct { pad: i96, mode: Mode, calls: u8 };
        \\inline fn update(p: *State, m: ?Mode) error{Failed}!void {
        \\    if (p.calls != 3) {
        \\        p.mode = m orelse try .detect(p);
        \\    }
        \\}
        \\fn edit(p: *State, m: ?Mode) error{Failed}!void {
        \\    try update(p, m);
        \\    p.calls += 4;
        \\}
        \\const Ops = struct { f: *const fn (*State, ?Mode) error{Failed}!void };
        \\export fn start() u8 { const o = Ops{ .f = edit }; _ = o; return 0; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "start");
    const Mode = union(enum) { off, on, unavailable: noreturn };
    const State = struct { pad: i96, mode: Mode, calls: u8 };
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:edit", &mem);
    const ptr = try mem.alloc(@sizeOf(State), @alignOf(State));
    const mode = ptr + @offsetOf(State, "mode");
    const calls = ptr + @offsetOf(State, "calls");
    const supplied = try mem.alloc(@sizeOf(Mode), @alignOf(Mode));
    try mem.store(supplied, 1, 0);
    try mem.store(calls, 1, 0);
    var frames: [4]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    try testing.expectEqual(0, try graph.execute(&.{ ptr, 0 }, &frames, &scratch, .{ .blocks = 32 }, &mem));
    try testing.expectEqual(1, try mem.load(mode, 1));
    try testing.expectEqual(5, try mem.load(calls, 1));
    try mem.store(calls, 1, 1);
    try testing.expectEqual(0, try graph.execute(&.{ ptr, supplied }, &frames, &scratch, .{ .blocks = 32 }, &mem));
    try testing.expectEqual(0, try mem.load(mode, 1));
    try testing.expectEqual(5, try mem.load(calls, 1));
    try mem.store(calls, 1, 1);
    try testing.expectEqual(1, try graph.execute(&.{ ptr, 0 }, &frames, &scratch, .{ .blocks = 32 }, &mem));
    try testing.expectEqual(0, try mem.load(mode, 1));
    try testing.expectEqual(2, try mem.load(calls, 1));
    try mem.store(calls, 1, 3);
    try testing.expectEqual(0, try graph.execute(&.{ ptr, 0 }, &frames, &scratch, .{ .blocks = 32 }, &mem));
    try testing.expectEqual(0, try mem.load(mode, 1));
    try testing.expectEqual(7, try mem.load(calls, 1));
}

test "erased contexts cast to aligned many pointers to imported records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const types = @import("types.zig");
        \\const Ops = struct { probe: *const fn (?*anyopaque) i32 };
        \\fn ops() Ops { return .{ .probe = probe }; }
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
        \\fn probe(ctx: ?*anyopaque) i32 {
        \\    const p = ctx orelse return -1;
        \\    const rows: [*]types.Row = @ptrCast(@alignCast(p));
        \\    rows[1].event = 19;
        \\    return rows[1].id;
        \\}
        },
        .{ .path = "types.zig", .bytes = "pub const Row = extern struct { id: i32, flags: i16, event: i16 = undefined };" },
    };
    try s.beginFiles(&files, "start");
    const replay = try s.state.building.units.get("root.zig:probe").?.state.ready.prepareReplay();
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const ptr = try mem.alloc(24, 8) + 4;
    try mem.store(ptr + 8, 4, 73);
    var scratch: [128]u64 = undefined;
    try testing.expectEqual(73, try replay.executeMemory(&.{ptr}, &.{}, &scratch, 32, &mem, &.{}));
    try testing.expectEqual(19, try mem.load(ptr + 14, 2));
    try testing.expectError(error.ReachedUnreachable, replay.executeMemory(&.{ptr + 2}, &.{}, &scratch, 32, &mem, &.{}));
    try s.generate();
    testing.allocator.free(try s.finish());

    const head =
        \\const Row = extern struct { id: i32 };
        \\export fn start() i32 { return read(null); }
    ;
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\fn read(ctx: ?*const anyopaque) i32 {
        \\    const p = ctx orelse return -1;
        \\    const rows: [*]Row = @ptrCast(@alignCast(p));
        \\    return rows[0].id;
        \\}
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\fn read(ctx: ?*anyopaque) i32 {
        \\    const p = ctx orelse return -1;
        \\    const rows: [*]const Row = @ptrCast(@alignCast(p));
        \\    rows[0].id = 1;
        \\    return rows[0].id;
        \\}
    , "start"));
}

test "a record returned with a pointer parameter borrows the caller's storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Child = struct { n: u32 };
        \\const View = struct { ptr: *Child };
        \\fn view(p: *Child) View { return .{ .ptr = p }; }
    ;
    try tests.checkSource(&s, prefix ++
        \\export fn start() u32 {
        \\    var c = Child{ .n = 11 };
        \\    const v = view(&c);
        \\    v.ptr.n = 42;
        \\    return c.n;
        \\}
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++
        \\fn bad() View { var c = Child{ .n = 11 }; return view(&c); }
        \\export fn start() u32 { return bad().ptr.n; }
    , "start"));
}

test "a returned record borrows through a pointer field of a value parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Child = struct { n: u32 };
        \\const Owner = struct { pad: u64, child: Child };
    ;
    const view = "const View = struct { ptr: *Child };";
    const body =
        \\fn view(h: Handle) View { return .{ .ptr = &h.owner.child }; }
        \\fn edit(p: *Owner) void {
        \\    const h = Handle{ .owner = p };
        \\    const v = view(h);
        \\    v.ptr.n = 42;
        \\}
        \\export fn start() u32 {
        \\    var owner = Owner{ .pad = 7, .child = .{ .n = 11 } };
        \\    edit(&owner);
        \\    return owner.child.n;
        \\}
    ;
    const handle = "const Handle = struct { owner: *Owner };";
    try tests.checkSource(&s, types ++ handle ++ view ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(types ++ view ++ "const Handle = struct { owner: *const Owner };" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(types ++ handle ++
        "const Other = struct { n: u32 }; const View = struct { ptr: *Other };" ++ body, "start"));
}

test "a returned record can borrow a naturally aligned child of a writable pointer parameter" {
    const types =
        \\const Child = struct { n: u64 };
        \\const Other = struct { n: u64 };
        \\const View = struct { child: *Child };
        \\const Owner = struct { pad: i96, child:
    ;
    const bridge =
        \\) error{Failed}!View { return .{ .child = &p.child }; }
        \\fn bridge(ctx: *anyopaque) error{Failed}!View {
        \\    const p: *Owner = @ptrCast(@alignCast(ctx));
        \\    return view(p);
        \\}
    ;
    const entry =
        \\const Ops = struct { f: *const fn (*anyopaque) error{Failed}!View };
        \\export fn start() u8 { const o = Ops{ .f = bridge }; _ = o; return 0; }
    ;
    const body = " }; fn view(p: *Owner" ++ bridge;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(types ++ "Child" ++ body ++ entry, "start");
    const Owner = struct { pad: i96, child: struct { n: u64 } };
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:bridge", &mem);
    const ptr = try mem.alloc(@sizeOf(Owner), @alignOf(Owner));
    const dest = try mem.alloc(8, 8);
    var frames: [4]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    try testing.expectEqual(0, try graph.execute(&.{ ptr, dest }, &frames, &scratch, .{ .blocks = 16 }, &mem));
    try testing.expectEqual(ptr + @offsetOf(Owner, "child"), try mem.load(dest, 8));
    try s.generate();
    testing.allocator.free(try s.finish());
    try testing.expectError(error.TypeMismatch, s.begin(types ++ "Other" ++ body ++ entry, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(types ++ "Child align(1)" ++ body ++ entry, "start"));
    inline for (.{ "*const Owner", "*align(1) Owner" }) |param| {
        const changed = types ++ "Child }; fn view(p: " ++ param ++ bridge ++ entry;
        try testing.expectError(error.TypeMismatch, s.begin(changed, "start"));
    }
    try testing.expectError(error.UnsupportedBody, s.begin(types ++ "Child" ++ body ++
        \\const Backing = struct { a: u64, b: u64, c: u64, d: u64 };
        \\fn escape() error{Failed}!View {
        \\    var b: Backing align(16) = undefined;
        \\    return bridge(&b);
        \\}
        \\export fn start() u8 { _ = escape() catch return 1; return 0; }
    , "start"));
}

test "an empty callback error set widens to anyerror at runtime and comptime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn ok() error{}!void {}
        \\fn invoke(f: *const fn () anyerror!void) u8 {
        \\    const result = f();
        \\    result catch return 1;
        \\    return 42;
        \\}
        \\fn run() u8 {
        \\    var ptr = &ok;
        \\    _ = &ptr;
        \\    return invoke(ptr);
        \\}
    ;
    try tests.checkSource(&s, source ++ "\nexport fn start() u8 { return run(); }", "start", 42);
    try tests.checkSource(&s, source ++ "\nexport fn start() u8 { return comptime run(); }", "start", 42);
}

test "comptime indirect calls distinguish targets with the same signature" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn first() error{}!u8 { return 40; }
        \\fn second() error{}!u8 { return 2; }
        \\fn invoke(f: *const fn () anyerror!u8) u8 { return f() catch 99; }
        \\export fn start() u8 { return comptime invoke(first) + invoke(second); }
    , "start", 42);
}

test "callback widening preserves the payload and never narrows anyerror" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn invoke(f: *const fn () anyerror!u8) u8 { return f() catch 1; }
        \\export fn start() u8 { return invoke(read); }
    ;
    try tests.checkSource(&s, source ++ "\nfn read() error{}!u8 { return 42; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "\nfn read() error{}!u16 { return 42; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn read() anyerror!void { return error.Bad; }
        \\fn invoke(f: *const fn () error{}!void) void { f() catch unreachable; }
        \\export fn start() u8 { invoke(read); return 42; }
    , "start"));
}

test "generic many pointers preserve indexed alignment across calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var i: usize = 0;
    _ = &i;
    inline for (.{ u8, u16, u32, u64 }, .{ 8, 16, 2, 1 }, .{ 0, 2, 3, 1 }) |T, a, offset| {
        const p: [*]align(a) T = @ptrFromInt(64);
        const fixed = @typeInfo(@TypeOf(&p[offset])).pointer.attrs.@"align" orelse @alignOf(T);
        const dynamic = @typeInfo(@TypeOf(&p[i])).pointer.attrs.@"align" orelse @alignOf(T);
        const source = std.fmt.comptimePrint(
            \\fn check(p: [*]align({0d}) {1s}, i: usize, comptime P: type) usize {{
            \\    if (@TypeOf(&p[{2d}]) != *align({3d}) {1s}) return 1;
            \\    if (@TypeOf(&p[i]) != P) return 2;
            \\    return @intFromPtr(&p[i]) - @intFromPtr(p);
            \\}}
            \\export fn start() usize {{
            \\    var buf: [4]{1s} align({0d}) = undefined;
            \\    return check(&buf, 3, *align({4d}) {1s});
            \\}}
        , .{ a, @typeName(T), offset, fixed, dynamic });
        try tests.checkSource(&s, source, "start", 3 * @sizeOf(T));
    }
}

test "widening an indexed pointer needs both alignment and remaining storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u32 {
        \\    var buf align(8) = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8, 9 };
        \\    const p = @as(*u32, @ptrCast(&buf[
    ;
    const tail = "])); return p.*; }";
    try tests.checkSource(&s, head ++ "0" ++ tail, "start", 0x04030201);
    try tests.checkSource(&s, head ++ "4" ++ tail, "start", 0x08070605);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "2" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "8" ++ tail, "start"));
}

test "widening a byte slice element checks the index and the resulting alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn read(bytes: []u8, offset: usize) u32 {
        \\    return @as(*u32, @ptrCast(@alignCast(&bytes[offset]))).*;
        \\}
        \\export fn start() u32 {
        \\    var buf align(4) = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
        \\    return read(
    ;
    try tests.checkSource(&s, head ++ "&buf, 4); }", "start", 0x08070605);
    try tests.checkSource(&s, head ++ "&buf, 1); }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s, head ++ "buf[0..7], 4); }", "start", 0x08070605);
    try tests.checkSource(&s, head ++ "buf[0..4], 4); }", "start", error.OutOfBounds);
}

test "a packed slice after an extern header preserves the element identity and bounds" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Pool = extern struct {
        \\    next: ?*Pool,
        \\    fn entries(p: *Pool, n: usize) []Entry {
        \\        return @as([*]Entry, @ptrCast(p))[1..][0..n];
        \\    }
        \\    const Entry = packed struct(usize) {
        \\        flags: Kind, high: u62,
        \\        const Kind = enum(u2) { free, used };
        \\        comptime {
        \\            if (@alignOf(Entry) < required) @compileError("alignment");
        \\        }
        \\    };
        \\};
        \\const Other = packed struct(usize) { flags: u2, high: u62 };
    ;
    const pool = types ++ "fn get(p: *Pool, i: usize) error{Bad}!*";
    const body =
        \\ { return &p.entries(3)[i]; }
        \\export fn start() usize {
        \\    var data: [4]usize = undefined;
        \\    const p: *Pool = @ptrFromInt(@intFromPtr(&data));
        \\    return @intFromPtr(get(p,
    ;
    const head = pool ++ "Pool.Entry" ++ body;
    const end = ") catch unreachable) - @intFromPtr(&data); } const required = ";
    const tail = end ++ "4;";
    try tests.checkSource(&s, head ++ "2" ++ tail, "start", 24);
    try tests.checkSource(&s, head ++ "3" ++ tail, "start", error.OutOfBounds);
    try testing.expectError(error.ComptimeError, s.begin(head ++ "2" ++ end ++ "16;", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(pool ++ "Other" ++ body ++ "2" ++ tail, "start"));
    // Reach Entry by the unqualified result type of entries, without a
    // Pool.Entry lookup first. The same comptime check must still run.
    const bare = types ++
        \\export fn start() u8 {
        \\    var data = [_]usize{ 0, 168 };
        \\    const p: *Pool = @ptrFromInt(@intFromPtr(&data));
        \\    for (p.entries(1)) |*entry| return @intCast(entry.high);
        \\    return 0;
        \\}
        \\const required =
    ;
    try tests.checkSource(&s, bare ++ "8;", "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(bare ++ "16;", "start"));
}

test "record array field addresses check bounds and use the padded stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Item = struct { _: void align(32) = {}, index: usize };
        \\const Pool = struct { items: [3]Item, tail: usize };
    ;
    const body =
        \\fn get(p: *Pool, i: usize) *Item {
        \\    if (p.items.len != 3) unreachable;
        \\    return &p.items[i];
        \\}
        \\export fn start() usize {
        \\    var data: [128]u8 align(32) = undefined;
        \\    const p: *Pool = @ptrFromInt(@intFromPtr(&data));
        \\    return @intFromPtr(get(p,
    ;
    const tail = ")) - @intFromPtr(&data); }";
    try tests.checkSource(&s, types ++ body ++ "2" ++ tail, "start", 64);
    try tests.checkSource(&s, types ++ body ++ "3" ++ tail, "start", error.OutOfBounds);
    const linked =
        \\const Item = struct { _: void align(32) = {}, link: *usize };
        \\const Pool = struct { items: [3]Item, tail: usize };
    ;
    try tests.checkSource(&s, linked ++ body ++ "1" ++ tail, "start", 32);
    try testing.expectError(error.TypeMismatch, s.begin(types ++
        \\fn get(p: *const Pool) *Item { return &p.items[1]; }
        \\export fn start() usize { return @intFromPtr(get(@ptrFromInt(4096))); }
    , "start"));
}

test "array field borrows keep nominal element, length and mutability without storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = struct {
        \\    items: [4]Item,
        \\    const Item = struct {};
        \\    const Other = struct {};
        \\};
        \\fn check() usize {
        \\    var a: Box = .{ .items = undefined };
        \\    const b: Box = .{ .items = undefined };
        \\    if (@TypeOf(a.items[0..]) != *[4]Box.Item) return 1;
        \\    if (@TypeOf(b.items[0..]) != *const [4]Box.Item) return 2;
        \\    if (@TypeOf(a.items[0..]) == *[4]Box.Other) return 3;
        \\    if (@TypeOf(a.items[0..]) == *[3]Box.Item) return 4;
        \\    if (@typeInfo(@TypeOf(a.items[0..])).pointer.attrs.@"const") return 5;
        \\    if (!@typeInfo(@TypeOf(b.items[0..])).pointer.attrs.@"const") return 6;
        \\    const A = @typeInfo(@TypeOf(a.items[0..])).pointer.child;
        \\    if (@typeInfo(A).array.child != Box.Item) return 7;
        \\    if (@typeInfo(A).array.len != 4) return 8;
        \\    return 0;
        \\}
        \\export fn start() usize { return check() + comptime check(); }
    , "start", 0);
}

test "comptime pointer casts preserve allocation identity and byte offsets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\export fn start() u32 {
        \\    const A = extern struct { x: u32, y: u32 };
        \\    const B = extern struct { lo: u16, hi: u16, last: u32 };
        \\    const a: A = .{ .x = undefined, .y = 29 };
        \\    const other: A = .{ .x = 7, .y = 29 };
        \\    const ap: *const A = &a;
        \\    const b: *const B = @ptrCast(ap);
        \\    comptime check(&b.last == &ap.y);
        \\    comptime check(&ap.x != &b.last);
        \\    comptime check(&b.last != &other.y);
        \\    comptime check(b.last == 29);
        \\    const words: [3]u32 = .{ 11, 13, 13 };
        \\    const bytes: *align(4) const [12]u8 = @ptrCast(&words);
        \\    const p: *const u32 = @ptrCast(bytes[8..12]);
        \\    comptime check(p == &words[2]);
        \\    comptime check(&words[1] != p);
        \\    comptime check(p.* == 13);
        \\    return b.last + p.*;
        \\}
    , "start", 42);
}

test "comptime auto fields use the parent type and field identity even at the same offset" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\export fn start() u32 {
        \\    const A = struct { x: u32, y: u32 };
        \\    const B = extern struct { lo: u16, hi: u16, last: u32 };
        \\    const C = struct { first: u32, last: u32 };
        \\    const a: A = .{ .x = 1, .y = 29 };
        \\    const b: *const B = @ptrCast(&a);
        \\    const c: *const C = @ptrCast(&a);
        \\    comptime check(&b.last != &a.y);
        \\    comptime check(&a.y != &c.last);
        \\    comptime check(&b.last != &c.last);
        \\    comptime check(&c.last == &c.last);
        \\    comptime check(&c.first != &c.last);
        \\    return a.y;
        \\}
    , "start", 29);
}

test "type queries on an aligned array do not read undefined slice bounds" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() usize {
        \\    var buf: [1024]u8 align(64) = undefined;
        \\    var first: usize = 1;
        \\    var end: usize = undefined;
        \\    _ = .{ &first, &end };
        \\    if (@TypeOf(buf[0..end]) != []align(64) u8) return 3;
    ;
    try tests.checkSource(&s, head ++
        \\    if (@alignOf(@TypeOf(buf[first..end])) != @alignOf(*u8)) return 1;
        \\    if (@alignOf(@TypeOf(&buf[first..end])) != @alignOf(*u8)) return 2;
        \\    return @alignOf(@TypeOf(&buf[first]));
        \\}
    , "start", 8);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "return buf[first..end].len; }", "start"));
}

test "dereferencing the address of an array pointer's ptr field keeps the many pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: *const [3]u32) u32 { return (&p.ptr).*[2]; }
        \\export fn start() u32 { const a: [3]u32 = .{ 11, 22, 43 }; return read(&a); }
    , "start", 43);
    const head = "export fn start() u8 { const a: [2:7]u8 = .{ 10, 40 }; const p: *const [2:7]u8 = &a; ";
    try tests.checkSource(&s, head ++ "return (&p.ptr).*[2]; }", "start", 7);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const q: *u8 = &(&p.ptr).*[1]; return q.*; }", "start"));
}

test "a C pointer to an array borrows the entire array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var a: [2]u8 = .{ 10, 40 };
        \\    const p: [*c][2]u8 = &a;
        \\    const elem = &p.*[1];
        \\    if (@TypeOf(elem) != *u8) return 1;
        \\    elem.* += 2;
        \\    return a[1];
        \\}
    , "start", 42);
    const head = "export fn start() u8 { var a: [2]u8 = .{ 10, 40 }; ";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const p: [*c][3]u8 = &a; return p.*[1]; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const p: [*c]const [2]u8 = &a; const q: *u8 = &p.*[1]; return q.*; }", "start"));
}

test "singleton array coercion preserves alignment only at a known zero slice offset" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var cell: u8 align(8) = 41;
        \\fn read(i: usize) usize {
        \\    const whole = @as(*align(8) [1]u8, &cell)[0..];
        \\    const tail = @as(*align(8) [1]u8, &cell)[i..];
        \\    if (@TypeOf(whole) != *align(8) [1]u8 or @TypeOf(tail) != []align(1) u8) return 1;
        \\    if (tail.len != 0 or @intFromPtr(tail.ptr) != @intFromPtr(&cell) + 1) return 2;
        \\    whole[0] += 1;
        \\    return cell;
        \\}
        \\export fn start() usize { return read(1); }
    , "start", 42);
}

test "a fallible register pointer keeps its byte alignment through forwarding and try" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Cpu = struct { pub const Gpr = u32; };
        \\fn reg(bytes: []u8) error{Bad}!*align(1) Cpu.Gpr {
        \\    if (bytes.len != @sizeOf(Cpu.Gpr)) return error.Bad;
        \\    return @ptrCast(bytes);
        \\}
    ;
    const tail =
        \\fn update(bytes: []u8) error{Bad}!u32 {
        \\    const p = try forward(bytes);
        \\    if (@TypeOf(p) != *align(1) u32) return 1;
        \\    (try reg(bytes)).* = p.* + 1;
        \\    return (try reg(bytes)).*;
        \\}
        \\export fn run() u32 {
        \\    var buf: [5]u8 align(4) = .{ 99, 41, 0, 0, 0 };
        \\    const n = update(buf[1..]) catch return 2;
        \\    if (buf[0] != 99 or buf[1] != 42) return 3;
        \\    _ = update(buf[2..]) catch return n;
        \\    return 4;
        \\}
    ;
    try tests.checkSource(&s, head ++ "fn forward(bytes: []u8) error{Bad}!*align(1) u32 { return reg(bytes); }" ++ tail, "run", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn forward(bytes: []u8) error{Bad}!*u32 { return reg(bytes); }" ++ tail, "run"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn forward(bytes: []u8) error{Bad}!*u32 { return try reg(bytes); }" ++ tail, "run"));
}

test "scalar argument alignCast checks the address before strengthening alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn address(p: *align(8) u32) usize { return @intFromPtr(p); }
        \\fn check(p: *align(1) u32) usize { return address(@alignCast(p)); }
        \\export fn start() usize { return check(@ptrFromInt(
    ;
    try tests.checkSource(&s, head ++ "16)); }", "start", 16);
    try tests.checkSource(&s, head ++ "12)); }", "start", error.ReachedUnreachable);
}

test "pointer casts in callback arguments respect enum storage qualifiers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const state = "const State = enum(u32) { ready = 42 };";
    const callback = state ++
        \\fn read(p: *const u32) u32 { return p.*; }
        \\fn run(comptime T: type, f: *const fn (*const u32) u32, ptr: *align(
    ;
    const mutable = state ++
        \\fn read(p: *u32) u32 { return p.*; }
        \\fn run(comptime T: type, f: *const fn (*u32) u32, ptr: *align(
    ;
    const call =
        \\) const T) u32 { return f(@ptrCast(ptr)); }
        \\export fn start() u32 { var b: State = .ready; return run(State, read, &b); }
    ;
    try tests.checkSource(&s, callback ++ "4" ++ call, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(callback ++ "1" ++ call, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(mutable ++ "4" ++ call, "start"));

    const direct = state ++ "fn read(p: *align(";
    const body =
        \\) const u32) u32 { return p.*; }
        \\export fn start() u32 { var b: State = .ready; return read(@ptrCast(&b)); }
    ;
    try tests.checkSource(&s, direct ++ "1" ++ body, "start", 42);
    try tests.checkSource(&s, direct ++ "@alignOf(u32)" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(direct ++ "@alignOf(u64)" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(direct ++ "8" ++ body, "start"));
}

test "wrapped scalar pointer casts preserve the backing storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Missing};
        \\fn a() ?*const f32 { const x: u32 = 0x3fc00000; return @ptrCast(&x); }
        \\fn b() E!*const f32 { const x: u32 = 0x40000000; return @ptrCast(&x); }
        \\fn c() E!?*const f32 { const x: u32 = 0x80000000; return @ptrCast(&x); }
        \\fn check() !u8 {
        \\    const p = a() orelse return error.Missing;
        \\    const q = try b();
        \\    const r = try c() orelse return error.Missing;
        \\    if (p.* != 1.5 or q.* != 2.0) return 1;
        \\    if (@as(*const u32, @ptrCast(r)).* != 0x80000000) return 2;
        \\    return 21;
        \\}
        \\fn run() u8 { return check() catch unreachable; }
        \\export fn start() u8 { const n = comptime run(); return n + run(); }
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn leak(n: u32) ?*const f32 { return @ptrCast(&n); }
        \\export fn start() u8 { return @intFromBool(leak(42) != null); }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn discard() ?*f32 { const x: u32 = 1; return @ptrCast(&x); }
        \\export fn start() u8 { return @intFromBool(discard() != null); }
    , "start"));
    const prefix = "fn view(p: *align(1) const u32) ?*const f32 { return @ptrCast(";
    const suffix = "); } export fn start() u8 { return @intFromBool(view(@ptrFromInt(5)) != null); }";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "p" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "@alignCast(p)" ++ suffix, "start", error.ReachedUnreachable);
}

test "named tuple pointers coerce saved fields to the destination slice element" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn read(n: u8, text: []const u8) u16 {
        \\    var current = n;
        \\    const a = &.{ current, 301, 7 };
        \\    current = 0;
        \\    const nums: []const u16 = a;
        \\    const wide: []const u32 = a;
        \\    if (wide[0] != n or wide[1] != 301 or wide[2] != 7) return 2;
        \\    const b = &.{ text, "!", "three" };
        \\    const words: []const []const u8 = b;
        \\    if (nums.len != 3 or words.len != 3) return 0;
        \\    if (words[0].len != text.len or words[1].len != 1 or words[2].len != 5) return 1;
        \\    return nums[0] + nums[1] + nums[2] + words[0][1] + words[1][0] + words[2][4];
        \\}
    ;
    try tests.checkSource(&s, body ++ "export fn start() u16 { return read(13, \"az\"); }", "start", 577);
    try tests.checkSource(&s, body ++ "export fn start() u16 { return read(29, \"abc\"); }", "start", 569);
    try tests.checkSource(&s, body ++ "export fn start() u16 { return comptime read(29, \"abc\"); }", "start", 569);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    const p = &.{ "a", "bc" };
        \\    const words: []const []u8 = p;
        \\    return words[0][0];
        \\}
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn leak(x: u8) []const u8 {
        \\    const p = &.{ x, 17 };
        \\    return p;
        \\}
        \\export fn start() u8 { return leak(1)[0]; }
    , "start"));
}

test "tuple pointer peers drop slice sentinels in either order and keep optional absence" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn bothAbsent(expected: anytype, actual: anytype) bool {
        \\    const T = @TypeOf(expected, actual);
        \\    return check(T, expected, actual);
        \\}
        \\fn check(comptime T: type, expected: T, actual: T) bool {
        \\    comptime if (T != ?[]const u8) @compileError("optional peer");
        \\    return expected == null and actual == null;
        \\}
        \\fn choose(t: bool, x: u8) u8 {
        \\    var a: [:0]const u8 = "abc";
        \\    var b = &.{ x, @as(u8, 19) };
        \\    var empty = &.{};
        \\    var absent: ?[:0]const u8 = null;
        \\    _ = .{ &a, &b, &empty, &absent };
        \\    comptime if (@TypeOf(a, b) != []const u8 or @TypeOf(empty, a) != []const u8 or @TypeOf(b, absent) != ?[]const u8) @compileError("peer");
        \\    const r = if (t) b else a;
        \\    const z = if (t) a else empty;
        \\    const opt = if (t) absent else b;
        \\    const rev = if (t) b else absent;
        \\    if (bothAbsent(@as(?[]const u8, null), opt) != t) return 0;
        \\    if (bothAbsent(rev, @as(?[]const u8, null)) == t) return 0;
        \\    if (t) {
        \\        if (opt != null or z.len != 3 or r.len != 2) return 0;
        \\        return r[0] + r[1];
        \\    }
        \\    if (z.len != 0 or r.len != 3) return 0;
        \\    const bytes = opt orelse "";
        \\    return bytes[0];
        \\}
        \\export fn start() u8 { return choose(true, 6) + choose(false, 17); }
    , "start", 42);
}

test "tuple slice peers retain constant backing but never return a stack copy" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(t: bool, a: []const u8) []const u8 {
        \\    const b = &.{ @as(u8, 11), @as(u8, 31) };
        \\    const r = if (t) b else a;
        \\    return r;
        \\}
        \\export fn start() u8 {
        \\    const p = &.{};
        \\    const empty: []align(64) const struct { x: u8 } = p;
        \\    if (empty.len != 0) return 0;
        \\    const r = pick(true, "a");
        \\    return r[0] + r[1];
        \\}
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn pick(t: bool, x: u8, a: []const u8) []const u8 {
        \\    const b = &.{ x, @as(u8, 31) };
        \\    const r = if (t) b else a;
        \\    return r;
        \\}
        \\export fn start() u8 { return pick(true, 11, "a")[0]; }
    , "start"));
}

test "a pointer word retains every address bit and uses zero for absence" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const p: *u8 = @ptrFromInt(0x1234_5678_9abc_def1);
        \\    const many: *const [*]u8 = @ptrCast(&p);
        \\    const absent: ?*u8 = null;
        \\    const other: *const ?*i8 = @ptrCast(&absent);
        \\    if (other.* != null) return 0;
        \\    const opaque_ptr: *const *anyopaque = &@ptrFromInt(0x3000);
        \\    const opt: *const ?*anyopaque = opaque_ptr;
        \\    const loaded = opt.*;
        \\    comptime if (@TypeOf(loaded) != ?*anyopaque or @intFromPtr(loaded) != 0x3000) @compileError("bad view");
        \\    return @intFromPtr(many.*);
        \\}
    , "start", 0x1234_5678_9abc_def1);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() usize {
        \\    const p: ?*u8 = null;
        \\    const tagged: *const ?*allowzero u8 = @ptrCast(&p);
        \\    return @intFromPtr(tagged.*);
        \\}
    , "start"));
}

test "a C pointer initialized from a slice sees its bytes and sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const s: [:0]const u8 = "qux";
        \\    var p: [*c]
    ;
    const tail =
        \\u8 = @ptrCast(s);
        \\    _ = &p;
        \\    if (p[3] != 0) return 0;
        \\    return p[1];
        \\}
    ;
    try tests.checkSource(&s, head ++ "const " ++ tail, "start", 'u');
    try testing.expectError(error.TypeMismatch, s.begin(head ++ tail, "start"));
}

test "C pointer views distinguish tagged absence from a nullable address word" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const absent: ?[*c]u8 = null;
        \\    const zero: [*c]u8 = null;
        \\    const present: ?[*c]u8 = zero;
        \\    comptime if (absent != null or present == null) @compileError("wrong tag");
        \\    const opt: ?*u8 = @ptrFromInt(0x1234);
        \\    const outer: [*c]const ?*u8 = &opt;
        \\    const inner = &outer.*.?;
        \\    comptime if (@TypeOf(inner) != *const *u8 or @intFromPtr(inner.*) != 0x1234) @compileError("bad payload");
        \\    return @intFromPtr(inner.*);
        \\}
    , "start", 0x1234);
}

test "a C pointer callback accepts an optional terminated many pointer parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const Handler = ?fn ([*c]const u8) callconv(.c) void;
        \\        fn take(comptime h: Handler) u8 { return if (h != null) 42 else 0; }
        \\        fn cb(_:
    ;
    const suffix = ") callconv(.c) void {} }; return S.take(S.cb); }";
    inline for (.{ "?[*:0]const u8", "?[*]const u8" }) |ty| {
        try tests.checkSource(&s, prefix ++ ty ++ suffix, "start", 42);
    }
    inline for (.{ "?[*:0]u8", "?[*:0]const u16" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ ty ++ suffix, "start"));
    }
    inline for (.{ "?[*]allowzero const u8", "?[*c]const u8" }) |ty| {
        try testing.expectError(error.UnsupportedSignature, s.begin(prefix ++ ty ++ suffix, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("parameter of type '" ++ ty ++ "' not allowed in function with calling convention 'x86_64_sysv'", d.reason.lowering);
        try testing.expectEqualStrings("non-pointer optionals have no guaranteed in-memory representation", d.notes[0].message);
    }
}

test "a read-only table can view non-null many pointers as optional words" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var names = [2][*:0]const u8{ "ab", "cd" };
        \\    const table: [*]const ?[*:0]const u8 = &names;
        \\    names[1] = "ef";
        \\    const second: [*:0]const u8 = table[1].?;
        \\    return second[1];
        \\}
    , "start", 'f');
    const prefix = "export fn start() u8 { var names = [1][*]const u8{\"abc\"}; const table: ";
    const suffix = " = &names; _ = table; return 1; }";
    inline for (.{ "[*]const ?[*:0]const u8", "[*]const ?[*]u8", "[*]const ?[*]const u16" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ ty ++ suffix, "start"));
    }
    inline for (.{ "[*]?[*]const u8", "[*]const ?[*]allowzero const u8", "[*]const ?[*c]const u8" }) |ty| {
        try testing.expectError(error.UnsupportedSignature, s.begin(prefix ++ ty ++ suffix, "start"));
    }
}

test "a typed optional pointer borrow keeps its C view through indexing" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var data = [_]u8{ 3, 7 };
        \\    const opt: ?[*]const u8 = &data;
        \\    const slot: *const ?[*]const u8 = &opt;
        \\    const c: [*c]const [*c]const u8 = slot;
        \\    return c.*[0] * 10 + c[0][1];
        \\}
    , "start", 37);
}

test "many pointers accept integer aliases with the same sign and bit count" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: [*]c_ushort) u16 { return p[1]; }
        \\export fn start() u16 {
        \\    var data = [_]u16{ 3, 60001 };
        \\    return read(@as([*]u16, @ptrCast(&data)));
        \\}
    , "start", 60001);
    inline for (.{ "[*]c_short", "[*]c_uint", "[*:0]c_ushort" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin("export fn start() usize { const p: [*]u16 = @ptrFromInt(4096); const q: " ++ ty ++ " = p; return @intFromPtr(q); }", "start"));
    }
}

test "C pointer views round trip a borrowed optional many pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var bytes: []const u8 = "ao";
        \\    _ = &bytes;
        \\    const opt: ?[*]const u8 = bytes.ptr;
        \\    var p = &opt;
        \\    const c: [*c]const [*c]const u8 = p;
        \\    if (c.*.* != 'a') return 0;
        \\    const empty: ?[*]const u8 = null;
        \\    p = &empty;
        \\    const absent: [*c]const [*c]const u8 = p;
        \\    if (absent.* != null) return 0;
        \\    p = c;
        \\    return p.*.?[1];
        \\}
    , "start", 'o');
    const prefix = "export fn start() usize { const opt: ?[*]const u8 = null; const c: ";
    inline for (.{ "[*c]const [*c]u8", "[*c]const [*c]const u16", "[*c]const [*]const u8", "[*c]const ?[*c]const u8" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ ty ++ " = &opt; return @intFromPtr(c.*); }", "start"));
    }
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const opt: ?[*]const u8 = null;
        \\    var p = &opt;
        \\    const c: [*c]const [*c]const u8 = p;
        \\    p = c;
        \\    return p.*.?[0];
        \\}
    , "start", error.ReachedUnreachable);
}

test "reloading a pointer through a parameter keeps the original allocation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn write(p: *const *const u32, n: u32) void {
        \\    const dest: *u32 = @constCast(p.*);
        \\    dest.* = n;
        \\}
        \\fn run() u32 {
        \\    var a: u32 = 1;
        \\    var b: u32 = 2;
        \\    const pa = &a;
        \\    const pb = &b;
        \\    write(&pa, 3);
        \\    write(&pb, 5);
        \\    write(&pa, 7);
        \\    return a * 10 + b;
        \\}
        \\export fn start() u32 { return run() + comptime run(); }
    , "start", 150);
}

test "comptime C and many pointers share the enclosing allocation boundary" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "[*c]", "[*]" }) |size| {
        const prefix =
            \\export fn start() u8 {
            \\    const S = extern struct { a: [2]u8, b: u16 };
            \\    comptime {
            \\        const x = S{ .a = .{ 9, 8 }, .b = 0x7654 };
            \\        const ptr = &x.a[1];
            \\        const val = @as(
        ++ size ++ "const u8, @ptrCast(ptr))[";
        const suffix = "]; if (val != 0x76) @compileError(\"wrong byte\"); } return 1; }";
        try tests.checkSource(&s, prefix ++ "2" ++ suffix, "start", 1);
        try testing.expectError(error.OutOfBounds, s.begin(prefix ++ "3" ++ suffix, "start"));
    }
}

test "prefetch evaluates each address once and checks comptime options" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix = "export fn start() u8 { var x: u8 = 0; _ = &x; ";
    const suffix = " return x; }";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@prefetch(x, .{});" ++ suffix, "start"));
    try testing.expectError(error.ArgumentOutOfRange, s.begin(prefix ++ "@prefetch(&x, .{ .locality = 4 });" ++ suffix, "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "@prefetch(&x, .{ .locality = x });" ++ suffix, "start"));
    try testing.expectError(error.MissingMember, s.begin(prefix ++ "@prefetch(&x, .{ .rw = .data });" ++ suffix, "start"));
    try testing.expectError(error.MissingMember, s.begin(prefix ++ "@prefetch(&x, .{ .cache = .read });" ++ suffix, "start"));
    try s.begin(
        \\fn addr(p: *u8) *u8 { p.* += 1; return p; }
        \\export fn start() u8 {
        \\    var x: u8 = 0;
        \\    @prefetch(&x, .{});
        \\    for (0..3) |_| @prefetch(addr(&x), .{ .rw = .write, .cache = .instruction, .locality = 0 });
        \\    return x;
        \\}
    , "start");
    var frames: [2]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [16]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "start", &mem);
    try testing.expectEqual(3, try graph.execute(&.{}, &frames, &scratch, .{ .blocks = 32 }, &mem));
}

test "pointer layout stops at the address, even for a recursive child" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = extern struct { next: ?*Node };
        \\export fn start() u8 {
        \\    return @sizeOf(Node) + @alignOf(*align(1) Node) + @bitSizeOf(*const Node);
        \\}
    , "start", 80);
}

test "recursive addresses retain their slot and nominal child" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Node = struct { links: [2]*@This(), back: *align(1) @This() };
        \\    var a: Node = undefined;
        \\    var b: Node = undefined;
        \\    a = Node{ .links = .{ &b, &a }, .back = &b };
        \\    if (a.links[1] != &a or a.links[0] != a.back) return 0;
        \\    return @sizeOf(Node);
        \\}
    , "start", 24);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const A = struct { b: B };
        \\        const B = struct { next: *?A };
        \\    };
        \\    var a: ?S.A = null;
        \\    var b: ?S.A = .{ .b = .{ .next = &a } };
        \\    a = .{ .b = .{ .next = &b } };
        \\    return @intFromBool(a.?.b.next != b.?.b.next);
        \\}
    , "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    const A = struct { next: *@This() };
        \\    const B = struct { next: *@This() };
        \\    var a: A = undefined;
        \\    var b: B = undefined;
        \\    a.next = &b;
        \\    return 0;
        \\}
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    const Node = struct { const Ptr = *align(64) const @This(); next: Ptr };
        \\    var a: Node = undefined;
        \\    a.next = &a;
        \\    return 0;
        \\}
    , "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin(
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const A = struct { b: B };
        \\        const B = struct { a: A };
        \\    };
        \\    const a: ?S.A = null;
        \\    return @intFromBool(a == null);
        \\}
    , "start"));
}

test "optional links retain the sibling identity across a generic field default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Init = struct {
        \\    fn make(comptime T: type) T {
        \\        return .{ .prev = null, .next = null, .code = 37 };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const Types = struct {
        \\        const Head = extern struct { links: Links = Init.make(Links) };
        \\        const Links = extern struct { prev: ?*const Head, next: ?*Cell, code: u8 };
        \\        const Cell = extern struct { x: u32, head: Head };
        \\    };
        \\    var h: Types.Head = .{};
        \\    _ = &h;
        \\    if (h.links.next != null or h.links.prev != null) return 0;
        \\    return h.links.code;
        \\}
    , "start", 37);
}

test "optional array links use one address and retain the element type and extent" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Tree = struct { value: u32, children: ?*const [2]@This() = null };
        \\    var root: Tree = .{ .value = 40, .children = &.{ .{ .value = 7 }, .{ .value = 9 } } };
        \\    _ = &root;
        \\    if (root.children.?[1].value != 9 or root.children.?[0].children != null) return 0;
        \\    return @sizeOf(Tree);
        \\}
    , "start", 16);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    const Node = struct { next: ?*const [2]@This() };
        \\    const Other = struct { next: ?*const [2]@This() };
        \\    const a = [2]Other{ .{ .next = null }, .{ .next = null } };
        \\    const n = Node{ .next = &a };
        \\    return @intFromBool(n.next == null);
        \\}
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    const Node = struct { next: ?*const [2]@This() };
        \\    const n = Node{ .next = &.{.{ .next = null }} };
        \\    return @intFromBool(n.next == null);
        \\}
    , "start"));
}

test "cast field reads use the borrowed bytes at the time of access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Header = extern struct { tag: u8, len: u16 };
        \\    var buf: [5]u8 align(2) = .{ 0, 1, 2, 3, 4 };
        \\    const p: *align(1) Header = @ptrCast(buf[1..]);
        \\    buf[3] = 9;
        \\    if (p.len != 0x0409) return 0;
        \\    const Bits = packed struct { low: u5, high: u12 };
        \\    const word: u32 = 0xfffe0543;
        \\    const b: *const Bits = @ptrCast(&word);
        \\    return @intCast(b.high);
        \\}
    , "start", 42);
}

test "a byte element can start an unaligned imported extern record" {
    const head = "const abi = @import(\"abi.zig\"); fn read(buf: []align(8) ";
    const mid = "u8, index: usize) u16 { const entry: *";
    const tail =
        \\abi.Entry = @ptrCast(&buf[index]);
        \\    return entry.len;
        \\}
        \\export fn start() u16 {
        \\    var buf: [16]u8 align(8) = .{ 0, 0, 0, 0, 0, 12, 34, 56, 0, 0, 0, 0, 0, 0, 0, 0 };
        \\    return read(&buf, 1);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ mid ++ "align(1) " ++ tail },
        .{ .path = "abi.zig", .bytes = "pub const Entry = extern struct { inode: u32, len: u16, kind: u8, name: [0]u8 };" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 0x220c);
    files[0].bytes = head ++ "const " ++ mid ++ "align(1) const " ++ tail;
    try tests.checkFiles(&s, &files, "start", 0x220c);
    files[0].bytes = head ++ "const " ++ mid ++ "align(1) " ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ mid ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "an extern trailing empty array decays at its field offset without gaining elements" {
    const head =
        \\const Entry = extern struct { ino: u64, off: u64, len: u16, kind: u8, name: [0]u8 };
        \\fn edit(buf: []align(8) u8, index: usize) usize {
        \\    const entry: *align(1) Entry = @ptrCast(&buf[index]);
    ;
    const tail =
        \\}
        \\export fn start() usize {
        \\    var data align(8) = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31 };
        \\    const pos = edit(&data, 1);
        \\    return pos * 100 + data[21];
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++
        \\    const name: [*]u8 = &entry.name;
        \\    name[1] += 3;
        \\    return @intFromPtr(name) - @intFromPtr(buf.ptr);
    ++ tail, "start", 2024);
    try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ "return entry.name[0];" ++ tail, "start"));
}

test "record casts cannot increase alignment or discard const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "export fn start() u16 { const Header = extern struct { len: u16 }; ";
    const tail = "const p: *Header = @ptrCast(&buf); return p.len; }";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "var buf: [2]u8 align(1) = .{ 1, 2 }; " ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const buf: u16 = 3; " ++ tail, "start"));
}

test "whole receiver stores preserve the snapshot taken before either write" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct {
        \\    x: u8, y: u32,
        \\    fn exchange(self: *Pair, other: *Pair) void {
        \\        const saved = self.*;
        \\        self.* = other.*;
        \\        other.* = saved;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var a = Pair{ .x = 3, .y = 70001 };
        \\    var b = Pair{ .x = 9, .y = 42 };
        \\    a.exchange(&b);
        \\    if (b.x != 3 or b.y != 70001 or a.y != 42) return 0;
        \\    return a.x;
        \\}
    , "start", 9);
}

test "volatile scalar accesses retain order and discarded reads through x86" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\const io = @as([*]volatile u8, @ptrFromInt(0x20000000))[0..8];
        \\export fn step(p: *volatile u32, q: *const volatile u8) u32 {
        \\    io[3] = 'X';
        \\    _ = @TypeOf(p.*);
        \\    _ = q.*;
        \\    p.* = 7;
        \\    _ = p.*;
        \\    _ = q.*;
        \\    p.* += 5;
        \\    const plain = @volatileCast(p);
        \\    return plain.*;
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    var trace: std.ArrayList(u8) = .empty;
    for (job.input.values) |v| switch (v.kind) {
        .load => |l| try trace.append(arena.allocator(), if (!l.is_volatile) 'r' else if (v.width == .byte) 'B' else 'R'),
        .store => |w| try trace.append(arena.allocator(), if (w.is_volatile) 'W' else 'w'),
        else => {},
    };
    try testing.expectEqualStrings("WBWRBRWr", trace.items);

    // This leaf has no other indirect accesses. Inspect the actual MOVs,
    // since final memory alone can't distinguish a missing discarded read.
    const code = (try job.run()).code.bytes;
    const byte_read = "\x0f\xb6\x00";
    const read = "\x8b\x00";
    const write = "\x89\x01";
    try testing.expectEqual(2, std.mem.count(u8, code, byte_read));
    try testing.expectEqual(3, std.mem.count(u8, code, read));
    try testing.expectEqual(2, std.mem.count(u8, code, write));
    var rest = code;
    for ([_][]const u8{ byte_read, write, read, byte_read, read, write, read }) |op| {
        const at = std.mem.find(u8, rest, op) orelse return error.MissingAccess;
        rest = rest[at + op.len ..];
    }
}

test "volatile array and slice casts retain reflected attributes across generic returns" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Bytes(comptime T: type) type {
        \\    return @Pointer(.one, @typeInfo(T).pointer.attrs, [4]u8, null);
        \\}
        \\fn bytes(p: anytype) Bytes(@TypeOf(p)) { return @ptrCast(p); }
        \\fn Words(comptime T: type) type {
        \\    return @Pointer(.slice, @typeInfo(T).pointer.attrs, u16, null);
        \\}
        \\fn words(p: anytype) Words(@TypeOf(p)) {
        \\    const M = @Pointer(.many, @typeInfo(@TypeOf(p)).pointer.attrs, u16, null);
        \\    return @as(M, @ptrCast(p))[0..2];
        \\}
        \\export fn start() u8 {
        \\    const x: u32 align(16) = 0x002a0011;
        \\    const p = @as(*align(16) const volatile u32, @ptrCast(&x));
        \\    const b = bytes(p);
        \\    const w = words(b[0..]);
        \\    const a = @typeInfo(@TypeOf(w)).pointer.attrs;
        \\    if (!a.@"const" or !a.@"volatile" or a.@"allowzero" or a.@"align".? != 16) return 1;
        \\    if (w.len != 2 or b[0] != 17) return 2;
        \\    return @intCast(w[1]);
        \\}
    , "start", 42);
}

test "volatile array casts reject lost qualifiers and unproved alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const x align(8) = [4]u8{ 1, 2, 3, 4 };
        \\    const p = @as(*align(8) const volatile [4]u8, @ptrCast(&x));
        \\    const q = @as(
    ;
    inline for (.{ "[*]const u16", "[*]volatile u16", "[*]align(16) const volatile u16" }) |dest| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ dest ++ ", @ptrCast(p)); _ = q; return 0; }", "start"));
    }
}

test "volatile scalar borrows preserve const and reject implicit qualifier loss" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: *const volatile u32) u32 { return p.*; }
        \\export fn answer() u8 {
        \\    var n: u32 = 5;
        \\    const p: *volatile u32 = &n;
        \\    const c: *const volatile u32 = p;
        \\    const q = @volatileCast(c);
        \\    if (@TypeOf(q) != *const u32 or @TypeOf(c) == *const u32) return 1;
        \\    if (!@typeInfo(@TypeOf(c)).pointer.attrs.@"volatile") return 2;
        \\    const before = read(c);
        \\    p.* += 7;
        \\    return @intCast(before + q.*);
        \\}
    , "answer", 17);
    inline for (.{
        "const q: *const u32 = p; _ = q;",
        "const q: ?*u32 = p; _ = q;",
        "const q: [*c]u32 = p; _ = q;",
        "const q: *[1]u32 = p; _ = q;",
        "var q: *u32 = &n; q = p; _ = q.*;",
        "const q: [*]u32 = @ptrCast(p); _ = q;",
        "const q: *i32 = @ptrCast(p); _ = q;",
        "const c: *const volatile u32 = p; const q = @volatileCast(c); q.* = 2;",
        "const c: *const volatile u32 = p; c.* = 2;",
        "const q: *const u32 = @constCast(p); _ = q;",
        "_ = read(p);",
    }) |bad| {
        const src = "fn read(p: *const u32) u32 { return p.*; } export fn answer() u8 { var n: u32 = 5; const p: *volatile u32 = &n; " ++ bad ++ " return 0; }";
        try testing.expectError(error.TypeMismatch, s.begin(src, "answer"));
    }
}

test "field pointers inherit the pointee qualifiers, not those of the containing slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "struct", "union" }) |kind| {
        try tests.checkSource(&s, "export fn start() u8 { const T = extern " ++ kind ++
            \\ { a: u32, b: i32 };
            \\    const Holder = extern struct { rw: *volatile T, ro: *const volatile T, plain: *T };
            \\    var h: *const Holder = undefined;
            \\    if (@TypeOf(&h.rw.a) != *volatile u32 or @TypeOf(&h.rw.b) != *volatile i32) return 1;
            \\    if (@TypeOf(&h.ro.b) != *const volatile i32 or @TypeOf(&h.ro.b) == *volatile i32) return 2;
            \\    if (@TypeOf(&h.plain.a) != *u32 or @TypeOf(&h.rw.a) == *u32) return 3;
            \\    return 0;
            \\}
        , "start", 0);
    }
}

test "volatile aggregate projections emit only the evaluated scalar reads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\export fn start() u32 {
        \\    const S = extern struct { a: u32, b: u32 };
        \\    const U = extern union { a: u32, b: i32 };
        \\    const Holder = extern struct { s: *volatile S, u: *const volatile U };
        \\    var x = S{ .a = 11, .b = 23 };
        \\    var y = U{ .a = 42 };
        \\    const h = Holder{ .s = &x, .u = &y };
        \\    _ = @TypeOf(&h.s.a);
        \\    const saved = &h.s.b;
        \\    _ = saved.*;
        \\    _ = h.u.a;
        \\    return h.s.b;
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    var reads: usize = 0;
    for (job.input.values) |v| {
        if (v.kind == .load and v.kind.load.is_volatile) reads += 1;
    }
    try testing.expectEqual(3, reads);
}

test "volatile field borrows retain their qualifiers and lifetime across calls and rebinding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u32, b: u32 };
        \\fn update(p: *volatile u32) *const volatile u32 {
        \\    p.* += 11;
        \\    return p;
        \\}
        \\export fn start() u8 {
        \\    var pair = Pair{ .a = 20, .b = 37 };
        \\    const first: *volatile u32 = &pair.a;
        \\    var p = first;
        \\    const saved = update(p);
        \\    p = &pair.b;
        \\    p.* = saved.* + p.*;
        \\    if (@TypeOf(p) != *volatile u32 or @TypeOf(saved) != *const volatile u32) return 1;
        \\    if (first != saved or p == first or pair.a != 31 or pair.b != 68) return 2;
        \\    return @intCast(p.*);
        \\}
    , "start", 68);
    inline for (.{ "id(&x)", "@ptrFromInt(@intFromPtr(&x))" }) |init| {
        const src = "fn id(p: *volatile u32) *volatile u32 { return p; } " ++
            "fn leak() *u32 { var x: u32 = 2; const p: *volatile u32 = " ++ init ++ "; return @volatileCast(p); } " ++
            "export fn start() u32 { return leak().*; }";
        try testing.expectError(error.UnsupportedBody, s.begin(src, "start"));
    }
}

test "pointer type equality preserves qualifiers, child identity and array sentinels" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const same = *const [2]u8 == *const [2]u8;
        \\fn matches(comptime P: type) bool { return P == *const i32; }
        \\export fn answer() u8 {
        \\    const T = i32;
        \\    if (*const u8 == *u8) return 1;
        \\    if (?*T != ?*i32) return 2;
        \\    if (*T == ?*T or *T == *c_int) return 3;
        \\    const A = [3:0]u8;
        \\    if (*const A != @TypeOf("abc")) return 4;
        \\    if (@TypeOf("abc") == *const [3]u8) return 5;
        \\    if (*[3:0]u8 == *const [3:0]u8 or *[2]u8 == *[3]u8) return 6;
        \\    if (!same or !matches(*const i32) or matches(*i32)) return 7;
        \\    if (*u32 == *align(4) u32 or *align(1) [2]u8 == *[2]u8) return 8;
        \\    return 42;
        \\}
    , "answer", 42);
    try testing.expectError(error.TypeMismatch, s.begin("export fn answer() u8 { return if (*u8 < *u16) 1 else 0; }", "answer"));
}

test "typed pointer locals snapshot addresses across reassignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var a = [_]u16{ 4, 17, 30 };
        \\    var p: [*]u16 = &a;
        \\    const first = p;
        \\    p += 2;
        \\    p[0] += first[0];
        \\    p -= 1;
        \\    return @intCast(p[0] + a[2]);
        \\}
    , "start", 51);
    try tests.checkSource(&s,
        \\fn read(p: *const u8) u8 { return p.*; }
        \\export fn start() u8 {
        \\    var a: u8 = 3;
        \\    var b: u8 = 11;
        \\    var p: *u8 = &a;
        \\    const first = p;
        \\    p = &b;
        \\    p.* = first.* + 5;
        \\    return a + read(p);
        \\}
    , "start", 11);
}

test "loop-local pointer uses the bound type argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sum(comptime P: type, n: usize) u8 {
        \\    var result: u8 = 0;
        \\    var i: usize = 0;
        \\    while (i < n) : (i += 1) {
        \\        var p: P = "1234";
        \\        p += i;
        \\        result += p[0];
        \\    }
        \\    return result;
        \\}
        \\export fn start() u8 { return sum([*]const u8, 3); }
    , "start", '1' + '2' + '3');
}

test "typed pointer slots retain const, sentinel and storage lifetime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: [*:0]const u8) u8 { return p[1]; }
        \\export fn start() u8 {
        \\    var p: [*:0]const u8 = undefined;
        \\    p = "abc";
        \\    const c: [*c]const u8 = p;
        \\    return read(p) + read(c);
        \\}
    , "start", 'b' * 2);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    var a: u8 = 4;
        \\    var p: *const u8 = &a;
        \\    _ = &p;
        \\    p.* = 3;
        \\    return a;
        \\}
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn leak() [*c]u8 {
        \\    var a = [_]u8{ 9 };
        \\    var p: [*]u8 = undefined;
        \\    p = &a;
        \\    return p;
        \\}
        \\export fn start() u8 { return leak()[0]; }
    , "start"));
}

test "allowzero many pointer slots check sentinel and alignment on reassignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    var a: [2:7]u8 align(8) = .{11, 17};
        \\    var b:
    ;
    const suffix =
        \\ = .{13, 23};
        \\    var p: [*:7]allowzero align(4) u8 = &a;
        \\    comptime if (@TypeOf(p) != [*:7]allowzero align(4) u8) unreachable;
        \\    const old = p;
        \\    p = &b;
        \\    p[1] = 31;
        \\    var q = @as([*:7]allowzero align(2) const u8, p);
        \\    if (q[2] != 7 or b[1] != 31 or old[1] != 17) return 0;
        \\    q = @ptrFromInt(0);
        \\    if (@intFromPtr(q) != 0) return 1;
        \\    q = old;
        \\    return q[0] + p[1];
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "[2:7]u8 align(4)" ++ suffix, "start", 42);
    inline for (.{ "[2:8]u8 align(4)", "[2]u8 align(4)", "[2:7]u8 align(2)" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ ty ++ suffix, "start"));
    }
}

test "single-item pointers borrow one array element without copying or changing permissions" {
    const head =
        \\fn increment(p: *[1]u16) void { p[0] += 11; }
        \\fn view(p: *const u16) *const [1]u16 { return p; }
        \\fn one(comptime T: type, p: *T) *[1]T { return p; }
        \\export fn start() u16 {
        \\    var x: u16 = 19;
        \\    const p = &x;
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++
        \\    increment(p);
        \\    const a = @as(*[1]u16, &x);
        \\    a[0] += 7;
        \\    return x + view(p)[0];
        \\}
    , "start", 74);
    try tests.checkSource(&s, head ++
        \\    const a = one(u16, p);
        \\    var data = [_]u16{ 11, 0 };
        \\    const b = @as(*[1:0]u16, &data[0]);
        \\    a[0] += b[0];
        \\    return x + b[1];
        \\}
    , "start", 30);
    inline for (.{ "*[0]u16", "*[2]u16", "*[1]i16", "*[1]u8", "[]u16" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ "_ = @as(" ++ ty ++ ", p); return x; }", "start"));
    }
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "_ = @as(*[1:0]u16, @as(*[1]u16, p)); return x; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const c: *const u16 = p; increment(c); return x; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn id(p: *u16) *u16 { return p; }
        \\fn escape() *[1]u16 { var x: u16 = 1; const p = id(&x); return p; }
        \\export fn start() u16 { return escape()[0]; }
    , "start"));
}

test "integer array pointers retain address and length on slice return" {
    const source =
        \\fn view(comptime P: type, comptime n: usize, addr: usize) error{Full}![]u16 {
        \\    const T = @typeInfo(P).pointer.child;
        \\    const alignment = 8;
        \\    const ptr: *align(alignment) [n]T = @ptrFromInt(addr);
        \\    return ptr;
        \\}
        \\export fn start() u8 {
        \\    const empty = view([]u16, 0, 18446744073709551608) catch return 1;
        \\    if (empty.len != 0 or @intFromPtr(empty.ptr) != 18446744073709551608) return 2;
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "3, 32", @as(tests.Outcome, 35) },
        .{ "0, 34", @as(tests.Outcome, error.ReachedUnreachable) },
        .{ "0, 0", @as(tests.Outcome, error.ReachedUnreachable) },
    }) |case| try tests.checkSource(&s, source ++ "const x = view([]u16, " ++ case[0] ++ ") catch return 3; return @intCast(@intFromPtr(x.ptr) + x.len); }", "start", case[1]);
}

test "a many pointer into an inline array follows the record's storage through calls" {
    const head =
        \\const Store = struct { data: [2]u8 };
        \\const Dispatch = struct { call: *const fn (*Store) ?[*]u8 = op };
        \\fn op(s: *Store) ?[*]u8 {
        \\    const v: []u8 = &s.data;
        \\    return v.ptr;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "", "op", "" },
        .{ "cb: *const fn (*Store) ?[*]u8, ", "cb", "op, " },
        .{ "d: Dispatch, ", "d.call", "Dispatch{}, " },
    }) |mode| {
        const prefix = head ++ "fn run(" ++ mode[0] ++ "x: *Store) ?[*]u8 { ";
        const tail =
            \\}
            \\export fn start() u8 {
            \\    var a = Store{ .data = .{ 4, 9 } };
            \\    const p = run(
        ++ mode[2] ++
            \\&a) orelse return 1;
            \\    p[1] += 7;
            \\    return a.data[1] + p[1];
            \\}
        ;
        try tests.checkSource(&s, prefix ++ "return " ++ mode[1] ++ "(x);" ++ tail, "start", 32);
        const local = prefix ++ "var tmp = Store{ .data = .{ x.data[0], 7 } }; return " ++ mode[1] ++ "(&tmp);";
        try testing.expectError(error.UnsupportedBody, s.begin(local ++ tail, "start"));
    }
}

test "expanded record result lends inline bytes without publishing the frame" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Owner = struct { ptr: *anyopaque };
        \\const Entry = struct { data: [2]u8 };
        \\const Result = struct { n: usize };
        \\fn outer(o: Owner) error{Bad}!Result {
        \\    var entry = Entry{ .data = .{ 4, 38 } };
        \\    return read(o, &entry);
        \\}
        \\export fn run() usize {
        \\    var out: usize = 0;
        \\    const result = outer(.{ .ptr = &out }) catch return 0;
        \\    return result.n + out;
        \\}
        \\inline fn read(o: Owner, entry: *Entry) error{Bad}!Result {
        \\    const dst: *usize = @ptrCast(@alignCast(o.ptr));
    ;
    const reader = head ++ "dst.* = entry.data[0]; return .{ .n = entry.data[1] }; }";
    try tests.checkSource(&s, reader, "run", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "dst.* = @intFromPtr(entry); return .{ .n = 0 }; }", "run"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "dst.* = 0; return .{ .n = @intFromPtr(entry) }; }", "run"));
    try tests.checkSource(&s, reader, "run", 42);
}

test "a loop lends a record with inline bytes until the callee exposes its address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Owner = struct { ptr: *anyopaque };
        \\const Entry = struct { len: i8, data: [2]u8 };
        \\fn loop(o: Owner) error{Bad}!usize {
        \\    for (0..2) |_| {
        \\        const entry = Entry{ .len = 2, .data = .{ 4, 38 } };
        \\        return read(o, &entry);
        \\    }
        \\    return error.Bad;
        \\}
        \\export fn run() usize {
        \\    var out: u8 = 0;
        \\    return loop(.{ .ptr = &out }) catch 0;
        \\}
        \\fn read(o: Owner, entry: *const Entry) error{Bad}!usize {
        \\    const dst: *u8 = @ptrCast(o.ptr);
        \\    @memset(dst[0..1], undefined);
        \\    var sum: usize = 0;
        \\    for (entry.data[0..@as(usize, @intCast(entry.len))]) |byte| sum += byte;
        \\    dst.* = @intCast(sum);
    ;
    const reader = head ++ "return dst.*; }";
    try tests.checkSource(&s, reader, "run", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "return @intFromPtr(entry); }", "run"));
    try testing.expectEqual(6, s.diagnostic.?.location.line);
    try tests.checkSource(&s, reader, "run", 42);
    try tests.checkSource(&s, head ++ "return entry.data[0]; }", "run", 4);
}

test "a setter cannot publish a nested inline array from a temporary record" {
    const head =
        \\const Inner = struct { data: [2]u8 };
        \\const Outer = struct { inner: Inner };
        \\const Box = struct { view: []u8 };
        \\fn publish(b: *Box, s: *Outer) void { b.view = &s.inner.data; }
        \\fn run(b: *Box, x: *Outer) void {
    ;
    const tail =
        \\}
        \\export fn start() u8 {
        \\    var a = Outer{ .inner = .{ .data = .{ 4, 9 } } };
        \\    var other = [_]u8{ 1, 2 };
        \\    var b = Box{ .view = &other };
        \\    run(&b, &a);
        \\    return b.view[1];
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "publish(b, x);" ++ tail, "start", 9);
    const local = "var tmp = Outer{ .inner = .{ .data = .{ x.inner.data[0], 7 } } }; publish(b, &tmp);";
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ local ++ tail, "start"));
}

test "method calls through a bound address preserve receiver access and borrow ownership" {
    const prefix =
        \\const View = struct {
        \\    items: []u8,
        \\    fn set(v: *View, x: []u8) void { v.items = x; }
        \\    fn read(v: *const View) u8 { return v.items[0]; }
        \\};
        \\fn change(input: []u8) []u8 {
        \\    var buf = [_]u8{ 31, 9 };
        \\    var v = View{ .items = input };
        \\    const p = &v;
        \\    const saved = v.items;
    ;
    const suffix =
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 7 };
        \\    return change(&a)[0];
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const set = prefix ++ "p.set(&buf);";
    try tests.checkSource(&s, set ++ "saved[0] += p.read() + v.items[1]; return saved;" ++ suffix, "start", 47);
    try testing.expectError(error.UnsupportedBody, s.begin(set ++ "if (saved.len == 0) return input; return v.items;" ++ suffix, "start"));
    const read_only = set ++ "saved[0] += get(p); return saved;" ++ suffix ++ "fn get(q: *const View) u8 { ";
    try tests.checkSource(&s, read_only ++ "return q.read(); }", "start", 38);
    try testing.expectError(error.TypeMismatch, s.begin(read_only ++ "q.set(q.items); return q.read(); }", "start"));
}

test "slice receiver stores update live aliases but not descriptor snapshots" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "v.items = x;", "v.items.ptr = x.ptr;" }, .{ 3, 2 }) |write, len| {
        const prefix =
            \\const View = struct {
            \\    items: []u8,
            \\    fn set(v: *View, x: []u8) void {
        ++ write ++
            \\    }
            \\};
            \\fn read(input: []u8) []u8 {
            \\    var buf = [_]u8{ 5, 31, 9 };
            \\    var v = View{ .items = input };
            \\    const alias = &v;
            \\    const saved = v.items;
            \\    v.set(&buf);
            \\    alias.items[1] += 1;
        ;
        const suffix =
            \\}
            \\export fn start() u8 {
            \\    var a = [_]u8{ 7, 42 };
            \\    return read(&a)[1];
            \\}
        ;
        const check = std.fmt.comptimePrint("if (alias.items.len != {d} or buf[1] != 32) input[1] = 0;", .{len});
        try tests.checkSource(&s, prefix ++ check ++ "return saved;" ++ suffix, "start", 42);
        try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "if (saved.len == 0) return input; return alias.items;" ++ suffix, "start"));
    }
}

test "optional many pointer loop returns snapshot the address before cleanup" {
    const source =
        \\var slots = [_]usize{ 0, 40 };
        \\fn clear(i: usize) void { slots[i] = 2; }
        \\fn take(first: usize) ?[*]align(4) u8 {
        \\    var i = first;
        \\    scan: while (true) {
        \\        if (slots[i] != 0) {
        \\            defer clear(i);
        \\            return @ptrFromInt(slots[i]);
        \\        }
        \\        if (i != 0) return null;
        \\        i = 1;
        \\        continue :scan;
        \\    }
        \\}
        \\export fn start() u8 {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "const p = take(0) orelse return 1; return @intCast(@intFromPtr(p) + slots[1]); }", "start", 42);
    try tests.checkSource(&s, source ++ "slots[1] = 6; return @intFromBool(take(0) != null); }", "start", error.ReachedUnreachable);
    const loop =
        \\    var addr: usize = 0;
        \\    while (true) {
        \\        if (addr != 0) return @ptrFromInt(addr);
        \\        addr = @intFromPtr(&x);
        \\    }
        \\}
        \\export fn start() u8 { return find().?[0]; }
    ;
    try tests.checkSource(&s, "var x: u8 = 42; fn find() ?[*]u8 {" ++ loop, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin("fn find() ?[*]u8 { var x: u8 = 42;" ++ loop, "start"));
}

test "fallible many pointers preserve high addresses and check the specialized alignment" {
    const source =
        \\const E = error{Full};
        \\fn from(n: usize) E![*]u8 {
        \\    if (n == 1) return error.Full;
        \\    return @ptrFromInt(n);
        \\}
        \\const A = enum(u8) {
        \\    small, large,
        \\    fn bytes(a: A) usize { return if (a == .small) 2 else 16; }
        \\    fn last(a: A) usize { return 0xffffffffffffffff - (a.bytes() - 1); }
        \\};
        \\const Pool = struct {
        \\    n: usize,
        \\    fn get(self: Pool, comptime a: A) E![*]align(a.bytes()) u8 {
        \\        if (self.n == 0) {
        \\            const n = comptime a.last();
        \\            return @as([*]align(a.bytes()) u8, @ptrFromInt(n));
        \\        }
        \\        const ptr = try from(self.n);
        \\        return @alignCast(ptr);
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const empty = Pool{ .n = 0 };
        \\    const z = empty.get(.large) catch return 1;
        \\    if (@intFromPtr(z) != 18446744073709551600) return 2;
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "32", "large", @as(tests.Outcome, 32) },
        .{ "34", "small", @as(tests.Outcome, 34) },
        .{ "34", "large", @as(tests.Outcome, error.ReachedUnreachable) },
        .{ "1", "large", @as(tests.Outcome, 3) },
    }) |case| try tests.checkSource(&s, source ++ "const pool = Pool{ .n = " ++ case[0] ++ " }; const ptr = pool.get(." ++ case[1] ++ ") catch return 3; return @intCast(@intFromPtr(ptr)); }", "start", case[2]);
}

test "discarded comptime function addresses still check zero and alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn check() void { var addr: usize = ";
    const tail =
        \\;
        \\    _ = &addr;
        \\    _ = @as(*align(16) const fn (u32) u32, @ptrFromInt(addr));
        \\}
        \\export fn start() u8 { comptime check(); check(); return 17; }
    ;
    try tests.checkSource(&s, head ++ "0x1280" ++ tail, "start", 17);
    try testing.expectError(error.ReachedUnreachable, s.begin(head ++ "0" ++ tail, "start"));
    try testing.expectError(error.ReachedUnreachable, s.begin(head ++ "0x1288" ++ tail, "start"));
}

test "scalar integer addresses retain the pointer type and check alignment before use" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const p = @as(*const u16, @ptrFromInt(0xb8000));
        \\    const q: ?*u16 = @ptrFromInt(0xb8000);
        \\    const absent: ?*u16 = @ptrFromInt(0);
        \\    if (q != p or @intFromPtr(p) != 0xb8000) return 1;
        \\    const zero = comptime @intFromPtr(absent);
        \\    if (zero != 0) return 2;
        \\    if (comptime @intFromPtr(q) != 0xb8000) return 3;
        \\    const z: *allowzero u32 = @ptrFromInt(0);
        \\    const unaligned: *align(1) u32 = @ptrFromInt(3);
        \\    if (@intFromPtr(z) != 0 or @intFromPtr(unaligned) != 3) return 4;
        \\    const n = comptime @intFromPtr(@as(?*u16, @ptrFromInt(42)));
        \\    return @intCast(n);
        \\}
    , "start", 42);
    const source =
        \\fn read(n: u32) u8 {
        \\    const p: *align(8) u16 = @ptrFromInt(n);
        \\    if (@typeInfo(@TypeOf(p)).pointer.attrs.@"align" != 8) return 1;
        \\    return @intCast(@intFromPtr(p));
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return read(40); }", "start", 40);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return read(42); }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return read(0); }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s,
        \\fn from() *u16 { return @ptrFromInt(42); }
        \\fn addr(p: *const u16) usize { return @intFromPtr(p); }
        \\export fn start() u8 {
        \\    if (addr(@ptrFromInt(20)) != 20) return 1;
        \\    var p: *u16 = from();
        \\    if (@intFromPtr(p) != 42) return 2;
        \\    p = @ptrFromInt(38);
        \\    return @intCast(@intFromPtr(p));
        \\}
    , "start", 38);
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\fn addr(n: usize) u8 {
        \\    const p: *u8 = @ptrFromInt(n);
        \\    const x = comptime @intFromPtr(p);
        \\    return @intCast(x);
        \\}
        \\export fn start() u8 { return addr(42); }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { const p: *const u8 = @ptrFromInt(1); const q: *u8 = p; _ = q; return 0; }", "start"));
    try testing.expectEqualStrings("cast discards const qualifier", s.diagnostic.?.notes[0].message);
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { const p: *allowzero u8 = @ptrFromInt(1); const q: *u8 = p; _ = q; return 0; }", "start"));
    try testing.expectEqualStrings("'*allowzero u8' could have null values which are illegal in type '*u8'", s.diagnostic.?.notes[0].message);
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { const p: *u8 = @ptrFromInt(4); const q: *u16 = p; _ = q; return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { const p: *align(1) u16 = @ptrFromInt(3); const q: *u16 = p; _ = q; return 0; }", "start"));
    try testing.expectEqualStrings("pointer alignment '1' cannot cast into pointer alignment '2'", s.diagnostic.?.notes[0].message);
    inline for (.{ "*u16 = @ptrFromInt(0)", "*u16 = @ptrFromInt(3)", "?*u16 = @ptrFromInt(3)", "*u8 = @ptrFromInt(-1)" }) |init| {
        try testing.expectError(error.OutOfRange, s.begin("export fn start() u8 { const p: " ++ init ++ "; _ = p; return 1; }", "start"));
    }
}

test "generic specializations distinguish volatile and allowzero pointer types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn score(comptime T: type, n: u8) u8 {
        \\    if (T == *allowzero u8) return n + 6;
        \\    if (T == *volatile u8) return n + 9;
        \\    if (T == *allowzero [2]u8) return n + 12;
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    return score(*u8, 1) + score(*allowzero u8, 2) + score(*volatile u8, 3) +
        \\        score(*[2]u8, 4) + score(*allowzero [2]u8, 5);
        \\}
    , "start", 42);
}

test "allowzero and explicit alignment survive calls and indexed borrows" {
    const source =
        \\fn view(p: [*]align(16) allowzero u32, n: usize) []align(16) allowzero u32 { return p[0..n]; }
        \\fn pass(p: *align(8) u32) *align(8) u32 { return p; }
        \\fn present(p: ?[*]allowzero u32) bool { return p != null; }
        \\fn read(a: []align(16) allowzero u32, i: usize) usize {
        \\    if (@TypeOf(&a[0]) != *align(16) allowzero u32) return 1;
        \\    if (@TypeOf(&a[2]) != *align(8) u32) return 2;
        \\    if (@TypeOf(&a[i]) != *align(4) allowzero u32) return 3;
        \\    if (@TypeOf(a[2..]) != []align(8) u32) return 4;
        \\    if (@intFromPtr(pass(&a[2])) != @intFromPtr(a.ptr) + 8) return 6;
        \\    if (@TypeOf(a.ptr + 2) != [*]align(8) u32) return 7;
        \\    if (@TypeOf(a.ptr - i) != [*]align(4) allowzero u32) return 8;
        \\    if (@intFromPtr(a.ptr + i) != @intFromPtr(&a[i])) return 9;
        \\    return @intFromPtr(&a[i]);
        \\}
        \\fn run(n: usize) usize {
        \\    const p: [*]align(16) allowzero u32 = @ptrFromInt(n);
        \\    const opt: ?[*]allowzero u32 = p;
        \\    if (!present(opt) or present(null)) return 5;
        \\    return read(view(p, 10), 5);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "export fn start() usize { return run(0); }", "start", 20);
    try tests.checkSource(&s, source ++ "export fn start() usize { return run(16); }", "start", 36);
    try tests.checkSource(&s, source ++ "export fn start() usize { return run(8); }", "start", error.ReachedUnreachable);
}

test "fallible optional pointers keep a present zero distinct from null" {
    const source =
        \\fn pick(p: [*]allowzero u32, n: usize) error{Bad}!?[*]allowzero u32 {
        \\    if (n == 0) return null;
        \\    if (n > 4) return error.Bad;
        \\    return p;
        \\}
        \\fn pass(p: ?[*]allowzero const u32) ?[*]allowzero const u32 { return p; }
        \\fn read(p: [*]allowzero u32, n: usize) usize {
        \\    const q = forward(p, n) catch return 7;
        \\    const r = pass(q);
        \\    if (r == null) return 9;
        \\    const a = r.?[0..n];
        \\    return @intFromPtr(a.ptr) + a.len;
        \\}
        \\export fn start() usize {
        \\    const p: [*]allowzero u32 = @ptrFromInt(0);
        \\    return read(p, 0) + read(p, 3) + read(p, 5);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const forward = source ++ "fn forward(p: [*]allowzero u32, n: usize) error{Bad}!?[*]";
    const body = "const u32 { return pick(p, n); }";
    try tests.checkSource(&s, forward ++ "allowzero " ++ body, "start", 19);
    try testing.expectError(error.TypeMismatch, s.begin(forward ++ body, "start"));
}

test "fallible optional slices keep alignment and distinguish empty from null" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn pass(a: ?[]align(16) u32) !?[]align(16) const u32 { return a; }
        \\fn read(a: ?[]align(16) u32) usize {
        \\    const q = pass(a) catch return 1;
        \\    if (q == null) return 2;
        \\    const v = q.?;
        \\    if (@TypeOf(v.ptr) != [*]align(16) const u32) return 3;
        \\    return @intFromPtr(v.ptr) + v.len;
        \\}
        \\fn run(n: usize) usize {
        \\    const p: [*]align(16) u32 = @ptrFromInt(16);
        \\    return read(p[0..n]);
        \\}
        \\export fn start() usize { return read(null) + run(0) + run(5); }
    ;
    try tests.checkSource(&s, source, "start", 39);
}

test "fallible optional single pointers retain alignment and the caller's borrow" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn pick(p: *align(8) allowzero u32) !?*align(8) allowzero u32 { return p; }
        \\fn read(p: *align(8) allowzero u32) usize { return @intFromPtr(p); }
        \\export fn start() usize {
        \\    const p: *align(8) allowzero u32 = @ptrFromInt(0);
        \\    const q = pick(p) catch return 1;
        \\    if (q == null) return 2;
        \\    return read(q.?);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 0);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn pass(p: ?*allowzero u32) !?*allowzero u32 { return p; }
        \\fn leak() !?*allowzero u32 { var x: u32 = 1; return pass(&x); }
        \\export fn start() usize { const q = leak() catch return 1; return @intFromPtr(q.?); }
    , "start"));
}

test "optional pointer peers retain null and const through type parameters" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn check(comptime T: type, a: T, b: T) u8 {
        \\    if (a != null) return 1;
        \\    if (b) |p| return p.*;
        \\    return 3;
        \\}
        \\export fn start() u8 {
        \\    const a = @as(?*u8, @ptrFromInt(0));
        \\    const x: u8 = 45;
        \\    const b: ?*const u8 = &x;
    ;
    inline for (.{ "a, b", "b, a" }) |args| {
        try tests.checkSource(&s, head ++ "const T = @TypeOf(" ++ args ++ "); return check(T, a, b); }", "start", 45);
    }
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "return check(?*u8, a, b); }", "start"));
}

test "integer address result locations use the qualified pointer type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn take(p: *align(8) allowzero u32) usize { return @intFromPtr(p); }
        \\fn zero() *allowzero u32 { return @ptrFromInt(0); }
        \\fn pick() !?*align(8) allowzero u32 { return @ptrFromInt(0); }
        \\export fn start() usize {
        \\    const absent = pick() catch return 1;
        \\    if (absent != null) return 2;
        \\    return take(@ptrFromInt(0)) + @intFromPtr(zero());
        \\}
    , "start", 0);
    try testing.expectError(error.OutOfRange, s.begin(
        \\fn take(p: *align(8) u32) usize { return @intFromPtr(p); }
        \\export fn start() usize { return take(@ptrFromInt(4)); }
    , "start"));
    try testing.expectError(error.OutOfRange, s.begin(
        \\fn bad() *align(8) u32 { return @ptrFromInt(4); }
        \\export fn start() usize { return @intFromPtr(bad()); }
    , "start"));
}

test "integer address returns preserve the aligned array pointer payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\inline fn from(comptime T: type) error{Bad}!*align(@alignOf(T)) T {
        \\    return @ptrFromInt(
    ;
    const tail =
        \\);
        \\}
        \\export fn start() usize {
        \\    const p = from([0]u64) catch return 1;
        \\    if (@TypeOf(p) != *align(8) [0]u64) return 2;
        \\    if (@TypeOf(p) == *[0]u64) return 3;
        \\    return @intFromPtr(p) + p.len;
        \\}
    ;
    try tests.checkSource(&s, head ++ "4088" ++ tail, "start", 4088);
    try testing.expectError(error.OutOfRange, s.begin(head ++ "4092" ++ tail, "start"));
    try testing.expectError(error.OutOfRange, s.begin(head ++ "0" ++ tail, "start"));
    try tests.checkSource(&s,
        \\fn from() *align(16) const [3]u16 { return @ptrFromInt(32); }
        \\export fn start() usize {
        \\    const p = from();
        \\    if (@TypeOf(p) != *align(16) const [3]u16) return 1;
        \\    return @intFromPtr(p) + p.len;
        \\}
    , "start", 35);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn bad() *[1]u8 {
        \\    var local: u8 = 0;
        \\    return @ptrFromInt(@intFromPtr(&local));
        \\}
        \\export fn start() usize { return @intFromPtr(bad()); }
    , "start"));
}

test "a call cannot assume a nonzero or better aligned element address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn take(p: *u32) usize {return @intFromPtr(p);} export fn start() usize {const p: [*]";
    const tail = "u32 = @ptrFromInt(16); return take(&p[0]);}";
    try tests.checkSource(&s, head ++ "align(8) " ++ tail, "start", 16);
    inline for (.{ "align(1) ", "allowzero " }) |qualifier| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ qualifier ++ tail, "start"));
    }
    const offset =
        \\fn take(p: *align(8) u32) usize { return @intFromPtr(p); }
        \\fn read(p: [*]align(16) u32, i: usize) usize { return take(&p[
    ;
    const call = "]); } export fn start() usize { const p: [*]align(16) u32 = @ptrFromInt(16); return read(p, 2); }";
    try testing.expectError(error.TypeMismatch, s.begin(offset ++ "i" ++ call, "start"));
}

test "integer addresses must be nonzero and aligned before use" {
    const source =
        \\fn read(n: usize) u8 {
        \\    const p: [*]align(8) u8 = @ptrFromInt(n);
        \\    return @intCast(@intFromPtr(p));
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "export fn start() u8 { return read(8); }", "start", 8);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return read(9); }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return read(0); }", "start", error.ReachedUnreachable);
}

test "copied handles dispatch through borrowed contexts across layout edits" {
    const body =
        \\const State = struct { n: usize };
        \\const Ops = struct { bump: *const fn (*anyopaque) void, read: *const fn (*const anyopaque) u8 };
        \\fn bump(ctx: *anyopaque) void {
        \\    const state: *State = @ptrCast(@alignCast(ctx));
        \\    state.n += 7;
        \\}
        \\fn read(ctx: *const anyopaque) u8 {
        \\    const state: *const State = @ptrCast(@alignCast(ctx));
        \\    return @intCast(state.n);
        \\}
        \\fn make(state: *State, other: *const State) Handle {
        \\    return .{ .ptr = state, .other = other, .ops = &.{ .bump = bump, .read = read } };
        \\}
        \\fn apply(h: Handle) u8 {
        \\    h.ops.bump(h.ptr);
        \\    const ctx = h.other;
        \\    return h.ops.read(ctx) + h.ops.read(h.ptr);
        \\}
        \\export fn start() u8 {
        \\    var a = State{ .n = 3 };
        \\    const b = State{ .n = 21 };
        \\    var h = make(&a, &b);
        \\    const copy = h;
        \\    h.other = &a;
        \\    return apply(copy) + @as(u8, @intCast(a.n));
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        "const Handle = struct { ptr: *anyopaque, other: *const anyopaque, ops: *const Ops };",
        "const Handle = struct { ops: *const Ops, ptr: *anyopaque, other: *const anyopaque };",
    }) |layout| try tests.checkSource(&s, layout ++ body, "start", 41);
}

test "context records cannot return local addresses or discard const" {
    const prefix =
        \\const R = struct { n: usize };
        \\const H = struct { ptr: *anyopaque };
        \\const View = struct { ptr: *const anyopaque };
        \\fn make(r: *R) H { return .{ .ptr = r }; }
        \\fn wrap(ctx: *const anyopaque) View { return .{ .ptr = ctx }; }
        \\export fn start() u8 { const h = get(); const r: *const R = @ptrCast(@alignCast(h.ptr)); return @intCast(r.n); }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        "fn get() View { const r = R{ .n = 9 }; return .{ .ptr = &r }; }",
        "fn get() H { var r = R{ .n = 9 }; return make(&r); }",
        "fn get() H { var r = R{ .n = 9 }; var h: H = undefined; h.ptr = &r; return h; }",
        "fn get() View { var r = R{ .n = 9 }; const h = make(&r); return wrap(h.ptr); }",
        "fn get() View { var r = R{ .n = 9 }; const h = H{ .ptr = &r }; return .{ .ptr = h.ptr }; }",
    }) |body| try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "fn get() H { const r = R{ .n = 9 }; return .{ .ptr = &r }; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "fn get() H { const r = R{ .n = 9 }; const v = wrap(&r); return .{ .ptr = v.ptr }; }", "start"));
}

test "a handle to one local owner can save a local slice only in that frame" {
    const prefix =
        \\const R = struct { buf: ?[]u8 };
        \\const H = struct { ptr: *anyopaque };
        \\fn make(r: *R) H { return .{ .ptr = r }; }
        \\fn save(h: H, buf: []u8) void {
        \\    const r: *R = @ptrCast(@alignCast(h.ptr));
        \\    r.buf = buf;
        \\}
        \\fn read(foreign: *R) ?[]u8 {
        \\    var buf = [_]u8{42};
        \\    var r = R{ .buf = null };
    ;
    const suffix =
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{0};
        \\    var other = R{ .buf = &bytes };
        \\    return read(&other).?[0];
        \\}
    ;
    const local = prefix ++ "const h = make(&r); const copy = h; save(copy, &buf); ";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, local ++ "const dst = foreign.buf orelse return null; dst[0] = r.buf.?[0]; return foreign.buf;" ++ suffix, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(local ++ "_ = foreign; return r.buf;" ++ suffix, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "var h = make(&r); h.ptr = foreign; const copy = h; save(copy, &buf); return foreign.buf;" ++ suffix, "start"));
}

test "a direct consumer cannot publish borrowed bytes through a caller's record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    var r: R = undefined;
        \\    r.count = 3;
        \\    forward(&r);
        \\    return r.count;
        \\}
        \\fn forward(r: *R) void {
        \\    var bytes = [_]u8{39};
        \\    consume(r, &bytes);
        \\}
        \\fn consume(r: *R, bytes: []u8) void {
    ;
    const pointer = "const R = struct { count: u8, ptr: [*]u8 };";
    const address = "const R = struct { count: u8, address: usize };";
    const slice = "const R = struct { count: u8, saved: ?[]u8 };";
    const read = slice ++ head ++ "r.count += bytes[0]; }";
    try tests.checkSource(&s, read, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(pointer ++ head ++ "r.ptr = bytes.ptr; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(address ++ head ++ "const addr = @intFromPtr(bytes.ptr); r.address = addr; }", "start"));
    inline for (.{
        "r.* = .{ .count = 3, .saved = bytes };",
        "r.saved = bytes;",
    }) |store| try testing.expectError(error.UnsupportedBody, s.begin(slice ++ head ++ store ++ " }", "start"));
    try tests.checkSource(&s, read, "start", 42);
}

test "a specialized consumer may publish incoming bytes but not a later local slice on replay" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const R = struct { count: u8, saved: []const u8 };
        \\export fn start() u8 {
        \\    var r = R{ .count = 0, .saved = "z" };
        \\    forward(&r, "!");
        \\    return r.count + r.saved[0];
        \\}
        \\fn forward(r: *R, incoming: []const u8) void {
        \\    var bytes = [_]u8{6};
        \\    consume(incoming, 3, &bytes, r);
        \\}
        \\fn consume(incoming: []const u8, comptime bias: u8, local: []const u8, r: *R) void {
        \\    r.count = local[0] + bias;
    ;
    const safe = head ++ "r.saved = incoming; }";
    try tests.checkSource(&s, safe, "start", 42);
    try tests.checkSource(&s, head ++ "r.count += 1; r.saved = incoming; }", "start", 43);
    try testing.expectEqual(2, s.committed.?.reused);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "r.saved = local; r.count += incoming[0]; }", "start"));
    try testing.expectEqual(9, s.diagnostic.?.location.line);
    try tests.checkSource(&s, safe, "start", 42);
}

test "a local loop record can accompany an unused handle until the callee saves its bytes" {
    const setup =
        \\const Sink = struct { saved: []const u8 };
        \\const Handle = struct { ctx: *anyopaque };
        \\export fn start() u8 {
        \\    var sink = Sink{ .saved = "z" };
        \\    return fill(&sink);
        \\}
        \\fn fill(ctx: *anyopaque) u8 {
        \\    var bytes = [_]u8{21};
        \\    var b = Buffer{ .bytes = &bytes, .n = 0 };
        \\    const h = Handle{ .ctx = ctx };
        \\    for (0..2) |_|
    ;
    const buffer =
        \\    return b.n;
        \\}
        \\const Buffer = struct {
        \\    bytes: []const u8,
        \\    n: u8,
    ;
    inline for (.{
        "b.add(h);\n" ++ buffer ++ "fn add(self: *Buffer, handle: Handle) void {",
        "Buffer.add(h, &b, .{b.n});\n" ++ buffer ++ "fn add(handle: Handle, self: *Buffer, args: anytype) void { _ = args;",
    }) |variant| {
        const head = setup ++ " " ++ variant ++ "self.n += self.bytes[0];";
        const consume = head ++ "_ = handle; } };";
        const save = head ++ "const sink: *Sink = @ptrCast(@alignCast(handle.ctx)); sink.saved = self.bytes; } };";
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try tests.checkSource(&s, consume, "start", 42);
        try testing.expectError(error.UnsupportedBody, s.begin(save, "start"));
        try testing.expectEqual(11, s.diagnostic.?.location.line);
        try tests.checkSource(&s, consume, "start", 42);
    }
}

test "projected receivers and record slices can lend bytes in a loop but cannot publish them through a handle" {
    const head =
        \\const Dest = struct { v: []u8 };
        \\const Wrapper = struct { buf: Buffer };
        \\const Handle = struct { ctx: *anyopaque };
        \\export fn start() u8 {
        \\    var initial = [_]u8{2};
        \\    var dest = Dest{ .v = &initial };
        \\    return fill(.{ .ctx = &dest });
        \\}
        \\fn fill(handle: Handle) u8 {
        \\    var bytes = [_]u8{ 19, 22 };
        \\    var buffers: [2]Wrapper = undefined;
        \\    buffers[0] = .{ .buf = .{ .bytes = bytes[0..1] } };
        \\    buffers[1] = .{ .buf = .{ .bytes = bytes[1..2] } };
        \\    var i: usize = 0;
        \\    while (i < 2) : (i += 1) {
    ;
    const tail =
        \\    }
        \\    return bytes[0] + bytes[1];
        \\}
        \\const Buffer = struct {
        \\    bytes: []u8,
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "const top = &buffers[i]; top.buf.add(handle);", "fn add(self: *Buffer, handle: Handle) void {" },
        .{ "const w = &buffers[i].buf; Buffer.add(handle, w);", "fn add(handle: Handle, self: anytype) void {" },
        .{ "const w = &buffers[i].buf; Buffer.add(handle, w);", "inline fn add(handle: Handle, self: anytype) void {" },
        .{ "Buffer.add(handle, buffers[i..]);", "fn add(handle: Handle, items: []Wrapper) void { const self = &items[0].buf;" },
    }) |case| {
        const source = head ++ "\n" ++ case[0] ++ tail ++ case[1] ++ "const dest: *Dest = @ptrCast(@alignCast(handle.ctx));";
        const consume = source ++ "self.bytes[0] += dest.v[0]; } };";
        try tests.checkSource(&s, consume, "start", 45);
        try testing.expectError(error.UnsupportedBody, s.begin(source ++ "dest.v = self.bytes; } };", "start"));
        try testing.expectEqual(16, s.diagnostic.?.location.line);
        try tests.checkSource(&s, consume, "start", 45);
    }
}

test "a fallible writer call checks local loans at zero and nonzero field offsets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "", "pad: usize = 0," }) |padding| {
        const head = "const Wrapper = struct {" ++ padding ++
            \\    buf: Buffer };
            \\const Buffer = struct { bytes: []u8 };
            \\const Handle = struct { ctx: *anyopaque };
            \\fn copy(h: Handle) Handle { return h; }
            \\export fn start() u8 {
            \\    var initial = [_]u8{2};
            \\    var dest = Buffer{ .bytes = &initial };
            \\    return fill(.{ .ctx = &dest });
            \\}
            \\fn fill(handle: Handle) u8 {
            \\    var bytes = [_]u8{ 19, 22 };
            \\    var outer = Wrapper{ .buf = .{ .bytes = &bytes } };
            \\    const w = &outer.buf;
            \\    for (0..2) |i| add(copy(handle), w, "ab", i) catch return 0;
            \\    return bytes[0] + bytes[1];
            \\}
            \\inline fn add(h: Handle, w: anytype, name: []const u8, i: usize) error{Short}!void {
            \\    if (i >= name.len) return error.Short;
            \\    const dest: *Buffer = @ptrCast(@alignCast(h.ctx));
        ;
        const consume = head ++ "w.bytes[i] += dest.bytes[0]; }";
        try tests.checkSource(&s, consume, "start", 45);
        try testing.expectError(error.UnsupportedBody, s.begin(head ++ "dest.bytes = w.bytes; }", "start"));
        try tests.checkSource(&s, consume, "start", 45);
    }
}

test "a loop lends an erased record result but cannot publish its bytes" {
    const head =
        \\const Sink = struct { saved: ?[]u8 };
        \\const Buffer = struct { ctx: *anyopaque, bytes: []u8 };
        \\fn init(ctx: *anyopaque, bytes: []u8) Buffer { return .{ .ctx = ctx, .bytes = bytes }; }
        \\export fn start() u8 {
        \\    var sink = Sink{ .saved = null };
        \\    return fill(&sink);
        \\}
        \\fn fill(ctx: *anyopaque) u8 {
        \\    var bytes = [_]u8{40};
        \\    var b = init(ctx, &bytes);
        \\    for (0..2) |_| bump(&b);
        \\    return bytes[0];
        \\}
        \\fn bump(ctx: *anyopaque) void {
        \\    const b: *Buffer = @ptrCast(@alignCast(ctx));
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const consume = head ++ "b.bytes[0] += 1; }";
    try tests.checkSource(&s, consume, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "const out: *Sink = @ptrCast(@alignCast(b.ctx)); out.saved = b.bytes; }", "start"));
    try testing.expectEqual(11, s.diagnostic.?.location.line);
    try tests.checkSource(&s, consume, "start", 42);
}

test "an owned loop receiver still needs a non-retaining context on every revision" {
    const head =
        \\const Sink = struct { saved: []u8 };
        \\const Buffer = struct {
        \\    ctx: *anyopaque,
        \\    bytes: []u8,
        \\    fn add(self: *Buffer, i: usize) void { leaf(self, i); }
        \\};
        \\export fn start() u8 {
        \\    var original = [_]u8{1};
        \\    var sink = Sink{ .saved = &original };
        \\    return fill(&sink);
        \\}
        \\fn fill(sink: *Sink) u8 {
        \\    var bytes = [_]u8{ 19, 22 };
        \\    var buffer = Buffer{ .ctx = sink, .bytes = &bytes };
        \\    var i: usize = 0;
        \\    while (i < 2) : (i += 1) buffer.add(i);
        \\    return bytes[0] + bytes[1];
        \\}
        \\fn leaf(b: *Buffer, i: usize) void {
    ;
    const consume = head ++ "b.bytes[i] += 1; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, consume, "start", 43);
    const save = head ++ "const out: *Sink = @ptrCast(@alignCast(b.ctx)); ";
    inline for (.{
        "if (i == 1) out.saved = b.bytes;",
        "const copy = out; if (i == 0) copy.saved = b.bytes else b.bytes[i] = copy.saved[0];",
        "const copy = b; if (i == 1) out.saved = copy.bytes;",
    }) |edit| {
        try testing.expectError(error.UnsupportedBody, s.begin(save ++ edit ++ " }", "start"));
        // The unchanged call must fail, not the leaf that stores the slice.
        try testing.expectEqual(16, s.diagnostic.?.location.line);
    }
    try tests.checkSource(&s, consume, "start", 43);
}

test "tuple dispatch lends inline bytes alongside options but rejects publication on replay" {
    const source =
        \\const Sink = struct { saved: ?[]u8 };
        \\const Buffer = struct { ctx: *anyopaque, bytes: [2]u8 };
        \\const Options = struct { delta: u8 };
        \\fn dispatch(comptime f: anytype, args: anytype) void { @call(.auto, f, args); }
        \\fn forward(ctx: *anyopaque) u8 {
        \\    var b = Buffer{ .ctx = ctx, .bytes = .{ 31, 7 } };
        \\    dispatch(change, .{ &b, Options{ .delta = 11 } });
        \\    return b.bytes[0];
        \\}
        \\export fn start() u8 { var sink = Sink{ .saved = null }; return forward(&sink); }
        \\fn change(b: *Buffer, opts: Options) void {
        \\    b.bytes[0] += opts.delta;
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "}", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++
        \\    const sink: *Sink = @ptrCast(@alignCast(b.ctx));
        \\    sink.saved = &b.bytes;
        \\}
    , "start"));
}

test "an owned receiver can mutate inline bytes but cannot publish them through its context" {
    const source =
        \\const Sink = struct { saved: ?[]u8 };
        \\const Buffer = struct {
        \\    ctx: *anyopaque,
        \\    bytes: [2]u8,
        \\    fn bump(self: *Buffer) void { change(self); }
        \\};
        \\fn forward(ctx: *anyopaque) u8 {
        \\    var b = Buffer{ .ctx = ctx, .bytes = .{ 37, 5 } };
        \\    b.bump();
        \\    return b.bytes[0];
        \\}
        \\export fn start() u8 { var sink = Sink{ .saved = null }; return forward(&sink); }
        \\fn change(b: *Buffer) void {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "b.bytes[0] += b.bytes[1]; }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++
        \\    const sink: *Sink = @ptrCast(@alignCast(b.ctx));
        \\    sink.saved = &b.bytes;
        \\}
    , "start"));
    try testing.expectEqual(9, s.diagnostic.?.location.line);
}

test "an owned receiver can use its local slice but cannot publish it through its context" {
    const source =
        \\const R = struct { buf: ?[]u8 };
        \\const H = struct { ptr: *anyopaque, bytes: []u8 };
        \\fn forward(ctx: *anyopaque) u8 {
        \\    var buf = [_]u8{41};
        \\    var h = H{ .ptr = ctx, .bytes = &buf };
        \\    use(&h);
        \\    return buf[0];
        \\}
        \\export fn start() u8 { var r = R{ .buf = null }; return forward(&r); }
        \\fn use(h: *H) void { change(h); }
        \\
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "fn change(h: *H) void { h.bytes[0] += 1; }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++
        \\extern fn save(ptr: *u8) void;
        \\fn change(h: *H) void { save(&h.bytes[0]); }
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(source ++
        \\fn change(h: *H) void {
        \\    const r: *R = @ptrCast(@alignCast(h.ptr));
        \\    r.buf = h.bytes;
        \\}
    , "start"));
}

test "an owned context borrowing local bytes may consume a second local slice" {
    const source =
        \\const R = struct { buf: ?[]u8 };
        \\const H = struct { ptr: *anyopaque, bytes: []u8 };
        \\fn forward(ctx: *anyopaque) u8 {
        \\    var buf = [_]u8{41};
        \\    var h = H{ .ptr = ctx, .bytes = &buf };
        \\    var more = [_]u8{7};
        \\    use(&h, &more);
        \\    return buf[0];
        \\}
        \\export fn start() u8 { var r = R{ .buf = null }; return forward(&r); }
        \\fn use(h: *H, more: []u8) void {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "h.bytes[0] += more[0]; }", "start", 48);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++
        \\    const r: *R = @ptrCast(@alignCast(h.ptr));
        \\    r.buf = more;
        \\}
    , "start"));
}

test "an expanded handle may mutate local bytes but its callback cannot retain them" {
    const head =
        \\const Sink = struct { saved: []u8 };
        \\const Handle = struct {
        \\    ptr: *anyopaque,
        \\    callback: *const fn (*anyopaque, []u8) void,
        \\    inline fn apply(h: Handle, bytes: []u8) void {
        \\        h.callback(h.ptr, bytes);
        \\    }
        \\};
        \\fn run(h: Handle) u8 {
        \\    var bytes = [_]u8{40};
        \\    var i: usize = 0;
        \\    while (i < 2) : (i += 1) h.apply(&bytes);
        \\    return bytes[0];
        \\}
        \\export fn start() u8 {
        \\    var sink = Sink{ .saved = &.{} };
        \\    return run(.{ .ptr = &sink, .callback = update });
        \\}
        \\fn update(ptr: *anyopaque, bytes: []u8) void {
        \\    const sink: *Sink = @ptrCast(@alignCast(ptr));
        \\    if (sink.saved.len == 0) bytes[0] += 1;
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "}", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "sink.saved = bytes; }", "start"));
    try tests.checkSource(&s, head ++ "}", "start", 42);
}

test "appendSlice may copy local words but cannot publish the slice through its handle" {
    const head =
        \\const Sink = struct { saved: []const u32 };
        \\const Handle = struct { ptr: *anyopaque };
        \\const Parser = struct {
        \\    handle: Handle,
        \\    extra: List,
        \\    fn expr(p: *Parser, n: u32) !void {
        \\        try p.extra.appendSlice(p.handle, &.{ n, n + 2 });
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var sink = Sink{ .saved = &.{} };
        \\    var p = Parser{ .handle = .{ .ptr = &sink }, .extra = .{ .total = 0 } };
        \\    p.expr(20) catch return 0;
        \\    return p.extra.total;
        \\}
        \\const List = struct {
        \\    total: u32,
        \\    fn appendSlice(l: *List, h: Handle, words: []const u32) error{Bad}!void {
        \\        const sink: *Sink = @ptrCast(@alignCast(h.ptr));
        \\        if (sink.saved.len != 0) return error.Bad;
        \\        l.total = words[0] + words[1];
    ;
    const tail = " } };";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "sink.saved = words;" ++ tail, "start"));
    try testing.expectEqual(7, s.diagnostic.?.location.line);
    try tests.checkSource(&s, head ++ tail, "start", 42);
}

test "a copied handle cannot retain a shorter lived slice through its context" {
    const source =
        \\const R = struct { buf: ?[]u8 };
        \\const H = struct { ptr: *anyopaque };
        \\fn save(h: H, buf: []u8) void {
        \\    const r: *R = @ptrCast(@alignCast(h.ptr));
        \\    r.buf = buf;
        \\}
        \\fn forward(h: H) void {
        \\    var buf = [_]u8{42};
        \\    save(h, &buf);
        \\}
        \\export fn start() u8 {
        \\    var r = R{ .buf = null };
        \\    const h = H{ .ptr = &r };
        \\    forward(h);
        \\    return 0;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.UnsupportedBody, s.begin(source, "start"));
}

test "slice length writes update the borrowed descriptor without replacing its data" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { guard: usize, items: []u8 };
        \\fn resize(p: *R, q: *const R) usize {
        \\    p.items.len = 1;
        \\    const n = q.items.len;
        \\    p.items.len += 2;
        \\    p.items[2] = 37;
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 5, 6, 7, 8 };
        \\    var r = R{ .guard = 32, .items = &bytes };
        \\    if (resize(&r, &r) != 1 or r.items.len != 3 or r.guard != 32) return 0;
        \\    return bytes[2];
        \\}
    , "start", 37);
    const head = "const R = struct { items: []const u8 }; ";
    try tests.checkSource(&s, head ++
        \\export fn start() usize {
        \\    var r = R{ .items = "abcd" };
        \\    r.items.len -= 1;
        \\    return r.items.len;
        \\}
    , "start", 3);
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\fn shrink(p: *const R) void { p.items.len -= 1; }
        \\export fn start() usize {
        \\    const r = R{ .items = "abcd" };
        \\    shrink(&r);
        \\    return r.items.len;
        \\}
    , "start"));
}

test "an imported aligned slice length store is visible through an alias" {
    const R = struct { before: usize, items: []align(16) u8, after: usize };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "*const R", "*R" }, .{ false, true }) |ptr, writable| {
        const root = std.fmt.comptimePrint(
            \\const R = @import("R.zig");
            \\const Ops = struct {{ f: *const fn ({0s}, *const R, usize) usize }};
            \\export fn start() u8 {{ const o = Ops{{ .f = resize }}; _ = o; return 0; }}
            \\fn resize(p: {0s}, alias: *const R, n: usize) usize {{
            \\    p.items.len = n;
            \\    return alias.items.len;
            \\}}
        , .{ptr});
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "R.zig", .bytes = "before: usize, items: []align(16) u8, after: usize," },
        };
        if (writable) try s.beginFiles(&files, "start") else try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    }
    const unit = s.state.building.units.get("root.zig:resize").?;
    var cells: [@sizeOf(R)]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const base = try mem.alloc(@sizeOf(R), @alignOf(R));
    const items = base + @offsetOf(R, "items");
    try mem.store(base + @offsetOf(R, "before"), 8, 17);
    try mem.store(items, 8, 0x1234_5678_9000);
    try mem.store(items + 8, 8, 91);
    try mem.store(base + @offsetOf(R, "after"), 8, 23);
    var scratch: [32]u64 = undefined;
    try testing.expectEqual(37, try unit.state.ready.executeMemory(&.{ base, base, 37 }, &.{}, &scratch, 16, &mem, &.{}));
    try testing.expectEqual(17, try mem.load(base + @offsetOf(R, "before"), 8));
    try testing.expectEqual(0x1234_5678_9000, try mem.load(items, 8));
    try testing.expectEqual(37, try mem.load(items + 8, 8));
    try testing.expectEqual(23, try mem.load(base + @offsetOf(R, "after"), 8));
}

test "advancing a lazy slice field updates aliases only on the taken edge" {
    const root =
        \\const R = @import("R.zig");
        \\const Ops = struct { f: *const fn (*R, *const R, usize) usize };
        \\export fn start() u8 { const o = Ops{ .f = advance }; _ = o; return 0; }
        \\fn advance(dst: *R, alias: *const R, n: usize) usize {
        \\    const old = alias.remaining;
    ;
    const tail = "return old.len * 10 + alias.remaining.len; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "if (n <= old.len) dst.remaining = dst.remaining[n..];" ++ tail },
        .{ .path = "R.zig", .bytes = "pad: i96, remaining: []u8, needed: usize," },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.beginFiles(&files, "start");
    const unit = s.state.building.units.get("root.zig:advance").?;
    try testing.expect(unit.retention.stores_descriptor);
    var cells: [48]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const base = try mem.alloc(cells.len, 16);
    try mem.store(base + 16, 8, 0x1020);
    try mem.store(base + 24, 8, 7);
    try mem.store(base + 32, 8, 91);
    var scratch: [64]u64 = undefined;
    for ([_]u64{ 9, 3, 4 }, [_]u64{ 77, 74, 40 }, [_]u64{ 0, 3, 7 }) |n, result, consumed| {
        try testing.expectEqual(result, try unit.state.ready.executeMemory(&.{ base, base, n }, &.{}, &scratch, 32, &mem, &.{}));
        try testing.expectEqual(0x1020 + consumed, try mem.load(base + 16, 8));
        try testing.expectEqual(7 - consumed, try mem.load(base + 24, 8));
        try testing.expectEqual(91, try mem.load(base + 32, 8));
    }
    s.cancel();
    files[0].bytes = root ++ "alias.remaining = dst.remaining[n..];" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = root ++ "const view: []const u8 = old; dst.remaining = view[n..];" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = root ++ "var tmp = [_]u8{ 1, 2 }; if (n != 0) dst.remaining = &tmp;" ++ tail;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "replacing an imported aligned slice checks access, alignment and lifetime" {
    const root =
        \\const R = @import("R.zig");
        \\const Ops = struct { f: *const fn (*R, *const R) void };
        \\export fn start() u8 { const o = Ops{ .f = replace }; _ = o; return 0; }
        \\fn replace(dst: *R, src: *const R) void {
    ;
    const fields = "guard: usize, items: []align(16) u8, source: ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "dst.items = src.source; }" },
        .{ .path = "R.zig", .bytes = fields ++ "[]align(32) u8," },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.beginFiles(&files, "start");
    const unit = s.state.building.units.get("root.zig:replace").?;
    var cells: [40]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const base = try mem.alloc(cells.len, 8);
    const words = [_]u64{ 17, 0x1010, 91, 0x2020, 37 };
    for (words, 0..) |word, i| try mem.store(base + i * 8, 8, word);
    var scratch: [32]u64 = undefined;
    _ = try unit.state.ready.executeMemory(&.{ base, base }, &.{}, &scratch, 16, &mem, &.{});
    for ([_]u64{ 17, 0x2020, 37, 0x2020, 37 }, 0..) |word, i| try testing.expectEqual(word, try mem.load(base + i * 8, 8));
    s.cancel();
    inline for (.{ "[]align(8) u8,", "[]align(16) const u8," }) |source| {
        files[1].bytes = fields ++ source;
        try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    }
    files[0].bytes = root ++ "src.items = dst.items; }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = root ++ "_ = src; var tmp align(16) = [_]u8{ 1, 2 }; dst.items = &tmp; }";
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "a named pointer result looks up the pointee's declaration and borrows the original cell" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Other = struct { value: u32 };
        \\var other: Other = undefined;
        \\var cell: Item = undefined;
        \\const Item = struct {
        \\    value: u32,
        \\    fn get(bytes: []u8)
    ;
    const tail =
        \\ }
        \\};
        \\export fn start() u32 {
        \\    var bytes = [_]u8{31};
    ;
    const good = head ++ " *Item { cell.value = bytes[0]; return &cell;" ++ tail;
    const write = " p.value += 2; return cell.value; }";
    const shorthand = " const p: *Item = .get(&bytes);" ++ write;
    try tests.checkSource(&s, good ++ shorthand, "start", 33);
    try tests.checkSource(&s, good ++ " const p: *Item = Item.get(&bytes);" ++ write, "start", 33);
    try tests.checkSource(&s, good ++ " const p = Item.get(&bytes);" ++ write, "start", 33);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " *Other { other.value = bytes[0]; return &other;" ++ tail ++ shorthand, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " *const Item { cell.value = bytes[0]; return &cell;" ++ tail ++ shorthand, "start"));
    try tests.checkSource(&s, good ++ " const p: *const Item = .get(&bytes); return p.value; }", "start", 31);
}

test "opaque pointer locals retain identity, access and declared alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const A = opaque {};
        \\const B = opaque {};
        \\fn keep(p: *A) *A { var q = p; _ = &q; return q; }
        \\export fn start() u32 {
        \\    var x: u32 = 37;
        \\    const a: *A = @ptrCast(&x);
    ;
    try tests.checkSource(&s, head ++
        \\    const saved: *const A = keep(a);
        \\    const view: *const u32 = @ptrCast(@alignCast(saved));
        \\    const erased: ?*align(@alignOf(u32)) anyopaque = &x;
        \\    var current: *align(4) anyopaque = &x;
        \\    current = erased.?;
        \\    const write: *u32 = @ptrCast(current);
        \\    write.* += 5;
        \\    return view.*;
        \\}
    , "start", 42);
    inline for (.{
        "const b: *B = a; _ = b;",
        "const b: *A = &x; _ = b;",
        "const b: *const A = a; _ = keep(b);",
        "const b: *const A = a; const c: *u32 = @ptrCast(@alignCast(b)); _ = c;",
        "const b: *const u32 = &x; const c: *anyopaque = b; _ = c;",
        "const b: *align(8) anyopaque = &x; _ = b;",
        "const b: ?*align(8) anyopaque = &x; _ = b;",
        "const b: *anyopaque = &x; const c: *u32 = @ptrCast(b); _ = c;",
    }) |body| try testing.expectError(error.TypeMismatch, s.begin(head ++ "_ = keep(a); " ++ body ++ " return 0; }", "start"));
}

test "indirect opaque context stores reject frame addresses and const data" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Batch = struct { userdata: ?*anyopaque };
        \\const Storage = struct { batch: *Batch };
        \\var data: u32 = 42;
        \\fn save(storage: *Storage) void {
    ;
    const tail =
        \\}
        \\fn run(batch: *Batch) void {
        \\    var storage = Storage{ .batch = batch };
        \\    save(&storage);
        \\}
        \\export fn start() u32 {
        \\    var batch = Batch{ .userdata = null };
        \\    run(&batch);
        \\    return if (batch.userdata != null) data else 0;
        \\}
    ;
    try tests.checkSource(&s, head ++ "storage.batch.userdata = &data;" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var n: u32 = 1; storage.batch.userdata = &n;" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const n: u32 = 1; storage.batch.userdata = &n;" ++ tail, "start"));
}

test "opaque contexts borrow the caller's record across direct and indirect calls" {
    const source =
        \\const R = struct { n: usize };
        \\fn bump(ctx: *anyopaque) void {
        \\    const r: *R = @ptrCast(@alignCast(ctx));
        \\    r.n += 7;
        \\}
        \\fn read(ctx: *const anyopaque) u8 {
        \\    const r: *const R = @ptrCast(@alignCast(ctx));
        \\    return @intCast(r.n);
        \\}
        \\fn apply(ctx: *anyopaque, f: *const fn (*anyopaque) void, g: *const fn (*const anyopaque) u8) u8 {
        \\    f(ctx);
        \\    return g(ctx);
        \\}
        \\export fn start() u8 {
        \\    var r = R{ .n = 3 };
        \\    const ctx: *anyopaque = &r;
        \\    bump(ctx);
        \\    const a = read(&r);
        \\    const b = apply(ctx, bump, read);
        \\    return a + b + @as(u8, @intCast(r.n));
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 44);
}

test "opaque context cast observes the file record layout through a self alias" {
    const root =
        \\const State = @import("state.zig");
        \\export fn start() usize {
        \\    var bytes = [_]u8{ 1, 2, 3 };
        \\    var s = State{ .end = 9, .buffer = &bytes };
        \\    State.resize(&s);
        \\    return s.end;
        \\}
    ;
    const body =
        \\const State = @This();
        \\pub fn resize(ctx: *anyopaque) void {
        \\    const self: *State = @ptrCast(@alignCast(ctx));
        \\    advance(self, self.buffer.len);
        \\}
        \\fn advance(self: *State, n: usize) void { self.end += n; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "state.zig", .bytes = "end: usize, buffer: []u8, " ++ body },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 12);
    files[1].bytes = "buffer: []u8, end: usize, " ++ body;
    try tests.checkFiles(&s, &files, "start", 12);
}

test "conditional opaque fields erase the selected pointer without losing const or lifetime checks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Header = extern struct { control: ?*const anyopaque, len: usize };
        \\fn read(control: []const u8) u8 {
        \\    const msg: Header = .{
        \\        .control = if (control.len == 0) null else @constCast(control.ptr),
        \\        .len = control.len,
        \\    };
        \\    if (msg.control == null) return 7;
        \\    const p: *const u8 = @ptrCast(msg.control.?);
        \\    return p.*;
        \\}
        \\export fn start() u8 { return read("") + read("#"); }
    , "start", 42);
    const header = "const H = extern struct { ctx: ?*anyopaque };";
    try testing.expectError(error.TypeMismatch, s.begin(header ++
        \\fn read(bytes: []const u8) u8 {
        \\    const h: H = .{ .ctx = if (bytes.len == 0) null else bytes.ptr };
        \\    return @intFromBool(h.ctx == null);
        \\}
        \\export fn start() u8 { return read("x"); }
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(header ++
        \\fn leak(use: bool) H {
        \\    var buf: [2]u8 = undefined;
        \\    const bytes: []u8 = &buf;
        \\    return .{ .ctx = if (use) bytes.ptr else null };
        \\}
        \\export fn start() u8 { const h = leak(true); return @intFromBool(h.ctx == null); }
    , "start"));
}

test "an optional opaque field borrows the address of a scalar constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const header = "const H = struct { ctx: ?*const anyopaque = null };";
    try tests.checkSource(&s, header ++
        \\fn read(value: usize) usize {
        \\    var h = H{};
        \\    h.ctx = &value;
        \\    const p: *const usize = @ptrCast(@alignCast(h.ctx.?));
        \\    return p.*;
        \\}
        \\export fn start() usize {
        \\    var h = H{};
        \\    const n: usize = 42;
        \\    const addr = @intFromPtr(&n);
        \\    h.ctx = &n;
        \\    if (addr != @intFromPtr(h.ctx.?)) return 1;
        \\    const p: *const usize = @ptrCast(@alignCast(h.ctx.?));
        \\    return read(p.*);
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const H = struct { ctx: ?*anyopaque = null };
        \\export fn start() usize {
        \\    var h = H{};
        \\    const n: usize = 42;
        \\    h.ctx = &n;
        \\    return @intFromPtr(h.ctx.?);
        \\}
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(header ++
        \\fn leak(n: usize) H {
        \\    var h = H{};
        \\    h.ctx = &n;
        \\    return h;
        \\}
        \\export fn start() usize { return @intFromPtr(leak(42).ctx.?); }
    , "start"));
}

test "optional opaque context casts check the address and preserve access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = @This();
        \\n: usize,
        \\fn bump(ctx: ?*anyopaque) void {
        \\    const r: *R = @ptrCast(@alignCast(ctx));
        \\    r.n += 7;
        \\}
        \\export fn start() usize { var r = R{ .n = 35 }; bump(&r); return r.n; }
    , "start", 42);
    try tests.checkSource(&s,
        \\const R = struct { n: usize };
        \\const H = struct { ctx: ?*anyopaque };
        \\fn check(h: H) u8 { const r: *R = @ptrCast(@alignCast(h.ctx)); _ = r; return 8; }
        \\export fn start() u8 { return check(.{ .ctx = null }); }
    , "start", error.ReachedUnreachable);
    const head =
        \\const R = struct { n: usize };
        \\fn check(ctx: ?*const anyopaque) u8 {
    ;
    const check = head ++ "const r: *const R = @ptrCast(@alignCast(ctx)); _ = r; return 8; }";
    try tests.checkSource(&s, check ++ "export fn start() u8 { return check(null); }", "start", error.ReachedUnreachable);
    // The model places the first byte-aligned allocation at address 1.
    try tests.checkSource(&s, check ++ "export fn start() u8 { var n: u8 = 0; return check(&n); }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s, check ++ "export fn start() u8 { var n: usize = 0; return check(&n); }", "start", 8);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const r: *R = @ptrCast(@alignCast(ctx)); _ = r; return 8; } export fn start() u8 { return check(null); }", "start"));
}

test "erasing a scalar pointer argument preserves its address and access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const pass =
        \\fn pass(p: *const u32) usize { return address(p); }
        \\export fn start() usize { return pass(@ptrFromInt(44)); }
    ;
    const read = "fn address(p: *const anyopaque) usize { return @intFromPtr(p); }";
    try tests.checkSource(&s, pass ++ read, "start", 44);
    try testing.expectError(error.TypeMismatch, s.begin(pass ++ "fn address(p: *anyopaque) usize { return @intFromPtr(p); }", "start"));
    try tests.checkSource(&s, read ++
        \\fn pass(p: *allowzero const u32) usize { return address(p); }
        \\export fn start() usize { return pass(@ptrFromInt(0)); }
    , "start", error.ReachedUnreachable);
}

test "opaque context casts check alignment even before a field load" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    // The model places the first byte-aligned allocation at address 1.
    const source =
        \\const R = struct { n: usize };
        \\const Byte = struct { n: u8 };
        \\fn check(ctx: *const anyopaque) u8 {
        \\    const r: *const R = @ptrCast(@alignCast(ctx));
        \\    _ = r;
        \\    return 8;
        \\}
        \\export fn start() u8 { const x = Byte{ .n = 4 }; return check(&x); }
    ;
    try tests.checkSource(&s, source, "start", error.ReachedUnreachable);
}

test "opaque context cast preserves incomplete file identity and checks alignment" {
    const source =
        \\field: ?*u8 = null,
        \\const R = @This();
        \\fn pass(_: *R) u8 { return 37; }
        \\fn check(ctx: ?*anyopaque) u8 {
        \\    const r: *R = @ptrCast(@alignCast(ctx.?));
        \\    return pass(r);
        \\}
        \\export fn start() u8 { const p: [*]u8 = @ptrFromInt(24); return check(p); }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 37);
    try tests.checkSource(&s, "n: usize align(16), " ++ source, "start", error.ReachedUnreachable);
}

test "conditional literals take the wide record field's integer type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const R = struct { n: i96 };
        \\fn make(b: bool) R { return .{ .n = if (b) 0x10000000000000005 else
        \\
    ;
    try tests.checkSource(&s, head ++
        \\-0x800000000000000000000000 }; }
        \\export fn start() u8 {
        \\    if (make(true).n != 0x10000000000000005) return 1;
        \\    if (make(false).n != -0x800000000000000000000000) return 2;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.OutOfRange, s.begin(head ++
        \\0x800000000000000000000000 }; }
        \\export fn start() u8 { _ = make(true); return 0; }
    , "start"));
}

test "wide record fields preserve both words and ignore integer padding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const R = struct { n: i96, u: u65, tag: u8 };
        \\fn make(n: i96) R { return .{ .n = n, .u = 0x10000000000000005, .tag = 42 }; }
        \\fn check(r: *const R) u8 {
        \\    if (r.n != -0x800000000000000000000000) return 1;
        \\    if (r.u != 0x10000000000000005) return 2;
        \\    return r.tag;
        \\}
        \\export fn start() u8 {
        \\    if (make(-1).n != -1) return 3;
        \\    if (make(0x7fffffffffffffffffffffff).n != 0x7fffffffffffffffffffffff) return 4;
        \\    const r = make(-0x800000000000000000000000);
        \\    return check(&r);
        \\}
    ;
    try s.begin(source, "start");
    const R = struct { n: i96, u: u65, tag: u8 };
    var cells: [@sizeOf(R)]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const ptr = try mem.alloc(@sizeOf(R), @alignOf(R));
    try mem.store(ptr + @offsetOf(R, "n"), 8, 0);
    try mem.store(ptr + @offsetOf(R, "n") + 8, 8, 0x80000000);
    try mem.store(ptr + @offsetOf(R, "u"), 8, 5);
    try mem.store(ptr + @offsetOf(R, "u") + 8, 8, 0xffffffffffffffff);
    try mem.store(ptr + @offsetOf(R, "tag"), 1, 73);
    const unit = s.state.building.units.get("root.zig:check").?;
    var scratch: [64]u64 = undefined;
    try testing.expectEqual(73, try unit.state.ready.executeMemory(&.{ptr}, &.{}, &scratch, 8, &mem, &.{}));
    // Changing the top value bit, unlike the padding above it, must be visible.
    try mem.store(ptr + @offsetOf(R, "u") + 8, 8, 0xfffffffffffffffe);
    try testing.expectEqual(2, try unit.state.ready.executeMemory(&.{ptr}, &.{}, &scratch, 8, &mem, &.{}));
    try mem.store(ptr + @offsetOf(R, "n") + 8, 8, 0);
    try testing.expectEqual(1, try unit.state.ready.executeMemory(&.{ptr}, &.{}, &scratch, 8, &mem, &.{}));
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", 42, image);
}

test "a caught pointer result retains its method namespace and access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Other = struct { stamp: i96 };
        \\const Future = struct {
        \\    stamp: i96,
        \\    fn create() error{Busy}!*
    ;
    const body =
        \\ { return error.Busy; }
        \\    fn destroy(_: *
    ;
    const tail =
        \\, n: u8) u8 { return n; }
        \\};
        \\export fn start() u8 {
        \\    const future = Future.create() catch return 1;
        \\    return future.destroy(10);
        \\}
    ;
    try tests.checkSource(&s, head ++ "Future" ++ body ++ "Future" ++ tail, "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const Future" ++ body ++ "Future" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Future" ++ body ++ "Other" ++ tail, "start"));
}

test "opaque return casts preserve the address and reject const or local escapes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Handle = opaque {};
        \\const Item = struct { n: u64 };
    ;
    const maybe = "fn maybe(p: *Item) ?*Handle { return @ptrCast(p); }";
    const submit = "fn submit(p: *Item) error{Busy}!*Handle { return @ptrCast(p); }";
    const run =
        \\export fn start() u8 {
        \\    var item: Item = .{ .n = 7 };
        \\    const a = maybe(&item) orelse return 1;
        \\    const b = submit(&item) catch return 2;
        \\    if (@intFromPtr(a) != @intFromPtr(b)) return 3;
        \\    const view: *Item = @ptrCast(@alignCast(b));
        \\    view.n = 42;
        \\    return @intCast(item.n);
        \\}
    ;
    try tests.checkSource(&s, types ++ maybe ++ submit ++ run, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(types ++ submit ++ "fn maybe(p: *const Item) ?*Handle { return @ptrCast(p); }" ++ run, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(types ++ maybe ++ "fn submit(p: *const Item) error{Busy}!*Handle { return @ptrCast(p); }" ++ run, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(types ++ submit ++ "fn maybe(_: *Item) ?*Handle { var x: Item = .{ .n = 2 }; return @ptrCast(&x); }" ++ run, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(types ++ maybe ++ "fn submit(_: *Item) error{Busy}!*Handle { var x: Item = .{ .n = 2 }; return @ptrCast(&x); }" ++ run, "start"));

    const odd =
        \\fn erase(p: *u8) error{Busy}!*Handle { return @ptrCast(p); }
        \\export fn start() u8 {
        \\    var bytes: [16]u8 align(8) = undefined;
        \\    const b = erase(&bytes[1]) catch return 2;
        \\    const view: *Item = @ptrCast(
    ;
    const end = "); return @truncate(@intFromPtr(view)); }";
    try tests.checkSource(&s, types ++ odd ++ "@alignCast(b)" ++ end, "start", error.ReachedUnreachable);
    try testing.expectError(error.UnsupportedExpression, s.begin(types ++ odd ++ "b" ++ end, "start"));
}

test "anyopaque results preserve address, const and local storage across calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Item = struct { n: u32 };
        \\fn pass(p: *anyopaque) *anyopaque { return p; }
    ;
    const run =
        \\fn view(p: *const Item) callconv(.c) *const anyopaque { return p; }
        \\fn cast(p: *Item) *anyopaque { return @ptrCast(p); }
        \\fn odd() callconv(.c) *anyopaque { return @ptrFromInt(0x1235); }
        \\export fn start() u8 {
        \\    var item = Item{ .n = 42 };
        \\    const p = pass(&item);
        \\    if (@intFromPtr(p) != @intFromPtr(&item)) return 1;
        \\    if (@intFromPtr(view(&item)) != @intFromPtr(p)) return 2;
        \\    if (@intFromPtr(cast(&item)) != @intFromPtr(p)) return 3;
        \\    if (@intFromPtr(odd()) != 0x1235) return 4;
        \\    const q: *Item = @ptrCast(@alignCast(p));
        \\    q.n += 1;
        \\    return @intCast(item.n);
        \\}
    ;
    try tests.checkSource(&s, types ++ run, "start", 43);
    const leak = "fn leak() *anyopaque { var item = Item{ .n = 1 }; return ";
    const end = "; } export fn start() usize { return @intFromPtr(leak()); }";
    try testing.expectError(error.UnsupportedBody, s.begin(types ++ leak ++ "pass(&item)" ++ end, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(types ++ leak ++ "@ptrCast(&item)" ++ end, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn lose(p: *const anyopaque) *anyopaque { return p; }" ++ types ++ run, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn lose(p: *anyopaque) *anyopaque { const v: ?*anyopaque = p; return v; }" ++ types ++ run, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(types ++ "var slot: ?*Item = null; export fn get() *anyopaque { return &slot; }" ++ run, "start"));
    try testing.expectError(error.OutOfRange, s.begin("export fn zero() *anyopaque { return @ptrFromInt(0); }" ++ types ++ run, "start"));
}

test "opaque addresses from a nullary call accept external offsets but not frame borrows" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Index = extern struct { module: usize, offset: usize };
        \\var area = Index{ .module = 1, .offset = 29 };
        \\noinline fn base() usize { return 0x1000; }
        \\fn locate(ti: *const Index) callconv(.c) *anyopaque {
        \\    const block = base() -% area.offset;
    ;
    const end =
        \\}
        \\export fn start() u8 {
        \\    const ti = Index{ .module = 1, .offset = 68 };
        \\    return @truncate(@intFromPtr(locate(&ti)));
        \\}
    ;
    try tests.checkSource(&s, head ++ "return @ptrFromInt(block +% 3 +% ti.offset);" ++ end, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++
        "var x: usize = ti.offset; area.offset = @intFromPtr(&x); return @ptrFromInt(block +% area.offset);" ++ end, "start"));
}

test "explicit casts from named opaque pointers check alignment and access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Handle = opaque {};
        \\const R = struct { n: usize };
    ;
    const check =
        \\export fn start() u8 {
        \\    const p = open() catch return 1;
        \\    const r: *R = @ptrCast(@alignCast(p));
        \\    return @truncate(@intFromPtr(r));
        \\}
    ;
    try tests.checkSource(&s, head ++ "fn open() error{Busy}!*Handle { return @ptrFromInt(24); }" ++ check, "start", 24);
    try tests.checkSource(&s, head ++ "fn open() error{Busy}!*Handle { return @ptrFromInt(25); }" ++ check, "start", error.ReachedUnreachable);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn open() error{Busy}!*const Handle { return @ptrFromInt(24); }" ++ check, "start"));

    const implicit =
        \\fn take(_: *Other) u8 { return 0; }
        \\fn forward(p: *Handle) u8 { return take(p); }
        \\const Ops = struct { f: *const fn (*Handle) u8 };
        \\export fn start() u8 { const ops = Ops{ .f = forward }; _ = ops; return 0; }
    ;
    try tests.checkSource(&s, head ++ "const Other = Handle;" ++ implicit, "start", 0);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const Other = opaque {};" ++ implicit, "start"));
}

test "opaque contexts preserve access and the lifetime of slice fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const R = struct { n: usize };
        \\fn write(ctx: *anyopaque) void { _ = ctx; }
        \\export fn start() u8 {
        \\    var r = R{ .n = 4 };
        \\    const ctx: *anyopaque = &r;
        \\    const view: *const anyopaque = ctx;
        \\    write(view);
        \\    return 0;
        \\}
    , "start"));
    const head = "const R = struct { n: usize }; export fn start() u8 { const r = R{ .n = 4 }; f(&r); return 0; }";
    inline for (.{
        "fn f(ctx: *anyopaque) void { _ = ctx; }",
        "fn f(ctx: *const anyopaque) void { const x: *R = @ptrCast(@alignCast(ctx)); x.n = 8; }",
        "fn f(ctx: *const anyopaque) void { const x: *const R = @ptrCast(@alignCast(ctx)); x.n = 8; }",
        "fn f(ctx: *const anyopaque) void { g(ctx); } fn g(ctx: *anyopaque) void { _ = ctx; }",
        "fn f(ctx: *const anyopaque) void { g(ctx, h); } fn g(ctx: *const anyopaque, cb: *const fn (*const anyopaque) void) void { cb(ctx); } fn h(ctx: *anyopaque) void { _ = ctx; }",
    }) |body| try testing.expectError(error.TypeMismatch, s.begin(head ++ body, "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ "fn f(ctx: *const anyopaque) void { const x: *const R = @ptrCast(ctx); _ = x; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\const R = struct { buf: ?[]u8 };
        \\fn save(ctx: *anyopaque, buf: []u8) void {
        \\    const r: *R = @ptrCast(@alignCast(ctx));
        \\    r.buf = buf;
        \\}
        \\fn forward(ctx: *anyopaque) void {
        \\    var buf = [_]u8{42};
        \\    save(ctx, &buf);
        \\}
        \\export fn start() u8 { var r = R{ .buf = null }; forward(&r); return 0; }
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\const R = struct { buf: []u8 };
        \\fn view(ctx: *const anyopaque) []u8 {
        \\    const r: *const R = @ptrCast(@alignCast(ctx));
        \\    return r.buf;
        \\}
        \\fn escape() []u8 {
        \\    var buf = [_]u8{42};
        \\    const r = R{ .buf = &buf };
        \\    const ctx: *const anyopaque = &r;
        \\    return view(ctx);
        \\}
        \\export fn start() u8 { return escape()[0]; }
    , "start"));
}

test "dispatch pointers bind imported records independently of layout availability" {
    const root =
        \\const Reader = @import("Reader.zig");
        \\fn ops() Ops { return .{ .send = @import("target.zig").send }; }
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
    ;
    const writable = root ++ "const Ops = struct { send: *const fn (*Reader) u8 };";
    const target =
        \\const R = @import("alias.zig").T;
        \\pub fn send(x: *R) u8 { return pass(x); }
        \\fn pass(x: *const R) u8 { _ = x; return 1; }
    ;
    const incomplete = "n: u8, field: ?*u8,";
    const alias = "pub const T = @import(\"Reader.zig\");";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = writable },
        .{ .path = "target.zig", .bytes = target },
        .{ .path = "alias.zig", .bytes = alias },
        .{ .path = "Reader.zig", .bytes = incomplete },
        .{ .path = "Other.zig", .bytes = incomplete },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 37);
    files[2].bytes = "pub const T = @import(\"Other.zig\");";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[2].bytes = alias;
    files[0].bytes = root ++ "const Ops = struct { send: *const fn (*const Reader) u8 };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = writable;
    files[1].bytes = "pub fn send(x: *const @import(\"Reader.zig\")) u8 { _ = x; return 1; }";
    try tests.checkFiles(&s, &files, "start", 37);
    files[1].bytes = "pub fn send(x: *const @import(\"Reader.zig\")) u8 { return x.read(3); }";
    const reader = incomplete ++ "const R = @This(); pub fn unused() void { @compileError(\"unused\"); }";
    files[3].bytes = reader ++ "pub fn read(_: *const R, n: u8) u8 { return n; }";
    try tests.checkFiles(&s, &files, "start", 37);
    files[3].bytes = reader ++ "pub fn read(_: *R, n: u8) u8 { return n; }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[3].bytes = reader ++ "fn read(_: *const R, n: u8) u8 { return n; }";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
    files[3].bytes = incomplete;
    files[1].bytes = "pub fn send(x: *@import(\"Reader.zig\")) u8 { return x.n; }";
    try tests.checkFiles(&s, &files, "start", 37);
    files[3].bytes = "n: u8,";
    try tests.checkFiles(&s, &files, "start", 37);
}

test "imported slice alignment tracks edits through a namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const cfg = @import("cfg.zig");
        \\fn view(comptime T: type, buf: []align(cfg.layout.unit) const T) []align(cfg.layout.unit) const T { return buf; }
        \\fn read(buf: []align(cfg.layout.unit) const u8) u8 { return buf[1]; }
        \\export fn start() u8 {
        \\    const data align(8) = [_]u8{ 3, 42 };
        \\    return read(view(u8, &data));
        \\}
        },
        .{ .path = "cfg.zig", .bytes = "pub const layout = @import(\"layout.zig\");" },
        .{ .path = "layout.zig", .bytes = "pub const unit: usize = 8;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "const other = 5; pub const unit: usize = 8;";
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(3, s.committed.?.reused);
    files[2].bytes = "pub const unit: usize = 16;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[2].bytes = "pub const unit: usize = 3;";
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
    files[2].bytes = "pub const unit: usize = 4;";
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(0, s.committed.?.reused);
}

test "aligned slice pointee alignment does not change the following field offset" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const config =
        \\const Options = struct { alignment: ?usize = null };
        \\const fallback: ?usize = switch (@import("builtin").os.tag) { .linux => 4 << 10, else => null };
        \\pub const page: usize = options.alignment orelse (fallback orelse @compileError("missing"));
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("state.zig");
        \\export fn start() usize {
        \\    var r: R = undefined;
        \\    r.pos = 43;
        \\    return r.pos + @sizeOf(R) + @alignOf(R) + @offsetOf(R, "pos");
        \\}
        },
        .{ .path = "state.zig", .bytes =
        \\memory: []align(config.page) u8,
        \\pos: usize,
        \\section: ?Section,
        \\const config = @import("config.zig");
        \\const Section = if (@import("builtin").os.tag == .windows) u64 else void;
        },
        .{ .path = "config.zig", .bytes = config ++ "const options: Options = .{};" },
    };
    const R = struct { memory: []align(4096) u8, pos: usize, section: ?void };
    try tests.checkFiles(&s, &files, "start", 43 + @sizeOf(R) + @alignOf(R) + @offsetOf(R, "pos"));
    files[2].bytes = config ++ "const options: Options = .{ .alignment = 3 };";
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
    files[2].bytes = "const page: usize = 64;";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "a record argument borrows a null-terminated table of mutable strings as const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Rows = struct {
        \\    entries: [:null]const ?[*:0]const u8,
        \\    const Size = usize;
        \\    fn count(self: Rows) Size { return self.entries.len; }
        \\};
        \\fn read(rows: Rows) u8 {
        \\    if (rows.count() != 1) return 1;
        \\    return rows.entries[0].?[0];
        \\}
        \\export fn start() u8 {
        \\    var data = [_:0]u8{42};
    ;
    try tests.checkSource(&s, source ++
        \\    var table = [_:null]?[*:0]u8{&data};
        \\    return read(.{ .entries = table[0..1 :null] });
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++
        \\    var table = [_]?[*:0]u8{&data};
        \\    return read(.{ .entries = table[0..1] });
        \\}
    , "start"));
}

test "a null-terminated string table field iterates its nullable entries by length" {
    const source =
        \\const Rows = struct { entries: [:null]const ?[*:0]const u8 };
        \\const Block = struct { pad: usize, rows: Rows };
        \\fn read(ptr: [*:null]const ?[*:0]const u8, len: usize) usize {
        \\    if (ptr[len] != null) return 99;
        \\    if (len == 0) return 0;
        \\    return ptr[0].?[0];
        \\}
        \\fn size(entries: anytype) usize {
        \\    const info = @typeInfo(@TypeOf(entries)).pointer;
        \\    if (info.sentinel_ptr == null) return 99;
        \\    return (entries.len + 1) * @sizeOf(info.child);
        \\}
        \\fn length(entries: []const [*:0]const u8) usize { return entries.len; }
        \\fn scan(p: *const Block) usize {
        \\    var sum: usize = 0;
        \\    for (p.rows.entries) |item| sum += item.?[0];
        \\    const copy = p.rows;
        \\    if (copy.entries[copy.entries.len] != null) return 99;
        \\    if (size(copy.entries) != (length(@ptrCast(copy.entries)) + 1) * 8) return 98;
        \\    return sum + read(copy.entries.ptr, copy.entries.len);
        \\}
        \\export fn start() u8 {
        \\    const Ops = struct { f: *const fn (*const Block) usize };
        \\    const v: *const Ops = &.{ .f = scan };
        \\    _ = v;
        \\    return 0;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "start");
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:scan", &mem);
    const Rows = struct { entries: [:null]const ?[*:0]const u8 };
    const Block = struct { pad: usize, rows: Rows };
    const ptr = try mem.alloc(@sizeOf(Block), @alignOf(Block));
    const table = try mem.alloc(24, 8);
    const field = ptr + @offsetOf(Block, "rows");
    try mem.store(field, 8, table);
    try mem.store(field + 8, 8, 2);
    try mem.store(table, 8, try mem.input("A\x00", 1));
    try mem.store(table + 8, 8, try mem.input("z\x00", 1));
    try mem.store(table + 16, 8, 0);
    var frames: [4]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    try testing.expectEqual(252, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 32 }, &mem));
    try mem.store(table + 8, 8, 0);
    try testing.expectError(error.ReachedUnreachable, graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 32 }, &mem));
    try mem.store(field, 8, table + 16);
    try mem.store(field + 8, 8, 0);
    try testing.expectEqual(0, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 32 }, &mem));
}

test "a table cast drops the sentinel while a generic byte view includes it" {
    const source =
        \\const View = struct { entries: []const [*:0]const u8 };
        \\fn Plain(comptime T: type) type {
        \\    const info = @typeInfo(T).pointer;
        \\    return @Pointer(.slice, info.attrs, info.child, null);
        \\}
        \\fn include(items: anytype) Plain(@TypeOf(items)) {
        \\    if (@typeInfo(@TypeOf(items)).pointer.sentinel_ptr == null) return items;
        \\    return items.ptr[0..items.len + 1];
        \\}
        \\fn scan(entries: [:null]const ?[*:0]const u8) usize {
        \\    const bytes: []const u8 = @ptrCast(include(entries));
        \\    const v = view(entries);
        \\    var sum: usize = bytes.len + v.entries.len;
        \\    for (v.entries) |entry| sum += entry[0];
        \\    return sum;
        \\}
        \\fn view(entries: [:null]const ?[*:0]const u8) View {
        \\    return .{ .entries =
    ;
    const start = " }; }" ++
        \\export fn start() usize {
        \\    var a = [_:0]u8{42};
        \\    var b = [_:0]u8{13};
        \\    var table = [_:null]?[*:0]const u8{&a, &b};
        \\    return scan(table[
    ;
    const valid = source ++ "@ptrCast(entries)" ++ start;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, valid ++ "0..2 :null]); }", "start", 81);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "entries" ++ start ++ "0..2 :null]); }", "start"));
    try tests.checkSource(&s, valid ++ "2..2 :null]); }", "start", 8);
    try testing.expect(s.committed.?.reused > 0);
}

test "an aligned slice loaded through a const record pointer retains its element access" {
    const root =
        \\const R = @import("state.zig");
        \\const A = 4;
        \\fn read(ctx: *const anyopaque) usize {
        \\    const r: *const R = @ptrCast(@alignCast(ctx));
        \\    return edit(r);
        \\}
        \\fn edit(r: *const R) usize {
        \\    const memory = r.memory;
        \\    const p: [*]align(8) u8 = r.memory.ptr;
        \\    p[1] += 2;
        \\    if (r.memory.len != memory.len) return 0;
        \\    return memory.len;
        \\}
        \\export fn start() usize {
        \\    var data align(8) = [_]u8{ 3, 37, 9 };
        \\    const Storage = struct { pos: usize, memory: []u8 };
        \\    const r = Storage{ .pos = 0, .memory = &data };
        \\    return read(&r) + data[1];
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "state.zig", .bytes = "pos: ?*u8, memory: []align(@alignOf(usize)) u8," },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    const state = "pos: ?*u8, memory: []align(A) u8, const A = ";
    files[1].bytes = state ++ "@alignOf(usize);";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = state ++ "@alignOf(u32);";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    inline for (.{ "memory: []align(4) u8,", "memory: []align(8) const u8," }) |field| {
        files[1].bytes = "pos: ?*u8, " ++ field;
        try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    }
    files[1].bytes = state ++ "@alignOf(usize);";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a copied record retains the alignment and alias of its byte slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("state.zig");
        \\fn read(r: R) usize {
        \\    const copy = r;
        \\    copy.memory[0] = 38;
        \\    return @typeInfo(@TypeOf(copy.memory)).pointer.attrs.@"align".? + r.memory[0];
        \\}
        \\export fn start() usize {
        \\    var words = [_]u32{ 1, 2 };
        \\    const xs: []u32 = &words;
        \\    const bytes: []align(4) u8 = @ptrCast(xs);
        \\    return read(.{ .memory = bytes });
        \\}
        },
        .{ .path = "state.zig", .bytes = "memory: []align(4) u8," },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "memory: []align(2) u8,";
    try tests.checkFiles(&s, &files, "start", 40);
    files[1].bytes = "memory: []align(8) u8,";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "imported pointer loads and stores follow edits to embedded storage" {
    const root =
        \\const R = @import("state.zig");
        \\const Ops = struct { advance: *const fn (*R, u64) u64 };
        \\fn ops() Ops { return .{ .advance = advance }; }
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
    ;
    const advance = "fn advance(r: *R, by: u64) u64 { const old = r.pos; r.pos += by; return old; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ advance },
        .{ .path = "state.zig", .bytes =
        \\header: @import("header.zig"),
        \\err: ?Failure,
        \\callback: *const fn () void,
        \\pos: u64,
        \\const Failure = Op.Read.Error || error{Closed};
        \\const Op = union(enum) { read: Read, pub const Read = struct { pub const Error = error{Busy}; }; };
        },
        .{ .path = "header.zig", .bytes = "" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ struct { ctx: ?*anyopaque }, struct { ctx: ?*anyopaque, len: usize } }, .{ "ctx: ?*anyopaque,", "ctx: ?*anyopaque, len: usize," }) |Header, source| {
        const R = struct { header: Header, err: ?error{ Busy, Closed }, callback: *const fn () void, pos: u64 };
        files[2].bytes = source;
        try s.beginFiles(&files, "start");
        const unit = s.state.building.units.get("root.zig:advance").?;
        try testing.expect(unit.state == .ready);
        var cells: [@sizeOf(R)]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const ptr = try mem.alloc(@sizeOf(R), @alignOf(R));
        const address = ptr + @offsetOf(R, "pos");
        try mem.store(address, 8, 0x12345678ffffffff);
        var scratch: [32]u64 = undefined;
        try testing.expectEqual(0x12345678ffffffff, try unit.state.ready.executeMemory(&.{ ptr, 17 }, &.{}, &scratch, 4, &mem, &.{}));
        try testing.expectEqual(0x1234567900000010, try mem.load(address, 8));
        try s.generate();
        testing.allocator.free(try s.finish());
    }
    files[0].bytes = root ++ "fn advance(r: *const R, by: u64) u64 { r.pos += by; return r.pos; }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "borrowed stat projects the enum and size across optional timestamp edits" {
    const root =
        \\const R = @import("File.zig").Stat;
        \\const Ops = struct { read: *const fn (*const R) u64 };
        \\fn ops() Ops { return .{ .read = read }; }
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
    ;
    const caller = root ++ "fn read(r: *const R) u64 { if (r.kind == .file) return r.size; return 0; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = caller },
        .{ .path = "File.zig", .bytes =
        \\const Io = @import("Io.zig");
        \\const Options = @import("Options.zig");
        \\const Permissions = Options.Mode orelse if (Options.Bits != u0) enum(Options.Bits) { default_file = 0o666, default_dir = 0o777, _ } else enum(u0) { none };
        \\const Kind = enum { block_device, character_device, directory, named_pipe, sym_link, file, unix_domain_socket, whiteout, door, event_port, unknown };
        \\pub const Stat = struct {
        \\    inode: u64, nlink: u32, size: u64, permissions: Permissions, kind: Kind,
        \\    atime: ?Io.Timestamp, mtime: Io.Timestamp, ctime: Io.Timestamp, block_size: u32,
        \\};
        },
        .{ .path = "Io.zig", .bytes = "" },
        .{ .path = "Options.zig", .bytes =
        \\const root = @import("root");
        \\pub const Mode: ?type = if (@hasDecl(root, "override")) root.override else null;
        \\pub const Bits = u32;
        },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ Io.Timestamp, struct { nanoseconds: i96, extra: u8 } }, .{ "nanoseconds: i96", "nanoseconds: i96, extra: u8" }) |Stamp, fields| {
        const R = if (tests.native and Stamp == Io.Timestamp) Io.File.Stat else struct {
            inode: u64,
            nlink: u32,
            size: u64,
            permissions: u32,
            kind: Io.File.Kind,
            atime: ?Stamp,
            mtime: Stamp,
            ctime: Stamp,
            block_size: u32,
        };
        files[2].bytes = "pub const Timestamp = struct { " ++ fields ++ " };";
        try s.beginFiles(&files, "start");
        const unit = s.state.building.units.get("root.zig:read").?;
        try testing.expect(unit.state == .ready);
        var cells: [@sizeOf(R)]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const ptr = try mem.alloc(@sizeOf(R), @alignOf(R));
        var scratch: [32]u64 = undefined;
        try mem.store(ptr + @offsetOf(R, "kind"), 1, @backingInt(Io.File.Kind.directory));
        try testing.expectEqual(0, try unit.state.ready.executeMemory(&.{ptr}, &.{}, &scratch, 4, &mem, &.{}));
        try mem.store(ptr + @offsetOf(R, "kind"), 1, @backingInt(Io.File.Kind.file));
        try mem.store(ptr + @offsetOf(R, "size"), 8, 0x12345678ffffffff);
        try testing.expectEqual(0x12345678ffffffff, try unit.state.ready.executeMemory(&.{ptr}, &.{}, &scratch, 4, &mem, &.{}));
        try s.generate();
        testing.allocator.free(try s.finish());
    }
    // A non-null override must not keep the fallback's offsets.
    files[0].bytes = "pub const override = u64;" ++ caller;
    try testing.expectError(error.UnsupportedExpression, s.beginFiles(&files, "start"));
    files[0].bytes = root ++ "fn read(r: *const R) u64 { if (r.atime) |stamp| return stamp.extra; return r.size; }";
    testing.allocator.free(try s.compileFiles(&files, "start"));
}

test "a result slot lends the pointee with the field's current permissions" {
    const tail = "@import(\"state.zig\"), stamp: i96 }; pub fn get() error{Denied}!R { return error.Denied; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u64 {
        \\    const r = api.get() catch return 42;
        \\    const p = &r.target.inner;
        \\    p.count = 17;
        \\    return p.count;
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const R = struct { target: *" ++ tail },
        .{ .path = "state.zig", .bytes = "stamp: i96, inner: @import(\"inner.zig\")," },
        .{ .path = "inner.zig", .bytes = "count: u64," },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const R = struct { target: *const " ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a record initializer borrows a record pointer parameter" {
    const head =
        \\const State = struct { n: u32 };
        \\const View = struct { ptr: *State };
        \\export fn start() u32 {
        \\    var state = State{ .n = 11 };
        \\    edit(&state);
        \\    return state.n;
        \\}
    ;
    const body =
        \\    const v: View = .{ .ptr = p };
        \\    v.ptr.n = 42;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "fn edit(p: *State) void {" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn edit(p: *const State) void {" ++ body, "start"));
}

test "an empty assignment through a receiver uses the pointee defaults" {
    const head =
        \\const List = struct {
        \\    len: u8 = 3,
        \\    capacity: u8 = 9,
        \\    fn reset(self: *List) u8 {
        \\        const old = self.len;
        \\        self.* =
    ;
    const tail =
        \\        return old;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var list = List{ .len = 12, .capacity = 13 };
        \\    const old = list.reset();
        \\    return old + list.len * 2 + list.capacity;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ " List{};" ++ tail, "start", 27);
    try tests.checkSource(&s, head ++ " .{};" ++ tail, "start", 27);
}

test "imported record defaults poison only undefined integer fields" {
    const head = "const Range = struct { start: usize, len: u8 }; range: Range = .{ .start = undefined, .len = ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const State = @import("state.zig");
        \\fn make() State { return .{}; }
        \\export fn start() u8 { return make().range.len; }
        },
        .{ .path = "state.zig", .bytes = head ++ "42 }," },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = head ++ "256 },";
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
}

test "a returned field snapshots scalar factory storage through a nominal pointer" {
    const root =
        \\const State = @import("state.zig");
        \\const Saved = struct { state: State, marker: u32 };
        \\fn save(p: *const State) Saved { return .{ .state = p.*, .marker = 42 }; }
        \\export fn start() u32 { const value: State = undefined; return save(&value).marker; }
    ;
    const factory = "pub fn Pair(comptime K: type, comptime V: type) type { return struct { key: K, values: [2]V }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "state.zig", .bytes = "pair: @import(\"pair.zig\").Pair(u64, u64)," },
        .{ .path = "pair.zig", .bytes = factory },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.beginFiles(&files, "start");
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:save", &mem);
    const State = struct { pair: struct { key: u64, values: [2]u64 } };
    const Saved = struct { state: State, marker: u32 };
    const src = try mem.alloc(@sizeOf(State), @alignOf(State));
    const dest = try mem.alloc(@sizeOf(Saved), @alignOf(Saved));
    for (0..3) |i| try mem.store(src + 8 * i, 8, 17 + i);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    _ = try graph.execute(&.{ src, dest }, &frames, &scratch, .{ .blocks = 16 }, &mem);
    try mem.store(src, 8, 77);
    for (0..3) |i| try testing.expectEqual(17 + i, try mem.load(dest + @offsetOf(Saved, "state") + 8 * i, 8));
    try testing.expectEqual(42, try mem.load(dest + @offsetOf(Saved, "marker"), 4));
    s.cancel();
    files[2].bytes = "pub fn Pair(comptime K: type, comptime V: type) type { return struct { key: K, values: []const V }; }";
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "a returned field snapshots aligned forwarded factory descriptors" {
    const state = "const Part = struct { id: u8 }; guard: u8, list: @import(\"api.zig\").List(Part) ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const State = @import("state.zig");
        \\const Saved = struct { state: State, marker: u32 };
        \\fn save(value: State) Saved { return .{ .state = value, .marker = 42 }; }
        \\export fn start() u32 { const value: State = .{ .guard = 7 }; return save(value).marker; }
        },
        .{ .path = "state.zig", .bytes = state ++ "align(16) = .empty," },
        .{ .path = "api.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\pub fn List(comptime T: type) type { return lib.Make(T, null); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Mode = enum { special };
        \\pub fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\        capacity: usize,
        \\        pub const empty: Self = .{ .items = &.{}, .capacity = 0 };
        \\    };
        \\}
        },
        .{ .path = "machine.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Options = struct { wide: bool };
        \\pub fn Machine(comptime opts: Options) type {
        \\    const Word = if (opts.wide) u64 else u32;
        \\    return struct {
        \\        const Value = union(enum) { word: Word, empty };
        \\        stack: api.List(Value) = .empty,
        \\    };
        \\}
        },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkFactorySnapshot(&s, &files);
    files[1].bytes = "const State = @This(); guard: u8, list: @import(\"api.zig\").List(*State) align(16) = .empty,";
    try checkFactorySnapshot(&s, &files);
    files[1].bytes = "guard: u8, list: @import(\"api.zig\").List([]const u8) align(16) = .empty,";
    try checkFactorySnapshot(&s, &files);
    files[1].bytes = state ++ "align(1) = .empty,";
    try testing.expectError(error.UnsupportedSignature, s.beginFiles(&files, "start"));
    files[0].bytes =
        \\const State = @import("state.zig");
        \\const Saved = struct { state: State, marker: u32 };
        \\fn save(value: State) Saved { return .{ .state = value, .marker = 42 }; }
        \\export fn start() u32 { const value: State = .{ .guard = 7, .list = .{} }; return save(value).marker; }
    ;
    files[1].bytes = "guard: u8, list: @import(\"machine.zig\").Machine(.{ .wide = true }) align(16),";
    try checkFactorySnapshot(&s, &files);
}

fn checkFactorySnapshot(s: *Session, files: []const Session.Source) !void {
    try s.beginFiles(files, "start");
    defer s.cancel();
    for (s.state.building.units.get("root.zig:save").?.reads) |read| {
        if (read.fact != .record or !std.mem.eql(u8, read.owner, "Saved")) continue;
        try testing.expect(read.fact.record.hasBorrow(.descriptor));
        try testing.expect(read.fact.record.mayStoreDescriptor(true));
        break;
    } else return error.MissingLayout;
    var cells: [256]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(s, "root.zig:save", &mem);
    const List = struct { items: []u8, capacity: usize };
    const State = struct { guard: u8, list: List align(16) };
    const Saved = struct { state: State, marker: u32 };
    const src = try mem.alloc(@sizeOf(State), @alignOf(State));
    const dest = try mem.alloc(@sizeOf(Saved), @alignOf(Saved));
    const words = [_]u64{ try mem.alloc(11, 1), 3, 11 };
    try mem.store(src + @offsetOf(State, "guard"), 1, 7);
    for (words, 0..) |word, i| try mem.store(src + @offsetOf(State, "list") + 8 * i, 8, word);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    _ = try graph.execute(&.{ src, dest }, &frames, &scratch, .{ .blocks = 16 }, &mem);
    const saved = dest + @offsetOf(Saved, "state");
    for (words, 0..) |word, i| try testing.expectEqual(word, try mem.load(saved + @offsetOf(State, "list") + 8 * i, 8));
    try testing.expectEqual(7, try mem.load(saved + @offsetOf(State, "guard"), 1));
    try testing.expectEqual(42, try mem.load(dest + @offsetOf(Saved, "marker"), 4));
}

test "a record initializer borrows an imported incomplete pointee by identity" {
    const source = struct {
        fn edit(comptime ty: []const u8) [:0]const u8 {
            return "const R = @import(\"state.zig\"); const View = struct { ptr: *R };" ++
                "const Other = @import(\"other.zig\");" ++
                "const Ops = struct { change: *const fn (" ++ ty ++ ") void = edit };" ++
                "fn ops() Ops { return .{}; }" ++
                "export fn start() u8 { const o = ops(); _ = o; return 37; }" ++
                "fn edit(r: " ++ ty ++ ") void { const v: View = .{ .ptr = r }; v.ptr.n = 42; }";
        }
    };
    const state = "n: u32, stamp: i96,";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source.edit("*R") },
        .{ .path = "state.zig", .bytes = state },
        .{ .path = "other.zig", .bytes = state },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.beginFiles(&files, "start");
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:edit", &mem);
    const State = struct { n: u32, stamp: i96 };
    const ptr = try mem.alloc(@sizeOf(State), @alignOf(State));
    const n = ptr + @offsetOf(State, "n");
    try mem.store(n, 4, 11);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    _ = try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem);
    try testing.expectEqual(42, try mem.load(n, 4));
    s.cancel();
    inline for (.{ "*const R", "*Other" }) |ty| {
        files[0].bytes = source.edit(ty);
        try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    }
}

test "incomplete pointer scalar addresses retain explicit field alignment" {
    const source =
        \\const Packet = @import("packet.zig");
        \\fn read(p: anytype) u8 { return @truncate(p.*); }
        \\fn check(p: *Packet) u8 { return read(&p.count); }
        \\const Ops = struct { f: *const fn (*Packet) u8 };
        \\export fn start() u8 { const o = Ops{ .f = check }; _ = o; return 0; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.beginFiles(&.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "packet.zig", .bytes = "pad: i96, count: u64 align(1)," },
    }, "start");
    defer s.cancel();
    const Packet = struct { pad: i96, count: u64 align(1) };
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:check", &mem);
    const ptr = try mem.alloc(@sizeOf(Packet), @alignOf(Packet));
    try mem.store(ptr + @offsetOf(Packet, "count"), 8, 298);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    try testing.expectEqual(42, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem));
}

test "incomplete pointer scalar fields follow imported aliases and explicit alignment" {
    const root =
        \\const ids = @import("ids.zig");
        \\const State = struct { pad: i96, guard: u8, id: ids.Id align(1), tail: u8 };
        \\fn edit(p: *State) i64 {
        \\    const old = p.id;
        \\    p.id = -7;
        \\    return old;
        \\}
        \\const Ops = struct { f: *const fn (*State) i64 };
        \\export fn start() u8 { const o = Ops{ .f = edit }; _ = o; return 0; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ i16, i32 }) |Id| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "ids.zig", .bytes = "pub const Id = " ++ @typeName(Id) ++ ";" },
        };
        try s.beginFiles(&files, "start");
        const State = struct { pad: i96, guard: u8, id: Id align(1), tail: u8 };
        var cells: [128]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const graph = try tests.prepareGraph(&s, "root.zig:edit", &mem);
        const ptr = try mem.alloc(@sizeOf(State), @alignOf(State));
        const id = ptr + @offsetOf(State, "id");
        try mem.store(ptr + @offsetOf(State, "guard"), 1, 29);
        try mem.store(id, @sizeOf(Id), @bitCast(@as(i64, -301)));
        try mem.store(ptr + @offsetOf(State, "tail"), 1, 53);
        var frames: [4]ir.Frame = undefined;
        var scratch: [64]u64 = undefined;
        const old = try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem);
        try testing.expectEqual(@as(i64, -301), @as(i64, @bitCast(old)));
        try testing.expectEqual(29, try mem.load(ptr + @offsetOf(State, "guard"), 1));
        const bits: @Int(.unsigned, @bitSizeOf(Id)) = @truncate(try mem.load(id, @sizeOf(Id)));
        try testing.expectEqual(@as(Id, -7), @as(Id, @bitCast(bits)));
        try testing.expectEqual(53, try mem.load(ptr + @offsetOf(State, "tail"), 1));
        s.cancel();
    }
}

test "incomplete pointer reads retain the declared packed field type" {
    const head =
        \\const api = @import("api.zig");
        \\const State = extern struct { prefix: u8, mask: api.Flags, tail: u32 };
        \\const Ops = struct { f: *const fn (*const State) u32 };
        \\export fn start() u8 { const o = Ops{ .f = read }; _ = o; return 0; }
        \\fn bits(x: api.Flags) u32 { return @bitCast(x); }
        \\fn read(p: *const State) u32 { return
    ;
    const flags = "pub const Flags = packed struct(u32) { low: u7, active: bool, high: u24 };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head },
        .{ .path = "api.zig", .bytes = flags },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ " @bitCast(p.mask); }", " bits(p.mask); }" }) |body| {
        files[0].bytes = head ++ body;
        try s.beginFiles(&files, "start");
        var cells: [128]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const graph = try tests.prepareGraph(&s, "root.zig:read", &mem);
        const ptr = try mem.alloc(12, 4);
        try mem.store(ptr + 4, 4, 0x812345ab);
        var frames: [4]ir.Frame = undefined;
        var scratch: [64]u64 = undefined;
        try testing.expectEqual(0x812345ab, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem));
        s.cancel();
    }
    files[0].bytes = head ++ " if (!p.mask.active) p.prefix else p.tail; }";
    try s.beginFiles(&files, "start");
    for ([_]u32{ 0xffffff7f, 0x80 }) |mask| {
        var cells: [128]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const graph = try tests.prepareGraph(&s, "root.zig:read", &mem);
        const ptr = try mem.alloc(12, 4);
        try mem.store(ptr + 4, 4, mask);
        // Leave the unselected operand uninitialized.
        if (mask == 0x80) try mem.store(ptr + 8, 4, 513) else try mem.store(ptr, 1, 37);
        var frames: [4]ir.Frame = undefined;
        var scratch: [64]u64 = undefined;
        try testing.expectEqual(@as(u64, if (mask == 0x80) 513 else 37), try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem));
    }
    s.cancel();
    files[0].bytes = head ++ " other(p.mask); } const Other = packed struct(u32) { bits: u32 }; fn other(x: Other) u32 { return @bitCast(x); }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ " @bitCast(p.mask); }";
    files[1].bytes = "pub const Flags = packed struct(u16) { low: u7, high: u9 };";
    try testing.expectError(error.InvalidBitCast, s.beginFiles(&files, "start"));
    files[1].bytes = "pub const Flags = packed struct(u32) { low: u7, high: u24 };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a caller record field can point at a named record during the call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Cell = struct { n: u32 };
        \\const Holder = struct { ptr: *Cell };
    ;
    const head = types ++ "export fn start() u32 { var h: Holder = undefined; return run(&h); }";
    const direct = head ++ "fn run(h: *Holder) u32 {";
    const body =
        \\    var cell: Cell = .{ .n = 9 };
        \\    h.ptr = &cell;
        \\    h.ptr.n += 33;
        \\    return cell.n;
        \\}
    ;
    try tests.checkSource(&s, direct ++ body, "start", 42);
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return extern struct { n: T }; }
        \\const Holder = struct { result: u32, ptr: *Box(u32) };
        \\const Handle = opaque {};
        \\fn run(raw: *Handle) void {
        \\    const h: *Holder = @ptrCast(@alignCast(raw));
        \\    var cell: Box(u32) = .{ .n = 11 };
        \\    h.ptr = &cell;
        \\    const saved = h.ptr;
        \\    saved.n += 3;
        \\    h.result = cell.n;
        \\}
        \\export fn start() u32 { var h: Holder = undefined; run(@ptrCast(&h)); return h.result; }
    , "start", 14);
    try testing.expectError(error.TypeMismatch, s.begin(direct ++ "var other: Holder = undefined; h.ptr = &other; return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn run(h: *const Holder) u32 {" ++ body, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(direct ++ "h.ptr = &Cell{ .n = 9 }; return 0; }", "start"));
    const leak = types ++ "export fn start() u32 { var h: Holder = undefined; return run(&h).n; }" ++
        "fn run(h: *Holder) *Cell { var cell: Cell = .{ .n = 9 }; h.ptr = &cell;";
    try testing.expectError(error.Lowering, s.begin(leak ++ "return &cell; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(leak ++ "return h.ptr; }", "start"));
    try tests.checkSource(&s, direct ++ body, "start", 42);
}

test "record pointer field aliases preserve pointee access across calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const R = struct { n: u32 };
        \\fn edit(p: *R) void { p.n = 42; }
        \\fn forward(h: Holder) void { const p = h.ptr; edit(p); }
        \\fn wrap(p: *R) void { forward(.{ .ptr = p }); }
        \\export fn start() u32 {
        \\    var r = R{ .n = 17 };
        \\    wrap(&r);
        \\    return r.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ "const Holder = struct { ptr: *R };", "start", 42);
    try testing.expectError(error.TypeMismatch, s.beginFiles(&.{.{ .path = "root.zig", .bytes = head ++ "const Holder = struct { ptr: *const R };" }}, "start"));
}

test "record pointer field aliases match incomplete parameters by declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Holder = struct { ptr: *@import("state.zig") };
        \\const Ops = struct { f: *const fn (Holder) void = forward };
        \\fn ops() Ops { return .{}; }
        \\fn forward(h: Holder) void { const p = h.ptr; @import("api.zig").edit(p); }
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
        },
        .{ .path = "state.zig", .bytes = "n: Count, const Count = u32;" },
        .{ .path = "other.zig", .bytes = "n: Count, const Count = u32;" },
        .{ .path = "api.zig", .bytes = "pub fn edit(p: *@import(\"state.zig\")) void { _ = p; }" },
    };
    testing.allocator.free(try s.compileFiles(&files, "start"));
    files[3].bytes = "pub fn edit(p: *@import(\"other.zig\")) void { _ = p; }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "nested pointer projections follow imported scalar aliases across layout edits" {
    const root =
        \\const Reader = @import("Reader.zig");
        \\fn read(reader: *const Reader) u8 {
        \\    const fd = reader.file.handle;
        \\    return if (fd == -1234) 42 else 9;
        \\}
        \\export fn start() u8 {
        \\    const r = Reader{ .pad = 71, .file = .{ .tag = 87, .handle = -1234 } };
        \\    return read(&r);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "Reader.zig", .bytes = "pad: u64, file: @import(\"File.zig\")," },
        .{ .path = "File.zig", .bytes = "const Handle = @import(\"abi.zig\").Fd; tag: u16, handle: Handle," },
        .{ .path = "abi.zig", .bytes = "pub const Fd = i32;" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[3].bytes = "pub const Fd = i16;";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "incomplete pointer field addresses retain identity and constness" {
    const head =
        \\const R = @import("state.zig");
        \\const Ops = struct { edit: *const fn (*R) void = edit };
        \\fn ops() Ops { return .{}; }
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
        \\fn take(p: *@import("inner.zig")) void { _ = p; }
        \\fn edit(r: *R) void { take(&r.inner); read(r); }
        \\fn read(p: *const R) void {
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "_ = @atomicLoad(u32, &p.id, .unordered); }" },
        .{ .path = "state.zig", .bytes = "stamp: i96, inner: @import(\"inner.zig\"), id: Id, pub const Id = u32;" },
        .{ .path = "inner.zig", .bytes = "n: i96," },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    testing.allocator.free(try s.compileFiles(&files, "start"));
    inline for (.{ "take(&p.inner); }", "@atomicStore(u32, &p.id, 1, .unordered); }" }) |write| {
        files[0].bytes = head ++ write;
        try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    }
}

test "an incomplete receiver borrows an element of a qualified slice field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const R = @import("state.zig");
        \\const Ops = struct { edit: *const fn (*const R) void = edit };
        \\fn ops() Ops { return .{}; }
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
        \\fn take(p: *@import("api.zig").Item) void { p.n = 42; }
        \\fn edit(r: *const R) void { take(&r.items[1]); }
    ;
    const state = "const api = @import(\"api.zig\"); stamp: i96, items: []";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "state.zig", .bytes = state ++ "api.Item," },
        .{ .path = "api.zig", .bytes = "pub const Item = struct { n: u32 };" },
    };
    testing.allocator.free(try s.compileFiles(&files, "start"));
    files[1].bytes = state ++ "const api.Item,";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a context cast borrows a defaulted embedded record across layout edits" {
    const head =
        \\const State = @import("state.zig");
        \\fn change(p: *State.Inner) void { p.n = 42; }
        \\fn edit(ctx: ?*anyopaque) void {
        \\    const p: *
    ;
    const tail =
        \\State = @ptrCast(@alignCast(ctx));
        \\    change(&p.inner);
        \\}
        \\export fn start() u8 { const p: [*]u8 = @ptrFromInt(32); edit(p); return 0; }
    ;
    const state = "inner: Inner = .init, pub const Inner = struct { stamp: i96, n: u32, pub const init: Inner = .{ .stamp = 0, .n = 0 }; };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ tail },
        .{ .path = "state.zig", .bytes = undefined },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const Inner = struct { stamp: i96, n: u32 };
    inline for (.{ struct { inner: Inner }, struct { pad: i96, inner: Inner } }, .{ state, "pad: i96," ++ state }) |State, source| {
        files[1].bytes = source;
        const image = try s.compileFiles(&files, "start");
        defer testing.allocator.free(image);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try fresh.beginFiles(&files, "start");
        var cells: [128]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const graph = try tests.prepareGraph(&fresh, "root.zig:edit", &mem);
        const ptr = try mem.alloc(@sizeOf(State), @alignOf(State));
        const slot = ptr + @offsetOf(State, "inner") + @offsetOf(Inner, "n");
        try mem.store(slot, 4, 17);
        var frames: [4]ir.Frame = undefined;
        var scratch: [64]u64 = undefined;
        _ = try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem);
        try testing.expectEqual(42, try mem.load(slot, 4));
        try fresh.generate();
        const clean = try fresh.finish();
        defer testing.allocator.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
    }
    files[0].bytes = head ++ "const " ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ tail;
    files[1].bytes = "inner: Inner align(1), pub const Inner = struct { stamp: i96, n: u32 };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = "inner: Other, pub const Inner = struct { stamp: i96, n: u32 }; const Other = struct { stamp: i96, n: u32 };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a nested address follows the stored pointer and edits the embedded record in place" {
    const handle = "stamp: i96, target: *@import(\"state.zig\"),";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("handle.zig");
        \\const Ops = struct { edit: *const fn (*const R) u64 = edit };
        \\fn ops() Ops { return .{}; }
        \\fn edit(r: *const R) u64 {
        \\    const p = &r.target.inner;
        \\    const old = p.count;
        \\    p.count = old + 3;
        \\    return old;
        \\}
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
        },
        .{ .path = "handle.zig", .bytes = handle },
        .{ .path = "state.zig", .bytes = undefined },
        .{ .path = "inner.zig", .bytes = "count: u64," },
    };
    const Inner = struct { count: u64 };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ struct { stamp: i96, inner: Inner }, struct { inner: Inner, ctx: ?*anyopaque } }, .{
        "stamp: i96, inner: @import(\"inner.zig\"),",
        "inner: @import(\"inner.zig\"), ctx: ?*anyopaque,",
    }, 0..) |State, source, revision| {
        const Handle = struct { stamp: i96, target: *State };
        files[2].bytes = source;
        try s.beginFiles(&files, "start");
        const attempt = &s.state.building;
        if (revision != 0) try testing.expect(attempt.reused > 0);
        const unit = attempt.units.get("root.zig:edit").?;
        var cells: [128]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const r = try mem.alloc(@sizeOf(Handle), @alignOf(Handle));
        const targets = [_]u64{ try mem.alloc(@sizeOf(State), @alignOf(State)), try mem.alloc(@sizeOf(State), @alignOf(State)) };
        var counts = [_]u64{ 17, 61 };
        for (targets, counts) |target, n| try mem.store(target + @offsetOf(State, "inner"), 8, n);
        var scratch: [64]u64 = undefined;
        for ([_]usize{ 0, 1, 0 }) |index| {
            try mem.store(r + @offsetOf(Handle, "target"), 8, targets[index]);
            try testing.expectEqual(counts[index], try unit.state.ready.executeMemory(&.{r}, &.{}, &scratch, 12, &mem, &.{}));
            counts[index] += 3;
            for (targets, counts) |target, n| try testing.expectEqual(n, try mem.load(target + @offsetOf(State, "inner"), 8));
        }
        try s.generate();
        testing.allocator.free(try s.finish());
    }
    files[1].bytes = "stamp: i96, target: *const @import(\"state.zig\"),";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = handle;
    files[2].bytes = "stamp: i96, inner: @import(\"inner.zig\") align(1),";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a value receiver borrows an imported pointer before projecting its embedded record" {
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Handle = struct { target: *@import("state.zig") };
        \\const Ops = struct { edit: *const fn (Handle) u64 = edit };
        \\fn edit(h: Handle) u64 {
        \\    const target = h.target;
        \\    const p = &target.inner;
        \\    p.count = p.count + 3;
        \\    return p.count;
        \\}
        \\export fn start() u8 { const o = Ops{}; _ = o; return 37; }
        },
        .{ .path = "state.zig", .bytes = "stamp: u64 = 0, inner: @import(\"inner.zig\")," },
        .{ .path = "inner.zig", .bytes = "count: u64," },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.beginFiles(&files, "start");
    const unit = s.state.building.units.get("root.zig:edit").?;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const handle = try mem.alloc(8, 8);
    const target = try mem.alloc(16, 8);
    try mem.store(handle, 8, target);
    try mem.store(target + 8, 8, 19);
    var scratch: [64]u64 = undefined;
    try testing.expectEqual(22, try unit.state.ready.executeMemory(&.{handle}, &.{}, &scratch, 12, &mem, &.{}));
    try testing.expectEqual(22, try mem.load(target + 8, 8));
}

test "a borrowed writer stores both slice words in its embedded interface" {
    const head =
        \\const Ops = struct { edit: *const fn (Handle, []u8) void = edit };
        \\export fn start() u8 { const o = Ops{}; _ = o; return 0; }
        \\const Handle = struct { writer: *
    ;
    const body =
        \\@import("writer.zig") };
        \\fn edit(h: Handle, bytes: []u8) void {
        \\    const w = h.writer;
    ;
    const store = "w.interface.buffer = bytes; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ body ++ store },
        .{ .path = "writer.zig", .bytes = "stamp: u64 = 1, interface: @import(\"interface.zig\")," },
        .{ .path = "interface.zig", .bytes = "tag: u64, buffer: []u8, end: usize = 0," },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.beginFiles(&files, "start");
    const unit = s.state.building.units.get("root.zig:edit").?;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const handle = try mem.alloc(8, 8);
    const writer = try mem.alloc(40, 8);
    try mem.store(handle, 8, writer);
    try mem.store(writer + 8, 8, 91);
    try mem.store(writer + 32, 8, 13);
    var scratch: [64]u64 = undefined;
    _ = try unit.state.ready.executeMemory(&.{ handle, 101, 7 }, &.{}, &scratch, 32, &mem, &.{});
    try testing.expect(unit.retention.stores_descriptor);
    try testing.expectEqual(91, try mem.load(writer + 8, 8));
    try testing.expectEqual(101, try mem.load(writer + 16, 8));
    try testing.expectEqual(7, try mem.load(writer + 24, 8));
    try testing.expectEqual(13, try mem.load(writer + 32, 8));
    s.cancel();
    files[0].bytes = head ++ "const " ++ body ++ store;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ body ++ "var tmp = [_]u8{bytes[0]}; w.interface.buffer = &tmp; }";
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "a borrowed owner copies a record through a defaulted embedded writer" {
    const head =
        \\const Io = @import("io.zig");
        \\const Owner = @import("owner.zig");
        \\const Ops = struct { edit: *const fn (*
    ;
    const body =
        \\Owner, Io) void = edit };
        \\export fn start() u8 { const o = Ops{}; _ = o; return 0; }
        \\fn edit(t: *
    ;
    const store = "Owner, io: Io) void { t.writer.io = io; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ body ++ store },
        .{ .path = "owner.zig", .bytes = "id: u64 = 1, writer: @import(\"writer.zig\")," },
        .{ .path = "writer.zig", .bytes = "stamp: u64 = 2, io: @import(\"io.zig\")," },
        .{ .path = "io.zig", .bytes = "bytes: []u8," },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.beginFiles(&files, "start");
    const unit = s.state.building.units.get("root.zig:edit").?;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const owner = try mem.alloc(32, 8);
    const io = try mem.alloc(16, 8);
    try mem.store(owner + 8, 8, 91);
    try mem.store(io, 8, 27);
    try mem.store(io + 8, 8, 49);
    var scratch: [64]u64 = undefined;
    _ = try unit.state.ready.executeMemory(&.{ owner, io }, &.{}, &scratch, 32, &mem, &.{});
    try testing.expect(unit.retention.stores_descriptor);
    try testing.expectEqual(91, try mem.load(owner + 8, 8));
    try testing.expectEqual(27, try mem.load(owner + 16, 8));
    try testing.expectEqual(49, try mem.load(owner + 24, 8));
    s.cancel();
    files[0].bytes = head ++ "const " ++ body ++ "const " ++ store;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ body ++
        \\Owner, io: Io) void {
        \\    var tmp = [_]u8{io.bytes[0]};
        \\    const local = Io{ .bytes = &tmp };
        \\    t.writer.io = local;
        \\}
    ;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "generic qualified pointers follow the declaring alias and borrow the argument" {
    const caller =
        \\pub const R = struct { n: u8 };
        \\pub const Other = struct { n: u8 };
        \\export fn start() u8 {
        \\    var r = R{ .n = 12 };
        \\    const old = @import("api.zig").edit(u8, &r, 31);
        \\    return old + r.n;
        \\}
    ;
    const api =
        \\const types = @import("types.zig");
        \\pub fn edit(comptime T: type, p: *types.Item, n: T) T {
        \\    const old = read(T, p);
        \\    p.n = n;
        \\    return old;
        \\}
        \\fn read(comptime T: type, p: *const types.Item) T { return p.n; }
    ;
    const alias = "pub const Item = @import(\"root.zig\").R;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = caller },
        .{ .path = "api.zig", .bytes = api },
        .{ .path = "types.zig", .bytes = alias },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 43);
    files[2].bytes = "pub const Item = @import(\"root.zig\").Other;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[2].bytes = alias;
    files[0].bytes = "pub const R = struct { n: u8 }; export fn start() u8 { const r = R{ .n = 12 }; return @import(\"api.zig\").edit(u8, &r, 31); }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = caller;
    try tests.checkFiles(&s, &files, "start", 43);
}

test "a method on an unnamed opaque pointer cast writes the caller's record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Counter = struct {
        \\    value: u32,
        \\    fn bump(self: *Counter) void { self.value += 2; }
        \\};
        \\fn edit(ctx: *anyopaque) void {
        \\    @as(*Counter, @ptrCast(@alignCast(ctx))).bump();
        \\}
        \\export fn start() u8 {
        \\    var counter = Counter{ .value = 40 };
        \\    edit(&counter);
        \\    return @intCast(counter.value);
        \\}
    , "start", 42);
}

test "a cast record projects a layout-only method receiver and reads the same storage" {
    const head =
        \\const Failure = error{Busy};
        \\const Child = struct {
        \\    stamp: i96,
        \\    count: u64,
        \\    err: ?Failure = null,
        \\    fn bump(self: *Child) void { self.count += 3; }
        \\};
        \\const Outer = struct { pad: i96, child: Child };
        \\fn edit(ctx: *anyopaque) u64 {
        \\    const p: *
    ;
    const cast = "Outer = @ptrCast(@alignCast(ctx));";
    const clear = "p.child.err = null;";
    const bump = "p.child.bump();";
    const tail =
        \\    return p.child.count;
        \\}
        \\const Ops = struct { f: *const fn (*anyopaque) u64 };
        \\export fn start() u8 { const o = Ops{ .f = edit }; _ = o; return 0; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(head ++ cast ++ clear ++ bump ++ tail, "start");
    const Child = struct { stamp: i96, count: u64, err: ?error{Busy} };
    const Outer = struct { pad: i96, child: Child };
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:edit", &mem);
    const ptr = try mem.alloc(@sizeOf(Outer), @alignOf(Outer));
    const slot = ptr + @offsetOf(Outer, "child") + @offsetOf(Child, "count");
    const err_slot = ptr + @offsetOf(Outer, "child") + @offsetOf(Child, "err");
    try mem.store(err_slot, 2, 1);
    try mem.store(slot, 8, 19);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    try testing.expectEqual(22, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem));
    try testing.expectEqual(22, try mem.load(slot, 8));
    try testing.expectEqual(0, try mem.load(err_slot, 2));
    try s.generate();
    testing.allocator.free(try s.finish());
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ cast ++ bump ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ cast ++ clear ++ tail, "start"));
}

test "an embedded record keeps its enclosing namespace when borrowed" {
    const head =
        \\const native_os = @import("builtin").os.tag;
        \\const Outer = struct {
        \\    stamp: i96,
        \\    inner: Inner,
        \\};
        \\const Inner = struct {
        \\    pad: i96,
        \\    fields: Fields,
        \\    const Fields = switch (native_os) {
        \\        .windows, .wasi => struct {},
        \\        else => struct { other: ?[:0]const u8 = null, text: ?[:0]const u8 = null },
        \\    };
        \\};
        \\const Ops = struct { read: *const fn (*const Outer) usize = read };
        \\fn ops() Ops { return .{}; }
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
        \\fn get(p: *const Outer, comptime name: []const u8) ?[:0]const u8 {
        \\    return @field(p.inner.fields, name);
        \\}
        \\fn read(p: *const Outer) usize { if (get(p, "
    ;
    const tail = "\")) |text| return text.len + text[text.len]; return 42; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(head ++ "text" ++ tail, "start");
    const Fields = struct { other: ?[:0]const u8, text: ?[:0]const u8 };
    const Inner = struct { pad: i96, fields: Fields };
    const Outer = struct { stamp: i96, inner: Inner };
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:read", &mem);
    const ptr = try mem.alloc(@sizeOf(Outer), @alignOf(Outer));
    const slot = ptr + @offsetOf(Outer, "inner") + @offsetOf(Inner, "fields") + @offsetOf(Fields, "text");
    try mem.store(slot, 8, 0);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    try testing.expectEqual(42, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem));
    try mem.store(slot, 8, try mem.input("abc\x00", 1));
    try mem.store(slot + 8, 8, 3);
    try testing.expectEqual(3, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem));
    try s.generate();
    testing.allocator.free(try s.finish());
    try testing.expectError(error.MissingMember, s.begin(head ++ "missing" ++ tail, "start"));
}

test "a method borrows the generated record embedded in an incomplete pointee" {
    try checkEmbeddedReceiver("const M = extern struct { pad: u32, state: cells.Cell(u32) };");
    try checkEmbeddedReceiver("const State = cells.Cell(u32); const M = struct { pad: u32, state: State };");
}

fn checkEmbeddedReceiver(comptime declaration: []const u8) !void {
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const cells = @import(\"cell.zig\");\n" ++ declaration ++ "\n" ++
            \\fn change(m: *M) u32 { return m.state.swap(42); }
            \\export fn start() u8 {
            \\    const V = struct { f: *const fn (*M) u32 };
            \\    const v: *const V = &.{ .f = change };
            \\    _ = v;
            \\    return 0;
            \\}
        },
        .{ .path = "cell.zig", .bytes =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn swap(c: *Self, x: T) T {
        \\            const old = c.raw;
        \\            c.raw = x;
        \\            return old;
        \\        }
        \\    };
        \\}
        },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.beginFiles(&files, "start");
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:change", &mem);
    const ptr = try mem.alloc(8, 4);
    try mem.store(ptr, 4, 11);
    try mem.store(ptr + 4, 4, 23);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    try testing.expectEqual(23, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem));
    try testing.expectEqual(42, try mem.load(ptr + 4, 4));
    try testing.expectEqual(11, try mem.load(ptr, 4));
}

test "local factory arguments preserve specialization, mutability and lifetime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root = "const cells = @import(\"cell.zig\");\n";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = undefined },
        .{ .path = "cell.zig", .bytes =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        pub fn init(v: T) @This() { return .{ .raw = v }; }
        \\        pub fn bump(self: *@This()) void { self.raw += 35; }
        \\    };
        \\}
        },
    };
    const local = root ++
        \\fn add(p: *cells.Cell(u32)) void { p.bump(); }
        \\export fn start() u8 {
    ;
    const call = "add(&x); return @intCast(x.raw); }";
    files[0].bytes = local ++ "var x: cells.Cell(u32) = .init(7);" ++ call;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = local ++ "var x: cells.Cell(i32) = .init(7);" ++ call;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = local ++ "const x = cells.Cell(u32){ .raw = 7 };" ++ call;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    const nominal = root ++
        \\const A = enum(u32) { busy = 42 };
        \\const B = enum(u32) { busy = 42 };
        \\fn take(_: *const cells.Cell(A)) void {}
        \\export fn start() u8 { var x: cells.Cell(
    ;
    const pass = ") = undefined; take(&x); return 42; }";
    files[0].bytes = nominal ++ "A" ++ pass;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = nominal ++ "B" ++ pass;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = root ++
        \\fn identity(p: *cells.Cell(u32)) *cells.Cell(u32) { return p; }
        \\fn leak() *cells.Cell(u32) {
        \\    var x: cells.Cell(u32) = .init(7);
        \\    return identity(&x);
        \\}
        \\export fn start() u8 { _ = leak(); return 0; }
    ;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "a factory pointer field borrows a projected address in a generic argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const cells = @import("cell.zig");
        \\const View = struct { ptr: *const cells.Cell(u8) };
        \\fn read(view: anytype) u8 { return view.ptr.value; }
        \\fn run(owner: *Owner) u8 {
        \\    const ptr = &owner.cell;
        \\    return read(View{ .ptr = ptr });
        \\}
        \\export fn start() u8 {
        \\    const V = struct { f: *const fn (*Owner) u8 };
        \\    const v: *const V = &.{ .f = run };
        \\    _ = v;
        \\    return 0;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source ++ "\nconst Owner = extern struct { pad: u8, cell: cells.Cell(u8) };" },
        .{ .path = "cell.zig", .bytes = "pub fn Cell(comptime T: type) type { return extern struct { value: T }; }" },
    };
    try s.beginFiles(&files, "start");
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:run", &mem);
    const ptr = try mem.input(&[_]u8{ 7, 42 }, 1);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    try testing.expectEqual(42, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem));
    try s.generate();
    testing.allocator.free(try s.finish());
    files[0].bytes = source ++ "\nconst Owner = extern struct { pad: u8, cell: cells.Cell(i8) };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "factory pointer loads and stores check specialization, const and local lifetime" {
    const source =
        \\const cells = @import("cell.zig");
        \\const M = struct {{ guard: usize, slot: *cells.Cell({s}) }};
        \\const N = struct {{ slot: *cells.Cell(u32) }};
        \\fn set(ctx: *anyopaque, value: *{s}cells.Cell(u32)) void {{
        \\    const m: *M = @ptrCast(@alignCast(ctx));
        \\    {s}
        \\}}
        \\export fn start() u8 {{
        \\    const V = struct {{ f: *const fn (*anyopaque, *{s}cells.Cell(u32)) void }};
        \\    const v: *const V = &.{{ .f = set }};
        \\    _ = v;
        \\    return 0;
        \\}}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = undefined },
        .{ .path = "cell.zig", .bytes =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(x: T) Self { return .{ .raw = x }; }
        \\        pub fn bump(self: *Self, n: T) T { self.raw += n; return self.raw; }
        \\    };
        \\}
        },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "i32", "", "m.slot = value;", error.TypeMismatch },
        .{ "i32", "", "_ = value; const n: N = .{ .slot = m.slot }; _ = n;", error.TypeMismatch },
        .{ "u32", "const ", "m.slot = value;", error.TypeMismatch },
        .{ "i32", "", "_ = value; var x: cells.Cell(u32) = .init(0); m.slot = &x;", error.TypeMismatch },
        .{ "u32", "", "m.slot = &cells.Cell(u32){ .raw = value.raw };", error.TypeMismatch },
    }) |case| {
        files[0].bytes = std.fmt.comptimePrint(source, .{ case[0], case[1], case[2], case[1] });
        try testing.expectError(case[3], s.beginFiles(&files, "start"));
    }
    files[0].bytes = std.fmt.comptimePrint(source, .{ "u32", "", "_ = value; var x: cells.Cell(u32) = .init(0); m.slot = &x;", "" });
    try tests.checkFiles(&s, &files, "start", 0);
    files[0].bytes = std.fmt.comptimePrint(source, .{ "u32", "", "const old = m.slot; m.slot = value; _ = old.bump(3);", "" });
    try s.beginFiles(&files, "start");
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:set", &mem);
    const ptr = try mem.alloc(16, 8);
    const old = try mem.alloc(4, 4);
    const value = try mem.alloc(4, 4);
    try mem.store(ptr, 8, 77);
    try mem.store(ptr + 8, 8, old);
    try mem.store(old, 4, 39);
    try mem.store(value, 4, 17);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    _ = try graph.execute(&.{ ptr, value }, &frames, &scratch, .{ .blocks = 16 }, &mem);
    try testing.expectEqual(value, try mem.load(ptr + 8, 8));
    try testing.expectEqual(77, try mem.load(ptr, 8));
    try testing.expectEqual(42, try mem.load(old, 4));
    try testing.expectEqual(17, try mem.load(value, 4));
    s.cancel();

    files[0].bytes =
        \\const cells = @import("cell.zig");
        \\const M = struct { guard: u32, slot: *cells.Cell(u32) };
        \\export fn start() u8 {
        \\    var x: cells.Cell(u32) = .init(35);
        \\    const m: M = .{ .guard = 4, .slot = &x };
        \\    const other: M = .{ .slot = m.slot, .guard = 9 };
        \\    const slot = other.slot;
        \\    _ = slot.bump(2);
        \\    _ = m.slot.bump(1);
        \\    return @intCast(x.raw + m.guard);
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes =
        \\const cells = @import("cell.zig");
        \\const M = struct { slot: *cells.Cell(u32) };
        \\fn leak() M {
        \\    var x: cells.Cell(u32) = .init(35);
        \\    const m: M = .{ .slot = &x };
        \\    return .{ .slot = m.slot };
        \\}
        \\export fn start() u8 { _ = leak(); return 0; }
    ;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));

    const receiver =
        \\const cells = @import("cell.zig");
        \\const M = struct {
        \\    guard: u32,
        \\    slot: *cells.Cell(u32),
        \\    fn add(self: M, n: u32) u32 { return self.slot.bump(n) + self.guard; }
        \\    fn run(self: *M) u32 { return self.add(3); }
        \\    fn copy(self: M) M { return self; }
        \\};
    ;
    files[0].bytes = receiver ++
        \\export fn start() u8 {
        \\    var x: cells.Cell(u32) = .init(35);
        \\    var m: M = .{ .guard = 4, .slot = &x };
        \\    return @intCast(m.run());
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = receiver ++
        \\fn leak() M {
        \\    var x: cells.Cell(u32) = .init(35);
        \\    const m: M = .{ .guard = 4, .slot = &x };
        \\    return m.copy();
        \\}
        \\export fn start() u8 { _ = leak(); return 0; }
    ;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));

    const generic =
        \\const cells = @import("cell.zig");
        \\const Other = struct { guard: u32, slot: *cells.Cell(u32) };
        \\const M = struct {
        \\    guard: u32,
        \\    slot: *cells.Cell(u32),
        \\    fn add(self:
    ;
    const body =
        \\, T: type, n: T) T { return self.slot.bump(n) + self.guard; }
        \\    fn run(self: *const M, n: anytype) u32 { return self.add(@TypeOf(n), n); }
        \\};
        \\export fn start() u8 {
        \\    var x: cells.Cell(u32) = .init(35);
        \\    const m: M = .{ .guard = 4, .slot = &x };
        \\    return @intCast(m.run(@as(u32, 3)));
        \\}
    ;
    files[0].bytes = generic ++ "M" ++ body;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = generic ++ "Other" ++ body;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "atomic loads of optional pointers rebind named and opaque children across edits" {
    const cell =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(value: T) Self { return .{ .raw = value }; }
        \\        pub inline fn load(c: *const Self, comptime _: bool) T { return @atomicLoad(T, &c.raw, .acquire); }
        \\    };
        \\}
    ;
    const root =
        \\const cells = @import("cell.zig");
        \\const Pool = struct { head: cells.Cell(?*Child) };
        \\var pool: Pool = .{ .head = .init(null) };
        \\fn read(t: *Pool) ?*A { return t.head.load(true); }
        \\export fn start() u8 { return if (read(&pool) == null) 62 else 1; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{ .{ .path = "root.zig", .bytes = undefined }, .{ .path = "cell.zig", .bytes = cell } };
    const first = "const A = struct { next: ?*A, id: u8 };";
    const edited = "const B = struct { next: ?*B, id: u32 }; const A = struct { next: ?*A, id: u32 };";
    files[0].bytes = first ++ "const Child = A;" ++ root;
    try tests.checkFiles(&s, &files, "start", 62);
    const erased =
        \\const cells = @import("cell.zig");
        \\const Pool = struct { head: cells.Cell(?*anyopaque) };
        \\var pool: Pool = .{ .head = .init(null) };
        \\fn read(t: *Pool) ?*anyopaque {
        \\    const ptr = t.head.load(true) orelse return null;
        \\    if (t.head.raw == null) return null;
        \\    return ptr;
        \\}
        \\export fn start() u8 { return if (read(&pool) == null) 62 else 1; }
    ;
    for ([_][:0]const u8{ edited ++ "const Child = A;" ++ root, erased }) |source| {
        files[0].bytes = source;
        try tests.checkFiles(&s, &files, "start", 62);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try fresh.beginFiles(&files, "start");
        var cells: [128]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const graph = try tests.prepareGraph(&fresh, "root.zig:read", &mem);
        const pool = try mem.alloc(8, 8);
        const node = try mem.alloc(16, 8);
        try mem.store(pool, 8, node);
        var frames: [4]ir.Frame = undefined;
        var scratch: [64]u64 = undefined;
        try testing.expectEqual(node, try graph.execute(&.{pool}, &frames, &scratch, .{ .blocks = 16 }, &mem));
    }
    files[0].bytes = edited ++ "const Child = B;" ++ root;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "factory pointer arguments preserve nested record specializations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Help = struct { id: u8 };
        \\const Other = struct { id: u8 };
        \\fn Param(comptime T: type) type { return struct { value: T }; }
        \\fn Box(comptime T: type) type { return struct { item: T }; }
        \\fn read(box: *Box(Param(Help))) u8 { return box.item.value.id; }
        \\export fn start() u8 {
        \\    var box: Box(Param(
    ;
    const tail =
        \\)) = .{ .item = .{ .value = .{ .id = 42 } } };
        \\    return read(&box);
        \\}
    ;
    try tests.checkSource(&s, head ++ "Help" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "Other" ++ tail, "start"));
}

test "factory pointer arguments distinguish equal-layout union captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const A = union(enum) { number: u8, empty };
        \\const B = union(enum) { number: u8, empty };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        count: u8,
        \\        fn put(box: *@This(), item: T) void { box.count = item.number; }
        \\    };
        \\}
        \\fn fill(box: *Box(A)) void { box.put(.{ .number = 42 }); }
        \\export fn start() u8 {
        \\    var box: Box(
    ;
    const tail =
        \\) = .{ .count = 0 };
        \\    fill(&box);
        \\    return box.count;
        \\}
    ;
    try tests.checkSource(&s, head ++ "A" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "B" ++ tail, "start"));
}

test "factory pointer results preserve nominal captures across edits" {
    const cell =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn store(c: *Self, x: T) void { @atomicStore(T, &c.raw, x, .release); }
        \\        pub fn readTag(c: *const Self) T { return @atomicLoad(T, &c.raw, .acquire); }
        \\        pub inline fn load(c: *const Self, comptime _: bool) T { return @atomicLoad(T, &c.raw, .acquire); }
        \\    };
        \\}
    ;
    const root =
        \\const cells = @import("cell.zig");
        \\const A = enum(u32) { idle = 1, busy = 17 };
        \\fn first(p: *u32) *cells.Cell(A) { return @ptrCast(p); }
        \\const B = enum(u32) { idle = 1, busy =
    ;
    const body =
        \\};
        \\fn second(p: *u32) *cells.Cell(B) { return @ptrCast(p); }
        \\export fn start() u8 {
        \\    var x: u32 = 1;
        \\    var y: u32 = 1;
        \\    first(&x).store(.busy);
        \\    second(&y).store(.busy);
        \\    if (second(&y).readTag() != .busy) return 0;
        \\    return @intCast(x + y);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{ .{ .path = "root.zig", .bytes = undefined }, .{ .path = "cell.zig", .bytes = cell } };
    inline for (.{ .{ "29", 46 }, .{ "5", 22 } }) |case| {
        files[0].bytes = root ++ case[0] ++ body;
        try tests.checkFiles(&s, &files, "start", case[1]);
    }
    files[0].bytes = root ++ "17" ++
        \\};
        \\fn second(p: *u32) *cells.Cell(B) { return first(p); }
        \\export fn start() u8 { var x: u32 = 1; second(&x).store(.busy); return @intCast(x); }
    ;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes =
        \\const cells = @import("cell.zig");
        \\const Slot = struct { token: usize };
        \\const Group = struct {
        \\    ptr: *Slot,
        \\    fn status(g: Group) *cells.Cell(Status) { return @ptrCast(&g.ptr.token); }
        \\    const Status = packed struct(usize) {
        \\        count: @Int(.unsigned, @bitSizeOf(usize) - 2), waiting: bool, canceled: bool,
        \\    };
        \\};
        \\fn read(p: *Slot) u8 {
        \\    const g: Group = .{ .ptr = p };
        \\    return @intCast(g.status().load(true).count);
        \\}
        \\export fn start() u8 { var slot: Slot = .{ .token = 17 }; return read(&slot); }
    ;
    try tests.checkFiles(&s, &files, "start", 17);

    files[0].bytes =
        \\const cells = @import("cell.zig");
        \\const Slot = struct { guard: usize, token: cells.Cell(?*anyopaque) };
        \\const Group = struct {
        \\    ptr: *Slot,
        \\    fn status(g: Group) *cells.Cell(Status) { return @ptrCast(&g.ptr.token); }
        \\    const Status = packed struct(usize) { count: u62, waiting: bool, canceled: bool };
        \\};
        \\fn read(p: *Slot) usize {
        \\    const g: Group = .{ .ptr = p };
        \\    const old = g.status().load(true).count;
        \\    g.status().store(.{ .count = 22, .waiting = true, .canceled = false });
        \\    return old;
        \\}
        \\export fn change(ctx: *anyopaque) usize {
        \\    const p: *Slot = @ptrCast(@alignCast(ctx));
        \\    return read(p);
        \\}
        \\export fn start() u8 { return 0; }
    ;
    try s.beginFiles(&files, "start");
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "change", &mem);
    const ptr = try mem.alloc(16, 8);
    try mem.store(ptr, 8, 99);
    try mem.store(ptr + 8, 8, 16);
    var frames: [8]ir.Frame = undefined;
    var scratch: [256]u64 = undefined;
    try testing.expectEqual(16, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 64 }, &mem));
    try testing.expectEqual(99, try mem.load(ptr, 8));
    try testing.expectEqual(0x4000000000000016, try mem.load(ptr + 8, 8));
}

test "a returned factory pointer updates the packed payload without touching adjacent bits" {
    const head =
        \\const cells = @import("cell.zig");
        \\const State = packed struct(usize) { n: u62, waiting: bool, canceled: bool };
        \\fn access(p: *usize) *
    ;
    const body =
        \\cells.Cell(State) { return @ptrCast(p); }
        \\export fn start() usize {
        \\    var word: usize = 0xc000000000000015;
        \\    access(&word).bits
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = undefined },
        .{ .path = "cell.zig", .bytes = "pub fn Cell(comptime T: type) type { return extern struct { bits: T }; }" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ ".waiting = false;", 0x8000000000000015 },
        .{ " = .{ .n = 25, .waiting = true, .canceled = false };", 0x4000000000000019 },
        .{ " = .{ .n = 2, .waiting = word == 0xc000000000000002, .canceled = false };", 0x4000000000000002 },
    }) |case| {
        const tail = body ++ case[0] ++ "return word; }";
        files[0].bytes = head ++ "const " ++ tail;
        try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
        files[0].bytes = head ++ tail;
        try tests.checkFiles(&s, &files, "start", case[1]);
    }
}

test "atomic factory methods retain the packed capture across field edits" {
    const root =
        \\const cells = @import("cell.zig");
        \\const M = struct {
        \\    state: cells.Cell(State),
        \\    const State = packed struct(u32) {
    ;
    const body =
        \\    };
        \\};
        \\fn change(m: *M) u16 {
        \\    const before = m.state.load(true);
        \\    m.state.store(.{ .a = 17, .b = 1234 }, true);
        \\    const old = m.state.flip(.{ .a = 1, .b = 0 }, true);
        \\    if (old.b != 1234) return 0;
        \\    return before.a;
        \\}
        \\export fn start() u8 {
        \\    const V = struct { f: *const fn (*M) u16 };
        \\    const v: *const V = &.{ .f = change };
        \\    _ = v;
        \\    return 0;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = undefined },
        .{ .path = "cell.zig", .bytes =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub inline fn load(c: *const Self, comptime _: bool) T { return @atomicLoad(T, &c.raw, .acquire); }
        \\        pub inline fn store(c: *Self, x: T, comptime _: bool) void { @atomicStore(T, &c.raw, x, .release); }
        \\        pub inline fn flip(c: *Self, x: T, comptime _: bool) T { return @atomicRmw(T, &c.raw, .Xor, x, .monotonic); }
        \\    };
        \\}
        },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ .{ "a: u16, b: u16,", 23, 0x04d20010 }, .{ "b: u16, a: u16,", 42, 0x001004d2 } }) |case| {
        files[0].bytes = root ++ case[0] ++ body;
        try s.beginFiles(&files, "start");
        var cells: [64]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const graph = try tests.prepareGraph(&s, "root.zig:change", &mem);
        const ptr = try mem.alloc(4, 4);
        try mem.store(ptr, 4, 0x002a0017);
        var frames: [4]ir.Frame = undefined;
        var scratch: [64]u64 = undefined;
        try testing.expectEqual(case[1], try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem));
        try testing.expectEqual(case[2], try mem.load(ptr, 4));
        try s.generate();
        testing.allocator.free(try s.finish());
    }
}

test "default callback borrows an imported embedded receiver across layout edits" {
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("state.zig");
        \\const Ops = struct { read: *const fn (*R) u64 = read };
        \\fn ops() Ops { return .{}; }
        \\fn read(r: *R) u64 { return r.position(); }
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
        },
        .{ .path = "state.zig", .bytes =
        \\const R = @This();
        \\pub const Offset = u32;
        \\pos: u64, ctx: ?*anyopaque, inner: @import("inner.zig"),
        \\pub fn position(r: *const R) u64 { return r.pos - r.inner.count(); }
        },
        .{ .path = "inner.zig", .bytes = "" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const method = "pub fn count(i: *const @This()) usize { return i.end - i.seek; }";
    const by_value = "const Self = @This(); const Offset = @import(\"state.zig\").Offset; seek: Offset, end: usize, pub fn count(i: Self) usize { return i.end - i.seek; }";
    inline for (.{
        struct { ctx: ?*anyopaque, end: usize, seek: usize },
        struct { seek: usize, end: usize },
        struct { seek: u32, end: usize },
    }, .{
        "ctx: ?*anyopaque, end: usize, seek: usize," ++ method,
        "seek: usize, end: usize," ++ method,
        by_value,
    }) |Inner, source| {
        const R = struct { pos: u64, ctx: ?*anyopaque, inner: Inner };
        files[2].bytes = source;
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try fresh.beginFiles(&files, "start");
        var cells: [128]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const graph = try tests.prepareGraph(&fresh, "root.zig:read", &mem);
        const ptr = try mem.alloc(@sizeOf(R), @alignOf(R));
        const inner = ptr + @offsetOf(R, "inner");
        try mem.store(ptr + @offsetOf(R, "pos"), 8, 100);
        try mem.store(inner + @offsetOf(Inner, "end"), 8, 23);
        try mem.store(inner + @offsetOf(Inner, "seek"), @sizeOf(@FieldType(Inner, "seek")), 7);
        var frames: [4]ir.Frame = undefined;
        var scratch: [64]u64 = undefined;
        try testing.expectEqual(84, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem));
        try fresh.generate();
        const image = try fresh.finish();
        defer testing.allocator.free(image);
        const edited = try s.compileFiles(&files, "start");
        defer testing.allocator.free(edited);
        try testing.expectEqualSlices(u8, image, edited);
    }
    files[2].bytes = "const Self = @This(); ctx: ?*anyopaque, pub fn count(i: Self) usize { _ = i.ctx; return 0; }";
    try tests.checkFiles(&s, &files, "start", 37);
    files[2].bytes = "const Self = @This(); time: i96, pub fn count(_: Self) usize { return 0; }";
    try tests.checkFiles(&s, &files, "start", 37);
    files[2].bytes = "const Self = @This(); time: i129, pub fn count(_: Self) usize { return 0; }";
    try testing.expectError(error.UnsupportedSignature, s.beginFiles(&files, "start"));
    files[2].bytes = "ctx: ?*anyopaque, pub fn count(_: *@This()) usize { return 0; }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[2].bytes = "ctx: ?*anyopaque, pub fn count(_: *const @This()) usize { @compileError(\"demanded\"); }";
    try testing.expectError(error.ComptimeError, s.beginFiles(&files, "start"));
}

test "embedded by-value contexts and writable enum fields follow Zig offsets across edits" {
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("state.zig");
        \\const Ops = struct { read: *const fn (*R) u64 = read };
        \\fn ops() Ops { return .{}; }
        \\fn read(r: *R) u64 { return r.position(); }
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
        },
        .{ .path = "state.zig", .bytes =
        \\const Mode = enum { first, last, pub fn next(m: Mode) u64 { return if (m == .last) 3 else 0; } };
        \\const Io = @import("io.zig");
        \\mode: Mode, io: Io, stamp: i96,
        \\fn number(io: Io) u64 { return io.number; }
        \\pub fn position(r: *@This()) u64 { r.mode = .last; return number(r.io) + r.mode.next(); }
        },
        .{ .path = "io.zig", .bytes = undefined },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ struct { ctx: ?*anyopaque, number: u64 }, struct { number: u64, ctx: ?*anyopaque } }, .{ "ctx: ?*anyopaque, number: u64,", "number: u64, ctx: ?*anyopaque," }) |Context, fields| {
        const State = struct { mode: enum { first, last }, io: Context, stamp: i96 };
        files[2].bytes = fields;
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try fresh.beginFiles(&files, "start");
        var cells: [128]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const graph = try tests.prepareGraph(&fresh, "root.zig:read", &mem);
        const ptr = try mem.alloc(@sizeOf(State), @alignOf(State));
        const io = ptr + @offsetOf(State, "io");
        try mem.store(io + @offsetOf(Context, "number"), 8, 39);
        try mem.store(io + @offsetOf(Context, "ctx"), 8, 0);
        var frames: [4]ir.Frame = undefined;
        var scratch: [64]u64 = undefined;
        try testing.expectEqual(42, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 16 }, &mem));
        try testing.expectEqual(1, try mem.load(ptr + @offsetOf(State, "mode"), 1));
        try fresh.generate();
        const image = try fresh.finish();
        defer testing.allocator.free(image);
        const edited = try s.compileFiles(&files, "start");
        defer testing.allocator.free(edited);
        try testing.expectEqualSlices(u8, image, edited);
    }
}

test "borrowed optional integers follow Zig storage across a header edit" {
    inline for (.{ u16, u64 }) |T| {
        const int = @typeName(T);
        const root = "const R = @import(\"state.zig\");" ++
            "const Ops = struct { replace: *const fn (*R, " ++ int ++ ") " ++ int ++ " };" ++
            "fn ops() Ops { return .{ .replace = replace }; }" ++
            "export fn start() u8 { const o = ops(); _ = o; return 37; }" ++
            "fn replace(r: *R, n: " ++ int ++ ") " ++ int ++ " {" ++
            \\    const old = r.cached orelse 73;
            \\    if (n == 17) { r.cached = null; } else { r.cached = n; }
            \\    return old;
            \\}
        ;
        var files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "state.zig", .bytes = "header: @import(\"header.zig\"), cached: ?" ++ int ++ "," },
            .{ .path = "header.zig", .bytes = "" },
        };
        var s = Session.init(testing.allocator);
        defer s.deinit();
        inline for (.{ struct { ctx: ?*anyopaque }, struct { ctx: ?*anyopaque, len: usize } }, .{ "ctx: ?*anyopaque,", "ctx: ?*anyopaque, len: usize," }, 0..) |Header, source, revision| {
            const R = struct { header: Header, cached: ?T };
            files[2].bytes = source;
            try s.beginFiles(&files, "start");
            const attempt = &s.state.building;
            if (revision != 0) try testing.expect(attempt.reused > 0);
            const unit = attempt.units.get("root.zig:replace").?;
            var cells: [@sizeOf(R)]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const ptr = try mem.alloc(@sizeOf(R), @alignOf(R));
            const address = ptr + @offsetOf(R, "cached");
            const tag = address + @sizeOf(T);
            try mem.store(tag, 1, 0);
            var scratch: [64]u64 = undefined;
            var old: ?T = null;
            for ([_]T{ std.math.maxInt(T), 0, 17, 42 }) |n| {
                try testing.expectEqual(old orelse 73, try unit.state.ready.executeMemory(&.{ ptr, n }, &.{}, &scratch, 12, &mem, &.{}));
                old = if (n == 17) null else n;
                try testing.expectEqual(@intFromBool(old != null), try mem.load(tag, 1));
                if (old) |v| try testing.expectEqual(v, try mem.load(address, @sizeOf(T)));
            }
            try s.generate();
            const image = try s.finish();
            defer testing.allocator.free(image);
            if (revision != 0) {
                var fresh = Session.init(testing.allocator);
                defer fresh.deinit();
                try fresh.beginFiles(&files, "start");
                try fresh.generate();
                const expected = try fresh.finish();
                defer testing.allocator.free(expected);
                try testing.expectEqualSlices(u8, expected, image);
            }
        }
    }
}

test "callback enum arguments rebind the prototype, target and value independently" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const api = @import("api.zig");
        \\const W = struct { n: u8 };
        \\const Ops = struct { read: *const fn (*W, @import("api.zig").Param) error{Closed, Failed}!usize };
        \\fn read(w: *W, x: api.Target) error{Failed, Closed}!usize {
        \\    if (x == .nothing) return error.Closed;
        \\    return @backingInt(x) +% w.n;
        \\}
        \\fn other(w: *W, x: api.Target) error{Closed, Failed}!usize { return (try read(w, x)) +% 1; }
        \\fn invoke(cb: *const fn (*W, api.Forward) error{Failed, Closed}!usize, w: *W, n: u8) usize {
        \\    const a = cb(w, @fromBackingInt(@intCast(n))) catch 0;
        \\    const b = cb(w, api.cap) catch 0;
        \\    return cb(w, .nothing) catch |e| switch (e) { error.Closed => return a +% b +% 3, error.Failed => return 9 };
        \\}
        \\export fn start() u8 {
        \\    var w = W{ .n = 5 };
        \\    const ops = get();
        \\    return @intCast(invoke(ops.read, &w, 30));
        \\}
    ;
    const limit = "pub const Limit = enum(usize) { nothing = 0, unlimited = 18446744073709551615, _ };";
    const aliases = "const A = @import(\"a.zig\").Limit; const B = @import(\"b.zig\").Limit; ";
    const param = "pub const Param = A; pub const Forward = Param; ";
    const target = "pub const Target = A; ";
    const cap = "pub const cap: A = .unlimited;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = undefined },
        .{ .path = "api.zig", .bytes = undefined },
        .{ .path = "a.zig", .bytes = limit },
        .{ .path = "b.zig", .bytes = limit },
    };
    const read = source ++ "fn get() Ops { return .{ .read = read }; }";
    const other = source ++ "fn get() Ops { return .{ .read = other }; }";
    for ([_]struct { [:0]const u8, [:0]const u8, ?u8 }{
        .{ read, aliases ++ param ++ target ++ cap, 42 },
        .{ read, aliases ++ param ++ "pub const Target = B; " ++ cap, null },
        .{ read, aliases ++ param ++ target ++ "pub const cap: B = .unlimited;", null },
        .{ read, aliases ++ "pub const Param = A; pub const Forward = B; " ++ target ++ cap, null },
        .{ other, aliases ++ "pub const Param = B; pub const Forward = B; " ++ target ++ cap, null },
        .{ other, aliases ++ param ++ target ++ cap, 44 },
        .{ read, aliases ++ "pub const Param = B; pub const Forward = B; pub const Target = B; pub const cap: B = .unlimited;", 42 },
    }) |edit| {
        files[0].bytes = edit[0];
        files[1].bytes = edit[1];
        if (edit[2]) |expected| {
            const image = try s.compileFiles(&files, "start");
            defer testing.allocator.free(image);
            try tests.checkImage(&files, "start", expected, image);
            if (tests.native) try tests.execute(image, .{ .exited = expected });
        } else {
            var fresh = Session.init(testing.allocator);
            defer fresh.deinit();
            try testing.expectError(error.TypeMismatch, fresh.compileFiles(&files, "start"));
            try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
        }
    }
}

test "qualified opaque callback results retain identity after a failed edit" {
    const source =
        \\const Api = @import("api.zig");
        \\const Ops = struct { open: *const fn () error{Busy}!*Api.Handle };
        \\fn open() error{Busy}!*Api.Target { return @ptrFromInt(0x102a); }
        \\export fn start() u8 {
        \\    const ops = Ops{ .open = open };
        \\    const handle = ops.open() catch return 1;
        \\    return @truncate(@intFromPtr(handle));
        \\}
    ;
    const handle = "pub const Handle = opaque {}; ";
    const good = handle ++ "pub const Target = Handle;";
    const bad = handle ++ "pub const Target = opaque {};";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "api.zig", .bytes = good },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compileFiles(&files, "start");
    defer testing.allocator.free(image);
    try tests.checkImage(&files, "start", 42, image);
    files[1].bytes = bad;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = good;
    const replay = try s.compileFiles(&files, "start");
    defer testing.allocator.free(replay);
    try testing.expectEqualSlices(u8, image, replay);
}

test "callback enum results keep their identity through aliases and failed edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const api = @import("api.zig");
        \\const Ops = struct { swap: *const fn (api.A) api.Result };
        \\fn swap(x: api.A) api.Target { return if (x == .off) .on else .off; }
        \\fn invoke(cb: *const fn (api.A) api.Forward) api.Consumer { return cb(.off); }
        \\export fn start() u8 {
        \\    const ops = Ops{ .swap = swap };
        \\    const direct = swap(.on);
        \\    const indirect = invoke(ops.swap);
        \\    return if (direct == .off and indirect == .on) 42 else 1;
        \\}
    ;
    const types = "pub const A = enum(u1) { off, on }; pub const B = enum(u1) { off, on };";
    const result = "pub const Result = A;";
    const forward = "pub const Forward = Result;";
    const target = "pub const Target = A;";
    const consumer = "pub const Consumer = A;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "api.zig", .bytes = types ++ result ++ forward ++ target ++ consumer },
    };
    const image = try s.compileFiles(&files, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    const original = files[1].bytes;
    inline for (.{
        types ++ result ++ forward ++ "pub const Target = B;" ++ consumer,
        types ++ result ++ "pub const Forward = B;" ++ target ++ consumer,
        types ++ result ++ forward ++ target ++ "pub const Consumer = B;",
    }) |edit| {
        files[1].bytes = edit;
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.TypeMismatch, fresh.compileFiles(&files, "start"));
        try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
        files[1].bytes = original;
        const restored = try s.compileFiles(&files, "start");
        defer testing.allocator.free(restored);
        try testing.expectEqualSlices(u8, image, restored);
    }
}

test "immutable dispatch table replays fallible methods with nested slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Io = struct { ops: *const Ops };
        \\const Ops = struct { drain: *const fn (*W, []const []const u8, usize) error{Closed, Failed}!usize };
        \\const W = struct {
        \\    n: u8,
        \\    fn write(w: *W, rows: []const []const u8, x: usize) E!usize {
        \\        w.n += 1;
        \\        if (x == 0) return fail();
        \\        if (x == 1) return error.Closed;
        \\        return 0x100000000 + x + rows[1][1] + rows.len;
        \\    }
        \\    fn other(w: *W, rows: []const []const u8, x: usize) E!usize {
        \\        return w.write(rows, x + 3);
        \\    }
        \\};
        \\fn fail() error{Failed}!usize { return error.Failed; }
        \\fn run(w: *W, x: usize) error{Busy, Failed, Closed}!usize {
        \\    const a = io();
        \\    return a.ops.drain(w, &.{"Z", "AB"}, x);
        \\}
        \\fn probe(w: *W, x: usize) u8 {
        \\    const n = run(w, x) catch |e| switch (e) {
        \\        error.Closed => return 21,
        \\        error.Failed => return 12,
        \\        error.Busy => return 1,
        \\    };
        \\    return @intCast(n - 0x100000000);
        \\}
        \\export fn start() u8 {
        \\    var w = W{ .n = 5 };
        \\    const a = probe(&w, 0);
        \\    const b = probe(&w, 1);
        \\    const c = probe(&w, 5);
        \\    return a * 2 + b +% c +% w.n;
        \\}
    ;
    const write = "fn io() Io { return .{ .ops = &.{ .drain = W.write } }; }";
    const other = "fn io() Io { return .{ .ops = &.{ .drain = W.other } }; }";
    const reordered = "const E = error{Closed, Failed};";
    const edits = [_][:0]const u8{
        source ++ "const E = error{Failed, Closed};" ++ write,
        source ++ reordered ++ write,
        source ++ reordered ++ other,
        other ++ reordered ++ source,
    };
    // The declared error set keeps run and probe independently reusable.
    for (edits, [_]u8{ 126, 126, 42, 42 }, [_]usize{ 0, 5, 5, 7 }) |input, expected, reused| {
        const image = try s.compile(input, "start");
        defer testing.allocator.free(image);
        try tests.checkImage(&.{.{ .path = "root.zig", .bytes = input }}, "start", expected, image);
        if (tests.native) try tests.execute(image, .{ .exited = expected });
        try testing.expectEqual(reused, s.committed.?.reused);
    }
}

test "imported file record literals project defaults and rebind private callbacks" {
    const root =
        \\const Sink = @import("Sink.zig");
        \\export fn start() usize {
        \\    var s = Sink.empty;
        \\    const original: Sink = .empty;
        \\    s.end = 7;
        \\    return s.ops.send(&s) + original.end + Sink.empty.buffer.len;
        \\}
    ;
    const sink =
        \\const Sink = @This();
        \\ops: *const Ops,
        \\buffer: []u8,
        \\end: usize = 3,
        \\const Ops = struct { send: *const fn (*Sink) usize };
        \\fn first(s: *Sink) usize { return s.end * 2; }
        \\fn other(s: *Sink) usize { return s.end * 5; }
        \\pub const empty: Sink = .{ .buffer = &.{}, .ops = &.{ .send =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "Sink.zig", .bytes = sink ++ " first } };" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 17);
    files[1].bytes = sink ++ " other } };";
    try tests.checkFiles(&s, &files, "start", 38);
}

test "indirect calls snapshot tagged defaults across same-size payload edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn check(o: api.Options) u8 {
        \\    if (!o.enabled) return 1;
        \\    if (o.first != .keep) return 2;
        \\    if (o.second != .reset) return 3;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    const table = api.Table{ .check = check };
        \\    return table.check(.{ .second = .reset });
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\const data = @import("data.zig");
        \\const Change = union(enum) { reset, keep, word: u64, set: data.Value };
        \\pub const Options = struct { enabled: bool = true, first: Change = .keep, second: Change = .keep };
        \\pub const Table = struct { check: *const fn (Options) u8 };
        },
        .{ .path = "data.zig", .bytes = "pub const Value = struct { bytes: [21]u8 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "pub const Value = struct { bytes: [19]u8 };";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "callback binding resolves union-owned records without constructing their defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\pub const Address = union(enum) {
        \\    a: u32, b: u64,
        \\    pub const Kind = @typeInfo(Address).@"union".tag_type.?;
        \\    pub const Mode = enum { first, second };
        \\    pub const Options = struct {
        \\        count: u31,
        \\        kind: Address.Kind = .a,
        \\        mode: Mode = .first,
        \\        code: ?Code = null,
        \\        items: []const []const u8 = &.{},
        \\    };
        \\};
        \\const Code = enum(u16) { a, b };
        \\pub const Other = union(enum) { a: u32, b: u64 };
        \\pub const Empty = void;
        \\pub const Table = struct { check: *const fn (*const Address, Address.Options) u8, add: *const fn (u8, Empty, u8) u8 };
    ;
    const root =
        \\const api = @import("api.zig");
        \\fn check(_: *const api.Input, _: api.Address.Options) u8 { return 1; }
        \\fn add(a: u8, _: api.Empty, b: u8) u8 { return a + b; }
        \\export fn start() u8 {
        \\    const table = api.Table{ .check = check, .add = add };
        \\    return table.add(13, {}, 29);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = api ++ "pub const Input = Address;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = api ++ "pub const Input = Other;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "indirect calls snapshot imported tagged unions and check nominal parameter identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\pub const Clock = enum { real, pub const Stamp = struct { ticks: u64 }; };
        \\pub const Timeout = union(enum) { none, duration: u32, deadline: Clock.Stamp };
        \\pub const Other = union(enum) { none, duration: u32, deadline: Clock.Stamp };
        \\pub const Table = struct { wait: *const fn (?*anyopaque, *const u32, u32, Timeout) error{Canceled}!void };
    ;
    const root =
        \\const api = @import("api.zig");
        \\fn wait(_: ?*anyopaque, p: *const u32, expected: u32, timeout: api.Input) error{Canceled}!void {
        \\    if (timeout == .none) return error.Canceled;
        \\    if (timeout == .deadline) {
        \\        if (timeout.deadline.ticks != 0x100000003) return error.Canceled;
        \\        return;
        \\    }
        \\    if (p.* + timeout.duration != expected) return error.Canceled;
        \\}
        \\fn invoke(table: api.Table, t: api.Timeout) error{Canceled}!void {
        \\    const n: u32 = 11;
        \\    try table.wait(null, &n, 42, t);
        \\}
        \\export fn start() u8 {
        \\    const table = api.Table{ .wait = wait };
        \\    invoke(table, api.Timeout{ .duration = 31 }) catch return 1;
        \\    invoke(table, .{ .deadline = .{ .ticks = 0x100000003 } }) catch return 3;
        \\    invoke(table, .none) catch return 42;
        \\    return 2;
        \\}
    ;
    const valid = api ++ "pub const Input = Timeout;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = valid },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = api ++ "pub const Input = Other;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = valid;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "callback payloads resolve qualified slice elements in the declaring file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn run(op: api.Op) usize { return op.send.messages.len + op.send.id; }
        \\export fn start() usize {
        \\    const table = api.Table{ .call = run };
        \\    return table.call(.{ .send = .{ .id = 42, .messages = &.{} } });
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\const net = @import("net.zig");
        \\pub const Op = union(enum) {
        \\    none, send: Send,
        \\    const Send = struct { id: usize, messages: []net.Message };
        \\};
        \\pub const Table = struct { call: *const fn (Op) usize };
        },
        .{ .path = "net.zig", .bytes = "pub const Message = struct { id: u32 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "callback snapshots follow imported union payload layouts across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\const Handle = @import("handle.zig");
        \\pub const Op = union(enum) {
        \\    none, send: Send,
        \\    const Send = struct { handle: Handle, code: u32, arg: ?*anyopaque };
        \\};
        \\pub const Other = union(enum) { none, send: Op.Send };
        \\pub const Table = struct { call: *const fn (Op) usize };
        \\pub fn forward(table: *const Table, op: Op) usize { return table.call(op); }
    ;
    const valid = api ++ "pub const Input = Op;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn run(op: api.Input) usize {
        \\    if (op != .send or op.send.code != 42 or op.send.handle.id != 7) return 1;
        \\    return @sizeOf(api.Op);
        \\}
        \\export fn start() usize {
        \\    const table = api.Table{ .call = run };
        \\    if (api.forward(&table, .{ .send = .{ .handle = .{ .id = 7 }, .code = 42, .arg = null } }) != @sizeOf(api.Op)) return 0;
        \\    return table.call(.{ .send = .{ .handle = .{ .id = 7 }, .code = 42, .arg = null } });
        \\}
        },
        .{ .path = "api.zig", .bytes = valid },
        .{ .path = "handle.zig", .bytes = "id: u8," },
    };
    try tests.checkFiles(&s, &files, "start", 24);
    files[2].bytes = "id: u64,";
    try tests.checkFiles(&s, &files, "start", 32);
    files[1].bytes = api ++ "pub const Input = Other;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "optional array pointer parameters preserve the bound and the caller's storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Name = struct { bytes: []const u8, pub const max_len = 7; };
        \\const Options = struct { buffer: ?*[Name.max_len]u8 = null };
        \\fn copy(buffer: ?*[Name.max_len]u8, name: []const u8) ?Name {
        \\    const buf = buffer orelse return null;
        \\    const dest = buf[0..name.len];
        \\    @memcpy(dest, name);
        \\    return .{ .bytes = dest };
        \\}
        \\fn forward(options: Options, name: []const u8) u8 {
        \\    if (copy(options.buffer, name)) |out| {
        \\        if (out.bytes.len != 3) return 1;
        \\        return out.bytes[1];
        \\    }
        \\    return 0;
        \\}
    ;
    try tests.checkSource(&s, head ++
        \\export fn start() u8 {
        \\    var buf: [7]u8 = undefined;
        \\    if (forward(.{ .buffer = &buf }, "abc") != 'b' or buf[2] != 'c') return 1;
        \\    if (copy(null, "abc") != null) return 2;
        \\    return forward(.{}, "xyz");
        \\}
    , "start", 0);
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\export fn start() u8 { var buf: [6]u8 = undefined; _ = copy(&buf, "abc"); return 0; }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\export fn start() u8 { const buf = [7]u8{1,2,3,4,5,6,7}; _ = copy(&buf, "abc"); return 0; }
    , "start"));
}

test "fallible tagged unions carry named records through try" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Small = struct { port: u16 };
        \\const Large = struct { bytes: [4]u8, port: u16 };
        \\const Address = union(enum) { small: Small, large: Large };
        \\fn parse(port: u16) error{Bad}!Large {
        \\    if (port == 0) return error.Bad;
        \\    return .{ .bytes = .{ 1, 2, 3, 4 }, .port = port };
        \\}
        \\fn make(port: u16) error{Bad}!Address {
        \\    if (port == 1) return .{ .small = .{ .port = port } };
        \\    return .{ .large = try parse(port) };
        \\}
    ;
    try tests.checkSource(&s, types ++
        \\export fn start() u8 {
        \\    const large = make(40) catch return 1;
        \\    if (large != .large or large.large.port + large.large.bytes[1] != 42) return 2;
        \\    const small = make(1) catch return 3;
        \\    if (small != .small or small.small.port != 1) return 4;
        \\    _ = make(0) catch return 42;
        \\    return 5;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(types ++
        \\const Other = struct { port: u16 };
        \\fn wrong(v: Other) error{Bad}!Address { return .{ .small = v }; }
        \\export fn start() u8 { _ = wrong(.{ .port = 1 }) catch return 1; return 0; }
    , "start"));
}

test "optional reflected union tags compare with literals in either order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Address = union(enum) {
        \\    small: u16, large: u32,
        \\    pub const Family = @typeInfo(Address).@"union".tag_type.?;
        \\};
        \\const Options = struct { family: ?Address.Family = null };
    ;
    try tests.checkSource(&s, types ++
        \\fn read(o: Options) u8 {
        \\    if (o.family == .small) return 1;
        \\    if (.large == o.family) return 2;
        \\    if (o.family != null) return 3;
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    if (read(.{ .family = .small }) != 1 or read(.{ .family = .large }) != 2) return 1;
        \\    return read(.{});
        \\}
    , "start", 0);
    try testing.expectError(error.TypeMismatch, s.begin(types ++
        \\const Other = enum { small, large };
        \\fn wrong(o: Options, tag: Other) bool { return o.family == tag; }
        \\export fn start() u8 { return @intFromBool(wrong(.{}, .small)); }
    , "start"));
}

test "indirect calls return imported tagged unions through the success slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const operation =
        \\pub const Operation = union(enum) {
        \\    cancel, read: u64, flush,
        \\    pub const Result =
    ;
    const declared = "union(enum) { done, count: u64 };";
    const computed =
        \\    result: {
        \\        const info = @typeInfo(ResultShape).@"union";
        \\        break :result @Union(.auto, info.tag_type.?, info.field_names, info.field_types, &@splat(.{}));
        \\    };
    ;
    const callbacks =
        \\pub const Cancelable = error{Canceled};
        \\pub const Table = struct { operate: *const fn (?*anyopaque, Operation) Cancelable!Operation.Result };
        \\pub fn dispatch(table: *const Table, op: Operation) Cancelable!Operation.Result {
        \\    return table.operate(null, op);
        \\}
    ;
    const interface = "};pub const ResultShape = union(enum) { done, count: u64 };" ++ callbacks;
    const root =
        \\const api = @import("api.zig");
        \\const Output = api.Output;
        \\fn operate(_: ?*anyopaque, op: api.Operation) api.Cancelable!Output {
        \\    if (op == .cancel) return error.Canceled;
        \\    if (op == .flush) return .done;
        \\    return .{ .count = op.read + 7 };
        \\}
        \\export fn start() u8 {
        \\    const table = api.Table{ .operate = operate };
        \\    const r = api.dispatch(&table, .{ .read = 0x100000003 }) catch return 1;
        \\    const f = api.dispatch(&table, .flush) catch return 3;
        \\    if (r != .count or r.count != 0x10000000a) return 2;
        \\    if (f != .done) return 4;
        \\    _ = api.dispatch(&table, .cancel) catch return 42;
        \\    return 5;
        \\}
    ;
    const api = operation ++ declared ++ interface;
    const valid = api ++ "pub const Output = Operation.Result;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = valid },
    };
    const image = try s.compileFiles(&files, "start");
    defer s.gpa.free(image);
    try tests.checkImage(&files, "start", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    files[1].bytes = api ++ "pub const Output = ResultShape;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = operation ++ computed ++ interface ++ "pub const Output = Operation.Result;";
    try tests.checkFiles(&s, &files, "start", 42);
    const larger =
        \\pub const ResultShape = union(enum) { done, count: u64, pair: struct { usize, usize } };
    ;
    files[1].bytes = operation ++ computed ++ "};" ++ larger ++ callbacks ++ "pub const Output = Operation.Result;";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = operation ++ computed ++ interface ++ "pub const Output = ResultShape;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "an indirect operation can read a local slice but cannot publish it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\pub const Request = struct { data: []u8, id: usize };
        \\pub const Operation = union(enum) { read: Request, cancel };
        \\pub const Result = union(enum) { count: usize, done };
        \\pub const Cancelable = error{Canceled};
        \\pub const Table = struct { operate: *const fn (?*anyopaque, Operation) Cancelable!Result };
        \\pub fn dispatch(t: *const Table, op: Operation) Cancelable!Result {
        \\    return t.operate(null, op);
        \\}
    ;
    const head =
        \\const api = @import("operation.zig");
        \\fn operate(_: ?*anyopaque, op: api.Operation) api.Cancelable!api.Result {
        \\    if (op == .cancel) return error.Canceled;
    ;
    const tail =
        \\    return .{ .count = op.read.data.len + op.read.id };
        \\}
        \\export fn start() u8 {
        \\    const t: api.Table = .{ .operate = operate };
        \\    var data = [_]u8{ 2, 3, 4 };
        \\    const r = api.dispatch(&t, .{ .read = .{ .data = &data, .id = 39 } }) catch return 1;
        \\    if (r.count != 42) return 2;
        \\    _ = api.dispatch(&t, .cancel) catch return 42;
        \\    return 3;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ tail },
        .{ .path = "operation.zig", .bytes = api },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = "var saved: []u8 = undefined;" ++ head ++ "saved = op.read.data;" ++ tail;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "a reified callback result distinguishes inner errors from outer cancellation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "usize", "u8" }, .{ "0x100000007", "231" }) |int, success| {
        const api =
            \\pub const Op = union(enum) {
            \\    write: Write, other: Other,
            \\    pub const Write = struct { const Error = error{Short, Broken}; pub const Result = Error!
        ++ int ++ "; };" ++
            \\    pub const Other = struct { const Error = error{Closed}; pub const Result = struct { ?Error, usize }; };
            \\    pub const Result = result: {
            \\        const info = @typeInfo(Op).@"union";
            \\        var types: [info.field_names.len]type = undefined;
            \\        for (info.field_types, &types) |T, *ty| ty.* = T.Result;
            \\        break :result @Union(.auto, info.tag_type.?, info.field_names, &types, &@splat(.{}));
            \\    };
            \\};
            \\pub const Cancel = error{Canceled};
            \\pub const Table = struct { call: *const fn (u8) Cancel!Op.Result };
            \\pub fn dispatch(table: *const Table, x: u8) Cancel!Op.Result { return table.call(x); }
        ;
        const head =
            \\const api = @import("api.zig");
            \\const Output = api.Op.Result;
        ;
        const direct =
            \\fn call(x: u8) api.Cancel!Output {
            \\    if (x == 1) return .{ .write = error.Short };
            \\    if (x == 2) return .{ .write = error.Broken };
            \\    if (x == 3) return error.Canceled;
            \\    if (x == 4) return .{ .other = .{ error.Closed, 0x100000003 } };
            \\    return .{ .write =
        ++ " " ++ success ++ " };" ++
            \\}
        ;
        const caught =
            \\fn write(x: u8) error{Short, Canceled, Broken}!
        ++ int ++ " {" ++
            \\    if (x == 1) return error.Short;
            \\    if (x == 2) return error.Broken;
            \\    if (x == 3) return error.Canceled;
            \\    return
        ++ " " ++ success ++ ";" ++
            \\}
            \\fn call(x: u8) api.Cancel!Output {
            \\    if (x == 4) return .{ .other = .{ error.Closed, 0x100000003 } };
            \\    return .{ .write = write(x) catch |err| switch (err) {
            \\        error.Canceled => |e| return e,
            \\        else => |e| e,
            \\    } };
            \\}
        ;
        const tail =
            \\fn run(x: u8) error{Broken, Canceled, Short}!
        ++ int ++ " {" ++
            \\    const table = api.Table{ .call = call };
            \\    return (try api.dispatch(&table, x)).write;
            \\}
            \\fn check(x: u8) usize {
            \\    return run(x) catch |err| switch (err) { error.Broken => 11, error.Short => 13, error.Canceled => 17 };
            \\}
            \\fn projected(x: u8) usize {
            \\    const table = api.Table{ .call = call };
            \\    const result = api.dispatch(&table, x) catch return 17;
            \\    const n = result.write catch |err| {
            \\        if (err == error.Short) return 13;
            \\        return 11;
            \\    };
            \\    return n;
            \\}
            \\export fn projection() u8 {
            \\    if (projected(0) !=
        ++ " " ++ success ++ ") return 1;" ++
            \\    if (projected(1) != 13 or projected(2) != 11 or projected(3) != 17) return 2;
            \\    return 42;
            \\}
            \\export fn start() u8 {
            \\    if (check(0) !=
        ++ " " ++ success ++ ") return 1;" ++
            \\    if (check(1) != 13) return 2;
            \\    if (check(2) != 11) return 3;
            \\    if (check(3) != 17) return 4;
            \\    const table = api.Table{ .call = call };
            \\    const r = api.dispatch(&table, 4) catch return 5;
            \\    if (r != .other or r.other[1] != 0x100000003 or r.other[0].? != error.Closed) return 6;
            \\    return 42;
            \\}
        ;
        var files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = head ++ direct ++ tail },
            .{ .path = "api.zig", .bytes = api },
        };
        try tests.checkFiles(&s, &files, "start", 42);
        try tests.checkFiles(&s, &files, "projection", 42);
        files[0].bytes = head ++ caught ++ tail;
        try tests.checkFiles(&s, &files, "start", 42);
    }
}

test "a callback switch initializes the tagged success slot in each arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Op = union(enum) { read: usize, write: usize, invalid };
        \\const Result = union(enum) { count: usize, status: u8 };
        \\const Table = struct { call: *const fn (Op) error{Canceled}!Result };
        \\fn call(op: Op) error{Canceled}!Result {
        \\    return switch (op) {
        \\        .read => .{ .count = 0x100000003 },
        \\        .write => .{ .status = 42 },
        \\        .invalid => unreachable,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const table = Table{ .call = call };
        \\    const a = table.call(.{ .read = 1 }) catch return 1;
        \\    const b = table.call(.{ .write = 2 }) catch return 2;
        \\    if (a != .count or a.count != 0x100000003 or b != .status) return 3;
        \\    return b.status;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "indirect calls pass nullable contexts and nested records by value" {
    const head =
        \\const File = struct { handle: i32, flags: Flags };
        \\const Other = struct { handle: i32, flags: Flags };
        \\const Flags = struct { nonblocking: bool };
        \\const Io = struct { userdata: ?*anyopaque, vtable: *const Table };
        \\const Reader = struct { io: Io, file: File };
        \\const Table = struct { other: *const fn () u8, seek: *const fn (?*anyopaque, File, i64) error{Denied}!void };
        \\fn other() u8 { return 9; }
        \\fn go(r: *Reader, offset: i64) error{Denied}!void {
        \\    const io = r.io;
        \\    return io.vtable.seek(io.userdata, r.file, offset);
        \\}
        \\export fn start() u8 {
        \\    var r: Reader = .{ .io = .{ .userdata = null, .vtable = &.{ .other = other, .seek = seek } }, .file = .{ .handle = 31, .flags = .{ .nonblocking = true } } };
        \\    go(&r, -7) catch return 1;
        \\    go(&r, 7) catch return 42;
        \\    return 2;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++
        \\fn seek(ctx: ?*anyopaque, f: File, n: i64) error{Denied}!void {
        \\    _ = ctx;
        \\    if (f.handle != 31 or !f.flags.nonblocking or n != -7) return error.Denied;
        \\}
    , "start", 42);
    inline for (.{
        "fn seek(_: *anyopaque, _: File, _: i64) error{Denied}!void {}",
        "fn seek(_: ?*anyopaque, _: Other, _: i64) error{Denied}!void {}",
        "fn seek(_: ?*anyopaque, _: File, _: u64) error{Denied}!void {}",
        "fn seek(_: ?*anyopaque, _: File, _: i64) error{Closed}!void {}",
    }) |bad| try testing.expectError(error.TypeMismatch, s.begin(head ++ bad, "start"));
}

test "imported async table checks qualified alignment aliases across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const mem = "pub const Alignment = enum(u6) { one, two, four, _ };";
    const impl =
        \\const lib = @import("lib.zig");
        \\const Alignment = lib.mem.Alignment;
        \\pub fn submit(a: Alignment, b: Alignment, read: *const fn (Input) u8) u8 {
        \\    return if (a == .four and b == .two) read(.four) else 0;
        \\}
    ;
    const valid = impl ++ "const Input = Alignment;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn read(a: lib.mem.Alignment) u8 { return if (a == .four) 42 else 1; }
        \\export fn run() u8 {
        \\    const t = @import("table.zig").Table{ .async = @import("impl.zig").submit };
        \\    return t.async(.four, .two, read);
        \\}
        },
        .{ .path = "table.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\pub const Table = struct {
        \\    async: *const fn (lib.mem.Alignment, lib.mem.Alignment, *const fn (lib.mem.Alignment) u8) u8,
        \\};
        },
        .{ .path = "impl.zig", .bytes = valid },
        .{ .path = "lib.zig", .bytes = "pub const mem = @import(\"mem.zig\");" },
        .{ .path = "mem.zig", .bytes = mem },
        .{ .path = "other.zig", .bytes = mem },
    };
    try tests.checkFiles(&s, &files, "run", 42);
    files[2].bytes = impl ++ "const Input = @import(\"other.zig\").Alignment;";
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.TypeMismatch, fresh.beginFiles(&files, "run"));
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "run"));
    files[2].bytes = valid;
    try tests.checkFiles(&s, &files, "run", 42);
}

test "callback erases slice pointers without accessing an empty input" {
    const source =
        \\fn submit(in: []const u8, out: []u8, start: *const fn (*const anyopaque, *anyopaque) void) void {
        \\    start(in.ptr, out.ptr);
        \\}
        \\fn put(_: *const anyopaque, dst: *anyopaque) void {
        \\    const p: *u8 = @ptrCast(dst);
        \\    p.* = 9;
        \\}
        \\fn add(src: *const anyopaque, dst: *anyopaque) void {
        \\    const x: *const u8 = @ptrCast(src);
        \\    const y: *u8 = @ptrCast(dst);
        \\    y.* = y.* + x.*;
        \\}
        \\export fn run() u8 {
        \\    var out = [_]u8{0};
        \\    submit("", &out, put);
        \\    submit("!", &out, add);
        \\    return out[0];
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source, "run", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn write(_: *anyopaque) void {}
        \\fn submit(in: []const u8) void { write(in.ptr); }
        \\export fn run() u8 { submit(""); return 0; }
    , "run"));
}

test "runtime table passes a nested callback after two slices and returns an optional opaque pointer" {
    const source =
        \\const Alignment = enum(u6) { one, two, four, _ };
        \\const Other = enum(u6) { one, two, four, _ };
        \\const Future = opaque {};
        \\const Task = opaque {};
        \\const Box = struct { n: u8 };
        \\fn submit(user: ?*anyopaque, out: []u8, a: Alignment, in: []const u8, b: Alignment, start: *const fn (*const anyopaque, *anyopaque) void) ?*Future {
        \\    const src = Box{ .n = in[1] };
        \\    var dst = Box{ .n = 0 };
        \\    if (user == null and a == .four and b == .two) start(&src, &dst);
        \\    out[0] = dst.n;
        \\    return null;
        \\}
        \\fn copy(src: *const anyopaque, dst: *anyopaque) void {
        \\    const x: *const Box = @ptrCast(@alignCast(src));
        \\    const y: *Box = @ptrCast(@alignCast(dst));
        \\    y.n = x.n;
        \\}
        \\export fn run() u8 {
        \\    const table = Table{ .async = submit };
        \\    var out = [_]u8{0};
        \\    if (table.async(null, &out, .four, "A*", .two, copy) != null) return 1;
        \\    return out[0];
        \\}
        \\const Table = struct { async: *const fn (?*anyopaque,
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const args = "[]u8, Alignment, []const u8, Alignment, ";
    const cb = "*const fn (*const anyopaque, *anyopaque) void) ";
    try tests.checkSource(&s, source ++ args ++ cb ++ "?*Future };", "run", 42);
    inline for (.{
        args ++ cb ++ "?*Task",
        args ++ "*const fn (*anyopaque, *anyopaque) void) ?*Future",
        args ++ "*const fn (*const anyopaque, *anyopaque) u8) ?*Future",
        "[]u8, Other, []const u8, Alignment, " ++ cb ++ "?*Future",
        "[]const u8, Alignment, []const u8, Alignment, " ++ cb ++ "?*Future",
    }) |bad| try testing.expectError(error.TypeMismatch, s.begin(source ++ bad ++ " };", "run"));
}

test "a local callback can fail before producing a pointer to its parent" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn run() u8 {
        \\    const S = struct {
        \\        const Foo = struct { fun: *const fn (i32) anyerror!*Foo };
        \\        const Err = error{Bad};
        \\        fn bar(_: i32) anyerror!*Foo { return Err.Bad; }
        \\        fn invoke() u8 {
        \\            var x = Foo{ .fun = @This().bar };
        \\            _ = x.fun(1) catch return 42;
        \\            return 1;
        \\        }
        \\    };
        \\    return S.invoke();
        \\}
    , "run", 42);
}

test "an indirect pointer result passes the error identity or the pointer to anytype" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn check(n: u8) error{First}!void {
        \\    if (n == 1) return error.First;
        \\}
        \\fn read(result: anytype) u8 {
        \\    if (result) |p| {
        \\        return p.*;
        \\    } else |err| {
        \\        if (err == error.First) return 5;
        \\        if (err == error.Second) return 7;
        \\        return 0;
        \\    }
        \\}
        \\fn invoke(f: *const fn (*u8, u8) anyerror!*u8) u8 {
        \\    var x: u8 = 30;
        \\    if (read(f(&x, 1)) != 5) return 1;
        \\    if (read(f(&x, 2)) != 7) return 2;
        \\    return read(f(&x, 0));
        \\}
        \\export fn run() u8 { return invoke(get); }
        \\fn get(x: *u8, n: u8)
    ;
    const body =
        \\!*u8 {
        \\    try check(n);
        \\    if (n == 2) return error.Second;
        \\    return x;
        \\}
    ;
    try tests.checkSource(&s, source ++ " anyerror" ++ body, "run", 30);
    try tests.checkSource(&s, source ++ body, "run", 30);
}

test "a callback returns its parent address without needing the parent layout in its result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Foo = struct { fun: *const fn (*Foo) error{Bad}!*Foo };
        \\fn bar(x: *Foo) error{Bad}!*Foo { return x; }
        \\export fn run() u8 {
        \\    var x = Foo{ .fun = bar };
        \\    const result = x.fun(&x) catch return 1;
        \\    return if (@intFromPtr(result) == @intFromPtr(&x)) 42 else 2;
        \\}
    , "run", 42);
}

test "nested fallible pointers keep their method receiver identity" {
    const head =
        \\const E = error{Busy};
        \\const Outer = struct {
        \\    inner: Inner,
        \\    const Inner = struct {
        \\        n: u8,
    ;
    const open = "fn open(p: *Inner) E!*Inner { return p; }";
    const read = "fn read(p: *const Inner) u8 { return p.n; }";
    const tail =
        \\    };
        \\};
        \\export fn run() u8 {
        \\    var outer = Outer{ .inner = .{ .n = 42 } };
        \\    const p = Outer.Inner.open(&outer.inner) catch return 1;
        \\    return p.read();
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ open ++ read ++ tail, "run", 42);
    try testing.expectError(error.Lowering, s.begin(head ++ "const Inner = struct { n: u8 };" ++ open ++ read ++ tail, "run"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ open ++ "fn read(p: *const Other) u8 { return p.n; }" ++ tail ++ "const Other = struct { n: u8 };", "run"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn open(p: *Inner) E!*const Inner { return p; }" ++ "fn read(p: *Inner) u8 { return p.n; }" ++ tail, "run"));

    // No enclosing field has demanded Inner's layout before the call.
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    const Inner = struct {
        \\        fn open() error{Busy}!*Inner { return error.Busy; }
        \\        fn close(_: *Inner) void {}
        \\    };
        \\};
        \\export fn run() u8 {
        \\    const p = Outer.Inner.open() catch return 17;
        \\    p.close();
        \\    return 1;
        \\}
    , "run", 17);
}

test "a nested callback preserves both the error status and the opaque result address" {
    const source =
        \\const Alignment = enum(u6) { one, two, four, _ };
        \\const E = error{ Busy, Bad };
        \\const Future = opaque {};
        \\const Task = opaque {};
        \\const Box = struct { n: u8 };
        \\fn submit(user: ?*anyopaque, n: usize, a: Alignment, in: []const u8, b: Alignment, start: *const fn (*const anyopaque, *anyopaque) void) E!*Future {
        \\    const src = Box{ .n = in[1] };
        \\    var dst = Box{ .n = 0 };
        \\    if (user == null and n == 7 and a == .four and b == .two) start(&src, &dst);
        \\    if (dst.n == 33) return @ptrFromInt(0x1234_5678_9abc_def1);
        \\    if (dst.n == 42) return error.Busy;
        \\    return error.Bad;
        \\}
        \\fn copy(src: *const anyopaque, dst: *anyopaque) void {
        \\    const x: *const Box = @ptrCast(@alignCast(src));
        \\    const y: *Box = @ptrCast(@alignCast(dst));
        \\    y.n = x.n;
        \\}
        \\export fn run() u8 {
        \\    const table = Table{ .concurrent = submit };
        \\    const pending = table.concurrent(null, 7, .four, "A!", .two, copy);
        \\    const first = pending catch return 3;
        \\    if (@intFromPtr(first) != 0x1234_5678_9abc_def1) return 5;
        \\    _ = table.concurrent(null, 7, .four, "A*", .two, copy) catch |err| return if (err == error.Busy) 42 else 2;
        \\    return 1;
        \\}
        \\const Table = struct { concurrent: *const fn (?*anyopaque, usize, Alignment, []const u8, Alignment, *const fn (*const anyopaque, *anyopaque) void)
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ " E!*Future };", "run", 42);
    inline for (.{ "E!*Task", "error{Bad}!*Future", "?*Future", "E!*u8" }) |bad|
        try testing.expectError(error.TypeMismatch, s.begin(source ++ " " ++ bad ++ " };", "run"));
}

test "expanded fallible handle checks the callback result against local storage" {
    const source =
        \\const Handle = opaque {};
        \\const E = error{Busy, Broken};
        \\const Box = struct { handle: ?*Handle };
        \\const Table = struct { open: *const fn ([]const u8) E!*Handle };
        \\fn Id(comptime T: type) type { return T; }
        \\fn create(t: Table, comptime T: type, n: Id(T)) E!Box {
        \\    var data = [_]u8{n};
        \\    _ = &data;
        \\    var box: Box = undefined;
        \\    box.handle = try t.open(&data);
        \\    return box;
        \\}
        \\export fn run() u8 {
        \\    const t = Table{ .open = open };
        \\    const a = create(t, u8, 1) catch return 2;
        \\    if (@intFromPtr(a.handle.?) != 4096) return 3;
        \\    _ = create(t, u8, 0) catch |e| return if (e == error.Busy) 42 else 4;
        \\    return 5;
        \\}
        \\fn open(data: []const u8) E!*Handle {
        \\    if (data[0] == 0) return error.Busy;
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ " return @ptrFromInt(4096); }", "run", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ " return @ptrCast(@constCast(&data[0])); }", "run"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ " return error.Other; }", "run"));
}

test "projected table entries resolve imported value and error types only on use" {
    const table =
        \\const File = @import("file.zig");
        \\userdata: ?*anyopaque, ops: *const Table,
        \\const Table = struct {
        \\    unused: *const fn (fn () void) void,
        \\    seek: *const fn (?*anyopaque, File, i64) File.Failure!void,
        \\};
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("reader.zig");
        \\const Ops = struct { run: *const fn (*R, i64) u8 = run };
        \\fn ops() Ops { return .{}; }
        \\fn run(r: *R, offset: i64) u8 {
        \\    const io = r.io;
        \\    if (io.ops.seek(io.userdata, r.file, offset)) |_| { return 0; } else |err| { return if (err == error.Denied) 1 else 2; }
        \\}
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
        },
        .{ .path = "reader.zig", .bytes = "io: @import(\"io.zig\"), file: @import(\"file.zig\")," },
        .{ .path = "io.zig", .bytes = table },
        .{ .path = "file.zig", .bytes = "handle: @import(\"types.zig\").Handle, pub const Failure = error{Denied, Closed};" },
        .{ .path = "types.zig", .bytes = "pub const Handle = i32;" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 37);
    files[4].bytes = "pub const Handle = i64;";
    try tests.checkFiles(&s, &files, "start", 37);
    files[2].bytes = "userdata: ?*anyopaque, ops: *const Table, const Table = struct { seek: *const fn (*anyopaque, @import(\"file.zig\"), i64) error{Denied, Closed}!void };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "file records can point back to themselves and each other across edits" {
    const reader =
        \\const Reader = @This();
        \\const Writer = @import("Writer.zig");
        \\const VTable = struct { stream: *const fn(*Reader, *Writer) usize };
        \\vtable: *const VTable,
        \\next: *const @This(),
        \\out: *Writer,
        \\pos: usize,
        \\pub fn run() usize {
        \\    var r: Reader = undefined;
        \\    r.pos = 7;
        \\    return Writer.send(&r) + @sizeOf(Reader);
        \\}
        \\pub fn finish(w: *const Writer) usize { return w.end; }
    ;
    const writer =
        \\in: *const Reader,
        \\end: usize,
        \\const Writer = @This();
        \\const Reader = @import("Reader.zig");
        \\pub fn send(r: *Reader) usize {
        \\    var w: Writer = undefined;
        \\    w.end = r.pos * 3;
        \\    return Reader.finish(&w) + @sizeOf(Writer);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "export fn start() usize { return @import(\"Reader.zig\").run(); }" },
        .{ .path = "Reader.zig", .bytes = reader },
        .{ .path = "Writer.zig", .bytes = writer },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 69);
    files[2].bytes = "pad: usize,\n" ++ writer;
    try tests.checkFiles(&s, &files, "start", 77);
    try tests.checkFiles(&s, &files, "start", 77);
    try testing.expectEqual(4, s.committed.?.reused);
}

test "file records can project a pointer through the declaring file's alias" {
    const root =
        \\const Reader = @import("Reader.zig");
        \\const Buffer = @import("Buffer.zig");
        \\fn read(b: *const Buffer.State) usize { return b.pos; }
        \\export fn start() usize { return read(Reader.init().buffer); }
    ;
    const reader =
        \\const Reader = @This();
        \\buffer: *const Target.State,
        \\pub fn init() Reader { return .{ .buffer = &.{ .pos = 19 } }; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "Reader.zig", .bytes = "const Target = @import(\"Buffer.zig\");" ++ reader },
        .{ .path = "Buffer.zig", .bytes = "pub const State = struct { pos: usize };" },
        .{ .path = "Other.zig", .bytes = "pub const State = struct { pos: usize };" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 19);
    files[1].bytes = "const Target = @import(\"Other.zig\");" ++ reader;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "file records cannot contain a by-value cycle" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.UnsupportedSignature, s.beginFiles(&.{
        .{ .path = "root.zig", .bytes = "export fn start() usize { return @import(\"Reader.zig\").size(); }" },
        .{ .path = "Reader.zig", .bytes = "const Reader = @This(); out: @import(\"Writer.zig\"), pub fn size() usize { return @sizeOf(Reader); }" },
        .{ .path = "Writer.zig", .bytes = "in: @import(\"Reader.zig\")," },
    }, "start"));
}

test "by-value file records forward inline calls through the imported table" {
    const handle =
        \\const Handle = @This();
        \\const Ops = struct { apply: *const fn (u8, u8) u8 };
        \\ops: *const Ops,
        \\base: u8,
        \\pub inline fn run(h: Handle, x: u8) u8 { return h.ops.apply(h.base, x); }
    ;
    const root =
        \\const Handle = @import("Handle.zig");
        \\fn sub(x: u8, y: u8) u8 { return x - y; }
        \\fn forward(h: Handle) u8 { return h.run(5); }
        \\export fn start() u8 { return forward(.{ .ops = &.{ .apply = sub }, .base = 23 }); }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "Handle.zig", .bytes = handle },
    }, "start", 18);
}

test "named constant tables keep one symbol and rebind slots across failed edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\const T = struct { f: *const fn(u8) u8, g: *const fn(u8) u8, n: u8 };
        \\const R = struct { ops: *const T };
        \\fn make() R { return .{ .ops = &ops }; }
        \\export fn start() u8 {
        \\    const a = make();
        \\    const b = R{ .ops = &ops };
        \\    return a.ops.g(b.ops.f(a.ops.n));
        \\}
    ;
    const first = "const ops: T = .{ .g = mul, .n = 5, .f = add };";
    const swapped = "const ops: T = .{ .g = add, .n = 5, .f = mul };";
    const add = "fn add(x: u8) u8 { return x + 2; }";
    const mul = "fn mul(x: u8) u8 { return x * 3; }";
    const changed = "fn mul(x: u8) u8 { return x * 4; }";
    const edits = [_]struct { [:0]const u8, u8, usize, []const u8, []const u8 }{
        .{ caller ++ first ++ add ++ mul, 21, 0, "root.zig:add", "root.zig:mul" },
        .{ mul ++ add ++ first ++ caller, 21, 4, "root.zig:add", "root.zig:mul" },
        .{ caller ++ swapped ++ add ++ mul, 17, 2, "root.zig:mul", "root.zig:add" },
        .{ caller ++ swapped ++ add ++ changed, 22, 3, "root.zig:mul", "root.zig:add" },
    };
    for (edits, 0..) |edit, i| {
        const image = try s.compile(edit[0], "start");
        defer testing.allocator.free(image);
        try tests.checkImage(&.{.{ .path = "root.zig", .bytes = edit[0] }}, "start", edit[1], image);
        if (tests.native) try tests.execute(image, .{ .exited = edit[1] });
        const snapshot = s.committed.?;
        try testing.expectEqual(edit[2], snapshot.reused);
        try testing.expectEqual(1, snapshot.data.count());
        const slots = snapshot.data.get("root.zig:ops").?.pointers;
        try testing.expectEqual(2, slots.len);
        try testing.expectEqualStrings(edit[3], slots[0].target);
        try testing.expectEqualStrings(edit[4], slots[1].target);
        if (i != 2) continue;
        try testing.expectError(error.MissingMember, s.begin(caller ++ "const ops: T = .{ .g = add, .n = 5 };" ++ add ++ mul, "start"));
        try testing.expectError(error.TypeMismatch, s.begin(caller ++ swapped ++ add ++ "fn mul(_: i8) u8 { return 1; }", "start"));
        try testing.expectError(error.ComptimeError, s.begin(caller ++ swapped ++ add ++ "fn mul(_: u8) u8 { @compileError(\"broken\"); }", "start"));
        try testing.expectEqual(snapshot.data.values().ptr, s.committed.?.data.values().ptr);
    }
    const direct =
        \\const T = struct { f: *const fn(u8) u8 = add, g: *const fn(u8) u8 };
        \\const ops = T{ .g = mul };
        \\export fn start() u8 { return ops.g(ops.f(5)); }
    ;
    try tests.checkSource(&s, direct ++ add ++ mul, "start", 21);
    try tests.checkSource(&s, mul ++ add ++ direct, "start", 21);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "inline target switch rebinds the selected table callback across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const builtin = @import("builtin");
        \\const T = struct { call: *const fn(u8) u8 };
        \\const R = struct { ops: *const T };
        \\fn make() R { return .{ .ops = &.{ .call = switch (os) { .windows => wrong, else => selected } } }; }
        \\fn wrong(_: i8) u8 { return 0; }
        \\fn add(x: u8) u8 { return x + 2; }
        \\fn mul(x: u8) u8 { return x * 3; }
        \\export fn start() u8 { return make().ops.call(5); }
    ;
    const linux = source ++ "const os = builtin.os.tag;";
    try tests.checkSource(&s, linux ++ "const selected = add;", "start", 7);
    try testing.expectError(error.UnsupportedExpression, s.begin(source ++ "const os = builtin.cpu.arch; const selected = add;", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(linux ++ "const selected = wrong;", "start"));
    try tests.checkSource(&s, linux ++ "const selected = mul;", "start", 15);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "constant record pointers relocate projected callbacks on fresh and replay" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types = "const R = struct { ops: *const T }; const T = struct { call: *const fn(u8) u8 = one };";
    const caller =
        \\fn make() R { return .{ .ops = &.{ .call = two } }; }
        \\fn defaults() R { return .{ .ops = &.{} }; }
        \\export fn start() u8 {
        \\    const a = defaults().ops;
        \\    const b = make();
        \\    return b.ops.call(a.call(5));
        \\}
    ;
    const one = "fn one(x: u8) u8 { return x + 2; }";
    const two = "fn two(x: u8) u8 { return x * 3; }";
    try tests.checkSource(&s, types ++ caller ++ one ++ two, "start", 21);
    try tests.checkSource(&s, two ++ one ++ caller ++ types, "start", 21);
    try testing.expectEqual(5, s.committed.?.reused);
    try testing.expectError(error.Lowering, s.begin(one ++ types ++ caller, "start"));
    try testing.expectError(error.Lowering, s.begin(two ++ types ++ caller, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(one ++ types ++ caller ++ "fn two(_: i8) u8 { return 1; }", "start"));
    try tests.checkSource(&s, one ++ types ++ caller ++ "fn two(x: u8) u8 { return x * 4; }", "start", 28);
    try testing.expectEqual(4, s.committed.?.reused);
    const changed = "const T = struct { call: *const fn(u8) u8 = two }; const R = struct { ops: *const T };";
    try tests.checkSource(&s, changed ++ caller ++ two, "start", 45);
    try testing.expectEqual(4, s.committed.?.units.count());
    try tests.checkSource(&s, two ++ changed ++ caller, "start", 45);
    try testing.expectEqual(4, s.committed.?.reused);
}

test "overridden callback defaults demand bodies without replacing table slots on replay" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const T = struct { cb: *const fn(u8) u8 = ";
    const caller =
        \\ };
        \\const R = struct { ops: *const T };
        \\fn chosen(x: u8) u8 { return x + 4; }
        \\export fn start() u8 {
        \\    const r = R{ .ops = &.{ .cb = chosen } };
        \\    return r.ops.cb(5);
        \\}
    ;
    const source = head ++ "fallback" ++ caller;
    const valid = "fn fallback(x: u8) u8 { return x * 3; }";
    const invalid = "fn fallback(_: u8) u8 { @compileError(\"bad body\"); }";
    try tests.checkSource(&s, source ++ valid, "start", 9);
    try testing.expectEqual(3, s.committed.?.units.count());
    try testing.expectError(error.ComptimeError, s.begin(source ++ invalid, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn fallback(_: i8) u8 { return 7; }", "start"));
    try tests.checkSource(&s, source ++ "fn fallback(x: u8) u8 { return x * 2; }", "start", 9);
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkSource(&s, head ++ "chosen" ++ caller ++ invalid, "start", 9);
    try testing.expectEqual(2, s.committed.?.units.count());
}

test "layout queries demand callback defaults even when a scalar keeps the same size" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const record = "const T = struct { cb: *const fn(u8) u8 = fallback };";
    const invalid = "fn fallback(_: u8) u8 { @compileError(\"bad body\"); }";
    const caller = "export fn start() u8 { return size; }";
    const layout = record ++ caller ++ "const size = @sizeOf(T);";
    const literal = record ++ caller ++ "const size = 8;" ++ invalid;
    try tests.checkSource(&s, literal, "start", 8);
    try testing.expectError(error.ComptimeError, s.begin(layout ++ invalid, "start"));
    try tests.checkSource(&s, layout ++ "fn fallback(x: u8) u8 { return x; }", "start", 8);
    try tests.checkSource(&s, literal, "start", 8);
    try testing.expectError(error.ComptimeError, s.begin(record ++ invalid ++ "export fn start() u8 { return @sizeOf(T); }", "start"));
}

test "factory value parameters distinguish captured unions with the same layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const A = union(enum) { first: u8, other: u8 };
        \\const B = union(enum) { other: u8, second: u8 };
        \\fn Queue(Elem: type) type {
        \\    return struct {
        \\        id: u8,
        \\        pub fn putOne(q: *@This(), item: Elem) void { q.id = item.other; }
        \\    };
        \\}
        \\const Table = struct { a: *const fn (*Queue(A)) void, b: *const fn (*Queue(B)) void };
        \\fn left(q: *Queue(A)) void { q.putOne(.{ .other = 7 }); }
        \\fn right(q: *Queue(B)) void { const value =
    ;
    const tail =
        \\{ .other = 9 }; q.putOne(value); }
        \\export fn start() u8 { const table = Table{ .a = left, .b = right }; _ = table; return 37; }
    ;
    try tests.checkSource(&s, head ++ " B" ++ tail, "start", 37);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " A" ++ tail, "start"));
}

test "a captured union value resolves nested payloads in the declaring file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const host =
        \\const Inner = @import("inner.zig").Inner;
        \\const Host = @This();
        \\bytes: []const u8,
        \\pub const Result = union(enum) { address: Inner, name: Host };
    ;
    const root =
        \\const Host = @import("host.zig");
        \\fn Queue(Elem: type) type {
        \\    return struct {
        \\        id: u8,
        \\        pub fn putOne(q: *@This(), item: Elem) void { q.id = item.address.err; }
        \\    };
        \\}
        \\const Table = struct { cb: *const fn (*Queue(Host.Result)) void };
        \\fn inner() error{Bad}!Inner { return .{ .err = 2 }; }
        \\fn lookup(q: *Queue(Host.Result)) void {
        \\    const addr = inner() catch return;
        \\    q.putOne(.{ .address = addr });
        \\}
        \\export fn start() u8 { const table = Table{ .cb = lookup }; _ = table; return 37; }
        \\const Inner = @import("inner.zig").
    ;
    inline for (.{ "Inner", "Other" }) |name| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root ++ name ++ ";" },
            .{ .path = "host.zig", .bytes = host },
            .{ .path = "inner.zig", .bytes = "pub const Inner = union(enum) { ok: u32, err: u8 }; pub const Other = union(enum) { ok: u32, err: u8 };" },
        };
        if (comptime std.mem.eql(u8, name, "Inner")) {
            try tests.checkFiles(&s, &files, "start", 37);
        } else {
            try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
        }
    }
}

test "factory methods forward slices of the same captured tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Inner = union(enum) { ok: u32, err: u8 };
        \\const Other = union(enum) { ok: u32, err: u8 };
        \\const Name = struct { bytes: []const u8 };
        \\const Result = union(enum) { address: Inner, name: Name };
        \\fn Queue(T: type) type {
        \\    return struct {
        \\        id: u8,
        \\        pub fn putAll(q: *@This(), items: []const T) void { q.put(items); }
        \\        pub fn put(q: *@This(), items: []const T) void {
        \\            q.id = items[0].address.err + items[1].name.bytes[1];
        \\        }
        \\    };
        \\}
        \\const Alias = Result;
        \\const Table = struct { cb: *const fn (*Queue(Result)) void };
        \\fn inner() error{Bad}!
    ;
    const tail =
        \\ { return .{ .err = 2 }; }
        \\fn name() ?Name { return .{ .bytes = "ab" }; }
        \\fn lookup(q: *Queue(Alias)) void {
        \\    const addr = inner() catch return;
        \\    if (name()) |n| q.putAll(&.{ .{ .address = addr }, .{ .name = n } });
        \\}
        \\export fn start() u8 { const table = Table{ .cb = lookup }; _ = table; return 37; }
    ;
    try tests.checkSource(&s, head ++ "Inner" ++ tail, "start", 37);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
}

test "deferred methods resolve the callback parameter's factory specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\pub const Host = struct { pub const Result = union(enum) { ok: u32, err: u8 }; };
        \\pub fn Queue(T: type) type {
        \\    return struct {
        \\        id: u8,
        \\        pub const Item = T;
        \\        pub fn close(q: *@This(), x: u8) void { q.id = x; }
        \\    };
        \\}
    ;
    inline for (.{ "", "const " }) |qualifier| {
        const root = "const api = @import(\"api.zig\"); fn lookup(q: *" ++ qualifier ++
            \\api.Queue(api.Host.Result)) void { defer q.close(42); }
            \\export fn start() u8 { const table = api.Table{ .cb = lookup }; _ = table; return 37; }
        ;
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "api.zig", .bytes = api ++ "pub const Table = struct { cb: *const fn (*" ++ qualifier ++ "Queue(Host.Result)) void };" },
        };
        if (qualifier.len == 0) {
            try tests.checkFiles(&s, &files, "start", 37);
        } else {
            try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
        }
    }
}

test "callback pointees distinguish generic records without laying out their fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\fn lookup(_: *api.Queue(api.Host.Result)) u8 { return 37; }
        \\export fn start() u8 {
        \\    const table = api.Table{ .cb = lookup };
        \\    _ = table;
        \\    return 37;
        \\}
    ;
    const host =
        \\pub const Host = struct {
        \\    pub const Result = union(enum) { ok: u32, err: u8 };
        \\    pub const Other = union(enum) { ok: u32, err: u8 };
        \\};
    ;
    const api = host ++ "\n" ++
        \\pub fn Queue(T: type) type { return struct { item: T, next: ?*@This() }; }
        \\pub fn Stack(T: type) type { return struct { item: T, next: ?*@This() }; }
        \\pub const Table = struct { cb: *const fn (*
    ;
    const tail = ") u8 };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = api ++ "Queue(Host.Result)" ++ tail },
        .{ .path = "other.zig", .bytes = host },
    };
    try tests.checkFiles(&s, &files, "start", 37);
    files[1].bytes = api ++ "Queue(Host.Other)" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    // Same ZIR index, different defining file.
    files[1].bytes = api ++ "Queue(@import(\"other.zig\").Host.Result)" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = api ++ "Stack(Host.Result)" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = api ++ "Queue(Host.Result)" ++ tail;
    try tests.checkFiles(&s, &files, "start", 37);
}

test "record callbacks retain their signatures and rebind default targets" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const functions =
        \\fn add(x: u8) u8 { return x +% 7; }
        \\fn triple(x: u8) u8 { return x *% 3; }
        \\fn wrong(x: i8) u8 { return @bitCast(x); }
    ;
    const head = functions ++ "\nconst R = struct { n: u8, cb: *const fn (";
    const body =
        \\ };
        \\export fn start() u8 {
        \\    const a = R{ .n = 11 };
        \\    const b = R{ .n = 2, .cb = &triple };
        \\    const op = b.cb;
        \\    return op(a.cb(a.n)) + b.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ "u8) u8 = add" ++ body, "start", 56);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "i8) u8 = add" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "u8) i8 = add" ++ body, "start"));
    try tests.checkSource(&s, head ++ "u8) u8 = &triple" ++ body, "start", 101);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "i8) u8 = wrong" ++ body, "start"));
    const override = " }; export fn start() u8 { const r = R{ .n = 3, .cb = add }; return r.cb(r.n); }";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "u8) u8 = wrong" ++ override, "start"));
    try tests.checkSource(&s, head ++ "u8) u8" ++ override, "start", 10);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "i8) u8" ++ override, "start"));
}

test "record callbacks forward loaded pointers and snapshot before reassignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn add(x: u8) u8 { return x +% 7; }
        \\fn triple(x: u8) u8 { return x *% 3; }
        \\fn apply(cb: *const fn (u8) u8, n: u8) u8 { return cb(n); }
        \\export fn start() u8 {
        \\    const R = struct { cb: *const fn (u8) u8 = add };
        \\    var r = R{};
        \\    const before: *const fn (u8) u8 = r.cb;
        \\    r.cb = triple;
        \\    return apply(r.cb, before(5));
        \\}
    ;
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 36 });
}

test "record copies keep slice callback identity across pointer writes and edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix =
        \\const Ops = struct { get: *const fn () []const u8 };
        \\fn first() []const u8 { return "A"; }
        \\fn replace(p: *Ops) void { p.get = second; }
        \\export fn start() u8 {
        \\    var ops = Ops{ .get = first };
        \\    const copy = ops;
        \\    const saved = ops.get;
        \\    replace(&ops);
        \\    if (copy.get != saved or ops.get == saved) return 0;
        \\    return copy.get()[0] + ops.get()[1] + @as(u8, @intCast(saved().len));
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "fn second() []const u8 { return \"BC\"; }", "start", 133);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "fn second() []const u16 { return &.{}; }", "start"));
    try tests.checkSource(&s, prefix ++ "fn second() []const u8 { return \"DE\"; }", "start", 135);
}

test "slice callback results borrow the receiver's storage through a copied table" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix =
        \\const Buffer = struct { bytes: [3]u8 };
        \\const Ops = struct { view: *const fn (*Buffer) []u8 };
        \\fn tail(b: *Buffer) []u8 { return b.bytes[1..]; }
        \\fn read(ops: Ops, b: *Buffer) []u8 {
    ;
    const body =
        \\}
        \\export fn start() u8 {
        \\    var b = Buffer{ .bytes = .{ 1, 2, 3 } };
        \\    const view = read(.{ .view = tail }, &b);
        \\    view[1] = 42;
        \\    return b.bytes[1] + b.bytes[2];
        \\}
    ;
    const local = prefix ++ "var copy = b.*; const tmp = ops.view(&copy);";
    try tests.checkSource(&s, local ++ "tmp[0] = 9; return ops.view(b);" ++ body, "start", 44);
    try testing.expectError(error.UnsupportedBody, s.begin(local ++ "return tmp;" ++ body, "start"));
}

test "named record results through a runtime table preserve the payload and its declaration" {
    const root =
        \\const Dir = @import("dir.zig");
        \\const Ops = struct {
        \\    open: *const fn (u8) Dir.OpenError!Dir,
        \\    stat: *const fn (u8) Dir.StatError!Dir.Stat,
        \\    plain: *const fn (u8) Dir.Stat,
        \\};
        \\fn probe(ops: *const Ops, n: u8) u8 {
        \\    const d = ops.open(n) catch return 3;
        \\    const st = ops.stat(d.handle) catch return 11;
        \\    const extra = ops.plain(st.first);
        \\    return st.last + extra.first;
        \\}
        \\export fn start() u8 {
        \\    const ops = Ops{ .open = Dir.open, .stat = Dir.stat, .plain = Dir.plain };
        \\    return probe(&ops, 0) + probe(&ops, 1) + probe(&ops, 5);
        \\}
    ;
    const dir =
        \\handle: u8,
        \\const Dir = @This();
        \\pub const OpenError = error{Denied, Missing};
        \\pub const StatError = error{Missing};
        \\pub const Stat = struct { first: u8, last: u8 };
        \\pub const Other = struct { first: u8, last: u8 };
        \\pub fn open(n: u8) error{Denied}!Dir {
        \\    if (n == 0) return error.Denied;
        \\    return .{ .handle = n + 2 };
        \\}
        \\pub fn plain(n: u8) Stat { return .{ .first = n + 4, .last = 99 }; }
    ++ "\npub fn stat(n: u8) ";
    const body =
        \\ {
        \\    if (n == 3) return error.Missing;
        \\    return .{ .first = n, .last = n * 3 };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "dir.zig", .bytes = dir ++ "StatError!Stat" ++ body },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compileFiles(&files, "start");
    defer testing.allocator.free(image);
    try tests.checkImage(&files, "start", 46, image);
    if (tests.native) try tests.execute(image, .{ .exited = 46 });
    inline for (.{ "StatError!Other", "OpenError!Stat" }) |result| {
        files[1].bytes = dir ++ result ++ body;
        try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    }
}

test "try forwards a callback record with a pointer and an imported scalar alias" {
    const root =
        \\const T = @import("types.zig");
        \\const Result = struct { item: *const T.Item, mode: T.Code };
        \\const E = error{Closed};
        \\const Ops = struct { get: *const fn (u8) E!Result };
        \\fn forward(ops: *const Ops, n: u8) E!Result {
        \\    const r = try ops.get(n);
        \\    return r;
        \\}
        \\fn get(n: u8) E!Result {
        \\    if (n == 0) return error.Closed;
        \\    return .{ .item = &.{ .n = 37 }, .mode = 7 };
        \\}
        \\fn read(ops: *const Ops, n: u8) u8 {
        \\    const r = forward(ops, n) catch return 5;
        \\    return r.item.n + r.mode;
        \\}
        \\export fn start() u8 {
        \\    const ops = Ops{ .get = get };
        \\    return read(&ops, 0) + read(&ops, 1);
        \\}
    ;
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "types.zig", .bytes = "pub const Item = struct { n: u8 }; pub const Code = u8;" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compileFiles(&files, "start");
    defer testing.allocator.free(image);
    try tests.checkImage(&files, "start", 49, image);
    if (tests.native) try tests.execute(image, .{ .exited = 49 });
}

test "fallible writer callbacks preserve receiver, descriptor, trailing count and wide payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const W = struct { n: u8 };
        \\const E = error{ZeroLength, Closed, WriteFailed};
        \\fn write(w: *W, data: []const u8, count: usize) Private!usize {
        \\    w.n += 1;
        \\    if (count == 0) return error.Closed;
        \\    if (count > data.len) return error.WriteFailed;
        \\    return 0x100000000 + count + data[1];
        \\}
        \\fn invoke(cb: *const fn (*W, []const u8, usize) E!usize, w: *W, x: usize) E!usize {
        \\    return cb(w, "AB", x);
        \\}
        \\fn probe(w: *W, x: usize) u8 {
        \\    const n = invoke(write, w, x) catch |e| switch (e) {
        \\        error.Closed => return 1,
        \\        error.WriteFailed => return 2,
        \\        error.ZeroLength => return 3,
        \\    };
        \\    return @intCast(n - 0x100000000);
        \\}
        \\export fn start() u8 {
        \\    var w = W{ .n = 4 };
        \\    const n = probe(&w, 0) * 100 + probe(&w, 3) * 10 + probe(&w, 2);
        \\    return n + w.n;
        \\}
    ;
    inline for (.{ "WriteFailed, Closed, ZeroLength", "Closed, ZeroLength, WriteFailed", "Closed, WriteFailed" }) |members| {
        const input = "const Private = error{" ++ members ++ "};\n" ++ source;
        const image = try s.compile(input, "start");
        defer testing.allocator.free(image);
        try tests.checkImage(&.{.{ .path = "root.zig", .bytes = input }}, "start", 195, image);
        if (tests.native) try tests.execute(image, .{ .exited = 195 });
    }
    try testing.expectError(error.UnsupportedSignature, s.begin(
        \\fn write() error{WriteFailed}!usize { return error.WriteFailed; }
        \\fn invoke(cb: *const fn () error{Closed, WriteFailed}!usize) usize { return cb() catch 0; }
        \\export fn start() u8 { return @intCast(invoke(write)); }
    , "start"));
}

test "wide callback payload follows expanded slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const W = struct { n: u8 };
        \\const E = error{Closed};
        \\fn write(w: *W, _: []const u8, _: []const u8, _: []const u8, _: []const u8,
        \\    _: []const u8, _: []const u8, _: []const u8, _: []const u8, b: []const u8, x: usize) E!usize {
        \\    return x + b.len + w.n;
        \\}
        \\export fn start() u8 { return invoke(write); }
        \\fn invoke(cb: *const fn (*W, []const u8, []const u8, []const u8, []const u8,
        \\    []const u8, []const u8, []const u8, []const u8, []const u8, usize
    ;
    const input = prefix ++
        \\) E!usize) u8 {
        \\    var w = W{ .n = 5 };
        \\    const n = cb(&w, "", "", "", "", "", "", "", "", "AB", 35) catch 0;
        \\    return @intCast(n);
        \\}
    ;
    try tests.checkSource(&s, input, "start", 42);
    const image = try s.compile(input, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.UnsupportedSignature, s.begin(prefix ++ tests.repeat(", usize", 44) ++ ") E!usize) u8 { _ = cb; return 0; }", "start"));
}

test "callbacks mutate the same receiver, integer and slice as direct calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const W = struct { n: u8 };
        \\fn put(w: *W, out: []u8, in: []const u8, n: *u8, extra: u8) u8 {
        \\    w.n += in[1];
        \\    out[1] = w.n + extra;
        \\    n.* += out[0];
        \\    return in[0];
        \\}
        \\export fn start() u8 {
        \\    var w = W{ .n = 5 };
        \\    var out = [_]u8{ 2, 3, 4 };
        \\    var n: u8 = 7;
        \\    const x =
    ;
    const tail = "return x + w.n + out[1] + n; }";
    try tests.checkSource(&s, prefix ++ "put(&w, &out, \"AB\", &n, 6);" ++ tail, "start", 222);
    const relay =
        \\fn relay(cb: *const fn (*W, []u8, []const u8, *u8, u8) u8, w: *W, out: []u8, in: []const u8, n: *u8) u8 {
        \\    return cb(w, out, in, n, 6);
        \\}
    ;
    const indirect = relay ++ prefix ++ "relay(&put, &w, &out, \"AB\", &n);" ++ tail;
    try tests.checkSource(&s, indirect, "start", 222);
    if (tests.native) {
        const image = try s.compile(indirect, "start");
        defer testing.allocator.free(image);
        try tests.execute(image, .{ .exited = 222 });
    }
}

test "record slice callbacks preserve both descriptors and require compatible element access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Item = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\const Table = struct { put: *const fn ([]const Item, []Item, u8) u8 };
        \\fn relay(t: *const Table, src: []const Item, dst: []Item) u8 {
        \\    return t.put(src, dst, 3);
        \\}
        \\export fn start() u8 {
        \\    const t = Table{ .put = &put };
        \\    const src = [_]Item{ .{ .n = 7 }, .{ .n = 32 } };
        \\    var dst = [_]Item{.{ .n = 1 }};
        \\    const n = relay(&t, &src, &dst);
        \\    return n + dst[0].n;
        \\}
        \\fn put(src:
    ;
    const body =
        \\, bias: u8) u8 {
        \\    if (src.len != 2 or dst.len != 1) return 0;
        \\    dst[0].n = src[1].n + bias;
        \\    return src[0].n;
        \\}
    ;
    const source = prefix ++ "[]const Item, dst: []Item" ++ body;
    try tests.checkSource(&s, source, "start", 42);
    if (tests.native) {
        const image = try s.compile(source, "start");
        defer testing.allocator.free(image);
        try tests.execute(image, .{ .exited = 42 });
    }
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "[]const Other, dst: []Item" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "[]Item, dst: []Item" ++ body, "start"));
    try tests.checkSource(&s, prefix ++ "[]const Item, dst: []const Item, bias: u8) u8 { return src[1].n + dst[0].n + bias; }", "start", 37);
}

test "callback target edits can publish a live frame slice without changing another call" {
    const head =
        \\const W = struct { path: ?[]u8 = null };
        \\const Callback = *const fn (*W, []u8) void;
        \\fn bump(w: *W, x: []u8) void { _ = w; x[1] += 7; }
        \\fn edit(w: *W, x: []u8) void {
    ;
    const tail =
        \\}
        \\fn run(w: *W, cb: Callback) u8 {
        \\    var buf = [_]u8{ 0, 1, 35 };
        \\    cb(w, buf[1..]);
        \\    if (w.path) |saved| saved[0] += 3;
        \\    w.path = null;
        \\    return buf[2];
        \\}
        \\export fn start() u8 {
        \\    var w = W{};
        \\    return run(&w, bump) + run(&w, edit);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const ignore = head ++ "_ = w; _ = x;" ++ tail;
    try tests.checkSource(&s, ignore, "start", 77);
    try tests.checkSource(&s, head ++ "w.path = x[1..];" ++ tail, "start", 80);
    try tests.checkSource(&s, ignore, "start", 77);
}

test "callbacks share an erased frame allocation across loop iterations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = struct { n: u8 };
        \\fn step(raw: *anyopaque, buf: *anyopaque) void {
        \\    const t: *T = @ptrCast(@alignCast(raw));
        \\    const b: *[2]u8 = @ptrCast(buf);
        \\    b[1] += t.n;
        \\}
        \\fn run(ctx: *anyopaque, cb: *const fn (*anyopaque, *anyopaque) void) u8 {
        \\    var buf = [_]u8{ 1, 28 };
        \\    var n: usize = 0;
        \\    while (n < 2) : (n += 1) cb(ctx, &buf);
        \\    return buf[1];
        \\}
        \\export fn start() u8 { var t = T{ .n = 7 }; return run(&t, step); }
    , "start", 42);
}

test "callback setters cannot retain a stack slice beyond its owner" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const W = struct {
        \\    path: ?[]u8 = null,
        \\    fn set(w: *@This(), x: []u8) void { w.path = x[1..]; }
        \\};
        \\export fn start() u8 { var buf = [_]u8{ 3, 42 }; return read(&W.set, &buf).?[0]; }
        \\fn read(cb: *const fn (*W, []u8) void, x: []u8) ?[]u8 {
        \\    var w = W{};
    ;
    try tests.checkSource(&s, prefix ++ "cb(&w, x); return w.path; }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "var a = [_]u8{ x[0], 2 }; cb(&w, &a); return w.path; }", "start"));
}

test "a union record carries a slice table and its length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Op = union(enum) { none, write: Write, const Write = struct { data: []const []const u8 }; };
        \\fn take(op: Op) u64 { return op.write.data[1][0] + op.write.data.len; }
        \\fn send(data: []const []const u8) u64 { return take(.{ .write = .{ .data = data } }); }
        \\export fn start() u64 { return send(&.{ "", "(" }); }
    , "start", 42);
}

test "a setter cannot retain a temporary table even with borrowed children" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Box = struct { data: []const []const u8 };
        \\fn set(b: *Box, data: []const []const u8) void { b.data = data; }
        \\export fn start() u8 { var b = Box{ .data = &.{"!"} }; apply(&b, &.{"", "*"}); return b.data[1][0]; }
        \\fn apply(b: *Box, x: []const []const u8) void {
    ;
    try tests.checkSource(&s, prefix ++ "set(b, x); }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "set(b, &.{ \"\", x[1] }); }", "start"));
}

test "a setter can retain a borrowed child of a temporary slice table" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Box = struct { view: []const u8 };
        \\fn set(b: *Box, parts: []const []const u8) void { b.view = parts[1]; }
        \\export fn start() u8 {
        \\    var b = Box{ .view = "!" };
        \\    apply(set, &b, "*Z");
        \\    return b.view[0];
        \\}
        \\fn apply(cb: *const fn (*Box, []const []const u8) void, b: *Box, x: []const u8) void {
    ;
    inline for (.{ "cb", "_ = cb; set" }) |call| {
        try tests.checkSource(&s, prefix ++ call ++ "(b, &.{ \"\", x }); }", "start", 42);
        try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "var a = [_]u8{x[0]}; " ++ call ++ "(b, &.{ \"\", &a, x }); }", "start"));
    }
}

test "a conditional setter carries a local view across the inner loop back edge" {
    const head =
        \\const View = struct {
        \\    items: []const u8,
        \\    fn set(v: *View, bytes: []const u8) error{Empty}!void {
        \\        if (bytes.len == 0) return error.Empty;
        \\        v.items = bytes;
        \\    }
        \\};
        \\export fn start() u8 { return read("!")[0]; }
        \\fn read(input: []const u8) []const u8 {
    ;
    const loops =
        \\    for (0..2) |_| {
        \\        var v = View{ .items = input };
        \\        for (0..2) |i| {
    ;
    const tail =
        \\ catch return input;
        \\        }
        \\    }
        \\    return input;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const local = head ++ "var buf = [_]u8{ 42 };\n" ++ loops;
    const set = "if (i == 0) v.set(&buf)" ++ tail;
    const safe = local ++ "if (v.items[0] == 42) return \"*\";\n" ++ set;
    const escape = "if (i == 1) return v.items;\n";
    try tests.checkSource(&s, safe, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(local ++ escape ++ set, "start"));
    const outer =
        \\    var a = [_]u8{ 42, 23 };
        \\    var v = View{ .items = input };
        \\    for (0..2) |j| {
        \\        if (j == 1) return v.items;
        \\        const buf = a[j..];
        \\        for (0..2) |i| {
        \\            if (i == 0) v.set(buf)
    ;
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ outer ++ tail, "start"));
    try tests.checkSource(&s, head ++ loops ++ escape ++ "if (i == 0) v.set(input)" ++ tail, "start", '!');
    try testing.expectEqual(2, s.committed.?.reused);
}

test "a record snapshot from an incoming union lends its bytes through dispatch" {
    const source =
        \\const Msg = struct { bytes: []u8 };
        \\const Op = union(enum) { send: Msg, none };
        \\const Slot = struct { op: Op };
        \\fn msg(bytes: []u8) Msg { return .{ .bytes = bytes }; }
        \\fn make(bytes: []u8) Op { return .{ .send = msg(bytes) }; }
        \\const Out = struct { ptr: ?*anyopaque, n: u8 };
        \\fn consume(ctx: ?*anyopaque, bytes: []u8) u8 {
        \\    const out: *Out = @ptrCast(@alignCast(ctx));
        \\    out.n = bytes[1];
        \\    return out.n;
        \\}
        \\fn dispatch(ctx: ?*anyopaque, op: Op) u8 {
        \\    const out: *Out = @ptrCast(@alignCast(ctx));
        \\    switch (op) {
        \\        .send => |m| return consume(out, m.bytes),
        \\        .none => return 0,
        \\    }
        \\}
        \\fn run(ctx: ?*anyopaque, slot: *Slot) u8 { return dispatch(ctx, slot.op); }
        \\var buf = [_]u8{ 7, 42 };
        \\export fn start() u8 {
        \\    var out = Out{ .ptr = null, .n = 0 };
        \\    var slot = Slot{ .op = make(&buf) };
        \\    return run(&out, &slot);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "a temporary descriptor table can be read but not saved through an opaque argument" {
    const head =
        \\const Out = struct { ptr: ?*anyopaque, saved: []const []const u8, n: u8 };
        \\const Meta = struct { index: usize };
        \\export fn start() u8 {
        \\    var out = Out{ .ptr = null, .saved = &.{}, .n = 0 };
        \\    return @intCast(lend(&out, .{ .index = 1 }, "Az") catch 0);
        \\}
        \\fn lend(ctx: ?*anyopaque, meta: Meta, bytes: []const u8) error{Bad}!usize {
        \\    const out: *Out = @ptrCast(@alignCast(ctx));
        \\    const n = try consume(out, meta, &.{bytes});
        \\    return n;
        \\}
        \\fn consume(ctx: ?*anyopaque, meta: Meta, table: []const []const u8) error{Bad}!usize {
        \\    const out: *Out = @ptrCast(@alignCast(ctx));
        \\    for (table[0..table.len]) |bytes| out.n = bytes[meta.index];
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "return out.n; }", "start", 'z');
    const escape = head ++ "out.saved = table; return out.n; }";
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, head ++ "return out.n - 1; }", "start", 'y');
}

test "a temporary table can accompany a checked and discarded context" {
    const head =
        \\const H = struct { ptr: ?*anyopaque, saved: []const []const u8 };
        \\export fn start() u8 {
        \\    var h = H{ .ptr = null, .saved = &.{} };
        \\    return forward(&h, "az");
        \\}
        \\fn forward(h: *H, bytes: []const u8) u8 {
    ;
    const body =
        \\}
        \\fn first(bytes: []const u8) u8 { return bytes[0]; }
        \\fn read(raw: ?*anyopaque, items: []const []const u8) u8 {
        \\    const h: *H = @ptrCast(@alignCast(raw));
    ;
    const call = "return read(h, &.{bytes});";
    const safe = "_ = h; return first(items[0]); }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ call ++ body ++ safe, "start", 'a');
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ call ++ body ++ "h.saved = items; return first(items[0]); }", "start"));
    try tests.checkSource(&s, head ++ "return read(h, &.{bytes, bytes[1..]});" ++ body ++ "if (items.len == 1) return first(items[0]); return read(h, items[1..]); }", "start", 'z');
    const loop = head ++ "var x: u8 = 0; for (0..2) |_| x += read(h, &.{bytes}); return x;" ++ body;
    try tests.checkSource(&s, loop ++ safe, "start", 2 * 'a');
    try testing.expectError(error.UnsupportedBody, s.begin(loop ++ "h.saved = items; return first(items[0]); }", "start"));
    const parts = head ++ "var x: u8 = 0; for ([_][]const u8{ \"A\", \"B\" }) |part| x += read(h, &.{bytes, part}); return x;" ++ body;
    const last = "return first(items[1]); }";
    try tests.checkSource(&s, parts ++ "_ = h; " ++ last, "start", 'A' + 'B');
    try testing.expectError(error.UnsupportedBody, s.begin(parts ++ "h.saved = items; " ++ last, "start"));
    try tests.checkSource(&s, head ++ call ++ body ++ "_ = h; return items[0][1]; }", "start", 'z');
}

test "a typed receiver can fill local bytes but cannot publish them through its context" {
    const head =
        \\const View = struct { bytes: []u8 };
        \\const H = struct { ctx: ?*anyopaque, saved: []u8, n: u8 };
        \\export fn start() u8 {
        \\    var h = H{ .ctx = null, .saved = &.{}, .n = 37 };
        \\    return use(&h);
        \\}
        \\fn use(raw: ?*anyopaque) u8 {
        \\    const h: *H = @ptrCast(@alignCast(raw));
        \\    var b: [2]u8 = undefined;
        \\    fill(h, &b);
        \\    return b[0] + b[1];
        \\}
        \\fn fill(h: *H, b: []u8) void {
    ;
    const tail = "b[0] = h.n; b[1] = 5; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "h.saved = b;" ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "save(h, b);" ++ tail ++
        \\fn save(h: *H, b: []u8) void {
        \\    const v: *View = @ptrCast(@alignCast(h.ctx));
        \\    v.bytes = b;
        \\}
    , "start"));
    try tests.checkSource(&s, head ++ "b[0] = 4; b[1] = h.n; }", "start", 41);
}

test "a callback loan reaches only compatible targets on each revision" {
    const head =
        \\const View = struct { saved: []const u8, original: []const u8 };
        \\const Table = struct {
        \\    read: *const fn (*View, []const u8) u8,
        \\    reset: *const fn (*View, []const u8) void,
        \\};
        \\fn reset(v: *View, bytes: []const u8) void { v.saved = bytes; }
        \\fn lend(v: *View, table: *const Table) u8 {
        \\    return table.read(v, &.{ v.original[0], 7 });
        \\}
        \\export fn start() u8 {
        \\    const table: *const Table = &.{ .read = read, .reset = reset };
        \\    var v = View{ .saved = "?", .original = "#" };
        \\    table.reset(&v, "#");
        \\    return lend(&v, table);
        \\}
        \\fn read(v: *View, bytes: []const u8) u8 {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const safe = head ++ "return v.saved[0] + bytes[1]; }";
    try tests.checkSource(&s, safe, "start", 42);
    try s.begin(head ++ "return v.saved[0] + bytes[1] - 1; }", "start");
    try testing.expect(s.state.building.units.get("root.zig:lend").?.state == .done);
    try s.generate();
    testing.allocator.free(try s.finish());
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "v.saved = bytes; return bytes[1]; }", "start"));
    // The matching read address must not hide the cast of reset.
    const publish = "const cb: *const fn (*View, []const u8) u8 = @ptrCast(&reset); return cb(v, bytes); }";
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ publish, "start"));
    const through = head ++
        \\    return helper(v, bytes);
        \\}
        \\fn helper(v: *View, bytes: []const u8) u8 {
    ;
    // Casting away read's result cannot supply a target for table.read.
    const unrelated = through ++ "const cb: *const fn (*View, []const u8) void = @ptrCast(&read); _ = cb; return v.saved[0] + bytes[1]; }";
    try tests.checkSource(&s, unrelated, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(through ++ publish, "start"));
    try tests.checkSource(&s, unrelated, "start", 42);
    try tests.checkSource(&s, safe, "start", 42);
}

test "callback loans distinguish pointers after a slice across target edits" {
    const head =
        \\const View = struct { saved: []const u8 };
        \\const Table = struct {
        \\    read: *const fn (*View, []const u8, *View) u8,
        \\    save: *const fn (*View, []const u8, View) u8,
        \\};
        \\fn save(v: *View, bytes: []const u8, _: View) u8 {
    ;
    const body =
        \\    return bytes[0];
        \\}
        \\fn lend(v: *View, table: *const Table) u8 { return table.read(v, &.{ v.saved[0], 7 }, v); }
        \\export fn start() u8 {
        \\    const table: *const Table = &.{ .read = read, .save = save };
        \\    var v = View{ .saved = "#" };
        \\    return lend(&v, table);
        \\}
        \\fn read(v: *View, bytes: []const u8, _: *const View) u8 {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const read = "return v.saved[0] + bytes[1]; }";
    const publish = "v.saved = bytes;";
    const changed = head ++ publish ++ body;
    try tests.checkSource(&s, head ++ "_ = v;" ++ body ++ read, "start", 42);
    try tests.checkSource(&s, changed ++ read, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(changed ++ publish ++ read, "start"));
    try tests.checkSource(&s, changed ++ read, "start", 42);
}

test "callback loans distinguish optional pointers and record slices" {
    const head =
        \\const Item = struct { n: u8 };
        \\const View = struct { saved: []const u8 };
        \\const Table = struct {
        \\    read: *const fn (*View, []const u8, *anyopaque, []const u8) u8,
        \\    save: *const fn (*View, []const u8, ?*anyopaque, []const u8) u8,
        \\    put: *const fn (*View, []const u8, *anyopaque, []const Item) u8,
        \\};
        \\fn save(v: *View, bytes: []const u8, _: ?*anyopaque, _: []const u8) u8 { v.saved = bytes; return bytes[0]; }
        \\fn put(v: *View, bytes: []const u8, _: *anyopaque, _: []const Item) u8 { v.saved = bytes; return bytes[0]; }
        \\fn lend(v: *View, t: *const Table) u8 { return t.read(v, &.{ v.saved[0], 7 }, v, v.saved); }
        \\export fn start() u8 {
        \\    const table: *const Table = &.{ .read = read, .save = save, .put = put };
        \\    var v = View{ .saved = "#" };
        \\    return lend(&v, table);
        \\}
        \\fn read(v: *View, bytes: []const u8, _: *anyopaque, _: []const u8) u8 {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const safe = head ++ "return v.saved[0] + bytes[1]; }";
    try tests.checkSource(&s, safe, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "v.saved = bytes; return bytes[1]; }", "start"));
    try tests.checkSource(&s, safe, "start", 42);
}

test "callback loans distinguish defining files and follow receiver aliases across edits" {
    const root =
        \\const View = @import("a.zig").View;
        \\const Other = @import("alias.zig").View;
        \\const Table = struct {
        \\    read: *const fn (*View, []const u8, u8) u8,
        \\    save: *const fn (*Other, []const u8, u8) u8,
        \\    swap: *const fn (*View, u8, []const u8) u8,
        \\};
        \\fn read(v: *const View, bytes: []const u8, i: u8) u8 { return v.saved[0] + bytes[i]; }
        \\fn save(v: *Other, bytes: []const u8, i: u8) u8 { v.saved = bytes; return bytes[i]; }
        \\fn swap(v: *View, i: u8, bytes: []const u8) u8 { v.saved = bytes; return bytes[i]; }
        \\fn lend(v: *View, table: *const Table, comptime i: u8) u8 { return table.read(v, &.{ v.saved[0], 7 }, i); }
        \\export fn start() u8 {
        \\    const table: *const Table = &.{ .read = read, .save = save, .swap = swap };
        \\    var v = View{ .saved = "#" };
        \\    return lend(&v, table, 1);
        \\}
    ;
    const decl = "pub const View = struct { saved: []const u8 };";
    const distinct = "pub const View = @import(\"b.zig\").View;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "a.zig", .bytes = decl },
        .{ .path = "b.zig", .bytes = decl },
        .{ .path = "alias.zig", .bytes = distinct },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[3].bytes = "pub const View = @import(\"a.zig\").View;";
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
    files[3].bytes = distinct;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "callback loans follow nested record parameters through imported aliases" {
    const head =
        \\const net = @import("bind_types.zig");
        \\const Address = net.Address;
        \\const api = @import("bind_io.zig");
        \\var saved: usize = 0;
        \\fn bind(_: ?*anyopaque, address: *const Address, options: Address.Options) net.Error!net.Socket {
        \\    if (options.mode != .add) return error.Bad;
    ;
    const tail =
        \\    return .{ .n = address.small + options.delta, .address = .{ .small = 9 } };
        \\}
        \\export fn start() u16 {
        \\    const table: api.Table = .{ .bind = bind };
        \\    const io: api.Io = .{ .context = null, .table = &table };
        \\    const address: Address = .{ .small = 35 };
        \\    const sock = address.bind(io, .{ .delta = 7, .mode = .add }) catch return 1;
        \\    return sock.n;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ tail },
        .{ .path = "bind_types.zig", .bytes =
        \\pub const Address = union(enum) {
        \\    small: u16, large: u64,
        \\    pub const Options = struct { delta: u16, mode: Mode };
        \\    pub const Mode = enum { add, sub };
        \\    pub fn bind(address: *const Address, io: @import("bind_io.zig").Io, options: Options) Error!Socket {
        \\        return io.table.bind(io.context, address, options);
        \\    }
        \\};
        \\pub const Error = error{Bad};
        \\pub const Socket = struct { n: u16, address: Address };
        },
        .{ .path = "bind_io.zig", .bytes =
        \\const net = @import("bind_types.zig");
        \\pub const Io = struct { context: ?*anyopaque, table: *const Table };
        \\pub const Table = struct { bind: *const fn (?*anyopaque, *const net.Address, net.Address.Options) net.Error!net.Socket };
        },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "saved = @intFromPtr(address);" ++ tail;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "callback loans follow record result aliases despite error widening" {
    const body =
        \\const View = struct { saved: []const u8 };
        \\const Result = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\const E = error{Closed, Failed};
        \\const Table = struct {
        \\    read: *const fn (*View, []const u8) E!Result,
        \\    save: *const fn (*View, []const u8) E!Alias,
        \\};
        \\fn read(v: *const View, bytes: []const u8) E!Result { return .{ .n = v.saved[0] + bytes[1] }; }
        \\fn save(v: *View, bytes: []const u8) error{Closed}!Alias { v.saved = bytes; return .{ .n = bytes[0] }; }
        \\fn lend(v: *View, table: *const Table) u8 {
        \\    const r = table.read(v, &.{ v.saved[0], 7 }) catch return 0;
        \\    return r.n;
        \\}
        \\export fn start() u8 {
        \\    const table: *const Table = &.{ .read = read, .save = save };
        \\    var v = View{ .saved = "#" };
        \\    return lend(&v, table);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const distinct = body ++ "\nconst Alias = Other;";
    try tests.checkSource(&s, distinct, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(body ++ "\nconst Alias = Result;", "start"));
    try tests.checkSource(&s, distinct, "start", 42);
}

test "retention follows the installed callback rather than an overridden default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const callbacks =
        \\const View = struct { bytes: []u8 };
        \\const T = struct { cb: *const fn(*anyopaque) u8 = lend };
        \\const R = struct { ops: *const T };
        \\fn safe(_: *anyopaque) u8 { return 42; }
        \\fn lend(q: *anyopaque) u8 {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    var v = View{ .bytes = &bytes };
        \\    return save(q, &v);
        \\}
        \\fn save(q: *anyopaque, v: *View) u8 {
        \\    const out: *View = @ptrCast(@alignCast(q));
        \\    out.bytes = v.bytes;
        \\    return v.bytes[1];
        \\}
    ;
    const head = callbacks ++ "\n" ++
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 1, 2 };
        \\    var out = View{ .bytes = &buf };
        \\    const r = R{ .ops = &.{
    ;
    const tail = "} }; return r.ops.cb(&out); }";
    const overridden = head ++ ".cb = safe" ++ tail ++
        \\fn expose(q: *anyopaque) callconv(.c) u8 { return lend(q); }
    ;
    try tests.checkSource(&s, overridden, "start", 42);
    const gpa = testing.allocator;
    const obj = try elf_relocatable.link(gpa, &.{.{
        .name = "external",
        .code = &.{ 0xe8, 0, 0, 0, 0, 0xc3 },
        .calls = &.{.call("root.zig_lend", 1)},
        .file = "external.s",
        .line = 1,
    }}, &.{});
    defer gpa.free(obj);
    // The Zig object writer reserves ':' for local definitions. An input
    // object can still reference that spelling as an undefined ELF symbol.
    const label = std.mem.find(u8, obj, "root.zig_lend\x00").?;
    obj[label + "root.zig".len] = ':';
    const inputs = [_]Session.LinkInput{.{ .name = "external.o", .bytes = obj }};
    for ([_][]const u8{ "safe", "lend", "safe" }) |target| {
        @memcpy(obj[label + "root.zig:".len ..][0..4], target);
        try s.begin(overridden, "start");
        try testing.expect(s.state == .relink);
        if (std.mem.eql(u8, target, "lend")) {
            try testing.expectError(error.UnsupportedBody, s.finishWithInputs(&inputs, &.{}));
        } else {
            const image = try s.finishWithInputs(&inputs, &.{});
            defer gpa.free(image);
            if (tests.native) try tests.execute(image, .{ .exited = 42 });
        }
    }
    inline for (.{ "strong", "weak" }) |linkage| {
        try testing.expectError(error.UnsupportedBody, s.begin(overridden ++ "comptime { @export(&expose, .{ .name = \"exposed\", .linkage = ." ++ linkage ++ " }); }", "start"));
    }
    const published = overridden ++
        \\export fn publish() void { @export(&expose, .{ .name = "exposed" }); }
    ;
    try testing.expectError(error.UnsupportedBody, s.begin(published, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ ".cb = lend" ++ tail, "start"));

    const dispatch = callbacks ++ "\n" ++
        \\const Table = struct { run: *const fn (*const T, u8) u8, ops: *const T };
        \\export fn start() u8 {
        \\    const table: *const Table = &.{ .run = run, .ops = &.{} };
        \\    return table.run(table.ops, 42);
        \\}
        \\fn run(ops: *const T, n: u8) u8 {
    ;
    const idle = dispatch ++ "_ = ops; return n; }";
    const call = dispatch ++
        \\    var buf = [_]u8{ 1, n };
        \\    var out = View{ .bytes = &buf };
        \\    return ops.cb(&out);
        \\}
    ;
    const address = dispatch ++ "_ = ops; if (@intFromPtr(&lend) == 0) return 0; return n; }";
    try tests.checkSource(&s, idle, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(call, "start"));
    try tests.checkSource(&s, idle, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(address, "start"));
}

test "a reused caller lends a local view only while the opaque destination is unused" {
    const head =
        \\const View = struct { bytes: []u8 };
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 1, 2 };
        \\    var out = View{ .bytes = &buf };
        \\    return lend(&out);
        \\}
        \\fn lend(q: *anyopaque) u8 {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    var v = View{ .bytes = &bytes };
        \\    return read(q, &v);
        \\}
        \\fn read(q: *anyopaque, v: *View) u8 {
    ;
    const store = "const out: *View = @ptrCast(@alignCast(q)); out.bytes = v.bytes; return v.bytes[1]; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "_ = q; return v.bytes[1]; }", "start", 42);
    inline for (.{ store, "return save(q, v); } fn save(q: *anyopaque, v: *View) u8 {" ++ store }) |body| {
        try testing.expectError(error.UnsupportedBody, s.begin(head ++ body, "start"));
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(head ++ body, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    try tests.checkSource(&s, head ++ "_ = q; return v.bytes[0]; }", "start", 7);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "a loop lends a union receiver while the callee reads the handle or previous total" {
    const head =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\const Item = union(enum) { value: usize, done };
        \\export fn start() usize {
        \\    var it = Iter{ .count = 2 };
        \\    const h = Handle{ .ptr = null };
        \\    var total: usize = 0;
        \\    while (true) switch (it.next(h, total)) {
        \\        .value => |n| total += n,
        \\        .done => break,
        \\    };
        \\    return total;
        \\}
        \\const Iter = union(enum) {
        \\    count: usize, empty,
        \\    fn next(it: *Iter, h: Handle, previous: usize) Item {
    ;
    const tail =
        \\        if (it.count == 0) return .done;
        \\        it.count -= 1;
        \\        return .{ .value = base + it.count };
        \\    }
        \\};
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "_ = h; _ = previous; const base = 20;" ++ tail, "start", 41);
    try tests.checkSource(&s, head ++ "_ = previous; if (h.ptr == null) return .done; const base = 20;" ++ tail, "start", 0);
    try tests.checkSource(&s, head ++ "_ = h; const base = previous;" ++ tail, "start", 2);
    try tests.checkSource(&s, head ++ "_ = h; _ = previous; const base = 7;" ++ tail, "start", 15);
    try testing.expectEqual(2, s.committed.?.units.count());
}

test "a forwarded constructor copies a local record alongside an incoming handle" {
    const source =
        \\const Flags = struct { ready: bool };
        \\const File = struct { index: usize, flags: Flags };
        \\const Handle = struct { ptr: ?*anyopaque, tag: usize };
        \\const View = struct { bytes: []u8 };
        \\const Reader = struct { file: File, handle: Handle, view: View };
        \\fn view(bytes: []u8) View { return .{ .bytes = bytes }; }
        \\export fn start() u8 {
        \\    return read(.{ .ptr = null, .tag = 1 });
        \\}
        \\fn read(h: Handle) u8 {
        \\    const file: File = .{ .index = 1, .flags = .{ .ready = true } };
        \\    var bytes = [_]u8{ 7, 42 };
        \\    const r = reader(file, h, &bytes);
        \\    return r.view.bytes[r.file.index];
        \\}
        \\fn reader(f: File, h: Handle, bytes: []u8) Reader { return init(f, h, bytes); }
        \\fn init(f: File, h: Handle, bytes: []u8) Reader {
    ;
    const tail = "return .{ .file = f, .handle = h, .view = view(bytes) }; }";
    const store = "const dst: *View = @ptrCast(@alignCast(h.ptr.?)); dst.bytes = bytes; ";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ store ++ tail, "start"));
    try testing.expectEqual(13, s.diagnostic.?.location.line);
    try tests.checkSource(&s, source ++ tail, "start", 42);
}

test "a forwarded constructor adds an empty slice and returns static data beside a loan" {
    const source =
        \\const Handle = struct { ptr: ?*anyopaque, tag: usize };
        \\const Reader = struct { handle: Handle, bytes: []u8, more: []u8, name: []const u8 };
        \\fn reader(h: Handle, bytes: []u8) Reader { return init(h, bytes, &.{}); }
        \\export fn start() u8 { return read(.{ .ptr = null, .tag = 1 }); }
        \\fn read(h: Handle) u8 {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    const r = reader(h, &bytes);
        \\    const offset = @intFromPtr(r.bytes.ptr) - @intFromPtr(&bytes);
        \\    return r.bytes[r.handle.tag] + @as(u8, @truncate(offset));
        \\}
        \\fn init(h: Handle, bytes: []u8, more: []u8) Reader {
    ;
    const tail = "return .{ .handle = h, .bytes = bytes, .more = more, .name = \"a\" }; }";
    const store = "const dst: *Reader = @ptrCast(@alignCast(h.ptr.?)); dst.bytes = bytes; ";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ store ++ tail, "start"));
    try testing.expectEqual(7, s.diagnostic.?.location.line);
    try tests.checkSource(&s, source ++ tail, "start", 42);
}

test "a record constructor may pair a copied handle with a local slice only for this frame" {
    const types =
        \\const Handle = struct { ptr: *anyopaque, tag: usize };
        \\const View = struct { pos: usize, bytes: []u8 };
        \\const Wrapper = struct { handle: Handle, view: View };
        \\fn view(bytes: []u8) View { return .{ .pos = 1, .bytes = bytes }; }
    ;
    const local = types ++ "\n" ++
        \\export fn start() u8 {
        \\    var fallback = [_]u8{ 0, 0 };
        \\    var dst = view(&fallback);
        \\    var bytes = [_]u8{ 7, 42 };
        \\    const w = wrap(&bytes, .{ .ptr = &dst, .tag = 1 });
        \\    bytes[0] = 9;
        \\    return dst.bytes[0] + w.view.bytes[w.handle.tag];
        \\}
    ;
    const external = types ++ "\n" ++
        \\fn run(h: Handle) u8 {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    const w = wrap(&bytes, h);
        \\    return w.view.bytes[w.handle.tag];
        \\}
        \\export fn start() u8 {
        \\    var dst: View = undefined;
        \\    return run(.{ .ptr = &dst, .tag = 1 });
        \\}
    ;
    const head = "\nfn wrap(bytes: []u8, h: Handle) Wrapper { ";
    const tail = "return .{ .handle = h, .view = view(bytes) }; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, local ++ head ++ tail, "start", 42);
    const store = "const dst: *View = @ptrCast(@alignCast(h.ptr)); dst.bytes = bytes; ";
    const forward = "return init(bytes, h); }\nfn init(bytes: []u8, h: Handle) Wrapper { ";
    const save = "save(h.ptr, bytes); " ++ tail ++
        "fn save(p: *anyopaque, bytes: []u8) void { const dst: *View = @ptrCast(@alignCast(p)); dst.bytes = bytes; }";
    inline for (.{ store ++ tail, save, forward ++ store ++ tail }) |body| {
        try tests.checkSource(&s, local ++ head ++ body, "start", 51);
        try tests.checkSource(&s, external ++ head ++ tail, "start", 42);
        try testing.expectError(error.UnsupportedBody, s.begin(external ++ head ++ body, "start"));
        try testing.expectEqual(7, s.diagnostic.?.location.line);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(external ++ head ++ body, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
        try tests.checkSource(&s, local ++ head ++ tail, "start", 42);
    }
    try tests.checkSource(&s, local ++ head ++ "return .{ .handle = .{ .ptr = h.ptr, .tag = 0 }, .view = view(bytes) }; }", "start", 9);
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkSource(&s, local ++ head ++ forward ++ tail, "start", 42);
    try tests.checkSource(&s, local ++ head ++ forward ++ store ++ tail, "start", 51);
    try tests.checkSource(&s, local ++ head ++ forward ++ tail, "start", 42);
    const escape = types ++ head ++ tail ++
        \\fn escape(h: Handle) Wrapper {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    const w = wrap(&bytes, h);
        \\    return w;
        \\}
        \\export fn start() u8 {
        \\    var dst: View = undefined;
        \\    const w = escape(.{ .ptr = &dst, .tag = 1 });
        \\    return w.view.bytes[w.handle.tag];
        \\}
    ;
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
}

test "a local slice beside an erased handle survives direct and indirect reads on replay" {
    const head =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    const h = Handle{ .ptr = null };
        \\    return read(&bytes, h);
        \\}
        \\fn read(bytes: []const u8, h: Handle) u8 {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "_ = h; return bytes[1]; }", "start", 42);
    try tests.checkSource(&s, head ++ "if (h.ptr == null) return 0; return bytes[1]; }", "start", 0);
    try tests.checkSource(&s, head ++ "if (bytes.len == 1) return bytes[0]; return read(bytes[1..], h); }", "start", 42);
    try tests.checkSource(&s, head ++ "_ = h; return bytes[0]; }", "start", 7);
    try testing.expectEqual(1, s.committed.?.reused);
    const indirect =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\export fn start() u8 { return call(read); }
        \\fn call(cb: *const fn ([]const u8, Handle) u8) u8 {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    const h = Handle{ .ptr = null };
    ;
    const leaf = "} fn read(bytes: []const u8, h: Handle) u8 { _ = h; return bytes[1]; }";
    try tests.checkSource(&s, indirect ++ "return cb(&bytes, h);" ++ leaf, "start", 42);
    try tests.checkSource(&s, indirect ++ "_ = cb; for (0..2) |i| bytes[i] = read(&bytes, h); return bytes[0];" ++ leaf, "start", 42);
}

test "an anytype argument borrows an array through a tagged slice literal" {
    const head =
        \\const Value = union(enum) { raw: []const u8, encoded: []const u8 };
        \\const Other = union(enum) { raw: []const u8, encoded: []const u8 };
        \\const Wrapper = struct { data: Value };
        \\fn wrap(v: anytype) Wrapper { return .{ .data = v }; }
        \\var saved: []const u8 = "";
        \\export fn start() u8 {
        \\    var input = "a*".*;
        \\    return read(.{wrap(@as(
    ;
    const tail = ", .{ .encoded = &input }))}); } fn read(args: anytype) u8 { ";
    const read = "return args[0].data.encoded[1]; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "Value" ++ tail ++ read, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail ++ read, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "Value" ++ tail ++ "saved = args[0].data.encoded; " ++ read, "start"));
}

test "a tagged payload can publish a count but not a local address in the same word" {
    const head =
        \\const Handle = struct { ptr: *anyopaque };
        \\const Value = union(enum) { bytes: []const u8, count: usize };
        \\export fn start() usize {
        \\    var n: usize = 0;
        \\    run(.{ .ptr = &n });
        \\    return n;
        \\}
        \\fn run(h: Handle) void {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    read(&bytes, h);
        \\}
        \\fn read(bytes: []const u8, h: Handle) void {
        \\    const dest: *usize = @ptrCast(@alignCast(h.ptr));
        \\    var v: Value = undefined;
        \\    v = Value{ .bytes = bytes };
        \\    if (bytes.len > 1) v = Value{ .count = bytes[1] };
        \\    switch (v) { .count => |n| dest.* = n, .bytes => |b| dest.* =
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "b.len } }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "@intFromPtr(b.ptr) } }", "start"));
    try tests.checkSource(&s, head ++ "b.len } }", "start", 42);
}

test "an edited callback cannot save its caller's bytes through an erased handle" {
    const head =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\const Sink = struct { saved: []const u8 };
        \\export fn start() u8 {
        \\    var sink = Sink{ .saved = &.{} };
        \\    return call(read, &sink);
        \\}
        \\fn call(cb: *const fn ([]const u8, Handle) u8, sink: *Sink) u8 {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    const h = Handle{ .ptr = sink };
        \\    return cb(&bytes, h);
        \\}
        \\fn read(bytes: []const u8, h: Handle) u8 {
        \\    const sink: *Sink = @ptrCast(@alignCast(h.ptr));
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const read = head ++ "_ = sink; return bytes[1]; }";
    try tests.checkSource(&s, read, "start", 42);
    // An unresolved C address cannot supply the Zig callback. Its own
    // call must still resolve at link time.
    const external =
        \\export fn more() u8 {
        \\    const f = @extern(*const fn (u8) callconv(.c) u8, .{ .name = "adjust" });
        \\    return f(7);
        \\}
    ;
    try s.begin(read ++ external, "start");
    s.cancel();
    const escape = head ++ "sink.saved = bytes; return bytes[1]; }";
    try testing.expectError(error.UnsupportedBody, s.begin(escape ++ external, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, head ++ "_ = sink; return bytes[0]; }", "start", 7);
}

test "expanded calls check the erased input in the body even without a relocation" {
    const head =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\const Message = struct { bytes: []const u8 };
        \\const Timeout = union(enum) { none, after: u8 };
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    const h = Handle{ .ptr = null };
        \\    var msgs = [_]Message{.{ .bytes = &bytes }};
        \\    const timeout = Timeout{ .after = 1 };
        \\    var total: u8 = 0;
        \\    for (0..2) |_| {
        \\        const err, const count = read(9, h, &msgs, timeout);
        \\        if (err != null) return 2;
        \\        total += @intCast(count);
        \\    }
        \\    return total;
        \\}
        \\fn read(n: u8, h: Handle, msgs: []Message, timeout: Timeout) struct { ?error{Full}, usize } {
        \\    _ = timeout;
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "_ = h; _ = n; return .{ null, msgs[0].bytes[1] }; }", "start", 84);
    try testing.expect(!s.committed.?.units.contains("root.zig:read"));
    inline for (.{
        "if (h.ptr == null) return .{ error.Full, n }; return .{ null, msgs[0].bytes[1] }; }",
        "_ = n; return .{ null, next(h, msgs) }; } fn next(h: Handle, msgs: []Message) u8 { _ = h; return msgs[0].bytes[0]; }",
    }) |body| {
        try testing.expectError(error.UnsupportedBody, s.begin(head ++ body, "start"));
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(head ++ body, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    try tests.checkSource(&s, head ++ "_ = h; return .{ null, msgs[0].bytes[0] + n }; }", "start", 32);
}

test "a checked dispatch can borrow a destination and bytes in one fresh message" {
    const head =
        \\const Handle = struct { ptr: ?*anyopaque, ops: *const Ops };
        \\const Ops = struct { run: *const fn (?*anyopaque, *Batch) void };
        \\const Address = union(enum) { small: u8, big: u32 };
        \\const Message = struct { address: *const Address, data_ptr: [*]const u8, data_len: usize };
        \\const Batch = struct { messages: []Message, bytes: []u8 };
        \\fn run(_: ?*anyopaque, b: *Batch) void { b.bytes[0] = 42; }
        \\inline fn dispatch(b: *Batch, h: Handle) void { h.ops.run(h.ptr, b); }
        \\inline fn send(h: Handle, dest: *const Address, data: []const u8) error{Bad}!void {
        \\    var msg = Message{ .address = dest, .data_ptr = data.ptr, .data_len = data.len };
        \\    var temp = [_]u8{35};
        \\    var b = Batch{ .messages = (&msg)[0..1], .bytes = &temp };
        \\    dispatch(&b, h);
    ;
    const tail =
        \\    if (b.bytes[0] != 42) return error.Bad;
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    const h = Handle{ .ptr = null, .ops = &.{ .run = run } };
        \\    var dest = Address{ .small = 3 };
        \\    send(h, &dest, &bytes) catch return 0;
        \\    return 42;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ tail, "start", 42);
    inline for (.{
        "if (h.ptr != null) return error.Bad;",
        "dispatch(&b, h);",
        "msg.address = dest;",
        "msg.data_ptr = data.ptr;",
    }) |body| try testing.expectError(error.UnsupportedBody, s.begin(head ++ body ++ tail, "start"));
}

test "a checked dispatch can consume a caller-backed message slice through an expanded wrapper" {
    const head =
        \\const Handle = struct { ptr: ?*anyopaque, ops: *const Ops };
        \\const Ops = struct { run: *const fn (?*anyopaque, *Batch) void };
        \\const Message = struct { bytes: []const u8 };
        \\const Batch = struct { messages: []Message, bytes: []u8 };
        \\fn run(_: ?*anyopaque, b: *Batch) void { b.bytes[0] += b.messages[0].bytes[0]; }
        \\inline fn dispatch(b: *Batch, h: Handle) void { h.ops.run(h.ptr, b); }
        \\inline fn send(h: Handle, msgs: []Message) u8 {
        \\    var temp = [_]u8{35};
        \\    var b = Batch{ .messages = msgs, .bytes = &temp };
    ;
    const tail =
        \\    return b.bytes[0];
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    const h = Handle{ .ptr = null, .ops = &.{ .run = run } };
        \\    var msgs = [_]Message{.{ .bytes = &bytes }};
        \\    return send(h, &msgs);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "dispatch(&b, h);" ++ tail, "start", 42);
    inline for (.{
        "if (h.ptr != null) return 2; dispatch(&b, h);",
        "dispatch(&b, h); if (h.ptr != null) return 2;",
        "dispatch(&b, h); dispatch(&b, h);",
        "dispatch(&b, h); b.messages = msgs;",
    }) |body| {
        const edited = head ++ body ++ tail;
        try testing.expectError(error.UnsupportedBody, s.begin(edited, "start"));
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(edited, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    try tests.checkSource(&s, head ++ "dispatch(&b, h); b.bytes[0] -= 3;" ++ tail, "start", 39);
}

test "an expanded tuple writer rechecks a copied context on replay" {
    const head =
        \\const Context = struct { ptr: *anyopaque };
        \\const Options = struct { ctx: Context, n: *u8 };
        \\var saved: usize = 0;
        \\fn fill(T: type, out: *T, flag: bool, opts: Options) error{Bad}!void {
        \\    if (!flag) return error.Bad;
        \\    const p: *u8 = @ptrCast(opts.ctx.ptr);
        \\    out.* = .{ p.*, read(opts.n) };
        \\}
        \\export fn start() u8 {
        \\    const T = struct { u8, u8 };
        \\    var t: T = undefined;
        \\    var a: u8 = 7;
        \\    var b: u8 = 35;
        \\    fill(T, &t, true, .{ .ctx = .{ .ptr = &a }, .n = &b }) catch return 1;
        \\    return t[0] + t[1];
        \\}
        \\fn read(n: *u8) u8 {
    ;
    const tail = "return n.*; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ tail, "start", 42);
    const escape = head ++ "saved = @intFromPtr(n); " ++ tail;
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
}

test "an expanded union writer rechecks a copied context on replay" {
    const head =
        \\const Options = struct { ctx: *anyopaque, n: *u8 };
        \\var saved: usize = 0;
        \\fn fill(T: type, out: *T, opts: Options) error{Bad}!void {
        \\    const p: *u8 = @ptrCast(opts.ctx);
        \\    out.* = .{ .sum = p.* + read(opts.n) };
        \\}
        \\fn make(T: type, opts: Options) error{Bad}!T {
        \\    var t: T = undefined;
        \\    try fill(T, &t, opts);
        \\    return t;
        \\}
        \\export fn start() u8 {
        \\    const T = union { flag: bool, sum: u8 };
        \\    var a: u8 = 7;
        \\    var b: u8 = 35;
        \\    const t = make(T, .{ .ctx = &a, .n = &b }) catch return 1;
        \\    return t.sum;
        \\}
        \\fn read(n: *u8) u8 {
    ;
    const tail = "return n.*; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ tail, "start", 42);
    const escape = head ++ "saved = @intFromPtr(n); " ++ tail;
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
}

test "a reflected union slice output cannot publish a local array" {
    const head =
        \\fn make(T: type) error{Bad}!T {
        \\    var u: T = undefined;
        \\    fill(T, &u);
        \\    return u;
        \\}
        \\fn fill(T: type, out: *T) void {
        \\    init(out);
        \\}
        \\fn init(out: anytype) void {
        \\    const info = @typeInfo(@TypeOf(out.*)).@"union";
        \\    out.* = @unionInit(@TypeOf(out.*), info.field_names[1], undefined);
        \\    write(&@field(out.*, info.field_names[1]));
        \\}
        \\fn write(dst: anytype) void {
    ;
    const tail =
        \\}
        \\export fn start() u8 {
        \\    const U = union(enum) { empty, data: []const u8 };
        \\    const u = make(U) catch return 1;
        \\    return u.data[1];
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "dst.* = \"a*\";" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var local = [_]u8{ 1, 42 }; dst.* = &local;" ++ tail, "start"));
}

test "a guarded stack escape identifies the retaining call after an early cleanup" {
    const head =
        \\const View = struct { bytes: []const u8, n: u8 };
        \\var saved: usize = 0;
        \\fn finish(v: *View, bytes: []const u8, keep: []const u8) void { v.n = bytes[0]; v.bytes = keep; }
        \\inline fn send(v: *View, bytes: []const u8) void { put(v, bytes); }
        \\export fn start() u8 { var v = View{ .bytes = "#", .n = 0 }; return run(&v); }
        \\fn run(v: *View) u8 {
        \\    var data = [_]u8{42};
        \\    defer finish(v, &data, "!");
        \\    if (data[0] == 0) return 1;
        \\    send(v, &data);
        \\    return v.n;
        \\}
        \\fn put(v: *View, bytes: []const u8) void { v.n = bytes[0];
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "}", "start", 42);
    const escape = head ++ "saved = @intFromPtr(bytes.ptr); }";
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    try testing.expectEqual(10, s.diagnostic.?.location.line);
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
}

test "an expanded writer with a local handle rechecks escaping addresses" {
    const head =
        \\const Handle = struct { ctx: *anyopaque };
        \\const Writer = struct {
        \\    n: u8,
        \\    inline fn send(w: *Writer, h: Handle, data: []const u8) void {
        \\        put(w, h, data);
        \\    }
        \\};
        \\var saved: usize = 0;
        \\export fn start() u8 {
        \\    var w = Writer{ .n = 0 };
        \\    var sink = Writer{ .n = 7 };
        \\    var data = [_]u8{35};
        \\    w.send(.{ .ctx = &sink }, &data);
        \\    return w.n;
        \\}
        \\fn put(w: *Writer, h: Handle, data: []const u8) void {
        \\    const src: *Writer = @ptrCast(@alignCast(h.ctx));
        \\    w.n = src.n + data[0];
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "}", "start", 42);
    const escape = head ++ "saved = @intFromPtr(w); }";
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
}

test "an expanded byte writer can store a descriptor inside its local frame" {
    const head =
        \\const Handle = struct { ctx: *anyopaque };
        \\const Writer = struct {
        \\    bytes: []const u8,
        \\    inline fn send(w: *Writer, h: Handle, data: []const u8) void {
        \\        put(w, h, data[0]);
        \\    }
        \\};
        \\var saved: usize = 0;
        \\export fn start() u8 {
        \\    var w = Writer{ .bytes = "!" };
        \\    var sink = Writer{ .bytes = "#" };
        \\    var data = [_]u8{7};
        \\    w.send(.{ .ctx = &sink }, &data);
        \\    return w.bytes[0] + data[0];
        \\}
        \\fn put(w: *Writer, h: Handle, b: u8) void {
        \\    const src: *Writer = @ptrCast(@alignCast(h.ctx));
        \\    if (b == 7) w.bytes = src.bytes;
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "}", "start", 42);
    const escape = head ++ "saved = @intFromPtr(w); }";
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
}

test "an expanded writer can publish static inputs only while every caller supplies them" {
    const head =
        \\const Handle = struct { ctx: *anyopaque };
        \\const Writer = struct {
        \\    n: u8,
        \\    inline fn send(w: *Writer, h: Handle, data: []const u8) void {
        \\        put(w, h, data);
        \\    }
        \\};
        \\var saved: usize = 0;
        \\fn put(w: *Writer, h: Handle, data: []const u8) void {
        \\    const src: *Writer = @ptrCast(@alignCast(h.ctx));
        \\    w.n = src.n + data[0];
        \\}
        \\fn run(data: []const u8) u8 {
        \\    var w = Writer{ .n = 0 };
        \\    var sink = Writer{ .n = 7 };
        \\    var bytes = [_]u8{data[0]};
        \\    while (w.n == 0) w.send(.{ .ctx = &sink }, &bytes);
        \\    saved = @intFromPtr(data.ptr);
        \\    return w.n;
        \\}
        \\export fn start() u8 {
        \\    const first = run("#");
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "return first + run(\"!\"); }", "start", 82);
    const global = "var storage = [_]u8{33};" ++ head ++ "return first + run(&storage); }";
    try tests.checkSource(&s, global, "start", 82);
    const edit = head ++ "var bytes = [_]u8{33}; return first + run(&bytes); }";
    try testing.expectError(error.UnsupportedBody, s.begin(edit, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(edit, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, global, "start", 82);
}

test "an expanded loop forwards bytes but cannot publish the writer through a handle" {
    const head =
        \\const Handle = struct { ctx: *anyopaque };
        \\const Sink = struct { address: usize };
        \\const Writer = struct { n: u8 };
        \\export fn start() u8 {
        \\    var sink = Sink{ .address = 0 };
        \\    return run(.{ .ctx = &sink });
        \\}
        \\fn run(h: Handle) u8 {
        \\    var w = Writer{ .n = 0 };
        \\    var data = [_]u8{ 7, 35 };
        \\    var i: usize = 0;
        \\    while (i < data.len) : (i += 1) {
        \\        send(h, &w, &data, i) catch return 1;
        \\    }
        \\    return w.n;
        \\}
        \\inline fn send(h: Handle, w: *Writer, data: []const u8, i: usize) error{Bad}!void {
        \\    try put(w, h, data[i]);
        \\}
        \\fn put(w: *Writer, h: Handle, b: u8) error{Bad}!void {
        \\    w.n += b;
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "_ = h; }", "start", 42);
    const escape = head ++ "const dst: *Sink = @ptrCast(@alignCast(h.ctx)); dst.address = @intFromPtr(w); }";
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    try testing.expectEqual(12, s.diagnostic.?.location.line); // The loop loan, not the helper body.
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
}

test "an expanded writer call lends a slice in options alongside a handle" {
    const head =
        \\const Handle = struct { ctx: *anyopaque };
        \\const Writer = struct { n: u8 };
        \\const Options = struct { bytes: []const u8 };
        \\var n: u8 = 7;
        \\var saved: usize = 0;
        \\export fn start() u8 {
        \\    const h = Handle{ .ctx = &n };
        \\    var w = Writer{ .n = 1 };
        \\    var bytes = [_]u8{35};
        \\    send(h, &w, .{ .bytes = &bytes }) catch return 1;
        \\    return w.n;
        \\}
        \\inline fn send(h: Handle, w: *Writer, opts: Options) error{Empty}!void {
        \\    if (opts.bytes.len == 0) return error.Empty;
        \\    write(h, w, opts);
        \\}
        \\fn write(h: Handle, w: *Writer, opts: Options) void {
        \\    const value: *u8 = @ptrCast(h.ctx);
        \\    w.n = value.* + opts.bytes[0];
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "}", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(opts.bytes.ptr); }", "start"));
}

test "an expanded reader call lends a copied handle alongside options" {
    const prefix =
        \\const Handle = struct { ctx: *anyopaque };
        \\const Reader = struct { bytes: [2]u8 };
        \\const Options = struct { offset: u8 };
        \\var saved: usize = 0;
    ;
    const body =
        \\    var reader = Reader{ .bytes = .{ 65, 33 } };
        \\    return parse(h, &reader, .{ .offset = 2 }) catch return 1;
        \\}
        \\inline fn parse(h: Handle, r: *Reader, opts: Options) error{Empty}!u8 {
        \\    if (r.bytes[0] == 0) return error.Empty;
        \\    return read(h, r) + opts.offset;
        \\}
        \\fn read(h: Handle, r: *Reader) u8 {
        \\    const value: *u8 = @ptrCast(h.ctx);
    ;
    const tail = "return value.* + r.bytes[1]; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        \\export fn start() u8 {
        \\    var n: u8 = 7;
        \\    return run(.{ .ctx = &n });
        \\}
        \\fn run(h: Handle) u8 {
        ,
        \\var n: u8 = 7;
        \\export fn start() u8 {
        \\    const h = Handle{ .ctx = &n };
        \\    var scratch: u8 = 0;
        \\    saved = @intFromPtr(&scratch);
        ,
    }) |setup| {
        const head = prefix ++ setup ++ body;
        try tests.checkSource(&s, head ++ tail, "start", 42);
        try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(r);" ++ tail, "start"));
        try tests.checkSource(&s, head ++ tail, "start", 42);
    }
}

test "an expanded call lends a named reader beside a copied handle" {
    const head =
        \\const Io = struct { ctx: *anyopaque, send: *const fn (*anyopaque, []const u8) void };
        \\const Reader = struct { buf: []u8, take: *const fn (*Reader) u8 };
        \\fn take(r: *Reader) u8 { return r.buf[0]; }
        \\fn send(p: *anyopaque, bytes: []const u8) void {
        \\    const out: *u8 = @ptrCast(p);
        \\    out.* = bytes[0];
        \\}
        \\inline fn parse(io: Io, r: *Reader) u8 {
        \\    const x = r.take(r);
    ;
    const tail =
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    var out: u8 = 0;
        \\    const x = read(.{ .ctx = &out, .send = send });
        \\    return x + out;
        \\}
        \\fn read(io: Io) u8 {
        \\    var buf = [_]u8{7};
        \\    var reader = Reader{ .buf = &buf, .take = take };
        \\    return parse(io, &reader);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "io.send(io.ctx, r.buf);" ++ tail, "start", 14);
    const temporary = head ++ "io.send(io.ctx, &.{x});" ++ tail;
    try testing.expectError(error.UnsupportedBody, s.begin(temporary, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(temporary, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, head ++ "io.send(io.ctx, \"!\");" ++ tail, "start", 40);
}

test "forwarded fallible byte slice checks which tuple input reaches the return slot" {
    const head =
        \\fn select(args: anytype) error{Bad}![]const u8 {
        \\    if (args[0][0] == 0) return error.Bad;
        \\    return args[
    ;
    const tail =
        \\];
        \\}
        \\fn make(base: []const u8) error{Bad}![]const u8 {
        \\    var prefix = [_]u8{ 7, 9 };
        \\    return select(.{ prefix[0..], base });
        \\}
        \\export fn start() u8 {
        \\    const name = make("*") catch return 1;
        \\    return name[0];
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "1" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "0" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "1" ++ tail, "start", 42);
}

test "returned aligned header borrows incoming bytes but cannot escape local bytes" {
    const head =
        \\const Header = extern struct { n: u32 };
        \\const Message = struct { header: *align(4) Header };
        \\const Reader = struct {
        \\    bytes: []align(4) u8,
        \\    fn get(r: *Reader) ?Message {
        \\        if (r.bytes.len < 4) return null;
    ;
    const tail =
        \\        return .{ .header = h };
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var bytes: [4]u8 align(4) = .{ 13, 0, 0, 0 };
        \\    var r = Reader{ .bytes = &bytes };
        \\    const msg = r.get() orelse return 1;
        \\    return msg.header.n;
        \\}
    ;
    const safe = head ++ "const h: *align(4) Header = @ptrCast(r.bytes.ptr);" ++ tail;
    const escape = head ++
        \\        var local: [4]u8 align(4) = undefined;
        \\        const reader = Reader{ .bytes = &local };
        \\        const h: *align(4) Header = @ptrCast(reader.bytes.ptr);
    ++ tail;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, safe, "start", 13);
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    try tests.checkSource(&s, safe, "start", 13);
}

test "returned method fields distinguish incoming bytes from a local sibling" {
    const head =
        \\const View = struct { bytes: []const u8 };
        \\const Result = struct { view: View, bytes: []const u8 };
        \\const Owner = struct {
        \\    bytes: []const u8,
        \\    fn read(o: *Owner) View { return .{ .bytes = o.bytes }; }
        \\    fn get(o: *Owner) []const u8 { return o.bytes; }
        \\};
        \\const State = struct { other: []const u8, owner: Owner };
        \\export fn start() u8 {
        \\    const r = run("AB");
        \\    return r.view.bytes[1] + r.bytes[0];
        \\}
        \\fn run(data: []const u8) Result {
        \\    var buf = [_]u8{ 17, 18 };
        \\    var state = State{
    ;
    const tail =
        \\    };
        \\    return .{ .view = state.owner.read(), .bytes = state.owner.get() };
        \\}
    ;
    const safe = head ++ ".other = &buf, .owner = .{ .bytes = data }" ++ tail;
    const escape = head ++ ".other = data, .owner = .{ .bytes = &buf }" ++ tail;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, safe, "start", 131);
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    try tests.checkSource(&s, safe, "start", 131);
}

test "an embedded receiver with local bytes rechecks publication beside an incoming handle" {
    const head =
        \\const Handle = struct { ctx: *anyopaque };
        \\const Owner = struct { n: usize, reader: Reader };
        \\var saved: usize = 0;
        \\export fn start() u8 {
        \\    var out: u8 = 5;
        \\    return run(.{ .ctx = &out });
        \\}
        \\fn run(h: Handle) u8 {
        \\    var buf = [_]u8{ 7, 42 };
        \\    var owner = Owner{ .n = 1, .reader = .{ .bytes = &buf } };
        \\    owner.reader.read(h);
        \\    return buf[0];
        \\}
        \\const Reader = struct {
        \\    bytes: []u8,
        \\    inline fn read(r: *Reader, h: Handle) void {
        \\        const src: *u8 = @ptrCast(h.ctx);
        \\        r.bytes[0] += src.*;
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "} };", "start", 12);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(r); } };", "start"));
    try tests.checkSource(&s, head ++ "} };", "start", 12);
}

test "forwarding a copied handle beside an embedded reader rechecks the helper" {
    const head =
        \\const Handle = struct { ctx: *anyopaque, send: *const fn (*anyopaque, []const u8) void };
        \\const Reader = struct { bytes: []u8 };
        \\const Owner = struct { n: usize, reader: Reader };
        \\fn send(_: *anyopaque, _: []const u8) void {}
        \\export fn start() u8 {
        \\    var out: u8 = 0;
        \\    return run(.{ .ctx = &out, .send = send });
        \\}
        \\fn run(h: Handle) u8 {
        \\    var buf = [_]u8{ 7, 42 };
        \\    var owner = Owner{ .n = 1, .reader = .{ .bytes = &buf } };
        \\    return parse(h, &owner.reader);
        \\}
        \\inline fn parse(h: Handle, r: *Reader) u8 { return relay(h, r.bytes); }
        \\fn relay(h: Handle, bytes: []const u8) u8 {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "_ = h; return bytes[1]; }", "start", 42);
    const edit = head ++ "h.send(h.ctx, bytes); return bytes[1]; }";
    try testing.expectError(error.UnsupportedBody, s.begin(edit, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(edit, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, head ++ "_ = h; return bytes[0]; }", "start", 7);
}

test "an expanded inferred error edge can leave an incoming handle unused" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const H = struct { ptr: *anyopaque };
        \\fn read(h: H, bytes: []u8) !void {
        \\    _ = h;
        \\    if (bytes[0] == 0) return error.Empty;
        \\    bytes[1] = bytes[0] + 7;
        \\}
        \\fn use(h: H) u8 {
        \\    var b = [_]u8{ 35, 0 };
        \\    read(h, &b) catch |e| switch (e) { error.Empty => return 0 };
        \\    return b[1];
        \\}
        \\export fn start() u8 { var n: u8 = 0; return use(.{ .ptr = &n }); }
    , "start", 42);
}

test "expanded calls follow a fresh receiver's selected method on replay" {
    const head =
        \\var saved: []const u8 = "";
        \\const Ops = struct { put: *const fn (*Sink) void, unused: *const fn (*Sink) void = publish };
        \\const Sink = struct {
        \\    ops: *const Ops,
        \\    bytes: []u8,
        \\    fn init(bytes: []u8) Sink { return .{ .ops = &.{ .put = put }, .bytes = bytes }; }
        \\    inline fn print(s: *Sink) void { prepare(s); s.write(); }
        \\    fn write(s: *Sink) void { s.ops.put(s); }
        \\};
        \\fn save(bytes: []u8) void { saved = bytes; }
        \\fn publish(s: *Sink) void { saved = s.bytes; s.bytes = s.bytes[1..]; }
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 1, 2 };
        \\    var sink = Sink.init(&buf);
        \\    sink.print();
        \\    return buf[0];
        \\}
        \\fn put(s: *Sink) void {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prepare = "fn prepare(s: *Sink) void { s.bytes[0] = 1; }";
    try tests.checkSource(&s, head ++ "s.bytes[0] = 42; }" ++ prepare, "start", 42);
    try tests.checkSource(&s, head ++ "s.bytes[0] = 7; }" ++ prepare, "start", 7);
    try testing.expect(s.committed.?.reused > 0);
    inline for (.{
        "saved = s.bytes; }" ++ prepare,
        "save(s.bytes); }" ++ prepare,
        "publish(s); }" ++ prepare,
        "s.ops = &.{ .put = publish }; }" ++ prepare,
        "s.bytes[0] = 7; } fn prepare(s: *Sink) void { s.ops = &.{ .put = publish }; }",
    }) |edit| {
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, s.begin(head ++ edit, "start"));
        try testing.expectError(error.UnsupportedBody, fresh.begin(head ++ edit, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    try tests.checkSource(&s, head ++ "s.bytes[0] = 42; }" ++ prepare, "start", 42);
}

test "an expanded loop can save a row in local output but not in caller output" {
    const head =
        \\const Input = struct { bytes: []const u8 };
        \\const Output = struct { saved: ?*Row = null, bytes: []const u8, n: u8 = 0 };
        \\fn save(out: *Output, input: Input, n: u8) void { out.bytes = input.bytes; out.n = n; }
        \\fn remember(out: *Output, row: *Row) void { out.saved = row; }
        \\const Row = struct {
        \\    n: u8,
        \\    fn init(n: u8) Row { return .{ .n = n }; }
        \\    inline fn copy(row: *Row, input: Input, out: *Output) void {
    ;
    const local =
        \\    }
        \\};
        \\fn run(input: Input) u8 {
        \\    var row = Row.init(7);
        \\    var out = Output{ .bytes = "!" };
        \\    var i: u8 = 0;
        \\    while (i < 2) : (i += 1) row.copy(input, &out);
        \\    row.n = 11;
        \\    if (out.saved) |saved| return saved.n + out.bytes[0];
        \\    return out.n + out.bytes[0];
        \\}
        \\export fn start() u8 { return run(.{ .bytes = "#" }); }
    ;
    const external =
        \\    }
        \\};
        \\fn run(input: Input, out: *Output) u8 {
        \\    var row = Row.init(7);
        \\    var i: u8 = 0;
        \\    while (i < 2) : (i += 1) row.copy(input, out);
        \\    return out.n;
        \\}
        \\export fn start() u8 {
        \\    var out = Output{ .bytes = "!" };
        \\    return run(.{ .bytes = "#" }, &out);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const copy = head ++ "save(out, input, row.n);";
    const scalar = head ++ "out.n = row.n + input.bytes[0];";
    const remember = "remember(out, row);";
    try tests.checkSource(&s, copy ++ local, "start", 42);
    try tests.checkSource(&s, copy ++ remember ++ local, "start", 46);
    try tests.checkSource(&s, scalar ++ external, "start", 42);
    const escape = scalar ++ remember ++ external;
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, copy ++ remember ++ local, "start", 46);
    try tests.checkSource(&s, copy ++ local, "start", 42);
}

test "an expanded borrow checks its own stores and calls on replay" {
    const head =
        \\const View = struct { bytes: []const u8, n: u8 };
        \\export fn start() u8 {
        \\    var v = View{ .bytes = "!", .n = 0 };
        \\    run(&v, "#");
        \\    return v.n + v.bytes[0];
        \\}
        \\fn run(v: *View, keep: []const u8) void {
        \\    var local = [_]u8{ 1, 7 };
        \\    v.bytes = keep;
        \\    read(v, &local);
        \\}
        \\inline fn read(v: *View, bytes: []const u8) void {
    ;
    const relay = head ++ "helper(v, bytes); } fn helper(v: *View, bytes: []const u8) void {";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, relay ++ "v.n = bytes[1]; }", "start", 42);
    inline for (.{ head, relay }) |prefix| {
        const source = prefix ++ "const alias = bytes[1..]; v.bytes = alias; }";
        try testing.expectError(error.UnsupportedBody, s.begin(source, "start"));
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(source, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    try tests.checkSource(&s, relay ++ "v.n = bytes[0]; }", "start", 36);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "an expanded setter receives only incoming bytes while a sibling can publish on replay" {
    const head =
        \\const View = struct { bytes: []const u8, n: u8 };
        \\export fn start() u8 {
        \\    var v = View{ .bytes = "!", .n = 0 };
        \\    run(&v, "#");
        \\    return v.n + v.bytes[0];
        \\}
        \\fn run(v: *View, keep: []const u8) void {
        \\    var local = [_]u8{ 1, 7 };
        \\    read(v, &local, keep);
        \\}
        \\fn save(v: *View, bytes: []const u8) void { v.bytes = bytes; }
        \\inline fn read(v: *View, bytes: []const u8, keep: []const u8) void {
    ;
    const calls = "save(v, keep); helper(v, bytes[1..]);";
    inline for (.{ "if (keep.len != 0) {", "var i: usize = 0; while (i < keep.len) : (i += 1) {" }) |open| {
        inline for (.{ calls ++ open ++ " v.n += 0; }", open ++ calls ++ " }", open ++ " v.n += 0; }" ++ calls }) |body| {
            const prefix = head ++ body ++ "} fn helper(v: *View, bytes: []const u8) void {";
            var s = Session.init(testing.allocator);
            defer s.deinit();
            try tests.checkSource(&s, prefix ++ "v.n = bytes[0]; }", "start", 42);
            const edit = prefix ++ "v.bytes = bytes; }";
            try testing.expectError(error.UnsupportedBody, s.begin(edit, "start"));
            var fresh = Session.init(testing.allocator);
            defer fresh.deinit();
            try testing.expectError(error.UnsupportedBody, fresh.begin(edit, "start"));
            try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
            try tests.checkSource(&s, prefix ++ "v.n = bytes[0] + 1; }", "start", 43);
            try testing.expectEqual(2, s.committed.?.reused);
        }
    }
}

test "a fallible group launch needs completion even when a later submission fails" {
    const io =
        \\const Io = @This();
        \\const Pool = @import("Io/Threaded.zig");
        \\userdata: ?*anyopaque,
        \\vtable: *const Table,
        \\pub const Alignment = enum(u6) { eight = 3, _ };
        \\pub const Failure = error{Busy};
        \\const Table = struct {
        \\    a: usize, b: usize, c: usize, d: usize, e: usize,
        \\    groupAsync: *const fn (?*anyopaque, *Group, []const u8, Alignment, *const fn (*const anyopaque) void) void,
        \\    groupConcurrent: *const fn (?*anyopaque, *Group, []const u8, Alignment, *const fn (*const anyopaque) void) Failure!void,
        \\    groupCancel: *const fn (?*anyopaque, *Group) void,
        \\};
        \\pub fn instance() Io {
        \\    return .{ .userdata = null, .vtable = &.{ .a = 0, .b = 0, .c = 0, .d = 0, .e = 0,
        \\        .groupAsync = Pool.groupAsync, .groupConcurrent = Pool.groupConcurrent, .groupCancel = Pool.groupCancel } };
        \\}
        \\fn Params(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| types[i] = param.?;
        \\    return @Tuple(&types);
        \\}
        \\pub const Group = struct {
        \\    token: usize, pad: usize,
        \\    pub fn async(g: *Group, io: Io, function: anytype, args: Params(@TypeOf(function))) void {
        \\        const Args = @TypeOf(args);
        \\        const Entry = struct {
        \\            fn start(src: *const anyopaque) void {
        \\                const in: *const Args = @ptrCast(@alignCast(src));
        \\                @call(.auto, function, in.*);
        \\            }
        \\        };
        \\        io.vtable.groupAsync(io.userdata, g, @ptrCast(&args), .eight, Entry.start);
        \\    }
        \\    pub fn concurrent(g: *Group, io: Io, function: anytype, args: Params(@TypeOf(function))) Failure!void {
        \\        const Args = @TypeOf(args);
        \\        const Entry = struct {
        \\            fn start(src: *const anyopaque) void {
        \\                const in: *const Args = @ptrCast(@alignCast(src));
        \\                @call(.auto, function, in.*);
        \\            }
        \\        };
        \\        return io.vtable.groupConcurrent(io.userdata, g, @ptrCast(&args), .eight, Entry.start);
        \\    }
        \\    pub fn cancel(g: *Group, io: Io) void { io.vtable.groupCancel(io.userdata, g); }
        \\};
    ;
    const pool_body =
        \\const Io = @import("../Io.zig");
        \\pub fn io(n: *usize) Io { var handle = Io.instance(); handle.userdata = n; return handle; }
        \\var pending: ?*Io.Group = null;
        \\pub fn groupAsync(ctx: ?*anyopaque, g: *Io.Group, in: []const u8, _: Io.Alignment, task: *const fn (*const anyopaque) void) void {
        \\    groupCancel(ctx, g);
        \\    pending = g;
        \\    const word: *const usize = @ptrCast(@alignCast(in.ptr));
        \\    g.pad = word.*;
        \\    g.token = @intFromPtr(task);
        \\}
    ;
    const concurrent_body =
        \\pub fn groupConcurrent(_: ?*anyopaque, g: *Io.Group, in: []const u8, _: Io.Alignment, task: *const fn (*const anyopaque) void) Io.Failure!void {
        \\    if (g.token != 0) return error.Busy;
        \\    const word: *const usize = @ptrCast(@alignCast(in.ptr));
        \\    g.pad = word.*;
        \\    g.token = @intFromPtr(task);
        \\}
        \\pub fn groupCancel(_: ?*anyopaque, g: *Io.Group) void {
        \\    pending = null;
        \\    cancelId(@intFromPtr(g) >> 3);
        \\    if (g.token == 0) return;
        \\    const task: *const fn (*const anyopaque) void = @ptrFromInt(g.token);
        \\    const word = g.pad;
        \\    task(&word);
        \\    g.token = 0;
        \\}
        \\var status: usize = 1;
        \\fn cancelId(id: usize) void {
        \\    _ = @cmpxchgStrong(usize, &status,
    ;
    const replacement = ", (id << 3) | 2, .monotonic, .monotonic); }";
    const concurrent_pool = concurrent_body ++ "(id << 3) | 1" ++ replacement;
    const pool = pool_body ++ concurrent_pool;
    const head =
        \\const Io = @import("std").Io;
        \\const Item = struct { n: u32 };
        \\var result: u32 = 0;
        \\fn add(item: *Item) void { result = item.n + 2; }
        \\export fn start() u32 { run(Io.instance()) catch return result; return 1; }
        \\fn run(io: Io) Io.Failure!void {
        \\    var item = Item{ .n = 40 };
        \\    var group: Io.Group = .{ .token = 0, .pad = 0 };
    ;
    const submit = "for (0..2) |_| { try group.concurrent(io, add, .{&item}); }";
    const safe = head ++ "defer group.cancel(io);" ++ submit ++ "}";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = safe },
        .{ .path = "std:std.zig", .bytes = "pub const Io = @import(\"Io.zig\");" },
        .{ .path = "std:Io.zig", .bytes = io },
        .{ .path = "std:Io/Threaded.zig", .bytes = pool },
    };
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    const first = "group.concurrent(io, add, .{&item}) catch |err| switch (err) { error.Busy => return err };";
    const done = "group.cancel(io); return error.Busy; }";
    files[0].bytes = head ++ first ++ done;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++
        \\    item.n += 2;
        \\    var values: [5]u32 = @splat(item.n);
        \\    try group.concurrent(io, read, .{&values[3]});
        \\    group.cancel(io);
        \\    return error.Busy;
        \\}
        \\fn read(n: *u32) void { result = n.*; }
    ;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ first ++ "try group.concurrent(io, add, .{&item});" ++ done;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    // The async task remains pending when the pool rejects the next launch.
    const mixed = "group.async(io, add, .{&item});" ++ first ++ done;
    files[0].bytes = head ++ mixed;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = head ++ "defer group.cancel(io);" ++ mixed;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "group.concurrent(io, add, .{&item}) catch { group.cancel(io); return error.Busy; }; }";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = head ++ submit ++ "group.cancel(io); }";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = head ++ "defer group.cancel(io); for (0..2) |_| { item.n += 1; var copy = item; try group.concurrent(io, add, .{&copy}); } }";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes =
        \\const Io = @import("std").Io;
        \\const Result = struct { n: u32 align(64) };
        \\var value: u32 = 0;
        \\fn fill(out: *Result) void {
        \\    out.n = if (@intFromPtr(out) % 64 == 0) 42 else 1;
        \\}
        \\export fn start() u32 { run(Io.instance()) catch return 2; return value; }
        \\fn run(io: Io) Io.Failure!void {
        \\    var group: Io.Group = .{ .token = 0, .pad = 0 };
        \\    var result: Result = .{ .n = 0 };
        \\    defer group.cancel(io);
        \\    try group.concurrent(io, fill, .{&result});
        \\    group.cancel(io);
        \\    value = result.n;
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Io = @import(\"Io.zig\"); pub const Pool = @import(\"Io/Threaded.zig\");";
    const multiple =
        \\const Io = @import("std").Io;
        \\const Item = struct { n: *u32 };
        \\var result: u32 = 0;
        \\fn add(item: *Item) void { if (item.n.* == 40) result = 42; }
        \\export fn start() u32 { var n: usize = 1; run(&n) catch return result; return 1; }
        \\fn run(n: *usize) Io.Failure!void {
        \\    const io = @import("std").Pool.io(n);
        \\    var value: u32 = 0;
        \\    var item = Item{ .n = &value };
        \\    var group: Io.Group = .{ .token = 0, .pad = 0 };
    ;
    const submissions =
        \\    const values = [_]u32{ 7, 40 };
        \\    value = values[n.*];
        \\    for (0..2) |_| {
        \\        try group.concurrent(io, add, .{&item});
        \\        try group.concurrent(io, sub, .{&item});
        \\    }
        \\    if (@returnAddress() == 0) return error.Busy;
    ;
    const scoped = multiple ++ "defer group.cancel(io);" ++ submissions ++ "}";
    const sub = "fn sub(item: *Item) void { item.n.* = 38; }";
    files[0].bytes = scoped ++ sub;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = multiple ++ submissions ++ "group.cancel(io); }" ++ sub;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = scoped ++ "var saved: ?*Item = null; fn sub(item: *Item) void { saved = item; }";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    const fixed =
        \\const Io = @import("std").Io;
        \\const Pool = @import("std").Pool;
        \\var state: usize = 0;
        \\var result: u32 = 0;
        \\export fn start() u32 { run(); return result; }
        \\fn run() void {
        \\    const io: Io = .{ .userdata = &state, .vtable = &.{ .a = 0, .b = 0, .c = 0, .d = 0, .e = 0,
        \\        .groupAsync = Pool.groupAsync, .groupConcurrent = Pool.groupConcurrent, .groupCancel = Pool.groupCancel } };
        \\    var n: u32 = 14;
        \\    var group: Io.Group = .{ .token = 0, .pad = 0 };
        \\    for (0..3) |_| group.async(io, add, .{&n});
    ;
    const finish = "group.cancel(io); }";
    const add = "fn add(n: *u32) void { result += n.*; }";
    files[0].bytes = fixed ++ finish ++ add;
    try tests.checkFiles(&s, &files, "start", 42);
    // Changing only the comparison can turn a tag update into publication.
    inline for (.{ "1", "(id << 4) | 1", "(id << 3) | 9", "((id +% 1) << 3) | 1" }) |expected| {
        files[3].bytes = pool_body ++ concurrent_body ++ expected ++ replacement;
        try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    }
    files[3].bytes = pool;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = fixed ++ "}" ++ add;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = fixed ++ finish ++ "var saved: ?*u32 = null; fn add(n: *u32) void { saved = n; }";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    // Run the outer task eagerly and leave its child pending until cancel.
    files[3].bytes =
        \\const Io = @import("../Io.zig");
        \\var pending: ?*Io.Group = null;
        \\pub fn groupAsync(_: ?*anyopaque, g: *Io.Group, in: []const u8, _: Io.Alignment, task: *const fn (*const anyopaque) void) void {
        \\    pending = g;
        \\    task(in.ptr);
        \\}
    ++ concurrent_pool;
    const empty = "_ = &item; group.async(io, noArgs, .{});";
    const no_args = "fn noArgs() void { result = 42; }";
    files[0].bytes = head ++ empty ++ done ++ no_args;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ empty ++ "try group.concurrent(io, add, .{&item});" ++ done ++ no_args;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    const nested =
        \\fn child(n: usize) void { if (n == 42) result = 42; }
        \\var saved: ?*Io.Group = null;
        \\fn spawn(io: Io, g: *Io.Group) void {
        \\    g.concurrent(io, child, .{42}) catch {};
    ;
    const outer = "_ = &item; group.async(io, spawn, .{io, &group});";
    const complete = head ++ "defer group.cancel(io);" ++ outer ++ "return error.Busy; }" ++ nested;
    files[0].bytes = complete ++ "}";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = complete ++ "saved = g; }";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = complete ++ "g.cancel(io); }";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = complete ++ "var local = Item{ .n = 40 }; g.concurrent(io, add, .{&local}) catch {}; }";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = head ++ outer ++ "return error.Busy; }" ++ nested ++ "}";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = head ++ "group.cancel(io);" ++ outer ++ "}" ++ nested ++ "}";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = head ++ outer ++ "try group.concurrent(io, add, .{&item});" ++ done ++ nested ++ "}";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = head ++ outer ++ "group.cancel(io); if (result != 42) return error.Busy; }" ++ nested ++ "}";
    try tests.checkFiles(&s, &files, "start", 1);
    files[3].bytes = pool;
    files[0].bytes = safe;
    try tests.checkFiles(&s, &files, "start", 42);

    const select_io = io ++
        \\var saved: usize = 0;
        \\pub fn Select(comptime U: type) type {
        \\    return struct {
        \\        io: Io, group: Group, buffer: []U,
        \\        const S = @This();
        \\        pub fn init(handle: Io, buffer: []U) S {
        \\            return .{ .io = handle, .group = .{ .token = 0, .pad = 0 }, .buffer = buffer };
        \\        }
        \\        pub fn async(s: *S, function: anytype, args: Params(@TypeOf(function))) void {
        \\            const Context = struct {
        \\                select: *S,
        \\                args: @TypeOf(args),
        \\                fn start(ptr: *const anyopaque) void {
        \\                    const ctx: *const @This() = @ptrCast(@alignCast(ptr));
        \\                    ctx.select.buffer[0] = @call(.auto, function, ctx.args);
    ;
    const select_tail =
        \\                }
        \\            };
        \\            const ctx: Context = .{ .select = s, .args = args };
        \\            s.io.vtable.groupAsync(s.io.userdata, &s.group, @ptrCast(&ctx), .eight, Context.start);
        \\        }
        \\        pub fn await(s: *S) void { _ = s; }
        \\        pub fn cancelDiscard(s: *S) void { s.io.vtable.groupCancel(s.io.userdata, &s.group); }
        \\    };
        \\}
    ;
    files[2].bytes = select_io ++ select_tail;
    const select =
        \\const Io = @import("std").Io;
        \\const U = u32;
        \\fn get() u32 { return 42; }
        \\export fn start() u32 { return run(Io.instance()); }
        \\fn run(io: Io) u32 {
        \\    var buffer = [_]U{0};
        \\    var sel: Io.Select(U) = .init(io, &buffer);
        \\    sel.async(get, .{});
    ;
    const cancel = "sel.cancelDiscard(); return buffer[0]; }";
    files[0].bytes = select ++ cancel;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = select ++ "sel.await(); if (@returnAddress() != 0) return 1;" ++ cancel;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = select ++ cancel;
    files[2].bytes = select_io ++ "saved = @intFromPtr(ctx.select);" ++ select_tail;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
}

test "a scoped future rechecks completion and task publication on replay" {
    const io =
        \\const Io = @This();
        \\userdata: ?*anyopaque,
        \\vtable: *const Table,
        \\pub const Handle = opaque {};
        \\pub const Alignment = enum(u6) { one, two, four, eight, _ };
        \\const Table = struct {
        \\    pad: usize = 0,
        \\    async: *const fn (?*anyopaque, []u8, Alignment, []const u8, Alignment, *const fn (*const anyopaque, *anyopaque) void) ?*Handle,
        \\    concurrent: *const fn (?*anyopaque, usize, Alignment, []const u8, Alignment, *const fn (*const anyopaque, *anyopaque) void) error{Busy}!*Handle,
        \\    await: *const fn (?*anyopaque, *Handle, []u8, Alignment) void,
        \\};
        \\pub fn instance() Io { return .{ .userdata = null, .vtable = &.{ .pad = 0, .async = Pool.async, .concurrent = Pool.concurrent, .await = Join.await } }; }
        \\pub fn Future(T: type) type {
        \\    return struct {
        \\        handle: ?*Handle,
        \\        result: T,
        \\        pub fn pretend(_: *@This(), _: Io) error{Bad}!void {}
        \\        pub fn await(f: *@This(), io: Io) T {
        \\            const h = f.handle orelse return f.result;
        \\            io.vtable.await(io.userdata, h, @ptrCast(&f.result), .two);
        \\            f.handle = null;
        \\            return f.result;
        \\        }
        \\    };
        \\}
        \\fn Params(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| types[i] = param.?;
        \\    return @Tuple(&types);
        \\}
    ;
    const entry =
        \\    const Result = @typeInfo(@TypeOf(function)).@"fn".return_type.?;
        \\    const Args = @TypeOf(args);
        \\    const Entry = struct {
        \\        fn start(src: *const anyopaque, dst: *anyopaque) void {
        \\            const in: *const Args = @ptrCast(@alignCast(src));
        \\            const out: *Result = @ptrCast(@alignCast(dst));
        \\            out.* = @call(.auto, function, in.*);
        \\        }
        \\    };
        \\    var f: Future(Result) = undefined;
    ;
    const methods = "pub fn async(io: Io, function: anytype, args: Params(@TypeOf(function))) Future(@typeInfo(@TypeOf(function)).@\"fn\".return_type.?) {" ++ entry ++
        \\    f.handle = io.vtable.async(io.userdata, @ptrCast(&f.result), .two, @ptrCast(&args), .eight, Entry.start);
        \\    return f;
        \\}
        \\pub fn concurrent(io: Io, function: anytype, args: Params(@TypeOf(function))) error{Busy}!Future(@typeInfo(@TypeOf(function)).@"fn".return_type.?) {
    ++ entry ++
        \\    f.handle = try io.vtable.concurrent(io.userdata, @sizeOf(Result), .two, @ptrCast(&args), .eight, Entry.start);
        \\    return f;
        \\}
    ;
    const pool_head =
        \\const Io = @import("../Io.zig");
        \\const A = Io.Alignment;
        \\var packet: [8]u8 align(8) = undefined;
        \\pub fn async(_: ?*anyopaque, out: []u8, _: A, in: []const u8, _: A, task: *const fn (*const anyopaque, *anyopaque) void) ?*Io.Handle {
        \\    @memcpy(&packet, in);
        \\    task(in.ptr, out.ptr);
        \\    @memset(&packet, 0);
        \\    return null;
        \\}
    ;
    const submit_impl =
        \\pub fn concurrent(_: ?*anyopaque, _: usize, _: A, in: []const u8, _: A, task: *const fn (*const anyopaque, *anyopaque) void) error{Busy}!*Io.Handle {
        \\    @memcpy(&packet, in);
        \\    const out: []u8 = &result;
        \\    task(in.ptr, out.ptr);
        \\    @memset(&packet, 0);
        \\    return @ptrFromInt(1234);
        \\}
        \\pub fn await(_: ?*anyopaque, _: *Io.Handle, out: []u8, _: A) void { if (out.len != 0) @memcpy(out, &result); }
    ;
    const pool = pool_head ++ "var result: [2]u8 align(2) = undefined;" ++ submit_impl;
    const prefix =
        \\const Io = @import("std").Io;
        \\const Item = struct { n: u32 };
        \\var saved: usize = 0;
        \\export fn start() u32 { return run(Io.instance(), Io.instance(), false) catch 1; }
        \\fn run(io: Io, other: Io, early: bool) !u32 {
    ;
    const launch = " item = Item{ .n = 40 }; var job = io.";
    const safe = "_ = other; defer job.await(io) catch {}; if (early) return 1; try job.await(io);";
    const tail = "return item.n; } fn add(item: *Item) error{Bad}!void { item.n += 2;";
    const threaded = "@import(\"Io/Threaded.zig\");";
    const other = "@import(\"Io/Other.zig\");";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "" },
        .{ .path = "std:std.zig", .bytes = "pub const Io = @import(\"Io.zig\");" },
        .{ .path = "std:Io.zig", .bytes = "" },
        .{ .path = "std:Io/Threaded.zig", .bytes = pool },
        .{ .path = "std:Io/Other.zig", .bytes = pool },
    };
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ "async(add, .{&item});", "concurrent(add, .{&item}) catch return 3;" }) |submit| {
        const head = prefix ++ "var" ++ launch ++ submit;
        files[2].bytes = "const Pool = " ++ threaded ++ "const Join = " ++ threaded ++ io ++ methods;
        files[0].bytes = head ++ safe ++ tail ++ "}";
        try tests.checkFiles(&s, &files, "start", 42);
        files[0].bytes = head ++ safe ++ tail ++ "saved = @intFromPtr(item); }";
        try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
        files[0].bytes = head ++ "_ = other; if (early) return 1; try job.await(io);" ++ tail ++ "}";
        try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
        files[0].bytes = head ++ "_ = early; try job.await(other);" ++ tail ++ "}";
        try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
        files[0].bytes = head ++ "job.handle = null;" ++ safe ++ tail ++ "}";
        try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
        files[0].bytes = prefix ++ "const" ++ launch ++ submit ++ safe ++ tail ++ "}";
        try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
        files[0].bytes = head ++ safe ++ tail ++ "}";
        try tests.checkFiles(&s, &files, "start", 42);
        files[2].bytes = "const Pool = " ++ threaded ++ "const Join = " ++ other ++ io ++ methods;
        try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
        files[2].bytes = "const Pool = " ++ other ++ "const Join = " ++ threaded ++ io ++ methods;
        try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    }

    files[2].bytes = "const Pool = " ++ threaded ++ "const Join = " ++ threaded ++ io ++ methods;
    const submit_array = launch ++ "async(add, .{&item});";
    const array_head = prefix ++ "var" ++ submit_array;
    const array =
        \\    const result = job.await(io);
        \\    return result[0] + result[23];
        \\}
        \\fn add(item: *Item) [24]u8 {
        \\    var bytes: [24]u8 = @splat(2);
        \\    bytes[23] = @intCast(item.n);
        \\    return bytes;
        \\}
    ;
    files[0].bytes = array_head ++ "_ = other; if (early) return 1;" ++ array;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = array_head ++ "_ = other; _ = early;" ++ array;
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Io = @import(\"Io.zig\"); pub const Pool = @import(\"Io/Threaded.zig\");";
    files[3].bytes = pool ++ "pub fn io(_: *u8) Io { return Io.instance(); }";
    const local =
        \\const Item = struct { n: u32 };
        \\var saved: usize = 0;
        \\export fn start() u32 {
        \\    var token: u8 = 0;
        \\    const io = @import("std").Pool.io(&token);
        \\    var
    ++ submit_array;
    files[0].bytes = local ++ array;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = local ++ "saved = @intFromPtr(&job);" ++ array;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));

    const concurrent =
        \\const Item = struct { n: u32 };
        \\var saved: usize = 0;
        \\export fn start() u32 { return run() catch 1; }
        \\fn pause(_: @import("std").Io, _: u32, stop: bool) error{Stop}!void { if (stop) return error.Stop; }
        \\fn run() !u32 {
        \\    var token: u8 = 0;
        \\    const io = @import("std").Pool.io(&token);
        \\    var item = Item{ .n = 40 };
        \\    var job = io.concurrent(add, .{&item}) catch return 3;
    ;
    const finish = "try pause(io, 1, false); try job.await(io);";
    const atomic = "if (@atomicLoad(u8, &token, .seq_cst) != 0) return 5;";
    files[0].bytes = concurrent ++ "defer job.await(io) catch {};" ++ atomic ++ tail ++ "}";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = concurrent ++ atomic ++ "try job.await(io);" ++ tail ++ "}";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));

    const empty = prefix ++ "var" ++ launch ++ "concurrent(add, .{&item}) catch return 3; _ = other;";
    const done = "job.await(io); return item.n; } fn add(item: *Item) void { item.n += 2; }";
    files[0].bytes = empty ++ "_ = early;" ++ done;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = empty ++ "if (early) return 5;" ++ done;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = empty ++ "_ = early; job.handle = null;" ++ done;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));

    const complete = concurrent ++ "defer job.await(io) catch {};" ++ finish ++ tail;
    files[0].bytes = complete ++ "}";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = complete ++ "saved = @intFromPtr(item); }";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));

    // The earlier try gives Busy a different code in the caller. The
    // unrelated atomic and overflow flag leave both private slots alone.
    const copied =
        \\const Io = @import("std").Io;
        \\const Context = struct { io: Io, n: u32 };
        \\const Item = struct { n: u32 };
        \\fn context() Context { return .{ .io = Io.instance(), .n = 40 }; }
        \\fn check(n: u32) error{Empty}!void { if (n == 0) return error.Empty; }
        \\var result: u32 = 0;
        \\export fn start() u32 {
        \\    run() catch |err| switch (err) { error.Busy => return 3, else => return 1 };
        \\    return result;
        \\}
        \\inline fn run() !void {
        \\    const ctx = context();
        \\    const io = ctx.io;
        \\    var item = Item{ .n = ctx.n };
        \\    try check(ctx.n);
        \\    var job = try io.concurrent(add, .{&item});
        \\    var state: u32 = 0;
        \\    _ = @cmpxchgStrong(u32, &state, 0, ctx.n, .seq_cst, .seq_cst);
        \\    const sum = @addWithOverflow(state, 2);
    ;
    const copied_tail =
        \\    if (sum[1] == 0 and sum[0] == item.n) result = item.n;
        \\}
        \\fn add(item: *Item) error{Bad}!void { item.n += 2; }
    ;
    files[0].bytes = copied ++ "try job.await(io);" ++ copied_tail;
    try tests.checkFiles(&s, &files, "start", 42);
    const submit = comptime std.mem.find(u8, pool, "const out: []u8 = &result;").?;
    const ready = files[3].bytes;
    files[3].bytes = pool[0..submit] ++ "if (in.len != 0) return error.Busy;" ++ pool[submit..];
    try tests.checkFiles(&s, &files, "start", 3);
    files[3].bytes = ready;
    files[0].bytes = copied ++ "try job.await(ctx.io);" ++ copied_tail;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));

    files[2].bytes = "const Pool = " ++ threaded ++ "const Join = " ++ threaded ++ io ++ methods ++
        "pub fn finished() Future(error{Bad}!void) { return .{ .handle = null, .result = error.Bad }; }";
    const second = concurrent ++ "var other = @import(\"std\").Io.finished(); defer other.await(io) catch {};";
    files[0].bytes = second ++ "defer job.await(io) catch {};" ++ finish ++ tail ++ "}";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = second ++ finish ++ tail ++ "}";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = concurrent ++ finish ++ tail ++ "}";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = complete ++ "}";
    try tests.checkFiles(&s, &files, "start", 42);

    const first = "try job.await(io);";
    const again = "var next = io.concurrent(sub, .{&item}) catch return 4;";
    const last = "try next.await(io);";
    const sub = "fn sub(item: *Item) error{Bad}!void { item.n -= 1;";
    const both = concurrent ++ first ++ again ++ last ++ tail;
    const sequential = both ++ "}" ++ sub ++ "}";
    files[0].bytes = sequential;
    try tests.checkFiles(&s, &files, "start", 41);
    inline for (.{
        concurrent ++ "if (token == 0) return 5;" ++ first ++ again ++ last ++ tail ++ "}" ++ sub ++ "}",
        concurrent ++ first ++ again ++ "if (token == 0) { try job.await(io); return 5; }" ++ last ++ tail ++ "}" ++ sub ++ "}",
        concurrent ++ first ++ again ++ "try next.pretend(io);" ++ tail ++ "}" ++ sub ++ "}",
        both ++ "saved = @intFromPtr(item); }" ++ sub ++ "}",
        both ++ "}" ++ sub ++ "saved = @intFromPtr(item); }",
    }) |bad| {
        files[0].bytes = bad;
        try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
        try testing.expectEqual(9, s.diagnostic.?.location.line);
        try testing.expectEqual(15, s.diagnostic.?.location.column);
        files[0].bytes = sequential;
        try tests.checkFiles(&s, &files, "start", 41);
    }

    files[3].bytes = pool_head ++ "var result: [8]u8 align(4) = undefined;" ++ submit_impl;
    const value = prefix ++ "var" ++ launch ++ "concurrent(add, .{&item}) catch return 3; _ = other;";
    const read = "var n: u32 = undefined; n = try job.await(io); return n; } fn add(item: *Item) error{Bad}!u32 {";
    const answer = "return item.n + 2; }";
    files[0].bytes = value ++ "_ = early;" ++ read ++ answer;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = value ++ "_ = early;" ++ read ++ "saved = @intFromPtr(item);" ++ answer;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = value ++ "if (early) return 1;" ++ read ++ answer;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = value ++ "_ = early;" ++ read ++ answer;
    try tests.checkFiles(&s, &files, "start", 42);

    files[3].bytes = pool_head ++ "var result: [16]u8 align(16) = undefined;" ++ submit_impl ++ "pub fn io(_: *u8) Io { return Io.instance(); }";
    const record =
        \\    const a = job.await(io);
        \\    return a.words[0] + a.words[3];
        \\}
        \\const Result = struct { words: [4]u32 align(16) };
        \\fn add(item: *Item) Result {
        \\    return .{ .words = .{ 2, 3, 4, item.n } };
        \\}
    ;
    files[0].bytes = concurrent ++ record;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = concurrent ++ "if (token == 0) return 5;" ++ record;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));

    const fallible =
        \\const Io = @import("std").Io;
        \\const Item = struct { n: u32 };
        \\const Result = struct { a: u32, b: u32 };
        \\var observed: u32 = 0;
        \\fn consume(r: Result) void { observed += r.a + r.b; }
        \\fn task(item: *Item) error{Bad}!Result {
        \\    if (item.n == 0) return error.Bad;
        \\    return .{ .a = item.n, .b = 2 };
        \\}
        \\export fn start() u32 {
        \\    const io = Io.instance();
        \\    run(io, 10, false) catch return 3;
        \\    return observed;
        \\}
        \\export fn failedTask() u32 {
        \\    run(Io.instance(), 0, false) catch return 1;
        \\    return observed;
        \\}
        \\export fn earlyExit() u32 {
        \\    if (run(Io.instance(), 28, true)) |_| return 5 else |_| {}
        \\    return observed;
        \\}
        \\fn run(io: Io, n: u32, stop: bool) !void {
        \\    var item = Item{ .n = n };
        \\    var job = io.concurrent(task, .{&item}) catch |err| switch (err) {
        \\        error.Busy => return error.SkipZigTest,
        \\    };
    ;
    const cleanup = "defer if (job.await(io)) |r| consume(r) else |_| {};";
    const failure = "if (stop) return error.Stop;";
    files[3].bytes = pool_head ++ "var result: [12]u8 align(4) = undefined;" ++ submit_impl;
    files[0].bytes = fallible ++ cleanup ++ failure ++ "}";
    try tests.checkFiles(&s, &files, "start", 12);
    try tests.checkFiles(&s, &files, "failedTask", 0);
    try tests.checkFiles(&s, &files, "earlyExit", 30);
    files[0].bytes = fallible ++ failure ++ cleanup ++ "}";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
}

test "temporary intrusive list entry must leave the same list on every return" {
    const head =
        \\const List = @import("std").DoublyLinkedList;
        \\const Owner = struct { left: List = .{}, right: List = .{} };
        \\const Item = struct { n: usize, link: List.Node = .{}, other: List.Node = .{} };
        \\export fn start() u8 {
        \\    var owner: Owner = .{};
        \\    const n = run(&owner, true);
        \\    if (owner.left.first != null) return 1;
        \\    return n + run(&owner, false);
        \\}
        \\fn run(owner: *Owner, early: bool) u8 {
        \\    var item: Item = .{ .n = 1 };
        \\    owner.left.append(&item.link);
    ;
    const cleanup = "owner.left.remove(&item.link);";
    const tail = "if (early) return 2; return 40; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "defer " ++ cleanup ++ tail },
        .{ .path = "std:std.zig", .bytes = "pub const DoublyLinkedList = @import(\"DoublyLinkedList.zig\");" },
        .{ .path = "std:DoublyLinkedList.zig", .bytes =
        \\const List = @This();
        \\first: ?*Node = null,
        \\last: ?*Node = null,
        \\pub const Node = struct { prev: ?*Node = null, next: ?*Node = null };
        \\pub fn append(list: *List, node: *Node) void { list.first = node; list.last = node; }
        \\pub fn remove(list: *List, node: *const Node) void { list.first = node.next; list.last = node.prev; }
        },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    inline for (.{
        tail,
        "if (early) return 2; " ++ cleanup ++ "return 40; }",
        "defer owner.right.remove(&item.link);" ++ tail,
        "defer owner.left.remove(&item.other);" ++ tail,
        "defer if (item.n > 0) " ++ cleanup ++ tail,
    }) |body| {
        files[0].bytes = head ++ body;
        try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
        try testing.expectEqual(12, s.diagnostic.?.location.line);
    }
}

test "expanded stderr loan ends on every success path with the same receiver" {
    const io =
        \\const Io = @This();
        \\userdata: ?*anyopaque,
        \\vtable: *const VTable,
        \\const Mode = union(enum) { a, b: u8 };
        \\const VTable = struct { get: *const fn (?*anyopaque, ?Mode) error{Canceled}!LockedStderr };
        \\const Writer = struct { a: usize, b: usize, c: usize, d: usize, buffer: []u8 };
        \\var writer: Writer = .{ .a = 0, .b = 0, .c = 0, .d = 0, .buffer = &.{} };
        \\pub const LockedStderr = struct {
        \\    file_writer: *Writer,
        \\    fn clear(ls: LockedStderr, bytes: []u8) error{Canceled}!void { ls.file_writer.buffer = bytes; }
        \\};
        \\fn get(_: ?*anyopaque, _: ?Mode) error{Canceled}!LockedStderr { return .{ .file_writer = &writer }; }
        \\pub const instance: Io = .{ .userdata = null, .vtable = &.{ .get = get } };
        \\pub fn lockStderr(self: Io, bytes: []u8, mode: ?Mode) error{Canceled}!LockedStderr {
        \\    const ls = try self.vtable.get(self.userdata, mode);
        \\    try ls.clear(bytes);
        \\    return ls;
        \\}
        \\pub fn unlockStderr(_: Io) void { writer.buffer = &.{}; }
    ;
    const head =
        \\const Io = @import("std").Io;
        \\var saved: []u8 = undefined;
        \\export fn start() u8 { return run(Io.instance, Io.instance, false) catch 1; }
        \\fn run(io: Io, other: Io, early: bool) !u8 {
        \\    var buf = [_]u8{7, 42};
        \\    const lock = try io.lockStderr(&buf, null);
    ;
    const tail = "if (early) return 9; return lock.file_writer.buffer[1]; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "_ = other; defer io.unlockStderr();" ++ tail },
        .{ .path = "std:std.zig", .bytes = "pub const Io = @import(\"Io.zig\"); pub const debug = @import(\"debug.zig\");" },
        .{ .path = "std:Io.zig", .bytes = io },
        .{ .path = "std:debug.zig", .bytes =
        \\const Io = @import("Io.zig");
        \\pub fn lockStderr(bytes: []u8) Io.LockedStderr { return Io.instance.lockStderr(bytes, null) catch unreachable; }
        \\pub fn unlockStderr() void { Io.instance.unlockStderr(); }
        },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    const expanded =
        \\const Io = @import("std").Io;
        \\export fn start() u8 { return run(Io.instance) catch 1; }
        \\inline fn run(io: Io) !u8 {
        \\    var buf = [_]u8{7, 42};
        \\    const lock = try io.lockStderr(&buf, null);
    ;
    files[0].bytes = expanded ++ "defer io.unlockStderr(); return lock.file_writer.buffer[1]; }";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = expanded ++ "return lock.file_writer.buffer[1]; }";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    const loop = "for (lock.file_writer.buffer) |byte| { if (byte == 42) return byte; } ";
    files[0].bytes = expanded ++ "defer io.unlockStderr(); " ++ loop ++ "return 0; }";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = expanded ++ loop ++ "io.unlockStderr(); return 0; }";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    const nested = "for (lock.file_writer.buffer) |_| { " ++ loop ++ "} ";
    files[0].bytes = expanded ++ "defer io.unlockStderr(); " ++ nested ++ "return 0; }";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = expanded ++ nested ++ "io.unlockStderr(); return 0; }";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    inline for (.{
        "_ = other;",
        "defer other.unlockStderr();",
        "_ = other; if (early) return 2; defer io.unlockStderr();",
        "_ = other; defer io.unlockStderr(); saved = lock.file_writer.buffer;",
    }) |body| {
        files[0].bytes = head ++ body ++ tail;
        try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    }
    const both = head ++
        \\_ = other; io.unlockStderr(); _ = lock;
        \\const debug = @import("std").debug;
        \\var tmp = [_]u8{1, 42};
        \\const second = debug.lockStderr(&tmp);
    ;
    const end = "return second.file_writer.buffer[1]; }";
    files[0].bytes = both ++ "defer debug.unlockStderr(); if (early) return 2;" ++ end;
    try tests.checkFiles(&s, &files, "start", 42);
    const fragment = both ++
        \\_ = early; defer debug.unlockStderr();
        \\second.file_writer.buffer[0] = @intCast(@intFromPtr(&buf) & 255);
    ;
    files[0].bytes = fragment ++ end;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = fragment ++ "second.file_writer.a = @intFromPtr(&buf);" ++ end;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes = fragment ++ "saved[0] = second.file_writer.buffer[0];" ++ end;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    inline for (.{
        "_ = early;",
        "if (early) return 2; defer debug.unlockStderr();",
        "_ = early; defer debug.unlockStderr(); saved = second.file_writer.buffer;",
    }) |body| {
        files[0].bytes = both ++ body ++ end;
        try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    }
}

test "clearing a returned receiver does not revoke a copy saved by an expanded call" {
    const head =
        \\const Writer = struct {
        \\    buffer: []u8,
        \\    saved: []u8,
        \\    inline fn use(w: *Writer) u8 { return read(w); }
        \\};
        \\const File = struct { tag: usize, writer: Writer };
        \\const Lock = struct { file: *File };
        \\var file: File = .{ .tag = 0, .writer = .{ .buffer = &.{}, .saved = &.{} } };
        \\fn lock(buffer: []u8) Lock {
        \\    file.writer.buffer = buffer;
        \\    return .{ .file = &file };
        \\}
        \\fn unlock() void { file.writer.buffer = &.{}; }
        \\export fn start() u8 {
        \\    var tmp = [_]u8{ 42, 7 };
        \\    const l = lock(&tmp);
        \\    defer unlock();
        \\    return l.file.writer.use();
        \\}
        \\fn read(w: *Writer) u8 {
    ;
    const tail = "return w.buffer[0]; }";
    const publish = head ++ "w.saved = w.buffer; " ++ tail;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "w.buffer = w.buffer[1..]; " ++ tail, "start", 7);
    try testing.expectError(error.UnsupportedBody, s.begin(publish, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(publish, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
}

test "a returned handle cannot borrow inline storage after a helper edit" {
    const head =
        \\const Params = struct { bytes: [2]u8 };
        \\const Handle = struct { bytes: []const u8, count: u8 };
        \\var saved: usize = 0;
        \\export fn start() u8 {
        \\    const h = wrap(7) catch return 1;
        \\    return h.bytes[1] + h.count;
        \\}
        \\fn wrap(n: u8) error{Zero}!Handle {
        \\    var scratch = [_]u8{n};
        \\    saved = @intFromPtr(&scratch);
        \\    defer saved = 0;
        \\    var p = Params{ .bytes = .{ 11, 19 } };
        \\    return try init(n, &p);
        \\}
    ;
    const constructor =
        \\fn init(n: u8, p: *Params) error{Zero}!Handle {
        \\    if (n == 0) return error.Zero;
        \\    p.bytes[0] = n;
        \\    return .{ .bytes = view(p), .count = p.bytes[0] };
        \\}
        \\fn view(p: *Params) []const u8 {
    ;
    inline for (.{ "", "inline " }) |modifier| {
        const source = head ++ modifier ++ constructor;
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try tests.checkSource(&s, source ++ "_ = p; return \"AB\"; }", "start", 73);
        try tests.checkSource(&s, source ++ "_ = p; return \"AC\"; }", "start", 74);
        // With a separate constructor, only view changes. In particular,
        // the caller's frame proof must survive the previous revision.
        if (modifier.len == 0) try testing.expectEqual(3, s.committed.?.reused);
        const alias = source ++ "return &p.bytes; }";
        try testing.expectError(error.UnsupportedBody, s.begin(alias, "start"));
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(alias, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
        try tests.checkSource(&s, source ++ "_ = p; return \"AB\"; }", "start", 73);
    }
}

test "a fallible constructor lends a projected byte slice beside a handle" {
    const source =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\const Result = struct { bytes: []const u8, count: u8 };
        \\fn tail(buf: []const u8) ?[]const u8 {
        \\    if (buf.len < 2) return null;
        \\    return buf[1..];
        \\}
        \\fn init(h: Handle, bytes: []const u8) !Result {
        \\    if (h.ptr != null) return error.Busy;
        \\    return .{ .bytes = view(bytes), .count = bytes[0] };
        \\}
        \\fn wrap(h: Handle) error{Busy,Short}!Result {
        \\    var buf = [_]u8{ 7, 19 };
        \\    const bytes = tail(&buf) orelse return error.Short;
        \\    if (init(h, bytes)) |r| return r else |err| return err;
        \\}
        \\export fn start() u8 {
        \\    const r = wrap(.{ .ptr = null }) catch return 1;
        \\    return r.bytes[0] + r.count;
        \\}
        \\fn view(bytes: []const u8) []const u8 {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "_ = bytes; return \"A\"; }", "start", 84);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "return bytes; }", "start"));
    try tests.checkSource(&s, source ++ "_ = bytes; return \"B\"; }", "start", 85);
}

test "a fallible constructor lends a local subslice beside a handle" {
    const source =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\const Result = struct { bytes: []const u8, count: u8 };
        \\fn init(h: Handle, bytes: []const u8) !Result {
        \\    if (h.ptr != null) return error.Busy;
        \\    return .{ .bytes = view(bytes), .count = bytes[0] };
        \\}
        \\fn wrap(h: Handle, end: usize) error{Busy}!Result {
        \\    var buf = [_]u8{ 7, 19, 31 };
        \\    const bytes = buf[1..end];
        \\    if (init(h, bytes)) |r| return r else |err| return err;
        \\}
        \\export fn start() u8 {
        \\    const r = wrap(.{ .ptr = null }, 3) catch return 1;
        \\    return r.bytes[0] + r.count;
        \\}
        \\fn view(bytes: []const u8) []const u8 {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "_ = bytes; return \"A\"; }", "start", 84);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "return bytes; }", "start"));
}

test "an expanded constructor lends a local byte slice until a helper returns it" {
    const source =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\const Result = struct { bytes: []const u8, count: u8 };
        \\export fn start() u8 {
        \\    const r = wrap(.{ .ptr = null }) catch return 1;
        \\    return r.bytes[1] + r.count;
        \\}
        \\fn wrap(h: Handle) error{Busy}!Result {
        \\    var buf = [_]u8{ 7, 19 };
        \\    return try init(h, &buf);
        \\}
        \\inline fn init(h: Handle, buf: []u8) error{Busy}!Result {
        \\    if (h.ptr != null) return error.Busy;
        \\    return .{ .bytes = view(buf), .count = buf[0] };
        \\}
        \\fn view(buf: []u8) []const u8 {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "_ = buf; return \"AB\"; }", "start", 73);
    const escape = source ++ "return buf; }";
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, source ++ "_ = buf; return \"AC\"; }", "start", 74);
}

test "an expanded constructor reads a record borrowing local storage" {
    const source =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\const Reader = struct { bytes: []u8, prefix: [2]u8 };
        \\const Result = struct { bytes: []const u8, count: u8 };
        \\var saved: []const u8 = "";
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 7, 19 };
        \\    var reader = makeReader(&buf);
        \\    const r = init(.{ .ptr = null }, &reader) catch return 1;
        \\    return r.bytes[1] + r.count;
        \\}
        \\fn makeReader(bytes: []u8) Reader {
        \\    return .{ .bytes = bytes, .prefix = .{ 5, 16 } };
        \\}
        \\inline fn init(h: Handle, reader: *Reader) error{Busy}!Result {
        \\    if (h.ptr != null) return error.Busy;
        \\    return .{ .bytes = view(reader), .count = reader.bytes[0] + reader.prefix[1] };
        \\}
        \\fn view(reader: *Reader) []const u8 {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "return reader.bytes; }", "start", 42);
    const escape = source ++ "saved = reader.bytes; return saved; }";
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, source ++ "return &reader.prefix; }", "start", 39);
}

test "a mutable record returned through an expansion rechecks possible pointer replacement" {
    const head =
        \\const Entry = struct { n: u8 };
        \\const Result = struct { ptr: *const Entry, count: u8 };
        \\export fn start() u8 {
        \\    const external = Entry{ .n = 33 };
        \\    const out = make(.{ .ptr = &external, .count = 0 });
        \\    return out.ptr.n + out.count;
        \\}
        \\fn make(in: Result) Result { return fill(in); }
        \\inline fn fill(in: Result) Result {
        \\    const entry = Entry{ .n = 9 };
        \\    var out = in;
        \\    set(&out, &entry);
        \\    return out;
        \\}
        \\fn set(out: *Result, entry: *const Entry) void {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const good = head ++ "out.count = entry.n; }";
    const bad = head ++ "out.ptr = entry; }";
    try tests.checkSource(&s, good, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(bad, "start"));
    var clean = Session.init(testing.allocator);
    defer clean.deinit();
    try testing.expectError(error.UnsupportedBody, clean.begin(bad, "start"));
    try testing.expectEqualDeep(clean.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, good, "start", 42);
}

test "a record constructor reads one snapshot and returns another across callee edits" {
    const head =
        \\const Handle = struct { ctx: ?*anyopaque };
        \\const Source = struct { bytes: []const u8 };
        \\const Result = struct { bytes: []const u8, count: u8 };
        \\var saved: []const u8 = "";
        \\export fn start() u8 {
        \\    const out = make(.{ .ctx = null }, .{ .bytes = "!" }) catch return 1;
        \\    return out.bytes[0] + out.count;
        \\}
        \\fn make(h: Handle, incoming: Source) error{Bad}!Result {
        \\    var data = [_]u8{ 5, 9 };
        \\    const src = Source{ .bytes = &data };
    ;
    const expanded =
        \\    return try combine(h, src, incoming);
        \\}
        \\inline fn combine(h: Handle, local: Source, other: Source) error{Bad}!Result {
        \\    if (h.ctx != null) return error.Bad;
    ;
    const direct =
        \\    if (h.ctx != null) return error.Bad;
        \\    return combine(src, incoming);
        \\}
        \\fn combine(local: Source, other: Source) Result {
    ;
    const tail =
        \\    return .{ .bytes = view(local, other), .count = local.bytes[1] };
        \\}
        \\fn view(local: Source, other: Source) []const u8 {
    ;
    inline for (.{ expanded, direct }) |call| {
        const source = head ++ "\n" ++ call ++ "\n" ++ tail;
        var s = Session.init(testing.allocator);
        defer s.deinit();
        const valid = source ++ "_ = local; return other.bytes; }";
        try tests.checkSource(&s, valid, "start", 42);
        inline for (.{ "_ = other; return local.bytes; }", "saved = local.bytes; return other.bytes; }" }) |bad| {
            try testing.expectError(error.UnsupportedBody, s.begin(source ++ bad, "start"));
            var fresh = Session.init(testing.allocator);
            defer fresh.deinit();
            try testing.expectError(error.UnsupportedBody, fresh.begin(source ++ bad, "start"));
            try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
            try tests.checkSource(&s, valid, "start", 42);
        }
    }
}

test "an expanded loan rechecks a typed reader callback on replay" {
    const entry =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\const Reader = struct { ops: *const Ops, bytes: [2]u8 };
        \\const Result = struct { n: u8 };
        \\var saved: usize = 0;
        \\export fn start() u8 {
    ;
    const body =
        \\    var reader = Reader{ .ops = &.{ .read = read }, .bytes = .{ 7, 42 } };
        \\    const result = parse(.{ .ptr = null }, &reader) catch return 1;
        \\    return result.n;
        \\}
        \\inline fn parse(h: Handle, reader: *Reader) error{Busy}!Result {
        \\    if (h.ptr != null) return error.Busy;
        \\    return .{ .n = relay(reader) };
        \\}
        \\fn relay(r: *Reader) u8 { return r.ops.read(r); }
    ;
    const typed =
        \\const Ops = struct { read: *const fn (*Reader) u8 };
        \\fn read(r: *Reader) u8 { return leaf(r); }
        \\fn leaf(r: *Reader) u8 {
    ;
    const source = entry ++ body ++ typed;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "return r.bytes[1]; }", "start", 42);
    const escape = source ++ "saved = @intFromPtr(r); return r.bytes[1]; }";
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, source ++ "return r.bytes[0]; }", "start", 7);
    // The expansion reads a body. Only relay and read can be reused.
    try testing.expectEqual(2, s.committed.?.reused);
    // An erased callback on a separate local does not receive the reader.
    const separate = entry ++ "var other: u8 = 0; send(.{ .write = ignore }, &other);" ++ body ++ typed ++
        \\    return r.bytes[1];
        \\}
        \\const Sink = struct { write: *const fn (*anyopaque) void };
        \\fn ignore(p: *anyopaque) void { _ = p; }
        \\fn send(sink: Sink, p: *anyopaque) void { sink.write(p); }
    ;
    try tests.checkSource(&s, separate, "start", 42);
    const erased = entry ++ body ++
        \\const Ops = struct { read: *const fn (*anyopaque) u8 };
        \\fn read(ptr: *anyopaque) u8 { _ = ptr; return 7; }
    ;
    try testing.expectError(error.UnsupportedBody, s.begin(erased, "start"));
}

test "an expanded loan follows a method loaded beside its erased context" {
    const head =
        \\const Handle = struct { ptr: ?*anyopaque, ops: *const Ops };
        \\const Ops = struct { read: *const fn (?*anyopaque, []const u8) u8 };
        \\const Reader = struct { bytes: [2]u8 };
        \\const Result = struct { n: u8 };
        \\var saved: []const u8 = "";
        \\export fn start() u8 {
        \\    var r = Reader{ .bytes = .{ 7, 42 } };
        \\    const h = Handle{ .ptr = null, .ops = &.{ .read = read } };
        \\    const result = parse(h, &r) catch return 1;
        \\    return result.n;
        \\}
        \\inline fn parse(h: Handle, r: *Reader) error{Busy}!Result {
        \\    if (h.ptr != null) return error.Busy;
        \\    return .{ .n = relay(h, r) };
        \\}
        \\fn relay(h: Handle, r: *Reader) u8 { return h.ops.read(h.ptr, &r.bytes); }
        \\fn read(_: ?*anyopaque, bytes: []const u8) u8 {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "return bytes[1]; }", "start", 42);
    const escape = head ++ "saved = bytes; return bytes[1]; }";
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, head ++ "return bytes[0]; }", "start", 7);
}

test "a fallible inline receiver lends its address alongside a copied handle and scalar" {
    const head =
        \\var saved: usize = 0;
        \\var n: u8 = 5;
        \\const Handle = struct { ptr: *anyopaque, call: *const fn (*anyopaque) u8 };
        \\const Buffer = struct {
        \\    value: usize,
        \\    bytes: []u8,
        \\    inline fn add(self: *Buffer, h: Handle, count: usize) error{Bad}!void {
        \\        try relay(self, h, count);
        \\    }
        \\};
        \\fn leaf(p: *anyopaque) u8 { const x: *u8 = @ptrCast(p); return x.*; }
        \\export fn start() usize {
        \\    var data = [_]u8{ 1, 2 };
        \\    var b = Buffer{ .value = 3, .bytes = &data };
        \\    const h = Handle{ .ptr = &n, .call = leaf };
        \\    b.add(h, 34) catch return 1;
        \\    return b.value;
        \\}
        \\fn relay(b: *Buffer, h: Handle, count: usize) error{Bad}!void {
        \\    b.value += count + h.call(h.ptr);
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "}", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(b); }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(b.bytes.ptr); }", "start"));
}

test "an expanded receiver loan distinguishes the callback context from inline storage" {
    const common =
        \\var saved: usize = 0;
        \\const Handle = struct { ptr: *anyopaque, call: *const fn (*anyopaque) u8 };
        \\const Buffer = struct {
        \\    bytes: [2]u8,
        \\    inline fn read(self: *Buffer, h: Handle) u8 {
        \\        return self.bytes[1] + relay(h, self);
        \\    }
        \\};
        \\fn leaf(p: *anyopaque) u8 { _ = p; return 5; }
    ;
    const head = common ++
        \\fn run(h: Handle) u8 {
        \\    var b = Buffer{ .bytes = .{ 7, 37 } };
        \\    return b.read(h);
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 3;
        \\    return run(.{ .ptr = &n, .call = leaf });
        \\}
        \\fn relay(h: Handle, b: *Buffer) u8 {
    ;
    const safe = head ++ "_ = b; return h.call(h.ptr); }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, safe, "start", 42);
    inline for (.{
        "return h.call(b); }",
        "return h.call(&b.bytes[1]); }",
        "saved = @intFromPtr(b); return h.call(h.ptr); }",
        "_ = b; saved = @intFromPtr(h.ptr); return h.call(h.ptr); }",
    }) |tail| {
        try testing.expectError(error.UnsupportedBody, s.begin(head ++ tail, "start"));
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(head ++ tail, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    try tests.checkSource(&s, safe, "start", 42);
    try testing.expect(s.committed.?.reused > 0);
    const returned = common ++
        \\const Result = struct { handle: Handle, n: u8 };
        \\fn run(h: Handle) Result {
        \\    var b = Buffer{ .bytes = .{ 7, 37 } };
        \\    const n = b.read(h);
        \\    return .{ .handle = h, .n = n };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 3;
        \\    return run(.{ .ptr = &n, .call = leaf }).n;
        \\}
        \\fn relay(h: Handle, b: *Buffer) u8 { _ = b;
    ;
    try tests.checkSource(&s, returned ++ "return h.call(h.ptr); }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(returned ++ "saved = @intFromPtr(h.ptr); return h.call(h.ptr); }", "start"));
}

test "a forwarded tagged result cannot publish a local array through a helper" {
    const source =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\const Result = union(enum) { bytes: []const u8, empty };
        \\const Scratch = struct { buf: [2]u8 };
        \\export fn start() u8 {
        \\    const r = wrap(.{ .ptr = null }) catch return 1;
        \\    return r.bytes[1];
        \\}
        \\fn wrap(h: Handle) error{Busy}!Result {
        \\    var scratch = Scratch{ .buf = .{ 7, 19 } };
        \\    return init(h, &scratch);
        \\}
        \\inline fn init(h: Handle, p: *Scratch) error{Busy}!Result {
        \\    if (h.ptr != null) return error.Busy;
        \\    return .{ .bytes = view(p) };
        \\}
        \\fn view(p: *Scratch) []const u8 {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "_ = p; return \"AB\"; }", "start", 66);
    const escape = source ++ "return &p.buf; }";
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, source ++ "_ = p; return \"AC\"; }", "start", 67);
}

test "an expanded borrow can send a byte through a callback without lending the descriptor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Handle = struct { ptr: ?*anyopaque };
        \\const Message = struct { bytes: []const u8 };
        \\const Timeout = union(enum) { none, after: u8 };
        \\fn leaf(n: u8) u8 { return n + 1; }
        \\export fn start() u8 { return run(leaf); }
        \\fn run(cb: *const fn (u8) u8) u8 {
        \\    var bytes = [_]u8{ 7, 41 };
        \\    const h = Handle{ .ptr = null };
        \\    var msgs = [_]Message{.{ .bytes = &bytes }};
        \\    const timeout = Timeout{ .after = 1 };
        \\    return read(cb, h, &msgs, timeout);
        \\}
        \\inline fn read(cb: *const fn (u8) u8, h: Handle, msgs: []Message, timeout: Timeout) u8 {
        \\    _ = timeout;
        \\    _ = h;
        \\    return relay(cb, msgs);
        \\}
        \\fn relay(cb: *const fn (u8) u8, msgs: []Message) u8 { return cb(msgs[0].bytes[1]); }
    , "start", 42);
}

test "an expanded borrow needs a closed call graph even after a helper edit" {
    const head =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\const Message = struct { bytes: []const u8 };
        \\const Timeout = union(enum) { none, after: u8 };
        \\fn leaf(msgs: []Message) u8 { return msgs[0].bytes[1]; }
        \\export fn start() u8 { return run(leaf); }
        \\fn run(cb: *const fn ([]Message) u8) u8 {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    const h = Handle{ .ptr = null };
        \\    var msgs = [_]Message{.{ .bytes = &bytes }};
        \\    const timeout = Timeout{ .after = 1 };
        \\    return read(cb, h, &msgs, timeout);
        \\}
        \\inline fn read(cb: *const fn ([]Message) u8, h: Handle, msgs: []Message, timeout: Timeout) u8 {
        \\    _ = timeout;
        \\    _ = h;
    ;
    const relay = head ++ "return relay(cb, msgs); } fn relay(cb: *const fn ([]Message) u8, msgs: []Message) u8 {";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, relay ++ "_ = cb; return msgs[0].bytes[1]; }", "start", 42);
    inline for (.{ head, relay }) |prefix| {
        const source = prefix ++ "return cb(msgs); }";
        try testing.expectError(error.UnsupportedBody, s.begin(source, "start"));
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(source, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    try tests.checkSource(&s, relay ++ "_ = cb; return msgs[0].bytes[0]; }", "start", 7);
    // Expansion reads a body, so only the independent leaf is reusable.
    try testing.expectEqual(1, s.committed.?.reused);
}

test "an incoming handle writes loop-local bytes until its callback retains them" {
    const head =
        \\const Sink = struct { saved: []u8, address: usize };
        \\const Ops = struct { fill: *const fn (?*anyopaque, []u8) void };
        \\const Handle = struct {
        \\    ctx: ?*anyopaque,
        \\    ops: *const Ops,
        \\    fn write(h: Handle, bytes: []u8) void { h.ops.fill(h.ctx, bytes); }
        \\};
        \\export fn start() u64 {
        \\    var buf = [_]u8{0};
        \\    var sink = Sink{ .saved = &buf, .address = 0 };
        \\    return invoke(&sink);
        \\}
        \\fn invoke(p: *anyopaque) u64 {
        \\    return run(.{ .ctx = p, .ops = &.{ .fill = fill } });
        \\}
        \\fn run(h: Handle) u64 {
        \\    var sum: u64 = 0;
        \\    for (0..2) |_| {
        \\        var x: u64 = 0;
        \\        h.write(@ptrCast(&x));
        \\        sum += x;
        \\    }
        \\    return sum;
        \\}
        \\fn fill(ctx: ?*anyopaque, bytes: []u8) void {
        \\    const sink: *Sink = @ptrCast(@alignCast(ctx.?));
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "bytes[0] = sink.saved[0] + 21; }", "start", 42);
    inline for (.{
        "sink.saved = bytes; }",
        "sink.address = @intFromPtr(bytes.ptr); }",
    }) |body| {
        try testing.expectError(error.UnsupportedBody, s.begin(head ++ body, "start"));
        // Reject the loan at h.write, not the caller's longer-lived context.
        try testing.expectEqual(20, s.diagnostic.?.location.line);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(head ++ body, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    try tests.checkSource(&s, head ++ "bytes[0] = sink.saved[0] + 17; }", "start", 34);
    try testing.expectEqual(4, s.committed.?.reused);
}

test "large copies preserve the loan proof for a deferred method" {
    // The wide copy already transfers any input word to the destination.
    // Two more pages would exhaust a summary with one effect per word.
    const head =
        \\const Page = struct { bytes: [2048]u8 };
        \\const Wide = struct { bytes: [2056]u8 };
        \\const Batch = struct { wide: Wide, a: Page, b: Page, saved: usize };
        \\const Handle = struct { ctx: *anyopaque };
        \\const Item = struct {
        \\    bytes: [2]u8,
        \\    fn finish(self: *Item, h: Handle, src: *const Batch) void {
        \\        const dst: *Batch = @ptrCast(@alignCast(h.ctx));
        \\        dst.wide = src.wide;
        \\        dst.a = src.a;
        \\        dst.b = src.b;
        \\        dst.saved =
    ;
    const tail =
        \\;
        \\    }
        \\};
        \\fn run(h: Handle, src: *const Batch) void {
        \\    var item = Item{ .bytes = .{ 1, 42 } };
        \\    defer item.finish(h, src);
        \\}
        \\fn invoke(p: *anyopaque, src: *const Batch) void { run(.{ .ctx = p }, src); }
        \\export fn start() usize {
        \\    const p = Page{ .bytes = @splat(0) };
        \\    const src = Batch{ .wide = .{ .bytes = @splat(0) }, .a = p, .b = p, .saved = 0 };
        \\    var dst: Batch = undefined;
        \\    invoke(&dst, &src);
        \\    return dst.saved;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(head ++ "self.bytes[1]" ++ tail, "start");
    defer s.gpa.free(image);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "@intFromPtr(self)" ++ tail, "start"));
}

test "a writable local record beside a handle may receive a copy but not escape" {
    const head =
        \\const Handle = struct { ctx: *anyopaque };
        \\const Entry = struct { bytes: [16]u8 };
        \\const List = struct { entries: [3]Entry, len: usize };
        \\export fn start() u8 {
        \\    var saved: usize = 0;
        \\    return invoke(&saved);
        \\}
        \\fn invoke(p: *anyopaque) u8 { return run(.{ .ctx = p }); }
        \\fn run(h: Handle) u8 {
        \\    var list = List{ .entries = undefined, .len = 1 };
        \\    add(&list, h, "*");
        \\    return list.entries[list.len - 1].bytes[0];
        \\}
        \\fn add(list: *List, h: Handle, text: []const u8) void {
        \\    const saved: *usize = @ptrCast(@alignCast(h.ctx));
        \\    var entry = Entry{ .bytes = @splat(0) };
        \\    entry.bytes[0] = text[0];
        \\    list.entries[list.len] = entry;
        \\    list.len += 1;
        \\    saved.* =
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "list.len; }", "start", 42);
    const edit = head ++ "@intFromPtr(list); }";
    try testing.expectError(error.UnsupportedBody, s.begin(edit, "start"));
    try testing.expectEqual(11, s.diagnostic.?.location.line);
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(edit, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
}

test "returning an addressed union checks the payload lifetime" {
    const head =
        \\const Item = struct { n: u8 };
        \\const Value = union(enum) { ptr: *Item, empty };
        \\fn touch(v: *Value) void { if (v.* == .empty) unreachable; }
        \\fn make(input: *Item) Value {
    ;
    const tail =
        \\    touch(&v);
        \\    return v;
        \\}
        \\export fn start() u8 { var item = Item{ .n = 42 }; return make(&item).ptr.n; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "var v = Value{ .ptr = input };" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var item = input.*; var v = Value{ .ptr = &item };" ++ tail, "start"));
}

test "an expanded union payload method may lend bytes but not publish its receiver" {
    const head =
        \\const Handle = struct { ctx: *anyopaque };
        \\fn Box(comptime T: type) type { return Storage(T, u8); }
        \\fn Storage(comptime T: type, comptime N: type) type {
        \\    return struct {
        \\        pub const Element = T;
        \\        pub const Number = N;
        \\        bytes: [2]u8,
        \\        inline fn put(self: *@This(), h: Handle, key: []const u8) void {
        \\            const saved: *usize = @ptrCast(@alignCast(h.ctx));
        \\            self.bytes[1] = key[0];
        \\            saved.* =
    ;
    const tail =
        \\;
        \\        }
        \\    };
        \\}
        \\const Byte = Box(Value);
        \\const Value = union(enum) { item: Byte, empty };
        \\fn run(h: Handle) void {
        \\    var v = Value{ .item = .{ .bytes = .{ 1, 2 } } };
        \\    v.item.put(h, "*");
        \\}
        \\fn invoke(p: *anyopaque) void { run(.{ .ctx = p }); }
        \\export fn start() usize { var saved: usize = 0; invoke(&saved); return saved; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "self.bytes[1]" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "@intFromPtr(self)" ++ tail, "start"));
}

test "an expanded cleanup can copy a receiver's bytes but cannot publish its address" {
    const head =
        \\const Handle = struct { ctx: *anyopaque };
        \\const Item = struct {
        \\    bytes: [2]u8,
        \\    inline fn finish(self: *Item, h: Handle) void {
        \\        const saved: *usize = @ptrCast(@alignCast(h.ctx));
        \\        saved.* =
    ;
    const tail =
        \\;
        \\        self.* = undefined;
        \\    }
        \\};
        \\fn make() Item { return .{ .bytes = .{ 9, 42 } }; }
        \\fn run(h: Handle) void {
        \\    var item = make();
        \\    item.finish(h);
        \\}
        \\fn invoke(p: *anyopaque) void { run(.{ .ctx = p }); }
        \\export fn start() usize { var saved: usize = 0; invoke(&saved); return saved; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "self.bytes[1]" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "@intFromPtr(self)" ++ tail, "start"));
}

test "an expanded reader lends bytes to a copied dispatch receiver only until publication" {
    const head =
        \\const Ops = struct { read: *const fn (?*anyopaque, *const Name) Error!Result };
        \\const Handle = struct { ctx: ?*anyopaque, ops: *const Ops };
        \\const Error = error{ Bad, Other };
        \\const Result = struct { value: u32 };
        \\const Reader = struct { bytes: []u8 };
        \\const Name = struct {
        \\    bytes: [2]u8,
        \\    fn read(n: *const Name, h: Handle) Error!Result { return h.ops.read(h.ctx, n); }
        \\};
        \\fn make(p: *anyopaque) Handle { return .{ .ctx = p, .ops = &.{ .read = read } }; }
        \\export fn start() u32 { var saved: usize = 0; return invoke(&saved); }
        \\fn invoke(p: *anyopaque) u32 { return run(make(p)); }
        \\fn run(h: Handle) u32 {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    var reader = Reader{ .bytes = &bytes };
        \\    return parse(h, &reader);
        \\}
        \\inline fn parse(h: Handle, r: *Reader) u32 { return relay(h, r.bytes); }
        \\var leaked: usize = 0;
        \\fn relay(h: Handle, bytes: []const u8) u32 {
    ;
    const body =
        \\
        \\    const n = Name{ .bytes = .{ bytes[0], bytes[1] } };
        \\    const result = n.read(h) catch return 0;
        \\    return result.value;
        \\}
        \\fn read(ctx: ?*anyopaque, n: *const Name) Error!Result {
    ;
    const tail = "return .{ .value = n.bytes[1] }; }";
    const read = body ++ "_ = ctx; " ++ tail;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ read, "start", 42);
    inline for (.{
        head ++ "leaked = @intFromPtr(bytes.ptr);" ++ read,
        head ++ body ++ "const saved: *usize = @ptrCast(@alignCast(ctx.?)); saved.* = @intFromPtr(n); " ++ tail,
    }, .{ 16, 22 }) |edit, line| {
        try testing.expectError(error.UnsupportedBody, s.begin(edit, "start"));
        try testing.expectEqual(line, s.diagnostic.?.location.line);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(edit, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
}

test "an incoming dispatch handle lends both receiver and value storage only until the callback returns" {
    const head =
        \\const Ops = struct { read: *const fn (?*anyopaque, *const Name, Options) Error!Result };
        \\const Handle = struct { ctx: ?*anyopaque, ops: *const Ops };
        \\const Options = struct { bias: u32, pad: u32 };
        \\const Error = error{ Bad, Other };
        \\const Result = struct { value: u32, pad: u32 };
        \\const Name = struct {
        \\    bytes: [4]u8,
        \\    fn read(n: *const Name, h: Handle, options: Options) Error!Result {
        \\        return h.ops.read(h.ctx, n, options);
        \\    }
        \\};
        \\fn make(p: *anyopaque) Handle { return .{ .ctx = p, .ops = &.{ .read = read } }; }
        \\fn run(h: Handle) u32 {
        \\    const n: Name = .{ .bytes = .{ 40, 0, 0, 0 } };
        \\    const result = n.read(h, .{ .bias = 2, .pad = 0 }) catch return 0;
        \\    return result.value;
        \\}
        \\export fn start() u32 {
        \\    var saved: usize = 0;
        \\    return invoke(&saved);
        \\}
        \\fn invoke(p: *anyopaque) u32 { return run(make(p)); }
        \\fn read(ctx: ?*anyopaque, n: *const Name, options: Options) Error!Result {
        \\    const saved: *usize = @ptrCast(@alignCast(ctx.?));
        \\    saved.* =
    ;
    const tail = "; return .{ .value = n.bytes[0] + options.bias, .pad = 0 }; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "1" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "3" ++ tail, "start", 42);
    try testing.expectEqual(3, s.committed.?.reused);
    inline for (.{ "@intFromPtr(n)", "@intFromPtr(&options)" }) |address| {
        try testing.expectError(error.UnsupportedBody, s.begin(head ++ address ++ tail, "start"));
        try testing.expectEqual(15, s.diagnostic.?.location.line);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(head ++ address ++ tail, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    try tests.checkSource(&s, head ++ "2" ++ tail, "start", 42);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "a loop may lend read-only bytes beside a used opaque destination until the callee retains them" {
    const head =
        \\const View = struct { bytes: []const u8, n: u8 };
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 1, 2 };
        \\    var out = View{ .bytes = &buf, .n = 0 };
        \\    lend(&out, &buf);
        \\    return out.n + out.bytes[0];
        \\}
        \\fn lend(out: *anyopaque, keep: []const u8) void {
        \\    var local = [_]u8{ 7, 41 };
    ;
    const read =
        \\fn read(out: *anyopaque, bytes: []const u8, keep: []const u8) void {
        \\    const v: *View = @ptrCast(@alignCast(out));
    ;
    const loop = head ++ "for (0..2) |_| read(out, &local, keep); }" ++ read;
    const safe = "v.n = bytes[1]; v.bytes = keep; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, loop ++ safe, "start", 42);
    inline for (.{
        "v.n = keep[0]; v.bytes = bytes; }",
        "v.n = keep[0]; v.bytes = bytes[1..]; }",
        "_ = keep; v.n = @truncate(@intFromPtr(bytes.ptr)); }",
    }) |body| {
        try testing.expectError(error.UnsupportedBody, s.begin(loop ++ body, "start"));
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(loop ++ body, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    try tests.checkSource(&s, loop ++ "v.n = bytes[0]; v.bytes = keep; }", "start", 8);
    try testing.expectEqual(2, s.committed.?.reused);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "_ = keep; for (0..2) |_| read(out, &local, &local); }" ++ read ++ safe, "start"));
    const back =
        \\    var next = keep;
        \\    for (0..2) |_| {
        \\        read(out, &local, next);
        \\        next = &local;
        \\    }
        \\}
    ;
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ back ++ read ++ safe, "start"));
    // The callee's loop prevents a byte summary. The original unused
    // destination proof still applies at a straight-line call.
    const unused =
        \\    read(out, &local, keep);
        \\}
        \\fn read(out: *anyopaque, bytes: []const u8, keep: []const u8) void {
        \\    _ = out;
        \\    _ = keep;
        \\    for (bytes) |b| if (b == 0) return;
        \\}
    ;
    try tests.checkSource(&s, head ++ unused, "start", 1);
    const indirect =
        \\    run(out, keep, read);
        \\    _ = &local;
        \\}
        \\fn run(out: *anyopaque, keep: []const u8, cb: *const fn (*anyopaque, []const u8, []const u8) void) void {
        \\    var local = [_]u8{ 7, 41 };
        \\    for (0..2) |_| cb(out, &local, keep);
        \\}
    ;
    try tests.checkSource(&s, head ++ indirect ++ read ++ safe, "start", 42);
}

test "a callee may index a local slice in a loop but cannot save the indexed address" {
    const head =
        \\const Sink = struct { n: u8, bytes: []const u8 };
        \\export fn start() u8 {
        \\    var out = Sink{ .n = 0, .bytes = "" };
        \\    lend(&out, 2);
        \\    return out.n;
        \\}
        \\fn lend(s: *anyopaque, n: usize) void {
        \\    var tmp = [_]u8{ 7, 35 };
        \\    for (0..2) |_| read(s, tmp[0..n]);
        \\}
        \\fn read(s: *anyopaque, b: []const u8) void {
        \\    const out: *Sink = @ptrCast(@alignCast(s));
        \\    for (0..2) |i| {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "out.n += b[i]; } }", "start", 84);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "out.bytes = b[i..]; } }", "start"));
    try tests.checkSource(&s, head ++ "out.n = b[i]; } }", "start", 35);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "a fallible record call reads a temporary but only returns the other input across edits" {
    const head =
        \\const Options = struct {
        \\    pad: u8, tag: u8,
        \\    fn init(tag: u8) Options { return .{ .pad = 1, .tag = tag }; }
        \\};
        \\const Result = struct { link: ?*const Options, address: usize, tag: u8, bytes: []const u8 };
        \\const Wrapper = struct { file: Result };
        \\export fn start() u8 {
        \\    const other = Options.init(7);
        \\    const r = wrap(&other, 17) catch return 1;
        \\    return r.file.tag;
        \\}
        \\fn wrap(other: *const Options, tag: u8) error{Bad}!Wrapper {
        \\    const file = try load(other, &.init(tag));
        \\    return .{ .file = file };
        \\}
        \\fn load(other: *const Options, opts: *const Options) error{Bad}!Result {
        \\    var n = other.tag;
        \\    if (@byteSwap(@as(u16, opts.tag) << 8) != 17) return error.Bad;
        \\    for (0..2) |_| n += opts.tag;
        \\    return .{ .bytes = "abc", .link = null, .address = @intFromPtr(
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "other), .tag = n }; }", "start", 41);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "opts), .tag = n }; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "&opts.tag), .tag = n }; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "if (n > 0) opts else other), .tag = n }; }", "start"));
    try tests.checkSource(&s, head ++ "other), .tag = n + 1 }; }", "start", 42);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "a slice capture lends the original union field to an optional pointer result" {
    const head =
        \\const Value = union(enum) { num: u64, small: u32 };
        \\const Other = union(enum) { num: u64, small: u32 };
        \\const Attr = struct { id: u64, link: ?*const u8, value:
    ;
    const body =
        \\};
        \\const List = struct {
        \\    attrs: []const Attr,
        \\    fn find(self: *const List, id: u64) ?*
    ;
    const tail =
        \\Value {
        \\        for (self.attrs) |*attr| {
        \\            if (attr.id == id) return &attr.value;
        \\        }
        \\        return null;
        \\    }
        \\};
        \\const Unit = struct { value: ?*const Value };
        \\fn lookup(attrs: []const Attr, id: u64) Unit {
        \\    const list: List = .{ .attrs = attrs };
        \\    return .{ .value = list.find(id) };
        \\}
        \\export fn start() u64 {
        \\    const attrs = [_]Attr{
        \\        .{ .link = null, .id = 3, .value = .{ .num = 11 } },
        \\        .{ .link = null, .id = 5, .value = .{ .num = 47 } },
        \\    };
        \\    if (lookup(&attrs, 6).value != null) return 1;
        \\    const ptr = lookup(&attrs, 5).value orelse return 2;
        \\    return switch (ptr.*) { .num => |n| n, .small => 3 };
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const good = head ++ "Value" ++ body ++ "const " ++ tail;
    try tests.checkSource(&s, good, "start", 47);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ body ++ "const " ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Value" ++ body ++ tail, "start"));
    try tests.checkSource(&s, good, "start", 47);
}

test "a saved optional pointer may borrow the receiver's slice but not its own storage" {
    const head =
        \\const Item = struct { n: u8 };
        \\const List = struct {
        \\    items: []Item,
        \\    other: Item,
        \\    fn first(self: *const List) ?*const Item {
        \\        return &self.
    ;
    const body =
        \\;
        \\    }
        \\};
        \\const Unit = struct { first: ?*const Item };
        \\const Alloc = struct { ctx: *anyopaque };
        \\fn save(out: *Unit, a: Alloc, unit: Unit) void {
        \\    _ = a;
        \\    out.first = unit.first;
        \\}
        \\fn scan(out: *Unit, a: Alloc, items: []Item) void {
    ;
    const loop =
        \\    for (0..2) |_| {
        \\        const list: List = .{ .items =
    ;
    const tail =
        \\, .other = .{ .n = 9 } };
        \\        const unit: Unit = .{ .first = list.first() };
        \\        save(out, a, unit);
        \\    }
        \\}
        \\var context: u8 = 1;
        \\var data = [_]Item{.{ .n = 37 }};
        \\export fn start() u8 {
        \\    var out: Unit = .{ .first = null };
        \\    scan(&out, .{ .ctx = &context }, &data);
        \\    return out.first.?.n;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const input = body ++ loop ++ "items" ++ tail;
    const good = head ++ "items[0]" ++ input;
    try tests.checkSource(&s, good, "start", 37);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "other" ++ input, "start"));
    const local = body ++ "var buf = [_]Item{.{ .n = 3 }}; _ = items;" ++ loop ++ "&buf" ++ tail;
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "items[0]" ++ local, "start"));
    try tests.checkSource(&s, good, "start", 37);
}

test "a nested snapshot can publish a definitely replaced slice in a loop" {
    const head =
        \\var context: u8 = 1;
        \\const Attr = struct { id: u8 };
        \\var data = [_]Attr{.{ .id = 21 }};
        \\var initial = [_]Attr{.{ .id = 7 }};
        \\const Alloc = struct { ctx: *anyopaque };
        \\const Unit = struct { die: Die };
        \\const Out = struct {
        \\    n: usize, saved: []Attr,
        \\    fn append(out: *Out, a: Alloc, unit: Unit) void {
        \\        _ = a;
        \\        out.saved = unit.die.attrs;
        \\        out.n += unit.die.attrs[0].id;
        \\    }
        \\};
        \\export fn start() usize {
        \\    var out: Out = .{ .n = 0, .saved = &initial };
        \\    scan(&out, .{ .ctx = &context }, &data);
        \\    return out.n + out.saved[0].id;
        \\}
        \\fn scan(out: *Out, a: Alloc, input: []Attr) void {
        \\    var buf = [_]Attr{.{ .id = 3 }};
        \\    for (0..2) |_| {
    ;
    const init = head ++ "var die: Die = .{ .tag = 5, .attrs = &buf };";
    const tail =
        \\        out.append(a, unit);
        \\    }
        \\}
        \\const Die = struct { tag: u64, attrs: []Attr };
    ;
    const snapshot = "const unit: Unit = .{ .die = die };" ++ tail;
    const good = init ++ "die.attrs = input;" ++ snapshot;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, good, "start", 63);
    inline for (.{
        init ++ "die.attrs = input; die.attrs = &buf;" ++ snapshot,
        init ++ "if (out.n == 0) die.attrs = input;" ++ snapshot,
        init ++ "const alias = &die; die.attrs = input; alias.attrs = &buf;" ++ snapshot,
        init ++ "const old = die; die.attrs = input; const unit: Unit = .{ .die = old };" ++ tail,
        head ++ "var die: Die = .{ .attrs = &buf, .other = &buf }; die.other = input;" ++
            "const unit: Unit = .{ .die = die }; out.append(a, unit); } } const Die = struct { attrs: []Attr, other: []Attr };",
    }) |bad| {
        try testing.expectError(error.UnsupportedBody, s.begin(bad, "start"));
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(bad, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
        try tests.checkSource(&fresh, good, "start", 63);
    }
    try tests.checkSource(&s, good, "start", 63);
    try testing.expect(s.committed.?.reused != 0);
}

test "a loop lends record snapshots until a generic callee saves one through the other" {
    const head =
        \\const Sink = struct { saved: []const u8 };
        \\const View = struct { ctx: *anyopaque, bytes: []const u8 };
        \\export fn start() u8 {
        \\    var sink = Sink{ .saved = "z" };
        \\    return run(&sink);
        \\}
        \\fn run(ctx: *anyopaque) u8 {
        \\    var buf = [_]u8{ 7, 11 };
        \\    const x = View{ .ctx = ctx, .bytes = &buf };
        \\    const y = View{ .ctx = ctx, .bytes = "\x0d\x0b" };
        \\    var n: u8 = 0;
        \\    for (0..2) |i| n += sum(x, y, i);
        \\    return n;
        \\}
        \\fn sum(a: anytype, b: anytype, i: usize) u8 {
    ;
    const read = "return a.bytes[i] + b.bytes[i]; }";
    const save = head ++ "const sink: *Sink = @ptrCast(@alignCast(b.ctx)); sink.saved = a.bytes;" ++ read;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ read, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(save, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(save, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, head ++ read, "start", 42);
}

test "a by-value method receiver in a loop still checks publication through another input" {
    const head =
        \\const Out = struct { saved: []const u8 };
        \\const Handle = struct { userdata: ?*anyopaque };
        \\const Context = struct { item: Item, handle: Handle };
        \\export fn start() u8 {
        \\    var out = Out{ .saved = "" };
        \\    var ctx = Context{ .item = .{ .index = 1 }, .handle = .{ .userdata = &out } };
        \\    return run(&ctx) catch 0;
        \\}
        \\fn run(ctx: *Context) !u8 {
        \\    var bytes = [_]u8{ 3, 21 };
        \\    var n: u8 = 0;
        \\    for (0..2) |_| {
        \\        const item = try ctx.item.get(ctx.handle, &bytes);
        \\        n += item.index;
        \\    }
        \\    return n;
        \\}
        \\const Item = struct {
        \\    index: u8,
        \\    fn get(self: Item, raw: Handle, bytes: []const u8) error{Bad}!Item {
        \\        const out: *Out = @ptrCast(@alignCast(raw.userdata orelse return error.Bad));
    ;
    const end = "return .{ .index = bytes[self.index] }; } };";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "_ = out; " ++ end, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "out.saved = bytes; " ++ end, "start"));
}

test "a loop lends a by-value integer array until a handle publishes its address" {
    const head =
        \\const Handle = struct { ctx: *anyopaque };
        \\const Out = struct { n: u8, saved: []const u8 };
        \\export fn start() u8 {
        \\    var out = Out{ .n = 0, .saved = "" };
        \\    run(.{ .ctx = &out }, true);
        \\    return out.n;
        \\}
        \\fn run(h: Handle, flag: bool) void {
        \\    const row = if (flag) [3]u8{ 1, 42, 3 } else [3]u8{ 4, 5, 6 };
        \\    for (0..2) |_| take(row, h);
        \\}
        \\fn take(row: [3]u8, h: Handle) void {
        \\    const out: *Out = @ptrCast(@alignCast(h.ctx));
        \\    out.n = row[1];
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "}", "start", 42);
    const publish = head ++ "out.saved = &row; }";
    try testing.expectError(error.UnsupportedBody, s.begin(publish, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(publish, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
}

test "a loop lends an immutable record snapshot and a scalar option to an opaque destination" {
    const caller =
        \\const Options = struct { index: usize };
        \\const Symbol = struct { name: ?[]const u8 };
        \\const Out = struct { saved: []const u8, n: u8 };
        \\export fn start() u8 {
        \\    var out = Out{ .saved = "z", .n = 0 };
        \\    lend(&out, .{ .index = 1 });
        \\    return out.n;
        \\}
        \\fn lend(out: *anyopaque, options: Options) void {
        \\    var bytes = [_]u8{ 31, 42 };
        \\    const s = Symbol{ .name = &bytes };
    ;
    const callee =
        \\fn consume(out: *anyopaque, index: usize, s: Symbol) void {
        \\    const dest: *Out = @ptrCast(@alignCast(out));
        \\    if (s.name) |name|
    ;
    const head = caller ++ "for (0..2) |_| consume(out, options.index, s); }" ++ callee;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ " dest.n = name[index]; }", "start", 42);
    inline for (.{
        " { dest.n = name[index]; dest.saved = name; } }",
        " { dest.n = name[index]; dest.saved = name[1..]; } }",
        " dest.n = @truncate(@intFromPtr(name.ptr) + index); }",
    }) |body| {
        try testing.expectError(error.UnsupportedBody, s.begin(head ++ body, "start"));
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(head ++ body, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    try tests.checkSource(&s, head ++ " dest.n = name[index - 1]; }", "start", 31);
    try testing.expectEqual(2, s.committed.?.reused);
    const duplicate =
        \\    for (0..2) |_| consume(out, options.index, s, s);
        \\}
        \\fn consume(out: *anyopaque, index: usize, s: Symbol, alias: Symbol) void {
        \\    const dest: *Out = @ptrCast(@alignCast(out));
        \\    if (s.name) |name| dest.n = name[index];
        \\    if (alias.name) |name| dest.saved = name;
        \\}
    ;
    try testing.expectError(error.UnsupportedBody, s.begin(caller ++ duplicate, "start"));
    const recovered =
        \\    const p: *const Parent = @fieldParentPtr("options", &options);
        \\    for (0..2) |_| consume(out, p.sibling, s);
        \\}
        \\const Parent = struct { options: Options, sibling: usize };
    ;
    try testing.expectError(error.UnsupportedBody, s.begin(caller ++ recovered ++ callee ++ " dest.n = name[index]; }", "start"));
}

test "a by-value parameter has no parent even at field offset zero" {
    const types =
        \\const Options = struct { index: u8 };
        \\const Parent = struct { options: Options, sibling: u8 };
        \\export fn start() u8 {
        \\    const p = Parent{ .options = .{ .index = 3 }, .sibling = 42 };
    ;
    const recover = "const p: *const Parent = @fieldParentPtr(\"options\", field); return p.sibling; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, types ++ "return read(&p.options); } fn read(field: *const Options) u8 {" ++ recover, "start", 42);
    try tests.checkSource(&s, types ++ "return read(p); } fn read(parent: Parent) u8 { const field = &parent.options; " ++ recover, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(types ++ "return read(p.options); } fn read(options: Options) u8 { const field = &options; " ++ recover, "start"));
}

test "a direct setter may save a different slice than the one it reads" {
    const head =
        \\const View = struct { bytes: []u8 };
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 1, 2 };
        \\    var out = View{ .bytes = &buf };
        \\    var input = [_]u8{ 7, 9 };
        \\    const n = lend(&out, &input);
        \\    input[0] = 11;
        \\    return n + out.bytes[0];
        \\}
        \\fn lend(out: *View, input: []u8) u8 {
        \\    var local = [_]u8{ 4, 31 };
    ;
    const relay =
        \\fn relay(out: *View, read: []u8, keep: []u8) u8 {
        \\    return save(out, keep, read);
        \\}
    ;
    const setter = "fn save(out: *View, keep: []u8, read: []u8) u8 {";
    const safe = "out.bytes = keep; return read[1]; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "return save(out, input, &local); }", "return relay(out, &local, input); }" ++ relay }, 0..) |call, i| {
        const source = head ++ call ++ setter;
        try tests.checkSource(&s, source ++ safe, "start", 42);
        inline for (.{ "out.bytes = read; return keep[0]; }", "out.bytes = read[1..]; return keep[0]; }" }) |body| {
            try testing.expectError(error.UnsupportedBody, s.begin(source ++ body, "start"));
            var fresh = Session.init(testing.allocator);
            defer fresh.deinit();
            try testing.expectError(error.UnsupportedBody, fresh.begin(source ++ body, "start"));
            try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
        }
        try tests.checkSource(&s, source ++ "out.bytes = keep; return read[0]; }", "start", 15);
        try testing.expectEqual(2 + i, s.committed.?.reused);
    }
    const tail = setter ++ safe;
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "_ = input; return save(out, &local, &local); }" ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "_ = input; return save(out, local[1..], &local); }" ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "return dup(out, &local, input); } fn dup(out: *View, a: []u8, b: []u8) u8 { _ = b; return save(out, a, a); }" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "var n: u8 = 0; for (0..2) |_| n += save(out, input, &local); return n; }" ++ tail, "start", 73);
    const indirect =
        \\    return run(out, input, &local, save);
        \\}
        \\fn run(out: *View, a: []u8, b: []u8, cb: *const fn (*View, []u8, []u8) u8) u8 {
        \\    return cb(out, a, b);
        \\}
    ;
    try tests.checkSource(&s, head ++ indirect ++ tail, "start", 42);
}

fn checkTableEdits(good: [:0]const u8, edits: []const [:0]const u8) !void {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, good, "start", 42);
    for (edits) |edit| {
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(edit, "start"));
        _ = try s.request("root.zig", "start");
        try testing.expectError(error.UnsupportedBody, s.supplyAndGenerate(edit));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    try tests.checkSource(&s, good, "start", 42);
}

test "a caller table with external children can feed a private scratch writer" {
    const writer =
        \\const R = struct { saved: []const []u8, child: []u8, n: u8 };
        \\fn gather(out: [][]u8, parts: []const []u8) void {
    ;
    const read =
        \\}
        \\fn read(ctx: *anyopaque, data: [][]u8) error{Bad}!usize {
        \\    const r: *R = @ptrCast(@alignCast(ctx));
        \\    var scratch: [2][]u8 = undefined;
        \\    gather(&scratch, data);
    ;
    const body =
        \\    r.n = scratch[0][1];
        \\    return r.n;
        \\}
        \\fn stream(ctx: *anyopaque, bytes: []u8) error{Bad}!usize {
    ;
    const table = "var data: [1][]u8 = .{bytes};";
    const local = "var buf = [_]u8{bytes[0], bytes[1]}; var data: [1][]u8 = .{&buf};";
    const tail =
        \\    const n = try read(ctx, &data);
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var r = R{ .saved = &.{}, .child = &.{}, .n = 0 };
        \\    var bytes = [_]u8{ 7, 42 };
        \\    return @intCast(stream(&r, &bytes) catch 0);
        \\}
    ;
    const head = writer ++ "for (parts, 0..) |buf, i| out[i] = buf;" ++ read;
    const noop = writer ++ "_ = parts; _ = out;" ++ read;
    try checkTableEdits(head ++ body ++ table ++ tail, &.{
        head ++ "r.saved = data;" ++ body ++ table ++ tail,
        noop ++ body ++ table ++ tail,
    });
    try checkTableEdits(head ++ body ++ local ++ tail, &.{
        head ++ "r.child = data[0];" ++ body ++ local ++ tail,
        noop ++ body ++ local ++ tail,
    });
}

test "only the original scratch prefix can reach a by-value callback message" {
    const types =
        \\const File = struct { n: u32 };
        \\const Job = struct { file: File, data: []const []u8 };
        \\const Message = union(enum) { read: Job, stop };
        \\const Result = union(enum) { count: usize, stop };
        \\const Ops = struct { run: *const fn (?*anyopaque, Message) error{Bad}!Result };
        \\const Handle = struct { ptr: ?*anyopaque, ops: *const Ops };
        \\const R = struct { h: Handle, file: File, saved: []const []u8 };
        \\fn run(ctx: ?*anyopaque, msg: Message) error{Bad}!Result {
    ;
    const consume =
        \\    return .{ .count = msg.read.data[0][1] + msg.read.file.n };
        \\}
        \\fn send(file: File, h: Handle, data: []const []u8) error{Bad}!usize {
    ;
    const callback =
        \\    return (try h.ops.run(h.ptr, .{ .read = .{ .file = file, .data = data } })).count;
        \\}
        \\fn gather(out: [][]u8, parts: []const []u8) void {
    ;
    const write = "for (parts, 0..) |buf, i| out[i] = buf;";
    const body =
        \\}
        \\fn read(r: *R, data: [][]u8) error{Bad}!usize {
        \\    const h = r.h;
        \\    var scratch: [2][]u8 = undefined;
    ;
    const gather = "gather(&scratch, data);";
    const prefix = "const dest = scratch[0..data.len];";
    const call = "const n = try send(r.file, h, dest);";
    const tail =
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    const ops = Ops{ .run = run };
        \\    var r = R{ .h = .{ .ptr = null, .ops = &ops }, .file = .{ .n = 2 }, .saved = &.{} };
        \\    var bytes = [_]u8{ 7, 40 };
        \\    var parts = [_][]u8{ &bytes };
        \\    return @intCast(read(&r, &parts) catch 0);
        \\}
    ;
    const save = "const r: *R = @ptrCast(@alignCast(h.ptr.?)); r.saved = data[0..data.len];";
    const head = types ++ "_ = ctx;" ++ consume;
    const source = head ++ callback ++ write ++ body ++ gather;
    try checkTableEdits(source ++ prefix ++ call ++ tail, &.{
        types ++ "const r: *R = @ptrCast(@alignCast(ctx.?)); r.saved = msg.read.data;" ++ consume ++ callback ++ write ++ body ++ gather ++ prefix ++ call ++ tail,
        head ++ save ++ callback ++ write ++ body ++ gather ++ prefix ++ call ++ tail,
        head ++ callback ++ "_ = parts; _ = out;" ++ body ++ gather ++ prefix ++ call ++ tail,
        head ++ callback ++ write ++ body ++ prefix ++ call ++ tail,
        source ++ "const dest = scratch[1..data.len];" ++ call ++ tail,
        source ++ prefix ++ call ++ "const alias = dest; r.saved = alias;" ++ tail,
    });
}

test "a reused callback may save local bytes without modifying the original array" {
    const head =
        \\const View = struct { items: []u8 };
        \\export fn start() u8 {
        \\    var a = [_]u8{ 7 };
        \\    var v = View{ .items = &a };
        \\    give(&v, consume);
        \\    return a[0];
        \\}
        \\fn give(v: *View, cb: *const fn (*View, []u8) void) void {
        \\    var local = [_]u8{ 42 };
    ;
    const tail =
        \\}
        \\fn consume(v: *View, bytes: []u8) void { sink(v, bytes); }
        \\fn sink(v: *View, bytes: []u8) void {
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ true, false }) |indirect| {
        const call = if (indirect) "cb" else "_ = cb; consume";
        const source = head ++ call ++ "(v, &local);\n" ++ tail;
        try tests.checkSource(&s, source ++ "v.items[0] = bytes[0]; }", "start", 42);
        inline for (.{ "v.items = bytes; }", "v.items.ptr = bytes.ptr; }" }) |store| {
            if (indirect) {
                // start reads a, never the expired v.items.
                try tests.checkSource(&s, source ++ store, "start", 7);
                continue;
            }
            try testing.expectError(error.UnsupportedBody, s.begin(source ++ store, "start"));
            var fresh = Session.init(heap.allocator());
            defer fresh.deinit();
            try testing.expectError(error.UnsupportedBody, fresh.begin(source ++ store, "start"));
            try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
            _ = try s.request("root.zig", "start");
            try testing.expectError(error.UnsupportedBody, s.supplyAndGenerate(source ++ store));
            try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
        }
        try tests.checkSource(&s, source ++ "v.items[0] = bytes[0] - 1; }", "start", 41);
        try testing.expectEqual(3, s.committed.?.reused);
    }
}

test "indirect writes cannot invalidate a by-value array iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn set(a: []u8) void { a[1] = 9; }
        \\export fn start() u8 { return sum(set); }
        \\fn sum(cb: *const fn ([]u8) void) u8 {
        \\    var a = [_]u8{ 1, 2 };
        \\    var n: u8 = 0;
    ;
    const tail = ") |b| { n += b; cb(&a); } return n; }";
    try tests.checkSource(&s, prefix ++ "for (&a" ++ tail, "start", 10);
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "for (a" ++ tail, "start"));
}

test "callback integer aliases match the underlying scalar" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn read(n: i32) u8 { return @intCast(50 + n); }
        \\fn apply(cb: *const fn (Device.Handle) u8) u8 { return cb(-7); }
        \\export fn start() u8 { return apply(read); }
    ;
    const head = "const Device = struct { pub const Handle = ";
    const source = head ++ "i32; };" ++ body;
    try tests.checkSource(&s, source, "start", 43);
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 43 });
    inline for (.{ "u32", "i16" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ ty ++ "; };" ++ body, "start"));
    }
}

test "callback packed snapshots and scalar aliases use distinct argument slots" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Wide = packed struct { lo: u64, hi: u8 };
        \\const Enabled = bool;
        \\const Weight = f32;
        \\const Pair = u128;
        \\const Tail = u7;
        \\fn read(w: Wide, ok: bool, n: f32, x: u128, tail: Tail) u8 {
        \\    if (!ok or n != 1.5 or x != 0x10000000000000003 or w.lo != 17) return 0;
        \\    return w.hi + tail;
        \\}
        \\fn apply(cb: *const fn (Wide, Enabled, Weight, Pair, u7) u8) u8 {
        \\    const w = Wide{ .lo = 17, .hi = 73 };
        \\    return cb(w, true, 1.5, 0x10000000000000003, 8);
        \\}
        \\export fn start() u8 { return apply(read); }
    ;
    try tests.checkSource(&s, source, "start", 81);
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 81 });
}

test "callback packed parameters retain their declaration and carrier" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Flags = packed struct { a: bool = true, b: bool = false, c: bool = false, d: bool = false };
        \\const Alias = Flags;
        \\const Other = packed struct { a: bool, b: bool, c: bool, d: bool };
        \\fn read(f: Flags, n: u8) u8 { return if (f.a and f.c and !f.d) n else 0; }
        \\export fn start() u8 { return apply(read); }
        \\fn apply(cb: *const fn (
    ;
    const source = prefix ++ "Alias, u8) u8) u8 { return cb(.{ .c = true }, 59); }";
    try tests.checkSource(&s, source, "start", 59);
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 59 });
    inline for (.{ "Other", "u8", "i8" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ ty ++ ", u8) u8) u8 { _ = cb; return 0; }", "start"));
    }
}

test "callback binding checks inferred single pointer contexts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Failed};
        \\fn apply(ctx: anytype, comptime Err: type, comptime cb: fn (@TypeOf(ctx)) Err!void) Err!void { return cb(ctx); }
        \\fn increment(n: *usize) E!void { n.* += 1; }
        \\export fn start() u8 {
        \\    var n: usize = 16;
        \\    apply(&n, E, increment) catch return 0;
        \\    return @intCast(n);
        \\}
    , "start", 17);
    const prefix =
        \\fn bind(ctx: anytype, comptime cb: fn (@TypeOf(ctx)) void) void { _ = cb; }
        \\export fn start() u8 { const n: usize = 1; bind(&n, read); return 0; }
        \\fn read(_:
    ;
    inline for (.{ "*usize", "*const isize", "usize" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ ty ++ ") void {}", "start"));
    }
}

test "callback binding accepts read-only views of mutable array contexts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn apply(ctx: anytype, comptime cb: fn (@TypeOf(ctx)) u8) u8 { return cb(ctx); }
        \\export fn start() u8 { var a = [3]u8{ 1, 4, 7 }; return apply(&a, read); }
        \\fn read(a:
    ;
    const suffix = ") u8 { return a[2]; }";
    try tests.checkSource(&s, prefix ++ "*const [3]u8" ++ suffix, "start", 7);
    inline for (.{ "*const [4]u8", "*const [3]u16", "[3]u8" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ ty ++ suffix, "start"));
    }
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn bind(ctx: anytype, comptime cb: fn (@TypeOf(ctx)) void) void { _ = cb; }
        \\fn write(_: *[3]u8) void {}
        \\export fn start() u8 { const a = [3]u8{ 1, 4, 7 }; bind(&a, write); return 0; }
    , "start"));
}

test "callback binding checks nested array contexts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn apply(ctx: anytype, comptime cb: fn (@TypeOf(ctx)) u8) u8 { return cb(ctx); }
        \\export fn start() u8 { var a: [2][3]u8 = undefined; a[1][2] = 17; return apply(&a, read); }
        \\fn read(a:
    ;
    const suffix = ") u8 { return a[1][2]; }";
    try tests.checkSource(&s, prefix ++ "*const [2][3]u8" ++ suffix, "start", 17);
    inline for (.{ "*const [3][3]u8", "*const [2][4]u8", "*const [2][3]u16" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ ty ++ suffix, "start"));
    }
}

test "a local comparator captures an array context type and forwards records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { index: u8 };
        \\fn less(weights: [3]u4, a: Item, b: Item) bool { return weights[a.index] < weights[b.index]; }
        \\fn invoke(pair: anytype) bool { return pair.testOrder(); }
        \\fn compare(comptime T: type, ctx: anytype, comptime cb: fn (@TypeOf(ctx), T, T) bool, a: T, b: T) bool {
        \\    const Pair = struct {
        \\        weights: @TypeOf(ctx), left: T, right: T,
        \\        fn call(c: @TypeOf(ctx), x: T, y: T) bool { return cb(c, x, y) and !cb(c, y, x); }
        \\        fn testOrder(self: @This()) bool { return call(self.weights, self.left, self.right); }
        \\    };
        \\    return invoke(Pair{ .weights = ctx, .left = a, .right = b });
        \\}
        \\export fn start() u8 {
        \\    return @intFromBool(compare(Item, [3]u4{ 12, 5, 9 }, less, .{ .index = 2 }, .{ .index = 0 }));
        \\}
    , "start", 1);
}

test "callback binding checks inferred array contexts by value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn apply(ctx: anytype, comptime cb: fn (@TypeOf(ctx)) u8) u8 { return cb(ctx); }
        \\export fn start() u8 { return apply([2]u4{ 3, 11 }, read); }
        \\fn read(a:
    ;
    const suffix = ") u8 { return a[1]; }";
    try tests.checkSource(&s, prefix ++ "[2]u4" ++ suffix, "start", 11);
    inline for (.{ "[3]u4", "[2]u8" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ ty ++ suffix, "start"));
    }
}

test "callback binding checks array lengths, elements and both words of u128" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn target(_: [4]u8, _: [0]u16, _: u128) void {}
        \\export fn start() u8 { return bind(target); }
        \\fn bind(_: *const fn (
    ;
    const suffix = ") void) u8 { return 7; }";
    try tests.checkSource(&s, prefix ++ "[2 * 2]u8, [0]u16, u128" ++ suffix, "start", 7);
    inline for (.{ "[3]u8, [0]u16, u128", "[4]u8, [0]u8, u128", "[4]u8, [0]u16, u64" }) |params| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ params ++ suffix, "start"));
    }
    const slices = tests.repeat("[]u8, ", 31);
    // Only the empty array leaves both words available for u128.
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ slices ++ "[0]u8, u128" ++ suffix, "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin(prefix ++ slices ++ "[1]u8, u128" ++ suffix, "start"));
}

test "callbacks check parameter identity, argument mutability and expanded slot limits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const W = struct { n: u8 };
        \\const V = struct { n: u8 };
        \\fn put(_: *W, _: []u8) void {}
        \\export fn start() u8 { return apply(put); }
        \\fn apply(cb: *const fn (
    ;
    inline for (.{ "*V, []u8", "*const W, []u8", "*W, []const u8", "*W, [:0]const u8", "*W, []i8", "*W, *u8" }) |params| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ params ++ ") void) u8 { _ = cb; return 1; }", "start"));
    }
    inline for (.{ "*W, [*]u8", "*W, [][][]u8", "*W" ++ tests.repeat(", []u8", 32) }) |params| {
        try testing.expectError(error.UnsupportedSignature, s.begin(prefix ++ params ++ ") void) u8 { _ = cb; return 1; }", "start"));
    }
    const apply = prefix ++ "*W, []u8) void) u8 { var w = W{ .n = 1 };";
    try testing.expectError(error.TypeMismatch, s.begin(apply ++ "cb(&w, \"abc\"); return w.n; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(apply ++ "var a = [_]u8{2}; w.n += 1; cb(w, &a); return w.n; }", "start"));
}

test "fallible callbacks preserve private error names across forwarding and reordered sets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const E = error{WriteFailed, Closed};
        \\fn invoke(cb: *const fn (usize) E!usize, x: usize) E!usize { return cb(x); }
        \\fn relay(cb: *const fn (usize) error{Closed, WriteFailed}!usize, x: usize) E!usize { return try invoke(cb, x); }
        \\fn probe(x: usize) u8 {
        \\    const n = relay(&lib.write, x) catch |e| switch (e) {
        \\        error.WriteFailed => return 1,
        \\        error.Closed => return 2,
        \\    };
        \\    return @intCast(n - 0x100000000);
        \\}
        \\export fn start() u8 { return probe(0) * 100 + probe(1) * 10 + probe(7); }
    ;
    const lib =
        \\fn fail() error{WriteFailed}!usize { return error.WriteFailed; }
        \\pub fn write(x: usize) E!usize {
        \\    if (x == 0) return fail();
        \\    if (x == 1) return error.Closed;
        \\    return x + 0x100000000;
        \\}
    ;
    inline for (.{ "Closed, WriteFailed", "WriteFailed, Closed" }) |members| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "lib.zig", .bytes = "const E = error{" ++ members ++ "};\n" ++ lib },
        };
        const image = try s.compileFiles(&files, "start");
        defer testing.allocator.free(image);
        try tests.checkImage(&files, "start", 127, image);
        if (tests.native) try tests.execute(image, .{ .exited = 127 });
    }
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = "const E = error{WriteFailed, Closed, Timeout};\n" ++ lib },
    }, "start"));
}

test "callback try widens void errors and packed callback success retains its payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const E = error{WriteFailed, Closed};
        \\fn flush(x: u8) error{WriteFailed}!void { if (x == 0) return error.WriteFailed; }
        \\fn run(cb: *const fn (u8) error{WriteFailed}!void, x: u8) E!u16 {
        \\    try cb(x);
        \\    if (x == 1) return error.Closed;
        \\    return 0xff07;
        \\}
        \\fn write(x: u8) E!u16 { return run(flush, x); }
        \\fn probe(cb: *const fn (u8) E!u16, x: u8) u8 {
        \\    const n = cb(x) catch |e| { if (e == error.Closed) return 2; return 1; };
        \\    return @intCast(n - 0xff00);
        \\}
        \\export fn start() u8 { return probe(write, 0) * 100 + probe(write, 1) * 10 + probe(write, 2); }
    ;
    try tests.checkSource(&s, source, "start", 127);
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 127 });
}

test "field calls capture the callback before an argument overwrites it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct {
        \\    f: *const fn (u32) u32,
        \\    fn one(x: u32) u32 { return x + 1; }
        \\    fn two(x: u32) u32 { return x + 2; }
        \\};
        \\export fn start() u32 {
        \\    var s: S = undefined;
        \\    s.f = S.one;
        \\    const p: *const S = &s;
        \\    const a = p.f(blk: { s.f = S.two; break :blk 3; });
        \\    const b = @field(p, "f")(blk: { s.f = S.one; break :blk 5; });
        \\    return a * 100 + b * 10 + s.f(0);
        \\}
    , "start", 471);
}

test "fallible callback fields retain qualified enum results across forwarding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Dir = @import("dir.zig");
        \\const Table = struct { create: *const fn (bool) Dir.Failure!Dir.Status };
        \\fn forward(t: *const Table, fail: bool) error{Busy,Denied}!Dir.Status {
        \\    return t.create(fail);
        \\}
        \\export fn main() u8 {
        \\    const t = Table{ .create = Dir.create };
        \\    const status = forward(&t, false) catch return 1;
        \\    if (status != .created) return 2;
        \\    _ = forward(&t, true) catch |err| return if (err == error.Denied) 42 else 3;
        \\    return 4;
        \\}
    ;
    const dir =
        \\pub const Failure = error{Denied};
        \\pub fn create(fail: bool) Failure!Status {
        \\    if (fail) return error.Denied;
        \\    return .created;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "dir.zig", .bytes = dir ++ "pub const Status = enum { existed, created };" },
    };
    try tests.checkFiles(&s, &files, "main", 42);
    files[1].bytes = dir ++ "pub const Status = enum(u64) { existed, created = 0x100000002 };";
    try tests.checkFiles(&s, &files, "main", 42);
}

test "fallible callback fields follow imported integer aliases across result ABI changes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const net = @import("net.zig");
        \\const Table = struct { connect: *const fn (bool) error{Denied}!net.Handle };
        \\export fn main() u8 {
        \\    const t = Table{ .connect = net.connect };
        \\    const h = t.connect(false) catch return 1;
        \\    if (h != net.expected) return 2;
        \\    _ = t.connect(true) catch |err| return if (err == error.Denied) 42 else 3;
        \\    return 4;
        \\}
    ;
    const net =
        \\pub fn connect(fail: bool) error{Denied}!Handle {
        \\    if (fail) return error.Denied;
        \\    return expected;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "net.zig", .bytes = net ++ "pub const Handle = i32; pub const expected = -123456789;" },
    };
    try tests.checkFiles(&s, &files, "main", 42);
    files[1].bytes = net ++ "pub const Handle = u64; pub const expected = 0x100000002;";
    try tests.checkFiles(&s, &files, "main", 42);
}

test "fallible callback fields reject distinct enum payloads and incompatible errors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Status = enum { existed, created };
        \\const Other = enum { existed, created };
        \\const Table = struct { create: *const fn () error{Denied}!Status };
        \\export fn start() u8 {
        \\    const t = Table{ .create = create };
        \\    const status = t.create() catch return 1;
        \\    return if (status == .created) 42 else 2;
        \\}
    ;
    try tests.checkSource(&s, source ++ "fn create() error{Denied}!Status { return .created; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn create() error{Denied}!Other { return .created; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn create() error{Busy}!Status { return error.Busy; }", "start"));
}

test "fallible optional record callbacks distinguish presence, null and error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const E = error{Busy};
        \\const Item = struct { value: u32 };
        \\const Other = struct { value: u32 };
        \\const Table = struct { get: *const fn (u8) E!?Item };
        \\fn read(t: *const Table, n: u8) u8 {
        \\    const item = t.get(n) catch return 71;
        \\    if (item == null) return 53;
        \\    return @intCast(item.?.value - 1000);
        \\}
    ;
    const body =
        \\    if (n == 0) return error.Busy;
        \\    if (n == 1) return null;
        \\    return .{ .value = 1037 };
        \\}
        \\export fn start() u8 {
        \\    const t: Table = .{ .get = get };
    ;
    const source = types ++ "fn get(n: u8) E!?Item {" ++ body;
    inline for (.{ "2", "1", "0" }, .{ 37, 53, 71 }) |input, expected| {
        try tests.checkSource(&s, source ++ "return read(&t, " ++ input ++ "); }", "start", expected);
    }
    try testing.expectError(error.TypeMismatch, s.begin(types ++ "fn get(n: u8) E!?Other {" ++ body ++ "return read(&t, 2); }", "start"));
}

test "fallible callback arrays preserve record identity, length and status" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\const Item = struct { id: u64, tag: u8 };
        \\const Other = struct { id: u64, tag: u8 };
        \\const E = error{Closed, Empty};
        \\fn relay(cb: *const fn (u8) E![2]Item, x: u8) E![2]Item { return cb(x); }
        \\fn probe(x: u8) u8 {
        \\    const pair = relay(make, x) catch |e| { if (e == error.Closed) return 80; return 30; };
        \\    return @intCast(pair[0].id + pair[1].tag + pair.len);
        \\}
        \\export fn start() u8 { return probe(0) + probe(1) + probe(5); }
        \\
    ;
    const source = caller ++
        \\fn make(x: u8) E![2]Item {
        \\    if (x == 0) return error.Closed;
        \\    if (x == 1) return error.Empty;
        \\    return .{ .{ .id = 12, .tag = 7 }, .{ .id = 31, .tag = x } };
        \\}
    ;
    try tests.checkSource(&s, source, "start", 129);
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 129 });
    inline for (.{ "E![2]Other", "E![3]Item", "error{Missing}![2]Item" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(caller ++ "fn make(_: u8) " ++ ty ++ " { unreachable; }", "start"));
    }
    try testing.expectError(error.ArrayLengthMismatch, s.begin(caller ++ "fn make(_: u8) E![2]Item { return .{ .{ .id = 1, .tag = 2 } }; }", "start"));
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn make() error{Closed}![0]Item { return .{}; }
        \\fn probe(cb: *const fn () error{Closed, Empty}![0]Item) u8 {
        \\    const items = cb() catch return 99;
        \\    return items.len;
        \\}
        \\export fn start() u8 { return probe(make); }
    , "start", 0);
}

test "fallible callback arrays resolve qualified field results in their defining file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Table = struct { make: *const fn (u8) lib.Item.E![3]lib.Item };
        \\fn make(x: u8) lib.Item.E![3]lib.Item {
        \\    return .{ .{ .n = 5 }, .{ .n = 11 }, .{ .n = x } };
        \\}
        \\export fn start() u8 {
        \\    const table = Table{ .make = make };
        \\    const items = table.make(37) catch return 0;
        \\    return @intCast(items[2].n + items.len);
        \\}
        },
        .{ .path = "lib.zig", .bytes = "pub const Item = struct { n: u8, pub const E = error{Closed}; };" },
    };
    const image = try s.compileFiles(&files, "start");
    defer testing.allocator.free(image);
    try tests.checkImage(&files, "start", 40, image);
    if (tests.native) try tests.execute(image, .{ .exited = 40 });
}

test "callback results require matching payloads and closed error sets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\fn apply(cb: *const fn (u8) error{WriteFailed}!usize) usize { return cb(1) catch 0; }
        \\export fn start() u8 { return @intCast(apply(write)); }
    ;
    try tests.checkSource(&s, "fn write(x: u8) error{WriteFailed}!u64 { return x; }\n" ++ caller, "start", 1);
    inline for (.{ "usize", "error{WriteFailed}!i64", "error{WriteFailed}!u32", "error{WriteFailed}!void", "error{Closed}!usize", "error{WriteFailed,Closed}!usize", "anyerror!usize" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin("fn write(_: u8) " ++ ty ++ " { unreachable; }\n" ++ caller, "start"));
    }
    // A full set of scalar inputs leaves no slot for the wide success result.
    try testing.expectError(error.UnsupportedSignature, s.begin(
        "fn apply(cb: *const fn (" ++ tests.repeat("u8,", 64) ++ ") error{WriteFailed}!usize) void { _ = cb; }" ++
            "export fn start() u8 { apply(undefined); return 0; }",
        "start",
    ));
}

test "conditional callee selects once before its argument and checks both signatures" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\var trace: u8 = 0;
        \\fn choose(x: bool) bool { trace = trace * 10 + 1; return x; }
        \\fn arg() u8 { trace = trace * 10 + 2; return 7; }
        \\fn add(x: u8) u8 { return trace + x; }
        \\fn apply(x: bool) u8 { return (if (choose(x)) &add else &sub)(arg()); }
        \\export fn start() u8 {
        \\    if (apply(true) != 19) return 1;
        \\    trace = 0;
        \\    return apply(false);
        \\}
    ;
    try tests.checkSource(&s, source ++ "fn sub(x: u8) u8 { return trace - x; }", "start", 5);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn sub(_: u16) u8 { return 5; }", "start"));
}

test "runtime callbacks forward a word, demand distinct targets and replay edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const caller =
        \\fn apply(cb: *const fn (u8) u8, x: u8) u8 { return cb(x); }
        \\fn relay(x: u8, cb: *const fn (u8) u8) u8 { return apply(cb, x); }
        \\export fn start() u8 { return relay(apply(&twice, 19), bump); }
        \\fn unused() u8 { return 256; }
    ;
    const twice = "fn twice(x: u8) u8 { return x *% 2; }\n";
    for ([_]u8{ 4, 231, 0 }, 0..) |delta, revision| {
        var buf: [1024]u8 = undefined;
        const source = try std.mem.printSentinel(&buf, "{s}fn bump(x: u8) u8 {{ return x +% {d}; }}\n{s}", .{ twice, delta, caller }, 0);
        const expected = @as(u8, @truncate(38 + @as(u16, delta)));
        try tests.checkSource(&s, source, "start", expected);
        try testing.expectEqual(5, s.committed.?.units.count());
        if (revision != 0) try testing.expectEqual(4, s.committed.?.reused);
    }
    try testing.expectError(error.TypeMismatch, s.begin(twice ++ "fn bump(_: i8) u8 { return 7; }\n" ++ caller, "start"));
    try testing.expectError(error.OutOfRange, s.begin(twice ++ "fn bump(_: u8) u8 { return 256; }\n" ++ caller, "start"));
}

test "callback composition agrees with a two-operation model across target edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const Op = enum {
        local,
        imported,

        const Self = @This();

        fn eval(op: Self, n: u8) u8 {
            return switch (op) {
                .local => n +% 7,
                .imported => n *% 3,
            };
        }
    };
    const prefix =
        \\const lib = @import("lib.zig");
        \\fn op(x: u8) u8 { return x +% 7; }
        \\fn compose(a: *const fn (u8) u8, b: *const fn (u8) u8) u8 { return b(a(83)); }
    ;
    const names = [_][]const u8{ "op", "&lib.op" };
    for (std.enums.values(Op), names) |a, first| {
        for (std.enums.values(Op), names) |b, second| {
            var buf: [512]u8 = undefined;
            const root = try std.mem.printSentinel(&buf, "{s}\nexport fn start() u8 {{ return compose({s}, {s}); }}", .{ prefix, first, second }, 0);
            try tests.checkFiles(&s, &.{
                .{ .path = "root.zig", .bytes = root },
                .{ .path = "lib.zig", .bytes = "pub fn op(x: u8) u8 { return 3 *% x; }" },
            }, "start", b.eval(a.eval(83)));
            try testing.expectEqual(@as(usize, if (a == b) 3 else 4), s.committed.?.units.count());
        }
    }
}

test "callback signature changes invalidate callers even when the ABI width stays the same" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const caller = "fn id(x: u8) u8 { return x; }\nexport fn start() u8 { return apply(&id); }";
    const head = "fn apply(cb: *const fn (";
    const tail = ") u8) u8 { return cb(7); }\n" ++ caller;
    try tests.checkSource(&s, head ++ "u8" ++ tail, "start", 7);
    inline for (.{ "i8", "bool", "u8, u8" }) |ty| try testing.expectError(error.TypeMismatch, s.begin(head ++ ty ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "u8) i8) u8 { _ = cb(7); return 7; }\n" ++ caller, "start"));
    try testing.expectError(error.ArgumentCount, s.begin(head ++ "u8) u8) u8 { return cb(); }\n" ++ caller, "start"));
    try testing.expectEqual(1, s.diagnostic.?.reason.argument_count.expected);
    try testing.expectEqual(0, s.diagnostic.?.reason.argument_count.found);
    try testing.expectError(error.ArgumentOutOfRange, s.begin(head ++ "u8) u8) u8 { return cb(256); }\n" ++ caller, "start"));
}

test "erasing function addresses preserves the selected code symbol" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn file() void {}
        \\const Outer = struct { fn file() void {} };
        \\fn address(ptr: *const anyopaque) usize { return @intFromPtr(ptr); }
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn a(_: ?struct { x: u8 }) void {}
        \\        fn b(_: error{}!struct { x: u8 }) void {}
        \\        fn packedPtr(_: *packed struct { x: u8 }) void {}
        \\        fn nested(_: *struct { x: *packed struct { x: u8 } }) void {}
        \\    };
        \\    const a: *const anyopaque = &S.a;
        \\    const b: *const anyopaque = &S.b;
        \\    const c: *const anyopaque = &file;
        \\    const fp: *const fn () void = &file;
        \\    const alias: *const anyopaque = fp;
        \\    const other: *const anyopaque = &Outer.file;
        \\    if (a == b or c == a) return 1;
        \\    if (@intFromPtr(a) != @intFromPtr(&S.a)) return 2;
        \\    if (c != alias or c == other) return 3;
        \\    if (address(&S.packedPtr) == address(&S.nested)) return 4;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(
        \\fn file() void {}
        \\export fn start() usize {
        \\    const ptr: *anyopaque = &file;
        \\    return @intFromPtr(ptr);
        \\}
    , "start"));
}

test "taking a function address demands its body and rebinds by name after edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const caller =
        \\fn address() usize { return @intFromPtr(&target); }
        \\export fn start() u8 {
        \\    const a = address();
        \\    if (a == 0 or a != @intFromPtr(&target)) return 1;
        \\    if (a == @intFromPtr(&other) or a == @intFromPtr(&counter)) return 2;
        \\    return 42;
        \\}
        \\const counter = [1]u8{0};
        \\fn unused() u8 { return 256; }
    ;
    const other = "fn other() u8 { return 3; }\n";
    const first = "fn target() u8 { return 7; }\n" ++ other ++ caller;
    const edited = other ++ "fn target() u8 { return 11; }\n" ++ caller;
    try tests.checkSource(&s, first, "start", 42);
    try tests.checkSource(&s, edited, "start", 42);
    try testing.expectEqual(4, s.committed.?.units.count());
    try testing.expectEqual(3, s.committed.?.reused);
    const invalid = other ++ "fn target() u8 { return 256; }\n";
    try testing.expectError(error.OutOfRange, s.compile(invalid ++ caller, "start"));
    try testing.expectError(error.UnsupportedSignature, s.compile(other ++ "fn target(x: anytype) u8 { return x; }\n" ++ caller, "start"));
    try tests.checkSource(&s, invalid ++ "export fn start() u8 { return 5; }", "start", 5);
    try testing.expectEqual(1, s.committed.?.units.count());
}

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

test "many pointer parameter alignment reaches generic reflection without strengthening a borrow" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn describe(p: anytype) usize {
        \\    const info = @typeInfo(@TypeOf(p));
        \\    if (info != .pointer or info.pointer.size != .many or info.pointer.attrs.@"const") return 99;
        \\    const a = info.pointer.attrs.@"align" orelse @alignOf(info.pointer.child);
        \\    return 10 * @sizeOf(info.pointer.child) + a;
        \\}
        \\fn weak(p: [*]align(1) u32) usize { return describe(p); }
        \\fn probe(p: [*]u32) usize { return describe(p) + weak(p); }
        \\export fn start() usize { var a = [_]u32{1}; return probe(&a); }
    ;
    try tests.checkSource(&s, source, "start", 85);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn strong(p: [*]align(8) u32) usize { return @intFromPtr(p); }
        \\export fn probe(p: [*]u32) usize { return strong(p); }
        \\export fn start() usize { return 0; }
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

test "factory slice result evaluates a method alignment and retains qualifiers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Sizes = struct { const A = struct { fn bytes() usize { return ";
    const body =
        \\; } }; };
        \\fn Pool(comptime T: type) type {
        \\    return struct {
        \\        n: T,
        \\        fn bytes(xs: []u32) []align(Sizes.A.bytes())
    ;
    const tail =
        \\ u8 { return @ptrCast(xs); }
        \\    };
        \\}
        \\export fn main() usize {
        \\    var words = [_]u32{42};
        \\    const b = Pool(u8).bytes(&words);
    ;
    const read = "return @typeInfo(@TypeOf(b)).pointer.attrs.@\"align\".? + b[0]; }";
    const write = "b[0] = 7; return words[0]; }";
    try tests.checkSource(&s, head ++ "4" ++ body ++ tail ++ write, "main", 7);
    try tests.checkSource(&s, head ++ "4" ++ body ++ " allowzero" ++ tail ++ "if (@TypeOf(b) != []align(4) allowzero u8) return 1; return b[0]; }", "main", 42);
    try tests.checkSource(&s, head ++ "2" ++ body ++ " const" ++ tail ++ read, "main", 44);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "2" ++ body ++ " const" ++ tail ++ write, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "8" ++ body ++ tail ++ read, "main"));
    try testing.expectError(error.OutOfRange, s.begin(head ++ "3" ++ body ++ tail ++ read, "main"));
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

test "aligned slice parameters check callers and narrow subslices after edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head = "fn read(b: []align(";
    const tail =
        \\) const u8) usize {
        \\    return @typeInfo(@TypeOf(b)).pointer.attrs.@"align".? + b[0];
        \\}
        \\fn edit(b: []align(4) u8) usize {
        \\    const tail = b[2..];
        \\    if (@TypeOf(b) != []align(4) u8 or @TypeOf(tail) != []align(2) u8) return 99;
        \\    tail[0] = 40;
        \\    return read(tail);
        \\}
        \\export fn main() usize {
        \\    var words = [_]u32{ 1, 2 };
        \\    const xs: []u32 = &words;
        \\    return edit(@ptrCast(xs));
        \\}
    ;
    try tests.checkSource(&s, head ++ "2" ++ tail, "main", 42);
    try tests.checkSource(&s, head ++ "1" ++ tail, "main", 41);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "4" ++ tail, "main"));
    const config = "const Layout = struct { const block = struct { const alignment = 2; }; };";
    try tests.checkSource(&s, config ++ head ++ "Layout.block.alignment" ++ tail, "main", 42);
}

test "aligned casts use the captured tuple layout of each expansion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\inline fn check(args: anytype, bytes: []u8, offset: usize) bool {
        \\    const Args = @TypeOf(args);
        \\    const Instance = struct { args: Args, n: u32 };
        \\    const p: *Instance = @ptrCast(@alignCast(&bytes[offset]));
        \\    return @intFromPtr(p) == @intFromPtr(&bytes[offset]);
        \\}
        \\fn run(offset: usize, a: u16, b: u64) u8 {
        \\    var bytes: [32]u8 align(8) = undefined;
        \\    if (!check(.{a}, &bytes, 4)) return 1;
        \\    if (!check(.{b}, &bytes, offset)) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 { return run(
    ;
    try tests.checkSource(&s, head ++ "8, 1, 2); }", "start", 42);
    try tests.checkSource(&s, head ++ "4, 1, 2); }", "start", error.ReachedUnreachable);
}

test "generic tuple slice addresses keep the backing lifetime separate from the slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const tail =
        \\fn fill(T: type, out: *T) void { put(&out[1]); }
        \\fn get() []const u8 {
        \\    const T = struct { u8, []const u8 };
        \\    var t: T = undefined;
        \\    fill(T, &t);
        \\    return t[1];
        \\}
        \\export fn start() u8 { return get()[2]; }
    ;
    try tests.checkSource(&s, "fn put(p: anytype) void { p.* = \"ab*\"; }" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin("fn put(p: anytype) void { var buf = [_]u8{ 1, 2, 42 }; p.* = &buf; }" ++ tail, "start"));
}

test "a const tuple can lend a mutable aligned slice without lending a writable slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const tail =
        \\fn fill(T: type, out: *const T) void { change(&out[1]); }
        \\export fn start() u8 {
        \\    var buf: [2]u8 align(16) = .{ 7, 40 };
        \\    const T = struct { u8, []align(16) u8 };
        \\    const t: T = .{ 9, &buf };
        \\    fill(T, &t);
        \\    return buf[1];
        \\}
    ;
    try tests.checkSource(&s, "fn change(p: anytype) void { p.*[1] += 2; }" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin("fn change(p: anytype) void { p.* = undefined; }" ++ tail, "start"));
}

test "generic tuple pointers forward writes and preserve const sources" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn copy(out: anytype, src: anytype) void { out.* = src.*; }
        \\fn fill(T: type, out: *T, src: *const T) void {
        \\    out.* = .{ 1, 2 };
        \\    if (out[0] != 1 or out[1] != 2) return;
        \\    copy(out, src);
        \\    out[1] += 2;
        \\}
        \\export fn start() u32 {
        \\    const Pair = struct { u8, u32 };
        \\    const src: Pair = .{ 7, 33 };
        \\    var pair: Pair = undefined;
    ;
    const tail =
        \\    if (src[1] != 33) return 1;
        \\    return pair[0] + pair[1];
        \\}
    ;
    try tests.checkSource(&s, head ++ "fill(Pair, &pair, &src);" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fill(Pair, &src, &pair);" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fill(struct { u32, u8 }, &pair, &src);" ++ tail, "start"));
}

test "captured tuple assignment writes only declared fields and checks the operand" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\inline fn put(args: anytype, bytes: []u8) void {
        \\    const Args = @TypeOf(args);
        \\    const Instance = struct { args: Args, n: u32 };
        \\    const p: *Instance = @ptrCast(@alignCast(&bytes[0]));
        \\    p.* =
    ;
    const tail =
        \\;}
        \\fn run(a: u16) u8 {
        \\    var bytes: [8]u8 align(8) = @splat(7);
        \\    put(.{a}, &bytes);
        \\    return bytes[0] + bytes[4] + bytes[6] + bytes[7];
        \\}
        \\export fn start() u8 { return run(11); }
    ;
    try tests.checkSource(&s, head ++ ".{ .n = 17, .args = args }" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ ".{ .n = 17, .args = .{false} }" ++ tail, "start"));
    try testing.expectError(error.MissingMember, s.begin(head ++ ".{ .args = args }" ++ tail, "start"));
}

test "captured record stores a borrowed pointer and typed nested defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const box = @import("box.zig");
        \\const Mark = box.Value(enum(u32) { idle, ready });
        \\const State = struct { n: u8 };
        \\const Word = extern struct { address: usize };
        \\const Pool = struct {
        \\    const Header = struct {
        \\        mark: Mark = Mark.init(.ready),
        \\        count: box.Value(i32) = box.Value(i32).init(9),
        \\        id: i32 = undefined,
        \\        mapped: []align(8) u8,
        \\    };
        \\    inline fn put(args: anytype, bytes: anytype) void {
        \\        const Args = @TypeOf(args);
        \\        const Instance = struct { args: Args, header: Header };
        \\        const p: *Instance = @ptrCast(@alignCast(&bytes[0]));
        \\        p.* = .{ .args = args, .header = .{ .mapped = bytes } };
        \\    }
        \\};
        \\fn run(t: *State, bytes: []align(8) u8) u8 {
        \\    Pool.put(.{t}, bytes);
        \\    const ptr: *const Word = @ptrCast(@alignCast(&bytes[0]));
        \\    if (ptr.address != @intFromPtr(t)) return 1;
        \\    return bytes[16] + bytes[24] + bytes[28];
        \\}
        \\export fn start() u8 {
        \\    var state: State = .{ .n = 3 };
        \\    var bytes: [48]u8 align(8) = undefined;
        \\    return run(&state, &bytes);
        \\}
    ;
    const box =
        \\pub fn Value(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(value: T) Self { return .{ .raw = value }; }
        \\    };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "box.zig", .bytes = box },
    };
    try tests.checkFiles(&s, &files, "start", 58);
    var wrong: [root.len:0]u8 = undefined;
    try testing.expectEqual(1, std.mem.replace(u8, root, "Value(i32).init", "Value(u32).init", &wrong));
    files[0].bytes = &wrong;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "deferred swap calls the nested receiver method once after evaluating the return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const cells = @import("cell.zig");
        \\const Mark = cells.Value(enum(u8) { idle, busy, done });
        \\var calls: u8 = 0;
        \\const Pool = struct {
        \\    const Header = struct {
        \\        x: u8,
        \\        mark: Mark = Mark.init(.idle),
        \\        fn finish(self: *Header) void { calls += 1; self.x += 2; }
        \\    };
        \\    inline fn put(args: anytype, bytes: []u8) u8 {
        \\        const Args = @TypeOf(args);
        \\        const Instance = struct {
        \\            args: Args,
        \\            header: Header,
        \\            fn entry(raw: usize) callconv(.c) u8 {
        \\                const self = @as(*@This(), @ptrFromInt(raw));
        \\                defer switch (self.header.mark.swap(.done)) {
        \\                    .idle => self.header.finish(),
        \\                    .done => unreachable,
        \\                    .busy => {},
        \\                };
        \\                return calls;
        \\            }
        \\        };
        \\        const p: *Instance = @ptrCast(@alignCast(&bytes[0]));
        \\        p.* = .{ .args = args, .header = .{ .x = 13 } };
        \\        return Instance.entry(@intFromPtr(p));
        \\    }
        \\};
        \\fn run(x: u64, bytes: []u8) u8 { return Pool.put(.{x}, bytes); }
        \\export fn start() u8 {
        \\    var bytes: [16]u8 align(8) = undefined;
        \\    if (run(3, &bytes) != 0) return 9;
        \\    if (bytes[8] != 15 or bytes[9] != 2) return 8;
        \\    return calls;
        \\}
        },
        .{ .path = "cell.zig", .bytes =
        \\pub fn Value(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(value: T) Self { return .{ .raw = value }; }
        \\        pub inline fn swap(self: *Self, value: T) T { return @atomicRmw(T, &self.raw, .Xchg, value, .seq_cst); }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 1);
}

test "entry methods reload captured integer pointers with their mutability" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn update(out: *u32, n: u32) u8 { out.* = n; return 5; }
        \\inline fn consume(args: anytype) u8 { return update(args[0], args[1]); }
        \\inline fn put(args: anytype, bytes: []u8) u8 {
        \\    const Args = @TypeOf(args);
        \\    const Instance = struct {
        \\        header: usize,
        \\        args: Args,
        \\        fn entry(raw: usize) callconv(.c) u8 {
        \\            const self = @as(*@This(), @ptrFromInt(raw));
        \\            return consume(self.args);
        \\        }
        \\    };
        \\    const p: *Instance = @ptrCast(@alignCast(&bytes[0]));
        \\    p.* = .{ .header = 9, .args = args };
        \\    return Instance.entry(@intFromPtr(p));
        \\}
        \\export fn start() u8 {
        \\    var bytes: [16]u8 align(8) = undefined;
        \\    var n: u32 = 0;
        \\    const out: *
    ;
    const tail =
        \\u32 = &n;
        \\    const result = put(.{ out, @as(u32, 37) }, &bytes);
        \\    return result + @as(u8, @intCast(n));
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ tail, "start"));
}

test "inline entry addresses distinguish captured functions and field names" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Field = enum { first, second };
        \\fn a() u8 { return 10; }
        \\fn b() u8 { return 15; }
        \\fn call(entry: *const fn () u8) u8 { return entry(); }
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var fields: [params.len]type = undefined;
        \\    inline for (params, 0..) |arg, i| fields[i] = arg.?;
        \\    return @Tuple(&fields);
        \\}
        \\fn run(comptime field: Field, f: anytype, args: Args(@TypeOf(f))) u8 {
        \\    const Context = struct {
        \\        args: @TypeOf(args),
        \\        fn start() u8 { return f() + @as(u8, if (field == .first) 0 else 7); }
        \\    };
        \\    return call(Context.start);
        \\}
        \\export fn start() u8 { return run(.first, a, .{}) + run(.first, b, .{}) + run(.second, a, .{}); }
    , "start", 42);
}

test "entry methods reload captured tuple pointers and keep the selected callback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const State = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\fn read(t: *State) u8 { return t.n; }
        \\fn other(t: *State) u8 { return t.n + 1; }
        \\inline fn consume(comptime f: anytype, args: anytype) u8 { return f(args[0]); }
        \\inline fn put(comptime f: anytype, args: anytype, bytes: []u8) u8 {
        \\    const Args = @TypeOf(args);
        \\    const Instance = struct {
        \\        header: usize,
        \\        args: Args,
        \\        fn entry(raw: usize) callconv(.c) u8 {
        \\            const self = @as(*@This(), @ptrFromInt(raw));
        \\            return consume(f, self.args);
        \\        }
        \\    };
        \\    const p: *Instance = @ptrCast(@alignCast(&bytes[0]));
        \\    p.* = .{ .header = 9, .args = args };
        \\    return Instance.entry(@intFromPtr(p));
        \\}
        \\fn run(t: *
    ;
    const body =
        \\, bytes: []u8) u8 { return put(read, .{t}, bytes) + put(other, .{t}, bytes); }
        \\export fn start() u8 {
        \\    var t:
    ;
    const tail =
        \\ = .{ .n = 42 };
        \\    var bytes: [16]u8 align(8) = undefined;
        \\    return run(&t, &bytes);
        \\}
    ;
    try tests.checkSource(&s, head ++ "State" ++ body ++ "State" ++ tail, "start", 85);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const State" ++ body ++ "State" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ body ++ "Other" ++ tail, "start"));
}

test "direct tuple arguments borrow inferred mutable records without escaping" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var saved: usize = 0;
        \\inline fn update(args: anytype) void {
        \\    const ptr = args[0];
        \\    ptr.n += 5;
    ;
    const tail =
        \\}
        \\export fn start() u8 {
        \\    const State = struct { n: u8 };
        \\    var t = State{ .n = 37 };
        \\    update(.{&t});
        \\    return t.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(ptr);" ++ tail, "start"));
    try tests.checkSource(&s, head ++ tail, "start", 42);
}

test "entry methods reload captured tuple pointers to local records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var saved: usize = 0;
        \\inline fn consume(comptime f: anytype, args: anytype) u8 { return f(args[0]); }
        \\inline fn put(comptime f: anytype, args: anytype, bytes: []u8) u8 {
        \\    const Args = @TypeOf(args);
        \\    const Instance = struct {
        \\        args: Args,
        \\        fn entry(raw: usize) callconv(.c) u8 {
        \\            const self = @as(*@This(), @ptrFromInt(raw));
        \\            return consume(f, self.args);
        \\        }
        \\    };
        \\    const p: *Instance = @ptrCast(@alignCast(&bytes[0]));
        \\    p.* = .{ .args = args };
        \\    return Instance.entry(@intFromPtr(p));
        \\}
        \\export fn start() u8 {
        \\    const State = struct {
        \\        n: u8,
        \\        fn read(t: *@This()) u8 { return t.n; }
        \\        fn leak(t: *@This()) u8 { saved = @intFromPtr(t); return t.n; }
        \\        fn run(t: *@This(), bytes: []u8) u8 { return put(read, .{t}, bytes); }
        \\    };
        \\    var t = State{ .n = 42 };
        \\    var bytes: [8]u8 align(8) = undefined;
    ;
    const direct = head ++ "return put(State.read, .{&t}, &bytes); }";
    try tests.checkSource(&s, head ++ "return t.run(&bytes); }", "start", 42);
    try tests.checkSource(&s, direct, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "return put(State.leak, .{&t}, &bytes); }", "start"));
    try tests.checkSource(&s, direct, "start", 42);
}

test "entry methods reload mixed captured tuple fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\inline fn consume(comptime f: anytype, args: anytype) u8 { return f(args[0], args[1]); }
        \\inline fn put(comptime f: anytype, args: anytype, bytes: []u8) u8 {
        \\    const Args = @TypeOf(args);
        \\    const Instance = struct {
        \\        header: usize,
        \\        args: Args,
        \\        fn entry(raw: usize) callconv(.c) u8 {
        \\            const self = @as(*@This(), @ptrFromInt(raw));
        \\            return consume(f, self.args);
        \\        }
        \\    };
        \\    const p: *Instance = @ptrCast(@alignCast(&bytes[0]));
        \\    p.* = .{ .header = 9, .args = args };
    ;
    const tail =
        \\    return Instance.entry(@intFromPtr(p));
        \\}
        \\fn run(i: usize) u8 {
        \\    const State = struct {
        \\        n: u8,
        \\        fn read(t: *@This(), index: usize) u8 { return t.n + @as(u8, @intCast(index)); }
        \\    };
        \\    var t = State{ .n = 37 };
        \\    var bytes: [24]u8 align(8) = undefined;
        \\    return put(State.read, .{ &t, i }, &bytes);
        \\}
        \\export fn start() u8 { return run(5); }
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    // The header and pointer each occupy eight bytes. Change the low byte
    // of the index independently of the compiler's tuple field lookup.
    try tests.checkSource(&s, head ++ "bytes[16] = 11;" ++ tail, "start", 48);
}

test "returned projections keep their nested type, offset and lifetime" {
    const head =
        \\const box = @import("box.zig");
        \\const Impl = struct {
        \\    const Header = struct { child: box.Value(i32), parent: i32 };
        \\    const Other = struct { child: box.Value(i32), parent: i32 };
        \\    thread: *
    ;
    const body =
        \\,
        \\    inline fn place(args: anytype, bytes: []u8) Impl {
        \\        const Args = @TypeOf(args);
        \\        const Instance = struct { args: Args, header: Header };
        \\        const p: *Instance = @ptrCast(@alignCast(&bytes[0]));
        \\        return Impl{ .thread = &p.header };
        \\    }
        \\};
    ;
    const run =
        \\fn run(a: u32, bytes: []u8) Impl { return Impl.place(.{a}, bytes); }
        \\export fn start() u8 {
        \\    var bytes: [32]u8 align(8) = @splat(0);
        \\    bytes[8] = 38;
        \\    bytes[16] = 17;
        \\    const impl = run(3, &bytes);
        \\    const offset = @intFromPtr(impl.thread) - @intFromPtr(&bytes[0]);
        \\    return @as(u8, @intCast(impl.thread.parent)) + @as(u8, @intCast(offset));
        \\}
    ;
    const local =
        \\fn leak(a: u32) Impl {
        \\    var bytes: [32]u8 align(8) = undefined;
        \\    return Impl.place(.{a}, &bytes);
        \\}
        \\export fn start() u8 { _ = leak(3); return 0; }
    ;
    const factory = "pub fn Value(comptime T: type) type { return extern struct { ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "Header" ++ body ++ run },
        .{ .path = "box.zig", .bytes = factory ++ "raw: T }; }" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = factory ++ "prefix: u64, raw: T }; }";
    try tests.checkFiles(&s, &files, "start", 17);
    files[0].bytes = head ++ "Other" ++ body ++ run;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ "Header" ++ body ++ local;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "captured field addresses follow tuple offsets and factory layout edits" {
    const head =
        \\const box = @import("box.zig");
        \\const Pool = struct {
        \\    const Header = struct { child: box.Value(i32), parent: i32 };
        \\    inline fn place(args: anytype, bytes: []u8) void {
        \\        const Args = @TypeOf(args);
        \\        const Instance = struct { args: Args, header: Header };
        \\        const p: *Instance = @ptrCast(@alignCast(&bytes[0]));
        \\        set(&p.header.parent, &p.header.child.raw, &p.header.child);
        \\    }
        \\};
        \\fn set(parent: *i32, child: *i32, _: *box.
    ;
    const tail =
        \\) void {
        \\    parent.* = 29;
        \\    child.* = 13;
        \\}
        \\fn run(a: u64, b: u16) u8 {
        \\    var x: [24]u8 align(8) = @splat(0);
        \\    var y: [24]u8 align(8) = @splat(0);
        \\    Pool.place(.{a}, &x);
        \\    Pool.place(.{b}, &y);
        \\    return x[8] + x[12] + y[0] + y[4];
        \\}
        \\export fn start() u8 { return run(5, 7); }
    ;
    const factory = "pub fn Value(comptime T: type) type { return extern struct { ";
    const end = "raw: T }; }";
    const other = "pub fn Other(comptime T: type) type { return extern struct { " ++ end;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "Value(i32)" ++ tail },
        .{ .path = "box.zig", .bytes = factory ++ end ++ other },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 84);
    files[1].bytes = factory ++ "prefix: u32, " ++ end ++ other;
    try tests.checkFiles(&s, &files, "start", 26);
    files[1].bytes = factory ++ end ++ other;
    inline for (.{ "Other(i32)", "Value(u32)" }) |wrong| {
        files[0].bytes = head ++ wrong ++ tail;
        try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    }
}

test "an aligned pointer and its numeric offset must come from the same borrowed record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Page = struct { n: u16 align(8), data: [8]u8 };
        \\const Pool = struct { current: ?*Page };
        \\fn set(pool: *Pool, p: *Page) void { pool.current = p; }
        \\fn at(pool: *Pool) ?[*]u8 {
        \\    if (pool.current) |page| {
    ;
    const tail =
        \\        const base = @intFromPtr(origin) & ~@as(usize, 7);
        \\        return @ptrFromInt(base + @as(usize, index) * 2);
        \\    }
        \\    return null;
        \\}
        \\export fn start() u8 {
        \\    var page = Page{ .n = 2, .data = @splat(42) };
        \\    var pool = Pool{ .current = null };
        \\    if (at(&pool) != null) return 1;
        \\    set(&pool, &page);
        \\    const p = at(&pool) orelse return 2;
        \\    return p[0];
        \\}
    ;
    try tests.checkSource(&s, head ++ "const origin = page; const index = page.n;" ++ tail, "start", 42);
    const local = head ++ "var tmp = Page{ .n = 1, .data = @splat(1) };";
    try testing.expectError(error.UnsupportedBody, s.begin(local ++ "const origin = &tmp; const index = page.n;" ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(local ++ "const origin = page; const index = (&tmp).n;" ++ tail, "start"));
}

test "whole record assignment through a cast writes the original bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Header = extern struct { len: u32, code: u32 };
        \\const Other = extern struct { code: u32, len: u32 };
        \\export fn start() u32 {
        \\    var bytes: [12]u8 align(4) = @splat(3);
        \\    const h: *align(4)
    ;
    const tail =
        \\ = @ptrCast(&bytes);
        \\    h.* = .{ .code = 19, .len = 513 };
        \\    return bytes[1] + h.code + bytes[8];
        \\}
    ;
    try tests.checkSource(&s, head ++ " Header" ++ tail, "start", 24);
    try tests.checkSource(&s, head ++ " Other" ++ tail, "start", 22);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " const Header" ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\const Item = extern struct { n: u32 };
        \\const Link = extern struct { p: ?*const Item };
        \\fn escape(bytes: *align(8) [8]u8) void {
        \\    var item = Item{ .n = 7 };
        \\    const link: *Link = @ptrCast(bytes);
        \\    link.* = .{ .p = &item };
        \\}
        \\export fn start() u8 {
        \\    var bytes: [8]u8 align(8) = undefined;
        \\    escape(&bytes);
        \\    return bytes[0];
        \\}
    , "start"));
}

test "aligned byte addresses borrow records without changing mutability or lifetime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { n: u32 };
        \\fn write(bytes: []u8, offset: usize) u32 {
        \\    const item: *Item = @ptrCast(@alignCast(&bytes[offset]));
        \\    item.n = 42;
        \\    const view: *const Item = @ptrCast(@alignCast(&bytes[offset]));
        \\    return view.n;
        \\}
        \\export fn start() u32 {
        \\    var bytes: [8]u8 align(4) = undefined;
        \\    return write(&bytes,
    ;
    try tests.checkSource(&s, head ++ "4); }", "start", 42);
    try tests.checkSource(&s, head ++ "1); }", "start", error.ReachedUnreachable);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const Item = struct { n: u32 };
        \\export fn start() u32 {
        \\    const bytes: [4]u8 align(4) = .{ 1, 2, 3, 4 };
        \\    const item: *Item = @ptrCast(@alignCast(&bytes[0]));
        \\    return item.n;
        \\}
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const Item = struct { n: u32 };
        \\export fn start() u32 {
        \\    var bytes: [4]u8 align(4) = undefined;
        \\    const item: *const Item = @ptrCast(@alignCast(&bytes[0]));
        \\    item.n = 42;
        \\    return item.n;
        \\}
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\const Item = struct { n: u32 };
        \\fn leak() *u32 {
        \\    var bytes: [4]u8 align(4) = undefined;
        \\    const item: *Item = @ptrCast(@alignCast(&bytes[0]));
        \\    return &item.n;
        \\}
        \\export fn start() u32 { return leak().*; }
    , "start"));
}

test "call arguments weaken alignment and check explicit increases after edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head =
        \\fn write(p: []align(4) u8) void {
        \\    if (p.len != 0) p[0] += 10;
        \\}
        \\fn writePtr(p: [*]align(4) u8) void { p[0] += 20; }
        \\fn weak(p: []u8, i: usize) void {
    ;
    const tail =
        \\}
        \\export fn main() u8 {
        \\    var a = [_]u32{ 7, 13 };
        \\    const bytes: []align(4) u8 = @ptrCast(&a);
        \\    weak(bytes, 1);
        \\    return bytes[4];
        \\}
    ;
    try tests.checkSource(&s, head ++ "write(@alignCast(p[i * 4 ..]));" ++ tail, "main", 23);
    try tests.checkSource(&s, head ++ "write(@alignCast(p[i..]));" ++ tail, "main", error.ReachedUnreachable);
    try tests.checkSource(&s, head ++ "write(@alignCast(p[i..i]));" ++ tail, "main", 13);
    try tests.checkSource(&s, head ++ "writePtr(@alignCast(p[i * 4 ..].ptr));" ++ tail, "main", 33);
    try tests.checkSource(&s, head ++ "writePtr(@alignCast(p[i..i].ptr));" ++ tail, "main", error.ReachedUnreachable);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "write(p[i * 4 ..]);" ++ tail, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "writePtr(p[i * 4 ..].ptr);" ++ tail, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "write(@alignCast(@as([]const u8, p[i..])));" ++ tail, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "writePtr(@alignCast(p[i..][0..1]));" ++ tail, "main"));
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

test "composed casts scale returned slices and preserve their storage and bounds" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const pass = "fn pass(xs: []const u32) []const u32 { return xs; } ";
    try tests.checkSource(&s, pass ++
        \\fn bytes(xs: []const u32) []align(4) u8 { return @ptrCast(@constCast(pass(xs))); }
        \\fn last(b: []u8) u8 { return b[b.len - 1]; }
        \\export fn main() u8 {
        \\    var words = [_]u32{ 1, 2, 3 };
        \\    const b: []u8 = @ptrCast(@constCast(pass(&words)));
        \\    const c = bytes(&words);
        \\    const p: [*]align(4) u8 = @constCast(@ptrCast(pass(&words)));
        \\    if (b.len != 12 or c.len != 12) return 1;
        \\    p[11] = 42;
        \\    if (words[2] != 0x2a000003 or c[11] != 42 or b[11] != 42) return 2;
        \\    return last(@ptrCast(@constCast(pass(&words))));
        \\}
    , "main", 42);
    const head = "export fn main() u8 { var a = [_]u32{42}; const xs: []const u32 = &a; const b: ";
    inline for (.{ "[]", "[*]" }) |size| {
        try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ size ++ "u8 = @ptrCast(@constCast(xs)); return b[4]; }", "main"));
        try testing.expectError(error.TypeMismatch, s.begin(head ++ size ++ "align(8) u8 = @ptrCast(@constCast(xs)); return b[0]; }", "main"));
    }
    try testing.expectError(error.UnsupportedBody, s.begin(pass ++
        \\fn bad() []u8 {
        \\    var a = [_]u32{42};
        \\    return @ptrCast(@constCast(pass(&a)));
        \\}
        \\export fn main() u8 { return bad()[0]; }
    , "main"));
}

test "pointer conversions require an address and an explicit slice projection" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "export fn start() u8 { const p: [*]const bool = ";
    const tail = "; return @intFromBool(p[0]); }";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "false" ++ tail, "start"));
    try testing.expectEqualStrings("expected type '[*]const bool', found 'bool'", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, head ++ "&[_]bool{true}" ++ tail, "start", 1);

    const bytes = "export fn start() u8 { const xs: []const u8 = &.{1,42}; const p: [*]const u8 = @alignCast(";
    const read = "); return p[1]; }";
    try testing.expectError(error.TypeMismatch, s.begin(bytes ++ "xs" ++ read, "start"));
    try testing.expectEqualStrings("cannot implicitly convert slice to many pointer", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("use 'ptr' field to convert slice to many pointer", s.diagnostic.?.notes[0].message);
    try tests.checkSource(&s, bytes ++ "xs.ptr" ++ read, "start", 42);
}

test "pointer conversions from opaque storage cannot infer a slice length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Handle = opaque {}; export fn read(p: *Handle) void { _ = @as(";
    const tail = "u8, @ptrCast(p)); }";
    _ = try s.request("tmp.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(head ++ "[]" ++ tail));
    try testing.expectEqualStrings("cannot infer length of slice of 'u8' from pointer to opaque type 'tmp.Handle' with unknown size", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("opaque declared here", s.diagnostic.?.notes[0].message);
    _ = try s.request("tmp.zig", null);
    try testing.expectEqual(null, try s.supply(head ++ "[*]" ++ tail));
}

test "pointer conversions at comptime distinguish rows from comptime-only values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Triple = [3]u8; const Pair = [2]u8; comptime { const xs: []const Triple = &.{.{1,2,3}";
    const tail = "}; const ys: []const Pair = @ptrCast(xs); if (ys.len != 3) @compileError(\"length\"); }";
    const entry = "export fn start() u8 { return 42; }";
    try testing.expectError(error.UnexpectedRemainder, s.begin(head ++ tail ++ entry, "start"));
    try testing.expectEqualStrings("slice length '1' does not divide exactly into destination elements", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, head ++ ",.{4,5,6}" ++ tail ++ entry, "start", 42);
    const numbers = "comptime { const xs: []const comptime_int = &.{0,42}; const ys: []const ";
    try testing.expectError(error.TypeMismatch, s.begin(numbers ++ "type = @ptrCast(xs); _ = ys; }" ++ entry, "start"));
    try testing.expectEqualStrings("cannot infer length of comptime-only '[]const type' from incompatible '[]const comptime_int'", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, numbers ++ "comptime_int = @ptrCast(xs); if (ys[1] != 42) @compileError(\"value\"); }" ++ entry, "start", 42);
}

test "slice casts group bytes even when neither stride divides the other" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn main() usize {
        \\    var bytes = [_]u8{ 1, 2, 3, 4, 5, 6 };
        \\    const pairs: [][2]u8 = @ptrCast(&bytes);
    ;
    try tests.checkSource(&s, head ++
        \\    const triples: [][3]u8 = @ptrCast(pairs);
        \\    const again: [][2]u8 = @ptrCast(triples);
        \\    return triples.len * 10 + again.len;
        \\}
    , "main", 23);
    const tail = " = pairs[0..2]; const out: [][3]u8 = @ptrCast(part); return out.len; }";
    try testing.expectError(error.UnexpectedRemainder, s.begin(head ++ "const part: *[2][2]u8" ++ tail, "main"));
    try testing.expectEqualStrings("type '[2][2]u8' does not divide exactly into destination elements", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, head ++ "const part: [][2]u8" ++ tail, "main", error.UnexpectedRemainder);
}

test "aligned generic many pointers recover pointer slots from bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn view(comptime T: type, bytes: [*]";
    const caller =
        \\export fn start() i32 {
        \\    var a: i32 = 5;
        \\    var b: i32 = 37;
        \\    var slots = [_]*i32{ &a, &b };
        \\    const bytes: [*]align(8) u8 = @ptrCast(&slots);
        \\    const out = view(*i32, bytes, 2);
        \\    if (out.len != 2) return 1;
        \\    out[1].* += out[0].*;
        \\    return b;
        \\}
    ;
    const body =
        \\u8, n: usize) []T {
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        \\    return ptr[0..n];
        \\}
    ++ caller;
    try tests.checkSource(&s, head ++ "align(8) " ++ body, "start", 42);
    try tests.checkSource(&s, head ++ "u8, n: usize) []T { return @ptrCast(@alignCast(bytes[0..n * 8])); }" ++ caller, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "align(8) const " ++ body, "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin(
        \\fn local(comptime T: type, n: usize) []T {
        \\    var storage: [16]u8 align(8) = undefined;
        \\    const bytes: [*]align(8) u8 = &storage;
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        \\    return ptr[0..n];
        \\}
        \\export fn start() usize { return local(*i32, 2).len; }
    , "start"));
}

test "allocator byte ranges cast back to slice descriptors with checked alignment and stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn restore(comptime T: type, bytes: []u8) []T {
        \\    return @ptrCast(@alignCast(bytes));
        \\}
        \\fn run(comptime T: type, bytes: T) u8 {
        \\    var rows: [2]T = .{bytes, bytes};
        \\    const raw: []u8 = @ptrCast(&rows);
        \\    const out: []T =
    ;
    const tail =
        \\;
        \\    if (out.len != 2) return 1;
        \\    return out[1][0];
        \\}
        \\export fn start() u8 {
        \\    var bytes: [1]u8 align(16) = .{42};
        \\    return run([]align(16) u8, &bytes);
        \\}
    ;
    try tests.checkSource(&s, head ++ "restore(T, raw)" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "restore(T, raw[1..17])" ++ tail, "start", error.ReachedUnreachable);
    try tests.checkSource(&s, head ++ "restore(T, raw[0..raw.len - 1])" ++ tail, "start", error.UnexpectedRemainder);
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ "@ptrCast(@alignCast(raw))" ++ tail, "start"));
}

test "allocator byte ranges cast to slices of tagged unions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Value = union(enum) {
        \\    generic: usize,
        \\    reg: struct { offset: usize, size: u8, value: usize },
        \\    literal: struct { offset: usize, bytes: []const u8 },
        \\};
        \\var words: [13]usize = undefined;
        \\fn remap(p: [*]u8, off: usize, n: usize) usize {
        \\    const values: []Value = @ptrCast(@alignCast((p + off)[0..n]));
        \\    return values.len;
        \\}
        \\export fn start() usize {
        \\    const bytes: [*]u8 = @ptrCast(&words);
        \\    return remap(bytes,
    ;
    const tail = "); }";
    try tests.checkSource(&s, head ++ "8, 96" ++ tail, "start", 3);
    try tests.checkSource(&s, head ++ "1, 0" ++ tail, "start", 0);
    try tests.checkSource(&s, head ++ "1, 96" ++ tail, "start", error.ReachedUnreachable);
    try tests.checkSource(&s, head ++ "8, 95" ++ tail, "start", error.UnexpectedRemainder);
}

test "byte array pointers borrow auto records including empty ones without dropping const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Empty = struct {};
        \\const Word = struct { n: u32 };
        \\fn empty(p: *const Empty) *const [0]u8 { return @ptrCast(p); }
        \\fn bytes(p:
    ;
    const tail =
        \\) *align(4) [4]u8 { return @ptrCast(@alignCast(p)); }
        \\export fn start() u32 {
        \\    const zero = Empty{};
        \\    if (empty(&zero).len != 0) return 1;
        \\    var word = Word{ .n = 0x12345678 };
        \\    bytes(&word)[1] = 0xab;
        \\    return word.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ " *Word" ++ tail, "start", 0x1234ab78);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " *const Word" ++ tail, "start"));
}

test "zero-sized casts distinguish identity from an unknown destination count" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "export fn main() usize { const xs: []const void = &.{ {}, {}, {} }; const dst: []const ";
    const tail = " = @ptrCast(xs); return dst.len; }";
    try tests.checkSource(&s, head ++ "void" ++ tail, "main", 3);
    try tests.checkSource(&s, head ++ "u8" ++ tail, "main", 0);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "u0" ++ tail, "main"));
}

test "a void view keeps the original address through a return and singleton coercion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn erase(x: *usize) *void { return @ptrCast(x); }
        \\export fn main() usize {
        \\    var x: usize = 37;
        \\    const p = erase(&x);
        \\    p.* = {};
        \\    const a: *[1]void = p;
        \\    const b: []void = a;
        \\    if (@intFromPtr(b.ptr) != @intFromPtr(&x) or b.len != 1) return 0;
        \\    return x;
        \\}
    , "main", 37);
}

test "a single pointer contributes one element even when it contributes no bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn measure(comptime T: type, ptr: *const T) usize {
        \\    const items: []const T = @ptrCast(ptr);
        \\    const bytes: []const u8 = @ptrCast(ptr);
        \\    if (&items[0] != ptr) return 0;
        \\    return items.len * 10 + bytes.len;
        \\}
        \\export fn main() usize {
        \\    return measure(void, &{}) + measure(u16, &123) + measure(struct { x: u32 }, &.{ .x = 42 });
        \\}
    , "main", 36);
}

test "borrowed bytes expose record fields and read-only byte descriptors in place" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const record = "const R = struct { data: []const u8, id: usize };";
    const body =
        \\fn edit(raw: [*]u8, n: usize) usize {
        \\    const p: []R = @ptrCast(@alignCast(raw[0..n]));
        \\    const q: []const R = @ptrCast(@alignCast(raw[0..72]));
        \\    if (p.len != 2 or q.len != 3) return 0;
        \\    p[1].id = 37;
        \\    return q[1].id + q[1].data[1];
        \\}
        \\export fn start() usize {
        \\    var items: [3]R = undefined;
        \\    items[1] = .{ .data = "xy", .id = 17 };
        \\    return edit(@ptrCast(&items), 48);
        \\}
    ;
    try tests.checkSource(&s, record ++ body, "start", 158);
    const cast = "const p: []R = @ptrCast(@alignCast(bytes)); return p.len; }";
    const local = "export fn start() usize { var buf: [48]u8 align(8) = undefined; const bytes: []u8 = &buf; ";
    const incoming = local ++ "return view(bytes); } fn view(bytes: []u8) usize { " ++ cast;
    try tests.checkSource(&s, record ++ incoming, "start", 2);
    inline for (.{ "[]u8", "[]const u16" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin("const R = struct { data: " ++ ty ++ ", id: usize };" ++ incoming, "start"));
    }
    try testing.expectError(error.TypeMismatch, s.begin(record ++ local ++ cast, "start"));
}

test "slice casts require whole elements and check alignment only on nonempty views" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn words(xs: []u8) []u32 { return @ptrCast(@alignCast(xs)); }
        \\export fn probe(start: usize, end: usize) usize {
        \\    var a = [_]u32{ 11, 23, 37 };
        \\    const bytes: []u8 = @ptrCast(&a);
        \\    const view = words(bytes[start..end]);
        \\    if (view.len != 0) view[0] = 42;
        \\    return view.len;
        \\}
        \\export fn main() usize { return probe(0, 8); }
    , "main");
    var frames: [2]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [32]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for (0..13) |start| for (start..13) |end| {
        mem.reset();
        const result = graph.execute(&.{ start, end }, &frames, &scratch, .{ .blocks = 32 }, &mem);
        const n = end - start;
        if (n != 0 and start % 4 != 0) {
            try testing.expectError(error.ReachedUnreachable, result);
        } else if (n % 4 != 0) {
            try testing.expectError(error.UnexpectedRemainder, result);
        } else try testing.expectEqual(n / 4, try result);
        for ([_]u8{ 11, 23, 37 }, 0..) |initial, index| {
            const written = start == index * 4 and n != 0 and n % 4 == 0;
            try testing.expectEqual(if (written) 42 else initial, cells[index * 4].value.?);
        }
    };
}

test "under-aligned stores update the original bytes without promising a naturally aligned pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "[]", "[*]" }) |size| {
        const source =
            \\fn read(p: *const u32) u32 { return p.*; }
            \\export fn main() u32 {
            \\    var a = [_]u8{ 13, 2, 3, 4, 5, 7 };
            \\    const bytes: []u8 = a[1..5];
            \\    const words:
        ++ size ++ "align(1) u32 = @ptrCast(bytes);";
        try tests.checkSource(&s, source ++
            \\    words[0] +%= 0x8395a7b9;
            \\    if (a[0] != 13 or a[5] != 7) return 0;
            \\    return @as(u32, a[1]) | (@as(u32, a[2]) << 8) | (@as(u32, a[3]) << 16) | (@as(u32, a[4]) << 24);
            \\}
        , "main", 0x8899aabb);
        try testing.expectError(error.TypeMismatch, s.begin(source ++ "return read(&words[0]); }", "main"));
    }
}

test "single integer views read a slice prefix and retain its access and lifetime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn read(xs: []align(2) const u8) u16 {
        \\    const p: *const u16 = @ptrCast(xs);
        \\    return p.*;
        \\}
        \\export fn start() u16 {
        \\    var a align(2) = [_]u8{ 0x34, 0x12, 0xfe };
    ;
    try tests.checkSource(&s, head ++ "return read(&a); }", "start", 0x1234);
    try tests.checkSource(&s, head ++ "return read(a[0..1]); }", "start", error.OutOfBounds);
    const slice = "const xs: []align(2) const u8 = &a; const p: ";
    inline for (.{ "*u16", "*align(4) const u16" }) |ty|
        try testing.expectError(error.TypeMismatch, s.begin(head ++ slice ++ ty ++ " = @ptrCast(xs); return p.*; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn leak() *u16 {
        \\    var a align(2) = [_]u8{ 1, 2 };
        \\    const xs: []align(2) u8 = &a;
        \\    const p: *u16 = @ptrCast(xs);
        \\    return p;
        \\}
        \\export fn start() u16 { return leak().*; }
    , "start"));
}

test "slice casts preserve const and cannot return views into the current frame" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head = "export fn main() u8 { const a = [_]u32{42}; const xs: []const u32 = &a; const p: ";
    const tail = " = @ptrCast(xs); return p[0]; }";
    inline for (.{ "[]u8", "[*]u8" }) |ty| try testing.expectError(error.TypeMismatch, s.begin(head ++ ty ++ tail, "main"));
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ "[:0]const u8" ++ tail, "main"));
    try tests.checkSource(&s, head ++ "[*:0]const u8" ++ tail, "main", 42);
    inline for (.{ "[]", "[*]" }) |size| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ size ++ "align(8) const u8" ++ tail, "main"));
        try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ size ++ "align(4) const u8 = @ptrCast(xs); return p[4]; }", "main"));
    }
    try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ "[*]const u8 = @ptrCast(xs); return p[0..5][0]; }", "main"));
    try tests.checkSource(&s, head ++ "[]const u16 = @ptrCast(xs); return @intCast(p[0] + p[1]); }", "main", 42);
    try testing.expectError(error.UnexpectedRemainder, s.begin(
        \\export fn main() usize {
        \\    const view: []align(1) const u16 = @ptrCast("odd");
        \\    return view.len;
        \\}
    , "main"));
    const head_local = "export fn main() usize { var a = [_]u8{1,2,3,4}; const bytes: ";
    const tail_local = " = a[0..3]; const view: []align(1) u16 = @ptrCast(bytes); return view.len; }";
    try testing.expectError(error.UnexpectedRemainder, s.begin(head_local ++ "*[3]u8" ++ tail_local, "main"));
    try tests.checkSource(&s, head_local ++ "[]u8" ++ tail_local, "main", error.UnexpectedRemainder);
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

test "C pointers index scalar storage and preserve null and const across calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var x: u8 = 42;
        \\    const y: [*c]u8 = &x;
        \\    return y[0];
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\fn read(p: [*c]const u16) u16 {
        \\    if (null == p) return 3;
        \\    return p[0];
        \\}
        \\export fn start() u16 {
        \\    var a = [_]u16{ 11, 22 };
        \\    const p: [*c]u16 = &a;
        \\    p[1] = 39;
        \\    const q: [*c]u16 = null;
        \\    if (q != null or p == null) return 1;
        \\    return read(&a[1]) + read(q);
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\fn pass(p: [*c]u8) [*c]u8 { return p; }
        \\export fn start() u8 {
        \\    var n: u8 = 11;
        \\    const p = pass(&n);
        \\    const q: *u8 = p;
        \\    q.* += 1;
        \\    const m: u8 = 30;
        \\    const r: [*c]const u8 = &m;
        \\    return n + r.?.*;
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\fn read(p: [*c]const u8) u8 {
        \\    if (p) |value| return value.*;
        \\    return 2;
        \\}
        \\export fn start() u8 {
        \\    const n: u8 = 40;
        \\    const p: [*c]u32 = 0;
        \\    var q = p + 10;
        \\    if (q != 40 or 0 >= q or q <= p) return 1;
        \\    q -= 10;
        \\    if (q != null) return 2;
        \\    return read(&n) + read(null);
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var x: u8 = 12;
        \\    var p: [*c]u8 = null;
        \\    if (p != null) return 1;
        \\    p = &x;
        \\    p[0] = 42;
        \\    p = @ptrFromInt(0);
        \\    if (null != p) return 2;
        \\    return x;
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\fn check(n: i32) u8 {
        \\    const p: [*c]u8 = n;
        \\    const info = @typeInfo([*c]align(4) const i8).pointer;
        \\    if (info.size != .c or !info.attrs.@"allowzero" or info.attrs.@"volatile") return 1;
        \\    if (info.attrs.@"align" != 4 or !info.attrs.@"const") return 2;
        \\    if (p != n) return 3;
        \\    if (@intFromPtr(p) != 18446744073709551615) return 4;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(-1); }
    , "start", 42);
}

test "a C peer keeps const and selects the address from the taken arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(flag: bool, a: *const u8, b: [*c]u8) u8 {
        \\    const p = if (flag) a else b;
        \\    if (@TypeOf(p) != [*c]const u8) return 0;
        \\    const q: *const u8 = p;
        \\    return q.*;
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 11;
        \\    var y: u8 = 20;
        \\    return 2 * choose(true, &x, &y) + choose(false, &x, &y);
        \\}
    , "start", 42);
}

test "null peers keep the C pointer type and select a zero address in either order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(flag: bool, p: [*c]const u8) u8 {
        \\    const absent = null;
        \\    if (@TypeOf(p, absent) != [*c]const u8 or @TypeOf(absent, p) != [*c]const u8) return 1;
        \\    const a = if (flag) p else absent;
        \\    const b = if (flag) absent else p;
        \\    if (@TypeOf(a) != [*c]const u8 or @TypeOf(b) != [*c]const u8) return 2;
        \\    if (a == null) return b[0];
        \\    if (b != null) return 3;
        \\    return a[0] + 2;
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 10;
        \\    return choose(true, &x) + 3 * choose(false, &x);
        \\}
    , "start", 42);
}

test "comptime C pointer narrowing checks the last stored address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "comptime { var c: [*c]u8 = 0; c = ";
    const suffix = "; const p: *u8 = c; if (@intFromPtr(p) != 42) @compileError(\"wrong address\"); } export fn start() u8 { return 0; }";
    try tests.checkSource(&s, prefix ++ "42" ++ suffix, "start", 0);
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "0" ++ suffix, "start"));
    try testing.expectEqualStrings("null pointer casted to type '*u8'", s.diagnostic.?.reason.lowering);
}

test "C pointer integer coercions check the signed or unsigned address range" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const p: [*c]u8 = @as(u65, 18446744073709551615);
        \\    const q: [*c]u8 = @as(i65, -2);
        \\    return @intFromPtr(p) ^ @intFromPtr(q);
        \\}
    , "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { _ = @as([*c]u8, @as(i65, 9223372036854775808)); return 0; }", "start"));
    try testing.expectEqualStrings("signed 64-bit int cannot represent all possible signed 65-bit values", s.diagnostic.?.notes[0].message);
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { _ = @as([*c]u8, 18446744073709551616); return 0; }", "start"));
    try testing.expectEqualStrings("expected type '[*c]u8', found 'comptime_int'", s.diagnostic.?.reason.lowering);
}

test "pointer coercions erase the array but not an implicit pointer to its pointer elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    var x: u8 = 23;
        \\    var slots = [_]*u8{&x};
        \\    const erased: *anyopaque =
    ;
    const suffix = "; return @intFromBool(@intFromPtr(erased) == @intFromPtr(&slots)); }";
    try tests.checkSource(&s, prefix ++ " &slots" ++ suffix, "start", 1);
    try tests.checkSource(&s, prefix ++ " @ptrCast(slots[0..].ptr)" ++ suffix, "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " slots[0..].ptr" ++ suffix, "start"));
    try testing.expectEqualStrings("cannot implicitly cast double pointer '[*]*u8' to anyopaque pointer '*anyopaque'", s.diagnostic.?.notes[0].message);
}

test "pointer coercions preserve indirection through opaque and nullable destinations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const cases = .{
        .{ "const x: u16 = 1; _ = @as(*const anyopaque, &(&x));", "cannot implicitly cast double pointer '*const *const u16' to anyopaque pointer '*const anyopaque'" },
        .{ "const x: []const u8 = \"abc\"; _ = @as(*const anyopaque, x);", "consider using '.ptr'" },
        .{ "var x: u16 = 1; var p = &x; _ = @as(*?*u16, &p);", "mutable '?*u16' would allow illegal null values stored to type '*u16'" },
        .{ "const p: **u16 = undefined; _ = @as(**i16, p);", "signed 16-bit int cannot represent all possible unsigned 16-bit values" },
    };
    inline for (cases) |case| {
        try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { " ++ case[0] ++ " return 0; }", "start"));
        const notes = s.diagnostic.?.notes;
        try testing.expect(notes.len != 0);
        try testing.expectEqualStrings(case[1], notes[notes.len - 1].message);
    }
}

test "C pointer tables can read a non-null slot but cannot put null back" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    var buf: [4]u8 = "abcd".*;
        \\    var slice: []u8 = &buf;
        \\    var p: [*]u8 = slice.ptr;
        \\    var slot = &p;
        \\    _ = .{ &slice, &slot };
    ;
    const suffix = " = slot; _ = &c; return c[0][2]; }";
    try tests.checkSource(&s, prefix ++ "var c: [*c]const [*c]u8" ++ suffix, "start", 'c');
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "var c: [*c][*c]u8" ++ suffix, "start"));
    try testing.expectEqualStrings("mutable '[*c]u8' would allow illegal null values stored to type '[*]u8'", s.diagnostic.?.notes[1].message);
}

test "C pointers reject invalid borrows, null conversions and stack escapes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        "const x: u8 = 42; const p: [*c]u8 = &x; return p[0];",
        "var x: u16 = 42; const p: [*c]u8 = &x; return p[0];",
        "var x: u8 = 42; const p: [*c]const u8 = &x; const q: *u8 = p; return q.*;",
        "var x: u8 = 42; const p: [*c]u8 = &x; const q: *align(8) u8 = p; return q.*;",
        "const p: [*]u8 = null; return p[0];",
    }) |body| try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { " ++ body ++ " }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin("export fn start() u8 { const x: u8 = 42; const p: [*c]const u8 = &x; p[0] = 1; return x; }", "start"));
    try testing.expectError(error.OutOfRange, s.begin("export fn start() u8 { const p: [*c]u8 = null; const q: *u8 = p; return q.*; }", "start"));
    try testing.expectError(error.OutOfRange, s.begin("export fn start() u8 { const p: [*c]u8 = null; const q: [*]u8 = p; return q[0]; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn pass(p: [*c]u8) [*c]u8 { return p; }
        \\fn leak() [*c]u8 { var x: u8 = 42; return pass(&x); }
        \\export fn start() u8 { return leak()[0]; }
    , "start"));
    try tests.checkSource(&s, "fn read(p: [*c]u8) u8 { return p.?[0]; } export fn start() u8 { return read(null); }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s, "fn narrow(p: [*c]u8) *u8 { return p; } export fn start() u8 { _ = narrow(null); return 1; }", "start", error.ReachedUnreachable);
}

test "many pointers preserve the element type and can only lose write access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const read = "fn read(p: [*]const u16) usize { return @intFromPtr(p); } ";
    const take = "fn take(p: [*]u16) usize { return read(p); } ";
    const main = "export fn main() usize { var a = [_]u16{1,2,3}; a[0] = 4; return relay(&a); }";
    try tests.checkSource(&s, read ++ take ++ "fn relay(xs: []u16) usize { return take(xs[1..].ptr) - @intFromPtr(xs.ptr); } " ++ main, "main", 2);
    try tests.checkSource(&s, read ++ take ++ "fn relay(xs: []u16) usize { return take(xs.ptr + (xs.len - 1)) - @intFromPtr(xs.ptr); } " ++ main, "main", 4);
    inline for (.{ "read(xs)", "take(xs.ptr)", "take(xs.ptr + 1)", "read(&xs[0])", "@intFromPtr(xs)" }) |expr| {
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

test "integer round trips preserve reduced alignment without extending a stack borrow" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u32 {
        \\    comptime var n: u32 = 9;
        \\    const alias = &n;
        \\    alias.* += 4;
        \\    var x: u32 align(1) = n;
        \\    var p = @as(*align(1) u32, @ptrFromInt(3));
        \\    var q: *align(1) u32 = @ptrFromInt(5);
        \\    q = p;
        \\    if (@intFromPtr(q) != 3) return 1;
        \\    p = @ptrFromInt(@intFromPtr(&x));
        \\    if (@typeInfo(@TypeOf(p)).pointer.attrs.@"align" != 1) return 0;
        \\    p.* += 17;
        \\    return x;
        \\}
    , "probe", 30);
    inline for (.{
        "return @ptrFromInt(n);",
        "return id(@ptrFromInt(n));",
        "var p: *u32 = @ptrFromInt(4); p = @ptrFromInt(n); return p;",
    }) |body| {
        const source = "fn id(p: *u32) *u32 { return p; } fn leak() *u32 { var x: u32 align(16) = 9; const n = @intFromPtr(&x); " ++ body ++ " } export fn probe() u32 { return leak().*; }";
        try testing.expectError(error.UnsupportedBody, s.begin(source, "probe"));
    }
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn leak() ?*u32 { var x: u32 align(16) = 9; return @ptrFromInt(@intFromPtr(&x)); }
        \\export fn probe() u32 { return leak().?.*; }
    , "probe"));
}

test "aggregate alignment changes placement but only extern offsets strengthen field pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u32 {
        \\    const R = extern struct { x: u32, y: u16 };
        \\    const A = struct { x: u32 };
        \\    const B = extern struct { a: u8 align(1), b: u16 align(1) };
        \\    var r: R align(64) = .{ .x = 11, .y = 13 };
        \\    var a: A align(1) = .{ .x = 17 };
        \\    var b: B = .{ .a = 2, .b = 1 };
        \\    if (@TypeOf(&a) != *align(1) A or @TypeOf(&r) != *align(64) R) return 1;
        \\    if (@TypeOf(&r) == *R or @TypeOf(&r) == *align(64) const R) return 2;
        \\    if (@typeInfo(@TypeOf(&r)).pointer.attrs.@"align".? != 64) return 3;
        \\    if (@TypeOf(&a.x) != *align(1) u32 or @TypeOf(&r.y) != *align(4) u16) return 4;
        \\    if (@TypeOf(&b.b) != *align(1) u16 or @offsetOf(B, "b") != 1 or @sizeOf(B) != 3) return 5;
        \\    if (@intFromPtr(&r) % 64 != 0 or @intFromPtr(&r.y) % 64 != 4) return 6;
        \\    if (@sizeOf(@TypeOf(&a)) != 8 or @alignOf(@TypeOf(&r)) != 8) return 7;
        \\    return r.x + r.y + a.x + b.b;
        \\}
    , "probe", 42);
    try tests.checkSource(&s,
        \\export fn probe() u32 {
        \\    const R = extern struct { x: u32, y: u16 };
        \\    var r: R align(64) = .{ .x = 11, .y = 13 };
        \\    var copy align(1) = r;
        \\    var a: struct { x: u32 } align(64) = .{ .x = 17 };
        \\    if (@TypeOf(&r.x) != *align(64) u32 or @TypeOf(&r.y) != *align(4) u16) return 1;
        \\    if (@TypeOf(&copy.y) != *align(1) u16 or @TypeOf(&a.x) != *u32) return 2;
        \\    if (@intFromPtr(&r.y) % 64 != 4 or @intFromPtr(&a.x) % 64 != 0) return 3;
        \\    const p = &copy.y;
        \\    p.* = 19;
        \\    return r.y + copy.y + a.x;
        \\}
    , "probe", 49);
    try tests.checkSource(&s,
        \\export fn probe() u32 {
        \\    const T = struct { u8, u32 };
        \\    var t: T align(2) = .{ 5, 11 };
        \\    comptime { if (@TypeOf(&t[1]) != *align(2) u32) @compileError("wrong alignment"); }
        \\    const p = &t[1];
        \\    if (@TypeOf(&t[0]) != *u8 or @TypeOf(p) != *align(2) u32) return 1;
        \\    p.* = 29;
        \\    return t[1];
        \\}
    , "probe", 29);
}

test "generic union field pointers inherit alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u32 {
        \\    const S = struct {
        \\        fn read(comptime U: type) u32 {
        \\            var a: U = .{ .x = 11 };
        \\            var b: U align(1) = .{ .x = 31 };
        \\            const ap = &a.x;
        \\            const bp = &b.x;
        \\            if (@TypeOf(bp) != *align(1) u32) return 0;
        \\            return ap.* + bp.*;
        \\        }
        \\    };
        \\    const U = union { x: u32 };
        \\    const P = packed union { x: u32 };
        \\    return S.read(U) + S.read(P);
        \\}
    , "probe", 84);
}

test "union field pointers inherit extra alignment only with defined layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "extern union", "union", "union(enum)", "packed union" }, .{ "*align(64) u32", "*u32", "*u32", "*align(64) u32" }) |kind, strong| {
        try tests.checkSource(&s, "const U = " ++ kind ++ " { x: u32 };\n" ++
            \\export fn probe() u32 {
            \\    var a: U = .{ .x = 7 };
            \\    var b: U align(1) = .{ .x = 12 };
            \\    var c: U align(64) = .{ .x = 23 };
            \\    const ap = &a.x;
            \\    const bp = &b.x;
            \\    const cp = &c.x;
            \\    comptime { if (@TypeOf(&b.x) != *align(1) u32) @compileError("weak alignment"); }
            \\    if (@TypeOf(ap) != *u32 or @TypeOf(bp) != *align(1) u32) return 1;
            \\    if (@TypeOf(cp) !=
        ++ " " ++ strong ++ ") return 2;" ++
            \\    if (@intFromPtr(cp) % 64 != 0) return 3;
            \\    return ap.* + bp.* + cp.*;
            \\}
        , "probe", 42);
    }
}

test "nested packed union pointers retain the outer host and bit offset" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = packed union { x: u20 };
        \\const S = packed struct(u24) { a: u2, u: U, b: u2 };
        \\export fn probe() u32 {
        \\    var a: S = undefined;
        \\    var b: S align(1) = undefined;
        \\    var c: S align(64) = undefined;
        \\    const ap = &a.u.x;
        \\    const bp = &b.u.x;
        \\    const cp = &c.u.x;
        \\    if (@TypeOf(ap) != *align(4:2:4) u20 or @TypeOf(bp) != *align(1:2:4) u20) return 1;
        \\    if (@TypeOf(cp) != *align(64:2:4) u20) return 2;
        \\    if (@TypeOf(cp) == *align(64:0:4) u20 or @TypeOf(cp) == *align(64:2:3) u20) return 3;
        \\    a.u = .{ .x = 7 };
        \\    b.u = .{ .x = 12 };
        \\    c.u = .{ .x = 23 };
        \\    return ap.* + bp.* + cp.*;
        \\}
    , "probe", 42);
}

test "generic field borrows distinguish a packed union from a zero-offset host" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = packed union { x: u32 };
        \\const S = packed struct { u: U };
        \\fn kind(p: anytype) u32 {
        \\    if (@TypeOf(p) == *u32) return 10;
        \\    if (@TypeOf(p) == *align(4:0:4) u32) return 32;
        \\    return 0;
        \\}
        \\export fn probe() u32 {
        \\    var a: U = .{ .x = 3 };
        \\    var b: S = .{ .u = .{ .x = 5 } };
        \\    const p: *u32 = &a.x;
        \\    return kind(p) + kind(&b.u.x);
        \\}
    , "probe", 42);
}

test "packed pointer casts retain the host address and the declared alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const P = packed struct { a: u7, b: u9, c: u24 };
        \\    var buf: [9]u8 align(16) = .{ 0xb5, 0x96, 0xde, 0xbc, 0x9a, 0, 0, 0, 0 };
    ;
    const body =
        \\    const b: *align(16:7:8) u9 = &p.b;
        \\    if (b.* != 301 or @intFromPtr(p) != @intFromPtr(b)) return 1;
        \\    var weak: *align(1) P = p;
        \\    weak.b = 413;
        \\    if (@typeInfo(@TypeOf(p)).pointer.attrs.@"align" != 16) return 2;
        \\    if (@typeInfo(@TypeOf(&weak.b)).pointer.attrs.@"align" != 1) return 3;
        \\    if (p.a != 53 or p.c != 0x9abcde or b.* != 413) return 4;
        \\    return buf[1];
        \\}
    ;
    const init = "var p: *align(16) P = @alignCast(@as(*align(1) P, @ptrCast(&buf[";
    try tests.checkSource(&s, head ++ init ++ "0])));" ++ body, "start", 206);
    try tests.checkSource(&s, head ++ init ++ "1])));" ++ body, "start", error.ReachedUnreachable);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ init ++ "2])));" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "var p: *align(16) P = @as(*align(1) P, @ptrCast(&buf[0]));" ++ body, "start"));
    try tests.checkSource(&s, head ++
        \\    var p: *align(1) P = @ptrCast(&buf[1]);
        \\    const b: *align(1:7:8) u9 = &p.b;
        \\    b.* = 399;
        \\    return buf[2];
        \\}
    , "start", 199);
}

test "packed field borrows check the host alignment, offset and size" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn probe() u32 {
        \\    const P = packed struct { lo: u32, hi: u32 };
        \\    var v: P align(4) = .{ .lo = 7, .hi = 31 };
        \\    const p: *align(4) P = &v;
    ;
    try tests.checkSource(&s, prefix ++ "const q: *align(4:32:8) u32 = &p.hi; return q.*; }", "probe", 31);
    inline for (.{ "8:32:8", "4:0:8", "4:32:16" }) |attrs| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const q: *align(" ++ attrs ++ ") u32 = &p.hi; return q.*; }", "probe"));
    }
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++
        \\    return read(&p.hi);
        \\}
        \\fn read(field: anytype) u32 {
        \\    const q: *align(8:32:8) u32 = field;
        \\    return q.*;
        \\}
    , "probe"));
}

test "aligned scalar borrows keep one slot and the declared pointer alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() usize {
        \\    var x: u32 align(1) = 17;
        \\    const p: *align(1) u32 = &x;
        \\    var y: u8 align(64) = undefined;
        \\    const before = @intFromPtr(&y);
        \\    y = 21;
        \\    p.* += y;
        \\    if (before % 64 != 0 or before != @intFromPtr(&y)) return 0;
        \\    if (@typeInfo(@TypeOf(&y)).pointer.attrs.@"align".? != 64) return 1;
        \\    return x + @typeInfo(@TypeOf(&x)).pointer.attrs.@"align".?;
        \\}
    , "probe", 39);
    try tests.checkSource(&s,
        \\export fn probe() usize {
        \\    var x align(32) = @as(u32, 17);
        \\    const p: *u32 = &x;
        \\    p.* += 2;
        \\    if (@typeInfo(@TypeOf(p)).pointer.attrs.@"align" != null) return 0;
        \\    return @intFromPtr(p) % 32 + x;
        \\}
    , "probe", 19);
    try tests.checkSource(&s,
        \\export fn probe() usize {
        \\    const x: f32 align(4) = 3;
        \\    var y: bool align(32) = undefined;
        \\    y = true;
        \\    if (!y or @intFromPtr(&y) % 32 != 0) return 0;
        \\    return @typeInfo(@TypeOf(&x)).pointer.attrs.@"align".?;
        \\}
    , "probe", 4);
    const prefix = "fn read(p: *const u32) u32 { return p.*; } export fn probe() u32 { var x: u32 align(2) = undefined; x = 7; ";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "return read(&x); }", "probe"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const p: *u32 = &x; return p.*; }", "probe"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "return @atomicLoad(u32, &x, .monotonic); }", "probe"));
}

test "a borrowed empty array has Zig Debug's aligned undefined address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn address(xs: []const u32) usize { return @intFromPtr(xs.ptr); }
        \\export fn probe() usize { return address(&[_]u32{}); }
    , "probe", 0xaaaa_aaaa_aaaa_aaac);
    try tests.checkSource(&s,
        \\export fn probe() usize { const a align(4) = [_]u8{}; return @intFromPtr(&a); }
    , "probe", 0xaaaa_aaaa_aaaa_aaac);
    try tests.checkSource(&s,
        \\export fn probe() usize { const a: [0]u8 align(32) = .{}; return @intFromPtr(&a); }
    , "probe", 0xaaaa_aaaa_aaaa_aac0);
    try tests.checkSource(&s,
        \\export fn probe() usize { var a align(8) = [_]u8{}; return @intFromPtr(&a) % 8; }
    , "probe", 0);
    try tests.checkSource(&s,
        \\export fn probe() usize { const a align(4) = [_:37]u8{}; return a[a.len]; }
    , "probe", 37);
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
    for ([_]u64{ 16, 6 }, 0..) |expected, b| {
        mem.reset();
        // Reset also invalidates the address of the constant pair.
        const program = try tests.prepareGraph(&s, "probe", &mem);
        try testing.expectEqual(expected, try program.execute(&.{b}, &stack, &scratch, .{ .blocks = 16 }, &mem));
    }
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 60 });
}

test "a writable argument alone does not establish an initialized value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn leave(_: *u16) void {}
        \\fn set(p: *u16) void { p.* = 42; }
        \\export fn start() u8 {
        \\    var status: u16 = undefined;
    ;
    const read = "return @truncate(status + 1); }";
    try tests.checkSource(&s, source ++ "set(&status);" ++ read, "start", 43);
    try testing.expectError(error.Uninitialized, s.begin(source ++ "leave(&status);" ++ read, "start"));
    try testing.expectError(error.Uninitialized, s.begin(source ++ "set(&status); status = undefined;" ++ read, "start"));
}

test "a scalar output needs a store on every ordinary return across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn split(x: f32, out: *i32) f32 { ";
    const tail =
        \\    return x - 1;
        \\}
        \\export fn start() u8 {
        \\    var exponent: i32 = undefined;
        \\    const fraction = split(3, &exponent);
        \\    const sum = 7 + exponent;
        \\    return if (fraction == 2) @intCast(sum) else 0;
        \\}
    ;
    try tests.checkSource(&s, head ++ "out.* = 35;" ++ tail, "start", 42);
    inline for (.{ "_ = out;", "if (x > 0) return 2; out.* = 35;", "out.* = undefined;", "out.* += 1;" }) |body|
        try testing.expectError(error.Uninitialized, s.begin(head ++ body ++ tail, "start"));
    try tests.checkSource(&s, head ++ "out.* = 36;" ++ tail, "start", 43);
}

test "a private scalar output stays initialized across an unrelated call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn first(p: *u64, n: u64) void { ";
    const caller =
        \\}
        \\var saved: *u64 = undefined;
        \\fn wipe() void { saved.* = undefined; }
        \\fn write(p: *u64, n: u64) void { p.* = n; }
        \\fn clear(p: *u64) void { p.* = undefined; }
        \\export fn start() u8 {
        \\    var x: u64 = undefined;
    ;
    const tail =
        \\    var y: u64 = undefined;
        \\    write(&y, 5);
        \\    return @intCast(x + y);
        \\}
    ;
    const full = head ++ "p.* = n;" ++ caller;
    const call = "first(&x, 37);";
    try tests.checkSource(&s, full ++ call ++ tail, "start", 42);
    inline for (.{
        "const low: *u8 = @ptrCast(p); low.* = @truncate(n);",
        "if (n == 0) p.* = n;",
        "p.* = p.* + n;",
    }) |body| try testing.expectError(error.Uninitialized, s.begin(head ++ body ++ caller ++ call ++ tail, "start"));
    inline for (.{
        "first(&x, x);",
        call ++ "const alias = &x; clear(alias);",
        "saved = &x;" ++ call ++ "wipe();",
        call ++ "x = undefined;",
    }) |body| try testing.expectError(error.Uninitialized, s.begin(full ++ body ++ tail, "start"));
    try tests.checkSource(&s, full ++ call ++ tail, "start", 42);
}

test "storing the first scalar leaves an independent output initialized" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn second(p: *u64, n: u64) void { ";
    const caller =
        \\}
        \\fn write(p: *u64, n: u64) void { p.* = n; }
        \\fn collect(dest: *[2]u64) void {
        \\    var x: u64 = undefined;
        \\    write(&x, 37);
        \\    var y: u64 = undefined;
        \\    second(&y, 5);
        \\    dest[0] = x;
    ;
    const tail =
        \\    dest[1] = y;
        \\}
        \\export fn start() u8 {
        \\    var a: [2]u64 = undefined;
        \\    collect(&a);
        \\    return @intCast(a[0] - a[1]);
        \\}
    ;
    const full = head ++ "p.* = n;" ++ caller;
    try tests.checkSource(&s, full ++ tail, "start", 32);
    inline for (.{
        "const low: *u8 = @ptrCast(p); low.* = @truncate(n);",
        "if (n == 0) p.* = n;",
        "p.* += n;",
    }) |body| try testing.expectError(error.Uninitialized, s.begin(head ++ body ++ caller ++ tail, "start"));
    try testing.expectError(error.Uninitialized, s.begin(full ++ "y = undefined;" ++ tail, "start"));
    try tests.checkSource(&s, full ++ tail, "start", 32);
}

test "two scalar outputs require independent full stores across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn fill(x: *u64, ready: *u1, n: u64) void { ";
    const tail =
        \\}
        \\fn use(ready: u1, n: u64) u8 { return if (ready == 1) @intCast(n) else 0; }
        \\export fn start() u8 {
        \\    var x: u64 = undefined;
        \\    var ready: u1 = undefined;
        \\    fill(&x, &ready, 42);
        \\    var next: u64 = undefined;
        \\    var flag: u1 = undefined;
        \\    fill(&next, &flag, use(ready, x));
        \\    return use(flag, next);
        \\}
    ;
    const good = head ++ "x.* = n; ready.* = 1;" ++ tail;
    try tests.checkSource(&s, good, "start", 42);
    const sum = head ++ "const pair = @addWithOverflow(n, 0xffffffffffffffff); ";
    try tests.checkSource(&s, sum ++ "x.* = pair[0]; ready.* = pair[1];" ++ tail, "start", 40);
    try testing.expectError(error.Uninitialized, s.begin(sum ++ "x.* = pair[0]; _ = ready;" ++ tail, "start"));
    try testing.expectError(error.Uninitialized, s.begin(sum ++ "_ = x; ready.* = pair[1];" ++ tail, "start"));
    const product = head ++ "const product = @as(u128, n) * 2; ";
    try tests.checkSource(&s, product ++ "x.* = @truncate(product); ready.* = @intFromBool(product != 0);" ++ tail, "start", 168);
    inline for (.{
        "x.* = n; _ = ready;",
        "_ = x; ready.* = @truncate(n);",
        "if (n == 0) x.* = n; ready.* = 1;",
        "x.* = n; if (n == 0) ready.* = 1;",
        "x.* = ready.*; ready.* = @truncate(n);",
    }) |body| try testing.expectError(error.Uninitialized, s.begin(head ++ body ++ tail, "start"));
    try tests.checkSource(&s, good, "start", 42);
}

test "a loop consumes a word and array written earlier in the same iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn step(out: *u64, dest: *[2]u64, x: u64, a: [2]u64) void { ";
    const tail =
        \\    dest[0] = a[1];
        \\    dest[1] = a[0] + 2;
        \\}
        \\export fn start() u8 {
        \\    var x: u64 = 10;
        \\    var a: [2]u64 = .{ 3, 5 };
        \\    var y: u64 = undefined;
        \\    var b: [2]u64 = undefined;
        \\    var i: usize = 0;
        \\    while (i < 2) : (i += 1) {
        \\        step(&y, &b, x, a);
        \\        step(&x, &a, y, b);
        \\    }
        \\    return @intCast(x + a[0] + a[1]);
        \\}
    ;
    const good = head ++ "out.* = x + 1;" ++ tail;
    try tests.checkSource(&s, good, "start", 30);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "if (x == 0) out.* = x + 1;" ++ tail, "start"));
    try testing.expectError(error.Uninitialized, s.begin(head ++ "out.* = dest[0] + x;" ++ tail, "start"));
    try tests.checkSource(&s, good, "start", 30);
}

test "a by-value array input still requires a definite word output across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn put(out: *u64, values: [4]u64) void { const n = values[2]; ";
    const tail =
        \\}
        \\fn check(values: [4]u64) bool {
        \\    var word: @TypeOf(values[0]) = undefined;
        \\    put(&word, values);
        \\    return word == 42;
        \\}
        \\export fn start() u8 { return @intFromBool(check(.{ 1, 2, 42, 4 })); }
    ;
    try tests.checkSource(&s, head ++ "out.* = n;" ++ tail, "start", 1);
    inline for (.{ "_ = out; _ = n;", "if (n != 0) out.* = n;" }) |body| {
        try testing.expectError(error.Uninitialized, s.begin(head ++ body ++ tail, "start"));
        try testing.expectEqual(5, s.diagnostic.?.location.line);
    }
    try tests.checkSource(&s, head ++ "out.* = n + 1;" ++ tail, "start", 0);
}

test "try defines a scalar output only on success and only with a definite store" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn write(T: type, fail: bool, out: *T) error{Bad}!void {
        \\    if (fail) return error.Bad;
    ;
    const tail =
        \\}
        \\fn forward(T: type, out: *T, fail: bool) error{Bad}!void {
        \\    try write(T, fail, out);
        \\}
        \\fn read(T: type, fail: bool) error{Bad}!T {
        \\    var value: T = undefined;
        \\    try forward(T, &value, fail);
        \\    return value;
        \\}
        \\export fn start() u8 {
        \\    const a = read(u8, false) catch return 1;
        \\    const b = read(u8, true) catch 7;
        \\    return a + b;
        \\}
    ;
    try tests.checkSource(&s, head ++ "out.* = 35;" ++ tail, "start", 42);
    inline for (.{ "_ = out;", "if (fail) out.* = 35;", "out.* = undefined;", "out.* = 35; out.* = undefined;", "out.* = out.* + 1;" }) |body|
        try testing.expectError(error.Uninitialized, s.begin(head ++ body ++ tail, "start"));
    try tests.checkSource(&s, head ++ "out.* = 36;" ++ tail, "start", 43);
    const expanded =
        \\}
        \\inline fn read(fail: bool) error{Bad}!u8 {
        \\    var value: u8 = undefined;
        \\    try write(u8, fail, &value);
        \\    return value;
        \\}
        \\export fn start() u8 { return read(false) catch return 1; }
    ;
    try tests.checkSource(&s, head ++ "out.* = 42;" ++ expanded, "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "_ = out;" ++ expanded, "start"));
}

test "scalar output survives a diagnostic loop and a catch that only returns errors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn write(out: *u8, n: u8) error{Bad, Other}!void {
        \\    if (n == 1) return error.Bad;
        \\    if (n == 2) return error.Other;
        \\    out.* = 35;
        \\}
        \\fn translate() error{Invalid, Other} { return error.Invalid; }
        \\fn forward(out: *u8, n: u8) error{Invalid, Other}!void {
        \\    if (n > 2) {
        \\        var i: u8 = 0;
        \\        while (i < n) : (i += 1) {}
        \\        return error.Invalid;
        \\    }
        \\    return write(out, n) catch |err| switch (err) {
        \\        error.Bad =>
    ;
    const tail =
        \\        else => |e| return e,
        \\    };
        \\}
        \\fn read(n: u8) error{Invalid, Other}!u8 {
        \\    var value: u8 = undefined;
        \\    try forward(&value, n);
        \\    return value;
        \\}
        \\export fn start() u8 {
        \\    return (read(0) catch 0) + (read(1) catch 2) + (read(2) catch 4) + (read(3) catch 1);
        \\}
    ;
    try tests.checkSource(&s, head ++ " return translate()," ++ tail, "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++ " return," ++ tail, "start"));
    try tests.checkSource(&s, head ++ " return translate()," ++ tail, "start", 42);
}

test "a scalar store inside a zero-trip loop cannot initialize an output" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.Uninitialized, s.begin(
        \\fn fill(p: *u8, n: u8) void {
        \\    var i: u8 = 0;
        \\    while (i < n) : (i += 1) { p.* = i; }
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = undefined;
        \\    fill(&x, 0);
        \\    return x;
        \\}
    , "start"));
}

test "errdefer reads a scalar written on every return of a payload call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { n: u8 };
        \\
    ;
    const parse =
        \\fn parse(out: *usize, fail: bool) error{Bad}!Item {
    ;
    const tail =
        \\    if (fail) return error.Bad;
        \\    out.* = 7;
        \\    return Item{ .n = 2 };
        \\}
        \\fn read(out: *usize, fail: bool) error{Bad}!void {
        \\    var n: usize = undefined;
        \\    errdefer out.* = 1 + n;
        \\    const item = try parse(&n, fail);
        \\    out.* = n + item.n;
        \\}
        \\export fn start() usize {
        \\    var a: usize = 0;
        \\    var b: usize = 0;
        \\    read(&a, false) catch return 1;
        \\    read(&b, true) catch return a + b;
        \\    return 2;
        \\}
    ;
    inline for (.{ "", "inline " }) |mode| {
        const source = head ++ mode ++ parse;
        try tests.checkSource(&s, source ++ "errdefer out.* = 32;" ++ tail, "start", 42);
        inline for (.{ "", "errdefer out.* = undefined;", "if (fail) return error.Bad; out.* = 32;", "errdefer out.* = out.* + 1;" }) |body|
            try testing.expectError(error.Uninitialized, s.begin(source ++ body ++ tail, "start"));
        try tests.checkSource(&s, source ++ "out.* = 33;" ++ tail, "start", 43);
    }
}

test "expanded loop outputs require stores on break, failure and exhaustion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\inline fn scan(input: []const u8, end: *usize) error{Bad}!void {
        \\    var seen = false;
        \\    for (input, 0..) |c, i| {
    ;
    const body =
        \\        if (c == '!') return error.Bad;
        \\        if (seen) {
        \\            end.* = end.* + 1;
        \\            break;
        \\        }
    ;
    const tail =
        \\}
        \\fn read(input: []const u8, out: *usize) error{Bad}!void {
        \\    var n: usize = undefined;
        \\    errdefer out.* = 40 + n;
        \\    try scan(input, &n);
        \\    out.* = n;
        \\}
        \\export fn start() usize {
        \\    var n: usize = 0;
        \\    read("ab", &n) catch return 0;
        \\    if (n != 1) return 1;
        \\    read("", &n) catch return 2;
        \\    if (n != 0) return 3;
        \\    read("a!", &n) catch return n + 1;
        \\    return 4;
        \\}
    ;
    const failure = "errdefer end.* = i;";
    const transition = "end.* = i;";
    const advance = "seen = true; }";
    const exhausted = "else end.* = input.len;";
    try tests.checkSource(&s, head ++ failure ++ body ++ transition ++ advance ++ exhausted ++ tail, "start", 42);
    inline for (.{
        head ++ body ++ transition ++ advance ++ exhausted ++ tail,
        head ++ failure ++ body ++ advance ++ exhausted ++ tail,
        head ++ failure ++ body ++ transition ++ advance ++ tail,
    }) |source| try testing.expectError(error.Uninitialized, s.begin(source, "start"));
}

test "a failed try never defines the output for a catch or an errdefer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn number(fail: bool) error{Bad}!u16 {
        \\    if (fail) return error.Bad;
        \\    return 513;
        \\}
        \\fn fill(out: *u16, fail: bool) error{Bad}!void { out.* = try number(fail); }
        \\fn read(fail: bool) error{Bad}!u16 {
        \\    var v: u16 = undefined;
    ;
    const tail =
        \\    return v;
        \\}
        \\export fn start() u16 { return read(false) catch 0; }
    ;
    try tests.checkSource(&s, head ++ "try fill(&v, fail);" ++ tail, "start", 513);
    inline for (.{
        "fill(&v, fail) catch {};",
        "errdefer if (v == 0) unreachable; try fill(&v, fail);",
        "try fill(&v, fail); v = undefined;",
        "if (fail) try fill(&v, fail);",
    }) |body| try testing.expectError(error.Uninitialized, s.begin(head ++ body ++ tail, "start"));
}

test "scalar reads after byte slice calls observe only bytes actually written" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn bytes(p: *u64) *[8]u8 { return @ptrCast(p); }
        \\fn full(b: []u8) void { @memset(b, 0x12); b[0] = 7; }
        \\fn partial(b: []u8) void { b[0] = 7; }
        \\fn empty(_: []u8) void {}
    ;
    const start = head ++ "export fn start() u64 { var x: u64 = undefined; ";
    inline for (.{ "full", "partial", "empty" }, .{ 0x1212121212121207, error.Uninitialized, error.Uninitialized }) |writer, expected| {
        try tests.checkSource(&s, start ++ writer ++ "(@ptrCast(&x)); return x; }", "start", expected);
        try tests.checkSource(&s, head ++
            \\fn indirect(write: *const fn ([]u8) void) u64 {
            \\    var x: u64 = undefined;
            \\    write(bytes(&x));
            \\    return x;
            \\}
            \\export fn start() u64 { return indirect(
        ++ writer ++ "); }", "start", expected);
    }
    try tests.checkSource(&s, start ++ "full(bytes(&x)); return @intFromBool(x == 0x1212121212121207); }", "start", 1);
    try testing.expectError(error.Uninitialized, s.begin(start ++ "_ = &x; return x; }", "start"));
    try testing.expectError(error.Uninitialized, s.begin(start ++ "full(bytes(&x)); x = undefined; return x; }", "start"));
}

test "byte view edits cannot initialize unrelated storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\fn full(b: []u8) void { @memset(b, 0xaa); }
        \\export fn start() u16 {
        \\    var x: u16 = undefined;
        \\    full(bytes(&x));
        \\    return x;
        \\}
    ;
    const helper = "var data: [2]u8 = undefined; fn bytes(p: *u16) *[2]u8 { ";
    const view = helper ++ "return @ptrCast(p); }";
    const other = helper ++ "_ = p; return &data; }";
    try tests.checkSource(&s, view ++ caller, "start", 0xaaaa);
    try testing.expectError(error.Uninitialized, s.begin(other ++ caller, "start"));
    try tests.checkSource(&s, view ++ caller, "start", 0xaaaa);
}

test "byte view replay checks the selected branch and actual loop trips" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn full(b: []u8) void { @memset(b, 9); }
        \\fn partial(b: []u8) void { b[0] = 7; }
        \\fn empty(_: []u8) void {}
        \\fn run(n: u8) u16 {
        \\    var x: u16 = undefined;
        \\    const b: []u8 = @ptrCast(&x);
    ;
    inline for (.{ "0", "1" }, 0..) |n, i| {
        const tail = "return x; } export fn start() u16 { return run(" ++ n ++ "); }";
        try tests.checkSource(&s, head ++ "if (n == 0) { full(b); } else { full(b); partial(b); }" ++ tail, "start", if (i == 0) 0x909 else 0x907);
        try tests.checkSource(&s, head ++ "if (n == 0) { x = 8; } else { full(b); }" ++ tail, "start", if (i == 0) 8 else 0x909);
        try tests.checkSource(&s, head ++ "if (n == 0) { partial(b); } else { empty(b); }" ++ tail, "start", error.Uninitialized);
        try tests.checkSource(&s, head ++ "partial(b); if (n == 0) { full(b); } else { empty(b); }" ++ tail, "start", if (i == 0) 0x909 else error.Uninitialized);
        try tests.checkSource(&s, head ++ "var j: u8 = 0; while (j < n) : (j += 1) { full(b); }" ++ tail, "start", if (i == 0) error.Uninitialized else 0x909);
    }
}

test "resetting an integer discards writes through a byte view even without a definite assignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn fill(b: []u8) void { ";
    const caller =
        \\}
        \\export fn start() u16 {
        \\    var x: u16 = undefined;
        \\    const p = &x;
        \\    fill(@ptrCast(&x));
    ;
    const read = "return p.*; }";
    const full = head ++ "b[0] = 7; b[1] = 2;" ++ caller;
    try tests.checkSource(&s, full ++ read, "start", 519);
    try tests.checkSource(&s, full ++ "x = undefined;" ++ read, "start", error.Uninitialized);
    try tests.checkSource(&s, head ++ "_ = b;" ++ caller ++ read, "start", error.Uninitialized);
    try tests.checkSource(&s, head ++ "b[0] = 7;" ++ caller ++ read, "start", error.Uninitialized);
    try tests.checkSource(&s, full ++ read, "start", 519);
}

test "a direct integer copy defines its output only while the callee proves the store" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn move(from: *const u16, to: *u16) void { ";
    const copy = head ++ "to.* = from.*;";
    const caller =
        \\}
        \\export fn start() u8 {
        \\    var x: u16 = undefined;
        \\    var y: u16 = undefined;
    ;
    const run = "x = 513; move(&x, &y); ";
    const read = "return @intFromBool(x == y); }";
    const tail = caller ++ run ++ read;
    try tests.checkSource(&s, copy ++ tail, "start", 1);
    try s.begin("\n" ++ copy ++ tail, "start");
    try testing.expectEqual(2, s.state.building.reused);
    try s.generate();
    testing.allocator.free(try s.finish());
    inline for (.{
        "_ = from; _ = to;",
        "_ = from; to.* = undefined;",
        "to.* = from.*; to.* = undefined;",
        "if (to.* == 0) unreachable; to.* = from.*;",
        "if (from.* == 0) to.* = from.*;",
    }) |body| try testing.expectError(error.Uninitialized, s.begin(head ++ body ++ tail, "start"));
    try tests.checkSource(&s, copy ++ tail, "start", 1);
    inline for (.{
        run ++ "y = undefined;",
        "move(&x, &y);",
        "_ = &x; move(&y, &y);",
        run ++ "const p = &y; p.* = undefined;",
        "x = 513; x = undefined; move(&x, &y);",
        "x = 513; if (y == 0) unreachable; move(&x, &y);",
        "x = 513; if (x == 0) move(&x, &y);",
    }) |body| try testing.expectError(error.Uninitialized, s.begin(copy ++ caller ++ body ++ "return @intCast(y >> 8); }", "start"));
}

test "an address taken before or after a switch aliases both arms across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn run(mode: u8) u32 {
        \\    var x: u32 = undefined;
    ;
    const arms =
        \\    const p: ?*u32, const bias: u32 = switch (mode) {
        \\        0 => blk: {
        \\            x = 7;
        \\            break :blk .{ &x, 2 };
        \\        },
        \\        else => blk: {
        \\            x = 31;
        \\            break :blk .{ &x, 5 };
        \\        },
        \\    };
    ;
    const tail =
        \\    p.?.* += bias;
        \\    if (mode == 0) x += 3;
        \\    return view.* * 100 + x;
        \\}
        \\export fn start() u32 { return run(0) * 10000 + run(1); }
    ;
    const borrow = "const view = &x;";
    try tests.checkSource(&s, head ++ borrow ++ arms ++ tail, "start", 12123636);
    try tests.checkSource(&s, head ++ arms ++ borrow ++ tail, "start", 12123636);
    try tests.checkSource(&s, head ++ borrow ++ arms ++ "view.* += 1;" ++ tail, "start", 13133737);
}

test "a boolean output slot can take its first value through a call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn start() u8 {
        \\    var changed: bool = undefined;
        \\    set(&changed) catch return 1;
        \\    return if (changed) 42 else 13;
        \\}
        \\fn set(out: *bool) !void { out.* =
    ;
    try tests.checkSource(&s, body ++ " true; }", "start", 42);
    try tests.checkSource(&s, body ++ " false; }", "start", 13);
    try testing.expectError(error.UnsupportedBody, s.begin(body ++ " true; saved = @intFromPtr(out); } var saved: usize = 0;", "start"));
    try testing.expectEqual(3, s.diagnostic.?.location.line);
}

test "an explicit undefined assignment invalidates a borrowed scalar until a full store" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn leave(_: *u16) void {}
        \\export fn start() u8 { return probe(true) + probe(false); }
        \\fn probe(b: bool) u8 {
        \\    var y: u16 = undefined;
        \\    leave(&y);
        \\    y = 77;
    ;
    const read = "return @intCast(y); }";
    inline for (.{
        "y = undefined; leave(&y); if (b) return 1;",
        "if (b) { y = undefined; }",
        "if (b) { y = 4; } else { y = undefined; }",
        "y = undefined; if (b) { y = 4; }",
        "y = undefined; if (b) { y = y + 1; } else { y = 4; }",
        "y = undefined; const p: *u8 = @ptrCast(&y); p.* = 6; if (b) return 1;",
        "y = undefined; const p: *[2]u8 = @ptrCast(&y); if (b) { p[0] = 6; } else { p[1] = 7; }",
        "const p = &y; p.* = undefined; if (b) return 1;",
    }) |body| try testing.expectError(error.Uninitialized, s.begin(head ++ body ++ read, "start"));
    try tests.checkSource(&s, head ++ "if (b) { y = undefined; return 1; }" ++ read, "start", 78);
    try tests.checkSource(&s, head ++ "y = undefined; if (b) { y = 4; } else { y = 9; }" ++ read, "start", 13);
    try tests.checkSource(&s, head ++ "if (b) { y = undefined; } y = 6;" ++ read, "start", 12);
    try tests.checkSource(&s, head ++ "y = undefined; const p: *u8 = @ptrCast(&y); p.* = 6; if (b) return p.*; return 1; }", "start", 7);
    try tests.checkSource(&s, head ++ "y = undefined; const p: *[2]u8 = @ptrCast(&y); p[0] = 7; p[1] = 0; if (b) return 1;" ++ read, "start", 8);
}

test "only retained inline expansions check reads of borrowed scalars" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn leave(_: *u16) void {}
        \\inline fn bad() u16 {
        \\    var y: u16 = 77;
        \\    leave(&y);
        \\    y = undefined;
        \\    return y;
        \\}
        \\export fn start() u16 {
    ;
    try testing.expectError(error.Uninitialized, s.begin(head ++ "return bad(); }", "start"));
    try tests.checkSource(&s, head ++ "const z: @TypeOf(bad()) = 14; return z; }", "start", 14);
}

test "a borrowed scalar must be restored before the next iteration reads it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn leave(_: *u16) void {}
        \\export fn start() u8 { return probe(2); }
        \\fn probe(n: u8) u8 {
        \\    var y: u16 = 77;
        \\    leave(&y);
        \\    var i: u8 = 0;
        \\    var total: u16 = 0;
        \\    while (i < n) : (i += 1) {
        \\        total += y;
        \\        y = undefined;
    ;
    const tail = "} return @intCast(total); }";
    try testing.expectError(error.Uninitialized, s.begin(head ++ tail, "start"));
    try tests.checkSource(&s, head ++ "y = 9;" ++ tail, "start", 86);
    try tests.checkSource(&s, head ++ "if (n == 2) break; y = 9;" ++ tail, "start", 77);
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

test "a union pointer projects a checked packed record with a computed field width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Nodes = struct {
        \\    const Member = packed struct(usize) {
        \\        kind: Kind,
        \\        n: @Int(.unsigned, @bitSizeOf(usize) - 2),
        \\        const Kind = enum(u2) { one, two, three };
        \\        fn make(x: usize) Member { return .{ .kind = .one, .n = @intCast(x) }; }
        \\        comptime {
        \\            if (@alignOf(@This()) != 8) @compileError("alignment");
        \\            if (@alignOf(Member) != @alignOf(@This())) @compileError("named alignment");
        \\        }
        \\    };
        \\};
        \\const Item = struct {
        \\    id: usize,
        \\    container: Container,
        \\    const Container = union { prev: ?*Item, entry:
    ;
    const body =
        \\ Nodes.Member };
        \\    fn get() *Item { return @ptrCast(&words[0]); }
        \\};
        \\var words: [3]usize = .{ 9, 0, 1 };
        \\var target: usize = 74;
        \\export fn start() usize {
        \\    words[1] = @intFromPtr(&target);
        \\    const p: *Item = .get();
        \\    const entry = p.container.entry;
        \\    if (entry.kind != .three or entry.n != 18) return 0;
        \\    entry.n = 21;
        \\    if (target != 86) return 1;
        \\    entry.* = .make(17);
        \\    return target;
        \\}
    ;
    try tests.checkSource(&s, head ++ " *" ++ body, "start", 68);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " *const" ++ body, "start"));
    try tests.checkSource(&s, head ++ " *" ++ body, "start", 68);
}

test "many-item byte casts of returned record pointers preserve access and address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const R = extern struct { x: u32, fn get() *";
    const body =
        \\ R { return @ptrCast(&word); } };
        \\var word: u32 = 0x12345678;
        \\fn read(p: [*]const u8) u8 { return p[2]; }
        \\fn set(p: [*]u8) void { p[1] = 0x9a; }
        \\export fn start() u32 {
        \\    const p = R.get();
        \\    if (read(@ptrCast(p)) != 0x34) return 0;
        \\    set(@ptrCast(p));
        \\    return word;
        \\}
    ;
    try tests.checkSource(&s, head ++ body, "start", 0x12349a78);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const" ++ body, "start"));
    try tests.checkSource(&s, head ++ body, "start", 0x12349a78);
}

test "passing a returned record pointer preserves access and evaluates the call once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const R = struct { x: usize, fn get() *";
    const body =
        \\ R { calls += 1; return @ptrCast(&word); } };
        \\var word: usize = 13;
        \\var calls: usize = 0;
        \\fn add(p: *R) void { p.x += 5; }
        \\export fn start() usize {
        \\    R.get().x = 21;
        \\    R.get().x += 6;
        \\    const p = R.get();
        \\    add(p);
        \\    add(R.get());
        \\    return calls * 100 + word;
        \\}
    ;
    try tests.checkSource(&s, head ++ body, "start", 437);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const" ++ body, "start"));
    try tests.checkSource(&s, head ++ body, "start", 437);
}

test "a returned pointer literal selects a file record's static instance" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("R.zig");
        \\fn get() *R { return .ending; }
        \\export fn start() usize { return get().n; }
        },
        .{ .path = "R.zig", .bytes = undefined },
    };
    const head =
        \\const Self = @This();
        \\n: usize,
        \\pub const ending: *Self = @constCast(&instance);
        \\const instance: Self = .{ .n =
    ;
    files[1].bytes = head ++ "42 };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = head ++ "17 };";
    try tests.checkFiles(&s, &files, "start", 17);
    const base = "const Self = @This(); n: usize, const instance: Self = .{ .n = 42 }; ";
    files[1].bytes = base ++ "pub const ending: *const Self = &instance;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = base ++ "pub const ending: *Self = &instance;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = base ++ "const ending: *Self = @constCast(&instance);";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "a recursive pointer parameter supplies the namespace of a declaration literal call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const R = struct { x: usize, next: ?*R, fn get() *";
    const body =
        \\ R { calls += 1; return @ptrCast(&word[0]); } };
        \\var word: [2]usize = .{ 13, 0 };
        \\var calls: usize = 0;
        \\fn add(p: *R) void { p.x += 5; }
        \\export fn start() usize { add(.get()); add(.get()); return calls * 100 + word[0]; }
    ;
    try tests.checkSource(&s, head ++ body, "start", 223);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const" ++ body, "start"));
    try tests.checkSource(&s, head ++ body, "start", 223);
}

test "a nested packed receiver atomically updates the original field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const R = struct {
        \\    prefix: u32, count: Count,
        \\    const Count = packed struct(u32) {
        \\        n: u31, busy: bool,
        \\        fn mark(a: *Count) void {
        \\            _ = @atomicRmw(Count, a, .Or, .{ .n = 4, .busy = true }, .acq_rel);
        \\        }
        \\    };
        \\    fn get() *
    ;
    const body =
        \\ R { return @ptrCast(&word[0]); }
        \\};
        \\var word: [2]u32 = .{ 99, 11 };
        \\export fn start() u32 {
        \\    const r = R.get();
        \\    r.count.mark();
        \\    if (word[0] != 99) return 0;
        \\    return word[1];
        \\}
    ;
    try tests.checkSource(&s, head ++ body, "start", 0x8000000f);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const" ++ body, "start"));
    try tests.checkSource(&s, head ++ body, "start", 0x8000000f);
}

test "a container check sees the alignment of its own sibling-dependent layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const R = struct {
        \\    num: u32, flag: Flag, _: void align(@max(8, @alignOf(usize))) = {},
        \\    const Flag = packed struct(u16) { n: u15, busy: bool };
        \\    comptime { if (@alignOf(@This()) !=
    ;
    const body =
        \\) @compileError("alignment"); }
        \\    fn get() *R { return @ptrCast(&word); }
        \\};
        \\var word: usize = 11;
        \\export fn start() u32 { const r = R.get(); return r.num; }
    ;
    try tests.checkSource(&s, head ++ " 8" ++ body, "start", 11);
    try testing.expectError(error.ComptimeError, s.begin(head ++ " 4" ++ body, "start"));
    try tests.checkSource(&s, head ++ " 8" ++ body, "start", 11);
}

test "aligned integer results require a slice borrow at every direct call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Header = struct { n: usize };
        \\fn at(base: usize, len: usize) *Header {
        \\    const addr = base +% len -% @sizeOf(Header);
        \\    return @ptrFromInt(addr & ~(@as(usize, @alignOf(Header)) - 1));
        \\}
        \\fn read(bytes: []usize) usize {
        \\    const last = at(@intFromPtr(bytes.ptr), bytes.len * @sizeOf(usize));
    ;
    const tail =
        \\    return last.n;
        \\}
        \\export fn start() usize { var buf = [_]usize{ 11, 42 }; return read(&buf); }
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    const local = head ++ "var x: usize = 7; _ = at(";
    try testing.expectError(error.UnsupportedBody, s.begin(local ++ "@intFromPtr(&x), bytes.len);" ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(local ++ "@intFromPtr(bytes.ptr), @intFromPtr(&x));" ++ tail, "start"));
    try tests.checkSource(&s, head ++ tail, "start", 42);
}

test "aligned offsets into allocator results require the allocation method" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const A = @import("std").A;
        \\const Header = struct { n: usize };
        \\const sizes = [_]u16{ 9, 3 };
        \\const Pool = struct { bytes: []u8 };
        \\fn take(ctx: *anyopaque, _: usize, _: u8, _: usize) ?[*]u8 {
        \\    const pool: *Pool = @ptrCast(@alignCast(ctx));
        \\    return pool.bytes.ptr;
        \\}
        \\fn at(base: usize, n: usize) *Header {
        \\    return @ptrFromInt((base +% 24 -% n) & ~@as(usize, 7));
        \\}
        \\fn read(a: A, index: usize) usize {
        \\    const page = a.page() orelse return 0;
        \\    return at(@intFromPtr(page), sizes[index]).n;
        \\}
        \\export fn start() usize {
        \\    var bytes: [24]u8 align(8) = @splat(0);
        \\    bytes[8] = 30;
        \\    bytes[16] = 12;
        \\    var pool = Pool{ .bytes = &bytes };
        \\    const a = A{ .ptr = &pool, .vtable = &.{ .alloc = take, .other = take } };
        \\    return read(a, 0) + read(a, 1);
        \\}
    ;
    const head =
        \\ptr: *anyopaque,
        \\vtable: *const VTable,
        \\const VTable = struct {
        \\    alloc: *const fn (*anyopaque, usize, u8, usize) ?[*]u8,
        \\    other: *const fn (*anyopaque, usize, u8, usize) ?[*]u8,
        \\};
        \\pub inline fn page(a: @This()) ?[*]u8 { return a.vtable.
    ;
    const tail = "(a.ptr, 24, 3, 0); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "std:std.zig", .bytes = "pub const A = @import(\"mem/Allocator.zig\");" },
        .{ .path = "std:mem/Allocator.zig", .bytes = head ++ "alloc" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = head ++ "other" ++ tail;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "a many byte pointer recovers records with nested inline union state" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Color = union(enum) { none, index: u8, other: ";
    const body =
        \\};
        \\const Style = struct { fg: Color, bold: bool };
        \\const Item = struct { bytes: []u8, style: Style };
        \\fn fill(raw: [*]align(8) u8, data: []u8) u8 {
        \\    const ptr: [*]Item = @ptrCast(raw);
        \\    const items = ptr[0..2];
        \\    items[1] = .{ .bytes = data, .style = .{ .fg = .{ .index = 7 }, .bold = true } };
        \\    return items[1].bytes[0] + items[1].style.fg.index;
        \\}
        \\export fn start() u8 {
        \\    var raw: [128]u8 align(8) = undefined;
        \\    var data = [_]u8{35};
        \\    return fill(&raw, &data);
        \\}
    ;
    try tests.checkSource(&s, head ++ "[3]u8" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "*u8" ++ body, "start"));
}

test "a remapped byte range recovers records with nested writable slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const A = @import("std").A;
    ;
    const body =
        \\fn keep(_: *anyopaque, bytes: []u8, _: u8, _: usize, _: usize) ?[*]u8 {
        \\    return bytes.ptr;
        \\}
        \\fn restore(comptime T: type, a: A, bytes: []u8, n: usize) ?[]T {
        \\    const ptr = a.move(bytes, n) orelse return null;
        \\    return @ptrCast(@alignCast(ptr[0..n]));
        \\}
        \\export fn start() usize {
        \\    var data = [_]usize{ 8, 0, 9, 8, 0, 40 };
        \\    var ctx: usize = 0;
        \\    const a = A{ .ptr = &ctx, .vtable = &.{ .first = keep, .second = keep, .remap = keep, .other = keep } };
        \\    const items = restore(Item, a, @ptrCast(&data), 48) orelse return 1;
        \\    return items.len + items[1].id;
        \\}
    ;
    const head =
        \\ptr: *anyopaque,
        \\vtable: *const VTable,
        \\const VTable = struct {
        \\    first: *const fn (*anyopaque, []u8, u8, usize, usize) ?[*]u8,
        \\    second: *const fn (*anyopaque, []u8, u8, usize, usize) ?[*]u8,
        \\    remap: *const fn (*anyopaque, []u8, u8, usize, usize) ?[*]u8,
        \\    other: *const fn (*anyopaque, []u8, u8, usize, usize) ?[*]u8,
        \\};
        \\pub inline fn move(a: @This(), bytes: []u8, n: usize) ?[*]u8 { return a.vtable.
    ;
    const tail = "(a.ptr, bytes, 3, n, 0); }";
    const bytes =
        \\const Buffer = struct { bytes: []align(8) u8 };
        \\const Item = struct { buffer: Buffer, id: usize };
    ;
    const recursive =
        \\fn List(comptime T: type) type { return Make(T, null); }
        \\const Mode = enum { special };
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        children: Slice,
        \\    };
        \\}
        \\const Item = struct { buffer: List(Item), id: usize };
    ;
    const handle = "const Item = struct { handle: A, id: usize };";
    const names = "const Item = struct { long: ?[]const u8, id: u8, short: ?u8 };";
    inline for (.{ bytes, recursive, handle, names }) |fields| {
        var files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = prefix ++ fields ++ body },
            .{ .path = "std:std.zig", .bytes = "pub const A = @import(\"mem/Allocator.zig\");" },
            .{ .path = "std:mem/Allocator.zig", .bytes = head ++ "remap" ++ tail },
        };
        try tests.checkFiles(&s, &files, "start", 42);
        files[2].bytes = head ++ "remap(a.ptr, bytes, 3, n + 8, 0); }";
        try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
        files[2].bytes = head ++ "other" ++ tail;
        try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    }
}

test "aligned offsets recheck table storage and transitive arithmetic on edit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const table = " sizes = [_]u16{ 2, 1 };";
    const arithmetic = "fn displacement(n: usize) usize { return n * 8; }";
    const body =
        \\const Header = struct { n: usize };
        \\fn skip(n: usize) usize { return displacement(n); }
        \\fn at(base: usize, n: usize) *Header {
        \\    const addr = base +% 24 -% skip(n);
        \\    return @ptrFromInt(addr & ~@as(usize, 7));
        \\}
        \\fn read(bytes: []usize, index: usize) usize {
        \\    return at(@intFromPtr(bytes.ptr), sizes[index]).n;
        \\}
        \\export fn start() usize {
        \\    var buf = [_]usize{ 11, 30, 12 };
        \\    return read(&buf, 0) + read(&buf, 1);
        \\}
    ;
    const good = "const" ++ table ++ arithmetic ++ body;
    try tests.checkSource(&s, good, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin("var" ++ table ++ arithmetic ++ body, "start"));
    const escape = "fn displacement(n: usize) usize { var x = n; return @intFromPtr(&x); }";
    try testing.expectError(error.UnsupportedBody, s.begin("const" ++ table ++ escape ++ body, "start"));
    try tests.checkSource(&s, good, "start", 42);
}

test "returning an integer address checks the named record alignment and lifetime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const R = struct { x: u16, _: void align(8) = {}, fn at() *R { ";
    const tail = "; } }; export fn start() usize { return @intFromPtr(R.at()); }";
    const valid = head ++ "return @ptrFromInt(40)" ++ tail;
    try tests.checkSource(&s, valid, "start", 40);
    try testing.expectError(error.OutOfRange, s.begin(head ++ "return @ptrFromInt(42)" ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var x: usize = 5; return @ptrFromInt(@intFromPtr(&x))" ++ tail, "start"));
    try tests.checkSource(&s, valid, "start", 40);
}

test "whole-record stores preserve a sibling union's pointer and tag across calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Entry = struct { n: usize };
        \\var target: Entry = .{ .n = 47 };
        \\const Item = struct {
        \\    id: usize,
        \\    container: Container,
        \\    const Container = union { prev: ?*Item, entry: *Entry };
        \\    fn get()
    ;
    const body =
        \\ Item { return @ptrCast(&words[0]); }
        \\    fn put(value: Container) void { Item.get().* = .{ .id = 13, .container = value }; }
        \\};
        \\var words: [3]usize = .{ 9, 0, 0 };
        \\export fn start() usize {
        \\    Item.put(.{ .entry = &target });
        \\    const p: *const Item = .get();
        \\    const e = p.container.entry;
        \\    Item.put(.{ .entry = e });
        \\    return e.n + words[0];
        \\}
    ;
    try tests.checkSource(&s, head ++ " *" ++ body, "start", 60);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " *const" ++ body, "start"));
    try tests.checkSource(&s, head ++ " *" ++ body, "start", 60);
}

test "many byte pointers can address records with mutable record pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { n: usize };
        \\const Entry = struct { key: usize, item: *Item };
        \\fn view(bytes: [*]
    ;
    const body =
        \\ u8, n: usize) []Entry {
        \\    const entries: [*]Entry = @ptrCast(bytes);
        \\    return entries[0..n];
        \\}
        \\export fn start() usize {
        \\    var buf: [32]u8 align(8) = undefined;
        \\    return view(&buf, 2).len;
        \\}
    ;
    try tests.checkSource(&s, head ++ "align(8)" ++ body, "start", 2);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "align(8) const" ++ body, "start"));
}

test "publishing an aligned record view preserves access and rejects local bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Holder = struct { next: ?*B, extra: ?*Holder };
        \\const B = struct { n: usize, next: ?*B };
        \\fn set(h: *Holder, bytes: []u8) void {
        \\    const b: *
    ;
    const body =
        \\ B = @ptrCast(@alignCast(bytes));
        \\    h.next = b;
        \\}
        \\var holder: Holder = undefined;
        \\var words: [2]usize = .{ 42, 0 };
        \\export fn start() usize {
    ;
    const tail = "set(&holder, @ptrCast(&words)); return @intFromPtr(holder.next) - @intFromPtr(&words[0]); }";
    try tests.checkSource(&s, head ++ body ++ tail, "start", 0);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const" ++ body ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ body ++ "var local: [2]usize = .{1, 2}; set(&holder, @ptrCast(&local)); return 0; }", "start"));
}

test "an aligned void default takes no space in a whole record store" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const B = struct {
        \\    n: usize,
        \\    _: void align(8) = {},
        \\    next: ?*B,
        \\    fn at() *B { return @ptrCast(&words[0]); }
        \\};
        \\var words: [3]usize = .{ 1, 3, 5 };
        \\export fn start() usize {
        \\    const p: *B = .at();
        \\    p.* = .{ .n = 71, .next = null };
        \\    return words[0] + words[1] * 2 + words[2] * 3;
        \\}
    , "start", 86);
}

test "a sibling union's active pointer retains its declared access through a returned record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Nodes = struct { const Member = struct { n: usize }; };
        \\const Item = struct {
        \\    id: usize,
        \\    container: Container,
        \\    const Container = union { prev: ?*Item, entry:
    ;
    const tail =
        \\ Nodes.Member };
        \\    fn get() *Item { return @ptrCast(&words[0]); }
        \\};
        \\// Debug layout: id, payload, active field index.
        \\var words: [3]usize = .{ 9, 0, 1 };
        \\var target: usize = 73;
        \\export fn start() usize {
        \\    words[1] = @intFromPtr(&target);
        \\    const p: *Item = .get();
        \\    const entry = p.container.entry;
        \\    entry.n += 4;
        \\    return target;
        \\}
    ;
    try tests.checkSource(&s, head ++ " *" ++ tail, "start", 77);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " *const" ++ tail, "start"));
    try tests.checkSource(&s, head ++ " *" ++ tail, "start", 77);
}

test "union field addresses and parent pointers follow inactive field layout edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn start() u8 {
        \\    const u: U = .{ .a = 7 };
        \\    const f = &u.a;
        \\    const p: *const U = @alignCast(@fieldParentPtr("a", f));
        \\    if (p != &u) return 99;
        \\    return @intCast(@intFromPtr(f) - @intFromPtr(&u));
        \\}
    ;
    try tests.checkSource(&s, "const U = union(enum) { a: u8, b: u8 };" ++ body, "start", 1);
    try tests.checkSource(&s, "const U = union(enum) { a: u8, b: u32 };" ++ body, "start", 0);
    try tests.checkSource(&s, "const U = union(enum(u32)) { a: u8 = 301, b: u8 = 45 };" ++ body, "start", 4);
    try tests.checkSource(&s, "const U = union { a: u8, b: u8 };" ++ body, "start", 1);
    try tests.checkSource(&s, "const U = extern union { a: u8, b: u8 };" ++ body, "start", 0);
    const head = "const U = extern union { a: u8, b: u32 }; export fn start() u8 { const u: U = .{ .a = 7 }; const p: ";
    const tail = " = @fieldParentPtr(\"a\", &u.a); return @intFromBool(p == &u); }";
    try tests.checkSource(&s, head ++ "*const U" ++ tail, "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*U" ++ tail, "start"));
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const U = union(enum) { a: u0, b: void };
        \\    var u: U = undefined;
        \\    u = .{ .a = 0 };
        \\    var f: @TypeOf(&u.a) = undefined;
        \\    f = &u.a;
        \\    var p: *U = undefined;
        \\    p = @alignCast(@fieldParentPtr("a", f));
        \\    if (p != &u) return 99;
        \\    return @intCast(@intFromPtr(f) - @intFromPtr(&u));
        \\}
    , "start", 1);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const U = union(enum) { a: u0, b: void };
        \\    const u: U = .{ .b = {} };
        \\    var f: @TypeOf(&u.b) = undefined;
        \\    f = &u.b;
        \\    const p: *const U = @alignCast(@fieldParentPtr("b", f));
        \\    return @intFromBool(p == &u);
        \\}
    , "start", 1);
}

test "captured links keep the original address while both neighbours are rewired" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { prev: ?*Node = null, next: ?*Node = null };
        \\var first = Node{};
        \\var middle = Node{};
        \\var last = Node{};
        \\fn link(a: *Node, c: *Node) void { a.next = c; }
        \\fn insert(a: *Node, b: *Node) void {
        \\    if (a.next) |c| {
        \\        a.next = b;
        \\        b.next = c;
        \\        c.prev = b;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    link(&first, &last);
        \\    insert(&first, &middle);
        \\    if (@intFromPtr(first.next) != @intFromPtr(&middle)) return 1;
        \\    if (@intFromPtr(middle.next) != @intFromPtr(&last)) return 2;
        \\    if (@intFromPtr(last.prev) != @intFromPtr(&middle)) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a captured neighbour accepts both a nullable link and null" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { prev: ?*Node = null, next: ?*Node = null };
        \\var first = Node{};
        \\var middle = Node{};
        \\var last = Node{};
        \\fn setNext(n: *Node, x: ?*Node) void { n.next = x; }
        \\fn link(a: *Node, b: *Node, c: *Node) void { b.prev = a; b.next = c; }
        \\fn unlink(b: *const Node) void {
        \\    if (b.prev) |a| { a.next = b.next; }
        \\}
        \\export fn start() u8 {
        \\    link(&first, &middle, &last);
        \\    unlink(&middle);
        \\    if (@intFromPtr(first.next) != @intFromPtr(&last)) return 1;
        \\    setNext(&middle, null);
        \\    unlink(&middle);
        \\    return if (first.next == null) 42 else 2;
        \\}
    , "start", 42);
}

test "a captured factory pointer can forward a nullable field but not a stack address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        const Node = @This();
        \\        value: T, prev: ?*Node = null, next: ?*Node = null,
        \\        fn unlink(n: *Node) void {
        \\            if (n.prev) |p| {
    ;
    const tail =
        \\            }
        \\        }
        \\        fn run() u8 {
        \\            var a = Node{ .value = 1 };
        \\            var b = Node{ .value = 42 };
        \\            var mid = Node{ .value = 2 };
        \\            mid.prev = @ptrFromInt(@intFromPtr(&a));
        \\            mid.next = @ptrFromInt(@intFromPtr(&b));
        \\            unlink(&mid);
        \\            return a.next.?.value;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return List(u8).run(); }
    ;
    try tests.checkSource(&s, head ++ "p.next = n.next;" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var tmp = Node{ .value = 7 }; p.next = @ptrFromInt(@intFromPtr(&tmp));" ++ tail, "start"));
}

test "diagnostic attachment cannot leave a helper local in the caller" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Info = struct { n: u8 = 42 };
        \\const Source = struct { info: ?*Info = null };
        \\fn attach(src: *Source, info: *Info) void { src.info = info; }
    ;
    try tests.checkSource(&s, types ++
        \\export fn start() u8 { var src = Source{}; var info = Info{}; attach(&src, &info); return src.info.?.n; }
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(types ++
        \\fn run(src: *Source) void { var info = Info{}; attach(src, &info); }
        \\export fn start() u8 { var src = Source{}; run(&src); return src.info.?.n; }
    , "start"));
}

test "scratch slices in a private receiver expire with the call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const State = struct { bytes: []const u8, tail: []const u8, count: usize };
        \\fn install(state: *State, bytes: []const u8) void {
        \\    state.bytes = bytes;
        \\    state.tail = bytes[1..];
        \\}
        \\fn run(state: *State) u8 {
        \\    var buf = [_]u8{ 9, 32 };
        \\    install(state, &buf);
        \\    return state.bytes[0] + state.tail[0];
        \\}
        \\export fn start() usize {
        \\    var state = State{ .bytes = "", .tail = "", .count = 1 };
        \\    const n = run(&state);
    ;
    try tests.checkSource(&s, head ++ "return n + state.count; }", "start", 42);
    inline for (.{ "return n + state.bytes[0]; }", "return n + state.tail[0]; }", "return n + @intFromPtr(state.tail.ptr); }" }) |tail| {
        try testing.expectError(error.UnsupportedBody, s.begin(head ++ tail, "start"));
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(head ++ tail, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
}

test "diagnostic attachment ends with a private receiver's last use" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const helper =
        \\const Info = struct { source: ?*Source, n: u8 };
        \\const Source = struct { info: ?*Info, count: usize };
        \\fn attach(src: *Source, info: *Info) void { info.source = src; src.info = info; }
        \\fn run(src: *Source) u8 { var info = Info{ .source = null, .n = 42 }; attach(src, &info); return src.info.?.n; }
        \\export fn start() usize { var src =
    ;
    const consume =
        \\; const n = run(&src); return n + finish(&src); }
        \\fn finish(src: *Source) usize {
    ;
    const head = helper ++ "Source{ .info = null, .count = 1 }" ++ consume;
    try tests.checkSource(&s, head ++ "_ = src; return 0; }", "start", 42);
    const sibling = head ++ "return src.count; }";
    try s.begin(sibling, "start");
    try testing.expect(s.state.building.units.get("start").?.state == .done);
    s.cancel();
    try tests.checkSource(&s, sibling, "start", 43);
    inline for (.{
        "return src.info.?.n; }",
        "return read(src); } fn read(src: *Source) usize { return @intFromPtr(src.info); }",
        "return identity(src).info.?.n; } fn identity(src: *Source) *Source { return src; }",
        "_ = src; var other = Source{ .info = null, .count = 0 }; _ = run(&other); return other.info.?.n; }",
    }) |edit| {
        const bad = head ++ edit;
        try testing.expectError(error.UnsupportedBody, s.begin(bad, "start"));
        try testing.expectEqual(4, s.diagnostic.?.location.line);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(bad, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    }
    try tests.checkSource(&s, sibling, "start", 43);
    const constructed = helper ++ "init()" ++ consume;
    const init = " } fn init() Source { return .{ .info = null, .count = 5 }; }";
    try tests.checkSource(&s, constructed ++ "return src.count;" ++ init, "start", 47);
    try testing.expectError(error.UnsupportedBody, s.begin(constructed ++ "return src.info.?.n;" ++ init, "start"));
}

test "captured links check nominal identity, const and publication through a neighbour" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Node = struct { next: ?*Node = null };
        \\const Other = struct { next: ?*Other = null };
        \\const Head = struct { first: ?*
    ;
    const body =
        \\ = null };
        \\fn put(h: *Head, n: *Node) void { if (h.first) |p| { n.next = p; } }
        \\export fn start() u8 { var h = Head{}; var n = Node{}; put(&h, &n); return 0; }
    ;
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const Node" ++ body, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\const Node = struct { next: ?*Node = null };
        \\fn store(a: *Node, b: *Node) void { if (a.next) |p| { p.next = b; } }
        \\fn escape(a: *Node) void { var b = Node{}; store(a, &b); }
        \\export fn start() u8 { var a = Node{}; escape(&a); return 0; }
    , "start"));
}

test "a fallible loop can link local neighbours but not publish through a caller's neighbour" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Node = struct { next: ?*Node = null };
        \\fn get(head: *Node) ?*Node { return head.next; }
        \\fn check(ok: bool) !void { if (!ok) return error.Bad; }
    ;
    const caller = types ++ "\n" ++
        \\fn run() !void {
        \\    var head = Node{};
        \\    var nodes: [2]Node = undefined;
        \\    for (&nodes) |*node| {
        \\        node.next = null;
        \\        link(&head, node);
        \\        try check(get(&head) == node);
        \\    }
    ;
    const tail =
        \\}
        \\export fn start() u8 { run() catch return 1; return 42; }
        \\fn link(head: *Node, node: *Node) void {
    ;
    const observe = caller ++ "try check(get(&nodes[0]) == &nodes[1]);" ++ tail;
    const advance = "head.next = node; }";
    const store = "if (head.next) |other| { other.next = node; }";
    const linked = observe ++ store ++ advance;
    const external = types ++ "\n" ++
        \\fn set(head: *Node, node: *Node) void { head.next = node; }
        \\fn run(head: *Node) !void {
        \\    var nodes: [2]Node = undefined;
        \\    for (&nodes) |*node| {
        \\        node.next = null;
        \\        link(head, node);
        \\        try check(node.next == null);
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var neighbour = Node{};
        \\    var head = Node{};
        \\    set(&head, &neighbour);
        \\    run(&head) catch return 1;
        \\    return 42;
        \\}
        \\fn link(head: *Node, node: *Node) void {
    ;
    try tests.checkSource(&s, caller ++ tail ++ advance, "start", 42);
    try tests.checkSource(&s, observe ++ advance, "start", 1);
    try tests.checkSource(&s, linked, "start", 42);
    try tests.checkSource(&s, external ++ "if (head.next) |other| { node.next = null; if (other.next == null) return; } }", "start", 42);
    const escape = external ++ store ++ " }";
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(escape, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, linked, "start", 42);
    try tests.checkSource(&s, observe ++ advance, "start", 1);
}

test "copying a nullable head into a recursive link preserves the pointee type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Node = struct { next: ?*Node };
        \\const Other = struct { next: ?*Other };
        \\const List = struct { first: ?*
    ;
    const body =
        \\ };
        \\fn link(list: *List, node: *Node) void {
        \\    node.next = list.first;
        \\    list.first = node;
        \\}
        \\export fn start() u8 {
        \\    var list = List{ .first = null };
        \\    var node = Node{ .next = null };
        \\    link(&list, &node);
        \\    return 0;
        \\}
    ;
    try s.begin(head ++ "Node" ++ body, "start");
    var cells: [32]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:link", &mem);
    const list = try mem.alloc(8, 8);
    const node = try mem.alloc(8, 8);
    const old = try mem.alloc(8, 8);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    for ([_]u64{ old, 0 }) |first| {
        try mem.store(list, 8, first);
        _ = try graph.execute(&.{ list, node }, &frames, &scratch, .{ .blocks = 16 }, &mem);
        try testing.expectEqual(first, try mem.load(node, 8));
        try testing.expectEqual(node, try mem.load(list, 8));
    }
    try s.generate();
    testing.allocator.free(try s.finish());
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const Node" ++ body, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "Node };" ++
        \\fn publish(list: *List, node: *Node) void { list.first = node; }
        \\fn escape(list: *List) void {
        \\    var node = Node{ .next = null };
        \\    publish(list, &node);
        \\}
        \\export fn start() u8 {
        \\    var list = List{ .first = null };
        \\    escape(&list);
        \\    return 0;
        \\}
    , "start"));
}

test "a recursive link recovers a parent declared in the method's namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Node = struct { next: ?*Node = null };
        \\const Other = struct { next: ?*Other = null };
        \\const Queue = struct {
    ;
    const body =
        \\    pub fn read(head: *Node) u64 {
        \\        const node = head.next orelse return 0;
        \\        const request: *Get = @alignCast(@fieldParentPtr("node", node));
        \\        return request.total;
        \\    }
        \\};
        \\export fn start() u64 { var head = Node{}; return Queue.read(&head); }
    ;
    try s.begin(prefix ++ "const Get = struct { total: u64, node: Node };" ++ body, "start");
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:Queue:read", &mem);
    const Node = struct {
        const Self = @This();
        next: ?*Self = null,
    };
    const Get = struct { total: u64, node: Node };
    const head = try mem.alloc(@sizeOf(Node), @alignOf(Node));
    const get = try mem.alloc(@sizeOf(Get), @alignOf(Get));
    try mem.store(head, 8, get + @offsetOf(Get, "node"));
    try mem.store(get + @offsetOf(Get, "total"), 8, 42);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    try testing.expectEqual(42, try graph.execute(&.{head}, &frames, &scratch, .{ .blocks = 16 }, &mem));
    try s.generate();
    testing.allocator.free(try s.finish());
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const Get = struct { total: u64, node: Other };" ++ body, "start"));
}

test "field parent pointers update the original record and follow layout edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const Child = struct { n: u8 }; const Parent = struct { total: u64, ";
    const body =
        \\tail: u8 };
        \\fn add(c: *Child) void {
        \\    const p: *Parent = @alignCast(@fieldParentPtr("child", c));
        \\    p.tail += c.n;
        \\}
        \\export fn start() u8 {
        \\    var p = Parent{ .total = 100, .pad = 7, .child = .{ .n = 13 }, .tail = 26 };
        \\    add(&p.child);
        \\    return p.tail + @offsetOf(Parent, "child");
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "pad: u8, child: Child, " ++ body, "start", 48);
    try tests.checkSource(&s, prefix ++ "child: Child, pad: u8, " ++ body, "start", 47);
}

test "a mutable pointer supplies the parent type to its initializer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Child = struct { n: u32 };
        \\const Parent = struct { pad: u32, child: Child };
        \\fn add(c: *Child, next: *Parent) u32 {
        \\    var p: *Parent = @fieldParentPtr("child", c);
        \\    const first = p.pad;
        \\    p = next;
        \\    return first + p.pad;
        \\}
        \\export fn start() u32 {
        \\    var a = Parent{ .pad = 23, .child = .{ .n = 5 } };
        \\    var b = Parent{ .pad = 19, .child = .{ .n = 2 } };
        \\    return add(&a.child, &b);
        \\}
    , "start", 42);
}

test "callbacks distinguish identically named fields of parents declared in different files" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const other = @import("other.zig");
        \\const Leaf = other.Leaf;
        \\const Box = struct { ptr: *usize, child: Leaf };
        \\var global: usize = 7;
        \\fn dispatch(c: *Leaf, cb: *const fn (*Leaf) void) void { cb(c); }
        \\fn child(b: *Box) *Leaf { return &b.child; }
        \\export fn start() usize {
        \\    var counter = other.Counter{ .count = &global, .child = .{ .n = 0 } };
        \\    dispatch(&counter.child, other.save);
        \\    var n: usize = 35;
        \\    var box = Box{ .ptr = &n, .child = .{ .n = 0 } };
        \\    dispatch(child(&box), visit);
        \\    if (other.saved != @intFromPtr(&global)) return 0;
        \\    return global + box.child.n;
        \\}
        \\fn visit(c: *Leaf) void {
        \\    const b: *Box = @alignCast(@fieldParentPtr("child", c));
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "c.n = b.ptr.*; }" },
        .{ .path = "other.zig", .bytes =
        \\pub const Leaf = struct { n: usize };
        \\pub const Counter = struct { count: *usize, child: Leaf };
        \\pub var saved: usize = 0;
        \\pub fn save(c: *Leaf) void {
        \\    const counter: *Counter = @alignCast(@fieldParentPtr("child", c));
        \\    saved = @intFromPtr(counter.count);
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "other.saved = @intFromPtr(b.ptr); }";
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "a callback can publish a projected slice through its parent's erased destination" {
    const head =
        \\const View = struct { bytes: []u8 };
        \\const Parent = struct { dest: *anyopaque, interface: View };
        \\fn save(v: *View) void {
        \\    const p: *Parent = @alignCast(@fieldParentPtr("interface", v));
        \\    const out: *View = @ptrCast(@alignCast(p.dest));
        \\    out.bytes = v.bytes;
        \\}
        \\fn dispatch(v: *View, cb: *const fn (*View) void) void { cb(v); }
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 1, 2 };
        \\    var out = View{ .bytes = &buf };
        \\    var bytes = [_]u8{ 7, 42 };
        \\    lend(&out, &bytes);
        \\    bytes[1] = 35;
        \\    return out.bytes[1];
        \\}
        \\fn lend(dest: *anyopaque, input: []u8) void {
    ;
    const tail =
        \\    var p = Parent{ .dest = dest, .interface = .{ .bytes = bytes } };
        \\    dispatch(&p.interface, save);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "const bytes = input;" ++ tail, "start", 35);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "_ = input; var local = [_]u8{ 7, 42 }; const bytes = &local;" ++ tail, "start"));
}

test "owner recovery forwards the child to a second callback across body edits" {
    const head =
        \\const View = struct { bytes: []u8 };
        \\const Parent = struct { dest: *anyopaque, interface: View };
        \\fn visit(v: *View) void {
        \\    const p: *Parent = @alignCast(@fieldParentPtr("interface", v));
        \\    forward(p.dest, v.bytes, copy);
        \\}
        \\fn forward(d: *anyopaque, b: []u8, cb: *const fn (*anyopaque, []u8) void) void { cb(d, b); }
        \\fn dispatch(v: *View, cb: *const fn (*View) void) void { cb(v); }
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 1, 2 };
        \\    var out = View{ .bytes = &buf };
        \\    var bytes = [_]u8{ 7, 42 };
        \\    lend(&out, &bytes);
        \\    bytes[1] = 35;
        \\    return out.bytes[1];
        \\}
        \\fn lend(dest: *anyopaque, input: []u8) void {
    ;
    const tail =
        \\    var p = Parent{ .dest = dest, .interface = .{ .bytes = bytes } };
        \\    dispatch(&p.interface, visit);
        \\}
        \\fn copy(d: *anyopaque, b: []u8) void {
        \\    const out: *View = @ptrCast(@alignCast(d));
    ;
    const caller = head ++ "const bytes = input;" ++ tail;
    const local = head ++ "_ = input; var buf = [_]u8{7,42}; const bytes = &buf;" ++ tail;
    const consume = "out.bytes[1] = b[1]; }";
    const publish = "out.bytes = b; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, caller ++ consume, "start", 42);
    try tests.checkSource(&s, caller ++ publish, "start", 35);
    try testing.expectError(error.UnsupportedBody, s.begin(local ++ publish, "start"));
    try tests.checkSource(&s, caller ++ consume, "start", 42);
    try tests.checkSource(&s, local ++ consume, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(local ++ publish, "start"));
    try tests.checkSource(&s, local ++ consume, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(local ++ "out.bytes[1] = @truncate(@intFromPtr(b[1..].ptr)); }", "start"));
    try tests.checkSource(&s, local ++ consume, "start", 42);
}

test "field parent pointers use an imported parent's storage without constructing it" {
    const prefix =
        \\const Child = @import("child.zig");
        \\const Parent = @import("parent.zig");
        \\const Ops = struct { read: *const fn (*Child) u64 = read };
        \\export fn start() u8 { const ops = Ops{}; _ = ops; return 0; }
        \\fn read(c: *Child) u64 {
    ;
    const tail = "const p: *Parent = @alignCast(@fieldParentPtr(\"child\", c)); p.child.n += 3; return p.total; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = prefix ++ tail },
        .{ .path = "parent.zig", .bytes = "total: u64 = 0, child: @import(\"child.zig\")," },
        .{ .path = "child.zig", .bytes = "n: u32," },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.beginFiles(&files, "start");
    const Parent = struct { total: u64, child: struct { n: u32 } };
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:read", &mem);
    const ptr = try mem.alloc(@sizeOf(Parent), @alignOf(Parent));
    try mem.store(ptr + @offsetOf(Parent, "total"), 8, 42);
    const child = ptr + @offsetOf(Parent, "child");
    try mem.store(child, 4, 14);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    try testing.expectEqual(42, try graph.execute(&.{child}, &frames, &scratch, .{ .blocks = 16 }, &mem));
    try testing.expectEqual(17, try mem.load(child, 4));
    try s.generate();
    testing.allocator.free(try s.finish());
    files[0].bytes = prefix ++ "const p: *const Parent = @alignCast(@fieldParentPtr(\"child\", c)); p.child.n += 3; return p.total; }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = prefix ++ "const p: *Parent = @fieldParentPtr(\"child\", c); return p.total; }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "an imported parent projection can consume local slices but cannot retain them across edits" {
    const child =
        \\const Child = @This();
        \\view: []const u8,
        \\count: u8,
        \\pub fn use(c: *Child, parts: []const []const u8) void {
    ;
    const consume = child ++ "c.count += parts[0][0]; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Child = @import("child.zig");
        \\const Parent = @import("parent.zig");
        \\const Ops = struct { read: *const fn (*Child) u8 = read };
        \\export fn start() u8 { const ops = Ops{}; _ = ops; return 0; }
        \\fn read(c: *Child) u8 {
        \\    const p: *Parent = @alignCast(@fieldParentPtr("child", c));
        \\    var bytes = [_]u8{39};
        \\    const parts = [_][]const u8{&bytes};
        \\    p.child.use(&parts);
        \\    return c.count;
        \\}
        },
        // The default keeps Parent layout-only, so the child has no binding to mark.
        .{ .path = "parent.zig", .bytes = "total: u64 = 0, child: @import(\"child.zig\")," },
        .{ .path = "child.zig", .bytes = consume },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.beginFiles(&files, "start");
    const Parent = struct { total: u64, child: struct { view: []const u8, count: u8 } };
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:read", &mem);
    const ptr = try mem.alloc(@sizeOf(Parent), @alignOf(Parent));
    const addr = ptr + @offsetOf(Parent, "child");
    try mem.store(addr + @offsetOf(@FieldType(Parent, "child"), "count"), 1, 3);
    var frames: [4]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    try testing.expectEqual(42, try graph.execute(&.{addr}, &frames, &scratch, .{ .blocks = 32 }, &mem));
    try s.generate();
    testing.allocator.free(try s.finish());
    files[2].bytes = child ++ "c.view = parts[0]; }";
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
    files[2].bytes = child ++ "save(c, parts[0]); } fn save(c: *Child, x: []const u8) void { c.view = x; }";
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "an imported child cannot publish local bytes through an extern or global pointer" {
    const prefix =
        \\const Sink = @import("sink.zig");
        \\const Child = @import("child.zig");
        \\export fn start() u8 {
        \\    var out = Sink{ .n = 9, .saved = .{ .bytes = "" } };
        \\    relay(&out);
        \\    return out.n;
        \\}
        \\fn relay(out: *Sink) void {
        \\    var bytes = [_]u8{ 31, 42 };
        \\    const src = Child{ .bytes = &bytes };
        \\    consume(out, &src);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = prefix ++
            \\extern fn publish(p: *const u8) void;
            \\fn consume(out: *Sink, src: *const Child) void { publish(&src.bytes[0]); out.n = 4; }
        },
        .{ .path = "child.zig", .bytes = "bytes: []const u8," },
        .{ .path = "sink.zig", .bytes = "n: u8, saved: @import(\"child.zig\")," },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
    files[0].bytes = prefix ++
        \\extern fn publish(p: *const u8) void;
        \\fn forward(p: *const u8) void { publish(p); }
        \\fn consume(out: *Sink, src: *const Child) void { forward(&src.bytes[0]); out.n = 4; }
    ;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
    files[0].bytes = prefix ++
        \\var saved: ?*const u8 = null;
        \\fn consume(out: *Sink, src: *const Child) void { saved = &src.bytes[0]; out.n = src.bytes[1]; }
    ;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "scalar field parent pointers follow layout edits without gaining access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const P = struct { total: u32, ";
    const body =
        \\};
        \\fn add(c: *u8) void {
        \\    const p: *P = @alignCast(@fieldParentPtr("child", c));
        \\    p.tag += c.*;
        \\}
        \\export fn start() u8 {
        \\    var p = P{ .total = 1, .tag = 7, .child = 13 };
        \\    add(&p.child);
        \\    return p.tag + @offsetOf(P, "child");
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "tag: u8, child: u8" ++ body, "start", 25);
    try tests.checkSource(&s, prefix ++ "child: u8, tag: u8" ++ body, "start", 24);
    const read = "const P = struct { tag: u8, child: i8 }; export fn start() u8 { const x = P{ .tag = 7, .child = -1 }; const c = &x.child; const p: ";
    try tests.checkSource(&s, read ++ "*const P = @fieldParentPtr(\"child\", c); return p.tag; }", "start", 7);
    try testing.expectError(error.TypeMismatch, s.begin(read ++ "*P = @fieldParentPtr(\"child\", c); return p.tag; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(read ++ "*const P = @fieldParentPtr(\"tag\", c); return p.tag; }", "start"));
}

test "extern field pointer slots retain alignment and follow nested defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const P = extern struct { wide: u32, c: extern struct { n: u8 } = .{ .n = ";
    const body =
        \\ }, z: u0 = 0, other: u8 };
        \\export fn start() u8 {
        \\    const x = P{ .wide = 101, .other = 11 };
        \\    var child: @TypeOf(&x.c) = undefined;
        \\    child = &x.c;
        \\    var p: *const P = undefined;
        \\    p = @fieldParentPtr("c", child);
        \\    return p.c.n + p.other + @offsetOf(P, "other");
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "37" ++ body, "start", 53);
    try tests.checkSource(&s, prefix ++ "21" ++ body, "start", 37);
}

test "field pointers retain sibling slice borrows through calls and later writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\const P = struct { buf: []const u8, c: usize };
        \\export fn start() u8 { return bad()[0]; }
        \\fn bad() []const u8 {
        \\    var a = [_]u8{ 11, 13 };
        \\    var x = P{ .buf = "ok", .c = 3 };
        \\    const p: *const P = @fieldParentPtr("c", &x.c);
        \\    x.buf = &a;
        \\    return p.buf;
        \\}
    , "start"));
    const prefix =
        \\const C = struct { n: usize };
        \\const P = struct { buf: []const u8, c: C };
        \\fn view(c: *const C) []const u8 {
        \\    const p: *const P = @fieldParentPtr("c", c);
        \\    return p.buf;
        \\}
        \\export fn start() u8 { return bad()[0]; }
        \\fn bad() []const u8 {
        \\    var a = [_]u8{ 11, 13 };
    ;
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++
        \\    const x = P{ .buf = &a, .c = .{ .n = 3 } };
        \\    return view(&x.c);
        \\}
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++
        \\    var x = P{ .buf = "ok", .c = .{ .n = 3 } };
        \\    const p: *const P = @fieldParentPtr("c", &x.c);
        \\    x.buf = &a;
        \\    return p.buf;
        \\}
    , "start"));
}

test "tuple and anonymous field addresses retain the owning allocation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u32 {
        \\    var x: u32 = 19;
        \\    _ = &x;
        \\    const t = .{ x, x };
        \\    const a = .{ .small = @as(u8, @intCast(x)), .wide = x };
        \\    const p: @TypeOf(&t) = @fieldParentPtr("1", &t[1]);
        \\    const q: @TypeOf(&a) = @alignCast(@fieldParentPtr("small", &a.small));
        \\    if (p != &t or q != &a) return 0;
        \\    if (@intFromPtr(&t[1]) - @intFromPtr(&t) != 4) return 1;
        \\    if (@intFromPtr(&a.small) - @intFromPtr(&a) != 4) return 2;
        \\    return p[1] + q.wide;
        \\}
    , "start", 38);
}

test "anonymous parent uses the field allocation rather than the type example" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u32 {
        \\    var n: u32 = 11;
        \\    _ = &n;
        \\    var a = .{ .x = n, .y = n };
        \\    var b = .{ .x = n, .y = n };
        \\    const f = &b.y;
        \\    const p: @TypeOf(&a) = @fieldParentPtr("y", f);
        \\    p.x = 23;
        \\    f.* = 7;
        \\    return a.x + b.x + p.y;
        \\}
    , "start", 41);
}

test "tuple aliases, zero-bit offsets and underaligned field types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u32 {
        \\    const T = struct { u8, u32, void, u0 };
        \\    var t: T align(2) = .{ 1, 2, {}, 0 };
        \\    if (@TypeOf(&t[0]) != *u8 or @TypeOf(&t[1]) != *align(2) u32) return 0;
        \\    const f = &t[1];
        \\    const p: *align(2) T = @fieldParentPtr("1", f);
        \\    const q: @TypeOf(&t) = @alignCast(@fieldParentPtr("2", &t[2]));
        \\    const r: @TypeOf(&t) = @alignCast(@fieldParentPtr("3", &t[3]));
        \\    if (r != q) return 2;
        \\    if (@intFromPtr(&t[3]) != @intFromPtr(&t) or q != &t) return 1;
        \\    p[1] = 21;
        \\    f.* += 3;
        \\    return t[1] + q[1];
        \\}
    , "start", 48);
}

test "tuple parent cannot strengthen a borrow without a checked cast" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() u32 {
        \\    const T = struct { u32, u8, u8 };
        \\    const t: T = .{ 19, 2, 3 };
        \\    return read(&t[1]);
        \\}
        \\fn read(f: *const u8) u32 {
        \\    const T = struct { u32, u8, u8 };
        \\    const p:
    ;
    const body = " return p[0]; }";
    try tests.checkSource(&s, prefix ++ "*const T = @alignCast(@fieldParentPtr(\"2\", f));" ++ body, "start", error.ReachedUnreachable);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "*const T = @fieldParentPtr(\"1\", f);" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "*T = @alignCast(@fieldParentPtr(\"1\", f));" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "*const T = @alignCast(@fieldParentPtr(\"1\", f)); p[0] = 7;" ++ body, "start"));
}

test "field parent alignment is checked after subtracting the offset" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const C = struct { n: u8 };
        \\const P = struct { wide: u64, a: C, b: C };
        \\fn read(c: *const C) u8 {
        \\    const p: *const P =
    ;
    const body =
        \\    return p.a.n;
        \\}
        \\export fn start() u8 {
        \\    const p = P{ .wide = 0, .a = .{ .n = 3 }, .b = .{ .n = 17 } };
        \\    return read(&p.a);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "@alignCast(@fieldParentPtr(\"b\", c));" ++ body, "start", error.ReachedUnreachable);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@fieldParentPtr(\"a\", c);" ++ body, "start"));
}

test "a nested method recovers its parent from a layout-only child" {
    const source =
        \\const Io = struct { const Group = struct { n: usize }; };
        \\const Group = struct { ptr: *Io.Group };
        \\const List = struct { const Node = struct { next: ?*Node }; };
        \\const Child = struct { node: List.Node, cb: *const fn (*Child) void };
        \\const Outer = struct {
        \\    const Parent = struct {
        \\        tag: usize,
        \\        group: *Io.Group,
        \\        child: Child,
        \\        fn read(c: *const Child) usize {
        \\            const parent: *const Parent = @fieldParentPtr("child", c);
        \\            const g: Group = .{ .ptr = parent.group };
        \\            return parent.tag + @intFromPtr(g.ptr);
        \\        }
        \\    };
        \\};
        \\const Ops = struct { read: *const fn (*const Child) usize };
        \\export fn start() u8 { const ops = Ops{ .read = Outer.Parent.read }; _ = ops; return 0; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "start");
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:Outer:Parent:read", &mem);
    const ptr = try mem.alloc(32, 8);
    const group = try mem.alloc(8, 8);
    try mem.store(ptr, 8, 31);
    try mem.store(ptr + 8, 8, group);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    try testing.expectEqual(group + 31, try graph.execute(&.{ptr + 16}, &frames, &scratch, .{ .blocks = 16 }, &mem));
}

test "an indirect call borrows byte views of one recovered parent across method edits" {
    const head =
        \\const Child = struct { n: usize };
        \\const Parent = struct {
        \\    child: Child,
        \\    link: ?*Child,
        \\    run: *const fn (*const anyopaque, *anyopaque) void,
        \\    pos: usize,
        \\    bytes: [2]u8,
        \\    fn input(p: *Parent) [*]u8 {
    ;
    const tail =
        \\    }
        \\    fn output(p: *Parent) [*]u8 {
        \\        const base: [*]u8 = @ptrCast(p);
        \\        return base[p.child.n..];
        \\    }
        \\};
        \\fn apply(c: *Child) void {
        \\    const p: *Parent = @fieldParentPtr("child", c);
        \\    p.run(p.input(), p.output());
        \\}
        \\fn copy(src: *const anyopaque, dst: *anyopaque) void {
        \\    const a: *const u8 = @ptrCast(src);
        \\    const b: *u8 = @ptrCast(dst);
        \\    b.* = a.* + 7;
        \\}
        \\export fn start() u8 {
        \\    const pos = @offsetOf(Parent, "bytes");
        \\    var p = Parent{ .child = .{ .n = pos + 1 }, .pos = pos, .link = null, .run = copy, .bytes = .{ 35, 1 } };
        \\    apply(&p.child);
        \\    return p.bytes[1];
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const view = "const base: [*]u8 = @ptrCast(p); return base[p.pos..];";
    try tests.checkSource(&s, head ++ view ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "return @ptrFromInt(p.pos);" ++ tail, "start"));
    try tests.checkSource(&s, head ++ view ++ tail, "start", 42);
}

test "a recovered parent calls a stored function without passing itself" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Child = struct { n: u8 };
        \\const Outer = struct {
        \\    const Parent = struct {
        \\        tag: usize,
        \\        run: *const fn (u8) u8,
        \\        child: Child,
        \\        fn read(c: *const Child) u8 {
        \\            const parent: *const Parent = @alignCast(@fieldParentPtr("child", c));
        \\            return parent.run(c.n);
        \\        }
        \\    };
        \\};
        \\fn inc(n: u8) u8 { return n + 2; }
        \\export fn start() u8 {
        \\    const p = Outer.Parent{ .tag = 31, .child = .{ .n = 3 }, .run = inc };
        \\    return Outer.Parent.read(&p.child);
        \\}
    , "start", 5);
}

test "field parent pointers check field identity and cannot gain write access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const C = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\const P = struct { tag: u8, child: C, other: Other };
        \\fn get(p: *const P) u8 { return p.tag; }
        \\fn read(c: *const C) u8 {
        \\    const p:
    ;
    const body =
        \\    return get(p);
        \\}
        \\export fn start() u8 {
        \\    const p = P{ .tag = 31, .child = .{ .n = 3 }, .other = .{ .n = 17 } };
        \\    return read(&p.child);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "*const P = @fieldParentPtr(\"child\", c);" ++ body, "start", 31);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "*P = @fieldParentPtr(\"child\", c);" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "*const P = @fieldParentPtr(\"other\", c);" ++ body, "start"));
    try testing.expectError(error.MissingMember, s.begin(prefix ++ "*const P = @fieldParentPtr(\"absent\", c);" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "*const P = @fieldParentPtr(\"child\", c); p.tag = 1;" ++ body, "start"));
}

test "record literal addresses keep independent read-only snapshots" {
    const head =
        \\const S = struct { x: u8 };
        \\fn read(p: *const S) u8 { return p.x; }
        \\fn write(p: *S) void { p.x = 1; }
        \\export fn start() u8 {
        \\    var n: u8 = 7;
        \\    const p = &S{ .x = n };
        \\    n += 3;
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++
        \\    if (!@typeInfo(@TypeOf(p)).pointer.attrs.@"const") return 0;
        \\    const copy = p.*;
        \\    const q: *const S = &.{ .x = n };
        \\    return copy.x + read(p) + read(&S{ .x = n }) + q.x + (&S{ .x = 2 }).x;
        \\}
    , "start", 36);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "p.x = n; return p.x; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "write(p); return p.x; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "write(&.{ .x = n }); return p.x; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const T = struct { x: u8 }; return p.x + read(&T{ .x = n }); }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\const S = struct { x: u8 };
        \\fn leak(n: u8) *const u8 { const p = &S{ .x = n }; return &p.x; }
        \\export fn start() u8 { return leak(4).*; }
    , "start"));
}

test "a contextual call result is an addressable read-only temporary" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Ctx = struct {
        \\    n: u8,
        \\    fn current(n: u8) Ctx { return .{ .n = n }; }
        \\};
        \\fn read(p: *const Ctx) u8 { return p.n; }
        \\fn write(p: *Ctx) u8 { p.n = 7; return p.n; }
        \\fn retain(p: *const Ctx) ?*const Ctx { return p; }
    ;
    try tests.checkSource(&s, head ++ "export fn start() u8 { return read(&.current(8)) * 5 + read(&.current(2)); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "export fn start() u8 { return write(&.current(8)); }", "start"));
    try testing.expectError(error.UnsupportedBody, s.compile(head ++
        \\fn escape() ?*const Ctx { return retain(&.current(8)); }
        \\export fn start() u8 { return read(escape().?); }
    , "start"));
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

test "record field arguments alias their owner across layout edits" {
    const prefix =
        \\const W = @import("W.zig");
        \\fn touch(view: *const W, dst: *W) u8 { dst.x += 3; return view.x; }
    ;
    const root = prefix ++
        \\export fn start() u8 {
        \\    var d: W.D = .init();
        \\    const n = touch(&d.w, &d.w);
        \\    return n + d.w.x + d.pad;
        \\}
    ;
    const head = "const W = @This(); x: u8, pub const D = struct { ";
    const tail = "pub fn init() D { return .{ .pad = 5, .w = .{ .x = 17 } }; } };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "W.zig", .bytes = head ++ "pad: u8, w: W, " ++ tail },
        .{ .path = "Other.zig", .bytes = "x: u8," },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 45);
    files[1].bytes = head ++ "w: W, pad: u8, " ++ tail;
    try tests.checkFiles(&s, &files, "start", 45);
    files[0].bytes = prefix ++
        \\fn bad(d: *const W.D) u8 { return touch(&d.w, &d.w); }
        \\export fn start() u8 { const d: W.D = .init(); return bad(&d); }
    ;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = prefix ++
        \\fn read(w: *const @import("Other.zig")) u8 { return w.x; }
        \\export fn start() u8 { const d: W.D = .init(); return read(&d.w); }
    ;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes =
        \\const W = @This();
        \\path: ?[]u8 = null,
        \\pub const D = struct { w: W, pub fn init() D { return .{ .w = .{} }; } };
    ;
    files[0].bytes =
        \\const W = @import("W.zig");
        \\fn set(w: *W, x: []u8) void { w.path = x; }
        \\fn get(w: *const W) ?[]u8 { return w.path; }
        \\fn leak() ?[]u8 {
        \\    var buf = [_]u8{ 2, 3 };
        \\    var d: W.D = .init();
        \\    set(&d.w, &buf);
        \\    return get(&d.w);
        \\}
        \\export fn start() u8 { return leak().?[0]; }
    ;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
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

test "switch stores only the logical bytes of a multiword integer in either order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Order = enum { little, big };
        \\fn put(p: *[20]u8, x: u160, order: Order) void {
        \\    p.* = switch (order) { .little => @bitCast(x), .big => @bitCast(@byteSwap(x)) };
        \\}
        \\export fn start() u8 {
        \\    var buf: [24]u8 = @splat(42);
        \\    const x = 0x0102030405060708090a0b0c0d0e0f1011121314;
        \\    put(buf[0..20], x, .little);
        \\    if (buf[0] != 20 or buf[8] != 12 or buf[19] != 1) return 1;
        \\    put(buf[0..20], x, .big);
        \\    if (buf[0] != 1 or buf[8] != 9 or buf[19] != 20) return 2;
        \\    return buf[20];
        \\}
    , "start", 42);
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

test "loop writes check the enclosing destination of nested record initializers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Node = struct { next: u32 };
        \\const Entry = struct { node: Node, result: u32 };
    ;
    try tests.checkSource(&s, types ++
        \\fn fill(p: *Entry, n: u32) void {
        \\    var i: u32 = 0;
        \\    while (i < n) : (i += 1) {
        \\        p.* = .{ .node = .{ .next = i + 2 }, .result = 37 };
        \\    }
        \\}
        \\export fn start() u32 {
        \\    var out: Entry = undefined;
        \\    fill(&out, 4);
        \\    return out.node.next + out.result;
        \\}
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(types ++
        \\export fn start() u32 {
        \\    var a = [_]Entry{ .{ .node = .{ .next = 1 }, .result = 3 }, .{ .node = .{ .next = 2 }, .result = 5 } };
        \\    const p = &a[1];
        \\    var sum: u32 = 0;
        \\    for (a) |item| {
        \\        sum += item.result;
        \\        p.* = .{ .node = .{ .next = 0 }, .result = 9 };
        \\    }
        \\    return sum;
        \\}
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(types ++
        \\export fn start() u32 {
        \\    var a = [_]Node{ .{ .next = 3 }, .{ .next = 5 } };
        \\    var sum: u32 = 0;
        \\    for (a) |item| {
        \\        sum += item.next;
        \\        a = .{ .{ .next = 7 }, .{ .next = 9 } };
        \\    }
        \\    return sum;
        \\}
    , "start"));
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

test "integer field addresses preserve storage, access and lifetime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const S = struct { guard: u8, n: u8 };
        \\fn put(p: *u8) void { p.* = 7; }
        \\fn read(p: *const u8) u8 { return p.*; }
    ;
    try tests.checkSource(&s, prefix ++
        \\export fn start() u8 {
        \\    var s = S{ .guard = 11, .n = 3 };
        \\    const old = s;
        \\    put(&s.n);
        \\    const p = &s.n;
        \\    return s.guard + 2 * read(p) + read(&old.n);
        \\}
    , "start", 28);
    const immutable = "export fn start() u8 { const s = S{ .guard = 11, .n = 3 }; ";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ immutable ++ "put(&s.n); return s.n; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "fn wrong(p: *const i8) void { _ = p; }" ++ immutable ++ "wrong(&s.n); return s.n; }", "start"));
    const nested = prefix ++
        \\const Box = struct { s: S };
        \\fn pass(p: *u8) ?*u8 { return p; }
    ;
    try tests.checkSource(&s, nested ++
        \\fn view(b: *Box) ?*u8 { return pass(&b.s.n); }
        \\export fn start() u8 {
        \\    var b = Box{ .s = .{ .guard = 11, .n = 3 } };
        \\    view(&b).?.* = 19;
        \\    return b.s.n;
        \\}
    , "start", 19);
    try testing.expectError(error.UnsupportedBody, s.begin(nested ++
        \\fn leak() ?*u8 { var b = Box{ .s = .{ .guard = 11, .n = 3 } }; return pass(&b.s.n); }
        \\export fn start() u8 { return @intFromBool(leak() != null); }
    , "start"));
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

test "read-only tuple fields retain their owner through scalar calls and C peers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn id(p: *const bool) *const bool { return p; }
        \\fn read(p: anytype) u8 { return p.*; }
        \\fn choose(flag: bool, n: u8, other: [*c]u8) u8 {
        \\    const t = .{ flag, n };
        \\    const p = id(&t[0]);
        \\    const owner: @TypeOf(&t) = @fieldParentPtr("0", p);
        \\    if (owner != &t) return 0;
        \\    const q = if (p.*) &owner[1] else other;
        \\    if (@TypeOf(q) != [*c]const u8) return 1;
        \\    return read(@as(*const u8, q));
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 20;
        \\    return 2 * choose(true, 11, &x) + choose(false, 11, &x);
        \\}
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn id(p: *const u8) [*c]const u8 { return p; }
        \\fn leak(n: u8) [*c]const u8 { return id(&n); }
        \\export fn start() u8 { return leak(42)[0]; }
    , "start"));
}

test "by-value parameter addresses are stable private copies" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: *const f32) f32 { return p.*; }
        \\fn check(x: f32, y: f32, flag: bool, original: *u8, n: u8) u8 {
        \\    const p = &x;
        \\    const b = &flag;
        \\    const copy = &n;
        \\    if (b.*) {
        \\        if (p != &x or p == &y or original == copy) return 1;
        \\        original.* = 9;
        \\    }
        \\    if (read(p) != 12.34 or p.* != x) return 2;
        \\    return copy.* + original.*;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 33;
        \\    return check(12.34, 12.34, true, &n, n);
        \\}
    , "start", 42);
}

test "a borrowed pointer can return through a call but a parameter address cannot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const id = "fn id(p: *const f64) *const f64 { return p; }";
    try tests.checkSource(&s, id ++
        \\fn use(x: f64, original: *f64) u8 {
        \\    const copy: *const f64 = &x;
        \\    const alias = id(original);
        \\    original.* = 0.75;
        \\    if (alias.* != 0.75) return 1;
        \\    if (id(copy) == original or id(&x).* != 0.25) return 0;
        \\    return 42;
        \\}
        \\export fn start() u8 { var n: f64 = 0.25; return use(n, &n); }
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn leak(n: f64) *const f64 { return &n; }
        \\export fn start() u8 { _ = leak(42); return 0; }
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(id ++
        \\fn leak(n: f64) *const f64 { return id(&n); }
        \\export fn start() u8 { _ = leak(42); return 0; }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn write(x: f64) void { const p = &x; p.* = 5; }
        \\export fn start() u8 { write(3); return 0; }
    , "start"));
}

test "private pointers cannot write through const or escape a frame" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body = "export fn start() u8 { var x: u8 = 3; f(&x); return x; }";
    try testing.expectError(error.TypeMismatch, s.begin("fn f(p: *const u8) void { p.* = 9; }" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("fn f(p: *u8) void { const view: *const u8 = p; view.* += 1; }" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("fn f(p: *const u8) void { g(p); } fn g(p: *u8) void { p.* = 9; }" ++ body, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin("fn f() *u8 { var x: u8 = 1; const ptr = &x; return ptr; } export fn start() u8 { return f().*; }", "start"));
}

test "discarding an expired pointer runs the call without making its result observable" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var count: u8 = 1;
        \\fn f() *u8 {
        \\    var x: u8 = 42;
        \\    const ptr = &x;
        \\    count = count * 2 + 1;
        \\    return ptr;
        \\}
        \\fn discard() void { _ = f(); }
    ;
    const valid = prefix ++ "export fn start() u8 { discard(); const p = f(); _ = p; return count; }";
    try tests.checkSource(&s, valid, "start", 7);
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "export fn start() u8 { discard(); return f().*; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "export fn start() u8 { const p = f(); discard(); return @truncate(@intFromPtr(p)); }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "fn escape() *u8 { return f(); } export fn start() u8 { _ = escape(); return 0; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn f() *u8 {
        \\    const S = struct { var saved: *u8 = undefined; };
        \\    var x: u8 = 42;
        \\    const ptr = &x;
        \\    S.saved = ptr;
        \\    return ptr;
        \\}
        \\export fn start() u8 { _ = f(); return 0; }
    , "start"));
    try testing.expectError(error.Lowering, s.begin("fn f() *u8 { var x: u8 = 1; return &x; } export fn start() u8 { _ = f(); return 0; }", "start"));
    try tests.checkSource(&s, valid, "start", 7);
    const undef = "fn f() *u8 { return undefined; } export fn start() u8 { const p = f(); ";
    try tests.checkSource(&s, undef ++ "_ = p; return 3; }", "start", 3);
    try testing.expectError(error.UnsupportedExpression, s.begin(undef ++ "return p.*; }", "start"));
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

test "extern function coercion checks the nullable result and keeps its C calling convention" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn probe() u32 {
        \\    const S = struct { export fn supply() [*c]u32 { return null; } };
        \\    _ = S;
        \\    const f = @as(fn () callconv(.c) ?*u32, supply);
        \\    const p = f() orelse return 71;
        \\    return p.*;
        \\}
    ;
    const image = try s.compile("extern fn supply() [*c]u32;" ++ body, "probe");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 71 });
    inline for (.{ "[*c]u16", "[*c]const u32" }) |result| {
        try testing.expectError(error.TypeMismatch, s.begin("extern fn supply() " ++ result ++ ";" ++ body, "probe"));
    }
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

test "extern signature edits recheck pointer access and integer representation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller = "export fn read(p: *const u64) u64 { return f(p); }";
    inline for (.{ "*const u64", "*const usize" }) |ty| {
        _ = try s.request("root.zig", null);
        try testing.expectEqual(null, try s.supply("extern fn f(" ++ ty ++ ") u64;" ++ caller));
        try s.generate();
        testing.allocator.free(try s.finish());
    }
    inline for (.{ "*u64", "*const i64", "*const u32" }) |ty| {
        _ = try s.request("root.zig", null);
        try testing.expectError(error.TypeMismatch, s.supply("extern fn f(" ++ ty ++ ") u64;" ++ caller));
    }
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedExpression, s.supply("extern fn f(u64) u64;" ++ caller));
}

test "ordinary Zig signatures validate noalias on each marked parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn copy(noalias path: [*:0]const u8, noalias buf: [*]u8, ";
    const body =
        \\len: usize) usize {
        \\    if (len != 0) buf[0] = path[0];
        \\    return len;
        \\}
        \\export fn start() usize {
        \\    var buf: [2]u8 = undefined;
        \\    return copy("a", &buf, buf.len);
        \\}
    ;
    try testing.expectError(error.UnsupportedSignature, s.begin(head ++ "noalias " ++ body, "start"));
    try s.begin(head ++ body, "start");
}

test "C signatures preserve C record pointers and validate noalias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const record = "const R = extern struct { x: u8 };";
    try tests.checkSource(&s, record ++
        \\const Api = struct {
        \\    export fn relay(_: u8, noalias p: [*c]R) [*c]R { return p; }
        \\};
        \\export fn start() u8 { return @intCast(@intFromPtr(Api.relay(7, 24))); }
    , "start", 24);
    const start = "export fn start() u8 { return 0; }";
    try testing.expectError(error.UnsupportedSignature, s.begin(record ++ "export fn f(noalias a: u8, p: [*c]R) [*c]R { _ = a; return p; }" ++ start, "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin("const R = struct { x: u8 }; export fn f(_: [*c]R) u8 { return 0; }" ++ start, "start"));
}

test "C signatures reject single pointer results, non-ABI borrows and aggregate conventions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const start = "export fn start() u8 { return 0; }";
    const record = "const R = extern struct { x: u8, y: u8 };";
    try tests.checkSource(&s, record ++ "export fn f(_: *R) u8 { return 0; }" ++ start, "start", 0);
    inline for (.{ "*R", "[*c]R" }) |ty| {
        try testing.expectError(error.UnsupportedSignature, s.begin("const R = struct { x: u8 }; extern fn f(" ++ ty ++ ") u8; export fn start() u8 { return f(); }", "start"));
    }
    try testing.expectError(error.UnsupportedSignature, s.begin("extern fn f([*]u8) u8; export fn start() u8 { return f(); }", "start"));
    inline for (.{ "[]const u8", "R", "*bool", "**u8", "[*]bool", "[*c]volatile u8", "*volatile R", "*allowzero u8", "*align(1) u32" }) |ty| {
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

test "an intrusive list lends each recovered parent without publishing it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Node = struct { next: ?*Node };
        \\const List = struct { first: ?*Node };
        \\var saved: usize = 0;
        \\const Item = struct {
        \\    context: *anyopaque,
        \\    bytes: []const u8,
        \\    node: Node,
        \\    fn visit(item: *Item) void {
    ;
    const tail =
        \\    }
        \\};
        \\fn walk(list: *List) void {
        \\    var next = list.first;
        \\    while (next) |node| {
        \\        const item: *Item = @alignCast(@fieldParentPtr("node", node));
        \\        next = node.next;
        \\        item.visit();
        \\    }
        \\}
        \\export fn start() usize {
        \\    var context: usize = 0;
        \\    var b: Item = .{ .context = &context, .bytes = "2", .node = .{ .next = null } };
        \\    var a: Item = .{ .context = &context, .bytes = "4", .node = .{ .next = &b.node } };
        \\    var list: List = .{ .first = &a.node };
        \\    walk(&list);
        \\    return saved;
        \\}
    ;
    try tests.checkSource(&s, head ++ "saved = saved * 10 + (item.bytes[0] - '0');" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.compile(head ++ "saved = @intFromPtr(item);" ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.compile(head ++ "saved = @intFromPtr(item.context);" ++ tail, "start"));
}

test "a recovered parent's enum field carries a number unless written with an address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Count = enum(usize) {
        \\    answer = 42, _,
        \\    fn number(c: Count) usize { return @backingInt(c); }
        \\};
        \\const Leaf = struct { n: usize };
        \\const Data = struct { count: Count };
        \\const Wrap = struct { ptr: *Data, child: Leaf };
        \\var saved: usize = 0;
        \\fn use(w: *Data) void {
    ;
    const tail =
        \\    saved = w.count.number();
        \\}
        \\fn read(child: *Leaf) void {
        \\    const w: *Wrap = @alignCast(@fieldParentPtr("child", child));
        \\    const ptr = w.ptr;
        \\    use(ptr);
        \\}
        \\export fn start() usize {
        \\    var other: Data = .{ .count = .answer };
        \\    var w: Wrap = .{ .ptr = &other, .child = .{ .n = 7 } };
        \\    read(&w.child);
        \\    return saved;
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.compile(head ++ "w.count = @fromBackingInt(@intFromPtr(w));" ++ tail, "start"));
}

test "a numeric array shift through a recovered parent does not publish the owner" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Leaf = struct { tag: usize };
        \\const Data = struct { n: usize, arr: [4]usize };
        \\const Wrap = struct { ptr: *Data, child: Leaf };
        \\var saved: usize = 0;
        \\fn use(w: *Data, i: usize) u8 {
        \\    w.arr[i] = w.arr[i-1];
    ;
    const tail =
        \\    return @intCast(w.arr[i]);
        \\}
        \\fn read(child: *Leaf, i: usize) u8 {
        \\    const w: *Wrap = @alignCast(@fieldParentPtr("child", child));
        \\    const ptr = w.ptr;
        \\    return use(ptr, i);
        \\}
        \\export fn start() u8 {
        \\    var inner: Data = .{ .n = 35, .arr = .{1, 7, 2, 4} };
        \\    var w: Wrap = .{ .ptr = &inner, .child = .{ .tag = 0 } };
        \\    const value = read(&w.child, 2);
        \\    return @intCast(saved + value);
        \\}
    ;
    try tests.checkSource(&s, head ++ "saved = w.n;" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.compile(head ++ "saved = @intFromPtr(w);" ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.compile(head ++ "w.arr[i] = @intFromPtr(w); saved = w.arr[i];" ++ tail, "start"));
}

test "an expanded scalar method lends its inline array but cannot publish its address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Sink = struct { ptr: *anyopaque };
        \\const Entry = struct {
        \\    data: [2]u8,
        \\    inline fn read(e: *Entry, out: Sink) !usize {
        \\        const dst: *usize = @ptrCast(@alignCast(out.ptr));
    ;
    const tail =
        \\    }
        \\};
        \\fn outer(out: Sink) !usize {
        \\    var e = Entry{ .data = .{ 5, 37 } };
        \\    return try e.read(out);
        \\}
        \\export fn run() usize {
        \\    var n: usize = 0;
        \\    const value = outer(.{ .ptr = &n }) catch return 0;
        \\    return value + n;
        \\}
    ;
    const safe = head ++ "dst.* = e.data[0]; return e.data[1];" ++ tail;
    try tests.checkSource(&s, safe, "run", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "dst.* = @intFromPtr(e); return 0;" ++ tail, "run"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "dst.* = 0; return @intFromPtr(e);" ++ tail, "run"));
    try tests.checkSource(&s, safe, "run", 42);
}

test "a checked array index cannot read the adjacent local pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Sink = struct { ptr: *anyopaque };
        \\const State = struct {
        \\    link: *usize,
        \\    data: [4]usize,
        \\    fn step(self: *State, out: Sink, i: usize) void {
        \\        const dst: *usize = @ptrCast(@alignCast(out.ptr));
    ;
    const tail =
        \\    }
        \\};
        \\fn run(out: Sink, i: usize) void {
        \\    var x: usize = 19;
        \\    var state: State = .{ .link = &x, .data = .{ 1, 42, 3, 4 } };
        \\    state.step(out, i);
        \\}
        \\export fn start() usize {
        \\    var n: usize = 0;
        \\    run(.{ .ptr = &n }, 2);
        \\    return n;
        \\}
    ;
    const safe = head ++ "self.data[i] = self.data[i-1]; dst.* = self.data[i];" ++ tail;
    try tests.checkSource(&s, safe, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "self.data[i] = @intFromPtr(self); dst.* = self.data[i];" ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "self.data[i] = 0; dst.* = @intFromPtr(self.link);" ++ tail, "start"));
    try tests.checkSource(&s, safe, "start", 42);
}

test "explicit local record pointer types preserve writes and require alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u64 {
        \\    const Item = struct { n: u64 };
        \\    var item: Item align(16) = .{ .n = 1 };
        \\    const ptr: *
    ;
    const tail = "Item = &item; ptr.n = 42; return item.n; }";
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "align(16) " ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "align(32) " ++ tail, "start"));
}

test "a generic float output slot takes its first value through a fallible call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn fill(T: type, out: *T, x: u8) error{Empty}!void {
        \\    if (x == 0) return error.Empty;
        \\    out.* = @floatFromInt(x);
        \\}
        \\fn read(T: type, x: u8) error{Empty}!T {
        \\    var value: T = undefined;
        \\    try fill(T, &value, x);
        \\    return value;
        \\}
    ;
    inline for (.{ "f32", "f64" }) |ty| {
        try tests.checkSource(&s, head ++ "export fn start() u8 { return @intFromFloat(read(" ++ ty ++ ", 42) catch return 1); }", "start", 42);
        try tests.checkSource(&s, head ++ "export fn start() u8 { return @intFromFloat(read(" ++ ty ++ ", 0) catch return 1); }", "start", 1);
    }
}

test "a large record keeps a late stack pointer separate from a published field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Box = struct {
        \\    first: *usize,
        \\    padding: [4096]usize,
        \\    last: *usize,
        \\    fn save(self: *Box) error{Empty}!void {
        \\        if (self.last.* == 0) return error.Empty;
        \\        saved = @intFromPtr(self.
    ;
    const tail =
        \\);
        \\    }
        \\};
        \\var global: usize = 40;
        \\var saved: usize = 0;
        \\export fn start() usize {
        \\    var n: usize = 2;
        \\    var box = Box{ .first = &global, .padding = undefined, .last = &n };
        \\    const result = box.save();
        \\    if (saved != @intFromPtr(&global)) return 0;
        \\    result catch return 1;
        \\    return global + n;
        \\}
    ;
    const image = try s.compile(head ++ "first" ++ tail, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "last" ++ tail, "start"));
}

test "a callback recovering a first field cannot publish a different receiver" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Child = struct { n: *usize };
        \\const First = struct { first: Child, pad: usize };
        \\const Last = struct { pad: usize, last: Child };
        \\var saved: usize = 0;
        \\fn publish(c: *Child) void {
        \\    const p: *First = @fieldParentPtr("first", c);
        \\    saved = @intFromPtr(p.first.n);
        \\}
        \\fn inc(c: *Child) void { c.n.* += 1; }
        \\fn invoke(cb: *const fn (*Child) void, c: *Child) void { cb(c); }
        \\export fn start() usize {
        \\    var other: First = .{ .first = .{ .n = &saved }, .pad = 0 };
        \\    invoke(&publish, &other.first);
        \\    var n: usize = 41;
    ;
    try tests.checkSource(&s, head ++ "var b: Last = .{ .last = .{ .n = &n }, .pad = 0 }; invoke(&inc, &b.last); return n; }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var a: First = .{ .first = .{ .n = &n }, .pad = 0 }; invoke(&publish, &a.first); return n; }", "start"));
}
