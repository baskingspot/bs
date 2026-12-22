const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const ir = @import("ir");
const memory = @import("memory");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "global packed elements track omitted defaults without accepting missing fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Flags = packed struct(u8) { lo: u4, hi: u4";
    const tail =
        \\};
        \\var items: [2]Flags = undefined;
        \\export fn start() u8 {
        \\    items[1] = .{ .lo = 10 };
        \\    return @bitCast(items[1]);
        \\}
    ;
    try tests.checkSource(&s, head ++ " = 2" ++ tail, "start", 42);
    try testing.expectError(error.MissingMember, s.begin(head ++ tail, "start"));
    try tests.checkSource(&s, head ++ " = 9" ++ tail, "start", 154);
}

test "packed bit stores through two ordinary record fields preserve neighbors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = packed struct { a: bool = true, b: bool = false, c: bool = false };
        \\const Meta = struct { num: u32, flags: Flags };
        \\const Row = struct { name: []const u8, meta: Meta };
        \\export fn start() u32 {
        \\    var r = Row{ .name = "abc", .meta = .{ .num = 42, .flags = .{} } };
        \\    r.meta.flags.c = true;
        \\    if (!r.meta.flags.a or r.meta.flags.b or !r.meta.flags.c) return 0;
        \\    return r.meta.num;
        \\}
    , "start", 42);
}

test "constant rows preserve packed defaults and overrides alongside strings" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mask = packed struct { a: bool = true, b: bool = true };
        \\const first: Mask = .{ .b = false };
        \\const Row = struct { name: []const u8, flags: Mask = .{} };
        \\const rows = [_]Row{ .{ .name = "ab" }, .{ .name = "c", .flags = first } };
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    for (rows) |r| {
        \\        if (r.flags.a) n += 20;
        \\        if (r.flags.b) n += @intCast(r.name.len);
        \\    }
        \\    return n;
        \\}
    , "start", 42);
}

test "a packed method uses a sibling backing integer alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = packed struct {
        \\    a: u3, b: u4,
        \\    const Tag = @typeInfo(Flags).@"struct".backing_integer.?;
        \\    fn bits(f: Flags) u8 { const int: Tag = @bitCast(f); return int; }
        \\};
        \\export fn start() u8 { const f = Flags{ .a = 2, .b = 5 }; return f.bits(); }
    , "start", 42);
}

test "an imported packed field default follows edits to its private member" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "true", "false" }, .{ 42, 0 }) |on, expected| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes =
            \\const Item = @import("flags.zig").Item;
            \\fn read(i: Item) u8 { return if (i.flags.on) 42 else 0; }
            \\export fn start() u8 { return read(.{}) + read(.{ .flags = .active }); }
            },
            .{ .path = "flags.zig", .bytes =
            \\pub const Flags = packed struct {
            \\    on: bool = false,
            \\    pub const active: Flags = .preset;
            \\    const preset: Flags = .{ .on =
            ++ on ++
                \\    };
                \\};
                \\pub const Item = struct { flags: Flags = .preset };
            },
        }, "start", 2 * expected);
    }
}

test "a generic packed result returns both words across a call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\noinline fn build(comptime T: type, x: u32) T {
        \\    return .{ .a = 5, .b = 9, .c = x };
        \\}
        \\export fn start() u8 {
        \\    const w = build(Wide, 37);
        \\    return @intCast(w.a + w.c);
        \\}
    ;
    try tests.checkSource(&s, "const Wide = packed struct { a: u32, b: u32, c: u32 };" ++ body, "start", 42);
    try tests.checkSource(&s, "const Wide = packed struct { a: u32, b: u64, c: u32 };" ++ body, "start", 42);
}

test "a packed field uses the explicit width of an imported reflected union tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Flags = packed struct(u16) { kind: lib.Value.Tag, count: u8 };
        \\export fn start() u16 {
        \\    const flags: Flags = .{ .kind = .second, .count = 3 };
        \\    return @bitCast(flags);
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Value = union(enum(u8)) {
        \\    first, second: usize,
        \\    pub const Tag = @typeInfo(Value).@"union".tag_type.?;
        \\};
        },
    }, "start", 769);
}

test "generic result takes the packed factory type of a switch payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Alpha(comptime T: type) type { return packed struct { a: T }; }
        \\const A = Alpha(u8);
        \\const U = union(enum) { a: A, b: A };
        \\fn pass(T: type, v: T) T { return v; }
        \\fn run(u: U) u8 { switch (u) { inline else => |v| return pass(@TypeOf(v), v).a } }
        \\export fn probe() u8 { return run(.{.a=.{.a=42}}); }
    , "probe", 42);
}

test "type switch distinguishes packed factory specializations from union captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Alpha(comptime T: type) type { return packed struct { a: T }; }
        \\const A = Alpha(u8);
        \\const B = Alpha(u16);
        \\const U = union(enum) { a: A, b: B };
        \\fn choose(T: type) u8 { return switch (T) { A => 2, B => 40, else => 0 }; }
        \\fn run(u: U) u8 { switch (u) { inline else => |v| return choose(@TypeOf(v)) } }
        \\export fn probe() u8 { return run(.{.a=.{.a=1}}) + run(.{.b=.{.a=2}}); }
    , "probe", 42);
}

test "recursive record method passes a tagged snapshot beside a scalar" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: u8 };
        \\const R = struct {
        \\    n: u8,
        \\    fn write(self: *R, n: u8, u: U) void {
        \\        if (n != 0) return self.write(n-1, u);
        \\        self.n = u.a;
        \\    }
        \\};
        \\export fn probe() u8 { var r: R = .{.n=0}; r.write(3, .{.a=42}); return r.n; }
    , "probe", 42);
}

test "a recursive record constructor specializes on its packed input" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct { a: u8 };
        \\const R = struct {
        \\    n: u8,
        \\    fn from(comptime T: type, src: T) R {
        \\        if (src.a == 0) return .{ .n = 42 };
        \\        return from(T, .{ .a = src.a - 1 });
        \\    }
        \\};
        \\export fn probe() u8 { return R.from(P, .{ .a = 3 }).n; }
    , "probe", 42);
}

test "imported nested snapshot resolves an inactive factory alias in its declaring file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const U = @import("lib.zig").U;
        \\const R = struct {
        \\    n: u8,
        \\    fn put(self: *R, k: u8, args: U.Args) void { self.n = k + args.x; }
        \\};
        \\export fn start() u8 { var r: R = .{.n=0}; r.put(2, .{.x=40}); return r.n; }
        },
        .{ .path = "lib.zig", .bytes =
        \\const Mode = enum { a, b };
        \\fn F(mode: Mode) type {
        \\    return struct { pub const kind = mode; n: u8 };
        \\}
        \\const A = F(.a);
        \\pub const U = union(enum) {
        \\    a: A, b: u8,
        \\    pub const Args = union(enum) { x: u8, u: U };
        \\};
        },
    }, "start", 42);
}

test "recursive scalar method uses a file union receiver snapshot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) {
        \\    a: u8, b: u8,
        \\    fn get(self: U, n: u8) u8 {
        \\        if (n == 0) return self.b;
        \\        return self.get(n-1)+1;
        \\    }
        \\};
        \\export fn probe() u8 { const u: U = .{.b=41}; return u.get(1); }
    , "probe", 42);
}

test "computed packed slice borrows matching factory record storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Alpha(comptime T: type) type { return packed struct { a: T }; }
        \\const A = Alpha(u8);
        \\const F = enum { alpha, gray,
        \\    fn Pixel(f: F) type { return switch(f) { .alpha => A, .gray => u8 }; }
        \\};
        \\fn Box(comptime T: type) type { return struct {
        \\    data: []T,
        \\    fn run(buf: []T) u8 { return buf[0].a; }
        \\}; }
        \\fn read(comptime f: F, buf: []f.Pixel()) u8 { return Box(A).run(buf); }
        \\export fn probe() u8 { const f: F = .alpha; const T = f.Pixel(); var buf: [1]T = undefined; buf[0] = .{.a=42}; return read(f,&buf); }
    , "probe", 42);
}

test "enum method selects both an optional packed argument and a packed slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct { r: u8, g: u8 };
        \\const F = enum { rgb, gray,
        \\    fn Pixel(comptime f: F) type { return switch(f) { .rgb => P, .gray => u8 }; }
        \\};
        \\fn read(comptime f: F, opt: ?f.Pixel(), buf: []f.Pixel()) u8 {
        \\    const p = opt orelse buf[0];
        \\    return p.r;
        \\}
        \\export fn probe() u8 { var buf: [1]P = .{.{.r=40,.g=1}}; return read(.rgb,null,&buf) + read(.rgb,.{.r=2,.g=4},&buf); }
    , "probe", 42);
}

test "recursive tagged result uses the declared error set with a union input" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: u8 };
        \\const Result = union(enum) {
        \\    a: u8, b: u8,
        \\    fn init(u: U, n: u8) error{Bad}!Result {
        \\        if (n == 8) return error.Bad;
        \\        if (n != 0) return init(u,n-1);
        \\        return .{.a=u.a};
        \\    }
        \\};
        \\export fn probe() u8 { const r = Result.init(.{.a=42}, 3) catch return 0; return r.a; }
    , "probe", 42);
}

test "a captured packed array supplies a union slice of the same factory type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Alpha(comptime T: type) type { return packed struct { a: T }; }
        \\const A = Alpha(u8);
        \\const U = union(enum) { alpha: []A, other: u8 };
        \\const V = union(enum) { alpha: A, other: u8 };
        \\fn read(v: V) u8 { switch (v) { inline .alpha => |px| {
        \\    const T = @TypeOf(px);
        \\    var arr: [2]T = @splat(px);
        \\    const u: U = @unionInit(U, "alpha", &arr);
        \\    return u.alpha[1].a;
        \\}, else => return 0 } }
        \\export fn probe() u8 { return read(.{ .alpha = .{ .a = 42 } }); }
    , "probe", 42);
}

test "reflected slice retains the packed element's factory arguments" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Alpha(comptime T: type) type { return packed struct { a: T }; }
        \\const A = Alpha(u8);
        \\fn check(comptime T: type, a: T) u8 { return a[0].a; }
        \\inline fn forward(a: anytype) u8 { return check(@TypeOf(a), a); }
        \\export fn probe() u8 { var data: [2]A = .{.{.a=7},.{.a=42}}; const a: []A = &data; return forward(a); }
    , "probe", 7);
}

test "anonymous slice field captures a local record containing packed union payloads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct { r: u8, g: u8 };
        \\const U = union(enum) { a: P, b: u8 };
        \\export fn probe() u8 {
        \\    const Pair = struct { x: U, y: U };
        \\    const rows = [_]struct { name: []const u8, pairs: []const Pair }{
        \\        .{.name="a",.pairs=&.{.{.x=.{.a=.{.r=2,.g=0}},.y=.{.b=40}}}},
        \\    };
        \\    return rows[0].pairs[0].x.a.r + rows[0].pairs[0].y.b;
        \\}
    , "probe", 42);
}

test "inline switch tag names select packed flags across loop iterations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { a, b, c };
        \\const P = packed struct(u8) { a: bool = false, b: bool = false, _: u6 = 0 };
        \\fn set(items: []const E) u8 {
        \\    var flags: P = .{};
        \\    for (items) |item| {
        \\        switch (item) {
        \\            inline .a, .b => |tag| {
        \\                if (@field(flags, @tagName(tag))) return 9;
        \\                @field(flags, @tagName(tag)) = true;
        \\            },
        \\            else => break,
        \\        }
        \\    }
        \\    return @bitCast(flags);
        \\}
        \\export fn start() u8 { return set(&.{.a,.b}) + set(&.{.b,.b}) + 30; }
    , "start", 42);
}

test "a generated packed record differs from a declared packed type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Make(comptime T: type) type { return packed struct { a: T }; }
        \\const R = packed struct { r: u8, g: u8 };
        \\const A = Make(u8);
        \\fn choose(comptime T: type) u8 { return if (T == R) 2 else 40; }
        \\export fn probe() u8 { return choose(A) + choose(R); }
    , "probe", 42);
}

test "a packed payload's type supplies the receiver of a result-typed call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct { a: u8, b: u8, fn make(n: u8) @This() { return .{ .a = n, .b = 3 }; } };
        \\const U = union(enum) { p: P, b: u8 };
        \\fn run(u: U) u8 { switch (u) { inline .p => |px| {
        \\    const expected: @TypeOf(px) = .make(42);
        \\    return expected.a;
        \\}, else => return 0 } }
        \\export fn probe() u8 { return run(.{ .p = .{ .a = 40, .b = 3 } }); }
    , "probe", 42);
}

test "a qualified packed pointer updates one bit in an indexed word" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const C = struct {
        \\    pub const Flags = packed struct {
        \\        const Bits = u30;
        \\        a: bool, used: bool, _: Bits = 0,
        \\        comptime { if (@sizeOf(Flags) != expected) @compileError("bad flags"); }
        \\    };
        \\};
        \\fn set(items: []u32, i: usize) void {
        \\    const flags: *C.Flags = @ptrCast(&items[i]);
        \\    flags.used = true;
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u32{ 3, 37 };
        \\    set(&a, 1);
        \\    return @intCast(a[0] + a[1]);
        \\}
    ;
    try tests.checkSource(&s, "const expected = 4;" ++ source, "start", 42);
    try testing.expectError(error.ComptimeError, s.begin("const expected = 2;" ++ source, "start"));
}

test "a runtime union slice indexes a packed method receiver" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Cell = packed struct(u16) {
        \\    x: u8,
        \\    y: u8,
        \\    fn read(self: @This()) u8 { return self.y; }
        \\};
        \\const Tag = enum { cells, empty };
        \\const View = union(Tag) { cells: []Cell, empty: []Cell };
        \\fn read(v: View, i: usize) u8 {
        \\    switch (v) { .cells => |items| return items[i].read(), .empty => return 0 }
        \\}
        \\export fn start() u8 {
        \\    var cells = [_]Cell{ .{ .x = 1, .y = 2 }, .{ .x = 3, .y = 42 } };
        \\    const v: View = if (cells[0].x == 1) .{ .cells = &cells } else .{ .empty = &cells };
        \\    return read(v, 1);
        \\}
    , "start", 42);
}

test "a selected cast takes its width from the packed destination" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = packed struct { x: u6 };
        \\const B = packed struct { x: u8 };
        \\fn make(comptime T: type, n: u16) T {
        \\    var dst: T = undefined;
        \\    dst.x = switch (T) { B => 3, else => @intCast(n) };
        \\    return dst;
        \\}
        \\export fn start() u8 { return make(A, 42).x; }
    , "start", 42);
}

test "returning a partially written packed record preserves initialized bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct { lo: u3, gap: u2 = 3, hi: u3 };
        \\fn make(n: u3) P {
        \\    var p: P = undefined;
        \\    p.hi = n;
        \\    p.lo = 2;
        \\    return p;
        \\}
        \\comptime { if (make(6).gap != 0) @compileError("unexpected comptime bits"); }
        \\export fn probe() u8 { return @as(u8, @bitCast(make(6))) & 0xe7; }
    , "probe", 0xc2);
}

test "a recursive packed factory method takes a tagged snapshot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: u8 };
        \\fn Box(comptime T: type) type {
        \\    return packed struct {
        \\        n: T,
        \\        const Self = @This();
        \\        fn read(u: U) Self {
        \\            return switch (u) {
        \\                .a => |x| .{ .n = x },
        \\                .b => |x| read(.{ .a = x + 1 }),
        \\            };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Box(u8).read(.{ .b = 41 }).n; }
    , "start", 42);
}

test "an imported packed constant uses its specialization for a method call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return lib.A.full.read(); }
        },
        .{ .path = "lib.zig", .bytes =
        \\fn Byte(comptime n: u8) type {
        \\    return packed struct {
        \\        const Self = @This();
        \\        const Max: u8 = n + 2;
        \\        x: u8,
        \\        pub const full: Self = @bitCast(Max);
        \\        pub fn read(self: Self) u8 { return self.x; }
        \\    };
        \\}
        \\pub const A = Byte(40);
        },
    }, "start", 42);
}

test "a later guard checks whether the full packed store executed" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    const source =
        \\const P = packed struct(u8) { low: u7, high: bool };
        \\fn pick(x: u7, read: bool) u8 {
        \\    var p: P = undefined;
        \\    if (x != 0) p = .{ .low = x, .high = false };
        \\    if (read) return @bitCast(p);
        \\    return 3;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return pick(0, false) + pick(39, true); }", "start", 42);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return pick(0, true); }", "start", error.ReachedUnreachable);
}

test "packed factory Self result feeds another method through a type parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Set(comptime bits: u16) type {
        \\    return packed struct {
        \\        const Self = @This();
        \\        mask: @Int(.unsigned, bits),
        \\        const empty: Self = .{ .mask = 0 };
        \\        const full: Self = .{ .mask = 31 };
        \\        fn complement(self: Self) Self { return .{ .mask = ~self.mask }; }
        \\        fn eql(self: Self, other: Self) bool { return self.mask == other.mask; }
        \\    };
        \\}
        \\fn check(comptime T: type) bool {
        \\    const empty = T.empty;
        \\    const full = T.full;
        \\    return empty.complement().eql(full);
        \\}
        \\export fn start() u8 { return @intFromBool(check(Set(5))); }
    , "start", 1);
}

test "packed bitcast value borrows its carrier for a const Self method" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Bits = packed struct {
        \\    const Self = @This();
        \\    low: u6,
        \\    high: u2,
        \\    fn count(self: *const Self) usize { return @as(usize, self.low) + 1; }
        \\};
        \\fn read(byte: u8) usize {
        \\    const bits: Bits = @bitCast(byte);
        \\    return bits.count();
        \\}
        \\export fn start() u32 { return @intCast(read(169)); }
    , "start", 42);
}

test "packed Self crosses value and pointer methods on both sides of a word" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Set(comptime bits: u16) type {
        \\    return packed struct(Mask) {
        \\        const Self = @This();
        \\        const Mask = @Int(.unsigned, bits);
        \\        mask: Mask,
        \\        const full: Self = .{ .mask = ~@as(Mask, 0) };
        \\        fn count(self: Self) usize { return @popCount(self.mask); }
        \\        fn clear(self: *Self) void { self.mask = 0; }
        \\        fn cleared(self: Self) Self {
        \\            var copy = self;
        \\            copy.clear();
        \\            return copy;
        \\        }
        \\    };
        \\}
        \\fn check(comptime T: type) usize {
        \\    const full = T.full;
        \\    if (full.cleared().count() != 0) return 0;
        \\    return full.count();
        \\}
        \\export fn start() u8 { return @intCast(check(Set(64)) + check(Set(127))); }
    , "start", 191);
}

const methods_pair =
    \\fn Methods(comptime Owner: type, comptime Elem: type) type {
    \\    const Word = [2]Elem;
    \\    return packed struct(u0) {
    \\        pub fn size() usize { return @sizeOf(Owner) + @sizeOf(Word); }
    \\    };
    \\}
    \\fn Pair(comptime T: type) type { return extern struct { methods: Methods(@This(), T) = .{}, x: T, y: T }; }
    \\const P = Pair(u8);
    \\
;

const reflected_address =
    \\fn loop(comptime S: type, p: *S) u8 {
    \\    switch (@typeInfo(S)) {
    \\        .@"struct" => |info| {
    \\            inline for (info.field_types, info.field_names) |T, name| {
    \\                switch (@typeInfo(T)) {
    \\                    .@"struct" => return use(T, &@field(p, name)),
    \\                    else => {},
    \\                }
    \\            }
    \\        },
    \\        else => {},
    \\    }
    \\    return 0;
    \\}
    \\export fn start() u8 { var p = P{ .x = 1, .y = 42 }; return loop(P, &p); }
    \\
;

test "a reflected empty packed field has a specialized address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, methods_pair ++ reflected_address ++
        \\fn use(comptime T: type, p: *T) u8 { _ = p; return 42; }
    , "start", 42);
    try tests.checkSource(&s, methods_pair ++ reflected_address ++
        \\fn use(comptime T: type, p: *T) u8 { const n: u0 = @bitCast(p.*); return @as(u8, n) + 42; }
    , "start", 42);
    try tests.checkSource(&s, methods_pair ++ reflected_address ++
        \\fn use(comptime T: type, p: *T) u8 { p.* = @bitCast(@byteSwap(@as(u0, @bitCast(p.*)))); return 42; }
    , "start", 42);
}

test "a reflected field and its namespace share opaque function captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, reflected_address ++
        \\fn Scale(comptime T: type) fn (anytype) T {
        \\    switch (@typeInfo(T)) {
        \\        .int => return (struct { pub fn scale(v: anytype) T { return @intCast(v); } }).scale,
        \\        else => unreachable,
        \\    }
        \\}
        \\fn Methods(comptime Owner: type, comptime Elem: type) type {
        \\    const word = Scale(Elem);
        \\    const flag = Elem != void;
        \\    const other = Scale(u16);
        \\    return packed struct(u0) {
        \\        const Self = @This();
        \\        comptime { if (@FieldType(Owner, "methods") != Self) @compileError("wrong"); }
        \\        pub fn size() usize { return @sizeOf(Owner) + word(1) + @intFromBool(flag) + other(1); }
        \\    };
        \\}
        \\fn Pair(comptime T: type) type { return extern struct { methods: Methods(@This(), T) = .{}, x: T, y: T }; }
        \\const P = Pair(u8);
        \\fn use(comptime T: type, p: *T) u8 { p.* = @bitCast(@byteSwap(@as(u0, @bitCast(p.*)))); return 42; }
    , "start", 42);
}

test "a comptime enum constructor captures a reflected field factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, methods_pair ++
        \\const A = enum { one, pub fn fromByteUnits(n: usize) A { if (n != 1) unreachable; return .one; } };
        \\fn add(comptime a: A) u8 { return if (a == .one) 43 else 0; }
        \\fn loop(comptime S: type) u8 {
        \\    switch (@typeInfo(S)) {
        \\        .@"struct" => |info| {
        \\            inline for (info.field_types, info.field_attrs) |T, attr| {
        \\                switch (@typeInfo(T)) {
        \\                    .@"struct" => return add(.fromByteUnits(attr.@"align" orelse @alignOf(T))),
        \\                    else => {},
        \\                }
        \\            }
        \\        },
        \\        else => {},
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 { return loop(P); }
    , "start", 43);
}

