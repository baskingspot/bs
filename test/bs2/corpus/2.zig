pub const case_1200 = .{ struct {
    fn Result(comptime T: type) type {
        return anyerror!T;
    }
    fn get(comptime T: type, k: u32) Result(T) {
        if (k > 9) return error.Big;
        return 7;
    }
    pub fn start() u8 {
        const saved = get(u8, 10);
        return if (saved) |x| x else |e| if (e == error.Big) 42 else 3;
    }
}.start, 42 };

pub const case_1201 = .{ struct {
    var output = [_]u8{ 42, 17 };
    pub fn start() u8 {
        const bytes = make(7) catch return 0;
        _ = make(9) catch return bytes[0];
        return 1;
    }
    fn make(n: u8) ![]u8 {
        var a = [_]u8{ n, 9 };
        return forward(.{a[0..]});
    }
    fn forward(args: anytype) error{Invalid}![]u8 {
        return select(args);
    }
    fn select(args: anytype) error{Invalid}![]u8 {
        if (args[0][0] == args[0][1]) return error.Invalid;
        return pick(args[0]);
    }
    fn pick(bytes: []u8) error{Invalid}![]u8 {
        if (bytes.len == 0) return error.Invalid;
        return &output;
    }
}.start, 42 };

pub const case_1202 = .{ struct {
    fn read(p: anytype) u16 {
        if (@TypeOf(p.?) != [*:5]u16) return 0;
        return p.?[1];
    }
    pub fn probe() u16 {
        var a = [_]u16{ 7, 41, 5 };
        const ptr = @as(?[*:5]u16, @ptrCast(&a));
        return read(ptr);
    }
}.probe, 41 };

pub const case_1203 = .{ struct {
    const F = enum { high, low };
    fn Alpha(comptime f: F) type {
        return packed struct {
            const bits: usize = switch (f) {
                .high => 8,
                .low => 8,
            };
            pub const T = @Int(.unsigned, bits);
            a: T,
        };
    }
    const A = Alpha(.high);
    const P = Alpha(.low);
    fn run(dst: anytype) u8 {
        const T = @typeInfo(@TypeOf(dst)).pointer.child;
        const low = switch (T) {
            P => true,
            else => false,
        };
        const either = switch (T) {
            P, A => true,
            else => false,
        };
        if (!low and either) return 41;
        return 1;
    }
    pub fn start() u8 {
        const x = [_]A{ .{ .a = 40 }, .{ .a = 2 } };
        const y = [_]P{.{ .a = 1 }};
        return run(@as([]const A, &x)) + run(@as([]const P, &y));
    }
}.start, 42 };

pub const case_1204 = .{ struct {
    fn choose(b: bool) u8 {
        const n = if (b) 17 else @as(u8, 42);
        return n;
    }
    pub fn start() u8 {
        return choose(true);
    }
}.start, 17 };

pub const case_1205 = .{ struct {
    const S = struct { a: u8, b: type };
    fn read(v: anytype) u8 {
        return v.a;
    }
    pub fn start() u8 {
        var n: u8 = 3;
        _ = &n;
        return read(S{ .b = u8, .a = 7 });
    }
}.start, 7 };

pub const case_1206 = .{ struct {
    fn f(a: ?[]const u8, b: ?[]const u8) u8 {
        const x, const y = blk: {
            const left = a;
            const right = b;
            break :blk .{ left, right };
        };
        if (x != null) return 1;
        const r = y orelse return 2;
        return r[0];
    }
    pub fn start() u8 {
        return f(null, "*");
    }
}.start, 42 };

pub const case_1207 = .{ struct {
    const Pair = struct { a: u8, b: u8 };
    fn make(n: u8) !Pair {
        return switch (n) {
            1 => .{ .a = n, .b = 16 },
            2 => .{ .a = n, .b = 23 },
            else => error.Bad,
        };
    }
    fn read(n: u8) u8 {
        const p = make(n) catch |e| return if (e == error.Bad) 25 else 0;
        return p.a + p.b;
    }
    pub fn start() u8 {
        return read(1) + read(3);
    }
}.start, 42 };

pub const case_1208 = .{ struct {
    const Kind = enum(u8) { a = 3, b = 7 };
    fn matches(x: u8, n: u8) bool {
        return x == n;
    }
    fn miss(x: u8, count: *u8) error{Bad}!void {
        count.* += 1;
        if (x == 4) return error.Bad;
    }
    fn parse(x: u8, count: *u8) error{Bad}!u8 {
        const kind: Kind = pick: {
            if (matches(x, 1)) break :pick .a;
            if (matches(x, 2)) break :pick .b;
            try miss(x, count);
            return 11;
        };
        return @backingInt(kind);
    }
    pub fn start() u8 {
        var count: u8 = 0;
        if ((parse(1, &count) catch 0) != 3 or (parse(2, &count) catch 0) != 7) return 1;
        if ((parse(3, &count) catch 0) != 11 or (parse(4, &count) catch 0) != 0) return 2;
        return count + 40;
    }
}.start, 42 };

pub const case_1209 = .{ struct {
    const Pool = struct { bias: u8 };
    const Drop = *const fn (Pool, u8) u8;
    const Waiter = struct { id: u8, drop: ?Drop = null };
    fn put(w: *Waiter, id: u8, drop: ?Drop) void {
        w.* = .{ .id = id, .drop = drop };
    }
    fn add(p: Pool, n: u8) u8 {
        return p.bias + n;
    }
    fn run(w: *const Waiter) u8 {
        return if (w.drop) |f| f(.{ .bias = 30 }, w.id) else w.id;
    }
    pub fn start() u8 {
        var w: Waiter = undefined;
        put(&w, 5, null);
        if (w.drop != null) return 1;
        const plain = run(&w);
        put(&w, 7, add);
        return plain + run(&w);
    }
}.start, 42 };

pub const case_1210 = .{ struct {
    const Status = enum { disabled, allowed, expected };
    const Options = struct { resolve: ?bool = null };
    const Provider = union(enum) { bool: bool, options: Options };
    fn check(symbol: ?Provider) u32 {
        const a: Status, const b: Status = if (symbol) |sym| switch (sym) {
            .bool => |v| .{
                if (v) .expected else .disabled,
                .disabled,
            },
            .options => |options| .{
                .expected,
                if (options.resolve orelse false) .expected else .disabled,
            },
        } else .{ .disabled, .disabled };
        return @as(u32, @backingInt(a)) * 10 + @backingInt(b);
    }
    pub fn start() u8 {
        if (check(null) != 0) return 1;
        if (check(.{ .bool = true }) != 20) return 2;
        if (check(.{ .bool = false }) != 0) return 3;
        if (check(.{ .options = .{} }) != 20) return 4;
        if (check(.{ .options = .{ .resolve = true } }) != 22) return 5;
        return 42;
    }
}.start, 42 };

pub const case_1211 = .{ struct {
    noinline fn add(comptime T: type, x: T, y: T) T {
        return x +% y;
    }
    noinline fn sub(comptime T: type, x: T, y: T) T {
        return x -% y;
    }
    fn same(x: anytype, y: @TypeOf(x)) bool {
        return x == y;
    }
    fn check(comptime T: type, x: T, y: T, z: T) u8 {
        const sum = add(T, x, z);
        const diff = sub(T, y, z);
        if (!same(sum, -3138550867693340381917894711603833208051177722232017256442) or !same(diff, 3138550867693340381917894711603833208051177722232017256441)) return 1;
        if ((comptime add(T, 3138550867693340381917894711513689165368281410409508542582, 90144042682896311822508713872)) != -3138550867693340381917894711603833208051177722232017256442) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(i192, 3138550867693340381917894711513689165368281410409508542582, -3138550867693340381917894711513689165368281410409508542583, 90144042682896311822508713872);
    }
}.start, 42 };

pub const case_1212 = .{ struct {
    fn make(comptime T: type) *const fn (u8) u8 {
        const S = struct {
            fn get(x: u8) u8 {
                return x + @sizeOf(T);
            }
        };
        return S.get;
    }
    pub fn start() u8 {
        const a = make(u16);
        const b = make(u64);
        return a(1) * 10 + b(4);
    }
}.start, 42 };

pub const case_1213 = .{ struct {
    const U = union(enum) { none, data: [3]u8, owned: []u8 };
    fn next(n: u8) error{Bad}!U {
        if (n == 0) return error.Bad;
        if (n == 1) return .{ .none = {} };
        return .{ .data = [3]u8{ 13, n, 27 } };
    }
    pub fn start() u8 {
        const a = next(1) catch return 1;
        _ = a.none;
        const b = next(2) catch return 2;
        return b.data[0] + 2 * b.data[1] + b.data[2];
    }
}.start, 44 };

pub const case_1214 = .{ struct {
    const Item = struct { id: u32 };
    fn next(n: *u32) error{ Bad, Other }!?Item {
        n.* += 1;
        if (n.* == 2) return error.Other;
        if (n.* == 3) return null;
        return .{ .id = 15 };
    }
    fn run(seed: u32) u32 {
        var n = seed;
        var failure: ?anyerror = null;
        var sum: u32 = 0;
        while (next(&n) catch |err| done: {
            failure = err;
            break :done null;
        }) |item| {
            sum += item.id;
        }
        if (failure) |err| {
            if (err != error.Other) return 0;
            sum += 22;
        }
        return sum + n;
    }
    pub fn start() u32 {
        return run(0) + run(2);
    }
}.start, 42 };

pub const case_1215 = .{ struct {
    const Size = union(enum) { one, named: []const u8 };
    const Item = struct { size: Size };
    fn set(items: []Item) void {
        for (items) |*item| {
            item.size = .{ .named = "abc" };
        }
    }
    pub fn start() u8 {
        var items: [2]Item = undefined;
        set(&items);
        return @intCast(36 + items[0].size.named.len + items[1].size.named.len);
    }
}.start, 42 };

pub const case_1216 = .{ struct {
    const Options = struct { bits: comptime_int };
    fn Packet(comptime opts: Options) type {
        return struct {
            const Word = @Int(.unsigned, opts.bits);
            fn read(comptime value: Word) u8 {
                return @truncate(value);
            }
        };
    }
    const P = Packet(.{ .bits = 16 });
    const Q = Packet(.{ .bits = 160 });
    pub fn start() u8 {
        if (Q.read(0x8000000000000000000000000000000000000007) != 7) return 1;
        return P.read(298);
    }
}.start, 42 };

pub const case_1217 = .{ struct {
    const P = *const fn (*anyopaque) callconv(.c) void;
    const address = bits() & ~@as(usize, 15);
    const callback = @as(P, @ptrFromInt(address));
    fn read(p: P) usize {
        return @intFromPtr(p);
    }
    pub fn start() usize {
        return read(callback);
    }
    fn bits() usize {
        return 87;
    }
}.start, 80 };

pub const case_1218 = .{ struct {
    fn Sample(comptime n: u8) type {
        return struct {
            const Self = @This();
            f: u64,
            e: i32,
            fn init(x: u64) Self {
                return .{ .f = x, .e = n };
            }
            fn eql(self: Self, other: Self) bool {
                return self.f == other.f and self.e == other.e;
            }
        };
    }
    pub fn start() u8 {
        const x = Sample(1).init(9);
        if (!x.eql(Other.init(9))) return 1;
        if (x.eql(Other.init(8))) return 2;
        return 42;
    }
    const Other = Sample(1);
}.start, 42 };

pub const case_1219 = .{ struct {
    fn pick(b: bool) u8 {
        const x = if (b) null;
        return if (x == null) 1 else 3;
    }
    pub fn start() u8 {
        return pick(true) + pick(false);
    }
}.start, 4 };

pub const case_1220 = .{ struct {
    const List = struct { items: []u8, capacity: usize };
    const Pen = struct { list: List };
    const Other = struct { list: List };
    const Options = struct { pen: ?Pen };
    fn read(p: Pen, yes: bool) u8 {
        const opts = Options{ .pen = if (yes) p else null };
        const pen = opts.pen orelse return 5;
        pen.list.items[1] += 2;
        return pen.list.items[1];
    }
    pub fn start() u8 {
        var data = [_]u8{ 3, 35 };
        return read(.{ .list = .{ .items = &data, .capacity = 2 } }, true) +
            read(.{ .list = .{ .items = &data, .capacity = 2 } }, false);
    }
}.start, 42 };

pub const case_1221 = .{ struct {
    fn find(n: u8, count: *u8) u8 {
        defer count.* += 10;
        var i = n;
        while (i != 0) {
            defer i -= 1;
            switch (i) {
                else => continue,
                2 => return 7,
            }
        } else return 0;
    }
    pub fn start() u8 {
        var count: u8 = 0;
        const a = find(1, &count);
        const b = find(3, &count);
        return a + b + count;
    }
}.start, 27 };

pub const case_1222 = .{ struct {
    fn ArgsTuple(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var fields: [params.len]type = undefined;
        inline for (params, 0..) |arg, i| fields[i] = arg.?;
        return @Tuple(&fields);
    }
    pub fn run(comptime f: anytype, args: ArgsTuple(@TypeOf(f))) u8 {
        const Args = @TypeOf(args);
        const Handler = struct {
            fn invoke(ctx: *const anyopaque) u8 {
                const ptr: *const Args = @ptrCast(@alignCast(ctx));
                return @call(.auto, f, ptr.*);
            }
        };
        return Handler.invoke(&args);
    }
    const Kind = enum(u8) { first = 7, last = 31 };
    const Item = struct { n: u8 };
    const Index = enum(u8) { none = 255, _ };
    fn read(item: *Item, n: usize, kind: Kind, index: Index) u8 {
        return item.n + @as(u8, @intCast(n)) + @backingInt(kind) + @backingInt(index);
    }
    pub fn start() u8 {
        var item = Item{ .n = 2 };
        return run(read, .{ &item, 5, .last, @as(Index, @fromBackingInt(4)) });
    }
}.start, 42 };

pub const case_1223 = .{ struct {
    const Event = union(enum) { ready, data: usize };
    const Queue = struct {
        closed: ?anyerror,
        fn pop(self: *Queue) !Event {
            if (self.closed) |err| return err;
            return .ready;
        }
    };
    pub fn start() u8 {
        var q = Queue{ .closed = null };
        const event = q.pop() catch return 1;
        if (event != .ready) return 2;
        q.closed = error.Closed;
        _ = q.pop() catch return 42;
        return 4;
    }
}.start, 42 };

pub const case_1224 = .{ struct {
    const Raw = extern struct { n: u32, tag: u32, present: u32 };
    const State = struct { lookup: ?union(enum) { a: u32, b: u32 } };
    fn read(s: *const State, words: *Raw) u32 {
        if (s.lookup == null) return 3;
        const saved = s.lookup.?;
        words.n = 91;
        return switch (saved) {
            .a => |x| x,
            .b => |x| x + 7,
        };
    }
    pub fn start() u32 {
        var data = Raw{ .n = 11, .tag = 0, .present = 1 };
        const a = read(@ptrCast(&data), &data);
        data.n = 21;
        data.tag = 1;
        const b = read(@ptrCast(&data), &data);
        data.present = 0;
        return a + b + read(@ptrCast(&data), &data);
    }
}.start, 42 };

pub const case_1225 = .{ struct {
    pub fn start() u8 {
        var value: ?[3]u8 = null;
        value = undefined;
        value.? = @splat(42);
        return value.?[2];
    }
}.start, 42 };

pub const case_1226 = .{ struct {
    fn Settings(comptime T: type) type {
        return struct { seed: T, flip: bool, mask: T };
    }
    fn Make(comptime T: type, comptime config: Settings(T)) type {
        return struct {
            fn compute(x: T) T {
                if (config.flip) return (x + config.seed) ^ config.mask;
                return x + config.seed;
            }
        };
    }
    const A = Make(u8, .{ .seed = 9, .flip = true, .mask = 3 });
    pub fn start() u8 {
        return A.compute(4) + B.compute(4);
    }
    const B = Make(u8, .{ .mask = 3, .flip = false, .seed = 9 });
}.start, 27 };

pub const case_1227 = .{ struct {
    const B = union(enum) { big: u16, small: u8 };
    const A = union(enum) { other: u8, inner: B };
    noinline fn pick(i: usize) u8 {
        var items = [_]A{ .{ .other = 11 }, A{ .inner = B{ .small = 29 } } };
        switch (items[i]) {
            .inner => |b| {
                items[i] = A{ .other = 2 };
                return b.small + items[i].other;
            },
            .other => |n| return n,
        }
    }
    pub fn start() u8 {
        return pick(0) + pick(1);
    }
}.start, 42 };

pub const case_1228 = .{ struct {
    fn Words(comptime T: type, comptime n: usize) type {
        return extern struct {
            const Self = @This();
            items: [n]T,
            pub const filled: Self = .{ .items = @splat(7) };
        };
    }
    fn read(comptime W: type) u8 {
        var w = W.filled;
        _ = &w;
        return w.items[1];
    }
    pub fn start() u8 {
        return read(Words(u8, 2));
    }
}.start, 7 };

pub const case_1229 = .{ struct {
    const Index = enum { first, last };
    fn fill(out: anytype, n: u8) void {
        if (@TypeOf(out.*) == Index) unreachable;
        const info = @typeInfo(@TypeOf(out.*)).@"union";
        if (info.tag_type != null) unreachable;
        out.* = @unionInit(@TypeOf(out.*), info.field_names[1], undefined);
        out.small = n;
    }
    fn forward(comptime T: type, out: *T, n: u8) void {
        fill(out, n);
    }
    fn make(comptime T: type, n: u8) error{Empty}!T {
        if (n == 0) return error.Empty;
        var result: T = undefined;
        forward(T, &result, n);
        return result;
    }
    pub fn start() u8 {
        const U = union { wide: u32, small: u8 };
        const value = make(U, 42) catch return 1;
        const empty = make(U, 0) catch return value.small;
        return empty.small;
    }
}.start, 42 };

pub const case_1230 = .{ struct {
    const Pos = struct { s: []const u8 = "k", n: u32 = 2 };
    const Info = struct { name: []const u8, pos: Pos = .{} };
    const P = struct { id: ?i32 = null, info: ?Info = null, need: u32 };
    fn fill(comptime T: type, r: *T, seen: *const [@typeInfo(T).@"struct".field_names.len]bool) error{Missing}!void {
        inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types, @typeInfo(T).@"struct".field_attrs, 0..) |name, F, attrs, i| {
            if (!seen[i]) {
                if (attrs.defaultValue(F)) |default| {
                    @field(r, name) = default;
                } else return error.Missing;
            }
        }
    }
    fn run(last: bool) u32 {
        var p: P = undefined;
        p.need = 7;
        fill(P, &p, &.{ false, false, last }) catch return 100;
        if (p.id != null or p.info != null) return 1;
        return p.need + 35;
    }
    pub fn start() u32 {
        return if (run(false) == 100) run(true) else 0;
    }
}.start, 42 };

pub const case_1231 = .{ struct {
    const Pair = struct { a: i32, b: i32 };
    const pair = Pair{ .a = 9, .b = 31 };
    comptime {
        const member = &pair.b;
        const parent: *const Pair = @fieldParentPtr("b", member);
        if (parent.a != 9) @compileError("wrong owner");
    }
    pub fn start() u8 {
        return 7;
    }
}.start, 7 };

pub const case_1232 = .{ struct {
    const Config = struct {
        const Mode = enum(u8) { cold, warm, hot };
        const mode: Mode = switch (@import("builtin").target.cpu.arch) {
            .x86_64 => .hot,
            else => @compileError("inactive"),
        };
        fn read() u8 {
            return @backingInt(mode);
        }
    };
    pub fn start() u8 {
        return Config.read();
    }
}.start, 2 };

pub const case_1233 = .{ struct {
    const View = struct {
        items: []const u8,
        fn set(v: *View, bytes: []const u8) error{Empty}!void {
            if (bytes.len == 0) return error.Empty;
            v.items = bytes;
        }
    };
    pub fn start() u8 {
        return read("!")[0];
    }
    fn read(input: []const u8) []const u8 {
        var buf = [_]u8{42};
        for (0..2) |_| {
            var v = View{ .items = input };
            for (0..2) |i| {
                if (v.items[0] == 42) return "*";
                if (i == 0) v.set(&buf) catch return input;
            }
        }
        return input;
    }
}.start, 42 };

pub const case_1234 = .{ struct {
    const Row = struct { n: u32 };
    fn wrap(comptime T: type, v: T) struct { data: T, end: usize } {
        return .{ .data = v, .end = 2 };
    }
    pub fn start() usize {
        const r = wrap(Row, .{ .n = 40 });
        return r.data.n + r.end;
    }
}.start, 42 };

pub const case_1235 = .{ struct {
    const A = struct {
        const Kind = @This();
        n: u8 = 8,
        fn get() u8 {
            const a = Kind{};
            return a.n;
        }
    };
    const B = struct {
        const Kind = @This();
        m: u8 = 37,
        fn get() u8 {
            const b = Kind{};
            return b.m;
        }
    };
    pub fn run() u8 {
        return B.get() - A.get();
    }
}.run, 29 };

pub const case_1236 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            flags: packed struct(u8) { n: u5, kind: enum(u3) { a, b } } = .{ .n = 10, .kind = .b },
            bits: packed union { n: u16, x: f16 } = .{ .x = 1.5 },
        };
        const s: S = .{};
        if (@as(u16, @bitCast(s.bits)) != 0x3e00) return 0;
        return @bitCast(s.flags);
    }
}.start, 42 };

pub const case_1237 = .{ struct {
    const Sample = struct { levels: ?[2]f32 };
    fn check(p: *const Sample, i: usize) u8 {
        if (p.levels) |v| return if (v[i] == 2.5) 9 else 1;
        return 3;
    }
    pub fn start() u8 {
        if (check(&.{ .levels = null }, 2) != 3) return 0;
        return check(&.{ .levels = .{ 1.0, 2.5 } }, 1);
    }
}.start, 9 };

pub const case_1238 = .{ struct {
    const Cell = struct { n: u8, next: *@This(), prev: *const @This() };
    pub const handle: *Cell = &a;
    pub fn start() u8 {
        const p = handle;
        p.next.n = 25;
        return handle.n + p.next.n;
    }
    var a: Cell = .{ .prev = &a, .n = 17, .next = &b };
    var b: Cell = .{ .n = 9, .prev = &b, .next = &a };
}.start, 42 };

pub const case_1239 = .{ struct {
    const Side = enum { left, right };
    const Size = union(enum) { none, count: usize };
    const Item = struct { text: []const u8, side: Side, size: Size, fill: u8 };
    const Options = struct { side: Side, count: ?usize };
    fn make(comptime text: []const u8) Item {
        return .{ .text = text, .side = .right, .size = .{ .count = 9 }, .fill = 7 };
    }
    fn read(comptime text: []const u8, comptime fill: u8, options: Options) u8 {
        if (options.side != .right or options.count != 9) return 1;
        if (text.len == 0) return 11;
        return text[0] + fill;
    }
    fn run(comptime input: []const u8) u8 {
        const item = comptime make(input);
        const count = switch (item.size) {
            .none => null,
            .count => |n| n,
        };
        return read(item.text, item.fill, .{ .side = item.side, .count = count });
    }
    pub fn start() u8 {
        return run("");
    }
}.start, 11 };

pub const case_1240 = .{ struct {
    fn change(buf: []u8) u8 {
        buf[15] = 0;
        return 2;
    }
    noinline fn read(v: @Vector(16, u8), x: u8) u8 {
        return v[0] + v[15] + x;
    }
    fn run(buf: []u8) u8 {
        return read(@as(@Vector(16, u8), buf[0..16].*), change(buf));
    }
    pub fn main() u8 {
        var buf: [16]u8 = @splat(9);
        buf[15] = 31;
        return run(&buf);
    }
}.main, 42 };

pub const case_1241 = .{ struct {
    const Rec = struct { n: u32 };
    const Item = union(enum) { a: *Rec, b: u32 };
    fn bump(p: *Rec) void {
        p.n += 1;
    }
    fn visit(item: Item) void {
        switch (item) {
            .a => |p| bump(p),
            .b => {},
        }
    }
    pub fn start() u8 {
        var n: Rec = .{ .n = 41 };
        visit(.{ .a = &n });
        return @intCast(n.n);
    }
}.start, 42 };

pub const case_1242 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            fn find() ?*T {
                return @ptrFromInt(42);
            }
            fn addr(p: *const T) usize {
                return @intFromPtr(p);
            }
            fn write(p: *T) void {
                p.* = 17;
            }
        };
    }
    pub fn start() u8 {
        var n: u8 = 1;
        const p: *u8 = &n;
        Table(u8).write(p);
        return n;
    }
}.start, 17 };

pub const case_1243 = .{ struct {
    fn read(args: anytype) u8 {
        return args.@"1"[1];
    }
    pub fn start() u8 {
        return comptime read(.{ true, "hi" });
    }
}.start, 105 };

pub const case_1244 = .{ struct {
    const Handle = struct { ptr: *anyopaque, tag: usize };
    const View = struct { bytes: []u8 };
    const Stack = struct { h: Handle, len: u8 };
    const Stream = struct { view: *View, left: Stack, right: Stack };
    fn left(h: Handle) Stack {
        return Stack{ .h = h, .len = 1 };
    }
    fn stream(h: Handle, v: *View) Stream {
        return .{ .view = v, .left = left(h), .right = right(h) };
    }
    fn run(h: Handle) u8 {
        var bytes = [_]u8{ 7, 42 };
        var view = View{ .bytes = &bytes };
        const s = stream(h, &view);
        return s.view.bytes[s.left.h.tag] + s.right.len;
    }
    pub fn start() u8 {
        var dst: u8 = 0;
        return run(.{ .ptr = &dst, .tag = 1 }) + dst;
    }
    fn right(h: Handle) Stack {
        const p: *u8 = @ptrCast(h.ptr);
        p.* = 2;
        return Stack{ .h = h, .len = 1 };
    }
}.start, 45 };

pub const case_1245 = .{ struct {
    fn read(n: u8) error{ Missing, Denied }![:0]const u8 {
        if (n == 0) return error.Missing;
        if (n == 1) return error.Denied;
        return "*";
    }
    fn run(n: u8) error{Bad}!?struct { []const u8, u8 } {
        var saved: u8 = 1;
        if (n == 3) return null else blk: {
            const src = read(n) catch |err| {
                switch (err) {
                    error.Missing => {},
                    else => saved = 2,
                }
                break :blk;
            };
            return .{ src, 7 };
        }
        return .{ "x", saved };
    }
    fn check(n: u8) u8 {
        const pair = (run(n) catch unreachable) orelse return 4;
        return pair[1];
    }
    pub fn start() u8 {
        return check(0) + check(1) * 2 + check(2) * 3 + check(3) * 4;
    }
}.start, 42 };

pub const case_1246 = .{ struct {
    const Tag = enum { plain, quoted, bad };
    fn run(tag: Tag, src: []const u8) u8 {
        const name = blk: {
            if (src.len == 0) return 0;
            switch (tag) {
                .plain => break :blk src[1..],
                .quoted => {
                    const raw = src;
                    break :blk raw[1 .. raw.len - 1];
                },
                else => unreachable,
            }
        };
        return @intCast(name.len + name[0]);
    }
    pub fn start() u8 {
        return run(.plain, "x\x12y") + run(.quoted, "x\x15z");
    }
}.start, 42 };

pub const case_1247 = .{ struct {
    const Node = struct {
        const Index = enum(u32) { a = 9, b = 42, _ };
    };
    fn view(comptime n: usize, buffer: *[n]Node.Index, src: [n]Node.Index) []const Node.Index {
        buffer[0] = src[0];
        return buffer[0..];
    }
    const Result = struct { data: []const Node.Index };
    fn wrap(r: Result) Result {
        return r;
    }
    fn run(buf: *[1]Node.Index) Result {
        const a = view(1, buf, .{.b});
        return wrap(.{ .data = a });
    }
    pub fn start() u32 {
        var buf: [1]Node.Index = undefined;
        return @backingInt(run(&buf).data[0]);
    }
}.start, 42 };

pub const case_1248 = .{ struct {
    const State = struct { n: u8 };
    fn run(T: type, state: *T, flip: bool) u8 {
        const Joiner = struct {
            ptr: *T,
            call: *const fn (*const @This()) u8,
            fn one(self: *const @This()) u8 {
                return self.ptr.n + 1;
            }
            fn two(self: *const @This()) u8 {
                return self.ptr.n + 3;
            }
        };
        const j: Joiner = if (flip) .{ .ptr = state, .call = Joiner.one } else .{ .ptr = state, .call = Joiner.two };
        return j.call(&j);
    }
    pub fn start() u8 {
        var s: State = .{ .n = 19 };
        return run(State, &s, true) + run(State, &s, false);
    }
}.start, 42 };

pub const case_1249 = .{ struct {
    fn G(comptime T: type) type {
        return union(enum) { a: T, b };
    }
    fn value(comptime T: type, x: G(T)) T {
        return switch (x) {
            .a => |n| n,
            .b => 1,
        };
    }
    fn view(comptime T: type, p: *const G(T)) T {
        return switch (p.*) {
            .a => |n| n,
            .b => 1,
        };
    }
    pub fn start() u8 {
        const n = value(u16, .{ .a = 300 }) + view(u16, &.{ .a = 400 });
        return @as(u8, @intCast(n / 100)) * 10 + value(u8, .{ .a = 4 }) + view(u8, &.b);
    }
}.start, 75 };

pub const case_1250 = .{ struct {
    const E = error{Short};
    const Version = struct { major: usize, rest: []const u8 };
    fn parse(text: []const u8) !Version {
        if (text.len < 2) return error.Short;
        return .{ .major = text[0], .rest = text[1..] };
    }
    fn decode(text: []const u8) E!Version {
        return try parse(text);
    }
    fn forward(text: []const u8) error{Short}!Version {
        return decode(text);
    }
    fn probe(text: []u8) usize {
        const v = forward(text) catch return 11;
        text[1] = 37;
        return v.major + v.rest[0] + v.rest.len;
    }
    pub fn main() usize {
        var a = [_]u8{ 5, 7, 9 };
        return probe(&a) + probe(a[2..]);
    }
}.main, 55 };

pub const case_1251 = .{ struct {
    noinline fn add(comptime T: type, x: T, y: T) T {
        return x +% y;
    }
    noinline fn sub(comptime T: type, x: T, y: T) T {
        return x -% y;
    }
    fn same(x: anytype, y: @TypeOf(x)) bool {
        return x == y;
    }
    fn check(comptime T: type, x: T, y: T, z: T) u8 {
        const sum = add(T, x, z);
        const diff = sub(T, y, z);
        if (!same(sum, 6) or !same(diff, 730750818665451459101842416358141509827966271481)) return 1;
        if ((comptime add(T, 730750818665451459011698373675245198005457557622, 90144042682896311822508713872)) != 6) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u159, 730750818665451459011698373675245198005457557622, 90144042682896311822508713865, 90144042682896311822508713872);
    }
}.start, 42 };

pub const case_1252 = .{ struct {
    fn probe(comptime init: anytype) u8 {
        const V = @TypeOf(init);
        const Elem = @typeInfo(V).vector.child;
        const src: [2]Elem = .{ init[1], init[0] };
        var dst: [2]Elem = undefined;
        dst = src;
        var v: V = undefined;
        v = init;
        inline for (0..@typeInfo(V).vector.len) |i| {
            const p = &v[i];
            v[i] = dst[i];
            dst[i] = 0;
            if (p.* == init[i] or p.* != src[i]) return 1;
        }
        return 42;
    }
    pub fn start() u8 {
        return probe(@Vector(2, u128){ 0x80000000000000000000000000000005, 5 });
    }
}.start, 42 };

pub const case_1253 = .{ struct {
    const target = @import("builtin").target.cpu;
    const Cpu = @import("std").Target.Cpu;
    const selected = target;
    const n: comptime_int = line(selected, 7);
    fn line(cpu: Cpu, bias: u16) u16 {
        const copy = cpu;
        return switch (copy.arch) {
            .x86_64, .x86 => if (copy.has(.x86, .sse4_2)) 100 + bias else 30 + bias,
            else => 2,
        };
    }
    pub fn answer() u8 {
        return n;
    }
    pub fn run() u16 {
        const alias = selected;
        return line(alias, 9);
    }
}.run, 39 };

pub const case_1254 = .{ struct {
    fn load(p: anytype) u8 {
        const T = @TypeOf(p);
        if (!@typeInfo(T).pointer.attrs.@"const") return 1;
        if (@typeInfo(@typeInfo(T).pointer.child) != .@"enum") return 2;
        return @backingInt(p.*);
    }
    fn read(args: anytype) u8 {
        return load(args[0]);
    }
    pub fn start() u8 {
        const E = enum(u8) { first, second = 42 };
        const value = E.second;
        return read(.{&value});
    }
}.start, 42 };

pub const case_1255 = .{ struct {
    noinline fn relay(n: u8) anyerror!void {
        try run(n);
    }
    noinline fn run(n: u8) anyerror!void {
        if (n == 1) return error.Zebra;
        if (n == 2) return error.Alpha;
    }
    const Callback = *const fn (u8) anyerror!void;
    inline fn enter(cb: Callback, n: u8) anyerror!void {
        const result = cb(n);
        result catch |err| return err;
    }
    fn invoke(cb: Callback, n: u8) u8 {
        enter(cb, n) catch |err| {
            if (err == error.Alpha) return 3;
            if (err == error.Zebra) return 1;
            return 0;
        };
        return 2;
    }
    fn direct(n: u8) u8 {
        const saved = run(n);
        saved catch |err| return if (err == error.Zebra) 10 else 30;
        return 0;
    }
    pub fn start() u8 {
        run(0) catch return 99;
        return direct(1) + invoke(run, 2) + invoke(relay, 1) + invoke(run, 0);
    }
}.start, 16 };

pub const case_1256 = .{ struct {
    const Config = struct {
        const Mode = enum(u8) { warm, hot, cold };
        const mode: Mode = switch (@import("builtin").target.cpu.arch) {
            .x86_64 => .warm,
            else => @compileError("inactive"),
        };
        fn read() u8 {
            return @backingInt(mode);
        }
    };
    pub fn start() u8 {
        return Config.read();
    }
}.start, 0 };

pub const case_1257 = .{ struct {
    const small = 0.002;
    const other = 0.000001;
    inline fn eps(comptime T: type) T {
        return switch (T) {
            f16 => @as(f16, small),
            f80, f128 => @as(T, other),
            else => @compileError("unsupported type"),
        };
    }
    pub fn start() u8 {
        if (eps(f80) != @as(f80, other)) return 1;
        if (eps(f128) != @as(f128, other)) return 2;
        if (eps(f16) != @as(f16, small)) return 3;
        return 42;
    }
}.start, 42 };

pub const case_1258 = .{ struct {
    const E = enum(u8) { a = 90, b = 3, c = 47, d = 1 };
    fn pick(x: E) u8 {
        switch (x) {
            .b, .d => {},
            inline else => |v| comptime if (@backingInt(v) < 47) @compileError("unexpected"),
        }
        return switch (x) {
            inline .b, .d => |v| @backingInt(v) + 10,
            inline else => |v| @backingInt(v),
        };
    }
    fn gap(x: i3) i8 {
        return switch (x) {
            -3...-1, 1...2 => 7,
            inline else => |v| v,
        };
    }
    pub fn answer() u8 {
        if (pick(.a) != 90 or pick(.b) != 13 or pick(.c) != 47 or pick(.d) != 11) return 1;
        if (gap(-4) != -4 or gap(-3) != 7 or gap(0) != 0 or gap(3) != 3) return 2;
        return 42;
    }
}.answer, 42 };

pub const case_1259 = .{ struct {
    fn poll(n: u8) error{Done}!void {
        if (n == 2) return error.Done;
    }
    fn count(stop: u8) u8 {
        var n: u8 = 0;
        while (poll(n)) |_| {
            n += 1;
            if (n == stop) break;
        } else |_| {
            n += 39;
        }
        return n;
    }
    pub fn start() u8 {
        return count(1) + count(3);
    }
}.start, 42 };

pub const case_1260 = .{ struct {
    const R = struct {
        n: u8,
        fn init(n: u8) R {
            return .{ .n = n };
        }
    };
    threadlocal var r: R = if (true) .init(41) else @compileError("wrong arm");
    pub fn start() u8 {
        r.n += 1;
        return r.n;
    }
}.start, 42 };

pub const case_1261 = .{ struct {
    const F = enum { a, b };
    const U = union(F) { a: u8, b: u8 };
    fn Reader(comptime f: F) type {
        return struct {
            pub fn get(other: U) u8 {
                return switch (other) {
                    f => |v| v,
                    else => 0,
                };
            }
        };
    }
    pub fn start() u8 {
        return Reader(.b).get(.{ .b = 42 }) + Reader(.a).get(.{ .b = 1 });
    }
}.start, 42 };

pub const case_1262 = .{ struct {
    pub fn main() u16 {
        const Pair = struct { x: u16, y: u8 };
        const S = struct {
            fn sum(pair: Pair) u16 {
                const a: [3]Pair = @splat(pair);
                var total: u16 = 0;
                for (a) |v| total += v.x + v.y;
                return total;
            }
        };
        if (comptime S.sum(.{ .x = 401, .y = 2 }) != 1209) return 1;
        return S.sum(.{ .x = 23, .y = 4 });
    }
}.main, 81 };

pub const case_1263 = .{ struct {
    fn tick(p: *u8, n: u8) void {
        p.* += n;
    }
    fn pick(p: *u8, n: u8) error{Bad}!u8 {
        return switch (n) {
            0 => n,
            1 => {
                tick(p, 3);
                return 9;
            },
            else => {
                tick(p, 11);
                return error.Bad;
            },
        };
    }
    pub fn start() u8 {
        var count: u8 = 0;
        if ((pick(&count, 0) catch 1) != 0 or count != 0) return 1;
        if ((pick(&count, 1) catch 1) != 9 or count != 3) return 2;
        return pick(&count, 2) catch count;
    }
}.start, 14 };

pub const case_1264 = .{ struct {
    const Decl = struct { kind: union(enum) { node: u32, other: u32 }, handle: *const u32 };
    const Opt = struct { nh: struct { node: u32, handle: *const u32 }, extra: ?u32 };
    fn look(n: u32, h: *const u32) error{E}!?Decl {
        if (n == 99) return error.E;
        if (n > 20) return null;
        if (n == 7) return .{ .kind = .{ .other = 7 }, .handle = h };
        return .{ .kind = .{ .node = n + 1 }, .handle = h };
    }
    fn seen(n: u32) error{E}!struct { found: bool } {
        return .{ .found = n == 15 };
    }
    fn follow(first: u32, h: *const u32) error{E}!?Decl {
        var current: Opt = .{ .nh = .{ .node = first, .handle = h }, .extra = null };
        var result: ?Decl = null;
        while (true) {
            const node = current.nh.node;
            const handle = current.nh.handle;
            const resolved: Decl = switch (node % 5) {
                0 => blk: {
                    const t = if (node == 10) null else node;
                    const n = t orelse break :blk null;
                    if (current.extra) |e| {
                        break :blk try look(e, handle);
                    }
                    break :blk try look(n, handle);
                },
                1 => blk: {
                    const r = (try look(node, handle)) orelse break :blk null;
                    if (r.kind == .other) break :blk null;
                    break :blk try look(r.kind.node, handle);
                },
                2 => {
                    if (node == 12) return result;
                    const g = try seen(node);
                    if (g.found) return null;
                    current.nh.node = node + 1;
                    continue;
                },
                else => null,
            } orelse return result;
            const rn = switch (resolved.kind) {
                .node => |rn| rn,
                else => return resolved,
            };
            const g = try seen(rn);
            if (g.found) return null;
            current = .{ .nh = .{ .node = rn, .handle = resolved.handle }, .extra = null };
            result = resolved;
        }
    }
    fn num(n: u32, h: *const u32) u32 {
        const d = (follow(n, h) catch return 1000) orelse return 0;
        return switch (d.kind) {
            .node => |x| x,
            .other => |x| x * 10,
        };
    }
    pub fn start() u8 {
        const h: u32 = 1;
        if (num(12, &h) != 0) return 4;
        if (num(20, &h) != 21) return 5;
        return 42;
    }
}.start, 42 };

pub const case_1265 = .{ struct {
    fn read(value: anytype) u8 {
        if (value) |v| return v else |err| return @errorName(err)[0] - 'A';
    }
    fn get(args: anytype) u8 {
        return read(args[0]);
    }
    fn call(value: anyerror!u8) u8 {
        return get(.{value});
    }
    pub fn start() u8 {
        const fail: anyerror!u8 = error.Cat;
        return call(35) + call(error.Fox) + get(.{fail});
    }
}.start, 42 };

pub const case_1266 = .{ struct {
    const Word = i31;
    const P = packed struct(Word) { x: u3, y: u24, z: u4 };
    pub fn start() usize {
        return @bitSizeOf(P);
    }
}.start, 31 };

pub const case_1267 = .{ struct {
    const Ops = struct { read: *const fn (*anyopaque) u8 };
    const Handle = struct { ptr: *anyopaque, ops: *const Ops };
    const Owner = struct {
        child: Handle,
        n: u8,
        fn handle(self: *Owner) Handle {
            return .{ .ptr = self, .ops = &.{ .read = read } };
        }
    };
    const Section = struct { bytes: []const u8 };
    pub fn start() u8 {
        var n: u8 = 23;
        return run(.{ .ptr = &n, .ops = &.{ .read = read } });
    }
    fn run(child: Handle) u8 {
        var owner = Owner{ .child = child, .n = 42 };
        const h = owner.handle();
        if (before(1, h) == 0) return 0;
        const s = load(h) catch return 1;
        return s.bytes[0];
    }
    fn load(h: Handle) error{Bad}!Section {
        if (h.ops.read(h.ptr) != 42) return error.Bad;
        return .{ .bytes = "*" };
    }
    fn read(p: *anyopaque) u8 {
        const owner: *Owner = @ptrCast(@alignCast(p));
        return owner.n;
    }
    var saved: []const u8 = "";
    fn before(n: u8, h: Handle) u8 {
        const p: [*]const u8 = @ptrCast(h.ptr);
        saved = p[0..1];
        return n;
    }
}.start, 42 };

pub const case_1268 = .{ struct {
    fn sum(x: u16, w: [2]u16) u16 {
        var t: [2][2]u16 = .{ .{ 1, 2 }, .{ 2, 3 } };
        var n: u16 = 1;
        for (t) |row| {
            n = n * 4 + row[0];
            t[1] = w;
        }
        return n + t[1][0] * 5 - (w[0] + x) / 2;
    }
    pub fn start() u16 {
        return sum(5, .{ 5, 5 });
    }
}.start, 42 };

pub const case_1269 = .{ struct {
    const Kind = enum { stored, fixed, invalid };
    const State = union(enum) { header, stored: u16, fixed };
    fn run(kind: Kind, n: u16) u16 {
        const init: State = .header;
        sw: switch (init) {
            .header => {
                const len = n + 1;
                switch (kind) {
                    .stored => {
                        if (n == 0) return 3;
                        continue :sw .{ .stored = len };
                    },
                    .fixed => continue :sw .fixed,
                    .invalid => return 5,
                }
            },
            .stored => |len| return len,
            .fixed => return 9,
        }
    }
    pub fn start() u16 {
        return run(.stored, 24) + run(.stored, 0) + run(.fixed, 0) + run(.invalid, 0);
    }
}.start, 42 };

pub const case_1270 = .{ struct {
    const pad = 17;
    const A = u5;
    fn next(comptime T: type, x: T) T {
        var y: T = x;
        y +%= 1;
        return y;
    }
    fn flip(comptime T: type, x: T) T {
        var y: T = x;
        y = !y;
        return y;
    }
    pub fn start() u8 {
        if (!flip(bool, false)) return 0;
        return @as(u8, next(u5, 31)) + next(A, 31);
    }
}.start, 0 };

pub const case_1271 = .{ struct {
    const R = struct {
        n: u8,
        data: [2]u8,
        view: []u8,
        fn change(self: *@This()) u8 {
            self.n = 37;
            self.data[1] = 23;
            self.view[0] = 43;
            return 2;
        }
        fn value(self: @This(), x: u8) u8 {
            return self.n + x;
        }
        fn borrow(self: *const @This(), x: u8) u8 {
            return self.n + x;
        }
    };
    fn read(r: R, x: u8) u8 {
        return r.n + r.data[1] + r.view[0] + x;
    }
    fn write(dst: []u8, r: R) u8 {
        dst[1] = 47;
        return r.data[1];
    }
    pub fn main() u8 {
        var a = [_]u8{ 5, 17 };
        var r = R{ .n = 7, .data = .{ 11, 13 }, .view = &a };
        return write(&r.data, r);
    }
}.main, 13 };

pub const case_1272 = .{ struct {
    fn Result(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .error_union => T,
            else => error{}!T,
        };
    }
    pub fn start() u8 {
        if (@typeInfo(Result(u16)).error_union.payload != u16) return 1;
        if (@typeInfo(Result(error{Bad}!u8)).error_union.payload != u8) return 2;
        return 42;
    }
}.start, 42 };

pub const case_1273 = .{ struct {
    fn read(value: anytype) u8 {
        if (@typeInfo(@TypeOf(value)) != .error_union) @compileError("lost union");
        if (value) |v| return v[1] else |_| return 0;
    }
    fn get(args: anytype) u8 {
        return read(args[0]);
    }
    pub fn start() u8 {
        const data: anyerror![]const u8 = "a*";
        return get(.{data});
    }
}.start, 42 };

pub const case_1274 = .{ struct {
    const Pair = struct { u32, u32 };
    fn pair(x: u32) Pair {
        return .{ x, x + 1 };
    }
    fn pick(x: u32) u32 {
        const cursor = switch (x) {
            19, 20 => pair(x),
            else => undefined,
        };
        if (x == 0) return 3;
        return cursor[0] + cursor[1];
    }
    pub fn start() u8 {
        return @intCast(pick(19) + pick(0));
    }
}.start, 42 };

pub const case_1275 = .{ struct {
    fn swap(comptime T: type, a: *T, b: *T) void {
        const tmp = a.*;
        a.* = b.*;
        b.* = tmp;
    }
    fn Table(comptime T: type) type {
        return struct {
            const Self = @This();
            items: [*]const T,
            inline fn make(comptime rows: anytype) Self {
                comptime {
                    var items: [rows.len]T = undefined;
                    for (rows, 0..) |row, i| items[i] = row.@"0";
                    swap(T, &items[0], &items[1]);
                    const saved = items;
                    return .{ .items = &saved };
                }
            }
            fn get(self: Self, i: usize) ?T {
                if (i >= 2) return null;
                return self.items[i];
            }
        };
    }
    const Meta = struct { name: ?[]const u8, T: type };
    const original: Table(Meta) = .make(.{
        .{Meta{ .name = "first", .T = u8 }},
        .{Meta{ .name = null, .T = u16 }},
    });
    const t: Table(Meta) = original;
    pub fn start() u8 {
        return if (comptime t.get(0) != null and t.get(2) == null) 42 else 0;
    }
}.start, 42 };

pub const case_1276 = .{ struct {
    fn Make(comptime T: type) type {
        return union(enum) { a: T };
    }
    fn Other(comptime T: type) type {
        return union(enum) { a: T };
    }
    fn pick(comptime T: type) u8 {
        return switch (Make(T)) {
            Other(u8) => 3,
            Make(u16) => 2,
            Make(u8) => 1,
            else => 4,
        };
    }
    pub fn start() u8 {
        const x: u8 = switch (Make(u8)) {
            Other(u8) => 3,
            Make(u16) => 2,
            Make(u8) => 1,
            else => 4,
        };
        return x * 125 + pick(u8) * 25 + pick(u16) * 5 + pick(i8);
    }
}.start, 164 };

pub const case_1277 = .{ struct {
    const Box = struct { n: usize, row: []const u8, table: []const []const u8 };
    pub fn start() usize {
        var box = Box{ .n = 0, .row = "", .table = &.{} };
        pass(&box, 35);
        return box.n;
    }
    fn pass(box: *Box, byte: u8) void {
        consume(box, &.{ "a", "bc", "d", "e", "f", &.{byte} });
    }
    fn consume(box: *Box, rows: []const []const u8) void {
        box.row = "saved";
        var rest = rows;
        while (rest.len > 1) {
            box.n += rest[0].len;
            rest = rest[1..];
        }
        box.n += rest[0].len + rest[0][0];
    }
}.start, 42 };

pub const case_1278 = .{ struct {
    const Value = union(enum) { number: u8, list: Store };
    fn Box(comptime T: type) type {
        return Storage(T, u8);
    }
    fn Storage(comptime T: type, comptime N: type) type {
        return struct {
            items: []T,
            n: N,
            const Iterator = struct { values: [*]T, len: usize };
            fn iterator(self: @This()) Iterator {
                return .{ .values = self.items.ptr, .len = self.items.len };
            }
        };
    }
    const Store = Box(Value);
    pub fn start() u8 {
        var data = [_]Value{ .{ .number = 1 }, .{ .number = 42 } };
        const items: []Value = &data;
        return read(items);
    }
    fn read(items: anytype) u8 {
        const store = Value{ .list = .{ .items = items, .n = 2 } };
        const it = store.list.iterator();
        return it.values[it.len - 1].number;
    }
}.start, 42 };

pub const case_1279 = .{ struct {
    const lo = @min(@as(i16, -2), 1);
    const high = @max(@as(f32, -1), @min(@as(i64, 16777218), 20000000));
    const inf: f32 = @bitCast(@as(u32, 0x7f800000));
    fn check(x: f32, y: f64, i: i54, n: i25, z: u8) u8 {
        if (@TypeOf(lo) != i2 or lo != -2 or high != 16777218.0) return 1;
        if (@min(x, i, y) != -9007199254740992.0 or @min(x, n) != -16777216.0) return 2;
        if (@as(u32, @bitCast(@min(x, inf))) != 0x80000000) return 3;
        if (@as(u32, @bitCast(@max(x, -inf))) != 0x80000000) return 4;
        if (@as(u64, @bitCast(@max(x, y))) != 0x8000000000000000) return 5;
        if (@as(u32, @bitCast(@max(x, 0))) != 0) return 6;
        if (@as(u32, @bitCast(@min(x, -0.0, 0))) != 0) return 7;
        if (@TypeOf(@min(z, -1)) != i1 or @TypeOf(@max(n, z)) != u24) return 8;
        if (@max(x, @min(@as(i64, 16777218), 18446744073709551615)) != high) return 9;
        return 42;
    }
    pub fn start() u8 {
        return check(-0.0, 0.0, -9007199254740992, -16777216, 255);
    }
}.start, 42 };

pub const case_1280 = .{ struct {
    fn fold(a: u64, b: u64) u64 {
        const words: [2]u64 = @bitCast(@as(u128, a) *% b);
        return words[0] + words[1] * 10;
    }
    pub fn start() u8 {
        return @intCast(fold(0x8000000000000001, 4));
    }
}.start, 24 };

pub const case_1281 = .{ struct {
    var trace: u8 = 0;
    fn mark(n: u8) void {
        trace = trace * 10 + n;
    }
    fn read(n: u8) error{ A, B }!void {
        if (n == 0) return error.A;
        if (n == 1) return error.B;
    }
    fn parse(n: u8) error{ B, C }!void {
        defer mark(1);
        errdefer mark(2);
        read(n) catch |e| switch (e) {
            error.A => return error.C,
            else => |x| return x,
        };
        mark(3);
    }
    fn probe(n: u8) u8 {
        trace = 0;
        parse(n) catch |e| switch (e) {
            error.C => return trace + 1,
            error.B => return trace + 2,
        };
        return trace;
    }
    pub fn start() u8 {
        return probe(0) + probe(1) * 2 + probe(2) * 4;
    }
}.start, 192 };

pub const case_1282 = .{ struct {
    fn make(T: type, fail: bool) error{Bad}!T {
        if (fail) return error.Bad;
        var out: T = undefined;
        out.x = 17;
        return out;
    }
    fn get(T: type, x: *u32) error{Bad}!T {
        return x;
    }
    pub fn start() u32 {
        const Pair = struct { x: u32, comptime y: u32 = 25 };
        const v = make(Pair, false) catch return 1;
        var x: u32 = v.x;
        const ptr = get(*u32, &x) catch return 2;
        ptr.* += v.y;
        _ = make(Pair, true) catch return x;
        return 3;
    }
}.start, 42 };

pub const case_1283 = .{ struct {
    fn pick(n: u8, a: []const u8, b: []const u8) u8 {
        const view = switch (n) {
            0 => null,
            1 => a,
            2 => b,
            else => unreachable,
        };
        if (view == null) return 7;
        const bytes = view.?;
        return bytes[bytes.len - 1];
    }
    pub fn start() u8 {
        return pick(0, "x", "y") + pick(1, "\x10", "z") + pick(2, "q", "t\x13");
    }
}.start, 42 };

pub const case_1284 = .{ struct {
    fn length(args: anytype) usize {
        return args[0] + args[1];
    }
    inline fn build(args: anytype) [length(args)]u8 {
        return @splat(3);
    }
    pub fn start() usize {
        return build(.{ @as(usize, 2), 5 }).len;
    }
}.start, 7 };

pub const case_1285 = .{ struct {
    fn Cell(comptime T: type, comptime Context: type, comptime op: fn (Context, T) T) type {
        return struct {
            const Self = @This();
            const Change = struct { amount: T };
            n: T,
            ctx: Context,
            const seed: Self = .{ .n = 17, .ctx = undefined };
            fn init(n: T) Self {
                return .{ .n = n, .ctx = undefined };
            }
            fn apply(self: *Self, change: Change) void {
                self.n = op(self.ctx, self.n) + change.amount;
            }
            fn step(self: *Self) void {
                self.apply(.{ .amount = 3 });
            }
        };
    }
    fn twice(_: void, n: u32) u32 {
        return n * 2;
    }
    const C = Cell(u32, void, twice);
    pub fn start() u32 {
        var a: C = .seed;
        var b: C = .init(5);
        a.step();
        b.step();
        return a.n + b.n;
    }
}.start, 50 };

pub const case_1286 = .{ struct {
    const unrelated = 42;
    fn pass(comptime T: type) u8 {
        _ = T;
        return 7;
    }
    fn width(comptime T: type) u8 {
        return @sizeOf(T);
    }
    pub fn start() u8 {
        const R = struct {
            comptime {
                if (false) @compileError("check");
            }
        };
        const Alias = R;
        const Other = struct { x: u16 };
        return pass(R) + pass(Alias) + pass(Other) + width(R) * 10 + width(Other);
    }
}.start, 23 };

pub const case_1287 = .{ struct {
    const E = enum { only };
    pub fn start() usize {
        const a = comptime blk: {
            const names = @typeInfo(E).@"enum".field_names[1..];
            var values: [names.len]E = undefined;
            for (names, 0..) |name, i| values[i] = @field(E, name);
            break :blk values;
        };
        return a.len;
    }
}.start, 0 };

pub const case_1288 = .{ struct {
    const Source = struct {
        pub fn init() ItemOf(u32) {
            unreachable;
        }
    };
    fn ItemOf(comptime T: type) type {
        return struct { value: T };
    }
    fn Box(comptime T: type) type {
        const Item = @typeInfo(@TypeOf(T.init)).@"fn".return_type.?;
        return struct { item: Item };
    }
    pub fn probe() usize {
        return @sizeOf(Box(Source));
    }
}.probe, 4 };

pub const case_1289 = .{ struct {
    const Flags = packed struct(u8) { code: u7, high: bool };
    fn change(n: u7) u8 {
        const initial: Flags = .{ .code = 3, .high = true };
        var copy: Flags = initial;
        copy.code = n;
        if (!copy.high) return 0;
        return @as(u8, copy.code) + initial.code;
    }
    pub fn start() u8 {
        return change(39);
    }
}.start, 42 };

pub const case_1290 = .{ struct {
    const Set = error{ Mid, Zed, Low };
    fn wide(n: u32) Set!u64 {
        if (n == 1) return error.Mid;
        if (n == 2) return error.Zed;
        return @as(u64, n + 40) << 36;
    }
    fn code(e: anyerror) u32 {
        return if (e == error.Mid) 1 else if (e == error.Zed) 2 else if (e == error.Low) 3 else 9;
    }
    fn show(v: Set!u64) u32 {
        const x = v catch |e| return code(e);
        return @intCast(x >> 36);
    }
    fn arm(n: u32) u32 {
        var u = wide(n);
        const v: Set!u64 = if (n == 1) error.Low else u;
        u = 7 << 36;
        return show(v) * 100 + show(u);
    }
    fn first(n: u32) u32 {
        var u = wide(n);
        const v = if (n == 0) u else wide(n + 1);
        u = 7 << 36;
        return show(v) * 100 + show(u);
    }
    fn writes(n: u32) u32 {
        var k: u32 = 1;
        const v: Set!u64 = if (n == 1) blk: {
            k += 4;
            break :blk error.Low;
        } else wide(n);
        return show(v) * 100 + k;
    }
    pub fn armOk() u32 {
        return arm(0);
    }
    pub fn armNew() u32 {
        return arm(1);
    }
    pub fn armSaved() u32 {
        return arm(2);
    }
    pub fn firstOk() u32 {
        return first(0);
    }
    pub fn firstError() u32 {
        return first(1);
    }
    pub fn writesNew() u32 {
        return writes(1);
    }
    pub fn writesSaved() u32 {
        return writes(2);
    }
}.writesSaved, 201 };

pub const case_1291 = .{ struct {
    fn Item(comptime T: type) type {
        return struct { value: T, index: usize };
    }
    fn Search(comptime T: type) type {
        return struct {
            const Match = Item(T);
            fn find(bytes: []const T) u8 {
                const result: ?Match = for (bytes, 0..) |b, i| {
                    if (b > 10) break .{ .value = b, .index = i };
                } else null;
                if (result) |m| return m.value + @as(u8, @intCast(m.index));
                return 3;
            }
        };
    }
    pub fn start() u8 {
        return Search(u8).find("\x00\x26\x33") + Search(u8).find("\x01");
    }
}.start, 42 };

pub const case_1292 = .{ struct {
    const offset = 1;
    const rows: [3][2]u64 = .{ .{ 0, 9 }, .{ 7, 3 }, .{ 0x8000000000000000, 42 } };
    fn combine(pair: [2]u64) u64 {
        return pair[0] + pair[1];
    }
    const Tables = struct {
        const bias = offset;
        const add = combine;
        fn get(i: u32) [2]u64 {
            return rows[i];
        }
    };
    fn lookup(comptime tables: anytype, i: u32) u64 {
        const pair = tables.get(i + tables.bias);
        return tables.add(pair);
    }
    pub fn start() u8 {
        const t = &Tables;
        if (lookup(t, 0) != 10 or lookup(t, 1) != 0x800000000000002a) return 1;
        return 42;
    }
}.start, 42 };

pub const case_1293 = .{ struct {
    const List = struct { first: ?*const Node = null };
    var head = Node{ .value = 42 };
    pub fn start() u8 {
        const empty = List{};
        if (empty.first != null) return 1;
        const list = List{ .first = &head };
        if (list.first.?.next != null) return 2;
        return list.first.?.value;
    }
    const Node = struct { next: ?*Node = null, value: u8 };
}.start, 42 };

pub const case_1294 = .{ struct {
    const Impl = struct {
        pub fn bad() u8 {
            return 256;
        }
    };
    pub fn start() u8 {
        return 1;
    }
}.start, 1 };

pub const case_1295 = .{ struct {
    const P = packed struct { x: u3, y: u5 };
    fn view(comptime T: type, src: [*]u8, n: usize) error{Empty}![]T {
        if (n == 0) return error.Empty;
        const ptr: [*]align(@alignOf(T)) T = @ptrCast(src);
        return ptr[0..n];
    }
    pub fn start() u8 {
        var a = [_]u8{ 1, 42 };
        if (view(P, &a, 0)) |_| return 2 else |_| {}
        const b = view(P, &a, 2) catch return 1;
        if (@as(u8, @bitCast(b[1])) != 42) return 0;
        return b[1].y;
    }
}.start, 5 };

pub const case_1296 = .{ struct {
    fn Sized(comptime xs: []const u8) type {
        var count: usize = 0;
        for (xs) |_| count += 1;
        return [count]u16;
    }
    fn tick(p: *u8) void {
        p.* += 1;
    }
    pub fn start() u8 {
        var n: u8 = 37;
        tick(&n);
        const T = Sized("ab");
        return n + @sizeOf(T);
    }
}.start, 42 };

pub const case_1297 = .{ struct {
    fn View(comptime T: type) type {
        return struct { items: []const T };
    }
    fn read(comptime T: type, items: []const T) u8 {
        const view = View(T){ .items = items };
        return switch (view.items[1]) {
            .bytes => |a| a[2],
            .other => 0,
        };
    }
    pub fn start() u8 {
        const U = union(enum) { bytes: [3]u8, other };
        return read(U, &.{ .other, .{ .bytes = .{ 11, 22, 42 } } });
    }
}.start, 42 };

pub const case_1298 = .{ struct {
    const Node = struct { key: u8, next: ?*Node };
    const List = struct { count: usize, first: ?*Node };
    fn reverse(indirect: *?*Node) void {
        if (indirect.* == null) return;
        var current: *Node = indirect.*.?;
        while (current.next) |next| {
            current.next = next.next;
            next.next = indirect.*;
            indirect.* = next;
        }
    }
    fn remove(list: *List, node: *const Node) void {
        var cur = list.first.?;
        while (cur.next != node) cur = cur.next.?;
        cur.next = node.next;
    }
    pub fn start() u8 {
        var tail = Node{ .key = 42, .next = null };
        var head = Node{ .key = 7, .next = &tail };
        var list = List{ .count = 2, .first = &head };
        reverse(&list.first);
        if (list.count != 2 or list.first.?.next.?.key != 7 or head.next != null) return 1;
        remove(&list, &head);
        if (tail.next != null) return 2;
        return list.first.?.key;
    }
}.start, 42 };

pub const case_1299 = .{ struct {
    const Row = [2]u8;
    const Context = struct { value: u32 };
    fn Factory(comptime T: type) type {
        return struct {
            const Entry = struct {
                value: T,
                table: [3]Row = undefined,
                fn init(ctx: Context) Entry {
                    return .{ .value = ctx.value };
                }
            };
        };
    }
    pub fn start() u32 {
        const e = Factory(u32).Entry.init(.{ .value = 42 });
        return e.value + @sizeOf(@TypeOf(e));
    }
}.start, 54 };

pub const case_1300 = .{ struct {
    const Value = union(enum) { a: u8, b: u8, other: u64 };
    const Kind = enum { a, b, c };
    fn parse(k: Kind, n: u8) error{Bad}!Value {
        return switch (k) {
            inline .a, .b => |tag| @unionInit(Value, @tagName(tag), n),
            .c => .{ .other = n },
        };
    }
    pub fn start() u8 {
        const x = parse(.b, 42) catch return 1;
        return x.b;
    }
}.start, 42 };

pub const case_1301 = .{ struct {
    const Child = struct {
        bytes: *u8,
        pub const init: Child = .{ .bytes = undefined };
    };
    const disabled = false;
    const Parent = struct {
        child: if (disabled) void else Child = if (disabled) {} else .init,
        x: u8,
    };
    pub fn start() u8 {
        var out: Parent = undefined;
        publish(&out);
        return out.x;
    }
    fn publish(out: *Parent) void {
        var bytes = @as(u8, 26);
        var p: Parent = .{ .child = .{ .bytes = &bytes }, .x = 16 };
        out.* = (&p).*;
    }
}.start, 16 };

pub const case_1302 = .{ struct {
    fn convert(comptime T: type, value: f64) ?T {
        if (value == 0) return null;
        return @intFromFloat(value);
    }
    pub fn start() u8 {
        if (convert(u65, 0) != null) return 1;
        if (convert(u65, 0x1p64).? != 1 << 64) return 2;
        if (convert(i66, -0x1p64).? != -(1 << 64)) return 3;
        return 42;
    }
}.start, 42 };

pub const case_1303 = .{ struct {
    const State = struct { saved: []const u8 };
    const Sink = struct { ctx: *anyopaque };
    fn save(state: *State, data: []const u8) void {
        state.saved.ptr = data.ptr;
    }
    fn put(sink: Sink, bytes: []u8) void {
        const state: *State = @ptrCast(@alignCast(sink.ctx));
        bytes[0] = 17;
        save(state, "*");
    }
    fn send(sink: Sink) void {
        var scratch: [1]u8 = undefined;
        put(sink, &scratch);
    }
    const Result = struct { view: ?[]const u8 };
    fn run() Result {
        var state = State{ .saved = "!" };
        send(.{ .ctx = &state });
        return .{ .view = state.saved };
    }
    const saved = run();
    pub fn start() u8 {
        return saved.view.?[0];
    }
}.start, 42 };

pub const case_1304 = .{ struct {
    const pad = 1;
    fn pick(comptime T: type, comptime n: usize, p: *const [n]T, i: usize) T {
        return p[i];
    }
    fn forward(p: *const [2]u16, i: usize) u16 {
        const copy = p.*;
        return pick(u16, 2, p, i) + copy[0];
    }
    pub fn start() u16 {
        const data = [_]u16{ 300, 17, 25 };
        return forward(data[1..3], 1);
    }
}.start, 42 };

pub const case_1305 = .{ struct {
    const Flags = packed struct(u8) { low: u4, high: u4 };
    const Item = struct { bytes: []const u8, flags: Flags };
    fn read(args: anytype) u8 {
        return args[0].bytes[1] + args[0].flags.high;
    }
    fn relay(item: Item) u8 {
        return read(.{item});
    }
    pub fn start() u8 {
        return relay(.{ .bytes = "X!", .flags = .{ .low = 2, .high = 9 } });
    }
}.start, 42 };

pub const case_1306 = .{ struct {
    const W = u16;
    const B = 9;
    fn read(comptime T: type, x: struct { n: T }) struct { sum: T } {
        return .{ .sum = x.n + 1 };
    }
    inline fn inner(comptime T: type, comptime bias: u8, x: T) u8 {
        const Local = struct {
            fn run(n: T) u8 {
                return @as(u8, @intCast(read(T, .{ .n = n }).sum)) + bias;
            }
        };
        return Local.run(x);
    }
    inline fn outer(comptime T: type, comptime bias: u8, x: T) u8 {
        return inner(T, bias, x);
    }
    pub fn start() u8 {
        return outer(u8, 3, 10) + outer(W, B, 20);
    }
}.start, 44 };

pub const case_1307 = .{ struct {
    const Name = struct { bytes: []const u8 };
    pub fn start() u8 {
        return pick("ab")[0];
    }
    fn pick(bytes: []const u8) []const u8 {
        var found: ?Name = null;
        var packet = [_]u8{ 1, 0 };
        _, found = parse(&packet, bytes) catch return bytes;
        if (found) |name| return name.bytes;
        return bytes;
    }
    fn parse(packet: []const u8, dest: []const u8) error{Bad}!struct { usize, Name } {
        if (packet[0] >= dest.len) return error.Bad;
        return .{ 1, .{ .bytes = dest[packet[0]..] } };
    }
}.start, 98 };

pub const case_1308 = .{ struct {
    const View = struct { text: []const u8, pos: usize };
    const Context = struct {
        state: *State,
        const State = struct {
            guard: usize,
            view: View,
        };
    };
    pub fn start() usize {
        var state: Context.State = undefined;
        state.guard = 9;
        reset(.{ .state = &state });
        return state.guard + state.view.text[state.view.pos];
    }
    fn reset(c: Context) void {
        c.state.view = View{ .text = "a!", .pos = 1 };
    }
}.start, 42 };

pub const case_1309 = .{ struct {
    fn read(bytes: *const [8]u8) u32 {
        var total: u32 = 0;
        for (@as(*align(1) const [2]u32, @ptrCast(bytes)), 0..) |*word, i| {
            total += word.* * @as(u32, @intCast(i + 1));
        }
        return total;
    }
    pub fn start() u32 {
        return read(&.{ 2, 0, 0, 0, 20, 0, 0, 0 });
    }
}.start, 42 };

pub const case_1310 = .{ struct {
    fn asc(n: u8, x: u8, y: u8) bool {
        return x + n + 2 < y;
    }
    fn apply(comptime op: fn (u8, u8, u8) bool, n: u8) bool {
        return op(n, 2, 5);
    }
    fn check(comptime T: type, ctx: anytype, comptime cmp: fn (@TypeOf(ctx), T, T) bool) u8 {
        const forward = if (true) struct {
            fn compare(n: @TypeOf(ctx), x: T, y: T) bool {
                return cmp(n, x, y);
            }
        }.compare else cmp;
        const reverse = struct {
            fn compare(n: @TypeOf(ctx), x: T, y: T) bool {
                return cmp(n, y, x);
            }
        }.compare;
        if (forward(ctx, 2, 5) != apply(forward, ctx)) return 9;
        if (apply(reverse, ctx)) return 2;
        if (apply(forward, ctx)) return 1;
        return 0;
    }
    fn desc(n: u8, x: u8, y: u8) bool {
        return x > y + n;
    }
    pub fn start() u8 {
        return check(u8, @as(u8, 1), asc) * 10 + check(u8, @as(u8, 2), desc);
    }
}.start, 2 };

pub const case_1311 = .{ struct {
    const Id = u32;
    const Cache = struct {
        threadlocal var id: ?Id = null;
        fn get(next: Id) Id {
            return id orelse {
                id = next;
                return next;
            };
        }
    };
    pub fn start() u8 {
        if (Cache.get(0) != 0) return 1;
        if (Cache.get(9) != 0) return 2;
        Cache.id = 0x8123;
        if (Cache.get(7) != 0x8123) return 3;
        Cache.id = null;
        return @intCast(Cache.get(42));
    }
}.start, 42 };

pub const case_1312 = .{ struct {
    const Alias = c_longlong;
    fn id(comptime T: type, x: T) T {
        return x;
    }
    fn forward(x: anytype) i64 {
        return id(@TypeOf(x), x);
    }
    pub fn start() i64 {
        const T = Alias;
        return forward(@as(T, -2)) + forward(@as(c_long, 20)) + forward(@as(i64, 24));
    }
}.start, 42 };

pub const case_1313 = .{ struct {
    const Set = error{ Mid, Zed, Low };
    fn flag(n: u32) Set!bool {
        if (n == 1) return error.Mid;
        if (n == 2) return error.Zed;
        if (n == 3) return error.Low;
        return n == 0;
    }
    fn invert(x: bool) bool {
        return !x;
    }
    fn condition(n: u32) u32 {
        var k: u32 = 1;
        if (flag(n) catch |e| switch (e) {
            error.Mid => blk: {
                k += 4;
                break :blk true;
            },
            error.Zed => return k + 70,
            else => blk: {
                k += 2;
                break :blk k == 1;
            },
        }) k *= 10;
        return k;
    }
    fn argument(n: u32) u32 {
        var k: u32 = 1;
        const x = invert(flag(n) catch |e| switch (e) {
            error.Mid => false,
            error.Zed, error.Low => blk: {
                k = k * 3 + n;
                break :blk k > 5;
            },
        });
        return k * 10 + @intFromBool(x);
    }
    fn loop(n: u32) u32 {
        var k: u32 = 1;
        var i: u32 = 0;
        while (flag(n + i) catch |e| switch (e) {
            error.Mid => blk: {
                k += 4;
                break :blk k < 9;
            },
            else => |x| blk: {
                k += 2;
                break :blk x == error.Zed;
            },
        }) : (i += 1) {
            if (k == 7) break;
            k += 1;
        }
        return i * 100 + k;
    }
    pub fn conditionOk() u32 {
        return condition(0);
    }
    pub fn conditionTrue() u32 {
        return condition(1);
    }
    pub fn conditionReturns() u32 {
        return condition(2);
    }
    pub fn conditionFalse() u32 {
        return condition(3);
    }
    pub fn argumentOk() u32 {
        return argument(0);
    }
    pub fn argumentPlain() u32 {
        return argument(1);
    }
    pub fn argumentWrites() u32 {
        return argument(3);
    }
    pub fn loopFails() u32 {
        return loop(0);
    }
    pub fn loopFailsLate() u32 {
        return loop(2);
    }
    pub fn loopFailsFirst() u32 {
        return loop(3);
    }
}.conditionTrue, 50 };

pub const case_1314 = .{ struct {
    const Value = union(enum) {
        generic: usize,
        reg: struct { offset: usize, size: u8, value: usize },
        literal: struct { offset: usize, bytes: []const u8 },
    };
    var words: [13]usize = undefined;
    fn remap(p: [*]u8, off: usize, n: usize) usize {
        const values: []Value = @ptrCast(@alignCast((p + off)[0..n]));
        return values.len;
    }
    pub fn start() usize {
        const bytes: [*]u8 = @ptrCast(&words);
        return remap(bytes, 8, 96);
    }
}.start, 3 };

pub const case_1315 = .{ struct {
    fn read(x: u8, count: *u8) !u8 {
        count.* += 1;
        if (x == 0) return error.InvalidCharacter;
        if (x == 1) return error.Overflow;
        return x;
    }
    fn check(x: u8, count: *u8) void {
        _ = read(x, count) catch |e| {
            if (e != error.InvalidCharacter) unreachable;
            return;
        };
        count.* += 10;
    }
    pub fn main() u8 {
        var n: u8 = 0;
        check(0, &n);
        check(7, &n);
        return n;
    }
    pub fn trap() u8 {
        var n: u8 = 0;
        check(1, &n);
        return n;
    }
}.main, 12 };

pub const case_1316 = .{ struct {
    fn Reader(comptime Fields: type) type {
        return struct {
            pub fn read(p: [*]align(@alignOf(Fields)) const u8, comptime n: u8) u8 {
                return p[0] + n;
            }
        };
    }
    pub fn probe() u8 {
        const bytes: [1]u8 align(8) = .{39};
        const p: [*]align(4) const u8 = &bytes;
        const R = Reader(struct { x: u8, y: u32 });
        return R.read(p, 3);
    }
}.probe, 42 };

pub const case_1317 = .{ struct {
    fn alignBits(bits: u16) u16 {
        return (bits + 7) & ~@as(u16, 7);
    }
    fn scalar(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .vector => |v| v.child,
            else => T,
        };
    }
    fn replace(comptime T: type, comptime S: type) type {
        return switch (@typeInfo(T)) {
            .vector => |v| @Vector(v.len, S),
            else => S,
        };
    }
    fn rounded(comptime T: type) type {
        return replace(T, switch (@typeInfo(scalar(T))) {
            .int => |i| @Int(i.signedness, alignBits(i.bits)),
            else => unreachable,
        });
    }
    inline fn swap(comptime T: type, x: T) rounded(T) {
        return @byteSwap(@as(rounded(T), x));
    }
    fn probe(x: i9, y: @Vector(2, u17)) u8 {
        if (swap(i9, x) != -257) return 1;
        const z = swap(@Vector(2, u17), y);
        if (z[0] != 0x452301 or z[1] != 256) return 2;
        return 42;
    }
    pub fn start() u8 {
        if (comptime swap(i9, -2) != -257) return 3;
        const z = comptime swap(@Vector(2, u17), .{ 0x12345, 256 });
        if (z[0] != 0x452301 or z[1] != 256) return 4;
        return probe(-2, .{ 0x12345, 256 });
    }
}.start, 42 };

pub const case_1318 = .{ struct {
    fn Box(comptime v: anytype) type {
        return struct {
            const value = v;
        };
    }
    pub fn start() u8 {
        const nan: f32 = @bitCast(@as(u32, 0x7fc00001));
        const other: f32 = @bitCast(@as(u32, 0x7fc00002));
        const a: @Vector(2, f32) = .{ 0.0, nan };
        const b: @Vector(2, f32) = .{ 0.0, other };
        const c: @Vector(2, f32) = .{ -0.0, nan };
        if (Box(a) != Box(a)) return 1;
        if (Box(a) == Box(b)) return 2;
        if (Box(a) == Box(c)) return 3;
        return 42;
    }
}.start, 42 };

pub const case_1319 = .{ struct {
    fn first(x: anytype) u8 {
        comptime {
            if (@TypeOf(x[0]) != f32 or @TypeOf(x[1]) != f64) @compileError("wrong field type");
        }
        if (@as(u64, @bitCast(x[1])) != 0x8000000000000000) return 0;
        return @intFromFloat(x[0]);
    }
    pub fn main() u8 {
        return first(.{ @as(f32, 1), @as(f64, @as(f32, @bitCast(@as(u32, 0x80000000)))) });
    }
}.main, 1 };

pub const case_1320 = .{ struct {
    const Row = struct { x: u8, p: *u8 };
    pub fn start() u8 {
        var n: u8 = 1;
        var original = [1]Row{.{ .x = 40, .p = &n }};
        const rows: [1]Row = blk: {
            break :blk original;
        };
        original[0].x = 99;
        rows[0].p.* += 1;
        return rows[0].x + n;
    }
}.start, 42 };

pub const case_1321 = .{ struct {
    const C = struct { n: u8 };
    fn read(c: *C) u8 {
        return c.n;
    }
    fn apply(c: anytype, comptime f: ?fn (@TypeOf(c)) u8) u8 {
        return f.?(c);
    }
    pub fn start() u8 {
        var c = C{ .n = 42 };
        return apply(&c, read);
    }
}.start, 42 };

pub const case_1322 = .{ struct {
    fn sum(data: [][]const u8) usize {
        var i: usize = 0;
        var result: usize = 0;
        while (i < data.len) {
            {
                const saved = data[i];
                data[i] = saved[1..];
                defer data[i] = saved;
                result += data[i].len;
            }
            result += data[i].len * 10;
            i += 1;
        }
        return result;
    }
    pub fn start() usize {
        var data = [2][]const u8{ "a", "bcd" };
        const result = sum(&data);
        if (data[0].len != 1 or data[1].len != 3) return 0;
        return result;
    }
}.start, 42 };

pub const case_1323 = .{ struct {
    const Outer = struct {
        const Inner = struct {
            const Kind = enum(@Int(.unsigned, bits)) { end = (1 << bits) - 1, _ };
            const bits = 13;
        };
    };
    const Other = enum(u12) { end = 4095, _ };
    fn read() @typeInfo(Outer.Inner.Kind).@"enum".tag_type {
        const T = @typeInfo(Outer.Inner.Kind).@"enum".tag_type;
        return @as(T, @bitSizeOf(T));
    }
    pub fn start() u16 {
        if (Outer.Inner.Kind == Other) return 0;
        return read();
    }
}.start, 13 };

pub const case_1324 = .{ struct {
    const a = [_]*const [1:0]u8{ "x", "y" };
    pub fn main() u8 {
        return a[1][0] + a[0][1];
    }
}.main, 121 };

pub const case_1325 = .{ struct {
    const View = struct { bytes: []u8 };
    const Parent = struct { dest: *anyopaque, interface: View };
    fn visit(v: *View) void {
        const p: *Parent = @alignCast(@fieldParentPtr("interface", v));
        forward(p.dest, v.bytes, copy);
    }
    fn forward(d: *anyopaque, b: []u8, cb: *const fn (*anyopaque, []u8) void) void {
        cb(d, b);
    }
    fn dispatch(v: *View, cb: *const fn (*View) void) void {
        cb(v);
    }
    pub fn start() u8 {
        var buf = [_]u8{ 1, 2 };
        var out = View{ .bytes = &buf };
        var bytes = [_]u8{ 7, 42 };
        lend(&out, &bytes);
        bytes[1] = 35;
        return out.bytes[1];
    }
    fn lend(dest: *anyopaque, input: []u8) void {
        const bytes = input;
        var p = Parent{ .dest = dest, .interface = .{ .bytes = bytes } };
        dispatch(&p.interface, visit);
    }
    fn copy(d: *anyopaque, b: []u8) void {
        const out: *View = @ptrCast(@alignCast(d));
        out.bytes[1] = b[1];
    }
}.start, 42 };

pub const case_1326 = .{ struct {
    const a = [_][]const []const u8{ &.{"a"}, &.{ "bc", "12" } };
    fn read() usize {
        return a[1].len + a[1][1].len + a[1][1][1];
    }
    pub fn main() usize {
        const folded = comptime read();
        return if (read() == folded) folded else 0;
    }
}.main, 54 };

pub const case_1327 = .{ struct {
    pub fn start() usize {
        const U = union(enum) { n: u128, empty };
        const S = struct { first: U, second: U, tail: [0]U };
        var s: S = undefined;
        _ = &s;
        var n = U{ .n = 18446744073709551623 };
        _ = &n;
        s.second = n;
        if (s.second.n != 18446744073709551623) return 0;
        return @intFromPtr(&s.second) - @intFromPtr(&s.first) + s.tail.len;
    }
}.start, 32 };

pub const case_1328 = .{ struct {
    const Tree = struct {
        slots: [3]Level(2) = @splat(.{}),
        single: Level(3) = .{},
        mark: u8,
        fn Level(comptime n: usize) type {
            return struct { x: [1 << n]u16 = @splat(1) };
        }
    };
    fn make() !Tree {
        return .{ .mark = 39 };
    }
    pub fn start() u8 {
        var v = make() catch return 0;
        v.mark += 1;
        const b: [*]const u8 = @ptrCast(&v);
        return v.mark + b[22] + b[38];
    }
}.start, 42 };

pub const case_1329 = .{ struct {
    const R = struct { n: usize };
    inline fn read(input: []const u8) R {
        const end: usize = blk: {
            var i: usize = 0;
            while (i < input.len) : (i += 1) {
                if (input[i] == 'b') return .{ .n = 0 };
                if (input[i] == 'a') break :blk i + 1;
            }
            return .{ .n = 0 };
        };
        return .{ .n = end + 10 };
    }
    fn run(input: []const u8) u8 {
        return @intCast(read(input).n);
    }
    pub fn start() u8 {
        if (run("xb") != 0 or run("x") != 0) return 1;
        return run("xa") + 30;
    }
}.start, 42 };

pub const case_1330 = .{ struct {
    const U = union(enum) { x: u8, y: u8, z: u8 };
    const R = struct { u: U };
    fn read(r: *const R, len: usize) usize {
        const u = r.u;
        var count: usize = 1;
        for (0..len) |j| {
            count += done: {
                const k = len - j;
                if (k == 1) break :done 0;
                switch (u) {
                    inline .x, .y => |n, t| {
                        const delta: usize = if (t == .x) 2 else 3;
                        break :done n + delta;
                    },
                    .z => |n| break :done n,
                }
            };
        }
        return count;
    }
    pub fn start() usize {
        return read(&.{ .u = .{ .y = 38 } }, 2);
    }
}.start, 42 };

pub const case_1331 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { item: T };
    }
    fn first(comptime T: type) type {
        return @typeInfo(T).@"struct".field_types[0];
    }
    pub fn start() u8 {
        const A = struct { n: u8 };
        const B = struct { a: A };
        const C = struct { b: B };
        if (first(first(C)) != A) return 1;
        if (first(Box(B)) != B) return 2;
        if (Box(A) == Box(B)) return 3;
        return 42;
    }
}.start, 42 };

pub const case_1332 = .{ struct {
    fn ArgsTuple(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var fields: [params.len]type = undefined;
        inline for (params, 0..) |arg, i| fields[i] = arg.?;
        return @Tuple(&fields);
    }
    pub fn run(comptime f: anytype, args: ArgsTuple(@TypeOf(f))) u8 {
        const Args = @TypeOf(args);
        const Handler = struct {
            fn invoke(ctx: *const anyopaque) u8 {
                const ptr: *const Args = @ptrCast(@alignCast(ctx));
                return @call(.auto, f, ptr.*);
            }
        };
        return Handler.invoke(&args);
    }
    const Item = struct { buf: []u8, context: ?*anyopaque };
    var saved: usize = 0;
    fn read(item: *Item, offset: u8) u8 {
        return item.buf[0] + offset;
    }
    pub fn start() u8 {
        var buf = [_]u8{39};
        var item = Item{ .buf = &buf, .context = null };
        return run(read, .{ &item, 3 });
    }
}.start, 42 };

pub const case_1333 = .{ struct {
    fn check(n: u32) u16 {
        const E = error{Bad};
        const T = *const ?E!struct { a: ?*const E!?u16 };
        var p: T = &.{ .a = &@truncate(n) };
        _ = &p;
        const v = p.*.? catch unreachable;
        return (v.a.?.* catch unreachable).?;
    }
    pub fn main() u16 {
        return check(0x12345);
    }
}.main, 9029 };

pub const case_1334 = .{ struct {
    const R = struct { saved: ?error{Old} = null };
    fn amount(x: u8) ?u8 {
        if (x == 0) return null;
        return x;
    }
    fn run(r: *R, x: u8) error{ New, Old }!u8 {
        var n: u8 = 5;
        const saved = r.saved orelse fallback: {
            n += 11;
            break :fallback error.New;
        };
        var remaining = amount(x) orelse return saved;
        remaining += n;
        return remaining;
    }
    fn code(r: *R, x: u8) u8 {
        return run(r, x) catch |err| return if (err == error.New) 2 else 3;
    }
    pub fn start() u8 {
        var r = R{};
        if (code(&r, 0) != 2) return 1;
        if (code(&r, 1) != 17) return 2;
        r.saved = error.Old;
        if (code(&r, 0) != 3) return 3;
        if (code(&r, 1) != 6) return 4;
        return 0;
    }
}.start, 0 };

pub const case_1335 = .{ struct {
    const Handle = struct { ptr: ?*anyopaque };
    var storage: [8]u8 = undefined;
    var saved: []const u8 = undefined;
    fn alloc(h: Handle, n: usize) error{Bad}![]u8 {
        if (h.ptr != null) return error.Bad;
        return storage[0..n];
    }
    fn get(h: Handle, x: []const u8, y: []const u8) ![]const u8 {
        var buf = [_]u8{ 1, 43 };
        const result = try join(h, &.{ x, buf[0..y.len] });
        return result;
    }
    pub fn start() u8 {
        const v = get(.{ .ptr = null }, "abc", "x*") catch return 0;
        return v[1];
    }
    inline fn join(h: Handle, paths: []const []const u8) ![]const u8 {
        const src = paths[1];
        const dst = try alloc(h, src.len);
        @memcpy(dst, src);
        return dst;
    }
}.start, 43 };

pub const case_1336 = .{ struct {
    fn Box(T: type) type {
        return struct { result: T, tag: u8 };
    }
    fn work() !void {
        return error.Stopped;
    }
    fn make(tag: u8) Box(@typeInfo(@TypeOf(work)).@"fn".return_type.?) {
        var b: Box(@typeInfo(@TypeOf(work)).@"fn".return_type.?) = undefined;
        b.tag = tag;
        return b;
    }
    pub fn start() u8 {
        const b = make(42);
        return b.tag;
    }
}.start, 42 };

pub const case_1337 = .{ struct {
    const Ui = struct {
        const Mode = union(enum) { off, on };
        const Other = union(enum) { off, on };
    };
    const Table = struct { call: *const fn (?Ui.Mode) u8 };
    pub fn start() u8 {
        const table = Table{ .call = read };
        return table.call(null);
    }
    fn read(m: ?Ui.Mode) u8 {
        _ = m;
        return 1;
    }
}.start, 1 };

pub const case_1338 = .{ struct {
    fn run(fail: bool) anyerror!void {
        if (fail) return error.Bad;
    }
    inline fn enter(fail: bool, out: *u8) anyerror!void {
        const result = run(fail);
        result catch |err| {
            out.* += 40;
            return err;
        };
    }
    pub fn start() u8 {
        var n: u8 = 2;
        enter(false, &n) catch return 1;
        enter(true, &n) catch return n;
        return 0;
    }
}.start, 42 };

pub const case_1339 = .{ struct {
    const State = struct { saved: []const u8 };
    const Sink = struct { ctx: *anyopaque };
    fn put(sink: Sink, bytes: []u8, data: []const u8) void {
        const state: *State = @ptrCast(@alignCast(sink.ctx));
        bytes[0] = data[0] + 1;
        state.saved = bytes;
    }
    fn send(sink: Sink, data: []const u8) void {
        var scratch: [1]u8 = undefined;
        put(sink, &scratch, data);
    }
    fn use(data: []const u8) u8 {
        var state = State{ .saved = "!" };
        send(.{ .ctx = &state }, data);
        return state.saved[0];
    }
    pub fn start() u8 {
        return comptime blk: {
            var buf = [_]u8{ 3, 42 };
            break :blk use(buf[1..]);
        };
    }
}.start, 43 };

pub const case_1340 = .{ struct {
    const Header = struct { name: []const u8, value: []const u8 };
    const Options = struct { headers: []const Header };
    const fixed: Header = .{ .name = "cache", .value = "!" };
    fn read(o: Options) u8 {
        return o.headers[0].value[0] + o.headers[1].value[0] + @as(u8, @intCast(o.headers[1].name.len));
    }
    pub fn start() u8 {
        return read(.{ .headers = &.{ .{ .name = "other", .value = "\x04" }, fixed } });
    }
}.start, 42 };

pub const case_1341 = .{ struct {
    const Mode = enum { read, write, other };
    const Reader = struct {
        pub const Op = struct {
            pub const Fail = error{Empty};
        };
    };
    const Writer = struct {
        pub const Op = struct {
            pub const Fail = error{Full};
        };
    };
    fn Device(comptime mode: Mode) type {
        return switch (mode) {
            .read => Reader,
            .write => Writer,
            else => @compileError("unsupported mode"),
        };
    }
    const Port = struct {
        const Failure = error{Closed} || Device(.write).Op.Fail;
        fn send() Failure!void {
            return error.Full;
        }
    };
    pub fn start() u8 {
        Port.send() catch |e| switch (e) {
            error.Full => return 42,
            error.Closed => return 1,
        };
        return 0;
    }
}.start, 42 };

pub const case_1342 = .{ struct {
    const Item = struct { n: u8 };
    const Pair = struct { a: ?Item, b: ?Item };
    fn read(items: []const Item) u8 {
        return items[0].n * 2 + items[1].n;
    }
    fn sum(pair: Pair) u8 {
        return read(&.{ pair.a.?, pair.b.? });
    }
    pub fn start() u8 {
        return sum(.{ .a = .{ .n = 16 }, .b = .{ .n = 10 } });
    }
}.start, 42 };

pub const case_1343 = .{ struct {
    fn choose(x: u8, comptime stop: bool) error{Bad}!u8 {
        var y: u8 = 1;
        if (x > 5) {
            y = x + 7;
        } else {
            if (stop) return error.Bad;
        }
        return y;
    }
    fn call(x: u8) u8 {
        return choose(x, true) catch 3;
    }
    pub fn start() u8 {
        return call(32) + call(4);
    }
}.start, 42 };

pub const case_1344 = .{ struct {
    const Mode = union(enum) {
        off,
        level: u8,
        pub const normal: Mode = .{ .level = 41 };
        pub const wrong: u8 = 5;
    };
    const Lamp = struct { mode: Mode };
    fn read(lamp: *const Lamp) u8 {
        return switch (lamp.mode) {
            .off => 1,
            .level => |n| n,
        };
    }
    pub fn start() u8 {
        const a = Lamp{ .mode = .off };
        const b = Lamp{ .mode = .normal };
        return read(&a) + read(&b);
    }
}.start, 42 };

pub const case_1345 = .{ struct {
    fn read() !void {}
    pub fn start() u8 {
        comptime read() catch |e| switch (e) {};
        return 42;
    }
}.start, 42 };

pub const case_1346 = .{ struct {
    fn checked(a: usize, b: usize) error{Full}!usize {
        const n, const carry = @addWithOverflow(a, b);
        if (carry != 0) return error.Full;
        return n;
    }
    pub fn start() u8 {
        const n = checked(18446744073709551608, 7) catch return 1;
        if (n != 18446744073709551615) return 2;
        _ = checked(n, 1) catch return 42;
        return 3;
    }
}.start, 42 };

pub const case_1347 = .{ struct {
    fn full(b: []u8) void {
        @memset(b, 9);
    }
    fn partial(b: []u8) void {
        b[0] = 7;
    }
    fn empty(_: []u8) void {}
    fn run(n: u8) u16 {
        var x: u16 = undefined;
        const b: []u8 = @ptrCast(&x);
        if (n == 0) {
            full(b);
        } else {
            full(b);
            partial(b);
        }
        return x;
    }
    pub fn start() u16 {
        return run(1);
    }
}.start, 2311 };

pub const case_1348 = .{ struct {
    const Handle = struct { ptr: *anyopaque, other: *const anyopaque, ops: *const Ops };
    const State = struct { n: usize };
    const Ops = struct { bump: *const fn (*anyopaque) void, read: *const fn (*const anyopaque) u8 };
    fn bump(ctx: *anyopaque) void {
        const state: *State = @ptrCast(@alignCast(ctx));
        state.n += 7;
    }
    fn read(ctx: *const anyopaque) u8 {
        const state: *const State = @ptrCast(@alignCast(ctx));
        return @intCast(state.n);
    }
    fn make(state: *State, other: *const State) Handle {
        return .{ .ptr = state, .other = other, .ops = &.{ .bump = bump, .read = read } };
    }
    fn apply(h: Handle) u8 {
        h.ops.bump(h.ptr);
        const ctx = h.other;
        return h.ops.read(ctx) + h.ops.read(h.ptr);
    }
    pub fn start() u8 {
        var a = State{ .n = 3 };
        const b = State{ .n = 21 };
        var h = make(&a, &b);
        const copy = h;
        h.other = &a;
        return apply(copy) + @as(u8, @intCast(a.n));
    }
}.start, 41 };

pub const case_1349 = .{ struct {
    const E = enum(i16) { a = -513, b = 9, c = 1025 };
    inline fn recover(comptime T: type, comptime tags: []const comptime_int) []const T {
        comptime {
            var tmp: [tags.len]T = undefined;
            for (&tmp, tags) |*out, tag| {
                out.* = @fromBackingInt(@intCast(tag));
            }
            const final = tmp;
            return &final;
        }
    }
    fn Select(comptime T: type) type {
        var tags = @typeInfo(T).@"enum".field_values[0..3].*;
        tags[1] = tags[2];
        const keys = recover(T, &tags);
        if (keys.len != 3 or keys[0] != .a or keys[1] != .c) @compileError("wrong tags");
        return u32;
    }
    pub fn start() usize {
        return @sizeOf(Select(E));
    }
}.start, 4 };

pub const case_1350 = .{ struct {
    const a = [_:3]u8{22};
    fn end(p: anytype) u8 {
        return p[p.len];
    }
    pub fn start() u8 {
        return end(&a) + end(&[_:7]u8{33}) + end("e") + end("");
    }
}.start, 10 };

pub const case_1351 = .{ struct {
    const State = enum { a, b };
    const Count = struct { code: u8, comments: u8 };
    fn update(state: State, c: *Count, flag: ?bool) State {
        return switch (state) {
            .a => blk: {
                if (flag) |yes| {
                    if (yes) {
                        c.comments += 1;
                        break :blk .b;
                    }
                }
                c.code += 1;
                break :blk .a;
            },
            .b => blk: {
                c.comments += 1;
                break :blk .a;
            },
        };
    }
    pub fn start() u8 {
        var c = Count{ .code = 3, .comments = 0 };
        const first = update(.a, &c, false);
        const second = update(first, &c, true);
        if (update(second, &c, null) != .a) return 0;
        return c.code * 10 + c.comments;
    }
}.start, 42 };

pub const case_1352 = .{ struct {
    const Item = struct { n: u32 };
    fn Args(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var types: [params.len]type = undefined;
        inline for (params, 0..) |param, i| types[i] = param.?;
        return @Tuple(&types);
    }
    fn run(comptime cb: anytype, args: Args(@TypeOf(cb))) u32 {
        return args[0].n + @sizeOf(@TypeOf(args[1]));
    }
    pub fn start() u32 {
        var item = Item{ .n = 38 };
        return run(callback, .{ &item, 7 });
    }
    fn callback(_: *const Item, _: u16) void {}
}.start, 40 };

pub const case_1353 = .{ struct {
    const Batch = struct { rows: [][2]u32, index: usize };
    fn read(b: Batch) u32 {
        const row = b.rows[b.index * 2 + 1];
        return row[1];
    }
    pub fn start() u32 {
        var data = [4][2]u32{ .{ 1, 2 }, .{ 3, 4 }, .{ 5, 42 }, .{ 7, 19 } };
        return read(.{ .rows = &data, .index = 1 });
    }
}.start, 19 };

pub const case_1354 = .{ struct {
    fn second(s: []const u8) u8 {
        return s[1];
    }
    pub fn start() u8 {
        const result: ?[]const u8 = comptime blk: {
            const slice: []const u8 = "abc";
            break :blk @ptrCast(slice);
        };
        const b = comptime second(result.?);
        if (b != 98 or result.?.len != 3) unreachable;
        return result.?[0];
    }
}.start, 97 };

pub const case_1355 = .{ struct {
    const Op = *const fn (u8) u8;
    fn Row(comptime T: type) type {
        return struct {
            n: T,
            op: Op,
            fn init(n: T, op: Op) @This() {
                return .{ .n = n, .op = op };
            }
        };
    }
    fn Table(comptime T: type, comptime rows: []const Row(T)) type {
        return struct {
            fn apply(i: usize) T {
                return rows[i].op(rows[i].n);
            }
        };
    }
    const Ops = struct {
        fn add(comptime text: []const u8) Op {
            return struct {
                fn apply(n: u8) u8 {
                    return n + text[0];
                }
            }.apply;
        }
        fn inc(n: u8) u8 {
            return n + 1;
        }
    };
    pub fn start() u8 {
        const R = Row(u8);
        const A = Table(u8, &[_]R{ R.init(2, Ops.add("A")), R.init(7, Ops.inc) });
        const B = Table(u8, &[_]R{ R.init(2, Ops.add("B")), R.init(7, Ops.inc) });
        return A.apply(0) + A.apply(1) + B.apply(0) * 2 + B.apply(1);
    }
}.start, 219 };

pub const case_1356 = .{ struct {
    pub fn start() u8 {
        const a: @Vector(2, usize) = .{ 4, 0 };
        const p: @Vector(2, *allowzero u32) = @ptrFromInt(a);
        const b = @intFromPtr(p);
        return @intFromBool(b[0] != 4 or b[1] != 0);
    }
}.start, 0 };

pub const case_1357 = .{ struct {
    fn sum(k: u8, stop: usize) u8 {
        var total: u8 = 0;
        outer: for (0..3) |i| {
            const val: u8 = switch (k) {
                2 => 7,
                9 => blk: {
                    if (i == stop) break :outer;
                    break :blk k + 1;
                },
                else => unreachable,
            };
            total += val;
        }
        return total;
    }
    pub fn start() u8 {
        return sum(9, 2) + sum(2, 1) + sum(9, 0);
    }
}.start, 41 };

pub const case_1358 = .{ struct {
    const Item = u16;
    fn read(items: []const Item, i: usize) u8 {
        return @intCast(items[i]);
    }
    fn second() u8 {
        return read(data, 1);
    }
    pub fn start() u8 {
        return read(data, 0) + second();
    }
    const data: []const Item align(32) = &.{ 7, 34 };
}.start, 41 };

pub const case_1359 = .{ struct {
    fn read(i: u8) error{ End, Bad }!struct { u8, u8 } {
        if (i == 2) return error.End;
        if (i == 3) return error.Bad;
        return .{ i + 2, 1 };
    }
    fn run(start_at: u8, limit: ?u8) error{ End, Bad }!u8 {
        var i = start_at;
        var total: u8 = 0;
        outer: while (true) {
            const a: u8, const n = pair: {
                if (i == 0) break :pair try read(i);
                if (limit) |end| {
                    if (i < end) break :pair try read(i) else break :outer;
                } else {
                    break :pair read(i) catch |e| switch (e) {
                        error.End => break :outer,
                        else => return e,
                    };
                }
            };
            total += a;
            i += n;
        }
        return total;
    }
    pub fn start() u8 {
        return (run(0, null) catch 0) + (run(0, 1) catch 0) + (run(3, null) catch 10);
    }
}.start, 17 };

pub const case_1360 = .{ struct {
    const Node = struct { n: u8 };
    fn save(p: *?*Node, node: *Node) void {
        p.* = node;
    }
    fn set(p: *?*Node) void {
        var node: Node = undefined;
        save(p, &node);
    }
    pub fn start() u8 {
        var slot: ?*Node = null;
        set(&slot);
        return 42;
    }
}.start, 42 };

pub const case_1361 = .{ struct {
    var log: u32 = 0;
    fn record(n: u32) void {
        log = log * 10 + n;
    }
    fn size(n: u32) error{ Canceled, Missing }!u32 {
        if (n == 0) return error.Canceled;
        if (n == 1) return error.Missing;
        return n + 7;
    }
    fn run(mode: u32, n: u32) error{Canceled}!u32 {
        var fallback: u32 = 5;
        done: {
            const a: u32, const b: u32 = switch (mode) {
                0 => blk: {
                    defer record(2);
                    fallback += 2;
                    const len = size(n) catch |err| switch (err) {
                        error.Canceled => |e| return e,
                        else => break :done,
                    };
                    record(1);
                    break :blk .{ len, n };
                },
                1 => .{ 10, 3 },
                else => break :done,
            };
            record(3);
            return a + b;
        }
        record(4);
        return fallback;
    }
    pub fn start() u32 {
        log = 0;
        const value = run(2, 0) catch 6;
        if (log != 4) return 0;
        return value;
    }
}.start, 5 };

pub const case_1362 = .{ struct {
    pub fn start() usize {
        const S = struct {
            a: u8,
            b: u8,
            const value align(32) = @This(){ .a = 17, .b = 25 };
        };
        if (@intFromPtr(&S.value) % 32 != 0) return 1;
        return @typeInfo(@TypeOf(&S.value)).pointer.attrs.@"align".?;
    }
}.start, 32 };

pub const case_1363 = .{ struct {
    const U = union(enum) { leaf: u8, link: *U, skip, bad };
    fn find(u: *U) ?*U {
        return switch (u.*) {
            .leaf => u,
            .link => |child| find(child),
            .skip, .bad => null,
        };
    }
    pub fn start() u8 {
        var leaf = U{ .leaf = 42 };
        var link = U{ .link = &leaf };
        var skip: U = .skip;
        if (find(&skip) != null) return 1;
        return find(&link).?.leaf;
    }
}.start, 42 };

pub const case_1364 = .{ struct {
    fn sum(x: u16, w: [2]u16) u16 {
        var t: [2][2]u16 = .{ .{ 1, 2 }, .{ 2, 3 } };
        var n: u16 = 1;
        for (t) |row| {
            n = n * 4 + row[0];
            t[1] = .{ x, x };
        }
        return n + t[1][0] * 5 - (w[0] + x) / 2;
    }
    pub fn start() u16 {
        return sum(5, .{ 5, 5 });
    }
}.start, 42 };

pub const case_1365 = .{ struct {
    noinline fn score(comptime T: type, comptime a: T) u8 {
        const bits: u32 = @bitCast(a[0]);
        return if (bits == 0x80000000) 7 else 3;
    }
    pub fn start() u8 {
        return score(@Vector(1, f32), .{0.0}) + score(@Vector(1, f32), .{-0.0});
    }
}.start, 10 };

pub const case_1366 = .{ struct {
    const Token = union(enum) { a: u8, longer: u32 };
    fn first(args: anytype) u8 {
        return @tagName(args[0])[0] + args[1][0];
    }
    fn read(flag: bool, bytes: []const u8) u8 {
        const tokens = [_]Token{ .{ .a = 5 }, .{ .longer = 15 } };
        const token = tokens[@intFromBool(flag)];
        return first(.{ token, bytes });
    }
    pub fn start() u8 {
        if (read(false, "!") != 'a' + '!') return 1;
        if (read(true, "!") != 'l' + '!') return 2;
        return 42;
    }
}.start, 42 };

pub const case_1367 = .{ struct {
    fn half(x: anytype) bool {
        const T = @TypeOf(x);
        return T == f16 and @bitSizeOf(T) == 16 and @sizeOf(T) == 2 and @typeInfo(T).float.bits == 16;
    }
    fn delta(x: f16, y: f16) f16 {
        return (x + y) - x;
    }
    fn check(n: u16, d: f64) u8 {
        var x: f16 = @floatFromInt(n);
        x += 1;
        if (!half(x) or half(d)) return 1;
        if (@as(u16, @intFromFloat(x)) != 2048) return 2;
        if (@as(u16, @bitCast(delta(x, 1))) != 0) return 3;
        if (@as(u16, @bitCast(@as(f16, @floatCast(d)))) != 0x3c01) return 4;
        if (@TypeOf(x, d) != f64 or @TypeOf(@as(f32, 1), x) != f32) return 5;
        return 42;
    }
    pub fn answer() u8 {
        return check(2048, 0x1.0020000000001p0);
    }
}.answer, 42 };

pub const case_1368 = .{ struct {
    const U = union(enum) { leaf: u8, link: *U, skip, bad };
    fn find(u: *U) ?*U {
        return switch (u.*) {
            .leaf => u,
            .link => |child| find(child),
            .skip => null,
            .bad => @panic("bad"),
        };
    }
    pub fn start() u8 {
        var leaf = U{ .leaf = 42 };
        var link = U{ .link = &leaf };
        var skip: U = .skip;
        if (find(&skip) != null) return 1;
        return find(&link).?.leaf;
    }
}.start, 42 };

pub const case_1369 = .{ struct {
    const Sign = enum { negative, positive };
    fn pick(sign: Sign, x: f128) u8 {
        const value = switch (sign) {
            .negative => -x,
            .positive => x,
        };
        return if (value == -2.5) 12 else if (value == 3.5) 30 else 0;
    }
    pub fn start() u8 {
        return pick(.negative, 2.5) + pick(.positive, 3.5);
    }
}.start, 42 };

pub const case_1370 = .{ struct {
    const Row = [2]u64;
    fn Table(comptime values: Row, index: comptime_int) type {
        return struct {
            fn get() u8 {
                return @intCast(values[index]);
            }
        };
    }
    pub fn start() u8 {
        const T = Table(prices, 1);
        return T.get();
    }
    const prices = Row{ 5, 42 };
}.start, 42 };

pub const case_1371 = .{ struct {
    const Input = union(enum) {
        number: A,
        pair: B,
        const A = struct {
            pub const Output = u32;
        };
        const B = struct {
            const E = error{ Closed, Full };
            pub const Output = struct { ?E, usize };
        };
        const Out = map: {
            const info = @typeInfo(Input).@"union";
            var types: [info.field_names.len]type = undefined;
            for (info.field_types, &types) |F, *ty| ty.* = F.Output;
            break :map @Union(.auto, info.tag_type.?, info.field_names, &types, &@splat(.{}));
        };
    };
    const Status = error{ Canceled, Wait, Full };
    fn send(code: usize, n: usize) struct { ?Status, usize } {
        if (code == 1) return .{ error.Wait, n };
        if (code == 2) return .{ error.Canceled, n };
        if (code == 3) return .{ error.Full, n };
        return .{ null, n };
    }
    fn run(code: usize, n: usize) error{Canceled}!void {
        done: {
            const r: Input.Out = .{ .pair = pair: {
                const status, const sent = send(code, n);
                if (status) |err| switch (err) {
                    error.Canceled => |e| if (sent == 0) return e else break :pair .{ null, sent },
                    error.Wait => {
                        if (sent != 0) break :pair .{ null, sent };
                        count += 17;
                        break :done;
                    },
                    else => |e| break :pair .{ e, sent },
                };
                break :pair .{ null, sent };
            } };
            if (r.pair.@"0" != null) count += 1000;
            count += r.pair.@"1" + 100;
        }
        count += 25;
    }
    var count: usize = 0;
    pub fn start() usize {
        run(0, 7) catch return 818;
        return count;
    }
}.start, 132 };

pub const case_1372 = .{ struct {
    fn parse(T: type, x: u8) error{ OutOfMemory, ParseZon }!T {
        return x;
    }
    pub fn start() u8 {
        const wide = parse(u16, 255) catch return 1;
        if (wide + 1 != 256) return 2;
        return parse(u8, 44) catch 3;
    }
}.start, 44 };

pub const case_1373 = .{ struct {
    const Holder = struct {
        const Args = union(enum) { one: [2]f32, two: [3]f32 };
    };
    fn sum(a: Holder.Args) f32 {
        return switch (a) {
            .one => |v| v[1],
            .two => |v| v[2],
        };
    }
    pub fn start() u8 {
        const cases = [_]struct { args: Holder.Args }{
            .{ .args = .{ .one = .{ 1, 2 } } },
            .{ .args = .{ .two = .{ 3, 4, 40 } } },
        };
        return @intFromFloat(sum(cases[0].args) + sum(cases[1].args));
    }
}.start, 42 };

pub const case_1374 = .{ struct {
    const S = extern struct { a: u8, b: u16 };
    fn read(comptime T: type, p: *[4]u8, ok: bool) error{Empty}!*align(1) T {
        if (!ok) return error.Empty;
        return @ptrCast(p);
    }
    fn check(result: anytype) u8 {
        if (result) |p| return consume(.{p}) else |err| return if (err == error.Empty) 2 else 0;
    }
    pub fn start() u8 {
        var n = [4]u8{ 9, 0, 40, 0 };
        return check(read(S, &n, true)) + check(read(S, &n, false));
    }
    fn consume(args: anytype) u8 {
        saved = @intFromPtr(args[0]);
        return 0;
    }
    var saved: usize = 0;
}.start, 2 };

pub const case_1375 = .{ struct {
    const P = packed struct { a: i3 = -2, b: u14 = 1 };
    pub fn start() u32 {
        const p = P{};
        const raw: u32 = @as(u17, @bitCast(p));
        return raw + @bitSizeOf(P) + @sizeOf(P) * 100 + @alignOf(P) * 1000;
    }
}.start, 4431 };

pub const case_1376 = .{ struct {
    fn bits(a: [2][3]bool) u6 {
        return @bitCast(a);
    }
    pub fn start() u8 {
        const a: [2][3]bool = .{ .{ true, false, false }, .{ false, true, true } };
        const result = comptime bits(a);
        if (result != 0b110_001) return 0;
        return bits(a);
    }
}.start, 49 };

pub const case_1377 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            const Entry = packed struct {
                const Bits = u7;
                const free: Bits = 5;
                key: Bits,
                used: u1 = 0,
                const slot_free: u8 = @bitCast(Entry{ .key = free });
                pub fn isFree(self: Entry) bool {
                    return @as(u8, @bitCast(self)) == slot_free;
                }
                fn clear(self: *Entry) void {
                    self.used = 0;
                    self.key = free;
                }
            };
            items: ?[*]Entry = null,
            size: T = 42,
            fn init(self: *@This(), memory: []u8) void {
                self.items = @ptrCast(@alignCast(memory.ptr));
            }
            fn read(self: @This()) T {
                if (self.items == null) return self.size;
                var it = self.items.? + 2;
                it[0].key = Entry.free;
                it += 1;
                if (it[0].isFree()) return 0;
                self.items.?[3].clear();
                return @intCast(@intFromPtr(it) - @intFromPtr(self.items.?));
            }
        };
    }
    pub fn start() u8 {
        var t: Table(u8) = .{};
        if (t.read() != 42) return 1;
        var bytes = [4]u8{ 1, 2, 131, 170 };
        t.init(&bytes);
        if (t.read() != 3) return 2;
        if (bytes[2] != 133) return 3;
        return bytes[3];
    }
}.start, 5 };

pub const case_1378 = .{ struct {
    const R = struct { saved: ?error{ Busy, Lost } = null, calls: u8 = 0 };
    fn attempt(r: *R, x: u8) error{ Lost, Busy }!void {
        r.calls += 1;
        if (x == 1) return error.Lost;
        if (x == 2) return error.Busy;
    }
    fn run(r: *R, x: u8) error{ Other, Lost, Busy }!void {
        const saved = r.saved orelse fallback: {
            if (attempt(r, x)) |_| {
                r.calls += 10;
                return;
            } else |err| {
                r.saved = err;
                break :fallback err;
            }
        };
        return saved;
    }
    fn code(r: *R, x: u8) u8 {
        run(r, x) catch |err| return if (err == error.Lost) 2 else 3;
        return 1;
    }
    pub fn start() u8 {
        var r = R{};
        if (code(&r, 0) != 1 or r.calls != 11) return 1;
        if (code(&r, 1) != 2 or r.saved.? != error.Lost) return 2;
        if (code(&r, 2) != 2 or r.calls != 12) return 3;
        r.saved = null;
        if (code(&r, 2) != 3 or r.calls != 13) return 4;
        return 0;
    }
}.start, 0 };

pub const case_1379 = .{ struct {
    fn Make(comptime n: usize) type {
        var names: [n][]const u8 = undefined;
        for (&names, 0..) |*name, i| name.* = if (i == 0) "left" else "right";
        return @Struct(.@"extern", null, &names, &@splat(u32), &@splat(.{}));
    }
    fn Wrap(comptime T: type) type {
        return struct {
            fn size() usize {
                return @sizeOf(T) / @sizeOf(@FieldType(T, "left"));
            }
        };
    }
    pub fn start() usize {
        return Wrap(Make(1)).size() * 10 + Wrap(Make(2)).size();
    }
}.start, 12 };

pub const case_1380 = .{ struct {
    noinline fn check(comptime T: type, x: T, y: T) u8 {
        if ((x & y) != 112091630394352483958813044210103493120) return 1;
        if ((x | y) != 3138550867693340381917718170774589374323922212835999791802) return 2;
        if ((113427455640312821160607117168492587690 ^ x) != 3138550867693340381805626540380236890365109168625896298682) return 3;
        if (~x != 1512366075204170929049582354406559215) return 4;
        if (~y != 3138550867693340381804467255963520386890570605063524668757) return 5;
        return 42;
    }
    fn known(comptime T: type, comptime x: T, comptime y: T) u8 {
        if (~y != 3138550867693340381804467255963520386890570605063524668757) return 6;
        if ((x & y) != 112091630394352483958813044210103493120) return 7;
        if ((x | y) != 3138550867693340381917718170774589374323922212835999791802) return 8;
        if ((x ^ y) != 3138550867693340381805626540380236890365109168625896298682) return 9;
        if (~x != 1512366075204170929049582354406559215) return 10;
        return check(T, x, y);
    }
    pub fn start() u8 {
        return known(u191, 3138550867693340381916382345528629037122128139877610697232, 113427455640312821160607117168492587690);
    }
}.start, 42 };

pub const case_1381 = .{ struct {
    inline fn convert(comptime R: type, comptime T: type, v: T) R {
        return @floatFromInt(v);
    }
    fn check(comptime T: type, comptime v: T) bool {
        const f = comptime convert(@Vector(2, f32), T, v);
        return f[0] == -16777216 and f[1] == 16777220;
    }
    pub fn start() u8 {
        if (!check(@Vector(2, i256), .{ -16777217, 16777219 })) return 1;
        if (!check(@Vector(2, i32), .{ -16777217, 16777219 })) return 2;
        return 42;
    }
}.start, 42 };

pub const case_1382 = .{ struct {
    const E = error{ Mid, Zed };
    var cleaned: u32 = 0;
    inline fn optional(n: u32) ?u32 {
        var k: u32 = n;
        defer cleaned += k;
        if (n > 1 and blk: {
            k += 1;
            if (k == 3) return k + 40;
            if (k == 4) return null;
            break :blk k > 5;
        }) k += 100;
        return k;
    }
    inline fn failing(n: u32) E!u32 {
        var k: u32 = n;
        if (n > 3 or blk: {
            k += 1;
            if (k == 2) return k + 40;
            if (k == 3) return error.Zed;
            break :blk k == 4;
        }) k += 100;
        return k;
    }
    inline fn nothing(n: u32, out: *u32) void {
        defer out.* += 1;
        const stop = n > 0 and (n > 4 or (if (n == 2) return else n == 3));
        out.* += if (stop) 10 else 20;
    }
    inline fn wide(n: u32) u64 {
        const hit = n > 1 and (if (n == 2) return 0x500000003 else n == 3);
        return if (hit) 0x700000001 else n;
    }
    fn saved(n: u32) u32 {
        return failing(n) catch |e| if (e == error.Zed) 7 else 8;
    }
    fn cleanup(n: u32) u32 {
        cleaned = 0;
        const got = optional(n) orelse 9;
        return cleaned * 1000 + got;
    }
    fn empty(n: u32) u32 {
        var k: u32 = 0;
        nothing(n, &k);
        return k;
    }
    fn folded(n: u32) u32 {
        const got = wide(n);
        return @truncate(got ^ (got >> 32));
    }
    pub fn optionalSkips() u32 {
        return cleanup(1);
    }
    pub fn optionalReturns() u32 {
        return cleanup(2);
    }
    pub fn optionalNull() u32 {
        return cleanup(3);
    }
    pub fn optionalFalse() u32 {
        return cleanup(4);
    }
    pub fn optionalTrue() u32 {
        return cleanup(5);
    }
    pub fn failingFalse() u32 {
        return saved(0) + saved(9);
    }
    pub fn failingReturns() u32 {
        return saved(1);
    }
    pub fn failingFails() u32 {
        return saved(2);
    }
    pub fn failingTrue() u32 {
        return saved(3);
    }
    pub fn nothingReturns() u32 {
        return empty(2);
    }
    pub fn nothingContinues() u32 {
        return empty(3) * 100 + empty(4);
    }
    pub fn wideReturns() u32 {
        return folded(2);
    }
    pub fn wideContinues() u32 {
        return folded(3) * 100 + folded(1);
    }
}.failingTrue, 104 };

pub const case_1383 = .{ struct {
    const Item = struct { n: u8 };
    noinline fn run(v: ?u8) u8 {
        const item: ?Item = if (v) |n| blk: {
            if (n == 0) break :blk null;
            break :blk .{ .n = n };
        } else null;
        return if (item) |i| i.n else 1;
    }
    pub fn start() u8 {
        return run(40) + run(0) + run(null);
    }
}.start, 42 };

pub const case_1384 = .{ struct {
    fn take(n: u8) error{Bad}!u8 {
        if (n == 0) return error.Bad;
        return n;
    }
    inline fn pair(x: u8) error{Bad}!u8 {
        const a: u8, const b: u8 = if (x < 4) .{ try take(x), try take(x - 1) } else .{ 5, try take(x - 4) };
        return a * 3 + b;
    }
    fn read(x: u8) u8 {
        return pair(x) catch 13;
    }
    pub fn start() u8 {
        return read(0) + read(1) + read(3) + read(4) + read(6);
    }
}.start, 67 };

pub const case_1385 = .{ struct {
    fn pass(comptime T: type) u8 {
        _ = T;
        return 7;
    }
    fn width(comptime T: type) u8 {
        return @sizeOf(T);
    }
    pub fn start() u8 {
        const R = struct {
            comptime {
                if (false) @compileError("check");
            }
        };
        const Alias = R;
        const Other = struct { x: u16 };
        return pass(R) + pass(Alias) + pass(Other) + width(R) * 10 + width(Other);
    }
}.start, 23 };

pub const case_1386 = .{ struct {
    fn Queue(T: type) type {
        return struct {
            n: u8,
            pub const Item = T;
        };
    }
    fn Select(U: type) type {
        return struct {
            queue: Queue(U),
            pub fn init(buffer: []U) @This() {
                return .{ .queue = .{ .n = if (buffer.len == 0) 42 else 1 } };
            }
        };
    }
    pub fn start() u8 {
        const U = union(enum) { foo: bool, baz: error{Ignored}!u8 };
        var buffer: [4]U = undefined;
        const empty: Select(U) = .init(&.{});
        const full: Select(U) = .init(&buffer);
        return empty.queue.n - full.queue.n;
    }
}.start, 41 };

pub const case_1387 = .{ struct {
    fn shrink(p: anytype) void {
        p.* -= 1;
    }
    pub fn start() usize {
        var x: []const u8 = "abc";
        shrink(&x.len);
        return x.len;
    }
}.start, 2 };

pub const case_1388 = .{ struct {
    pub fn start() u8 {
        const a = [_]type{ u2, i3 };
        const b = [_]type{u4};
        var n: u8 = 0;
        inline for (a ++ b) |T| n = n * 4 + @bitSizeOf(T);
        return n;
    }
}.start, 48 };

pub const case_1389 = .{ struct {
    const Config = struct { n: u8 = 17 };
    fn Box(comptime config: Config) type {
        return struct {
            value: u8,
            bytes: [3]u8,
            empty: void,
            pub const init: @This() = .{ .value = 20, .bytes = undefined, .empty = {} };
            pub fn get(self: *@This()) u8 {
                self.bytes[2] = config.n;
                return self.value + self.bytes[2];
            }
        };
    }
    pub fn start() u8 {
        return box.get();
    }
    var box: Box(.{ .n = 22 }) = .init;
}.start, 42 };

pub const case_1390 = .{ struct {
    const Flags = struct {
        const top: usize = 1 << (@typeInfo(usize).int.bits - 1);
    };
    pub fn start() usize {
        return Flags.top >> 56;
    }
}.start, 128 };

pub const case_1391 = .{ struct {
    fn Sink(comptime limit: u32) type {
        return struct {
            total: u32 = 0,
            fn put(s: *@This(), n: u32) !void {
                if (n == limit) return if (limit == 5) error.Five else error.Six;
                s.total += n;
            }
        };
    }
    const Item = struct {
        n: u32,
        fn write(self: Item, w: anytype) anyerror!void {
            return switch (self.n) {
                0 => error.Zero,
                1 => try w.put(1),
                else => try table(self.n, w),
            };
        }
    };
    fn table(n: u32, w: anytype) anyerror!void {
        try w.put(n);
        try (Item{ .n = n - 2 }).write(w);
    }
    fn code(n: u32, w: anytype) u32 {
        table(n, w) catch |e| {
            if (e == error.Zero) return 1;
            if (e == error.Five) return 2;
            if (e == error.Six) return 3;
            return 4;
        };
        return 5;
    }
    pub fn five() u32 {
        var a: Sink(5) = .{};
        return code(7, &a) * 100 + a.total;
    }
    pub fn six() u32 {
        var b: Sink(6) = .{};
        return code(8, &b) * 100 + b.total;
    }
    pub fn zero() u32 {
        var b: Sink(6) = .{};
        return code(4, &b) * 100 + b.total;
    }
    pub fn done() u32 {
        var b: Sink(6) = .{};
        return code(3, &b) * 100 + b.total;
    }
}.five, 207 };

pub const case_1392 = .{ struct {
    const Store = struct {
        const Common = error{Busy};
        pub const Entry = struct {
            pub const Fail = Common || error{Empty};
        };
    };
    fn get() Store.Entry.Fail!void {
        return error.Busy;
    }
    pub fn start() u8 {
        get() catch return 42;
        return 0;
    }
}.start, 42 };

pub const case_1393 = .{ struct {
    pub fn start() u8 {
        const a: u257 = (1 << 256) | 42;
        const b: u129 = @truncate(a);
        if (b != 42) return 1;
        return @truncate(b);
    }
}.start, 42 };

pub const case_1394 = .{ struct {
    const Wide = u256;
    const large: u256 = (37 << 192) + 5;
    pub fn start() u8 {
        var total: u8 = 0;
        for ([_]u256{ 1, large - 1 }) |x| {
            total += @truncate(x >> 192);
            total += @truncate(x);
        }
        return total;
    }
}.start, 42 };

pub const case_1395 = .{ struct {
    fn identity(mode: enum(u8) { read = 7, write = 42 }) @TypeOf(mode) {
        return mode;
    }
    pub fn start() u8 {
        return @backingInt(identity(identity(.write)));
    }
}.start, 42 };

pub const case_1396 = .{ struct {
    const Unused = struct { x: Unused };
    const A = struct {
        a: ?*A,
    };
    pub fn start() usize {
        return @sizeOf(A);
    }
}.start, 8 };

pub const case_1397 = .{ struct {
    const View = struct { bytes: []const u8 };
    fn parse(bytes: []const u8) !View {
        if (bytes.len == 0) return error.Empty;
        return .{ .bytes = bytes };
    }
    inline fn view(comptime bytes: []const u8) View {
        return comptime if (parse(bytes)) |v| v else |err| switch (err) {
            error.Empty => @compileError("empty"),
        };
    }
    pub fn start() u8 {
        return view("a*").bytes[1];
    }
}.start, 42 };

pub const case_1398 = .{ struct {
    fn access(n: u8) error{ Busy, Gone }!void {
        if (n == 1) return error.Busy;
        if (n == 2) return error.Gone;
    }
    fn weight(n: u8) u8 {
        const w: u8 = blk: {
            access(n) catch |err| switch (err) {
                error.Busy => break :blk 5,
                else => return 30,
            };
            break :blk 7;
        };
        return w;
    }
    pub fn start() u8 {
        return weight(0) + weight(1) + weight(2);
    }
}.start, 42 };

pub const case_1399 = .{ struct {
    fn Sink(comptime limit: u32) type {
        return struct {
            total: u32 = 0,
            fn put(s: *@This(), n: u32) !void {
                if (n == limit) return if (limit == 5) error.Five else error.Six;
                s.total += n;
            }
        };
    }
    const Item = struct {
        n: u32,
        fn write(self: Item, w: anytype) anyerror!void {
            return switch (self.n) {
                0 => error.Zero,
                1 => try w.put(1),
                else => try table(self.n, w),
            };
        }
    };
    fn table(n: u32, w: anytype) anyerror!void {
        try w.put(n);
        try (Item{ .n = n - 2 }).write(w);
    }
    fn code(n: u32, w: anytype) u32 {
        table(n, w) catch |e| {
            if (e == error.Zero) return 1;
            if (e == error.Five) return 2;
            if (e == error.Six) return 3;
            return 4;
        };
        return 5;
    }
    pub fn five() u32 {
        var a: Sink(5) = .{};
        return code(7, &a) * 100 + a.total;
    }
    pub fn six() u32 {
        var b: Sink(6) = .{};
        return code(8, &b) * 100 + b.total;
    }
    pub fn zero() u32 {
        var b: Sink(6) = .{};
        return code(4, &b) * 100 + b.total;
    }
    pub fn done() u32 {
        var b: Sink(6) = .{};
        return code(3, &b) * 100 + b.total;
    }
}.six, 308 };

pub const case_1400 = .{ struct {
    fn read(p: anytype) u8 {
        if (@typeInfo(@TypeOf(p)).pointer.child != i65) return 1;
        return if (p.* == -18446744073709551616) 42 else 2;
    }
    pub fn start() u8 {
        const n: i65 = -18446744073709551616;
        const p: *const i65 = &n;
        if (p != &n) return 3;
        return read(p);
    }
}.start, 42 };

pub const case_1401 = .{ struct {
    fn Row(comptime n: usize) type {
        return struct { cells: [n]u8 };
    }
    fn Table(comptime n: usize) type {
        return struct {
            const Line = Row(n);
        };
    }
    fn Page(comptime n: usize) type {
        return struct {
            const Data = Table(n);
            const Entry = Data.Line;
            fn read(line: Entry) u8 {
                return line.cells[n - 1];
            }
        };
    }
    pub fn start() u8 {
        const row: Row(width) = .{ .cells = @splat(40 + width) };
        return Page(width).read(row);
    }
    const width = 3;
}.start, 43 };

pub const case_1402 = .{ struct {
    fn read(comptime Outer: type, comptime n: comptime_int, comptime next: comptime_int) u8 {
        const Inner = struct {
            x: u8,
            const k = n;
        };
        const U = struct {
            a: Inner,
            b: bool,
            const k = n;
        };
        if (Outer == void) return read(U, next, next);
        return if (Outer == U) 1 else 2;
    }
    const E = enum { x, y };
    const R = struct { n: u8 };
    const S = struct { n: u8 };
    fn Make(comptime P: type) type {
        return struct { p: P };
    }
    pub fn start() u8 {
        return read(void, -300, -300) * 10 + read(void, -300, 300);
    }
}.start, 12 };

pub const case_1403 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { value: T };
    }
    fn first(z: anytype) @TypeOf(z.re, z.im) {
        return z.re;
    }
    fn second(z: anytype) Box(@TypeOf(z.re, z.im)) {
        return .{ .value = z.im };
    }
    fn sum(x: f32, y: f64) f64 {
        const a = first(.{ .re = x, .im = y });
        const b = second(.{ .re = y, .im = x });
        if (@TypeOf(a) != f64 or @TypeOf(b.value) != f64) return 0;
        return a + b.value;
    }
    pub fn start() u8 {
        return @intFromFloat(sum(21, 9));
    }
}.start, 42 };

pub const case_1404 = .{ struct {
    const Item = struct {
        n: u32,
        fn read(bytes: []u8) u32 {
            const p: *Item = @ptrCast(@alignCast(bytes));
            return p.n;
        }
    };
    pub fn start() u32 {
        var bytes: [8]u8 align(4) = .{ 37, 0, 0, 0, 51, 0, 0, 0 };
        return Item.read(bytes[4..]);
    }
}.start, 51 };

pub const case_1405 = .{ struct {
    const S = struct { a: u8 = 1, b: []align(8) u8, c: [*]align(8) u8 = undefined };
    var x: [8]u8 align(8) = @splat(43);
    fn set(s: *S) void {
        s.b = &x;
    }
    pub fn start() u8 {
        var s: S = undefined;
        s.b = x[0..0];
        set(&s);
        return s.b[7];
    }
}.start, 43 };

pub const case_1406 = .{ struct {
    fn size(comptime T: type) ?comptime_int {
        if (@bitSizeOf(T) >= 64) return null;
        return @divExact(64, @bitSizeOf(T));
    }
    fn Reader(comptime T: type) type {
        return struct {
            fn many() u8 {
                return 11;
            }
            fn one() u8 {
                return 42;
            }
            const read = if (size(T) != null) many else one;
            fn run() u8 {
                return read();
            }
        };
    }
    pub fn start() u8 {
        return Reader(u32).run();
    }
}.start, 11 };

pub const case_1407 = .{ struct {
    const E = enum(u32) { item = 39, _ };
    inline fn pick(comptime enabled: bool, node: E) u8 {
        const saved = if (enabled) node else undefined;
        if (enabled) return @intCast(@backingInt(saved));
        return 3;
    }
    pub fn start() u8 {
        return pick(false, .item) + pick(true, .item);
    }
}.start, 42 };

pub const case_1408 = .{ struct {
    fn Format(comptime n: usize) type {
        return struct {
            pub const width = n;
        };
    }
    const Wide = Format(21);
    fn Pair(comptime T: type) type {
        return struct {
            pub const width = T.width * 2;
        };
    }
    const Sizes = struct {
        pub const Large = Pair(Wide);
    };
    fn Row(comptime T: type) type {
        return struct {
            pub fn size() usize {
                return T.width;
            }
        };
    }
    const R = Row(Sizes.Large);
    pub fn start() usize {
        return R.size();
    }
}.start, 42 };

pub const case_1409 = .{ struct {
    const a = [_:3]u8{44};
    fn end(p: anytype) u8 {
        return p[p.len];
    }
    pub fn start() u8 {
        return end(&a) + end(&[_:7]u8{33}) + end("e") + end("");
    }
}.start, 10 };

pub const case_1410 = .{ struct {
    const Node = struct { prev: ?*Node = null, next: ?*Node = null };
    var first = Node{};
    var middle = Node{};
    var last = Node{};
    fn link(a: *Node, c: *Node) void {
        a.next = c;
    }
    fn insert(a: *Node, b: *Node) void {
        if (a.next) |c| {
            a.next = b;
            b.next = c;
            c.prev = b;
        }
    }
    pub fn start() u8 {
        link(&first, &last);
        insert(&first, &middle);
        if (@intFromPtr(first.next) != @intFromPtr(&middle)) return 1;
        if (@intFromPtr(middle.next) != @intFromPtr(&last)) return 2;
        if (@intFromPtr(last.prev) != @intFromPtr(&middle)) return 3;
        return 42;
    }
}.start, 42 };

pub const case_1411 = .{ struct {
    const a = [_]*const [1:0]u8{ "x", "z" };
    pub fn main() u8 {
        return a[1][0] + a[0][1];
    }
}.main, 122 };

pub const case_1412 = .{ struct {
    const Flags = struct { ready: bool };
    const File = struct { index: usize, flags: Flags };
    const Handle = struct { ptr: ?*anyopaque, tag: usize };
    const View = struct { bytes: []u8 };
    const Reader = struct { file: File, handle: Handle, view: View };
    fn view(bytes: []u8) View {
        return .{ .bytes = bytes };
    }
    pub fn start() u8 {
        return read(.{ .ptr = null, .tag = 1 });
    }
    fn read(h: Handle) u8 {
        const file: File = .{ .index = 1, .flags = .{ .ready = true } };
        var bytes = [_]u8{ 7, 42 };
        const r = reader(file, h, &bytes);
        return r.view.bytes[r.file.index];
    }
    fn reader(f: File, h: Handle, bytes: []u8) Reader {
        return init(f, h, bytes);
    }
    fn init(f: File, h: Handle, bytes: []u8) Reader {
        return .{ .file = f, .handle = h, .view = view(bytes) };
    }
}.start, 42 };

pub const case_1413 = .{ struct {
    fn names(comptime T: type) []const [:0]const u8 {
        return switch (@typeInfo(T)) {
            .@"opaque" => |o| o.decl_names,
            .@"struct" => |r| r.decl_names,
            else => comptime unreachable,
        };
    }
    pub fn start() u8 {
        const A = opaque {
            pub fn ax() void {}
        };
        const B = struct {
            fn hidden() void {}
            pub fn bx() void {}
        };
        const rows = comptime [_][]const [:0]const u8{ names(A), names(B) };
        inline for (rows) |row| {
            if (row.len != 1 or row[0][1] != 'x') return 1;
        }
        return 42;
    }
}.start, 42 };

pub const case_1414 = .{ struct {
    fn read(T: type, n: u8) error{Bad}!T {
        if (n == 0) return error.Bad;
        return T{&42};
    }
    pub fn start() u8 {
        const v = read(@Vector(1, *const u8), 7) catch return 1;
        return v[0].*;
    }
}.start, 42 };

pub const case_1415 = .{ struct {
    const U = union(enum) { a: u8, b: u8 };
    fn bump(p: *u8) void {
        p.* += 1;
    }
    fn read(p: *u8) u8 {
        return p.*;
    }
    pub fn start() u8 {
        var u: U = .{ .a = 2 };
        var sum: u8 = 0;
        var i: u8 = 0;
        while (i < 3) : (i += 1) {
            switch (u) {
                .a => |*p| {
                    p.* += 2;
                    sum += p.*;
                },
                .b => unreachable,
            }
            sum += 1;
        }
        return sum + u.a;
    }
}.start, 29 };

pub const case_1416 = .{ struct {
    fn Slot(comptime T: type) type {
        return struct { n: T, label: []const u8 };
    }
    fn make(comptime s: []const u8) [s.len]Slot(u8) {
        return .{ .{ .n = 7, .label = "first" }, .{ .n = 35, .label = "last" } };
    }
    const slots = make("ab");
    fn number(n: u8) u8 {
        return n;
    }
    fn Field(comptime T: type, comptime row: Slot(T)) type {
        return if (row.n == 7) u8 else u16;
    }
    fn read(comptime T: type, comptime rows: []const Slot(T)) u8 {
        var sum: u8 = 0;
        inline for (rows) |row| {
            const n = @sizeOf(Field(T, row));
            sum += n;
        }
        return sum;
    }
    pub fn start() u8 {
        return read(u8, &slots);
    }
}.start, 3 };

pub const case_1417 = .{ struct {
    const Rule = union(enum) { empty, bytes: []const u8 };
    const Box = struct { rule: Rule };
    const Table = struct { rows: [2]Rule };
    fn make(src: *const Box) Table {
        var table = Table{ .rows = undefined };
        table.rows[1] = src.rule;
        return table;
    }
    fn send() Table {
        const text = "abc";
        const box = Box{ .rule = .{ .bytes = text } };
        return make(&box);
    }
    pub fn run() u8 {
        const table = send();
        return switch (table.rows[1]) {
            .empty => 0,
            .bytes => |b| b[1],
        };
    }
}.run, 98 };

pub const case_1418 = .{ struct {
    inline fn inner(n: u8, out: *u8) error{ Failed, Invalid }!u8 {
        var code: u8 = 2;
        (attempt: {
            try check(n -% 1);
            errdefer add(out, 90);
            const x = read(n) catch |err| {
                break :attempt err;
            };
            defer add(out, 1);
            check(x) catch |err| break :attempt err;
            if (x == 1) {
                code = 5;
                break :attempt error.Small;
            }
            return x;
        }) catch {
            out.* += code;
            return error.Failed;
        };
    }
    fn read(n: u8) error{Empty}!u8 {
        if (n == 0) return error.Empty;
        return n;
    }
    fn check(n: u8) error{Invalid}!void {
        if (n == 3) return error.Invalid;
    }
    fn add(out: *u8, n: u8) void {
        out.* += n;
    }
    fn run(n: u8, out: *u8) error{ Failed, Invalid }!u8 {
        return inner(n, out);
    }
    pub fn start() u8 {
        var out: u8 = 0;
        const a = run(0, &out) catch out;
        const b = run(1, &out) catch out;
        const c = run(3, &out) catch out;
        const d = run(4, &out) catch out;
        const success = run(9, &out) catch return 0;
        if (a != 2 or b != 8 or c != 11 or d != 11 or out != 12) return 1;
        return success;
    }
}.start, 9 };

pub const case_1419 = .{ struct {
    const Box = struct { view: []const u8 };
    fn set(b: *Box, parts: []const []const u8) void {
        b.view = parts[1];
    }
    pub fn start() u8 {
        var b = Box{ .view = "!" };
        apply(set, &b, "*Z");
        return b.view[0];
    }
    fn apply(cb: *const fn (*Box, []const []const u8) void, b: *Box, x: []const u8) void {
        _ = cb;
        set(b, &.{ "", x });
    }
}.start, 42 };

pub const case_1420 = .{ struct {
    const Task = struct { cb: u32, set: u32 = 0, result: ?u32 = null };
    fn put(s: []?Task, i: usize, t: Task) void {
        s[i] = t;
    }
    fn clear(s: []?Task, i: usize) void {
        s[i] = null;
    }
    fn sum(s: []const ?Task) u32 {
        var n: u32 = 0;
        for (s) |t| {
            if (t) |x| n += x.cb + x.set + (x.result orelse 0) else n += 1;
        }
        return n;
    }
    pub fn start() u8 {
        var a: [3]?Task = .{ null, null, null };
        if (sum(&a) != 3) return 1;
        put(&a, 1, .{ .cb = 20, .result = 5 });
        put(&a, 2, .{ .cb = 9, .set = 7 });
        if (sum(&a) != 42) return 2;
        clear(&a, 2);
        if (sum(&a) != 27) return 3;
        put(&a, 0, .{ .cb = 16 });
        return @intCast(sum(&a));
    }
}.start, 42 };

pub const case_1421 = .{ struct {
    fn scan(x: u8) u32 {
        var n: u32 = 0;
        const y = inline for ([_]u8{ 1, 2, 3 }) |a| {
            n = n * 10 + a;
            switch (x) {
                a => {
                    n += 1;
                    break x;
                },
                else => {},
            }
        } else 9;
        return n * 10 + y;
    }
    pub fn answer() u32 {
        return scan(2) * 10000 + scan(0);
    }
}.answer, 1321239 };

pub const case_1422 = .{ struct {
    fn bits(comptime T: type) u16 {
        return @bitSizeOf(T);
    }
    pub fn start() u8 {
        return @intCast(bits(i5) + bits(u65) + bits(u128));
    }
}.start, 198 };

pub const case_1423 = .{ struct {
    const R = struct { n: u8 };
    fn get(x: u8) error{ Skip, Retry, Stop }!R {
        if (x == 1) return error.Skip;
        if (x == 2) return error.Retry;
        if (x == 0) return error.Stop;
        return .{ .n = x };
    }
    fn run(xs: []const u8) !u8 {
        var sum: u8 = 0;
        for (xs) |x| {
            const r: R = get(x) catch |err| switch (err) {
                error.Skip => continue,
                error.Retry => retry: {
                    const y = x + 3;
                    defer sum += 1;
                    break :retry try get(y);
                },
                else => |e| return e,
            };
            sum += r.n;
        }
        return sum;
    }
    pub fn start() u8 {
        return run(&.{ 1, 2, 36 }) catch 0;
    }
}.start, 42 };

pub const case_1424 = .{ struct {
    fn id(p: *const f64) *const f64 {
        return p;
    }
    fn use(x: f64, original: *f64) u8 {
        const copy: *const f64 = &x;
        const alias = id(original);
        original.* = 0.75;
        if (alias.* != 0.75) return 1;
        if (id(copy) == original or id(&x).* != 0.25) return 0;
        return 42;
    }
    pub fn start() u8 {
        var n: f64 = 0.25;
        return use(n, &n);
    }
}.start, 42 };

pub const case_1425 = .{ struct {
    const Store = struct { gen: u64, n: u8 };
    const H = struct { store: ?*Store };
    var count: u8 = 0;
    var picks: u8 = 0;
    fn next() u8 {
        count += 1;
        return 30 + count;
    }
    fn pick(h: *H) ?*Store {
        picks += 1;
        return h.store;
    }
    fn set(h: *H) void {
        (h.store orelse return).n = next();
    }
    fn set2(h: *H) void {
        (pick(h) orelse return).n += next();
    }
    pub fn start() u8 {
        var h: H = .{ .store = null };
        set(&h);
        if (count != 0) return 1;
        var a: Store = .{ .gen = 1, .n = 0 };
        h.store = &a;
        set(&h);
        if (a.n != 31 or count != 1) return 2;
        a.n = 8;
        set2(&h);
        if (picks != 1 or count != 2) return 3;
        return a.n + 2;
    }
}.start, 42 };

pub const case_1426 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 198, b, c = 29, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 139 };

pub const case_1427 = .{ struct {
    fn f(x: anyerror) u8 {
        return switch (x) {
            error.A => 2,
            error.C => 5,
            else => 7,
        };
    }
    pub fn pick() u8 {
        return f(error.A) + 2 * f(error.B) + 4 * f(error.C);
    }
}.pick, 36 };

pub const case_1428 = .{ struct {
    const platform = @import("std");
    const size: comptime_int = choose(@import("builtin").cpu);
    pub fn answer() u8 {
        return size + 1;
    }
    fn choose(c: platform.Target.Cpu) u16 {
        return switch (c.arch) {
            .arm, .x86_64 => 41,
            else => @compileError("wrong arm"),
        };
    }
}.answer, 42 };

pub const case_1429 = .{ struct {
    fn parse(comptime bytes: []const u8) u8 {
        if (bytes.len == 0) return 3;
        if (bytes.len != 2 or bytes[0] != 0) return 1;
        return bytes[1];
    }
    fn read(comptime text: []const u8) u8 {
        const view = text[1..4][1..3];
        const copy = view.*;
        const empty = text[2..2].*;
        const a = comptime parse(&copy);
        const b = comptime parse(view);
        const c = comptime parse(&empty);
        return a + b + c;
    }
    pub fn start() u8 {
        return read("xy\x00Az");
    }
}.start, 133 };

pub const case_1430 = .{ struct {
    inline fn f(x: u32) u32 {
        return x;
    }
    pub fn start() u32 {
        const args = .{42.0};
        return @call(.never_tail, f, args);
    }
}.start, 42 };

pub const case_1431 = .{ struct {
    const Mode = enum { a, b, c };
    const Info = struct { mode: ?Mode = null, other: ?Mode = .b, n: u8 = 3 };
    fn defaults(v: anytype) u8 {
        const info = @typeInfo(@TypeOf(v)).@"struct";
        var n: u8 = 0;
        inline for (info.field_names, info.field_types, info.field_attrs) |name, T, attrs| {
            n *= 2;
            if (attrs.default_value_ptr) |ptr| {
                const default: *const T = @ptrCast(@alignCast(ptr));
                if (@field(v, name) == default.*) n += 1;
            }
        }
        return n;
    }
    pub fn start() u8 {
        var v: Info = .{};
        if (defaults(v) != 7) return 1;
        v.mode = .a;
        if (defaults(v) != 3) return 2;
        v = .{ .other = null };
        if (defaults(v) != 5) return 3;
        v.other = .c;
        return if (defaults(v) == 5) 42 else 4;
    }
}.start, 42 };

pub const case_1432 = .{ struct {
    const State = struct { n: u8, saved: []u8 = undefined };
    const Handle = struct { ctx: *anyopaque };
    const Reader = struct { ctx: *anyopaque, bytes: [2]u8 };
    const Result = struct { value: u8 };
    fn read(h: Handle, r: *Reader) error{Empty}!Result {
        const state: *State = @ptrCast(@alignCast(r.ctx));
        const other: *State = @ptrCast(@alignCast(h.ctx));
        return .{ .value = state.n + other.n + r.bytes[1] };
    }
    fn clear(r: *Reader) void {
        r.bytes[1] = 0;
    }
    fn run() u8 {
        var state = State{ .n = 4 };
        var other = State{ .n = 7 };
        var r = Reader{ .ctx = &state, .bytes = .{ 12, 31 } };
        defer clear(&r);
        const result = read(.{ .ctx = &other }, &r) catch unreachable;
        return result.value;
    }
    pub fn start() u8 {
        return comptime run();
    }
}.start, 42 };

pub const case_1433 = .{ struct {
    const Named = struct { n: u32, s: []const u8 };
    fn two(a: []const u8, b: []const u8) [2]Named {
        return .{ .{ .n = 1, .s = a[1..] }, .{ .n = 2, .s = b[2..] } };
    }
    fn views(a: []const u8, b: []const u8) [2][]const u8 {
        return .{ a[1..], b[2..] };
    }
    fn known(comptime v: []const u8) usize {
        return v[0];
    }
    fn halves(comptime v: []const u8) [2][]const u8 {
        return .{ v[1..], v };
    }
    const file = two(&k, &k);
    pub fn start() u8 {
        const j: [4]u8 = .{ 7, 8, 9, 10 };
        const r = comptime two(&j, &k);
        const v = comptime views(&j, &k);
        if (r[0].s.ptr != j[1..].ptr or r[0].s.ptr == k[1..].ptr) return 1;
        if (v[0].ptr != r[0].s.ptr or v[1].ptr != file[1].s.ptr) return 2;
        inline for (r, v, 0..) |x, y, i| {
            const want = if (i == 0) j[1..].ptr else k[2..].ptr;
            if (x.s.ptr != want or y.ptr != want) return 3;
            if (known(x.s) != 8 + i or known(y) != 8 + i) return 4;
        }
        const h = comptime halves("abcd");
        if (h[1][1..].ptr != h[0].ptr) return 5;
        return @intCast(file[0].s.len + file[1].s[1] + 29);
    }
    const k: [4]u8 = .{ 7, 8, 9, 20 };
}.start, 52 };

pub const case_1434 = .{ struct {
    fn read(t: anytype) u8 {
        if (t.len != 4 or t[0] != u8 or t[2] != noreturn or !t[3]) return 0;
        return t[1];
    }
    pub fn main() u8 {
        var n: u8 = 42;
        const t = .{u8} ++ .{n} ++ .{ noreturn, true };
        if (&t.@"1" == &n) return 0;
        n = 7;
        return read(t);
    }
}.main, 42 };

pub const case_1435 = .{ struct {
    fn Args(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var fields: [params.len]type = undefined;
        inline for (params, 0..) |arg, i| fields[i] = arg.?;
        return @Tuple(&fields);
    }
    fn add(n: usize, dest: *usize) void {
        dest.* += n;
    }
    fn run(f: anytype, args: Args(@TypeOf(f))) void {
        const A = @TypeOf(args);
        const C = struct {
            fn invoke(ctx: *const anyopaque) void {
                const a: *const A = @ptrCast(@alignCast(ctx));
                @call(.auto, f, a.*);
            }
        };
        C.invoke(@ptrCast(&args));
    }
    const Handle = struct { ctx: *anyopaque };
    const Box = struct { n: usize };
    const Options = struct { bias: usize };
    var saved: usize = 0;
    fn read(h: Handle) usize {
        const n: *usize = @ptrCast(@alignCast(h.ctx));
        return n.*;
    }
    pub fn start() usize {
        var n: usize = 30;
        var box = Box{ .n = 5 };
        const h = Handle{ .ctx = &n };
        const opts = Options{ .bias = 7 };
        run(update, .{ h, &box, opts });
        return box.n;
    }
    inline fn update(h: Handle, box: *Box, opts: Options) void {
        box.n += read(h) + opts.bias;
        saved = @intFromPtr(box);
    }
}.start, 42 };

pub const case_1436 = .{ struct {
    const A = u6;
    fn next(comptime T: type, x: T) T {
        var y: T = x;
        y +%= 1;
        return y;
    }
    fn flip(comptime T: type, x: T) T {
        var y: T = x;
        y = !y;
        return y;
    }
    pub fn start() u8 {
        if (!flip(bool, false)) return 0;
        return @as(u8, next(u5, 31)) + next(A, 31);
    }
}.start, 32 };

pub const case_1437 = .{ struct {
    fn check(comptime S: type, n: S, comptime D: type, expected: D) u8 {
        const x: D = @intCast(n);
        return @intFromBool(x == expected);
    }
    pub fn start() u8 {
        return check(i127, 1 << 125, u140, 1 << 125);
    }
}.start, 1 };

pub const case_1438 = .{ struct {
    fn run(input: u8) u8 {
        const S = struct {
            n: u8 = input,
            fn get() u8 {
                return input;
            }
            fn safe() u8 {
                return if (false) input else 7;
            }
        };
        return S.safe();
    }
    pub fn start() u8 {
        return run(42);
    }
}.start, 7 };

pub const case_1439 = .{ struct {
    fn bump() u16 {
        const S = struct {
            var a: [2]u16 = .{ 7, 10 };
            var b: [2]u16 = .{ 8, 50 };
            const view: []u16 = &a;
        };
        const Alias = S;
        @memmove(Alias.view, &[2]u16{ 4, S.a[1] + 1 });
        return S.a[1] + S.b[1];
    }
    pub fn start() u16 {
        return bump() + bump();
    }
}.start, 123 };

pub const case_1440 = .{ struct {
    fn Box(comptime Writer: type) type {
        return struct {
            const Self = @This();
            data: [2]u8,
            pub fn read() Self {
                return initial;
            }
            pub fn last() u8 {
                return initial.data[1];
            }
            const initial: Self = init: {
                var b: Self = undefined;
                Writer.fill(&b.data);
                break :init b;
            };
        };
    }
    const Ops = struct {
        fn fill(out: *[2]u8) void {
            out[0] = 7;
            out[1] = 35;
        }
    };
    const B = Box(Ops);
    pub fn start() u8 {
        const b = B.read();
        return b.data[0] + B.last();
    }
}.start, 42 };

pub const case_1441 = .{ struct {
    const Index = enum(u8) { a = 3, b = 39 };
    const Data = union(enum) { pair: struct { Index, Index }, none };
    fn run(is_range: bool, data: Data, value: Index) u8 {
        const range: [2]Index = if (is_range) data.pair else undefined;
        const nodes: []const Index = if (is_range) &range else &.{value};
        var sum: u8 = 0;
        for (nodes) |item| sum += @backingInt(item);
        return sum;
    }
    pub fn start() u8 {
        return run(true, .{ .pair = .{ .a, .b } }, .a) + run(false, .none, .a);
    }
}.start, 45 };

pub const case_1442 = .{ struct {
    const T = extern struct { size: usize, next: [*c]T = null };
    const U = extern struct { size: usize };
    var a: T = .{ .size = 20 };
    var b: T = .{ .size = 19, .next = &a };
    const fixed: T = .{ .size = 1 };
    var other: U = .{ .size = 1 };
    var p: [*c]T = &a;
    fn load(x: [*c]T) usize {
        return x.*.size;
    }
    pub fn start() u8 {
        p.*.size += 1;
        const l = p;
        l.*.size += 1;
        if (p.*.next != null) return @intCast(load(p));
        p = &b;
        return @intCast(p.*.size + p.*.next.*.size + 2);
    }
}.start, 43 };

pub const case_1443 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            const Value = T;
            values: [2]Value,
            fn get(self: @This(), i: usize) Value {
                return self.values[i];
            }
        };
    }
    pub fn start() u8 {
        const table = Table([]const u8){ .values = .{ "bad", "a*" } };
        return table.get(1)[1];
    }
}.start, 42 };

pub const case_1444 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            fn alignment() usize {
                return 32;
            }
            fn check() u8 {
                var r: struct { x: [3]u8 align(alignment()) } = .{ .x = @splat(0) };
                if (@intFromPtr(&r.x) % alignment() != 0) return 1;
                return @sizeOf(@TypeOf(r));
            }
        };
        return S.check();
    }
}.start, 32 };

pub const case_1445 = .{ struct {
    fn Buffer(comptime T: type) type {
        return struct {
            data: [2]T,
            fn first(self: @This()) ?usize {
                var i: usize = 0;
                const word = for (self.data) |v| {
                    if (v != 0) break v;
                    i += 128;
                } else return null;
                return i + @ctz(word);
            }
        };
    }
    pub fn start() usize {
        var a = Buffer(u128){ .data = @splat(0) };
        if (a.first() != null) return 1;
        a.data[1] = @as(u128, 1) << 70;
        return a.first() orelse 2;
    }
}.start, 198 };

pub const case_1446 = .{ struct {
    const R = struct { n: u8, name: []const u8 };
    fn run(comptime T: type) []const *const R {
        const names = @typeInfo(T).@"struct".decl_names;
        var ptrs: [names.len]*const R = undefined;
        for (names, 0..) |name, i| ptrs[i] = &@field(T, name);
        const final = ptrs;
        return &final;
    }
    pub fn start() u8 {
        const list = comptime run(Items);
        if (list[0] != &Items.a) return 0;
        return list[0].n - list[1].n + list[1].name[2];
    }
    const Items = struct {
        pub const a: R = .{ .n = 42, .name = "xyz" };
        pub const b: R = .{ .n = 4, .name = "abd" };
    };
}.start, 138 };

pub const case_1447 = .{ struct {
    const R = struct { x: u8 };
    const Other = struct { x: u8 };
    fn read(p: ?*const *const *const R) u8 {
        if (p == null) return 7;
        return p.?.*.*.x;
    }
    fn pass(p: *const *const *const R) u8 {
        return read(p);
    }
    pub fn start() u8 {
        const r = R{ .x = 35 };
        const p = &r;
        const q = &p;
        return read(null) + pass(&q);
    }
}.start, 42 };

pub const case_1448 = .{ struct {
    fn address(comptime data: []const u8) *const []const u8 {
        return &struct {
            const held: []const u8 = data;
        }.held;
    }
    pub fn start() u8 {
        const word = "abab";
        return if (address(word[0..2]) == address(word[0..2])) 31 else 43;
    }
}.start, 31 };

pub const case_1449 = .{ struct {
    fn Row(comptime T: type) type {
        return struct { text: []const T };
    }
    fn make(comptime input: []const u8) [2]Row(u8) {
        return .{ .{ .text = input[2..4] }, .{ .text = input[1..] } };
    }
    fn read(rows: []const Row(u8)) u8 {
        if (rows[0].text.ptr != rows[1].text.ptr + 1) return 1;
        return rows[0].text[1];
    }
    pub fn start() u8 {
        return read(&comptime make("abc*e"));
    }
}.start, 42 };

pub const case_1450 = .{ struct {
    const S = struct {
        foo: void,
        fn init() !@This() {
            return .{ .foo = {} };
        }
    };
    fn check() !void {
        var z: S = undefined;
        (&z).* = try S.init();
    }
    pub fn start() u8 {
        check() catch return 1;
        return 42;
    }
}.start, 42 };

pub const case_1451 = .{ struct {
    fn f(x: i4) i64 {
        return x -% 1;
    }
    pub fn start() i64 {
        return f(-8);
    }
}.start, 7 };

pub const case_1452 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            n: u8,
            state: union { small: struct { bytes: [T.width]u8 }, large: struct { word: struct { a: u64 } } },
        };
    }
    const Key = struct {
        pub const width = 2;
        n: u8,
    };
    const Item = union(enum) { data: Box(Key), none };
    pub fn start() u8 {
        var item = @unionInit(Item, "data", .{ .n = 7, .state = undefined });
        switch (item) {
            .data => |*p| {
                p.state = .{ .small = .{ .bytes = .{ 11, 35 } } };
                const ptr = &p.state.small;
                return p.n + ptr.bytes[1];
            },
            .none => return 1,
        }
    }
}.start, 42 };

pub const case_1453 = .{ struct {
    const Mode = union(enum) { save, drop, invalid };
    const State = struct {
        save: bool,
        trace: u8,
        fn mode(s: *State) Mode {
            return if (s.save) .save else .drop;
        }
        fn mark(s: *State, n: u8) void {
            s.trace = s.trace * 10 + n;
        }
    };
    fn run(s: *State, active: bool, fail: bool) error{Stop}!void {
        defer s.mark(4);
        if (active) {
            defer switch (s.mode()) {
                .save => s.trace = s.trace * 10 + 2,
                .drop => s.mark(3),
                .invalid => unreachable,
            };
            defer s.mark(1);
            defer s.save = fail;
            if (fail) return error.Stop;
            return;
        }
    }
    pub fn start() u8 {
        var s = State{ .save = true, .trace = 0 };
        run(&s, true, false) catch return 1;
        if (s.trace != 134) return 2;
        s.trace = 0;
        if (run(&s, true, true)) |_| return 3 else |_| {}
        return s.trace;
    }
}.start, 124 };

pub const case_1454 = .{ struct {
    const E = error{Full};
    fn attempt(n: u8) E!void {
        if (n == 0) return error.Full;
    }
    fn update(p: *u8, n: u8) void {
        attempt(n) catch |e| switch (e) {
            error.Full => {
                p.* = 4;
                return;
            },
        };
        p.* = 2;
    }
    pub fn start() u8 {
        var x: u8 = 0;
        update(&x, 0);
        const first = x;
        update(&x, 1);
        return first * 10 + x;
    }
}.start, 42 };

pub const case_1455 = .{ struct {
    const T = extern struct { pad: u32 = 9, size: u32, elements: [*c][*c]T = null };
    var self: T = .{ .size = 40, .elements = &link };
    var link: [*c]T = &self;
    pub fn start() u8 {
        const cells = self.elements;
        _ = &cells;
        self.elements.*[0].size += 1;
        self.elements.*[0].size = self.elements.*[0].size + 2;
        return @intCast(if (self.pad == 9) self.size else 1);
    }
}.start, 43 };

pub const case_1456 = .{ struct {
    fn Make(comptime T: type) type {
        const U = struct { a: T, b: bool };
        return U;
    }
    fn Other(comptime T: type) type {
        const U = struct { a: T, b: bool };
        return U;
    }
    fn same(x: anytype, y: anytype) u8 {
        const equal = @TypeOf(x) == @TypeOf(y);
        return switch (@TypeOf(x)) {
            @TypeOf(y) => if (equal) 1 else 8,
            else => if (equal) 9 else 2,
        };
    }
    pub fn start() u8 {
        var a: Make(u8) = undefined;
        var b: Make(i8) = undefined;
        var p: ?*Make(u8) = null;
        var q: ?*Make(i8) = null;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_1457 = .{ struct {
    const Node = union(enum) { n: usize, children: []const Node };
    fn List(comptime T: type) type {
        return struct {
            items: []T,
            fn first(self: *@This()) *T {
                return &self.items[0];
            }
            fn put(self: *@This(), item: T) void {
                self.first().* = item;
            }
        };
    }
    fn make(n: usize) error{Bad}!Node {
        return .{ .n = n };
    }
    pub fn start() usize {
        var storage: [1]Node = undefined;
        var list = List(Node){ .items = &storage };
        list.put(make(42) catch return 1);
        return storage[0].n;
    }
}.start, 42 };

pub const case_1458 = .{ struct {
    fn units(n: usize) usize {
        return n;
    }
    fn alignment(comptime T: type) usize {
        return comptime units(@alignOf(T));
    }
    fn update(comptime T: type, p: *T) void {
        if (alignment(T) != 4) return;
        p.* = @bitCast(@byteSwap(@as(u24, @bitCast(p.*))));
    }
    pub fn start() u8 {
        const R = packed struct(u24) { b: u8, n: u16 };
        var r = R{ .b = 0x12, .n = 0x2a34 };
        update(R, &r);
        if (r.n != 0x1234) return 1;
        return r.b;
    }
}.start, 42 };

pub const case_1459 = .{ struct {
    pub fn start() u32 {
        return comptime blk: {
            var v = @Vector(2, u32){ 0, 17 };
            v %= @Vector(2, u32){ 1, 5 };
            break :blk v[1];
        };
    }
}.start, 2 };

pub const case_1460 = .{ struct {
    const std = @import("std");
    const builtin = @import("builtin");
    const choice: std.builtin.CallingConvention = switch (builtin.mode) {
        .safe, .fast => .@"inline",
        .debug, .small => .c,
    };
    fn plus(n: u8) callconv(choice) u8 {
        return n + 2;
    }
    pub fn start() u8 {
        const f: *const fn (u8) callconv(.c) u8 = &plus;
        return f(40);
    }
}.start, 42 };

pub const case_1461 = .{ struct {
    const Slot = packed struct { x: u8, y: u8 };
    fn run(comptime T: type) u8 {
        var slots: [3]T = undefined;
        slots[0] = .{ .x = 5, .y = 7 };
        slots[1] = .{ .x = 9, .y = 11 };
        @memmove(slots[1..], slots[0..2]);
        @memcpy(slots[0..1], slots[2..]);
        return slots[1].x + slots[0].y;
    }
    pub fn start() u8 {
        return run(Slot);
    }
}.start, 16 };

pub const case_1462 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 254, b, c = 5, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 243 };

pub const case_1463 = .{ struct {
    noinline fn add(comptime T: type, x: T, y: T) T {
        return x +% y;
    }
    noinline fn sub(comptime T: type, x: T, y: T) T {
        return x -% y;
    }
    fn same(x: anytype, y: @TypeOf(x)) bool {
        return x == y;
    }
    fn check(comptime T: type, x: T, y: T, z: T) u8 {
        const sum = add(T, x, z);
        const diff = sub(T, y, z);
        if (!same(sum, -85070591730234615865843651857942052858) or !same(diff, 85070591730234615865843651857942052857)) return 1;
        if ((comptime add(T, 85070591640090573182947340035433338998, 90144042682896311822508713872)) != -85070591730234615865843651857942052858) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(i127, 85070591640090573182947340035433338998, -85070591640090573182947340035433338999, 90144042682896311822508713872);
    }
}.start, 42 };

pub const case_1464 = .{ struct {
    const V = @Vector(4, u32);
    fn scale(x: V, comptime n: comptime_int) V {
        return x << @splat(n);
    }
    fn update(a: *V) void {
        a.* = scale(a.*, 1);
    }
    pub fn start() u32 {
        const x: V = .{ 3, 5, 7, 11 };
        var y = @shuffle(u32, x, undefined, [_]i32{ 2, 3, 0, 1 });
        update(&y);
        return y[1];
    }
}.start, 22 };

pub const case_1465 = .{ struct {
    fn put(comptime N: usize, out: *[3][2]@Vector(N, u64)) void {
        out[2][1] = @splat(42);
    }
    fn get(comptime N: usize, in: *const [3][2]@Vector(N, u64)) u8 {
        return @intCast(in[2][1][1]);
    }
    pub fn start() u8 {
        var b: [3][2]@Vector(2, u64) = undefined;
        put(2, &b);
        return get(2, &b);
    }
}.start, 42 };

pub const case_1466 = .{ struct {
    const Item = struct { n: u8 };
    fn put(n: anytype, out: ?*?*Item, src: ?*Item) u8 {
        if (out) |p| p.* = src;
        return n;
    }
    pub fn start() u8 {
        var t = Item{ .n = 40 };
        var v: ?*Item = null;
        const a = put(@as(u8, 2), null, &t);
        _ = put(a, &v, &t);
        const r = v orelse return 1;
        _ = put(a, &v, null);
        if (v != null) return 3;
        return r.n + a;
    }
}.start, 42 };

pub const case_1467 = .{ struct {
    fn check(n: u8) u8 {
        const U = union(enum) {
            x: u128,
            y: [17]u8,
            fn read(v: @This()) !void {
                if (v.x != 7) return error.Bad;
            }
        };
        U.read(.{ .x = n }) catch return 2;
        const u = U{ .x = 18446744073709551619 };
        if (u.x != 18446744073709551619) return 0;
        if (@alignOf(U) != 16) return 1;
        return @sizeOf(U);
    }
    pub fn start() u8 {
        return check(7);
    }
}.start, 32 };

pub const case_1468 = .{ struct {
    const first = true;
    pub fn start() u8 {
        const n = 13;
        const A = struct {
            inline fn run(x: u8) u8 {
                return n + x;
            }
        };
        const B = struct {
            inline fn run(x: u8) u8 {
                return n - x;
            }
        };
        const f = if (first) &A.run else &B.run;
        const alias = f;
        return alias(5);
    }
}.start, 18 };

pub const case_1469 = .{ struct {
    const E = enum(i5) { a = -3, b = 9 };
    fn check(i: i128) u8 {
        const e: E = @fromBackingInt(@intCast(i));
        return if (e == .a) 42 else 1;
    }
    pub fn start() u8 {
        return check(-3);
    }
}.start, 42 };

pub const case_1470 = .{ struct {
    const n: usize = 3;
    fn map(a: [n]u8, comptime yes: bool) [n]u8 {
        if (yes) return a;
        return @splat(0);
    }
    pub fn start() u8 {
        const result = map(.{ 11, 19, 42 }, true);
        return result[2];
    }
}.start, 42 };

pub const case_1471 = .{ struct {
    fn Box(comptime V: type) type {
        return struct {
            const View = struct { vals: []V };
            inline fn read() usize {
                comptime {
                    var vals: [3]V = undefined;
                    vals = .{ .red, .green, .blue };
                    const a = View{ .vals = &vals };
                    const b = View{ .vals = &vals };
                    vals = .{ .blue, .red, .green };
                    return @backingInt(a.vals[0]) + @backingInt(b.vals[2]);
                }
            }
        };
    }
    pub fn start() usize {
        const E = @Enum(u8, .exhaustive, &.{ "red", "green", "blue" }, &.{ 3, 7, 12 });
        return Box(E).read();
    }
}.start, 19 };

pub const case_1472 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const Pixel = struct { a: u8, b: u8 };
            fn empty(p: ?[]const Pixel) bool {
                const bytes: [*]allowzero const u8 = @ptrCast(p);
                return @intFromPtr(bytes) == 0;
            }
        };
        return @intFromBool(S.empty(null));
    }
}.start, 1 };

pub const case_1473 = .{ struct {
    const items = make: {
        var a: [7]u16 = undefined;
        for (&a, 0..) |*x, i| {
            x.* = @intCast(i * i * 301 + 17);
        }
        defer a[5] = 0;
        break :make a;
    };
    pub fn main() u16 {
        return items[5];
    }
}.main, 7542 };

pub const case_1474 = .{ struct {
    const Cell = struct { text: []const u8 };
    const Align = enum { right, left };
    fn Row(comptime n: usize) type {
        return [n]Cell;
    }
    fn Table(comptime n: usize) type {
        return struct {
            header: ?Row(n) = null,
            rows: []const Row(n),
            alignments: [n]Align = @splat(.left),
            fn left(self: @This(), i: usize) bool {
                return self.alignments[i] == .left;
            }
        };
    }
    pub fn start() u8 {
        const row = [_]Cell{ .{ .text = "one" }, .{ .text = "two" } };
        const t = Table(2){ .header = row, .rows = &.{row} };
        const u = Table(2){ .rows = &.{}, .alignments = .{ .left, .right } };
        if (!t.left(1) or u.left(1)) return 1;
        if (t.header) |h| return h[1].text[0] - t.rows[0][0].text[0];
        return 2;
    }
}.start, 5 };

pub const case_1475 = .{ struct {
    const Model = struct { n: u8 };
    const Other = struct { n: u8 };
    const Data = struct {
        const alpha: Model = .{ .n = 17 };
        const beta: Model = .{ .n = 25 };
    };
    fn a() ?*const Model {
        return &Data.alpha;
    }
    fn b() ?*const Model {
        return &Data.beta;
    }
    fn wrong() ?*const Other {
        return null;
    }
    pub fn start() u8 {
        return choose(1) + choose(2) + choose(3);
    }
    fn choose(which: u8) u8 {
        if (switch (which) {
            3 => null,
            1 => a(),
            else => b(),
        }) |m| return m.n;
        return 0;
    }
}.start, 42 };

pub const case_1476 = .{ struct {
    const Entry = struct { fd: u8, open: bool = true };
    fn get(e: ?*Entry, n: u8) !*Entry {
        if (n == 0) return error.Closed;
        return e orelse error.Invalid;
    }
    fn close(e: ?*Entry, n: u8, closed: *u8) !void {
        const p = get(e, n) catch |err| switch (err) {
            error.Closed => return,
            else => return err,
        };
        p.open = false;
        closed.* += p.fd;
    }
    fn count(e: ?*Entry, n: u8, closed: *u8) !u8 {
        const p = get(e, n) catch |err| switch (err) {
            error.Closed => return 0,
            else => return err,
        };
        closed.* += p.fd;
        return 1;
    }
    pub fn start() u8 {
        var closed: u8 = 0;
        var a: Entry = .{ .fd = 20 };
        close(&a, 0, &closed) catch return 1;
        if (!a.open or closed != 0) return 2;
        close(&a, 1, &closed) catch return 3;
        if (a.open) return 4;
        if (close(null, 1, &closed)) |_| return 5 else |err| if (err != error.Invalid) return 6;
        const x = count(&a, 0, &closed) catch return 7;
        const y = count(&a, 1, &closed) catch return 8;
        if (count(null, 1, &closed)) |_| return 9 else |err| if (err != error.Invalid) return 10;
        return closed + x + y * 2;
    }
}.start, 42 };

pub const case_1477 = .{ struct {
    fn check() u8 {
        var a: [4][2]u16 = undefined;
        @memset(&a, .{ 300, 7 });
        @memset(a[1..3], .{ a[1][1], a[1][0] });
        if (a[0][0] != 300 or a[2][0] != 7 or a[3][1] != 7) return 1;
        @memset(a[1..], a[1]);
        if (a[3][1] != 300) return 2;
        const S = struct { x: u32, y: u8 };
        var b: [3]S = undefined;
        @memset(@as([]S, &b), .{ .x = @intCast(500), .y = 11 });
        @memset(b[0..2], .{ .x = b[0].x + 1, .y = 13 });
        if (b[1].x != 501 or b[0].y != 13 or b[2].y != 11) return 3;
        @memset(&b, b[1]);
        if (b[2].x != 501 or b[2].y != 13) return 4;
        return 42;
    }
    pub fn main() u8 {
        return check();
    }
}.main, 42 };

pub const case_1478 = .{ struct {
    const Node = struct { x: u16, y: u16 };
    fn Table(comptime T: type) type {
        return struct { items: []Node, count: T };
    }
    fn init(items: []Node) Table(u8) {
        return .{ .items = items, .count = 1 };
    }
    pub fn start() u8 {
        var nodes = [_]Node{.{ .x = 3, .y = 41 }};
        const t = init(&nodes);
        return @intCast(t.items[0].y + t.count);
    }
}.start, 42 };

pub const case_1479 = .{ struct {
    fn apply(comptime op: fn (anytype) anyerror!u8, n: u8) anyerror!u8 {
        return try op(n);
    }
    fn read(x: anytype) anyerror!u8 {
        if (x == 3) return error.Bad;
        return x + 7;
    }
    pub fn start() u8 {
        return (apply(read, 4) catch 1) + (apply(read, 3) catch 19);
    }
}.start, 30 };

pub const case_1480 = .{ struct {
    const Mode = enum { automatic, fixed, off };
    const State = union(enum) {
        none,
        count: u8,
        pub const initial: State = .{ .count = 7 };
    };
    fn pick(mode: ?Mode, n: u8) u8 {
        const state: State = if (mode) |m| switch (m) {
            .automatic => .initial,
            .fixed => .{ .count = n },
            .off => .none,
        } else .{ .count = n + 1 };
        return switch (state) {
            .none => 3,
            .count => |v| v,
        };
    }
    pub fn start() u8 {
        if (pick(.automatic, 9) != 7 or pick(.off, 13) != 3) return 1;
        return pick(.fixed, 30) + pick(null, 11);
    }
}.start, 42 };

pub const case_1481 = .{ struct {
    const U = union(enum) { a: u8, b: u8 };
    const R = extern struct { ptr: *const U };
    const Out = extern union { n: u8, long: u32 };
    const Other = extern union { n: u8, long: u32 };
    fn get(p: *const U, o: *Out) void {
        o.n = p.a + 1;
    }
    fn sum(rs: []R) u8 {
        var buf: [2]Out = undefined;
        var result: u8 = 0;
        for (rs, buf[0..rs.len]) |*r, *out| {
            get(r.ptr, out);
            result = result * 2 + out.n;
        }
        return result;
    }
    pub fn main() u8 {
        var a: U = .{ .a = 3 };
        var b: U = .{ .a = 11 };
        var rs = [2]R{ .{ .ptr = &a }, .{ .ptr = &b } };
        return sum(&rs);
    }
}.main, 20 };

pub const case_1482 = .{ struct {
    const data = [_]u8{ 11, 39, 13, 8 };
    const View = struct { bytes: []const u8 };
    const T = struct {
        view: View,
        pub const initial: T = init: {
            const buf: []const u8 = &data;
            break :init .{ .view = .{ .bytes = buf[1..1] } };
        };
    };
    pub fn start() u8 {
        const t: T = .initial;
        if (@intFromPtr(t.view.bytes.ptr) != @intFromPtr(&data[1])) return 1;
        return 39 + @as(u8, @intCast(t.view.bytes.len));
    }
}.start, 39 };

pub const case_1483 = .{ struct {
    const U = union(enum) { n: u8, child: *U };
    fn link(a: *U, b: *U) u8 {
        var root = U{ .n = 40 };
        var cursor = &root;
        a.* = cursor.*;
        cursor.* = .{ .child = a };
        cursor = a;
        b.* = cursor.*;
        cursor.* = .{ .child = b };
        if (root != .child or a.* != .child) return 0;
        return b.n + 2;
    }
    pub fn run() u8 {
        var a: U = undefined;
        var b: U = undefined;
        return link(&a, &b);
    }
}.run, 42 };

pub const case_1484 = .{ struct {
    fn Plan(comptime T: type) type {
        return struct {
            const result = blk: {
                var widths: [2]i16 = undefined;
                widths[0] = -261;
                widths[1] = 300 + @sizeOf(T);
                break :blk .{ .widths = widths };
            };
            fn cost(n: i16) i16 {
                comptime var sum: i16 = 0;
                inline for (result.widths) |w| sum += w;
                return sum * n;
            }
        };
    }
    pub fn start() i16 {
        return Plan(u64).cost(2);
    }
}.start, 94 };

pub const case_1485 = .{ struct {
    const unrelated = 0;
    noinline fn count(comptime T: type, x: T) u8 {
        switch (@typeInfo(T)) {
            .@"struct" => return 1 + visit(x.next),
            .optional => if (x) |p| return visit(p) else return 0,
            .pointer => return visit(x.*),
            else => return 100,
        }
    }
    inline fn visit(x: anytype) u8 {
        return count(@TypeOf(x), x);
    }
    pub fn main() u8 {
        const Node = struct { next: ?*const @This() };
        const a: Node = .{ .next = &.{ .next = null } };
        return visit(a);
    }
}.main, 2 };

pub const case_1486 = .{ struct {
    fn probe(comptime T: type) usize {
        var n: usize = 2;
        outer: {
            switch (@typeInfo(T)) {
                .pointer => |ptr| if (ptr.size == .slice) break :outer,
                else => {},
            }
            n += 3;
        }
        return n;
    }
    pub fn main() usize {
        return probe([]const u8) * 10 + probe([*]const u8);
    }
}.main, 25 };

pub const case_1487 = .{ struct {
    const Text = struct {
        s: []const u8,
        fn cat(comptime a: Text, comptime b: Text) Text {
            return .{ .s = a.s ++ b.s };
        }
    };
    fn raw(comptime s: []const u8) Text {
        return .{ .s = s };
    }
    fn message(comptime T: type) Text {
        const result: Text = switch (@typeInfo(T)) {
            .bool => raw("z"),
            else => raw("a").cat(raw("b")).cat(raw("c")),
        };
        return result;
    }
    pub fn start() u8 {
        const t = comptime message(u8);
        return if (t.s.len == 3 and t.s[1] == 'b' and t.s[2] == 'c') 42 else 0;
    }
}.start, 42 };

pub const case_1488 = .{ struct {
    const alignment: usize = 8;
    fn view(comptime T: type, items: []align(8) T, comptime a: usize) error{Empty}![]align(if (a == 0) @alignOf(T) else a) T {
        return items;
    }
    pub fn start() usize {
        var x: [2]u32 align(8) = .{ 3, 5 };
        const a = view(u32, &x, 0) catch unreachable;
        const b = view(u32, &x, 0) catch unreachable;
        const c = view(u32, &x, alignment) catch unreachable;
        return a[0] + b[1] + @typeInfo(@TypeOf(c)).pointer.attrs.@"align".?;
    }
}.start, 16 };

pub const case_1489 = .{ struct {
    fn Buffer(comptime n: usize) type {
        return struct { data: [n]u8 };
    }
    fn Page(comptime width: usize) type {
        const Storage = Buffer(width * 2);
        return struct {
            const Self = @This();
            buf: Storage,
            pub fn init() Self {
                return .{ .buf = .{ .data = @splat(5) } };
            }
        };
    }
    const A = Page(3);
    pub fn start() usize {
        const a = A.init();
        return a.buf.data.len + a.buf.data[5];
    }
}.start, 11 };

pub const case_1490 = .{ struct {
    fn Buffer(comptime n: usize) type {
        var element = u8;
        _ = &element;
        const T = element;
        return struct { data: [n]T };
    }
    pub fn start() u8 {
        var b: Buffer(5) = undefined;
        b.data[4] = 42;
        return b.data[4];
    }
}.start, 42 };

pub const case_1491 = .{ struct {
    const rows = .{ .{ -1.25, 3.5, -4.75 }, .{ 0.0, -7.75, 7.75 } };
    fn diff(x: anytype, y: anytype) @TypeOf(x, y) {
        return x - y;
    }
    pub fn start() u8 {
        inline for (rows) |row| {
            const a: f128, const b: f128, const c: f128 = row;
            if (diff(a, b) != c or diff(0.0, c) != -c) return 1;
        }
        return 42;
    }
}.start, 42 };

pub const case_1492 = .{ struct {
    inline fn cast(comptime R: type, comptime T: type, x: T) R {
        return @floatCast(x);
    }
    fn run(x: f16) u8 {
        const a = cast(@Vector(2, f80), @Vector(2, f16), .{ x, -0.0 });
        const b = cast(@Vector(2, f128), @Vector(2, f80), a);
        const c = cast(@Vector(2, f32), @Vector(2, f128), b);
        if (@as(u32, @bitCast(c[1])) != 0x80000000) return 1;
        return @intFromFloat(c[0]);
    }
    pub fn start() u8 {
        return run(42.5);
    }
}.start, 42 };

pub const case_1493 = .{ struct {
    const E = enum { x, y };
    fn n(comptime T: type) usize {
        return @sizeOf(T);
    }
    pub fn start() u32 {
        var r: ?E = .y;
        _ = &r;
        const v = .{ .b = r, .a = @as(u8, 1) };
        return comptime n(@TypeOf(v));
    }
}.start, 2 };

pub const case_1494 = .{ struct {
    const Canvas = struct {
        const Self = @This();
        width: usize,
        pub fn draw(_: *const Self, _: u32) void {}
    };
    inline fn check(comptime T: type, comptime name: []const u8) bool {
        return @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
    }
    pub fn start() u8 {
        return if (check(Canvas, "draw")) 42 else 1;
    }
}.start, 42 };

pub const case_1495 = .{ struct {
    const A = enum(u8) { write = 42 };
    const B = enum(u8) { write = 42 };
    fn take(x: A) u8 {
        return @backingInt(x);
    }
    pub fn start() u8 {
        return take(A.write);
    }
}.start, 42 };

pub const case_1496 = .{ struct {
    const Color = union(enum) { index: u8, default };
    const Style = struct { reverse: bool, fg: Color };
    fn read(s: Style) u8 {
        return switch (s.fg) {
            .index => |n| n,
            .default => 2,
        };
    }
    fn check(x: bool) u8 {
        var n: u8 = 0;
        var i: u8 = 0;
        while (i < 2) : (i += 1) {
            const style: Style = .{ .reverse = x, .fg = if (x and i == 0) .{ .index = 19 } else .default };
            n += read(style);
        }
        return n;
    }
    pub fn start() u8 {
        return check(true) + check(false);
    }
}.start, 25 };

pub const case_1497 = .{ struct {
    fn check(x: bool) u8 {
        return if (x) 42 else 7;
    }
    fn pick(comptime T: type, comptime v: T) u8 {
        return comptime check(v[128]);
    }
    pub fn main() u8 {
        return pick(@Vector(129, bool), .{ false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, true });
    }
}.main, 42 };

pub const case_1498 = .{ struct {
    const Scope = struct { n: u8 };
    fn pick(has: bool, invalid: bool, root: *Scope) u8 {
        var inner: Scope = undefined;
        const ptr: *Scope = scope: {
            const token = if (has) blk: {
                break :blk root.n + 1;
            } else if (invalid) {
                return 13;
            } else break :scope root;
            inner = .{ .n = token };
            root.n += 2;
            break :scope &inner;
        };
        return ptr.n;
    }
    pub fn start() u8 {
        var root: Scope = .{ .n = 41 };
        if (pick(false, false, &root) != 41 or pick(false, true, &root) != 13) return 1;
        if (pick(true, true, &root) != 42) return 2;
        return root.n;
    }
}.start, 43 };

pub const case_1499 = .{ struct {
    fn Row(comptime T: type, comptime n: u8) type {
        return struct { cells: [n]T };
    }
    fn Page(comptime T: type, comptime width: u8) type {
        return struct {
            const Line = Row(T, width);
            fn read(line: Line) u8 {
                return @intCast(line.cells[width - 1] + @sizeOf(T) * width);
            }
        };
    }
    pub fn start() u8 {
        const line: Row(Item, 3) = .{ .cells = .{ 1, 4, 9 } };
        return Page(Item, 3).read(line);
    }
    const Item = u16;
}.start, 15 };

pub const case_1500 = .{ struct {
    const Item = struct { n: u8 };
    fn pick(k: u8) u8 {
        const items: []const Item = switch (k) {
            0, 4 => &.{.{ .n = if (k == 0) 12 else 24 }},
            1, 2 => (&[_]Item{ .{ .n = 9 }, .{ .n = 30 } })[if (k == 1) 1 else 0..],
            5, 6 => {
                const v = k + 27;
                switch (k) {
                    5 => return v,
                    else => return 7,
                }
            },
            else => &.{ .{ .n = 30 }, .{ .n = 9 } },
        };
        return items[0].n;
    }
    pub fn start() u8 {
        if (pick(2) != 9 or pick(3) != 30 or pick(4) != 24) return 1;
        if (pick(5) != 32 or pick(6) != 7) return 2;
        return pick(0) + pick(1);
    }
}.start, 42 };

pub const case_1501 = .{ struct {
    const Value = extern union { n: u32, m: u64 };
    fn set(p: *?[]Value, v: []Value) void {
        p.* = v;
    }
    fn sum(p: *const ?[]Value) u32 {
        var t: u32 = 0;
        if (p.*) |s| for (s) |v| {
            t += v.n;
        };
        return t;
    }
    pub fn start() u8 {
        var a: [2]Value = .{ .{ .n = 20 }, .{ .n = 22 } };
        var o: ?[]Value = null;
        if (sum(&o) != 0) return 1;
        set(&o, &a);
        return @intCast(sum(&o));
    }
}.start, 42 };

pub const case_1502 = .{ struct {
    const Item = struct { key: u64, value: u64 };
    const State = struct { u: ?union(enum) { missing, items: []Item } };
    fn run(s: *const State) u64 {
        const items: []const Item = switch (s.u.?) {
            .missing => return 42,
            .items => |v| v,
        };
        return items[items.len - 1].value;
    }
    const Raw = extern struct { ptr: usize, len: usize, tag: usize, present: usize };
    pub fn answer() u64 {
        var items = [_]Item{ .{ .key = 1, .value = 7 }, .{ .key = 2, .value = 9 } };
        var data = Raw{ .ptr = @intFromPtr(&items), .len = 2, .tag = 1, .present = 1 };
        return run(@ptrCast(&data));
    }
}.answer, 9 };

pub const case_1503 = .{ struct {
    fn write(p: []align(4) u8) void {
        if (p.len != 0) p[0] += 10;
    }
    fn writePtr(p: [*]align(4) u8) void {
        p[0] += 20;
    }
    fn weak(p: []u8, i: usize) void {
        writePtr(@alignCast(p[i * 4 ..].ptr));
    }
    pub fn main() u8 {
        var a = [_]u32{ 7, 13 };
        const bytes: []align(4) u8 = @ptrCast(&a);
        weak(bytes, 1);
        return bytes[4];
    }
}.main, 33 };

pub const case_1504 = .{ struct {
    fn take(comptime T: type, x: T, ok: bool) error{Bad}!T {
        if (!ok) return error.Bad;
        return x;
    }
    pub fn start() u8 {
        const text = take([]const u8, "abc", true) catch return 1;
        if (text.len != 3 or text[1] != 'b') return 2;
        var buf = [_]u8{ 3, 4 };
        const bytes = take([]u8, &buf, true) catch return 3;
        bytes[1] = 42;
        _ = take([]const u8, "abc", false) catch return buf[1];
        return 5;
    }
}.start, 42 };

pub const case_1505 = .{ struct {
    const A = extern struct { a: u8 };
    const B = extern struct { b: u8 };
    fn read(comptime T: type, header: T) u8 {
        switch (T) {
            A => return header.a,
            else => return header.b,
        }
    }
    pub fn start() u8 {
        return read(A, .{ .a = 40 }) + read(B, .{ .b = 2 });
    }
}.start, 42 };

pub const case_1506 = .{ struct {
    fn choose(change: bool) bool {
        const E = error{ X, Y, Z };
        var x = E.Y;
        if (change) x = error.X;
        const result = switch (x) {
            error.Y => error.B,
            error.X => error.A,
            error.Z => unreachable,
        };
        return result == error.A;
    }
    fn read(n: u8) anyerror![]const u8 {
        return switch (n) {
            0 => "hi",
            1 => "hello",
            else => error.Bad,
        };
    }
    fn size(n: u8) usize {
        return (read(n) catch return 35).len;
    }
    pub fn start() usize {
        if (!choose(true) or choose(false)) return 0;
        return size(0) + size(1) + size(2);
    }
}.start, 42 };

pub const case_1507 = .{ struct {
    const Pick = union(enum) { a: u32, b: u32 };
    fn choose(n: u32) error{Missing}!u8 {
        const pick: Pick = label: {
            const x = n + 1;
            break :label if (n == 1) .{ .a = x } else if (n == 2) .{ .b = x } else return error.Missing;
        };
        return switch (pick) {
            .a => |a| @intCast(a),
            .b => |b| @intCast(b * 10),
        };
    }
    pub fn start() u8 {
        return (choose(1) catch 0) + (choose(2) catch 0) + (choose(0) catch 10);
    }
}.start, 42 };

pub const case_1508 = .{ struct {
    fn lane(comptime A: type, a: *const A) u8 {
        if (@typeInfo(A).array.child != ?*const u8) unreachable;
        return if (a[2] == null) a[1].?.* else 0;
    }
    fn read(t: anytype) u8 {
        if (@TypeOf(t[0]) != @Vector(0, bool)) unreachable;
        const v = @typeInfo(@TypeOf(t[1])).vector;
        const a: [v.len]v.child = t[1];
        return lane(@TypeOf(a), &a);
    }
    pub fn start() u8 {
        return read(.{ @Vector(0, bool){}, @Vector(3, ?*const u8){ &4, &73, null } });
    }
}.start, 73 };

pub const case_1509 = .{ struct {
    fn read(v: anytype) u8 {
        const info = @typeInfo(@TypeOf(v)).@"struct";
        if (info.field_types[0] != comptime_int) unreachable;
        const a: *const comptime_int = @ptrCast(@alignCast(info.field_attrs[0].default_value_ptr.?));
        if (a.* != (1 << 130) + 11 or v.neg != -((1 << 130) + 4)) unreachable;
        return v.pos + v.neg;
    }
    pub fn start() u8 {
        return read(.{ .pos = 1361129467683753853853498429727072845835, .neg = -1361129467683753853853498429727072845828 });
    }
}.start, 7 };

pub const case_1510 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { value: T };
    }
    fn wrap(v: anytype) Box(@TypeOf(v)) {
        return .{ .value = v };
    }
    noinline fn get(v: ?[]const u8) u8 {
        const b = wrap(v);
        const str = b.value orelse return 3;
        return if (str.len == 0) 2 else str[0];
    }
    pub fn start() u8 {
        return get(null) + get("") + get("%");
    }
}.start, 42 };

pub const case_1511 = .{ struct {
    const Size = enum { small, big };
    fn Byte(comptime size: Size) type {
        return packed struct {
            const bits: usize = switch (size) {
                .small => 4,
                .big => 16,
            };
            pub const Int = @Int(.unsigned, bits);
            x: Int,
        };
    }
    pub const A = Byte(.big);
    pub const B = Byte(.small);
    const U = union(enum) { a: A, b: B };
    fn Box(comptime T: type) type {
        return struct {
            fn size() u8 {
                return @sizeOf(T);
            }
        };
    }
    fn read(u: U) u8 {
        return switch (u) {
            inline else => |v| Box(@TypeOf(v)).size(),
        };
    }
    pub fn start() u8 {
        return read(.{ .a = .{ .x = 5 } }) * 20 + read(.{ .b = .{ .x = 3 } });
    }
}.start, 41 };

pub const case_1512 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const Node = struct {
                children: []?Node,
                data: ?u8,
                fn new() Node {
                    return Node{ .children = undefined, .data = null };
                }
            };
        };
        const n = S.Node.new();
        return if (n.data == null) 42 else 0;
    }
}.start, 42 };

pub const case_1513 = .{ struct {
    fn stop() noreturn {
        unreachable;
    }
    fn read(value: ?usize) usize {
        const n = value orelse stop();
        return n + 1;
    }
    pub fn start() usize {
        return read(41);
    }
}.start, 42 };

pub const case_1514 = .{ struct {
    pub fn start() u8 {
        const Items = enum(u8) { one = 5, two = 37 };
        const array = [_]Items{ .one, .two };
        if (array[0] != .one or array[1] != .two) return 1;
        return @backingInt(array[0]) + @backingInt(array[1]);
    }
}.start, 42 };

pub const case_1515 = .{ struct {
    var n: u8 = 0;
    fn fail() !u8 {
        if (n == 0) {
            errdefer n += 1;
            return error.Inner;
        }
        return error.Bad;
    }
    pub fn start() u8 {
        return fail() catch n;
    }
}.start, 1 };

pub const case_1516 = .{ struct {
    const Score = struct {
        points: u8,
        const initial = Score{ .points = 21 };
        fn sub(self: Score, other: Score) Score {
            return .{ .points = self.points - other.points };
        }
        fn remaining(a: Score) Score {
            return initial.sub(a);
        }
    };
    pub fn start() u8 {
        return Score.remaining(.{ .points = 7 }).points;
    }
}.start, 14 };

pub const case_1517 = .{ struct {
    const R = struct { x: u8, y: u16 };
    fn rows() []const R {
        return &[_]R{ R{ .x = 8, .y = 257 }, R{ .x = 42, .y = 513 } };
    }
    pub fn start() u8 {
        const items = rows();
        return if (items[0].y == 257 and items[1].y == 513) items[1].x else 0;
    }
}.start, 42 };

pub const case_1518 = .{ struct {
    const T = u64;
    fn find(n: T, count: *u32) !?T {
        count.* += 1;
        if (n == 1) return error.Failed;
        if (n == 0) return null;
        return n;
    }
    fn run(x: ?T, n: T, count: *u32) !T {
        const value = x orelse try find(n, count) orelse return error.Missing;
        return value;
    }
    pub fn answer() u64 {
        var count: u32 = 0;
        const a = run(7, 1, &count) catch return 1;
        const b = run(null, 9, &count) catch return 2;
        const c = run(null, 0, &count) catch |err| switch (err) {
            error.Missing => @as(u32, 13),
            else => return 3,
        };
        const d = run(null, 1, &count) catch |err| switch (err) {
            error.Failed => @as(u32, 17),
            else => return 4,
        };
        return a + b + c + d + count;
    }
}.answer, 49 };

pub const case_1519 = .{ struct {
    const Message = struct {
        const Header = extern struct { tag: Tag, bytes: u32 };
        const Tag = enum(u32) { a, b };
    };
    pub fn start() usize {
        return @sizeOf(Message.Header);
    }
}.start, 8 };

pub const case_1520 = .{ struct {
    fn a() u8 {
        return 7;
    }
    fn b() u8 {
        return 9;
    }
    fn flag(same: bool) u8 {
        return if (same) 10 else 20;
    }
    fn check(p: *const fn () u8) u8 {
        var q = &a;
        _ = &q;
        var copy: *const fn () u8 = q;
        copy = p;
        if (copy != p or &a != q) return 0;
        if (p == q and a == p) return 1;
        return if (q != p and p != &a) 2 else 0;
    }
    pub fn answer() u8 {
        const alias = a;
        const addr = comptime &a == &alias;
        const same = flag(comptime x: {
            break :x a == alias;
        });
        if (addr != (same == 10)) return 0;
        return check(alias) + same;
    }
}.answer, 11 };

pub const case_1521 = .{ struct {
    const Value = union(enum) { empty, text: []const u8 };
    fn get(input: []const u8, meta: []const u32) Value {
        return .{ .text = b: {
            const off, const len = meta[0..2].*;
            break :b input[off..][0..len];
        } };
    }
    pub fn start() u8 {
        const v = get("x(abc", &.{ 1, 2 });
        return v.text[0] + @as(u8, @intCast(v.text.len));
    }
}.start, 42 };

pub const case_1522 = .{ struct {
    const State = struct {
        source: []const u8,
        hits: u32,
        fn deinit(s: *State) void {
            s.hits = 0;
        }
    };
    fn Map(comptime V: type) type {
        return struct {
            const Self = @This();
            v: ?V,
            fn get(m: Self, n: u32) ?V {
                if (n == 0) return null;
                return m.v;
            }
        };
    }
    const H = struct {
        files: Map(State),
        fn f(h: *H, n: u32) error{Oom}!?[]const u8 {
            if (n > 1) {
                if (h.files.get(n)) |state| {
                    return try pick(&state, n);
                }
            }
            return null;
        }
    };
    fn pick(s: *const State, n: u32) error{Oom}![]const u8 {
        if (n == 9) return error.Oom;
        return s.source[0..n];
    }
    pub fn start() u8 {
        var h: H = .{ .files = .{ .v = .{ .source = "abcd", .hits = 1 } } };
        if ((h.f(1) catch return 1) != null) return 2;
        if (h.f(9)) |_| return 3 else |_| {}
        const v = (h.f(3) catch return 4) orelse return 5;
        return @intCast(39 + v.len);
    }
}.start, 42 };

pub const case_1523 = .{ struct {
    pub fn start() u8 {
        var buf = [_]u8{ 3, 4 };
        const opt: ?[]u8 = tail(&buf);
        if (opt == null) return 7;
        const bytes = opt.?;
        bytes[0] = 42;
        return buf[1];
    }
    fn tail(_: []u8) ?[]u8 {
        return null;
    }
}.start, 7 };

pub const case_1524 = .{ struct {
    const R = struct { n: u8 };
    fn pick(x: ?u8, a: *const R, b: *const R) u8 {
        var n: u8 = 1;
        const ptr: *const R = blk: {
            const v = x orelse break :blk a;
            n = v + 1;
            break :blk b;
        };
        return ptr.n + n;
    }
    pub fn start() u8 {
        const a = R{ .n = 3 };
        const b = R{ .n = 10 };
        return pick(null, &a, &b) + pick(27, &a, &b);
    }
}.start, 42 };

pub const case_1525 = .{ struct {
    fn Make(comptime T: type) type {
        return struct { a: T };
    }
    fn Other(comptime T: type) type {
        return struct { a: T };
    }
    fn pick(comptime T: type) u8 {
        return switch (Make(T)) {
            Other(u8) => 3,
            Make(u16) => 2,
            Make(u8) => 1,
            else => 4,
        };
    }
    pub fn start() u8 {
        const x: u8 = switch (Make(u8)) {
            Other(u8) => 3,
            Make(u16) => 2,
            Make(u8) => 1,
            else => 4,
        };
        return x * 125 + pick(u8) * 25 + pick(u16) * 5 + pick(i8);
    }
}.start, 164 };

pub const case_1526 = .{ struct {
    fn read(comptime T: type, a: T, b: T) u8 {
        switch (@typeInfo(@TypeOf(a))) {
            .pointer => |ptr| switch (ptr.size) {
                .one => switch (@typeInfo(ptr.child)) {
                    .optional => return pair(a.*, b.*),
                    .@"struct" => return a.*.n,
                    .pointer => return b.*[1],
                    else => return 1,
                },
                else => return 2,
            },
            .optional => |opt| switch (@typeInfo(opt.child)) {
                .pointer => {
                    if (a != null) return pair(a.?, a.?);
                    if (b != null) return pair(b.?, b.?);
                    return 7;
                },
                else => return 3,
            },
            else => return 4,
        }
    }
    inline fn pair(a: anytype, b: anytype) u8 {
        return read(@TypeOf(a, b), a, b);
    }
    pub fn main() u8 {
        const R = struct { n: u8 };
        const O = struct { x: *const ?*const R, y: *const ?*const R, z: *const ?*const []const u8 };
        const r: O = .{ .x = &&.{ .n = 11 }, .y = &null, .z = &&"bc" };
        return pair(r.y, r.x) + pair(r.y, r.y) + pair(r.z, r.z);
    }
}.main, 117 };

pub const case_1527 = .{ struct {
    pub fn start() u8 {
        const Items = enum(i16) { one = -513, two = 1025 };
        const array = [_]Items{ .one, .two, .one };
        var index: usize = 1;
        _ = &index;
        if (@sizeOf([3]Items) != 6) return 1;
        if (@backingInt(array[index]) != 1025) return 2;
        if (@backingInt(array[2]) != -513) return 3;
        var sum: i16 = 0;
        for (array) |item| sum += @backingInt(item);
        if (sum != -1) return 5;
        return if (array[0] == Items.one) 42 else 4;
    }
}.start, 42 };

pub const case_1528 = .{ struct {
    const raw: u32 = 0x7fc01234;
    const magnitude = @abs(@as(f32, @bitCast(raw)));
    fn infinity() f64 {
        return @bitCast(@as(u64, 0xfff0000000000000));
    }
    fn check(bits: u64) u8 {
        const x: f64 = @bitCast(bits);
        if (@as(u64, @bitCast(@abs(x))) != 0x7ff8000000001234) return 1;
        const inf = comptime @abs(infinity());
        if (@as(u64, @bitCast(inf)) != 0x7ff0000000000000) return 2;
        const zero: f32 = comptime @abs(-0.0);
        if (@as(u32, @bitCast(zero)) != 0) return 3;
        const nan = comptime @abs(@as(f32, @bitCast(@as(u32, 0xffc01234))));
        if (@as(u32, @bitCast(nan)) != 0x7fc01234) return 4;
        return topByte();
    }
    fn topByte() u8 {
        return @truncate(@as(u32, @bitCast(magnitude)) >> 24);
    }
    pub fn start() u8 {
        return check(0xfff8000000001234);
    }
}.start, 127 };

pub const case_1529 = .{ struct {
    fn bump(n: usize) usize {
        return n + 1;
    }
    fn Indexer(comptime E: type) type {
        const n = @typeInfo(E).@"enum".field_names.len;
        _ = bump(bump(n));
        return struct {
            const count: comptime_int = n * 100;
            fn value(i: usize) usize {
                return i + count;
            }
        };
    }
    fn Table(comptime E: type, comptime T: type) type {
        return struct {
            const Index = Indexer(E);
            const len = Index.count;
            const Self = @This();
            values: [Index.count]T,
            fn init() Self {
                var result: Self = .{ .values = undefined };
                inline for (0..len) |i| {
                    const v = comptime Index.value(i);
                    result.values[i] = @intCast(v);
                }
                return result;
            }
        };
    }
    const Key = enum { one, two, three };
    const table: Table(Key, u16) = .init();
    pub fn start() u8 {
        return @intCast(table.values[2] - 260);
    }
}.start, 42 };

pub const case_1530 = .{ struct {
    const lib = struct {
        pub const Item = struct { x: u8 };
    };
    const Holder = struct { item: *lib.Item = undefined, n: u8 };
    fn wrap(p: *lib.Item) !Holder {
        return .{ .item = p, .n = 42 };
    }
    pub fn start() u8 {
        var i = lib.Item{ .x = 2 };
        var h = wrap(&i) catch return 1;
        h.n -= 2;
        return h.item.x + h.n;
    }
}.start, 42 };

pub const case_1531 = .{ struct {
    pub fn start() usize {
        const U = union {};
        _ = U;
        return 0;
    }
}.start, 0 };

pub const case_1532 = .{ struct {
    const changed = true;
    pub fn start() u8 {
        const S = struct {
            var buf: [3]u8 = undefined;
        };
        S.buf[@sizeOf(u16)..][0] = 43;
        return S.buf[2];
    }
}.start, 43 };

pub const case_1533 = .{ struct {
    const Node = struct { next: ?*Node = null, value: u8 };
    var a = Node{ .value = 5 };
    var b = Node{ .value = 11 };
    fn bump(p: *Node) void {
        p.value += 1;
    }
    fn choose(head: ?*Node, other: *Node, swap: bool) u8 {
        const first: *Node, const last: *const Node = pair: {
            if (swap) break :pair .{ other, head.? };
            break :pair .{ head.?, other };
        };
        bump(first);
        return last.value;
    }
    pub fn start() u8 {
        return choose(&a, &b, true) + choose(&a, &b, false);
    }
}.start, 17 };

pub const case_1534 = .{
    struct {
        const Row = struct { set: []const u16 = &.{}, by: u16 };
        const rows = [_]Row{ .{ .set = &.{ 1, 2 }, .by = 3 }, .{ .set = &.{}, .by = 7 }, .{ .set = &.{5}, .by = 2 } };
        fn sum(comptime set: []const u16, comptime by: u16) u16 {
            var n: u16 = 0;
            for (set) |x| n += x * by;
            return n;
        }
        fn total() u16 {
            var n: u16 = 0;
            for (rows, 0..) |row, i| {
                const same = row;
                const set: []const u16 = same.set;
                var by = same.by;
                if (i == 2) by += 1;
                n += sum(set, by); // 9, 0, 15
            }
            return n;
        }
        const got = total();
        pub fn start() u8 {
            return @intCast(got + 18);
        }
    }.start,
    42,
};

pub const case_1535 = .{ struct {
    fn shift() u8 {
        return 64;
    }
    noinline fn rank(comptime T: type, comptime a: T, comptime b: T) u8 {
        if (a < b) return 1;
        return if (a == b) 2 else 3;
    }
    pub fn start() u8 {
        return rank(i65, -1 << 64, 0) * 10 + rank(u65, 0, 0) +
            rank(u65, 1 << shift(), 1 << 64) + rank(u65, 18446744073709551616, 1 << 64);
    }
}.start, 16 };

pub const case_1536 = .{ struct {
    const Row = struct {
        n: u32,
        mem: ?[]u8,
        const init: Row = .{ .n = 21, .mem = undefined };
    };
    pub fn start() u32 {
        var rows: [2]Row = undefined;
        fill(&rows);
        return rows[0].n + rows[1].n;
    }
    fn fill(rows: []Row) void {
        var buf = [_]u8{1};
        @memset(rows, .{ .n = 21, .mem = &buf });
    }
}.start, 42 };

pub const case_1537 = .{ struct {
    const View = struct { words: []usize };
    const Wrap = struct { view: View };
    const Owner = struct {
        data: [2]usize,
        fn view(self: *Owner) View {
            return .{ .words = self.data[0..] };
        }
    };
    var tmp: usize = 0;
    noinline fn publish(p: *usize) void {
        tmp = @intFromPtr(p);
    }
    var saved: usize = 0;
    fn take(args: anytype) void {
        consume(args[0].view.words);
    }
    pub fn start() usize {
        var x = Owner{ .data = .{ 11, 42 } };
        var scratch: usize = 9;
        publish(&scratch);
        defer tmp = 0;
        take(.{Wrap{ .view = x.view() }});
        return saved;
    }
    noinline fn consume(words: []usize) void {
        saved = words[1];
    }
}.start, 42 };

pub const case_1538 = .{ struct {
    const Model = struct { a: u32, b: u32 };
    fn make(n: u32) error{Bad}!Model {
        if (n == 0) return error.Bad;
        return .{ .a = n, .b = n + 2 };
    }
    fn read(skip: bool, n: u32) error{Bad}!u32 {
        const m = if (skip) undefined else try make(n);
        if (skip) return 9;
        return m.b;
    }
    pub fn start() u32 {
        if ((read(true, 0) catch unreachable) != 9) return 1;
        if (read(false, 0)) |_| return 2 else |_| {}
        return read(false, 40) catch unreachable;
    }
}.start, 42 };

pub const case_1539 = .{ struct {
    const E = struct { token: u32, extra: union { none: void, offset: usize } = .{ .none = {} } };
    fn read(off: u32) usize {
        const e: E = .{ .token = 2, .extra = .{ .offset = off } };
        return e.token + e.extra.offset;
    }
    pub fn start() usize {
        return read(40);
    }
}.start, 42 };

pub const case_1540 = .{ struct {
    noinline fn add(comptime T: type, x: T, y: T) T {
        return x +% y;
    }
    noinline fn sub(comptime T: type, x: T, y: T) T {
        return x -% y;
    }
    fn same(x: anytype, y: @TypeOf(x)) bool {
        return x == y;
    }
    fn check(comptime T: type, x: T, y: T, z: T) u8 {
        const sum = add(T, x, z);
        const diff = sub(T, y, z);
        if (!same(sum, 0) or !same(diff, 680564733841876926926749214863536422911)) return 1;
        if ((comptime add(T, 680564733841876926926749214863536422911, 1)) != 0) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u129, 680564733841876926926749214863536422911, 0, 1);
    }
}.start, 42 };

pub const case_1541 = .{ struct {
    const Node = struct { next: ?*Node = null, value: u8 };
    var node = Node{ .value = 13 };
    fn choose(head: ?*Node, n: u8) u8 {
        var cur = head;
        var total: u8 = 0;
        while (true) {
            const ptr: ?*Node, const count: u8 = pair: {
                const p = cur orelse break :pair .{ null, 3 };
                const limit = p.value;
                if (limit > n) break :pair .{ p, limit };
                return n;
            };
            total += count;
            const found = ptr orelse return total;
            cur = found.next;
        }
    }
    pub fn start() u8 {
        return choose(&node, 1) + choose(&node, 31);
    }
}.start, 47 };

pub const case_1542 = .{ struct {
    const R = struct { count: u8, saved: []const u8 };
    pub fn start() u8 {
        var r = R{ .count = 0, .saved = "z" };
        forward(&r, "!");
        return r.count + r.saved[0];
    }
    fn forward(r: *R, incoming: []const u8) void {
        var bytes = [_]u8{6};
        consume(incoming, 3, &bytes, r);
    }
    fn consume(incoming: []const u8, comptime bias: u8, local: []const u8, r: *R) void {
        r.count = local[0] + bias;
        r.count += 1;
        r.saved = incoming;
    }
}.start, 43 };

pub const case_1543 = .{ struct {
    fn quota(count: usize) usize {
        return 1000 + count;
    }
    fn fill(rows: anytype, keys: [][]const u8) void {
        keys[0] = rows[0][0];
    }
    const Keys = struct { ptr: [*]const []const u8 };
    inline fn read(comptime rows: anytype) Keys {
        comptime {
            @setEvalBranchQuota(quota(rows.len));
            var keys: [rows.len][]const u8 = undefined;
            fill(rows, &keys);
            const final = keys;
            const result = Keys{ .ptr = &final };
            return result;
        }
    }
    fn make() u8 {
        const Pair = struct { []const u8, u8 };
        comptime var rows: [1]Pair = undefined;
        const bytes = [3]u8{ 17, n, 33 };
        rows[0] = .{ &bytes, 2 };
        const result = read(rows);
        return result.ptr[0][1];
    }
    const Result = struct { ptr: [*]const u8 };
    inline fn freeze() Result {
        comptime {
            var work = [2]u8{ 11, 0 };
            work[1] = make();
            const final = work;
            return .{ .ptr = &final };
        }
    }
    pub fn run() u8 {
        const result = freeze();
        return result.ptr[1];
    }
    const n = 57;
}.run, 57 };

pub const case_1544 = .{ struct {
    fn run(n: u8) u8 {
        var i: u8 = 0;
        while (i < n) {
            switch (i) {
                0 => i += 2,
                2 => i += 1,
                else => unreachable,
            }
        }
        return i;
    }
    pub fn main() u8 {
        return run(3);
    }
}.main, 3 };

pub const case_1545 = .{ struct {
    const State = struct { n: u32 };
    const U = union(enum) {
        old: u8,
        state: State,
        fn replace(p: *U, n: u32) u32 {
            p.* = .{ .state = .{ .n = n } };
            switch (p.*) {
                .old => return 1,
                .state => |v| return v.n,
            }
        }
    };
    pub fn start() u32 {
        var u = U{ .old = 7 };
        const saved = u;
        const observed = u.replace(17);
        if (u != .state) return 2;
        return observed + u.state.n + saved.old;
    }
}.start, 41 };

pub const case_1546 = .{ struct {
    const choice = 4;
    fn wrap(x: u8) callconv(blk: {
        const v: struct { key: u8 } = .{ .key = choice };
        break :blk switch (v.key) {
            3 => .c,
            else => .auto,
        };
    }) struct { n: u8 } {
        return .{ .n = x + 2 };
    }
    pub fn start() u8 {
        return wrap(40).n;
    }
}.start, 42 };

pub const case_1547 = .{ struct {
    const Params = @Union(.auto, enum(u8) { ok, other }, &.{ "ok", "other" }, &.{ u8, void }, &@splat(.{}));
    const Source = struct { x: u8 };
    fn Parser(comptime T: type, comptime S: type) type {
        const Error = if (S == u8) error{Other} else error{Bad};
        return *const fn (S) Error!T;
    }
    fn Box(comptime F: type) type {
        return struct {
            pub fn size() usize {
                return @sizeOf(F);
            }
        };
    }
    pub fn start() usize {
        const M = Box(Parser(Params, *Source));
        return M.size() + 34;
    }
}.start, 42 };

pub const case_1548 = .{ struct {
    const base = 8;
    const R = struct { x: u8 = 11, y: u16 = base + 1 };
    fn explicit() u32 {
        const r: R = .{ .y = 4, .x = 3 };
        return r.x + r.y;
    }
    pub fn main() u32 {
        const a = R{};
        const b: R = .{};
        const c = R{ .x = 2 };
        return a.x + b.y + c.x + c.y + explicit();
    }
}.main, 38 };

pub const case_1549 = .{ struct {
    const List = struct {
        const Node = struct { value: u8 = 0 };
    };
    fn run(T: type, val: *T, node: ?*List.Node) u8 {
        if (node) |n| {
            n.value = val.*;
            return n.value;
        }
        return 2;
    }
    pub fn start() u8 {
        var val: u8 = 40;
        var n: List.Node = .{};
        return run(u8, &val, &n) + run(u8, &val, null);
    }
}.start, 42 };

pub const case_1550 = .{ struct {
    var words: [4]usize = .{ 0, 17, 0, 0 };
    const Mode = enum { other };
    fn List(comptime T: type) type {
        return Inner(T, null);
    }
    fn Inner(comptime T: type, comptime mode: ?Mode) type {
        if (mode) |_| @compileError("bad");
        return struct {
            const Self = @This();
            items: Slice,
            count: usize,
            pub const Slice = if (mode) |_| []align(8) T else []T;
            fn init() Self {
                return Self{ .items = &.{}, .count = 42 };
            }
            fn put(self: *Self, item: T) void {
                const bytes: []u8 = @ptrCast(&words);
                const items: []T = @ptrCast(@alignCast(bytes));
                self.items.ptr = items.ptr;
                self.items.len = 1;
                self.items[0] = item;
            }
            fn pop(self: *Self) ?T {
                if (self.items.len == 0) return null;
                const item = self.items[self.items.len - 1];
                self.items[self.items.len - 1] = undefined;
                self.items.len -= 1;
                words[0] = @intFromPtr(self);
                return item;
            }
        };
    }
    const Value = union(enum) { none, array: A, object: u8 };
    const ns = @This();
    const A = ns.List(Value);
    fn pass(n: anytype, v: Value) !?Value {
        if (n == 0) return null;
        return v;
    }
    fn escape() !Value {
        var a = A.init();
        a.put(Value{ .array = A.init() });
        const v = try pass(@as(u8, 1), a.pop().?) orelse return error.Empty;
        return v;
    }
    pub fn start() u8 {
        const v = escape() catch return 3;
        return @intFromBool(v == .array);
    }
}.start, 1 };

pub const case_1551 = .{ struct {
    fn Make(comptime T: type) type {
        const U = struct {
            a: u8,
            b: bool,
            const tag = T;
        };
        return U;
    }
    fn Other(comptime T: type) type {
        const U = struct {
            a: u8,
            b: bool,
            const tag = T;
        };
        return U;
    }
    fn same(x: anytype, y: anytype) u8 {
        const equal = @TypeOf(x) == @TypeOf(y);
        return switch (@TypeOf(x)) {
            @TypeOf(y) => if (equal) 1 else 8,
            else => if (equal) 9 else 2,
        };
    }
    pub fn start() u8 {
        var a: Make(u8) = undefined;
        var b: Make(i8) = undefined;
        var p: ?*Make(u8) = &a;
        var q: ?*Make(i8) = &b;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_1552 = .{ struct {
    fn get(n: u32) error{ Bad, Large }!u32 {
        if (n > 9) return error.Large;
        return n;
    }
    fn read(n: u32) u32 {
        var count: u32 = 1;
        const value = get(n) catch |err| switch (err) {
            error.Bad => unreachable,
            error.Large => fallback: {
                count += 2;
                break :fallback 7;
            },
        };
        return count * 10 + value;
    }
    pub fn start() u32 {
        if (read(4) != 14 or read(11) != 37) return 1;
        return 42;
    }
}.start, 42 };

pub const case_1553 = .{ struct {
    fn Cell(comptime n: u8) type {
        return struct {
            pub const width = n;
            pub fn read() u8 {
                return n + 1;
            }
        };
    }
    const Options = struct { size: u8 };
    fn Page(comptime opts: Options) type {
        return struct {
            const Entry = Cell(opts.size);
            pub const Reader = struct {
                pub fn read() u8 {
                    return Entry.width + Entry.read();
                }
            };
        };
    }
    const A = Page(.{ .size = 3 });
    pub fn start() u8 {
        return A.Reader.read();
    }
}.start, 7 };

pub const case_1554 = .{ struct {
    const Row = struct { data: []const u8, opt: ?struct { cols: []u8 } };
    const Elem = struct { a: u64, b: Row };
    const labels = @typeInfo(Elem).@"struct".field_names;
    const types = @typeInfo(Elem).@"struct".field_types;
    const attrs = @typeInfo(Elem).@"struct".field_attrs;
    fn count() usize {
        return comptime blk: {
            var sizes: [labels.len]usize = undefined;
            for (types, attrs, 0..) |T, attr, i| {
                sizes[i] = @sizeOf(T) + (attr.@"align" orelse @alignOf(T));
            }
            break :blk sizes[0] + sizes[1] + labels.len;
        };
    }
    pub fn start() usize {
        return count();
    }
}.start, 66 };

pub const case_1555 = .{ struct {
    pub fn start() u8 {
        comptime {
            var x: u32 = undefined;
            const p = @as(*[2]u16, @ptrCast(&x));
            p[0] = 0xcafe;
            p[1] = 0xdead;
            if (x != 0xdeadcafe) unreachable;
        }
        return 42;
    }
}.start, 42 };

pub const case_1556 = .{ struct {
    pub fn start() usize {
        const text: []const u8 = comptime rows: {
            const part = "a.Z";
            const buf: [2][part.len]u8 = @splat(part.*);
            break :rows @ptrCast(&buf);
        };
        for ("a.Za.Z", 0..) |c, i| if (text[i] != c) return i;
        return text.len;
    }
}.start, 6 };

pub const case_1557 = .{ struct {
    const answer = switch (out: {
        var n = 23;
        defer n = 91;
        break :out n;
    }) {
        else => |v| v + 10,
    };
    pub fn start() u8 {
        return answer;
    }
}.start, 33 };

pub const case_1558 = .{ struct {
    const Outer = struct {
        buf: struct {
            n: u16,
            counts: [30]u16,
            pub const reset: @This() = .{ .n = 7, .counts = @splat(3) };
        },
        fn run(o: *Outer) void {
            const p = &o.buf;
            p.* = .reset;
        }
    };
    pub fn start() u16 {
        var o: Outer = .{ .buf = .{ .n = 1, .counts = @splat(2) } };
        o.run();
        return o.buf.n + o.buf.counts[29];
    }
}.start, 10 };

pub const case_1559 = .{ struct {
    fn Make(comptime T: type) type {
        const E = @Enum(u1, .exhaustive, &.{ "a", "b" }, &.{ 0, 1 });
        const U = @Union(.auto, E, &.{ "a", "b" }, &.{ T, u8 }, &.{ .{}, .{} });
        return struct { n: u8, x: ?U };
    }
    fn make() Make(u32) {
        return .{ .n = 42, .x = null };
    }
    pub fn start() u8 {
        const r: Make(u32) = make();
        return r.n;
    }
}.start, 42 };

pub const case_1560 = .{ struct {
    const Outer = struct {
        const Options = struct { n: u8 = 42 };
        const Inner = struct {
            fn read(arg: Options) u8 {
                return arg.n;
            }
        };
    };
    pub fn start() u8 {
        return Outer.Inner.read(.{});
    }
}.start, 42 };

pub const case_1561 = .{ struct {
    pub fn start() u8 {
        const A = enum {
            a,
            pub fn ax() void {}
        };
        const B = enum {
            b,
            pub fn bz() void {}
        };
        const S = struct {
            fn names(comptime T: type) []const [:0]const u8 {
                return @typeInfo(T).@"enum".decl_names;
            }
        };
        const rows = comptime [_][]const [:0]const u8{ S.names(B), S.names(A) };
        return rows[0][0][1] + rows[1][0][0];
    }
}.start, 219 };

pub const case_1562 = .{ struct {
    fn reduce(comptime n: comptime_int, vals: [n]f32) [n - 1]f32 {
        var result: [n - 1]f32 = undefined;
        for (&result, 0..) |*r, i| r.* = vals[i] + vals[i + 1];
        return result;
    }
    pub fn start() u32 {
        const a = reduce(3, .{ 2, 10, 20 });
        return @intFromFloat(reduce(2, a)[0]);
    }
}.start, 42 };

pub const case_1563 = .{ struct {
    fn pick(flag: bool) u32 {
        var a = [3]u32{ 31, 9, 2 };
        const x = if (flag) &a else &.{};
        const y = if (flag) &.{} else &a;
        if (@TypeOf(x) != []const u32 or @TypeOf(y) != []const u32) return 99;
        if (x.len + y.len != 3) return 98;
        if (x.len != 0) return x[1];
        return y[0];
    }
    pub fn start() u32 {
        var a: [3]u32 align(16) = .{ 1, 2, 3 };
        var b: [0]u32 = .{};
        var c: [3:0]u32 = .{ 1, 2, 3 };
        if (@TypeOf(&a, &.{}) != []align(1) const u32) return 1;
        if (@TypeOf(&.{}, &b) != []const u32) return 2;
        if (@TypeOf(&c, &.{}) != []const u32) return 3;
        return pick(true) * 10 + pick(false);
    }
}.start, 121 };

pub const case_1564 = .{ struct {
    const Kind = union(enum) {
        num: u8,
        c,
        const eight: @This() = .{ .num = 8 };
    };
    fn read(k: ?*const Kind) u8 {
        return if (k) |p| switch (p.*) {
            .num => |n| n,
            .c => 30,
        } else 50;
    }
    const typed: Holder = .{ .n = 3 };
    const inferred = Holder{ .n = 5 };
    var cell = Holder{ .n = 7 };
    fn byTyped() u8 {
        return read(typed.k);
    }
    fn byInferred() u8 {
        return read(inferred.k);
    }
    fn byCell() u8 {
        return read(cell.k);
    }
    fn byCopy() u8 {
        const copy = inferred;
        return if (copy.k == typed.k) 1 else 0;
    }
    fn plain() u8 {
        return 1;
    }
    pub fn start() u8 {
        return byTyped() + byInferred() + byCell() + byCopy() + plain();
    }
    const Holder = struct { n: u8 = 1, k: ?*const Kind =
        &base };
    const base: Kind = .{ .num = 2 };
}.start, 8 };

pub const case_1565 = .{ struct {
    const A = enum(u6) {
        word = 2,
        _,
        fn bytes(a: A) usize {
            return @as(usize, 1) << @backingInt(a);
        }
    };
    fn read(comptime a: A, data: []align(a.bytes()) u8) u8 {
        return data[1];
    }
    pub fn start() u8 {
        var b: [2]u8 align(4) = .{ 1, 42 };
        return read(.word, &b);
    }
}.start, 42 };

pub const case_1566 = .{ struct {
    fn pick(first: bool) u8 {
        const a: [][2:7]u8 = &.{};
        const b: []const [2:7]u8 = &.{ .{ 10, 20 }, .{ 15, 30 } };
        const x = if (first) a else b;
        const y = if (first) b else a;
        comptime if (@TypeOf(x) != []const [2:7]u8 or @TypeOf(y) != @TypeOf(x)) unreachable;
        if (x.len != 2 or y.len != 0 or x[0].len != 2) return 1;
        return x[0][1] + x[0][2] + x[1][0];
    }
    pub fn start() u8 {
        return pick(false);
    }
}.start, 42 };

pub const case_1567 = .{ struct {
    const S = struct {
        const Self = @This();
        f: *const fn (?Self) u8,
    };
    fn read(x: ?S) u8 {
        return if (x == null) 13 else 29;
    }
    pub fn start() u8 {
        var x: S = undefined;
        x.f = read;
        return x.f(null) + x.f(x);
    }
}.start, 42 };

pub const case_1568 = .{ struct {
    fn check(comptime T: type, comptime v: T) u8 {
        const With = struct { value: T, n: u1 };
        var w: With = undefined;
        w = .{ .value = v, .n = 0 };
        const S = struct { x: ?T };
        var s: S = .{ .x = null };
        if (s.x == w.value) unreachable;
        s.x = w.value;
        if (s.x != v) unreachable;
        var two: ?struct { T, T } = undefined;
        two = .{ w.value, w.value };
        if (two == null or two.?[0] != v or two.?[1] != w.value) unreachable;
        two = null;
        if (two != null) unreachable;
        return 21;
    }
    pub fn start() u8 {
        const E = enum { only };
        if (comptime check(void, {}) + check(E, .only) != 42) unreachable;
        return check(void, {}) + check(E, .only);
    }
}.start, 42 };

pub const case_1569 = .{ struct {
    const R = struct { x: f80, y: f128 };
    fn read(a: u80, b: u128) u8 {
        var p: R = undefined;
        p.x = @bitCast(a);
        p.y = @bitCast(b);
        return if (p.x == -1.5 and p.y == 3.25) 42 else 1;
    }
    pub fn start() u8 {
        return read(0xbfffc000000000000000, 0x4000a000000000000000000000000000);
    }
}.start, 42 };

pub const case_1570 = .{ struct {
    const Header = struct {
        n: u32,
        data: Data,
        const Data = packed struct(u16) {
            a: A,
            b: bool,
            const A = enum(u15) { _ };
        };
    };
    fn put(memory: []u8, offset: usize) void {
        const p: *Header = @ptrCast(@alignCast(memory[offset..].ptr));
        p.data = .{ .a = @fromBackingInt(@intCast(offset + 0x1230)), .b = true };
    }
    pub fn start() u8 {
        var bytes: [12]u8 align(4) = @splat(3);
        put(&bytes, 4);
        if (bytes[7] != 3 or bytes[10] != 3 or bytes[8] != 0x34) return 0;
        return bytes[9];
    }
}.start, 146 };

pub const case_1571 = .{ struct {
    fn pick(comptime T: type, comptime opts: struct { x: ?T = null }) u8 {
        const p: ?*const anyopaque = if (opts.x) |_| @compileError("present") else &@as(T, null);
        return if (p != null) 42 else 1;
    }
    pub fn start() u8 {
        return pick(?[]const u8, .{});
    }
}.start, 42 };

pub const case_1572 = .{ struct {
    const State = union(enum) { empty, value: u32, other: u32 };
    var pushed: u32 = 0;
    fn push(n: u32) error{Full}!void {
        if (n > 90) return error.Full;
        pushed += n;
    }
    fn run(limit: u32) error{Full}!u32 {
        var cur: State = .{ .value = 1 };
        var total: u32 = 0;
        var i: u32 = 0;
        while (true) : (i += 1) {
            const next: State = switch (i) {
                0 => {
                    if (cur == .value) cur = .{ .other = 4 };
                    try push(i + 3);
                    continue;
                },
                1 => new: {
                    if (cur != .other) break :new .empty;
                    continue;
                },
                2 => {
                    if (limit == 2) return 100;
                    continue;
                },
                3, 4 => |tag| new: {
                    pushed += 1;
                    break :new .{ .value = tag + limit };
                },
                5 => switch (cur) {
                    .value => |v| if (v == 14) .{ .other = 20 } else .empty,
                    else => return 5,
                },
                6 => break,
                else => .empty,
            };
            cur = next;
            total += switch (cur) {
                .value => |v| v,
                .other => |v| v,
                .empty => 1000,
            };
        }
        return total;
    }
    pub fn start() u32 {
        if ((run(2) catch 0) != 100) return 1;
        pushed = 0;
        const n = run(10) catch return 2;
        if (pushed != 5) return 3;
        return if (n == 47) 42 else 4;
    }
}.start, 42 };

pub const case_1573 = .{ struct {
    const Entry = struct { data: [33]u8 };
    fn Table(comptime V: type) type {
        return struct {
            const Header = struct { values: [*]V, size: u32 };
            fn measure(_: @This()) usize {
                return @sizeOf(Header) * 10 + @alignOf(Header);
            }
        };
    }
    pub fn start() usize {
        const table: Table(Entry) = .{};
        return table.measure();
    }
}.start, 168 };

pub const case_1574 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            fn A() type {
                return struct { a: u8 = 5 };
            }
            fn B(comptime n: u8) type {
                return struct { a: u8 = n };
            }
        };
        const x = [_]S.A(){.{}};
        const y = [_]S.B(3){.{}};
        const z = [_]S.B(7){.{}};
        if (@TypeOf(y[0]) != S.B(3)) return 1;
        if (@TypeOf(y[0]) == @TypeOf(z[0])) return 0;
        return x[0].a + y[0].a * 10 + z[0].a;
    }
}.start, 42 };

pub const case_1575 = .{ struct {
    const Row = struct { offset: u64, bytes: []const u8 };
    const Vm = struct { cached: ?Row, current: Row };
    const Raw = extern struct { words: [8]u64 };
    pub fn start() u64 {
        var bytes = [_]u8{ 2, 11 };
        var raw = Raw{ .words = .{ 0, 0, 0, 0, 30, @intFromPtr(&bytes), 2, 0 } };
        return save(@ptrCast(&raw));
    }
    fn save(vm: *Vm) u64 {
        vm.cached = vm.current;
        vm.current.offset = 9;
        return vm.cached.?.offset + vm.cached.?.bytes[1];
    }
}.start, 41 };

pub const case_1576 = .{ struct {
    const big = @sizeOf(usize) == 8;
    const field_name: []const u8 = if (big) "custom" else "unknown";
    pub fn start() u32 {
        return @intCast(field_name.len + 36);
    }
}.start, 42 };

pub const case_1577 = .{ struct {
    pub fn start() u8 {
        const U = union(enum) {
            a: u16,
            b: u32,
            var state: @This() = undefined;
        };
        U.state = .{ .a = 321 };
        if (U.state != .a or U.state.a != 321) return 1;
        U.state = .{ .b = 123456 };
        if (U.state == .a or U.state.b != 123456) return 2;
        return 43;
    }
}.start, 43 };

pub const case_1578 = .{ struct {
    const Tables = struct {
        fn Lookup(comptime alphabet: [64]u8) type {
            return struct {
                const bytes = alphabet;
                pub fn at(i: usize) u8 {
                    return bytes[i];
                }
                pub fn initial() u8 {
                    return alphabet[0];
                }
            };
        }
        const first = Lookup("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".*);
        const second = Lookup("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_".*);
        fn read() u8 {
            return first.initial() + first.at(63);
        }
    };
    pub fn start() u8 {
        return Tables.read() + Tables.second.at(63);
    }
}.start, 207 };

pub const case_1579 = .{ struct {
    pub const Node = struct {
        pub const Index = enum(u32) { root, _ };
        pub const Data = union { pair: struct { Index, Index }, byte: u8 };
    };
    pub fn start() usize {
        return @sizeOf(Node.Data) * 100 + @alignOf(Node.Data);
    }
}.start, 1204 };

pub const case_1580 = .{ struct {
    const Node = struct { next: ?*Node, id: u8 };
    const State = struct { head: ?*Node };
    const Pool = struct { state: State };
    var pool: Pool = .{ .state = .{ .head = null } };
    var node: Node = .{ .next = null, .id = 39 };
    fn run(p: *Pool) u8 {
        var local: Node = .{ .next = null, .id = 1 };
        _ = @atomicRmw(?*Node, &p.state.head, .Xchg, &local, .release);
        return 0;
    }
    pub fn start() u8 {
        return run(&pool);
    }
}.start, 0 };

pub const case_1581 = .{ struct {
    fn Tags(comptime T: type) type {
        return @Enum(u1, .exhaustive, @typeInfo(T).@"struct".field_names, &.{ 0, 1 });
    }
    fn Table(comptime T: type) type {
        return struct {
            const Key = Tags(T);
            const View = struct {
                n: usize,
                fn code(self: View) usize {
                    var sum = self.n;
                    inline for (@typeInfo(Key).@"enum".field_names) |name| {
                        sum += @backingInt(@field(Key, name)) * name.len;
                    }
                    return sum;
                }
            };
            fn read() usize {
                const v: View = .{ .n = 10 };
                return v.code();
            }
        };
    }
    pub fn start() usize {
        return Table(struct { a: u8, beta: u8 }).read();
    }
}.start, 14 };

pub const case_1582 = .{ struct {
    fn read(p: *const u32) u32 {
        return p.*;
    }
    pub fn main() u32 {
        var a = [_]u8{ 13, 2, 3, 4, 5, 7 };
        const bytes: []u8 = a[1..5];
        const words: []align(1) u32 = @ptrCast(bytes);
        words[0] +%= 0x8395a7b9;
        if (a[0] != 13 or a[5] != 7) return 0;
        return @as(u32, a[1]) | (@as(u32, a[2]) << 8) | (@as(u32, a[3]) << 16) | (@as(u32, a[4]) << 24);
    }
}.main, 2291772091 };

pub const case_1583 = .{ struct {
    const T = struct {
        n: u8,
        fn read(t: *const T, x: u8) u8 {
            return t.n + x;
        }
    };
    fn init() T {
        return .{ .n = 18 };
    }
    const table = init();
    inline fn use(x: u8) u8 {
        return table.read(x);
    }
    pub fn start() u8 {
        return use(2) + use(4);
    }
}.start, 42 };

pub const case_1584 = .{ struct {
    fn Box(comptime T: type, comptime op: fn (T) u8) type {
        return struct {
            data: T,
            pub fn get(self: @This()) u8 {
                return op(self.data);
            }
        };
    }
    fn bind(x: anytype, comptime name: @EnumLiteral()) Box(@TypeOf(x), @field(@TypeOf(x), @tagName(name))) {
        return .{ .data = x };
    }
    pub fn start() u8 {
        const Item = struct {
            n: u8,
            pub fn first(x: @This()) u8 {
                return x.n;
            }
            pub fn second(x: @This()) u8 {
                return x.n + 2;
            }
        };
        const x = Item{ .n = 40 };
        const b = bind(x, .first);
        return b.get();
    }
}.start, 40 };

pub const case_1585 = .{ struct {
    const Entry = struct { n: u8 };
    fn run(lo: usize, hi: usize) u8 {
        var entries: [5]?Entry = @splat(null);
        entries[0] = .{ .n = 1 };
        entries[2] = .{ .n = 42 };
        entries[4] = .{ .n = 8 };
        var sum: u8 = 0;
        for (entries[lo..hi]) |entry| {
            if (entry) |e| sum += e.n;
        }
        return sum;
    }
    pub fn start() u8 {
        return run(1, 4) + run(2, 2);
    }
}.start, 42 };

pub const case_1586 = .{ struct {
    const Input = union(enum) {
        number: A,
        pair: B,
        const A = struct {
            pub const Output = u32;
        };
        const B = struct {
            const E = error{ Closed, Full };
            pub const Output = struct { ?E, usize };
        };
        const Out = map: {
            const info = @typeInfo(Input).@"union";
            var types: [info.field_names.len]type = undefined;
            for (info.field_types, &types) |F, *ty| ty.* = F.Output;
            break :map @Union(.auto, info.tag_type.?, info.field_names, &types, &@splat(.{}));
        };
    };
    const Status = error{ Canceled, Wait, Full };
    fn send(code: usize, n: usize) struct { ?Status, usize } {
        if (code == 1) return .{ error.Wait, n };
        if (code == 2) return .{ error.Canceled, n };
        if (code == 3) return .{ error.Full, n };
        return .{ null, n };
    }
    fn run(code: usize, n: usize) error{Canceled}!void {
        done: {
            const r: Input.Out = .{ .pair = pair: {
                const status, const sent = send(code, n);
                if (status) |err| switch (err) {
                    error.Canceled => |e| if (sent == 0) return e else break :pair .{ null, sent },
                    error.Wait => {
                        if (sent != 0) break :pair .{ null, sent };
                        count += 17;
                        break :done;
                    },
                    else => |e| break :pair .{ e, sent },
                };
                break :pair .{ null, sent };
            } };
            if (r.pair.@"0" != null) count += 1000;
            count += r.pair.@"1" + 100;
        }
        count += 25;
    }
    var count: usize = 0;
    pub fn start() usize {
        run(2, 5) catch return 818;
        return count;
    }
}.start, 130 };

pub const case_1587 = .{ struct {
    const base = 4;
    const yes = true;
    fn pick(x: usize) u8 {
        const offset = 2;
        return switch (x) {
            @sizeOf(struct {}) => 1,
            @intCast(base + offset)...2 * 4 => 2,
            else => 3,
        };
    }
    fn score(b: bool) u8 {
        return switch (b) {
            yes => 10,
            false => 20,
        };
    }
    pub fn start() u8 {
        return score(pick(0) == 1) + pick(4) + pick(5) * 2 + pick(8) * 4 + pick(9) * 8;
    }
}.start, 51 };

pub const case_1588 = .{ struct {
    const M = struct {
        const R = extern struct { a: u32, b: u32 };
    };
    fn read(bytes: []u8) u32 {
        const items: []align(1) M.R = @ptrCast(bytes);
        var sum: u32 = 0;
        for (items) |item| sum += item.b;
        return sum;
    }
    pub fn start() u32 {
        var b = [_]u8{ 0, 0, 0, 0, 0, 42, 0, 0, 0 };
        return read(b[1..]);
    }
}.start, 42 };

pub const case_1589 = .{ struct {
    const S = struct { sel: []const union(enum) { a: u32, b: u8 }, rows: []const struct { x: u32 } };
    const Sum = struct {
        total: u32 = 0,
        fn write(self: *Sum, v: anytype) error{Bad}!void {
            switch (@typeInfo(@TypeOf(v))) {
                .int => {
                    if (v == 99) return error.Bad;
                    self.total += v;
                },
                .pointer => for (v) |x| try self.write(x),
                .@"struct" => |info| inline for (info.field_names, info.field_types) |name, F| {
                    if (@typeInfo(F) == .optional) continue;
                    try self.write(@field(v, name));
                },
                .@"union" => switch (v) {
                    inline else => |p| try self.write(p),
                },
                else => comptime unreachable,
            }
        }
    };
    pub fn start() u32 {
        var s: Sum = .{};
        s.write(S{ .sel = &.{ .{ .a = 20 }, .{ .b = 10 } }, .rows = &.{ .{ .x = 5 }, .{ .x = 7 } } }) catch return 1;
        return s.total;
    }
}.start, 42 };

pub const case_1590 = .{ struct {
    const Params = extern struct { reserved: [3]u32, missing: u32, preset: u32 = 23, flags: u32 = 7 };
    fn score(init: anytype) u32 {
        const info = @typeInfo(Params).@"struct";
        var n: u32 = 0;
        inline for (info.field_names, info.field_types, info.field_attrs) |name, T, attr| {
            if (@hasField(@TypeOf(init), name)) {
                n += @field(init, name);
            } else if (attr.defaultValue(T)) |val| {
                n += val;
            } else {
                n += 1;
            }
        }
        return n;
    }
    pub fn start() u8 {
        return @intCast(score(.{ .flags = @as(u32, 17) }));
    }
}.start, 42 };

pub const case_1591 = .{ struct {
    const H = struct { n: u32 };
    const U = union(enum) { none, wide: [3]u64, n: u32 };
    noinline fn get(comptime T: type, p: ?*T) u32 {
        return if (p) |v| v.n else 2;
    }
    pub fn start() u32 {
        var h: H = .{ .n = 20 };
        var u: U = .{ .n = 300 };
        _ = .{ &h, &u };
        return get(H, &h) + get(H, null) + get(U, &u) + get(U, null);
    }
}.start, 324 };

pub const case_1592 = .{ struct {
    const T = extern union {
        x: ?[*]u8,
    };
    pub fn start() usize {
        return @sizeOf(T);
    }
}.start, 8 };

pub const case_1593 = .{ struct {
    const R = struct { err: anyerror, text: []const u8 };
    fn run(p: [*]u8) u8 {
        const items: [*]R = @ptrCast(@alignCast(p));
        return if (items[0].err == error.A) items[0].text[0] else 0;
    }
    pub fn start() u8 {
        var r: R = .{ .err = error.A, .text = "*" };
        return run(@ptrCast(&r));
    }
}.start, 42 };

pub const case_1594 = .{ struct {
    const P = packed struct { a: u8 };
    const R = struct {
        n: u8,
        fn from(comptime T: type, src: T) R {
            if (src.a == 0) return .{ .n = 42 };
            return from(T, .{ .a = src.a - 1 });
        }
    };
    pub fn probe() u8 {
        return R.from(P, .{ .a = 3 }).n;
    }
}.probe, 42 };

pub const case_1595 = .{ struct {
    const U = union(enum) { x: u8, y: u16, z };
    fn choose(b: u8) u8 {
        const u: U = if (b == 0) .{ .x = 40 } else .{ .y = 5 };
        const result: U = switch (b) {
            2 => null,
            else => switch (u) {
                .x => u,
                .z => null,
                else => null,
            },
        } orelse return 1;
        return result.x;
    }
    pub fn start() u8 {
        return choose(0) + choose(1) + choose(2);
    }
}.start, 42 };

pub const case_1596 = .{ struct {
    const Mode = enum {
        echo,
        const Err = error{Empty};
        const Op = fn ([:0]const u8) Err![:0]const u8;
    };
    const Context = struct {
        bias: u8,
        op: *const Mode.Op,
        fn apply(self: *Context, s: [:0]const u8) !u8 {
            const bytes = try self.op(s);
            return bytes[0] + self.bias;
        }
    };
    fn echo(s: [:0]const u8) Mode.Err![:0]const u8 {
        if (s.len == 0) return error.Empty;
        return s;
    }
    pub fn start() u8 {
        var ctx = Context{ .bias = 9, .op = echo };
        return ctx.apply("!") catch |err| return if (err == error.Empty) 7 else 1;
    }
}.start, 42 };

pub const case_1597 = .{ struct {
    const Outer = struct {
        const Impl = if (enabled) struct {
            fn get() u8 {
                return 42;
            }
        } else struct {
            fn get() u8 {
                return 3;
            }
        };
        fn run() u8 {
            return Impl.get();
        }
    };
    pub fn start() u8 {
        return Outer.run();
    }
    const enabled = false;
}.start, 3 };

pub const case_1598 = .{ struct {
    const Outer = struct {
        const Item = struct {
            n: u8,
            fn read(self: Item) u8 {
                return adjust(self.n);
            }
        };
        fn next() !?Item {
            return .{ .n = 40 };
        }
        fn adjust(n: u8) u8 {
            return n + 2;
        }
    };
    pub fn start() u8 {
        while (Outer.next() catch return 0) |item| return item.read();
        return 1;
    }
}.start, 42 };

pub const case_1599 = .{ struct {
    const Outer = struct {
        const A = struct { x: u8 };
        const B = struct { x: u8 };
        fn toType(T: type) type {
            return switch (T) {
                A => B,
                B => A,
                else => @compileError("unexpected"),
            };
        }
        fn conv(c: anytype) toType(@TypeOf(c)) {
            return .{ .x = c.x };
        }
    };
    pub fn probe() u8 {
        return Outer.conv(Outer.A{ .x = 42 }).x;
    }
}.probe, 42 };

pub const case_1600 = .{ struct {
    const Child = struct { inner: struct { n: u8 } };
    const R = struct { child: ?Child, guard: u8 };
    fn fill(p: *R, count: u8) void {
        var i: u8 = 0;
        while (i < count) : (i += 1) {
            if (i == 0) {
                p.guard += 1;
            } else {
                p.child = .{ .inner = .{ .n = i } };
            }
        }
    }
    pub fn probe() u8 {
        var r = R{ .child = null, .guard = 39 };
        fill(&r, 3);
        return r.child.?.inner.n + r.guard;
    }
}.probe, 42 };

pub const case_1601 = .{ struct {
    const State = struct {
        n: u8,
        fn startWork(self: *State, work: bool) !void {
            if (!work) try self.startWork(true);
            try self.flush();
        }
        fn flush(self: *State) anyerror!void {
            if (self.n == 0) return error.Empty;
            self.n -= 1;
            try self.step(self.n);
        }
        fn step(self: *State, n: u8) anyerror!void {
            if (n == 0) return;
            try self.flush();
        }
    };
    pub fn start() u8 {
        var s = State{ .n = 2 };
        s.startWork(true) catch return 1;
        s.flush() catch return 42 - s.n;
        return 2;
    }
}.start, 42 };

pub const case_1602 = .{ struct {
    const A0 = struct { x: u8 };
    const A1 = struct { x: A0 };
    const A2 = struct { x: A1 };
    const A3 = struct { x: A2 };
    const A4 = struct { x: A3 };
    const A5 = struct { x: A4 };
    fn parse(comptime T: type, fail: bool) error{ Bad, Other }!T {
        if (T == u8) return if (fail) error.Bad else 42;
        const F = @typeInfo(T).@"struct".field_types[0];
        if (fail) {
            inline for (0..6) |_| _ = try parse(F, fail);
        }
        return .{ .x = try parse(F, fail) };
    }
    pub fn start() u8 {
        const v = parse(A5, false) catch return 1;
        _ = parse(A5, true) catch |e| return if (e == error.Bad) v.x.x.x.x.x.x else 2;
        return 3;
    }
}.start, 42 };

pub const case_1603 = .{ struct {
    const Item = struct { text: []const u8, n: usize };
    fn tail(bytes: []const u8) []const u8 {
        return bytes[1..];
    }
    fn parse(comptime last: u8) Item {
        var bytes = [_]u8{ 8, 0, 255, last };
        const part = tail(&bytes);
        const copy = part[0..part.len].*;
        bytes[3] = 9;
        return .{ .text = &copy, .n = bytes[3] };
    }
    pub fn start() u8 {
        const a = comptime parse(38);
        if (a.n != 9 or a.text.len != 3) return 1;
        if (a.text[0] != 0 or a.text[1] != 255) return 2;
        return a.text[2];
    }
}.start, 38 };

pub const case_1604 = .{ struct {
    const Index = enum(u32) { x = 42 };
    const Opt = enum(u32) {
        none = 0,
        _,
        pub fn fromOptional(i: ?Index) Opt {
            return if (i) |v| @fromBackingInt(@backingInt(v)) else .none;
        }
    };
    const Data = union { pair: struct { Opt, Opt }, other: u32 };
    fn read(items: []const Index) u32 {
        const data = Data{ .pair = .{
            if (items.len >= 1) .fromOptional(items[0]) else .none,
            if (items.len >= 2) .fromOptional(items[1]) else .none,
        } };
        return @backingInt(data.pair[0]) + @backingInt(data.pair[1]);
    }
    pub fn start() u32 {
        return read(&.{.x});
    }
}.start, 42 };

pub const case_1605 = .{ struct {
    const Node = struct {
        const Index = u64;
        const Data = union { index: Index, byte: u8 };
    };
    pub fn start() usize {
        return @sizeOf(Node.Data);
    }
}.start, 16 };

pub const case_1606 = .{ struct {
    fn id(comptime T: type, x: T) T {
        return x + 1;
    }
    pub fn start() u32 {
        return id(u8, 3) + id(u16, 530) - 500 + id(u8, 9);
    }
}.start, 45 };

pub const case_1607 = .{ struct {
    const Ty = struct { data: Data, val: bool };
    const Data = union(enum) {
        ptr: struct { elem: *const Ty, one: bool },
        pair: struct { a: *const Ty, b: *const Ty, n: u32 },
        other: u32,
    };
    fn read(q: *Ty, z: *const Ty) u32 {
        var d: Data = .{ .ptr = .{ .elem = q, .one = true } };
        return sw: switch (d) {
            .ptr => |p| {
                d = .{ .other = 5 };
                if (!p.one) break :sw p.elem.data.other;
                continue :sw p.elem.data;
            },
            .pair => |p| {
                q.data = .{ .ptr = .{ .elem = z, .one = true } };
                if (p.n == 7) continue :sw .{ .pair = .{ .a = p.b, .b = p.a, .n = p.n - 1 } };
                break :sw p.a.data.other * 10 + p.b.data.other + p.n;
            },
            .other => |n| n,
        };
    }
    pub fn start() u32 {
        const x: Ty = .{ .data = .{ .other = 6 }, .val = true };
        const y: Ty = .{ .data = .{ .other = 3 }, .val = true };
        var q: Ty = .{ .data = .{ .pair = .{ .a = &x, .b = &y, .n = 7 } }, .val = true };
        const n = read(&q, &x);
        return if (q.data == .ptr) n else 1;
    }
}.start, 42 };

pub const case_1608 = .{ struct {
    pub fn main() i32 {
        const T = @TypeOf(.{ .foo = @as(i32, 1), .bar = @as(i32, 2) });
        var a = T{ .bar = 2, .foo = 1 };
        _ = &a;
        return a.bar - a.foo;
    }
}.main, 1 };

pub const case_1609 = .{ struct {
    const E = enum(u32) { a = 2, b = 10 };
    fn pick(x: ?u8) error{Bad}!u8 {
        const value = outer: {
            if (x) |v| inner: {
                if (v == 1) break :inner;
                const n = if (v == 2) break :inner else v + 1;
                break :outer try get(n);
            }
            break :outer try get(0);
        };
        return @intCast(@backingInt(value));
    }
    fn get(x: u8) error{Bad}!E {
        if (x == 5) return error.Bad;
        if (x == 0) return .b;
        return .a;
    }
    pub fn start() u8 {
        return (pick(null) catch 0) + (pick(1) catch 0) + (pick(2) catch 0) + (pick(3) catch 0) + (pick(4) catch 10);
    }
}.start, 42 };

pub const case_1610 = .{ struct {
    fn inc(p: *u8) void {
        p.* += 1;
    }
    const Tag = enum { a, b, c };
    fn pick(t: Tag) error{Bad}!u8 {
        var x: u8 = 19;
        const v = switch (t) {
            .a => blk: {
                inc(&x);
                break :blk x;
            },
            .b => @as(u8, 22),
            else => return error.Bad,
        };
        return v;
    }
    pub fn start() u8 {
        const a = pick(.a) catch return 1;
        const b = pick(.b) catch return 2;
        _ = pick(.c) catch return a + b;
        return 3;
    }
}.start, 42 };

pub const case_1611 = .{ struct {
    const R = struct { x: usize };
    fn walk(n: u8) anyerror!R {
        if (n == 0) return .{ .x = 40 };
        if (n == 1) return error.Bad;
        if (n == 3) return error.Worse;
        const r = try walk(n - 2);
        return .{ .x = r.x + 1 };
    }
    fn run(n: u8) u8 {
        const r = walk(n) catch |e| return if (e == error.Bad) 2 else if (e == error.Worse) 3 else 10;
        return @intCast(r.x);
    }
    pub fn start() u8 {
        if (run(1) != 2 or run(7) != 3) return 1;
        return run(4);
    }
}.start, 42 };

pub const case_1612 = .{ struct {
    fn decode(tag: u8, v: u64) ?f64 {
        return switch (tag) {
            1 => @as(f64, @floatCast(@as(f16, @bitCast(@as(u16, @intCast(v)))))),
            2 => @as(f64, @floatCast(@as(f32, @bitCast(@as(u32, @intCast(v)))))),
            3 => @as(f64, @bitCast(v)),
            else => unreachable,
        };
    }
    pub fn start() u8 {
        if (decode(1, 0x3e00).? != 1.5) return 1;
        if (decode(2, 0xc0100000).? != -2.25) return 2;
        if (decode(3, 0x4008000000000000).? != 3) return 3;
        return 42;
    }
}.start, 42 };

pub const case_1613 = .{ struct {
    var words: [4]usize = .{ 0, 17, 0, 0 };
    const Mode = enum { other };
    fn List(comptime T: type) type {
        return Inner(T, null);
    }
    fn Inner(comptime T: type, comptime mode: ?Mode) type {
        if (mode) |_| @compileError("bad");
        return struct {
            const Self = @This();
            items: Slice,
            count: usize,
            pub const Slice = if (mode) |_| []align(8) T else []T;
            fn init() Self {
                return Self{ .items = &.{}, .count = 42 };
            }
            fn put(self: *Self, item: T) void {
                const bytes: []u8 = @ptrCast(&words);
                const items: []T = @ptrCast(@alignCast(bytes));
                self.items.ptr = items.ptr;
                self.items.len = 1;
                self.items[0] = item;
            }
            fn pop(self: *Self) ?T {
                if (self.items.len == 0) return null;
                const item = self.items[self.items.len - 1];
                self.items[self.items.len - 1] = undefined;
                self.items.len -= 1;
                return item;
            }
        };
    }
    const Value = union(enum) { none, array: A, object: u8 };
    const ns = @This();
    const A = ns.List(Value);
    fn bump(a: *A, n: anytype) void {
        a.count += n;
    }
    pub fn start() usize {
        var a = A.init();
        bump(&a, @as(usize, 5));
        return a.count;
    }
}.start, 47 };

pub const case_1614 = .{ struct {
    const Handle = struct { ctx: *anyopaque };
    const Writer = struct { n: u8 };
    const Options = struct { bytes: []const u8 };
    var n: u8 = 7;
    var saved: usize = 0;
    pub fn start() u8 {
        const h = Handle{ .ctx = &n };
        var w = Writer{ .n = 1 };
        var bytes = [_]u8{35};
        send(h, &w, .{ .bytes = &bytes }) catch return 1;
        return w.n;
    }
    inline fn send(h: Handle, w: *Writer, opts: Options) error{Empty}!void {
        if (opts.bytes.len == 0) return error.Empty;
        write(h, w, opts);
    }
    fn write(h: Handle, w: *Writer, opts: Options) void {
        const value: *u8 = @ptrCast(h.ctx);
        w.n = value.* + opts.bytes[0];
        saved = @intFromPtr(opts.bytes.ptr);
    }
}.start, 42 };

pub const case_1615 = .{ struct {
    const Handle = struct { ctx: *anyopaque, send: *const fn (*anyopaque, []const u8) void };
    const Reader = struct { bytes: []u8 };
    const Owner = struct { n: usize, reader: Reader };
    fn send(_: *anyopaque, _: []const u8) void {}
    pub fn start() u8 {
        var out: u8 = 0;
        return run(.{ .ctx = &out, .send = send });
    }
    fn run(h: Handle) u8 {
        var buf = [_]u8{ 7, 42 };
        var owner = Owner{ .n = 1, .reader = .{ .bytes = &buf } };
        return parse(h, &owner.reader);
    }
    inline fn parse(h: Handle, r: *Reader) u8 {
        return relay(h, r.bytes);
    }
    fn relay(h: Handle, bytes: []const u8) u8 {
        _ = h;
        return bytes[1];
    }
}.start, 42 };

pub const case_1616 = .{ struct {
    pub fn start() u8 {
        var a: [4:99]i32 = undefined;
        const b: [5]i32 = undefined;
        var p: [*]i32 = undefined;
        _ = &p;
        if (@TypeOf(&a, p) != [*]i32 or @TypeOf(p, &a) != [*]i32) return 1;
        if (@TypeOf(&a, &b) != []const i32 or @TypeOf(&b, &a) != []const i32) return 2;
        if (@TypeOf(&b, p) != [*]const i32 or @TypeOf(p, &b) != [*]const i32) return 3;
        if (@TypeOf(&a, &b, p) != [*]const i32 or @TypeOf(p, &b, &a) != [*]const i32) return 4;
        return 42;
    }
}.start, 42 };

pub const case_1617 = .{ struct {
    fn f(x: u32) u32 {
        return x;
    }
    pub fn start() u32 {
        const p = &f;
        return @call(.compile_time, p, .{19}) + @call(.always_inline, p, .{23});
    }
}.start, 42 };

pub const case_1618 = .{ struct {
    const Set = error{ Mid, Zed, Low };
    fn closed(n: u32) Set!u32 {
        if (n == 1) return error.Mid;
        if (n == 2) return error.Zed;
        return n + 40;
    }
    fn code(e: anyerror) u32 {
        return if (e == error.Mid) 1 else if (e == error.Zed) 2 else if (e == error.Low) 3 else 9;
    }
    fn other(n: u32) anyerror!void {
        if (n == 1) return error.Mid;
        if (n == 2) return error.Zed;
    }
    fn pick(f: *const fn (u32) anyerror!void, n: u32) anyerror!u8 {
        try f(n);
        return 200;
    }
    fn twice(x: u32) u32 {
        return x * 2;
    }
    var caught: u32 = 0;
    fn valued(n: u32) u32 {
        return (closed(n) catch |e| code(e)) * 10 + 1;
    }
    fn dynamic(n: u32) u32 {
        var f: *const fn (u32) anyerror!void = &other;
        _ = &f;
        return twice(pick(f, n) catch |e| blk: {
            caught += code(e);
            break :blk 300 + code(e);
        }) + caught;
    }
    fn skipped(n: u32) u32 {
        if (n > 1 and (closed(n) catch |e| code(e)) == 2) return 5;
        return 6;
    }
    pub fn valuedOk() u32 {
        return valued(0);
    }
    pub fn valuedError() u32 {
        return valued(2);
    }
    pub fn dynamicOk() u32 {
        return dynamic(0);
    }
    pub fn dynamicError() u32 {
        return dynamic(2);
    }
    pub fn skippedError() u32 {
        return skipped(1);
    }
    pub fn reachedError() u32 {
        return skipped(2);
    }
}.dynamicError, 606 };

pub const case_1619 = .{ struct {
    const Row = struct { name: []const u8 };
    const Table = struct {
        values: [2]Row,
        fn get(t: Table, i: usize) Row {
            return t.values[i];
        }
    };
    const table: Table = .{ .values = .{ .{ .name = "ab" }, .{ .name = "bz" } } };
    pub fn start() u8 {
        const m = comptime table.get(1);
        return m.name[1];
    }
}.start, 122 };

pub const case_1620 = .{ struct {
    const View = struct { bytes: []u8 };
    const Parent = struct { dest: *anyopaque, interface: View };
    fn visit(v: *View) void {
        const p: *Parent = @alignCast(@fieldParentPtr("interface", v));
        forward(p.dest, v.bytes, copy);
    }
    fn forward(d: *anyopaque, b: []u8, cb: *const fn (*anyopaque, []u8) void) void {
        cb(d, b);
    }
    fn dispatch(v: *View, cb: *const fn (*View) void) void {
        cb(v);
    }
    pub fn start() u8 {
        var buf = [_]u8{ 1, 2 };
        var out = View{ .bytes = &buf };
        var bytes = [_]u8{ 7, 42 };
        lend(&out, &bytes);
        bytes[1] = 35;
        return out.bytes[1];
    }
    fn lend(dest: *anyopaque, input: []u8) void {
        const bytes = input;
        var p = Parent{ .dest = dest, .interface = .{ .bytes = bytes } };
        dispatch(&p.interface, visit);
    }
    fn copy(d: *anyopaque, b: []u8) void {
        const out: *View = @ptrCast(@alignCast(d));
        out.bytes = b;
    }
}.start, 35 };

pub const case_1621 = .{ struct {
    fn Row(comptime K: type) type {
        return struct { key: K };
    }
    fn Child(comptime T: type) type {
        return @FieldType(T, "key");
    }
    pub fn start() usize {
        return @sizeOf(Child(Row(u32)));
    }
}.start, 4 };

pub const case_1622 = .{ struct {
    fn Make(comptime Word: type) type {
        return struct {
            const Self = @This();
            value: I,
            fn width(x: I) I {
                return x + @bitSizeOf(I);
            }
            fn init() Self {
                return .{ .value = width(1) };
            }
            fn read() u8 {
                const state = Self.init();
                return @intCast(state.value);
            }
            const I = if (@bitSizeOf(Word) < 16) u32 else Word;
        };
    }
    const A = Make(u8);
    const B = Make(u16);
    pub fn start() u8 {
        return A.read() + B.read();
    }
}.start, 50 };

pub const case_1623 = .{ struct {
    pub fn start() u8 {
        return f();
    }
    fn f() align(32) linksection(section) u8 {
        return 9;
    }
    const section = ".text";
}.start, 9 };

pub const case_1624 = .{ struct {
    const Box = struct {
        const Inner = struct {
            const Pair = struct { a: u8, b: u8 };
            fn read(n: u8) u8 {
                const p: Pair = .{ .a = n, .b = 2 };
                return p.a + p.b;
            }
        };
    };
    pub fn start() u8 {
        return Box.Inner.read(40);
    }
}.start, 42 };

pub const case_1625 = .{ struct {
    const E = enum(i16) { x = 501, charlie = -9, end = 0 };
    fn name(tag: i16) [:0]const u8 {
        const e: E = @fromBackingInt(tag);
        return @tagName(e);
    }
    pub fn start() u8 {
        const n = name(-9);
        if (name(501).len != 1 or name(0)[2] != 'd') return 1;
        if (n[n.len] != 0) return 2;
        return n[0] + @as(u8, @intCast(n.len));
    }
}.start, 106 };

pub const case_1626 = .{ struct {
    fn same(a: anytype, b: anytype) bool {
        const T = @TypeOf(a, b);
        return @as(T, a) == @as(T, b);
    }
    pub fn start() u8 {
        return if (same({}, {})) 0 else 1;
    }
}.start, 0 };

pub const case_1627 = .{ struct {
    pub fn start() u8 {
        const Value = struct {
            ref: u32 = 2,
            kind: union(enum) { None: usize, Bool: bool },
        };
        var v = Value{ .kind = .{ .Bool = true } };
        _ = &v;
        if (v.ref != 2 or !v.kind.Bool) return 1;
        return @sizeOf(Value);
    }
}.start, 24 };

pub const case_1628 = .{ struct {
    var saved: usize = 0;
    const Item = struct { n: u32 };
    const Handle = struct { ctx: *anyopaque };
    fn callback(_: *Item, _: Handle) void {}
    fn Args(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var types: [params.len]type = undefined;
        inline for (params, 0..) |param, i| types[i] = param.?;
        return @Tuple(&types);
    }
    pub fn start() u32 {
        var x = Item{ .n = 19 };
        var y = Item{ .n = 23 };
        const handle = Handle{ .ctx = &y };
        return run(callback, .{ &x, handle });
    }
    fn run(comptime cb: anytype, args: Args(@TypeOf(cb))) u32 {
        const p: *Item = @ptrCast(@alignCast(args[1].ctx));
        return args[0].n + p.n;
    }
}.start, 42 };

pub const case_1629 = .{ struct {
    pub fn start() u8 {
        return read(37);
    }
    fn read(x: u8) u8 {
        const U = union(enum) {
            dead: noreturn,
            data: u8,
            bytes: [17]u8,
            empty,
            const n = 5;
        };
        const v = U{ .data = x };
        return v.data + U.n;
    }
}.start, 42 };

pub const case_1630 = .{ struct {
    const Item = struct { n: u32 };
    fn callback(_: *Item, _: *const Item) void {}
    fn Args(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var types: [params.len]type = undefined;
        inline for (params, 0..) |param, i| types[i] = param.?;
        return @Tuple(&types);
    }
    pub fn start() u8 {
        const fields = @typeInfo(Args(@TypeOf(callback))).@"struct".field_types;
        if (fields[0] != *Item or fields[1] != *const Item) return 1;
        if (fields[0] == fields[1]) return 2;
        return 42;
    }
}.start, 42 };

pub const case_1631 = .{ struct {
    pub fn start() u8 {
        var x: anyerror!u8 = 15;
        const ptr = &(x catch unreachable);
        ptr.* += 27;
        return x catch unreachable;
    }
}.start, 42 };

pub const case_1632 = .{ struct {
    pub fn start() u8 {
        comptime {
            var x: u32 = 0;
            const p = @as(*i16, @ptrCast(&x));
            p.* = -2;
            if (x != 65534) unreachable;
        }
        return 42;
    }
}.start, 42 };

pub const case_1633 = .{ struct {
    const View = struct { bytes: []u8 };
    pub fn start() u8 {
        var buf = [_]u8{ 1, 2 };
        var out = View{ .bytes = &buf };
        return lend(&out);
    }
    fn lend(q: *anyopaque) u8 {
        var bytes = [_]u8{ 7, 42 };
        var v = View{ .bytes = &bytes };
        return read(q, &v);
    }
    fn read(q: *anyopaque, v: *View) u8 {
        return save(q, v);
    }
    fn save(q: *anyopaque, v: *View) u8 {
        const out: *View = @ptrCast(@alignCast(q));
        out.bytes = v.bytes;
        return v.bytes[1];
    }
}.start, 42 };

pub const case_1634 = .{ struct {
    fn stop(_: u8) callconv(.c) noreturn {
        unreachable;
    }
    fn apply(comptime _: fn (u8) callconv(.c) u32) u8 {
        return 42;
    }
    pub fn start() u8 {
        return apply(stop);
    }
}.start, 42 };

pub const case_1635 = .{ struct {
    fn take(comptime T: type, comptime _: T) void {}
    fn yes() bool {
        return true;
    }
    pub fn start() u8 {
        take(type, if (yes()) u8 else u32);
        return 7;
    }
}.start, 7 };

pub const case_1636 = .{ struct {
    const data = blk: {
        var n: usize = 0;
        while (n < 600) n += 1;
        break :blk .{ .x = n, .y = n + 1 };
    };
    pub fn start() usize {
        inline for (0..600) |_| {}
        return data.x + data.y;
    }
}.start, 1201 };

pub const case_1637 = .{ struct {
    fn Gen(comptime T: type) type {
        return @Struct(.auto, null, &.{"x"}, &.{T}, &.{.{}});
    }
    const R = Gen(u8);
    const S = struct { x: u8 };
    fn add(a: anytype, b: anytype) @TypeOf(a, b) {
        return switch (@TypeOf(a, b)) {
            R => .{ .x = a.x + b.x },
            else => .{ .x = a.x - b.x },
        };
    }
    pub fn start() u8 {
        const a = add(R{ .x = 35 }, R{ .x = 5 });
        const b = add(S{ .x = 9 }, S{ .x = 7 });
        return a.x + b.x;
    }
}.start, 42 };

pub const case_1638 = .{ struct {
    const Item = struct { n: u8 };
    const Other = struct { n: u8 };
    const a = Item{ .n = 10 };
    const b = Item{ .n = 51 };
    const items = [_]*const Item{ &a, &b };
    fn get(id: u32) ?*const Item {
        if (id == 0) return null;
        if (id <= items.len) return items[id - 1];
        return null;
    }
    pub fn start() u8 {
        if (get(0) != null or get(3) != null or get(1).?.n != 10) return 1;
        return get(2).?.n;
    }
}.start, 51 };

pub const case_1639 = .{ struct {
    fn Args(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var types: [params.len]type = undefined;
        inline for (params, 0..) |param, i| types[i] = param.?;
        return @Tuple(&types);
    }
    const Token = opaque {};
    fn Box(T: type) type {
        return struct {
            next: ?*Token,
            data: T,
            fn take(self: *@This()) T {
                return self.data;
            }
        };
    }
    const Queue = struct {
        ctx: ?*anyopaque,
        run: *const fn (?*anyopaque, []u8) ?*Token,
        fn make(q: Queue, f: anytype, args: Args(@TypeOf(f))) Box(@typeInfo(@TypeOf(f)).@"fn".return_type.?) {
            _ = args;
            const R = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
            var b: Box(R) = undefined;
            b.next = q.run(q.ctx, @ptrCast(&b.data));
            return b;
        }
    };
    fn bytes() [4]u8 {
        return @splat(5);
    }
    var saved: usize = 0;
    const Item = struct { n: u8 };
    fn note(x: *Item) void {
        saved = @intFromPtr(x);
    }
    pub fn start() u8 {
        var y = Item{ .n = 7 };
        note(&y);
        saved = 0;
        const q: Queue = .{ .ctx = &y, .run = run };
        var b = q.make(bytes, .{});
        const arr = b.take();
        return arr[1] + arr[3];
    }
    fn run(ctx: ?*anyopaque, p: []u8) ?*Token {
        @memset(p, 11);
        p[3] = 31;
        _ = ctx;
        return null;
    }
}.start, 42 };

pub const case_1640 = .{ struct {
    const Options = struct { ctx: *anyopaque, xs: []u8 };
    fn trim(value: anytype, xs: []const u8) error{Bad}!void {
        value.* = xs[1..];
    }
    fn set(value: anytype, xs: []u8) error{Bad}!void {
        var temp: []const u8 = undefined;
        try trim(&temp, xs);
        value.* = temp;
        try trim(&value.*.?, temp);
    }
    fn fill(T: type, value: *T, xs: []u8) error{Bad}!void {
        try set(value, xs);
    }
    fn make(T: type, opt: Options) error{Bad}!T {
        var out: T = undefined;
        try fill(T, &out, opt.xs);
        return out;
    }
    pub fn start() u8 {
        var xs = [_]u8{ 9, 17, 42 };
        var ctx = struct { a: u32 }{ .a = 7 };
        const v = make(?[]const u8, .{ .ctx = &ctx, .xs = &xs }) catch return 1;
        return v.?[0];
    }
}.start, 42 };

pub const case_1641 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { data: T };
    }
    fn consume(p: *const anyopaque) u8 {
        return @as(*const u8, @ptrCast(p)).*;
    }
    fn log(args: anytype) u8 {
        return consume(&args);
    }
    fn testBox(x: u8) u8 {
        return log(.{Box(u8){ .data = x }});
    }
    pub fn start() u8 {
        return testBox(42);
    }
}.start, 42 };

pub const case_1642 = .{ struct {
    fn Cell(comptime T: type) type {
        return extern struct { value: T };
    }
    const Scope = struct { pad: usize, cell: *Cell(u8) };
    pub fn start() usize {
        var cell: Cell(u8) = .{ .value = 4 };
        var scope: Scope = .{ .pad = 40, .cell = &cell };
        scope.cell.value = 3;
        set(scope);
        return scope.pad + cell.value;
    }
    fn set(scope: Scope) void {
        scope.cell.value -= 1;
    }
}.start, 42 };

pub const case_1643 = .{ struct {
    const Mode = enum(u8) {
        cold,
        hot = 42,
        fn heat(m: *@This()) void {
            m.* = .hot;
        }
    };
    const State = struct { pad: u32, mode: Mode };
    fn edit(p: *State) void {
        p.mode.heat();
    }
    pub fn start() u8 {
        var state = State{ .pad = 7, .mode = .cold };
        edit(&state);
        return @backingInt(state.mode);
    }
}.start, 42 };

pub const case_1644 = .{ struct {
    const marker: usize = 0x28;
    fn pattern() comptime_int {
        return 0x13;
    }
    const mask: usize = pattern() << @ctz(marker);
    const offset = @ctz(marker);
    const leading = @clz(offset);
    const ones = @popCount(@as(i9, -4));
    pub fn start() usize {
        if (ones != 7) return 1;
        return mask + leading;
    }
}.start, 157 };

pub const case_1645 = .{ struct {
    const A = enum(u8) { x = 42, y = 4 };
    const B = enum(u8) { x = 42, y = 4 };
    fn Context(comptime K: type) type {
        return struct {
            pub const code = makeCode(K, @This());
        };
    }
    pub fn start() u8 {
        const ctx = Context(A){};
        return ctx.code(.x);
    }
    fn makeCode(comptime K: type, comptime C: type) fn (C, K) u8 {
        comptime {
            if (K == []const u8) @compileError("slice key");
        }
        return struct {
            fn code(_: C, k: K) u8 {
                return @backingInt(k);
            }
        }.code;
    }
}.start, 42 };

pub const case_1646 = .{ struct {
    const R = struct { before: u8, flags: @Vector(17, bool), after: u8 };
    pub fn start() u8 {
        if (@sizeOf(@Vector(17, bool)) != 4 or @alignOf(@Vector(17, bool)) != 4) return 1;
        if (@sizeOf(R) != 8 or @alignOf(R) != 4) return 2;
        if (@offsetOf(R, "before") != 4 or @offsetOf(R, "flags") != 0 or @offsetOf(R, "after") != 5) return 3;
        var r = R{ .before = 17, .flags = @splat(true), .after = 25 };
        r.flags[7] = false;
        r.flags[8] = false;
        const bytes: *const [8]u8 = @ptrCast(&r);
        if (bytes[0] != 127 or bytes[1] != 254 or bytes[2] & 1 != 1) return 4;
        if (!r.flags[16] or r.flags[7] or r.flags[8] or !r.flags[9]) return 5;
        return r.before + r.after;
    }
}.start, 42 };

pub const case_1647 = .{ struct {
    pub fn start() usize {
        const Tag = enum { n, bytes };
        const U = union(Tag) { n: i128, bytes: [17]u8 };
        var a: [2]U = undefined;
        a[0] = .{ .n = -18446744073709551617 };
        a[1] = .{ .n = 42 };
        if (a[0].n != -18446744073709551617 or a[1].n != 42) return 0;
        var count: usize = 0;
        for (a) |v| {
            a[1] = .{ .bytes = undefined };
            switch (v) {
                .n => count += 1,
                else => return 0,
            }
        }
        return 10000 * @sizeOf(U) + 100 * @alignOf(U) + count;
    }
}.start, 321602 };

pub const case_1648 = .{ struct {
    fn check(n: u16) !u8 {
        const S = struct {
            const Tag = enum(u8) { _ };
            const E = error{Missing};
            fn a(x: u16) ?Tag {
                return @fromBackingInt(@intCast(x));
            }
            fn b(x: f32) E!u8 {
                return @intFromFloat(x);
            }
            fn c(x: u16) E!?Tag {
                return @fromBackingInt(@intCast(x));
            }
        };
        const a = S.a(n) orelse return error.Missing;
        const b = try S.b(17.75);
        const c = try S.c(n + 1) orelse return error.Missing;
        return @backingInt(a) + b + @backingInt(c);
    }
    fn run(n: u16) u8 {
        return check(n) catch unreachable;
    }
    pub fn start() u8 {
        const folded = comptime run(3);
        return folded + run(11);
    }
}.start, 64 };

pub const case_1649 = .{ struct {
    const Index = enum(u32) { ok = 42 };
    const Error = error{Bad} || error{OutOfMemory};
    const P = struct {
        n: u32,
        fn get(p: *P) Error!Index {
            if (p.n == 0) return error.Bad;
            return .ok;
        }
        fn read(p: *P, comptime f: fn (*P) Error!Index) !Index {
            return try f(p);
        }
        fn run(p: *P) !Index {
            return try p.read(get);
        }
    };
    pub fn start() u32 {
        var p = P{ .n = 1 };
        return @backingInt(p.run() catch return 1);
    }
}.start, 42 };

pub const case_1650 = .{ struct {
    fn pick(k: u8, s: []const u8) ![]const u8 {
        return switch (k) {
            0 => error.Bad,
            1 => one: {
                const n: usize = 1;
                break :one s[n..];
            },
            else => s,
        };
    }
    fn outer(k: u8) error{Bad}![]const u8 {
        return try pick(k, "abcd");
    }
    pub fn start() usize {
        return (outer(0) catch @as([]const u8, "a")).len +
            (outer(1) catch @as([]const u8, "")).len * 10 +
            (outer(2) catch @as([]const u8, "")).len * 100;
    }
}.start, 431 };

pub const case_1651 = .{ struct {
    fn Units(comptime width: u16) type {
        const labels = [_]u5{ 3, 1, 4 };
        return struct {
            pub const count = width / 2;
            pub fn label() u5 {
                return labels[2];
            }
        };
    }
    fn Shelf(comptime width: u16, comptime reserved: u16) type {
        return struct {
            const free = Units(width).count - reserved;
            slots: [free]u8 = undefined,
        };
    }
    pub fn start() usize {
        return @as(usize, Units(10).label()) + @sizeOf(Shelf(80, 3));
    }
}.start, 41 };

pub const case_1652 = .{ struct {
    inline fn pair(a: anytype, b: anytype) u8 {
        const T = @TypeOf(a, b);
        return inner(T, a, b);
    }
    fn inner(comptime T: type, a: T, b: T) u8 {
        if (@typeInfo(T).array.child != @TypeOf(a[0])) return 0;
        return a[0].n * 10 + b[0].n + @typeInfo(T).array.len;
    }
    pub fn start() u8 {
        const A = struct { n: u8 };
        return pair([1]A{.{ .n = 4 }}, [1]A{.{ .n = 1 }});
    }
}.start, 42 };

pub const case_1653 = .{ struct {
    fn put(out: *u64, values: [4]u64) void {
        const n = values[2];
        out.* = n;
    }
    fn check(values: [4]u64) bool {
        var word: @TypeOf(values[0]) = undefined;
        put(&word, values);
        return word == 42;
    }
    pub fn start() u8 {
        return @intFromBool(check(.{ 1, 2, 42, 4 }));
    }
}.start, 1 };

pub const case_1654 = .{ struct {
    var calls: u8 = undefined;
    var exits: u8 = 0;
    fn exhausted() u8 {
        exits += 1;
        return 9;
    }
    fn next(limit: u8) anyerror!u8 {
        const i = calls;
        calls += 1;
        if (i == limit) return error.End;
        return i;
    }
    fn probe(limit: u8, stop: u8) u32 {
        calls = 0;
        var steps: u32 = 0;
        var sum: u32 = 0;
        const found = while (next(limit)) |v| : (steps += 1) {
            if (v == stop) break v;
            if (v == 1) continue;
            sum += v;
        } else |_| exhausted();
        return sum * 10000 + steps * 1000 + @as(u32, calls) * 100 + @as(u32, exits) * 10 + found;
    }
    pub fn start() u32 {
        return probe(4, 4);
    }
}.start, 54519 };

pub const case_1655 = .{ struct {
    const Left = struct { x: u8 };
    const Right = struct { x: u8 };
    fn pick(_: u8, _: Left) u8 {
        return 42;
    }
    pub fn start() u8 {
        return pick(0, Left{ .x = 1 });
    }
}.start, 42 };

pub const case_1656 = .{ struct {
    fn Make(comptime T: type) type {
        const U = struct {
            a: u8,
            b: bool,
            const tag = T;
        };
        return U;
    }
    fn Other(comptime T: type) type {
        const U = struct {
            a: u8,
            b: bool,
            const tag = T;
        };
        return U;
    }
    fn same(x: anytype, y: anytype) u8 {
        const equal = @TypeOf(x) == @TypeOf(y);
        return switch (@TypeOf(x)) {
            @TypeOf(y) => if (equal) 1 else 8,
            else => if (equal) 9 else 2,
        };
    }
    pub fn start() u8 {
        var a: Make(u8) = undefined;
        var b: Other(u8) = undefined;
        var p: ?*const Make(u8) = null;
        var q: ?*const Other(u8) = null;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_1657 = .{ struct {
    const Token = union(enum) { end, bytes: []u8 };
    fn make(bytes: []u8) error{Bad}!Token {
        return .{ .bytes = bytes };
    }
    pub fn start() u8 {
        var buf = [_]u8{ 1, 2, 3 };
        switch (make(&buf) catch return 0) {
            .bytes => |b| b[1] = 42,
            .end => return 0,
        }
        return buf[1];
    }
}.start, 42 };

pub const case_1658 = .{ struct {
    fn check(T: type) bool {
        comptime return isConst(T);
    }
    fn isConst(T: type) bool {
        return @typeInfo(T).pointer.attrs.@"const";
    }
    pub fn start() u8 {
        if (!comptime check(*const ?[*c]u8)) return 1;
        if (comptime check(*?[*c]u8)) return 2;
        return 42;
    }
}.start, 42 };

pub const case_1659 = .{ struct {
    fn run(key: u8, limit: u8) u8 {
        var n: u8 = 0;
        again: switch (key) {
            0 => while (true) {
                if (n == limit) continue :again 1;
                n += 1;
            },
            1 => return n * 10 + 1,
            else => return 0,
        }
    }
    pub fn start() u8 {
        return run(0, 4) + run(1, 7);
    }
}.start, 42 };

pub const case_1660 = .{ struct {
    const Kind = enum { small, large };
    const Result = union(Kind) { small: u32, large: u64 };
    fn write(out: ?[]Result) usize {
        if (out) |items| {
            items[1] = .{ .small = 40 };
            return items.len;
        }
        return 0;
    }
    fn forward(dst: ?[]Result) usize {
        return write(dst);
    }
    pub fn start() u8 {
        var x: [2]Result = undefined;
        if (forward(null) != 0) return 1;
        const n = forward(&x);
        return @intCast(x[1].small + n);
    }
}.start, 42 };

pub const case_1661 = .{ struct {
    const E = error{Z};
    fn choose(n: u8) ?E!u32 {
        if (n == 0) return null;
        if (n == 1) return error.Z;
        return n - 2;
    }
    fn read(n: u8) error{ Bad, Extra, Z }!?u32 {
        const x = choose(n);
        if (x == null) return null;
        const v = try x.?;
        return v;
    }
    fn identity(e: anyerror) anyerror {
        return e;
    }
    fn check(n: u8) u8 {
        const value = read(n) catch |err| return if (identity(err) == error.Z) 17 else 9;
        if (value == null) return 31;
        return @intCast(value.? + 42);
    }
    pub fn start() u8 {
        return check(1);
    }
}.start, 17 };

pub const case_1662 = .{ struct {
    fn edit(xs: [:0]const u16) usize {
        const same = @constCast(xs);
        if (@TypeOf(same) != [:0]u16) return 99;
        const plain: []u16 = @constCast(xs);
        plain[1] = 51;
        return same.len + same[same.len];
    }
    pub fn main() usize {
        var a = [2:0]u16{ 1, 2 };
        const n = edit(&a);
        return n + a[1];
    }
}.main, 53 };

pub const case_1663 = .{ struct {
    pub fn probe() u8 {
        const N = struct {
            const U = packed union {
                raw: u32,
                parts: packed struct { lo: u8 = @alignOf(U) + 1, hi: u24 = @sizeOf(U) + 2 },
            };
        };
        var u: N.U = .{ .parts = .{} };
        if (u.raw != 0x605) return 0;
        u.parts.lo = 42;
        return if (u.raw == 0x62a) u.parts.lo else 1;
    }
}.probe, 42 };

pub const case_1664 = .{ struct {
    const E = error{Bad};
    fn get(xs: []u8, mode: u8) E!?[]u8 {
        if (mode == 0) return error.Bad;
        if (mode == 1) return null;
        if (mode == 2) return &.{};
        return xs[1..];
    }
    fn forward(xs: []u8, mode: u8) error{ Bad, Other }!?[]u8 {
        return get(xs, mode);
    }
    fn view(xs: []u8, mode: u8) !?[]const u8 {
        const opt = try forward(xs, mode);
        if (opt) |part| {
            if (part.len != 0) part[0] = 42;
        }
        return opt;
    }
    pub fn main() usize {
        var xs = [_]u8{ 8, 9, 10 };
        const opt = view(&xs, 0) catch return 11;
        if (opt) |part| {
            if (part.len == 0) return 17;
            return xs[1] + part.len + part[1];
        }
        return 13;
    }
}.main, 11 };

pub const case_1665 = .{ struct {
    const P = packed struct { a: u4, b: u4 };
    fn f() void {}
    fn g() void {}
    const same = f == f;
    pub fn start() u8 {
        const x = P{ .a = 1, .b = 2 };
        const y = P{ .a = 2, .b = 1 };
        const arr: ?[2]u8 = null;
        const ptr: [*c]u8 = @ptrFromInt(20);
        if (same and f != g and &f == &f and x == x and x != y and arr == null and ptr > 10 and 1.25 < 2 and true != false) return 42;
        return 0;
    }
}.start, 42 };

pub const case_1666 = .{ struct {
    const State = struct { n: u8, saved: []u8 = undefined };
    const Sink = struct {
        context: *anyopaque,
        write: *const fn (*anyopaque, []u8) void,
        fn send(self: Sink, bytes: []u8) void {
            self.write(self.context, bytes);
        }
    };
    fn put(context: *anyopaque, bytes: []u8) void {
        const state: *State = @ptrCast(@alignCast(context));
        bytes[1] = state.n;
        state.n += 2;
    }
    fn send(sink: Sink) u8 {
        var bytes: [2]u8 = undefined;
        sink.send(&bytes);
        return bytes[1];
    }
    fn run() u8 {
        var state = State{ .n = 20 };
        const sink = Sink{ .context = &state, .write = put };
        const written = send(sink);
        return written + state.n;
    }
    pub fn start() u8 {
        return comptime run();
    }
}.start, 42 };

pub const case_1667 = .{ struct {
    fn View(comptime S: type) type {
        const p = @typeInfo(S).pointer;
        return @Pointer(.slice, p.attrs, p.child, null);
    }
    fn view(xs: anytype) View(@TypeOf(xs)) {
        return xs;
    }
    fn fill(comptime T: type, xs: []T) void {
        for (view(xs), 0..) |*v, i| v.* = @as(T, @floatFromInt(i));
    }
    pub fn start() u8 {
        const F = f64;
        var data: [3]F = undefined;
        fill(F, &data);
        return if (data[2] == 2 and data[1] == 1) 42 else 0;
    }
}.start, 42 };

pub const case_1668 = .{ struct {
    fn Grid(comptime T: type) type {
        return extern struct {
            data: [2][2]T,
            fn init(x: T) @This() {
                return .{ .data = .{ .{ 1, x }, .{ 2, 3 } } };
            }
        };
    }
    pub fn start() u8 {
        const m = Grid(f32).init(40);
        return @intFromFloat(m.data[0][1] + m.data[1][0]);
    }
}.start, 42 };

pub const case_1669 = .{ struct {
    fn read(comptime T: type, comptime v: ?T) u8 {
        return if (v) |inner| (if (inner == null) @as(u8, 39) else 1) else 2;
    }
    fn Table(comptime T: type) type {
        return struct {
            const V = T;
            fn get() u8 {
                return read(?V, @as(?V, null)) + read(?V, null) + read(?V, @as(?V, "x"));
            }
        };
    }
    pub fn start() u8 {
        return Table([]const u8).get();
    }
}.start, 42 };

pub const case_1670 = .{ struct {
    const Header = struct {
        data: Data,
        const Data = packed struct(u16) { n: u16 };
        fn tail(h: *align(8) Header, n: usize) [*]usize {
            return @as([*]usize, @ptrCast(h))[n..];
        }
    };
    var words: [8]usize = undefined;
    pub fn start() usize {
        const h: *align(8) Header = @ptrFromInt(@intFromPtr(&words));
        return @intFromPtr(h.tail(2)) - @intFromPtr(&words);
    }
}.start, 16 };

pub const case_1671 = .{ struct {
    const Node = struct { next: ?*const @This(), n: u8 };
    fn read(node: Node) u8 {
        const a = node.next orelse return 1;
        const b = a.next orelse return 2;
        if (b.next != null) return 3;
        return a.n * 10 + b.n;
    }
    pub fn start() u8 {
        return read(Node{ .n = 8, .next = &Node{ .n = 4, .next = &Node{ .n = 7, .next = null } } });
    }
}.start, 47 };

pub const case_1672 = .{ struct {
    pub fn start() u32 {
        comptime {
            const a: [6]u8 = "xyABCD".*;
            const p: *const u24 = @ptrCast(@alignCast(a[2..]));
            const n = p.*;
            if (n != 0x434241) @compileError("wrong bytes");
        }
        const f: f32 align(8) = 1.5;
        const bits: *const u32 = @ptrCast(&f);
        return bits.*;
    }
}.start, 1069547520 };

pub const case_1673 = .{ struct {
    fn ArgsTuple(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var fields: [params.len]type = undefined;
        inline for (params, 0..) |arg, i| fields[i] = arg.?;
        return @Tuple(&fields);
    }
    pub fn run(comptime f: anytype, args: ArgsTuple(@TypeOf(f))) u8 {
        const Args = @TypeOf(args);
        const Handler = struct {
            fn invoke(ctx: *const anyopaque) u8 {
                const ptr: *const Args = @ptrCast(@alignCast(ctx));
                return @call(.auto, f, ptr.*);
            }
        };
        return Handler.invoke(&args);
    }
    fn Box(comptime T: type) type {
        return struct {
            n: T,
            fn init(n: T) @This() {
                return .{ .n = n };
            }
        };
    }
    const Item = Box(u8);
    fn read(item: *Item, offset: u8) u8 {
        return item.n + offset;
    }
    const Group = struct {
        fn submit(_: *Group, f: anytype, args: ArgsTuple(@TypeOf(f))) u8 {
            return @call(.auto, f, args);
        }
    };
    fn forward(item: *Item) u8 {
        var group: Group = .{};
        return group.submit(read, .{ item, 4 });
    }
    pub fn start() u8 {
        var item = Item.init(39);
        return forward(&item);
    }
}.start, 43 };

pub const case_1674 = .{ struct {
    fn leaf(n: *u16) !void {
        n.* += 1;
        if (n.* == 42) return error.Stop;
    }
    fn a(n: *u16) !void {
        inline for (0..8) |_| try leaf(n);
    }
    fn b(n: *u16) !void {
        inline for (0..8) |_| try a(n);
    }
    fn c(n: *u16) !void {
        inline for (0..8) |_| try b(n);
    }
    fn d(n: *u16) !void {
        inline for (0..8) |_| try c(n);
    }
    fn walk(n: *u16) !void {
        try d(n);
        try d(n);
    }
    pub fn start() u8 {
        var n: u16 = 40;
        walk(&n) catch |err| return if (err == error.Stop) @intCast(n) else 1;
        return 2;
    }
}.start, 42 };

pub const case_1675 = .{ struct {
    const Handle = struct { ptr: ?*anyopaque, ops: *const Ops };
    const Ops = struct { read: *const fn (?*anyopaque, []const u8) u8 };
    const Reader = struct { bytes: [2]u8 };
    const Result = struct { n: u8 };
    var saved: []const u8 = "";
    pub fn start() u8 {
        var r = Reader{ .bytes = .{ 7, 42 } };
        const h = Handle{ .ptr = null, .ops = &.{ .read = read } };
        const result = parse(h, &r) catch return 1;
        return result.n;
    }
    inline fn parse(h: Handle, r: *Reader) error{Busy}!Result {
        if (h.ptr != null) return error.Busy;
        return .{ .n = relay(h, r) };
    }
    fn relay(h: Handle, r: *Reader) u8 {
        return h.ops.read(h.ptr, &r.bytes);
    }
    fn read(_: ?*anyopaque, bytes: []const u8) u8 {
        return bytes[1];
    }
}.start, 42 };

pub const case_1676 = .{ struct {
    const visible = true;
    const enabled = true;
    const Self = @This();
    const Mode = union(enum) { off: if (visible) void else noreturn, on, other: if (enabled) u64 else noreturn };
    mode: Mode,
    pending: bool,
    var state: Self = .{ .mode = .on, .pending = true };
    pub fn start() u8 {
        if (!state.pending) return 1;
        state.pending = false;
        if (state.pending) return 2;
        return 42;
    }
}.start, 42 };

pub const case_1677 = .{ struct {
    fn other(n: u32) anyerror!void {
        if (n == 1) return error.Mid;
        if (n == 2) return error.Zed;
        if (n == 3) return error.Low;
    }
    fn code(e: anyerror) u32 {
        return if (e == error.Alpha) 1 else if (e == error.Zed) 2 else if (e == error.Mid) 3 else if (e == error.Low) 4 else 5;
    }
    fn forward(f: *const fn (u32) anyerror!void, n: u32, _: *u32) anyerror!void {
        f(n) catch |e| switch (e) {
            error.Mid => return error.Alpha,
            else => return e,
        };
    }
    fn branch(f: *const fn (u32) anyerror!void, n: u32, out: *u32) anyerror!void {
        if (f(n)) {
            out.* = 9;
        } else |e| switch (e) {
            error.Mid => out.* = 7,
            else => out.* = 8,
        }
    }
    fn capture(f: *const fn (u32) anyerror!void, n: u32, out: *u32) anyerror!void {
        f(n) catch |e| switch (e) {
            error.Mid, error.Never => |x| {
                out.* = code(x);
            },
            else => |x| {
                out.* = code(x);
                return x;
            },
        };
    }
    fn labeled(f: *const fn (u32) anyerror!void, n: u32, out: *u32) anyerror!void {
        outer: {
            f(n) catch |e| switch (e) {
                error.Mid => |x| {
                    out.* = code(x);
                    break :outer;
                },
                else => |x| {
                    out.* = code(x);
                    break :outer;
                },
            };
            out.* = 6;
        }
    }
    fn plain(n: u32, w: *u32) anyerror!void {
        if (n % 2 == 1) try generic(n - 1, w);
    }
    fn generic(n: u32, w: anytype) anyerror!void {
        if (n == 0) return error.Mid;
        if (n == 4) return error.Zed;
        plain(n - 1, w) catch |e| switch (e) {
            error.Mid => return error.Alpha,
            else => return e,
        };
    }
    fn run(comptime kind: u8, first: u32, last: u32) u32 {
        var f: *const fn (u32) anyerror!void = &other;
        _ = &f;
        var total: u32 = 0;
        for (first..last) |n| {
            var out: u32 = 0;
            switch (kind) {
                0 => forward(f, @intCast(n), &out) catch |e| {
                    out = code(e);
                },
                1 => branch(f, @intCast(n), &out) catch |e| {
                    out = code(e);
                },
                2 => capture(f, @intCast(n), &out) catch |e| {
                    out = out * 10 + code(e);
                },
                else => labeled(f, @intCast(n), &out) catch |e| {
                    out = code(e);
                },
            }
            total = total * 100 + out;
        }
        return total;
    }
    pub fn pointer() u32 {
        return run(0, 0, 4);
    }
    pub fn conditional() u32 {
        return run(1, 0, 4);
    }
    pub fn captured() u32 {
        return run(2, 1, 3);
    }
    pub fn label() u32 {
        return run(3, 0, 3);
    }
    fn one(n: u32) u32 {
        var w: u32 = 0;
        generic(n, &w) catch |e| return code(e);
        return 5;
    }
    pub fn recursive() u32 {
        return one(0) * 1000 + one(1) * 100 + one(2) * 10 + one(6);
    }
}.captured, 322 };

pub const case_1678 = .{ struct {
    fn code(e: anyerror) u32 {
        return if (e == error.Zed) 2 else if (e == error.Mid) 3 else 8;
    }
    fn make(n: u32) anyerror!u64 {
        if (n == 1) return error.Zed;
        if (n == 2) return error.Mid;
        return 60 << 36;
    }
    fn show(v: anyerror!u64) u32 {
        const x = v catch |e| return code(e);
        return @intCast(x >> 36);
    }
    fn forward(v: anyerror!u64) anyerror!u64 {
        return v;
    }
    fn propagate(v: anyerror!u64) anyerror!u64 {
        return try v + (1 << 36);
    }
    fn save(v: anyerror!u64) u32 {
        var w = v;
        const before = show(w);
        w = error.Low;
        return before * 1000 + show(v) * 10 + show(w);
    }
    fn prong(v: anyerror!u64) u64 {
        return v catch |e| switch (e) {
            error.Zed => |x| code(x) + 10,
            else => |x| code(x) + 20,
        };
    }
    fn select(v: anyerror!u64, n: u32) u32 {
        const w = if (n == 1) v else make(2);
        return show(w);
    }
    const Named = error{ Mid, Zed };
    fn closed(v: Named!u64) u32 {
        const x = v catch |e| switch (e) {
            error.Mid => return 11,
            error.Zed => return 12,
        };
        return @intCast(x >> 36);
    }
    fn named(n: u32) Named!u64 {
        if (n == 1) return error.Zed;
        return 70 << 36;
    }
    fn empty(v: anyerror!void) u32 {
        v catch |e| return code(e);
        return 9;
    }
    pub fn forward_ok() u32 {
        return show(forward(make(0)));
    }
    pub fn forward_error() u32 {
        return show(forward(make(1)));
    }
    pub fn propagate_ok() u32 {
        return show(propagate(make(0)));
    }
    pub fn propagate_error() u32 {
        return show(propagate(make(2)));
    }
    pub fn save_ok() u32 {
        return save(make(0));
    }
    pub fn save_error() u32 {
        return save(make(1));
    }
    pub fn prong_named() u32 {
        return @intCast(prong(make(1)));
    }
    pub fn prong_other() u32 {
        return @intCast(prong(make(2)));
    }
    pub fn select_argument() u32 {
        return select(make(1), 1);
    }
    pub fn select_call() u32 {
        return select(make(1), 0);
    }
    pub fn closed_ok() u32 {
        return closed(named(0));
    }
    pub fn closed_error() u32 {
        return closed(named(1));
    }
    pub fn empty_ok() u32 {
        return empty({});
    }
    pub fn empty_error() u32 {
        return empty(error.Mid);
    }
}.select_call, 3 };

pub const case_1679 = .{ struct {
    const R = struct { bytes: []const u8 };
    fn forward() error{Bad}!R {
        var local = [_]u8{3};
        return make(&local);
    }
    pub fn start() u8 {
        const r = forward() catch return 0;
        return r.bytes[0];
    }
    fn make(input: []const u8) error{Bad}!R {
        if (input[0] != 3) return error.Bad;
        return .{ .bytes = "a" };
    }
}.start, 97 };

pub const case_1680 = .{ struct {
    const Part = union(enum) { raw: []const u8, encoded: []const u8 };
    const Row = struct { first: ?Part, second: ?Part };
    fn count(value: anytype) usize {
        switch (@typeInfo(@TypeOf(value))) {
            .@"struct" => |info| {
                var n: usize = 0;
                inline for (info.field_names) |name| n = n * 10 + count(@field(value, name));
                return n;
            },
            .optional => return if (value) |v| count(v) else 0,
            else => return switch (value) {
                .raw => |x| x.len,
                .encoded => |x| x.len + 1,
            },
        }
    }
    pub fn start() usize {
        var row = Row{ .first = null, .second = null };
        row.first = .{ .encoded = "abc" };
        return count(row);
    }
}.start, 40 };

pub const case_1681 = .{ struct {
    fn parse(comptime bytes: []const u8) u8 {
        if (bytes.len == 0) return 3;
        if (bytes.len != 2 or bytes[0] != 0) return 1;
        return bytes[1];
    }
    fn read(comptime text: []const u8) u8 {
        const view = text[1..4][1..3];
        const copy = view.*;
        const empty = text[2..2].*;
        const a = comptime parse(&copy);
        const b = comptime parse(view);
        const c = comptime parse(&empty);
        return a + b + c;
    }
    pub fn start() u8 {
        return read("xy\x00Bz");
    }
}.start, 135 };

pub const case_1682 = .{ struct {
    const A = struct { n: u8 };
    const B = struct { n: u8 };
    fn read(comptime T: type, a: T) u8 {
        return a.n;
    }
    pub fn start() u8 {
        return read(A, A{ .n = 40 }) + read(B, B{ .n = 2 });
    }
}.start, 42 };

pub const case_1683 = .{ struct {
    const H = struct {
        fn once(x: u32) u32 {
            return x;
        }
        fn twice(x: u32) u32 {
            return x * 2;
        }
        const run = &once;
    };
    fn call(args: anytype) u32 {
        return @call(.auto, @field(H, "run"), args);
    }
    pub fn start() u32 {
        return call(.{@as(u64, 7)});
    }
}.start, 7 };

pub const case_1684 = .{ struct {
    const Options = struct { index: usize };
    const Symbol = struct { name: ?[]const u8 };
    const Out = struct { saved: []const u8, n: u8 };
    pub fn start() u8 {
        var out = Out{ .saved = "z", .n = 0 };
        lend(&out, .{ .index = 1 });
        return out.n;
    }
    fn lend(out: *anyopaque, options: Options) void {
        var bytes = [_]u8{ 31, 42 };
        const s = Symbol{ .name = &bytes };
        for (0..2) |_| consume(out, options.index, s);
    }
    fn consume(out: *anyopaque, index: usize, s: Symbol) void {
        const dest: *Out = @ptrCast(@alignCast(out));
        if (s.name) |name| dest.n = name[index - 1];
    }
}.start, 31 };

pub const case_1685 = .{ struct {
    fn List(comptime T: type) type {
        return struct {
            const Self = @This();
            const Slice = []T;
            items: Slice,
            capacity: usize,
            fn init(buffer: Slice) Self {
                return .{ .items = buffer, .capacity = buffer.len };
            }
            fn second(self: *const Self) ?T {
                return self.items[1];
            }
        };
    }
    const Words = List([]const u16);
    pub fn start() u8 {
        var a = [_][]const u8{ "x", "ab" };
        var b = [_][]const u16{ &[_]u16{1}, &[_]u16{ 2, 513 } };
        const x = List([]const u8).init(&a);
        const y = Words.init(&b);
        if (x.capacity != 2) return 1;
        if (y.second()) |words| {
            if (words[1] != 513) return 2;
        } else return 3;
        if (x.second()) |bytes| return bytes[0];
        return 4;
    }
}.start, 97 };

pub const case_1686 = .{ struct {
    const View = struct { bytes: []const u8 };
    const R = struct { view: View, n: u8 };
    const U = union { val: R, other: u64 };
    const Q = struct { pad: u64, item: U };
    pub fn start() u8 {
        var q = make();
        var buf = [_]u8{ 1, 2 };
        q.item.val.view = View{ .bytes = &buf };
        buf[1] = 32;
        return if (q.pad == 3) q.item.val.n + q.item.val.view.bytes[1] else 0;
    }
    fn make() Q {
        return .{ .pad = 3, .item = U{ .val = .{ .n = 10, .view = .{ .bytes = "no" } } } };
    }
}.start, 42 };

pub const case_1687 = .{ struct {
    const R = struct { saved: []u8, address: usize, ptr: [*]const u8 };
    fn gather(r: *R, out: [][]u8, parts: []const []u8) void {
        for (parts, 0..) |buf, i| out[i] = buf;
        out[parts.len] = r.saved[1..];
        r.address = @intFromPtr(parts[0].ptr);
    }
    fn run(r: *R) void {
        var bytes = [_]u8{9};
        var data = [_][]u8{&bytes};
        var tmp: [2][]u8 = undefined;
        gather(r, &tmp, &data);
        tmp[1][0] += tmp[0][0];
    }
    pub fn start() u8 {
        var bytes = [_]u8{ 7, 33 };
        var r = R{ .saved = &bytes, .address = 0, .ptr = "a" };
        run(&r);
        return bytes[1];
    }
}.start, 42 };

pub const case_1688 = .{ struct {
    const A = struct { x: u8 };
    const B = struct { x: u8 };
    fn width(comptime C: type) u8 {
        return 2 + @sizeOf(C);
    }
    pub fn start() u8 {
        return width(A) * 10 + width(B);
    }
}.start, 33 };

pub const case_1689 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { n: T };
    }
    fn Make(comptime T: type) type {
        var types: [2]type = undefined;
        types[0] = Box(T);
        types[1] = Box(u8);
        const E = @Enum(u1, .exhaustive, &.{ "a", "b" }, &.{ 0, 1 });
        const U = @Union(.auto, E, &.{ "a", "b" }, &types, &.{ .{}, .{} });
        return struct { x: ?U };
    }
    pub fn start() u8 {
        const R = Make(u32);
        const empty: R = .{ .x = null };
        const full: R = .{ .x = .{ .b = .{ .n = 42 } } };
        if (empty.x != null or @sizeOf(R) != 12) return 1;
        return full.x.?.b.n;
    }
}.start, 42 };

pub const case_1690 = .{ struct {
    const U = union(enum) { off, on, unknown: []const u8 };
    fn Impl(comptime T: type) type {
        return struct {
            fn get() u8 {
                const KV = struct { []const u8, T };
                const kv: KV = .{ "on", .on };
                const other: KV = .{ "off", T.off };
                return if (kv[1] == .on and other[1] == .off) 42 else 2;
            }
        };
    }
    pub fn start() u8 {
        return Impl(U).get();
    }
}.start, 42 };

pub const case_1691 = .{ struct {
    var saved: usize = 0;
    const Handle = struct { ctx: *anyopaque };
    const Owner = struct {
        n: u8,
        parent: ?*anyopaque = null,
        fn handle(self: *Owner) Handle {
            return .{ .ctx = self };
        }
    };
    pub fn start() u8 {
        var total = Owner{ .n = 39 };
        const h = Handle{ .ctx = &total };
        run(h) catch return 0;
        return total.n;
    }
    fn run(extra: Handle) !void {
        for (0..3) |i| {
            var x = Owner{ .n = @intCast(i) };
            if (@call(.auto, take, .{ x.handle(), extra })) |_| {
                return error.Unexpected;
            } else |err| switch (err) {
                error.Next => {},
                else => |e| return e,
            }
        }
    }
    fn take(h: Handle, dest: Handle) !void {
        add(h, dest);
        const p: *Owner = @ptrCast(@alignCast(h.ctx));
        if (p.n == 4) return error.Bad;
        return error.Next;
    }
    fn add(h: Handle, dest: Handle) void {
        const p: *Owner = @ptrCast(@alignCast(h.ctx));
        const q: *Owner = @ptrCast(@alignCast(dest.ctx));
        q.n += p.n;
        saved = @intFromPtr(h.ctx);
    }
}.start, 42 };

pub const case_1692 = .{ struct {
    const R = struct { n: u32, flag: bool };
    fn pick(r: *R, flag: bool) u32 {
        var buf: R = undefined;
        const obj = if (flag) data: {
            buf = r.*;
            buf.flag = true;
            break :data &buf;
        } else r;
        obj.n += 1;
        return if (obj.flag) obj.n else r.n;
    }
    pub fn start() u8 {
        var x: R = .{ .n = 13, .flag = false };
        const a = pick(&x, true);
        const b = pick(&x, false);
        return @intCast(a + b + x.n);
    }
}.start, 42 };

pub const case_1693 = .{ struct {
    const moved = 0;
    fn check(comptime T: type, lhs: T, rhs: T, expected: T) !void {
        var x = lhs;
        x +|= rhs;
        if (x != expected) return error.Wrong;
    }
    pub fn start() u8 {
        check(i2, 1, 1, 1) catch unreachable;
        check(u2, 1, 1, 2) catch unreachable;
        check(i3, 1, 1, 2) catch unreachable;
        check(i2, -2, -1, -2) catch unreachable;
        return 5;
    }
}.start, 5 };

pub const case_1694 = .{ struct {
    const Table = struct { count: usize, entries: []const u8 };
    const Header = struct { table: ?Table };
    const State = struct {
        lookup: ?union(enum) { other: u32, direct: struct { base: usize, table: Table } },
    };
    fn init(header: Header, base: usize) State {
        return .{ .lookup = if (header.table) |t| .{ .direct = .{ .base = base, .table = t } } else null };
    }
    fn read(s: *const State) usize {
        const u = s.lookup orelse return 7;
        return switch (u) {
            .other => 0,
            .direct => |d| d.base + d.table.count + d.table.entries[0],
        };
    }
    pub fn start() u8 {
        const a = init(.{ .table = null }, 9);
        const b = init(.{ .table = .{ .count = 5, .entries = "!" } }, 4);
        if (read(&a) != 7 or read(&b) != 42) return 1;
        return 42;
    }
}.start, 42 };

pub const case_1695 = .{ struct {
    const A = struct { s: []const u8 = "hello", t: []const u8 = "" };
    fn get(comptime T: type, raw: ?*const anyopaque) T {
        return @as(*align(1) const T, @ptrCast(raw.?)).*;
    }
    pub fn start() u8 {
        const info = @typeInfo(A).@"struct";
        inline for (info.field_types, info.field_attrs, 0..) |T, attr, i| {
            const text = get(T, attr.default_value_ptr);
            if (i == 0 and (text.len != 5 or text[4] != 'o')) return 1;
            if (i == 1 and text.len != 0) return 2;
        }
        return 42;
    }
}.start, 42 };

pub const case_1696 = .{ struct {
    fn run(i: usize) u8 {
        var rows = [_][2]u8{ .{ 1, 2 }, .{ 3, 4 }, .{ 5, 6 } };
        @memmove(rows[i..].ptr, rows[0..2]);
        if (rows[1][0] != 1 or rows[2][1] != 4) return 1;
        const R = struct { x: u32, y: u8 };
        var records: [3]R = undefined;
        @memset(&records, .{ .x = 513, .y = 7 });
        records[2].y = 8;
        @memmove(records[0..i].ptr, records[1..]);
        if (records[0].x != 513 or records[0].y != 7 or records[1].y != 8) return 2;
        return 0;
    }
    pub fn main() u8 {
        return comptime run(1);
    }
}.main, 0 };

pub const case_1697 = .{ struct {
    pub fn start() u8 {
        const E = error{ Z, A };
        const x: E = @errorCast(error{ B, A }.A);
        return if (x == (E || error{B}).A) 42 else 0;
    }
}.start, 42 };

pub const case_1698 = .{ struct {
    const Self = @This();
    const Parent = struct {
        const Code = enum(u32) { a, b, _ };
    };
    fn pick(xs: []const Parent.Code, n: usize) ?[]const Self.Parent.Code {
        const slice: ?[]const Self.Parent.Code = switch (n) {
            0 => null,
            else => xs,
        };
        return slice;
    }
    pub fn start() u8 {
        if (pick(&.{.a}, 0) != null) return 7;
        return @intCast((pick(&.{ .a, .b }, 2) orelse return 0).len);
    }
}.start, 2 };

pub const case_1699 = .{ struct {
    fn code(comptime names: []const []const u8) u8 {
        if (names.len == 0) return 0;
        return @intCast(names[0].len * 10 + names[1].len + names[1][1]);
    }
    fn forward(comptime names: []const []const u8) u8 {
        return code(names);
    }
    pub fn start() u8 {
        return forward(&.{ "x", "abc" });
    }
}.start, 111 };

pub const case_1700 = .{ struct {
    const Handle = struct { ctx: *anyopaque };
    const Writer = struct { n: u8 };
    const Options = struct { bytes: []const u8 };
    var n: u8 = 7;
    var saved: usize = 0;
    pub fn start() u8 {
        const h = Handle{ .ctx = &n };
        var w = Writer{ .n = 1 };
        var bytes = [_]u8{35};
        send(h, &w, .{ .bytes = &bytes }) catch return 1;
        return w.n;
    }
    inline fn send(h: Handle, w: *Writer, opts: Options) error{Empty}!void {
        if (opts.bytes.len == 0) return error.Empty;
        write(h, w, opts);
    }
    fn write(h: Handle, w: *Writer, opts: Options) void {
        const value: *u8 = @ptrCast(h.ctx);
        w.n = value.* + opts.bytes[0];
    }
}.start, 42 };

pub const case_1701 = .{ struct {
    fn Pair(comptime T: type) type {
        return struct {
            items: [2]T,
            const Self = @This();
            pub const initial: Self = .{ .items = @splat(0x2a_00000000_00000007) };
            fn change(self: *Self) void {
                for (&self.items, 0..) |*word, i| {
                    word.* ^= i + 1;
                    word.* ^= 0x03_00000000_00000000;
                }
            }
        };
    }
    fn run(comptime P: type) u8 {
        var p = P.initial;
        p.change();
        if (p.items[0] != 0x29_00000000_00000006) return 1;
        if (p.items[1] != 0x29_00000000_00000005) return 2;
        return 0;
    }
    pub fn start() u8 {
        return run(Pair(u128));
    }
}.start, 0 };

pub const case_1702 = .{ struct {
    fn f(x: i63) i64 {
        return x -% 1;
    }
    pub fn start() i64 {
        return f(-4611686018427387904);
    }
}.start, 4611686018427387903 };

pub const case_1703 = .{ struct {
    const Doc = union(enum) { string: []const u8, markup: struct { kind: enum { md, plain }, value: []const u8 } };
    const Item = struct { label: []const u8, doc: ?Doc };
    fn mk(s: []const u8, md: bool) Item {
        const documentation: ?Doc = if (s.len > 0) .{ .markup = .{ .kind = if (md) .md else .plain, .value = s } } else null;
        const l: []const u8 = blk: {
            if (!md and s.len < 3) break :blk "z";
            break :blk s;
        };
        return .{ .label = l, .doc = documentation };
    }
    pub fn start() u8 {
        const a = mk("abcd", true);
        const b = mk("", false);
        const c = mk("abcde", false);
        if (b.doc != null or b.label.len != 1 or a.doc.?.markup.kind != .md or c.doc.?.markup.kind != .plain) return 1;
        return @intCast(a.doc.?.markup.value.len * 8 + c.doc.?.markup.value.len * 2);
    }
}.start, 42 };

pub const case_1704 = .{ struct {
    const State = struct { n: u8, saved: []u8 = undefined };
    const Handle = struct { ctx: *anyopaque };
    const Reader = struct { ctx: *anyopaque, bytes: [2]u8 };
    const Result = struct { value: u8 };
    fn read(h: Handle, r: *Reader) error{Empty}!Result {
        const state: *State = @ptrCast(@alignCast(r.ctx));
        const other: *State = @ptrCast(@alignCast(h.ctx));
        state.saved = &r.bytes;
        return .{ .value = state.n + other.n + r.bytes[1] };
    }
    fn clear(r: *Reader) void {
        r.bytes[1] = 0;
    }
    fn run() u8 {
        var state = State{ .n = 4 };
        var other = State{ .n = 7 };
        var r = Reader{ .ctx = &state, .bytes = .{ 12, 31 } };
        defer clear(&r);
        const result = read(.{ .ctx = &other }, &r) catch unreachable;
        return result.value;
    }
    pub fn start() u8 {
        return comptime run();
    }
}.start, 42 };

pub const case_1705 = .{ struct {
    inline fn read(n: u8) !void {
        if (n == 0) return error.Lost;
    }
    fn run(n: u8) error{ Abort, Lost } {
        try read(n);
        return error.Abort;
    }
    pub fn start() u8 {
        if (run(0) != error.Lost or run(1) != error.Abort) return 1;
        return 42;
    }
}.start, 42 };

pub const case_1706 = .{ struct {
    inline fn constant(T: type) T {
        return 1.25;
    }
    fn parse(T: type, ok: bool) error{Bad}!T {
        if (!ok) return error.Bad;
        return constant(T);
    }
    pub fn start() u8 {
        const a = parse(f128, true) catch return 1;
        if (a != 1.25) return 2;
        _ = parse(f128, false) catch return 42;
        return 3;
    }
}.start, 42 };

pub const case_1707 = .{ struct {
    fn pick(n: u8) u8 {
        var x: u8 = 0;
        x = switch (x) {
            0 => switch (n) {
                0 => return 7,
                1...1 => 11,
                2 => n,
                else => return 23,
            },
            else => x,
        };
        return x + 1;
    }
    pub fn start() u8 {
        return pick(0) + pick(1) + pick(2) + pick(3);
    }
}.start, 45 };

pub const case_1708 = .{ struct {
    const E = error{Full};
    fn get(comptime T: type, p: *T, fail: bool) E!*T {
        if (fail) return error.Full;
        return p;
    }
    pub fn start() usize {
        var a = [_]u32{ 1, 2, 3 };
        const q = get([3]u32, &a, false) catch return 0;
        q[2] = 39;
        _ = get([3]u32, &a, true) catch return a[2] + q.len;
        return 1;
    }
}.start, 42 };

pub const case_1709 = .{ struct {
    const Info = struct { name: ?[*:0]const u8 };
    fn pick(n: usize) u8 {
        const info: Info = .{ .name = switch (n) {
            0 => "!",
            0xffffffffffffffff => null,
            else => |addr| @ptrFromInt(addr),
        } };
        const name = info.name orelse return 2;
        return name[0];
    }
    pub fn start() u8 {
        return pick(0) + pick(0xffffffffffffffff) + pick(@intFromPtr("\x07"));
    }
}.start, 42 };

pub const case_1710 = .{ struct {
    fn select(rows: anytype, key: u8) u8 {
        if (rows.len != 3 or rows[2].len != 0) return 2;
        if (!rows[0][2] or rows[1][2]) return 4;
        if (@sizeOf(rows[0][3]) != 2 or @sizeOf(rows[1][3]) != 4) return 5;
        if (rows[0][0][0] == key) return rows[0][1];
        if (rows[1][0][0] == key) return rows[1][1];
        return 0;
    }
    fn pass(comptime rows: anytype, key: u8) u8 {
        return select(rows, key);
    }
    fn run(key: u8) u8 {
        return pass(.{ .{ "a", @as(u8, 86), true, u16 }, .{ "c", 13, false, u32 }, .{} }, key);
    }
    pub fn start() u8 {
        return run('a') - run('b');
    }
}.start, 86 };

pub const case_1711 = .{ struct {
    const Header = extern struct { offset: u64, size: u32 };
    fn take(comptime T: type, n: u32) error{Short}!T {
        if (n == 0) return error.Short;
        return .{ .offset = 0x100000003, .size = n };
    }
    pub fn start() u8 {
        const h = take(Header, 37) catch return 1;
        if (h.offset != 0x100000003 or h.size != 37) return 2;
        if (take(Header, 0)) |_| return 3 else |e| if (e != error.Short) return 4;
        return 42;
    }
}.start, 42 };

pub const case_1712 = .{ struct {
    const J = struct { x: u32, next: ?*J, list: []const u8 };
    const H = struct { jit: ?*anyopaque };
    const S = struct {
        handle: *H,
        fn get(self: *S) ?*J {
            const jp = self.handle.jit orelse return null;
            return @ptrCast(@alignCast(jp));
        }
    };
    pub fn start() u8 {
        var j: J = .{ .x = 42, .next = null, .list = "" };
        var h: H = .{ .jit = null };
        var s: S = .{ .handle = &h };
        if (s.get() != null) return 1;
        h.jit = &j;
        const p = s.get() orelse return 2;
        if (p != &j) return 3;
        return @intCast(p.x);
    }
}.start, 42 };

pub const case_1713 = .{ struct {
    const Tables = struct {
        fn Lookup(comptime alphabet: [64]u8) type {
            return struct {
                const bytes = alphabet;
                pub fn at(i: usize) u8 {
                    return bytes[i];
                }
                pub fn initial() u8 {
                    return alphabet[0];
                }
            };
        }
        const first = Lookup("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".*);
        const second = Lookup("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-!".*);
        fn read() u8 {
            return first.initial() + first.at(63);
        }
    };
    pub fn start() u8 {
        return Tables.read() + Tables.second.at(63);
    }
}.start, 145 };

pub const case_1714 = .{ struct {
    const Sink = struct { saved: []u8 };
    const Header = struct { context: *anyopaque, bytes: []u8 };
    pub fn start() u8 {
        var original = [_]u8{ 3, 5 };
        var sink = Sink{ .saved = &original };
        return run(&sink);
    }
    fn run(sink: *Sink) u8 {
        var bytes = [_]u8{ 13, 27 };
        var headers = [_]Header{.{ .context = sink, .bytes = &bytes }};
        var i: usize = 0;
        while (i < 2) : (i += 1) consume(headers[0..].ptr, i);
        return bytes[0] + bytes[1];
    }
    fn consume(h: [*]Header, i: usize) void {
        leaf(h, i);
    }
    fn leaf(h: [*]Header, i: usize) void {
        h[0].bytes[i] += 1;
    }
}.start, 42 };

pub const case_1715 = .{ struct {
    const Item = struct { addr: u64, n: u8 };
    noinline fn init(p: *Item, addr: u64, n: u8) void {
        p.* = .{ .addr = addr, .n = n };
    }
    pub fn start() u8 {
        var item: Item = undefined;
        init(&item, undefined, 37);
        item.addr = 5;
        return item.n + @as(u8, @intCast(item.addr));
    }
}.start, 42 };

pub const case_1716 = .{ struct {
    pub fn start() u8 {
        return 17;
    }
    comptime {
        const S = struct {
            bytes: [2]u8 = undefined,
            fn check(self: *@This()) void {
                self.bytes[0] = 42;
                if (self.bytes[0] != 42) unreachable;
            }
            fn cold() void {
                @compileError("cold");
            }
        };
        var s = S{};
        s.check();
    }
}.start, 17 };

pub const case_1717 = .{ struct {
    const Info = struct { kind: u8 };
    const Other = struct { kind: u8 };
    fn read(n: u8) error{ Missing, Denied }!Info {
        if (n == 0) return error.Missing;
        if (n == 1) return error.Denied;
        return .{ .kind = n };
    }
    fn get(n: u8) !u8 {
        const info: Info = read(n) catch |err| switch (err) {
            error.Missing => Info{ .kind = 42 },
            else => return err,
        };
        return info.kind;
    }
    pub fn start() u8 {
        return get(0) catch 1;
    }
}.start, 42 };

pub const case_1718 = .{ struct {
    const Elem = struct { a: u8, b: u16 align(4) };
    const labels = @typeInfo(Elem).@"struct".field_names;
    const types = @typeInfo(Elem).@"struct".field_types;
    const attrs = @typeInfo(Elem).@"struct".field_attrs;
    fn count() usize {
        return comptime blk: {
            var sizes: [labels.len]usize = undefined;
            for (types, attrs, 0..) |T, attr, i| {
                sizes[i] = @sizeOf(T) + (attr.@"align" orelse @alignOf(T));
            }
            break :blk sizes[0] + sizes[1] + labels.len;
        };
    }
    pub fn start() usize {
        return count();
    }
}.start, 10 };

pub const case_1719 = .{ struct {
    const Row = extern struct { x: u8 };
    fn View(comptime T: type) type {
        return @Pointer(.slice, @typeInfo([]const u8).pointer.attrs, T, null);
    }
    fn rows(comptime T: type, data: []const u8) View(T) {
        return @ptrCast(data);
    }
    pub fn start() u8 {
        return rows(Row, "Hi")[1].x;
    }
}.start, 105 };

pub const case_1720 = .{ struct {
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    fn encode(xs: anytype, upper: bool) [xs.len * 2]u8 {
        if (xs.len == 0) return [_]u8{};
        comptime check(@TypeOf(xs[0]) == u8);
        const table = "0123456789" ++ if (upper) "ABCDEF" else "abcdef";
        var buf: [xs.len * 2]u8 = undefined;
        for (xs, 0..) |x, i| {
            buf[i * 2] = table[x >> 4];
            buf[i * 2 + 1] = table[x & 15];
        }
        return buf;
    }
    pub fn start() u8 {
        const xs = [_]u8{ 0xab, 0, 0xf1 };
        const lo = encode(xs, false);
        const hi = encode(xs, true);
        if (lo.len != 6 or lo[0] != 'a' or lo[2] != '0' or lo[4] != 'f') return 1;
        if (hi[1] != 'B' or hi[3] != '0' or hi[4] != 'F') return 2;
        const tail = encode([_]u8{ 0xcd, 0xe9 }, false);
        return tail[2];
    }
}.start, 101 };

pub const case_1721 = .{ struct {
    fn View(comptime S: type) type {
        const p = @typeInfo(S).pointer;
        return @Pointer(.slice, p.attrs, p.child, null);
    }
    fn view(xs: anytype) View(@TypeOf(xs)) {
        return xs;
    }
    fn fill(comptime T: type, xs: []T) void {
        for (view(xs), 0..) |*v, i| v.* = @as(T, @floatFromInt(i));
    }
    pub fn start() u8 {
        const F = f16;
        var data: [3]F = undefined;
        fill(F, &data);
        return if (data[2] == 2 and data[1] == 1) 42 else 0;
    }
}.start, 42 };

pub const case_1722 = .{ struct {
    const Entry = extern struct { base: [*]u8, len: usize };
    const Input = union(enum) { bytes: []u8, entries: []const Entry };
    fn read(input: Input) usize {
        return switch (input) {
            .bytes => |b| b.len,
            .entries => |e| e[1].len + e.len,
        };
    }
    pub fn start() usize {
        var data: [13]u8 = @splat(3);
        var items = [_]Entry{ .{ .base = &data, .len = 4 }, .{ .base = &data, .len = 9 } };
        return read(.{ .entries = items[0..] });
    }
}.start, 11 };

pub const case_1723 = .{ struct {
    const Handle = struct { ctx: *anyopaque };
    const View = struct { bytes: []const u8 };
    var saved: usize = 0;
    pub fn start() u8 {
        var a: u8 = 10;
        var b: u8 = 15;
        return run(.{ .ctx = &a }, .{ .ctx = &b });
    }
    fn run(a: Handle, b: Handle) u8 {
        var buf = [_]u8{17};
        show(a, b, .{ .bytes = &buf }, "abc", 3) catch return 1;
        return 42;
    }
    inline fn show(a: Handle, b: Handle, view: View, path: []const u8, n: u8) !void {
        const x: *u8 = @ptrCast(a.ctx);
        const y: *u8 = @ptrCast(b.ctx);
        if (x.* + y.* + view.bytes[0] != 42 or path.len != n) return error.Bad;
        saved = @intFromPtr(view.bytes.ptr);
    }
}.start, 42 };

pub const case_1724 = .{ struct {
    noinline fn add(comptime T: type, x: T, y: T) T {
        return x +% y;
    }
    noinline fn sub(comptime T: type, x: T, y: T) T {
        return x -% y;
    }
    fn same(x: anytype, y: @TypeOf(x)) bool {
        return x == y;
    }
    fn check(comptime T: type, x: T, y: T, z: T) u8 {
        const sum = add(T, x, z);
        const diff = sub(T, y, z);
        if (!same(sum, 180288085365792623645017427730) or !same(diff, 340282366830794420780478295609259497590)) return 1;
        if ((comptime add(T, 90144042682896311822508713865, 90144042682896311822508713865)) != 180288085365792623645017427730) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u128, 90144042682896311822508713865, 340282366920938463463374607431768211455, 90144042682896311822508713865);
    }
}.start, 42 };

pub const case_1725 = .{ struct {
    pub fn start() u8 {
        const U = packed union { a: u16, b: i16 };
        _ = @as(U, undefined);
        return 0;
    }
}.start, 0 };

pub const case_1726 = .{ struct {
    const Flags = packed struct(u16) { ready: bool, _: u15 };
    const Iter = struct {
        n: u8,
        fn next(self: *Iter) !?Entry {
            if (self.n == 0) return null;
            self.n -= 1;
            const flags: Flags = @bitCast(@as(u16, 1));
            return .{ .value = self.n, .flags = flags };
        }
        const Entry = struct { value: u8, flags: Flags };
    };
    fn run() !u8 {
        var it = Iter{ .n = 43 };
        while (try it.next()) |entry| if (entry.flags.ready) return entry.value;
        return 2;
    }
    pub fn start() u8 {
        return run() catch 1;
    }
}.start, 42 };

pub const case_1727 = .{ struct {
    const File = struct { handle: i32, flags: Flags };
    const Other = struct { handle: i32, flags: Flags };
    const Flags = struct { nonblocking: bool };
    const Io = struct { userdata: ?*anyopaque, vtable: *const Table };
    const Reader = struct { io: Io, file: File };
    const Table = struct { other: *const fn () u8, seek: *const fn (?*anyopaque, File, i64) error{Denied}!void };
    fn other() u8 {
        return 9;
    }
    fn go(r: *Reader, offset: i64) error{Denied}!void {
        const io = r.io;
        return io.vtable.seek(io.userdata, r.file, offset);
    }
    pub fn start() u8 {
        var r: Reader = .{ .io = .{ .userdata = null, .vtable = &.{ .other = other, .seek = seek } }, .file = .{ .handle = 31, .flags = .{ .nonblocking = true } } };
        go(&r, -7) catch return 1;
        go(&r, 7) catch return 42;
        return 2;
    }
    fn seek(ctx: ?*anyopaque, f: File, n: i64) error{Denied}!void {
        _ = ctx;
        if (f.handle != 31 or !f.flags.nonblocking or n != -7) return error.Denied;
    }
}.start, 42 };

pub const case_1728 = .{ struct {
    const Token = opaque {};
    fn Box(comptime T: type) type {
        return struct { token: ?*Token, result: T };
    }
    fn run(ptr: *Token) u8 {
        var box: Box(u8) = undefined;
        box.token = ptr;
        return if (box.token == null) 1 else 42;
    }
    pub fn start() u8 {
        return run(@ptrFromInt(4096));
    }
}.start, 42 };

pub const case_1729 = .{ struct {
    const word = "\x43";
    fn sum(xs: []const u8) usize {
        var total: usize = xs.len;
        for (xs) |x| total += x;
        return total;
    }
    pub fn main() usize {
        const local = "\x01\x00\n";
        const alias = word;
        var n: usize = local.len;
        for (local) |c| n += c;
        return n + sum(alias) + sum("A") + sum("") + local[1..][2] + ""[0];
    }
}.main, 148 };

pub const case_1730 = .{ struct {
    const Kind = enum { a, b };
    const R = struct { kind: Kind, x: u16 = 0x1234 };
    fn highByte(p: anytype) u8 {
        const bytes: *align(2) const [2]u8 = @ptrCast(p);
        return bytes[1];
    }
    fn compare(val: R) u8 {
        const info = @typeInfo(R).@"struct";
        inline for (info.field_names, info.field_types, info.field_attrs) |name, F, attr| {
            const field_val = @field(val, name);
            if (attr.defaultValue(F)) |default_val| {
                return highByte(&default_val) + highByte(&field_val);
            }
        }
        return 0;
    }
    pub fn start() u8 {
        return compare(.{ .kind = .b, .x = 0x1834 });
    }
}.start, 42 };

pub const case_1731 = .{ struct {
    var a: usize = 0;
    var b: usize = 0;
    fn slot(T: type, comptime first: bool) error{Missing}!T {
        var result: T = undefined;
        fill(T, &result, first);
        return result;
    }
    fn fill(T: type, out: *T, comptime first: bool) void {
        if (first) out.* = @ptrFromInt(@intFromPtr(&a)) else out.* = @ptrFromInt(@intFromPtr(&b));
    }
    pub fn start() u8 {
        const p = slot(*?*const [2]u8, true) catch return 1;
        const q = slot(*?*const [2]u8, false) catch return 2;
        p.* = "A*";
        q.* = p.*;
        p.* = null;
        if (q.* == null) return 3;
        q.* = p.*;
        if (q.* != null) return 4;
        return 42;
    }
}.start, 42 };

pub const case_1732 = .{ struct {
    const State = enum { running, completed, detached };
    var trace: u8 = 0;
    fn mark(n: u8) void {
        trace = trace * 4 + n;
    }
    fn swap(state: State) State {
        mark(2);
        return state;
    }
    fn check(fail: bool) error{Closed}!void {
        mark(1);
        if (fail) return error.Closed;
    }
    fn run(state: State, fail: bool) error{Closed}!void {
        defer mark(1);
        defer switch (swap(state)) {
            .running => {},
            .completed => unreachable,
            .detached => mark(3),
        };
        errdefer mark(3);
        return check(fail);
    }
    pub fn start() u8 {
        run(.detached, false) catch return 1;
        if (trace != 109) return 2;
        trace = 0;
        run(.running, true) catch return trace;
        return 3;
    }
}.start, 121 };

pub const case_1733 = .{ struct {
    const Op = union(enum) {
        action: u32,
        skip,
        const List = struct {
            const Node = struct { next: u32 };
        };
        const Storage = union {
            free: List.Node,
            submission: Submission,
            const Submission = struct { node: List.Node, op: Op };
        };
    };
    pub fn start() u32 {
        var items: [2]Op.Storage = undefined;
        items[1] = .{ .submission = .{ .node = .{ .next = 10 }, .op = .{ .action = 11 } } };
        return items[1].submission.node.next + items[1].submission.op.action;
    }
}.start, 21 };

pub const case_1734 = .{ struct {
    const View = struct { bytes: []u8 };
    const T = struct { cb: *const fn (*anyopaque) u8 = lend };
    const R = struct { ops: *const T };
    fn safe(_: *anyopaque) u8 {
        return 42;
    }
    fn lend(q: *anyopaque) u8 {
        var bytes = [_]u8{ 7, 42 };
        var v = View{ .bytes = &bytes };
        return save(q, &v);
    }
    fn save(q: *anyopaque, v: *View) u8 {
        const out: *View = @ptrCast(@alignCast(q));
        out.bytes = v.bytes;
        return v.bytes[0];
    }
    const Table = struct { run: *const fn (*const T, u8) u8, ops: *const T };
    pub fn start() u8 {
        const table: *const Table = &.{ .run = run, .ops = &.{} };
        return table.run(table.ops, 42);
    }
    fn run(ops: *const T, n: u8) u8 {
        var buf = [_]u8{ 1, n };
        var out = View{ .bytes = &buf };
        return ops.cb(&out);
    }
}.start, 7 };

pub const case_1735 = .{ struct {
    inline fn f(x: u8) u8 {
        return x + 3;
    }
    fn run(x: u8) u8 {
        return f(x) + f(x + 1);
    }
    pub fn start() u8 {
        return run(0) + run(1);
    }
}.start, 16 };

pub const case_1736 = .{ struct {
    const S = struct { comptime skip: u8 = 3, rows: ?[]const []const u16 };
    fn valid(T: type) bool {
        return switch (@typeInfo(T)) {
            .@"struct" => |info| {
                for (info.field_types, info.field_attrs) |F, a| {
                    if (!a.@"comptime" and !valid(F)) return false;
                }
                return true;
            },
            .optional => |o| valid(o.child),
            .pointer => |p| p.size == .slice and p.child == []u16,
            else => false,
        };
    }
    pub fn start() u8 {
        return @intFromBool(comptime valid(S));
    }
}.start, 0 };

pub const case_1737 = .{ struct {
    fn scan(x: u8) u32 {
        var n: u32 = 0;
        outer: inline for ([_]u8{ 1, 2 }) |a| {
            inline for ([_]u8{ 3, 4 }) |b| {
                n = n * 10 + b;
                if (a * 10 + b == x) {
                    n += 1;
                    break :outer;
                }
            }
            n += 2;
        }
        return n;
    }
    pub fn answer() u32 {
        return scan(23);
    }
}.answer, 364 };

pub const case_1738 = .{ struct {
    inline fn check(a: anytype, b: anytype) u8 {
        return inner(@TypeOf(a, b), a, b);
    }
    fn inner(comptime T: type, a: T, b: T) u8 {
        if (a != null or b != null) return 1;
        return 42;
    }
    pub fn start() u8 {
        return check(@as(?*const anyopaque, null), null);
    }
}.start, 42 };

pub const case_1739 = .{ struct {
    const Source = struct {
        pub fn init() ItemOf(u8) {
            unreachable;
        }
    };
    fn ItemOf(comptime T: type) type {
        return struct { value: T };
    }
    fn Box(comptime T: type) type {
        const Item = @typeInfo(@TypeOf(T.init)).@"fn".return_type.?;
        return struct { item: Item };
    }
    pub fn probe() usize {
        return @sizeOf(Box(Source));
    }
}.probe, 1 };

pub const case_1740 = .{ struct {
    const T = extern struct {
        x: *const fn () callconv(.c) void,
    };
    pub fn start() usize {
        return @sizeOf(T);
    }
}.start, 8 };

pub const case_1741 = .{ struct {
    noinline fn get(n: u8) error{Bad}!?void {
        if (n == 0) return error.Bad;
        if (n == 1) return null;
        if (n == 2) return;
    }
    fn read(n: u8) u8 {
        const value = get(n) catch return 2;
        return if (value == null) 4 else 18;
    }
    pub fn start() u8 {
        return read(0) + read(1) + read(2) + read(3);
    }
}.start, 42 };

pub const case_1742 = .{ struct {
    const E = enum(u8) { a = 3, b = 39 };
    fn pick(use: bool, e: E) u8 {
        if (use) return @backingInt(e);
        return 3;
    }
    pub fn start() u8 {
        return pick(false, undefined) + pick(true, .b);
    }
}.start, 42 };

pub const case_1743 = .{ struct {
    const R = struct { name: ?[]const u8, id: u8 };
    fn copy(dst: []R, src: []const R) void {
        @memcpy(dst[0..src.len], src);
    }
    pub fn main() u8 {
        const src = [_]R{ .{ .name = null, .id = 2 }, .{ .name = "hi", .id = 9 } };
        var dst: [3]R = undefined;
        copy(&dst, &src);
        if (dst[0].name != null or dst[1].name.?.len != 2) return 1;
        return dst[1].name.?[1] + dst[0].id;
    }
}.main, 107 };

pub const case_1744 = .{ struct {
    fn get(n: u16) [2]u16 {
        return .{ n, n + 300 };
    }
    pub fn main() usize {
        const a = get(7);
        const b = get(9);
        return a[0] + b[1] + get(3).len;
    }
}.main, 318 };

pub const case_1745 = .{ struct {
    const Row = struct { value: u16, tag: u8 };
    fn put(rows: []Row, i: usize, n: u16) void {
        rows[i] = if (n < 10) Row{ .value = n + 7, .tag = 1 } else Row{ .value = n - 10, .tag = 2 };
    }
    pub fn start() u16 {
        var rows: [2]Row = undefined;
        put(&rows, 1, 5);
        put(&rows, 0, 40);
        if (rows[1].tag != 1 or rows[0].tag != 2) return 1;
        return rows[0].value + rows[1].value;
    }
}.start, 42 };

pub const case_1746 = .{ struct {
    fn choose(comptime a: bool) u8 {
        const x: u8 = 7;
        const y: u8 = 3;
        comptime var z: u8 = if (a) x else y;
        _ = &z;
        return z;
    }
    pub fn start() u8 {
        return choose(true) * 10 + choose(false);
    }
}.start, 73 };

pub const case_1747 = .{ struct {
    const cold = 0;
    noinline fn score(comptime T: type, comptime a: T) u8 {
        const bits: u32 = @bitCast(a[0]);
        return if (bits == 0x80000000) 7 else 3;
    }
    pub fn start() u8 {
        return score(@Vector(1, f32), .{0.0}) + score(@Vector(1, f32), .{-0.0});
    }
}.start, 10 };

pub const case_1748 = .{ struct {
    const Handle = struct { ctx: *anyopaque };
    const Item = struct { n: u32 };
    var saved: usize = 0;
    var g = Item{ .n = 19 };
    fn note(x: *Item) void {
        saved = @intFromPtr(x);
    }
    inline fn send(h: Handle, other: Handle) void {
        add(h, other);
    }
    pub fn start() u32 {
        var y = Item{ .n = 7 };
        note(&y);
        saved = 0;
        var x = Item{ .n = 23 };
        @call(.auto, send, .{ Handle{ .ctx = &x }, Handle{ .ctx = &g } });
        return x.n;
    }
    fn add(h: Handle, other: Handle) void {
        const x: *Item = @ptrCast(@alignCast(h.ctx));
        const y: *Item = @ptrCast(@alignCast(other.ctx));
        x.n += y.n;
        saved = @intFromPtr(h.ctx);
    }
}.start, 42 };

pub const case_1749 = .{ struct {
    fn read(all: bool) usize {
        const names = @typeInfo(struct { a: u8, b: u8, c: u8 }).@"struct".field_names;
        const count, const flags: [names.len]bool = if (all) b: {
            break :b .{ names.len, @splat(false) };
        } else b: {
            var n = names.len;
            var mask: [names.len]bool = @splat(false);
            mask[2] = true;
            n -= 1;
            break :b .{ n, mask };
        };
        const len = comptime flags.len;
        return count * len + @as(usize, @intFromBool(flags[2]));
    }
    pub fn start() usize {
        return read(true) * 10 + read(false);
    }
}.start, 97 };

pub const case_1750 = .{ struct {
    fn Inner(comptime E: type) type {
        return struct {
            pub const Value: type = E;
        };
    }
    fn Outer(comptime E: type) type {
        return struct {
            const I = Inner(E);
            const Key = I.Value;
            pub const Cursor = struct {
                n: u8,
                pub fn get(self: *Cursor) ?Key {
                    return if (self.n == 1) .a else null;
                }
            };
            pub fn cursor(n: u8) Cursor {
                return .{ .n = n };
            }
        };
    }
    pub fn start() u8 {
        const E = enum(u8) { a = 42, b = 7 };
        var it = Outer(E).cursor(1);
        return @backingInt(it.get() orelse return 1);
    }
}.start, 42 };

pub const case_1751 = .{ struct {
    const Lib = struct {
        const Counter = struct {
            const Options = struct {};
            value: u8,
            pub fn init(_: Options) Counter {
                return .{ .value = 41 };
            }
        };
    };
    fn read(comptime T: type) u8 {
        var counter: T = .init(.{});
        counter.value += 1;
        return counter.value;
    }
    fn Select(comptime flag: bool) type {
        return switch (flag) {
            true => Lib.Counter,
            false => u8,
        };
    }
    pub fn start() u8 {
        const T = Select(true);
        return read(T);
    }
}.start, 42 };

pub const case_1752 = .{ struct {
    const n: u8 = 11;
    const R = struct { empty: ?*const u8 = null, p: ?*const u8 };
    fn pack(p: *const u8) R {
        return R{ .p = p };
    }
    pub fn start() u8 {
        const r = comptime pack(&n);
        if (r.empty != null or r.p != &n) unreachable;
        return r.p.?.*;
    }
}.start, 11 };

pub const case_1753 = .{ struct {
    fn baz() ![]const u8 {
        return "ok";
    }
    fn bar(out: *?[]const u8) !void {
        out.* = try baz();
    }
    fn empty(out: *?[]const u8) void {
        out.* = "";
    }
    fn clear(out: *?[]const u8) void {
        out.* = null;
    }
    fn read(p: *const ?[]const u8) usize {
        const view = p.* orelse return 99;
        return view.len;
    }
    pub fn start() u8 {
        var x: ?[]const u8 = null;
        const alias = &x;
        if (read(alias) != 99) return 6;
        bar(&x) catch return 1;
        const saved = alias.* orelse return 2;
        if (saved.len != 2 or saved[0] != 'o') return 3;
        empty(alias);
        if (x == null or read(&x) != 0) return 4;
        clear(&x);
        if (x != null) return 5;
        return saved[1];
    }
}.start, 107 };

pub const case_1754 = .{ struct {
    fn Index(comptime E: type) type {
        const n = @typeInfo(E).@"enum".field_names.len;
        return struct {
            pub const Key = E;
            pub const count: comptime_int = n;
            pub fn key() E {
                return .b;
            }
        };
    }
    fn Map(comptime E: type, comptime T: type) type {
        return struct {
            const Indexer = Index(E);
            const Value = T;
            const Key = Indexer.Key;
            values: [Indexer.count]Value,
            const Entry = struct { key: Key, value: *Value };
            const Iter = struct {
                values: *[Indexer.count]Value,
                fn next(it: @This()) ?Entry {
                    return Entry{ .key = Indexer.key(), .value = &it.values[2] };
                }
            };
            fn iter(self: *@This()) Iter {
                return .{ .values = &self.values };
            }
        };
    }
    pub fn start() u16 {
        const E = enum { a, b, c };
        var table: Map(E, u16) = .{ .values = .{ 1, 2, 42 } };
        const it = table.iter();
        const entry = it.next().?;
        if (entry.key != .b) return 0;
        return entry.value.*;
    }
}.start, 42 };

pub const case_1755 = .{ struct {
    pub fn start() u8 {
        const E = enum(u128) { a = 1, b = 0x80000000000000000000000000000001, c = 0xffffffffffffffffffffffffffffffff };
        var e: E = .a;
        if (e == .b) return 1;
        var n: u128 = undefined;
        n = @backingInt(E.b);
        e = @fromBackingInt(@intCast(n));
        if (@tagName(e)[0] != 'b') return 4;
        e = .c;
        if (@backingInt(e) != 0xffffffffffffffffffffffffffffffff) return 2;
        const S = enum(i95) { a = -19807040628566084398385987584, b };
        if (@backingInt(S.b) != -19807040628566084398385987583) return 3;
        return 42;
    }
}.start, 42 };

pub const case_1756 = .{ struct {
    const Entry = struct { code: usize, mark: usize };
    const Other = struct { code: usize, mark: usize };
    const State = struct { cache: ?[]Entry };
    const Raw = struct { cache: []Entry };
    fn read(items: []const Entry) usize {
        return items[1].mark;
    }
    fn replace(s: *State, entries: []Entry) usize {
        s.cache = entries;
        if (s.cache) |cache| return read(cache);
        return 1;
    }
    pub fn start() usize {
        var entries = [_]Entry{ .{ .code = 7, .mark = 3 }, .{ .code = 9, .mark = 39 } };
        var raw = Raw{ .cache = entries[0..0] };
        const n = replace(@ptrCast(&raw), &entries);
        return n + raw.cache.len;
    }
}.start, 41 };

pub const case_1757 = .{ struct {
    const Item = union(enum) { a: u32, b: struct { x: u16, y: u16 }, none };
    fn shift(items: []Item) void {
        @memmove(items[1..], items[0 .. items.len - 1]);
    }
    fn val(i: Item) u32 {
        return switch (i) {
            .a => |n| n,
            .b => |p| p.x * 2 + p.y,
            .none => 0,
        };
    }
    pub fn start() u8 {
        var items = [_]Item{ .{ .a = 7 }, .{ .b = .{ .x = 3, .y = 4 } }, .none, .none };
        shift(&items);
        return @intCast(val(items[0]) + val(items[1]) * 2 + val(items[2]) + val(items[3]) + 11);
    }
}.start, 42 };

pub const case_1758 = .{ struct {
    const Row = struct {
        data: [3]f32,
        fn maximum(x: @This(), y: @This()) @This() {
            const a: @Vector(3, f32) = x.data;
            const b: @Vector(3, f32) = y.data;
            return .{ .data = @max(a, b) };
        }
    };
    pub fn start() u8 {
        const row = Row{ .data = .{ 3, 4, 40 } };
        const r = row.maximum(.{ .data = .{ 2, 5, 42 } });
        return @intFromFloat(r.data[2]);
    }
}.start, 42 };

pub const case_1759 = .{ struct {
    const Box = struct { view: []const u8 };
    fn set(b: *Box, parts: []const []const u8) void {
        b.view = parts[1];
    }
    pub fn start() u8 {
        var b = Box{ .view = "!" };
        apply(set, &b, "*Z");
        return b.view[0];
    }
    fn apply(cb: *const fn (*Box, []const []const u8) void, b: *Box, x: []const u8) void {
        cb(b, &.{ "", x });
    }
}.start, 42 };

pub const case_1760 = .{ struct {
    const Tag = union(enum) { a, b };
    const Args = struct {
        pub fn Opt(comptime tag: Tag) type {
            return struct {
                pub const kind = tag;
                value: u8,
            };
        }
    };
    const Impl = struct {
        pub const apply = make(u8);
        pub const number = 1;
    };
    fn make(comptime T: type) fn (T, Args.Opt(.a)) u8 {
        return struct {
            fn f(x: T, opt: Args.Opt(.a)) u8 {
                return x + opt.value;
            }
        }.f;
    }
    fn count(comptime T: type) comptime_int {
        comptime {
            var n: usize = 0;
            for (@typeInfo(T).@"struct".decl_names) |name| {
                if (@typeInfo(@TypeOf(@field(T, name))) == .@"fn") n += 1;
            }
            return n;
        }
    }
    pub fn start() u8 {
        return count(Impl) + 42;
    }
}.start, 43 };

pub const case_1761 = .{ struct {
    const E = error{ Busy, Closed };
    fn get(closed: bool) error{Closed}!usize {
        if (closed) return error.Closed;
        return 4294967300;
    }
    fn read(comptime T: type, actual: T) u8 {
        if (actual) |n| return if (n == 4294967300) 40 else 1 else |err| return if (err == error.Closed) 2 else 3;
    }
    pub fn start() u8 {
        return read(E!usize, get(false)) + read(E!usize, get(true));
    }
}.start, 42 };

pub const case_1762 = .{ struct {
    const R = struct { n: u32 };
    fn make(x: u8) error{ A, B }!R {
        if (x == 0) return error.A;
        if (x == 1) return error.B;
        return .{ .n = x };
    }
    fn consume(r: R) u32 {
        return r.n + 10;
    }
    fn get(x: u8) error{ B, C }!u32 {
        return consume(make(x) catch |err| switch (err) {
            error.A => return error.C,
            error.B => |e| return e,
        });
    }
    pub fn start() u8 {
        if (get(0)) |_| return 1 else |e| if (e != error.C) return 2;
        if (get(1)) |_| return 3 else |e| if (e != error.B) return 4;
        return @intCast(get(32) catch return 5);
    }
}.start, 42 };

pub const case_1763 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { x: T, code: ?u21 };
    }
    fn make(x: u8) Box(u8) {
        return .{ .x = x, .code = 0x10002 };
    }
    pub fn start() u8 {
        const x = make(40);
        const y = comptime make(2);
        return x.x + y.x + @as(u8, @truncate(x.code.?));
    }
}.start, 44 };

pub const case_1764 = .{ struct {
    const builtin = @import("builtin");
    const U = union(enum) {
        value: if (mode != .ideal) Word else u8,
        end,
        const Word = u16;
        const Mode = enum(u8) { ideal = 7, unsafe = 20 };
        const mode: Mode = switch (builtin.target.cpu.arch) {
            .aarch64 => .ideal,
            else => .unsafe,
        };
    };
    pub fn start() u16 {
        const u: U = .{ .value = 300 };
        return u.value;
    }
}.start, 300 };

pub const case_1765 = .{ struct {
    const lib = struct {
        pub const Item = struct { x: u8 };
    };
    fn check(n: anytype, a: ?lib.Item) u8 {
        if (a) |item| return item.x;
        return n;
    }
    pub fn start() u8 {
        return check(@as(u8, 11), null) + check(@as(u8, 10), .{ .x = 31 });
    }
}.start, 42 };

pub const case_1766 = .{ struct {
    const Item = struct { n: u8 };
    fn get(n: u8) error{ Missing, Bad }!Item {
        if (n == 0) return error.Missing;
        if (n == 1) return error.Bad;
        return .{ .n = n };
    }
    fn stat(item: Item) error{Bad}!u8 {
        if (item.n == 4) return error.Bad;
        return item.n;
    }
    fn run(n: u8, hits: *u8) error{Bad}!u8 {
        outer: {
            const value = blk: {
                var item = get(n) catch |err| switch (err) {
                    error.Missing => break :outer,
                    else => |e| return e,
                };
                defer hits.* += 1;
                item.n += 2;
                break :blk try stat(item);
            };
            return value;
        }
        return 17;
    }
    pub fn start() u8 {
        var hits: u8 = 0;
        if ((run(0, &hits) catch return 1) != 17) return 2;
        if (run(1, &hits)) |_| return 3 else |e| if (e != error.Bad) return 4;
        if (hits != 0) return 5;
        if (run(2, &hits)) |_| return 6 else |e| if (e != error.Bad) return 7;
        if (hits != 1) return 8;
        const value = run(40, &hits) catch return 9;
        if (hits != 2) return 10;
        return value;
    }
}.start, 42 };

pub const case_1767 = .{ struct {
    fn check(x: u16) anyerror!void {
        if (x != 512) return error.Bad;
    }
    fn apply(comptime T: type, f: *const fn (T) anyerror!void, x: T) anyerror!void {
        f(x) catch |err| return err;
    }
    pub fn start() u8 {
        apply(u16, check, 512) catch return 1;
        apply(u16, check, 513) catch return 42;
        return 2;
    }
}.start, 42 };

pub const case_1768 = .{ struct {
    const Id = union(enum) { text: []const u8, number: u32 };
    const Other = union(enum) { text: []const u8, number: u32 };
    fn child(comptime T: type) u8 {
        switch (@typeInfo(T)) {
            .optional => |opt| return if (opt.child == Id) 42 else 2,
            else => return 3,
        }
    }
    pub fn start() u8 {
        if (child(?Other) != 2) return 1;
        return child(?Id);
    }
}.start, 42 };

pub const case_1769 = .{ struct {
    fn Make(comptime T: type) type {
        const U = struct {
            a: u8,
            b: bool,
            const tag = T;
        };
        return U;
    }
    fn Other(comptime T: type) type {
        const U = struct {
            a: u8,
            b: bool,
            const tag = T;
        };
        return U;
    }
    fn same(x: anytype, y: anytype) u8 {
        const equal = @TypeOf(x) == @TypeOf(y);
        return switch (@TypeOf(x)) {
            @TypeOf(y) => if (equal) 1 else 8,
            else => if (equal) 9 else 2,
        };
    }
    pub fn start() u8 {
        var a: Make(u8) = undefined;
        var b: Make(u8) = undefined;
        var p: ?*Make(u8) = null;
        var q: ?*Make(u8) = null;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 1 };

pub const case_1770 = .{ struct {
    const Child = struct { text: []const u8, next: *U };
    const U = union(enum) { data: Child, n: u8 };
    const Row = struct { value: U, id: u8 };
    fn read(bytes: []u8) u8 {
        const rows: []Row = @ptrCast(@alignCast(bytes));
        rows[1].id = 40;
        return @intCast(rows[1].id + rows.len);
    }
    pub fn start() u8 {
        var data: [80]u8 align(8) = undefined;
        return read(&data);
    }
}.start, 42 };

pub const case_1771 = .{ struct {
    const Selected = u8;
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    pub fn start() u8 {
        const S = struct {
            fn Id(comptime T: type) type {
                const U = @Int(.unsigned, @typeInfo(T).int.bits);
                return opaque {
                    fn id(x: U) U {
                        return x;
                    }
                };
            }
        };
        if (S.Id(u8) != S.Id(i8) or S.Id(u8) == S.Id(i16)) return 1;
        if (S.Id(i7) != S.Id(u7) or S.Id(i7) == S.Id(i8)) return 4;
        const a = S.Id(i8).id(42);
        const b = S.Id(u16).id(300);
        comptime check(@TypeOf(a) != @TypeOf(b));
        const O = S.Id(u8);
        comptime check(O == S.Id(i8));
        if (O == opaque {}) return 5;
        if (@typeInfo(O).@"opaque".decl_names.len != 0) return 3;
        if (b != 300 or @TypeOf(a) != u8) return 2;
        return if (S.Id(i8) == S.Id(Selected)) a else 17;
    }
}.start, 42 };

pub const case_1772 = .{ struct {
    const empty = true;
    const Item = struct { n: u8 };
    const items: []const Item = if (empty) &[_]Item{} else &[_]Item{.{ .n = 40 }} ++ &[_]Item{.{ .n = 3 }};
    pub fn start() u8 {
        var sum: u8 = 0;
        for (items) |item| sum += item.n;
        return sum;
    }
}.start, 0 };

pub const case_1773 = .{ struct {
    const Options = struct { enabled: bool = true, size: usize = 39 };
    fn Make(comptime opts: Options) type {
        return struct {
            fn read() u8 {
                return if (opts.enabled) opts.size else 7;
            }
        };
    }
    pub fn start() u8 {
        return Make(config).read();
    }
    const config: Options = .{};
}.start, 39 };

pub const case_1774 = .{ struct {
    fn join(comptime a: []const []const u8) []const u8 {
        var s: []const u8 = "";
        for (a) |item| s = s ++ (if (s.len > 0) " " else "") ++ item;
        return s;
    }
    pub fn start() u8 {
        const s = comptime join(&.{ "abc", "d" });
        return if (s.len == 5 and s[3] == ' ' and s[4] == 'd') 42 else 1;
    }
}.start, 42 };

pub const case_1775 = .{ struct {
    const Buffer = struct { end: usize, calls: usize };
    fn drain(b: *Buffer, stop: usize) error{Failed}!void {
        b.calls += 1;
        if (b.calls == stop) return error.Failed;
        b.end -= 1;
    }
    fn run(b: *Buffer, stop: usize) !usize {
        var sum: usize = 0;
        while (b.end > 2) {
            {
                const tail = b.end - 2;
                b.end = 2;
                defer b.end += tail;
                try drain(b, stop);
            }
            sum += b.end;
        }
        return sum;
    }
    pub fn start() usize {
        var b = Buffer{ .end = 5, .calls = 0 };
        const n = run(&b, 4) catch return 1;
        if (n != 9 or b.end != 2 or b.calls != 3) return 2;
        b.end = 7;
        return run(&b, 5) catch b.end * 10 + b.calls;
    }
}.start, 65 };

pub const case_1776 = .{ struct {
    const Bar = extern struct { handle: i32 };
    pub fn start() u8 {
        return read(make(42));
    }
    fn make(n: i32) Bar {
        return .{ .handle = n };
    }
    fn read(b: Bar) callconv(.c) u8 {
        return @intCast(b.handle);
    }
}.start, 42 };

pub const case_1777 = .{ struct {
    fn get(count: *u8) error{ A, B }!u8 {
        count.* += 1;
        return error.B;
    }
    fn check(err: anyerror) u8 {
        const x: error{ B, C } = @errorCast(err);
        if (x != error.B) return 1;
        var count: u8 = 0;
        const saved = get(&count);
        const cast: error{B}!u8 = @errorCast(saved);
        if (cast != error.B or error.B != cast) return 2;
        const n = cast catch 41;
        return n + count;
    }
    pub fn start() u8 {
        return check(error.B);
    }
}.start, 42 };

pub const case_1778 = .{ struct {
    fn read(n: u8) error{ Impossible, Missing, Denied, Bad, Fatal }!usize {
        if (n == 0) return error.Missing;
        if (n == 1) return error.Denied;
        if (n == 2) return error.Bad;
        if (n == 3) return error.Fatal;
        return 2;
    }
    fn find(n: u8) error{ Fatal, Bad }!u8 {
        search: {
            var buf = [_]u8{ 5, 11, 17 };
            const bytes = if (read(n)) |len| buf[0..len] else |err| switch (err) {
                error.Impossible => unreachable,
                error.Missing, error.Denied => break :search,
                error.Bad, error.Fatal => |e| return e,
            };
            return bytes[bytes.len - 1];
        }
        return 7;
    }
    fn check(n: u8) u8 {
        return find(n) catch |err| switch (err) {
            error.Bad => 23,
            error.Fatal => 31,
        };
    }
    pub fn start() u8 {
        return check(4);
    }
}.start, 11 };

pub const case_1779 = .{ struct {
    fn check() bool {
        const a: [2][1][3]u12 = .{
            .{.{ 0x321, 0x654, 0x987 }},
            .{.{ 0xcba, 0xfed, 0x81a }},
        };
        const n: u72 = @bitCast(a);
        const signed: i72 = @bitCast(a);
        return n == 0x81a_fed_cba_987_654_321 and signed < 0;
    }
    pub fn start() u8 {
        if (!comptime check()) return 0;
        return @intFromBool(check());
    }
}.start, 1 };

pub const case_1780 = .{ struct {
    fn add(x: u8) u8 {
        return x + 1;
    }
    const data = blk: {
        const x = add(19);
        break :blk .{ .x = x, .y = add(add(x)) };
    };
    inline fn second() u8 {
        return data.y;
    }
    pub fn start() u8 {
        return data.x + second();
    }
}.start, 42 };

pub const case_1781 = .{ struct {
    fn attempt(n: u8) error{ A, B, C }!void {
        if (n == 1) return error.A;
        if (n == 2) return error.B;
        if (n == 3) return error.C;
    }
    fn run(n: u8) u8 {
        var x: u8 = 1;
        attempt(n) catch |err| switch (err) {
            error.A => x = 4,
            error.B => x = 8,
            error.C => return 13,
        };
        return x * 2 + 1;
    }
    pub fn start() u8 {
        if (run(0) != 3 or run(1) != 9 or run(2) != 17) return 1;
        return 29 + run(3);
    }
}.start, 42 };

pub const case_1782 = .{ struct {
    const W = struct {
        n: u32 = 0,
        fn write(w: *W, v: anytype) error{Full}!void {
            const T = @TypeOf(v);
            switch (@typeInfo(T)) {
                .int => w.n = w.n * 3 + v,
                .bool => w.n += @intFromBool(v),
                .@"union" => |u| {
                    const Tag = u.tag_type.?;
                    inline for (u.field_names) |name| if (v == @field(Tag, name)) try w.write(@field(v, name));
                },
                .@"struct" => |s| {
                    if (@hasDecl(T, "stringify")) return v.stringify(w);
                    inline for (s.field_names, s.field_types) |name, field_type| {
                        var emit = true;
                        if (@typeInfo(field_type) == .optional) {
                            if (@field(v, name) == null) emit = false;
                        }
                        if (emit) try w.write(@field(v, name));
                    }
                },
                .optional => if (v) |x| {
                    try w.write(x);
                },
                .pointer => |p| switch (p.size) {
                    .one => return w.write(v.*),
                    else => for (v) |x| {
                        try w.write(x);
                    },
                },
                else => unreachable,
            }
        }
    };
    const Range = struct { a: u32, b: u32 };
    const Sel = struct { range: Range, parent: ?*const Sel = null };
    fn run() error{Full}!u32 {
        const outer: Sel = .{ .range = .{ .a = 1, .b = 2 } };
        const s: Sel = .{ .range = .{ .a = 3, .b = 0 }, .parent = &outer };
        var w: W = .{};
        try w.write(s);
        return @intCast(w.n - 44);
    }
    pub fn start() u8 {
        return @intCast(run() catch 1);
    }
}.start, 42 };

pub const case_1783 = .{ struct {
    const Self = @This();
    const Mode = union(enum) { escape_codes, no_color, windows_api: noreturn, count: u32 };
    const native_os = @import("builtin").os.tag;
    const is_windows = native_os == .windows;
    n: u8,
    stderr_mode: Mode = .no_color,
    process_spawn_mutex: if (is_windows) u32 else void = if (is_windows) 1 else {},
    var state: Self = .initial;
    pub fn start() u8 {
        return state.n;
    }
    fn fail() void {
        @compileError("effect");
    }
    pub const initial: Self = .{ .n = 42, .stderr_mode = .escape_codes, .process_spawn_mutex = {} };
}.start, 42 };

pub const case_1784 = .{ struct {
    const Set = error{ Mid, Zed, Low };
    fn wide(n: u32) Set!u64 {
        if (n == 1) return error.Mid;
        if (n == 2) return error.Zed;
        return @as(u64, n + 40) << 36;
    }
    fn code(e: anyerror) u32 {
        return if (e == error.Mid) 1 else if (e == error.Zed) 2 else if (e == error.Low) 3 else 9;
    }
    fn show(v: Set!u64) u32 {
        const x = v catch |e| return code(e);
        return @intCast(x >> 36);
    }
    fn arm(n: u32) u32 {
        var u = wide(n);
        const v: Set!u64 = if (n == 1) error.Low else u;
        u = 7 << 36;
        return show(v) * 100 + show(u);
    }
    fn first(n: u32) u32 {
        var u = wide(n);
        const v = if (n == 0) u else wide(n + 1);
        u = 7 << 36;
        return show(v) * 100 + show(u);
    }
    fn writes(n: u32) u32 {
        var k: u32 = 1;
        const v: Set!u64 = if (n == 1) blk: {
            k += 4;
            break :blk error.Low;
        } else wide(n);
        return show(v) * 100 + k;
    }
    pub fn armOk() u32 {
        return arm(0);
    }
    pub fn armNew() u32 {
        return arm(1);
    }
    pub fn armSaved() u32 {
        return arm(2);
    }
    pub fn firstOk() u32 {
        return first(0);
    }
    pub fn firstError() u32 {
        return first(1);
    }
    pub fn writesNew() u32 {
        return writes(1);
    }
    pub fn writesSaved() u32 {
        return writes(2);
    }
}.firstError, 207 };

pub const case_1785 = .{ struct {
    fn swap(comptime T: type, a: *T, b: *T) void {
        const tmp = a.*;
        a.* = b.*;
        b.* = tmp;
    }
    fn less(_: void, a: comptime_int, b: comptime_int) bool {
        return a < b;
    }
    fn move(c: anytype, pivot: *usize) void {
        pivot.* = 2;
        c.exchange(pivot.*);
    }
    fn sort(comptime T: type, items: []T) void {
        const C = struct {
            data: []T,
            pub fn exchange(c: @This(), i: usize) void {
                if (less({}, c.data[i], c.data[0])) swap(T, &c.data[0], &c.data[i]);
            }
        };
        var pivot: usize = 1;
        move(C{ .data = items }, &pivot);
    }
    fn Select(comptime T: type) type {
        var values = @typeInfo(T).@"enum".field_values[0..3].*;
        sort(comptime_int, &values);
        if (values[0] != 3 or values[1] != 5 or values[2] != 9) @compileError("wrong pivot");
        return u32;
    }
    pub fn start() usize {
        return @sizeOf(Select(enum(u8) { a = 9, b = 5, c = 3 }));
    }
}.start, 4 };

pub const case_1786 = .{ struct {
    const Other = error{Other};
    fn ErrorOf(comptime S: type) type {
        return error{Bad} || S.Error;
    }
    fn Parser(comptime T: type) type {
        return struct {
            pub fn parse(n: u32, source: anytype) ErrorOf(@TypeOf(source.*))!T {
                if (n == 9) return error.Bad;
                source.pos += 1;
                return if (n > 4) .{ .str = "abc"[0 .. n - 4] } else .{ .int = n };
            }
        };
    }
    const Tok = union(enum) {
        int: u32,
        str: []const u8,
        pub const parse = Parser(@This()).parse;
    };
    const Source = struct {
        pos: u32,
        pub const Error = Other;
    };
    pub fn start() u32 {
        var src: Source = .{ .pos = 0 };
        if (Tok.parse(9, &src)) |_| return 0 else |_| {}
        const a = Tok.parse(3, &src) catch return 1;
        const b = Tok.parse(6, &src) catch return 1;
        return a.int + @as(u32, @intCast(b.str.len)) + 35 + src.pos;
    }
}.start, 42 };

pub const case_1787 = .{ struct {
    const Box = struct { ptr: *u8, n: u8 };
    fn pick(count: usize) u8 {
        var a: u8 = 2;
        var b: u8 = 5;
        var first = Box{ .ptr = &a, .n = 3 };
        const last = Box{ .ptr = &b, .n = 7 };
        const box = found: {
            for (0..count) |_| break :found first;
            break :found last;
        };
        first.n = 9;
        box.ptr.* += box.n;
        return a * 10 + b;
    }
    pub fn start() u8 {
        return pick(1) + pick(0);
    }
}.start, 87 };

pub const case_1788 = .{ struct {
    const Mode = enum { a, b };
    fn size(comptime T: type) u8 {
        const text = "x" ++ switch (T) {
            []const u8 => "a",
            ?[]const u8 => "bb",
            else => "cccc",
        };
        return text.len;
    }
    pub fn start() u8 {
        return size(Mode) + size([]const u8) + 10 * size(?[]const u8);
    }
}.start, 37 };

pub const case_1789 = .{ struct {
    fn get(comptime T: type, noalias p: *const T) T {
        return p.*;
    }
    pub fn start() u8 {
        const x: u8 = 17;
        return get(u8, &x);
    }
}.start, 17 };

pub const case_1790 = .{ struct {
    const shift = 123;
    const W = u32;
    const B = 7;
    fn read(comptime T: type, x: struct { n: T }) struct { sum: T } {
        return .{ .sum = x.n + 1 };
    }
    inline fn inner(comptime T: type, comptime bias: u8, x: T) u8 {
        const Local = struct {
            fn run(n: T) u8 {
                return @as(u8, @intCast(read(T, .{ .n = n }).sum)) + bias;
            }
        };
        return Local.run(x);
    }
    inline fn outer(comptime T: type, comptime bias: u8, x: T) u8 {
        return inner(T, bias, x);
    }
    pub fn start() u8 {
        return outer(u8, 3, 10) + outer(W, B, 20);
    }
}.start, 42 };

pub const case_1791 = .{ struct {
    const Label = struct { s: []const u8 = "" };
    const Row = struct { help: []const u8, label: Label = .{} };
    fn rows() []const Row {
        var r: []const Row = &.{};
        r = r ++ [_]Row{.{ .label = .{ .s = "hi" }, .help = "xyz" }};
        return r ++ [_]Row{ .{ .help = "long" }, .{ .label = .{ .s = "xy" }, .help = "uvw" } };
    }
    fn count(comptime a: []const Row) u8 {
        var n: u8 = 0;
        inline for (a) |row| {
            if (row.label.s.len == 0) continue;
            n += 21;
        }
        return n;
    }
    pub fn start() u8 {
        const a = comptime rows() ++ [_]Row{.{ .help = "last" }};
        if (a.len != 4 or a[3].help[1] != 'a') return 2;
        if (a[2].label.s[0] != 'x' or a[2].help[1] != 'v') return 1;
        if (a[0].label.s[1] != 'i' or a[0].help[2] != 'z') return 0;
        return count(a);
    }
}.start, 42 };

pub const case_1792 = .{ struct {
    const E = enum { a, b };
    const U = union(E) { a: u8, b };
    pub fn start() u8 {
        return switch (U{ .a = 2 }) {
            .a => 42,
            .b => 1,
        };
    }
}.start, 42 };

pub const case_1793 = .{ struct {
    fn probe() u8 {
        const Item = struct { a: u8, b: u8 };
        var grid = [_][2]Item{
            [_]Item{ .{ .a = 123, .b = 5 }, .{ .a = 9, .b = 13 } },
            [_]Item{ .{ .a = 7, .b = 19 }, .{ .a = 3, .b = 41 } },
        };
        const old = grid[1];
        grid[1][0].b = 10;
        return old[0].b + grid[1][0].b + grid[0][1].b;
    }
    pub fn start() u8 {
        return probe() + (comptime probe());
    }
}.start, 84 };

pub const case_1794 = .{ struct {
    const Handle = struct { ptr: ?*anyopaque, tag: usize };
    const Reader = struct { handle: Handle, bytes: []u8, more: []u8, name: []const u8 };
    fn reader(h: Handle, bytes: []u8) Reader {
        return init(h, bytes, &.{});
    }
    pub fn start() u8 {
        return read(.{ .ptr = null, .tag = 1 });
    }
    fn read(h: Handle) u8 {
        var bytes = [_]u8{ 7, 42 };
        const r = reader(h, &bytes);
        const offset = @intFromPtr(r.bytes.ptr) - @intFromPtr(&bytes);
        return r.bytes[r.handle.tag] + @as(u8, @truncate(offset));
    }
    fn init(h: Handle, bytes: []u8, more: []u8) Reader {
        return .{ .handle = h, .bytes = bytes, .more = more, .name = "a" };
    }
}.start, 42 };

pub const case_1795 = .{ struct {
    const Model = struct { n: u8 };
    const Item = struct { custom: *const fn (u8) error{Bad}!Model };
    fn pick(i: Item, n: u8) u8 {
        const x = i.custom(n) catch return 2;
        return x.n;
    }
    pub fn start() u8 {
        const i: Item = .{ .custom = get };
        return pick(i, 39) + pick(i, 0);
    }
    fn get(n: u8) !Model {
        if (n == 0) return error.Bad;
        return .{ .n = n + 1 };
    }
}.start, 42 };

pub const case_1796 = .{ struct {
    const Item = struct { id: u8 };
    const Other = struct { id: u8 };
    const Registry = struct { items: []Item = &[_]Item{} };
    const Parsed = struct { value: Registry };
    fn get(parsed: Parsed) Registry {
        return parsed.value;
    }
    pub fn start() u8 {
        if (get(.{ .value = .{} }).items.len != 0) return 1;
        var buf = [_]Item{.{ .id = 42 }};
        const result = get(.{ .value = .{ .items = &buf } });
        return result.items[0].id;
    }
}.start, 42 };

pub const case_1797 = .{ struct {
    fn apply(comptime T: type, comptime op: fn (T) u8, data: T) u8 {
        return op(data);
    }
    pub fn start() u8 {
        return apply([]const []const u8, read, &.{ "abc", "*" });
    }
    fn read(paths: []const []const u8) u8 {
        return @intCast(paths[1][0]);
    }
}.start, 42 };

pub const case_1798 = .{ struct {
    fn fill(comptime n: usize) []const u8 {
        const a: [n]u8 = @splat(' ');
        return &a;
    }
    fn check(comptime label: []const u8) u8 {
        const text = comptime label ++ fill(6 - label.len);
        return if (text.len == 6 and text[2] == 'c' and text[3] == ' ') 42 else 1;
    }
    pub fn start() u8 {
        return check("abc");
    }
}.start, 42 };

pub const case_1799 = .{ struct {
    const Doc = struct { src: [:0]u8 };
    const Entry = struct { value: *Doc };
    fn replace(entry: Entry, other: Doc) void {
        entry.value.src = other.src;
    }
    pub fn start() u8 {
        var a = [_:0]u8{1};
        var b = [_:0]u8{ 2, 3 };
        var doc: Doc = .{ .src = &a };
        replace(.{ .value = &doc }, .{ .src = &b });
        doc.src[1] = 39;
        return b[1] + a[0] + @as(u8, @intCast(doc.src.len));
    }
}.start, 42 };
