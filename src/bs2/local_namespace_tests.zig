const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "repeated erased tuple borrows share the slice and enum storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flag = enum(u8) { a = 1, b = 37 };
        \\fn read(p: *const anyopaque, q: *const anyopaque) u8 {
        \\    if (p != q) return 0;
        \\    const x: *const struct { []const u8, u8 } = @ptrCast(@alignCast(p));
        \\    return @intCast(x[0].len + x[1]);
        \\}
        \\fn send(args: anytype) u8 { return read(&args, &args); }
        \\fn run(n: []const u8, m: Flag) u8 { return send(.{ n, m }); }
        \\export fn start() u8 { return run("hello", .b); }
    , "start", 42);
}

test "an anonymous callback captures each specialization without a local binding" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(f: *const fn (u8) u8, v: u8) u8 { return f(v); }
        \\fn call(comptime n: u8, v: u8) u8 {
        \\    return run(struct { fn add(x: u8) u8 { return n + x; } }.add, v);
        \\}
        \\export fn start() u8 { return call(10, 3) + call(22, 7); }
    , "start", 42);
}

test "a projected local record retains its identity for indirect assignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ast = struct { const Index = u32; };
        \\export fn start() u32 {
        \\    const Node = struct { x: Ast.Index, next: ?*@This() };
        \\    var b: Node = .{ .x = 1, .next = null };
        \\    var a: Node = .{ .x = 9, .next = null };
        \\    a.next = &b;
        \\    const val: Node = .{ .x = 42, .next = null };
        \\    a.next.?.* = val;
        \\    return b.x;
        \\}
    , "start", 42);
}

test "a nested named union method calls itself with a value receiver" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Wrapper = struct {
        \\    const U = union(enum) {
        \\        n: u8, other: bool,
        \\        fn add(self: U, total: *u8, n: u8) void {
        \\            if (n == 0) return;
        \\            switch (self) { .n => |x| total.* += x, else => {} }
        \\            self.add(total, n - 1);
        \\        }
        \\    };
        \\};
        \\export fn start() u8 {
        \\    var total: u8 = 0;
        \\    const u: Wrapper.U = .{ .n = 14 };
        \\    u.add(&total, 3);
        \\    return total;
        \\}
    , "start", 42);
}

test "sibling alias forwards a record type and a fixed null to a list factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("frames.zig");
        \\export fn start() u8 { _ = lib.read() catch return 42; return 1; }
        },
        .{ .path = "frames.zig", .bytes =
        \\const lists = @import("forward.zig");
        \\const Frame = struct { width: u32 };
        \\pub const R = struct { frames: List, const List = lists.List(Frame); };
        \\pub fn read() error{Bad}!R { return error.Bad; }
        },
        .{ .path = "forward.zig", .bytes =
        \\const Alignment = enum { natural };
        \\pub fn List(comptime T: type) type { return Aligned(T, null); }
        \\fn Aligned(comptime T: type, comptime a: ?Alignment) type {
        \\    return struct { items: []T, capacity: usize, pub const alignment = a; };
        \\}
        },
    }, "start", 42);
}

test "method through a sibling local record field follows edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const Barrier = struct {
        \\        count: u8 = 1,
        \\        fn wait(self: *@This()) !void { self.count +=
    ;
    const tail =
        \\; }
        \\    };
        \\    const Context = struct {
        \\        first: Barrier = .{},
        \\        last: Barrier = .{},
        \\        fn run(self: *@This()) !void {
        \\            try self.first.wait();
        \\            try self.last.wait();
        \\        }
        \\    };
        \\    var ctx = Context{ .last = .{ .count = 3 } };
        \\    ctx.run() catch return 0;
        \\    return ctx.first.count * 10 + ctx.last.count;
        \\}
    ;
    try tests.checkSource(&s, head ++ "2" ++ tail, "start", 35);
    try tests.checkSource(&s, head ++ "6" ++ tail, "start", 79);
}

test "a captured callback keeps the receiver layout of a sibling local field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const options = @import("options.zig");
        \\inline fn invoke(comptime f: anytype, args: anytype) !void {
        \\    const Entry = struct { fn call(a: anytype) !void { try f(a[0]); } };
        \\    try Entry.call(args);
        \\}
        \\export fn start() u8 {
        \\    const delta = options.delta;
        \\    const Barrier = struct {
        \\        state: ?u8 = null,
        \\        count: u8 = 1,
        \\        fn wait(self: *@This()) !void { self.count += delta.n; }
        \\    };
        \\    const Context = struct {
        \\        first: Barrier = .{},
        \\        last: Barrier = .{},
        \\        fn run(self: *@This()) !void {
        \\            try self.first.wait();
        \\            try self.last.wait();
        \\        }
        \\    };
        \\    var ctx = Context{ .last = .{ .count = 3 } };
        \\    invoke(Context.run, .{&ctx}) catch return 0;
        \\    return ctx.first.count * 10 + ctx.last.count;
        \\}
    ;
    const prefix = "pub const Delta = struct { n: u8 }; pub const delta = Delta{ .n = ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "options.zig", .bytes = prefix ++ "2 };" },
    };
    try tests.checkFiles(&s, &files, "start", 35);
    files[1].bytes = prefix ++ "6 };";
    try tests.checkFiles(&s, &files, "start", 79);
}

test "factory argument names a namespace member specialized with another factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Format(comptime n: usize) type {
        \\    return struct { pub const width = n; };
        \\}
        \\const Wide = Format(21);
        \\fn Pair(comptime T: type) type {
        \\    return struct { pub const width = T.width * 2; };
        \\}
        \\const Sizes = struct { pub const Large = Pair(Wide); };
        \\fn Row(comptime T: type) type {
        \\    return struct { pub fn size() usize { return T.width; } };
        \\}
        \\const R = Row(Sizes.Large);
        \\export fn start() usize { return R.size(); }
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "nested method initializes its captured record with a generic call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn empty(comptime R: type, _: anytype) R {
        \\    return .{ .a = @splat(0), .b = @splat(2) };
        \\}
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Pair = struct {
        \\            a: T,
        \\            b: T,
        \\            fn make() error{Bad}!Pair {
        \\                var p: Pair = empty(Pair, .{});
        \\                p.a[1] = 40;
        \\                return p;
        \\            }
        \\        };
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const p = Box([3]u8).Pair.make() catch return 0;
        \\    return p.a[1] + p.b[2];
        \\}
    , "start", 42);
}

test "nested method sizes an array through a captured type alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        pub const Format = T;
        \\        pub const Child = struct {
        \\            pub fn size() u8 {
        \\                const bytes: [Format.width]u8 = @splat(1);
        \\                return bytes.len;
        \\            }
        \\        };
        \\    };
        \\}
        \\const Small = struct { pub const width = 3; };
        \\const Large = struct { pub const width = 12; };
        \\const A = Box(Small);
        \\const B = Box(Large);
        \\export fn start() u8 { return A.Child.size() * 10 + B.Child.size(); }
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "nested method sizes an array through the outer factory's self alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Box(comptime n: usize) type {
        \\    return struct {
        \\        const Outer = @This();
        \\        pub const width: usize = n;
        \\        pub const Child = struct {
        \\            const width = 1;
        \\            pub fn size() u8 {
        \\                var bytes: [Outer.width]u8 = undefined;
        \\                bytes[0] = 2;
        \\                return @intCast(bytes.len + bytes[0]);
        \\            }
        \\        };
        \\    };
        \\}
        \\const B = Box(
    ;
    const tail =
        \\);
        \\export fn start() u8 { return B.Child.size(); }
    ;
    try tests.checkSource(&s, head ++ "40" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "17" ++ tail, "start", 19);
}

test "imported callback invoker resolves local self in the defining file" {
    var s = Session.init(gpa);
    defer s.deinit();
    const invoke = "pub fn invoke(comptime callback: anytype, arg: anytype) void { callback(arg); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u32 {
        \\    const Context = struct {
        \\        cell: lib.Cell,
        \\        fn bump(self: *@This()) void { self.cell.n += 7; }
        \\    };
        \\    var ctx: Context = .{ .cell = .{ .n = 35 } };
        \\    lib.invoke(Context.bump, &ctx);
        \\    return ctx.cell.n;
        \\}
        },
        .{ .path = "lib.zig", .bytes = "pub const Cell = struct { n: u32 };" ++ invoke },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Cell = struct { guard: u32 = 1, n: u32 };" ++ invoke;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "field type constant through a dereferenced pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\tokens: struct {
        \\    n: u32,
        \\    pub const empty: @This() = .{ .n = 42 };
        \\},
        \\const Box = @This();
        \\export fn start() u32 {
        \\    var box: Box = .{ .tokens = .{ .n = 3 } };
        \\    const p = &box.tokens;
        \\    p.* = .
    ;
    const tail =
        \\;
        \\    return box.tokens.n;
        \\}
    ;
    try tests.checkSource(&s, source ++ "empty" ++ tail, "start", 42);
    try testing.expectError(error.MissingMember, s.begin(source ++ "absent" ++ tail, "start"));
}

test "local record captures a tagged union with an optional self pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn follow(p: anytype) u32 {
        \\    return if (p.next == p) 42 else 1;
        \\}
        \\export fn start() u32 {
        \\    const U = union(enum) { const Self = @This(); n: u32, next: ?*Self };
        \\    const R = struct { u: U };
        \\    var r = R{ .u = U{ .next = null } };
        \\    if (r.u.next != null) return 2;
        \\    r.u.next = &r.u;
        \\    return follow(r.u.next.?);
        \\}
    , "start", 42);
}

test "reflected local fields keep nested captures and factory identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct { item: T }; }
        \\fn first(comptime T: type) type { return @typeInfo(T).@"struct".field_types[0]; }
        \\export fn start() u8 {
        \\    const A = struct { n: u8 };
        \\    const B = struct { a: A };
        \\    const C = struct { b: B };
        \\    if (first(first(C)) != A) return 1;
        \\    if (first(Box(B)) != B) return 2;
        \\    if (Box(A) == Box(B)) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "local error set member coerces to a record error union by set inclusion" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn read(x: anytype) u8 {
        \\    const r = x catch return 42;
        \\    return r.n;
        \\}
        \\export fn start() u8 {
        \\    const E = error{
    ;
    const tail =
        \\};
        \\    const R = struct { n: u8 };
        \\    const x: error{A}!R = E.A;
        \\    return read(x);
        \\}
    ;
    try tests.checkSource(&s, head ++ "A" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "A,B" ++ tail, "start"));
}

test "local method returns an alias of its own pointer-bearing record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const R = struct {
        \\        p: *bool,
        \\        const This = @This();
        \\        fn make(p: *bool) !This { return This{ .p = p }; }
        \\    };
        \\    var flag = true;
        \\    const r = R.make(&flag) catch return 0;
        \\    return @intFromBool(r.p.*);
        \\}
    , "start", 1);
}

test "local record defaults compare factory specializations by type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(value: T) Self { return .{ .raw = value }; }
        \\    };
        \\}
    };
    const head =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const Context = struct { item: lib.Cell(u8) = lib.Cell(
    ;
    const tail = ").init(42) }; const ctx = Context{}; return ctx.item.raw; }";
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = head ++ "u8" ++ tail }, lib }, "start", 42);
    try testing.expectError(error.TypeMismatch, s.beginFiles(&.{ .{ .path = "root.zig", .bytes = head ++ "i8" ++ tail }, lib }, "start"));

    const nested =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const n = 21;
        \\    const Context = struct { item: lib.Cell(u8) = lib.Cell(u8).init(n) };
        \\    const Pair = struct { a: Context = .{}, b: Context = .{} };
        \\    var pair = Pair{};
        \\    pair.a.item.raw += 1;
        \\    return pair.a.item.raw + pair.b.item.raw;
        \\}
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = nested }, lib }, "start", 43);
}

