const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");
const repeat = tests.repeat;

test "a callback alias in a record with a union slice resolves imported result payloads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Value = @import("val.zig").Value;
        \\const Err = union(enum) { item: @import("val.zig").RunError, other: []const u8 };
        \\const Result = union(enum) { ok: Value, err: Err };
        \\const Fn = *const fn(u8) anyerror!Result;
        \\const Param = union(enum) { a, b };
        \\const Entry = struct { list: []const Param, f: Fn };
        \\fn ok(n: u8) anyerror!Result { return .{ .ok = .{ .n = n } }; }
        \\fn make(comptime unused: bool, f: Fn) Entry { _ = unused; return .{ .list = &.{}, .f = f }; }
        \\export fn start() u8 {
        \\    const entry = make(true, ok);
        \\    return if (entry.list.len == 0) 43 else 1;
        \\}
        },
        .{ .path = "val.zig", .bytes = "pub const Value = struct { n: u64 }; pub const RunError = @import(\"err.zig\").RunError;" },
        .{ .path = "err.zig", .bytes = "pub const RunError = error{Oops, Wrong};" },
    }, "start", 43);
}

test "a record forwards a pointer to an optional slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = struct { out: *?[]const u8 };
        \\fn fill(b: *Box) void { b.out.* = "a*"; }
        \\fn pass(out: *?[]const u8) void { var b = Box{ .out = out }; fill(&b); }
        \\export fn start() u8 { var out: ?[]const u8 = null; pass(&out); return out.?[1]; }
    , "start", 42);
}

test "a captured function signature exposes a slice of parameter types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn target(_: u8, _: u8, _: u16) void {}
        \\fn count(comptime impl: anytype) u8 {
        \\    const info = @typeInfo(@TypeOf(impl)).@"fn";
        \\    const Storage = struct {
        \\        const n: usize = blk: {
        \\            var i: usize = 0;
        \\            for (info.param_types[1..]) |param| {
        \\                if (param.? == u8) i += 1;
        \\            }
        \\            break :blk i;
        \\        };
        \\    };
        \\    return @intCast(42 + Storage.n);
        \\}
        \\export fn start() u8 { return count(target); }
    , "start", 43);
}

test "a reflected callback parameter retains enum identity across evaluations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Args = struct { pub const E = enum(u32) { _ }; pub const F = enum(u32) { _ }; };
        \\const A = struct { pub const f = make(Args.E); };
        \\fn make(comptime T: type) fn(u8, T) u8 {
        \\    return struct { fn inner(x: u8, _: T) u8 { return x; } }.inner;
        \\}
        \\const m = @import("row.zig");
        \\const Kind = m.Kind;
        \\fn classify(comptime P: type) Kind {
        \\    if (P == Args.F) return .bad;
        \\    if (P == Args.E) return .good;
        \\    return .other;
        \\}
        \\fn table(comptime impl: anytype) m.Entry {
        \\    const info = @typeInfo(@TypeOf(impl)).@"fn";
        \\    const Storage = struct {
        \\        const data: [1]Kind = blk: {
        \\            var r: [1]Kind = undefined;
        \\            for (info.param_types[1..], 0..) |param, i| r[i] = classify(param.?);
        \\            break :blk r;
        \\        };
        \\    };
        \\    const Wrapper = struct {
        \\        fn run(x: u8) u8 { return impl(x, @fromBackingInt(0)); }
        \\    };
        \\    return .{ .data = &Storage.data, .call = Wrapper.run };
        \\}
        \\fn row(comptime T: type) m.Row {
        \\    const f = @field(T, "f");
        \\    return .{ .name = "f", .item = table(f) };
        \\}
        \\const all: []const m.Row = &.{row(A)};
        \\export fn start() u8 {
        \\    for (all) |r| { if (r.item.data[0] == .good) return r.item.call(43); }
        \\    return 17;
        \\}
        },
        .{ .path = "row.zig", .bytes =
        \\pub const Kind = union(enum) { good, bad, other };
        \\pub const Entry = struct { data: []const Kind, call: *const fn(u8) u8 };
        \\pub const Row = struct { name: []const u8, item: Entry };
        },
    }, "start", 43);
}

test "a constructor takes a slice table of named records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const Group = struct {
        \\    rows: []const []const Item,
        \\    fn init(rows: []const []const Item) Group { return .{ .rows = rows }; }
        \\};
        \\export fn start() u8 {
        \\    const group = Group.init(&.{ &.{.{ .n = 41 }}, &.{} });
        \\    var sum: u8 = @intCast(group.rows.len);
        \\    for (group.rows) |row| { for (row) |item| sum += item.n; }
        \\    return sum;
        \\}
    , "start", 43);
}

test "named tuple fields forward record pointers to typed parameters" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn set(p: *Item) void { p.n = 42; }
        \\fn pass(args: anytype) void { set(@field(args, "0")); }
        \\export fn start() u8 {
        \\    var item = Item{ .n = 7 };
        \\    const p: ?*Item = &item;
        \\    pass(.{p.?});
        \\    return item.n;
        \\}
    , "start", 42);
}