test "repeated slice signatures share closed field factories" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn width(comptime T: type) comptime_int { return @bitSizeOf(T); }
        \\fn Methods(comptime Owner: type, comptime Elem: type) type {
        \\    const n = width(Elem) + width(Elem) + width(Elem) + width(Elem) + width(Elem);
        \\    return packed struct(u0) {
        \\        pub fn size() usize { return @sizeOf(Owner) + n; }
        \\    };
        \\}
    ;
    const suffix =
        \\fn empty(comptime T: type) error{Empty}![]T { return error.Empty; }
        \\export fn start() u8 {
    ++ tests.repeat("if (empty(P)) |_| return 1 else |_| {}", 220) ++
        \\    return 42;
        \\}
    ;
    testing.allocator.free(try s.compile(prefix ++
        \\const P = packed struct { methods: Methods(@This(), u3) = .{}, x: u3, y: u5 };
        \\fn view(comptime T: type, src: [*]u8, n: usize) error{Empty}![]T {
        \\    if (n == 0) return error.Empty;
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(src);
        \\    return ptr[0..n];
        \\}
        \\export fn start() u8 { var a = [_]u8{ 1, 42 };
    ++ tests.repeat("_ = view(P, &a, 2) catch return 1;", 220) ++ "return 42; }", "start"));
    testing.allocator.free(try s.compile(prefix ++
        \\fn Pair(comptime T: type) type { return extern struct { methods: Methods(@This(), T) = .{}, a: T, b: T }; }
        \\const P = Pair(u8);
    ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++
        \\fn Pair(comptime T: type) type { return extern struct { methods: Methods(@This(), T) = .{}, a: T, b: T }; }
        \\const P = Pair(u8);
        \\fn make(a: u8) P { return .{ .a = a, .b = 35 }; }
        \\export fn start() u8 {
        \\    if (@sizeOf(P) != 2) return 1;
        \\    const v = make(7);
        \\    return v.a + v.b;
        \\}
    , "start", 42);
    const fields = comptime blk: {
        var text: []const u8 = "";
        for (0..105) |i| text = text ++ std.fmt.comptimePrint("m{d}: Methods(@This(), u3) = .{{}},", .{i});
        break :blk text;
    };
    try tests.checkSource(&s, prefix ++ "const P = packed struct {" ++ fields ++ "x: u8 };" ++
        "const Q = packed struct {" ++ fields ++ "x: u16 };" ++
        "export fn start() u8 { return @bitSizeOf(P) + @bitSizeOf(Q) + 18; }", "start", 42);
}

test "a fallible generic slice result accepts a packed child" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn view(comptime T: type, src: [*]u8, n: usize) error{Empty}![]T {
        \\    if (n == 0) return error.Empty;
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(src);
        \\    return ptr[0..n];
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 1, 42 };
        \\    if (view(P, &a, 0)) |_| return 2 else |_| {}
        \\    const b = view(P, &a, 2) catch return 1;
        \\    if (@as(u8, @bitCast(b[1])) != 42) return 0;
        \\    return b[1].y;
        \\}
    ;
    // The stride and carrier stay the same when y moves from bit 3 to bit 0.
    const high = "const P = packed struct { x: u3, y: u5 };\n" ++ body;
    const low = "const P = packed struct { y: u5, x: u3 };\n" ++ body;
    try tests.checkSource(&s, high, "start", 5);
    try tests.checkSource(&s, low, "start", 10);
    try tests.checkSource(&s, high, "start", 5);
}

test "a slice cast resolves a qualified packed element" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Parent = struct { const Bits = packed struct(u32) { lo: u16, hi: u16 }; };
        \\fn read(words: []const u32) u16 {
        \\    const vals: []const Parent.Bits = @ptrCast(words);
        \\    return vals[1].hi;
        \\}
        \\export fn start() u16 { return read(&.{ 5, 0x002a0007 }); }
    , "start", 42);
}

test "a loop writes a packed slot without proving it initialized on the zero-trip path" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const P = packed struct(u8) { n: u7, valid: bool };
        \\fn read(values: []const u8) u8 {
        \\    var result: P = undefined;
        \\    var total: u8 = 0;
        \\    for (values) |v| {
        \\        if (v != 0) {
        \\            result = .{ .n = @intCast(v), .valid = true };
        \\            total += result.n;
        \\        }
        \\    }
    ;
    const tail =
        \\}
        \\export fn start() u8 { return read(&.{ 3, 39, 0 }); }
    ;
    try tests.checkSource(&s, head ++ "return total;" ++ tail, "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "return total + result.n;" ++ tail, "start"));
}

test "mutable local packed struct in a loop keeps its conditional initializer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(flag: bool) u8 {
        \\    var result: u8 = 0;
        \\    while (true) {
        \\        const Op = packed struct {
        \\            n: u8,
        \\            pub const small: @This() = .{ .n = 10 };
        \\            pub const large: @This() = .{ .n = 19 };
        \\        };
        \\        var op: Op = if (flag) .small else .large;
        \\        op.n += 1;
        \\        result = op.n;
        \\        break;
        \\    }
        \\    return result;
        \\}
        \\export fn start() u8 { return 2 * read(true) + read(false); }
    , "start", 42);
}

test "comptime packed parameter supplies bits to a local variable" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u3) { bytes = 2 };
        \\const Header = packed struct(u32) {
        \\    kind: Kind, field: u29,
        \\    inline fn bits(comptime self: Header) u32 {
        \\        const result = comptime b: {
        \\            var raw: u32 = @bitCast(self);
        \\            var buf: [5]u8 = undefined;
        \\            const len: u3 = for (0..5) |i| {
        \\                if (raw < 128) {
        \\                    buf[i] = @intCast(raw);
        \\                    break i + 1;
        \\                } else {
        \\                    buf[i] = 128 | @as(u8, @intCast(raw & 127));
        \\                }
        \\                raw >>= 7;
        \\            } else unreachable;
        \\            break :b read(.{buf[0..len]});
        \\        };
        \\        return result;
        \\    }
        \\};
        \\inline fn read(args: anytype) u32 {
        \\    const bytes = args[0];
        \\    return bytes.len * 1000 + @as(u32, bytes[0]) * 10 + bytes[1];
        \\}
        \\export fn start() u32 {
        \\    const h: Header = .{ .kind = .bytes, .field = 37 };
        \\    return h.bits();
        \\}
    , "start", 3702);
}

test "computed slice results and empty literals share the packed field type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flag = packed struct(u8) { x: bool, n: u7 };
        \\const Row = struct { flag: Flag };
        \\fn FieldType(comptime field: []const u8) type { return @FieldType(Row, field); }
        \\fn items(comptime field: []const u8, buf: []u8) []FieldType(field) {
        \\    const F = FieldType(field);
        \\    if (buf.len == 0) return &[_]F{};
        \\    const p: [*]F = @ptrCast(buf.ptr);
        \\    return p[0..buf.len];
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 2, 84 };
        \\    const flags = items("flag", &buf);
        \\    return flags[1].n + @as(u8, @intCast(items("flag", buf[0..0]).len));
        \\}
    , "start", 42);
}

test "memset writes whole packed values through a factory's slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pixel = packed struct { r: u8, b: u8 };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        pub fn set(buf: []T, v: T) void { @memset(buf, v); }
        \\        pub fn sum(buf: []const T) u8 {
        \\            var n: u8 = 0;
        \\            for (buf) |p| n += p.r;
        \\            return n;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a: [3]Pixel = undefined;
        \\    Box(Pixel).set(&a, .{ .r = 13, .b = 3 });
        \\    return Box(Pixel).sum(&a) + a[2].b;
        \\}
    , "start", 42);
}

test "file-level packed array elements support initializers and indexed stores" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pixel = packed struct { r: u8, b: u8 };
        \\export fn start() u8 {
        \\    var a = [_]Pixel{ .{ .r = 40, .b = 1 }, undefined };
        \\    a[1] = .{ .r = 3, .b = 2 };
        \\    return a[0].r + a[1].b;
        \\}
    , "start", 42);
}

test "a factory checks the bit width of a specialized packed argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Cell(comptime bits: usize) type {
        \\    return packed struct {
        \\        x: @Int(.unsigned, bits),
        \\        const Self = @This();
        \\        pub fn init() Self { return .{ .x = 2 }; }
        \\        pub fn read(self: Self) u8 { return self.x; }
        \\        pub fn box(self: Self) Box { return @unionInit(Box, "b", self); }
        \\    };
        \\}
        \\const A = Cell(4);
        \\const B = Cell(2);
        \\const Box = union(enum) { b: B, a: A };
        \\const Kind = enum { many, small };
        \\const Span = union(Kind) { many: []A, small: u8 };
        \\fn make(n: u8) Span { return .{ .small = n }; }
        \\fn zero(comptime T: type) T {
        \\    var v: T = undefined;
        \\    v.x = 0;
        \\    return v;
        \\}
        \\fn Buffer(comptime T: type) type {
        \\    comptime if (@bitSizeOf(T) >= 8) @compileError("too wide");
        \\    return struct {
        \\        pub fn width() u8 {
        \\            const U = @typeInfo(T).@"struct".backing_integer.?;
        \\            return @bitSizeOf(U);
        \\        }
        \\        pub fn bits(x: T) u8 {
        \\            const U = @typeInfo(T).@"struct".backing_integer.?;
        \\            return @as(U, @bitCast(x));
        \\        }
        \\        pub fn read(x: ?T) u8 { if (x) |v| return v.x; return 1; }
        \\        pub fn elementBits(buf: []T) u8 {
        \\            @memset(buf, T.init());
        \\            if (buf.len != 0) {
        \\                var cells: [2]T = @splat(T.init());
        \\                cells[0] = buf[0];
        \\                return cells[0].x;
        \\            }
        \\            const U = @typeInfo(@TypeOf(buf)).pointer.child;
        \\            return @bitSizeOf(U);
        \\        }
        \\        fn get() T {
        \\            const U = @typeInfo(T).@"struct".backing_integer.?;
        \\            return @as(T, @bitCast(@as(U, 2)));
        \\        }
        \\        pub fn initial() u8 {
        \\            if (T.init().read() != 2) return 0;
        \\            if (T.read(T.init()) != 2) return 0;
        \\            if (T.init().box().b.x != 2) return 0;
        \\            var cells: [2]T = @splat(zero(T));
        \\            cells[1] = get();
        \\            return bits(cells[0]) + bits(cells[1]);
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (Buffer(A).read(.{ .x = 13 }) + Buffer(B).read(null) != 14) return 0;
        \\    if (Buffer(A).bits(.{ .x = 10 }) + Buffer(B).bits(.{ .x = 3 }) != 13) return 0;
        \\    const v: B = .{ .x = 1 };
        \\    if (v.box().b.x != 1) return 0;
        \\    if (Buffer(B).initial() != 2) return 0;
        \\    if (Buffer(B).elementBits(&.{}) != 2) return 0;
        \\    return make(Buffer(A).width() * 10 + Buffer(B).width()).small;
        \\}
    , "start", 42);
}

test "optional packed factory parameter forwards a literal or null" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pixel = packed struct { r: u8, b: u8 };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        pub fn read(v: ?T) u8 { return get(v); }
        \\        fn get(v: ?T) u8 { if (v) |x| return x.r; return 2; }
        \\    };
        \\}
        \\export fn start() u8 { return Box(Pixel).read(.{ .r = 40, .b = 9 }) + Box(Pixel).read(null); }
    , "start", 42);
}

test "inline for selects the packed literal layout per iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = packed struct(u16) { r: u8, b: u8 };
        \\const B = packed struct(u16) { b: u8, r: u8 };
        \\export fn start() u8 {
        \\    var sum: u8 = 0;
        \\    inline for (.{ A, B }) |T| {
        \\        const v = T{ .r = 21, .b = 1 };
        \\        const expected: T = .{ .r = 20, .b = 1 };
        \\        sum += v.b + expected.r;
        \\    }
        \\    return sum;
        \\}
    , "start", 42);
}

test "packed literals in a factory method use the captured type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = packed struct(u16) { r: u8, b: u8 };
        \\const B = packed struct(u16) { b: u8, r: u8 };
        \\fn Make(T: type) type {
        \\    return struct { fn run(x: u8) T { const v: T = .{ .r = x, .b = 2 }; return v; } };
        \\}
        \\export fn start() u8 { return Make(A).run(40).r + Make(B).run(1).b; }
    , "start", 42);
}

test "aligned generic slice results retain packed elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = enum { one, fn bytes(_: A) usize { return 1; } };
        \\fn view(comptime T: type, comptime a: ?A, b: []u8) error{Bad}![]align(if (a) |x| x.bytes() else @alignOf(T)) T {
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(b.ptr);
        \\    return ptr[0..b.len];
        \\}
        \\export fn start() u8 {
        \\    const Flag = packed struct(u8) { x: bool, n: u7 };
        \\    var buf = [_]u8{ 2, 84 };
        \\    const flags = view(Flag, null, &buf) catch return 0;
        \\    return flags[1].n;
        \\}
    , "start", 42);
}

test "a factory slice alias retains the packed element outside the factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn count(items: anytype) usize {
        \\    const info = @typeInfo(@TypeOf(items)).pointer;
        \\    return if (info.size == .slice) items.len else 0;
        \\}
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        const Slice = []T;
        \\        items: Slice,
        \\        fn reset(self: *@This(), buf: anytype) void { self.items.ptr = buf.ptr; }
        \\        fn at(self: *@This(), i: usize) *T { return &self.items[i]; }
        \\        fn init(buf: []u8) @This() { return .{ .items = @ptrCast(buf) }; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const Flag = packed struct(u8) { x: bool, y: bool, spare: u6 };
        \\    var flags = [_]u8{ 1, 2 };
        \\    var list = List(Flag).init(&flags);
        \\    var other = [_]u8{ 2, 1 };
        \\    const replacement = List(Flag).init(&other);
        \\    list.reset(replacement.items);
        \\    var n: u8 = 0;
        \\    for (0..count(list.items)) |i| {
        \\        if (list.items[i].y and !list.at(i).x) n += @intCast(i + 42);
        \\    }
        \\    return n;
        \\}
    , "start", 42);
}

test "packed field widths switch on the factory's captured enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { small, large, invalid };
        \\fn Box(comptime mode: Mode) type {
        \\    return packed struct {
        \\        pub const kind: Mode = mode;
        \\        const bits: usize = switch (mode) {
        \\            .small => 2,
        \\            .large => 8,
        \\            else => @compileError("invalid mode"),
        \\        };
        \\        pub const Value = @Int(.unsigned, bits);
        \\        x: Value,
        \\        const Self = @This();
        \\        pub fn choice(self: Self) Choice { return @unionInit(Choice, @tagName(mode), self); }
        \\        pub fn first(values: []const Self) Self { return values[0]; }
        \\        const initial: Value = 40;
        \\        const max: Value = @intCast((1 << bits) - 1);
        \\        pub fn maximum() Self { return .{ .x = max }; }
        \\        pub fn value() Self { return .{ .x = initial }; }
        \\        pub fn convert(c: Choice) Self {
        \\            return switch (c) { .small, .invalid => .{ .x = 2 }, inline else => |v| .{ .x = v.x } };
        \\        }
        \\    };
        \\}
        \\const A = Box(.small);
        \\const B = Box(.large);
        \\const Choice = union(Mode) { small: A, large: B, invalid: void };
        \\const Item = struct { c: Choice };
        \\fn read(item: Item) u8 { return B.convert(item.c).x; }
        \\fn width(comptime T: type, v: T) u8 { return @bitSizeOf(T) + @as(u8, v.x); }
        \\fn selected(comptime use: bool) u8 {
        \\    const b: B = if (use) B.value() else undefined;
        \\    return if (use) b.x else 2;
        \\}
        \\fn get(c: Choice) u8 {
        \\    return switch (c) { .small => |a| a.x, .large => |b| b.x, .invalid => 0 };
        \\}
        \\export fn start() u8 {
        \\    const a: A = .{ .x = 2 };
        \\    const b: B = .{ .x = 40 };
        \\    const pair = [_]B{ b, .{ .x = 2 } };
        \\    if (A.kind != .small or B.kind != .large) return 0;
        \\    if (B.first(&pair).x + pair[1].x != 42) return 0;
        \\    if (selected(true) + selected(false) != 42) return 0;
        \\    if (A.maximum().x != 3 or B.maximum().x != 255) return 0;
        \\    if (B.convert(.{ .large = b }).x != 40) return 0;
        \\    if (read(.{ .c = .{ .small = a } }) + read(.{ .c = .{ .large = b } }) != 42) return 0;
        \\    if (get(a.choice()) + get(b.choice()) != 42) return 0;
        \\    if (width(@TypeOf(a), a) != 4 or width(@TypeOf(b), b) != 48) return 0;
        \\    return @bitSizeOf(A) * 10 + @bitSizeOf(B);
        \\}
    , "start", 28);
}

test "comptime initializer inherits an imported packed type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn kind() lib.Kind { return .second; }
        \\export fn start() u8 {
        \\    const header: lib.Header = comptime .{ .kind = kind(), .count = 5 };
        \\    const items: [3]lib.Header = @splat(.{ .kind = .first, .count = 7 });
        \\    if (items[2].count != 7) return 0;
        \\    return header.bits();
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Kind = enum(u3) { first = 0, second = 2 };
        \\pub const Header = packed struct(u8) {
        \\    kind: Kind, count: u5,
        \\    pub fn bits(comptime self: Header) u8 { return @bitCast(self); }
        \\};
        },
    }, "start", 42);
}

test "nested packed constants name their own type in annotations and literals" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    const Inner = packed struct {
        \\        n: u6,
        \\        const first: Inner = .{ .n = 2 };
        \\        const last = Inner{ .n = 40 };
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const a = Outer.Inner.first;
        \\    const b = Outer.Inner.last;
        \\    return a.n + b.n;
        \\}
    , "start", 42);
}

test "packed field default resolves a declaration literal in its field type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Inner = packed struct {
        \\    n: u6,
        \\    const none: Inner = .{ .n = 40 };
        \\};
        \\const Item = packed struct { flag: u2, inner: Inner = .none };
        \\const item: Item = .{ .flag = 2 };
        \\export fn start() u8 {
        \\    const v = item;
        \\    return @as(u8, v.inner.n) + v.flag;
        \\}
    , "start", 42);
}

test "packed array fields resolve declaration literals at the element stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Slot = packed struct {
        \\    n: u16,
        \\    const first: Slot = .{ .n = 2 };
        \\    const last: Slot = .{ .n = 40 };
        \\};
        \\const Format = struct { slots: [2]Slot };
        \\export fn start() u8 {
        \\    const f: Format = .{ .slots = .{ .first, .last } };
        \\    if (f.slots[0].n != 2) return 1;
        \\    var sum: u16 = 0;
        \\    for (f.slots) |slot| sum += slot.n;
        \\    return @intCast(sum);
        \\}
    , "start", 42);
}

test "nested packed layout resolves a qualified tag factory and an enclosing index" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn KindOf(comptime T: type) type { _ = T; return enum(u2) { a, b }; }
        \\const Outer = packed struct {
        \\    field: Outer.Inner,
        \\    comptime { if (@sizeOf(Outer) != 1) @compileError("bad size"); }
        \\    const Index = enum(u1) { a, b };
        \\    const Inner = packed struct {
        \\        tag: Inner.Tag,
        \\        index: Index,
        \\        payload: Inner.Payload,
        \\        const Payload = packed union { a: u5, b: u5 };
        \\        const Tag = KindOf(Inner.Payload);
        \\    };
        \\};
        \\export fn start() u8 { return @bitSizeOf(Outer); }
    , "start", 8);
}

test "a packed union tag alias can name a member before layout completes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn KindOf(comptime T: type) type { _ = T; return enum(u2) { a, b }; }
        \\const Outer = packed struct {
        \\    payload: Outer.Payload,
        \\    comptime { if (@sizeOf(Outer) != 8) @compileError("bad width"); }
        \\    const Payload = packed union {
        \\        raw: u42,
        \\        bits: packed struct { index: Index, kind: Payload.Kind, rest: u37 },
        \\        const Kind = KindOf(Payload.Data);
        \\        const Data = packed union { a: u8, b: u8 };
        \\    };
        \\    const Index = enum(u3) { a, b };
        \\};
        \\export fn start() u8 { return @bitSizeOf(Outer); }
    , "start", 42);
}

test "a factory captures the same packed row for its array and setter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Key = enum { a, b, c };
        \\const State = packed struct {
        \\    n: u7 = 21,
        \\    inline fn index(self: State) usize { return self.n % 2; }
        \\};
        \\fn Table(comptime T: type) type {
        \\    const len = @typeInfo(T).@"enum".field_values.len;
        \\    const Row = packed struct { flag: bool, state: State };
        \\    return struct {
        \\        data: [len]Row,
        \\        fn set(self: *@This(), state: State, row: Row) void { self.data[state.index()] = row; }
        \\        fn get(self: @This(), i: usize) Row { return self.data[i]; }
        \\    };
        \\}
        \\fn build(comptime T: type) Table(T) {
        \\    var table: Table(T) = undefined;
        \\    table.data[0] = .{ .flag = true, .state = .{} };
        \\    table.set(.{}, .{ .flag = false, .state = .{} });
        \\    return table;
        \\}
        \\export fn start() u8 {
        \\    const t = comptime build(Key);
        \\    const row = t.get(1);
        \\    if (!t.data[0].flag or row.flag) return 0;
        \\    return t.data[0].state.n + row.state.n;
        \\}
    , "start", 42);
}