test "local record defaults permit a nested record initialized later" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { value: u8 };
        \\export fn start() u8 {
        \\    const Context = struct { item: Item = undefined, extra: u8 = 5 };
        \\    var ctx = Context{};
        \\    ctx.item = .{ .value = 37 };
        \\    return ctx.item.value + ctx.extra;
        \\}
    , "start", 42);
}

test "anonymous type arguments keep methods and captures distinct" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn apply(comptime f: fn (u8) u8, n: u8) u8 { return f(n); }
        \\fn invoke(n: u8, S: type) u8 { return apply(S.run, n); }
        \\export fn start() u8 {
        \\    const offset: u8 = 4 + 5;
        \\    const a = invoke(3, struct { fn run(n: u8) u8 { return n + offset; } });
        \\    const factor: u8 = 6;
        \\    return a + invoke(5, struct { fn run(n: u8) u8 { return n * factor; } });
        \\}
    , "start", 42);
}

test "nested value methods call a helper in their declaring namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    const Item = struct {
        \\        n: u8,
        \\        fn read(self: Item) u8 { return adjust(self.n); }
        \\    };
        \\    fn next() !?Item { return .{ .n = 40 }; }
        \\    fn adjust(n: u8) u8 { return n + 2; }
        \\};
        \\export fn start() u8 {
        \\    while (Outer.next() catch return 0) |item| return item.read();
        \\    return 1;
        \\}
    , "start", 42);
}

test "a nested method returns an iterator pointing back to its declaring record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { const Index = enum(u8) { x = 42, y = 7 }; };
        \\const Group = struct {
        \\    const Proto = struct {
        \\        value: u8,
        \\        const Item = struct { value: ?Node.Index };
        \\        const Iterator = struct {
        \\            proto: *const Proto,
        \\            fn next(self: @This()) ?Item {
        \\                const v: Node.Index = if (self.proto.value == 42) .x else .y;
        \\                return Item{ .value = v };
        \\            }
        \\        };
        \\        fn iterate(self: *const Proto) Iterator { return .{ .proto = self }; }
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const p = Group.Proto{ .value = 42 };
        \\    const it = p.iterate();
        \\    return @intFromEnum(it.next().?.value.?);
        \\}
    , "start", 42);
}

test "an erased tuple passes the same enum address through a global and a field" {
    const head =
        \\const Item = struct { n: u8, ptr: ?*anyopaque = null, word: usize = 0 };
        \\const Flag = enum(u8) { no, yes };
        \\var saved: usize = 0;
        \\fn Params(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| types[i] = param.?;
        \\    return @Tuple(&types);
        \\}
        \\fn run(function: anytype, args: Params(@TypeOf(function))) void {
        \\    const Args = @TypeOf(args);
        \\    const Handler = struct {
        \\        fn invoke(ctx: *const anyopaque) void {
        \\            const in: *const Args = @ptrCast(@alignCast(ctx));
        \\            @call(.auto, function, in.*);
        \\        }
        \\    };
        \\    Handler.invoke(&args);
        \\}
        \\export fn start() u8 {
        \\    const S = struct {
        \\        inline fn check(a: *Item, path: []const u8, b: *Flag) void {
        \\            b.* = .yes;
        \\            a.n += path[0];
    ;
    const tail =
        \\        }
        \\    };
        \\    var a = Item{ .n = 9 };
        \\    var b: Flag = .no;
        \\    run(S.check, .{ &a, "!", &b });
        \\    return a.n + @intFromEnum(b);
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ tail, "start", 43);
    try tests.checkSource(&s, head ++ "saved = @intFromPtr(b); a.word = @intFromPtr(b); if (a.word != saved) unreachable;" ++ tail, "start", 43);
}

test "an erased callback captures slice and enum parameter types across equal layout edits" {
    const head =
        \\fn ArgsTuple(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var fields: [params.len]type = undefined;
        \\    inline for (params, 0..) |arg, i| fields[i] = arg.?;
        \\    return @Tuple(&fields);
        \\}
        \\pub fn run(comptime f: anytype, args: ArgsTuple(@TypeOf(f))) u8 {
        \\    const Args = @TypeOf(args);
        \\    const Handler = struct {
        \\        fn invoke(ctx: *const anyopaque) u8 {
        \\            const ptr: *const Args = @ptrCast(@alignCast(ctx));
        \\            return @call(.auto, f, ptr.*);
        \\        }
        \\    };
        \\    return Handler.invoke(&args);
        \\}
    ;
    const bytes = head ++
        \\fn read(a: []const u8, b: []const u8) u8 { return a[1] + b[0]; }
        \\export fn start() u8 { return run(read, .{ "AB", "!" }); }
    ;
    const words = head ++
        \\fn read(a: []const u16, b: []const u8) u8 { return @as(u8, @intCast(a[1])) + b[0]; }
        \\export fn start() u8 {
        \\    const a = [_]u16{ 7, 9 };
        \\    return run(read, .{ &a, "!" });
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, bytes, "start", 99);
    try tests.checkSource(&s, words, "start", 42);
    const alias = head ++
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        n: T,
        \\        fn init(n: T) @This() { return .{ .n = n }; }
        \\    };
        \\}
        \\const Item = Box(u8);
        \\fn read(item: *Item, offset: u8) u8 { return item.n + offset; }
    ;
    const direct = alias ++ "export fn start() u8 {";
    const tail = " item = Item.init(39); return run(read, .{ &item, 3 }); }";
    try tests.checkSource(&s, direct ++ "var" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(direct ++ "const" ++ tail, "start"));
    const method = alias ++
        \\const Group = struct {
        \\    fn submit(_: *Group, f: anytype, args: ArgsTuple(@TypeOf(f))) u8 {
        \\        return @call(.auto, f, args);
        \\    }
        \\};
        \\fn forward(item: *
    ;
    const body_forward =
        \\Item) u8 {
        \\    var group: Group = .{};
        \\    return group.submit(read, .{ item, 4 });
        \\}
        \\export fn start() u8 {
        \\    var item = Item.init(39);
        \\    return forward(&item);
        \\}
    ;
    try tests.checkSource(&s, method ++ body_forward, "start", 43);
    try testing.expectError(error.TypeMismatch, s.begin(method ++ "const " ++ body_forward, "start"));
    const handle = head ++
        \\const Item = struct { buf: []u8, context: ?*anyopaque };
        \\var saved: usize = 0;
        \\fn read(item: *Item, offset: u8) u8 {
    ;
    const body =
        \\    return item.buf[0] + offset;
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u8{39};
        \\    var item = Item{ .buf = &buf, .context = null };
        \\    return run(read, .{ &item, 3 });
        \\}
    ;
    try tests.checkSource(&s, handle ++ body, "start", 42);
    try tests.checkSource(&s, handle ++ "saved = @intFromPtr(item.buf.ptr);" ++ body, "start", 42);
    const batch =
        \\const Batch = struct {
        \\    rows: [][2]u8,
        \\    n: u8,
        \\    fn read(b: Batch) u8 { return b.n; }
        \\};
        \\export fn start() u8 {
    ;
    const rows = " data = [_][2]u8{.{ 7, 9 }}; return @import(\"run.zig\").run(Batch.read, .{Batch{ .rows = &data, .n = 42 }}); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = batch ++ "var" ++ rows },
        .{ .path = "run.zig", .bytes = head },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = batch ++ "const" ++ rows;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    const tags =
        \\const Item = struct { n: u8 };
        \\const Index = enum(u8) { none = 255, _ };
        \\fn read(item: *Item, n: usize, kind: Kind, index: Index) u8 {
        \\    return item.n + @as(u8, @intCast(n)) + @intFromEnum(kind) + @intFromEnum(index);
        \\}
        \\export fn start() u8 {
        \\    var item = Item{ .n = 2 };
        \\    return run(read, .{ &item, 5, .last, @as(Index, @fromBackingInt(4)) });
        \\}
    ;
    try tests.checkSource(&s, head ++ "const Kind = enum(u8) { first = 7, last = 31 };" ++ tags, "start", 42);
    try tests.checkSource(&s, head ++ "const Kind = enum(u8) { first = 31, last = 7 };" ++ tags, "start", 18);
    try tests.checkSource(&s, bytes, "start", 99);
}

test "an erased callback tuple preserves an imported union factory argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Message = lib.Message(u8, u32, .{});
        \\fn ArgsTuple(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var fields: [params.len]type = undefined;
        \\    inline for (params, 0..) |arg, i| fields[i] = arg.?;
        \\    return @Tuple(&fields);
        \\}
        \\fn run(comptime f: anytype, args: ArgsTuple(@TypeOf(f))) u8 {
        \\    const Args = @TypeOf(args);
        \\    const Handler = struct {
        \\        fn invoke(ctx: *const anyopaque) u8 {
        \\            const ptr: *const Args = @ptrCast(@alignCast(ctx));
        \\            return @call(.auto, f, ptr.*);
        \\        }
        \\    };
        \\    return Handler.invoke(&args);
        \\}
        \\fn read(n: u8, msg: Message) u8 { return n + msg.request.n; }
        \\export fn start() u8 {
        \\    const msg = Message.get() catch return 0;
        \\    return run(read, .{ 3, msg });
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Options = struct {};
        \\pub fn Message(comptime T: type, comptime U: type, opts: Options) type {
        \\    _ = opts;
        \\    return union(enum) {
        \\        request: Request,
        \\        response: Response,
        \\        pub const Request = struct { n: T };
        \\        pub const Response = struct { n: U };
        \\        pub fn get() error{Bad}!@This() { return .{ .request = .{ .n = 39 } }; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    const mismatch = try std.mem.replaceOwned(u8, gpa, files[0].bytes, "Message.get()", "lib.Message(i8, u32, .{}).get()");
    defer gpa.free(mismatch);
    files[0].bytes = try gpa.dupeSentinel(u8, mismatch, 0);
    defer gpa.free(files[0].bytes);
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "an erased tuple lends both a record pointer and a copied context to an inline callback" {
    const head =
        \\fn ArgsTuple(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var fields: [params.len]type = undefined;
        \\    inline for (params, 0..) |arg, i| fields[i] = arg.?;
        \\    return @Tuple(&fields);
        \\}
        \\const Item = struct { n: usize, detail: @import("detail.zig").Detail = .{ .x = 1 } };
        \\const Handle = struct { ctx: ?*anyopaque, step: u8 };
        \\var saved: usize = 0;
        \\inline fn add(item: *Item, h: Handle) !void {
        \\    if (h.ctx != null) return error.Bad;
        \\    item.n += h.step;
    ;
    const tail =
        \\}
        \\fn run(comptime f: anytype, args: ArgsTuple(@TypeOf(f))) error{Bad}!void {
        \\    const Args = @TypeOf(args);
        \\    const Handler = struct {
        \\        fn invoke(src: *const anyopaque) error{Bad}!void {
        \\            const in: *const Args = @ptrCast(@alignCast(src));
        \\            return @call(.auto, f, in.*);
        \\        }
        \\    };
        \\    return Handler.invoke(&args);
        \\}
        \\export fn start() usize {
        \\    var item = Item{ .n = 39 };
        \\    const h = Handle{ .ctx = null, .step = 3 };
        \\    run(add, .{ &item, h }) catch return 1;
        \\    return item.n;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ tail },
        .{ .path = "detail.zig", .bytes = "pub const Detail = struct { x: u8 };" },
    };
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "saved = @intFromPtr(item);" ++ tail;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a projected constant capture preserves the local layout through a reflected argument tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { const number = 19; };
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var fields: [params.len]type = undefined;
        \\    inline for (params, 0..) |arg, i| fields[i] = arg.?;
        \\    return @Tuple(&fields);
        \\}
        \\fn run(f: anytype, args: Args(@TypeOf(f))) u8 {
        \\    const T = @TypeOf(args);
        \\    return args[0].value + @sizeOf(T);
        \\}
        \\export fn start() u8 {
        \\    const n = Options.number;
        \\    const Context = struct { value: u8 = 42, fn read(_: *@This()) u8 { return n; } };
        \\    var ctx: Context = .{};
        \\    return run(Context.read, .{&ctx});
        \\}
    , "start", 50);
}

test "local context captures a factory self pointer and the argument tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var fields: [params.len]type = undefined;
        \\    inline for (params, 0..) |arg, i| fields[i] = arg.?;
        \\    return @Tuple(&fields);
        \\}
        \\const Input = struct { n: u8 };
        \\fn process(input: Input, scale: u8) u8 { return input.n * scale; }
        \\fn Box(T: type) type {
        \\    return struct {
        \\        n: T,
        \\        const Self = @This();
        \\        fn read(self: *Self, f: anytype, args: Args(@TypeOf(f))) u8 {
        \\            const Context = struct {
        \\                box: *Self,
        \\                args: @TypeOf(args),
        \\                fn start(ptr: *const anyopaque) u8 {
        \\                    const ctx: *const @This() = @ptrCast(@alignCast(ptr));
        \\                    return @call(.auto, f, ctx.args);
        \\                }
        \\            };
        \\            const ctx: Context = .{ .box = self, .args = args };
        \\            return ctx.box.n + ctx.args[1] + Context.start(&ctx);
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var box: Box(u8) = .{ .n = 18 };
        \\    return box.read(process, .{ .{ .n = 7 }, 3 });
        \\}
    , "start", 42);
}