test "generic calls forward a captured error payload through the second tuple field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const E = error{Empty};
        \\fn take(value: anytype) u8 { return value.n; }
        \\fn forward(args: anytype) u8 { return take(@field(args, "1")); }
        \\fn inspect(result: anytype) u8 {
        \\    if (result) |p| return forward(.{ @as(u8, 7), p }) else |_| return 0;
        \\}
        \\fn get(p: *Item) E!*Item { return p; }
        \\export fn start() u8 {
        \\    var item = Item{ .n = 42 };
        \\    return inspect(get(&item));
        \\}
    , "start", 42);
}

test "runtime integer arguments can initialize a field before replacement with a defined value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { addr: u64, n: u8 };
        \\noinline fn init(p: *Item, addr: u64, n: u8) void { p.* = .{ .addr = addr, .n = n }; }
        \\export fn start() u8 {
        \\    var item: Item = undefined;
        \\    init(&item, undefined, 37);
        \\    item.addr = 5;
        \\    return item.n + @as(u8, @intCast(item.addr));
        \\}
    , "start", 42);
}

test "slice parameters preserve fixed row stride and constness" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn copy(src: []";
    const tail =
        \\[3]u16, dst: [][3]u16) void {
        \\    dst[1][0] = src[2][1];
        \\}
        \\export fn start() u8 {
        \\    const src = [3][3]u16{ .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 7, 42, 9 } };
        \\    var dst = [2][3]u16{ .{ 10, 11, 12 }, .{ 13, 14, 15 } };
        \\    copy(&src, &dst);
        \\    return @intCast(dst[1][0]);
        \\}
    ;
    try tests.checkSource(&s, head ++ "const " ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ tail, "start"));
}

test "anytype preserves the address of a captured local record across files" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\export fn start() u8 {
        \\    const Item = struct { n: u8 };
        \\    const Box = struct { link: *const ?*const Item, n: u8 };
        \\    return @import("api.zig").run(?*Box);
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\fn set(p: anytype) void { p.n = 42; }
        \\pub fn run(P: type) u8 {
        \\    const T = @typeInfo(@typeInfo(P).optional.child).pointer.child;
        \\    var box: T = undefined;
        \\    box.n = 12;
        \\    set(&box);
        \\    return box.n;
        \\}
        },
    }, "start", 42);
}

test "anytype preserves the address of an array field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { a: [2]u32 };
        \\fn change(out: anytype) void {
        \\    if (@TypeOf(out.*) != [2]u32) unreachable;
        \\    out[1] = 35;
        \\}
        \\fn first(a: *[2]u32) void { a[0] = 9; }
        \\fn fill(row: *Row) void {
        \\    change(&@field(row, "a"));
        \\    first(&@field(row, "a"));
        \\}
        \\export fn start() u8 {
        \\    var row = Row{ .a = .{ 7, 13 } };
        \\    fill(&row);
        \\    return @intCast(row.a[0] + row.a[1]);
        \\}
    , "start", 44);
}

test "noreturn and noalias checks follow signature demand" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const bad = "fn bad(_: noreturn) void {}\n";
    const start = "export fn start() u8 { return 42; }";
    try tests.checkSource(&s, bad ++ start, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(bad ++ "export fn start() u8 { bad(); return 0; }", "start"));
    try testing.expectEqualStrings("parameter of type 'noreturn' not allowed", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(8, s.diagnostic.?.location.column);
    try testing.expectError(error.TypeMismatch, s.begin("fn bad() *const noreturn {}\nexport fn start() u8 { _ = bad(); return 0; }", "start"));
    try testing.expectEqualStrings("pointer to noreturn not allowed", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(17, s.diagnostic.?.location.column);
    try testing.expectError(error.UnsupportedSignature, s.begin("fn bad(_: u8, noalias _: i32) void {}\nexport fn start() u8 { bad(1, 2); return 0; }", "start"));
    try testing.expectEqualStrings("non-pointer parameter declared noalias", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(15, s.diagnostic.?.location.column);
    try tests.checkSource(&s,
        \\fn copy(comptime T: type, noalias _: [*]T, noalias _: [*]const T) void {}
        \\fn bytes(noalias _: []u8) void {}
        \\comptime { _ = &copy; _ = &bytes; }
        \\export fn start() u8 { return 42; }
    , "start", 42);
}

test "variadic declarations and reified signatures name supported conventions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        "fn foo(...) void {} comptime { _ = foo; }",
        "fn foo(...) void {} export fn start() void { foo(); }",
        "comptime { _ = fn (...) void; }",
        "comptime { _ = @Fn(&.{u32}, &.{.{}}, u8, .{ .varargs = true }); }",
    }, .{ 8, 8, 20, 43 }) |source, column| {
        _ = try s.request("root.zig", null);
        try testing.expectError(error.UnsupportedCallConv, s.supply(source));
        const d = s.diagnostic.?;
        try testing.expectEqual(column, d.location.column);
        try testing.expectEqualStrings("variadic function does not support 'auto' calling convention", d.reason.lowering);
        try testing.expectEqual(1, d.notes.len);
        try testing.expectEqualStrings("supported calling conventions: 'x86_64_sysv', 'x86_64_x32', 'x86_64_win'", d.notes[0].message);
        try testing.expectEqual(column, d.notes[0].location.column);
    }
}