test "packed return applies defaults in both inferred if arms" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = packed struct(u8) { active: bool = false, code: u7 = 21 };
        \\fn choose(n: u8) Flags {
        \\    return if (n == 0) .{ .active = true } else .{};
        \\}
        \\fn encode(n: u7) Flags {
        \\    return if (n != 0) .{ .active = true, .code = n } else .{};
        \\}
        \\export fn start() u8 {
        \\    if (@as(u8, @bitCast(encode(85))) != 171) return 1;
        \\    if (@as(u8, @bitCast(encode(0))) != 42) return 2;
        \\    const a: u8 = @bitCast(choose(0));
        \\    const b: u8 = @bitCast(choose(1));
        \\    return if (a == 43) b else 0;
        \\}
    , "start", 42);
}

test "nested packed method compares a sibling constant across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Outer = struct {
        \\    const Flags = packed struct {
        \\        a: bool, b: bool,
        \\        fn differs(value: Flags) bool { return value != initial; }
        \\        const initial: Flags = .{ .a = true, .b =
    ;
    const tail =
        \\        };
        \\    };
        \\};
        \\export fn start() u8 {
        \\    return if (Outer.Flags.differs(.{ .a = true, .b = false })) 7 else 42;
        \\}
    ;
    try tests.checkSource(&s, source ++ " false" ++ tail, "start", 42);
    try tests.checkSource(&s, source ++ " true" ++ tail, "start", 7);
}

test "a method on a try payload resolves its comptime packed parameter in the outer namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Codec = struct {
        \\    const Variant = packed struct {
        \\        flag: bool,
        \\        pub const standard: Variant = .{ .flag = true };
        \\    };
        \\    const Decoder = struct {
        \\        n: u8,
        \\        pub fn decode(self: Decoder, comptime variant: Variant) error{Bad}!u8 {
        \\            return if (variant.flag) self.n else error.Bad;
        \\        }
        \\    };
        \\    fn make(n: u8) error{Bad}!Decoder {
        \\        if (n == 0) return error.Bad;
        \\        return .{ .n = n };
        \\    }
        \\};
        \\fn read() error{Bad}!u8 {
        \\    return (try Codec.make(42)).decode(
    ;
    const tail = "); }\nexport fn start() u8 { return read() catch 0; }";
    try tests.checkSource(&s, head ++ ".standard" ++ tail, "start", 42);
    try testing.expectError(error.MissingMember, s.begin(head ++ ".missing" ++ tail, "start"));
}

test "conditional packed literals inherit the declared type and defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Flags = packed struct(u8) { enabled: bool = false, level: u7 = 2 };
        \\const Options = struct { key: ?u8 };
        \\export fn start() u8 {
        \\    return read(.{ .key = 7 }) * 10 + read(.{ .key = null });
        \\}
        \\fn read(options: Options) u8 {
        \\    const flags: Flags = if (options.key != null)
    ;
    const tail = " else .{}; return @bitCast(flags); }";
    try tests.checkSource(&s, head ++ " .{ .enabled = true }" ++ tail, "start", 54);
    try testing.expectError(error.MissingMember, s.begin(head ++ " .{ .unknown = true }" ++ tail, "start"));
}

test "inline for captures qualified packed array constants" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const menu =
        \\const Menu = struct {
        \\    pub const Drink = packed struct {
        \\        hot: bool = false,
        \\        sweet: bool = true,
        \\        pub const tea: Drink = .{ .hot = true, .sweet = false };
        \\        pub const milk: Drink = .{ .hot = false, .sweet = true };
        \\    };
        \\    pub fn price(comptime d: Drink) u8 { return if (d.hot) 2 else if (d.sweet) 4 else 0; }
        \\};
        \\
    ;
    try tests.checkSource(&s, menu ++
        \\export fn start() u8 {
        \\    var total: u8 = 0;
        \\    inline for ([_]Menu.Drink{ .milk, .tea }) |d| {
        \\        total = total * 10 + Menu.price(d);
        \\    }
        \\    return total;
        \\}
    , "start", 42);
    try testing.expectError(error.RuntimeArgument, s.compile(menu ++
        \\fn read(d: Menu.Drink) u8 { return Menu.price(d); }
        \\export fn start() u8 { return read(.milk); }
    , "start"));
}

test "a packed receiver forwards an incoming field address through generic calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Handle = struct { context: ?*anyopaque, table: *const Table };
        \\const Table = struct { visit: *const fn (?*anyopaque, *u32) void };
        \\fn advance(_: ?*anyopaque, ptr: *u32) void { ptr.* += 1; }
        \\fn forward(h: Handle, comptime T: type, p: *T) error{Empty}!void {
        \\    return visit(h, T, p);
        \\}
        \\fn visit(h: Handle, comptime T: type, p: *T) error{Empty}!void {
        \\    h.table.visit(h.context, @ptrCast(p));
        \\}
        \\const Bits = packed struct(u32) {
        \\    count: u32,
        \\    fn update(p: *Bits, h: Handle) error{Empty}!void {
        \\        if (p.count == 0) return error.Empty;
        \\        return forward(h, Bits, p);
        \\    }
        \\};
        \\const State = struct { marker: u32, bits: Bits };
        \\fn run(s: *State, h: Handle) error{Empty}!void {
        \\    while (s.bits.count < 42) try s.bits.update(h);
        \\}
        \\var state: State = .{ .marker = 7, .bits = .{ .count = 41 } };
        \\const table: Table = .{ .visit = advance };
    ;
    try tests.checkSource(&s, head ++
        \\export fn start() u32 {
        \\    run(&state, .{ .context = null, .table = &table }) catch return 1;
        \\    return state.bits.count;
        \\}
    , "start", 42);
    try tests.checkSource(&s, head ++
        \\var saved: *u32 = undefined;
        \\fn save(_: ?*anyopaque, ptr: *u32) void { saved = ptr; }
        \\const retaining: Table = .{ .visit = save };
        \\inline fn relay(p: *Bits) error{Empty}!void {
        \\    return visit(.{ .context = null, .table = &retaining }, Bits, p);
        \\}
        \\export fn start() u32 {
        \\    var local = Bits{ .count = 41 };
        \\    relay(&local) catch return 1;
        \\    return saved.*;
        \\}
    , "start", 41);
}

test "generic aligned pointer to a packed record field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const State = struct {
        \\    marker: u32,
        \\    bits: Bits,
        \\    const Bits = packed struct(u32) { flag: bool, count: u31 };
        \\    const Other = packed struct(u32) { flag: bool, count: u31 };
        \\};
        \\const Context = struct { state: *State };
        \\fn read(comptime T: type, p: *align(@alignOf(u32)) const T) u32 { return p.count; }
        \\export fn start() u32 {
        \\    var state: State = .{ .marker = 7, .bits = .{ .flag = true, .count = 42 } };
        \\    return sample(.{ .state = &state });
        \\}
        \\fn sample(ctx: Context) u32 {
        \\    return read(State.
    ;
    const tail = ", &ctx.state.bits); }";
    try tests.checkSource(&s, head ++ "Bits" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
}

test "indexed record store preserves neighboring packed bits and the other element" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct {
        \\    common: packed struct(u8) { len: Len, flags: u3 },
        \\    const Len = enum(u5) { free = 10, _ };
        \\};
        \\const Context = struct { rows: [2]Row };
        \\fn set(ctx: *Context, i: usize) void {
        \\    ctx.rows[i].common.len = .free;
        \\}
        \\export fn start() u8 {
        \\    var ctx: Context = .{ .rows = @splat(.{ .common = .{ .len = @fromBackingInt(21), .flags = 1 } }) };
        \\    set(&ctx, 1);
        \\    if (@backingInt(ctx.rows[0].common) != 53) return 0;
        \\    return @backingInt(ctx.rows[1].common);
        \\}
    , "start", 42);
}

test "a local extern record preserves neighboring bits across an erased borrow and packed field store" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Bits = packed struct(u8) { flag: bool, n: u7 };
        \\const Row = extern struct { tag: u8, bits: Bits };
        \\fn make(comptime T: type) T {
        \\    const info = @typeInfo(T).@"struct";
        \\    var v: T = if (info.layout == .@"extern") unreachable else undefined;
        \\    v.flag = true;
        \\    v.n = @as(@TypeOf(v.n), 39);
        \\    return v;
        \\}
        \\fn present(p: ?*const anyopaque) bool { return p != null; }
        \\export fn start() u8 {
        \\    var row = Row{ .tag = 3, .bits = make(Bits) };
        \\    if (present(@as(*const anyopaque, @ptrCast(&row)))) row.bits.flag = false;
        \\    if (row.bits.flag) return 1;
        \\    return row.tag + row.bits.n;
        \\}
    , "start", 42);
}

test "a returned packed array field splats one value and leaves its neighbor undefined" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const P = packed struct(u16) { value: u15, flag: bool };
        \\const Table = struct { entries: [7]P, spare: [2]P };
        \\fn make(n: u15) Table {
        \\    return .{ .entries = @splat(.{ .value = n, .flag = true }), .spare = undefined };
        \\}
        \\export fn probe() u16 {
        \\    const t = make(37);
        \\    return
    ;
    try tests.checkSource(&s, head ++ " @as(u16, @bitCast(t.entries[6])) + t.entries[0].value; }", "probe", 0x804a);
    try tests.checkSource(&s, head ++ " t.spare[0].value; }", "probe", error.Uninitialized);
}

test "whole packed element initialization needs no previous carrier" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const P = packed struct(u16) { value: u15, flag: bool };
        \\const Table = struct { entries: [2]P };
        \\fn fill(t: *Table, i: usize, n: u15) void {
        \\    t.entries[i] =
    ;
    const tail =
        \\;
        \\}
        \\export fn probe() u16 {
        \\    var t: Table = undefined;
        \\    fill(&t, 1, 37);
        \\    return @bitCast(t.entries[
    ;
    const full = head ++ " .{ .flag = true, .value = n }" ++ tail;
    try testing.expectError(error.Uninitialized, s.begin(head ++ " .{ .flag = undefined, .value = n }" ++ tail ++ "1]); }", "probe"));
    try tests.checkSource(&s, full ++ "0]); }", "probe", error.Uninitialized);
    try tests.checkSource(&s, full ++ "1]); }", "probe", 0x8025);
    const alias = head ++
        \\ .{ .flag = false, .value = n };
        \\    t.entries[i] = .{ .flag = true, .value = @intFromBool(t.entries[i].flag) }
    ;
    try tests.checkSource(&s, alias ++ tail ++ "1]); }", "probe", 0x8001);
}

test "bitcast assignment infers a packed array element through a field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const P = packed struct(u16) {
        \\    value: u15, flag: bool,
        \\    fn int(p: P) u16 { return @bitCast(p); }
        \\};
        \\const Table = struct { entries: [2]P };
        \\fn set(t: *Table, i: usize, mask: u16) void {
        \\    t.entries[i] =
    ;
    const tail =
        \\;
        \\}
        \\export fn probe() u16 {
        \\    var t: Table = undefined;
        \\    const first: P = .{ .value = 5, .flag = false };
        \\    const second: P = .{ .value = 37, .flag = false };
        \\    t.entries[0] = first;
        \\    t.entries[1] = second;
        \\    set(&t, 1, 0x8000);
        \\    return t.entries[1].int() + t.entries[0].value;
        \\}
    ;
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " mask" ++ tail, "probe"));
    try testing.expectError(error.TypeMismatch, s.begin("const Other = packed struct(u16) { bits: u16 }; " ++ head ++ " @as(Other, @bitCast(mask))" ++ tail, "probe"));
    try tests.checkSource(&s, head ++ " @bitCast(t.entries[i].int() | mask)" ++ tail, "probe", 0x802a);
    try testing.expectError(error.InvalidBitCast, s.begin(head ++ " @bitCast(@as(u32, mask))" ++ tail, "probe"));
}

test "bitcast into indexed packed element" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct(u16) { value: u15, flag: bool };
        \\const Box = struct { items: [2]P };
        \\fn set(b: *Box, i: usize, bits: u16) void {
        \\    b.items[i] = @bitCast(bits);
        \\}
        \\export fn start() u16 {
        \\    var b: Box = .{ .items = @splat(.{ .value = 2, .flag = false }) };
        \\    set(&b, 1, 0x8007);
        \\    return if (b.items[1].flag) b.items[1].value - b.items[0].value else 0;
        \\}
    , "start", 5);
}

test "partial packed initialization preserves source order and omitted defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const P = packed struct(u8) { low: u2, gap: u2 = 3, flag: bool = true, high: u3 };
        \\fn next(n: *u2) u2 { n.* += 1; return n.*; }
        \\export fn probe() u8 {
        \\    var n: u2 = 0;
        \\    var p: P = .{ .gap = undefined, .high = next(&n), .low = next(&n) };
        \\
    ;
    try tests.checkSource(&s, prefix ++ "p.gap = 1; return @bitCast(p); }", "probe", 0x36);
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "p.low = 1; return p.gap; }", "probe"));
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "p.low = 1; return @bitCast(p); }", "probe"));
}

test "a packed field initialized in one branch is readable only there" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const P = packed struct(u8) { low: u5 = undefined, high: u3 = 5 };
        \\fn encode(n: u5) u8 {
        \\    var p: P = .{ .high = 3 };
        \\    if (n < 5) { p.low = n; return @bitCast(p); }
        \\
    ;
    const tail = "return @bitCast(p); } export fn probe() u8 { return encode(3) + encode(7); }";
    try tests.checkSource(&s, prefix ++ "p.low = 12; " ++ tail, "probe", 0xcf);
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ tail, "probe"));
}

test "a packed member store through an extern record pointer preserves adjacent bytes and bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Flags = packed struct(u8) { a: bool, b: bool, c: u6 };
        \\const Header = extern struct { x: u8, flags: Flags };
        \\fn clear(h: *
    ;
    const tail =
        \\Header) void { h.flags.b = false; }
        \\export fn start() u8 {
        \\    var h = Header{ .x = 1, .flags = .{ .a = true, .b = true, .c = 10 } };
        \\    clear(&h);
        \\    return @as(u8, @bitCast(h.flags)) + h.x;
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "const " ++ tail, "start"));
}

test "bitcast to an imported packed specialization keeps its enum captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\pub fn Bits(comptime width: u16) type {
        \\    return packed struct {
        \\        low: @Int(.unsigned, width),
        \\        high: Tag,
        \\        pub const Tag = enum(@Int(.unsigned, width)) { zero = 0, max = (1 << width) - 1, _ };
        \\    };
        \\}
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn high(bits: u16) u8 {
        \\    const Pair = @import("lib.zig").Bits(8);
        \\    const pair: Pair = @bitCast(bits);
        \\    return @backingInt(pair.high);
        \\}
        \\export fn start() u8 { return high(0x2a13); }
    };
    try tests.checkFiles(&s, &.{ root, lib }, "start", 42);
}

test "packed bitcast from f128 exposes the fraction as a two-word integer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(x: f128) u8 {
        \\    const View = packed struct { fraction: u112, exponent: u15, negative: bool };
        \\    const v: View = @bitCast(x);
        \\    if (!v.negative or v.exponent != 16384) return 1;
        \\    const significand = @as(u113, 1 << 112) | v.fraction;
        \\    const rebuilt = View{ .negative = true, .exponent = 16384, .fraction = @truncate(significand) };
        \\    if (@as(f128, @bitCast(rebuilt)) != -2.5) return 2;
        \\    return @intCast(significand >> 110);
        \\}
        \\export fn start() u8 { return read(-2.5); }
    , "start", 5);
}

test "nested factory member integer keeps both words through a field cast" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Bits(comptime width: u16) type {
        \\    const bits = width - 1;
        \\    return packed struct {
        \\        x: @Int(.unsigned, width),
        \\        pub const Inner = struct {
        \\            fraction: Fraction,
        \\            pub const Fraction = @Int(.unsigned, bits);
        \\        };
        \\    };
        \\}
        \\fn run(n: u113) u8 {
        \\    const R = Bits(113);
        \\    const val: R.Inner = .{ .fraction = @truncate(n) };
        \\    return @intCast(val.fraction >> 103);
        \\}
        \\export fn start() u8 { return run((1 << 112) + (42 << 103)); }
    , "start", 42);
}

test "a packed record lends its single element array to a byte slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = packed struct { lo: u4, hi: u4 };
        \\fn read() u8 {
        \\    var x: Pair = undefined;
        \\    const a = @as(*[1]Pair, &x)[0..1];
        \\    const b: []u8 = @ptrCast(a);
        \\    b[0] = 0x24;
        \\    return @as(u8, x.lo) * 10 + x.hi;
        \\}
        \\export fn start() u8 { if (comptime read() != 42) return 1; return read(); }
    , "start", 42);
}

test "a packed byte view initializes only the byte stored" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Pair = packed struct { lo: u8, hi: u8 };
        \\fn bytes(a: anytype) []u8 {
        \\    const A = @typeInfo(@TypeOf(a)).pointer.child;
        \\    const T = @typeInfo(A).array.child;
        \\    const p: [*]u8 = @ptrCast(a);
        \\    return p[0..a.len * @sizeOf(T)];
        \\}
    ;
    const body =
        \\    var x: Pair = undefined;
        \\    var b = bytes(@as(*[1]Pair, &x));
        \\    b[1] = 42;
    ;
    const prefix = head ++ "export fn start() u8 {" ++ body;
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "return x.lo; }", "start"));
    try tests.checkSource(&s, prefix ++ "return x.hi; }", "start", 42);
    testing.allocator.free(try s.compile(head ++ "fn escape() []u8 {" ++ body ++ "return b; } export fn start() u8 { return escape()[1]; }", "start"));
}

test "generic call mutates a packed field by name only through a writable pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Bits = packed struct(u16) { n: u16 };
        \\const Box = extern struct { pad: u16, bits: Bits };
        \\fn swap(comptime T: type, ptr: *T) void {
        \\    ptr.* = @bitCast(@byteSwap(@as(u16, @bitCast(ptr.*))));
        \\}
    ;
    const suffix =
        \\    swap(Bits, &@field(p, "bits"));
        \\}
        \\export fn start() u8 {
        \\    var x = Box{ .pad = 3, .bits = .{ .n = 0x2a00 } };
        \\    update(&x);
        \\    return @intCast(x.bits.n + x.pad);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "fn update(p: *Box) void {" ++ suffix, "start", 45);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "fn update(p: *const Box) void {" ++ suffix, "start"));
}

test "a noinline generic returns a local packed type across layout edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn unpack(T: anytype, bits: u8) T { return @bitCast(bits); }
        \\noinline fn decode(T: type, bits: u8) T { return unpack(T, bits); }
        \\export fn start() u8 {
        \\    const Op = packed struct {
    ;
    const suffix =
        \\    };
        \\    const op = decode(Op, 42);
        \\    return op.n;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "flag: bool, n: u7," ++ suffix, "start", 21);
    try tests.checkSource(&s, prefix ++ "n: u7, flag: bool," ++ suffix, "start", 42);
}

test "a generic argument resolves a declaration literal in a local packed type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn value(T: type, x: T, n: u8) u8 { return @as(u8, @bitCast(x)) + n; }
        \\export fn start() u8 {
        \\    const Op = packed struct {
        \\        first: bool = false, second: bool = false, extra: u6 = 0,
        \\        pub const select: @This() = .{ .second = true, .extra = 3 };
        \\    };
        \\    return value(Op, .select, 5);
        \\}
    , "start", 19);
}

test "a fallible record result contains a nested array of packed values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = packed struct(u16) { n: u15, flag: bool };
        \\const Table = struct { inner: struct { entries: [3]Entry, count: u8 } };
        \\fn make() !Table {
        \\    var t: Table = undefined;
        \\    t.inner.count = 17;
        \\    return t;
        \\}
        \\export fn start() u8 { const t = make() catch return 0; return t.inner.count; }
    , "start", 17);
}

test "a mutable local packed value can start from a conditional" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(b: bool) u8 {
        \\    const Op = packed struct {
        \\        n: u7, flag: bool,
        \\        pub const yes: @This() = .{ .n = 6, .flag = true };
        \\        pub const no: @This() = .{ .n = 18, .flag = false };
        \\    };
        \\    var op: Op = if (b) .yes else .no;
        \\    op.n += 1;
        \\    return op.n;
        \\}
        \\export fn start() u8 { return read(true) + read(false); }
    , "start", 26);
}

test "inferred tuple arguments preserve packed fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = packed struct(u16) { low: u8, high: u8 };
        \\fn combine(args: anytype) u8 {
        \\    const flags = args[1];
        \\    return args[0] + flags.high;
        \\}
        \\fn read(bits: u16) u8 {
        \\    const flags: Flags = @bitCast(bits);
        \\    return combine(.{ @as(u8, 2), flags });
        \\}
        \\export fn start() u8 { return read(0x2803); }
    , "start", 42);
}

test "bit pointer layout checks survive discards and edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "export fn start() u8 { _ = *align(1:";
    const tail = ":2) u8; return 42; }";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "9" ++ tail, "start"));
    try testing.expectEqualStrings("packed type 'u8' at bit offset 9 ends 1 bits after the end of a 2 byte host integer", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, head ++ "8" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedDeclaration, s.begin(
        \\const S = struct { x: u8 };
        \\export fn start() u8 { _ = *align(1:0:2) S; return 42; }
    , "start"));
    try testing.expectEqualStrings("non-packed structs do not have a bit-packed representation", s.diagnostic.?.notes[0].message);
    try testing.expectEqual(1, s.diagnostic.?.notes[1].location.line);
    try testing.expectError(error.UnsupportedDeclaration, s.begin(
        \\const S = packed struct { x: *u8 };
        \\export fn start() u8 { _ = @as(S, undefined); return 42; }
    , "start"));
    try testing.expectEqualStrings("packed structs cannot contain fields of type '*u8'", s.diagnostic.?.reason.lowering);
}