test "a nested method parameter resolves the outer record and its edited default" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const Outer = struct { const Options = struct { n: u8 = ";
    const tail =
        \\ };
        \\    const Inner = struct { fn read(arg: Options) u8 { return arg.n; } };
        \\};
        \\export fn start() u8 { return Outer.Inner.read(.{}); }
    ;
    try tests.checkSource(&s, head ++ "42" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "71" ++ tail, "start", 71);
}

test "local field type queries a mutable capture without evaluating arithmetic" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var x: u8 = 42;
        \\    _ = &x;
        \\    const S = struct { n: @TypeOf(x + 250) };
        \\    const value: S = .{ .n = x };
        \\    return value.n;
        \\}
    , "start", 42);
}

test "local method returns initialized bytes alongside an undefined array of types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn read() u8 {
        \\            const item = Item.make();
        \\            return first(item.bytes[1..4]);
        \\        }
        \\        fn first(bytes: anytype) u8 { return bytes[0]; }
        \\        const Item = struct {
        \\            types: [3]type,
        \\            bytes: [5]u8,
        \\            fn make() @This() {
        \\                comptime var item: Item = undefined;
        \\                item.bytes = @splat(42);
        \\                return item;
        \\            }
        \\        };
        \\    };
        \\    return S.read();
        \\}
    , "start", 42);
}

test "a nested union alias resolves its qualified tag enum across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const Tags = struct { const Op = enum(u8) { ";
    const tail =
        \\ }; };
        \\const Context = struct {
        \\    const Ops = struct { const Op = union(Tags.Op) { a: u32, b: u32 }; };
        \\};
        \\fn use(comptime T: type) u32 {
        \\    const op = T{ .b = 42 };
        \\    return op.b + @backingInt(@as(Tags.Op, op));
        \\}
        \\export fn start() u32 { const Op = Context.Ops.Op; return use(Op); }
    ;
    try tests.checkSource(&s, head ++ "a = 3, b = 19" ++ tail, "start", 61);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "b = 19, a = 3" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "a = 3, b = 28" ++ tail, "start", 70);
}

test "a pointer field resolves the record in its enclosing namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Other = struct { n: u32 };
        \\const Outer = struct {
        \\    const State = struct { n: u32 };
        \\    const Child = struct { ptr: *State };
        \\};
    ;
    const tail =
        \\fn read(p: *Input) u32 {
        \\    const child = Outer.Child{ .ptr = p };
        \\    return child.ptr.n;
        \\}
        \\export fn start() u32 { var state = Input{ .n = 42 }; return read(&state); }
    ;
    const good = head ++ "const Input = Outer.State;" ++ tail;
    try tests.checkSource(&s, good, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const Input = Other;" ++ tail, "start"));
    try tests.checkSource(&s, good, "start", 42);
}

test "generic slices of a nested union follow edits to the qualified enum's tag layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    const tail =
        \\const Context = struct {
        \\    const Ops = struct { const Op = union(Tags.Op) { a: u32, b: u32 }; };
        \\};
        \\fn view(comptime T: type, data: []T) []T { return data; }
        \\export fn start() u32 {
        \\    const Op = Context.Ops.Op;
        \\    var buf: [2]Op = undefined;
        \\    const items = view(Op, &buf);
        \\    items[0] = .{ .a = 13 };
        \\    items[1] = .{ .b = 29 };
        \\    return items[0].a + items[1].b;
        \\}
    ;
    const dense = "const Tags = struct { const Op = enum(u8) { a, b }; };";
    try tests.checkSource(&s, dense ++ tail, "start", 42);
    try tests.checkSource(&s, "const Tags = struct { const Op = enum(u8) { a = 1, b = 3 }; };" ++ tail, "start", 42);
    try tests.checkSource(&s, "const Tags = struct { const Op = enum(u32) { a = 1, b = 769 }; };" ++ tail, "start", 42);
    try tests.checkSource(&s, dense ++ tail, "start", 42);
}

test "union scope keeps explicit tag in a payloadless method result" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\inline fn peer(a: anytype, b: anytype) u8 {
        \\    const T = @TypeOf(a, b);
        \\    return readTag(T, a, b);
        \\}
        \\fn readTag(comptime T: type, a: T, b: T) u8 {
        \\    const E = @typeInfo(T).@"union".tag_type.?;
        \\    return if (@as(E, a) == @as(E, b)) @intFromEnum(@as(E, b)) else 0;
        \\}
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const Tag = enum(u8) { idle = 105 };
        \\        const Data = union(Tag) {
        \\            idle: void,
        \\            fn make(bytes: []const u8) Data { _ = bytes; return @unionInit(Data,
    ;
    const suffix =
        \\            , {}); }
        \\        };
        \\        fn read() u8 {
        \\            var d = Data.make(&[_]u8{});
        \\            _ = &d;
        \\            return peer(Tag.idle, d);
        \\        }
        \\    };
        \\    return S.read();
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "\"idle\"" ++ suffix, "start", 105);
    try testing.expectError(error.MissingMember, s.begin(prefix ++ "\"busy\"" ++ suffix, "start"));
}

test "union scope rejects unrelated tag peers with identical names and values" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const E = enum(u8) { idle = 105 };
        \\    const Other = enum(u8) { idle = 105 };
        \\    const U = union(E) { idle: void };
        \\    const u: U = .{ .idle = {} };
        \\    return @sizeOf(@TypeOf(u,
    ;
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "Other.idle)); }", "start"));
}

test "union scope qualifies a nested enum method" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Dep = enum {
        \\        git, http,
        \\        const Dep = @This();
        \\        const Version = union(Dep) {
        \\            git: Git, http: void,
        \\            const Git = enum {
        \\                branch, tag,
        \\                fn frozen(self: Git) bool { return self == .tag; }
        \\            };
        \\        };
        \\    };
        \\    var a: Dep.Version.Git = .tag;
        \\    var b: Dep.Version.Git = .branch;
        \\    return if (a.frozen() and !b.frozen()) 42 else 0;
        \\}
    , "start", 42);
}

test "union scope measures self pointers through a type parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(comptime T: type) u8 { return @sizeOf(T); }
        \\export fn start() u8 {
        \\    const U = union { x: *@This() };
        \\    return size(U);
        \\}
    , "start", 8);
}

test "union scope resolves struct factory fields with self pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(comptime T: type) u8 { return @sizeOf(T); }
        \\export fn start() u8 {
        \\    const U = struct {
        \\        fn H(comptime T: type) type { return struct { x: T }; }
        \\        f0: H(*@This()), f1: H(**@This()),
        \\    };
        \\    return size(U);
        \\}
    , "start", 16);
}

test "union scope resolves factory fields with self pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn size(comptime T: type) u8 { return @sizeOf(T); }
        \\export fn start() u8 {
        \\    const U = union {
        \\        fn H(comptime T: type) type { return struct { x: T, y: u16 }; }
        \\        f0: H(*@This()), f1: H(
    ;
    const tail =
        \\        ),
        \\    };
        \\    return size(U);
        \\}
    ;
    try tests.checkSource(&s, head ++ "***@This()" ++ tail, "start", 24);
    try testing.expectError(error.UnsupportedSignature, s.begin(head ++ "@This()" ++ tail, "start"));
}

test "local array defaults snapshot before a receiver writes through the field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u32 {
        \\    const S = struct {
        \\        arr: [2]u32 = .{ 3,
    ;
    const tail =
        \\        },
        \\        fn change(self: *@This()) u32 {
        \\            const old = self.arr;
        \\            self.arr[1] = 9;
        \\            return old[0] + old[1] * 10;
        \\        }
        \\    };
        \\    var value = S{};
        \\    const result = value.change();
        \\    return result + value.arr[1];
        \\}
    ;
    try tests.checkSource(&s, head ++ "4" ++ tail, "start", 52);
    try tests.checkSource(&s, head ++ "7" ++ tail, "start", 82);
}

test "constant tuple checks each function in its declaring namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u32 {
        \\    const Ops = struct {
        \\        const Table = struct { (fn () u32), (fn (u32) u32) };
        \\        fn seed() u32 { return 19; }
        \\        fn twice(n: u32) u32 { return n * 2; }
        \\        const ops: Table =
    ;
    const tail =
        \\    };
        \\    const n = Ops.ops[0]();
        \\    return Ops.ops[1](n + 2);
        \\}
    ;
    try tests.checkSource(&s, head ++ ".{ seed, twice };" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ ".{ seed, seed };" ++ tail, "start"));
}

test "array elements keep local factory defaults across specializations and edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn A() type { return struct { a: u8 =
    ;
    const tail =
        \\        }; }
        \\        fn B(comptime n: u8) type { return struct { a: u8 = n }; }
        \\    };
        \\    const x = [_]S.A(){.{}};
        \\    const y = [_]S.B(3){.{}};
        \\    const z = [_]S.B(7){.{}};
        \\    if (@TypeOf(y[0]) != S.B(3)) return 1;
        \\    if (@TypeOf(y[0]) == @TypeOf(z[0])) return 0;
        \\    return x[0].a + y[0].a * 10 + z[0].a;
        \\}
    ;
    try tests.checkSource(&s, head ++ "0" ++ tail, "start", 37);
    try tests.checkSource(&s, head ++ "5" ++ tail, "start", 42);
}