test "noreturn coercions distinguish local casts and explicit returns" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply("export fn start() void { const x: noreturn = {}; _ = x; }"));
    try testing.expectEqualStrings("cannot cast to noreturn", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(46, s.diagnostic.?.location.column);
    inline for (.{ "return;", "return undefined;", "return error.Oops;" }, .{ 5, 12, 18 }) |stmt, column| {
        _ = try s.request("root.zig", null);
        try testing.expectError(error.TypeMismatch, s.supply("export fn start() noreturn {\n    " ++ stmt ++ "\n}"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("function declared 'noreturn' returns", d.reason.lowering);
        try testing.expectEqual(column, d.location.column);
        try testing.expectEqualStrings("'noreturn' declared here", d.notes[0].message);
        try testing.expectEqual(19, d.notes[0].location.column);
    }
}

test "method signature edits check receiver identity before explicit arity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Other = struct { x: u8 };\nconst S = struct { x: u8,\n    pub fn get(";
    const tail = ") u8 { return 42; }\n};\nexport fn start() u8 {\n    var s = S{ .x = 1 };\n    return s.get();\n}";
    try tests.checkSource(&s, head ++ "_: *S" ++ tail, "start", 42);
    inline for (.{ "_: *S, _: bool", "_: u8", "_: *Other, _: bool", "" }) |params| {
        const member = comptime std.mem.startsWith(u8, params, "_: *S");
        try testing.expectError(if (member) error.ArgumentCount else error.TypeMismatch, s.begin(head ++ params ++ tail, "start"));
        var text: std.Io.Writer.Allocating = .init(testing.allocator);
        defer text.deinit();
        try s.diagnostic.?.write(&text.writer);
        try testing.expectEqualStrings(if (member)
            "root.zig:7:13: error: member function expected 1 argument(s), found 0\n" ++
                "root.zig:3:9: note: function declared here\n"
        else
            "root.zig:7:13: error: no field or member function named 'get' in 'root.S'\n" ++
                "root.zig:2:11: note: struct declared here\n" ++
                "root.zig:3:9: note: 'get' is not a member function\n", text.written());
    }
    try tests.checkSource(&s, head ++ "_: *const S" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "_: S" ++ tail, "start", 42);
}

test "function diagnostics skip compatible pointer parameters and recheck comptime stores" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn inspect(_: *const i32, _: bool) void {}
        \\export fn start() u8 {
        \\    _ = @as(fn (*i32, f32) void, inspect);
        \\    return 42;
        \\}
    , "start"));
    try testing.expectEqualStrings("parameter 1 'bool' cannot cast into 'f32'", s.diagnostic.?.notes[0].message);
    const body =
        \\export fn start() u8 {
        \\    comptime var f: fn (noalias *i32) void = undefined;
        \\    f = visit;
        \\    if (f != visit) @compileError("wrong function");
        \\    return 42;
        \\}
    ;
    try testing.expectError(error.TypeMismatch, s.begin("fn visit(_: *i32) void {}\n" ++ body, "start"));
    try testing.expectEqual(4, s.diagnostic.?.location.line);
    try testing.expectEqualStrings("regular parameter 0 cannot cast into a noalias parameter", s.diagnostic.?.notes[0].message);
    try tests.checkSource(&s, "fn visit(noalias _: *i32) void {}\n" ++ body, "start", 42);
}

test "C signatures diagnose the first incompatible slot at the declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const Case = struct { source: [:0]const u8, column: u32, message: []const u8, note: ?[]const u8 = null };
    const suffix = " not allowed in function with calling convention 'x86_64_sysv'";
    for ([_]Case{
        .{ .source = "export fn start(_: u8, comptime x: anytype) void { _ = x; }", .column = 24, .message = "comptime parameters" },
        .{ .source = "export fn start(x: anytype) void { _ = x; }", .column = 17, .message = "generic parameters" },
        .{ .source = "export fn start() [3]u8 { return undefined; }", .column = 19, .message = "return type '[3]u8'", .note = "arrays are not allowed as a return type" },
        .{ .source = "extern fn f(x: []const u8) void; export fn start() void { f(undefined); }", .column = 13, .message = "parameter of type '[]const u8'", .note = "slices have no guaranteed in-memory representation" },
        .{ .source = "export fn start(x: u3) u3 { return x; }", .column = 17, .message = "parameter of type 'u3'", .note = "only integers with 0 or power of two bits are extern compatible" },
        .{ .source = "export fn start() !void {}", .column = 20, .message = "return type '!void'" },
    }) |case| {
        _ = try s.request("root.zig", null);
        try testing.expectError(error.UnsupportedSignature, s.supply(case.source));
        const d = s.diagnostic.?;
        try testing.expectEqual(case.column, d.location.column);
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings(case.message, std.mem.cutSuffix(u8, d.reason.lowering, suffix).?);
        try testing.expectEqual(@as(usize, @intFromBool(case.note != null)), d.notes.len);
        if (case.note) |note| try testing.expectEqualStrings(note, d.notes[0].message);
    }
}