test "bit pointer at offset zero still has a host" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    if (*align(1:0:1) u8 != *align(1) u8) return 1;
        \\    if (*align(1:2:0) u8 == *align(1) u8) return 2;
        \\    if (*align(1:0:1) u3 == *align(1) u3) return 3;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const P = packed struct { a: u3, b: u5 };
        \\fn take(_: *const u3) void {}
        \\export fn start() u8 { var p = P{ .a = 2, .b = 3 }; take(&p.a); return 0; }
    , "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected type '*const u3', found '*align(1:0:1) u3'", d.reason.lowering);
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqualStrings("pointer host size '1' cannot cast into pointer host size '0'", d.notes[0].message);
    try testing.expectEqual(2, d.notes[1].location.line);
}

test "bit pointer switch peers can differ only in offset" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.UnsupportedExpression, s.begin(
        \\const P = packed struct { a: u4, b: u4 };
        \\export fn start() u8 {
        \\    var p: P = undefined;
        \\    var t: u8 = 0;
        \\    _ = &t;
        \\    const ptr = switch (t) { 0 => &p.a, else => &p.b };
        \\    return ptr.*;
        \\}
    , "start"));
    try testing.expectEqualStrings("incompatible types: '*align(1:0:1) u4' and '*align(1:4:1) u4'", s.diagnostic.?.reason.lowering);
}

test "a fallible generic preserves the packed payload through catch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = packed struct(u16) { low: u8, high: u8 };
        \\inline fn decode(comptime T: type, bits: u16) error{Bad}!T {
        \\    if (bits == 0) return error.Bad;
        \\    return @bitCast(bits);
        \\}
        \\fn read(bits: u16) u8 {
        \\    const flags = decode(Flags, bits) catch return 7;
        \\    return flags.high;
        \\}
        \\export fn start() u8 { return read(0x230a) + read(0); }
    , "start", 42);
}

test "packed argument declaration literals follow the parameter namespace across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Mask = packed struct(u8) { bits: u8, pub const preset: Mask = @bitCast(@as(u8, ";
    const tail = ")); }; pub fn read(mask: Mask) u8 { return mask.bits; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const api = @import(\"api.zig\"); export fn start() u8 { return api.read(.preset); }" },
        .{ .path = "api.zig", .bytes = head ++ "41" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 41);
    files[1].bytes = head ++ "93" ++ tail;
    try tests.checkFiles(&s, &files, "start", 93);
    files[1].bytes = "const Mask = packed struct(u8) { bits: u8, const preset: Mask = @bitCast(@as(u8, 93" ++ tail;
    try testing.expectError(error.PrivateFunction, s.compileFiles(&files, "start"));
}

test "packed backing width points to the declaration even through a C parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const Foo = packed struct(u32) {
        \\    x: u1,
        \\};
        \\fn bar(_: Foo) callconv(.c) void {}
        \\pub export fn entry() u8 {
        \\    bar(.{ .x = 0 });
        \\    return 0;
        \\}
    , "entry"));
    const d = s.diagnostic orelse return error.MissingDiagnostic;
    try testing.expectEqualStrings("backing integer bit width does not match total bit width of fields", d.reason.lowering);
    try testing.expectEqual(1, d.location.line);
    try testing.expectEqual(20, d.location.column);
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqualStrings("backing integer 'u32' has bit width '32'", d.notes[0].message);
    try testing.expectEqual(1, d.notes[0].location.line);
    try testing.expectEqual(27, d.notes[0].location.column);
    try testing.expectEqualStrings("struct fields have total bit width '1'", d.notes[1].message);
    try testing.expectEqual(d.location, d.notes[1].location);
}

test "packed layout diagnostics follow edits to the backing and fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Word = i31;\nconst P = packed ";
    const tail = ";\nexport fn start() usize { return @bitSizeOf(P); }";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "struct(Word) { x: u4, y: u24, z: u4 }" ++ tail, "start"));
    try testing.expectEqualStrings("backing integer 'i31' has bit width '31'", s.diagnostic.?.notes[0].message);
    try testing.expectEqualStrings("struct fields have total bit width '32'", s.diagnostic.?.notes[1].message);
    try tests.checkSource(&s, head ++ "struct(Word) { x: u3, y: u24, z: u4 }" ++ tail, "start", 31);
    try testing.expectError(error.Overflow, s.begin(head ++ "struct { a: u65535, b: u65535, c: bool }" ++ tail, "start"));
    try testing.expectEqualStrings("packed struct bit width '131071' exceeds maximum bit width of 65535", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "struct(void) {}" ++ tail, "start"));
    try testing.expectEqualStrings("expected backing integer type, found 'void'", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, head ++ "struct(u0) {}" ++ tail, "start", 0);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "union(Word) { a: u32, b: i31 }" ++ tail, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("field bit width does not match backing integer", d.reason.lowering);
    try testing.expectEqualStrings("field type 'u32' has bit width '32'", d.notes[0].message);
    try testing.expectEqualStrings("backing integer 'i31' has bit width '31'", d.notes[1].message);
    try testing.expectError(error.UnsupportedDeclaration, s.begin(head ++ "union { a: *const u32 }" ++ tail, "start"));
    try testing.expectEqualStrings("pointers cannot be directly bitpacked", s.diagnostic.?.notes[0].message);
    try tests.checkSource(&s, head ++ "union { a: Word, b: u31 }" ++ tail, "start", 31);
    try tests.checkSource(&s, head ++ "union { a: enum(u128) { x, y }, b: u128 }" ++ tail, "start", 128);
    try testing.expect(s.diagnostic == null);
}

test "local extern type arguments preserve unaligned packed fields across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "low: u9, flag: bool, high: u6", "low: u8, flag: bool, high: u7" }, .{ 42, 41 }) |fields, expected| {
        try tests.checkSource(&s,
            \\inline fn read(comptime T: type, bytes: *const [4]u8) T {
            \\    var res: T = undefined;
            \\    const dest: []u8 = @ptrCast(&res);
            \\    @memcpy(dest, bytes);
            \\    return res;
            \\}
            \\export fn start() u8 {
            \\    const Packet = extern struct {
            \\        prefix: u8,
            \\        bits: packed struct(u16) {
        ++ fields ++
            \\        } align(1),
            \\        suffix: u8,
            \\    };
            \\    const p = read(Packet, "\x0b\x80\x02\x1e");
            \\    return p.prefix + p.suffix + @as(u8, @intFromBool(p.bits.flag));
            \\}
        , "start", expected);
    }
}

test "extern packed fields require an explicit ABI backing integer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\inline fn size(comptime T: type) u8 { return @sizeOf(T); }
        \\export fn start() u8 {
        \\    const Packet = extern struct { bits: packed struct
    ;
    const tail = " }; return size(Packet); }";
    try testing.expectError(error.UnsupportedSignature, s.begin(head ++ " { x: u8 }" ++ tail, "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin(head ++ "(u24) { x: u24 }" ++ tail, "start"));
}

test "fallible packed results preserve identity through forwarding and edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\fn forward(n: u8) error{Other,Missing}!api.Item { return api.get(n); }
        \\fn read(n: u8) !u8 {
        \\    const it = try forward(n);
        \\    return @intCast(it.value + it.bits);
        \\}
        \\export fn start() u8 {
        \\    const n = read(33) catch return 1;
        \\    _ = read(0) catch |err| return if (err == error.Missing) n else 2;
        \\    return 3;
        \\}
    ;
    const head =
        \\pub const Item = packed struct(u16) { value: u12, bits: u4 };
        \\pub const Other = packed struct(u16) { value: u12, bits: u4 };
        \\pub fn get(n: u8) error{Missing}!
    ;
    const tail = " { if (n == 0) return error.Missing; return .{ .value = n, .bits = 9 }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = head ++ "Item" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = head ++ "Other" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes =
        \\pub const Item = packed struct(u64) { bits: u4, value: u60 };
        \\pub fn get(n: u8) error{Missing}!Item {
        \\    if (n == 0) return error.Missing;
        \\    return .{ .value = n, .bits = 7 };
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 40);
    files[1].bytes = head ++ "Item" ++ tail;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "an inline packed error return joins a folded trap without losing either exit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Item = packed struct(u16) { value: u12, bits: u4 };
        \\fn Table(comptime a: u4, comptime b: u4) type {
        \\    return struct {
        \\        inline fn lookup(n: u8) !Item {
        \\            if (n == 0) return error.Invalid;
        \\            if (a == b) unreachable;
        \\            return .{ .value = n, .bits = a };
        \\        }
        \\    };
        \\}
        \\fn read(n: u8) u8 {
        \\    const it = Table(7, 7).lookup(n) catch |err| return if (err == error.Invalid) 42 else 1;
        \\    return @intCast(it.value);
        \\}
        \\export fn start() u8 { return read(0); }
        \\export fn trap() u8 { return read(1); }
    ;
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, source, "trap", error.ReachedUnreachable);
}

test "packed sibling arrays retain their element and index types through slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Table = struct {
        \\    const count = 3 * 2;
        \\    const Item = packed struct(u32) {
        \\        low: u16, high: u16,
        \\        pub const Index = u16;
        \\    };
        \\    fn edit(items: []Item, ids: []Item.Index) void {
        \\        items[ids[0]].low += 2;
        \\    }
        \\    fn read(items: []const Item, i: u16) u16 {
        \\        return items[i].high + items[i].low;
        \\    }
        \\    fn run(n: u16) u8 {
        \\        var items: [count]Item = undefined;
        \\        var ids: [count]Item.Index = undefined;
        \\        items[count - 1] = .{ .low = 35, .high = 5 };
        \\        ids[0] = n;
        \\        edit(&items, &ids);
        \\        return @intCast(read(&items, n));
        \\    }
        \\};
        \\export fn start() u8 { return Table.run(5); }
        \\export fn trap() u8 { return Table.run(6); }
    ;
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, source, "trap", error.OutOfBounds);
}

test "packed array rows preserve the element type and row stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = packed struct(u16) { value: u12, bits: u4 };
        \\export fn start() u8 {
        \\    var rows: [2][3]Item = undefined;
        \\    rows[0][2] = .{ .value = 37, .bits = 1 };
        \\    rows[1][0] = .{ .value = 99, .bits = 5 };
        \\    rows[1][1] = rows[0][2];
        \\    return @intCast(rows[1][1].value + rows[1][0].bits);
        \\}
    , "start", 42);
}

test "for captures pointers to packed slice elements at their backing stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = packed struct(u16) { value: u12, bits: u4 };
        \\fn run(n: usize) u8 {
        \\    var rows: [1][2]Item = undefined;
        \\    rows[0][0] = .{ .value = 37, .bits = 1 };
        \\    rows[0][1] = .{ .value = 2, .bits = 5 };
        \\    var sum: u8 = 0;
        \\    for (rows[0][0..n]) |*item| sum += @intCast(item.value);
        \\    return sum;
        \\}
        \\export fn start() u8 { return run(2); }
    , "start", 39);
}

test "a borrowed packed element can recover an aligned pointer by clearing its tag" {
    const head =
        \\const Bucket = struct { n: usize };
        \\const Table = struct {
        \\    n: usize,
        \\    const Entry = packed struct(usize) {
        \\        tag: u2, high: u62,
        \\        fn target(e: Entry) *Bucket {
        \\            return @ptrFromInt(@as(usize, e.high) <<
    ;
    const tail =
        \\        ); }
        \\    };
        \\    fn entries(t: *Table) []Entry {
        \\        return @as([*]Entry, @ptrCast(t))[1..][0..t.n];
        \\    }
        \\};
        \\fn sum(t: *Table) u8 {
        \\    var n: usize = 0;
        \\    for (t.entries()) |*entry| n += entry.target().n;
        \\    return @intCast(n);
        \\}
        \\export fn start() u8 {
        \\    var a: usize = 19;
        \\    var b: usize = 23;
        \\    var words = [_]usize{ 2, @intFromPtr(&a) | 1, @intFromPtr(&b) | 2 };
        \\    const ptr: *Table = @ptrFromInt(@intFromPtr(&words));
        \\    return sum(ptr);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, head ++ " 2" ++ tail, "start", 42);
    // Shifting by three no longer reconstructs a valid address.
    const edited = head ++ " 3" ++ tail;
    const image = try s.compile(edited, "start");
    defer testing.allocator.free(image);
    try tests.compareFresh(testing.allocator, edited, "start", image);
}

test "nested packed fields use their factory's captured widths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pair(L: type, H: type) type {
        \\    return packed struct(u5) {
        \\        low: L, high: H,
        \\        pub fn get(c: @This()) u8 { return c.high; }
        \\    };
        \\}
        \\const A = Pair(u1, u4);
        \\const B = Pair(u2, u3);
        \\const Word = packed struct(u10) { a: A, b: B };
        \\fn read(bits: u10) u8 {
        \\    const w: Word = @bitCast(bits);
        \\    return w.a.get() + w.b.get();
        \\}
        \\export fn start() u8 { return read(0b10100_10010); }
    , "start", 14);
}

test "fallible tuple results preserve a packed field beside a count" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = packed struct(u32) { code: u3, count: u29 };
        \\fn read(raw: u32) !struct { Flags, usize } {
        \\    if (raw == 0) return error.Empty;
        \\    return .{ @bitCast(raw), 13 };
        \\}
        \\fn check(raw: u32) !usize {
        \\    const flags: Flags, const n = try read(raw);
        \\    return n + flags.count * 2 + flags.code;
        \\}
        \\export fn start() usize {
        \\    return (check(0) catch 7) + (check(43) catch 0);
        \\}
    , "start", 33);
}

test "typed tuple breaks join packed values without losing field names" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = packed struct(u8) { code: u7, high: bool };
        \\fn get(n: u8) error{Bad}!u8 { if (n == 1) return error.Bad; return n; }
        \\inline fn read(n: u8) error{Bad}!u8 {
        \\    const flags: Flags, const extra: bool = blk: {
        \\        const initial: Flags = .{ .code = 3, .high = false };
        \\        if (n == 0) break :blk .{ initial, false };
        \\        const raw = try get(n);
        \\        var other: Flags = initial;
        \\        other = @bitCast(raw);
        \\        break :blk .{ other, true };
        \\    };
        \\    return @as(u8, flags.code) + @as(u8, @intFromBool(flags.high)) + @as(u8, @intFromBool(extra));
        \\}
        \\fn probe(n: u8) u8 { return (read(n) catch 50) + 1; }
        \\export fn start() u8 { return probe(0) + probe(1) + probe(165); }
    , "start", 95);
}

test "a typed mutable packed copy preserves neighboring bits and leaves the original intact" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = packed struct(u8) { code: u7, high: bool };
        \\fn change(n: u7) u8 {
        \\    const initial: Flags = .{ .code = 3, .high = true };
        \\    var copy: Flags = initial;
        \\    copy.code = n;
        \\    if (!copy.high) return 0;
        \\    return @as(u8, copy.code) + initial.code;
        \\}
        \\export fn start() u8 { return change(39); }
    , "start", 42);
}

test "a qualified packed bitcast projects nested enum fields from a fallible byte" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "encoding.zig", .bytes =
        \\pub const PE = packed struct(u8) {
        \\    kind: Kind, rel: Rel, indirect: bool = false,
        \\    pub const omit: PE = @bitCast(@as(u8, 255));
        \\    pub const Kind = enum(u4) { signed = 11, _ };
        \\    pub const Rel = enum(u3) { data = 3, _ };
        \\};
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const EH = @import("encoding.zig");
        \\fn takeByte() !u8 { return 0xbb; }
        \\fn read() !u8 {
        \\    const enc: EH.PE = @bitCast(try takeByte());
        \\    if (enc == EH.PE.omit or @as(u8, @bitCast(EH.PE.omit)) != 255) return 0;
        \\    if (enc.kind != .signed or enc.rel != .data or !enc.indirect) return 0;
        \\    return @bitCast(enc);
        \\}
        \\export fn start() u8 { return read() catch 1; }
    };
    try tests.checkFiles(&s, &.{ root, lib }, "start", 0xbb);
}

test "a borrowed union loads a packed payload by declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Other = packed struct { low: u2, on: bool, high: u5 };
        \\export fn probe() u8 {
        \\    const Flags = packed struct { low: u2, on: bool, high: u5 };
        \\    const U = union {
        \\        word: u64, flags: Flags,
        \\        fn read(p: *@This()) u8 {
        \\            if (!p.flags.on) return 0;
        \\            return @bitCast(p.flags);
        \\        }
        \\    };
        \\    var flags =
    ;
    const tail =
        \\{ .low = 2, .on = true, .high = 21 };
        \\    _ = &flags;
        \\    var u = U{ .flags = flags };
        \\    return U.read(&u);
        \\}
    ;
    try tests.checkSource(&s, head ++ " Flags" ++ tail, "probe", 0xae);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " Other" ++ tail, "probe"));
}

test "qualified enum constants preserve packed field identity and neighboring bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const A = enum(u3) { first = 5, next = 3 };
        \\const B = enum(u3) { first = 5, next = 3 };
        \\const Bits = packed struct { a: A, b: B, high: u2 };
        \\const initial = Bits{ .a = A.first, .b =
    ;
    const tail =
        \\.first, .high = 2 };
        \\export fn probe() u8 {
        \\    var bits = initial;
        \\    if (bits.b != B.first) return 0;
        \\    bits.b = B.next;
        \\    return @bitCast(bits);
        \\}
    ;
    try tests.checkSource(&s, head ++ " B" ++ tail, "probe", 0x9d);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " A" ++ tail, "probe"));
}

test "a packed carrier view uses its bit width and preserves the original fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const Bits = packed struct { lo: u2, hi: u3 };
        \\    const bits = Bits{ .lo = 1, .hi = 6 };
        \\    const view:
    ;
    const tail = " = @ptrCast(&bits); return @as(u8, view.*[0]) + bits.hi; }";
    try tests.checkSource(&s, head ++ "*const [1]u5" ++ tail, "start", 31);
    try tests.checkSource(&s, head ++ "*const [1]u4" ++ tail, "start", 15);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*[1]u5" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*align(2) const [1]u5" ++ tail, "start"));
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var bits = packed struct { lo: u2, hi: u3 }{ .lo = 1, .hi = 6 };
        \\    const view: *[1]u5 = @ptrCast(&bits);
        \\    view.*[0] = 17;
        \\    return bits.hi;
        \\}
    , "start", 4);
}

test "exported packed pointers read typed temporaries and reject a layout twin" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const P = packed struct { a: u8, b: u8 };
        \\const Other = packed struct { a: u8, b: u8 };
        \\const U = packed union { a: packed struct(u32) { a: u8, b: u24 = 0 }, b: u32 };
        \\export fn readPair(p: *const P, u: *const U) u32 { return @as(u32, p.b) + u.b; }
        \\export fn probe() u32 { return readPair(&(
    ;
    const suffix = "{ .a = 12, .b = 17 }), &(U{ .a = .{ .a = 29 } })); }";
    try tests.checkSource(&s, prefix ++ "P" ++ suffix, "probe", 46);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "Other" ++ suffix, "probe"));
}

test "comptime packed array stores preserve adjacent elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    return comptime blk: {
        \\        var x: [3]packed struct { a: u8, b: void } = undefined;
        \\        x[2] = .{ .a = 19, .b = {} };
        \\        x[1] = .{ .a = 5, .b = {} };
        \\        break :blk x[2].a - x[1].a;
        \\    };
        \\}
    , "start", 14);
}

test "typed block resolves a packed constructor in its declaring namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = struct {
        \\    const Bits = packed struct(usize) {
        \\        low: bool, rest: u63,
        \\        fn fromInt(n: usize) Bits { return @bitCast(n); }
        \\        fn toInt(x: Bits) usize { return @bitCast(x); }
        \\    };
        \\};
        \\fn run(n: usize) u8 {
        \\    const x: Box.Bits = get: {
        \\        const v = n + 2;
        \\        break :get .fromInt(v);
        \\    };
        \\    return @intCast(x.toInt());
        \\}
        \\export fn start() u8 { return run(31); }
    , "start", 33);
}

test "a saved packed field address retains its qualified atomic type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Bucket = struct {
        \\    entry: usize,
        \\    fill: Fill,
        \\    const Fill = packed struct(u32) { at: u31, full: bool };
        \\    const Other = packed struct(u32) { at: u31, full: bool };
        \\    fn read(b: *Bucket) u32 {
        \\        const fill = &b.fill;
        \\        const prev = @atomicLoad(Bucket.
    ;
    const suffix =
        \\, fill, .monotonic);
        \\        return prev.at;
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var words = [_]usize{ 7, 0x8000002b };
        \\    const b: *Bucket = @ptrFromInt(@intFromPtr(&words));
        \\    return b.read();
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "Fill" ++ suffix, "start", 43);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "Other" ++ suffix, "start"));
}

test "nested packed method accepts an optional pointer to itself" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const List = struct {
        \\    const Entry = packed struct(usize) {
        \\        bits: usize,
        \\        fn get(p: ?*Entry) Entry { return .{ .bits = @intFromPtr(p) }; }
        \\    };
        \\};
        \\export fn start() usize { const e = List.Entry.get(null); return e.bits; }
    , "start", 0);
}

test "packed field store through a destructured recursive pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct {
        \\    next: ?*Node = null, flags: Flags,
        \\    const Flags = packed struct(usize) {
        \\        low: bool, rest: u63,
        \\        fn fromBits(n: usize) Flags { return @bitCast(n); }
        \\        fn bits(x: Flags) usize { return @bitCast(x); }
        \\    };
        \\};
        \\fn set(a: *Node, b: *Node, n: usize) void {
        \\    const first: *Node, const last: *Node = pair: { break :pair .{ a, b }; };
        \\    first.flags = .fromBits(n);
        \\    last.flags = .fromBits(n + 1);
        \\}
        \\export fn start() u8 {
        \\    var a = Node{ .flags = .{ .low = false, .rest = 0 } };
        \\    var b = a;
        \\    set(&a, &b, 23);
        \\    return @intCast(a.flags.bits() * 2 + b.flags.bits());
        \\}
    , "start", 70);
}

test "atomic load of a nested packed field on a recursive record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Node = struct {
        \\    next: ?*Node = null, flags: Flags,
        \\    const Flags = packed struct(usize) {
        \\        low: bool, rest: u63,
        \\        fn bits(f: Flags) usize { return @bitCast(f); }
        \\    };
        \\    fn read(n: *const Node) usize {
        \\        const f = @atomicLoad(Flags, &n.flags, .monotonic);
        \\        return f.bits();
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const n = Node{ .flags = .{ .low = true, .rest = 21 } };
        \\    return @intCast(n.read());
        \\}
    ;
    try tests.checkSource(&s, source, "start", 43);
}