test "callback parameters distinguish equal-shaped owners without laying out their wide fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u32 {
        \\    const A = struct { const F = ?*const fn (@This()) void; bits: u321 };
        \\    const B = struct { const F = ?*const fn (@This()) void; bits: u321 };
        \\    const f:
    ;
    const tail =
        \\.F = @ptrFromInt(0x100000);
        \\    if (@TypeOf(f.?) == *const fn (A) void) return 41;
        \\    if (@TypeOf(f.?) == *const fn (B) void) return 42;
        \\    return 0;
        \\}
    ;
    try tests.checkSource(&s, head ++ " A" ++ tail, "start", 41);
    try tests.checkSource(&s, head ++ " B" ++ tail, "start", 42);
}

test "aligned union self pointer survives replacement but a by-value cycle fails" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u32 {
        \\    const U = union { next:
    ;
    const tail =
        \\@This() };
        \\    var a: U = undefined;
        \\    var b: U = undefined;
        \\    a = .{ .next = &a };
        \\    if (a.next != &a) return 1;
        \\    a = .{ .next = &b };
        \\    return if (a.next == &b) 37 else 2;
        \\}
    ;
    try tests.checkSource(&s, head ++ "*align(1) " ++ tail, "start", 37);
    try testing.expectError(error.UnsupportedUnionType, s.begin(head ++ tail, "start"));
}

test "captured pointer types keep explicit alignment through a const borrow" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u32 {
        \\    const A = *u32;
        \\    const B = *align(
    ;
    const tail =
        \\) u32;
        \\    const S = struct {
        \\        fn read() u32 {
        \\            comptime if (A == B) unreachable;
        \\            var x: u32 = 37;
        \\            const p: A = &x;
        \\            const q: *const A = &p;
        \\            const r: *const B = q;
        \\            comptime if (@TypeOf(r.*) != B) unreachable;
        \\            if (q != r) unreachable;
        \\            const other: B = p;
        \\            if (r == &other) unreachable;
        \\            return r.*.*;
        \\        }
        \\    };
        \\    return S.read();
        \\}
    ;
    try tests.checkSource(&s, head ++ "@alignOf(u32)" ++ tail, "start", 37);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "8" ++ tail, "start"));
}

test "method parameter follows the imported field width across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const types = @import("types.zig");
        \\export fn start() u32 {
        \\    var a: struct {
        \\        n: u32,
        \\        fn add(self: *@This(), x: @FieldType(types.Cell, "n")) void { self.n += x +% 1; }
        \\    } = .{ .n = 42 };
        \\    a.add(255);
        \\    return a.n / 2;
        \\}
    };
    var files = [_]Session.Source{ root, .{ .path = "types.zig", .bytes = "pub const Cell = extern struct { n: u8 };" } };
    try tests.checkFiles(&s, &files, "start", 21);
    files[1].bytes = "pub const Cell = extern struct { n: u16 };";
    try tests.checkFiles(&s, &files, "start", 149);
}

test "anonymous storage methods keep distinct receivers across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u32 {
        \\    var a: struct {
        \\        n: u32,
        \\        fn add(self: *@This()) void { self.n += 2; }
        \\    } = .{ .n = 10 };
        \\    const b: struct {
        \\        n: u32,
        \\        fn add(self: *const @This()) u32 { return self.n +
    ;
    const tail =
        \\; }
        \\    } = .{ .n = 21 };
        \\    a.add();
        \\    return a.n + b.add();
        \\}
    ;
    try tests.checkSource(&s, head ++ " 9" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ " 5" ++ tail, "start", 38);
}

test "nested array defaults resolve a later sibling on repeated calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() usize {
        \\    const S = struct {
        \\        const A = struct {
        \\            c: B =
    ;
    const middle =
        \\{},
        \\            pub fn d() void { var f: A = .{}; f.e(); }
        \\            pub fn e(g: A) void { if (g.c.buffer.len != 255) unreachable; }
        \\        };
        \\        const C = struct { buffer: [255]u8 = undefined };
        \\        const B = struct { buffer: [
    ;
    const tail =
        \\]u8 = undefined };
        \\    };
        \\    comptime { S.A.d(); S.A.d(); }
        \\    return 1;
        \\}
    ;
    const valid = head ++ "B" ++ middle ++ "255" ++ tail;
    try tests.checkSource(&s, valid, "start", 1);
    var fresh = Session.init(gpa);
    defer fresh.deinit();
    for ([_]*Session{ &s, &fresh }) |session| {
        try testing.expectError(error.ReachedUnreachable, session.begin(head ++ "B" ++ middle ++ "17" ++ tail, "start"));
    }
    try tests.checkSource(&s, valid, "start", 1);
    try testing.expectError(error.UnsupportedDeclaration, s.begin(head ++ "C" ++ middle ++ "255" ++ tail, "start"));
}

test "returned function pointers retain the enclosing specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type) *const fn (u8) u8 {
        \\    const S = struct {
        \\        fn get(x: u8) u8 { return x + @sizeOf(T); }
        \\    };
        \\    return S.get;
        \\}
        \\export fn start() u8 {
        \\    const a = make(u16);
        \\    const b = make(u64);
        \\    return a(1) * 10 + b(4);
        \\}
    , "start", 42);
}

test "returned type functions retain the enclosing specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct {
        \\    fn make(comptime T: type) fn () type {
        \\        return (struct { fn get() type { return T; } }).get;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const a = S.make(u16);
        \\    const b = S.make(u64);
        \\    if (a() != u16 or b() != u64) @compileError("wrong capture");
        \\    return @sizeOf(S.make(u32)());
        \\}
    , "start", 4);
}

test "saved member functions keep their namespace and explicit argument order" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Item = struct {
        \\    x: u8,
        \\    fn member(item: Item, y: u8, z: u8) u8 { return item.x + y * 2 + z; }
        \\};
        \\const Other = struct {
        \\    fn member(item: Item, y: u8, z: u8) u8 { return item.x + y + z * scale; }
        \\};
        \\export fn start() u8 {
        \\    const item = Item{ .x = 7 };
        \\    const first = Item.member;
        \\    const second = Other.member;
        \\    return first(item, 3, 5) + second(item, 2, 4);
        \\}
    ;
    try tests.checkSource(&s, body ++ "const scale = 3;", "start", 39);
    try tests.checkSource(&s, body ++ "const scale = 5;", "start", 47);
}

test "a local extern prototype and a named function pointer call the same export" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        extern fn adjust(u8) u8;
        \\        const indirect = @extern(*const fn (u8) callconv(.c) u8, .{ .name = "adjust" });
        \\        fn sibling() u8 { return @This().adjust(9); }
        \\    };
        \\    const saved = S.indirect;
        \\    return S.adjust(5) + S.indirect(7) + S.sibling() + saved(11);
        \\}
    ;
    try tests.checkSource(&s, body ++ "export fn adjust(x: u8) u8 { return x + 7; }", "start", 60);
    try tests.checkSource(&s, body ++ "export fn adjust(x: u8) u8 { return x * 3; }", "start", 96);
    try testing.expectError(error.MissingSymbol, s.compile(body, "start"));
}

test "implicit pointers to local exports and externs require the C convention" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const A = struct { export fn bump(x: u8) u8 { return x + 5; } };
        \\    const B = struct { extern fn bump(u8) u8; };
        \\    var f: *const fn (u8)
    ;
    const tail =
        \\ u8 = A.bump;
        \\    _ = &f;
        \\    var g: *const fn (u8) callconv(.c) u8 = B.bump;
        \\    _ = &g;
        \\    return f(2) + g(9);
        \\}
    ;
    try tests.checkSource(&s, head ++ " callconv(.c)" ++ tail, "start", 21);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ tail, "start"));
}

test "callback address constants observe edits to the masked address" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const P = *const fn (*anyopaque) callconv(.c) void;
        \\const address = bits() & ~@as(usize, 15);
        \\const callback = @as(P, @ptrFromInt(address));
        \\fn read(p: P) usize { return @intFromPtr(p); }
        \\export fn start() usize { return read(callback); }
    ;
    try tests.checkSource(&s, body ++ "fn bits() usize { return 87; }", "start", 80);
    try tests.checkSource(&s, body ++ "fn bits() usize { return 179; }", "start", 176);
}

test "an explicitly cast callback still checks the nominal opaque argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const C = struct {
        \\        const Arg = opaque {};
        \\        const Other = opaque {};
        \\        ptr: *Arg,
        \\        apply: *const fn (*
    ;
    const tail =
        \\) void,
        \\    };
        \\    const S = struct {
        \\        x: u8,
        \\        fn bump(self: *@This()) void { self.x += 7; }
        \\    };
        \\    var value = S{ .x = 9 };
        \\    var c = C{ .ptr = @ptrCast(&value), .apply = @ptrCast(&S.bump) };
        \\    c.apply(c.ptr);
        \\    return value.x;
        \\}
    ;
    try tests.checkSource(&s, head ++ "Arg" ++ tail, "start", 16);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
}

test "bare C function parameters accept local extern declarations and dereferenced symbols" {
    var s = Session.init(gpa);
    defer s.deinit();
    const apply =
        \\fn apply(f: fn (u8) callconv(.c) u8, x: u8) u8 {
        \\    if (@TypeOf(f) != fn (u8) callconv(.c) u8) @compileError("expected bare function");
        \\    return f(x);
        \\}
        \\export fn add(x: u8) u8 { return x + 5; }
        \\export fn start() u8 {
    ;
    try tests.checkSource(&s, apply ++
        \\    const a = apply(struct { extern fn add(u8) u8; }.add, 7);
        \\    const b = apply(@extern(*const fn (u8) callconv(.c) u8, .{ .name = "add" }).*, 21);
        \\    return a + b;
        \\}
    , "start", 38);
    try testing.expectError(error.TypeMismatch, s.begin(apply ++ "return apply(struct { extern fn add(u16) u8; }.add, 7); }", "start"));
}

test "lazy defaults keep literal fields known across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn start() u8 {
        \\    const R = struct { a: u8 = base, b: u8 };
        \\    const r = R{ .b = 5 };
        \\    if (r.a + r.b != expected) @compileError("lost constant");
        \\    var changed = r;
        \\    changed.b = 7;
        \\    return changed.a + changed.b;
        \\}
    ;
    try tests.checkSource(&s, "const base = 11; const expected = 16;" ++ body, "start", 18);
    try testing.expectError(error.ComptimeError, s.begin("const base = 29; const expected = 16;" ++ body, "start"));
    try tests.checkSource(&s, "const base = 29; const expected = 34;" ++ body, "start", 36);
}

test "lazy defaults project a sibling constant without demanding other field bodies" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn start() usize {
        \\    const Case = struct {
        \\        const This = @This();
        \\        const S = struct { a: usize = base, b: fn () void = This.unused };
        \\        const item: S = .{};
        \\        fn unused() void { @compileError("unused"); }
        \\        fn get() usize { return item.a; }
        \\    };
        \\    return Case.get();
        \\}
    ;
    try tests.checkSource(&s, "const base = 13;" ++ body, "start", 13);
    try tests.checkSource(&s, "const base = 31;" ++ body, "start", 31);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, "const base = 31; const extra = 0;" ++ body, "start", 31);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "lazy defaults inspect a field call type without evaluating the receiver" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn start() u32 {
        \\    const S = struct {
        \\        x: u32 = blk: { _ = @TypeOf(make().callback()); break :blk base; },
        \\        callback: *const fn () void = undefined,
        \\        fn make() @This() { return .{}; }
        \\    };
        \\    var s: S = .{};
        \\    _ = &s;
        \\    return s.x;
        \\}
    ;
    try tests.checkSource(&s, "const base = 91;" ++ body, "start", 91);
    try tests.checkSource(&s, "const base = 58;" ++ body, "start", 58);
}