test "C signatures check function values on demand and leave Zig slots alone" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn bad(_: []u8) callconv(.c) void {}
        \\fn bytes(comptime T: type, x: []const T) [1]T { return .{x[0]}; }
        \\fn pass(x: u8) callconv(.c) u8 { return x; }
        \\export fn start() u8 { return pass(bytes(u8, "*")[0]); }
    ;
    try tests.checkSource(&s, source, "start", 42);
    try testing.expectError(error.UnsupportedSignature, s.begin(source ++ "\ncomptime { _ = bad; }", "start"));
    try testing.expectEqualStrings("parameter of type '[]u8' not allowed in function with calling convention 'x86_64_sysv'", s.diagnostic.?.reason.lowering);
}

test "C slots preserve a sibling packed carrier and a sentinel pointer result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum { first, second, test {} };
        \\fn read(comptime T: type, p: [*:0]const T) T { return p[2]; }
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const Bits = packed struct(u32) { low: u7, high: u25 };
        \\        fn name(bits: Bits, n: u32) callconv(.c) [*:0]const u8 {
        \\            var tag: Tag = if (bits.low == 5 and bits.high == n) .second else .first;
        \\            _ = &tag;
        \\            return @tagName(tag);
        \\        }
        \\    };
        \\    return read(u8, S.name(S.Bits{ .low = 5, .high = 0x1000001 }, 0x1000001));
        \\}
    , "start", 'c');
    try testing.expectError(error.UnsupportedSignature, s.begin(
        \\fn bad() callconv(.c) []const u8 { return "abc"; }
        \\export fn start() u8 { return bad()[0]; }
    , "start"));
}

test "imported empty arguments materialize only the named record they use" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const A = @import("alias.zig").T;
        \\fn use(_: A, n: u8) u8 { return n; }
        \\export fn start() u8 { return use(.{}, 42); }
    ;
    const types =
        \\const Self = @This();
        \\pub const Unused = struct { pub const n = 1; };
        \\pub const Token = struct { pub const n = 2; };
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "alias.zig", .bytes = "pub const T = @import(\"types.zig\").Token;" },
        .{ .path = "types.zig", .bytes = types },
    }, "start", 42);
    const p = &s.committed.?.files.by_path.get("types.zig").?.program;
    try testing.expectEqual(1, p.local_records.types.count());
    try testing.expectEqualStrings("Token", (try p.argumentRecord("Token")).?.name);
    const self = (try p.argumentRecord("Self")).?;
    try testing.expect(self == try p.recordType(.main_struct_inst));
}

test "empty records need neither storage nor argument or result pointer slots" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\const A = struct {
        \\    fn pass(self: A) A { return self; }
        \\};
        \\fn make() A { return .{}; }
        \\inline fn forward(a: A) A { return a; }
        \\fn use(_: A) u8 { return 42; }
        \\export fn start() u8 { const a = make(); _ = use(.{}); return use(forward(a.pass())); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        for (job.input.values) |v| try testing.expect(v.kind != .alloc and v.kind != .parameter);
        try testing.expect(try s.accept(try job.run()));
    }
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "zero-bit parameters keep their types but only the byte and signed word cross the call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\const Z = struct { marker: void };
        \\const E = enum { only };
        \\fn pick(a: u8, b: void, c: u0, d: i16, e: [0]u8, z: Z, f: [2]void, g: E) !void {
        \\    b;
        \\    const v = b;
        \\    const vv: void = if (a == 2) v else {};
        \\    if (c != 0 or e.len != 0 or f.len != 2 or g != .only or z.marker != {}) unreachable;
        \\    if (a != 2 or d != -6) unreachable;
        \\    return vv;
        \\}
        \\export fn start() u8 {
        \\    pick(2, {}, 0, -6, .{}, .{ .marker = {} }, .{ {}, {} }, .only) catch unreachable;
        \\    return 42;
        \\}
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var params: usize = 0;
    var calls: usize = 0;
    while (try s.next(arena.allocator())) |job| {
        for (job.input.values) |v| switch (v.kind) {
            .parameter => {
                try testing.expect(if (params == 0) v.width == .byte else v.width == .word);
                params += 1;
            },
            .call => |call| {
                try testing.expectEqual(2, call.len);
                try testing.expect(!call.abi.signed.isSet(0) and call.abi.signed.isSet(1));
                calls += 1;
            },
            else => {},
        };
        try testing.expect(try s.accept(try job.run()));
    }
    try testing.expectEqual(2, params);
    try testing.expectEqual(1, calls);
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });

    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn pick(c: u0) u8 { c; return 42; }
        \\export fn start() u8 { return pick(0); }
    , "start"));
}