const atomic_flags =
    \\const Node = struct {
    \\    flags: Flags,
    \\    const Flags = packed struct(usize) {
    \\        busy: bool, _: @Int(.unsigned, @bitSizeOf(usize) - 1) = 0,
    \\        fn fromInt(n: usize) Flags { return @bitCast(n); }
    \\        fn value(f: Flags) usize {
    \\            var copy = f;
    \\            copy.busy = false;
    \\            return @bitCast(copy);
    \\        }
    \\    };
    \\
;

test "atomic OR uses nested packed defaults and returns the previous flags" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, atomic_flags ++
        \\    fn claim(n: *Node) usize {
        \\        const old = @atomicRmw(Flags, &n.flags, .Or, .{ .busy = true }, .acquire);
        \\        if (old.busy) return 1;
        \\        return old.value();
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var n = Node{ .flags = .fromInt(42) };
        \\    const first = n.claim();
        \\    return @intCast(first + n.claim());
        \\}
    , "start", 43);
}

test "nested packed atomic load receiver and store constructor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, atomic_flags ++
        \\    fn reset(n: *Node, next: usize) usize {
        \\        const old = @atomicLoad(Flags, &n.flags, .unordered).value();
        \\        @atomicStore(Flags, &n.flags, .fromInt(next), .release);
        \\        return old;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var n = Node{ .flags = .fromInt(43) };
        \\    const old = n.reset(16);
        \\    return @intCast(old + @as(usize, @bitCast(n.flags)));
        \\}
    , "start", 58);
}

test "an inferred packed field pointer keeps the original offset and access across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Node = struct {";
    const methods =
        \\    const Flags = packed struct(u32) { count: u31, busy: bool };
        \\    fn get() *
    ;
    const body =
        \\ Node { return @ptrCast(&words[0]); }
        \\};
        \\var words: [2]u32 = .{ 19, 37 };
        \\export fn start() u32 {
        \\    const n = Node.get();
        \\    const flags = &n.flags;
        \\    const old = @atomicLoad(Node.Flags, flags, .monotonic);
        \\    _ = @atomicRmw(Node.Flags, flags, .Or, .{ .count = 2, .busy = true }, .acq_rel);
        \\    return @as(u32, old.count) + words[1];
        \\}
    ;
    const before = head ++ "prefix: u32, flags: Flags," ++ methods;
    try tests.checkSource(&s, before ++ body, "start", 0x8000004c);
    try testing.expectError(error.TypeMismatch, s.begin(before ++ "const" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "prefix: u32, flags: Flags align(1)," ++ methods ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "prefix: u32, flags: Other, const Other = packed struct(u32) { count: u31, busy: bool };" ++ methods ++ body, "start"));
    try tests.checkSource(&s, head ++ "flags: Flags, prefix: u32," ++ methods ++ body, "start", 56);
}

test "a packed field supplies the constructor namespace through a pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Box = struct {
        \\    pad: u8,
        \\    flags: Flags,
        \\    const Flags = packed struct(u8) {
        \\        bits: u8,
        \\        fn init(x: u8) Flags { return @bitCast(x); }
        \\        fn value(self: Flags) u8 { return @bitCast(self); }
        \\    };
        \\};
        \\
    ;
    const body =
        \\, x: u8) u8 {
        \\    if (arg) |box| {
        \\        box.flags = .init(x);
        \\        return box.flags.value() + box.pad;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    var box = Box{ .pad = 5, .flags = .{ .bits = 1 } };
        \\    return set(&box, 37);
        \\}
        \\
    ;
    try tests.checkSource(&s, source ++ "fn set(arg: ?*Box" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn set(arg: ?*const Box" ++ body, "start"));
}

test "packed child stores retain the namespace that checks the backing size" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Flags = packed struct {
        \\    const Bits = u7;
        \\    len: Bits, ok: bool,
        \\    comptime { if (@bitSizeOf(Flags) != expected) @compileError("size"); }
        \\};
        \\const Packet = struct { flags: Flags };
        \\fn set(p: *Packet, n: u8) u8 { p.flags = @bitCast(n); return @bitCast(p.flags); }
        \\export fn start() u8 { var p: Packet = undefined; return set(&p, 42); }
        \\
    ;
    try tests.checkSource(&s, source ++ "const expected = 8;", "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(source ++ "const expected = 7;", "start"));
}

test "nested packed self name in a comptime check and method signature" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Box = struct {
        \\    const Flags = packed struct(u8) {
        \\        low: bool, rest: u7 = 0,
        \\        fn bits(f: Flags) u8 { return @bitCast(f); }
        \\        comptime {
        \\            if (Flags{ .low = true } != @as(Flags, @bitCast(expected))) @compileError("wrong bits");
        \\        }
        \\    };
        \\    fn read() u8 {
        \\        const f = Flags{ .low = false, .rest = 21 };
        \\        return f.bits();
        \\    }
        \\};
        \\export fn start() u8 { return Box.read(); }
        \\
    ;
    try tests.checkSource(&s, source ++ "const expected: u8 = 1;", "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(source ++ "const expected: u8 = 2;", "start"));
}

test "packed Self returns a nested union between nonzero neighbors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u64 {
        \\    const Read = packed struct { key: i32 };
        \\    const Payload = packed union { read: Read, bits: u32 };
        \\    const Request = packed struct {
        \\        low: u3, payload: Payload, high: u29,
        \\        const Self = @This();
        \\        fn init(read: Read) Self {
        \\            return .{ .low = 5, .payload = Payload{ .read = read }, .high = 0x12345678 };
        \\        }
        \\    };
        \\    const request = Request.init(.{ .key = -2 });
        \\    if (request.payload.bits != 0xfffffffe) return 0;
        \\    return @bitCast(request);
        \\}
    , "probe", 0x91a2b3c7fffffff5);
}

test "packed parameter supplies the bit cast destination" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Flags = packed struct(u8) { low: u3, high: u5 };
        \\fn read(f: Flags) u8 { return f.high; }
        \\fn pass(n: u16) u8 {
        \\    const bits: u8 = @intCast(n);
        \\    return read(@bitCast(bits));
        \\}
        \\export fn start() u8 { return pass(
    ;
    try tests.checkSource(&s, prefix ++ "253); }", "start", 31);
    try tests.checkSource(&s, prefix ++ "256); }", "start", error.OutOfRange);
    try testing.expectError(error.InvalidBitCast, s.begin(prefix ++ "1) + read(@bitCast(@as(u16, 1))); }", "start"));
}

test "a typed packed constant passed by value tracks its inputs and imported defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\fn bits(f: api.Flags) u8 { return @bitCast(f); }
        \\fn adjust(n: u8) u8 { return n + 1; }
        \\export fn start() u8 { return adjust(bits(Config.flags)); }
        \\const Config = struct {
        \\    const flags: api.Flags = .{ .low = low };
    ;
    const api = "pub const Flags = packed struct(u8) { low: u3, high: u5 = default_high, ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const low = 3; };" },
        .{ .path = "api.zig", .bytes = api ++ "const default_high = 5; };" },
    };
    try tests.checkFiles(&s, &files, "start", 44);
    files[1].bytes = api ++ "const default_high = 7; };";
    try tests.checkFiles(&s, &files, "start", 60);
    try testing.expectEqual(1, s.committed.?.reused);
    files[0].bytes = root ++ "const low = 1; };";
    try tests.checkFiles(&s, &files, "start", 58);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "optional many pointers index packed fields without erasing the declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "bits.zig", .bytes =
        \\pub const Item = packed struct(u16) { code: u15, flag: bool };
        \\pub const Other = packed struct(u16) { code: u15, flag: bool };
    };
    const prefix =
        \\const lib = @import("bits.zig");
        \\fn read(addr: usize, i: usize) u8 {
        \\    const items: ?[*]lib.Item = @ptrFromInt(addr);
        \\    const view: ?[*]const lib.
    ;
    const suffix =
        \\ = items;
        \\    const p = view orelse return 7;
        \\    const second = p[i];
        \\    if (!p[0].flag or second.flag) return 1;
        \\    return @intCast(p[0].code * 2 + second.code);
        \\}
        \\export fn start() u8 {
        \\    const a = [_]u16{ 0x8003, 29 };
        \\    return read(@intFromPtr(&a), 1) + read(0, 1);
        \\}
    ;
    var root: Session.Source = .{ .path = "root.zig", .bytes = prefix ++ "Item" ++ suffix };
    try tests.checkFiles(&s, &.{ root, lib }, "start", 42);
    root.bytes = prefix ++ "Other" ++ suffix;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ root, lib }, "start"));
}

test "a labeled break returns the packed value before lowering its carrier" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type, n: u5) T {
        \\    return switch (@typeInfo(T)) {
        \\        .@"struct" => if (@typeInfo(T).@"struct".layout == .@"packed") v: {
        \\            var v: T = undefined;
        \\            v.x = n;
        \\            v.y = .b;
        \\            break :v v;
        \\        } else unreachable,
        \\        else => unreachable,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const P = packed struct(u8) { x: u5, y: enum(u3) { a, b } };
        \\    return @bitCast(make(P, 10));
        \\}
    , "start", 42);
}

test "a reflected packed union result uses the packed carrier" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type, n: u16) T {
        \\    return @bitCast(n);
        \\}
        \\export fn start() u16 {
        \\    const S = struct { u: packed union { a: u16, b: f16 } };
        \\    var s: S = undefined;
        \\    inline for (@typeInfo(S).@"struct".field_names, @typeInfo(S).@"struct".field_types) |name, T| {
        \\        @field(s, name) = make(T, 0x42aa);
        \\    }
        \\    return s.u.a;
        \\}
    , "start", 0x42aa);
}

test "generic packed union arguments retain their layout and bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn compare(a: anytype, b: anytype) bool {
        \\    return same(@TypeOf(a, b), a, b);
        \\}
        \\fn same(comptime T: type, a: T, b: T) bool {
        \\    if (@typeInfo(@TypeOf(b)) != .@"union") return false;
        \\    return @as(u16, @bitCast(a)) == @as(u16, @bitCast(b));
        \\}
        \\export fn start() u8 {
        \\    const U = packed union { raw: u16, x: f16 };
        \\    const a: U = .{ .x = 1.5 };
        \\    if (!compare(a, U{ .raw = 0x3e00 })) return 1;
        \\    return if (compare(a, U{ .raw = 0x3e01 })) 2 else 42;
        \\}
    , "start", 42);
}

test "packed union defaults query the enclosing layout and overlay nested fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u8 {
        \\    const N = struct {
        \\        const U = packed union {
        \\            raw: u32,
        \\            parts: packed struct { lo: u8 = @alignOf(U) + 1, hi: u24 = @sizeOf(U) + 2 },
        \\        };
        \\    };
        \\    var u: N.U = .{ .parts = .{} };
        \\    if (u.raw != 0x605) return 0;
        \\    u.parts.lo = 42;
        \\    return if (u.raw == 0x62a) u.parts.lo else 1;
        \\}
    , "probe", 42);
}

test "a generic byte view initializes a packed union only on a full fill" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Bytes(comptime P: type) type {
        \\    const pointer = @typeInfo(P).pointer;
        \\    const size = @sizeOf(pointer.child);
        \\    return @Pointer(.one, pointer.attrs, [size]u8, null);
        \\}
        \\fn bytes(p: anytype) Bytes(@TypeOf(p)) { return @ptrCast(@alignCast(p)); }
        \\export fn start() u32 {
        \\    const U = packed union { raw: u32, parts: packed struct { lo: u12, hi: u20 } };
        \\    var u: U = undefined;
        \\    @memset(bytes(&u)
    ;
    const tail = ", 0xb7); u.parts.lo = 0x42a; return u.raw; }";
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "[0..2]" ++ tail, "start"));
    try tests.checkSource(&s, prefix ++ tail, "start", 0xb7b7b42a);
}

test "cast field stores preserve neighboring bits and array elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u16 {
        \\    const P = packed struct {
        \\        low: u3, middle: packed struct { head: u2, value: u5, tail: u1 }, high: u5,
        \\        var words: [3]u16 = @splat(0xa5d3);
        \\    };
        \\    @as(*P, @ptrCast(&P.words[1])).middle.value = 9;
        \\    if (P.words[0] != 0xa5d3 or P.words[2] != 0xa5d3) return 0;
        \\    return P.words[1];
        \\}
    , "probe", 0xa533);
}

test "a comptime method receives the packed bits returned by another method" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u8 {
        \\    comptime {
        \\        const P = packed struct {
        \\            low: u3, high: u5,
        \\            fn decode(n: u8) @This() { return @bitCast(n); }
        \\            fn read(self: @This()) u5 { return self.high; }
        \\        };
        \\        if (P.decode(0x9d).read() != 19) unreachable;
        \\    }
        \\    return 41;
        \\}
    , "probe", 41);
}

test "a volatile sibling pointer replaces only the nested record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u16 {
        \\    const S = struct {
        \\        const Pair = packed struct { a: u3, b: u6 };
        \\        const Word = packed struct { low: u3, pair: Pair, high: u4 };
        \\        var word: Word = undefined;
        \\        var ptr: *volatile Word = &word;
        \\        fn set(value: Pair) void { ptr.pair = value; }
        \\    };
        \\    S.word.low = 5;
        \\    S.word.high = 11;
        \\    S.set(S.Pair{ .a = 6, .b = 37 });
        \\    return @bitCast(S.word);
        \\}
    , "probe", 0xb975);
}

test "returned records store packed fields at their padded width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        bits: packed struct { lo: i3, hi: i2 },
        \\        guard: u8,
        \\        fn init(cond: bool) @This() {
        \\            return .{ .guard = 173, .bits = .{ .lo = -3, .hi = if (cond) 1 else -2 } };
        \\        }
        \\    };
        \\    const a = S.init(true);
        \\    const b = S.init(false);
        \\    if (a.bits.lo != -3 or a.bits.hi != 1 or b.bits.lo != -3 or b.bits.hi != -2) return 0;
        \\    return b.guard;
        \\}
    , "start", 173);
}

test "packed boolean field supplies the switch arm type before shifting" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Flags = packed struct(u16) { low: u9, absolute: bool, high: u6 };
        \\fn bits(flags: Flags) u16 { return @bitCast(flags); }
        \\fn encode(mode: u8) u16 {
        \\    return bits(.{ .low = 0x155, .absolute = switch (mode) {
        \\        0, 3 => false,
        \\        else =>
    ;
    const tail =
        \\    }, .high = 0x29 });
        \\}
        \\export fn start() u16 {
        \\    if (encode(0) != 0xa555 or encode(3) != 0xa555) return 0;
        \\    return encode(1);
        \\}
    ;
    try tests.checkSource(&s, head ++ " true," ++ tail, "start", 0xa755);
    try testing.expectError(error.UnsupportedCondition, s.begin(head ++ " 1," ++ tail, "start"));
}

test "guarded packed field stores join the whole word and skip the untaken RHS" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Flags = packed struct(u8) { low: u3, enabled: bool, high: u4 };
        \\var calls: u8 = 0;
        \\fn set(value: bool) bool {
        \\    calls += 1;
        \\    return value;
        \\}
        \\fn encode(skip: bool, initial: bool) u8 {
        \\    var flags: Flags = .{ .low = 5, .enabled = initial, .high = 10 };
        \\    if (@hasField(Flags, "enabled") and !skip) flags.enabled = set(!initial);
        \\    return @bitCast(flags);
        \\}
        \\export fn probe() u8 { const bits = encode(
    ;
    const tail = "); return if (calls == ";
    try tests.checkSource(&s, source ++ "false, false" ++ tail ++ "1) bits else 0; }", "probe", 0xad);
    try tests.checkSource(&s, source ++ "false, true" ++ tail ++ "1) bits else 0; }", "probe", 0xa5);
    try tests.checkSource(&s, source ++ "true, true" ++ tail ++ "0) bits else 0; }", "probe", 0xad);
    try tests.checkSource(&s, source ++ "true, false" ++ tail ++ "0) bits else 0; }", "probe", 0xa5);
}

test "annotated packed constants pass by value across initializer edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const api = @import("api.zig");
        \\fn bits(flags: api.Flags) u8 { return @bitCast(flags); }
        \\export fn start() u8 { return bits(request); }
        \\const request: api.Flags =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ ".{ .last = true, .first = true };" },
        .{ .path = "api.zig", .bytes = "pub const Flags = packed struct(u8) { first: bool = false, pad: u6 = 3, last: bool = false };" },
    };
    try tests.checkFiles(&s, &files, "start", 0x87);
    files[0].bytes = head ++ ".{ .last = true };";
    try tests.checkFiles(&s, &files, "start", 0x86);
    files[0].bytes = head ++ "Other{ .last = true }; const Other = packed struct(u8) { pad: u7 = 0, last: bool };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ ".{};";
    try tests.checkFiles(&s, &files, "start", 6);
}

test "packed integer widths resolve sibling types and preserve the backing width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Token = packed struct(u32) {
        \\    live: bool,
        \\    index: @Int(.unsigned,
    ;
    const tail =
        \\ - @bitSizeOf(Generation)),
        \\    generation: Generation,
        \\    const Generation = @Int(.signed, 32 - @bitSizeOf(Slot));
        \\    const Slot = u11;
        \\};
        \\export fn start() u32 {
        \\    const t: Token = .{ .live = true, .index = 37, .generation = -1 };
        \\    return @bitCast(t);
        \\}
    ;
    try tests.checkSource(&s, head ++ "31" ++ tail, "start", 0xfffff84b);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "30" ++ tail, "start"));
}

test "selected result locations initialize packed locals across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const P = packed struct(u8) { low: enum(u3) { a = 2, b = 5 } = .a, high: u5 = 3 };
        \\fn encode(n: u8) u8 {
        \\    var p: P = switch (@import("builtin").os.tag) {
        \\        .windows => .{ .missing = true },
        \\        else => .{ .low = switch (n) { 7 => .b, else => .a } },
        \\    };
        \\    const q: P = if (@hasField(P, "
    ;
    const tail =
        \\")) .{ .high = 17 } else if (@hasField(P, "high"))
        \\        .{ .low = .b, .high = 9 }
        \\    else .{ .missing = true };
        \\    p.high = q.high;
        \\    return @bitCast(p);
        \\}
        \\export fn probe() u8 { return encode(
    ;
    try tests.checkSource(&s, head ++ "low" ++ tail ++ "7); }", "probe", 0x8d);
    try tests.checkSource(&s, head ++ "missing" ++ tail ++ "7); }", "probe", 0x4d);
    try tests.checkSource(&s, head ++ "low" ++ tail ++ "8); }", "probe", 0x8a);
}

test "a defaulted imported packed field keeps its type when passed by value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const flags = @import("flags.zig");
        \\const Options = struct {
        \\    len: usize,
        \\    mode: flags.Mode = .{ .read = true, .exec = true },
        \\};
        \\fn bits(mode: flags.Mode) u8 { return @as(u3, @bitCast(mode)); }
        \\fn read(options: Options) u8 { return bits(options.mode); }
        \\export fn probe() u8 { return read(.{ .len = 42 }); }
    };
    var flags: Session.Source = .{ .path = "flags.zig", .bytes =
        \\pub const Mode = packed struct(u3) { read: bool = false, write: bool = false, exec: bool = false };
    };
    try tests.checkFiles(&s, &.{ root, flags }, "probe", 5);
    flags.bytes =
        \\pub const Mode = packed struct(u3) { read: bool = false, exec: bool = false, write: bool = false };
    ;
    try tests.checkFiles(&s, &.{ root, flags }, "probe", 3);
}

test "nested packed defaults share the outer bit image across a word boundary" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u8 {
        \\    const Outer = packed struct {
        \\        prefix: u5 = 17,
        \\        inner: packed struct {
        \\            first: u51 = 0x123456789abcd,
        \\            middle: u16 = 0x5aff,
        \\            last: u5 = 19,
        \\        } = .{},
        \\        suffix: u3 = 5,
        \\    };
        \\    var x = Outer{};
        \\    if (@as(i80, @bitCast(x)) >= 0) return 0;
        \\    x.inner.middle += 1;
        \\    if (@as(u80, @bitCast(x)) != 0xb35b002468acf13579b1) return 0;
        \\    return x.inner.last;
        \\}
    , "probe", 19);
}

test "target switch initializes imported packed flags in the local result slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const flags = @import("flags.zig");
        \\const os = @import("builtin").os.tag;
        \\fn bits(populate: bool) u8 {
        \\    const value: flags.Map = switch (os) {
        \\        .linux => .{ .kind = .checked, .populate = populate },
        \\        else => .{ .kind = .shared },
        \\    };
        \\    return @as(u4, @bitCast(value));
        \\}
        \\export fn probe() u8 { return bits(false) * 10 + bits(true); }
        },
        .{ .path = "flags.zig", .bytes =
        \\const Kind = enum(u2) { shared = 1, checked = 3 };
        \\pub const Map = packed struct(u4) { kind: Kind, reserved: bool = false, populate: bool = false };
        },
    };
    try tests.checkFiles(&s, &files, "probe", 41);
}

test "packed literals read narrow mutable globals at runtime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var x = @as(u4, 9);
        \\const P = packed struct { lo: u4, hi: u4 };
        \\export fn probe() u8 {
        \\    const a = P{ .hi = x, .lo = 3 };
        \\    x = 5;
        \\    const b = P{ .lo = x, .hi = a.hi };
        \\    return @bitCast(b);
        \\}
    , "probe", 0x95);
}