test "lazy defaults call the captured record constructor" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn start() u16 {
        \\    const Y = struct {
        \\        a: u16, b: bool,
        \\        fn init() @This() { return .{ .a = base, .b = true }; }
        \\    };
        \\    const X = struct { y: Y = Y.init() };
        \\    const x = X{};
        \\    if (!x.y.b) return 0;
        \\    return x.y.a;
        \\}
    ;
    try tests.checkSource(&s, "const base = 317;" ++ body, "start", 317);
    try tests.checkSource(&s, "const base = 531;" ++ body, "start", 531);
}

test "lazy defaults retain packed field identity and independent constructor values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u32 {
        \\    const Z = packed struct { n: u32 };
        \\    const Y = struct {
        \\        a: Z, b: Z,
        \\        fn init() @This() { return .{
        \\            .a = @as(Z, @bitCast(@as(u32, 741))),
        \\            .b = @as(Z, @bitCast(@as(u32, 39))),
        \\        }; }
        \\    };
        \\    const X = struct { y: Y = Y.init() };
        \\    const x = X{};
        \\    return x.y.a.n - x.y.b.n;
        \\}
    , "start", 702);
}

test "assignment resolves a declaration literal in an anonymous field across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Box = struct {
        \\    state: struct {
        \\        n: u8,
        \\        const ready: @This() = .{ .n =
    ;
    const tail =
        \\        };
        \\    },
        \\};
        \\fn change(box: *Box) void { box.state = .ready; }
        \\export fn start() u8 {
        \\    var box: Box = .{ .state = .{ .n = 5 } };
        \\    change(&box);
        \\    return box.state.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ "42" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "17" ++ tail, "start", 17);
}

test "record declaration literals replay their own members and static results" {
    const prefix =
        \\export fn start() u8 {
        \\    const A = struct { x: u8, const item: @This() = .{ .x = 7 }; };
        \\    const B = struct {
        \\        x: u8,
        \\        const item: ?@This() = .{ .x =
    ;
    const suffix =
        \\        };
        \\        fn make() *const @This() { return &.{ .x = 31 }; }
        \\    };
        \\    const a: A = .item;
        \\    const b: ?B = .item;
        \\    const c: *const B = .make();
        \\    return a.x + b.?.x + c.x;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ "5" ++ suffix, "start", 43);
    const edited = prefix ++ "19" ++ suffix;
    try tests.checkSource(&s, edited, "start", 57);
    try tests.checkSource(&s, "const pad = 1;\n" ++ edited, "start", 57);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "an early return leaves the field type for a record declaration literal" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const Value = struct { n: u8, const default: Value = .{ .n = ";
    const tail =
        \\ }; };
        \\const Result = struct { value: Value };
        \\fn read(fail: bool) error{Bad}!Result {
        \\    return .{ .value = if (fail) return error.Bad else .default };
        \\}
        \\fn get(fail: bool) u8 { return (read(fail) catch return 2).value.n; }
        \\export fn start() u8 { return get(false) + get(true); }
    ;
    try tests.checkSource(&s, head ++ "40" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "17" ++ tail, "start", 19);
}

test "file record literal invalidates a caller even when the layout stays the same" {
    const prefix = "const S = struct { x: u8, const item: *const @This() = &.{ .x = ";
    const suffix =
        \\ }; };
        \\export fn start() u8 { const value: *const S = .item; return value.x; }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ "21" ++ suffix, "start", 21);
    try tests.checkSource(&s, prefix ++ "38" ++ suffix, "start", 38);
    try testing.expectEqual(0, s.committed.?.reused);
}

test "nested record constants bind the self type and observe the outer declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Op = struct {
        \\    const Index = enum(u32) { none = 21, other = 7, _ };
        \\    const List = struct {
        \\        head: Index,
        \\        tail: Index,
        \\        const empty:
    ;
    const tail =
        \\ };
        \\    };
        \\};
        \\const Batch = struct { list: Op.List };
        \\fn init() Batch { return .{ .list = .empty }; }
        \\export fn start() u32 {
        \\    const b = init();
        \\    return @backingInt(b.list.head) + @backingInt(b.list.tail);
        \\}
    ;
    try tests.checkSource(&s, head ++ "List = .{ .head = .none, .tail = .none" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "List = .{ .head = .none, .tail = .other" ++ tail, "start", 28);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Batch = .{ .head = .none, .tail = .other" ++ tail, "start"));
}

test "record declaration literals concatenate typed arrays with tuple tails" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Table = struct {
        \\    codes: [5]u16,
        \\    widths: [5]u4,
        \\    const init: Table = .{
        \\        .codes = @as([3]u16, undefined) ++ .{ 513, 7 },
        \\        .widths = @as([4]u4, @splat(3)) ++ .{12},
        \\    };
        \\};
        \\export fn start() u16 {
        \\    var a: Table = .init;
        \\    a.codes[0] = 19;
        \\    if (a.widths[3] != 3 or a.widths[4] != 12) return 1;
        \\    return a.codes[0] + a.codes[3] - a.codes[4];
        \\}
    , "start", 525);
}

test "record declaration literals preserve ordered array elements across imported edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const offsets = @import("offsets.zig");
        \\const Decode = struct {
        \\    entries: [3]u32,
        \\    const init: Decode = .{ .entries = .{ offsets.first, offsets.next, offsets.last } };
        \\};
        \\const State = struct { decode: Decode };
        \\export fn start() u32 {
        \\    const s: State = .{ .decode = .init };
        \\    return s.decode.entries[0] * 100 + s.decode.entries[1] * 10 + s.decode.entries[2];
        \\}
    ;
    const prefix = "pub const first = 1; pub const last = 8; pub const next = ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "offsets.zig", .bytes = prefix ++ "4;" },
    };
    try tests.checkFiles(&s, &files, "start", 148);
    files[1].bytes = prefix ++ "7;";
    try tests.checkFiles(&s, &files, "start", 178);
}

test "nested declaration literals fold qualified calls in the defining file" {
    var s = Session.init(gpa);
    defer s.deinit();
    const lib =
        \\const helpers = @import("helpers.zig");
        \\const State = struct { bytes: [9]u8, offset: usize };
        \\pub const R = struct {
        \\    state: State,
        \\    pub const empty: R = .{ .state = .{ .bytes = undefined, .offset = helpers.math.limit(usize) } };
        \\};
    ;
    const root =
        \\const R = @import("lib.zig").R;
        \\const Worker = struct { r: R, id: u8 };
        \\export fn start() usize {
        \\    const w: Worker = .{ .r = .empty, .id = 7 };
        \\    return w.r.state.offset + w.id;
        \\}
    ;
    const helper = "pub const math = struct { pub fn limit(comptime T: type) T { return ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib },
        .{ .path = "helpers.zig", .bytes = helper ++ "50; } };" },
    };
    try tests.checkFiles(&s, &files, "start", 57);
    files[2].bytes = helper ++ "35; } };";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "imported record declaration literals recheck value, visibility and nominal type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Other = struct { n: u8 };
        \\pub const Stamp = struct { n: u8,
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Stamp = @import("stamp.zig").Stamp;
        \\fn read() Stamp { return .zero; }
        \\export fn start() u8 { return read().n; }
        },
        .{ .path = "stamp.zig", .bytes = prefix ++ "pub const zero: Stamp = .{ .n = 0 }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 0);
    files[1].bytes = prefix ++ "pub const zero: Stamp = .{ .n = 37 }; };";
    try tests.checkFiles(&s, &files, "start", 37);
    files[1].bytes = prefix ++ "const zero: Stamp = .{ .n = 37 }; };";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
    files[1].bytes = prefix ++ "pub const zero: Other = .{ .n = 37 }; };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = prefix ++ "pub const zero: @This() = .{ .n = 53 }; };";
    try tests.checkFiles(&s, &files, "start", 53);

    files[0].bytes =
        \\const Stamp = @import("stamp.zig").Stamp;
        \\export fn start() u8 {
        \\    var value: Stamp = .zero;
        \\    value.n += 1;
        \\    return value.n;
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 54);
}

test "file declaration literals resolve qualified annotations in the defining file" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\export fn start() u8 { return @import("stamp.zig").read(); }
        },
        .{ .path = "stamp.zig", .bytes =
        \\const Stamp = @This();
        \\const api = @import("api.zig");
        \\n: u8,
        \\pub const zero: api.Stamp = .{ .n = 37 };
        \\pub fn read() u8 { const value: Stamp = .zero; return value.n; }
        },
        .{ .path = "api.zig", .bytes = "pub const Stamp = @import(\"stamp.zig\");" },
    };
    try tests.checkFiles(&s, &files, "start", 37);
    files[2].bytes = "pub const Stamp = struct { n: u8 };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "record declaration literals reject a different owner with the same fields" {
    inline for (.{ ".item", ".make()" }) |rhs| {
        var s = Session.init(gpa);
        defer s.deinit();
        try testing.expectError(error.TypeMismatch, s.begin(
            \\const Other = struct { x: u8 };
            \\export fn start() u8 {
            \\    const S = struct {
            \\        x: u8,
            \\        const item: Other = .{ .x = 5 };
            \\        fn make() Other { return .{ .x = 9 }; }
            \\    };
            \\    const value: S =
        ++ rhs ++ "; return value.x; }", "start"));
    }
}

test "nested enum resolves its own tag alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const S = struct { const E = enum(E.IntTag) { const IntTag = u16; a, b }; };
        \\    const val: S.E = .b;
        \\    return @sizeOf(S.E) + @backingInt(val);
        \\}
    , "start", 3);
}

test "nested pointer alias calls a sibling type function" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const S = struct {
        \\        fn T() type { return struct { _: i32 }; }
        \\        const P = *align(@alignOf(T())) [@sizeOf(T())]u8;
        \\    };
        \\    return @alignOf(S.P);
        \\}
    , "start", 8);
}

test "self reference through fn ptr field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const A = struct { f: *const fn (A) u8, n: u8 };
        \\        fn foo(a: A) u8 { return a.n; }
        \\    };
        \\    var a: S.A = undefined;
        \\    a.n = 78;
        \\    a.f = S.foo;
        \\    return a.f(a);
        \\}
    , "start", 78);
}

test "nested type alias follows sibling and file dependencies across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn start() usize {
        \\    const S = struct {
        \\        const Item = u16;
        \\        const Row = [count + 1]Item;
        \\    };
        \\    return @sizeOf(S.Row);
        \\}
    ;
    try tests.checkSource(&s, "const count = 2;\n" ++ body, "start", 6);
    try tests.checkSource(&s, "const count = 4;\n" ++ body, "start", 10);
    try testing.expectEqual(0, s.committed.?.reused);
    try tests.checkSource(&s, "const pad = 99; const count = 4;\n" ++ body, "start", 10);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "explicit enum member does not fall back to the file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.MissingMember, s.begin(
        \\const IntTag = u32;
        \\export fn start() usize {
        \\    const S = struct { const E = enum(E.IntTag) { a, b }; };
        \\    return @sizeOf(S.E);
        \\}
    , "start"));
}

