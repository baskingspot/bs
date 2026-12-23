pub const case_2400 = .{ struct {
    const E = enum(i16) { none, left = -513, right = 1501 };
    const Other = enum(i16) { none, left = -513, right = 1025 };
    fn read(x: E) i16 {
        return @backingInt(x);
    }
    pub fn start() i16 {
        const a = comptime blk: {
            const names = @typeInfo(E).@"enum".field_names[1..];
            var values: [names.len]E = undefined;
            for (names, 0..) |name, i| values[i] = @field(E, name);
            break :blk values;
        };
        return read(a[0]) + 2 * read(a[1]);
    }
}.start, 2489 };

pub const case_2401 = .{ struct {
    inline fn pick(small: bool, n: if (small) u8 else u16) if (small) bool else u32 {
        if (small) return n == 7 else return n * 10;
    }
    pub fn start() u32 {
        if (!pick(true, 7)) return 0;
        return pick(false, 300);
    }
}.start, 3000 };

pub const case_2402 = .{ struct {
    fn check(x: i12, n: u4, big: u64) u8 {
        if (x << n != -2048 or @as(i12, 1) << 11 != -2048) return 1;
        if (-x >> n != -1 or @as(i12, -2048) >> 11 != -1) return 2;
        if (@shlExact(-x, n) != -2048 or @shrExact(x << n, n) != -1) return 3;
        if (x <<| big != 2047 or -x <<| big != -2048) return 4;
        if (@as(i12, -1) <<| 15 != -2048 or @as(i12, 1) <<| 12 != 2047) return 5;
        return switch (x) {
            -2048...15 => 42,
            else => 6,
        };
    }
    pub fn start() u8 {
        return check(1, 11, 4294967296);
    }
}.start, 42 };

pub const case_2403 = .{ struct {
    var count: u32 = 0;
    fn next(ok: bool) error{End}!u32 {
        count += 1;
        if (!ok) return error.End;
        return 55;
    }
    fn read(ok: bool) u32 {
        _ = next(ok) catch |err| switch (err) {
            error.End => return 7,
        };
        return 3;
    }
    pub fn start() u32 {
        const x: anyerror!u32 = 1;
        _ = x catch |err| switch (err) {
            comptime unreachable => unreachable,
            else => unreachable,
        };
        const a = read(true);
        const b = read(false);
        return count * 100 + a * 10 + b;
    }
}.start, 237 };

pub const case_2404 = .{ struct {
    const Item = struct { value: u8 };
    fn List(comptime T: type) type {
        return struct {
            items: []T,
            fn slot(self: *@This()) *T {
                return &self.items[0];
            }
            fn set(self: *@This(), item: T) void {
                self.slot().* = item;
            }
        };
    }
    pub fn start() u8 {
        var data = [_]*const Item{&.{ .value = 5 }};
        var list = List(*const Item){ .items = &data };
        list.set(&.{ .value = 42 });
        return data[0].value;
    }
}.start, 42 };

pub const case_2405 = .{ struct {
    pub fn start() u8 {
        var n: u8 = 1;
        for (0..2) |_| _ = again: switch (@as(u8, 0)) {
            0 => {
                n += 1;
                continue :again 1;
            },
            else => {
                n *= 3;
            },
        };
        return n;
    }
}.start, 21 };

pub const case_2406 = .{ struct {
    fn get(comptime T: type, fail: bool) !T {
        if (fail) return error.Z;
        return 42;
    }
    fn read(fail: bool) error{ A, Z }!u8 {
        return get(u8, fail);
    }
    fn run() u8 {
        return read(false) catch unreachable;
    }
    pub fn start() u8 {
        return comptime run();
    }
}.start, 42 };

pub const case_2407 = .{ struct {
    const E = enum(u32) { a, b, c };
    const Data = union { left: struct { E, E }, right: struct { u32, E } };
    fn set(p: []Data, n: u8, e: E) void {
        const ptr = switch (n) {
            1 => &p[0].left[0],
            2 => &p[0].right[1],
            else => unreachable,
        };
        ptr.* = e;
    }
    pub fn start() u8 {
        var a = [_]Data{Data{ .left = .{ .a, .b } }};
        var b = [_]Data{Data{ .right = .{ 42, .a } }};
        set(&a, 1, .c);
        set(&b, 2, .c);
        if (a[0].left[1] != .b or a[0].left[0] != .c or b[0].right[1] != .c) return 1;
        return @intCast(b[0].right[0]);
    }
}.start, 42 };

pub const case_2408 = .{ struct {
    fn other(n: u32) anyerror!void {
        if (n == 3) return error.Hidden;
    }
    fn dynamic(f: *const fn (u32) anyerror!void, n: u32) anyerror!void {
        if (n == 1) return error.Zed;
        if (n % 2 == 0) try dynamic(f, n - 1);
        return f(n);
    }
    fn plain(n: u32, w: *u32) anyerror!void {
        if (n % 2 == 1) try generic(n - 1, w);
    }
    fn generic(n: u32, w: anytype) anyerror!void {
        w.* += 1;
        if (n == 0) return error.Mid;
        if (n == 4) return error.Zed;
        try plain(n - 1, w);
    }
    fn code(e: anyerror) u32 {
        return if (e == error.Zed) 1 else if (e == error.Hidden) 2 else if (e == error.Mid) 3 else 4;
    }
    fn first(n: u32) u32 {
        var f: *const fn (u32) anyerror!void = &other;
        _ = &f;
        dynamic(f, n) catch |e| return code(e);
        return 5;
    }
    fn second(n: u32) u32 {
        var w: u32 = 0;
        generic(n, &w) catch |e| return w * 10 + code(e);
        return w * 10;
    }
    pub fn identity() u32 {
        return first(2) * 10 + first(4);
    }
    pub fn ranks() u32 {
        return second(2) * 100 + second(6);
    }
}.ranks, 2321 };

pub const case_2409 = .{ struct {
    const U = union { a: u32, b: u64 };
    fn copy(to: []U, from: []U) void {
        @memcpy(to, from);
    }
    pub fn start() u64 {
        var x: [2]U = undefined;
        x[0] = .{ .a = 4 };
        x[1] = .{ .b = 25 };
        var y: [2]U = undefined;
        copy(&y, &x);
        return y[0].a + y[1].b;
    }
}.start, 29 };

pub const case_2410 = .{ struct {
    fn size(b: bool) error{Bad}!usize {
        if (b) return error.Bad;
        return 42;
    }
    fn work() !usize {
        const n = comptime z: {
            @setEvalBranchQuota(2000);
            break :z try size(false);
        };
        return n;
    }
    pub fn start() usize {
        return work() catch 0;
    }
}.start, 42 };

pub const case_2411 = .{ struct {
    const Table = struct {
        n: u8,
        call: *const fn (*const @This()) u8,
        fn get(self: *const @This()) u8 {
            return self.n;
        }
    };
    pub fn start() u8 {
        const t: Table = .{ .n = 42, .call = Table.get };
        return t.call(&t);
    }
}.start, 42 };

pub const case_2412 = .{ struct {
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
        if (!same(sum, -1569275433846670190958947355801916604025588861116008628224) or !same(diff, 1569275433846670190958947355801916604025588861116008628223)) return 1;
        if ((comptime add(T, 1569275433846670190958947355801916604025588861116008628223, 1)) != -1569275433846670190958947355801916604025588861116008628224) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(i191, 1569275433846670190958947355801916604025588861116008628223, -1569275433846670190958947355801916604025588861116008628224, 1);
    }
}.start, 42 };

pub const case_2413 = .{ struct {
    const Context = struct { ptr: *anyopaque };
    const Options = struct { ctx: Context, n: *u8 };
    var saved: usize = 0;
    fn fill(T: type, out: *T, flag: bool, opts: Options) error{Bad}!void {
        if (!flag) return error.Bad;
        const p: *u8 = @ptrCast(opts.ctx.ptr);
        out.* = .{ p.*, read(opts.n) };
    }
    pub fn start() u8 {
        const T = struct { u8, u8 };
        var t: T = undefined;
        var a: u8 = 7;
        var b: u8 = 35;
        fill(T, &t, true, .{ .ctx = .{ .ptr = &a }, .n = &b }) catch return 1;
        return t[0] + t[1];
    }
    fn read(n: *u8) u8 {
        return n.*;
    }
}.start, 42 };

pub const case_2414 = .{ struct {
    fn Counter(comptime initial: u8) type {
        return struct {
            n: u8,
            pub const init: @This() = .{ .n = initial };
        };
    }
    const A = Counter(30);
    const B = Counter(11);
    var a = A.init;
    pub fn start() u8 {
        a.n += 1;
        return a.n + b.n;
    }
    var b: B = B.init;
}.start, 42 };

pub const case_2415 = .{ struct {
    const Loc = struct { end: u32 };
    const Node = struct { loc: Loc };
    const Parser = struct {
        n: Node,
        calls: u8 = 0,
        fn node(p: *Parser) *Node {
            p.calls += 1;
            return &p.n;
        }
    };
    pub fn start() u8 {
        var p: Parser = .{ .n = .{ .loc = .{ .end = 0 } } };
        p.node().loc = .{ .end = 41 };
        return @as(u8, @intCast(p.n.loc.end)) + p.calls;
    }
}.start, 42 };

pub const case_2416 = .{ struct {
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
        const value = run(0, 1) catch 6;
        if (log != 24) return 0;
        return value;
    }
}.start, 7 };

pub const case_2417 = .{ struct {
    const Child = struct { text: []const u8, next: *U };
    const U = union(enum) { data: Child, n: u8 };
    const Row = struct { value: U, other: ?U, id: u8 };
    fn read(bytes: [*]align(8) u8) u8 {
        const p: [*]Row = @ptrCast(bytes);
        const rows = p[0..2];
        rows[1].id = 40;
        return @intCast(rows[1].id + rows.len);
    }
    pub fn start() u8 {
        var data: [192]u8 align(8) = undefined;
        return read(&data);
    }
}.start, 42 };

pub const case_2418 = .{ struct {
    inline fn width(comptime T: type) u8 {
        const E = enum(T) { a, b };
        if (@typeInfo(E).@"enum".tag_type != T) return 0;
        return @bitSizeOf(E);
    }
    pub fn start() u8 {
        return width(i33) + width(u95);
    }
}.start, 128 };

pub const case_2419 = .{ struct {
    const E = enum { a, b };
    const U = union(enum) { e: E, n: u32 };
    fn read(i: usize) u8 {
        const xs = [_]?U{ U{ .e = .b }, null, U{ .n = 29 } };
        if (xs[i] == null) return 3;
        if (i == 2) return @intCast(xs[i].?.n);
        return if (xs[i].?.e == E.b) 10 else 1;
    }
    pub fn start() u8 {
        return read(0) + read(1) + read(2);
    }
}.start, 42 };

pub const case_2420 = .{ struct {
    const Dep = struct { n: usize };
    const Row = struct { value: *Dep, flag: ?u8 };
    fn put(rows: []Row, deps: []Dep) void {
        for (deps, 0..) |*dep, i| {
            rows[i] = .{ .value = dep, .flag = 7 };
        }
    }
    fn publish(rows: []Row) void {
        var deps = [_]Dep{ .{ .n = 11 }, .{ .n = 35 } };
        put(rows, &deps);
    }
    pub fn start() usize {
        var rows: [2]Row = undefined;
        publish(&rows);
        return 42;
    }
}.start, 42 };

pub const case_2421 = .{ struct {
    const T = f32;
    fn width(comptime F: type) u16 {
        if (@sizeOf(F) != @alignOf(F)) unreachable;
        if (@bitSizeOf(F) != @sizeOf(F) * 8) unreachable;
        return @typeInfo(F).float.bits;
    }
    fn identity(comptime x: anytype) u16 {
        return width(@TypeOf(x));
    }
    pub fn start() u16 {
        if (@TypeOf(@as(f16, 0), @as(f32, 0)) != f32) unreachable;
        return identity(@as(T, 0)) + identity(@as(f16, 0)) + width(f32);
    }
}.start, 80 };

pub const case_2422 = .{ struct {
    fn code(comptime names: []const []const u8) u8 {
        if (names.len == 0) return 0;
        return @intCast(names[0].len * 10 + names[1].len + names[1][1]);
    }
    fn forward(comptime names: []const []const u8) u8 {
        return code(names);
    }
    pub fn start() u8 {
        return forward(&.{});
    }
}.start, 0 };

pub const case_2423 = .{ struct {
    const Handle = struct { ctx: *anyopaque };
    const Item = struct {
        n: u8,
        fn run(self: *Item, h: Handle, f: anytype, args: Args(@TypeOf(f))) void {
            apply(self, h, args[0]);
        }
    };
    const Output = struct { bytes: [2]u8 };
    fn Args(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var fields: [params.len]type = undefined;
        inline for (params, 0..) |arg, i| fields[i] = arg.?;
        return @Tuple(&fields);
    }
    fn callback(_: *Output) void {}
    var saved: usize = 0;
    pub fn start() u8 {
        var x = Item{ .n = 7 };
        var y = Item{ .n = 35 };
        var z = Output{ .bytes = .{ 1, 2 } };
        const h = Handle{ .ctx = &y };
        x.run(h, callback, .{&z});
        return z.bytes[1];
    }
    fn apply(x: *Item, h: Handle, z: *Output) void {
        const y: *Item = @ptrCast(@alignCast(h.ctx));
        saved = @intFromPtr(z);
        z.bytes[1] = x.n + y.n;
    }
}.start, 42 };

pub const case_2424 = .{ struct {
    const Shelf = struct {
        const capacity = 7;
        const Row = extern struct { cells: [capacity]u8 };
        fn width() u8 {
            return measure(Row);
        }
    };
    fn measure(comptime T: anytype) u8 {
        return @sizeOf(T);
    }
    pub fn start() u8 {
        return Shelf.width();
    }
}.start, 7 };

pub const case_2425 = .{ struct {
    const Loc = struct { start: u32, end: u32 };
    fn update(p: *?Loc, x: Loc) u32 {
        if (p.*) |fd| return fd.end;
        p.* = x;
        return 0;
    }
    pub fn start() u32 {
        var first: ?Loc = null;
        if (update(&first, .{ .start = 2, .end = 42 }) != 0) return 1;
        return update(&first, .{ .start = 3, .end = 7 });
    }
}.start, 42 };

pub const case_2426 = .{ struct {
    var events: u8 = 0;
    fn mark(id: u8) void {
        events = events * 4 + id;
    }
    fn fixed() !u8 {
        return error.Second;
    }
    fn check(i: u8, x: u8) !void {
        if (x == 6 and i == 2) return error.Third;
    }
    fn leaf(x: u8) !u8 {
        defer mark(2);
        errdefer mark(3);
        var i: u8 = 0;
        while (i < 3) : (i += 1) {
            try check(i, x);
            if (x == 0) return 0;
            if (i == x) return error.First;
        }
        if (x == 3) return try comptime fixed();
        if (x == 4) return comptime fixed();
        return switch (x) {
            7 => x,
            8 => error.Second,
            else => unreachable,
        };
    }
    fn forward(x: u8) !u8 {
        defer mark(1);
        errdefer mark(2);
        return leaf(x);
    }
    fn decode(x: u8) u8 {
        const n = forward(x) catch |e| {
            if (e == error.Second) return 2;
            if (e == error.Third) return 3;
            return 1;
        };
        return n;
    }
    pub fn main() u8 {
        const n = decode(0);
        return events + n;
    }
}.main, 9 };

pub const case_2427 = .{ struct {
    const pad = 17;
    const A = u6;
    fn number(comptime T: type, x: T, y: f32) f64 {
        return @as(f64, @floatFromInt(x +% 1)) + y;
    }
    fn pick(comptime T: type, x: T, a: f32, xs: []const u8, b: f64, base: usize) ?usize {
        if (number(T, x, a) != b) return null;
        return base + xs[1];
    }
    fn check(x: u8) u8 {
        const xs = [_]u8{ 1, x };
        const n = pick(A, 31, 1.5, &xs, 1.5, 0xffffffffffffffd5) orelse return 91;
        if (n != 0xffffffffffffffff) return 1;
        return x;
    }
    pub fn start() u8 {
        const replay = comptime check(42);
        if (check(42) != replay) return 2;
        return replay;
    }
}.start, 91 };

pub const case_2428 = .{ struct {
    const Result = struct { items: []u8, count: u8 };
    const Writer = struct {
        scratch: [2]u8 = undefined,
        count: u8,
        fn take(w: *Writer, items: []u8) Result {
            return .{ .items = items, .count = w.count };
        }
    };
    fn write(out: *Result) void {
        var w: Writer = .{ .count = 40 };
        out.* = w.take(out.items[1..]);
    }
    pub fn start() u8 {
        var bytes = [_]u8{ 9, 2 };
        var out: Result = .{ .items = &bytes, .count = 0 };
        write(&out);
        return out.count + out.items[0];
    }
}.start, 42 };

pub const case_2429 = .{ struct {
    const Row = struct {
        n: u8,
        fn init(bytes: [2]u8) Row {
            return .{ .n = bytes[1] };
        }
        fn read(self: Row) u8 {
            return self.n;
        }
        fn size(self: *const Row, extra: usize) usize {
            return self.n + extra;
        }
    };
    const Table = struct {
        const pair = "a*".*;
        const rows = struct { first: Row, last: Row }{
            .first = Row.init("xy".*),
            .last = Row.init(pair),
        };
        fn first() u8 {
            return rows.first.read();
        }
    };
    pub fn start() usize {
        const last = Table.rows.last;
        var input: [3]u8 = undefined;
        var output: [last.size(input.len)]u8 = undefined;
        _ = &input;
        _ = &output;
        return output.len + Table.rows.last.read() + Table.first() + last.read();
    }
}.start, 250 };

pub const case_2430 = .{ struct {
    fn inc(x: u8) u8 {
        return x + 2;
    }
    fn dec(x: u8) u8 {
        return x - 3;
    }
    const Op = struct { name: []const u8, apply: fn (u8) u8 };
    const ops = [_]Op{ .{ .apply = inc, .name = "i" }, .{ .name = "d", .apply = dec } };
    pub fn start() u8 {
        return ops[0].apply(10);
    }
}.start, 12 };

pub const case_2431 = .{ struct {
    const U = union(enum) { number: []const u8, array_end, other: [3]u8 };
    fn next(s: []const u8) !U {
        return .{ .number = s };
    }
    fn expect(ok: bool) !void {
        if (!ok) return error.Bad;
    }
    fn check(u: U) !void {
        try expect(u != .array_end);
        switch (u) {
            .number => |v| {
                try expect(v.len == 2);
            },
            else => {},
        }
    }
    fn run(s: anytype) !void {
        const a = try next(s);
        try check(a);
    }
    fn attempt(s: []const u8) u8 {
        run(s) catch |err| return if (err == error.Bad) 41 else 0;
        return 1;
    }
    pub fn start() u8 {
        return attempt("ab") + attempt("x");
    }
}.start, 42 };

pub const case_2432 = .{ struct {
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
    fn callback(_: *Item, _: u32) void {}
}.start, 42 };

pub const case_2433 = .{ struct {
    const key = "extra";
    fn Box(comptime T: type) type {
        return struct {
            x: u8 = 42,
            y: if (@hasField(T, key)) u64 else void = if (@hasField(T, key)) 1 else {},
        };
    }
    const A = struct { other: u8 };
    pub fn start() u8 {
        const b = Box(A){};
        return b.x;
    }
}.start, 42 };

pub const case_2434 = .{ struct {
    fn List(comptime T: type) type {
        return struct {
            items: []T,
            fn init(items: []T) @This() {
                return .{ .items = items };
            }
            fn at(self: @This(), n: usize) ?T {
                if (n >= self.items.len) return null;
                return self.items[n];
            }
        };
    }
    pub fn start() u32 {
        var a = [_]?u32{ null, 42, 0, 0xffffffff };
        const list = List(?u32).init(&a);
        if (list.at(4) != null) return 2;
        if (list.at(0).? != null) return 1;
        if (list.at(2).?.? != 0) return 3;
        if (list.at(3).?.? != 0xffffffff) return 4;
        return list.at(1).?.?;
    }
}.start, 42 };

pub const case_2435 = .{ struct {
    const R = struct { x: u32 };
    fn read(p: *const R) u32 {
        return p.x;
    }
    fn bump(p: *R) void {
        p.x += 5;
    }
    fn run(input: ?*R) u32 {
        if (input) |p| {
            bump(p);
            return read(p);
        }
        return 3;
    }
    pub fn start() u32 {
        var r: R = .{ .x = 7 };
        const n = run(&r);
        return n * 2 + r.x + run(null);
    }
}.start, 39 };

pub const case_2436 = .{ struct {
    fn check(c: u8) error{Bad}!void {
        if (c == 'b') return error.Bad;
    }
    fn count(input: []const u8) u8 {
        var n: u8 = 0;
        for (input) |c| {
            check(c) catch {
                n += 1;
            };
        }
        return n;
    }
    pub fn main() u8 {
        return count("babbc");
    }
}.main, 3 };

pub const case_2437 = .{ struct {
    fn Box(comptime V: type) type {
        return struct {
            const View = struct { vals: []V };
            inline fn read() usize {
                comptime {
                    var vals: [3]V = undefined;
                    vals = .{ .red, .green, .blue };
                    const a = View{ .vals = &vals };
                    const b = View{ .vals = &vals };
                    a.vals[0] = a.vals[1];
                    vals[2] = .red;
                    return @backingInt(vals[0]) + @backingInt(b.vals[0]) + @backingInt(a.vals[2]);
                }
            }
        };
    }
    pub fn start() usize {
        const E = @Enum(u8, .exhaustive, &.{ "red", "green", "blue" }, &.{ 3, 7, 12 });
        return Box(E).read();
    }
}.start, 17 };

pub const case_2438 = .{ struct {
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
}.conditional, 9070808 };

pub const case_2439 = .{ struct {
    const Payload = struct { value: u32, data: []const []u8 };
    const Action = union(enum) {
        skip,
        read: Payload,
        const Slot = union { free: u32, used: Entry };
    };
    const Entry = struct { action: Action };
    const Queue = struct {
        slots: []Action.Slot,
        fn init(slots: []Action.Slot) Queue {
            return .{ .slots = slots };
        }
        fn put(q: *Queue, index: u32, action: Action) void {
            const slot = &q.slots[index];
            slot.* = .{ .used = .{ .action = action } };
        }
    };
    pub fn start() u32 {
        var a: [5]u8 = undefined;
        var b: [7]u8 = undefined;
        var slots: [2]Action.Slot = undefined;
        var q = Queue.init(&slots);
        q.put(1, .{ .read = .{ .value = 31, .data = &.{&a} } });
        q.put(0, .{ .read = .{ .value = 11, .data = &.{&b} } });
        return @intCast(slots[1].used.action.read.data[0].len * 2 + slots[0].used.action.read.data[0].len);
    }
}.start, 17 };

pub const case_2440 = .{ struct {
    const Node = struct { name: []const u8, links: [2]*@This() };
    fn items(node: *Node) []*Node {
        return node.links[0..];
    }
    pub fn start() u8 {
        var a: Node = undefined;
        var b: Node = undefined;
        a = Node{ .name = "A", .links = .{ &b, &a } };
        b = Node{ .name = "C", .links = .{ &a, &b } };
        var result: u8 = 0;
        for (items(&a)) |item| result = result * 2 + item.name[0];
        return result;
    }
}.start, 199 };

pub const case_2441 = .{ struct {
    const Cell = struct { n: u8 };
    var cell = Cell{ .n = 5 };
    var other: u8 = 5;
    const View = struct { context: ?*anyopaque, second: *anyopaque };
    fn view(p: *Cell) View {
        return .{ .context = p, .second = &other };
    }
    pub fn start() u8 {
        const v = comptime view(&cell);
        if (@intFromPtr(v.context) != @intFromPtr(&cell)) return 1;
        if (@intFromPtr(v.second) != @intFromPtr(&other)) return 2;
        return 9;
    }
}.start, 9 };

pub const case_2442 = .{ struct {
    pub fn start() u8 {
        var names = [2][*:0]const u8{ "ab", "cd" };
        const table: [*]const ?[*:0]const u8 = &names;
        names[1] = "ef";
        const second: [*:0]const u8 = table[1].?;
        return second[1];
    }
}.start, 102 };

pub const case_2443 = .{
    struct {
        // null under a nested guard joins each optional shape
        fn word(id: u32, s: ?u16) ?u16 {
            const opt = blk: {
                if (s) |n| {
                    if (n == id) break :blk null;
                }
                break :blk s;
            };
            return opt;
        }
        fn slice(id: u32, s: []const u8) usize {
            const opt = blk: {
                if (id > 2) {
                    if (s.len == id) break :blk null;
                }
                break :blk s;
            };
            return if (opt) |v| v.len else 1;
        }
        const R = struct { a: u32, b: []const u8 };
        fn rec(id: u32, r: R) u32 {
            const opt = blk: {
                if (id > 2) {
                    if (r.a == id) break :blk null;
                }
                break :blk r;
            };
            return if (opt) |v| v.a + @as(u32, @intCast(v.b.len)) else 1;
        }
        const K = enum(u8) { a = 7, b };
        fn en(id: u32, k: ?K) u32 {
            const opt = blk: {
                if (id > 2) {
                    if (k == .b) break :blk null;
                }
                break :blk k;
            };
            return if (opt) |v| @backingInt(v) else 1;
        }
        pub fn start() u8 {
            var n: u32 = word(4, 4) orelse 1; // 1
            n += word(4, 5) orelse 100; // 6
            n += word(4, null) orelse 1; // 7
            n += @intCast(slice(3, "abc")); // 8
            n += @intCast(slice(2, "ab")); // 10
            n += @intCast(slice(3, "ab")); // 12
            n += rec(5, .{ .a = 5, .b = "x" }); // 13
            n += rec(5, .{ .a = 9, .b = "xyz" }); // 25
            n += en(5, .b) + en(5, .a) + en(1, .b) + en(5, null); // 1+7+8+1 = 42
            return @intCast(n);
        }
    }.start,
    42,
};

pub const case_2444 = .{ struct {
    fn pick(b: bool) u8 {
        const x = inline for (0..2) |_| {
            if (b) break @as(u8, 9);
            break @as(u8, 3);
        };
        return x;
    }
    pub fn start() u8 {
        return pick(true) + pick(false);
    }
}.start, 12 };

pub const case_2445 = .{ struct {
    const B = union(enum) { big: u16, small: u8 };
    const A = union(enum) { other: u8, inner: B };
    const x = A{ .inner = B{ .small = 17 } };
    const y = A{ .inner = B{ .big = 300 } };
    const data = [_]A{ x, y };
    noinline fn read(i: usize) u16 {
        switch (data[i]) {
            .inner => |b| return b.big,
            else => unreachable,
        }
    }
    pub fn start() u16 {
        switch (data[0]) {
            .inner => |b| return read(1) - b.small,
            else => unreachable,
        }
    }
}.start, 283 };

pub const case_2446 = .{ struct {
    const E = error{ Mid, Low };
    fn number(n: u32) E!u32 {
        if (n == 5) return error.Mid;
        if (n == 9) return error.Low;
        return n;
    }
    inline fn tried(n: u32) E!u32 {
        var k: u32 = n;
        var i: u32 = 0;
        while (blk: {
            k += 1;
            break :blk try number(k) < 8;
        }) : (i += 1) {
            if (i == 2) break;
        } else k += 50;
        return i * 100 + k;
    }
    inline fn returned(n: u32) ?u32 {
        var k: u32 = n;
        var i: u32 = 0;
        while (i < 3 and blk: {
            k += 2;
            if (k == 5) return k + i * 10;
            if (k == 8) return null;
            break :blk k != 7;
        }) i += 1;
        return i * 100 + k;
    }
    inline fn wide(n: u32) E!u64 {
        var k: u64 = n;
        while (blk: {
            k = k * 3 + 1;
            if (k == 13) return k << 32;
            break :blk try number(@truncate(k)) < 40;
        }) k += 1;
        return k;
    }
    inline fn body(n: u32) E!u32 {
        var k: u32 = n;
        for (0..3) |i| {
            if (k > 1 and try number(k) < 8) k += 2;
            k += @intCast(i);
        }
        return k;
    }
    fn in_body(n: u32) u32 {
        return body(n) catch |e| if (e == error.Mid) 1 else 2;
    }
    fn error_code(n: u32) u32 {
        return tried(n) catch |e| if (e == error.Mid) 1 else 2;
    }
    fn folded(n: u32) u32 {
        const got = wide(n) catch return 3;
        return @truncate(got ^ (got >> 32));
    }
    pub fn triedBreaks() u32 {
        return error_code(0);
    }
    pub fn triedFails() u32 {
        return error_code(3);
    }
    pub fn triedElse() u32 {
        return error_code(7);
    }
    pub fn triedFailsFirst() u32 {
        return error_code(8);
    }
    pub fn returnedLater() u32 {
        return returned(1) orelse 9;
    }
    pub fn returnedFirst() u32 {
        return returned(3) orelse 9;
    }
    pub fn returnedNull() u32 {
        return returned(2) orelse 9;
    }
    pub fn returnedEnds() u32 {
        return returned(5) orelse 9;
    }
    pub fn returnedRuns() u32 {
        return returned(10) orelse 9;
    }
    pub fn bodyRuns() u32 {
        return in_body(0) * 100 + in_body(6);
    }
    pub fn bodyFails() u32 {
        return in_body(3);
    }
    pub fn bodyFailsLater() u32 {
        return in_body(4) * 100 + in_body(2);
    }
    pub fn wideReturns() u32 {
        return folded(4);
    }
    pub fn wideLater() u32 {
        return folded(1);
    }
    pub fn wideEnds() u32 {
        return folded(20);
    }
}.returnedNull, 9 };

pub const case_2447 = .{ struct {
    fn plus(x: usize) usize {
        return x + 1;
    }
    fn read(args: anytype) usize {
        @setEvalBranchQuota(2000);
        return plus(args[0][1] - 'a');
    }
    pub fn start() usize {
        const a = comptime read(.{"ab"});
        const b = comptime read(.{"ac"});
        const c = comptime read(.{"ab"}) + 3;
        return a + b + c;
    }
}.start, 10 };

pub const case_2448 = .{ struct {
    fn first(comptime T: type, comptime x: T) u8 {
        return x[0];
    }
    pub fn start() u8 {
        return first(@Vector(2, u8), .{ 170, undefined }) - first(@Vector(2, u8), .{ 128, undefined });
    }
}.start, 42 };

pub const case_2449 = .{ struct {
    const Child = packed struct(u9) { a: u3, b: u6 };
    const P = packed struct { lo: u5, child: Child, hi: u2 };
    pub fn probe() u16 {
        var p: P = @bitCast(@as(u16, 65535));
        p.child = @bitCast(@as(u9, 89));
        return @bitCast(p);
    }
}.probe, 52031 };

pub const case_2450 = .{ struct {
    const Scope = struct {
        pub const Nested = struct {
            pub const Item = struct { x: u8 };
        };
    };
    const Row = union(enum) { x: Scope.Nested.Item, none };
    fn inspect(comptime T: type) u8 {
        inline for (@typeInfo(T).@"union".field_types) |F| {
            return if (F == Scope.Nested.Item) 42 else 2;
        }
        return 1;
    }
    pub fn start() u8 {
        return inspect(Row);
    }
}.start, 42 };

pub const case_2451 = .{ struct {
    noinline fn member(x: u8) bool {
        return switch (x) {
            4...6 => true,
            else => false,
        };
    }
    fn bit(x: u8) u8 {
        return @intFromBool(member(x));
    }
    pub fn start() u8 {
        return bit(2) | bit(3) << 1 | bit(7) << 2 | bit(8) << 3;
    }
}.start, 0 };

pub const case_2452 = .{ struct {
    pub fn main() u8 {
        const a = [_:true]bool{false};
        return @intFromBool(a[1]);
    }
}.main, 1 };

pub const case_2453 = .{ struct {
    fn Message(comptime T: type) type {
        return union(enum) {
            request: Request,
            none,
            pub const Request = struct {
                n: Params,
                pub const Params = T;
            };
            fn helper(comptime U: type) u8 {
                return if (@hasField(U, "num")) 42 else 1;
            }
            pub fn get() u8 {
                return helper(Request.Params);
            }
        };
    }
    pub fn start() u8 {
        const U = @Union(.auto, enum(u8) { num = 9, other = 2 }, &.{ "num", "other" }, &.{ u32, void }, &@splat(.{}));
        return Message(U).get();
    }
}.start, 42 };

pub const case_2454 = .{ struct {
    fn pick(comptime T: type, comptime n: usize, p: *const [n]T, i: usize) T {
        return p[i];
    }
    inline fn f(s: []const u8) u8 {
        return pick(u8, 2, s, 0);
    }
    pub fn start() u8 {
        return f("ab");
    }
}.start, 97 };

pub const case_2455 = .{ struct {
    fn Bucket(comptime T: type, comptime n: usize) type {
        return struct {
            items: [2]T,
            pub const capacity: usize = n;
        };
    }
    fn size(comptime B: type) usize {
        return @as(usize, B.capacity);
    }
    pub fn start() usize {
        return size(Bucket(u8, 4)) + size(Bucket(u8, 11));
    }
}.start, 15 };

pub const case_2456 = .{ struct {
    const Bad = anyerror!anyopaque;
    fn unused() !anyerror {
        return error.A;
    }
    fn lazy() !*anyopaque {
        @compileError("unused body");
    }
    const O = opaque {};
    comptime {
        _ = lazy;
        _ = anyerror!*anyopaque;
        _ = anyerror!*O;
        _ = fn () anyerror;
        _ = anyerror!*anyerror;
    }
    pub fn probe() u8 {
        const a: fn () *anyopaque = undefined;
        _ = a;
        return 42;
    }
}.probe, 42 };

pub const case_2457 = .{ struct {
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
}.loopFailsFirst, 3 };

pub const case_2458 = .{ struct {
    fn fail(n: u8) anyerror {
        if (n == 1) return error.Other;
        return error.Failure;
    }
    fn get(n: u8) anyerror!i32 {
        if (n == 0) return 0;
        return fail(n);
    }
    fn matches(want: anyerror, n: u8) bool {
        return want == get(n);
    }
    pub fn start() u8 {
        if (comptime error.Failure != get(2)) return 2;
        if (get(0) == error.Missing) return 3;
        if (get(1) == error.Failure) return 4;
        return @intFromBool(matches(error.Other, 1));
    }
}.start, 1 };

pub const case_2459 = .{ struct {
    fn get() []const u8 {
        return "12";
    }
    pub fn main() usize {
        return get()[1];
    }
}.main, 50 };

pub const case_2460 = .{ struct {
    pub fn start() u8 {
        return 17;
    }
    comptime {
        const S = struct {
            fn check(self: *@This()) void {
                _ = self;
            }
            fn cold() void {
                @compileError("cold");
            }
        };
        var s = S{};
        s.check();
    }
}.start, 17 };

pub const case_2461 = .{ struct {
    var trace: u8 = 0;
    fn mark(n: u8, x: bool) bool {
        trace = trace * 10 + n;
        return x;
    }
    fn either(x: u8) bool {
        return mark(1, x == 5) or mark(2, x == 2) or @panic("or");
    }
    fn both(x: u8) bool {
        return mark(3, x != 5) and mark(4, x != 2) and @panic("and");
    }
    pub fn answer() u8 {
        return if (both(2)) 0 else trace;
    }
}.answer, 34 };

pub const case_2462 = .{ struct {
    const F = enum { a, b };
    const P = struct {
        pub const format: F = .a;
        x: u8,
    };
    const U = union(F) { a: P, b: u8 };
    fn Reader(comptime T: type) type {
        return struct {
            pub fn get(other: U) u8 {
                if (other == T.format) {
                    const o = @field(other, @tagName(T.format));
                    return o.x;
                }
                return 0;
            }
        };
    }
    pub fn start() u8 {
        return Reader(P).get(.{ .a = .{ .x = 42 } });
    }
}.start, 42 };

pub const case_2463 = .{ struct {
    const E = enum(u32) { x = 0x12342a56, _ };
    fn Bytes(comptime P: type) type {
        const p = @typeInfo(P).pointer;
        var attrs = p.attrs;
        attrs.@"align" = @alignOf(p.child);
        return @Pointer(.one, attrs, [@sizeOf(p.child)]u8, null);
    }
    fn bytes(p: anytype) Bytes(@TypeOf(p)) {
        return @ptrCast(@alignCast(p));
    }
    fn read(key: E) u8 {
        const data = bytes(&key);
        if (data.len != 4 or data[3] != 0x12) return 1;
        return data[1];
    }
    pub fn start() u8 {
        return read(.x);
    }
}.start, 42 };

pub const case_2464 = .{ struct {
    fn step(n: u32) !void {
        if (n == 99) return error.Bad;
    }
    fn pick(n: u32) !u32 {
        const ident = blk: {
            if (n > 10) {
                try step(n);
                break :blk n + 1;
            } else {
                break :blk n;
            }
        };
        return ident;
    }
    pub fn start() u32 {
        const a = pick(38) catch return 0;
        const b = pick(3) catch return 0;
        const c = pick(99) catch return a + b;
        return c;
    }
}.start, 42 };

pub const case_2465 = .{ struct {
    fn path(comptime T: type, v: T) []const [:0]const u8 {
        return if (v == 0) &.{"x"} else &.{ "a", "*" };
    }
    noinline fn read(x: u8) u8 {
        const p = path(u8, x);
        return p[p.len - 1][0];
    }
    pub fn start() u8 {
        return read(1);
    }
}.start, 42 };

pub const case_2466 = .{ struct {
    fn first(p: *const [2]u8) u8 {
        return p[0];
    }
    pub fn start() u8 {
        return first("ab");
    }
}.start, 97 };

pub const case_2467 = .{
    struct {
        noinline fn pick(comptime T: type, comptime a: T, bytes: anytype, comptime b: T) u8 {
            return if (a < b) bytes[0] else bytes[1];
        }
        fn sum(bytes: []const u8) u8 {
            var result: u8 = 0;
            inline for (.{ u129, u255, u512, u800 }) |T| {
                result += pick(T, 1 << 128, bytes, 0x100000000000000000000000000000001);
            }
            return result;
        }
        pub fn start() u8 {
            return sum("17");
        }
        // replay
    }.start,
    196,
};

pub const case_2468 = .{ struct {
    const Layout = struct {
        const block = struct {
            const alignment = 2;
        };
    };
    fn read(b: []align(Layout.block.alignment) const u8) usize {
        return @typeInfo(@TypeOf(b)).pointer.attrs.@"align".? + b[0];
    }
    fn edit(b: []align(4) u8) usize {
        const tail = b[2..];
        if (@TypeOf(b) != []align(4) u8 or @TypeOf(tail) != []align(2) u8) return 99;
        tail[0] = 40;
        return read(tail);
    }
    pub fn main() usize {
        var words = [_]u32{ 1, 2 };
        const xs: []u32 = &words;
        return edit(@ptrCast(xs));
    }
}.main, 42 };

pub const case_2469 = .{ struct {
    var runtime: usize = 2;
    fn budget(n: usize) usize {
        return n * 600;
    }
    fn Factory(comptime T: type) type {
        const len = @sizeOf(T);
        @setEvalBranchQuota(budget(len) + 1);
        inline for (0..1001) |_| {}
        return struct {
            pub const count = 2;
        };
    }
    pub fn start() usize {
        return Factory(u16).count;
    }
}.start, 2 };

pub const case_2470 = .{ struct {
    const Choice = union(enum) { left, right, other: []u8 };
    fn read(n: u8) u8 {
        var bytes = [_]u8{25};
        var v: Choice = .left;
        for (0..n) |_| v = .{ .other = &bytes };
        return switch (v) {
            .left => 17,
            .right => 1,
            .other => |s| s[0],
        };
    }
    pub fn start() u8 {
        return read(0) + read(2);
    }
}.start, 42 };

pub const case_2471 = .{ struct {
    fn read(x: u8, n: *u8) error{ EndOfStream, Other }!void {
        n.* += 1;
        if (x == 0) return error.EndOfStream;
        if (x == 1) return error.Other;
    }
    fn check(x: u8) u8 {
        var n: u8 = 0;
        read(x, &n) catch |e| {
            if (e != error.EndOfStream or n != 1) return 1;
            if (x != 0) return 2;
            return 7;
        };
        return n + 3;
    }
    pub fn main() u8 {
        return check(0) * 20 + check(1) * 5 + check(2);
    }
}.main, 149 };

pub const case_2472 = .{ struct {
    const Mode = enum { strict, loose };
    fn size(x: u21) !u3 {
        if (x < 128) return 1;
        if (x < 256) return 2;
        return error.Large;
    }
    fn put(x: u21, out: []u8, comptime mode: Mode) !u3 {
        const n = try size(x);
        switch (n) {
            1 => out[0] = @intCast(x),
            2...3 => {
                if (mode == .strict and x == 200) return error.Reserved;
                out[0] = 1;
                out[1] = @intCast(x);
            },
            else => unreachable,
        }
        return n;
    }
    fn write(x: u21, b: []u8) error{ Large, Reserved }!u3 {
        return put(x, b, .strict);
    }
    fn check(x: u21) u8 {
        var out = [_]u8{ 0, 0 };
        const n = write(x, &out) catch |e| {
            if (e == error.Large) return 3;
            return 4;
        };
        return out[n - 1];
    }
    pub fn main() u8 {
        if (check(256) != 3 or check(201) != 201 or check(42) != 42) unreachable;
        return check(200);
    }
}.main, 4 };

pub const case_2473 = .{ struct {
    const Config = struct { force: bool = false };
    const On = struct { comptime config: Config = .{ .force = true }, n: u32 };
    const Off = struct { comptime config: Config = .{}, n: u32 };
    fn path(comptime S: type, s: *S, k: u32) u32 {
        fallback: {
            const env: u32, const owned: bool = opt: {
                if (s.config.force) break :fallback;
                break :opt .{ k, true };
            };
            return if (owned) env else 3;
        }
        return 30 + s.n;
    }
    pub fn start() u8 {
        var on: On = .{ .n = 2 };
        var off: Off = .{ .n = 1 };
        return @intCast(path(On, &on, 5) + path(Off, &off, 10));
    }
}.start, 42 };

pub const case_2474 = .{ struct {
    const Thread = struct {
        const Id = enum(u62) {
            zero = 0,
            _,
            const Split = packed struct(usize) { low: u2, high: Id };
            fn from(n: usize) Id {
                const split: Split = @bitCast(n);
                if (split.low != 3) return .zero;
                return split.high;
            }
        };
    };
    pub fn start() usize {
        return @backingInt(Thread.Id.from(0xffff_ffff_ffff_ffff));
    }
}.start, 4611686018427387903 };

pub const case_2475 = .{ struct {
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
        if (!same(sum, -115792089237316195423570985008687907853269984665640564039457584007913129639936) or !same(diff, 115792089237316195423570985008687907853269984665640564039457584007913129639935)) return 1;
        if ((comptime add(T, 115792089237316195423570985008687907853269984665640564039457584007913129639935, 1)) != -115792089237316195423570985008687907853269984665640564039457584007913129639936) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(i257, 115792089237316195423570985008687907853269984665640564039457584007913129639935, -115792089237316195423570985008687907853269984665640564039457584007913129639936, 1);
    }
}.start, 42 };

pub const case_2476 = .{ struct {
    const Leaf = struct { bytes: []const u8 };
    fn read(args: anytype) u8 {
        return args[1].bytes[0] + @as(u8, @intCast(args[0].len));
    }
    fn sum(x: Pair) u8 {
        var n: u8 = 0;
        inline for (@typeInfo(Pair).@"struct".field_names) |name| {
            n += read(.{ name, @field(x, name) });
        }
        return n;
    }
    pub fn start() u8 {
        return sum(.{ .a = .{ .bytes = "A" }, .tail = .{ .bytes = "B" } });
    }
    const Pair = struct { a: Leaf, tail: Leaf };
}.start, 136 };

pub const case_2477 = .{ struct {
    const builtin = @import("builtin");
    fn size() !usize {
        const expected = switch (builtin.cpu.arch) {
            .x86_64, .aarch64 => .{ .size = 32 },
            else => return error.Other,
        };
        return if (@sizeOf(u129) == expected.size) @sizeOf(extern struct { x: u128, y: u8 }) else 0;
    }
    pub fn start() usize {
        return size() catch 1;
    }
}.start, 32 };

pub const case_2478 = .{ struct {
    fn scan(name: []const u8) u8 {
        var n: u8 = 3;
        outer: {
            if (name.len == 0) break :outer;
            n += 2;
            for (name) |c| {
                switch (c) {
                    'a'...'z' => continue,
                    else => break :outer,
                }
            }
            if (name.len == 1) return 0;
            n += 2;
            return n;
        }
        return n;
    }
    fn run(a: []const u8) u8 {
        return scan(a);
    }
    pub fn start() u8 {
        return run("") + run("ab!") * 2 + run("abc") * 4 + run("a");
    }
}.start, 41 };

pub const case_2479 = .{ struct {
    const E = enum(u8) {
        a,
        b,
        fn number(self: E) u8 {
            return if (self == .b) 42 else 0;
        }
    };
    fn read(ptr: *E) u8 {
        return ptr.*.number();
    }
    pub fn start() u8 {
        var v: E = .b;
        return read(&v);
    }
}.start, 42 };

pub const case_2480 = .{ struct {
    const E = enum(u8) { a = 7, b, c = 30 };
    const Alias = E;
    fn pick() u8 {
        const Local = Alias;
        const n: Local = E.b;
        return if (n == Alias.b) @backingInt(n) else 0;
    }
    pub fn start() u8 {
        return pick();
    }
}.start, 8 };

pub const case_2481 = .{ struct {
    const R = struct { bytes: []const u8 };
    const Pattern = union(enum) { r: R, empty };
    const Row = struct { arg: union(enum) { r: R, none: u8, ptr: *const u8 } };
    fn read(rows: [1]Row) u8 {
        return rows[0].arg.r.bytes[1];
    }
    fn relay(p: *const Pattern) u8 {
        return read(.{.{ .arg = switch (p.*) {
            .empty => .{ .none = 0 },
            .r => .{ .r = p.r },
        } }});
    }
    pub fn start() u8 {
        const p: Pattern = .{ .r = .{ .bytes = "a*" } };
        return relay(&p);
    }
}.start, 42 };

pub const case_2482 = .{ struct {
    const P = packed struct(u8) {
        low: enum(u3) { a = 1, b = 5 },
        high: enum(u5) { c = 17, d = 23 },
    };
    fn encode(n: u8) u8 {
        const p = P{ .high = @fromBackingInt(@intCast(17)), .low = @fromBackingInt(@intCast(n)) };
        return @bitCast(p);
    }
    pub fn start() u8 {
        return encode(1);
    }
}.start, 137 };

pub const case_2483 = .{ struct {
    noinline fn replace(ptr: anytype, n: u4) u4 {
        const old = ptr.*;
        ptr.* = n;
        return old;
    }
    pub fn start() u8 {
        const P = packed struct { lo: u4, hi: u4 };
        var p = P{ .lo = 2, .hi = 11 };
        if (replace(&p.hi, 7) != 11) return 1;
        if (replace(&p.lo, 5) != 2) return 2;
        p.hi = replace(&p.lo, 9);
        return @bitCast(p);
    }
}.start, 89 };

pub const case_2484 = .{ struct {
    fn pick(i: u8) ?[]const u8 {
        if (i == 1) return null;
        return "ok";
    }
    fn size(s: []const u8) u8 {
        return @intCast(s.len);
    }
    pub fn start() u8 {
        var i: u8 = 0;
        var n: u8 = 0;
        while (i < 3) : (i += 1) {
            n += size(pick(i) orelse continue);
        }
        return i * 10 + n;
    }
}.start, 34 };

pub const case_2485 = .{ struct {
    const Bucket = struct { n: usize };
    const Table = struct {
        n: usize,
        const Entry = packed struct(usize) {
            tag: u2,
            high: u62,
            fn target(e: Entry) *Bucket {
                return @ptrFromInt(@as(usize, e.high) << 2);
            }
        };
        fn entries(t: *Table) []Entry {
            return @as([*]Entry, @ptrCast(t))[1..][0..t.n];
        }
    };
    fn sum(t: *Table) u8 {
        var n: usize = 0;
        for (t.entries()) |*entry| n += entry.target().n;
        return @intCast(n);
    }
    pub fn start() u8 {
        var a: usize = 19;
        var b: usize = 23;
        var words = [_]usize{ 2, @intFromPtr(&a) | 1, @intFromPtr(&b) | 2 };
        const ptr: *Table = @ptrFromInt(@intFromPtr(&words));
        return sum(ptr);
    }
}.start, 42 };

pub const case_2486 = .{ struct {
    fn pick(comptime x: f32, p: *const [2]u8, comptime o: struct { last: bool = true }) u8 {
        if (o.last) return p[1];
        if (@as(u32, @bitCast(x)) != 0) return p[0];
        return 1;
    }
    pub fn start() u8 {
        return pick(0.0, "AZ", .{}) + pick(-0.0, "AZ", .{ .last = false }) + pick(-0.0, "AZ", .{ .last = true });
    }
}.start, 245 };

pub const case_2487 = .{ struct {
    const Data = union(enum) { a: u8, b };
    fn Message(comptime T: type) type {
        return union(enum) {
            request: Request,
            const Request = struct {
                params: Params,
                const Params = T;
            };
            fn size() u8 {
                return count(Request.Params);
            }
        };
    }
    fn count(comptime U: type) u8 {
        return @typeInfo(U).@"union".field_names.len + 40;
    }
    const M = Message(Data);
    pub fn start() u8 {
        return M.size();
    }
}.start, 42 };

pub const case_2488 = .{ struct {
    const Type = extern struct { size: usize, elements: [*c][*c]Type = null };
    const Other = extern struct { size: usize };
    const Cif = extern struct { n: c_uint, types: [*c][*c]Type = null, rtype: [*c]Type = null };
    var small: Type = .{ .size = 4 };
    var big: Type = .{ .size = 16 };
    const fixed: Type = .{ .size = 1 };
    var other: Other = .{ .size = 1 };
    fn single(cif: *Cif, ty: *Type) void {
        cif.rtype = ty;
    }
    fn many(cif: [*c]Cif, ty: [*c]Type, types: [*c][*c]Type) void {
        cif.*.rtype = ty;
        cif.*.types = types;
    }
    pub fn start() u8 {
        var cifs = [2]Cif{ .{ .n = 1 }, .{ .n = 2, .rtype = &small } };
        if (cifs[1].rtype.*.size != 4) return 1;
        cifs[1].rtype = &big;
        single(&cifs[0], &small);
        if (cifs[0].rtype.*.size != 4 or cifs[1].rtype.*.size != 16) return 2;
        var link: [*c]Type = &small;
        many(&cifs[0], &big, &link);
        big.elements = &link;
        link.*.size += 1;
        const cif = &cifs[0];
        if (cif.types.*.*.size != 5 or cif.rtype.*.elements.*.*.size != 5) return 3;
        cif.types = null;
        if (cif.types != null or cifs[1].types != null) return 4;
        return @intCast(cif.rtype.*.size + cifs[1].rtype.*.size + small.size * 2 + cif.n);
    }
}.start, 43 };

pub const case_2489 = .{ struct {
    const Clock = enum {
        tick,
        const Stamp = struct {
            n: u32,
            fn fromNow(x: u32) Clock.Stamp {
                return .{ .n = x + 3 };
            }
            fn read(self: Clock.Stamp) u32 {
                return self.n + 17;
            }
        };
    };
    const Timer = enum {
        tick,
        const Stamp = struct {
            n: u32,
            fn fromNow(x: u32) Timer.Stamp {
                return .{ .n = x + 29 };
            }
            fn read(self: Timer.Stamp) u32 {
                return self.n + 61;
            }
        };
    };
    fn stamp(x: u32) ?Clock.Stamp {
        return .fromNow(x);
    }
    fn other(x: u32) ?Timer.Stamp {
        return .fromNow(x);
    }
    pub fn start() u32 {
        const a = stamp(5) orelse return 0;
        const b = other(8) orelse return 1;
        return a.read() * 1000 + b.read();
    }
}.start, 25098 };

pub const case_2490 = .{ struct {
    fn ident(n: usize) usize {
        return n;
    }
    const a = blk: {
        var buf: [1]usize = undefined;
        for (0..350) |i| buf[0] = ident(i);
        break :blk buf;
    };
    const b = blk: {
        var buf: [1]usize = undefined;
        for (0..350) |i| buf[0] = ident(i);
        break :blk buf;
    };
    const c = blk: {
        var buf: [1]usize = undefined;
        for (0..350) |i| buf[0] = ident(i);
        break :blk buf;
    };
    pub fn start() usize {
        return a[0] + b[0] + c[0];
    }
}.start, 1047 };

pub const case_2491 = .{ struct {
    const Location = struct { line: u64, file: []const u8 };
    const Item = struct { loc: ?Location };
    fn get(n: u8, file: []const u8) error{ Missing, Bad }!Location {
        if (n == 0) return error.Missing;
        if (n == 1) return error.Bad;
        return .{ .line = 3, .file = file };
    }
    fn read(item: Item) u8 {
        const loc = item.loc orelse return 7;
        return loc.file[1] + @as(u8, @intCast(loc.line));
    }
    fn check(n: u8) error{Bad}!u8 {
        var seen: u8 = 0;
        const value = read(.{ .loc = get(n, "Zig") catch |err| switch (err) {
            error.Missing => missing: {
                seen += 5;
                break :missing null;
            },
            error.Bad => return error.Bad,
        } });
        return value + seen;
    }
    pub fn start() u8 {
        const a = check(0) catch return 1;
        const b = check(1) catch 19;
        const c = check(2) catch return 2;
        return a + b + c;
    }
}.start, 139 };

pub const case_2492 = .{ struct {
    const Code = enum(u8) { ok = 0, full = 3, retry = 7, bad = 19 };
    const E = error{ Full, Bad };
    fn translate(code: Code) E!u8 {
        if (code == .retry) return 21;
        return error.Bad;
    }
    fn run(code: Code, n: *u8) E!u8 {
        defer n.* += 1;
        errdefer n.* += 10;
        switch (code) {
            .ok => {},
            .full => return error.Full,
            else => |err| return translate(err),
        }
        return 9;
    }
    pub fn start() u8 {
        var n: u8 = 0;
        const a = run(.retry, &n) catch return 1;
        if (n != 1) return 2;
        _ = run(.bad, &n) catch |e| return if (e == error.Bad) a + n + 9 else 0;
        return 3;
    }
}.start, 42 };

pub const case_2493 = .{ struct {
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
}.skippedError, 6 };

pub const case_2494 = .{ struct {
    fn read(outer: anytype, comptime T: type) u8 {
        const U = union(enum) {
            a: u8,
            b: bool,
            const tag = T;
        };
        var x: U = .{ .a = 7 };
        var p: ?*U = &x;
        _ = .{ &x, &p };
        if (@TypeOf(outer) == void) return read(p, u8);
        const q: ?*U = outer;
        return q.?.a;
    }
    pub fn start() u8 {
        return read({}, u8);
    }
}.start, 7 };

pub const case_2495 = .{ struct {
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
    const Handle = struct { ctx: ?*anyopaque, ptr: *const usize };
    var total: usize = 0;
    var saved: usize = 0;
    inline fn read(h: Handle, bytes: []const u8) void {
        if (h.ctx != null) return;
        total += h.ptr.* + bytes.len + bytes[1];
        saved = @intFromPtr(bytes.ptr);
    }
    pub fn start() usize {
        const data = [_]u8{ 7, 38, 5 };
        const one: usize = 1;
        const h = Handle{ .ctx = null, .ptr = &one };
        run(read, .{ h, &data });
        return total;
    }
}.start, 42 };

pub const case_2496 = .{ struct {
    fn fail(x: u8) error{ Bad, Other } {
        if (x == 0) return error.Other;
        return error.Bad;
    }
    fn use(f: *const fn (u8) anyerror) u8 {
        if (f(0) != error.Other) return 1;
        if (f(1) != error.Bad) return 2;
        return 42;
    }
    pub fn start() u8 {
        return use(fail);
    }
}.start, 42 };

pub const case_2497 = .{ struct {
    const H = struct {
        const E = enum { a, b };
    };
    const Other = enum { a, b };
    const U = union(enum) { none: void, val: H.E };
    const Q = struct { item: ?U = null };
    pub fn start() u8 {
        var q: Q = .{};
        q.item = .{ .val = H.E.b };
        return run(q);
    }
    fn run(opt: Q) u8 {
        if (opt.item) |v| switch (v) {
            .none => {},
            .val => |e| return if (e == H.E.b) 42 else 0,
        };
        return 1;
    }
}.start, 42 };

pub const case_2498 = .{ struct {
    var x: u8 = 40;
    fn get(comptime T: type) error{Full}!*align(@alignOf(T)) T {
        return &x;
    }
    const Pool = struct {
        ctx: *anyopaque,
        release: *const fn (*anyopaque, []u8) void,
        inline fn free(self: Pool, buf: []u8) void {
            self.release(self.ctx, buf);
        }
        fn destroy(self: Pool, ptr: anytype) void {
            const T = @typeInfo(@TypeOf(ptr)).pointer.child;
            const bytes = @as([*]u8, @ptrCast(@constCast(ptr)));
            self.free(bytes[0..@sizeOf(T)]);
        }
    };
    fn release(_: *anyopaque, buf: []u8) void {
        buf[0] += 2;
    }
    pub fn start() u8 {
        const pool = Pool{ .ctx = &x, .release = release };
        const p = get(u8) catch return 1;
        pool.destroy(p);
        return x;
    }
}.start, 42 };

pub const case_2499 = .{ struct {
    const Data = struct { x: @FieldType(@This(), "y"), y: u8 };
    fn List(comptime T: type) type {
        return struct {
            fn width(comptime P: type) u8 {
                return @sizeOf(P);
            }
            fn read() u8 {
                return width(*T) + 34;
            }
        };
    }
    const L = List(Data);
    pub fn start() u8 {
        return L.read();
    }
}.start, 42 };

pub const case_2500 = .{ struct {
    const Wrapper = struct {
        const Self = @This();
        inner: Set,
        pub const Iterator = Set.Iterator;
        pub fn iterator(self: *const Self, comptime options: Options) Iterator(options) {
            return self.inner.iterator(options);
        }
    };
    const Set = struct {
        const Self = @This();
        mask: u8,
        pub fn iterator(self: *const Self, comptime options: Options) Iterator(options) {
            return Iterator(options).init(self.mask);
        }
        pub fn Iterator(comptime options: Options) type {
            return Word(u8, options);
        }
    };
    fn Word(comptime T: type, comptime options: Options) type {
        const direction = options.direction;
        const kind = options.kind;
        return struct {
            const Self = @This();
            bits: T,
            fn init(mask: T) Self {
                return .{ .bits = mask };
            }
            pub fn next(self: *const Self) T {
                const n = switch (direction) {
                    .forward => self.bits,
                    .reverse => self.bits + 1,
                };
                return if (kind == .set) n else n + 2;
            }
        };
    }
    fn score(a: anytype) u8 {
        var first = a.iterator(.{});
        var second = a.iterator(.{ .direction = .reverse });
        var third = a.iterator(.{ .kind = .unset });
        return first.next() * 40 + second.next() * 6 + third.next();
    }
    pub fn start() u8 {
        var a: Wrapper = .{ .inner = .{ .mask = 3 } };
        return score(&a);
    }
    const Options = struct {
        pub const Direction = enum { forward, reverse };
        pub const Kind = enum { set, unset };
        kind: Kind = .set,
        direction: Direction = .reverse,
    };
}.start, 190 };

pub const case_2501 = .{ struct {
    const E = enum(i8) { a = -2, b, c };
    fn check(x: i8) u8 {
        const v: E = @fromBackingInt(x);
        return if (@backingInt(v) == x) 42 else 1;
    }
    pub fn start() u8 {
        return check(-2);
    }
}.start, 42 };

pub const case_2502 = .{ struct {
    fn find(n: u32) ?usize {
        return if (n > 7) null else n + 2;
    }
    fn f(from: u32, n: u32, t: []const u8) isize {
        var end: isize = -1;
        const base: isize = 3;
        var k: u32 = from;
        while (k < n) : (k += 1) {
            end = b: {
                break :b @as(isize, @intCast(find(k) orelse
                    break :b @intCast(t.len - 1))) + base;
            };
        }
        return end;
    }
    pub fn start() u8 {
        if (f(0, 0, "ab") != -1) return 1;
        if (f(7, 8, "ab") != 12) return 2;
        if (f(7, 9, "abcdef") != 5) return 3;
        return 42;
    }
}.start, 42 };

pub const case_2503 = .{ struct {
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
    const k: [4]u8 = .{ 7, 8, 9, 10 };
}.start, 42 };

pub const case_2504 = .{ struct {
    fn Slices() type {
        var types: [2]type = undefined;
        types[0] = [][]const u8;
        types[1] = [][]const u8;
        return @Tuple(&types);
    }
    fn empty() [][]const u8 {
        return &.{};
    }
    pub fn start() u8 {
        var q: Slices() = undefined;
        inline for (&q) |*slot| slot.* = empty();
        return @intCast(42 + q[0].len + q[1].len);
    }
}.start, 42 };

pub const case_2505 = .{ struct {
    const base = 9;
    fn local() u32 {
        const S = struct { a: u32 = base };
        _ = S{ .a = 1 };
        const r = S{};
        return r.a;
    }
    pub fn main() u32 {
        const r: extern struct { x: u8, y: u32 } = .{ .y = 7, .x = 3 };
        return local() + r.x + r.y + @sizeOf(struct { a: u32 });
    }
}.main, 23 };

pub const case_2506 = .{ struct {
    fn find(a: []const u8, b: []const u8) usize {
        const pos: usize = pos: {
            var i: usize = 0;
            while (i < a.len) : (i += 1) {
                if (a[i] != b[i]) break :pos i;
            }
            break :pos if (a.len == b.len) return 17 else i;
        };
        return pos;
    }
    pub fn start() usize {
        return comptime find("ab", "ac");
    }
}.start, 1 };

pub const case_2507 = .{ struct {
    const Sink = struct {
        pub const Error = error{ Full, Closed };
    };
    fn run(comptime write: fn () Sink.Error!void) u8 {
        write() catch return 42;
        return 1;
    }
    pub fn start() u8 {
        return run(send);
    }
    fn send() error{Full}!void {
        return error.Full;
    }
}.start, 42 };

pub const case_2508 = .{ struct {
    const R = struct { n: u8, tail: ?[]const u8 = null };
    fn parse(text: []const u8) !R {
        if (text.len == 0) return error.Empty;
        var result = R{ .n = text[0] };
        if (text.len > 1) result.tail = text[1..];
        return result;
    }
    fn read() R {
        return parse("abc") catch unreachable;
    }
    const value: R = read();
    pub fn start() u8 {
        const v = value;
        return if (v.tail == null) v.n else v.tail.?[0];
    }
}.start, 98 };

pub const case_2509 = .{ struct {
    const raw = -0.0;
    fn input(comptime T: type) T {
        return switch (T) {
            f16 => unreachable,
            else => @as(T, raw),
        };
    }
    fn matches(x: anytype, bits: u64) bool {
        const T = @TypeOf(x);
        const U = @Int(.unsigned, @typeInfo(T).float.bits);
        return @as(U, @bitCast(x)) == bits;
    }
    pub fn start() u8 {
        if (!matches(@sqrt(input(f32)), 0x80000000)) return 1;
        if (!matches(@sqrt(input(f64)), 0x8000000000000000)) return 2;
        return 42;
    }
}.start, 42 };

pub const case_2510 = .{ struct {
    const Node = struct {
        const Index = enum(u32) { a = 7, b = 31 };
        const Data = struct { n: Index, m: u32 };
    };
    fn sum(extra: anytype) u32 {
        const info = @typeInfo(@TypeOf(extra)).@"struct";
        var result: u32 = 0;
        inline for (info.field_names, info.field_types) |name, T| {
            const data: u32 = switch (T) {
                Node.Index => @backingInt(@field(extra, name)),
                u32 => @field(extra, name),
                else => @compileError("unexpected"),
            };
            result += data;
        }
        return result;
    }
    pub fn start() u8 {
        return @intCast(sum(Node.Data{ .n = .b, .m = 11 }));
    }
}.start, 42 };

pub const case_2511 = .{ struct {
    const E = enum { a, b, c };
    const P = packed struct(u8) { a: bool = false, b: bool = false, _: u6 = 0 };
    fn set(items: []const E) u8 {
        var flags: P = .{};
        for (items) |item| {
            switch (item) {
                inline .a, .b => |tag| {
                    if (@field(flags, @tagName(tag))) return 9;
                    @field(flags, @tagName(tag)) = true;
                },
                else => break,
            }
        }
        return @bitCast(flags);
    }
    pub fn start() u8 {
        return set(&.{ .a, .b }) + set(&.{ .b, .b }) + 30;
    }
}.start, 42 };

pub const case_2512 = .{ struct {
    const Item = struct { first: u8, second: u8 };
    comptime {
        for (@typeInfo(Item).@"struct".field_names) |_| {
            @setEvalBranchQuota(2000);
        }
    }
    pub fn start() u8 {
        return 42;
    }
}.start, 42 };

pub const case_2513 = .{ struct {
    fn find(n: u8) u8 {
        var left: u8 = 0;
        var mid: u8 = undefined;
        while (left < n) {
            mid = left + (n - left) / 2;
            if (mid == 5) break;
            left = mid + 1;
        }
        return mid;
    }
    pub fn start() u8 {
        return find(11);
    }
}.start, 5 };

pub const case_2514 = .{ struct {
    const Mode = enum { a, b };
    const Info = struct { n: u8, mode: ?Mode, inner: ?struct { x: u8 }, m2: Mode };
    fn recursive(comptime T: type, comptime prev: []const type) bool {
        for (prev) |V| {
            if (V == T) return true;
        }
        const visited = prev ++ .{T};
        return switch (@typeInfo(T)) {
            .optional => |o| recursive(o.child, visited),
            .@"struct" => |s| for (s.field_types) |F| {
                if (recursive(F, visited)) break true;
            } else false,
            else => false,
        };
    }
    pub fn start() u8 {
        return if (comptime recursive(Info, &.{})) 1 else 42;
    }
}.start, 42 };

pub const case_2515 = .{ struct {
    const Left = error{ A, B };
    const Right = error{ B, C };
    const All = Left || Right;
    pub fn start() u8 {
        const a = error{ B, A };
        const b = a || error{ B, C };
        if (a != Left or b != All) return 1;
        if (b == a or a == Right) return 2;
        if ((error{} || a) != a or (b || anyerror) != anyerror) return 3;
        if (@TypeOf(b) != type or @TypeOf(b.A) != b) return 4;
        if (b.A != Left.A or b.B == error.C) return 5;
        if (@TypeOf(@field(anyerror, "B")) != error{B}) return 6;
        return 42;
    }
}.start, 42 };

pub const case_2516 = .{ struct {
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
        var p: ?*Make(u8) = &a;
        var q: ?*Other(u8) = &b;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_2517 = .{ struct {
    const Pair = struct {
        a: u8,
        b: u8,
        fn init(n: u8) Pair {
            return .{ .a = n, .b = n + (1) };
        }
        fn get(self: Pair) u8 {
            return self.a + self.b;
        }
    };
    fn make(n: u8) Pair {
        return Pair.init(n);
    }
    const first = Pair.init(11);
    const second: Pair = make(first.get());
    pub fn start() u8 {
        return second.get() + first.get();
    }
}.start, 70 };

pub const case_2518 = .{ struct {
    const Part = struct {
        n: u8,
        pub const Name = struct {
            index: u8,
            pub fn fromSlice(text: []const u8) error{Empty}!Name {
                if (text.len == 0) return error.Empty;
                return .{ .index = text[0] };
            }
        };
    };
    fn resolve(text: []const u8) error{Empty}!u8 {
        const name: Part.Name = try .fromSlice(text);
        return name.index;
    }
    pub fn start() u8 {
        const a = resolve("*") catch return 1;
        _ = resolve("") catch return a;
        return 0;
    }
}.start, 42 };

pub const case_2519 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 170, b, c = 41, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 87 };

pub const case_2520 = .{ struct {
    pub fn start() u16 {
        var sum: u16 = 0;
        inline for (.{ u8, u16 }) |T| {
            const cases = comptime blk: {
                break :blk [_]T{ 1, @bitSizeOf(T) };
            };
            for (cases) |value| sum += value;
        }
        return sum;
    }
}.start, 26 };

pub const case_2521 = .{ struct {
    const U = union(enum) { done, data: []const u8, buf: []u8 };
    fn next(bytes: []const u8) !U {
        return .{ .data = bytes };
    }
    fn run() !void {
        var a = [_]u8{ 11, 23 };
        try check(.done, try next(&a));
    }
    pub fn start() u8 {
        run() catch return 1;
        return 0;
    }
    var saved: []const u8 = "";
    fn check(expected: U, actual: U) !void {
        if (expected != .done or actual.data[1] != 23) return error.Bad;
        saved = actual.data;
    }
}.start, 0 };

pub const case_2522 = .{ struct {
    const Data = struct {
        const Item = union(enum) { skip, number: u32 };
    };
    fn Box(comptime T: type) type {
        return struct {
            value: usize,
            pub fn init(n: usize) @This() {
                return .{ .value = n + @sizeOf(T) };
            }
        };
    }
    const item: Box(Data.Item) = .init(34);
    pub fn start() u8 {
        const x = item;
        return @intCast(x.value);
    }
}.start, 42 };

pub const case_2523 = .{ struct {
    const Ns = struct {
        pub const Entry = struct { n: u8 };
    };
    const Info = struct { entries: [*]const Ns.Entry, count: u8 };
    const Wrapper = struct { info: Info };
    fn wrap(info: Info) Wrapper {
        return .{ .info = info };
    }
    pub fn start() u8 {
        var info: Info = undefined;
        info.count = 42;
        return wrap(info).info.count;
    }
}.start, 42 };

pub const case_2524 = .{ struct {
    const P = packed struct { x: f32 };
    fn add(x: f32) u32 {
        var p: P = .{ .x = x };
        p.x = p.x + 1.25;
        return @bitCast(p);
    }
    pub fn start() u64 {
        return add(-3.5);
    }
}.start, 3222274048 };

pub const case_2525 = .{ struct {
    const Item = struct {
        const Tag = union(enum) { empty, custom: []const u8 };
    };
    fn parse(comptime T: type, tags: []const Item.Tag) error{Bad}!T {
        switch (@typeInfo(T)) {
            .optional => |o| return try parse(o.child, tags),
            .@"struct" => |s| {
                var r: T = undefined;
                inline for (s.field_names, s.field_types) |name, F| @field(r, name) = try parse(F, tags);
                return r;
            },
            .pointer => return tags,
            else => unreachable,
        }
    }
    const Client = struct { tags: ?struct { valueSet: []const Item.Tag } = null };
    pub fn start() u8 {
        const tags = [_]Item.Tag{ .empty, .{ .custom = "abc" } };
        const c = parse(Client, &tags) catch return 1;
        const set = c.tags.?.valueSet;
        if (set[0] != .empty) return 2;
        return @intCast(set.len * 20 + set[1].custom.len - 1);
    }
}.start, 42 };

pub const case_2526 = .{ struct {
    const E = enum { x, y };
    fn n(comptime T: type) usize {
        return @sizeOf(T);
    }
    pub fn start() u32 {
        var r: [3]u16 = .{ 1, 2, 3 };
        _ = &r;
        const v = .{ .b = r, .a = @as(u8, 1) };
        return comptime n(@TypeOf(v));
    }
}.start, 6 };

pub const case_2527 = .{ struct {
    fn run(n: u8) u8 {
        const xs = .{if (n == 0) "" else switch (n) {
            1 => "up",
            2 => "down",
            else => "x",
        }};
        if (@TypeOf(xs[0]) != [:0]const u8) return 99;
        if (xs[0].len == 0) return 1;
        return @as(u8, @intCast(xs[0].len)) + (xs[0][0] - 'a');
    }
    pub fn start() u8 {
        if (run(0) != 1 or run(1) != 22 or run(2) != 7) return 0;
        return run(3);
    }
}.start, 24 };

pub const case_2528 = .{ struct {
    const P = struct { a: u32, b: u32 };
    fn eql(comptime T: type, a: []const T, b: []const T) bool {
        return a.len == b.len and a[0] == b[0] and a[1] == b[1];
    }
    noinline fn same(comptime T: type, a: ?[]const T, b: ?[]const T) bool {
        return (a == null and b == null) or (a != null and b != null and eql(T, a.?, b.?));
    }
    noinline fn len(comptime T: type, n: u8, a: ?[]const T, m: u8) usize {
        return if (a) |s| s.len + n else 40 - m;
    }
    noinline fn set(comptime T: type, a: ?[]T, v: T) void {
        if (a) |s| s[s.len - 1] = v;
    }
    pub fn start() u8 {
        var buf = [2]u8{ 'a', 'b' };
        const x: ?[]const u8 = &buf;
        var y: ?[]const u8 = "ab";
        if (!same(u8, x, y)) return 1;
        y = null;
        if (same(u8, x, y) or !same(u8, null, y)) return 2;
        set(u8, &buf, 'c');
        set(u8, null, 'd');
        if (buf[1] != 'c') return 3;
        const ps = [_]P{ .{ .a = 1, .b = 2 }, .{ .a = 3, .b = 4 } };
        if (len(P, 1, &ps, 9) != 3 or len(P, 1, null, 9) != 31) return 5;
        return 42;
    }
}.start, 42 };

pub const case_2529 = .{ struct {
    fn step(x: f16) f16 {
        if (!@inComptime()) unreachable;
        return x + 0.0625;
    }
    fn convert(comptime T: type, comptime x: T) i8 {
        return @intFromFloat(x);
    }
    pub fn start() u8 {
        if (convert(f16, step(step(-128))) != -127) return 1;
        return 42;
    }
}.start, 42 };

pub const case_2530 = .{ struct {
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
    pub fn start() u8 {
        const a = A.init();
        return @intFromBool(a.items.len == 0 or a.items[a.items.len - 1] == .array);
    }
}.start, 1 };

pub const case_2531 = .{ struct {
    const FileEntry = struct { path: []const u8, md5: [16]u8 = @splat(13) };
    fn take(entry: FileEntry) u8 {
        return entry.path[0] + entry.md5[0] + entry.md5[7] + entry.md5[15];
    }
    pub fn start() u8 {
        return take(.{ .path = "A" }) + take(.{ .path = "B", .md5 = @splat(7) });
    }
}.start, 191 };

pub const case_2532 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            const Elem = switch (@typeInfo(T)) {
                .@"struct" => T,
                else => @compileError("expected struct"),
            };
            const types = @typeInfo(Elem).@"struct".field_types;
            fn read(ctx: anytype) u8 {
                const pair: struct {
                    sub: @TypeOf(ctx),
                    fn sum(p: @This()) u8 {
                        var result = p.sub;
                        inline for (types) |F| result += @sizeOf(F);
                        return result;
                    }
                } = .{ .sub = ctx };
                return pair.sum();
            }
        };
    }
    pub fn start() u8 {
        return Box(struct { x: u16, y: u64 }).read(@as(u8, 23));
    }
}.start, 33 };

pub const case_2533 = .{ struct {
    const E = error{Short};
    const Version = struct { rest: []const u8, major: u16 };
    fn parse(text: []const u8) !Version {
        if (text.len < 2) return error.Short;
        return .{ .major = 19, .rest = text[1..] };
    }
    fn decode(text: []const u8) E!Version {
        const parsed = try parse(text);
        return parsed;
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
}.main, 69 };

pub const case_2534 = .{ struct {
    const Piece = union(enum) { raw: []const u8, decoded: []const u8 };
    const Item = struct { part: ?Piece };
    fn read(item: Item) u8 {
        const text = item.part.?.raw;
        return text[0];
    }
    pub fn start() u8 {
        const input = "abcd";
        return read(Item{ .part = .{ .raw = input[2..4] } });
    }
}.start, 99 };

pub const case_2535 = .{ struct {
    const E = error{Full};
    fn get(comptime T: type, p: *T, fail: bool) E!*T {
        if (fail) return error.Full;
        return p;
    }
    fn run(p: *u8) !u8 {
        const q = try get(u8, p, false);
        q.* = 42;
        _ = get(u8, p, true) catch |err| {
            if (err == error.Full) return p.*;
            return 1;
        };
        return 2;
    }
    pub fn start() u8 {
        var x: u8 = 0;
        return run(&x) catch 3;
    }
}.start, 42 };

pub const case_2536 = .{ struct {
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
}.armNew, 307 };

pub const case_2537 = .{ struct {
    const Counter = struct {
        n: u8,
        fn add(self: *Counter, x: u8) !void {
            if (x == 0) return error.Zero;
            self.n += x;
        }
        fn check(self: *Counter, first: u8) !void {
            if (self.n == first) return error.One;
            if (self.n == 2) return error.Two;
        }
    };
    fn run(n: u8) !u8 {
        var c: Counter = .{ .n = n };
        try c.check(1);
        try c.add(n);
        try c.add(2);
        return c.n;
    }
    pub fn start() u8 {
        if (run(0) != error.Zero) return 1;
        if (run(1) != error.One) return 2;
        if (run(2) != error.Two) return 3;
        return run(20) catch |err| return if (err == error.One) 4 else 5;
    }
}.start, 42 };

pub const case_2538 = .{ struct {
    var calls: u8 = 0;
    fn stop() u8 {
        calls += 1;
        return 3;
    }
    fn choose(ok: bool) u8 {
        const n: comptime_int = b: {
            if (ok) break :b 7;
            return stop();
        };
        comptime if (n != 7) unreachable;
        return n + 1;
    }
    pub fn start() u8 {
        const pair = choose(false) * 10 + choose(true);
        return calls * 100 + pair;
    }
}.start, 138 };

pub const case_2539 = .{ struct {
    pub fn main() u8 {
        return @intCast(choose(0) + choose(1) + choose(2));
    }
    fn choose(x: u8) u16 {
        const n = pick(x) orelse (read(x) catch fallback(x));
        return n + 1;
    }
    fn fallback(x: u8) u8 {
        if (x != 2) unreachable;
        return 37;
    }
    fn pick(x: u8) ?u16 {
        return if (x == 0) 11 else null;
    }
    fn read(x: u8) !u16 {
        if (x == 0) unreachable;
        return 17;
    }
}.main, 48 };

pub const case_2540 = .{ struct {
    const U = union(enum) { none, text: []const u8 };
    const R = struct { state: U };
    fn read(u: U) u8 {
        return u.text[0];
    }
    pub fn start() u8 {
        var a = [_]u8{ 11, 21 };
        const r: R = .{ .state = .{ .text = &a } };
        const copy: R = .{ .state = r.state };
        a[0] = 43;
        return read(copy.state);
    }
}.start, 43 };

pub const case_2541 = .{ struct {
    fn address(comptime data: []const u8) *const []const u8 {
        return &struct {
            const held: []const u8 = data;
        }.held;
    }
    pub fn start() u8 {
        const word = "abab";
        return if (address(word[0..2]) == address(word[2..4])) 31 else 43;
    }
}.start, 43 };

pub const case_2542 = .{ struct {
    const Word = i31;
    const P = packed union { a: Word, b: u31 };
    pub fn start() usize {
        return @bitSizeOf(P);
    }
}.start, 31 };

pub const case_2543 = .{ struct {
    const U = union(enum) { a: u8, b: u8 };
    const R = struct {
        n: u8,
        fn write(self: *R, n: u8, u: U) void {
            if (n != 0) return self.write(n - 1, u);
            self.n = u.a;
        }
    };
    pub fn probe() u8 {
        var r: R = .{ .n = 0 };
        r.write(3, .{ .a = 42 });
        return r.n;
    }
}.probe, 42 };

pub const case_2544 = .{ struct {
    fn count(args: anytype, other: anytype) usize {
        const ArgsType = @TypeOf(args);
        const info = @typeInfo(ArgsType);
        if (info != .@"struct") @compileError("expected struct");
        const field_names = info.@"struct".field_names;
        if (!info.@"struct".is_tuple) return 99;
        return field_names.len * 10 + @typeInfo(@TypeOf(other)).@"struct".field_names.len;
    }
    pub fn start() usize {
        return count(.{ @as(i16, 7), true }, .{ 4, 5, 6 });
    }
}.start, 23 };

pub const case_2545 = .{ struct {
    const W = struct {
        x: u8,
        fn set(w: *W, n: anytype) void {
            w.x = n;
        }
    };
    fn get(w: *const W, n: anytype) u8 {
        return w.x + n;
    }
    fn observe(view: *const W, dest: *W) u8 {
        dest.set(@as(u8, 9));
        return get(view, @as(u8, 1));
    }
    pub fn start() u8 {
        var w = W{ .x = 6 };
        const snapshot = w;
        return observe(&w, &w) + snapshot.x;
    }
}.start, 16 };

pub const case_2546 = .{ struct {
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
    const Item = struct { x: u8, y: bool };
    const Meta = struct { n: comptime_int, T: type };
    pub fn start() u8 {
        const t = Table(Meta).make(.{
            .{Meta{ .n = 1 << 140, .T = ?[]const Item }},
            .{Meta{ .n = -9, .T = u13 }},
        });
        if (t.get(0).?.T != u13 or t.get(1).?.T != ?[]const Item) return 1;
        return if (t.get(1).?.n == 1 << 140 and t.get(0).?.n == -9) 42 else 0;
    }
}.start, 42 };

pub const case_2547 = .{ struct {
    fn Cell(comptime T: type) type {
        return extern struct {
            raw: T,
            fn init(v: T) @This() {
                return .{ .raw = v };
            }
            inline fn sub(p: *@This()) T {
                return @atomicRmw(T, &p.raw, .Sub, 1, .release);
            }
            inline fn read(p: *const @This()) T {
                return @atomicLoad(T, &p.raw, .acquire);
            }
        };
    }
    pub fn start() u8 {
        const Counter = struct {
            n: Cell(usize),
            done: *const fn (*Self) void,
            const Self = @This();
            fn finish(c: *Self) void {
                c.n.raw = 42;
            }
            fn dec(c: *Self) void {
                if (c.n.sub() == 1) {
                    _ = c.n.read();
                    (c.done)(c);
                }
            }
        };
        var c: Counter = .{ .n = Cell(usize).init(1), .done = Counter.finish };
        c.dec();
        return @intCast(c.n.raw);
    }
}.start, 42 };

pub const case_2548 = .{ struct {
    const Box = struct { ptr: *u32 };
    fn run() u32 {
        var n: u32 = undefined;
        const box = Box{ .ptr = &n };
        box.ptr.* = 42;
        return box.ptr.*;
    }
    pub fn start() u32 {
        return comptime run();
    }
}.start, 42 };

pub const case_2549 = .{ struct {
    const S = struct { a: u32 = 1, b: u32 = 2 };
    const names = [_]struct { name: []const u8, field: []const u8 }{ .{ .name = "x", .field = "b" }, .{ .name = "yy", .field = "a" } };
    fn set(s: *S, n: usize, v: u32) bool {
        inline for (names) |x| {
            if (n == x.name.len) {
                @field(s, x.field) = v;
                return true;
            }
        }
        return false;
    }
    pub fn start() u8 {
        var s: S = .{};
        if (!set(&s, 2, 40)) return 1;
        if (set(&s, 3, 9)) return 2;
        return @intCast(s.a + s.b + 0);
    }
}.start, 42 };

pub const case_2550 = .{ struct {
    const Ids = struct {
        const Wide = u64;
    };
    const Table = struct { call: *const fn (?u64, u8) u8 };
    fn read(n: ?Ids.Wide, tail: u8) u8 {
        if (n == null) return tail;
        return if (n.? == 18446744073709551615) tail else 0;
    }
    pub fn start() u8 {
        const table = Table{ .call = read };
        return table.call(null, 9) + table.call(18446744073709551615, 76);
    }
}.start, 85 };

pub const case_2551 = .{ struct {
    const Leaf = struct { n: u8 };
    const Wrap = struct { ptr: *Leaf, child: Leaf };
    var saved: usize = 0;
    fn use(x: *Leaf) u8 {
        saved = @intFromPtr(x);
        return x.n;
    }
    fn read(child: *Leaf) u8 {
        const w: *Wrap = @alignCast(@fieldParentPtr("child", child));
        const ptr = w.ptr;
        return use(ptr);
    }
    pub fn start() u8 {
        var a: Leaf = .{ .n = 42 };
        var w: Wrap = .{ .ptr = &a, .child = .{ .n = 9 } };
        return read(&w.child);
    }
}.start, 42 };

pub const case_2552 = .{ struct {
    fn size(comptime T: type, comptime include: bool) usize {
        const item: ?type = if (include) T else null;
        if (item == u8) return 3;
        if (item == null) return 7;
        return @bitSizeOf(item.?);
    }
    pub fn start() usize {
        return size(u8, true) + size(u32, true) + size(u8, false);
    }
}.start, 42 };

pub const case_2553 = .{ struct {
    const Options = struct { track: bool = false };
    fn seed(comptime T: type) comptime_int {
        return @sizeOf(T) + 29;
    }
    fn Counter(comptime options: Options) type {
        return struct {
            total: @TypeOf(initial) = initial,
            marker: u8 = 5,
            const initial = if (options.track) @as(usize, seed(usize)) else {};
        };
    }
    pub fn start() u8 {
        const c = Counter(.{}){};
        return c.marker + @sizeOf(@TypeOf(c));
    }
}.start, 6 };

pub const case_2554 = .{ struct {
    const R = struct { a: []u8, b: []const u8 };
    fn validate(r: *R, seen: *[2]u8) !void {
        if (seen[0] == 0) return error.Bad;
        if (seen[1] == 0) r.b = "backup";
    }
    fn fill(x: []u8) !R {
        var r: R = undefined;
        r.a = x;
        r.b = "str";
        var seen = [_]u8{ 1, 0 };
        try validate(&r, &seen);
        return r;
    }
    pub fn start() u8 {
        var buf = [_]u8{ 1, 2 };
        const r = fill(&buf) catch return 1;
        r.a[0] = 42;
        if (r.b.len != 6) return 2;
        return buf[0];
    }
}.start, 42 };

pub const case_2555 = .{ struct {
    const E = error{Bad};
    fn choose(buf: []u8, comptime end: ?u8) E!(if (end) |v| [:v]u8 else []u8) {
        if (end) |v| return buf[0..2 :v];
        return buf;
    }
    pub fn start() u8 {
        var buf = [_]u8{ 1, 2, 7 };
        const a = choose(&buf, null) catch return 0;
        const b = choose(&buf, 7) catch return 0;
        return @intCast(a.len + b.len + b[b.len]);
    }
}.start, 12 };

pub const case_2556 = .{ struct {
    const Kind = enum(u16) { a = 0, b = 8, _ };
    inline fn read(comptime pairs: anytype) u8 {
        return pairs[0][1].contents[0];
    }
    pub fn start() u8 {
        const Item = struct { contents: []const u8, kind: Kind };
        return read(.{.{ "key", Item{ .contents = "*", .kind = .b } }});
    }
}.start, 42 };

pub const case_2557 = .{ struct {
    const Input = B;
    const Child = Leaf;
    const A = struct {
        pub const width = 11;
    };
    const B = struct {
        pub const width = 7;
    };
    fn Storage(comptime T: type, comptime U: type, comptime skip: comptime_int) type {
        return union {
            wide: Wide,
            narrow: Narrow,
            const Format = T;
            const count = Format.width - skip;
            const Wide = extern struct { bytes: [count]u8 };
            const Item = U;
            const Narrow = struct { bytes: [Item.width]u8 };
        };
    }
    const Choice = union(enum) { a: Storage(B, Input, 5), b: Storage(A, B, 2) };
    const Leaf = struct { n: u8 };
    const Other = struct { n: u8 };
    const Parent = struct { choice: Choice, child: Leaf };
    fn offset(child: *Child) usize {
        const parent: *Parent = @alignCast(@fieldParentPtr("child", child));
        return @intFromPtr(child) - @intFromPtr(parent);
    }
    pub fn start() usize {
        var storage: [64]u8 = undefined;
        return offset(@ptrCast(&storage[32]));
    }
}.start, 11 };

pub const case_2558 = .{ struct {
    const depth = 2;
    const Page = struct { rows: [depth + 1][3]u8, value: u8 };
    const Other = struct { rows: [depth + 1][3]u8, value: u8 };
    fn edit(p: *Page) u8 {
        const saved = p.*;
        p.value = 9;
        p.rows[1][2] = 4;
        const result = saved.value + p.value + saved.rows[1][2];
        p.* = saved;
        return result;
    }
    pub fn start() u8 {
        var page = Page{ .rows = undefined, .value = 16 };
        page.rows[1][2] = 7;
        const n = edit(&page);
        return n + page.value + page.rows[1][2];
    }
}.start, 55 };

pub const case_2559 = .{ struct {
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
}.writesNew, 305 };

pub const case_2560 = .{ struct {
    fn view(n: usize) []u0 {
        const p: [*]u0 = if (@sizeOf(u0) == 0) undefined else unreachable;
        return p[0..n];
    }
    fn count(xs: anytype) usize {
        const bytes: []u8 = @ptrCast(xs);
        if (bytes.len != 0) return 1;
        return xs.len;
    }
    pub fn start() usize {
        return count(view(13));
    }
}.start, 13 };

pub const case_2561 = .{ struct {
    const Data = union { a: u32, b: u64 };
    const Node = struct { data: Data };
    fn put(items: []Data, elem: Node) void {
        items[1] = @field(elem, "data");
    }
    pub fn start() u32 {
        var items: [2]Data = undefined;
        put(&items, .{ .data = .{ .a = 42 } });
        return items[1].a;
    }
}.start, 42 };

pub const case_2562 = .{ struct {
    const pad = 1;
    pub fn start() u8 {
        const A = struct {
            x: u8,
            const item: @This() = .{ .x = 7 };
        };
        const B = struct {
            x: u8,
            const item: ?@This() = .{ .x = 19 };
            fn make() *const @This() {
                return &.{ .x = 31 };
            }
        };
        const a: A = .item;
        const b: ?B = .item;
        const c: *const B = .make();
        return a.x + b.?.x + c.x;
    }
}.start, 57 };

pub const case_2563 = .{ struct {
    const VM = struct { rows: []const []const u32, total: u32 = 0 };
    fn item(vm: *VM, data: u32) anyerror!void {
        if (data < 10) {
            vm.total += data;
            return;
        }
        if (data < 20) return row(vm, data - 10);
        return;
    }
    fn row(vm: *VM, id: u32) anyerror!void {
        if (id >= vm.rows.len) return error.Missing;
        for (vm.rows[id]) |x| try item(vm, x);
    }
    fn code(id: u32) u32 {
        var vm: VM = .{ .rows = &.{ &.{ 3, 11 }, &.{25}, &.{ 4, 15 } } };
        row(&vm, id) catch |err| return vm.total * 10 + @as(u32, switch (err) {
            error.Missing => 1,
            error.Unsupported => 2,
            error.SkipZigTest => 3,
            else => 4,
        });
        return vm.total * 10;
    }
    pub fn inner() u32 {
        return code(0);
    }
    pub fn missing() u32 {
        return code(2);
    }
}.inner, 30 };

pub const case_2564 = .{ struct {
    const Item = struct { name: ?[]const u8 };
    fn get(n: u8) error{ Bad, Missing }![]const u8 {
        if (n == 0) return error.Bad;
        if (n == 1) return error.Missing;
        return "Zig";
    }
    fn read(item: Item) u8 {
        const text = item.name orelse return 7;
        return text[1];
    }
    fn check(n: u8) u8 {
        return read(.{ .name = get(n) catch |err| switch (err) {
            error.Bad, error.Missing => null,
        } });
    }
    pub fn start() u8 {
        return check(0) + check(1) + check(2);
    }
}.start, 119 };

pub const case_2565 = .{ struct {
    const Bar = extern struct { handle: i32 };
    pub fn start() u8 {
        return read(make(42));
    }
    fn make(n: i32) callconv(.c) Bar {
        return .{ .handle = n };
    }
    fn read(b: Bar) u8 {
        return @intCast(b.handle);
    }
}.start, 42 };

pub const case_2566 = .{ struct {
    const Tag = enum { a, b };
    const P = packed struct { x: u8 };
    fn Box(comptime T: type) type {
        return struct {
            data: []T,
            fn read(self: *const Box(T)) u8 {
                return self.data[0].x;
            }
        };
    }
    const U = union(Tag) {
        a: Box(P),
        b: Box(P),
        fn get(u: U) u8 {
            return switch (u) {
                inline else => |v| v.read(),
            };
        }
    };
    pub fn start() u8 {
        var a = [_]P{.{ .x = 42 }};
        var u: U = .{ .b = .{ .data = &a } };
        _ = &u;
        return u.get();
    }
}.start, 42 };

pub const case_2567 = .{ struct {
    fn find(a: []const u8, b: []const u8) usize {
        const pos: usize = pos: {
            var i: usize = 0;
            while (i < a.len) : (i += 1) {
                if (a[i] != b[i]) break :pos i;
            }
            break :pos if (a.len == b.len) return 17 else i;
        };
        return pos;
    }
    pub fn start() usize {
        return comptime find("ab", "ab");
    }
}.start, 17 };

pub const case_2568 = .{ struct {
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
        saved = src;
        return dst;
    }
}.start, 43 };

pub const case_2569 = .{ struct {
    fn create(T: type, bytes: [*]align(16) u8) error{Full}!*T {
        const p: *align(@alignOf(T)) T = @ptrCast(bytes);
        return p;
    }
    pub fn start() u8 {
        var bytes: [16]u8 align(16) = @splat(0);
        const p = create(@Vector(4, u8), &bytes) catch return 1;
        p.* = @as(@Vector(4, u8), .{ 9, 36, 7, 6 });
        const v = p.*;
        return v[1] + bytes[3];
    }
}.start, 42 };

pub const case_2570 = .{ struct {
    fn read(b: bool) u8 {
        const Op = packed struct {
            n: u7,
            flag: bool,
            pub const yes: @This() = .{ .n = 6, .flag = true };
            pub const no: @This() = .{ .n = 18, .flag = false };
        };
        var op: Op = if (b) .yes else .no;
        op.n += 1;
        return op.n;
    }
    pub fn start() u8 {
        return read(true) + read(false);
    }
}.start, 26 };

pub const case_2571 = .{ struct {
    const U = union(enum) { a: []const u8, b: []const u8 };
    const R = struct { x: ?U, y: U };
    fn make(bytes: []const u8) U {
        return .{ .b = bytes };
    }
    fn copy(r: R) error{Oops}!R {
        return .{ .x = r.x, .y = make(r.y.a) };
    }
    pub fn start() u8 {
        const none = copy(.{ .x = null, .y = .{ .a = "-" } }) catch return 3;
        if (none.x != null) return 4;
        const r = copy(.{ .x = .{ .a = "Y" }, .y = .{ .a = "*" } }) catch return 1;
        if (r.x.?.a[0] != 'Y') return 2;
        return r.y.b[0];
    }
}.start, 42 };

pub const case_2572 = .{ struct {
    var events: u32 = 0;
    fn mark(n: u32) void {
        events = events * 10 + n;
    }
    const Choice = union(enum) { skip, recover: u8, stop: u8 };
    const E = error{ Red, Blue };
    fn attempt(x: u8) E!void {
        mark(1);
        defer mark(3);
        errdefer mark(2);
        if (x == 1) return error.Red;
        if (x == 2) return error.Blue;
    }
    fn handle(e: E) void {
        defer mark(6);
        if (e == error.Red) mark(4) else mark(5);
    }
    fn work(c: Choice) E!void {
        defer mark(9);
        errdefer mark(8);
        switch (c) {
            .skip => {},
            .recover => |x| attempt(x) catch |e| handle(e),
            .stop => |x| attempt(x) catch |e| return e,
        }
        mark(7);
    }
    pub fn start() u8 {
        work(.{ .stop = 0 }) catch return 1;
        if (events != 1379) return 2;
        return 42;
    }
}.start, 42 };

pub const case_2573 = .{ struct {
    const base = 17;
    fn local() u32 {
        const S = struct { a: u32 = base };
        _ = S{ .a = 1 };
        const r = S{};
        return r.a;
    }
    pub fn main() u32 {
        const r: extern struct { x: u8, y: u32 } = .{ .y = 7, .x = 3 };
        return local() + r.x + r.y + @sizeOf(struct { a: u32 });
    }
}.main, 31 };

pub const case_2574 = .{ struct {
    fn f(x: i9) i64 {
        return x -% 1;
    }
    pub fn start() i64 {
        return f(-256);
    }
}.start, 255 };

pub const case_2575 = .{ struct {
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
            1 => a(),
            2 => b(),
            else => null,
        }) |m| return m.n;
        return 0;
    }
}.start, 42 };

pub const case_2576 = .{ struct {
    fn view(comptime T: type, comptime U: type, x: T) U {
        return @as(*const U, @ptrCast(&x)).*;
    }
    pub fn start() u8 {
        comptime {
            const y = view(u32, u16, 0x12345678);
            if (y != 0x5678) unreachable;
        }
        return 42;
    }
}.start, 42 };

pub const case_2577 = .{ struct {
    fn consume(n: *u8) error{Empty}!void {
        if (n.* == 0) return error.Empty;
        n.* -= 1;
    }
    const Item = struct { text: []const u8 };
    fn peek(input: ?[]const u8) error{Empty}!?Item {
        const text = input orelse return null;
        return .{ .text = text };
    }
    fn read(input: ?[]const u8, n: *u8) error{Empty}!u8 {
        const out = blk: {
            const item = (try peek(input)) orelse break :blk null;
            if (item.text.len != 0) {
                try consume(n);
                break :blk item.text;
            } else {
                break :blk null;
            }
        };
        return if (out) |v| v[0] else 1;
    }
    pub fn run() u8 {
        var n: u8 = 1;
        if ((read(null, &n) catch 0) != 1 or (read("", &n) catch 0) != 1) return 0;
        const v = read("*", &n) catch return 0;
        if (read("!", &n) != error.Empty) return 0;
        return v;
    }
}.run, 42 };

pub const case_2578 = .{ struct {
    fn Count(comptime T: type) type {
        if (T == comptime_int) return comptime_int;
        return u8;
    }
    fn count(comptime T: type, base: T, x: T) Count(T) {
        const valid = switch (@typeInfo(T)) {
            .comptime_int => true,
            .int => |info| info.signedness == .unsigned,
            else => false,
        };
        if (!valid) @compileError("expected unsigned");
        var exponent: Count(T) = 0;
        var power: T = 1;
        while (power <= x / base) {
            power *= base;
            exponent += 1;
        }
        return exponent;
    }
    pub fn start() u8 {
        return count(comptime_int, 9, 59049);
    }
}.start, 5 };

pub const case_2579 = .{ struct {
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
    const enabled = true;
}.start, 42 };

pub const case_2580 = .{ struct {
    const base = 9;
    const E = enum(u8) {
        bar = 3,
        _,
        const code = base + 1;
        const foo: @This() = @fromBackingInt(@intCast(code));
    };
    fn pick(e: E) u8 {
        return switch (e) {
            .bar => 1,
            .foo => 2,
            else => 4,
        };
    }
    pub fn start() u8 {
        return pick(@fromBackingInt(10)) + 8 * pick(.foo);
    }
}.start, 18 };

pub const case_2581 = .{ struct {
    const U = union {};
    pub fn start() usize {
        return @sizeOf(?U);
    }
}.start, 0 };

pub const case_2582 = .{ struct {
    fn Box(comptime V: type) type {
        return struct {
            const View = struct { vals: []V };
            inline fn read() usize {
                comptime {
                    var vals: [3]V = undefined;
                    vals = .{ .red, .green, .blue };
                    const a = View{ .vals = &vals };
                    const b = View{ .vals = &vals };
                    const old = vals;
                    a.vals[0] = .green;
                    return @backingInt(b.vals[0]) + @backingInt(old[0]);
                }
            }
        };
    }
    pub fn start() usize {
        const E = @Enum(u8, .exhaustive, &.{ "red", "green", "blue" }, &.{ 3, 7, 12 });
        return Box(E).read();
    }
}.start, 10 };

pub const case_2583 = .{ struct {
    fn size(xs: ?[]const u8) usize {
        if (@sizeOf(@TypeOf(xs)) != @sizeOf([]const u8)) unreachable;
        if (xs) |s| return s.len;
        return 99;
    }
    pub fn start() usize {
        var x: ?[]const u8 = null;
        if (size(x) != 99) return 1;
        x = &.{};
        if (size(x) != 0) return 2;
        x = "abc";
        return size(x);
    }
}.start, 3 };

pub const case_2584 = .{ struct {
    fn work(comptime n: usize) void {
        var i: usize = 0;
        while (i < n) : (i += 1) {}
    }
    comptime {
        _ = struct {
            comptime {
                work(600);
            }
            comptime {
                work(600);
            }
            comptime {
                @setEvalBranchQuota(4096);
                work(1350);
            }
            comptime {
                work(600);
            }
        };
    }
    pub fn start() u8 {
        return 7;
    }
}.start, 7 };

pub const case_2585 = .{ struct {
    fn fill(n: u8) u8 {
        var k: i32 = 3;
        var x: f64 = undefined;
        if (n < 4) {
            if (n == 2) {
                k = 0;
                x = 11;
            }
        }
        if (k != 0) {
            k = 0;
            x = 17;
        }
        return @intFromFloat(x);
    }
    fn skip(n: i32) u8 {
        var k: i32 = undefined;
        var x: f32 = undefined;
        if (n < 3) {
            k = n;
            x = 23;
        } else {
            k = 0;
        }
        if (k == 0) return 5;
        return @intFromFloat(x);
    }
    fn single(n: i32) u8 {
        var k: i32 = 0;
        var x: f32 = undefined;
        if (n > 0) {
            k = n;
            x = 13;
        }
        if (0 == k) x = 19;
        return @intFromFloat(x);
    }
    pub fn probe() u8 {
        return fill(1) + fill(2) + fill(4) + skip(-1) + skip(0) + skip(3) + single(1) + single(0);
    }
}.probe, 110 };

pub const case_2586 = .{ struct {
    const Bits = packed struct(u8) { flag: bool, n: u7 };
    const Row = extern struct { tag: u8, bits: Bits };
    fn make(comptime T: type) T {
        const info = @typeInfo(T).@"struct";
        var v: T = if (info.layout == .@"extern") unreachable else undefined;
        v.flag = true;
        v.n = @as(@TypeOf(v.n), 39);
        return v;
    }
    fn present(p: ?*const anyopaque) bool {
        return p != null;
    }
    pub fn start() u8 {
        var row = Row{ .tag = 3, .bits = make(Bits) };
        if (present(@as(*const anyopaque, @ptrCast(&row)))) row.bits.flag = false;
        if (row.bits.flag) return 1;
        return row.tag + row.bits.n;
    }
}.start, 42 };

pub const case_2587 = .{ struct {
    const E = enum { only };
    pub fn start() usize {
        const a = comptime blk: {
            const names = @typeInfo(E).@"enum".field_names[0..];
            var values: [names.len]E = undefined;
            for (names, 0..) |name, i| values[i] = @field(E, name);
            break :blk values;
        };
        return a.len;
    }
}.start, 1 };

pub const case_2588 = .{ struct {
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
        return probe(4, 2);
    }
}.start, 2302 };

pub const case_2589 = .{ struct {
    fn Element(comptime T: type) type {
        return T;
    }
    fn items(comptime T: type, len: usize) []Element(T) {
        const F = Element(T);
        if (len == 0) return &[_]F{};
        const ptr: [*]F = if (@sizeOf(F) == 0) undefined else unreachable;
        return ptr[0..len];
    }
    pub fn start() usize {
        return items(void, 42).len + items(void, 0).len;
    }
}.start, 42 };

pub const case_2590 = .{ struct {
    const a = [_:301]u16{ 3, 11 };
    pub fn main() usize {
        var n: usize = a.len;
        for (a) |x| n += x;
        return n + a[1..][1] + a[2..3][0] + @sizeOf([2:7]u16) + @bitSizeOf([2:7]u16);
    }
}.main, 672 };

pub const case_2591 = .{ struct {
    fn eql(a: anytype, b: @TypeOf(a)) bool {
        const x = a orelse return b == null;
        const y = b orelse return false;
        return x == y;
    }
    pub fn start() u8 {
        const p: ?*u8 = @ptrFromInt(8);
        const q: ?*u8 = null;
        return if (eql(p, p) and eql(q, null) and !eql(q, p)) 42 else 0;
    }
}.start, 42 };

pub const case_2592 = .{ struct {
    const Point = struct { x: u8 };
    const Box = struct { point: Point, flag: ?bool };
    const State = struct { item: union(enum) { a: Point, b: Box }, point: Point, flag: ?bool };
    fn change(s: *State) void {
        s.item.b.point = s.point;
        s.item.b.flag = s.flag;
    }
    pub fn start() u8 {
        var s: State = .{ .item = .{ .b = .{ .point = .{ .x = 9 }, .flag = null } }, .point = .{ .x = 42 }, .flag = false };
        change(&s);
        if (s.item.b.flag orelse true) return 1;
        return s.item.b.point.x;
    }
    pub fn bad() u8 {
        var s: State = .{ .item = .{ .a = .{ .x = 9 } }, .point = .{ .x = 42 }, .flag = false };
        change(&s);
        return 1;
    }
}.start, 42 };

pub const case_2593 = .{ struct {
    const View = struct { text: []const u8, pos: usize };
    const Context = struct {
        state: *State,
        const State = struct {
            guard: usize,
            view: View,
            items: []Op,
            const Op = union(enum) { put: u32, close };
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

pub const case_2594 = .{ struct {
    const E = error{ Other, Busy, Lost };
    const R = struct { tag: u8, saved: ?E = null, other: ?error{ Busy, Lost } };
    fn read(r: *R) error{ Absent, Busy, Lost, Other }!u64 {
        if (r.saved) |err| return err;
        return 17;
    }
    pub fn start() u8 {
        var r = R{ .tag = 42, .other = error.Lost };
        if (r.saved != null or r.other == null) return 1;
        const n = read(&r) catch return 2;
        if (n != 17) return 3;
        if (r.other) |err| r.saved = err;
        r.other = null;
        if (r.other != null or r.saved.? != error.Lost) return 4;
        r.saved = error.Busy;
        _ = read(&r) catch |err| {
            if (err != error.Busy) return 5;
            return r.tag;
        };
        return 6;
    }
}.start, 42 };

pub const case_2595 = .{ struct {
    const E = packed struct(u32) { bits: u32 };
    const T = extern union { x: E };
    pub fn start() usize {
        return @sizeOf(T);
    }
}.start, 4 };

pub const case_2596 = .{ struct {
    fn byte(comptime x: ?u8) u8 {
        return x orelse 7;
    }
    fn forward(comptime x: ?u8) u8 {
        return byte(x);
    }
    pub fn start() u8 {
        return forward(null) + forward(0) + forward(null);
    }
}.start, 14 };

pub const case_2597 = .{ struct {
    fn map(err: error{ A, B, C }) error{ A, D } {
        return switch (err) {
            error.A => error.A,
            error.B => error.D,
            else => @panic("unexpected"),
        };
    }
    pub fn start() u8 {
        if (map(error.A) != error.A) return 1;
        return if (map(error.B) == error.D) 42 else 2;
    }
}.start, 42 };

pub const case_2598 = .{ struct {
    const platform = @import("std");
    const size: comptime_int = choose(@import("builtin").cpu);
    pub fn answer() u8 {
        return size + 1;
    }
    fn choose(c: platform.Target.Cpu) u16 {
        return switch (c.arch) {
            .arm, .x86_64 => 56,
            else => @compileError("wrong arm"),
        };
    }
}.answer, 57 };

pub const case_2599 = .{ struct {
    const Row = struct { name: []const u8, ptr: *u8 };
    const Params = union(enum) { row: Row, empty };
    fn Message(comptime T: type) type {
        return union(enum) {
            request: Request,
            none,
            pub const Request = struct { params: T, id: u8 };
            pub fn get() error{Bad}!@This() {
                return .{ .request = .{ .params = .empty, .id = 42 } };
            }
        };
    }
    pub fn start() u8 {
        const msg = Message(Params).get() catch return 1;
        return msg.request.id;
    }
}.start, 42 };

pub const case_2600 = .{ struct {
    fn advance(p: *u32) u32 {
        var prev: u32 = 0;
        var next: u32 = undefined;
        while (true) {
            next = prev + 1;
            prev = @cmpxchgWeak(u32, p, prev, next, .monotonic, .monotonic) orelse {
                @branchHint(.likely);
                break;
            };
        }
        return prev + next;
    }
    pub fn start() u32 {
        var n: u32 = 17;
        const sum = advance(&n);
        return sum + n;
    }
}.start, 53 };

pub const case_2601 = .{ struct {
    const S = extern struct { before: u32, data: [3]u32, after: u32 };
    fn fill(comptime T: type, n: u32) T {
        return @splat(n);
    }
    fn set(n: u32) S {
        var s: S = .{ .before = 3, .data = .{ 1, 2, 3 }, .after = 6 };
        const name = @typeInfo(S).@"struct".field_names[1];
        @field(s, name) = fill(@TypeOf(@field(s, name)), n);
        return s;
    }
    pub fn start() u8 {
        const s = set(11);
        return @intCast(s.before + s.data[0] + s.data[1] + s.data[2] + s.after);
    }
}.start, 42 };

pub const case_2602 = .{ struct {
    const Item = struct { x: u32, y: u32 };
    fn update(out: anytype, n: u32) void {
        if (@TypeOf(out.*) != ?Item) unreachable;
        if (out.* != null) {
            out.*.?.y = n;
        } else {
            out.* = .{ .x = 30, .y = n };
        }
    }
    pub fn start() u32 {
        var item: ?Item = null;
        update(&item, 5);
        const before = item;
        update(&item, 7);
        return before.?.y + item.?.x + item.?.y;
    }
}.start, 42 };

pub const case_2603 = .{ struct {
    fn View(comptime T: type) type {
        return struct {
            fn base(rows: []const T) [*]const T {
                return rows.ptr;
            }
            fn write(rows: []T) [*]T {
                return rows.ptr;
            }
        };
    }
    pub fn start() u8 {
        var a = [2][3]u8{ .{ 1, 2, 9 }, .{ 14, 42, 3 } };
        const V = View([3]u8);
        const ptr = V.write(&a);
        const result = V.base(&a)[1][1];
        ptr[1] = undefined;
        ptr[1] = a[0];
        if (a[1][2] != 9) return 0;
        return result;
    }
}.start, 42 };

pub const case_2604 = .{ struct {
    const P = struct { a: []const u8, b: ?[]const u8 };
    fn row(v: []const u8) P {
        return .{ .a = v, .b = v[3..] };
    }
    fn pair(v: []const u8) [2][]const u8 {
        return .{ v[1..], v };
    }
    fn known(comptime v: []const u8) usize {
        return v[0];
    }
    fn agree() bool {
        inline for (rows, 0..) |p, i| if (p.a.ptr != rows[i].a.ptr) return false;
        return true;
    }
    pub fn start() u8 {
        var sum: u8 = 0;
        inline for (rows, 0..) |p, i| {
            if (p.a.ptr != rows[i].a.ptr or p.b.?.ptr != p.a.ptr + 3) return 1;
            const want = if (i == 0) k[0..].ptr else j[0..].ptr;
            if (i < 2 and p.a.ptr != want) return 2;
            if (known(p.a) != p.a[0]) return 3;
            sum += p.b.?[0];
        }
        if (!comptime agree()) return 4;
        const first = comptime pair("abcde");
        const other = comptime pair("abcde");
        inline for (first, other, 0..) |x, y, i| if (x.ptr != first[i].ptr or y.ptr != other[i].ptr) return 5;
        if (first[0].ptr != first[1].ptr + 1 or other[0].ptr != other[1].ptr + 1) return 6;
        return sum;
    }
    const j: [5]u8 = .{ 7, 8, 9, 10, 11 };
    const k: [5]u8 = .{ 7, 8, 9, 20, 11 };
    const rows = [_]P{ row(&k), row(&j), row("abc\x16"), row("abc\x00") };
}.start, 52 };

pub const case_2605 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            const Header = struct { values: [*]T, n: usize };
            fn size() usize {
                return @sizeOf(Header);
            }
        };
    }
    pub fn start() usize {
        return Table(void).size();
    }
}.start, 16 };

pub const case_2606 = .{ struct {
    const Bits = packed struct {
        const Self = @This();
        low: u6,
        high: u2,
        fn count(self: *const Self) usize {
            return @as(usize, self.low) + 1;
        }
    };
    fn read(byte: u8) usize {
        const bits: Bits = @bitCast(byte);
        return bits.count();
    }
    pub fn start() u32 {
        return @intCast(read(169));
    }
}.start, 42 };

pub const case_2607 = .{ struct {
    const F = struct {
        pub const Fp = enum(u8) { none = 255, _ };
        pub const Ix = enum(u32) { _ };
        pub const Tr = struct {
            f: Fp,
            i: Ix,
            fn init(h: u64, len: u32) Tr {
                const split: packed struct {
                    f: Fp,
                    pad: u24,
                    i: u32,
                } = @bitCast(h);
                const i: Ix = @fromBackingInt(split.i % len);
                const f: Fp = if (split.f == .none) @fromBackingInt(1) else split.f;
                const t: Tr = .{ .f = f, .i = i };
                return t;
            }
        };
    };
    pub fn start() u8 {
        const a: F.Tr = .init(0x0000_0009_0000_00ff, 7);
        const b: F.Tr = .init(0x0000_0009_0000_0028, 7);
        if (@backingInt(a.f) != 1 or @backingInt(a.i) != 2) return 1;
        return @intCast(@backingInt(b.f) + @backingInt(b.i));
    }
}.start, 42 };

pub const case_2608 = .{ struct {
    pub fn start() u8 {
        const R = struct {
            p: *bool,
            const This = @This();
            fn make(p: *bool) !This {
                return This{ .p = p };
            }
        };
        var flag = true;
        const r = R.make(&flag) catch return 0;
        return @intFromBool(r.p.*);
    }
}.start, 1 };

pub const case_2609 = .{ struct {
    fn address(ptr: anytype) usize {
        switch (@typeInfo(@TypeOf(ptr))) {
            .pointer => |info| {
                const name = @typeName(info.child);
                if (name.len != 11 or name[0] != '?' or name[1] != '*') return 1;
                return @intFromPtr(ptr);
            },
            else => return 2,
        }
    }
    pub fn start() usize {
        const view: []const ?*anyopaque = @as(*const [2]?*anyopaque, @ptrFromInt(4096));
        return address(view.ptr);
    }
}.start, 4096 };

pub const case_2610 = .{ struct {
    fn pick(comptime n: u8) u8 {
        const row = switch (n) {
            0 => [_]u8{1} ++ [_]u8{ 2, 3 },
            1 => [_]u8{n} ++ [_]u8{3} ++ [_]u8{4},
            else => [_]u8{ 4, 5 } ++ [_]u8{ 6, 7 },
        };
        return row[0] + 2 * row[1] + 3 * row[2];
    }
    pub fn answer() u8 {
        return pick(0) + 2 * pick(1) + 3 * pick(2);
    }
}.answer, 148 };

pub const case_2611 = .{ struct {
    const Cache = struct { bytes: []const u8, version: u16 };
    const Unit = struct { cache: ?Cache };
    fn make(fail: bool) !Cache {
        if (fail) return error.Bad;
        return .{ .bytes = "(", .version = 2 };
    }
    fn fill(u: *Unit, fail: bool) !void {
        u.cache = try make(fail);
    }
    pub fn start() u16 {
        var u: Unit = .{ .cache = null };
        fill(&u, false) catch return 1;
        fill(&u, true) catch {
            const c = u.cache orelse return 3;
            return c.version + c.bytes[0];
        };
        return 2;
    }
}.start, 42 };

pub const case_2612 = .{ struct {
    const R = struct { n: u32 };
    const U = union(enum) { n: u32, p: *R };
    const Box = struct { u: U };
    const In = struct { u: union(enum) { n: u32, p: void } };
    fn get(b: In) u32 {
        var r = R{ .n = 40 };
        const box: Box = .{ .u = switch (b.u) {
            .p => .{ .p = &r },
            .n => |v| .{ .n = v },
        } };
        return switch (box.u) {
            .p => |p| p.n,
            .n => |n| n,
        };
    }
    pub fn start() u32 {
        return get(.{ .u = .p }) + get(.{ .u = .{ .n = 2 } });
    }
}.start, 42 };

pub const case_2613 = .{ struct {
    fn pair(a: [2]u8) u8 {
        return a[1];
    }
    inline fn triple(a: [3]u8) u8 {
        return a[0] + pair(a[1..3].*);
    }
    fn last(comptime N: usize, a: [N]u8) u8 {
        return a[a.len - 1];
    }
    fn forward(a: [4]u8) u8 {
        return last(4, a);
    }
    fn read(s: []const u8) u8 {
        return pair(s[0..2].*) + triple(s[1..4].*) + forward(s[0..4].*) + pair(.{ 5, 7 });
    }
    pub fn main() u8 {
        const a = [_]u8{ 2, 13, 17, 41 };
        return read(&a);
    }
}.main, 115 };

pub const case_2614 = .{ struct {
    fn write(out: anytype, value: u32) error{Zero}!void {
        if (value == 0) return error.Zero;
        out.* = value;
    }
    fn fill(out: anytype, index: usize, value: u32) !void {
        const names = @typeInfo(@TypeOf(out.*)).@"struct".field_names;
        switch (index) {
            inline 0...(names.len - 1) => |i| try write(&@field(out, names[i]), value),
            else => unreachable,
        }
    }
    pub fn start() u8 {
        var pair = struct { a: u32, b: u32 }{ .a = 7, .b = 9 };
        fill(&pair, 1, 35) catch return 1;
        fill(&pair, 0, 0) catch return @intCast(pair.a + pair.b);
        return 2;
    }
}.start, 42 };

pub const case_2615 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 233, b, c = 14, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 204 };

pub const case_2616 = .{ struct {
    const R = struct { data: [:0]const u8, plain: []const i32 };
    fn make(data: []const i32) !R {
        var r: R = .{ .data = "c", .plain = data };
        var local = [_]i32{1};
        set(&r, &local);
        return r;
    }
    pub fn start() i32 {
        const r = make(&[_]i32{7}) catch return 0;
        return @as(i32, r.data[0]) - r.plain[0];
    }
    fn set(r: *R, local: *const [1]i32) void {
        if (local[0] == 0) r.data = "";
    }
}.start, 92 };

pub const case_2617 = .{ struct {
    const E = enum(u8) { a = 5, b = 37 };
    pub fn start() u8 {
        const a = [_]E{.a};
        const b = .{.b};
        const c = a ++ b;
        return @backingInt(c[0]) + @backingInt(c[1]);
    }
}.start, 42 };

pub const case_2618 = .{ struct {
    pub fn start() u8 {
        comptime {
            var buf: [8]u8 align(4) = undefined;
            const word = @as(*u32, @ptrCast(&buf));
            word.* = 0xa1b2c3d4;
            @memcpy(buf[4..7], "xyz");
            if (buf[0] != 0xd4 or buf[3] != 0xa1 or buf[4] != 'x' or buf[6] != 'z') unreachable;
        }
        return 42;
    }
}.start, 42 };

pub const case_2619 = .{ struct {
    const Failure = error{ Closed, Full };
    fn send(n: usize, stop: usize) Failure!usize {
        if (n == stop) return error.Full;
        if (n > stop) return error.Closed;
        return 7;
    }
    fn batch(stop: usize) struct { ?Failure, usize } {
        var i: usize = 0;
        while (i != 21) {
            if (true) {
                i += send(i, stop) catch |err| return .{ err, i };
                continue;
            }
            i += 1;
        }
        return .{ null, i };
    }
    pub fn start() u8 {
        const a, const x = batch(14);
        const b, const y = batch(5);
        const c, const z = batch(21);
        if (a.? != error.Full or b.? != error.Closed or c != null) return 1;
        if (x != 14 or y != 7 or z != 21) return 2;
        return @intCast(x + y + z);
    }
}.start, 42 };

pub const case_2620 = .{ struct {
    fn get(ok: bool) !u32 {
        if (ok) return 11;
        return error.Bad;
    }
    fn probe(ok: bool) !u32 {
        var result = get(ok);
        const ptr: *u32 = &(try result);
        const other: *const u32 = &(try get(true));
        ptr.* += other.*;
        return result catch unreachable;
    }
    pub fn start() u32 {
        return (probe(true) catch 1) + (probe(false) catch 7);
    }
}.start, 29 };

pub const case_2621 = .{ struct {
    pub const marker = 0;
    const Box = struct {
        const Self = @This();
        const Nested = struct { item: u8 };
        const has_item = @hasField(Nested, "#item"[1..]);
        fn read() u8 {
            if (!has_item or !@hasField(Self, "value")) return 1;
            return if (@hasDecl(@This(), "marker")) 2 else 3;
        }
        other: u8,
        pub const marker = 1;
    };
    pub fn answer() u8 {
        return Box.read();
    }
}.answer, 1 };

pub const case_2622 = .{ struct {
    var events: u32 = 0;
    fn mark(id: u32) u32 {
        events = events * 10 + id;
        return events;
    }
    fn record(id: u32) void {
        _ = mark(id);
    }
    fn work(stop: bool) u32 {
        defer _ = mark(9);
        var i: u32 = 0;
        while (i < 3) : (i += 1) {
            _ = mark(1);
            defer record(i + 2);
            if (i == 0) continue;
            defer _ = mark(4);
            if (stop) return mark(5);
            if (i == 1) break;
        }
        return mark(6);
    }
    pub fn start() u8 {
        const n = work(true);
        if (n != 1215) return 0;
        return @intFromBool(events == 1215439);
    }
}.start, 1 };

pub const case_2623 = .{ struct {
    fn read(b: []align(1) const u8) usize {
        return @typeInfo(@TypeOf(b)).pointer.attrs.@"align".? + b[0];
    }
    fn edit(b: []align(4) u8) usize {
        const tail = b[2..];
        if (@TypeOf(b) != []align(4) u8 or @TypeOf(tail) != []align(2) u8) return 99;
        tail[0] = 40;
        return read(tail);
    }
    pub fn main() usize {
        var words = [_]u32{ 1, 2 };
        const xs: []u32 = &words;
        return edit(@ptrCast(xs));
    }
}.main, 41 };

pub const case_2624 = .{ struct {
    const R = struct { n: u8 };
    const F = *const fn (*R, *anyopaque) anyerror!void;
    fn set(r: *R, p: *anyopaque) anyerror!void {
        const n: *u8 = @ptrCast(p);
        r.n = n.*;
    }
    fn lookup(ok: bool) ?F {
        if (ok) return set;
        return null;
    }
    pub fn start() u8 {
        var r = R{ .n = 0 };
        var n: u8 = 42;
        if (lookup(false) != null) return 1;
        const f = lookup(true) orelse return 2;
        f(&r, &n) catch return 3;
        return r.n;
    }
}.start, 42 };

pub const case_2625 = .{ struct {
    const Node = extern struct { self: *Node };
    inline fn cast(comptime T: type, ptr: [*]u8) *T {
        return @ptrCast(@alignCast(ptr));
    }
    fn write(area: []u8) u8 {
        const node = cast(Node, area.ptr + 8);
        node.self = node;
        return if (@intFromPtr(node.self) == @intFromPtr(area.ptr) + 8) 73 else 11;
    }
    pub fn main() u8 {
        var bytes: [24]u8 align(8) = undefined;
        return write(&bytes);
    }
}.main, 73 };

pub const case_2626 = .{ struct {
    fn Shelf(comptime enabled: bool) type {
        const Mode = enum { idle, busy };
        const State = if (enabled) struct { mode: Mode = .busy, count: u8 = 7 } else struct { count: u32 = 32 };
        return struct { state: State = .{} };
    }
    pub fn start() usize {
        const S = Shelf(false);
        const shelf: S = .{};
        return @as(usize, shelf.state.count) + @sizeOf(S);
    }
}.start, 36 };

pub const case_2627 = .{ struct {
    const E = error{ Z, A };
    fn choose(n: bool) ?E {
        return if (n) null else E.Z;
    }
    fn widen(x: ?E) ?error{ A, B, Z } {
        return x;
    }
    fn identity(x: ?anyerror) ?anyerror {
        return x;
    }
    fn empty(x: ?error{}) ?E {
        return x;
    }
    fn check() u8 {
        if (widen(choose(true)) != null or empty(null) != null) return 1;
        if (widen(choose(false)).? != error.Z) return 2;
        if (identity(null) != null or identity(error.A).? == error.Z) return 3;
        if (identity(choose(false)).? != error.Z) return 4;
        if (@sizeOf(?error{}) != 2 or @alignOf(?E) != 2 or @sizeOf(?anyerror) != 2) return 5;
        return 42;
    }
    pub fn start() u8 {
        if (check() != 42) return 6;
        return comptime check();
    }
}.start, 42 };

pub const case_2628 = .{ struct {
    fn Make(comptime Impl: anytype) type {
        return struct {
            fn run(n: u8) u8 {
                var obj: Impl = .{};
                obj.add(n);
                return obj.x;
            }
        };
    }
    fn read(ns: anytype, n: u8) u8 {
        return ns.run(n);
    }
    const Outer = struct {
        fn run() u8 {
            return read(Inner.Box, 5);
        }
        const Inner = struct {
            const Box = Make(Item);
            const Item = struct {
                fn add(self: *Item, n: u8) void {
                    self.x += n;
                }
                x: u8 = 24,
            };
        };
    };
    pub fn start() u8 {
        return Outer.run();
    }
}.start, 29 };

pub const case_2629 = .{ struct {
    const Item = union(enum) { skip, use: []const u8 };
    fn Box(comptime T: type) type {
        return struct {
            value: usize,
            pub inline fn init() @This() {
                comptime {
                    var slots: [2]T = undefined;
                    slots[1] = .{ .use = "forty" };
                    const saved = slots;
                    slots[1] = .{ .use = "x" };
                    return .{ .value = saved[1].use.len };
                }
            }
        };
    }
    const box: Box(Item) = .init();
    pub fn start() u8 {
        const x = box;
        return @intCast(x.value);
    }
}.start, 5 };

pub const case_2630 = .{ struct {
    const Pair = struct { a: u32, b: u32 };
    fn next(n: u32) !?Pair {
        if (n > 7) return next(n - 4);
        if (n > 3) return try next(n - 4);
        if (n == 0) return error.Empty;
        if (n == 1) return null;
        if (n == 3) return error.Bad;
        return .{ .a = 13, .b = 29 };
    }
    fn check(n: u32) u32 {
        const p = (next(n) catch |err| switch (err) {
            error.Empty => return 9,
            error.Bad => return 21,
        }) orelse return 7;
        return p.a + p.b;
    }
    pub fn start() u32 {
        return check(9);
    }
}.start, 7 };

pub const case_2631 = .{ struct {
    fn read(xs: anytype) u8 {
        const names = @typeInfo(@TypeOf(xs)).@"struct".field_names;
        const bytes = @field(xs, names[1]);
        if (bytes.len != 3) return 1;
        return bytes[1] + xs.offset;
    }
    fn run(bytes: []const u8, n: u8) u8 {
        return read(.{ .offset = n, .data = bytes });
    }
    pub fn start() u8 {
        return run("a!b", 9);
    }
}.start, 42 };

pub const case_2632 = .{ struct {
    fn next(i: u8, fail: bool) error{Bad}!?[]const u8 {
        if (i < 2) return "";
        if (fail) return error.Bad;
        return null;
    }
    inline fn count(fail: bool) error{Bad}!u8 {
        var i: u8 = 0;
        while ((try next(i, fail)) != null) i += 1;
        return i;
    }
    pub fn start() u8 {
        const n = count(false) catch return 1;
        _ = count(true) catch return 40 + n;
        return 3;
    }
}.start, 42 };

pub const case_2633 = .{ struct {
    fn set(T: type, dst: *T, x: T) error{Bad}!void {
        dst.* = x;
    }
    fn get(T: type, src: *const T) T {
        return src.*;
    }
    fn parse(T: type, x: T) error{Bad}!T {
        var v: T = undefined;
        try set(T, &v, x);
        return get(T, &v);
    }
    pub fn start() u8 {
        const a = parse(f80, 1.25) catch return 1;
        const b = parse(f128, 0x1.0000000000000000000000000001p0) catch return 2;
        if (a != 1.25 or b != 0x1.0000000000000000000000000001p0) return 3;
        return 42;
    }
}.start, 42 };

pub const case_2634 = .{ struct {
    const A = struct {
        const Item = struct { x: u64, y: u8 };
    };
    fn Size(comptime T: type) type {
        return struct {
            fn bytes() usize {
                return @sizeOf(T);
            }
        };
    }
    pub fn start() usize {
        return Size(A.Item).bytes() + Size(B.Item).bytes();
    }
    const B = struct {
        const Item = struct { x: u16 };
    };
}.start, 18 };

pub const case_2635 = .{ struct {
    fn Words(comptime T: type, comptime bits: usize) type {
        return extern struct {
            const Mask = T;
            const width = @bitSizeOf(Mask);
            const count = (bits + width - 1) / width;
            masks: [count]Mask,
        };
    }
    fn size(comptime Set: type) usize {
        return @sizeOf(Set);
    }
    pub fn start() usize {
        return size(Words(u128, 0));
    }
}.start, 0 };

pub const case_2636 = .{ struct {
    fn classify(info: anytype) u8 {
        if (info == .@"struct") return 17;
        return 3;
    }
    pub fn start() u8 {
        return classify(@typeInfo(@TypeOf(.{}))) - classify(@typeInfo(u8));
    }
}.start, 14 };

pub const case_2637 = .{ struct {
    const Format = struct {
        pub fn Result(comptime n: usize) type {
            return struct { code: u6, count: u30, note: []const u8, data: BinValue(n) };
        }
        fn BinValue(comptime max_len: usize) type {
            return struct { bytes: [max_len]u8, size: usize };
        }
    };
    fn make(comptime T: type) !T {
        return .{ .code = 3, .count = 4, .note = "abc", .data = .{ .bytes = undefined, .size = 7 } };
    }
    pub fn start() usize {
        const r = make(Format.Result(32)) catch return 1;
        return r.data.bytes.len + r.data.size + r.note.len;
    }
}.start, 42 };

pub const case_2638 = .{ struct {
    const Mode = enum { a, b, c };
    fn same(a: anytype, b: @TypeOf(a)) bool {
        if (a) |x| {
            if (b) |y| return x == y;
            return false;
        }
        return b == null;
    }
    pub fn start() u8 {
        var v: ?Mode = null;
        const w: ?Mode = .b;
        if (!same(v, null) or same(v, w)) return 1;
        v = .b;
        if (!same(v, w) or !same(w, v) or same(v, .a)) return 2;
        return 42;
    }
}.start, 42 };

pub const case_2639 = .{ struct {
    const Item = union(enum) { text: []const u8, end, bad };
    fn get(n: u8) Item {
        if (n == 1) return .end;
        if (n == 2) return .bad;
        return .{ .text = "\x0a" };
    }
    fn score(n: u8) u8 {
        var i: u8 = 0;
        var sum: u8 = 0;
        while (i < 2) : (i += 1) {
            sum += 1;
            const item = get(n);
            const bytes = switch (item) {
                .text => |s| s,
                .end => {
                    break;
                },
                .bad => return 99,
            };
            sum += bytes[0];
        }
        return i * 10 + sum;
    }
    pub fn start() u8 {
        if (score(1) != 1) return 1;
        if (score(2) != 99) return 2;
        return score(0);
    }
}.start, 42 };

pub const case_2640 = .{ struct {
    pub fn start() u16 {
        var a = [_]u16{ 300, 2, 3 };
        const view: []const u16 = &a;
        for (&a, 0..) |*x, i| {
            if (i != 0) x.* += view[i - 1];
        }
        return view[2];
    }
}.start, 305 };

pub const case_2641 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 184, b, c = 35, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 113 };

pub const case_2642 = .{ struct {
    const Ctx = struct { n: u8 };
    fn read(p: ?*anyopaque) u8 {
        const c: *Ctx = @ptrCast(@alignCast(p orelse return 1));
        return c.n;
    }
    fn forward(p: *Ctx) u8 {
        return read(@ptrCast(p));
    }
    pub fn start() u8 {
        var c: Ctx = .{ .n = 42 };
        return forward(&c);
    }
}.start, 42 };

pub const case_2643 = .{ struct {
    const Item = struct { n: u8 };
    const Other = struct { n: u8 };
    const a = Item{ .n = 10 };
    const b = Item{ .n = 32 };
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
}.start, 32 };

pub const case_2644 = .{ struct {
    const Status = enum { on, off };
    const U = union(enum) { flag: bool, opt: struct { x: ?bool = null } };
    fn run(u: ?U) u8 {
        const a: Status, const b: Status = if (u) |v| switch (v) {
            .flag => |f| if (f) .{ .on, .off } else .{ .off, .off },
            .opt => |o| .{ .on, if (o.x orelse false) .on else .off },
        } else .{ .off, .off };
        return if (a == .off) 1 else if (b == .on) 39 else 2;
    }
    pub fn start() u8 {
        if (run(.{ .flag = false }) != 1 or run(.{ .opt = .{} }) != 2) return 3;
        return run(null) + run(.{ .flag = true }) + run(.{ .opt = .{ .x = true } });
    }
}.start, 42 };

pub const case_2645 = .{ struct {
    fn leave(_: *u16) void {}
    fn set(p: *u16) void {
        p.* = 42;
    }
    pub fn start() u8 {
        var status: u16 = undefined;
        set(&status);
        return @truncate(status + 1);
    }
}.start, 43 };

pub const case_2646 = .{ struct {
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
            x = 8;
        } else {
            full(b);
        }
        return x;
    }
    pub fn start() u16 {
        return run(1);
    }
}.start, 2313 };

pub const case_2647 = .{ struct {
    pub fn main() u8 {
        var a = [1]u8{7};
        const b = (comptime @as([]const u8, &.{ 2, 3 })) ++ &a;
        const c = &a ++ (comptime @as([]const u8, &.{4}));
        a[0] = 9;
        return b[0] + b[1] * 2 + b[2] * 3 + c[0] * 4 + c[1] * 5;
    }
}.main, 77 };

pub const case_2648 = .{ struct {
    fn read(n: u8) error{Empty}!u8 {
        if (n == 0) return error.Empty;
        return n;
    }
    fn log(e: error{Empty}) error{Bad}!void {
        if (e == error.Empty) return error.Bad;
    }
    fn parse(n: u8, p: *u8) error{Empty}!u8 {
        defer p.* += 10;
        return read(n) catch |err| {
            log(err) catch |e| {
                if (e == error.Bad) p.* += 1;
            };
            return 3;
        };
    }
    pub fn start() u8 {
        var x: u8 = 0;
        const a = parse(0, &x) catch return 1;
        const b = parse(18, &x) catch return 2;
        return a + b + x;
    }
}.start, 42 };

pub const case_2649 = .{ struct {
    fn Items(comptime items: []const u8) type {
        var n: usize = 0;
        for (items) |_| n += 1;
        var types: [n]type = undefined;
        types[0] = u8;
        types[1] = u8;
        types[2] = u8;
        return @Tuple(&types);
    }
    fn make(comptime items: []const u8) Items(items) {
        return .{ 1, 2, 3 };
    }
    fn size(x: u8) u8 {
        return x + make("abc")[2];
    }
    pub fn start() u8 {
        return size(39);
    }
}.start, 42 };

pub const case_2650 = .{ struct {
    const Field = struct { name: [:0]const u8, value: comptime_int };
    pub fn start() u8 {
        comptime {
            var a: [2]Field = undefined;
            const e = @typeInfo(enum(i8) { xyz = 11, q = -3 }).@"enum";
            for (e.field_names, e.field_values, &a) |name, value, *row| {
                row.* = .{ .value = value, .name = name };
            }
            const b = a;
            a[1] = .{ .name = "ab", .value = 1 << 90 };
            a[0] = .{ .value = -7, .name = "x" };
            if (b[1].value != -3 or b[0].name.len != 3) @compileError("bad copy");
            if (a[1].value != 1 << 90 or a[0].name.len != 1) @compileError("bad row");
        }
        return 42;
    }
}.start, 42 };

pub const case_2651 = .{ struct {
    const T = extern struct { data: [2:73]u8 };
    pub fn main() u8 {
        const t = T{ .data = [2:73]u8{ 3, 5 } };
        return t.data[t.data.len];
    }
}.main, 73 };

pub const case_2652 = .{ struct {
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
        const R = Reader(struct { x: u8, y: u16 });
        return R.read(p, 3);
    }
}.probe, 42 };

pub const case_2653 = .{ struct {
    const E = enum(u16) { first = 7, last = 513 };
    fn view(comptime T: type, bytes: []align(2) u8) error{Empty}![]align(@alignOf(T)) T {
        if (bytes.len == 0) return error.Empty;
        const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes.ptr);
        return ptr[0 .. bytes.len / @sizeOf(T)];
    }
    pub fn start() u8 {
        var bytes: [6]u8 align(2) = undefined;
        const items = view(E, &bytes) catch return 1;
        items[0] = .first;
        items[1] = .last;
        @memcpy(items[2..], items[0..1]);
        if (items[2] != .first) return 2;
        @memmove(items[1..], items[0..2]);
        return bytes[4] * 10 + bytes[5];
    }
}.start, 12 };

pub const case_2654 = .{ struct {
    const A = union(enum) { first: u32, second: u8 };
    const B = union(enum) { first: u32, second: u8 };
    const Meta = struct {
        fn Tag(comptime T: type) type {
            return @typeInfo(T).@"union".tag_type.?;
        }
    };
    fn read(tag: Meta.Tag(A)) u8 {
        return switch (tag) {
            .first => 17,
            .second => 42,
        };
    }
    pub fn start() u8 {
        return read(.second);
    }
}.start, 42 };

pub const case_2655 = .{ struct {
    fn Methods(comptime Owner: type, comptime Elem: type) type {
        const Word = [2]Elem;
        return packed struct(u0) {
            comptime {
                if (@FieldType(Owner, "methods") != @This()) @compileError("wrong");
            }
            comptime {
                if (@bitOffsetOf(Owner, "methods") != 0) @compileError("offset");
            }
            pub fn size() usize {
                return @sizeOf(Owner) + @sizeOf(Word);
            }
        };
    }
    fn Gray(comptime T: type) type {
        if (@bitSizeOf(T) % 8 == 0) return extern struct { value: T } else return struct { methods: Methods(@This(), T) = .{}, value: T };
    }
    const Small = Gray(u1);
    const Big = Gray(u16);
    const U = union(enum) { small: []Small, big: []Big, empty };
    fn read(u: U) u8 {
        return switch (u) {
            .small => |data| @intCast(data.len),
            .big => |data| @intCast(data.len),
            .empty => 42,
        };
    }
    fn make() U {
        return .empty;
    }
    pub fn start() u8 {
        return read(make());
    }
}.start, 42 };

pub const case_2656 = .{ struct {
    const Outer = struct {
        const Declaration = struct {
            const Info = struct {
                const Kind = enum { a, b };
            };
            const Flags = struct {
                const Id = enum {
                    one,
                    two,
                    fn kind(id: Id) Declaration.Info.Kind {
                        return if (id == .one) .a else .b;
                    }
                };
            };
        };
    };
    pub fn start() u8 {
        const id: Outer.Declaration.Flags.Id = .two;
        return if (id.kind() == .b) 42 else 0;
    }
}.start, 42 };

pub const case_2657 = .{ struct {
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
        h.send(h.ctx, bytes);
        return bytes[1];
    }
}.start, 42 };

pub const case_2658 = .{ struct {
    const Open = struct { k: u32 };
    fn P(comptime m: u8) type {
        if (m == 0) return u8;
        return Open;
    }
    pub fn start() u8 {
        const a: P(1) = .{ .k = 40 };
        const b: P(0) = 2;
        return @intCast(a.k + b);
    }
}.start, 42 };

pub const case_2659 = .{ struct {
    pub fn start() usize {
        var sum: usize = 0;
        inline for (.{ 1, 2 }, 18446744073709551615..) |_, i| {
            sum = i;
            break;
        }
        return sum;
    }
}.start, 18446744073709551615 };

pub const case_2660 = .{ struct {
    const Self = @This();
    fn work(ok: bool) !void {
        if (!ok) return error.Failed;
    }
    const E = @typeInfo(@typeInfo(@TypeOf(Self.work)).@"fn".return_type.?).error_union.error_set;
    fn Slot(comptime T: type) type {
        return struct { result: T, n: u8 };
    }
    const S = struct { task: ?Slot(E!void) = null, code: u8 };
    fn check(s: *S) u8 {
        if (s.task) |*slot| return slot.n;
        return s.code;
    }
    pub fn start() u8 {
        var s = S{ .code = 42 };
        return check(&s);
    }
}.start, 42 };

pub const case_2661 = .{ struct {
    var saved: usize = 0;
    const Handle = struct {
        ctx: *anyopaque,
        get: *const fn (*anyopaque) u8,
        inline fn select(h: Handle, items: anytype, n: usize) error{Bad}!@TypeOf(items) {
            if (h.get(h.ctx) != n) return error.Bad;
            saved = @intFromPtr(items[0]);
            return items[0..n];
        }
        inline fn fits(h: Handle, items: anytype) bool {
            return items.len == h.get(h.ctx);
        }
        inline fn add(h: Handle, items: anytype) void {
            items[0].* += h.get(h.ctx);
        }
    };
    pub fn start() u8 {
        var count: u8 = 1;
        const h = Handle{ .ctx = &count, .get = read };
        var value: u8 = 41;
        var slots = [_]*u8{ &value, &count };
        const items: []*u8 = &slots;
        const out = h.select(items, 1) catch return 0;
        if (!h.fits(out)) return 0;
        h.add(out);
        return value;
    }
    fn read(ctx: *anyopaque) u8 {
        const n: *u8 = @ptrCast(ctx);
        saved = @intFromPtr(n);
        return n.*;
    }
}.start, 42 };

pub const case_2662 = .{ struct {
    const State = struct { max: u32 };
    inline fn size() usize {
        comptime {
            var state: State = undefined;
            set(&state);
            return @sizeOf([state.max + 1]u32);
        }
    }
    pub fn start() usize {
        return size();
    }
    fn set(p: *State) void {
        p.max = 6;
    }
}.start, 28 };

pub const case_2663 = .{ struct {
    const unrelated = 1;
    pub fn start() u8 {
        const S = struct {
            const Mode = enum(u16) {
                cold = 11,
                hot = 513,
                fn heat(self: *Mode) void {
                    self.* = Mode.hot;
                }
                fn reset(self: *Mode, T: anytype) bool {
                    if (self.* != .hot or T != bool) return false;
                    self.* = .cold;
                    return true;
                }
                fn hotNow(self: *const @This()) bool {
                    return self.* == .hot;
                }
            };
            fn run() u8 {
                var m = Mode.cold;
                const snapshot = m;
                m.heat();
                if (!m.hotNow() or snapshot != .cold) return 1;
                if (m.reset(u8) or !m.reset(bool)) return 2;
                if (m != .cold) return 3;
                return 42;
            }
        };
        if (comptime S.run() != 42) return 4;
        return S.run();
    }
}.start, 42 };

pub const case_2664 = .{ struct {
    fn read(v: anytype) u8 {
        const types = @typeInfo(@TypeOf(v)).@"struct".field_types;
        if (types[0] != types[1] or types[0] != @TypeOf(v.a)) unreachable;
        if (v.b != null) unreachable;
        return v.a.?.x;
    }
    pub fn start() u8 {
        const S = struct { x: u8 };
        return read(.{ .a = @as(?S, .{ .x = 7 }), .b = @as(?S, null) });
    }
}.start, 7 };

pub const case_2665 = .{ struct {
    const Options = struct { name: []const u8, width: u8, enabled: bool = false };
    fn Label(comptime opts: Options) type {
        return struct {
            pub fn read() u8 {
                const text = opts.name;
                return if (opts.enabled) text[0] + opts.width else opts.width;
            }
        };
    }
    const A = Label(.{ .name = "ax", .width = 3, .enabled = true });
    pub fn start() u8 {
        const B = Label(.{ .name = "cx", .width = 3, .enabled = true });
        return A.read() + B.read();
    }
}.start, 202 };

pub const case_2666 = .{ struct {
    const S = enum {
        list,
        pub fn P(comptime E: type) type {
            return struct { slice: []const E };
        }
    };
    const D = struct { steps: S.P(u32) };
    fn sum(a: D) u32 {
        var n: u32 = 0;
        for (a.steps.slice) |x| n += x;
        return n;
    }
    pub fn start() u8 {
        const a: D = .{ .steps = .{ .slice = &.{ 12, 30 } } };
        return @intCast(sum(a));
    }
}.start, 42 };

pub const case_2667 = .{ struct {
    const Outer = struct {
        const Flags = packed struct {
            a: bool,
            b: bool,
            fn differs(value: Flags) bool {
                return value != initial;
            }
            const initial: Flags = .{ .a = true, .b = true };
        };
    };
    pub fn start() u8 {
        return if (Outer.Flags.differs(.{ .a = true, .b = false })) 7 else 42;
    }
}.start, 7 };

pub const case_2668 = .{ struct {
    const F = union(enum) { a: u8, b };
    pub fn start() u8 {
        const U = union(enum) { a: u8, b };
        const p: *const U = &.{ .a = 4 };
        const q: *const F = &.b;
        return switch (p.*) {
            .a => |n| n * 10,
            .b => 1,
        } + switch (q.*) {
            .a => |n| n,
            .b => 2,
        };
    }
}.start, 42 };

pub const case_2669 = .{ struct {
    const Row = extern struct { x: u32 };
    fn read(data: anytype) []const Row {
        return data;
    }
    pub fn start() u32 {
        var arr = [_]Row{ .{ .x = 3 }, .{ .x = 513 } };
        const slice: []Row = &arr;
        return read(slice)[1].x;
    }
}.start, 513 };

pub const case_2670 = .{ struct {
    const Kind = enum { @"hot tea", cold };
    fn names(x: anytype) usize {
        const info = @typeInfo(@TypeOf(x)).@"struct";
        const fields = info.field_types;
        if (fields[0] != @TypeOf(.cold) or fields[1] != Kind) return 0;
        if (info.field_attrs[0].default_value_ptr) |ptr| {
            const default: *const fields[0] = @ptrCast(@alignCast(ptr));
            return @tagName(default.*).len * 10 + @tagName(x.b).len;
        }
        return 1;
    }
    pub fn start() usize {
        return names(.{ .a = .@"hot tea", .b = Kind.cold });
    }
}.start, 74 };

pub const case_2671 = .{ struct {
    const View = struct {
        path: ?[]u8 = null,
        fn set(v: *@This(), x: []u8) u8 {
            v.path = x[1..];
            return 1;
        }
        fn get(v: *const @This(), _: u8) ?[]u8 {
            return v.path;
        }
    };
    pub fn start() u8 {
        var buf = [_]u8{ 5, 8, 9 };
        return read(&buf).?[0];
    }
    fn read(x: []u8) ?[]u8 {
        var v = View{};
        const ctx: *anyopaque = &v;
        const p: *const View = @ptrCast(@alignCast(ctx));
        const q: *View = @ptrCast(@alignCast(ctx));
        _ = q;
        return p.get(v.set(x));
    }
}.start, 8 };

pub const case_2672 = .{ struct {
    const api = struct {
        pub const Context = struct { n: u64 };
    };
    const U = union(enum) {
        ctx: if (mode != .ideal) api.Context else noreturn,
        val: u8,
        const Mode = enum { ideal, unsafe };
        const mode: Mode = switch (@import("builtin").target.cpu.arch) {
            .x86_64 => .unsafe,
            else => .ideal,
        };
    };
    fn get() U {
        return .{ .ctx = .{ .n = 42 } };
    }
    pub fn start() u8 {
        const v = get();
        return @intCast(v.ctx.n + @sizeOf(U) + @alignOf(U));
    }
}.start, 66 };

pub const case_2673 = .{ struct {
    fn check(comptime T: type, a: T) u8 {
        var x: i129 = a;
        const before = x;
        x = ~x;
        if (before != -2 or a != -2 or x != 1) return 1;
        x = @bitReverse(x);
        if (x != -(1 << 128)) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(i129, -2);
    }
}.start, 42 };

pub const case_2674 = .{ struct {
    fn Row(comptime K: type) type {
        return struct { key: K };
    }
    fn width(comptime T: type) usize {
        const fields = @typeInfo(T).@"struct".field_types;
        return @sizeOf(fields[0]);
    }
    pub fn start() usize {
        return width(Row(u32)) + width(Row([]const u8));
    }
}.start, 20 };

pub const case_2675 = .{ struct {
    fn permute(comptime width: usize, x: @Vector(4, u32)) u8 {
        const order = switch (width) {
            4 => [_]i32{ 2, 0, 3, 1 },
            else => @compileError("bad width"),
        };
        const y = @shuffle(u32, x, undefined, order);
        if (y[0] != 19 or y[1] != 5 or y[2] != 71 or y[3] != 42) return 1;
        return @intCast(y[3]);
    }
    pub fn main() u8 {
        return permute(4, .{ 5, 42, 19, 71 });
    }
}.main, 42 };

pub const case_2676 = .{ struct {
    const A = struct { x: u32 };
    const B = struct { y: u32 };
    const Entry = struct { a: *const A, n: u32 };
    const global = A{ .x = 7 };
    fn pair(n: u32) !struct { *const A, B } {
        if (n == 0) return error.Bad;
        return .{ &global, .{ .y = n } };
    }
    fn sum(e: *const Entry) u32 {
        return e.a.x + e.n;
    }
    fn run(n: u32) !u32 {
        const x, const y = try pair(n);
        const e: Entry = .{ .a = x, .n = y.y };
        return sum(&e);
    }
    pub fn answer() u32 {
        return run(11) catch 1;
    }
}.answer, 18 };

pub const case_2677 = .{ struct {
    const Msg = struct { bytes: []u8 };
    const Op = union(enum) { send: Msg, none };
    const Slot = struct { op: Op };
    fn msg(bytes: []u8) Msg {
        return .{ .bytes = bytes };
    }
    fn make(bytes: []u8) Op {
        return .{ .send = msg(bytes) };
    }
    const Out = struct { ptr: ?*anyopaque, n: u8 };
    fn consume(ctx: ?*anyopaque, bytes: []u8) u8 {
        const out: *Out = @ptrCast(@alignCast(ctx));
        out.n = bytes[1];
        return out.n;
    }
    fn dispatch(ctx: ?*anyopaque, op: Op) u8 {
        const out: *Out = @ptrCast(@alignCast(ctx));
        switch (op) {
            .send => |m| return consume(out, m.bytes),
            .none => return 0,
        }
    }
    fn run(ctx: ?*anyopaque, slot: *Slot) u8 {
        return dispatch(ctx, slot.op);
    }
    var buf = [_]u8{ 7, 42 };
    pub fn start() u8 {
        var out = Out{ .ptr = null, .n = 0 };
        var slot = Slot{ .op = make(&buf) };
        return run(&out, &slot);
    }
}.start, 42 };

pub const case_2678 = .{ struct {
    fn bits(comptime T: type, x: T, expected: T) bool {
        return @bitReverse(x) == expected;
    }
    fn bytes(comptime T: type, x: T, expected: T) bool {
        return @byteSwap(x) == expected;
    }
    pub fn start() u8 {
        if (!bits(i95, 1, -1 << 94)) return 1;
        if (!bits(i140, -1 << 139, 1)) return 2;
        if (!bits(u129, 1 << 64, 1 << 64)) return 3;
        if (!bytes(i144, 1 << 64, 1 << 72)) return 4;
        if (!bytes(u256, 1 << 120, 1 << 128)) return 5;
        if (@bitReverse(@as(i140, 1)) != -1 << 139) return 6;
        if (@byteSwap(@as(u144, 1 << 136)) != 1) return 7;
        return 0;
    }
}.start, 0 };

pub const case_2679 = .{ struct {
    fn apply(ctx: anytype, comptime cb: fn (@TypeOf(ctx)) u8) u8 {
        return cb(ctx);
    }
    pub fn start() u8 {
        return apply([2]u4{ 3, 11 }, read);
    }
    fn read(a: [2]u4) u8 {
        return a[1];
    }
}.start, 11 };

pub const case_2680 = .{ struct {
    pub fn start() usize {
        const U = extern union {};
        _ = U;
        return 0;
    }
}.start, 0 };

pub const case_2681 = .{ struct {
    var trace: u32 = 0;
    fn mark(n: u32) void {
        trace = trace * 10 + n;
    }
    fn run(items: []const u8) void {
        defer mark(9);
        for (items) |n| switch (n) {
            0 => {},
            1 => mark(6),
            else => |v| handle(v),
        };
        mark(7);
    }
    pub fn start() u32 {
        run(&.{ 0, 1, 2 });
        return trace;
    }
    fn handle(n: u8) void {
        mark(n);
    }
}.start, 6279 };

pub const case_2682 = .{ struct {
    const Item = struct {
        content: union(enum) {
            simple: struct { bytes: []const u8 },
            custom: struct { f: *const fn () u8 },
        },
    };
    fn get() u8 {
        return 42;
    }
    fn other() u8 {
        return 7;
    }
    fn pick(i: Item) u8 {
        return i.content.custom.f();
    }
    pub fn start() u8 {
        return pick(item);
    }
    const item: Item = .{ .content = .{ .custom = .{ .f = other } } };
}.start, 7 };

pub const case_2683 = .{ struct {
    var slots = [_]usize{ 0, 40 };
    fn clear(i: usize) void {
        slots[i] = 2;
    }
    fn take(first: usize) ?[*]align(4) u8 {
        var i = first;
        scan: while (true) {
            if (slots[i] != 0) {
                defer clear(i);
                return @ptrFromInt(slots[i]);
            }
            if (i != 0) return null;
            i = 1;
            continue :scan;
        }
    }
    pub fn start() u8 {
        const p = take(0) orelse return 1;
        return @intCast(@intFromPtr(p) + slots[1]);
    }
}.start, 42 };

pub const case_2684 = .{ struct {
    const P = packed struct { x: u7 };
    fn next(count: *u8) u7 {
        count.* += 1;
        return 71;
    }
    pub fn start() u8 {
        var count: u8 = 0;
        const p: P = @bitCast(next(&count));
        return count + p.x;
    }
}.start, 72 };

pub const case_2685 = .{ struct {
    inline fn value() u8 {
        comptime {
            var bytes: [3:47]u8 = undefined;
            bytes[0] = 12;
            return bytes[bytes.len] - bytes[0];
        }
    }
    pub fn start() u8 {
        return value();
    }
}.start, 35 };

pub const case_2686 = .{ struct {
    inline fn forward(a: anytype, b: anytype) i16 {
        const T = @TypeOf(a, b);
        return inner(T, a, b);
    }
    fn inner(comptime T: type, a: T, b: T) i16 {
        return a[0] + b[1];
    }
    pub fn start() i16 {
        return forward([2]i16{ -471, 0 }, .{ 7, 513 });
    }
}.start, 42 };

pub const case_2687 = .{ struct {
    fn limit() u13 {
        return 231;
    }
    const Header = struct {
        const Data = packed struct(u13) {
            n: Len,
            const Len = enum(u13) {
                _,
                const start_at: u13 = limit() - 29;
            };
        };
        fn offset(n: u13) u13 {
            return Data.Len.start_at + n;
        }
    };
    pub fn start() u16 {
        return Header.offset(11);
    }
}.start, 213 };

pub const case_2688 = .{ struct {
    pub fn probe() u16 {
        const P = packed struct(u16) { a: u5, b: u11 };
        var p: P = undefined;
        const ptr: *P = &p;
        ptr.* = P{ .a = 23, .b = 1037 };
        return @backingInt(p);
    }
}.probe, 33207 };

pub const case_2689 = .{ struct {
    const text = &(@as([2]u8, @splat('A')) ++ @as([3]u8, @splat('z')));
    fn read(bytes: []const u8) usize {
        return bytes.len + bytes[1] + bytes[2] + bytes[4];
    }
    pub fn start() usize {
        return read(text);
    }
}.start, 314 };

pub const case_2690 = .{ struct {
    fn dead() u8 {
        @compileError("unselected break");
    }
    fn pick(x: ?u8) u8 {
        const result = b: {
            if (x) |v| break :b v;
            if (false) break :b dead();
            if (true) break :b null;
            break :b dead();
        };
        return result orelse 5;
    }
    pub fn start() u8 {
        return pick(37) + pick(null);
    }
}.start, 42 };

pub const case_2691 = .{ struct {
    const Allocator = struct {
        const Error = error{OutOfMemory};
    };
    fn List(comptime T: type) type {
        return struct {
            const Self = @This();
            const Slice = []T;
            items: Slice,
            fn init(buf: Slice) Self {
                return .{ .items = buf };
            }
            fn last(self: *Self) *T {
                return &self.items[self.items.len - 1];
            }
            fn get(self: *Self, fail: bool) Allocator.Error!*T {
                if (fail) return error.OutOfMemory;
                return self.last();
            }
            fn forward(self: *Self, fail: bool) Allocator.Error!*T {
                return try self.get(fail);
            }
            fn put(self: *Self, fail: bool, value: T) Allocator.Error!void {
                const p = try self.forward(fail);
                p.* = value;
            }
        };
    }
    pub fn start() u8 {
        var a = [_]u8{ 3, 5, 7 };
        var b = [_]u32{ 11, 13 };
        var x = List(u8).init(&a);
        var y = List(u32).init(&b);
        x.put(false, 23) catch return 1;
        y.put(false, 70001) catch return 2;
        if (b[0] != 11 or b[1] != 70001) return 3;
        if (a[0] != 3 or a[1] != 5 or a[2] != 23) return 4;
        y.put(true, 42) catch return if (b[1] == 70001) 0 else 5;
        return 6;
    }
}.start, 0 };

pub const case_2692 = .{ struct {
    var calls: u8 = undefined;
    var exits: u8 = 0;
    fn exhausted() u8 {
        exits += 1;
        return 9;
    }
    fn next(limit: u8) error{ End, Other }!u8 {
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
        } else |err| if (err == error.End) exhausted() else @as(u8, 8);
        return sum * 10000 + steps * 1000 + @as(u32, calls) * 100 + @as(u32, exits) * 10 + found;
    }
    pub fn start() u32 {
        return probe(0, 0);
    }
}.start, 119 };

pub const case_2693 = .{ struct {
    fn inside(n: u64) bool {
        var found = false;
        found |= 3 <= n and n <= 7;
        return found;
    }
    pub fn start() u8 {
        return if (!inside(2) and inside(3) and inside(7) and !inside(8)) 42 else 0;
    }
}.start, 42 };

pub const case_2694 = .{ struct {
    const Point = struct { x: u8 };
    const Box = struct { point: Point };
    const State = struct { item: union(enum) { a: Point, b: Box } };
    fn read(b: Box) u8 {
        return b.point.x;
    }
    fn run(s: *State) u8 {
        return read(.{ .point = switch (s.item) {
            .a => |p| p,
            .b => |box| box.point,
        } });
    }
    pub fn start() u8 {
        var s: State = .{ .item = .{ .a = .{ .x = 12 } } };
        const n = run(&s);
        s.item = .{ .b = .{ .point = .{ .x = 30 } } };
        return n + run(&s);
    }
}.start, 42 };

pub const case_2695 = .{ struct {
    const Tuple = struct { u32, u32 };
    const Pair = struct { a: u32, b: u32 };
    const Owner = struct { n: u32, tuple: ?Tuple = null, pair: ?Pair = null };
    noinline fn next(o: *Owner) error{Full}!u32 {
        o.n += 1;
        return if (o.n > 100) error.Full else o.n;
    }
    noinline fn setTuple(o: *Owner) !void {
        o.tuple = .{ 77, try next(o) };
    }
    noinline fn setPair(o: *Owner) !void {
        o.pair = .{ .a = 77, .b = try next(o) };
    }
    pub fn start() u8 {
        var o: Owner = .{ .n = 100 };
        setTuple(&o) catch {
            o.n = 100;
        };
        if (o.tuple == null or o.tuple.?[0] != 77) return 1;
        setPair(&o) catch {
            o.n = 0;
        };
        if (o.pair == null or o.pair.?.a != 77) return 2;
        return 42;
    }
}.start, 42 };

pub const case_2696 = .{ struct {
    fn storage(comptime T: type) type {
        switch (@typeInfo(T)) {
            .@"struct" => |s| if (s.backing_integer) |I| return I,
            .@"union" => |u| switch (u.layout) {
                .@"packed" => return u.backing_integer.?,
                .auto => if (u.tag_type) |E| return @typeInfo(E).@"enum".tag_type,
                else => {},
            },
            else => {},
        }
        return void;
    }
    pub fn start() u8 {
        const S = packed struct(i16) { x: u16 };
        return if (storage(S) == i16) 42 else if (storage(S) == u16) 7 else 0;
    }
}.start, 42 };

pub const case_2697 = .{ struct {
    const raw = 0.0;
    fn input(comptime T: type) T {
        return switch (T) {
            f16 => unreachable,
            else => @as(T, raw),
        };
    }
    fn matches(x: anytype, bits: u64) bool {
        const T = @TypeOf(x);
        const U = @Int(.unsigned, @typeInfo(T).float.bits);
        return @as(U, @bitCast(x)) == bits;
    }
    pub fn start() u8 {
        if (!matches(@sqrt(input(f32)), 0x80000000)) return 1;
        if (!matches(@sqrt(input(f64)), 0x8000000000000000)) return 2;
        return 42;
    }
}.start, 1 };

pub const case_2698 = .{ struct {
    fn Limits(comptime Key: type) type {
        return struct {
            const capacity = 64 / @max(1, @sizeOf(Key));
            pub fn count() u8 {
                return capacity;
            }
        };
    }
    const A = enum(u16) { one, _ };
    const B = enum(u64) { two, _ };
    pub fn start() u8 {
        return Limits(A).count() + Limits(B).count() + 2;
    }
}.start, 42 };

pub const case_2699 = .{ struct {
    var trace: u8 = 0;
    fn mark(n: u8, x: bool) bool {
        trace = trace * 10 + n;
        return x;
    }
    fn either(x: u8) bool {
        return mark(1, x == 5) or mark(2, x == 2) or @panic("or");
    }
    fn both(x: u8) bool {
        return mark(3, x != 5) and mark(4, x != 2) and @panic("and");
    }
    pub fn answer() u8 {
        return if (both(5)) 0 else trace;
    }
}.answer, 3 };

pub const case_2700 = .{ struct {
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
    const Item = union(enum) { a: u8, b: u32 };
    const Other = union(enum) { a: u8, b: u32 };
    fn Queue(Elem: type) type {
        return struct {
            pub const Value = Elem;
            n: usize,
            fn bump(q: *@This()) void {
                q.n += 7;
            }
        };
    }
    const Options = struct { port: u16, buf: ?*[8]u8 = null };
    fn update(q: *Queue(Item), opts: Options) void {
        if (opts.port == 80) q.bump();
    }
    pub fn start() usize {
        var q = Queue(Item){ .n = 35 };
        var buf: [8]u8 = undefined;
        run(update, .{ &q, .{ .port = 80, .buf = &buf } });
        return q.n;
    }
}.start, 42 };

pub const case_2701 = .{ struct {
    const E = enum(u95) { a = 1, b = 18446744073709551617 };
    fn check(x: u95) u8 {
        const v: E = @fromBackingInt(x);
        return if (@backingInt(v) == x) 42 else 1;
    }
    pub fn start() u8 {
        return check(18446744073709551617);
    }
}.start, 42 };

pub const case_2702 = .{ struct {
    const Entry = struct { word: u64 };
    const Other = struct { word: u64 };
    const Network = struct {
        pub const Failure = error{ Busy, Absent };
    };
    fn Queue(Elem: type) type {
        return struct {
            mode: u8,
            pub const Item = Elem;
        };
    }
    fn use(q: *Queue(Network.Failure!Entry)) u8 {
        return q.mode;
    }
    pub fn start() u8 {
        var q = Queue(Network.Failure!Entry){ .mode = 42 };
        return use(&q);
    }
}.start, 42 };

pub const case_2703 = .{ struct {
    const E = enum { one, two };
    const Item = struct { name: []const u8 = undefined, other: ?[:0]const u8, n: u8 };
    const data align(32) = blk: {
        var result: [2]Item = undefined;
        result[0] = .{ .other = null, .n = 1 };
        result[1] = .{ .other = "ok", .n = 3 };
        const ti = @typeInfo(E);
        for (&result, 0..) |*elem, i| {
            elem.name = ti.@"enum".field_names[i];
        }
        break :blk result;
    };
    fn read(i: usize) u8 {
        if (data[i].other) |v| return data[i].name[0] + v[1] + data[i].n;
        return data[i].n;
    }
    pub fn start() u8 {
        return read(0) + read(1);
    }
}.start, 227 };

pub const case_2704 = .{ struct {
    fn size(comptime T: type) usize {
        var n: usize = 0;
        inline for (@typeInfo(T).@"struct".field_types) |F| {
            switch (@typeInfo(F)) {
                .pointer => |p| n += @sizeOf(p.child),
                else => n += @sizeOf(F),
            }
        }
        return n;
    }
    pub fn start() usize {
        const R = struct {
            samples: []f64,
            rows: []const struct { label: []const u8 },
            choice: Choice,
            const Choice = union(enum) { n: u8, real: f64, text: []const u8 };
        };
        return size(R);
    }
}.start, 48 };

pub const case_2705 = .{ struct {
    const Pair = struct { a: u32, b: u32 };
    fn read(n: u32) error{ Missing, Denied }!Pair {
        if (n == 0) return error.Missing;
        if (n == 1) return error.Denied;
        return .{ .a = n, .b = 7 };
    }
    fn recover(n: u32, hits: *u8) !u32 {
        const p: Pair = read(n) catch |err| switch (err) {
            error.Missing => return error.Missing,
            error.Denied => b: {
                hits.* += 1;
                break :b .{ .a = 11, .b = 13 };
            },
        };
        return p.a * 2 + p.b;
    }
    fn stop() noreturn {
        @panic("denied");
    }
    fn strict(n: u32) !u32 {
        const p = read(n) catch |err| switch (err) {
            error.Missing => return error.Missing,
            error.Denied => stop(),
        };
        return p.a * 2 + p.b;
    }
    pub fn start() u8 {
        var hits: u8 = 0;
        if (recover(0, &hits)) |_| return 1 else |e| if (e != error.Missing) return 2;
        if ((recover(2, &hits) catch return 3) != 11 or hits != 0) return 4;
        if ((recover(1, &hits) catch return 5) != 35 or hits != 1) return 6;
        if (strict(0)) |_| return 7 else |e| if (e != error.Missing) return 8;
        return @intCast(strict(17) catch return 9);
    }
}.start, 41 };

pub const case_2706 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            fn entry() u8 {
                var n: u8 = 3;
                _ = forward(&n);
                return n;
            }
            fn forward(n: *u8) Pair {
                return make(n);
            }
            fn make(n: *u8) Pair {
                n.* += 4;
                return undefined;
            }
            const Pair = struct { a: u64, b: u64 };
        };
        const folded = comptime S.entry();
        return S.entry() + folded;
    }
}.start, 14 };

pub const case_2707 = .{ struct {
    fn inner(x: ?[]u8, fail: bool) !?[]u8 {
        if (fail) return error.Bad;
        return x;
    }
    fn outer(x: ?[]u8, fail: bool) !?[]const u8 {
        return inner(x, fail);
    }
    fn payload(args: anytype) u8 {
        if (args[0] == null) return 3;
        return args[0].?[0];
    }
    fn read(v: anytype) u8 {
        if (v) |x| {
            return payload(.{x});
        } else |err| {
            if (err != error.Bad) unreachable;
            return 7;
        }
    }
    pub fn start() u8 {
        var buf = [_]u8{41};
        return read(outer(&buf, false)) + read(outer(null, false)) + read(outer(null, true));
    }
}.start, 51 };

pub const case_2708 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            n: T,
            fn init() @This() {
                return .{ .n = 40 };
            }
        };
    }
    fn Factory(comptime T: type) type {
        const Item = Box(T);
        return struct {
            fn make() u8 {
                comptime var x = Item.init();
                x.n += 2;
                return x.n;
            }
        };
    }
    fn make() u8 {
        return Factory(u8).make();
    }
    pub fn run() u8 {
        return comptime make();
    }
}.run, 42 };

pub const case_2709 = .{ struct {
    const Item = struct { link: ?*const u8, count: usize, bytes: []const u8 };
    fn update(items: []Item, sizes: []const u32) void {
        for (items, sizes) |*item, size| {
            _ = size;
            item.bytes = "x";
            item.count = item.bytes.len + item.bytes[0];
        }
    }
    pub fn start() usize {
        const n: u8 = 7;
        var items = [_]Item{
            .{ .link = &n, .count = 1, .bytes = "a" },
            .{ .link = &n, .count = 2, .bytes = "bc" },
        };
        var sizes = [_]u32{ 13, 29 };
        update(&items, &sizes);
        return items[0].count * 3 + items[1].count;
    }
}.start, 484 };

pub const case_2710 = .{ struct {
    const Options = struct { height: u8, width: u8 };
    fn Row(comptime n: u8) type {
        return struct { cells: [n]u8 };
    }
    fn Grid(comptime opts: Options) type {
        return struct {
            const Line = Row(opts.width);
            const Sheet = struct {
                line: Line,
                fn width(line: Line) u8 {
                    return @sizeOf(@TypeOf(line));
                }
            };
            const View = struct { sheet: *const Sheet };
            fn measure() u8 {
                const sheet: Sheet = undefined;
                const view: View = .{ .sheet = &sheet };
                return @sizeOf(@TypeOf(view.sheet.*));
            }
        };
    }
    const A = Grid(.{ .height = 9, .width = 2 });
    pub fn start() u8 {
        if (A.Sheet.width(undefined) != A.measure()) return 1;
        if (B.Sheet.width(undefined) != B.measure()) return 2;
        return 10 * A.measure() + B.measure();
    }
    const B = Grid(.{ .height = 9, .width = 3 });
}.start, 23 };

pub const case_2711 = .{ struct {
    pub fn start() u8 {
        comptime {
            var x: u32 = 0x80000001;
            const p = @as(*i32, @ptrCast(&x));
            if (p.* != -2147483647) unreachable;
            p.* = -3;
            if (x != 0xfffffffd) unreachable;
            x = 37;
            if (p.* != 37) unreachable;
        }
        return 42;
    }
}.start, 42 };

pub const case_2712 = .{ struct {
    const Version = struct { major: u8, suffix: ?[]const u8 = null };
    const Row = struct { version: ?Version = null, label: ?[]const u8 = null };
    const rows = [_]Row{
        .{},
        .{ .version = .{ .major = 3, .suffix = "!" }, .label = "ok" },
        .{ .version = .{ .major = 6 } },
    };
    fn scan(x: u8, b: bool) u8 {
        const selected = blk: {
            const fallback: Version = switch (x) {
                1 => if (b) .{ .major = 2 } else .{ .major = 4 },
                else => .{ .major = 7 },
            };
            for (rows) |row| {
                if (row.version) |v| {
                    if (v.major > fallback.major) break :blk v;
                }
            }
            break :blk fallback;
        };
        if (selected.suffix) |text| return text[0];
        return selected.major;
    }
    pub fn start() u8 {
        return scan(1, true) + scan(1, false) + scan(0, true);
    }
}.start, 46 };

pub const case_2713 = .{ struct {
    const Meta = union { n: u8, T: type };
    const U = union { n: u8, other: u16 };
    pub fn start() u8 {
        const n: u8 = 23;
        const a = Meta{ .n = n };
        var x: u8 = 19;
        _ = &x;
        const b = U{ .n = x };
        return a.n + b.n;
    }
}.start, 42 };

pub const case_2714 = .{ struct {
    fn fall(a: u8) error{Bad}!u8 {
        if (a == 77) return error.Bad;
        return a;
    }
    fn run(x: u8) u8 {
        return (fall((fall((fall((fall((fall((fall((fall((fall((fall(x) catch 5)) catch 5)) catch 5)) catch 5)) catch 5)) catch 5)) catch 5)) catch 5)) catch 5);
    }
    pub fn start() u8 {
        return run(42) + run(77) - 5;
    }
}.start, 42 };

pub const case_2715 = .{ struct {
    const Info = extern struct { data: [*]u8, flags: i32, size: usize };
    fn read(p: ?*const Info) usize {
        const info = p orelse return 3;
        return info.size;
    }
    fn mutate(p: ?*Info) usize {
        return (p orelse return 0).size;
    }
    const Other = extern struct { data: [*]u8, flags: i32, size: usize };
    var buf: [39]u8 = undefined;
    pub fn start() usize {
        return read(&.{ .data = &buf, .flags = 0, .size = 39 }) + read(null);
    }
}.start, 42 };

pub const case_2716 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            data: *const Data,
            const Data = struct {
                item: T,
            };
            fn read(x: T) T {
                const box: @This() = .{ .data = &.{ .item = x } };
                return box.data.item;
            }
        };
    }
    pub fn start() u8 {
        if (@sizeOf(Box(u8)) != @sizeOf(usize)) return 1;
        if (Box(u16).read(513) != 513) return 2;
        return Box(u8).read(42);
    }
}.start, 42 };

pub const case_2717 = .{ struct {
    fn put(out: *u64, values: [4]u64) void {
        const n = values[2];
        out.* = n + 1;
    }
    fn check(values: [4]u64) bool {
        var word: @TypeOf(values[0]) = undefined;
        put(&word, values);
        return word == 42;
    }
    pub fn start() u8 {
        return @intFromBool(check(.{ 1, 2, 42, 4 }));
    }
}.start, 0 };

pub const case_2718 = .{ struct {
    const U = union(enum) { a: u8, b: *U };
    fn empty(comptime T: type) []T {
        return &[_]T{};
    }
    pub fn start() usize {
        return empty(U).len;
    }
}.start, 0 };

pub const case_2719 = .{ struct {
    fn Tag(comptime T: type) type {
        return @typeInfo(T).@"union".tag_type.?;
    }
    fn Impl(comptime T: type) type {
        return struct {
            const tag: Tag(T) = if (@hasField(T, "custom")) T.custom else T.unknown;
            fn read(v: T) u8 {
                switch (v) {
                    tag => |n| return n,
                    else => return 1,
                }
            }
        };
    }
    const A = union(enum) { ok, custom: u8 };
    const B = union(enum) { unknown: u8, ok };
    pub fn start() u8 {
        return Impl(A).read(.{ .custom = 12 }) + Impl(B).read(.{ .unknown = 30 });
    }
}.start, 42 };

pub const case_2720 = .{ struct {
    fn add(comptime T: type, x: T) T {
        return identity(x) + 1.0;
    }
    fn identity(x: anytype) @TypeOf(x) {
        return x;
    }
    fn bits(comptime x: f32) u32 {
        return @bitCast(x);
    }
    fn width(comptime T: type) u8 {
        return @bitSizeOf(T);
    }
    pub fn start() u8 {
        if (add(f32, 16777216.0) != 16777216.0) return 1;
        if (add(f64, 16777216.0) != 16777217.0) return 2;
        if (bits(0.0) != 0 or bits(-0.0) != 0x80000000) return 3;
        return width(f32) + width(f64);
    }
}.start, 96 };

pub const case_2721 = .{ struct {
    fn Repr(comptime Float: type) type {
        const bits = if (Float == f32) 23 else 52;
        return packed struct {
            pub const Normalized = struct {
                fraction: Fraction,
                exponent: Normalized.Exponent,
                pub const Fraction = @Int(.unsigned, bits);
                pub const Exponent = @Int(.signed, 1 + bits);
            };
        };
    }
    fn width(comptime Float: type) u32 {
        const R = Repr(Float);
        return @bitSizeOf(R.Normalized.Fraction);
    }
    pub fn start() u32 {
        return width(f32) + width(f64);
    }
}.start, 75 };

pub const case_2722 = .{ struct {
    const U = union(enum) { pair: struct { x: u32, y: u32 }, small: u8, empty };
    fn decode(u: U) u32 {
        switch (u) {
            .small => |*p| return 100 + @as(u32, p.*),
            .empty => return 7,
            .pair => |v| return v.x - v.y,
        }
    }
    const Table = struct { call: *const fn (U) u32 };
    pub fn start() u32 {
        const t = Table{ .call = decode };
        return t.call(.{ .pair = .{ .x = 501, .y = 23 } });
    }
}.start, 478 };

pub const case_2723 = .{ struct {
    const E = enum(u8) { a = 2, b = 17, c = 255 };
    fn check(x: u8) u8 {
        const v: E = @fromBackingInt(x);
        return if (@backingInt(v) == x) 42 else 1;
    }
    pub fn start() u8 {
        return check(2);
    }
}.start, 42 };

pub const case_2724 = .{ struct {
    const text = "?a:bcd:ef:";
    fn Names(comptime T: type) type {
        return struct {
            text: []const T,
            index: usize,
            fn take(self: *@This()) ?[]const T {
                if (self.index == self.text.len) return null;
                const begin = self.index;
                while (self.text[self.index] != ':') self.index += 1;
                self.index += 1;
                return self.text[begin .. self.index - 1];
            }
        };
    }
    fn names(comptime T: type) Names(T) {
        return .{ .text = text, .index = 1 };
    }
    fn answer() u8 {
        return 42;
    }
    pub fn start() u8 {
        comptime {
            var it = names(u8);
            var labels: []const []const u8 = &.{};
            while (it.take()) |name| {
                labels = labels ++ @as([]const []const u8, &.{name});
            }
            if (it.index != text.len) unreachable;
            const T = @Struct(.auto, null, labels, &@splat(usize), &@splat(.{}));
            const fields = @typeInfo(T).@"struct".field_names;
            if (fields.len != 3 or fields[0].len != 1 or fields[1].len != 3 or fields[2].len != 2) unreachable;
            if (fields[0][0] != 'a' or fields[1][0] != 'b' or fields[1][1] != 'c' or fields[1][2] != 'd') unreachable;
            if (fields[2][0] != 'e' or fields[2][1] != 'f') unreachable;
        }
        return answer();
    }
}.start, 42 };

pub const case_2725 = .{ struct {
    fn size(comptime seen: []const type) u8 {
        comptime {
            var total: u8 = 0;
            const all = seen ++ &[_]type{u32};
            for (all) |T| total += @sizeOf(T);
            return total;
        }
    }
    pub fn start() u8 {
        return comptime size(&.{ u16, u64 });
    }
}.start, 14 };

pub const case_2726 = .{ struct {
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
        return @intCast(args[0].b);
    }
}.start, 42 };

pub const case_2727 = .{ struct {
    const Reader = struct {
        const State = enum(u8) { empty, ready = 42 };
        fn update(ptr: *State) void {
            if (ptr.* == .empty) ptr.* = .ready;
        }
    };
    pub fn start() u8 {
        var state: Reader.State = .empty;
        Reader.update(&state);
        return @backingInt(state);
    }
}.start, 42 };

pub const case_2728 = .{ struct {
    fn Tag(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .@"union" => |info| info.tag_type orelse unreachable,
            .@"enum" => |info| info.tag_type,
            else => unreachable,
        };
    }
    pub fn start() u8 {
        const S = struct {
            const U = union(enum(u8)) { off = 9, on: u8 = 33 };
            const Other = union(enum(u8)) { off = 9, on: u8 = 33 };
            fn off() U {
                return .off;
            }
            fn on() U {
                return .{ .on = 7 };
            }
            const E = Tag(U);
            fn read() u8 {
                var x: E = off();
                _ = &x;
                var y: E = on();
                _ = &y;
                return @backingInt(x) + @backingInt(y);
            }
        };
        return S.read();
    }
}.start, 42 };

pub const case_2729 = .{ struct {
    const R = struct { saved: []u8, address: usize, ptr: [*]const u8 };
    fn gather(r: *R, out: [][]u8, parts: []const []u8) void {
        for (parts, 0..) |buf, i| out[i] = buf;
        out[parts.len] = r.saved[1..];
        r.ptr = parts[0].ptr;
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

pub const case_2730 = .{ struct {
    const Text = Outer.Buffer(2);
    pub fn start() u8 {
        return Text.measure("hello");
    }
    const Outer = struct {
        fn Buffer(comptime extra: u8) type {
            return struct {
                fn measure(input: []const u8) u8 {
                    return Codec.size(input.len) + extra;
                }
            };
        }
        const Codec = struct {
            fn size(n: usize) u8 {
                return @as(u8, @intCast(n)) * 2;
            }
        };
    };
}.start, 12 };

pub const case_2731 = .{ struct {
    fn length(args: anytype) usize {
        return if (args[0] == -1.25) 4 else 5;
    }
    inline fn build(args: anytype) [length(args)]u8 {
        return @splat(3);
    }
    pub fn start() usize {
        return build(.{-1.25}).len * 10 + build(.{1.25}).len;
    }
}.start, 45 };

pub const case_2732 = .{ struct {
    const View = struct { bytes: []u8 };
    const Writer = struct {
        view: View,
        fn init(buf: []u8, offset: usize) Writer {
            return .{ .view = .{ .bytes = buf[offset..] } };
        }
    };
    const Stream = struct { buf: [4]u8, writer: Writer };
    var stream: Stream = .{ .buf = undefined, .writer = .init(&stream.buf, 1) };
    pub fn start() u8 {
        stream.writer.view.bytes[1] = 39;
        return stream.buf[2] + @as(u8, @intCast(stream.writer.view.bytes.len));
    }
}.start, 42 };

pub const case_2733 = .{ struct {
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
    };
    const Out = map: {
        const info = @typeInfo(Input).@"union";
        var types: [info.field_names.len]type = undefined;
        for (info.field_types, &types) |F, *ty| ty.* = F.Output;
        break :map @Union(.auto, info.tag_type.?, info.field_names, &types, &@splat(.{}));
    };
    fn make(failed: bool) !Out {
        if (failed) return .{ .pair = .{ error.Full, 7 } };
        return .{ .pair = .{ null, 35 } };
    }
    pub fn start() u8 {
        const a = make(true) catch return 1;
        const b = make(false) catch return 2;
        if (a.pair.@"0".? != error.Full) return 3;
        if (b.pair.@"0" != null) return 4;
        return @intCast(a.pair.@"1" + b.pair.@"1");
    }
}.start, 42 };

pub const case_2734 = .{ struct {
    const E = enum(u32) { a = 2, b = 10 };
    fn pick(x: ?u8) error{Bad}!u8 {
        const value = outer: {
            if (x) |v| inner: {
                if (v == 1) break :inner;
                const n = v + 1;
                if (n == 3) break :inner;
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

pub const case_2735 = .{ struct {
    const Row = struct { label: []u8 };
    fn wrap(comptime n: usize, bytes: []u8) [n]Row {
        return .{.{ .label = bytes }};
    }
    pub fn start() u8 {
        var buf = [_]u8{ 3, 9 };
        const rows = wrap(1, &buf);
        rows[0].label[1] = 42;
        return buf[1];
    }
}.start, 42 };

pub const case_2736 = .{ struct {
    const Pair = struct { a: u8, b: u8 };
    const State = struct { pair: Pair, tag: u8 };
    pub fn probe() u8 {
        var state = State{ .pair = .{ .a = 3, .b = 5 }, .tag = 8 };
        state = out: {
            break :out .{ .pair = .{ .a = 7, .b = 2 }, .tag = 4 };
        };
        return state.pair.a * 10 + state.pair.b + state.tag;
    }
}.probe, 76 };

pub const case_2737 = .{ struct {
    fn bump(n: *u8) void {
        n.* += 3;
    }
    fn zero(n: *u8) u0 {
        n.* *= 5;
        return 0;
    }
    pub fn start() u8 {
        const U = union(enum) { byte: u8, done, number: u0 };
        var n: u8 = 2;
        const a = U{ .done = bump(&n) };
        const b = U{ .number = zero(&n) };
        const c = U{ .done = {
            bump(&n);
        } };
        if (a != .done or b != .number or c != .done) return 0;
        return n;
    }
}.start, 28 };

pub const case_2738 = .{ struct {
    const Set = error{ Mid, Zed };
    fn flag(n: u32) Set!bool {
        if (n == 1) return error.Mid;
        if (n == 2) return error.Zed;
        return n == 0;
    }
    fn number(n: u32) Set!u32 {
        if (n == 1) return error.Mid;
        if (n == 2) return error.Zed;
        return n + 40;
    }
    fn code(e: Set) u32 {
        return if (e == error.Mid) 1 else 2;
    }
    fn invert(x: bool) bool {
        return !x;
    }
    fn condition(n: u32) u32 {
        if (flag(n) catch |e| switch (e) {
            error.Mid => true,
            else => |x| x == error.Mid,
        }) return 5;
        return 6;
    }
    fn argument(n: u32) u32 {
        return if (invert(flag(n) catch |e| switch (e) {
            error.Mid => false,
            error.Zed => true,
        })) 7 else 8;
    }
    fn optional(n: u32) u32 {
        var k: u32 = 1;
        const x: ?u32 = number(n) catch |e| blk: {
            k += code(e);
            if (e == error.Zed) break :blk null;
            break :blk code(e) + 20;
        };
        return (x orelse 9) * 10 + k;
    }
    fn typed(n: u32) u32 {
        const x: u32 = number(n) catch |e| code(e);
        const y: ?u32 = number(n + 1) catch |e| code(e);
        return x * 100 + (y orelse 9);
    }
    pub fn conditionOk() u32 {
        return condition(0);
    }
    pub fn conditionTrue() u32 {
        return condition(1);
    }
    pub fn conditionFalse() u32 {
        return condition(2);
    }
    pub fn argumentFalse() u32 {
        return argument(1);
    }
    pub fn argumentTrue() u32 {
        return argument(2);
    }
    pub fn optionalOk() u32 {
        return optional(0);
    }
    pub fn optionalValue() u32 {
        return optional(1);
    }
    pub fn optionalNull() u32 {
        return optional(2);
    }
    pub fn typedOk() u32 {
        return typed(0);
    }
    pub fn typedErrors() u32 {
        return typed(1);
    }
}.conditionTrue, 5 };

pub const case_2739 = .{ struct {
    const Mode = enum { skip, pos, stream, fail };
    fn choose(mode: Mode, n: u64) error{ Skip, Fail }!u64 {
        var len: u64 = 9;
        var off: i64 = undefined;
        const ptr: ?*i64 = switch (mode) {
            .skip => return error.Skip,
            .pos => p: {
                len = @min(len, n);
                off = @intCast(n);
                break :p &off;
            },
            .stream => null,
            .fail => return error.Fail,
        };
        if (ptr) |p| return @as(u64, @intCast(p.*)) + len;
        return len;
    }
    pub fn start() u32 {
        return @intCast(choose(.stream, 7) catch 3);
    }
}.start, 9 };

pub const case_2740 = .{ struct {
    var events: u32 = 0;
    fn mark(id: u32) void {
        events = events * 10 + id;
    }
    fn finish(n: u8) error{Bad}!u8 {
        mark(6);
        if (n == 2) return error.Bad;
        return 9;
    }
    fn work(path: u8) error{Bad}!u8 {
        defer mark(5);
        errdefer mark(4);
        var n = path;
        while (true) {
            switch (n) {
                0 => {
                    mark(2);
                    break;
                },
                1 => {
                    mark(1);
                    n -= 1;
                    continue;
                },
                else => {
                    switch (n) {
                        2 => {
                            mark(7);
                            return finish(n);
                        },
                        4 => return error.Bad,
                        else => return finish(n),
                    }
                },
            }
        }
        mark(3);
        return 7;
    }
    pub fn start() u8 {
        const n = work(3) catch 8;
        if (events != 65) return 0;
        return n;
    }
}.start, 9 };

pub const case_2741 = .{ struct {
    const Task = struct { cb: u32, set: u32 = 0, result: ?u32 = null };
    const Holder = struct { items: []?Task };
    const Outer = struct {
        slots: Holder,
        fn put(self: *Outer, i: usize, t: Task) void {
            self.slots.items[i] = t;
        }
        fn clear(self: *Outer, i: usize) void {
            self.slots.items[i] = null;
        }
        fn copy(self: *Outer, a: usize, b: usize) void {
            self.slots.items[a] = self.slots.items[b];
        }
    };
    pub fn start() u8 {
        var mem: [3]?Task = .{ null, null, null };
        var o: Outer = .{ .slots = .{ .items = &mem } };
        o.put(1, .{ .cb = 20, .result = 5 });
        o.put(2, .{ .cb = 9 });
        o.copy(0, 1);
        o.clear(1);
        o.slots.items[2] = .{ .cb = 8, .set = 9 };
        if (mem[1] != null) return 1;
        const a = mem[0] orelse return 2;
        const b = mem[2] orelse return 3;
        if (b.result != null) return 4;
        return @intCast(a.cb + (a.result orelse 0) + b.cb + b.set);
    }
}.start, 42 };

pub const case_2742 = .{ struct {
    fn read(args: anytype) u8 {
        if (@TypeOf(args[0]) != [*c]u8 or @TypeOf(args[1]) != [*]const u8) return 1;
        if (args[0] == null) return 2;
        return args[0][0] + args[1][1];
    }
    fn forward(comptime fmt: []const u8, args: anytype) u8 {
        return read(args) + fmt[0];
    }
    fn pair(a: [*c]u8, b: [*]const u8) u8 {
        return forward("!", .{ a, b });
    }
    pub fn start() u8 {
        var left = [_]u8{ 7, 11 };
        var right = [_]u8{ 13, 2 };
        return pair(&left, &right);
    }
}.start, 42 };

pub const case_2743 = .{ struct {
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
        run(3, 9) catch return 818;
        return count;
    }
}.start, 1134 };

pub const case_2744 = .{ struct {
    pub fn start() u8 {
        const Half = @Vector(8, u8);
        const Full = @Vector(16, u8);
        const S = struct {
            fn read(parts: [2]Half) u8 {
                return parts[0][7] - parts[1][0];
            }
            fn split(v: Full) u8 {
                return read(@bitCast(v));
            }
        };
        var v: Full = @splat(1);
        v[7] = 55;
        v[8] = 13;
        return S.split(v);
    }
}.start, 42 };

pub const case_2745 = .{ struct {
    const Dep = struct { n: usize };
    const Row = struct { value: *Dep, flag: ?u8 };
    fn put(rows: []Row, deps: []Dep) void {
        for (deps, 0..) |*dep, i| {
            rows[i] = .{ .value = dep, .flag = 7 };
        }
    }
    pub fn start() usize {
        var rows: [2]Row = undefined;
        var deps = [_]Dep{ .{ .n = 11 }, .{ .n = 35 } };
        put(&rows, &deps);
        return rows[1].value.n + (rows[0].flag orelse 0);
    }
}.start, 42 };

pub const case_2746 = .{ struct {
    fn add(comptime T: type, a: []const T, b: []const T) T {
        return a[0] + b[1];
    }
    fn inner(comptime T: type, a: T, b: T) u32 {
        if (@TypeOf(a) != T or @TypeOf(b) != T) return 0;
        switch (@typeInfo(@TypeOf(b))) {
            .array => |info| return add(info.child, &a, &b),
            else => return a[0] + b[1],
        }
    }
    inline fn pair(a: anytype, b: anytype) u32 {
        const T = @TypeOf(a, b);
        return inner(T, a, b);
    }
    pub fn start() u32 {
        var b: [2:0]u32 = .{ 3, 40 };
        _ = &b;
        const S = struct { u32, u32 };
        if (pair(S{ 5, 7 }, S{ 9, 8 }) != 13) return 1;
        if (pair(b, [2]u32{ 5, 9 }) != 12) return 2;
        return pair([2:0]u32{ 2, 7 }, b);
    }
}.start, 42 };

pub const case_2747 = .{ struct {
    fn pair(x: usize, y: u32) u8 {
        const a = [2]u8{ @truncate(y), @intCast(x) };
        return a[1] -% a[0];
    }
    pub fn main() u8 {
        return pair(255, 263);
    }
}.main, 248 };

pub const case_2748 = .{ struct {
    fn Make(comptime T: type) type {
        return struct {
            const R = struct {
                x: T,
                comptime {
                    if (@sizeOf(T) == 2) @compileError("check");
                }
            };
            comptime {
                if (@sizeOf(R) > 4) @compileError("outer");
            }
        };
    }
    pub fn start() u8 {
        return @sizeOf(Make(u8)) + @sizeOf(Make(u32));
    }
}.start, 0 };

pub const case_2749 = .{ struct {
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
        const p = slot(*?*const [2:0]u8, true) catch return 1;
        const q = slot(*?*const [2:0]u8, false) catch return 2;
        p.* = "A*";
        q.* = p.*;
        p.* = null;
        if (q.* == null) return 3;
        q.* = p.*;
        if (q.* != null) return 4;
        return 42;
    }
}.start, 42 };

pub const case_2750 = .{ struct {
    pub fn start() u8 {
        return write(1);
    }
    fn write(i: usize) u8 {
        var v = @Vector(3, u8){ 3, 5, 7 };
        v[1] = 9;
        return v[1] + @as(u8, @intCast(i));
    }
}.start, 10 };

pub const case_2751 = .{ struct {
    const A = struct {
        const bits: usize = 17;
    };
    const B = struct {
        const bits = 65;
    };
    const C = struct {
        const bits = 24;
    };
    fn bytes(comptime T: type) [@divCeil(T.bits, 8)]u8 {
        const buf: [@divCeil(T.bits, 8)]u8 = @splat(7);
        return buf;
    }
    pub fn start() u32 {
        const a = bytes(A);
        const b = bytes(B);
        const c = bytes(C);
        if (a.len != 3 or b.len != 9 or c.len != 3) return 1;
        return b[8];
    }
}.start, 7 };

pub const case_2752 = .{ struct {
    const U = union { a: u8, b: u8 };
    fn replace(u: *U, n: u8) void {
        u.* = U{ .b = n };
    }
    fn update(u: *U) void {
        u.b = 35;
    }
    fn stale(u: *U) void {
        u.a = 23;
    }
    fn read(u: *const U) u8 {
        return u.b;
    }
    pub fn start() u8 {
        var u: U = .{ .a = 7 };
        const old = u;
        replace(&u, 11);
        update(&u);
        return old.a + read(&u);
    }
}.start, 42 };

pub const case_2753 = .{ struct {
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
}.nothingReturns, 1 };

pub const case_2754 = .{ struct {
    pub fn start() u8 {
        comptime {
            const u: union(enum) { a, b } = .b;
            for (0..2) |_| _ = switch (u) {
                .b => |_, tag| tag,
                else => unreachable,
            };
            const e: enum { a, b } = .a;
            for (0..2) |_| _ = next: switch (e) {
                .a => continue :next .b,
                else => 33,
            };
            const x: anyerror!void = error.Bad;
            for (0..2) |_| _ = x catch |err| switch (err) {
                error.Other => unreachable,
                error.Bad => {},
                else => unreachable,
            };
        }
        return 5;
    }
}.start, 5 };

pub const case_2755 = .{ struct {
    fn check(comptime T: type, input: anyerror!T, comptime scale: T, expected: T) !void {
        if (expected == 0) return error.Zero;
        const x = try input;
        if (x * scale != expected) return error.Wrong;
    }
    fn read(ok: bool) anyerror!i64 {
        if (!ok) return error.Bad;
        return -9;
    }
    pub fn start() u8 {
        check(i8, -7, -3, 21) catch return 1;
        check(i64, 4294967296, -2, -8589934592) catch return 2;
        check(i64, read(true), -3, 27) catch return 3;
        check(i64, read(false), -3, 27) catch |err| return if (err == error.Bad) 42 else 4;
        return 5;
    }
}.start, 42 };

pub const case_2756 = .{ struct {
    const Mode = enum { strict, loose };
    fn size(x: u21) !u3 {
        if (x < 128) return 1;
        if (x < 256) return 2;
        return error.Large;
    }
    fn put(x: u21, out: []u8, comptime mode: Mode) !u3 {
        const n = try size(x);
        switch (n) {
            1 => out[0] = @intCast(x),
            2...3 => {
                if (mode == .strict and x == 200) return error.Reserved;
                out[0] = 1;
                out[1] = @intCast(x);
            },
            else => unreachable,
        }
        return n;
    }
    fn write(x: u21, b: []u8) error{Large}!u3 {
        return put(x, b, .loose);
    }
    fn check(x: u21) u8 {
        var out = [_]u8{ 0, 0 };
        const n = write(x, &out) catch |e| {
            if (e == error.Large) return 3;
            return 4;
        };
        return out[n - 1];
    }
    pub fn main() u8 {
        if (check(256) != 3 or check(201) != 201 or check(42) != 42) unreachable;
        return check(200);
    }
}.main, 200 };

pub const case_2757 = .{ struct {
    fn f(x: i33) i64 {
        return x -% 1;
    }
    pub fn start() i64 {
        return f(-4294967296);
    }
}.start, 4294967295 };

pub const case_2758 = .{ struct {
    const P = packed struct { r: u8, g: u8 };
    const F = enum {
        rgb,
        gray,
        fn Pixel(comptime f: F) type {
            return switch (f) {
                .rgb => P,
                .gray => u8,
            };
        }
    };
    fn read(comptime f: F, opt: ?f.Pixel(), buf: []f.Pixel()) u8 {
        const p = opt orelse buf[0];
        return p.r;
    }
    pub fn probe() u8 {
        var buf: [1]P = .{.{ .r = 40, .g = 1 }};
        return read(.rgb, null, &buf) + read(.rgb, .{ .r = 2, .g = 4 }, &buf);
    }
}.probe, 42 };

pub const case_2759 = .{ struct {
    fn bump(p: *comptime_int) void {
        if (p.* == 2) p.* += 3;
    }
    fn relay(p: *comptime_int) void {
        bump(p);
    }
    pub fn answer() u8 {
        return run(true);
    }
    fn run(flag: bool) u8 {
        if (flag) {
            comptime var n = 2;
            comptime relay(&n);
            return n;
        }
        return 0;
    }
}.answer, 5 };

pub const case_2760 = .{ struct {
    const Kind = enum(u32) { small = 3, large = 300, _ };
    fn read(wide: bool) u8 {
        const kind: Kind, const size: u64 = if (wide) a: {
            const n: u64 = 0x100000001;
            break :a .{ Kind.large, n };
        } else b: {
            const n: u32 = 19;
            break :b .{ Kind.small, n };
        };
        if (kind == .large and size == 0x100000001) return 35;
        if (kind == .small and size == 19) return 7;
        return 0;
    }
    pub fn start() u8 {
        return read(false) + read(true);
    }
}.start, 42 };

pub const case_2761 = .{ struct {
    const U = union(enum) { paths: []const []const u8, n: u8 };
    fn get(fail: bool, paths: []const []const u8) error{Bad}![]const []const u8 {
        if (fail) return error.Bad;
        return paths;
    }
    inline fn read(choice: bool, fail: bool, paths: []const []const u8) error{Bad}!u8 {
        const mode: U = if (choice) .{ .n = 7 } else .{ .paths = try get(fail, paths) };
        return switch (mode) {
            .n => |n| n,
            .paths => |items| items[1][0],
        };
    }
    fn run(choice: bool, fail: bool) u8 {
        const paths = [_][]const u8{ "a", "!" };
        return read(choice, fail, &paths) catch 2;
    }
    pub fn start() u8 {
        return run(false, false) + run(true, true) + run(false, true);
    }
}.start, 42 };

pub const case_2762 = .{ struct {
    fn walk(value: anytype) u32 {
        const T = @TypeOf(value.*);
        switch (@typeInfo(T)) {
            .@"struct" => |info| {
                var n: u32 = 0;
                inline for (info.field_names, info.field_types) |name, F| {
                    if (F == u32) n += 1;
                    n += walk(&@field(value.*, name));
                }
                return n;
            },
            .optional => {
                if (value.*) |*p| return walk(p);
                return 5;
            },
            .int => return value.*,
            else => return 7,
        }
    }
    const Header = struct { bits: u8 };
    fn Map(comptime K: type) type {
        return struct { head: ?*Header = null, key: K, n: u32 };
    }
    pub fn start() u8 {
        var h: Header = .{ .bits = 3 };
        var m: Map(u8) = .{ .key = 4, .n = 10 };
        const a = walk(&m);
        m.head = &h;
        return @intCast(a + walk(&m));
    }
}.start, 42 };

pub const case_2763 = .{ struct {
    const Key = enum(u8) { a = 39, b = 6 };
    fn Table(comptime E: type) type {
        return struct {
            const Context = struct {
                tags: []const E,
                pub fn read(self: @This()) u8 {
                    return @backingInt(self.tags[0]);
                }
            };
            pub inline fn run() u8 {
                comptime {
                    const tags = [_]E{.a};
                    return down(20, Context{ .tags = &tags });
                }
            }
        };
    }
    fn down(n: u8, context: anytype) u8 {
        if (n == 0) return context.read();
        return 1 + down(n - 1, context);
    }
    fn count(comptime E: type) u8 {
        return Table(E).run();
    }
    pub fn start() u8 {
        return count(Key);
    }
}.start, 59 };

pub const case_2764 = .{ struct {
    fn Box(comptime Context: type, comptime skip: bool) type {
        return struct {
            const Selected = if (skip) void else Context;
            fn run(self: @This(), ctx: Context) u8 {
                return self.read(if (skip) {} else ctx);
            }
            fn read(self: @This(), ctx: Selected) u8 {
                return self.get(ctx, u8);
            }
            fn get(_: @This(), ctx: Selected, comptime I: type) I {
                if (skip) return 7;
                return ctx.x;
            }
        };
    }
    const C = struct { x: u8 };
    pub fn start() u8 {
        const a: Box(C, false) = .{};
        const b: Box(C, true) = .{};
        return a.run(.{ .x = 39 }) + b.run(.{ .x = 8 });
    }
}.start, 46 };

pub const case_2765 = .{ struct {
    const U = union(enum) { a: []const u8, b: []const u8 };
    const R = struct { prefix: []const u8 = "hello", x: U, y: ?U = null };
    fn change(b: []const u8) U {
        return .{ .a = b };
    }
    fn checked(b: []const u8) error{Bad}!U {
        if (b.len == 0) return error.Bad;
        return change(b);
    }
    fn pick(n: u8, a: R, b: R) error{Bad}!R {
        const bytes = a.x.a;
        const x, const y = if (n == 0) .{ a.x, b.y orelse a.y } else if (n == 1) .{ change(b.x.b), b.y } else .{ try checked(bytes), b.y };
        return .{ .x = x, .y = y };
    }
    pub fn start() u8 {
        const a = R{ .x = .{ .a = "*" }, .y = .{ .a = "Y" } };
        const b = R{ .x = .{ .b = "B" } };
        const p = pick(0, a, b) catch return 1;
        if (p.x.a[0] != '*' or p.y.?.a[0] != 'Y') return 2;
        const q = pick(1, a, b) catch return 3;
        if (q.x.a[0] != 'B' or q.y != null) return 4;
        const r = pick(2, a, b) catch return 5;
        _ = pick(2, .{ .x = .{ .a = "" } }, b) catch return r.x.a[0];
        return 6;
    }
}.start, 42 };

pub const case_2766 = .{ struct {
    const Box = @This();
    const Item = struct {
        n: u8,
        fn init(n: u8) error{Negative}!Item {
            if (n == 0) return error.Negative;
            return .{ .n = n };
        }
    };
    fn read(n: u8) u8 {
        var x: Box.Item = Box.Item.init(n) catch |err| {
            _ = @errorName(err);
            return 2;
        };
        x.n += 1;
        return x.n;
    }
    pub fn start() u8 {
        return read(0) + read(39);
    }
}.start, 42 };

pub const case_2767 = .{ struct {
    const Item = struct { choice: Choice };
    fn read(item: Item) u8 {
        if (item.choice != .small) return 0;
        return item.choice.small;
    }
    pub fn start() u8 {
        return read(Item{ .choice = .{ .small = 41 } });
    }
    const Choice = union(enum) { other: u8, small: u8 };
}.start, 41 };

pub const case_2768 = .{ struct {
    const Flags = packed struct(u16) { lo: u8, hi: u8 };
    const Entry = extern struct { n: u32 };
    const View = struct { items: [*]Entry, flags: ?[*]Flags, bytes: []u8 };
    fn inspect(x: anytype, comptime size: usize) void {
        const P = @typeInfo(@TypeOf(x)).pointer;
        if (P.size != .many or @sizeOf(P.child) != size) @compileError("wrong pointer type");
    }
    fn read(args: anytype) void {
        inspect(args[0].items, 4);
        if (args[0].flags) |f| inspect(f, 2);
    }
    fn get() error{Missing}!View {
        return error.Missing;
    }
    fn check(result: anytype) u8 {
        if (result) |v| read(.{v}) else |err| return if (err == error.Missing) 42 else 0;
        return 0;
    }
    pub fn start() u8 {
        return check(get());
    }
}.start, 42 };

pub const case_2769 = .{ struct {
    fn parse(input: []const u8) Piece {
        return Piece{ .kind = Piece.Kind.word, .text = input[1..3] };
    }
    pub fn start() u8 {
        const part = parse("abcd");
        if (part.text.len != 2) return 0;
        return part.text[0] + @backingInt(part.kind);
    }
    const Piece = struct {
        kind: Kind,
        text: []const u8,
        pub const Kind = enum { blank, word, end };
    };
}.start, 99 };

pub const case_2770 = .{ struct {
    fn score(comptime T: type) u32 {
        return if (@typeInfo(T).int.signedness == .signed) @bitSizeOf(T) else 0;
    }
    fn choose(comptime T: type) u32 {
        const info = @typeInfo(T);
        const Item = if (info.int.signedness == .unsigned) @Int(.signed, info.int.bits) else T;
        return score(Item);
    }
    pub fn start() u32 {
        return choose(u16) * 100 + choose(i8);
    }
}.start, 1608 };

pub const case_2771 = .{ struct {
    fn digit(c: u8) ?u8 {
        if (c > 9) return null;
        return c;
    }
    fn scale(x: i8) error{Large}!i8 {
        const pair = @mulWithOverflow(x, 10);
        if (pair[1] != 0) return error.Large;
        return pair[0];
    }
    fn fold(comptime T: type, bytes: []const u8, comptime neg: bool) error{ Bad, Large }!T {
        if (bytes.len == 0) return error.Bad;
        if (bytes[0] > 9) return error.Bad;
        const info = @typeInfo(T);
        const Wide = @Int(info.int.signedness, @max(8, info.int.bits));
        var x: Wide = 0;
        for (bytes) |c| {
            if (x != 0) {
                x = try scale(x);
            } else if (neg) {
                x = -@as(i8, @intCast(digit(c) orelse return error.Bad));
                continue;
            }
            const d: i8 = @intCast(digit(c) orelse return error.Bad);
            if (neg) x -= d;
            if (!neg) x += d;
        }
        return x;
    }
    pub fn start() u8 {
        const n = fold(i8, "", false) catch |e| {
            if (e == error.Bad) return 1;
            return 2;
        };
        return @bitCast(n);
    }
}.start, 1 };

pub const case_2772 = .{ struct {
    const Alias = c_long;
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

pub const case_2773 = .{ struct {
    const base = 12;
    fn local() u32 {
        const S = struct { a: u32 = base };
        _ = S{ .a = 1 };
        const r = S{};
        return r.a;
    }
    pub fn main() u32 {
        const r: extern struct { x: u8, y: u32 } = .{ .y = 7, .x = 3 };
        return local() + r.x + r.y + @sizeOf(struct { a: u32 });
    }
}.main, 26 };

pub const case_2774 = .{ struct {
    fn id(comptime T: type, x: T) u32 {
        return x + 1;
    }
    pub fn start() u32 {
        return id(u8, 3) + id(u16, 530) - 500 + id(u8, 9);
    }
}.start, 45 };

pub const case_2775 = .{ struct {
    const Header = extern struct { count: usize };
    fn entries(h: *Header) []usize {
        return @as([*]usize, @ptrCast(h))[1 .. 1 + h.count];
    }
    pub fn start() usize {
        var words = [_]usize{ 3, 11, 17, 25 };
        const h: *Header = @ptrFromInt(@intFromPtr(&words));
        const items = entries(h);
        items[2] += items[1];
        return words[3] + items.len;
    }
}.start, 45 };

pub const case_2776 = .{ struct {
    fn Table(comptime n: usize) type {
        const Item = @Int(.unsigned, 8);
        return struct {
            const size = n + 1;
            const items = make: {
                const values = [_]u16{ 11, 22, 33, 44 };
                var a: [size]Item = undefined;
                for (&a, values[0..size]) |*x, v| x.* = @truncate(v);
                break :make a;
            };
            fn get() usize {
                return items.len + items[items.len - 1];
            }
        };
    }
    pub fn start() usize {
        return Table(2).get();
    }
}.start, 36 };

pub const case_2777 = .{ struct {
    const Entry = extern struct { tag: u8 };
    const Iter = struct { current: ?*Entry };
    var item: Entry = .{ .tag = 42 };
    fn address() usize {
        return @intFromPtr(&item);
    }
    fn init() Iter {
        const addr = address();
        const found = search: {
            var i: usize = 0;
            while (i < 3) : (i += 1) {
                const ptr = @as(?*Entry, @ptrFromInt(addr));
                if (i == 1) break :search ptr;
            }
            return .{ .current = null };
        };
        return .{ .current = found };
    }
    pub fn start() u8 {
        const iter = init();
        const entry = iter.current orelse return 7;
        return entry.tag;
    }
}.start, 42 };

pub const case_2778 = .{ struct {
    fn attempt(p: *u8, fail: bool) error{Busy}!void {
        p.* += 1;
        if (fail) return error.Busy;
        p.* += 1;
    }
    fn ignore(p: *u8, fail: bool) void {
        defer p.* += 3;
        defer p.* *= 10;
        return attempt(p, fail) catch {};
    }
    fn finish(p: *u8) void {
        p.* += 2;
    }
    fn recover(p: *u8, fail: bool) error{Other}!void {
        errdefer p.* = 99;
        defer p.* *= 10;
        return attempt(p, fail) catch {
            defer finish(p);
            p.* *= 3;
        };
    }
    pub fn start() u8 {
        var a: u8 = 0;
        var b: u8 = 0;
        var c: u8 = 0;
        var d: u8 = 0;
        ignore(&a, false);
        ignore(&b, true);
        recover(&c, false) catch return 1;
        recover(&d, true) catch return 2;
        if (a != 23 or b != 13 or c != 20) return 0;
        return d;
    }
}.start, 50 };

pub const case_2779 = .{ struct {
    inline fn outer(comptime first: bool) comptime_int {
        if (first) {
            const S = struct {
                fn read(comptime text: []const u8) u8 {
                    return 2 + text.len;
                }
            };
            return comptime S.read("a");
        } else {
            const S = struct {
                fn read(comptime text: []const u8) u8 {
                    return 7 + text.len;
                }
            };
            return comptime S.read("a");
        }
    }
    pub fn start() u8 {
        return outer(true) + outer(false);
    }
}.start, 11 };

pub const case_2780 = .{ struct {
    fn view(rows: [][]const u8) [][]const u8 {
        if (rows.len == 0) return &.{};
        return rows[1..];
    }
    inline fn set(rows: [][]const u8, bytes: []const u8) void {
        view(rows)[0] = bytes;
    }
    fn put(rows: [][]const u8, bytes: []const u8) void {
        set(rows, bytes);
    }
    pub fn start() usize {
        var rows = [_][]const u8{ "x", "y" };
        put(&rows, "abc");
        return rows[1].len;
    }
}.start, 3 };

pub const case_2781 = .{ struct {
    const E = enum(i8) { a, b, c };
    const Tag = @typeInfo(E).@"enum".tag_type;
    fn decode(x: Tag) E {
        return @fromBackingInt(x);
    }
    pub fn start() u8 {
        if (decode(1) != .b) return 0;
        return @bitSizeOf(Tag);
    }
}.start, 8 };

pub const case_2782 = .{ struct {
    const cold = 0;
    noinline fn rank(comptime T: type, comptime a: T, comptime b: T) u8 {
        if (@inComptime()) return 100;
        return if (a[0] == b[1]) 1 else 3;
    }
    noinline fn forward(comptime T: type, comptime a: T) u8 {
        return rank(T, a, a);
    }
    pub fn start() u8 {
        return forward(@Vector(2, i1), .{ -1, 0 }) +
            forward(@Vector(2, i257), .{ -0x10000000000000000000000000000000000, 0 }) +
            rank(@Vector(2, i1), .{ -1, 0 }, .{ -1, 0 }) +
            rank(@Vector(2, bool), .{ true, false }, .{ true, false }) +
            rank(@Vector(2, i1), .{ -1, 0 }, .{ -1, 0 });
    }
}.start, 15 };

pub const case_2783 = .{ struct {
    var trace: u8 = 0;
    fn choose(x: bool) bool {
        trace = trace * 10 + 1;
        return x;
    }
    fn arg() u8 {
        trace = trace * 10 + 2;
        return 7;
    }
    fn add(x: u8) u8 {
        return trace + x;
    }
    fn apply(x: bool) u8 {
        return (if (choose(x)) &add else &sub)(arg());
    }
    pub fn start() u8 {
        if (apply(true) != 19) return 1;
        trace = 0;
        return apply(false);
    }
    fn sub(x: u8) u8 {
        return trace - x;
    }
}.start, 5 };

pub const case_2784 = .{ struct {
    fn read(items: anytype) u32 {
        if (items[0] != null) return 1;
        return items[1].?;
    }
    fn List(comptime T: type) type {
        return struct {
            items: []T,
            fn init(items: []T) @This() {
                return .{ .items = items };
            }
        };
    }
    pub fn start() u32 {
        var a = [_]?u32{ null, 42 };
        const list = List(?u32).init(&a);
        return read(list.items);
    }
}.start, 42 };

pub const case_2785 = .{ struct {
    const Node = struct { n: u8 };
    const View = struct { node: *Node, data: [2]u8 };
    fn get(p: *Node, ok: bool) error{Empty}!View {
        if (!ok) return error.Empty;
        return .{ .node = p, .data = .{ 1, 7 } };
    }
    fn check(result: anytype) u8 {
        if (result) |v| return read(.{v}) else |err| return if (err == error.Empty) 2 else 0;
    }
    pub fn start() u8 {
        var node: Node = .{ .n = 33 };
        return check(get(&node, true)) + check(get(&node, false));
    }
    fn read(args: anytype) u8 {
        return args[0].node.n + args[0].data[1];
    }
}.start, 42 };

pub const case_2786 = .{ struct {
    var saved: usize = 0;
    fn get(T: type, fail: bool) error{Missing}!T {
        var result: T = undefined;
        try fill(T, &result, fail);
        return result;
    }
    fn fill(T: type, out: *T, fail: bool) error{Missing}!void {
        if (fail) return error.Missing;
        out.* = @ptrFromInt(@intFromPtr(&saved));
    }
    pub fn start() u8 {
        const p = get(*const ?*const @Vector(5, u16), false) catch return 1;
        if (@intFromPtr(p) != @intFromPtr(&saved)) return 2;
        if (p.* != null) return 5;
        _ = get(*const ?*const @Vector(5, u16), true) catch |err| {
            if (err == error.Missing) return 42;
            return 3;
        };
        return 4;
    }
}.start, 42 };

pub const case_2787 = .{ struct {
    const Other = struct { x: u8 };
    const S = struct {
        x: u8,
        pub fn get(_: *const S) u8 {
            return 42;
        }
    };
    pub fn start() u8 {
        var s = S{ .x = 1 };
        return s.get();
    }
}.start, 42 };

pub const case_2788 = .{ struct {
    const Mode = enum { strict, loose };
    fn loose(b: u8) error{Bad}!u8 {
        if (b == 0) return error.Bad;
        return b;
    }
    fn strict(b: u8) error{ Bad, Reserved }!u8 {
        const x = try loose(b);
        if (x == 7) return error.Reserved;
        return x;
    }
    fn count(bytes: []const u8, comptime mode: Mode) !usize {
        const read = switch (mode) {
            .strict => strict,
            .loose => loose,
        };
        var n: usize = 0;
        var i: usize = 0;
        while (i < bytes.len) : (i += 1) {
            const x = try read(bytes[i]);
            if (x < 128) {
                n += 1;
            } else {
                n += 2;
            }
        }
        return n;
    }
    fn len(b: []const u8) error{Bad}!usize {
        return count(b, .loose);
    }
    fn check(b: []const u8) usize {
        const n = count(b, .strict) catch |e| {
            if (e == error.Bad) return 10;
            return 20;
        };
        return n;
    }
    pub fn main() u8 {
        if (check("\x00") != 10) unreachable;
        return @intCast(check("\x07"));
    }
}.main, 20 };

pub const case_2789 = .{ struct {
    fn read(n: u32) u8 {
        const p: *align(8) u16 = @ptrFromInt(n);
        if (@typeInfo(@TypeOf(p)).pointer.attrs.@"align" != 8) return 1;
        return @intCast(@intFromPtr(p));
    }
    pub fn start() u8 {
        return read(40);
    }
}.start, 40 };

pub const case_2790 = .{ struct {
    const Table = struct { n: u8 };
    var storage: Table align(16) = undefined;
    pub fn start() u8 {
        storage = .{ .n = 42 };
        if (@intFromPtr(&storage) % 16 != 0) return 1;
        return storage.n;
    }
}.start, 42 };

pub const case_2791 = .{ struct {
    fn G(comptime T: type) type {
        return union(enum) { a: T, b };
    }
    const N = struct {
        fn G(comptime T: type) type {
            return union(enum) { a: T, b };
        }
    };
    const A = G(u8);
    fn value(x: N.G(u8)) u8 {
        return switch (x) {
            .a => |n| n,
            .b => 1,
        };
    }
    fn view(p: *const N.G(u8)) u8 {
        return switch (p.*) {
            .a => |n| n,
            .b => 1,
        };
    }
    fn put(p: *N.G(u8), n: u8) void {
        p.* = .{ .a = n };
    }
    pub fn start() u8 {
        var x: N.G(u8) = .b;
        const p = &x;
        const before = view(p);
        put(p, 3);
        p.a += 1;
        return before * 100 + value(x) * 10 + view(&x) + value(.b) + view(&.{ .a = 6 }) + view(&.b);
    }
}.start, 152 };

pub const case_2792 = .{ struct {
    inline fn choose(T: type) []const u8 {
        return comptime switch (@typeInfo(T)) {
            .int => bytes: {
                if (@bitSizeOf(T) > 8) @compileError("too large");
                break :bytes "abc";
            },
            .bool => "DE",
            else => @compileError("unexpected type"),
        };
    }
    pub fn start() u8 {
        return choose(u4)[2] + choose(bool)[0];
    }
}.start, 167 };

pub const case_2793 = .{ struct {
    const Row = struct { v: u8 };
    fn get(i: u8) Row {
        return .{ .v = i };
    }
    fn list() []const Row {
        return &.{ comptime get(17), comptime get(42) };
    }
    fn other() []const Row {
        const all: [2]Row = .{ comptime get(1), comptime get(2) };
        return all[1..];
    }
    pub fn start() u8 {
        const rows = list();
        const tail = other();
        if (list()[0].v != 17 or tail.len != 1 or tail[0].v != 2) return 0;
        if (rows.len != 2 or rows[0].v != 17) return 0;
        return rows[1].v;
    }
}.start, 42 };

pub const case_2794 = .{ struct {
    const Index = enum(u32) { first = 0, last = 12 };
    fn leaf(n: u8) !?Index {
        if (n == 0) return error.Z;
        if (n == 1) return error.A;
        if (n == 2) return null;
        return .last;
    }
    fn a(n: u8) !?Index {
        return try leaf(n) orelse try leaf(n);
    }
    fn b(n: u8) !?Index {
        return try a(n) orelse try a(n);
    }
    fn c(n: u8) !?Index {
        return try b(n) orelse try b(n);
    }
    fn d(n: u8) !?Index {
        return try c(n) orelse try c(n);
    }
    fn e(n: u8) !?Index {
        return try d(n) orelse try d(n);
    }
    fn f(n: u8) !?Index {
        return try e(n) orelse try e(n);
    }
    fn g(n: u8) !?Index {
        return try f(n) orelse try f(n);
    }
    fn h(n: u8) !?Index {
        return try g(n) orelse try g(n);
    }
    fn i(n: u8) !?Index {
        return try h(n) orelse try h(n);
    }
    fn j(n: u8) !?Index {
        return try i(n) orelse try i(n);
    }
    fn read(n: u8) error{ A, Z }!?Index {
        return try a(n);
    }
    fn check(n: u8) u32 {
        const v = read(n) catch |err| switch (err) {
            error.A => return 7,
            error.Z => return 3,
        };
        return @backingInt(v orelse return 17);
    }
    pub fn start() u32 {
        return check(0) * 2 + check(1) + check(2) + check(3);
    }
}.start, 42 };

pub const case_2795 = .{ struct {
    const Value = struct { n: u32 };
    fn Map(comptime V: type) type {
        return struct {
            const Header = struct { values: [*]const V, cap: u32 };
            pub fn size() u8 {
                return @sizeOf(Header);
            }
        };
    }
    pub fn start() u8 {
        return Map(?Value).size();
    }
}.start, 16 };

pub const case_2796 = .{ struct {
    fn alloc(buf: []u8, offset: usize) ?[*]u8 {
        if (offset > buf.len) return null;
        return buf.ptr + offset;
    }
    fn remap(cb: *const fn ([]u8, usize) ?[*]u8, buf: []u8, n: usize) ?[*]u8 {
        return cb(buf, n);
    }
    pub fn start() u8 {
        var buf = [_]u8{ 3, 19, 37 };
        buf[2] = 42;
        if (remap(alloc, &buf, 4) != null) return 1;
        if (remap(alloc, &.{}, 0) == null) return 5;
        const end = remap(alloc, buf[3..], 0) orelse return 2;
        const p = remap(alloc, &buf, 1) orelse return 3;
        if (p + 2 != end) return 4;
        return p[1];
    }
}.start, 42 };

pub const case_2797 = .{ struct {
    const State = struct {
        marker: u32,
        bits: Bits,
        const Bits = packed struct(u32) { flag: bool, count: u31 };
        const Other = packed struct(u32) { flag: bool, count: u31 };
    };
    const Context = struct { state: *State };
    fn read(comptime T: type, p: *align(@alignOf(u32)) const T) u32 {
        return p.count;
    }
    pub fn start() u32 {
        var state: State = .{ .marker = 7, .bits = .{ .flag = true, .count = 42 } };
        return sample(.{ .state = &state });
    }
    fn sample(ctx: Context) u32 {
        return read(State.Bits, &ctx.state.bits);
    }
}.start, 42 };

pub const case_2798 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            const Self = @This();
            n: T,
            pub const first: Self = .make(42);
            pub fn make(comptime n: T) Self {
                return .{ .n = n };
            }
        };
    }
    pub fn start() u8 {
        const box = Box(u8).first;
        return box.n;
    }
}.start, 42 };

pub const case_2799 = .{ struct {
    fn pick(comptime n: u8, comptime b: u8) u8 {
        return switch (n) {
            1 => switch (comptime b + 1) {
                3 => 42,
                else => 1,
            },
            else => 0,
        };
    }
    pub fn start() u8 {
        return pick(1, 2);
    }
}.start, 42 };

pub const case_2800 = .{ struct {
    fn Box(comptime n: usize) type {
        return struct {
            const Outer = @This();
            pub const width: usize = n;
            pub const Child = struct {
                const width = 1;
                pub fn size() u8 {
                    var bytes: [Outer.width]u8 = undefined;
                    bytes[0] = 2;
                    return @intCast(bytes.len + bytes[0]);
                }
            };
        };
    }
    const B = Box(40);
    pub fn start() u8 {
        return B.Child.size();
    }
}.start, 42 };

pub const case_2801 = .{ struct {
    const T = u32;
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

pub const case_2802 = .{ struct {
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
        const b = bind(x, .second);
        return b.get();
    }
}.start, 42 };

pub const case_2803 = .{ struct {
    fn check(ptr: anytype, expected: []const u8) u8 {
        switch (@typeInfo(@TypeOf(ptr))) {
            .pointer => |info| {
                const actual = @typeName(info.child) ++ "@";
                if (expected.len != actual.len) return 1;
                for (expected, 0..) |b, i| if (actual[i] != b) return 2;
                return 0;
            },
            else => unreachable,
        }
    }
    pub fn start() u8 {
        const value: [3]u8 = undefined;
        return check(&value, "[3]u8@");
    }
}.start, 0 };

pub const case_2804 = .{ struct {
    fn Alpha(comptime T: type) type {
        return packed struct { a: T };
    }
    const A = Alpha(u8);
    const F = enum {
        alpha,
        gray,
        fn Pixel(f: F) type {
            return switch (f) {
                .alpha => A,
                .gray => u8,
            };
        }
    };
    fn Box(comptime T: type) type {
        return struct {
            data: []T,
            fn run(buf: []T) u8 {
                return buf[0].a;
            }
        };
    }
    fn read(comptime f: F, buf: []f.Pixel()) u8 {
        return Box(A).run(buf);
    }
    pub fn probe() u8 {
        const f: F = .alpha;
        const T = f.Pixel();
        var buf: [1]T = undefined;
        buf[0] = .{ .a = 42 };
        return read(f, &buf);
    }
}.probe, 42 };

pub const case_2805 = .{ struct {
    fn read(comptime a: anytype, index: usize) u128 {
        var s: []const @typeInfo(@TypeOf(a)).array.child = undefined;
        s = &a;
        inline for (&a, 0..) |*ptr, i| {
            if (&(s.ptr + i)[0] != ptr or s[i] != ptr.*) return 0;
        }
        return s.ptr[index];
    }
    pub fn start() u8 {
        if (read([2]u128{ 5, 0xfedcba98765432100000000000000005 }, 1) != 0xfedcba98765432100000000000000005) return 1;
        return 42;
    }
}.start, 42 };

pub const case_2806 = .{ struct {
    fn choose(n: u8, x: u8) u8 {
        var value: u8 = 0;
        switch (n) {
            1 => value = 3,
            2 => switch (x) {
                0 => return 19,
                1 => value = 7,
                else => value = 13,
            },
            else => {
                if (n == 0) return 11 else return 17;
            },
        }
        return value + 2;
    }
    pub fn start() u8 {
        if (choose(0, 0) != 11 or choose(1, 0) != 5) return 1;
        if (choose(2, 1) != 9 or choose(3, 0) != 17) return 2;
        if (choose(2, 0) != 19 or choose(2, 2) != 15) return 3;
        return 42;
    }
}.start, 42 };

pub const case_2807 = .{ struct {
    const Tag = enum { a, b, c };
    fn run(t: Tag) u32 {
        var count: u32 = 0;
        while (count < 1) {
            count += 1;
            sw: switch (t) {
                .a => continue :sw .b,
                .b => {
                    count += 3;
                },
                .c => {},
            }
        }
        return count;
    }
    pub fn start() u32 {
        return run(.a) * 10 + run(.c);
    }
}.start, 41 };

pub const case_2808 = .{ struct {
    const Other = 3;
    const E = enum(u8) { a = 9, b, c = 30 };
    const Alias = E;
    fn pick() u8 {
        const Local = Alias;
        const n: Local = E.b;
        return if (n == Alias.b) @backingInt(n) else 0;
    }
    pub fn start() u8 {
        return pick();
    }
}.start, 10 };

pub const case_2809 = .{ struct {
    const Outer = struct {
        const Code = enum(u16) {
            other = 0,
            _,
            fn matches(c: Code) bool {
                return switch (@backingInt(c)) {
                    @backingInt(Range.first)...@backingInt(Range.last) => true,
                    else => false,
                };
            }
        };
        const Range = struct {
            const first: Code = @fromBackingInt(@intCast(300));
            const last: Code = @fromBackingInt(@intCast(304));
        };
    };
    pub fn start() u8 {
        if (!Outer.Code.matches(@fromBackingInt(300))) return 1;
        if (!Outer.Code.matches(@fromBackingInt(304))) return 2;
        if (Outer.Code.matches(@fromBackingInt(305))) return 3;
        return 42;
    }
}.start, 42 };

pub const case_2810 = .{ struct {
    const View = struct { bytes: []const u8 };
    const Input = struct { choice: union(enum) { view: View, text: []const u8 } };
    fn select(input: Input) View {
        const result = switch (input.choice) {
            .view => |v| v,
            .text => |t| View{ .bytes = t },
        };
        return result;
    }
    pub fn run() u8 {
        var buf = [_]u8{1};
        const a = select(.{ .choice = .{ .view = .{ .bytes = &buf } } });
        const b = select(.{ .choice = .{ .text = "!" } });
        buf[0] = 9;
        return a.bytes[0] + b.bytes[0];
    }
}.run, 42 };

pub const case_2811 = .{ struct {
    const E = error{ Busy, Lost };
    const R = struct { tag: u8, saved: ?E = null, other: ?error{ Busy, Lost } };
    fn read(r: *R) error{ Absent, Busy, Lost, Other }!u64 {
        if (r.saved) |err| return err;
        return 17;
    }
    pub fn start() u8 {
        var r = R{ .tag = 42, .other = error.Lost };
        if (r.saved != null or r.other == null) return 1;
        const n = read(&r) catch return 2;
        if (n != 17) return 3;
        if (r.other) |err| r.saved = err;
        r.other = null;
        if (r.other != null or r.saved.? != error.Lost) return 4;
        r.saved = error.Busy;
        _ = read(&r) catch |err| {
            if (err != error.Busy) return 5;
            return r.tag;
        };
        return 6;
    }
}.start, 42 };

pub const case_2812 = .{ struct {
    fn Shelf(comptime enabled: bool) type {
        const Mode = enum(u8) { idle = 3, busy = 35 };
        const Change = struct { count: u8 };
        const State = if (enabled) struct {
            mode: Mode = .idle,
            fn set(self: *@This(), mode: Mode) void {
                self.mode = mode;
            }
            fn read(self: *const @This(), change: Change) u8 {
                return @backingInt(self.mode) + change.count;
            }
        } else struct {};
        return struct { state: State = .{} };
    }
    pub fn start() u8 {
        const S = Shelf(true);
        var shelf: S = .{};
        shelf.state.set(.busy);
        return shelf.state.read(.{ .count = 7 });
    }
}.start, 42 };

pub const case_2813 = .{ struct {
    const E = enum(u32) {
        _,
    };
    const U = union(enum) { none, some: E };
    fn get(n: u32) !?E {
        if (n == 0) return null;
        return @fromBackingInt(n);
    }
    fn run(n: u32) !u32 {
        const u: U = if (try get(n)) |e| blk: {
            break :blk .{ .some = e };
        } else .none;
        return switch (u) {
            .none => 7,
            .some => |v| @backingInt(v),
        };
    }
    pub fn start() u32 {
        return (run(35) catch 0) + (run(0) catch 0);
    }
}.start, 42 };

pub const case_2814 = .{ struct {
    fn read(comptime a: anytype, i: usize) u8 {
        return a[i];
    }
    pub fn start() u8 {
        const a: [3]u8 = "abc".*;
        return read(a, 1);
    }
}.start, 98 };

pub const case_2815 = .{ struct {
    const A = ?*const fn (u8) void;
    const B = ?*const fn (u8) void;
    pub fn start() u8 {
        var x: A = undefined;
        var y: B = null;
        x = y;
        _ = &y;
        return @intFromBool(x == null);
    }
}.start, 1 };

pub const case_2816 = .{ struct {
    fn checkSize(b: bool) void {
        const n: usize = 7;
        _ = if (b) n else @sizeOf(u64);
    }
    pub fn start() u8 {
        _ = &checkSize;
        return 3;
    }
}.start, 3 };

pub const case_2817 = .{ struct {
    fn R(comptime P: type) type {
        return struct {
            id: u8,
            p: ?P,
            fn go(r: @This()) u8 {
                if (r.p) |x| {
                    switch (@TypeOf(x)) {
                        void, ?void => return r.id,
                        else => return @intCast(x),
                    }
                }
                return 1;
            }
        };
    }
    fn w(comptime P: type, p: P) u8 {
        const r: R(P) = .{ .id = 40, .p = p };
        return r.go();
    }
    pub fn start() u8 {
        if (w(void, {}) != 40) return 2;
        if (w(u16, 9) != 9) return 3;
        return w(?void, null) + 2;
    }
}.start, 42 };

pub const case_2818 = .{ struct {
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
        return pass(.{ .{ "a", @as(u8, 86), true, u16 }, .{ "b", 16, false, u32 }, .{} }, key);
    }
    pub fn start() u8 {
        return run('a') - run('b');
    }
}.start, 70 };

pub const case_2819 = .{ struct {
    const Item = struct {
        size: Size,
        ready: bool,
        kind: Kind,
        const Size = enum(u16) { small = 3, large = 19, _ };
        const Kind = enum(u2) { plain, special };
        fn make(size: Item.Size, ready: bool) Item {
            return .{ .size = size, .ready = ready, .kind = .special };
        }
    };
    const Shelf = struct {
        const item = Item.make(.large, false);
    };
    pub fn start() u8 {
        const it = Shelf.item;
        if (it.ready or it.kind != .special) return 0;
        return @intCast(@backingInt(it.size));
    }
}.start, 19 };

pub const case_2820 = .{ struct {
    pub fn start() u8 {
        return n;
    }
    var n: u8 align(32) linksection(section) = 9;
    const section = ".data";
}.start, 9 };

pub const case_2821 = .{ struct {
    const Item = struct { n: u32 };
    fn make(n: u32) error{Bad}!?Item {
        if (n == 0) return null;
        if (n == 1) return error.Bad;
        return Item{ .n = n };
    }
    fn forward(n: u32, out: *u8) !?Item {
        const item = try make(n);
        if (item != null) out.* = 42;
        return item;
    }
    pub fn start() u8 {
        var out: u8 = 0;
        if ((forward(0, &out) catch unreachable) != null) return 2;
        if (forward(1, &out) != error.Bad) return 3;
        if (out != 0) return 4;
        const item = forward(5, &out) catch unreachable;
        if (item.?.n != 5) return 1;
        return out;
    }
}.start, 42 };

pub const case_2822 = .{ struct {
    const Counter = struct { value: u8 };
    fn Box(T: type) type {
        return struct {
            token: ?*Counter,
            result: T,
            fn take(b: *@This()) T {
                const n = b.token orelse return b.result;
                n.value += 1;
                b.token = null;
                return b.result;
            }
        };
    }
    const Failure = error{Busy};
    fn run(f: anytype, n: *Counter, fail: bool) Failure!Box(@typeInfo(@TypeOf(f)).@"fn".return_type.?) {
        if (fail) return error.Busy;
        return .{ .token = n, .result = f() };
    }
    fn nothing() void {}
    fn answer() u8 {
        return 40;
    }
    pub fn start() u8 {
        var n = Counter{ .value = 0 };
        var a = run(nothing, &n, false) catch return 1;
        a.take();
        a.take();
        var b = run(answer, &n, false) catch return 2;
        if (b.take() != 40) return 3;
        _ = run(answer, &n, true) catch return b.take() + n.value;
        return 4;
    }
}.start, 42 };

pub const case_2823 = .{ struct {
    const E = enum(u8) { a = 2, b = 17, c = 255 };
    fn check(x: u8) u8 {
        const v: E = @fromBackingInt(x);
        return if (@backingInt(v) == x) 42 else 1;
    }
    pub fn start() u8 {
        return check(17);
    }
}.start, 42 };

pub const case_2824 = .{ struct {
    const Mode = enum { other };
    fn Box(comptime T: type) type {
        return Inner(T, null);
    }
    fn Inner(comptime T: type, comptime mode: ?Mode) type {
        if (mode) |_| @compileError("bad");
        return struct {
            const Slice = if (mode) |_| []align(2) T else []T;
            items: Slice,
            value: u8,
            fn init(n: u8) @This() {
                return .{ .items = &[_]T{}, .value = n };
            }
        };
    }
    const Pair = struct {
        box: Box(u8),
        bias: u8 = 9,
        fn init(n: u8) @This() {
            return .{ .box = Box(u8).init(n) };
        }
    };
    pub fn start() u8 {
        const pair = Pair.init(33);
        return pair.box.value + pair.bias;
    }
}.start, 42 };

pub const case_2825 = .{ struct {
    fn run(limit: u32) u32 {
        var i: u32 = 0;
        var n: u32 = 1;
        var sum: u32 = 0;
        while (i < limit) : (i += 1) {
            defer n += 2;
            if (i == 1) continue;
            if (i == 3) break;
            sum += n;
        }
        return sum * 10 + n;
    }
    pub fn start() u32 {
        return run(5);
    }
}.start, 69 };

pub const case_2826 = .{ struct {
    const Note = struct {
        items: ?[]const Item = null,
        const Item = struct { a: u32, s: []const u8 };
    };
    fn sum(n: anytype) u32 {
        var t: u32 = 0;
        if (n.items == null) t += 1;
        if (n.items) |list| {
            for (list) |x| t += x.a + @as(u32, @intCast(x.s.len));
        }
        return t;
    }
    pub fn start() u8 {
        const a: Note = .{ .items = &.{ .{ .a = 30, .s = "xyz" }, .{ .a = 8, .s = "" } } };
        return @intCast(sum(a) + sum(Note{}));
    }
}.start, 42 };

pub const case_2827 = .{ struct {
    const Kind = enum { prefixed, optional };
    fn Prefixed(comptime E: type) type {
        return struct {
            slice: []const E,
            pub const storage: Kind = .prefixed;
        };
    }
    fn kind(comptime T: type) u8 {
        return switch (T.storage) {
            .prefixed => 42,
            .optional => 1,
        };
    }
    pub fn start() u8 {
        return kind(Prefixed(u32));
    }
}.start, 42 };

pub const case_2828 = .{ struct {
    const E = enum { a, b, c };
    inline fn change(x: E, early: bool, comptime fail: bool) u8 {
        var n: u8 = 1;
        switch (x) {
            .a => n += 19,
            .b => {
                if (early) return 10;
                n += 11;
            },
            .c => {
                if (fail) @panic("unexpected");
            },
        }
        return n;
    }
    fn run(x: E, early: bool) u8 {
        return change(x, early, true);
    }
    pub fn start() u8 {
        return run(.a, false) + run(.b, false) + run(.b, true);
    }
}.start, 42 };

pub const case_2829 = .{ struct {
    const Value = extern union { byte: u8, word: u32, wide: u128 };
    fn pack(comptime T: type, v: T) Value {
        return switch (T) {
            u8 => .{ .byte = v },
            u32 => .{ .word = v },
            else => @compileError("bad type"),
        };
    }
    pub fn start() u8 {
        const a = pack(u8, 17);
        const b = pack(u32, 25);
        return @intCast(a.byte + b.word);
    }
}.start, 42 };

pub const case_2830 = .{ struct {
    var trace: u16 = 0;
    fn mark(x: u8) u8 {
        trace = trace * 10 + x;
        return x;
    }
    pub fn main() u16 {
        const T = @Tuple(&.{ u8, void, bool, u16 });
        var t: T = .{ mark(3), {}, true, mark(7) };
        const copy = t;
        t[0] = 5;
        t[2] = false;
        t[3] += 256;
        if (!copy[2] or t[2]) return 0;
        return trace + copy[0] + copy[3] + t[0] + t[3];
    }
}.main, 315 };

pub const case_2831 = .{ struct {
    fn resolve(fail: bool) ![]const u8 {
        if (fail) return error.Bad;
        return "abc";
    }
    fn select(arg: ?[]const u8, fail: bool) u8 {
        var refusal: ?anyerror = null;
        const name: ?[]const u8 = arg orelse (resolve(fail) catch |err| blk: {
            refusal = err;
            break :blk null;
        });
        if (refusal) |e| return if (e == error.Bad and name == null) 7 else 1;
        return name.?[0];
    }
    pub fn start() u8 {
        return select(null, true) + select(null, false) + select("B", true);
    }
}.start, 170 };

pub const case_2832 = .{ struct {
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
}.optionalNull, 4009 };

pub const case_2833 = .{ struct {
    const Row = struct { name: []const u8 };
    fn check(comptime row: Row) void {
        var last: ?[]const u8 = null;
        if (row.name.len == 0) last = "first";
        if (last) |prev| @compileError("duplicate " ++ prev ++ " " ++ row.name);
    }
    pub fn start() u8 {
        comptime check(.{ .name = "ok" });
        return 42;
    }
}.start, 42 };

pub const case_2834 = .{ struct {
    const Tree = struct {
        slots: [3]Level(1),
        single: Level(3),
        fn Level(comptime n: usize) type {
            return struct { x: [1 << n]u16 = @splat(1) };
        }
    };
    fn width(_: *Tree) usize {
        return @sizeOf(Tree);
    }
    pub fn start() u8 {
        var v: Tree = undefined;
        return @intCast(width(&v));
    }
}.start, 28 };

pub const case_2835 = .{ struct {
    pub fn main() u8 {
        comptime {
            var a: [3]u8 = undefined;
            const pair: [2]u8 = .{ 17, 9 };
            a[1..3].* = pair;
            var b: [2]extern struct { x: u8, y: void } = undefined;
            b[1] = .{ .x = a[1] + a[2], .y = {} };
            if (b[1].x != 26 or a[2] != 9) unreachable;
        }
        return 0;
    }
}.main, 0 };

pub const case_2836 = .{ struct {
    fn width(comptime x: anytype) u8 {
        return @bitSizeOf(@TypeOf(x));
    }
    fn pass(comptime x: u16) u8 {
        return width(x);
    }
    pub fn start() u8 {
        return width(@as(i1, undefined)) + width(@as(u1, undefined)) + pass(undefined);
    }
}.start, 18 };

pub const case_2837 = .{ struct {
    const enabled = true;
    fn stop() noreturn {
        @panic("bad");
    }
    fn text(ok: bool) ?[]const u8 {
        if (ok) return "*";
        return stop();
    }
    pub fn start() u8 {
        return text(enabled).?[0];
    }
}.start, 42 };

pub const case_2838 = .{ struct {
    const Mode = enum { strict, loose };
    fn loose(b: u8) error{Bad}!u8 {
        if (b == 0) return error.Bad;
        return b;
    }
    fn strict(b: u8) error{ Bad, Reserved }!u8 {
        const x = try loose(b);
        if (x == 7) return error.Reserved;
        return x;
    }
    fn count(bytes: []const u8, comptime mode: Mode) !usize {
        const read = switch (mode) {
            .strict => strict,
            .loose => loose,
        };
        var n: usize = 0;
        var i: usize = 0;
        while (i < bytes.len) : (i += 1) {
            const x = try read(bytes[i]);
            if (x < 128) {
                n += 1;
            } else {
                n += 2;
            }
        }
        return n;
    }
    fn len(b: []const u8) error{Bad}!usize {
        return count(b, .loose);
    }
    fn check(b: []const u8) usize {
        const n = count(b, .strict) catch |e| {
            if (e == error.Bad) return 10;
            return 20;
        };
        return n;
    }
    pub fn main() u8 {
        const n = len("\x80\x07") catch return 0;
        return @intCast(n);
    }
}.main, 3 };

pub const case_2839 = .{ struct {
    const Tree = struct {
        slots: [3]Level(2),
        single: Level(3),
        mark: u8,
        fn Level(comptime n: usize) type {
            return struct { x: [1 << n]u16 = @splat(1) };
        }
    };
    fn make() !Tree {
        return .{ .slots = @splat(.{}), .single = .{}, .mark = 39 };
    }
    pub fn start() u8 {
        var v = make() catch return 0;
        v.mark += 1;
        const b: [*]const u8 = @ptrCast(&v);
        return v.mark + b[22] + b[38];
    }
}.start, 42 };

pub const case_2840 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            bits: packed struct { lo: i3, hi: i2 },
            guard: u8,
            fn init(cond: bool) @This() {
                return .{ .guard = 173, .bits = .{ .lo = -3, .hi = if (cond) 1 else -2 } };
            }
        };
        const a = S.init(true);
        const b = S.init(false);
        if (a.bits.lo != -3 or a.bits.hi != 1 or b.bits.lo != -3 or b.bits.hi != -2) return 0;
        return b.guard;
    }
}.start, 173 };

pub const case_2841 = .{ struct {
    fn check() !u8 {
        var result = @as(anyerror![]const u8, &[0]u8{});
        if ((result catch unreachable).len != 0) return 1;
        result = "*";
        const empty = @as([*]u8, undefined)[0..0];
        var other: error{Bad}![]const u8 = empty;
        _ = &other;
        if ((try other).len != 0) return 2;
        const bytes = try result;
        return bytes[0];
    }
    pub fn start() u8 {
        return check() catch 3;
    }
}.start, 42 };

pub const case_2842 = .{ struct {
    const Pair = struct { x: u8, y: u8 };
    const Row = struct { data: Pair, keep: u8 };
    const Choice = union(enum) { a: Row, b: Row };
    pub fn start() u8 {
        var choice: Choice = .{ .b = .{ .data = .{ .x = 4, .y = 6 }, .keep = 8 } };
        var i: u8 = 0;
        while (i < 3) : (i += 1) {
            switch (choice) {
                .a => return 1,
                .b => |*p| {
                    p.data = .{ .x = i + 1, .y = i + 5 };
                },
            }
        }
        if (choice.b.keep != 8) return 2;
        return choice.b.data.x * 10 + choice.b.data.y;
    }
}.start, 37 };

pub const case_2843 = .{ struct {
    const Row = [3]u8;
    fn Catalog(comptime T: type) type {
        return struct {
            const Table = struct {
                rows: [4]Row,
                fn prefix(self: *Table, n: usize) []const Row {
                    return self.rows[0..n];
                }
            };
            fn read(n: T) u8 {
                var t: Table = undefined;
                t.rows[1][2] = 40;
                const view = t.prefix(n);
                return view[1][2] + @as(u8, @intCast(view.len));
            }
        };
    }
    pub fn start() u8 {
        return Catalog(usize).read(2);
    }
}.start, 42 };

pub const case_2844 = .{ struct {
    const Header = struct { bits: u8 };
    const M = struct { head: ?*Header = null, n: u32 };
    fn A(v: anytype) u8 {
        return if (@TypeOf(v.*) == *Header) 1 else 0;
    }
    fn B(v: anytype) u8 {
        return if (@TypeOf(v.*) == ?*Header) 2 else 0;
    }
    fn C(v: anytype) u8 {
        const T = @TypeOf(v.*);
        return if (T == ?*Header) 4 else 0;
    }
    fn D(v: anytype) u8 {
        return if (@typeInfo(@TypeOf(v.*)) == .optional) 8 else 0;
    }
    fn X(v: anytype) u8 {
        if (v.*) |*q| return (if (@TypeOf(q.*) == *Header) 16 else 0) + (if (@TypeOf(q.*) == *const Header) 64 else 0) + (if (@TypeOf(q.*) == ?*Header) 64 else 0);
        return 0;
    }
    fn Y(v: ?*Header) u8 {
        return if (@TypeOf(v) == ?*Header) 12 else 0;
    }
    pub fn start() u8 {
        var h: Header = .{ .bits = 3 };
        var m: M = .{ .head = &h, .n = 10 };
        const p = &m.head;
        return A(p) + B(p) + C(p) + D(p) + X(p) + Y(p.*);
    }
}.start, 42 };

pub const case_2845 = .{ struct {
    pub fn main() u8 {
        const table = comptime t: {
            const a: [3]u8 = @splat(7);
            const b: [2]u8 = .{ 0, 31 };
            break :t a ++ b;
        };
        return table[2] + table[3] + table[4];
    }
}.main, 38 };

pub const case_2846 = .{ struct {
    const R = struct { n: i32 };
    fn read(ok: bool) anyerror!R {
        if (!ok) return error.Wrong;
        return .{ .n = 3 };
    }
    fn get(ok: bool) anyerror!R {
        _ = read(false) catch read(ok) catch return error.Bad;
        unreachable;
    }
    fn check(expected: anyerror, result: anytype) u8 {
        if (result) |_| return 2 else |err| return if (err == expected) 7 else 1;
    }
    pub fn start() u8 {
        return check(error.Bad, get(false)) * 10 + comptime check(error.Bad, get(false));
    }
}.start, 77 };

pub const case_2847 = .{ struct {
    const E = enum { a, b };
    fn Box(comptime V: type, comptime eq: fn ([]const u8, []const u8) bool) type {
        return struct {
            n: u8,
            const Self = @This();
            pub fn init() Self {
                return .{ .n = @sizeOf(V) };
            }
            pub fn check(self: Self) bool {
                return self.n == 1 and eq("a", "x");
            }
        };
    }
    fn other(a: []const u8, b: []const u8) bool {
        return a.len != b.len;
    }
    const A = Box(E, same);
    const B = Box(E, other);
    fn use(box: A) bool {
        return box.check();
    }
    pub fn start() u8 {
        return @intFromBool(use(A.init()));
    }
    fn same(a: []const u8, b: []const u8) bool {
        return a.len == b.len;
    }
}.start, 1 };

pub const case_2848 = .{ struct {
    const Opt = struct { n: u8 = 42 };
    const Choice = union(enum) { a: bool, b: Opt };
    const Result = struct { value: ?Choice };
    fn read(comptime T: type) u8 {
        var r = Result{ .value = null };
        r.value = @unionInit(Choice, "b", if (T != void) .{} else {});
        return r.value.?.b.n;
    }
    pub fn start() u8 {
        return read(Opt);
    }
}.start, 42 };

pub const case_2849 = .{ struct {
    fn weight(comptime T: type) u8 {
        comptime {
            switch (@typeInfo(T)) {
                .@"struct", .@"union" => {},
                else => return 5,
            }
            return 37;
        }
    }
    pub fn start() u8 {
        const a = comptime weight(struct {});
        const b = comptime weight(u8);
        return a - b;
    }
}.start, 32 };

pub const case_2850 = .{ struct {
    const It = struct {
        n: u32,
        fn root(_: *It) ?[]const u8 {
            return "root";
        }
    };
    fn f(p: ?[]const u8, dd: bool) ?usize {
        var did = dd;
        var it: It = .{ .n = 1 };
        const dir = if (p) |c| c else blk: {
            if (did) break :blk null;
            did = true;
            break :blk it.root();
        } orelse return if (did) 7 else 8;
        return dir.len + @as(usize, if (did) 10 else 0);
    }
    pub fn start() u8 {
        if (f("ab", false).? != 2) return 1;
        if (f("ab", true).? != 12) return 2;
        if (f(null, false).? != 14) return 3;
        if (f(null, true).? != 7) return 4;
        return 42;
    }
}.start, 42 };

pub const case_2851 = .{ struct {
    fn P(comptime m: []const u8) type {
        if (!has(m)) @compileError("no " ++ m);
        return if (m.len == 1) u8 else u32;
    }
    fn has(m: []const u8) bool {
        return m.len < 4;
    }
    const methods = [_][]const u8{ "a", "bc" };
    fn go(name: []const u8, params: *const anyopaque) usize {
        inline for (methods) |m| {
            if (name[0] == m[0]) {
                const T = P(m);
                const p: *const T = @ptrCast(@alignCast(params));
                return p.*;
            }
        }
        return 7;
    }
    pub fn start() u8 {
        var a: u8 = 5;
        var b: u32 = 30;
        _ = .{ &a, &b };
        return @intCast(go("a", &a) + go("bc", &b) + go("x", &b));
    }
}.start, 42 };

pub const case_2852 = .{ struct {
    fn read(T: type, fail: bool) error{Bad}!T {
        if (fail) return error.Bad;
        var out: T = undefined;
        fill(T, &out);
        return out;
    }
    fn fill(T: type, out: *T) void {
        out[0] = "abc";
        out[1] = "*";
    }
    pub fn start() u8 {
        const a = read([2][]const u8, false) catch return 1;
        if (a[0].len != 3 or a[1].len != 1) return 2;
        _ = read([2][]const u8, true) catch return a[1][0];
        return 3;
    }
}.start, 42 };

pub const case_2853 = .{ struct {
    const enabled = !skip;
    const zero: u0 = 0;
    fn checked(n: i8) u0 {
        return @intCast(n);
    }
    fn check() void {
        _ = enabled and checked(input) == zero;
    }
    pub fn start() u8 {
        _ = check();
        return 42;
    }
    const skip = false;
    const input: i8 = 0;
}.start, 42 };

pub const case_2854 = .{ struct {
    const Before = struct {
        const factor = 2;
        const Inner = struct {};
    };
    const Outer = struct {
        const factor = 4;
        const Inner = struct {
            fn scale(x: u8) u8 {
                return x *% factor;
            }
        };
    };
    pub fn start() u8 {
        return Outer.Inner.scale(7);
    }
    const After = struct {
        const factor = 8;
        const Inner = struct {};
    };
}.start, 28 };

pub const case_2855 = .{ struct {
    const Value = union(enum) { one: u8, many: u32 };
    fn get(n: u8) error{Bad}!u32 {
        if (n == 3) return error.Bad;
        return n;
    }
    fn read(n: u8, p: *u8) error{Bad}!Value {
        defer p.* += 10;
        return switch (n) {
            1 => .{ .one = p.* },
            else => .{ .many = try get(n) },
        };
    }
    pub fn start() u8 {
        var n: u8 = 5;
        const a = read(1, &n) catch return 1;
        const b = read(2, &n) catch return 2;
        _ = read(3, &n) catch return n + a.one + @as(u8, @intCast(b.many));
        return 3;
    }
}.start, 42 };

pub const case_2856 = .{ struct {
    const Choice = union(enum) { a: bool, b: u8 };
    const Result = struct { value: ?Choice };
    fn read(n: u8) u8 {
        var r = Result{ .value = null };
        r.value = @unionInit(Choice, "b", n);
        if (r.value == null) return 1;
        return r.value.?.b;
    }
    pub fn start() u8 {
        return read(42);
    }
}.start, 42 };

pub const case_2857 = .{ struct {
    fn Table(comptime V: type) type {
        return struct {
            const Self = @This();
            value: V,
            const Iterator = struct { table: *const Self, index: usize = 0 };
            fn iterator(self: *const Self) Iterator {
                return .{ .table = self };
            }
        };
    }
    pub fn start() usize {
        const t: Table(usize) = .{ .value = 42 };
        return t.iterator().table.value;
    }
}.start, 42 };

pub const case_2858 = .{ struct {
    const U = union(enum) { n: u8, other };
    const R = struct { value: U };
    pub fn start() u8 {
        const items = [_]R{.{ .value = .other }};
        var total: u8 = 0;
        for (0..2) |_| {
            var batch = items ++ items;
            batch[1].value = .{ .n = 21 };
            total += batch[1].value.n;
        }
        return total;
    }
}.start, 42 };

pub const case_2859 = .{ struct {
    const Span = struct { start: u32, len: u32 };
    const Row = struct { a: u32, b: Span, c: u32 };
    fn decode(comptime T: type, items: []const u32) T {
        var result: T = undefined;
        var i: u32 = 0;
        const info = @typeInfo(T).@"struct";
        inline for (info.field_names, info.field_types) |name, Field| {
            const item = items[i];
            i += 1;
            @field(result, name) = switch (Field) {
                u32, i32 => @bitCast(item),
                Span => blk: {
                    defer i += 1;
                    break :blk .{ .start = item, .len = items[i] };
                },
                else => @compileError("unexpected"),
            };
        }
        return result;
    }
    pub fn start() u8 {
        const p = decode(Row, &.{ 17, 4, 10, 42 });
        if (p.a != 17 or p.b.start != 4 or p.b.len != 10) return 1;
        return @intCast(p.c);
    }
}.start, 42 };

pub const case_2860 = .{ struct {
    const Left = error{ First, Shared };
    const Other = struct {
        pub const Right = error{ Shared, Last };
    };
    fn read(n: u8) (Left || Other.Right)!u8 {
        if (n == 0) return error.First;
        if (n == 1) return error.Last;
        return n;
    }
    fn value(n: u8) u8 {
        return read(n) catch |err| switch (err) {
            error.First => 10,
            error.Last => 30,
            error.Shared => 0,
        };
    }
    pub fn start() u8 {
        return value(0) + value(1) + value(2);
    }
}.start, 42 };

pub const case_2861 = .{ struct {
    const Mode = union(enum) {
        off,
        level: u8,
        pub const normal: Mode = .{ .level = 16 };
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
}.start, 17 };

pub const case_2862 = .{ struct {
    fn inner(comptime T: type, a: T, b: T) u8 {
        if (a != null) return 1;
        const bytes = b orelse return 2;
        return bytes[0];
    }
    inline fn forward(a: anytype, b: anytype) u8 {
        const T = @TypeOf(a, b);
        return inner(T, a, b);
    }
    pub fn start() u8 {
        const bytes: ?[]const u8 = "*";
        return forward(null, bytes);
    }
}.start, 42 };

pub const case_2863 = .{ struct {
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
}.label, 60302 };

pub const case_2864 = .{ struct {
    fn sep(b: u8) bool {
        return b == '/';
    }
    fn join(comptime predicate: fn (u8) bool, paths: []const []const u8) usize {
        if (paths.len == 0) return 0;
        return paths[0].len + paths[1].len + @as(usize, @intFromBool(predicate(paths[1][0])));
    }
    fn plain(paths: []const []const u8) usize {
        return join(sep, paths);
    }
    pub fn start() usize {
        return plain(&.{ "ab", "/cd" }) + join(sep, &.{ "d", "abc" }) + plain(&.{});
    }
}.start, 10 };

pub const case_2865 = .{ struct {
    fn get(i: usize) [2]u64 {
        return data[i];
    }
    pub fn main() u8 {
        const x = get(1);
        if (x[0] != 0xffffffffffffffff or x[1] != 0x8102030405060708) return 0;
        return @intCast(get(0)[1] * 10 + get(2)[0]);
    }
    const data: [3][2]u64 = .{ [2]u64{ 1, 2 }, .{ 0xffffffffffffffff, 0x8102030405060708 }, .{ 9, 10 } };
}.main, 29 };

pub const case_2866 = .{ struct {
    const E0 = E1;
    const E1 = E2;
    const E2 = E3;
    const E3 = E4;
    const E4 = E5;
    const E5 = E6;
    const E6 = E7;
    const E7 = E8;
    const E8 = E9;
    const E9 = E10;
    const E10 = E11;
    const E11 = E12;
    const E12 = E13;
    const E13 = E14;
    const E14 = E15;
    const E15 = E16;
    const E16 = E17;
    const E17 = E18;
    const E18 = E19;
    const E19 = E20;
    const E20 = E21;
    const E21 = E22;
    const E22 = E23;
    const E23 = E24;
    const E24 = E25;
    const E25 = E26;
    const E26 = E27;
    const E27 = E28;
    const E28 = E29;
    const E29 = E30;
    const E30 = E31;
    const E31 = E32;
    const E32 = E33;
    const E33 = E34;
    const E34 = E35;
    const E35 = E36;
    const E36 = E37;
    const E37 = E38;
    const E38 = E39;
    const E39 = E40;
    const E40 = E41;
    const E41 = E42;
    const E42 = E43;
    const E43 = E44;
    const E44 = E45;
    const E45 = E46;
    const E46 = E47;
    const E47 = E48;
    const E48 = E49;
    const E49 = E50;
    const E50 = E51;
    const E51 = E52;
    const E52 = E53;
    const E53 = E54;
    const E54 = E55;
    const E55 = E56;
    const E56 = E57;
    const E57 = E58;
    const E58 = E59;
    const E59 = E60;
    const E60 = E61;
    const E61 = E62;
    const E62 = E63;
    const E63 = E64;
    const E64 = E65;
    const E65 = E66;
    const E66 = enum(u8) { a = 42 };
    pub fn start() u8 {
        return @backingInt(E0.a);
    }
}.start, 42 };

pub const case_2867 = .{ struct {
    fn Tag(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .@"union" => |info| info.tag_type orelse unreachable,
            .@"enum" => |info| info.tag_type,
            else => unreachable,
        };
    }
    const U = union(enum) { a, b: struct {}, c: u0 };
    pub fn start() u8 {
        const v: U = U.b;
        return switch (v) {
            Tag(U).a => 3,
            Tag(U).b => 5,
            Tag(U).c => 7,
        };
    }
}.start, 5 };

pub const case_2868 = .{ struct {
    fn pick(comptime regs: []const u16) u16 {
        comptime {
            var best: u16 = 0;
            var seen: u16 = 0;
            for (regs) |r| {
                if (r > best) {
                    best = r;
                    seen += 1;
                } else seen += 100;
            }
            return best * 10 + seen;
        }
    }
    pub fn start() u8 {
        if (comptime pick(&.{ 3, 9, 4, 12 }) != 223) return 2;
        return @intCast(comptime pick(&.{4}) + 1);
    }
}.start, 42 };

pub const case_2869 = .{ struct {
    fn pick(small: bool, n: if (small) u8 else u16) if (small) bool else u32 {
        if (small) return n == 7 else return n * 10;
    }
    pub fn start() u32 {
        return @call(.always_inline, pick, .{ false, 400 });
    }
}.start, 4000 };

pub const case_2870 = .{ struct {
    fn bad(_: []u8) callconv(.c) void {}
    fn bytes(comptime T: type, x: []const T) [1]T {
        return .{x[0]};
    }
    fn pass(x: u8) callconv(.c) u8 {
        return x;
    }
    pub fn start() u8 {
        return pass(bytes(u8, "*")[0]);
    }
}.start, 42 };

pub const case_2871 = .{ struct {
    fn Lane(comptime T: type) type {
        return @typeInfo(T).vector.child;
    }
    fn combine(a: anytype, b: anytype, comptime n: Lane(@TypeOf(a, b))) @TypeOf(a, b) {
        return a + b + @as(@TypeOf(a), @splat(n));
    }
    pub fn start() u8 {
        const V = @Vector(2, u8);
        return combine(V{ 1, 5 }, V{ 3, 7 }, 9)[1];
    }
}.start, 21 };

pub const case_2872 = .{ struct {
    const Item = struct { value: u32 };
    const Failure = error{ Zed, Alpha };
    fn Box(T: type) type {
        return struct {
            result: T,
            fn take(b: *@This()) T {
                return b.result;
            }
        };
    }
    fn run(f: anytype, n: u8) Box(@typeInfo(@TypeOf(f)).@"fn".return_type.?) {
        return .{ .result = f(n) };
    }
    fn number(n: u8) Failure!u32 {
        if (n == 1) return error.Alpha;
        if (n == 2) return error.Zed;
        return 65537;
    }
    fn item(n: u8) Failure!Item {
        return .{ .value = try number(n) };
    }
    pub fn start() u8 {
        var a = run(number, 0);
        var b = run(item, 0);
        if ((a.take() catch return 1) != 65537) return 2;
        const x = b.take() catch return 3;
        if (x.value != 65537) return 4;
        var c = run(number, 2);
        if (c.take()) |_| return 5 else |e| if (e != error.Zed) return 6;
        var d = run(item, 1);
        if (d.take()) |_| return 7 else |e| if (e != error.Alpha) return 8;
        var e1 = run(number, 1);
        if (e1.take()) |_| return 9 else |e| if (e != error.Alpha) return 10;
        var e2 = run(item, 2);
        if (e2.take()) |_| return 11 else |e| if (e != error.Zed) return 12;
        return 42;
    }
}.start, 42 };

pub const case_2873 = .{ struct {
    fn get(n: u8) error{Bad}!u8 {
        if (n == 2) return error.Bad;
        return n + 5;
    }
    fn run(n: u8) u8 {
        var saved: u8 = 1;
        done: {
            if (n != 0) {
                if (n == 1) break :done;
                saved = 4;
                const x = get(n) catch break :done;
                return x;
            }
            saved = 9;
        }
        return saved;
    }
    pub fn start() u16 {
        return @as(u16, run(0)) * 1000 + run(1) * 100 + run(2) * 10 + run(3);
    }
}.start, 9148 };

pub const case_2874 = .{ struct {
    fn alloc(buf: []const u8, offset: usize) ?[*]const u8 {
        if (offset > buf.len) return null;
        return buf.ptr + offset;
    }
    fn remap(cb: *const fn ([]const u8, usize) ?[*]const u8, buf: []const u8, n: usize) ?[*]const u8 {
        return cb(buf, n);
    }
    pub fn start() u8 {
        var buf = [_]u8{ 3, 19, 37 };
        buf[2] = 42;
        if (remap(alloc, &buf, 4) != null) return 1;
        if (remap(alloc, &.{}, 0) == null) return 5;
        const end = remap(alloc, buf[3..], 0) orelse return 2;
        const p = remap(alloc, &buf, 1) orelse return 3;
        if (p + 2 != end) return 4;
        return p[1];
    }
}.start, 42 };

pub const case_2875 = .{ struct {
    fn f(x: u32) u32 {
        return x;
    }
    pub fn start() u32 {
        var p: *const fn (u32) u32 = undefined;
        p = &f;
        return p(42);
    }
}.start, 42 };

pub const case_2876 = .{ struct {
    pub fn start() usize {
        const U = packed union {};
        _ = U;
        return 0;
    }
}.start, 0 };

pub const case_2877 = .{ struct {
    fn choose(flag: bool, out: *u8) u8 {
        const v = if (flag) 1 else blk: {
            out.* = 4;
            const n = out.* + 2;
            out.* = 34;
            break :blk n;
        };
        return v;
    }
    pub fn start() u8 {
        var n: u8 = 1;
        const x = choose(true, &n) + n;
        const y = choose(false, &n);
        return x + y + n;
    }
}.start, 42 };

pub const case_2878 = .{ struct {
    const R = struct { data: []const u8, id: usize };
    pub fn start() usize {
        var buf: [48]u8 align(8) = undefined;
        const bytes: []u8 = &buf;
        return view(bytes);
    }
    fn view(bytes: []u8) usize {
        const p: []R = @ptrCast(@alignCast(bytes));
        return p.len;
    }
}.start, 2 };

pub const case_2879 = .{ struct {
    const Item = struct { n: u8 };
    const Pair = struct { a: *Item, b: *const Item, count: u8 };
    fn init(a: *Item, b: *const Item, count: u8) Pair {
        return .{ .a = a, .b = b, .count = count };
    }
    pub fn start() u8 {
        const pair = init(undefined, undefined, 42);
        return pair.count;
    }
}.start, 42 };

pub const case_2880 = .{ struct {
    const Mode = enum { take, skip };
    fn select(comptime m: Mode, path: []const u8) ?[]const u8 {
        if (m == .skip) return null;
        return path[1..];
    }
    pub fn start() u8 {
        if (select(.skip, "xy")) |_| return 1;
        if (select(.take, "abc")) |p| return p[0];
        return 2;
    }
}.start, 98 };

pub const case_2881 = .{ struct {
    const Cfg = struct {
        a: u32,
        name: []const u8,
        in: *const In,
        add: *const fn (u32) u32,
        const In = struct { k: u32 };
    };
    const Holder = struct {
        c: *const Cfg,
        n: u32,
        fn init(n: u32) Holder {
            return .{ .c = &.{ .a = 30, .name = "xyz", .in = &.{ .k = 4 }, .add = next }, .n = n };
        }
    };
    fn next(n: u32) u32 {
        return n + 1;
    }
    fn clobber(n: u32) u32 {
        var a: [8]u32 = undefined;
        for (&a) |*p| p.* = n;
        return a[n];
    }
    pub fn start() u8 {
        const h: Holder = .init(1);
        if (clobber(7) != 7) return 1;
        return @intCast(h.c.a + h.c.name.len + h.c.in.k + h.c.add(3) + h.n);
    }
}.start, 42 };

pub const case_2882 = .{ struct {
    const E = error{ Mid, Low };
    fn number(n: u32) E!u32 {
        return if (n == 5) error.Mid else n;
    }
    pub fn start() u32 {
        return run(4) catch 42;
    }
    fn run(n: u32) error{Mid}!u32 {
        _ = n < 1 or return error.Mid;
        return n;
    }
}.start, 42 };

pub const case_2883 = .{ struct {
    const Handle = union(enum) { list: [*]u32, ptr: *u32 };
    const View = struct { handle: Handle, data: []u8 };
    fn read(args: anytype) u32 {
        return switch (args[0].handle) {
            .list => |p| p[1],
            .ptr => |p| p.*,
        };
    }
    pub fn start() u32 {
        var items = [_]u32{ 17, 25 };
        const a = View{ .handle = .{ .list = &items }, .data = &.{} };
        const b = View{ .handle = .{ .ptr = &items[0] }, .data = &.{} };
        return read(.{a}) + read(.{b});
    }
}.start, 42 };

pub const case_2884 = .{ struct {
    fn choose(flag: bool) u8 {
        var x: u8 = 5;
        var y: u8 = 8;
        const a = [_]*u8{&x};
        const b = [_]*const u8{&y};
        const p = if (flag) a[0] else b[0];
        if (@TypeOf(p) != *const u8) return 0;
        return p.*;
    }
    pub fn main() u8 {
        return choose(true) * 10 + choose(false);
    }
}.main, 58 };

pub const case_2885 = .{ struct {
    const Options = struct {
        arch: []const u8 = "native",
        diagnostics: ?*Diagnostics = null,
        const Diagnostics = struct { n: u8 = 0 };
    };
    const Other = struct { n: u8 = 0 };
    fn parse(args: Options) u8 {
        var dummy: Options.Diagnostics = undefined;
        const d = args.diagnostics orelse &dummy;
        d.n = 42;
        return d.n;
    }
    pub fn start() u8 {
        var d: Options.Diagnostics = undefined;
        _ = parse(.{ .arch = "arm", .diagnostics = &d });
        return d.n + parse(.{ .arch = "arm" });
    }
}.start, 84 };

pub const case_2886 = .{ struct {
    const Node = struct { prev: u32, next: u32 };
    const Storage = union {
        unused: Node,
        done: struct { node: u32, result: [3]u64 },
    };
    const Batch = struct {
        storage: []Storage,
        head: u32,
        fn init(storage: []Storage) Batch {
            for (storage, 0..) |*op, i| op.* = .{ .unused = .{ .prev = @intCast(i), .next = @intCast(i + 1) } };
            storage[storage.len - 1].unused.next = 40;
            return .{ .storage = storage, .head = 0 };
        }
    };
    const Buffer = struct { n: u8, items: [3]Storage, batch: Batch };
    pub fn start() u8 {
        var b: Buffer = undefined;
        b.batch = .init(&b.items);
        return @intCast(b.batch.storage[2].unused.next + b.batch.storage[2].unused.prev);
    }
}.start, 42 };

pub const case_2887 = .{ struct {
    var n: u8 = 1;
    fn get(T: type, mode: u8) error{Bad}!T {
        if (mode == 0) return error.Bad;
        if (mode == 1) return null;
        return &n;
    }
    pub fn start() u8 {
        const some = get(?*u8, 2) catch return 2;
        some.?.* = 42;
        const none = get(?*u8, 1) catch return 3;
        if (none != null) return 4;
        _ = get(?*u8, 0) catch return n;
        return 5;
    }
}.start, 42 };

pub const case_2888 = .{ struct {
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
    const data: []const Item align(32) = &.{ 8, 3 };
}.start, 11 };

pub const case_2889 = .{ struct {
    fn high(n: u256) u8 {
        return @truncate(n >> 192);
    }
    fn choose(flag: bool, x: u256) u8 {
        return high(if (flag) (45 << 192) - x else x);
    }
    pub fn start() u8 {
        if (choose(true, 3 << 192) != 42) return 1;
        return choose(false, 60 << 192);
    }
}.start, 60 };

pub const case_2890 = .{ struct {
    inline fn convert(comptime T: type, x: u8, seen: *u8) ?T {
        var value: T = 0;
        if (x <= 10) {
            if (x == 8) return 3;
            value = @floatFromInt(x);
            value *= 2;
        } else {
            if (x == 11) return null;
            if (x == 12) return 0;
            value = @floatFromInt(x + 1);
        }
        seen.* += 1;
        return value;
    }
    fn probe(comptime T: type, x: u8, seen: *u8) T {
        return convert(T, x, seen) orelse 42;
    }
    fn check(comptime T: type) u8 {
        var seen: u8 = 7;
        if (probe(T, 8, &seen) != 3 or probe(T, 11, &seen) != 42 or probe(T, 12, &seen) != 0 or seen != 7) return 1;
        if (probe(T, 10, &seen) != 20 or probe(T, 14, &seen) != 15) return 2;
        return seen;
    }
    pub fn start() u8 {
        return check(f32) * 10 + check(f64);
    }
}.start, 99 };

pub const case_2891 = .{ struct {
    const C = struct {
        const Op = struct {
            arg: Arg,
            const Arg = union(enum) { a: *const u8, b: u8 };
        };
        fn wrap(rows: []const Op) u8 {
            return read(0, rows);
        }
        fn read(comptime i: usize, rows: []const Op) u8 {
            return switch (rows[i].arg) {
                .a => |ptr| ptr.*,
                .b => |v| v,
            };
        }
    };
    pub fn start() u8 {
        const x: u8 = 42;
        return C.wrap(&.{.{ .arg = .{ .a = &x } }});
    }
}.start, 42 };

pub const case_2892 = .{ struct {
    const stems = .{ .{ "a", "bc" }, .{ "", "d" } };
    const table = blk: {
        var list: []const []const u8 = &[_][]const u8{};
        for (stems[0]) |a| {
            for (stems[1]) |b| {
                list = list ++ &[_][]const u8{a ++ b};
            }
        }
        break :blk list;
    };
    pub fn start() u8 {
        var n: u8 = 0;
        for (table) |str| n = n * 4 + (str[str.len - 1] - 'a');
        return n;
    }
}.start, 59 };

pub const case_2893 = .{ struct {
    fn number() u16 {
        var x: error{ Other, Lost }!u16 = error.Lost;
        _ = &x;
        const n = x catch |e| switch (e) {
            error.Other => 0,
            inline else => @intFromError(e),
        };
        return n;
    }
    pub fn start() u8 {
        if (@intFromError(error.New) == 0) return 3;
        const x: anyerror!u64 = error.Lost;
        const n = if (x) |v| v else |e| switch (e) {
            else => |err| @intFromError(err),
        };
        if (n == 0 or n != number()) return 1;
        if (n == @intFromError(error.Other)) return 2;
        return 42;
    }
}.start, 42 };

pub const case_2894 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            data: [*]const u32 = &ids,
            fn read() u8 {
                const x: @This() = .{};
                return @intCast(x.data[@backingInt(T.ok)]);
            }
            const ids = [2]u32{ 42, 79 };
        };
    }
    pub fn start() u8 {
        const A = @Enum(u8, .exhaustive, &.{"ok"}, &.{0});
        const B = @Enum(u8, .exhaustive, &.{"ok"}, &.{1});
        if (Box(A).read() != 42) return 1;
        return Box(B).read();
    }
}.start, 79 };

pub const case_2895 = .{ struct {
    fn Slot(comptime T: type) type {
        return struct { n: T, label: []const u8 };
    }
    fn make(comptime s: []const u8) [s.len]Slot(u8) {
        return .{ .{ .n = 7, .label = "first" }, .{ .n = 40, .label = "last" } };
    }
    const slots = make("ab");
    fn Items(comptime T: type, comptime rows: []const Slot(T)) type {
        var n: usize = 0;
        for (rows) |_| n += 1;
        var types: [n]type = undefined;
        types[0] = u8;
        types[1] = u8;
        return @Tuple(&types);
    }
    fn read(comptime T: type, comptime rows: []const Slot(T)) Items(T, rows) {
        return .{ rows[1].n, rows[0].n };
    }
    fn add(x: u8) u8 {
        return x + read(u8, &slots)[0];
    }
    pub fn start() u8 {
        return add(2);
    }
}.start, 42 };

pub const case_2896 = .{ struct {
    const Item = union(enum) { id: u8, name: []const u8 };
    const Table = struct { Result: type };
    fn Result() type {
        const meta = Table{ .Result = ?[]const Item };
        return meta.Result;
    }
    fn fetch(b: bool) error{Bad}!Result() {
        if (b) return error.Bad;
        return null;
    }
    pub fn start() u8 {
        if (fetch(true)) |_| return 1 else |e| if (e != error.Bad) return 2;
        const r = fetch(false) catch return 3;
        if (@TypeOf(r) != Result()) @compileError("wrong slice type");
        return if (r == null) 42 else 4;
    }
}.start, 42 };

pub const case_2897 = .{ struct {
    fn field(comptime T: type, bytes: []const u8, shift: u3, big: bool) T {
        const len = @divCeil(@as(usize, @bitSizeOf(T)) + 7, 8);
        const Word = @Int(.unsigned, len * 8);
        const base = if (big) bytes.len - len else 0;
        const raw: Word = @bitCast(bytes[base..][0..len].*);
        const word = if (big) @byteSwap(raw) else raw;
        return @truncate(word >> shift);
    }
    pub fn start() u32 {
        const bytes = [_]u8{ 0xb6, 0x19, 0xa3, 0x52 };
        return field(u5, &bytes, 7, true);
    }
}.start, 6 };

pub const case_2898 = .{ struct {
    fn check(comptime name: anytype) void {
        if (name.len != 2) @compileError("wrong name");
    }
    pub fn start() u8 {
        const Entry = struct {
            id: u8,
            text: []u8 = "",
        };
        comptime check(@typeInfo(Entry).@"struct".field_names[0]);
        return 42;
    }
}.start, 42 };

pub const case_2899 = .{ struct {
    fn choose(n: u8) u8 {
        var x: u8 = n;
        const a, const b = pair: {
            defer x += 3;
            const y = x + 1;
            break :pair .{ y, x > 7 };
        };
        if (b) return a + x;
        return a;
    }
    pub fn start() u8 {
        return choose(7) + choose(11);
    }
}.start, 34 };

pub const case_2900 = .{ struct {
    const ns = struct {
        const T = struct {
            const Kind = union(enum) { empty, quick, custom: []const u8 };
        };
    };
    const S = struct { set: []const ns.T.Kind };
    const N = struct {
        const Inner = struct { set: []const ns.T.Kind };
        set: ?Inner = null,
    };
    fn make(comptime T: type, kinds: T, fail: bool) error{Bad}!T {
        if (fail) return error.Bad;
        return kinds;
    }
    fn fill(comptime T: type, r: *T, src: T, fail: bool) !void {
        inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |n, F| @field(r, n) = try make(F, @field(src, n), fail);
    }
    pub fn start() u32 {
        const ks = [_]ns.T.Kind{ .quick, .{ .custom = "ab" } };
        var s: S = undefined;
        fill(S, &s, .{ .set = &ks }, false) catch return 1;
        fill(S, &s, .{ .set = &.{} }, true) catch return @as(u32, @intCast(s.set.len)) * 20 + @as(u32, @intCast(s.set[1].custom.len));
        return 3;
    }
}.start, 42 };

pub const case_2901 = .{ struct {
    fn digit(p: *u8, n: u8) void {
        p.* = p.* * 10 + n;
    }
    pub fn start() u8 {
        var x: u8 = 0;
        ((digit(&x, 1)));
        _ = ((.{ (digit(&x, 2)), digit(&x, 3) }));
        return x;
    }
}.start, 123 };

pub const case_2902 = .{ struct {
    const Unused = enum(u8) { bad = Unused.bad };
    const E = enum(u8) {
        const n: @typeInfo(E).@"enum".tag_type = 0;
        a = 3,
    };
    pub fn start() u8 {
        return @backingInt(E.a);
    }
}.start, 3 };

pub const case_2903 = .{ struct {
    const E = enum(u8) { A = 9, B = 42 };
    const Other = enum(u8) { A = 9, B = 42 };
    pub fn start() u8 {
        const x = pick() catch return 0;
        return @backingInt(x);
    }
    fn pick() error{Missing}!E {
        var x: error{Missing}!E = undefined;
        x = .B;
        return x;
    }
}.start, 42 };

pub const case_2904 = .{ struct {
    const Node = struct {
        const width = 9;
        const Storage = extern struct {
            a: u32,
            b: u32,
            name: [width]u8 align(@alignOf(usize)),
            comptime {
                if (@sizeOf(Storage) % 4 != 0) @compileError("stride");
            }
        };
    };
    pub fn start() u8 {
        return @sizeOf(Node.Storage);
    }
}.start, 24 };

pub const case_2905 = .{ struct {
    fn checked(n: u16) error{TooWide}!u16 {
        if (n > 128) return error.TooWide;
        if (n > 64) return 128;
        return n;
    }
    fn width(comptime T: type, comptime Expected: type) !u16 {
        const U = @Int(@typeInfo(T).int.signedness, try checked(@bitSizeOf(T)));
        return @intFromBool(U == Expected);
    }
    pub fn start() u16 {
        return width(u9, u9) catch 42;
    }
}.start, 1 };

pub const case_2906 = .{ struct {
    const Node = struct { n: u32 };
    fn Value(comptime V: type) type {
        return extern struct { raw: V };
    }
    const T = struct { a: u32, head: Value(?*Node), b: u32 };
    fn copy(p: *T, q: *const T) void {
        p.* = q.*;
    }
    pub fn start() u8 {
        var t: T = undefined;
        var u: T = undefined;
        t.a = 20;
        t.b = 22;
        copy(&u, &t);
        t.a = 0;
        return @intCast(u.a + u.b);
    }
}.start, 42 };

pub const case_2907 = .{ struct {
    fn get(x: u8) error{Bad}!u8 {
        if (x == 0) return error.Bad;
        return x;
    }
    fn pick(comptime which: u8, n: u8) error{Bad}!u8 {
        const x = switch (which) {
            0 => try get(0),
            else => try get(n),
        };
        var a = [_]u8{ 1, x };
        var i: usize = 0;
        while (i < 2) : (i += 1) {
            a[0..2].* = .{ a[1], a[0] + 1 };
        }
        return a[1];
    }
    pub fn main() u8 {
        return pick(1, 40) catch return 9;
    }
}.main, 42 };

pub const case_2908 = .{ struct {
    fn types(comptime T: type) []const type {
        return switch (@typeInfo(T)) {
            .@"struct" => |s| s.field_types,
            .@"union" => |u| u.field_types,
            else => comptime unreachable,
        };
    }
    pub fn start() u8 {
        const S = struct { a: u16, b: bool };
        const U = union { a: u8, b: void };
        const a = comptime types(S);
        const b = comptime types(U);
        if (a.len != 2 or a[0] != u16 or a[1] != bool) return 1;
        if (b.len != 2 or b[0] != u8 or b[1] != void) return 2;
        const A = struct {
            value: bool = false,
            pub const meta = .{ .id = 17 };
        };
        const B = struct {
            value: bool = false,
            pub const meta = .{ .id = 31 };
        };
        const Choice = union(enum) { first: B, second: A };
        const payloads = comptime types(Choice);
        if (payloads[0] != B or payloads[1] != A) return 3;
        inline for (payloads, 0..) |T, i| {
            const Meta = @TypeOf(T.meta);
            if (!@hasField(Meta, "id")) return 5;
            if (T.meta.id != (if (i == 0) 31 else 17)) return 4;
        }
        return 42;
    }
}.start, 42 };

pub const case_2909 = .{ struct {
    fn swap(comptime T: type, a: *T, b: *T) void {
        const tmp = a.*;
        a.* = b.*;
        b.* = tmp;
    }
    fn Table(comptime T: type) type {
        return struct {
            entries: [*]const T,
            const Self = @This();
            inline fn make() Self {
                comptime {
                    var items: [2]T = undefined;
                    items[0] = other;
                    items[1] = read;
                    swap(T, &items[0], &items[1]);
                    const copy = items;
                    return .{ .entries = &copy };
                }
            }
        };
    }
    fn F(comptime T: type) type {
        return *const fn (u8) error{Bad}!T;
    }
    fn read(x: u8) error{Bad}!u8 {
        return x;
    }
    fn other(_: u8) error{Bad}!u8 {
        return error.Bad;
    }
    inline fn fill(comptime T: type) Table(F(T)) {
        comptime {
            return .make();
        }
    }
    pub fn start() u8 {
        const m = fill(u8);
        const f = m.entries[0];
        return f(42) catch 1;
    }
}.start, 42 };

pub const case_2910 = .{ struct {
    const Index = enum(u32) { first = 5 };
    const Flags = packed struct(u32) { count: u31, present: bool };
    const Data = union { pair: struct { Index, Flags }, other: u32 };
    fn read(n: u32, present: bool) u32 {
        const data = Data{ .pair = .{ .first, .{ .count = @intCast(n), .present = present } } };
        const flags = data.pair[1];
        if (!flags.present) return 0;
        return @backingInt(data.pair[0]) + flags.count;
    }
    pub fn start() u32 {
        return read(37, true) + read(8, false);
    }
}.start, 42 };

pub const case_2911 = .{ struct {
    const Input = struct { bytes: [6]u8, port: u16 };
    const Output = struct { bytes: [4]u8, port: u16 };
    fn tail(x: Input) ?Output {
        return if (x.bytes[0] == 7) .{ .bytes = x.bytes[2..].*, .port = x.port } else null;
    }
    fn read(n: u8) u16 {
        const y = tail(.{ .bytes = .{ n, 6, 5, 4, 3, 2 }, .port = 300 }) orelse return 1;
        return y.port + y.bytes[0] + y.bytes[3];
    }
    pub fn start() u16 {
        return read(7) + read(0) + (comptime read(7));
    }
}.start, 615 };

pub const case_2912 = .{ struct {
    var saved: usize = 0;
    const Handle = struct { ctx: *anyopaque };
    const Owner = struct {
        n: u8,
        fn handle(self: *Owner) Handle {
            return .{ .ctx = self };
        }
    };
    fn run(extra: struct { u8 }) u8 {
        var x = Owner{ .n = 40 };
        @call(.auto, take, .{x.handle()} ++ extra);
        return x.n;
    }
    pub fn start() u8 {
        return run(.{2});
    }
    fn take(h: Handle, n: u8) void {
        const p: *Owner = @ptrCast(@alignCast(h.ctx));
        p.n += n;
        saved = @intFromPtr(h.ctx);
    }
}.start, 42 };

pub const case_2913 = .{ struct {
    pub fn start() u8 {
        if (@as(i129, 1) << 128 != -(1 << 128)) return 1;
        if (@as(u140, 1 << 139) << 1 != 0) return 2;
        if (@as(i256, -(1 << 200) - 1) >> 200 != -2) return 3;
        if ((-1 << 139) >> 1 != -1 << 138) return 4;
        return 0;
    }
}.start, 0 };

pub const case_2914 = .{ struct {
    fn Args(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var fields: [params.len]type = undefined;
        inline for (params, 0..) |arg, i| fields[i] = arg.?;
        return @Tuple(&fields);
    }
    const Caller = struct { n: u8 };
    fn add(p: *Caller, delta: *const u8) void {
        p.n += delta.*;
    }
    pub fn start() u8 {
        var args: Args(@TypeOf(add)) = undefined;
        const delta: u8 = 7;
        args[1] = &delta;
        var caller = Caller{ .n = 35 };
        args[0] = &caller;
        @call(.auto, add, args);
        return caller.n;
    }
}.start, 42 };

pub const case_2915 = .{ struct {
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
        var a = [1]A{.{ .n = 42 }};
        _ = &a;
        const T = @TypeOf(a, a);
        return @typeInfo(T).array.len;
    }
}.start, 1 };

pub const case_2916 = .{ struct {
    fn Dense(comptime E: type) type {
        for (@typeInfo(E).@"enum".field_values, 0..) |v, i| {
            if (v != i) break;
        } else {
            return E;
        }
        return u8;
    }
    pub fn start() u8 {
        const E = enum { a, b };
        if (Dense(E) != E) return 1;
        if (Dense(enum(u8) { a, b = 3 }) != u8) return 2;
        return 42;
    }
}.start, 42 };

pub const case_2917 = .{ struct {
    const Color = union(enum) { none, index: u8, other: [3]u8 };
    const Style = struct { fg: Color, bold: bool };
    const Item = struct { bytes: []u8, style: Style };
    fn fill(raw: [*]align(8) u8, data: []u8) u8 {
        const ptr: [*]Item = @ptrCast(raw);
        const items = ptr[0..2];
        items[1] = .{ .bytes = data, .style = .{ .fg = .{ .index = 7 }, .bold = true } };
        return items[1].bytes[0] + items[1].style.fg.index;
    }
    pub fn start() u8 {
        var raw: [128]u8 align(8) = undefined;
        var data = [_]u8{35};
        return fill(&raw, &data);
    }
}.start, 42 };

pub const case_2918 = .{ struct {
    fn Child(comptime wide: bool) type {
        return if (wide) u16 else u8;
    }
    fn view(comptime wide: bool, data: []u16) []Child(wide) {
        return data;
    }
    pub fn start() u16 {
        var arr = [_]u16{ 8, 513 };
        const xs = view(true, &arr);
        xs[0] = xs[1];
        return arr[0];
    }
}.start, 513 };

pub const case_2919 = .{ struct {
    fn add(n: *usize, b: bool) error{Bad}!void {
        n.* += if (b) @as(usize, 5) else 2;
    }
    fn run() error{Bad}!usize {
        var n: usize = 0;
        for ([2]bool{ true, false }) |b| {
            {
                try add(&n, b);
            }
        }
        inline for (.{ true, false }) |b| {
            {
                try add(&n, b);
            }
        }
        return n;
    }
    pub fn start() usize {
        return run() catch 0;
    }
}.start, 14 };

pub const case_2920 = .{ struct {
    const Set = error{ Mid, Zed, Low };
    fn closed(n: u32) Set!u32 {
        if (n == 1) return error.Mid;
        if (n == 2) return error.Zed;
        return n + 40;
    }
    fn code(e: anyerror) u32 {
        return if (e == error.Mid) 1 else if (e == error.Zed) 2 else if (e == error.Low) 3 else 9;
    }
    fn show(v: Set!u32) u32 {
        return v catch |e| code(e);
    }
    fn copied(n: u32) u32 {
        var v = closed(n);
        const a = v;
        v = closed(n + 1);
        const b = v;
        v = error.Low;
        return show(a) * 10000 + show(b) * 100 + show(v);
    }
    fn selected(n: u32) u32 {
        const u: Set!u32 = closed(n);
        const v: Set!u32 = if (n == 1) error.Low else u;
        return show(v);
    }
    pub fn copiedOk() u32 {
        return copied(0);
    }
    pub fn copiedErrors() u32 {
        return copied(1);
    }
    pub fn copiedLast() u32 {
        return copied(2);
    }
    pub fn selectedOk() u32 {
        return selected(0);
    }
    pub fn selectedNew() u32 {
        return selected(1);
    }
    pub fn selectedSaved() u32 {
        return selected(2);
    }
}.selectedOk, 40 };

pub const case_2921 = .{ struct {
    fn read(args: struct { u16, u8 }) u8 {
        const bytes: []const u8 = @ptrCast(&args);
        return bytes[1] + @as(u8, @intCast(bytes.len));
    }
    pub fn start() u8 {
        return read(.{ 0x2651, 91 });
    }
}.start, 42 };

pub const case_2922 = .{ struct {
    const Options = struct { size: ?u64, label: []const u8 = "" };
    const options: Options = .{ .size = 42 };
    pub fn start() usize {
        const size = options.size orelse return 7;
        const State = struct {
            threadlocal var buf: [size]u8 = undefined;
        };
        return State.buf.len;
    }
}.start, 42 };

pub const case_2923 = .{ struct {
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
            const n = comptime number(row.n);
            sum += n;
        }
        return sum;
    }
    pub fn start() u8 {
        return read(u8, &slots);
    }
}.start, 42 };

pub const case_2924 = .{ struct {
    var misses: u8 = 0;
    fn missing() u8 {
        misses += 1;
        return 2;
    }
    fn input(ok: bool) ?u64 {
        if (ok) return 0x10000002a;
        return null;
    }
    fn bound(ok: bool) u8 {
        const n = input(ok) orelse return missing();
        return @intCast(n >> 32);
    }
    fn cast(ok: bool) u64 {
        return @intCast(input(ok) orelse return missing());
    }
    pub fn start() u8 {
        if (bound(true) != 1 or cast(true) != 0x10000002a) return 90;
        if (misses != 0) return 91;
        if (bound(false) != 2 or cast(false) != 2) return 92;
        return misses;
    }
}.start, 2 };

pub const case_2925 = .{ struct {
    const Param = union(enum) { a, b };
    const Entry = struct { list: []const Param, n: usize };
    fn make(comptime types: []const Param) Entry {
        return .{ .list = types, .n = types.len };
    }
    const head: []const Entry = &.{ make(&.{ .b, .a }), make(&[_]Param{.a}) };
    const all: []const Entry = head ++ &[_]Entry{make(&[_]Param{})};
    pub fn start() u8 {
        var sum: u8 = 0;
        for (all) |entry| {
            sum += @intCast(entry.n);
            for (entry.list) |param| sum += switch (param) {
                .a => @as(u8, 1),
                .b => @as(u8, 40),
            };
        }
        return sum;
    }
}.start, 45 };

pub const case_2926 = .{ struct {
    fn duplicate(chars: []const u8) u8 {
        var seen: [256]bool = @splat(false);
        var free: [256]bool = @splat(true);
        for (chars) |c| {
            if (seen[c] == free[c]) return 2;
            if (seen[c]) return 1;
            seen[c] = true;
            free[c] = false;
        }
        return 0;
    }
    pub fn main() u8 {
        return comptime duplicate("\xff\x00ab");
    }
}.main, 0 };

pub const case_2927 = .{ struct {
    const Node = struct { n: u8 };
    fn save(p: *?*Node, _: *Node) void {
        p.* = null;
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

pub const case_2928 = .{ struct {
    const Field = struct { name: []const u8, T: type };
    const fields: []const Field = &.{
        .{ .name = "", .T = u32 }, .{ .name = "no", .T = u8 }, .{ .name = "ok", .T = u16 },
    };
    fn lookup(comptime fs: []const Field) u8 {
        for (fs, 0..) |f, i| {
            if (matches(f.name)) return @intCast(i);
        }
        @compileError("not found");
    }
    pub fn start() u8 {
        return comptime lookup(fields);
    }
    fn matches(a: []const u8) bool {
        if (a.len == 0) return false;
        return a[0] == 'o';
    }
}.start, 2 };

pub const case_2929 = .{ struct {
    fn count(bits: usize) usize {
        return @max(@divCeil(bits, 8), 1);
    }
    fn size(x: anytype) usize {
        const len = comptime switch (@typeInfo(@TypeOf(x))) {
            .comptime_int => count(x),
            .int => |info| count(info.bits),
            else => @compileError("integer required"),
        };
        return len;
    }
    fn run(x: u32) usize {
        return size(x) + size(9);
    }
    pub fn start() usize {
        return run(1);
    }
}.start, 6 };

pub const case_2930 = .{ struct {
    const State = enum(u32) { ready = 42 };
    fn read(p: *align(@alignOf(u32)) const u32) u32 {
        return p.*;
    }
    pub fn start() u32 {
        var b: State = .ready;
        return read(@ptrCast(&b));
    }
}.start, 42 };

pub const case_2931 = .{ struct {
    const E = error{Bad};
    fn Inner(comptime T: type) type {
        return struct {
            pub const Entry = struct { item: T };
        };
    }
    fn Table(comptime T: type) type {
        return struct {
            value: T,
            const Child = Inner(T);
            const Entry = Child.Entry;
            fn get(self: *@This(), extra: anytype) E!Entry {
                return .{ .item = self.value + extra };
            }
        };
    }
    pub fn start() u32 {
        var t: Table(u32) = .{ .value = 31 };
        const e = t.get(@as(u32, 11)) catch return 0;
        return e.item;
    }
}.start, 42 };

pub const case_2932 = .{ struct {
    fn read(n: u8) error{Bad}!u8 {
        if (n == 1) return error.Bad;
        return n + 10;
    }
    inline fn find(n: u8) error{ Bad, Missing }!u8 {
        var value: u8 = 0;
        inline for (0..3) |i| {
            if (i == n) {
                value = try read(n);
                break;
            }
        } else {
            return error.Missing;
        }
        return value + 1;
    }
    fn run(n: u8) u8 {
        return find(n) catch |err| switch (err) {
            error.Bad => 21,
            error.Missing => 22,
        };
    }
    pub fn start() u8 {
        if (run(0) != 11) return 1;
        if (run(1) != 21) return 2;
        if (run(2) != 13) return 3;
        if (run(3) != 22) return 4;
        return 42;
    }
}.start, 42 };

pub const case_2933 = .{ struct {
    var calls: u8 = undefined;
    var exits: u8 = 0;
    fn exhausted() u8 {
        exits += 1;
        return 9;
    }
    fn next(limit: u8) error{ End, Other }!u8 {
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
        } else |err| if (err == error.End) exhausted() else @as(u8, 8);
        return sum * 10000 + steps * 1000 + @as(u32, calls) * 100 + @as(u32, exits) * 10 + found;
    }
    pub fn start() u32 {
        return probe(4, 2);
    }
}.start, 2302 };

pub const case_2934 = .{ struct {
    const E = error{ Mid, Low };
    fn number(n: u32) E!u32 {
        if (n == 5) return error.Mid;
        if (n == 9) return error.Low;
        return n;
    }
    inline fn tried(n: u32) E!u32 {
        var k: u32 = n;
        var i: u32 = 0;
        while (blk: {
            k += 1;
            break :blk try number(k) < 8;
        }) : (i += 1) {
            if (i == 2) break;
        } else k += 50;
        return i * 100 + k;
    }
    inline fn returned(n: u32) ?u32 {
        var k: u32 = n;
        var i: u32 = 0;
        while (i < 3 and blk: {
            k += 2;
            if (k == 5) return k + i * 10;
            if (k == 8) return null;
            break :blk k != 7;
        }) i += 1;
        return i * 100 + k;
    }
    inline fn wide(n: u32) E!u64 {
        var k: u64 = n;
        while (blk: {
            k = k * 3 + 1;
            if (k == 13) return k << 32;
            break :blk try number(@truncate(k)) < 40;
        }) k += 1;
        return k;
    }
    inline fn body(n: u32) E!u32 {
        var k: u32 = n;
        for (0..3) |i| {
            if (k > 1 and try number(k) < 8) k += 2;
            k += @intCast(i);
        }
        return k;
    }
    fn in_body(n: u32) u32 {
        return body(n) catch |e| if (e == error.Mid) 1 else 2;
    }
    fn error_code(n: u32) u32 {
        return tried(n) catch |e| if (e == error.Mid) 1 else 2;
    }
    fn folded(n: u32) u32 {
        const got = wide(n) catch return 3;
        return @truncate(got ^ (got >> 32));
    }
    pub fn triedBreaks() u32 {
        return error_code(0);
    }
    pub fn triedFails() u32 {
        return error_code(3);
    }
    pub fn triedElse() u32 {
        return error_code(7);
    }
    pub fn triedFailsFirst() u32 {
        return error_code(8);
    }
    pub fn returnedLater() u32 {
        return returned(1) orelse 9;
    }
    pub fn returnedFirst() u32 {
        return returned(3) orelse 9;
    }
    pub fn returnedNull() u32 {
        return returned(2) orelse 9;
    }
    pub fn returnedEnds() u32 {
        return returned(5) orelse 9;
    }
    pub fn returnedRuns() u32 {
        return returned(10) orelse 9;
    }
    pub fn bodyRuns() u32 {
        return in_body(0) * 100 + in_body(6);
    }
    pub fn bodyFails() u32 {
        return in_body(3);
    }
    pub fn bodyFailsLater() u32 {
        return in_body(4) * 100 + in_body(2);
    }
    pub fn wideReturns() u32 {
        return folded(4);
    }
    pub fn wideLater() u32 {
        return folded(1);
    }
    pub fn wideEnds() u32 {
        return folded(20);
    }
}.triedElse, 58 };

pub const case_2935 = .{ struct {
    const Item = struct { n: usize };
    fn make(n: u8) error{ Short, Canceled, Dropped, Full }!Item {
        if (n == 1) return error.Canceled;
        if (n == 2) return error.Dropped;
        if (n == 3) return error.Full;
        if (n == 4) return error.Short;
        return .{ .n = 0x100000007 };
    }
    fn run(n: u8) error{Canceled}!u8 {
        const saved = make(n) catch |err| switch (err) {
            error.Canceled => |e| return e,
            else => |e| e,
        };
        if (saved) |item| return if (item.n == 0x100000007) 42 else 0 else |e| switch (e) {
            error.Dropped => return 11,
            error.Full => return 13,
            error.Short => return 17,
        }
    }
    pub fn start() u8 {
        if (run(1) != error.Canceled) return 1;
        if ((run(2) catch unreachable) != 11) return 2;
        if ((run(3) catch unreachable) != 13) return 3;
        if ((run(4) catch unreachable) != 17) return 4;
        return run(0) catch unreachable;
    }
}.start, 42 };

pub const case_2936 = .{ struct {
    const Scope = struct {
        const Tag = enum(u8) { a = 4, b = 9 };
    };
    const R = struct {
        const base_tag: Scope.Tag = .b;
    };
    fn is(x: Scope.Tag, comptime T: type) bool {
        return x == T.base_tag;
    }
    pub fn start() u8 {
        return if (is(.b, R) and !is(.a, R)) 42 else 0;
    }
}.start, 42 };

pub const case_2937 = .{ struct {
    fn seed() u32 {
        return 7;
    }
    fn add(comptime T: type, comptime a: T, b: T) T {
        return a + b;
    }
    fn build() [3]u32 {
        var arr: [3]u32 = undefined;
        const a = seed();
        for (0..3) |i| arr[i] = add(u32, a, @intCast(i));
        return arr;
    }
    const values = build();
    pub fn start() u32 {
        return values[0] * 100 + values[1] * 10 + values[2];
    }
}.start, 789 };

pub const case_2938 = .{ struct {
    fn at(comptime T: type, comptime end: T, xs: [:end]const T, i: usize) T {
        return xs[i];
    }
    pub fn start() u8 {
        return at(u8, 42, &.{5}, 1);
    }
}.start, 42 };

pub const case_2939 = .{ struct {
    const U = union(enum) {
        n: u8,
        other: *const u16,
        inline fn init(x: ?*const u16) U {
            if (x) |ptr| return .{ .other = ptr };
            return .{ .n = 42 };
        }
    };
    pub fn start() u8 {
        const a: u16 = 513;
        const x: U = .init(&a);
        return @intCast(x.other.* >> 8);
    }
}.start, 2 };

pub const case_2940 = .{ struct {
    fn probe(x: u8) u8 {
        var v: @Vector(8, u8) = @splat(x);
        v[7] = 0;
        const masked = v & @as(@Vector(8, u8), @splat(15));
        v[7] = x;
        return @bitCast(masked == @as(@Vector(8, u8), @splat(15)));
    }
    pub fn main() u8 {
        return probe(255);
    }
}.main, 127 };

pub const case_2941 = .{ struct {
    fn value() error{}!usize {
        return 42;
    }
    pub fn start() usize {
        return value() catch |err| switch (err) {};
    }
}.start, 42 };

pub const case_2942 = .{ struct {
    pub fn probe() u8 {
        var x: u5 = 17;
        _ = &x;
        const a = packed struct {
            hi: u5,
            lo: u3,
            fn read(self: @This()) u8 {
                return self.hi + @bitOffsetOf(@This(), "hi");
            }
        }{ .lo = 5, .hi = x };
        const b = packed struct {
            lo: u3,
            hi: u5,
            fn read(self: @This()) u8 {
                return self.lo;
            }
        }{ .lo = 5, .hi = x };
        if (@TypeOf(a) == @TypeOf(b)) return 0;
        if (@bitOffsetOf(@TypeOf(b), "hi") != 3) return 1;
        return a.read() + b.read();
    }
}.probe, 22 };

pub const case_2943 = .{ struct {
    const Uri = []const u8;
    const Kind = enum(u32) { File = 1, Module = 2, Big = 300, _ };
    const Loc = struct { a: u32, s: []const u8 = "zz" };
    const P = struct { uri: ?Uri = null, kinds: ?[]const Kind = null, locs: ?[]const Loc = null };
    fn get(comptime T: type, n: u32) error{Bad}!T {
        switch (@typeInfo(T)) {
            .optional => |o| {
                if (n == 0) return null;
                return try get(o.child, n);
            },
            .pointer => |p| {
                if (n == 9) return error.Bad;
                if (p.child == u8) return "abcdef"[0..n];
                return if (p.child == Kind) &.{ .Big, .File } else &.{ .{ .a = 5 }, .{ .a = 6 } };
            },
            else => comptime unreachable,
        }
    }
    fn fill(comptime T: type, n: u32) error{Bad}!T {
        var r: T = undefined;
        inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, F| @field(r, name) = try get(F, n);
        return r;
    }
    pub fn start() u32 {
        const p = fill(P, 3) catch return 1;
        const kinds = p.kinds.?;
        const locs = p.locs.?;
        if (p.uri.?.len != 3 or kinds.len != 2 or kinds[0] != .Big or kinds[1] != .File) return 2;
        if (locs.len != 2 or locs[1].s.len != 2) return 3;
        return 31 + locs[0].a + locs[1].a;
    }
}.start, 42 };

pub const case_2944 = .{ struct {
    pub fn start() u8 {
        comptime var a: []const u8 = "abc";
        a.len = undefined;
        return a.ptr[1];
    }
}.start, 98 };

pub const case_2945 = .{ struct {
    const Mode = enum { checked, trusted };
    const Errors = error{Invalid};
    fn read(comptime mode: Mode) (switch (mode) {
        .checked => Errors,
        .trusted => error{},
    })!usize {
        if (mode == .checked) return error.Invalid;
        return 40;
    }
    pub fn start() usize {
        const a = read(.trusted) catch unreachable;
        const b = read(.checked) catch 2;
        return a + b;
    }
}.start, 42 };

pub const case_2946 = .{ struct {
    noinline fn last(comptime T: type, comptime a: T, comptime b: T, comptime c: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, d: T, x: T) T {
        return a + b + c + d + x;
    }
    pub fn start() u8 {
        return last(u8, 1, 2, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 32);
    }
}.start, 42 };

pub const case_2947 = .{ struct {
    const Slot = struct { value: ?*const u8, id: u8 };
    fn run(n: usize) u8 {
        var data = [_]u8{ 5, 9 };
        var slots = [_]Slot{ .{ .value = null, .id = 0 }, .{ .value = null, .id = 0 } };
        for (data[0..n], slots[0..n]) |*p, *slot| {
            slot.* = .{ .value = p, .id = p.* + 2 };
        }
        data[0] = 11;
        var total: u8 = 0;
        for (slots[0..n]) |*slot| total = total * 2 + slot.value.?.* + slot.id;
        return total;
    }
    pub fn main() u8 {
        return run(2);
    }
}.main, 56 };

pub const case_2948 = .{ struct {
    pub fn start() u8 {
        const S = struct { u: union(enum(u1)) { a: void, b: void } = .{ .b = {} }, x: u8 = 41 };
        const s: S = .{};
        if (@sizeOf(S) != 2 or s.u == .a or s.u != .b) return 0;
        return s.x + @as(u8, @backingInt(s.u));
    }
}.start, 42 };

pub const case_2949 = .{ struct {
    const Mode = enum { first, second };
    fn pair(mode: Mode) error{Bad}!struct { u8, u32 } {
        return .{
            switch (mode) {
                .first => 7,
                .second => 11,
            },
            switch (mode) {
                .first => 65537,
                .second => 513,
            },
        };
    }
    fn read(mode: Mode) error{Bad}!u32 {
        const a, const b = try pair(mode);
        return a + b;
    }
    pub fn start() u32 {
        const first = read(.first) catch return 0;
        return first + (read(.second) catch return 0);
    }
}.start, 66068 };

pub const case_2950 = .{ struct {
    const R = struct { n: u8 };
    const U = union(enum) { data: *R, none };
    fn touch(p: *U) void {
        _ = p;
    }
    fn Tuple() type {
        var types: [2]type = undefined;
        types[0] = U;
        types[1] = u8;
        return @Tuple(&types);
    }
    pub fn start() u8 {
        var a = R{ .n = 11 };
        var u = U{ .data = &a };
        touch(&u);
        const T = Tuple();
        var t = T{ u, 1 };
        t[1] = 2;
        u = .none;
        a.n = 40;
        return t[0].data.n + t[1];
    }
}.start, 42 };

pub const case_2951 = .{ struct {
    fn Width(comptime items: []const u8) type {
        var n: usize = 0;
        for (items) |item| {
            if (item == 0) continue;
            n += 1;
        }
        return [n]u8;
    }
    fn Box(comptime items: []const u8) type {
        return struct { bytes: Width(items) };
    }
    fn size(x: u8) u8 {
        return x + @sizeOf(Box(&.{ 1, 0, 2 }));
    }
    pub fn start() u8 {
        return size(40);
    }
}.start, 42 };

pub const case_2952 = .{ struct {
    const Full = struct {
        const T = u64;
    };
    const Wide = struct {
        const T = u128;
    };
    fn matches(comptime tables: anytype, comptime T: type) bool {
        if (@TypeOf(tables) != *const type) return false;
        return tables.T == T;
    }
    fn check(comptime T: type) bool {
        const tables = switch (T) {
            u64 => &Full,
            u128 => &Wide,
            else => unreachable,
        };
        if (tables == &Full) return matches(tables, T) and tables.* == Full;
        return matches(tables, T) and tables.* == Wide;
    }
    pub fn start() u8 {
        if (!check(u64) or !check(u128)) return 1;
        return 42;
    }
}.start, 42 };

pub const case_2953 = .{ struct {
    fn Box(comptime n: u16) type {
        return packed struct(Word) {
            const Word = @Int(.unsigned, n);
            word: Word,
        };
    }
    fn size(comptime T: type) u8 {
        return @sizeOf(T);
    }
    pub fn start() u8 {
        return size(Box(64)) + size(Box(65)) + size(Box(127)) + size(Box(128));
    }
}.start, 56 };

pub const case_2954 = .{ struct {
    fn rows(x: u16) [2]@Vector(3, u16) {
        return .{ .{ x, 3, 5 }, .{ 7, 11, x + 1 } };
    }
    fn copy(x: [2]@Vector(3, u16)) [2]@Vector(3, u16) {
        return x;
    }
    pub fn start() u8 {
        var r = rows(13);
        const a = copy(r);
        r[0] = .{ 29, 31, 37 };
        const b = comptime copy(rows(17));
        if (@intFromPtr(a[0..]) % 16 != 0 or @intFromPtr(b[0..]) % 16 != 0) return 1;
        if (@intFromPtr(a[1..]) - @intFromPtr(a[0..]) != 16) return 2;
        if (a[0][0] != 13 or a[0][1] != 3 or a[0][2] != 5) return 3;
        if (a[1][0] != 7 or a[1][1] != 11 or a[1][2] != 14) return 4;
        return @intCast(b[0][0] + b[1][2] * 2 + r[0][2]);
    }
}.start, 90 };

pub const case_2955 = .{ struct {
    const Data = struct { bytes: ?[]align(8) const u8 };
    fn read(d: *Data) u8 {
        if (d.bytes) |m| return byte(m);
        return 1;
    }
    pub fn start() u8 {
        var a align(8) = [_]u8{ 1, 41 };
        var d = Data{ .bytes = &a };
        var e = Data{ .bytes = null };
        return read(&d) + read(&e);
    }
    fn byte(bytes: []align(8) const u8) u8 {
        return bytes[1];
    }
}.start, 42 };

pub const case_2956 = .{ struct {
    pub fn probe() u32 {
        const P = packed struct {
            low: f32,
            flag: bool,
            x: f32,
            high: f32,
            fn update(self: *@This()) void {
                self.x += 2.5;
                self.high += self.x;
            }
        };
        var p: P = undefined;
        p.low = -0.0;
        p.flag = true;
        p.x = -1.5;
        p.high = 3.0;
        p.update();
        if (!p.flag or @as(u32, @bitCast(p.low)) != 0x80000000) return 0;
        return @bitCast(p.high);
    }
}.probe, 1082130432 };

pub const case_2957 = .{ struct {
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
    const B = Make(u8, .{ .mask = 3, .flip = true, .seed = 10 });
}.start, 27 };

pub const case_2958 = .{ struct {
    const U = union(enum) { a: u32, b: bool };
    const V = union(enum) { a: u32, b: bool };
    const Bare = union { i: u32, f: f32 };
    const Alias = V;
    const Nested = union(enum) { v: V, u: U };
    const Body = union(enum) { u: U, v: V, bare: Bare, nested: Nested, n: u32, none };
    fn read(body: Body, seen: *u32) u32 {
        seen.* += 1;
        switch (body) {
            inline .v, .nested, .u, .bare => |value, tag| switch (@TypeOf(value)) {
                U => switch (value) {
                    .a => |x| return x + 1,
                    .b => |x| return if (x) 7 else 8,
                },
                Nested => switch (value) {
                    inline else => |inner| switch (@TypeOf(inner)) {
                        U => return 20,
                        Alias => return 21,
                        else => return 0,
                    },
                },
                Alias => return if (tag == .v) 30 else 0,
                else => return 40,
            },
            inline else => |value| return switch (@TypeOf(value)) {
                void => 50,
                U, V => 0,
                else => value,
            },
        }
    }
    pub fn start() u32 {
        var seen: u32 = 0;
        if (read(.{ .u = .{ .a = 5 } }, &seen) != 6) return 101;
        if (read(.{ .u = .{ .b = true } }, &seen) != 7) return 102;
        if (read(.{ .v = .{ .a = 5 } }, &seen) != 30) return 103;
        if (read(.{ .bare = .{ .i = 5 } }, &seen) != 40) return 104;
        if (read(.{ .nested = .{ .u = .{ .a = 5 } } }, &seen) != 20) return 105;
        if (read(.{ .nested = .{ .v = .{ .a = 5 } } }, &seen) != 21) return 106;
        if (read(.none, &seen) != 50) return 107;
        if (read(.{ .n = 9 }, &seen) != 9) return 108;
        return seen;
    }
}.start, 8 };

pub const case_2959 = .{ struct {
    const Config = struct { limit: usize };
    fn Table(comptime config: Config) type {
        return struct {
            const bound = config.limit;
            const Entry = struct {
                n: usize,
                fn count(self: *Entry) usize {
                    var len: usize = 0;
                    while (len < bound and len < self.n) len += 1;
                    return len + @sizeOf(Entry) + @alignOf(Entry);
                }
            };
            fn run(_: @This()) usize {
                var e: Entry = .{ .n = 8 };
                return e.count();
            }
        };
    }
    pub fn start() usize {
        const t: Table(.{ .limit = 5 }) = .{};
        const u: Table(.{ .limit = 10 }) = .{};
        return t.run() * 10 + u.run();
    }
}.start, 234 };

pub const case_2960 = .{ struct {
    const Exactness = enum { inexact, exact };
    const Number = struct {
        zero: bool,
        fn pair(self: Number, comptime Float: type) struct { Float, Exactness } {
            if (self.zero) return .{ 0.0, .exact };
            return .{ 1.5, .inexact };
        }
    };
    pub fn start() u32 {
        const n: Number = .{ .zero = false };
        const result = n.pair(f32);
        if (result[0] != 1.5 or result[1] != .inexact) return 1;
        const zero: Number = .{ .zero = true };
        const wide = zero.pair(f64);
        if (wide[0] != 0.0 or wide[1] != .exact) return 2;
        return 42;
    }
}.start, 42 };

pub const case_2961 = .{ struct {
    const Input = union(enum) { n: u8, skip };
    const Errors = error{Invalid};
    noinline fn parse(comptime T: type, offset: u8, input: Input) Errors!T {
        return switch (input) {
            .n => |n| n + offset,
            .skip => error.Invalid,
        };
    }
    pub fn start() u8 {
        _ = parse(u8, 1, .skip) catch return parse(u8, 2, .{ .n = 40 }) catch 3;
        return 4;
    }
}.start, 42 };

pub const case_2962 = .{ struct {
    fn pick(a: bool, b: bool) u32 {
        var n: u32 = 1;
        var v: u32 = out: {
            if (a) {
                n += 2;
                if (b) {
                    n += 4;
                    break :out undefined;
                }
                n += 8;
                break :out n;
            }
            if (b) {
                n += 16;
                break :out undefined;
            }
            break :out @as(u16, 23);
        };
        if (b) v = 0;
        return n + v;
    }
    pub fn start() u32 {
        if (pick(true, true) != 7 or pick(true, false) != 22) return 1;
        if (pick(false, true) != 17) return 2;
        return pick(false, false);
    }
}.start, 24 };

pub const case_2963 = .{ struct {
    const Pair = struct {
        a: u8,
        b: u8,
        fn init(n: u8) Pair {
            return .{ .a = n, .b = n + (1) };
        }
        fn get(self: Pair) u8 {
            return self.a + self.b;
        }
    };
    fn make(n: u8) Pair {
        return Pair.init(n);
    }
    const first = Pair.init(3);
    const second: Pair = make(first.get());
    pub fn start() u8 {
        return second.get() + first.get();
    }
}.start, 22 };

pub const case_2964 = .{ struct {
    var n: u8 = 0;
    fn next() u8 {
        n += 1;
        return n;
    }
    const N = struct {
        fn more() u8 {
            n += 1;
            return n;
        }
    };
    pub fn start() u8 {
        n = 0;
        const x: u8 = switch (next()) {
            1 => 5,
            else => 6,
        };
        const y: u8 = switch (N.more()) {
            2 => 3,
            else => 4,
        };
        return x * 20 + y * 10 + n;
    }
}.start, 132 };

pub const case_2965 = .{ struct {
    const Card = struct { items: []const Item };
    const Item = struct { id: usize, code: *const [3]u8 };
    const card = Card{ .items = &[_]Item{
        .{ .id = 2, .code = "abc" },
        .{ .id = 5, .code = "d!f" },
    } };
    fn score(id: usize, code: [3]u8) usize {
        return id * code[1];
    }
    pub fn start() usize {
        const a = card.items;
        const b = card.items;
        if (a.ptr != b.ptr) return 0;
        var total: usize = 0;
        for (card.items) |item| total += score(item.id, item.code.*);
        return total;
    }
}.start, 361 };

pub const case_2966 = .{ struct {
    const Node = struct { value: u8 };
    const Heads = struct { ptr: ?*Node };
    pub fn start() u8 {
        var heads = Heads{ .ptr = null };
        clear(&heads);
        return 0;
    }
    fn clear(h: *Heads) void {
        for ([_]*?*Node{&h.ptr}) |slot| slot.* = null;
    }
}.start, 0 };

pub const case_2967 = .{ struct {
    const Entry = struct { n: usize, mark: usize };
    const Other = struct { n: usize, mark: usize };
    fn view(xs: []Entry, fail: bool) error{Missing}![]Entry {
        if (fail) return error.Missing;
        return xs;
    }
    fn read(xs: []Entry, fail: bool) usize {
        const list = view(xs, fail) catch return 7;
        for (list) |item| if (item.mark < item.n) return 0;
        for (list) |*item| item.mark += item.n;
        return list.len;
    }
    pub fn start() usize {
        var entries = [_]Entry{ .{ .n = 3, .mark = 4 }, .{ .n = 5, .mark = 28 } };
        const a = read(&entries, true);
        const b = read(&entries, false);
        return a + b + entries[1].mark;
    }
}.start, 42 };

pub const case_2968 = .{ struct {
    fn loop(comptime S: type, p: *S) u8 {
        switch (@typeInfo(S)) {
            .@"struct" => |info| {
                inline for (info.field_types, info.field_names) |T, name| {
                    switch (@typeInfo(T)) {
                        .@"struct" => return use(T, &@field(p, name)),
                        else => {},
                    }
                }
            },
            else => {},
        }
        return 0;
    }
    pub fn start() u8 {
        var p = P{ .x = 1, .y = 42 };
        return loop(P, &p);
    }
    fn Scale(comptime T: type) fn (anytype) T {
        switch (@typeInfo(T)) {
            .int => return (struct {
                pub fn scale(v: anytype) T {
                    return @intCast(v);
                }
            }).scale,
            else => unreachable,
        }
    }
    fn Methods(comptime Owner: type, comptime Elem: type) type {
        const word = Scale(Elem);
        const flag = Elem != void;
        const other = Scale(u16);
        return packed struct(u0) {
            const Self = @This();
            comptime {
                if (@FieldType(Owner, "methods") != Self) @compileError("wrong");
            }
            pub fn size() usize {
                return @sizeOf(Owner) + word(1) + @intFromBool(flag) + other(1);
            }
        };
    }
    fn Pair(comptime T: type) type {
        return extern struct { methods: Methods(@This(), T) = .{}, x: T, y: T };
    }
    const P = Pair(u8);
    fn use(comptime T: type, p: *T) u8 {
        p.* = @bitCast(@byteSwap(@as(u0, @bitCast(p.*))));
        return 42;
    }
}.start, 42 };

pub const case_2969 = .{ struct {
    fn nil(x: @TypeOf(null)) @TypeOf(null) {
        return x;
    }
    fn undef(comptime x: @TypeOf(undefined)) @TypeOf(undefined) {
        return x;
    }
    fn zero(x: u0) u8 {
        return @as(u8, 42) + x;
    }
    pub fn start() u8 {
        if (@TypeOf(nil(null)) != @TypeOf(null)) return 1;
        const v = comptime undef(undefined);
        if (@TypeOf(v) != @TypeOf(undefined)) return 2;
        return zero(v);
    }
}.start, 42 };

pub const case_2970 = .{ struct {
    pub fn main() usize {
        var bytes = [_]u8{ 1, 2, 3, 4, 5, 6 };
        const pairs: [][2]u8 = @ptrCast(&bytes);
        const triples: [][3]u8 = @ptrCast(pairs);
        const again: [][2]u8 = @ptrCast(triples);
        return triples.len * 10 + again.len;
    }
}.main, 23 };

pub const case_2971 = .{ struct {
    const F = struct { kind: union(enum) { one, many: u32 } };
    fn get(f: *const F, i: u32) !u32 {
        const n: u32 = switch (f.kind) {
            .one => single: {
                if (i != 0) {
                    return error.Range;
                }
                break :single 0;
            },
            .many => |len| multi: {
                if (i >= len) {
                    return error.Range;
                }
                break :multi i + 1;
            },
        };
        return n;
    }
    pub fn start() u32 {
        const a = get(&.{ .kind = .one }, 1) catch 10;
        const b = get(&.{ .kind = .{ .many = 32 } }, 31) catch 0;
        return a + b;
    }
}.start, 42 };

pub const case_2972 = .{ struct {
    fn id(comptime T: type, x: T) T {
        return x;
    }
    pub fn start() u32 {
        return id(u8, 3) + id(u16, 530) - 500 + id(u8, 9);
    }
}.start, 42 };

pub const case_2973 = .{ struct {
    const Loc = struct { x: u32 };
    const Token = union(enum) { skip, tag: Loc };
    const It = struct {
        n: u32 = 0,
        name: Loc = undefined,
        fn next(it: *It) ?Token {
            it.n += 1;
            if (it.n == 1) return .skip;
            if (it.n == 2) return .{ .tag = .{ .x = 42 } };
            return null;
        }
    };
    fn make() It {
        var it: It = .{};
        it.name = while (it.next()) |tok| {
            if (tok == .tag) break tok.tag;
        } else unreachable;
        return it;
    }
    pub fn start() u32 {
        return make().name.x;
    }
}.start, 42 };

pub const case_2974 = .{ struct {
    const E = error{Empty};
    fn Buffer(comptime n: usize) type {
        return struct { data: [n]u8 = undefined, len: usize = 0 };
    }
    fn read(comptime T: type, bytes: []const u8) E!T {
        if (bytes.len == 0) return error.Empty;
        return .{ .bytes = bytes, .buf = .{ .len = bytes.len } };
    }
    pub fn start() u8 {
        const a = read(struct { bytes: []const u8, buf: Buffer(16) }, "(") catch return 1;
        const b = read(struct { bytes: []const u8, buf: Buffer(16) }, "ab") catch return 2;
        if (@TypeOf(a) == @TypeOf(b)) return 3;
        if (b.buf.len != 2) return 4;
        if (read(@TypeOf(a), "")) |_| return 5 else |err| if (err != error.Empty) return 6;
        return a.bytes[0] + 2;
    }
}.start, 42 };

pub const case_2975 = .{ struct {
    const Handle = struct { context: *anyopaque };
    const Row = struct {
        bytes: []const u8,
        value: u8,
        inline fn visit(row: *Row, h: Handle) error{Empty}!void {
            const extra: *u8 = @ptrCast(h.context);
            if (row.bytes.len == 0) return error.Empty;
            row.value = row.bytes[0] + extra.*;
        }
    };
    const Table = struct { rows: [3]Row, len: usize };
    fn read(bytes: []const u8, h: Handle) error{Empty}!Table {
        var table: Table = .{ .rows = undefined, .len = 2 };
        table.rows[0] = .{ .bytes = bytes, .value = 0 };
        const rest = bytes[1..];
        table.rows[1] = .{ .bytes = rest, .value = 1 };
        for (table.rows[0..table.len]) |*r| try r.visit(h);
        return table;
    }
    pub fn start() u8 {
        var extra: u8 = 3;
        const result = read(&.{ 11, 25 }, .{ .context = &extra }) catch return 1;
        return result.rows[0].value + result.rows[1].value;
    }
}.start, 42 };

pub const case_2976 = .{ struct {
    const Entry = extern struct { tag: u8 };
    fn find(n: usize, first: ?*Entry, second: ?*Entry) u8 {
        const found = search: {
            var i: usize = 0;
            while (i < n) : (i += 1) {
                switch (i) {
                    1 => {
                        if (first) |item| {
                            if (item.tag == 0) return 59;
                            break :search second;
                        }
                    },
                    2 => {
                        if (second) |_| break :search first;
                    },
                    else => {},
                }
            }
            return 3;
        };
        const entry = found orelse return 7;
        return entry.tag;
    }
    pub fn start() u8 {
        var a: Entry = .{ .tag = 11 };
        var b: Entry = .{ .tag = 25 };
        return find(0, &a, &b) + find(2, &a, &b) + find(3, null, &b) + find(3, &a, null);
    }
}.start, 42 };

pub const case_2977 = .{ struct {
    pub fn answer() u8 {
        const U = union(enum) { a: u8, b: u8, c: u16 };
        const S = struct {
            fn read(u: U) u8 {
                switch (u) {
                    .a, .b => |v, t| return if (t == .b) v else 0,
                    else => |x, t| return if (t == .c) @intCast(x.c) else 0,
                }
            }
        };
        return S.read(.{ .b = 29 }) + S.read(.{ .c = 13 });
    }
}.answer, 42 };

pub const case_2978 = .{ struct {
    fn write(p: *const *const u32, n: u32) void {
        const dest: *u32 = @constCast(p.*);
        dest.* = n;
    }
    fn run() u32 {
        var a: u32 = 1;
        var b: u32 = 2;
        const pa = &a;
        const pb = &b;
        write(&pa, 3);
        write(&pb, 5);
        write(&pa, 7);
        return a * 10 + b;
    }
    pub fn start() u32 {
        return run() + comptime run();
    }
}.start, 150 };

pub const case_2979 = .{ struct {
    var events: usize = 0;
    fn mark(id: usize) usize {
        events = events * 10 + id;
        return events;
    }
    pub fn start() u8 {
        {
            defer _ = mark(9);
            inline for (1..6) |i| {
                defer _ = mark(i);
                if (i == 2) continue;
                if (i == 3) {
                    break;
                }
                _ = mark(4);
            }
            _ = mark(5);
        }
        return @intFromBool(events == 412359);
    }
}.start, 1 };

pub const case_2980 = .{ struct {
    const Named = struct { n: u32, s: []const u8 };
    fn tail(v: []const u8) []const u8 {
        return v[1..];
    }
    fn name(v: []const u8) Named {
        return .{ .n = 2, .s = v[1..] };
    }
    fn rest(v: Named) []const u8 {
        return tail(v.s);
    }
    fn known(comptime v: []const u8) usize {
        return v.len;
    }
    pub fn start() u8 {
        const a: [4]u8 = .{ 7, 8, 9, 10 };
        const b: [4]u8 = .{ 7, 8, 9, 10 };
        const p = comptime tail(&a);
        const q = comptime tail(&b);
        if (p.ptr != a[1..].ptr or q.ptr != b[1..].ptr) return 1;
        const f = comptime tail(&file);
        if (f.ptr != file[1..].ptr) return 2;
        const r = comptime name(&b);
        if (r.s.ptr != q.ptr or known(r.s) != 3) return 3;
        const t = comptime rest(r);
        if (t.ptr != b[2..].ptr or t.len != 2) return 4;
        const g = comptime name(&file);
        if (g.s.ptr != f.ptr) return 5;
        return f[0] + g.s[1];
    }
    const file: [3]u8 = .{ 7, 30, 3 };
}.start, 33 };

pub const case_2981 = .{ struct {
    var op: ?*const fn (u8) u8 = null;
    fn run() u8 {
        return op.?(11);
    }
    pub fn start() u8 {
        op = step;
        return run();
    }
    fn step(x: u8) u8 {
        return x + 7;
    }
}.start, 18 };

pub const case_2982 = .{ struct {
    fn View(comptime T: type) type {
        return struct {
            fn second(xs: []const T) T {
                return xs[1];
            }
            fn put(xs: []T) void {
                xs[1] = 0x81234567;
            }
        };
    }
    const Bytes = View(u8);
    const Words = View(u32);
    pub fn main() u8 {
        var a = [_]u32{ 11, 22, 33 };
        Words.put(&a);
        if (a[0] != 11 or a[2] != 33) return 1;
        if (Bytes.second(&[_]u8{ 7, 13 }) != 13) return 2;
        if (Words.second(&a) != 0x81234567) return 3;
        return 0;
    }
}.main, 0 };

pub const case_2983 = .{ struct {
    fn view(a: *align(8) [12]u8) error{Absent}!*align(8) const [3][4]u8 {
        return @ptrCast(a);
    }
    pub fn start() u8 {
        var a: [12]u8 align(8) = undefined;
        a[6] = 37;
        const p = view(&a) catch return 1;
        if (@typeInfo(@TypeOf(&p[0])).pointer.attrs.@"align" != 8) return 2;
        if (@typeInfo(@TypeOf(&p[1])).pointer.attrs.@"align" != 4) return 3;
        return p[1][2];
    }
}.start, 37 };

pub const case_2984 = .{ struct {
    fn Inner(comptime T: type) type {
        return struct {
            item: T,
            pub const capacity = 42;
        };
    }
    fn Table(comptime T: type) type {
        return struct {
            const Child = Inner(T);
            child: Child,
        };
    }
    pub fn start() u32 {
        const t: Table(u32) = .{ .child = .{ .item = 17 } };
        return @TypeOf(t).Child.capacity;
    }
}.start, 42 };

pub const case_2985 = .{ struct {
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
    pub fn start() u8 {
        var item = Item.init(39);
        return run(read, .{ &item, 3 });
    }
}.start, 42 };

pub const case_2986 = .{ struct {
    const U = union(enum) { a: u32, b: u8, c };
    fn early(id: u32, u: U) u32 {
        const opt = blk: {
            if (id > 2) {
                if (id == 4) break :blk null;
            }
            break :blk u;
        };
        if (opt) |v| return num(v);
        return 5;
    }
    fn late(id: u32, u: U) u32 {
        const opt = blk: {
            if (id > 2) {
                if (id == 4) break :blk u;
            }
            break :blk null;
        };
        if (opt) |v| return num(v);
        return 5;
    }
    fn num(u: U) u32 {
        return switch (u) {
            .a => |n| n,
            .b => |n| n,
            .c => 9,
        };
    }
    pub fn start() u8 {
        if (early(4, .{ .b = 11 }) != 5 or late(4, .{ .b = 11 }) != 11) return 1;
        return @intCast(early(3, .{ .b = 11 }) + early(1, .{ .a = 17 }) + late(3, .{ .b = 11 }) + late(4, .c));
    }
}.start, 42 };

pub const case_2987 = .{ struct {
    const E = enum(u8) { a = 5, b = 31 };
    const Other = enum(u8) { a = 5, b = 31 };
    fn pick(fail: bool) R {
        if (fail) return error.Lost;
        return E.b;
    }
    fn forward(fail: bool) error{ Oops, Lost }!E {
        return try pick(fail);
    }
    pub fn start() u8 {
        const x = forward(false) catch return 1;
        _ = forward(true) catch |err| return if (err == error.Lost) @backingInt(x) else 2;
        return 3;
    }
    const R = error{ Oops, Lost }!E;
}.start, 31 };

pub const case_2988 = .{ struct {
    const Row = extern struct { a: u32, b: u32, name: [8]u8 align(8) };
    fn root(dest: *Row, src: *align(1) const Row) void {
        dest.* = .{ .a = src.a, .b = src.b, .name = src.name };
    }
    fn unpack(bytes: []const u8, out: *[3]Row) u32 {
        var i: usize = 1;
        const body = bytes[i..][0 .. 3 * @sizeOf(Row)];
        i += body.len;
        const rows: []align(1) const Row = @ptrCast(body);
        root(&out[0], &rows[0]);
        const rest = out[1..][0..2];
        @memcpy(rest, rows[1..][0..2]);
        return @intCast(i);
    }
    pub fn start() u8 {
        var bytes: [49]u8 = undefined;
        for (&bytes, 0..) |*b, i| b.* = @intCast(i);
        var out: [3]Row = undefined;
        if (unpack(&bytes, &out) != 49) return 1;
        if (out[1].a != 0x14131211 or out[0].b != 0x08070605) return 2;
        return out[2].name[1] + out[0].name[7] - out[1].name[0] + 9;
    }
}.start, 42 };

pub const case_2989 = .{ struct {
    const T = struct { n: u32 };
    fn pick(k: u8, x: ?*T, y: ?*const T) ?*const T {
        const e = sw: switch (k) {
            0 => break :sw y,
            1 => break :sw x,
            9 => continue :sw 1,
            else => break :sw null,
        };
        return e;
    }
    pub fn start() u32 {
        var x: T = .{ .n = 20 };
        const y: T = .{ .n = 21 };
        const p = pick(9, &x, &y).?;
        x.n += 1;
        if (pick(0, &x, null) != null or pick(2, &x, &y) != null) return 1;
        return p.n + pick(0, &x, &y).?.n;
    }
}.start, 42 };

pub const case_2990 = .{ struct {
    fn Map(comptime V: type) type {
        return struct {
            const Entry = struct { value_ptr: *V };
        };
    }
    pub fn start() u8 {
        const A = Map(u32);
        const B = Map(i32);
        if (@FieldType(A.Entry, "value_ptr") != *u32) return 1;
        if (@FieldType(B.Entry, "value_ptr") == *u32) return 2;
        return 42;
    }
}.start, 42 };

pub const case_2991 = .{ struct {
    const Holder = struct {
        const Inner = struct { a: u8 };
        const View = struct {
            nested: Holder.Inner,
            number: *f32,
            flag: *bool,
            fn init(number: *f32, flag: *bool) @This() {
                return .{ .nested = undefined, .number = number, .flag = flag };
            }
        };
    };
    pub fn start() u8 {
        var n: f32 = 17;
        var b = false;
        const view = Holder.View.init(&n, &b);
        view.number.* = 42;
        view.flag.* = true;
        if (!b) return 1;
        return @intFromFloat(n);
    }
}.start, 42 };

pub const case_2992 = .{ struct {
    const N = struct {
        pub fn Make(comptime T: type) type {
            return union(enum) { a: T };
        }
        pub fn Other(comptime T: type) type {
            return union(enum) { a: T };
        }
    };
    const O = struct {
        const M = struct {
            pub fn Make(comptime T: type) type {
                return union(enum) { a: T };
            }
            pub fn Other(comptime T: type) type {
                return union(enum) { a: T };
            }
        };
    };
    const A = O.M;
    fn pick(comptime T: type) u8 {
        return switch (A.Make(T)) {
            A.Other(u8) => 3,
            A.Make(u16) => 2,
            A.Make(u8) => 1,
            else => 4,
        };
    }
    pub fn start() u8 {
        const x: u8 = switch (A.Make(u8)) {
            A.Other(u8) => 3,
            A.Make(u16) => 2,
            A.Make(u8) => 1,
            else => 4,
        };
        return x * 125 + pick(u8) * 25 + pick(u16) * 5 + pick(i8);
    }
}.start, 164 };

pub const case_2993 = .{ struct {
    pub fn main() u8 {
        const a = [_]u32{42};
        const xs: []const u32 = &a;
        const p: []const u16 = @ptrCast(xs);
        return @intCast(p[0] + p[1]);
    }
}.main, 42 };

pub const case_2994 = .{ struct {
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
        const b = bind(Item{ .n = 40 }, .read);
        return b.get();
    }
    const Item = struct {
        n: u8,
        pub fn read(x: @This()) u8 {
            return x.n + 3;
        }
    };
}.start, 43 };

pub const case_2995 = .{ struct {
    fn pick(comptime n: u8) u8 {
        const row = switch (n) {
            0 => [_]u8{1} ++ [_]u8{ 2, 3 },
            1 => [_]u8{n} ++ [_]u8{3} ++ [_]u8{4},
            else => [_]u8{ 4, 5 } ++ [_]u8{6},
        };
        return row[0] + 2 * row[1] + 3 * row[2];
    }
    pub fn answer() u8 {
        return pick(0) + 2 * pick(1) + 3 * pick(2);
    }
}.answer, 148 };

pub const case_2996 = .{ struct {
    fn narrow(comptime T: type, x: anytype) ?T {
        if (x > 0x7fffffffffffffffffffffffffffffff) return null;
        return @as(T, @intCast(x));
    }
    fn forward(x: u128) ?i128 {
        return narrow(i128, x);
    }
    fn check(x: u128) i128 {
        if (forward(x)) |ok| return -ok;
        return 42;
    }
    pub fn start() u8 {
        if (check(0) != 0) return 1;
        if (check(0x70000000000000000000000000000013) != -0x70000000000000000000000000000013) return 2;
        return @intCast(check(0x80000000000000000000000000000000));
    }
}.start, 42 };

pub const case_2997 = .{ struct {
    fn init(comptime T: type) T {
        switch (@typeInfo(T)) {
            .@"struct" => |info| {
                var value: T = undefined;
                inline for (info.field_names, info.field_types) |name, Field| {
                    @field(value, name) = init(Field);
                }
                return value;
            },
            .array => |info| return @splat(init(info.child)),
            .int => return @as(T, 0x1000000000000002a),
            else => unreachable,
        }
    }
    fn Item(comptime len: usize) type {
        return struct { data: [len]u128 };
    }
    pub fn start() u8 {
        const a = init(Item(2));
        if (a.data[0] != 0x1000000000000002a or a.data[1] != 0x1000000000000002a) return 1;
        return 42;
    }
}.start, 42 };

pub const case_2998 = .{ struct {
    const Op = struct {
        const Storage = union { free: Node, wide: u64 };
    };
    const Other = union { free: Node, wide: u64 };
    const Node = struct { prev: usize, next: usize };
    fn fill(items: []Op.Storage) void {
        for (items, 0..) |*item, i| item.* = .{ .free = .{ .prev = i, .next = i + 40 } };
        items[items.len - 1].free.prev = 7;
    }
    pub fn start() usize {
        var items: [2]Op.Storage = undefined;
        fill(&items);
        return items[0].free.next + items[1].free.prev;
    }
}.start, 47 };

pub const case_2999 = .{
    struct {
        const X = enum(u4) {
            a,
            b,
            c,
            const first: X = .b;
        };
        const pick: X = .c;
        const xs = [_]X{ .b, X.c, pick, .first };
        const ys = xs ++ [_]X{ .a, .c };
        const zs: [3]X = .{ .c, .a, .b };
        const all = zs ++ ys ++ zs;
        noinline fn at(i: usize) ?X {
            return if (i < all.len) all[i] else null;
        }
        fn find(want: X) usize {
            for (all, 0..) |x, i| if (x == want) return i;
            return 99;
        }
        fn slice(s: []const X) usize {
            var n: usize = 0;
            for (s) |x| n += @backingInt(x);
            return n;
        }
        pub fn start() u8 {
            // all = c a b | b c c b a c | c a b
            var n: usize = all.len; // 12
            n += @backingInt(at(4).?); // 2 -> 14
            n += @intFromBool(at(12) == null); // 15
            n += find(.a) + find(.b); // 1 + 2 -> 18
            n += slice(&all) + slice(xs[1..3]); // 2+0+1+1+2+2+1+0+2+2+0+1=14, 4 -> 36
            n += slice(zs[0..]); // 39
            n += ys.len / 2; // 42
            return @intCast(n);
        }
    }.start,
    42,
};