test "packed enum fields supply the backing type and check the selected tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const P = packed struct(u8) {
        \\    low: enum(u3) { a = 1, b = 5 },
        \\    high: enum(u5) { c = 17, d = 23 },
        \\};
        \\fn encode(n: u8) u8 {
        \\    const p = P{ .high = @fromBackingInt(@intCast(17)), .low = @fromBackingInt(@intCast(n)) };
        \\    return @bitCast(p);
        \\}
        \\export fn start() u8 { return encode(
    ;
    try tests.checkSource(&s, head ++ "5); }", "start", 0x8d);
    try tests.checkSource(&s, head ++ "2); }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s, head ++ "9); }", "start", error.OutOfRange);
    try tests.checkSource(&s, head ++ "1); }", "start", 0x89);
}

test "a packed enum field supplies the namespace for a constructor call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Id = enum(u6) {
        \\    zero = 0, _,
        \\    fn from(n: u6) Id { return @fromBackingInt(n); }
        \\};
        \\const Status = packed struct(u8) { tag: u2, id: Id };
        \\fn read(s: Status) u8 { return @bitCast(s); }
        \\export fn start() u8 { return read(.{ .tag = 1, .id = .from(11) }); }
    ;
    try tests.checkSource(&s, source, "start", 45);
}

test "a nested enum constructor returns its own type in a packed field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Thread = struct {
        \\    const Packed = enum(u6) {
        \\        zero = 0, _,
        \\        fn pack(n: u6) Packed { return @fromBackingInt(n); }
        \\    };
        \\};
        \\const Status = packed struct(u8) { tag: u2, id: Thread.Packed };
        \\fn read(s: Status) u8 { return @bitCast(s); }
        \\export fn start() u8 { return read(.{ .tag = 2, .id = .pack(13) }); }
    , "start", 54);
}

test "both conditional arms inherit a packed field's enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Id = enum(u6) { none = 0, all = 63 };
        \\const Status = packed struct(u8) { tag: u2, id: Id };
        \\fn read(s: Status) u8 { return @bitCast(s); }
        \\fn choose(b: bool) u8 { return read(.{ .tag = 2, .id = if (b) .all else .none }); }
        \\export fn start() u8 { return choose(true) - choose(false); }
    , "start", 252);
}

test "a mutable packed initializer gives both branches the destination field's enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum(u2) { write = 1, both = 2 };
        \\const Flags = packed struct(u16) { low: u3 = 5, mode: Mode, create: bool, rest: u10 = 0 };
        \\fn choose(read: bool) u16 {
        \\    var flags: Flags = .{ .mode = if (read) .both else .write, .create = true };
        \\    flags.rest = 257;
        \\    return @bitCast(flags);
        \\}
        \\export fn start() u8 {
        \\    if (choose(true) != 0x4075 or choose(false) != 0x406d) return 0;
        \\    return 1;
        \\}
    , "start", 1);
}

test "a packed root literal initializes an independent mutable copy" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct { a: u3, b: u3, c: u2 };
        \\const original = P{ .c = 3, .b = 2, .a = 1 };
        \\fn middle(p: *const P) u3 { return p.b; }
        \\export fn probe() u8 {
        \\    var copy = original;
        \\    if (middle(&copy) != 2) return 0;
        \\    copy.b += 1;
        \\    return @bitCast(copy);
        \\}
    , "probe", 0xd9);
}

test "a zero-bit packed field is known without capturing runtime storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\export fn probe() u8 {
        \\    const P = packed struct { empty: u0 };
        \\    var p = P{ .empty = 0 };
        \\    _ = &p;
        \\    comptime check(p.empty == 0);
        \\    return 42;
        \\}
    , "probe", 42);
}

test "packed assignment invalidates only the omitted undefined fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const P = packed struct { lo: u3, gap: u2 = undefined, hi: u3 };
        \\fn read(p: *const P) u8 { return p.gap; }
        \\export fn probe() u8 {
        \\    var p: P = undefined;
        \\    p.gap = 3;
        \\    p = P{ .hi = 6, .lo = 2 };
    ;
    try tests.checkSource(&s, prefix ++ "if (p.hi != 6) return 0; return p.lo; }", "probe", 2);
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "return p.gap; }", "probe"));
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "return read(&p); }", "probe"));
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "return @bitCast(p); }", "probe"));
    try tests.checkSource(&s, prefix ++ "p.gap = 1; return @bitCast(p); }", "probe", 0xca);
}

test "dereferencing a packed byte view snapshots the copied bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct { lo: u4, hi: u12 };
        \\export fn probe() u16 {
        \\    var raw: u16 = 0xcafe;
        \\    var bytes: [2]u8 align(2) = undefined;
        \\    @memcpy(bytes[0..2], @as([*]u8, @ptrCast(&raw)));
        \\    const p = @as(*P, @ptrCast(&bytes)).*;
        \\    bytes[1] = 0;
        \\    return p.hi;
        \\}
    , "probe", 0xcaf);
}

test "generic packed peers keep their declaration and reflected fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const P = packed struct { a: u3, b: u5 };
        \\const Other = packed struct { a: u3, b: u5 };
        \\fn identity(x: anytype) @TypeOf(x) { return x; }
        \\fn equal(comptime T: type, x: T, y: T) bool {
        \\    if (@TypeOf(x) != T) return false;
        \\    inline for (@typeInfo(@TypeOf(y)).@"struct".field_names) |name| {
        \\        if (@field(x, name) != @field(y, name)) return false;
        \\    }
        \\    return true;
        \\}
        \\fn pair(x: anytype, y: anytype) bool {
        \\    return equal(@TypeOf(x, y), x, y);
        \\}
        \\export fn probe() u8 {
        \\    const p = P{ .a = 5, .b = 21 };
        \\
    ;
    try tests.checkSource(&s, prefix ++
        \\    const copy = identity(p);
        \\    if (@TypeOf(copy) != P or @TypeOf(copy) == Other) return 4;
        \\    if (!pair(copy, P{ .a = 5, .b = 21 })) return 1;
        \\    if (pair(p, P{ .a = 4, .b = 21 })) return 2;
        \\    if (pair(p, P{ .a = 5, .b = 5 })) return 3;
        \\    const Large = packed struct { low: u64, high: u1 };
        \\    const large = Large{ .low = 3, .high = 1 };
        \\    if (!pair(large, identity(large))) return 5;
        \\    if (pair(large, Large{ .low = 3, .high = 0 })) return 6;
        \\    return 42;
        \\}
    , "probe", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "return @intFromBool(pair(p, Other{ .a = 5, .b = 21 })); }", "probe"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "return @intFromBool(equal(P, p, Other{ .a = 5, .b = 21 })); }", "probe"));
}

test "a cast assigned to a packed child uses the child's type and range" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Child = packed struct(u9) { a: u3, b: u6 };
        \\const P = packed struct { lo: u5, child: Child, hi: u2 };
        \\export fn probe() u16 {
        \\    var p: P = @bitCast(@as(u16, 65535));
        \\    p.child =
    ;
    const end = "; return @bitCast(p); }";
    try tests.checkSource(&s, prefix ++ "@bitCast(@as(u9, 89))" ++ end, "probe", 0xcb3f);
    try tests.checkSource(&s, prefix ++ "@fromBackingInt(17)" ++ end, "probe", 0xc23f);
    try testing.expectError(error.InvalidBitCast, s.begin(prefix ++ "@bitCast(@as(u16, 89))" ++ end, "probe"));
}

test "sibling packed declarations compose across a word boundary in a local method" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u16 {
        \\    const S = struct {
        \\        const Child = packed struct(u9) { a: u3, b: u6 };
        \\        const Middle = packed struct { pre: u5, child: Child, post: u2 };
        \\        const Outer = packed struct { lo: u56, m: Middle, hi: u8 };
        \\        fn run() u16 {
        \\            var p: Outer = undefined;
        \\            p.lo = 23;
        \\            p.hi = 181;
        \\            p.m.pre = 31;
        \\            p.m.post = 3;
        \\            p.m.child = @fromBackingInt(89);
        \\            const copy = p.m;
        \\            p.m.child.b += 1;
        \\            if (p.lo != 23 or p.hi != 181 or copy.child.b != 11) return 0;
        \\            return @bitCast(p.m);
        \\        }
        \\    };
        \\    return S.run();
        \\}
    , "probe", 31 | (1 << 5) | (12 << 8) | (3 << 14));
}

test "only the written nested field is readable across a word boundary" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn probe() u64 {
        \\    const Child = packed struct { x: u64, y: u1 };
        \\    const P = packed struct { lo: u63, child: Child, hi: u1 };
        \\    var p: P = undefined;
        \\    const ptr = &p.child.x;
        \\    ptr.* = 0x8123456789abcdef;
    ;
    try tests.checkSource(&s, prefix ++ "return p.child.x; }", "probe", 0x8123456789abcdef);
    inline for (.{ "return p.lo;", "return p.child.y;", "return p.hi;", "const c = p.child; return c.x;", "p.child.y +%= 1; return ptr.*;" }) |read| {
        try testing.expectError(error.Uninitialized, s.begin(prefix ++ read ++ " }", "probe"));
    }
    try tests.checkSource(&s, prefix ++
        \\    p.child.y = 1;
        \\    const c = p.child;
        \\    p.lo = 17;
        \\    p.hi = 1;
        \\    const copy = p;
        \\    if (c.y != 1 or copy.lo != 17 or copy.hi != 1) return 0;
        \\    return copy.child.x;
        \\}
    , "probe", 0x8123456789abcdef);
}

test "a trailing zero bit field needs no initialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u8 {
        \\    const P = packed struct { lo: u64, hi: u64, end: u0 };
        \\    var p: P = undefined;
        \\    p.hi = 42;
        \\    return p.end;
        \\}
    , "probe", 0);
}

test "nested compound updates use the leaf width and preserve both neighbors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Child = packed struct { x: i5, y: u6 };
        \\const P = packed struct { lo: u3, a: Child, b: Child, hi: u7 };
        \\export fn probe() u32 {
        \\    var p: P = .{ .lo = 5, .a = .{ .x = 7, .y = 13 }, .b = .{ .x = -9, .y = 60 }, .hi = 91 };
    ;
    const expected = 5 | (7 << 3) | (13 << 8) | (16 << 14) | (9 << 19) | (91 << 25);
    try tests.checkSource(&s, prefix ++
        \\    p.b.x -= p.a.x;
        \\    p.b.y +%= p.a.y;
        \\    return @bitCast(p);
        \\}
    , "probe", expected);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++
        \\    const Other = packed struct { x: i5, y: u6 };
        \\    p.b = Other{ .x = 1, .y = 2 };
        \\    return @bitCast(p);
        \\}
    , "probe"));
}

test "static loads check only the selected bits of the selected declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn probe() u8 {
        \\    const P = packed struct {
        \\        lo: u63, x: u8, hi: u1,
        \\        var a: @This() = undefined;
        \\        var b: @This() = undefined;
        \\    };
        \\    P.a.x = 213;
    ;
    try tests.checkSource(&s, prefix ++ "return P.a.x; }", "probe", 213);
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "return P.a.hi; }", "probe"));
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "return P.b.x; }", "probe"));
    try testing.expectError(error.Uninitialized, s.begin(
        \\export fn probe() u8 { return read(0); }
        \\fn read(n: u8) u8 {
        \\    const P = packed struct { x: u8, var a: @This() = undefined; };
        \\    if (n != 0) P.a.x = n;
        \\    return P.a.x;
        \\}
    , "probe"));
}

test "a static packed child straddles a word and retains its high bit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u16 {
        \\    const Child = packed struct(u12) { a: u4, b: u8 };
        \\    const P = packed struct {
        \\        pad: u53, child: Child, tail: u3,
        \\        var p: @This() = .{ .pad = 17, .child = .{ .a = 9, .b = 213 }, .tail = 7 };
        \\    };
        \\    const old = P.p.child;
        \\    P.p.child.b -= 101;
        \\    if (@backingInt(old) != 0xd59 or P.p.pad != 17 or P.p.tail != 7) return 0;
        \\    return @backingInt(P.p.child);
        \\}
    , "probe", 0x709);
}

test "a wide child copied across word boundaries owns its snapshot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u64 {
        \\    const Child = packed struct { a: u64, b: u9 };
        \\    const P = packed struct { lo: u61, child: Child, hi: u4 };
        \\    var p: P = .{ .lo = 123, .child = .{ .a = 0x8123456789abcdef, .b = 420 }, .hi = 13 };
        \\    const old = p.child;
        \\    p.child = Child{ .a = 0, .b = 7 };
        \\    if (p.lo != 123 or p.hi != 13 or p.child.a != 0 or p.child.b != 7) return 1;
        \\    if (old.b != 420) return 2;
        \\    return old.a;
        \\}
    , "probe", 0x8123456789abcdef);
}

test "packed parent pointers restore the enclosing bit range on the original host" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u16 {
        \\    const P = packed struct(u16) { lo: u3, mid: packed struct { a: u5, z: u0, b: u4 }, hi: u4 };
        \\    var p: P = .{ .lo = 5, .mid = .{ .a = 17, .z = 0, .b = 11 }, .hi = 13 };
        \\    const f = &p.mid.z;
        \\    var m: @TypeOf(&p.mid) = undefined;
        \\    m = @fieldParentPtr("z", f);
        \\    m.a = 7;
        \\    const r: *P = @fieldParentPtr("mid", m);
        \\    r.hi = 4;
        \\    return @backingInt(p);
        \\}
    , "probe", 0x4b3d);

    const prefix =
        \\export fn probe() u8 {
        \\    const P = packed struct { a: u4, b: u4 };
        \\    const p: P = .{ .a = 2, .b = 11 };
        \\    var f: @TypeOf(&p.b) = undefined;
        \\    f = &p.b;
    ;
    const end = "return @intFromBool(r == &p); }";
    try tests.checkSource(&s, prefix ++ "var r: *const P = undefined; r = @fieldParentPtr(\"b\", f);" ++ end, "probe", 1);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const r: *const P = @fieldParentPtr(\"a\", f);" ++ end, "probe"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const r: *P = @fieldParentPtr(\"b\", f);" ++ end, "probe"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++
        \\const Q = packed struct { a: u4, b: u4, c: u8 };
        \\const r: *const Q = @alignCast(@fieldParentPtr("b", f));
        \\return r.a; }
    , "probe"));
}

test "typed packed pointers retain the declaration of their pointee" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn probe() u16 {
        \\    const P = packed struct(u16) { a: u5, b: u11 };
        \\    var p: P = undefined;
    ;
    try tests.checkSource(&s, prefix ++
        \\    const ptr: *P = &p;
        \\    ptr.* = P{ .a = 23, .b = 1037 };
        \\    return @backingInt(p);
        \\}
    , "probe", 23 | (1037 << 5));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++
        \\    const Other = packed struct(u16) { a: u5, b: u11 };
        \\    const ptr: *Other = &p;
        \\    _ = ptr;
        \\    return 0;
        \\}
    , "probe"));
}

test "typed nested record pointers retain the padded host and weaken alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Pair = packed struct { a: u7, b: u8 };
        \\const Word = packed struct { lo: u5, pair: Pair, hi: u4 };
        \\export fn probe() u32 {
        \\    var word: Word = @bitCast(@as(u24, 0xaffff3));
        \\    const pair: *align(2:5:4) Pair = &word.pair;
        \\    pair.* = .{ .a = 9, .b = 0x52 };
        \\    pair.b += 1;
        \\    const read: *align(1:5:4) const Pair = pair;
    ;
    try tests.checkSource(&s, prefix ++
        \\    if (@TypeOf(&read.b) != *align(1:12:4) const u8 or read.b != 0x53) return 0;
        \\    return @as(u24, @bitCast(word));
        \\}
    , "probe", 0xa53133);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "read.b = 8; return 0; }", "probe"));
}

test "a fully undefined packed literal has a type but no backing bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const decl =
        \\export fn start() u8 {
        \\    const P = packed struct(u8) { lo: u3, hi: u5 };
    ;
    const prefix = decl ++ "const p: P = .{ .hi = undefined, .lo = undefined };";
    try tests.checkSource(&s, prefix ++ "_ = p; return 42; }", "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "return p.hi; }", "start"));
    try testing.expectError(error.MissingMember, s.begin(decl ++ "const p: P = .{ .hi = undefined, .bad = undefined }; _ = p; return 0; }", "start"));
}

test "nested float writes leave neighbors at bit offsets despite child padding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Child = packed struct { x: f16, tail: u8 };
        \\const P = packed struct { a: u3, b: Child, c: u5 };
        \\export fn probe() u32 {
        \\    var p: P = @bitCast(@as(u32, 0xad000005));
        \\    p.b.x = -2.25;
        \\    if (@bitOffsetOf(P, "c") != 27 or @sizeOf(Child) != 4) return 1;
        \\    return @bitCast(p);
        \\}
    , "probe", 0xad06_0405);
}

test "word comparisons and extrema agree with native Zig integers" {
    const alloc = testing.allocator;
    inline for (.{ i73, u73, i128, u128, i129, u192, i192, i200, u255 }) |T| {
        var source: std.ArrayList(u8) = .empty;
        defer source.deinit(alloc);
        try source.appendSlice(alloc,
            \\fn check(comptime T: type, a: T, b: T, less: bool, equal: bool) bool {
            \\    if ((a < b) != less or (a == b) != equal or (a != b) == equal) return false;
            \\    if ((a >= b) == less or (a <= b) != (less or equal) or (a > b) == (less or equal)) return false;
            \\    if (less) return @min(a,b) == a and @max(a,b) == b;
            \\    return @min(a,b) == b and @max(a,b) == a;
            \\}
            \\export fn start() u8 {
        );
        const min = std.math.minInt(T);
        const max = std.math.maxInt(T);
        const boundary = 1 << @min(128, @bitSizeOf(T) - 1);
        const values = if (min < 0)
            [_]T{ min, min + 1, min + (1 << 64), -1, 0, (1 << 64) - 1, 1 << 64, max }
        else
            [_]T{ 0, 1, (1 << 64) - 1, 1 << 64, boundary - 1, boundary, max - 1, max };
        for (values) |a| for (values) |b| {
            try source.print(alloc, "if (!check({s},{s}0x{x},{s}0x{x},{},{})) return 1;\n", .{ @typeName(T), if (a < 0) "-" else "", @abs(a), if (b < 0) "-" else "", @abs(b), a < b, a == b });
        };
        try source.appendSlice(alloc, "return 42; }");
        const text = try source.toOwnedSliceSentinel(alloc, 0);
        defer alloc.free(text);
        var s = Session.init(alloc);
        defer s.deinit();
        try s.begin(text, "start");
        var frames: [2]ir.Frame = undefined;
        var scratch: [2048]u64 = undefined;
        var cells: [8192]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const graph = try tests.prepareGraph(&s, "start", &mem);
        try testing.expectEqual(42, try graph.execute(&.{}, &frames, &scratch, .{ .blocks = 4096 }, &mem));
    }
}

test "word comparisons respect the integer range and packed declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var x: u129 = 1 << 128;
        \\    _ = &x;
        \\    if (-1 >= x or x == -1 or x >= (1 << 129)) return 0;
        \\    if (x <= 1 or (1 << 129) == x) return 1;
        \\    return 42;
        \\}
    , "start", 42);
    inline for (.{ "a == b", "a == @backingInt(b)", "a < a and b == b" }) |expr| {
        try testing.expectError(error.TypeMismatch, s.begin(
            \\const A = packed struct { n: u200 };
            \\const B = packed struct { n: u200 };
            \\fn check(a: A, b: B) bool { return
        ++ " " ++ expr ++ "; } export fn start() u8 { return @intFromBool(check(.{ .n = 0 }, .{ .n = 0 })); }", "start"));
    }
}

test "packed local aliases share storage while value copies stay fixed" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const P = packed struct { lo: u3, hi: u5 };
        \\    var p: P = .{ .lo = 5, .hi = 17 };
        \\    const ptr = &p;
        \\    const saved = ptr.*;
        \\    ptr.hi = 6;
        \\    if (p.hi != 6 or p.lo != 5) return 1;
        \\    p = @bitCast(@as(u8, 0x63));
        \\    if (ptr.lo != 3 or saved.hi != 17) return 2;
        \\    return @bitCast(ptr.*);
        \\}
    , "start", 0x63);
}

test "a packed write after try initializes only the bits on the continuing path" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn take(n: u8) error{ReadFailed, EndOfStream}!u8 {
        \\    if (n == 0) return error.ReadFailed;
        \\    return n;
        \\}
        \\fn read(n: u8) error{ReadFailed, EndOfStream, Overflow}!u8 {
        \\    const Byte = packed struct { bits: u7, more: bool };
        \\    var byte: Byte = undefined;
    ;
    const tail =
        \\    const extended: u8 = byte.bits;
        \\    return extended;
        \\}
        \\export fn probe() u8 { return read(0xab) catch 255; }
    ;
    try tests.checkSource(&s, head ++ "byte = @bitCast(try take(n));" ++ tail, "probe", 43);
    inline for (.{
        "byte.more = (try take(n)) != 0;",
        "if (n != 1) byte = @bitCast(try take(n));",
        "if (n == 1) { byte.more = true; } else { byte = @bitCast(try take(n)); }",
        "_ = try take(n); _ = &byte;",
    }) |body| try testing.expectError(error.Uninitialized, s.begin(head ++ body ++ tail, "probe"));
}

test "packed field pointer aliases an initially undefined local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const P = packed struct { lo: u3, hi: u5 };
        \\    var p: P = undefined;
        \\    p.hi = 29;
        \\    const ptr = &p.hi;
        \\    p.lo = 6;
        \\    if (ptr.* != 29) return 1;
        \\    ptr.* = 9;
        \\    return @bitCast(p);
        \\}
    , "start", 78);
}

test "packed aliases define only the bits written through them" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn read(ptr: anytype) u8 { return ptr.*; }
        \\export fn start() u8 {
        \\    const P = packed struct { lo: u3, hi: u5 };
        \\    var p: P = undefined;
        \\    const ptr = &p.lo;
    ;
    try tests.checkSource(&s, head ++ "ptr.* = 5; return ptr.*; }", "start", 5);
    try tests.checkSource(&s, head ++ "p = .{ .hi = 7, .lo = 3 }; return ptr.*; }", "start", 3);
    inline for (.{ "return ptr.*;", "return read(ptr);", "_ = ptr; return @bitCast(p);", "_ = ptr; const raw: *u8 = @ptrCast(&p); return raw.*;" }) |read| {
        try testing.expectError(error.Uninitialized, s.begin(head ++ "p.hi = 3; " ++ read ++ " }", "start"));
    }
}