test "erased arguments run between live reads and only the selected void arm runs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bump(p: *u8) void { p.* += 1; }
        \\fn zero(p: *u8) u0 { p.* *= 2; return 0; }
        \\fn choose(a: u8, b: void, c: u0, d: u8, p: *u8) void {
        \\    const vv: void = if (a == 2) b else bump(p);
        \\    if (c != 0 or d != (a + 1) * 2) unreachable;
        \\    return vv;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 2;
        \\    choose(n, bump(&n), zero(&n), n, &n);
        \\    choose(n, bump(&n), zero(&n), n, &n);
        \\    return n;
        \\}
    , "start", 15);
}

test "record argument diagnostics follow declaration identity across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Left = struct { x: u8 };\nconst Right = struct { x: u8 };\nfn pick(_: u8, _: Left) u8 { return 42; }\n";
    const call = "export fn start() u8 { return pick(0, ";
    const tail = "{ .x = 1 }); }";
    try tests.checkSource(&s, head ++ call ++ "Left" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ call ++ "Right" ++ tail, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected type 'root.Left', found 'root.Right'", d.reason.lowering);
    try testing.expectEqual(3, d.notes.len);
    try testing.expectEqual(2, d.notes[0].location.line);
    try testing.expectEqual(1, d.notes[1].location.line);
    try testing.expectEqual(3, d.notes[2].location.line);
    try testing.expectEqualStrings("parameter type declared here", d.notes[2].message);
    try tests.checkSource(&s, head ++ call ++ "." ++ tail, "start", 42);
}

test "empty records preserve argument effects and nominal types across signature edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types = "const A = struct {}; const B = struct {}; ";
    const caller = "export fn start() u8 { var n: u8 = 2; const v = make(&n); return use(4, pass(v), n); }";
    const make = "const a = A{}; fn make(n: *u8) A { n.* += 1; return a; } ";
    const pass = "fn pass(a0: A) A { return a0; } ";
    const use = "fn use(x: u8, _: A, y: u8) u8 { return x * 10 + y; } ";
    const good = types ++ make ++ pass ++ use ++ caller;
    try tests.checkSource(&s, good, "start", 43);
    try testing.expectError(error.TypeMismatch, s.begin(types ++ make ++ pass ++ "fn use(x: u8, _: B, y: u8) u8 { return x * 10 + y; } " ++ caller, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(types ++ make ++ "fn pass(_: A) B { return B{}; } " ++ use ++ caller, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(types ++ "const a = B{}; fn make(n: *u8) A { n.* += 1; return a; } " ++ pass ++ use ++ caller, "start"));
    try tests.checkSource(&s, "const A = struct { x: u8 }; fn make(n: *u8) A { n.* += 2; return A{ .x = 5 }; } " ++ pass ++ use ++ caller, "start", 44);
    try tests.checkSource(&s, good, "start", 43);
}

test "direct and indirect calls snapshot arrays and evaluate erased arguments in order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prelude =
        \\const Z = struct {};
        \\fn bump(p: []u8) void { p[0] += 1; }
        \\fn pick(before: [2]u8, _: void, _: Z, n: u128, after: []const u8) u8 {
        \\    return before[0] * 10 + after[0] + @as(u8, @truncate(n >> 64));
        \\}
    ;
    inline for (.{ false, true }) |indirect| {
        const invoke = if (indirect) "fn run(cb: *const fn ([2]u8, void, Z, u128, []const u8) u8) u8 {" else "fn run() u8 {";
        const source = prelude ++ invoke ++ "var a = [_]u8{ 3, 8 }; return " ++ (if (indirect) "cb" else "pick") ++
            "(a, bump(&a), .{}, 0x80000000000000009, &a); } export fn start() u8 { return run(" ++ (if (indirect) "pick" else "") ++ "); }";
        try tests.checkSource(&s, source, "start", 42);
    }
}