test "indexed local functions retain their owner in direct and indirect calls across edits" {
    const source =
        \\fn invoke(f: *const fn (u8) u8) u8 { return f(3); }
        \\export fn start() u8 {
        \\    const a = base + 1;
        \\    const b = base + 7;
        \\    const A = struct { const alias = run; fn run(x: u8) u8 { return a + x; } };
        \\    const B = struct { const alias = run; fn run(x: u8) u8 { return b + x; } };
        \\    const table = [_]fn (u8) u8{ A.alias, B.alias };
        \\    const pointers = [_]*const fn (u8) u8{ A.alias, B.alias };
        \\    const selected = table[index];
        \\    return table[index](1) + invoke(selected) + pointers[index](3);
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    const first = "const base = 10; const index = 0;" ++ source;
    const second = "const base = 10; const index = 1;" ++ source;
    const edited = "const base = 20; const index = 1;" ++ source;
    try tests.checkSource(&s, first, "start", 40);
    try tests.checkSource(&s, second, "start", 58);
    try tests.checkSource(&s, edited, "start", 88);
    try tests.checkSource(&s, "const unused = 0;" ++ edited, "start", 88);
    // The caller freezes the computed captures again; invoke and both methods replay.
    try testing.expectEqual(3, s.committed.?.reused);
    try tests.checkSource(&s, first, "start", 40);
}

test "indexed generic local methods specialize with their own captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const a = 10;
        \\    const b = 20;
        \\    const A = struct { fn run(x: anytype) u8 { return a + x; } };
        \\    const B = struct { fn run(x: anytype) u8 { return b + x; } };
        \\    const table = [_]fn (anytype) u8{ A.run, B.run };
        \\    if (@TypeOf(table[1]) != fn (anytype) u8) return 0;
        \\    const selected = &table[1];
        \\    return table[0](@as(u8, 1)) + selected(@as(u8, 3));
        \\}
    , "start", 34);
}

test "undefined local extern record receives nested fields and defaults across padding" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u32 {
        \\    const Flags = extern struct { a: bool = true, b: bool = true, c: bool = true };
        \\    const Data = extern struct { n: u32 };
        \\    const Pair = extern struct { flags: Flags, data: Data };
        \\    var p: Pair = undefined;
        \\    p = Pair{ .data = Data{ .n = 73 }, .flags = Flags{ .a = false, .b = false } };
        \\    if (p.flags.a or p.flags.b or !p.flags.c) return 1;
        \\    return p.data.n;
        \\}
    , "start", 73);
}

test "overaligned extern field addresses do not load untouched storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const A = extern struct { x: u64, y: u8 };
        \\    const E = extern struct { a: u32, b: [2][@sizeOf(A)]u8 align(@alignOf(A)), c: u32, d: [3]u8 align(8) };
        \\    var e: E = undefined;
        \\    e.a = 2;
        \\    if (@intFromPtr(&e.b) - @intFromPtr(&e.a) != 8) return 1;
        \\    if (@intFromPtr(&e.c) - @intFromPtr(&e.a) != 40) return 3;
        \\    if (@intFromPtr(&e.d) - @intFromPtr(&e.a) != 48) return 4;
        \\    return @sizeOf(E) + e.a;
        \\}
    , "start", 58);
}

test "local opaque aliases preserve identity and expose only public declaration names" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const T = opaque {
        \\        const Self = @This();
        \\        pub const n = 7;
        \\        pub fn value() u8 {
        \\            if (@typeInfo(@This()).@"opaque".decl_names.len != 2) return 0;
        \\            return 31;
        \\        }
        \\    };
        \\    const Alias = T;
        \\    if (Alias.Self != T) return 1;
        \\    if (T == opaque {}) return 2;
        \\    if (@hasDecl(T, "Self")) return 3;
        \\    if (@typeInfo(T).@"opaque".decl_names.len != 2) return 4;
        \\    return Alias.value() + T.n;
        \\}
    , "start", 38);
}

test "opaque factory identity uses the computed capture across calls and edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn Id(comptime T: type) type {
        \\            const U = @Int(.unsigned, @typeInfo(T).int.bits);
        \\            return opaque { fn id(x: U) U { return x; } };
        \\        }
        \\    };
        \\    if (S.Id(u8) != S.Id(i8) or S.Id(u8) == S.Id(i16)) return 1;
        \\    if (S.Id(i7) != S.Id(u7) or S.Id(i7) == S.Id(i8)) return 4;
        \\    const a = S.Id(i8).id(42);
        \\    const b = S.Id(u16).id(300);
        \\    comptime check(@TypeOf(a) != @TypeOf(b));
        \\    const O = S.Id(u8);
        \\    comptime check(O == S.Id(i8));
        \\    if (O == opaque {}) return 5;
        \\    if (@typeInfo(O).@"opaque".decl_names.len != 0) return 3;
        \\    if (b != 300 or @TypeOf(a) != u8) return 2;
        \\    return if (S.Id(i8) == S.Id(Selected)) a else 17;
        \\}
    ;
    try tests.checkSource(&s, "const Selected = u8;\n" ++ source, "start", 42);
    try tests.checkSource(&s, "const Selected = u16;\n" ++ source, "start", 17);
}

test "returned opaque declarations retain scalar captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u32 {
        \\    const S = struct {
        \\        fn make(comptime n: u32) type { return opaque { const value = n; }; }
        \\    };
        \\    return S.make(57).value - S.make(15).value;
        \\}
    , "start", 42);
}

test "returned namespace closes over a factory local across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn make() type { const c = ";
    const body =
        \\; return struct { fn get() i32 { return c; } }; }
        \\export fn start() i32 { return make().get(); }
    ;
    try tests.checkSource(&s, prefix ++ "1" ++ body, "start", 1);
    try tests.checkSource(&s, prefix ++ "17" ++ body, "start", 17);
}

test "factory captures follow lexical bindings and external edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn make(comptime n: u8) type {
        \\    const c: u8 = n + offset;
        \\    return struct {
        \\        fn get() u8 { return c + n; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const c = 3;
        \\    return make(2).get() * c + make(9).get();
        \\}
    ;
    try tests.checkSource(&s, "const offset = 5;\n" ++ source, "start", 50);
    try tests.checkSource(&s, "const offset = 7;\n" ++ source, "start", 58);
}

test "runtime parameter captures fail only when the method or fields are demanded" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn run(input: u8) u8 {
        \\    const S = struct {
        \\        n: u8 = input,
        \\        fn get() u8 { return input; }
        \\        fn safe() u8 { return if (false) input else 7; }
        \\    };
        \\
    ;
    const suffix = "\n}\nexport fn start() u8 { return run(42); }";
    try tests.checkSource(&s, prefix ++ "return S.safe();" ++ suffix, "start", 7);
    try testing.expectError(error.UnsupportedCapture, s.begin(prefix ++ "return S.get();" ++ suffix, "start"));
    const method = s.diagnostic.?;
    try testing.expect(method.reason == .lowering);
    try testing.expectEqualStrings("\"input\" not accessible from inner function", method.reason.lowering);
    try testing.expectEqual(4, method.location.line);
    try testing.expectEqual(30, method.location.column);
    try testing.expectEqual(1, method.notes.len);
    try testing.expectEqualStrings("crossed function definition here", method.notes[0].message);
    try testing.expectEqual(9, method.notes[0].location.column);
    try testing.expectError(error.UnsupportedCapture, s.begin(prefix ++ "_ = S{ .n = 7 }; return 7;" ++ suffix, "start"));
    const field = s.diagnostic.?;
    try testing.expect(field.reason == .lowering);
    try testing.expectEqualStrings("'input' not accessible outside function scope", field.reason.lowering);
    try testing.expectEqual(3, field.location.line);
    try testing.expectEqual(17, field.location.column);
    try testing.expectEqual(0, field.notes.len);
}

test "local methods rebind imported record constants but cannot capture runtime loads" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u8 {
        \\    const a = api.answer;
        \\    const S = struct { fn get() u8 { return a.n; } };
        \\    return S.get();
        \\}
    };
    const head = "pub const Answer = struct { n: u8 }; pub ";
    var api: Session.Source = .{ .path = "api.zig", .bytes = head ++ "const answer: Answer = .{ .n = 42 };" };
    try tests.checkFiles(&s, &.{ root, api }, "start", 42);
    api.bytes = head ++ "var answer: Answer = .{ .n = 42 };";
    try testing.expectError(error.UnsupportedCapture, s.beginFiles(&.{ root, api }, "start"));
    api.bytes = head ++ "const answer: Answer = .{ .n = 19 };";
    try tests.checkFiles(&s, &.{ root, api }, "start", 19);
}

test "local methods capture folded constants but not runtime values" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn read(comptime n: u8) u8 {
        \\    const c = n + offset;
        \\    const S = struct { fn get() u8 { return c; } };
        \\    return S.get();
        \\}
        \\export fn start() u8 {
        \\    const c = offset * 2;
        \\    const S = struct { fn get() u8 { return c; } };
        \\    return S.get() + read(3) + read(12);
        \\}
    ;
    try tests.checkSource(&s, "const offset = 5;\n" ++ source, "start", 35);
    try tests.checkSource(&s, "const offset = 7;\n" ++ source, "start", 43);
    try testing.expectError(error.UnsupportedCapture, s.begin(
        \\fn read(n: u8) u8 {
        \\    const c = n + 2;
        \\    const S = struct { fn get() u8 { return c; } };
        \\    return S.get();
        \\}
        \\export fn start() u8 { return read(3); }
    , "start"));
}

test "local function pointer aliases keep the selected owner's captures across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\export fn start() u8 {
        \\    const n = 13;
        \\    const A = struct { inline fn run(x: u8) u8 { return n + x; } };
        \\    const B = struct { inline fn run(x: u8) u8 { return n - x; } };
        \\    const f = if (first) &A.run else &B.run;
        \\    const alias = f;
        \\    return alias(5);
        \\}
    ;
    try tests.checkSource(&s, "const first = true;\n" ++ source, "start", 18);
    try tests.checkSource(&s, "const first = false;\n" ++ source, "start", 8);
}

test "local function aliases distinguish known calls from runtime pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn get() u8 { return 7; }
        \\        const alias = get;
        \\        inline fn add(x: u8) u8 { return x + 3; }
        \\    };
    ;
    try tests.checkSource(&s, prefix ++ "var p = &S.alias; _ = &p; return (&S.add)(p()); }", "start", 10);
    try tests.checkSource(&s, prefix ++ "const p: *const fn () u8 = &S.alias; return p(); }", "start", 7);
    try testing.expectError(error.UnsupportedSignature, s.begin(prefix ++ "const p = &S.add; return @call(.never_inline, p, .{1}); }", "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin(prefix ++ "var p = &S.add; _ = &p; return p(1); }", "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin(prefix ++ "var p = &S.alias; _ = &p; return @call(.always_inline, p, .{}); }", "start"));
}

test "nested method captures a runtime parameter's type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn b(c: anytype) u8 {
        \\            const D = struct { c: @TypeOf(c) };
        \\            const d: D = .{ .c = c };
        \\            return d.c;
        \\        }
        \\    };
        \\    var x: u8 = 19;
        \\    _ = &x;
        \\    return S.b(x);
        \\}
    , "start", 19);
}

test "discarded sibling record returns keep effects at runtime and comptime across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn entry() u8 {
        \\            var n: u8 = 3;
        \\            _ = forward(&n);
        \\            return n;
        \\        }
        \\        fn forward(n: *u8) Pair { return make(n); }
        \\        fn make(n: *u8) Pair {
        \\            n.* +=
    ;
    const suffix =
        \\;
        \\            return undefined;
        \\        }
        \\        const Pair = struct { a: u64, b: u64 };
        \\    };
        \\    const folded = comptime S.entry();
        \\    return S.entry() + folded;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ " 4" ++ suffix, "start", 14);
    try tests.checkSource(&s, prefix ++ " 8" ++ suffix, "start", 22);
}