test "generic packed field borrows specialize by offset and mutate the caller" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn replace(ptr: anytype, n: u4) u4 {
        \\    const old = ptr.*;
        \\    ptr.* = n;
        \\    return old;
        \\}
        \\export fn start() u8 {
        \\    const P = packed struct { lo: u4, hi: u4 };
        \\    var p = P{ .lo = 2, .hi = 11 };
        \\    if (replace(&p.hi, 7) != 11) return 1;
        \\    if (replace(&p.lo, 5) != 2) return 2;
        \\    p.hi = replace(&p.lo, 9);
        \\    return @bitCast(p);
        \\}
    , "start", 0x59);
}

test "a packed backing pointer aliases the local and can be returned" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\    const P = packed struct { lo: u3, hi: u5 };
        \\    var p = P{ .lo = 2, .hi = 11 };
        \\    const raw: *u8 = @ptrCast(&p);
    ;
    try tests.checkSource(&s, "export fn start() u8 {" ++ body ++
        \\    raw.* = 0x35;
        \\    p.hi += 1;
        \\    return raw.*;
        \\}
    , "start", 0x3d);
    testing.allocator.free(try s.compile("fn leak() *u8 {" ++ body ++
        \\    return raw;
        \\}
        \\export fn start() u8 { return leak().*; }
    , "start"));
}

test "packed field types advance in bits while addresses stay at the host" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const P = packed struct { pad: u9, pair: packed struct { lo: u7, hi: u8 } };
        \\        var p: P = P{ .pad = 1, .pair = .{ .lo = 2, .hi = 37 } };
        \\    };
        \\    if (@TypeOf(&S.p.pair.hi) != *align(4:16:4) u8) return 1;
        \\    if (@TypeOf(&S.p.pair.lo) == *align(4:8:4) u7) return 2;
        \\    if (@intFromPtr(&S.p.pair.hi) != @intFromPtr(&S.p.pad)) return 3;
        \\    return S.p.pair.hi;
        \\}
    , "start", 37);
}

test "nested packed field borrows accumulate bit offsets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Pair = packed struct { a: u2, b: u3 };
        \\    const P = packed struct { x: u1, pair: Pair, y: u2 };
        \\    var p: P = @bitCast(@as(u8, 0xff));
        \\    const b = &p.pair.b;
        \\    b.* = 2;
        \\    return @bitCast(p);
        \\}
    , "start", 0xd7);
}

test "packed projections use bit widths even when child storage rounds up" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Trio = packed struct { a: u8, b: u8, c: u8 };
        \\    const Pair = packed struct { x: Trio, y: Trio };
        \\    const Word = packed struct(u64) { pad: u16, pair: Pair };
        \\    const Large = packed struct { x: Pair, y: Trio, z: u8 };
        \\    if (@bitSizeOf(Pair) != 48 or @sizeOf(Pair) != @sizeOf(u48)) return 1;
        \\    if (@bitSizeOf(Large) != 80 or @sizeOf(Large) != @sizeOf(u80)) return 2;
        \\    if (@offsetOf(Large, "z") != 9 or @bitOffsetOf(Large, "z") != 72) return 3;
        \\    const pair = @as(Word, @fromBackingInt(0x123456789abcdef0)).pair;
        \\    if (pair.x.a != 0xbc or pair.y.c != 0x12) return 4;
        \\    return pair.y.a;
        \\}
    , "start", 0x56);
}

test "writes through a named packed default preserve both neighbors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Packet = packed struct(u32) {
        \\        lo: u3 = 5, part: Part = Part{}, hi: u5 = 21,
        \\        pub const Part = packed struct { a: u16 = 65535, b: u8 = 170 };
        \\    };
        \\    var v = Packet{};
        \\    if (@backingInt(v) != 0xad57fffd) return 1;
        \\    v.part.a = 235;
        \\    if (v.part.b != 170) return 2;
        \\    v.part.b = 42;
        \\    if (@backingInt(v) != 0xa950075d) return 3;
        \\    return v.part.b;
        \\}
    , "start", 42);
}

test "packed floats preserve unaligned payloads and adjacent bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const P = packed struct { low: u3 = 5, x: f32 = 3.14, high: u29 = 17 };";
    const neighbors = 5 | (17 << 35);
    try tests.checkSource(&s, prefix ++ "const bits: u64 = @bitCast(P{}); export fn start() u64 { return bits; }", "start", neighbors | (0x4048_f5c3 << 3));
    inline for (.{ 0x8000_0000, 0x7fa1_2345, 1 }) |bits| {
        const raw = bits << 3;
        const source = prefix ++
            \\fn update(raw: u64) u64 {
            \\    const src: P = @bitCast(raw);
            \\    var dst: P = .{};
            \\    dst.x = src.x;
            \\    return @bitCast(dst);
            \\}
        ++ std.fmt.comptimePrint("export fn start() u64 {{ return update({d}); }}", .{raw});
        try tests.checkSource(&s, source, "start", neighbors | raw);
    }
}

test "packed casts preserve both halves of an unaligned f128 and its neighbors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u64 {
        \\    const P = packed struct { lo: u3 = 5, x: f128 = -3, hi: bool = true };
        \\    const Words = packed struct { lo: u3, lower: u64, upper: u64, hi: bool };
        \\    var p = P{};
        \\    const before: Words = @bitCast(p);
        \\    const bits: u128 = 0x7fff123456789abcdef0123456789abc;
        \\    const payload: f128 = @bitCast(bits);
        \\    p.x = payload;
        \\    const after: Words = @bitCast(p);
        \\    if (before.upper != 0xc000800000000000 or before.lower != 0) return 0;
        \\    if (!after.hi or after.lo != 5 or after.upper != 0x7fff123456789abc) return 1;
        \\    const back: P = @bitCast(after);
        \\    if (@as(u128, @bitCast(back.x)) != bits) return 2;
        \\    return after.lower;
        \\}
    , "probe", 0xdef0123456789abc);
}

test "comptime packed images retain the declared fields and signed bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u32 {
        \\    const P = packed struct { flag: bool = true, n: i5 = -6, x: f16 = 1.5, end: u2 = 2 };
        \\    const bits = comptime @as(u24, @bitCast(P{}));
        \\    const p = comptime @as(P, @bitCast(bits));
        \\    var other = P{};
        \\    _ = &other;
        \\    inline for (@typeInfo(P).@"struct".field_names) |name| {
        \\        if (@field(p, name) != @field(other, name)) return 0;
        \\    }
        \\    return bits;
        \\}
    , "probe", 1 | (26 << 1) | (0x3e00 << 6) | (2 << 22));
}

test "unnamed packed receivers keep distinct methods and bit offsets across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn probe() u8 {
        \\    var x: u5 = 17;
        \\    _ = &x;
        \\    const a = packed struct {
    ;
    const tail =
        \\        fn read(self: @This()) u8 { return self.hi + @bitOffsetOf(@This(), "hi"); }
        \\    }{ .lo = 5, .hi = x };
        \\    const b = packed struct {
        \\        lo: u3, hi: u5,
        \\        fn read(self: @This()) u8 { return self.lo; }
        \\    }{ .lo = 5, .hi = x };
        \\    if (@TypeOf(a) == @TypeOf(b)) return 0;
        \\    if (@bitOffsetOf(@TypeOf(b), "hi") != 3) return 1;
        \\    return a.read() + b.read();
        \\}
    ;
    try tests.checkSource(&s, head ++ "lo: u3, hi: u5," ++ tail, "probe", 25);
    try tests.checkSource(&s, head ++ "hi: u5, lo: u3," ++ tail, "probe", 22);
}

test "a packed enum method receives the projected tag and can repack it in a nested type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Worker = struct {
        \\    const Code = enum(u62) {
        \\        zero = 0, _,
        \\        const Pair = packed struct(usize) { low: u2, high: Code };
        \\        fn expand(self: Code) usize {
        \\            const value: Pair = .{ .low = 0, .high = self };
        \\            return @bitCast(value);
        \\        }
        \\        fn mutate(self: *Code) void { self.* = .zero; }
        \\    };
        \\};
        \\const State = packed struct(usize) { flags: u2, code: Worker.Code };
        \\fn read(before: *const State) usize {
    ;
    const tail =
        \\}
        \\fn change(word: usize) usize {
        \\    var before: State = @bitCast(word);
        \\    return read(&before);
        \\}
        \\export fn start() usize { return change(0x8123456789abcdef); }
    ;
    try tests.checkSource(&s, head ++ "return before.code.expand();" ++ tail, "start", 0x8123456789abcdec);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "before.code.mutate(); return 0;" ++ tail, "start"));
}

test "generic packed construction and by-value methods use logical bit order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fill(comptime T: type) T {
        \\    var result: T = undefined;
        \\    const info = @typeInfo(T).@"struct";
        \\    inline for (info.field_names, info.field_types, info.field_attrs) |name, Field, attrs| {
        \\        if (!attrs.@"comptime") @field(result, name) = @as(Field, true);
        \\    }
        \\    return result;
        \\}
        \\export fn probe() u8 {
        \\    const P = packed struct {
        \\        a: bool, b: bool, c: bool, d: bool,
        \\        fn read(self: @This(), comptime Bits: type) u8 {
        \\            const bits: Bits = @bitCast(self);
        \\            if (bits[0] != 1 or bits[1] != 0 or bits[2] != 1 or bits[3] != 1) return 0;
        \\            return 1;
        \\        }
        \\    };
        \\    var p = fill(P);
        \\    p.b = false;
        \\    const snapshot = p;
        \\    return snapshot.read([4]u1) + snapshot.read(@Vector(4, u1));
        \\}
    , "probe", 2);
}

test "packed methods borrow initialized storage and update a split float in place" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn probe() u32 {
        \\    const P = packed struct {
        \\        low: f32, flag: bool, x: f32, high: f32,
        \\        fn update(self: *@This()) void {
        \\            self.x += 2.5;
        \\            self.high += self.x;
        \\        }
        \\    };
        \\    var p: P = undefined;
        \\    p.low = -0.0;
        \\    p.flag = true;
        \\    p.x = -1.5;
    ;
    const call =
        \\    p.update();
        \\    if (!p.flag or @as(u32, @bitCast(p.low)) != 0x80000000) return 0;
        \\    return @bitCast(p.high);
        \\}
    ;
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ call, "probe"));
    try tests.checkSource(&s, prefix ++ "p.high = 3.0;" ++ call, "probe", 0x40800000);
}

test "wide packed returns keep their nominal type and both ends across calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Leaf = packed struct { a: u32, b: u32, c: u32, d: u32 };
        \\const Other = packed struct { a: u32, b: u32, c: u32, d: u32 };
        \\fn make(x: u32, y: u32) Leaf { return .{ .a = x, .b = 2, .c = 3, .d = y }; }
        \\export fn start() u8 {
        \\    var leaf = make(11, 23);
        \\    const n = leaf.a + leaf.d;
    ;
    try tests.checkSource(&s, head ++ "leaf = make(6, 2); return @intCast(n + leaf.a + leaf.d); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "leaf = Other{ .a=1, .b=2, .c=3, .d=4 }; return @intCast(n + leaf.a); }", "start"));
}

test "wide packed defaults and copied payloads survive neighboring writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn copy(bits: u32) u64 {
        \\    const P = packed struct { lo: u5, zero: f32 = -0.0, x: f32 = 1.0, hi: u3 };
        \\    const x: f32 = @bitCast(bits);
        \\    var p: P = .{ .lo = 5, .x = x, .hi = 2 };
        \\    p.lo = 31;
        \\    p.hi = 7;
        \\    return (@as(u64, @as(u32, @bitCast(p.zero))) << 32) | @as(u32, @bitCast(p.x));
        \\}
        \\export fn probe() u64 { return copy(0x7fa12345); }
    , "probe", 0x80000000_7fa12345);
}

test "packed float fields retain their arithmetic type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ f16, f32, f64 }) |F| {
        const U = @Int(.unsigned, @bitSizeOf(F));
        const source = "const P = packed struct { x: " ++ @typeName(F) ++ " };" ++
            "fn add(x: " ++ @typeName(F) ++ ") " ++ @typeName(U) ++ " {" ++
            \\    var p: P = .{ .x = x };
            \\    p.x = p.x + 1.25;
            \\    return @bitCast(p);
            \\}
            \\export fn start() u64 { return add(-3.5); }
        ;
        try tests.checkSource(&s, source, "start", @as(U, @bitCast(@as(F, -3.5) + 1.25)));
    }
}

test "captured packed types keep their declaration through bitcasts and replay" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const Full = packed struct { n: u8 };
        \\    const Parts = packed struct {
    ;
    const body =
        \\        const Half = u4;
        \\    };
        \\    const Reader = struct {
        \\        fn read(n: u8) u8 {
        \\            var full = Full{ .n = n };
        \\            _ = &full;
        \\            const parts: Parts = @bitCast(full);
        \\            return parts.hi;
        \\        }
        \\    };
        \\    return Reader.read(0xb3);
        \\}
    ;
    const source = prefix ++ "lo: Half, hi: Half," ++ body;
    try tests.checkSource(&s, source, "start", 11);
    try tests.checkSource(&s, "const pad = 42;" ++ source, "start", 11);
    // Replay start, then resolve the captured types again in read.
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, prefix ++ "hi: Half, lo: Half," ++ body, "start", 3);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    const A = packed struct { x: u8 };
        \\    const B = packed struct { x: u8 };
        \\    const Reader = struct {
        \\        fn read() u8 {
        \\            var a = A{ .x = 1 };
        \\            a = B{ .x = 2 };
        \\            return a.x;
        \\        }
        \\    };
        \\    return Reader.read();
        \\}
    , "start"));
}

test "void initializers run once in source order without occupying bits or bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\marker: void, n: u8,
        \\fn mark(p: *u8, n: u8) void { p.* = p.* * 10 + n; }
        \\export fn start() u8 {
        \\    const Bits = packed struct(u8) {
        \\        lo: u3, first: void, hi: u5, last: void,
        \\        fn make(p: *u8) u8 {
        \\            const bits = @as(@This(), .{ .last = mark(p, 1), .hi = 6, .first = mark(p, 2), .lo = 5 });
        \\            return @bitCast(bits);
        \\        }
        \\    };
        \\    var count: u8 = 0;
        \\    const raw = Bits.make(&count);
        \\    const v = @This(){ .marker = mark(&count, 3), .n = raw };
        \\    if (@sizeOf(@This()) != 1) return 0;
        \\    return count + v.n;
        \\}
    , "start", 176);
}

test "void field initializer falls through untaken comptime breaks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = struct { handle: void, n: u8 };
        \\var calls: u8 = 0;
        \\fn touch() void { calls += 1; }
        \\fn run(comptime selected: bool) u8 {
        \\    const v: T = .{
        \\        .handle = handle: {
        \\            if (selected) break :handle touch();
        \\            if (false) break :handle undefined;
        \\        },
        \\        .n = 20,
        \\    };
        \\    return v.n + calls;
        \\}
        \\export fn start() u8 { return run(false) + run(true); }
    , "start", 41);
}

test "a conditional void alias checks only the selected initializer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const needed = false;
        \\const Flag = if (needed) struct {} else void;
        \\const Thread = struct { flag: Flag, id: u8 };
        \\export fn start() u8 {
        \\    const t: Thread = .{ .flag = initial, .id = 51 };
        \\    return t.id;
        \\}
    ;
    inline for (.{ "Flag", "void" }) |ty| {
        try tests.checkSource(&s, prefix ++ "const initial: " ++ ty ++ " = if (needed) .init(false);", "start", 51);
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const initial: " ++ ty ++ " = 1;", "start"));
    }
}

test "void fields retain their type and require an initializer or default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Item = struct { marker: void = {}, n: u8 };
        \\export fn start() u8 {
        \\    const Bits = packed struct { marker: void, n: u8, end: void = {} };
        \\    const item = Item{ .n = 87 };
    ;
    try tests.checkSource(&s, types ++
        \\    const b = Bits{ .marker = item.marker, .n = item.n };
        \\    const copy = Item{ .marker = b.end, .n = b.n };
        \\    return copy.n;
        \\}
    , "start", 87);
    try testing.expectError(error.TypeMismatch, s.begin(types ++ "return @bitCast(Bits{ .marker = 0, .n = item.n }); }", "start"));
    try testing.expectError(error.MissingMember, s.begin(types ++ "return @bitCast(Bits{ .n = item.n }); }", "start"));
}

test "local union snapshots preserve native bytes and packed bit offsets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\    const bytes = [_]u8{ 0x21, 0x43, 0x65, 0x87 };
        \\    const snapshot = comptime blk: {
        \\        var u: U = undefined;
        \\        u = @as(*align(1) const U, @ptrCast(&bytes)).*;
        \\        break :blk u;
        \\    };
        \\    var copy: U = snapshot;
        \\    if (copy.raw != 0x87654321) return 0;
    ;
    const prefix = "export fn start() u32 { const U = ";
    const bits = "packed union { raw: u32, parts: packed struct { lo: u5, mid: u12, hi: u15 } };";
    const bytes = "union { raw: u32, first: u8 };" ++ body ++ "copy.first = 0xfe; return copy.raw; }";
    try tests.checkSource(&s, prefix ++ bits ++ body ++ "copy.parts.mid = 0xabc; return copy.raw; }", "start", 0x87655781);
    try tests.checkSource(&s, prefix ++ "extern " ++ bytes, "start", 0x876543fe);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ bytes, "start"));
    try tests.checkSource(&s,
        \\const U = packed union { raw: u7, parts: packed struct { lo: u3, hi: u4 } };
        \\const Pair = packed struct { a: U, b: U };
        \\export fn start() u16 {
        \\    var pair: Pair = undefined;
        \\    @memset(@as([]u8, @ptrCast(&pair)), 0xd3);
        \\    pair.b.parts.lo = 2;
        \\    return @as(u16, pair.a.raw) * 256 + pair.b.raw;
        \\}
    , "start", 0x5322);
}

test "packed union writes preserve adjacent bits and snapshots across layout edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Local = packed union { signed: i4, raw: u4 };
        \\    const x: Local = .{ .signed = -3 };
        \\    return x.raw;
        \\}
    , "start", 13);
    const prefix = "const U = packed union(i16) { raw: u16, lanes: packed struct { ";
    const body =
        \\ } };
        \\fn read(input: i16) u8 {
        \\    const original: U = @fromBackingInt(input);
        \\    var copy: U = .{ .raw = original.raw };
        \\    copy.lanes.mid = 12;
        \\    if (@backingInt(original) != -291) return 0;
        \\    if (copy == original) return 1;
        \\    if (copy.lanes.mid != 12) return 2;
        \\    if (copy.raw >> 8 != 0xfe) return 3;
        \\    return @truncate(copy.raw);
        \\}
        \\export fn start() u8 { return read(-291); }
    ;
    try tests.checkSource(&s, prefix ++ "lo: u3, mid: i6, hi: u7" ++ body, "start", 0x65);
    try tests.checkSource(&s, prefix ++ "lo: u2, mid: i6, hi: u8" ++ body, "start", 0x31);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "lo: u2, mid: i6, hi: u7" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const U = packed union { raw: u8 };
        \\const V = packed union { raw: u8 };
        \\fn read(v: V) u8 { return v.raw; }
        \\export fn start() u8 { return read(U{ .raw = 5 }); }
    , "start"));
    try testing.expectError(error.NarrowingReturn, s.begin(
        \\const U = packed union(i8) { raw: u8, signed: i8 };
        \\fn read(n: u8) u8 { const x: U = @fromBackingInt(n); return x.raw; }
        \\export fn start() u8 { return read(254); }
    , "start"));
}

test "nested packed defaults and reflected backing types follow member edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const P = packed struct(u16) {
        \\    low: u4 = 7,
        \\    flags: packed union { raw: u8, fields: packed struct { active: bool =
    ;
    const fields =
        \\, rest: u7 = 26 } } = .{ .fields = .{} },
        \\    high: u4 = 10,
        \\    const pair = .{ .val = @as(P, .{}), .bits = @as(@typeInfo(P).@"struct".backing_integer.?,
    ;
    const body =
        \\) };
        \\};
        \\fn read(p: P) u8 {
        \\    if (@backingInt(p) != P.pair.bits) return 0;
        \\    return p.flags.raw;
        \\}
        \\export fn start() u8 { return read(P.pair.val); }
    ;
    try tests.checkSource(&s, prefix ++ "true" ++ fields ++ "0xa357" ++ body, "start", 0x35);
    try tests.checkSource(&s, prefix ++ "true" ++ fields ++ "0xa347" ++ body, "start", 0);
    try tests.checkSource(&s, prefix ++ "false" ++ fields ++ "0xa347" ++ body, "start", 0x34);
}

test "wide packed backing comparisons include both ends of the value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = packed union(i200) { bits: u200, signed: i200 };
        \\fn read(v: U) u8 {
        \\    const n = @backingInt(v);
        \\    if (v.signed != n) return 0;
        \\    if (n == @as(i200, 10)) return 1;
        \\    if (n == @as(i200, @bitCast(@as(u200, (1 << 199) + 11)))) return 2;
        \\    if (n != @as(i200, @bitCast(@as(u200, (1 << 199) + 10)))) return 3;
        \\    return 42;
        \\}
        \\export fn start() u8 { return read(.{ .bits = (1 << 199) + 10 }); }
    , "start", 42);
}

test "local packed literals follow their declaration across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn start() u8 { return bits(); } fn bits() u8 { const S = packed struct { low: u4 = ";
    const body = ", high: u4 = 9 }; const Alias = S; const a: Alias = .{}; return @bitCast(a); }";
    try tests.checkSource(&s, prefix ++ "5" ++ body, "start", 0x95);
    try tests.checkSource(&s, "const pad = 42;" ++ prefix ++ "5" ++ body, "start", 0x95);
    try tests.checkSource(&s, prefix ++ "2" ++ body, "start", 0x92);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const F = packed struct { n: u8 };
        \\fn bits(f: F) u8 { return @bitCast(f); }
        \\export fn start() u8 { const G = packed struct { n: u8 }; return bits(G{ .n = 1 }); }
    , "start"));
}