test "weighted sum observes every register and stack argument in order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    // The count includes the zeroth operand in behavior/call.zig.
    const source = comptime blk: {
        @setEvalBranchQuota(20000);
        var params: []const u8 = "";
        var args: []const u8 = "";
        var sum: []const u8 = "0";
        for (1..42) |i| {
            const n = std.fmt.comptimePrint("{d}", .{i});
            params = params ++ "a" ++ n ++ ": i32, ";
            args = args ++ n ++ ", ";
            sum = sum ++ " + a" ++ n ++ " * " ++ n;
        }
        break :blk "fn sum(" ++ params ++ ") i32 { return " ++ sum ++ "; }" ++
            "export fn start() u8 { return if (sum(" ++ args ++ ") == 23821) 42 else 1; }";
    };
    const image = try s.compile(source, "start");
    defer s.gpa.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "late stack words survive comptime erasure and the first long displacement" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();

    // Source parameters, runtime words. The 21st integer lives at rbp + 128.
    inline for (.{ .{ 6, 6 }, .{ 7, 7 }, .{ 16, 16 }, .{ 17, 17 }, .{ 19, 17 }, .{ 21, 18 }, .{ 21, 21 }, .{ 64, 64 } }) |case| {
        const params, const words = case;
        const source = comptime "noinline fn pick(a: u64, " ++ repeat("_: u64, ", words - 3) ++
            "b: u64, " ++ repeat("comptime _: type, ", params - words) ++
            "c: u64) u64 { return a + b * 10 + c - 0x100000000; }" ++
            "export fn start() u64 { return pick(1, " ++ repeat("7, ", words - 3) ++
            "4, " ++ repeat("u8, ", params - words) ++ "0x100000001); }";
        const image = try s.compile(source, "start");
        defer s.gpa.free(image);
        try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", 42, image);
        if (tests.native) try tests.execute(image, .{ .exited = 42 });
    }
}

test "C variadic cursor starts after the named words and consumes discarded values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    comptime var functions: []const u8 = "";
    comptime var checks: []const u8 = "";
    inline for (.{ 0, 4, 5, 6, 7, 19 }) |fixed| {
        const n = std.fmt.comptimePrint("{d}", .{fixed});
        functions = comptime functions ++ "fn pick" ++ n ++ "(" ++ repeat("_: c_int, ", fixed) ++
            "...) callconv(.c) u64 { var ap = @cVaStart(); defer @cVaEnd(&ap); " ++
            "_ = @cVaArg(&ap, c_int); return @cVaArg(&ap, u64); } ";
        checks = comptime checks ++ "if (pick" ++ n ++ "(" ++ repeat("7, ", fixed) ++
            "@as(c_int, -8), @as(u64, 0x10000002a)) != 0x10000002a) return " ++ n ++ "; ";
    }
    const image = try s.compile(functions ++ "export fn start() u8 { " ++ checks ++ "return 42; }", "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "C variadic copies snapshot the current position across the GP boundary" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn pick(_: u64, _: u64, _: u64, _: u64, ...) callconv(.c) u64 {
        \\    var ap = @cVaStart();
        \\    defer @cVaEnd(&ap);
        \\    _ = @cVaArg(&ap, u64);
        \\    var copy = @cVaCopy(&ap);
        \\    defer @cVaEnd(&copy);
        \\    if (@cVaArg(&ap, u64) != 11) return 1;
        \\    if (@cVaArg(&copy, u64) != 11) return 2;
        \\    var stack = @cVaCopy(&copy);
        \\    defer @cVaEnd(&stack);
        \\    if (@cVaArg(&copy, u64) != 42) return 3;
        \\    if (@cVaArg(&ap, u64) != 42) return 4;
        \\    return @cVaArg(&stack, u64);
        \\}
        \\export fn start() u64 { return pick(1, 2, 3, 4, @as(u64, 9), @as(u64, 11), @as(u64, 42)); }
    , "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "C helpers accept single and many pointers but require the right pointee for VaList" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller = "export fn start() u8 { var x: u8 = 0; put(&x, \"*\"); return x; }";
    const image = try s.compile("fn put(out: *u8, text: [*:0]const u8) callconv(.c) void { out.* = text[0]; }" ++ caller, "start");
    defer s.gpa.free(image);
    try testing.expectError(error.TypeMismatch, s.begin(
        "fn put(_: *@import(\"std\").lang.VaList, _: [*:0]const u8) callconv(.c) void {}" ++ caller,
        "start",
    ));
}

test "C variadic helper advances the caller's cursor across the GP boundary" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\const std = @import("std");
        \\fn take(ap: *std.builtin.VaList) callconv(.c) u64 {
        \\    var copy = @cVaCopy(ap);
        \\    defer @cVaEnd(&copy);
        \\    if (@cVaArg(&copy, u64) != 17) return 1;
        \\    return @cVaArg(ap, u64);
        \\}
        \\fn pick(_: u64, _: u64, _: u64, _: u64, ...) callconv(.c) u64 {
        \\    var ap = @cVaStart();
        \\    defer @cVaEnd(&ap);
        \\    if (@cVaArg(&ap, u64) != 9) return 2;
        \\    if (take(&ap) != 17) return 3;
        \\    return @cVaArg(&ap, u64);
        \\}
        \\export fn start() u64 { return pick(1, 2, 3, 4, @as(u64, 9), @as(u64, 17), @as(u64, 42)); }
    , "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "C variadic output pointer and named stack word precede the first unnamed word" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn fill(out: *[3]u64, _: u64, _: u64, _: u64, _: u64, _: u64, _: u64, ...) callconv(.c) void {
        \\    var ap = @cVaStart();
        \\    defer @cVaEnd(&ap);
        \\    for (out) |*value| value.* = @cVaArg(&ap, u64);
        \\}
        \\export fn start() u64 {
        \\    var out: [3]u64 = undefined;
        \\    fill(&out, 2, 3, 4, 5, 6, 7, @as(u64, 11), @as(u64, 42), @as(u64, 99));
        \\    if (out[0] != 11 or out[2] != 99) return 1;
        \\    return out[1];
        \\}
    , "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "C variadic many pointers take one word each across the GP boundary" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn third(text: [*:0]const u8) u8 { return text[2]; }
        \\fn read(_: c_int, _: c_int, _: c_int, _: c_int, _: c_int, ...) callconv(.c) c_int {
        \\    var ap = @cVaStart();
        \\    defer @cVaEnd(&ap);
        \\    const text = @cVaArg(&ap, [*:0]const u8);
        \\    const out = @cVaArg(&ap, [*]u8);
        \\    out[1] = third(text);
        \\    return @cVaArg(&ap, c_int);
        \\}
        \\export fn start() c_int {
        \\    var buf = [2]u8{ 0, 0 };
        \\    const n = read(1, 2, 3, 4, 5, @as([*:0]const u8, "hello"), @as([*]u8, &buf), @as(c_int, 42));
        \\    if (buf[1] != 'l') return 1;
        \\    return n;
        \\}
    , "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "C variadic calls infer both arms without a formal argument type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn read(...) callconv(.c) c_int {
        \\    var ap = @cVaStart();
        \\    defer @cVaEnd(&ap);
        \\    return @cVaArg(&ap, c_int);
        \\}
        \\fn pick(flag: bool, a: i32, b: i32) c_int { return read(if (flag) a else b); }
        \\export fn start() c_int { return pick(true, 40, 0) + pick(false, 0, 2); }
    , "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "C variadic floats promote before the call and narrow only on request" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn fill(_: f32, ...) callconv(.c) f64 {
        \\    var ap = @cVaStart();
        \\    defer @cVaEnd(&ap);
        \\    const x = @cVaArg(&ap, f64);
        \\    const y = @cVaArg(&ap, f32);
        \\    @cVaArg(&ap, *[1]f32).* = .{y};
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    var out: [1]f32 = undefined;
        \\    if (fill(1, @as(f32, -2.25), @as(f64, 3.5), &out) != -2.25) return 1;
        \\    if (out[0] != 3.5) return 2;
        \\    return 42;
        \\}
    , "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "C calls bind packed flags to the fixed parameter only" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Flags = packed struct(u32) { low: u8, pad: u8 = 0, high: u16 };
        \\extern fn fixed(Flags) void;
        \\extern fn log(Flags, ...) void;
        \\export fn start() void {
        \\    const flags: Flags = .{ .low = 42, .high = 0x8123 };
        \\    fixed(flags);
        \\    log(.{ .low = 1, .high = 2 },
    ;
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(prefix ++ "flags); }"));
    try testing.expectEqualStrings("expected type 'c_uint', found 'root.Flags'", s.diagnostic.?.reason.lowering);
    _ = try s.request("root.zig", null);
    _ = try s.supply(prefix ++ "@as(u32, 0o640)); }");
}