test "discarding a sibling result reads neither poison nor the returned slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const View = struct { bytes: []const u8 };
        \\        fn get() View {
    ;
    const suffix = " } }; _ = S.get(); return 9; }";
    try tests.checkSource(&s, prefix ++ "return undefined;" ++ suffix, "start", 9);
    s.gpa.free(try s.compile(prefix ++ "var a = [_]u8{1}; a[0] = 3; return .{ .bytes = &a };" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "return .{ .bytes = \"abc\" };" ++ suffix, "start", 9);
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "return undefined; } fn read() u8 { return get().bytes[0]; } }; return comptime S.read(); }", "start"));
}

test "self-returning callback keeps separate caller slots across layout edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const Node = struct {
        \\        const Self = @This();
        \\        next: *const fn (u8) Self,
    ;
    const suffix =
        \\        fn make(n: u8) Self { return .{ .next = make, .n = n }; }
        \\    };
        \\    const a = Node.make(11);
        \\    const b = a.next(23);
        \\    if (b.next != Node.make) return 1;
        \\    return a.n + b.n;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "n: u8," ++ suffix, "start", 34);
    try tests.checkSource(&s, prefix ++ "padding: u64 = 17, n: u8," ++ suffix, "start", 34);
}

test "qualified local records use the selected owner and rebind after edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 { return read(); }
        \\fn read() u8 {
        \\    const A = struct { const Item = struct { n: u8 }; };
        \\    const B = struct { const Alias = Item; const Item = extern struct { size: u8 = @sizeOf(Item), n:
    ;
    const suffix =
        \\    }; };
        \\    const a: A.Item = .{ .n = 11 };
        \\    const b: B.Alias = B.Item{ .n = 3 };
        \\    return a.n + b.size;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "u16" ++ suffix, "start", 15);
    try tests.checkSource(&s, prefix ++ "u32" ++ suffix, "start", 19);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, "const pad = 42;\n" ++ prefix ++ "u32" ++ suffix, "start", 19);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "qualified types do not fall through to a file declaration or another owner" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const Item = struct { n: u8 }; export fn start() u8 { const A = struct { ";
    const suffix = " }; const x: A.Item = .{ .n = 42 }; return x.n; }";
    const item = "const Item = struct { n: u8 };";
    try tests.checkSource(&s, prefix ++ item ++ suffix, "start", 42);
    try testing.expectError(error.MissingMember, s.begin(prefix ++ suffix, "start"));
    try testing.expectError(error.Lowering, s.begin(prefix ++ item ++ " fn f() Item { unreachable; }" ++ suffix, "start"));
    try testing.expectEqualStrings("ambiguous reference", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, prefix ++ item ++ suffix, "start", 42);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "a projected union and a bare sibling alias use the declaring namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Local = struct {
        \\        const U = union { n: u8, other: u16 };
        \\        const Alias = U;
        \\        fn read() u8 {
        \\            const x: Alias = U{ .n = 13 };
        \\            return x.n;
        \\        }
        \\    };
        \\    const y: Local.U = Local.Alias{ .n = 29 };
        \\    return y.n + Local.read();
        \\}
    , "start", 42);
}

test "local checks and methods share record siblings across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn width(comptime T: type) u8 { return @sizeOf(T); }
        \\export fn start() u8 {
        \\    const Local = struct {
        \\        const Self = @This();
        \\        comptime {}
        \\        const Word = struct { x: u32 };
        \\        fn read() u8 { return width(Self.Word) + @sizeOf(@This().Word); }
        \\        comptime { if (@sizeOf(Word) != expected) @compileError("wrong width"); }
        \\    };
        \\    return Local.read();
        \\}
    ;
    try tests.checkSource(&s, "const expected = 4;\n" ++ source, "start", 8);
    try testing.expectError(error.ComptimeError, s.begin("const expected = 8;\n" ++ source, "start"));
    try tests.checkSource(&s, "const pad = 9; const expected = 4;\n" ++ source, "start", 8);
}

test "separate checks do not share their first local namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.ComptimeError, s.begin(
        \\export fn start() u8 {
        \\    const Local = struct {
        \\        comptime {
        \\            const A = struct { comptime {} fn read() u8 { return 1; } };
        \\            if (A.read() != 1) unreachable;
        \\        }
        \\        comptime {
        \\            const B = struct { comptime { @compileError("second"); } fn read() u8 { return 1; } };
        \\            if (B.read() != 1) unreachable;
        \\        }
        \\        fn get() u8 { return 42; }
        \\    };
        \\    return Local.get();
        \\}
    , "start"));
}

test "file comptime rechecks a local receiver across empty and nonempty layouts" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn start() u8 { return 17; } comptime { const S = struct { ";
    const method = "fn check(self: *@This()) void { ";
    const suffix = " } fn cold() void { @compileError(\"cold\"); } }; var s = S{}; s.check(); }";
    const empty = prefix ++ method ++ "_ = self;" ++ suffix;
    const array = prefix ++ "bytes: [2]u8 = undefined, " ++ method ++ "self.bytes[0] = 42; if (self.bytes[";
    const check = "] != 42) unreachable;" ++ suffix;
    try tests.checkSource(&s, empty, "start", 17);
    try testing.expectError(error.ReachedUnreachable, s.begin(prefix ++ method ++ "_ = self; unreachable;" ++ suffix, "start"));
    try tests.checkSource(&s, array ++ "0" ++ check, "start", 17);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.Uninitialized, s.begin(array ++ "1" ++ check, "start"));
    try tests.checkSource(&s, empty, "start", 17);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "optional namespace selection follows folded edits and demands only selected members" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn width() ?comptime_int { return ";
    const body =
        \\export fn start() u8 { return bits(); }
        \\fn bits() u8 {
        \\    const Choice = if (
    ;
    const arms =
        \\) |n| struct {
        \\        pub const size = n;
        \\        pub const Item = @Vector(size, u8);
        \\        var tag = [_]u8{3};
        \\        const unused = @compileError("cold");
        \\    } else struct {
        \\        pub const size = @sizeOf(usize);
        \\        pub const Item = usize;
        \\        var tag = [_]u8{7};
        \\    };
        \\    const Alias = Choice;
        \\    return Choice.size + @bitSizeOf(Alias.Item) + Alias.tag[0];
        \\}
    ;
    const folded = "; }\n" ++ body ++ "width()" ++ arms;
    try tests.checkSource(&s, prefix ++ "16" ++ folded, "start", 147);
    try tests.checkSource(&s, prefix ++ "null" ++ folded, "start", 79);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, prefix ++ "4" ++ folded, "start", 39);
    try testing.expectEqual(1, s.committed.?.reused);

    // A folded call invalidates its unit. A literal lets replay rebind
    // the fallback's static storage after its ZIR indices move.
    const literal = body ++ "@as(?comptime_int, null)" ++ arms;
    try tests.checkSource(&s, literal, "start", 79);
    try tests.checkSource(&s, "const pad = 42;" ++ literal, "start", 79);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "local namespace sizes use their own captures and follow edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn start() u8 { const width = ";
    const body =
        \\; const A = struct { pub const size = width; };
        \\const B = struct { pub const size = @sizeOf(usize); };
        \\const Alias = A;
        \\return Alias.size * 2 + B.size;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "16" ++ body, "start", 40);
    try tests.checkSource(&s, prefix ++ "4" ++ body, "start", 16);
}

test "local type aliases follow sibling edits and reuse unchanged callers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 { return bits(); }
        \\fn bits() u8 {
        \\    const A = struct { pub const Chunk = @Vector(size, u8); const size =
    ;
    const suffix =
        \\; };
        \\    const B = struct { pub const Chunk = Word; const Word = u16; };
        \\    return @bitSizeOf(A.Chunk) + @bitSizeOf(B.Chunk);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "16" ++ suffix, "start", 144);
    try tests.checkSource(&s, prefix ++ "8" ++ suffix, "start", 80);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, prefix ++ "8" ++ suffix, "start", 80);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "local static borrows share writes only within their namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn put(dst: []u32) void { dst[1] += 5; }
        \\export fn start() u32 {
        \\    const A = struct {
        \\        var a = [_]u32{ 11, 17 };
        \\        const view: []const u32 = &a;
        \\    };
        \\    const B = struct { var a: [2]u32 = .{ 21, 22 }; };
    ;
    try tests.checkSource(&s, prefix ++
        \\    const ptr = &A.a;
        \\    @memcpy(ptr, &B.a);
        \\    put(&A.a);
        \\    B.a[1] = 1;
        \\    return A.view[1] * 10 + B.a[1];
        \\}
    , "start", 271);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "put(A.view); return B.a[0]; }", "start"));
}

test "local static arrays share storage across calls and rebind after edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn bump() u16 {
        \\    const S = struct {
        \\        var a: [2]u16 = .{ 7,
    ;
    const middle =
        \\ };
        \\        var b: [2]u16 = .{ 8, 50 };
        \\        const view: []u16 = &
    ;
    const suffix =
        \\;
        \\    };
        \\    const Alias = S;
        \\    @memmove(Alias.view, &[2]u16{ 4, S.a[1] + 1 });
        \\    return S.a[1] + S.b[1];
        \\}
        \\export fn start() u16 { return bump() + bump(); }
    ;
    try tests.checkSource(&s, prefix ++ "10" ++ middle ++ "a" ++ suffix, "start", 61 + 62);
    try tests.checkSource(&s, "const unused = 42;" ++ prefix ++ "10" ++ middle ++ "a" ++ suffix, "start", 61 + 62);
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkSource(&s, prefix ++ "300" ++ middle ++ "a" ++ suffix, "start", 351 + 352);
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "65536" ++ middle ++ "b" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "300" ++ middle ++ "b" ++ suffix, "start", 601 + 601);
    try testing.expectEqual(1, s.committed.?.reused);
}

fn build(s: *Session, source: [:0]const u8, filters: []const []const u8) ![]u8 {
    _ = try s.requestTests("root.zig", filters);
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    return s.finish();
}

test "a local type exposes an anonymous constant with constructed record fields" {
    const prefix =
        \\const Kind = enum { slow, fast };
        \\const Option = struct {
        \\    count: u8,
        \\    kind: Kind,
        \\    fn make(n: u8, k: Kind) Option { return .{ .count = n, .kind = k }; }
        \\};
        \\fn get(comptime T: type, comptime key: []const u8) ?Option {
        \\    if (@hasField(@TypeOf(T.defaults), key)) return @field(T.defaults, key);
        \\    return null;
        \\}
        \\test {
        \\    const Config = struct {
        \\        a: u8,
        \\        pub const defaults = .{ .a = Option.make(37, .fast), .b = Option.make(
    ;
    const suffix =
        \\, .slow) };
        \\    };
        \\    const opt = get(Config, "a").?;
        \\    if (opt.count != 37 or opt.kind != .fast or get(Config, "c") != null) return error.Wrong;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try build(&s, prefix ++ "9" ++ suffix, &.{});
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, "\x00");
    try testing.expectError(error.ArgumentOutOfRange, build(&s, prefix ++ "300" ++ suffix, &.{}));
}