test "typed packed stores preserve snapshots, field offsets and signedness" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn unpack(raw: u8) u8 {
        \\    const Byte = packed struct { bits: u7, more: bool };
        \\    var b: Byte = undefined;
        \\    b = @bitCast(raw);
        \\    if (!b.more) return 0;
        \\    const first = b.bits;
        \\    b = @bitCast(@as(u8, 126));
        \\    if (b.more) return 1;
        \\    const last: i7 = @bitCast(b.bits);
        \\    return @intCast(@as(i16, first) + last);
        \\}
        \\export fn start() u8 { return unpack(0xe5); }
    , "start", 99);
    try tests.checkSource(&s,
        \\fn unpack(raw: u16) i16 {
        \\    const P = packed struct { low: u6, delta: i6, high: u4 };
        \\    const p: P = @bitCast(raw);
        \\    var copy: P = undefined;
        \\    copy = p;
        \\    return @as(i16, copy.high) + copy.delta;
        \\}
        \\export fn start() u8 { return @intCast(50 + unpack(0xec35)); }
    , "start", 48);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    const P = packed struct { n: u8 };
        \\    var p: P = undefined;
        \\    p = @as(u8, 42);
        \\    return p.n;
        \\}
    , "start"));
    try testing.expectError(error.InvalidBitCast, s.begin(
        \\export fn start() u8 {
        \\    const P = packed struct { n: u7 };
        \\    var p: P = undefined;
        \\    p = @bitCast(@as(u8, 1));
        \\    return p.n;
        \\}
    , "start"));
}

test "selected switch prongs write typed destructure destinations before a hinted return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type, raw: u8) u8 {
        \\    const info = @typeInfo(T).int;
        \\    const bits: u7, var fits: bool = switch (info.signedness) {
        \\        .signed => blk: {
        \\            const sign: i7 = -1;
        \\            break :blk .{ @bitCast(sign), raw > 1 };
        \\        },
        \\        .unsigned => blk: {
        \\            const ok = raw < 128;
        \\            break :blk .{ 0, ok };
        \\        },
        \\    };
        \\    if (raw == 0) fits = false;
        \\    return if (fits) blk: {
        \\        @branchHint(.likely);
        \\        break :blk bits;
        \\    } else 5;
        \\}
        \\export fn start() u8 { return read(i16, 245) + read(u32, 249); }
    , "start", 132);
}

test "packed parameters keep their type through ordinary and inline calls" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\const Flags = packed struct(u8) { mode: Mode = .write, delta: i3 = -2, active: bool = false, high: u2 = 1 };
        \\fn bits(f: Flags) u8 { return @bitCast(f); }
        \\pub inline fn forward(f: Flags) u8 { return bits(f); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u32 {
        \\    const low: u32 = api.forward(.{});
        \\    const high: u32 = api.forward(.{ .high = 2, .active = true, .mode = .both });
        \\    return low + high * 256;
        \\}
        },
        .{ .path = "api.zig", .bytes = source ++ "const Mode = enum(u2) { read, write, both };" },
    };
    try tests.checkFiles(&s, &files, "start", 0xba59);
    files[1].bytes = source ++ "const Mode = enum(u2) { both, read, write };";
    try tests.checkFiles(&s, &files, "start", 0xb85a);
    try tests.checkSource(&s,
        \\const F = packed struct { low: u4 = 5, high: u4 };
        \\fn bits(f: F) u8 { return @bitCast(f); }
        \\export fn start() u8 { const f: F = .{ .high = 9 }; return bits(f); }
    , "start", 0x95);
}

test "runtime packed fields do not sign extend across adjacent flags" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const F = packed struct(u16) { low: u3 = 5, data: i8, active: bool, high: u4 = 2 };
        \\fn bits(f: F) u16 { return @bitCast(f); }
        \\fn pass(n: i8, active: bool) u16 { return bits(.{ .active = active, .data = n }); }
        \\export fn start() u32 {
        \\    const a: u32 = pass(-2, true);
        \\    const b: u32 = pass(3, false);
        \\    return a * 65536 + b;
        \\}
    , "start", 0x2ff5_201d);
}

test "packed arguments reject wrong nominal types and invalid fields" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix =
        \\const F = packed struct { a: bool = false, b: u7 = 0 };
        \\const G = packed struct { a: bool = false, b: u7 = 0 };
        \\fn bits(f: F) u8 { return @bitCast(f); }
        \\export fn start() u8 { return bits(
    ;
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "G{}); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ ".{ .a = 1 }); }", "start"));
    try testing.expectError(error.MissingMember, s.begin(prefix ++ ".{ .c = true }); }", "start"));
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ ".{ .b = 128 }); }", "start"));
}

test "packed literal follows imported defaults, tags and field order across edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const flags = "pub const Flags = packed struct(u8) { mode: Mode = .read, delta: i3 = -2, a: bool = false, b: u2 = 1 };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "export fn start() u8 { return @bitCast(@import(\"flags.zig\").Flags{ .b = 2, .a = true }); }" },
        .{ .path = "flags.zig", .bytes = "const Mode = enum(u2){read,write};" ++ flags },
    };
    try tests.checkFiles(&s, &files, "start", 0b10_1_110_00);
    files[1].bytes = "const Mode = enum(u2){write,read};" ++ flags;
    try tests.checkFiles(&s, &files, "start", 0b10_1_110_01);
    files[1].bytes = "const Mode = enum(u2){write,read}; pub const Flags = packed struct { mode: Mode = .read, a: bool, delta: i3 = 2, b: u2 };";
    try tests.checkFiles(&s, &files, "start", 0b10_010_1_01);
}

test "a packed scalar constant replays its default in the defining file" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source = "pub const Flags = packed struct { low: u3 = base, high: u5 = 7 };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const base = 0; const flags: u8 = @bitCast(@import(\"flags.zig\").Flags{}); export fn start() u8 { return flags; }" },
        .{ .path = "flags.zig", .bytes = source ++ "const base = 2;" },
    };
    try tests.checkFiles(&s, &files, "start", 58);
    files[1].bytes = source ++ "const base = 6;";
    try tests.checkFiles(&s, &files, "start", 62);
    files[1].bytes = source ++ "const base = 6; const unused = false;";
    try tests.checkFiles(&s, &files, "start", 62);
    try testing.expectEqual(1, s.committed.?.reused);
    files[0].bytes = "const flags: u8 = @bitCast(@import(\"flags.zig\").Flags{ .high = 2 }); export fn start() u8 { return flags; }";
    try tests.checkFiles(&s, &files, "start", 22);
}

test "an imported packed field keeps its nominal type when passed from a borrowed record" {
    const root =
        \\const io = @import("io.zig");
        \\const Flags = @import("net.zig").Flags;
        \\fn bits(flags: Flags) u8 { return @as(u8, @intFromBool(flags.low)) * 10 + @intFromBool(flags.high); }
        \\fn read(packet: *const io.Packet) u8 { return bits(packet.flags); }
        \\const Ops = struct { read: *const fn (*const io.Packet) u8 };
        \\export fn start() u8 { const ops = Ops{ .read = read }; _ = ops; return 0; }
    ;
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "io.zig", .bytes = "const net = @import(\"net.zig\"); pub const Packet = struct { prefix: u16, flags: net.Flags };" },
        .{ .path = "net.zig", .bytes = "pub const Flags = packed struct(u8) { low: bool, middle: bool, high: bool, _: u5 = 0 };" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.beginFiles(&files, "start");
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:read", &mem);
    const packet = try mem.alloc(4, 2);
    try mem.store(packet + 2, 1, 0b001);
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    try testing.expectEqual(10, try graph.execute(&.{packet}, &frames, &scratch, .{ .blocks = 16 }, &mem));
    try mem.store(packet + 2, 1, 0b100);
    try testing.expectEqual(1, try graph.execute(&.{packet}, &frames, &scratch, .{ .blocks = 16 }, &mem));
}

test "packed widths count logical bits, independent of ABI padding" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct { a: i3 = -2, b: u14 = 1 };
        \\export fn start() u32 {
        \\    const p = P{};
        \\    const raw: u32 = @as(u17, @bitCast(p));
        \\    return raw + @bitSizeOf(P) + @sizeOf(P) * 100 + @alignOf(P) * 1000;
        \\}
    , "start", 14 + 17 + 400 + 4000);
    const query = "const F = packed struct { mode: Mode, active: bool }; export fn start() usize { return @bitSizeOf(F); }";
    try tests.checkSource(&s, query ++ "const Mode = enum(u2) { a, b };", "start", 3);
    try tests.checkSource(&s, query ++ "const Mode = enum(u5) { a, b };", "start", 6);
}

test "an enum method bitcasts into a sibling packed struct" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Id = enum(u61) {
        \\    zero = 0, _,
        \\    const Split = packed struct(usize) { low: u3, high: Id };
        \\    fn from(n: usize) Id {
        \\        const split: Split = @bitCast(n);
        \\        return split.high;
        \\    }
        \\};
        \\export fn start() usize { return @intFromEnum(Id.from(0x8000_0000_0000_002f)); }
    , "start", 0x1000_0000_0000_0005);
}

test "a nested method bitcasts a byte into its parent's packed type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Wire = struct {
        \\    const Mode = enum(u2) { a, b, c, d };
        \\    const Header = packed struct(u8) { count: u6, mode: Mode };
        \\    const Reader = struct {
        \\        fn read(bytes: []const u8) u8 {
        \\            const h: Header = @bitCast(bytes[0]);
        \\            return @as(u8, h.count) + @intFromEnum(h.mode);
        \\        }
        \\    };
        \\};
        \\export fn start() u8 { return Wire.Reader.read("\xa8"); }
    , "start", 42);
}

test "a packed field resolves its enclosing enum in a nested namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Thread = struct {
        \\    const Id = enum(u62) {
        \\        zero = 0, _,
        \\        const Split = packed struct(usize) { low: u2, high: Id };
        \\        fn from(n: usize) Id {
        \\            const split: Split = @bitCast(n);
        \\            if (split.low != 3) return .zero;
        \\            return split.high;
        \\        }
        \\    };
        \\};
        \\export fn start() usize { return @intFromEnum(Thread.Id.from(0xffff_ffff_ffff_ffff)); }
    , "start", 0x3fff_ffff_ffff_ffff);
}

test "bitcast assignment to a packed record field uses the field width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Flags = packed struct(u8) { shift: bool = false, bits: u7 = 0 };
        \\const Key = struct { code: u32, mods: Flags = .{} };
        \\fn run(mask: u8) u8 {
        \\    var key: Key = .{ .code = 7 };
        \\    key.mods = @bitCast(
    ;
    const tail =
        \\    );
        \\    return @bitCast(key.mods);
        \\}
        \\export fn start() u8 { return run(0) + run(172); }
    ;
    try tests.checkSource(&s, head ++ "mask -| 1" ++ tail, "start", 171);
    try testing.expectError(error.InvalidBitCast, s.begin(head ++ "@as(u16, mask)" ++ tail, "start"));
}

test "factory result borrows a packed slice element at its backing stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct(u32) { data: u32 };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Entry = struct { ptr: *T };
        \\        fn get(items: []T) error{Bad}!Entry { return .{ .ptr = &items[1] }; }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var p: [1][2]P = undefined;
        \\    p[0][0] = .{ .data = 7 };
        \\    p[0][1] = .{ .data = 42 };
        \\    const e = Box(P).get(&p[0]) catch unreachable;
        \\    return e.ptr.data;
        \\}
    , "start", 42);
}

test "generic method takes a captured packed parameter beside anytype" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct(u32) { data: u32 };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        fn read(a: anytype, b: T) u32 { return a + b.data; }
        \\    };
        \\}
        \\export fn start() u32 { return Box(P).read(@as(u32, 3), P{ .data = 39 }); }
    , "start", 42);
}

test "factory callback alias checks packed parameter identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const P = packed struct(u32) { data: u32 };
        \\const Q = packed struct(u32) { data: u32 };
        \\fn get(comptime T: type, comptime C: type) fn (C, T) u32 {
        \\    return struct { fn read(_: C, x:
    ;
    const tail =
        \\) u32 { return x.data; } }.read;
        \\}
        \\fn Box(comptime T: type) type {
        \\    return struct { const read = get(T, @This()); };
        \\}
        \\export fn start() u32 {
        \\    const ctx: Box(P) = .{};
        \\    const p = P{ .data = 42 };
        \\    return ctx.read(p);
        \\}
    ;
    try tests.checkSource(&s, head ++ " T" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " Q" ++ tail, "start"));
}

test "factory constants distinguish packed bit count from storage size" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct(u24) { data: u24 };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const bits = @bitSizeOf(T);
        \\        const count = 64 / @as(comptime_int, @max(1, @sizeOf(T)));
        \\        fn get() usize { return count + bits; }
        \\    };
        \\}
        \\export fn start() usize { return Box(P).get(); }
    , "start", 40);
}

test "factory result retains packed pointer type and mutability" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head =
        \\const P = packed struct(u32) { data: u32 };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Entry = struct { ptr: *T };
        \\        fn get(ptr: *
    ;
    const tail =
        \\P) error{Bad}!Entry { return .{ .ptr = ptr }; }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var p = P{ .data = 42 };
        \\    const e = Box(P).get(&p) catch unreachable;
        \\    return e.ptr.data;
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ tail, "start"));
}

test "selected union payload initializes a packed return" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u16, b: u16 };
        \\const P = packed struct(u32) { tag: enum(u3) { a, b }, data: u29 };
        \\fn wrap(u: U) P {
        \\    return switch (u) {
        \\        .a => |x| .{ .tag = .a, .data = x },
        \\        .b => |x| .{ .tag = .b, .data = x },
        \\    };
        \\}
        \\fn run(x: u16) u32 { return @bitCast(wrap(.{ .b = x })); }
        \\export fn start() u32 { return run(42); }
    , "start", 337);
}

test "reject invalid defaults, fields, enum types and bit widths" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body = "export fn start() u8 { return @bitCast(P{ .a = 1 }); }";
    for ([_]struct { [:0]const u8, anyerror }{
        .{ "const P = packed struct(u8){ a: u8 = 256 };", error.OutOfRange },
        .{ "const P = packed struct(u8){ a: u7 };", error.TypeMismatch },
        .{ "const P = packed struct { a: u7 };", error.InvalidBitCast },
        .{ "const P = packed struct { a: bool, b: u7 = 0 };", error.TypeMismatch },
        .{ "const P = packed struct { a: u4, b: u4 };", error.MissingMember },
        .{ "const P = packed struct { b: u8 = 0 };", error.MissingMember },
        .{ "const E = enum{b,c}; const P = packed struct { a: u7, b: E = .b };", error.UnsupportedDeclaration },
    }) |case| {
        const src = try std.mem.concatWithSentinel(s.gpa, u8, &.{ case[0], body }, 0);
        defer s.gpa.free(src);
        try testing.expectError(case[1], s.begin(src, "start"));
    }
}

test "a loop can replace a packed memory slot before reading its fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Info = packed struct(u8) { n: u7, flag: bool };
        \\fn run(items: []const u8) u8 {
        \\    var info: Info = undefined;
        \\    var sum: u8 = 0;
        \\    for (items) |v| {
        \\        info = .{ .n = @intCast(v), .flag = v != 0 };
        \\        sum += info.n;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 { return run(&.{ 1, 0, 41 }) + run(&.{}); }
    , "start", 42);
}

test "a repeated guard can read a whole packed store across a labeled exit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Info = packed struct(u8) { n: u7, flag: bool };
        \\fn run(wanted: bool, n: u7) u8 {
        \\    var info: Info = undefined;
        \\    init: {
        \\        if (!wanted) break :init;
        \\        info = .{ .n = n, .flag = false };
        \\    }
        \\    if (wanted) return @bitCast(info);
        \\    return 17;
        \\}
        \\export fn start() u8 { return run(false, 42) + run(true, 42); }
    , "start", 59);
}

test "a packed store in a second pass checks the initialized bit only on a read" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Info = packed struct(u8) { n: u7, flag: bool };
        \\fn run(items: []const u8, force: bool) u8 {
        \\    var has_item = false;
        \\    for (items) |n| {
        \\        if (n == 42) has_item = true;
        \\    }
        \\    var info: Info = undefined;
        \\    for (items) |n| {
        \\        if (n == 42) {
        \\            info = .{ .n = @intCast(n), .flag = n != 0 };
        \\        }
        \\    }
        \\    if (has_item or force) return info.n;
        \\    return 17;
        \\}
        \\export fn start() u8 {
        \\    if (run(&.{42, 4}, false) != 42 or run(&.{1, 2}, false) != 17) return 1;
        \\    return run(&.{},
    ;
    try tests.checkSource(&s, source ++ "false); }", "start", 17);
    const invalid = source ++ "true); }";
    try tests.checkSource(&s, invalid, "start", error.ReachedUnreachable);
    const image = try s.compile(invalid, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .signal = .ILL });
}

test "packed stores keep static field diagnostics and proven reads need no branch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const P = packed struct(u16) { lo: u8, hi: u8 = undefined };
        \\export fn start() u16 {
        \\    var n: u8 = 1;
        \\    _ = &n;
        \\    var p: P = undefined;
        \\
    ;
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "if (n > 0) p.lo = n; return p.hi; }", "start"));
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "if (n > 0) p = P{ .lo = n, .hi = 2 }; p = P{ .lo = 1 }; return p.hi; }", "start"));
    try s.begin(prefix ++ "p = P{ .lo = n, .hi = 2 }; return @bitCast(p); }", "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    try testing.expectEqual(1, f.blocks.len);
}

test "a nested field address needs only the undefined packed host's type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Pair = packed struct { lo: u7, hi: u8 };
        \\    const Host = packed struct { pad: u9, pair: Pair };
        \\    const host: Host = undefined;
        \\    return @intFromBool(@TypeOf(&host.pair.hi) == *align(4:16:4) const u8);
        \\}
    , "start", 1);
}

test "a nested packed field resolves sibling aliases and runs its layout check" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Call = struct {
        \\    const Flags = packed struct {
        \\        const Bits = u7;
        \\        x: Bits,
        \\        b: bool,
        \\        comptime { if (@sizeOf(Flags) != expected) @compileError("bad flags"); }
        \\    };
        \\};
        \\const Field = struct { flags: Call.Flags, next: u32 };
        \\fn read(f: *const Field) u8 { return f.flags.x; }
        \\export fn start() u8 { return read(&.{ .flags = .{ .x = 42, .b = false }, .next = 1 }); }
    ;
    try tests.checkSource(&s, "const expected = 1;" ++ source, "start", 42);
    try testing.expectError(error.ComptimeError, s.begin("const expected = 2;" ++ source, "start"));
}

test "a method declares a packed struct naming sibling types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const F = struct {
        \\    pub const Fp = enum(u8) { none = 255, _ };
        \\    pub const Ix = enum(u32) { _ };
        \\    pub const Tr = struct {
        \\        f: Fp,
        \\        i: Ix,
        \\        fn init(h: u64, len: u32) Tr {
        \\            const split: packed struct {
        \\                f: Fp,
        \\                pad: u24,
        \\                i: u32,
        \\            } = @bitCast(h);
        \\            const i: Ix = @fromBackingInt(split.i % len);
        \\            const f: Fp = if (split.f == .none) @fromBackingInt(1) else split.f;
        \\            const t: Tr = .{ .f = f, .i = i };
        \\            return t;
        \\        }
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const a: F.Tr = .init(0x0000_0009_0000_00ff, 7);
        \\    const b: F.Tr = .init(0x0000_0009_0000_0028, 7);
        \\    if (@backingInt(a.f) != 1 or @backingInt(a.i) != 2) return 1;
        \\    return @intCast(@backingInt(b.f) + @backingInt(b.i));
        \\}
    , "start", 42);
}

test "packed union fields keep one identity across declarations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum(u4) { a, b, c };
        \\const Idx = enum(u32) { root, _ };
        \\const Scope = struct {
        \\    const Data = packed union(u32) { ast_node: Idx, tok: u32 };
        \\    data: packed struct(u64) { tag: Tag, x: bool, y: bool, _: u26 = undefined, data: Data },
        \\    loc: u32,
        \\};
        \\fn begin(out: *Scope, tag: Tag, data: Scope.Data, loc: u32) void {
        \\    out.* = .{ .data = .{ .tag = tag, .x = true, .y = false, .data = data }, .loc = loc };
        \\}
        \\fn go(out: *Scope, n: Idx) void { begin(out, .c, .{ .ast_node = n }, 7); }
        \\export fn start() u8 {
        \\    var s: Scope = undefined;
        \\    go(&s, @fromBackingInt(9));
        \\    if (s.data.tag != .c or !s.data.x or s.data.y or @backingInt(s.data.data.ast_node) != 9) return 1;
        \\    begin(&s, .b, .{ .tok = 30 }, 5);
        \\    return @intCast(s.data.data.tok + s.loc + 7);
        \\}
    , "start", 42);
}

test "a packed parameter accepts undefined" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct {
        \\    const Tag = enum(u4) { block, other };
        \\    const Small = packed struct(u16) { a: u4, b: u12 };
        \\    small: Small, tag: Tag, loc: u32,
        \\};
        \\fn begin(tag: S.Tag, small: S.Small, loc: u32) S { return .{ .small = small, .tag = tag, .loc = loc }; }
        \\fn go(b: bool) S { return if (b) begin(.other, undefined, 12) else begin(.block, .{ .a = 1, .b = 2 }, 5); }
        \\export fn start() u8 {
        \\    const x = go(true);
        \\    if (x.tag != .other or x.loc != 12) return 1;
        \\    const y = go(false);
        \\    return @intCast(y.small.a + y.small.b + y.loc + 34);
        \\}
    , "start", 42);
}