test "C variadic arguments report inferred backing at the packed declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqualStrings("flags.zig", (try s.supply(
        \\extern fn log(c_int, ...) void;
        \\export fn start() void { log(0, @import("flags.zig").Flags{ .bits = 1 }); }
    )).?);
    try testing.expectError(error.TypeMismatch, s.supply("pub const Flags = packed struct { bits: u32 };"));
    try testing.expectEqualStrings("inferred backing integer of packed struct has unspecified signedness", s.diagnostic.?.notes[0].message);
    try testing.expectEqualStrings("flags.zig", s.diagnostic.?.notes[1].file.?);

    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\extern fn log(c_int, ...) void;
        \\export fn start() void {
        \\    const P = @Union(.@"packed", null, &.{"signed", "unsigned"}, &.{i8, u8}, &.{.{}, .{}});
        \\    log(0, P{ .unsigned = 1 });
        \\}
    ));
    try testing.expectEqualStrings("cannot pass 'root.start.P' to variadic function", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("union declared here", s.diagnostic.?.notes[1].message);
}

test "C variadic diagnostics distinguish the fixed pointer and unnamed arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "extern fn log(*const u8, ...) void;\nexport fn start() void { log(";
    const suffix = "); }";
    const literal = "integer and float literals passed to variadic function must be casted to a fixed-size number type";
    const Case = struct { []const u8, []const u8, ?[]const u8 };
    inline for ([_]Case{
        .{ "\"abc\".*", "expected type '*const u8', found '[3:0]u8'", "parameter type declared here" },
        .{ "&\"a\"[0], 3", literal, null },
        .{ "&\"a\"[0], 1.5", literal, null },
        .{ "&\"a\"[0], \"abc\".*", "arrays must be passed by reference to variadic function", null },
        .{ "&\"a\"[0], @as(i24, 3)", "cannot pass 'i24' to variadic function", "only integers with 0 or power of two bits are extern compatible" },
        .{ "&\"a\"[0], {}", "cannot pass 'void' to variadic function", "'void' is a zero bit type" },
    }) |case| {
        _ = try s.request("root.zig", null);
        try testing.expectError(error.TypeMismatch, s.supply(prefix ++ case[0] ++ suffix));
        const d = s.diagnostic.?;
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings(case[1], d.reason.lowering);
        try testing.expectEqual(@as(usize, @intFromBool(case[2] != null)), d.notes.len);
        if (case[2]) |note| try testing.expectEqualStrings(note, d.notes[0].message);
    }
    _ = try s.request("root.zig", null);
    _ = try s.supply(prefix ++ "&\"a\"[0], @as(i32, 3), @as(f64, 1.5), \"abc\"" ++ suffix);
}

test "C variadic prototype parameters preserve C pointer nullability" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const T = ?fn (u32, [*c]u8, ...) callconv(.c) void; extern fn f(u32, ";
    const suffix = ", ...) void; export fn start() void { const x: T = f; _ = x; }";
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(prefix ++ "[*:0]u8" ++ suffix));
    const d = s.diagnostic.?;
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqualStrings("parameter 1 '[*:0]u8' cannot cast into '[*c]u8'", d.notes[0].message);
    try testing.expectEqualStrings("'[*c]u8' could have null values which are illegal in type '[*:0]u8'", d.notes[1].message);
    _ = try s.request("root.zig", null);
    _ = try s.supply(prefix ++ "[*c]u8" ++ suffix);
}