test "file loops discover factory tests by declaration and type" {
    const source =
        \\fn Cases(comptime Element: type) type {
        \\    return struct {
        \\        const T = Element;
        \\        test "small" { if (T == u8) return error.SkipZigTest; }
        \\        test "large" { if (T == u32) return error.WrongWidth; }
        \\    };
        \\}
        \\comptime { for ([_]type{ u32, u8, u32 }) |T| { _ = Cases(T); } }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try build(&s, source, &.{});
    defer gpa.free(image);
    const names = [_][]const u8{ "root.Cases(u32).test.small", "root.Cases(u32).test.large", "root.Cases(u8).test.small", "root.Cases(u8).test.large" };
    const selected = s.committed.?.tests.?;
    try testing.expectEqual(names.len, selected.len);
    for (names, selected) |name, t| try testing.expectEqualStrings(name, t.name);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x01\x02\x00");

    _ = try s.requestSelectedTests("root.zig", .{ .nested_name = "Cases(u32).test.large" });
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    const one = try s.finish();
    defer gpa.free(one);
    try testing.expectEqual(1, s.committed.?.tests.?.len);
    try testing.expectEqualStrings(names[1], s.committed.?.tests.?[0].name);
    if (tests.native) try tests.executeOutput(one, .{ .exited = 1 }, "\x01");
}

test "nested tests reached through fields use their declaration path for filtering" {
    const source =
        \\const Response = struct {
        \\    head: Head,
        \\    const Head = struct { n: u8, fn parse() void {} test parse {} };
        \\};
        \\const Request = struct {
        \\    head: Head,
        \\    const Head = struct { n: u8, fn parse() void {} test parse {} };
        \\};
        \\test {
        \\    const a = Response{ .head = .{ .n = 2 } };
        \\    const b = Request{ .head = .{ .n = 5 } };
        \\    if (a.head.n + b.head.n != 7) return error.Wrong;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    const all = try build(&s, source, &.{});
    defer gpa.free(all);
    const names = [_][]const u8{ "root.test_0", "root.Response.Head.decltest.parse", "root.Request.Head.decltest.parse" };
    try testing.expectEqual(names.len, s.committed.?.tests.?.len);
    for (names, s.committed.?.tests.?) |name, t| try testing.expectEqualStrings(name, t.name);

    const filtered = try build(&s, source, &.{"Request.Head"});
    defer gpa.free(filtered);
    const selected = s.committed.?.tests.?;
    try testing.expectEqual(2, selected.len);
    try testing.expectEqualStrings(names[0], selected[0].name);
    try testing.expectEqualStrings(names[2], selected[1].name);
}

test "a generic call reaches the enum in its signature even when the body ignores it" {
    const source =
        \\const Mode = enum {
        \\    on, off,
        \\    fn flip() void {}
        \\    test flip {}
        \\};
        \\const Cold = enum {
        \\    x, y,
        \\    fn unused() void {}
        \\    test unused {}
        \\};
        \\fn dormant(_: anytype, _: Cold) void {}
        \\fn choose(a: anytype, _: Mode, b: anytype) bool { return a < b; }
        \\test choose { if (!choose(@as(u8, 1), .on, @as(u8, 2))) return error.Wrong; }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try build(&s, source, &.{});
    defer gpa.free(image);
    const names = [_][]const u8{ "root.decltest.choose", "root.Mode.decltest.flip" };
    const selected = s.committed.?.tests.?;
    try testing.expectEqual(names.len, selected.len);
    for (names, selected) |name, t| try testing.expectEqualStrings(name, t.name);
}

test "nested decltest resolves qualified calls through its lexical parent" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestSelectedTests("root.zig", .{ .nested_name = "Outer.Inner.decltest.value" });
    try testing.expectEqual(null, try s.supply(
        \\const Other = struct { const Inner = struct { fn value() u8 { return 7; } }; };
        \\const Outer = struct {
        \\    const Inner = struct {
        \\        fn value() u8 { return 42; }
        \\        test value {
        \\            if (Inner.value() != 42) return error.WrongParent;
        \\            if (Other.Inner.value() != 7) return error.WrongQualifier;
        \\        }
        \\    };
        \\};
    ));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, "\x00");
}

test "discarding a namespace in a test reaches its unnamed tests" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{"gate"});
    try testing.expectEqual(null, try s.supply(
        \\const Box = struct { test {} test "other" {} };
        \\test "gate" { _ = Box; }
    ));
    const selected = s.state.building.tests.?;
    try testing.expectEqual(2, selected.len);
    try testing.expectEqualStrings("root.Box.test_0", selected[1].name);
}

test "file comptime reaches named tests once and replay follows edits and filters" {
    const prefix =
        \\fn same() void {}
        \\test "same" {}
        \\test same {}
        \\const Cold = struct { test "same" { @compileError("cold"); } };
        \\const Box = struct { test "same" {
    ;
    const base = prefix ++ " return error.SkipZigTest; } };";
    const check = "\ncomptime { _ = Box; _ = Box; }";
    const reached = base ++ check;
    const shifted = "const pad = 1;\n" ++ reached;
    const names = [_][]const u8{ "root.test.same", "root.decltest.same", "root.Box.test.same" };
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, []const []const u8, []const []const u8, usize }{
        .{ reached, &.{}, &names, 0 },
        .{ prefix ++ "} };" ++ check, &.{}, &names, 2 },
        .{ reached, &.{}, &names, 2 },
        .{ shifted, &.{"Box"}, names[2..], 1 },
        .{ base, &.{"Box"}, &.{}, 0 },
        .{ reached, &.{"same"}, &names, 0 },
    }) |case| {
        const image = try build(&s, case[0], case[1]);
        defer gpa.free(image);
        const selected = s.committed.?.tests.?;
        try testing.expectEqual(case[2].len, selected.len);
        for (case[2], selected) |name, t| try testing.expectEqualStrings(name, t.name);
        try testing.expectEqual(case[3], s.committed.?.reused);
        var clean = Session.init(gpa);
        defer clean.deinit();
        const fresh = try build(&clean, case[0], case[1]);
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
    }
}

test "local helpers follow test demand, not filtered slots or absolute ZIR indices" {
    const source =
        \\test "first" {
        \\    const S = struct { fn run() !void {} fn cold() void { @compileError("unused"); } };
        \\    const Alias = S;
        \\    try Alias.run();
        \\    try S.run();
        \\}
        \\test "second" {
        \\    {
        \\        const S = struct { fn run() !void { return error.SkipZigTest; } };
        \\        try S.run();
        \\    }
        \\}
    ;
    const shifted = "fn pad() u8 { return 42; }\n" ++ source;
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, []const []const u8, []const u8, usize }{
        .{ source, &.{}, "\x00\x02", 0 },
        .{ source, &.{"second"}, "\x02", 2 },
        .{ shifted, &.{"second"}, "\x02", 2 },
        .{ shifted, &.{}, "\x00\x02", 2 },
    }) |case| {
        const image = try build(&s, case[0], case[1]);
        defer gpa.free(image);
        try testing.expectEqual(case[2].len * 2, s.committed.?.units.count());
        try testing.expectEqual(case[3], s.committed.?.reused);
        var clean = Session.init(gpa);
        defer clean.deinit();
        const fresh = try build(&clean, case[0], case[1]);
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
        if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, case[2]);
    }
}

test "trivial captures invalidate local helpers, aliases share only their owner" {
    const prefix = "export fn start() u8 { const n = ";
    const body =
        \\; const S = struct { fn run() u8 { return n; } };
        \\const T = struct { fn run() u8 { return 7; } };
        \\const Alias =
    ;
    const end = "; return S.run() + T.run() + Alias.run(); }";
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8 }{
        .{ prefix ++ "0" ++ body ++ " S" ++ end, 7 },
        .{ prefix ++ "1" ++ body ++ " S" ++ end, 9 },
        .{ prefix ++ "1" ++ body ++ " T" ++ end, 15 },
    }) |case| {
        const image = try s.compile(case[0], "start");
        defer gpa.free(image);
        try testing.expectEqual(3, s.committed.?.units.count());
        var clean = Session.init(gpa);
        defer clean.deinit();
        const fresh = try clean.compile(case[0], "start");
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
        if (tests.native) try tests.execute(image, .{ .exited = case[1] });
    }
}

test "sibling calls share the qualified method and replay the enclosing captures" {
    const prefix = "fn left() u8 { const T = u8; const n: T = ";
    const body =
        \\; const m = 22;
        \\const S = struct {
        \\    fn run() T { return other(m); }
        \\    fn other(x: T) T { return x + n; }
        \\};
        \\const Alias = S;
        \\return Alias.run() + S.other(1); }
        \\fn right() u8 {
        \\    const n = 5;
        \\    const S = struct {
        \\        fn run() u8 { return other(); }
        \\        fn other() u8 { return n; }
        \\    };
        \\    return S.run();
        \\}
        \\export fn start() u8 { return left() + right(); }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ prefix ++ "13" ++ body, 54, 0 },
        .{ prefix ++ "17" ++ body, 62, 4 },
        .{ "fn pad() u8 { return 3; }\n" ++ prefix ++ "17" ++ body, 62, 7 },
    }) |case| {
        const image = try s.compile(case[0], "start");
        defer gpa.free(image);
        try testing.expectEqual(7, s.committed.?.units.count());
        try testing.expectEqual(case[2], s.committed.?.reused);
        var clean = Session.init(gpa);
        defer clean.deinit();
        const fresh = try clean.compile(case[0], "start");
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
        if (tests.native) try tests.execute(image, .{ .exited = case[1] });
    }
}

test "a captured scalar type follows its file alias even when the method source is unchanged" {
    const body =
        \\export fn start() u8 {
        \\    const T = Word;
        \\    const S = struct {
        \\        fn run() u8 { return if (@as(T, 255) +% 1 == 0) 8 else 16; }
        \\    };
        \\    return S.run();
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_][:0]const u8{ "const Word = u8;\n" ++ body, "const Word = u16;\n" ++ body }, [_]u8{ 8, 16 }) |source, expected| {
        const image = try s.compile(source, "start");
        defer gpa.free(image);
        try testing.expectEqual(0, s.committed.?.reused);
        if (tests.native) try tests.execute(image, .{ .exited = expected });
    }
}

test "unsupported closure slots and ambiguous helper references never bind globals" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnsupportedCapture, build(&s,
        \\fn runtime() u8 { return 42; }
        \\test { const n = runtime(); const S = struct { fn run() u8 { return n; } }; _ = S.run(); }
    , &.{}));
    const caller =
        \\test { const S = struct { fn run() void { other(); } }; S.run(); }
    ;
    const global = "fn run() void { @compileError(\"wrong run\"); } fn other() void {}\n";
    gpa.free(try build(&s, global ++ caller, &.{}));
    try testing.expectError(error.TypeMismatch, build(&s, "fn other() !void {}\n" ++ caller, &.{}));
    gpa.free(try build(&s, global ++ caller, &.{}));
    try testing.expectEqual(3, s.committed.?.reused);
    try testing.expectError(error.Lowering, build(&s, global ++
        \\test { const S = struct { fn other() void {} fn run() void { other(); } }; S.run(); }
    , &.{}));
    try testing.expectEqualStrings("ambiguous reference", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.Lowering, build(&s,
        \\test { const S = struct { fn other() void {} fn run(other: u8) u8 { return other; } }; _ = S.run(1); }
    , &.{}));
    try testing.expectEqualStrings("function parameter shadows declaration of 'other'", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.UnknownFunction, build(&s, global ++
        \\test { const S = struct { fn other() void {} }; S.run(); }
    , &.{}));
}