test "C variadic calls reject unsupported scalars and replay the fixed prefix" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller = "export fn start() c_int { return pick(1, @as(c_int, 42)); }";
    const prefix = "fn pick(_: c_int, ...) callconv(.c) c_int { return 42; }";
    const image = try s.compile(prefix ++ caller, "start");
    defer s.gpa.free(image);
    try testing.expectError(error.ArgumentCount, s.begin("fn pick(_: c_int) c_int { return 42; }" ++ caller, "start"));
    try testing.expectError(error.ArgumentCount, s.begin(prefix ++ "export fn start() c_int { return pick(); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "export fn start() c_int { return pick(1, 2); }", "start"));
    inline for (.{ "@as(f16, 1.5)", "@as(u8, 2)", "true" }) |arg| {
        try testing.expectError(error.UnsupportedSignature, s.begin(prefix ++ "export fn start() c_int { return pick(1, " ++ arg ++ "); }", "start"));
    }
    try testing.expectError(error.UnsupportedSignature, s.begin("fn pick(_: c_int, ...) callconv(.c) c_int { var ap = @cVaStart(); _ = @cVaArg(&ap, f16); return 42; }" ++ caller, "start"));
}

test "private argument slots include the final status pointer and recover after overflow" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();

    // Pointer/length pairs, scalar padding, then two live words.
    // Neither the void argument nor the trailing comptime value travels.
    const slices = 30;
    inline for (.{ false, true }) |generic| {
        inline for (.{ false, true }) |indirect| {
            const fit = if (indirect) 1 else 2;
            inline for (.{ 0, fit, fit + 1, fit + 2, fit }) |padding| {
                const words = slices * 2 + padding + 2 + @as(usize, @intFromBool(indirect));
                const source = comptime "fn pick(" ++ repeat("_: []const u8, ", slices) ++ "_: void, " ++ repeat("_: u8, ", padding) ++
                    (if (generic) "xs: []const u8, comptime n: usize" else "x: ?usize") ++
                    (if (indirect) ") ?usize" else ") usize") ++ " { return " ++
                    (if (generic) "xs.len + n" else "x orelse 9") ++ "; } export fn start() usize { return pick(" ++
                    repeat("\"\", ", slices) ++ "{}, " ++ repeat("7, ", padding) ++ (if (generic) "\"abc\", 39" else "42") ++
                    (if (indirect) ") orelse 8; }" else "); }");
                if (words > 64) {
                    try testing.expectError(error.UnsupportedSignature, s.begin(source, "start"));
                    if (indirect and words == 65) {
                        const span = s.diagnostic.?.span;
                        try testing.expectEqualStrings("?usize", source[span.start..span.end]);
                    }
                } else {
                    const image = try s.compile(source, "start");
                    defer s.gpa.free(image);
                    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", 42, image);
                    if (words == 64 and tests.native) try tests.execute(image, .{ .exited = 42 });
                }
            }
        }
    }
}
