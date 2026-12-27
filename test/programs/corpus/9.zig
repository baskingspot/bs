pub const case_5400 = .{ struct {
    const Input = union(enum) { n: u8, skip };
    const Result = union(enum) { value: u8, empty };
    fn parse(input: Input, depth: u8) error{Invalid}!Result {
        if (depth == 0) return switch (input) {
            .n => |n| .{ .value = n },
            .skip => error.Invalid,
        };
        return try descend(input, depth - 1);
    }
    fn descend(input: Input, depth: u8) error{Invalid}!Result {
        return try parse(input, depth);
    }
    pub fn start() u8 {
        const r = parse(.{ .n = 37 }, 2) catch return 1;
        _ = parse(.skip, 3) catch return r.value + 5;
        return 2;
    }
}.start, 42 };

pub const case_5401 = .{ struct {
    fn check(comptime T: type, ctx: anytype, comptime less: fn (@TypeOf(ctx), T, T) bool) u8 {
        return if (less(ctx, 2, 5)) 42 else 1;
    }
    pub fn start() u8 {
        return check(comptime_int, @as(u8, 1), struct {
            fn cmp(_: u8, a: comptime_int, b: comptime_int) bool {
                return a < b;
            }
        }.cmp);
    }
}.start, 42 };

pub const case_5402 = .{ struct {
    fn push(p: *u8, x: u8) void {
        p.* = p.* * 10 + x;
    }
    fn read(p: *u8) u8 {
        return p.*;
    }
    fn run(b: bool, enabled: bool) u8 {
        var n: u8 = 0;
        var x: u8 = 9;
        if (enabled) {
            x = out: {
                if (b) {
                    push(&n, 3);
                    break :out read(&n);
                } else {
                    push(&n, 1);
                    const marker = read(&n);
                    push(&n, 7);
                    break :out read(&n) - marker;
                }
            };
            x += 2;
        }
        return n + x;
    }
    pub fn start() u8 {
        if (run(true, true) != 8 or run(false, false) != 9) return 1;
        return run(false, true);
    }
}.start, 35 };

pub const case_5403 = .{ struct {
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
        _ = q;
        return v.bytes[0];
    }
}.start, 7 };

pub const case_5404 = .{ struct {
    const Item = union(enum) { text: []const u8, bad, end };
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

pub const case_5405 = .{ struct {
    pub fn start() u16 {
        const U = union(enum) { first, small: u8, large: u16, last };
        var u: U = undefined;
        u = .{ .small = 17 };
        const a = switch (u) {
            .first, .last => unreachable,
            .small, .large => |x| x,
        };
        u = .{ .large = 513 };
        const b = switch (u) {
            .first, .last => unreachable,
            .small, .large => |x| x,
        };
        return a + b;
    }
}.start, 530 };

pub const case_5406 = .{ struct {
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
}.conditionOk, 5 };

pub const case_5407 = .{ struct {
    const R = struct { n: u8 };
    fn present(p: ?*R) bool {
        return p != null;
    }
    fn check(on: bool) u8 {
        var r = R{ .n = 2 };
        const p = if (on) &r else null;
        if (present(p) != on) return 0;
        r.n = 41;
        if (p) |ptr| return ptr.n;
        return 2;
    }
    pub fn start() u8 {
        return check(true) + check(false);
    }
}.start, 43 };

pub const case_5408 = .{ struct {
    fn put(out: [][]u8, i: usize, x: []u8) void {
        _ = out;
        _ = i;
        _ = x;
    }
    fn relay(out: [][]u8) void {
        var tmp: [1][]u8 = undefined;
        var bytes = [_]u8{9};
        put(&tmp, 0, &bytes);
        put(out, 0, &bytes);
    }
    pub fn start() u8 {
        var a: [1][]u8 = undefined;
        relay(&a);
        return 7;
    }
}.start, 7 };

pub const case_5409 = .{ struct {
    fn check(comptime S: type, n: S, comptime D: type, expected: D) u8 {
        const x: D = @intCast(n);
        return @intFromBool(x == expected);
    }
    pub fn start() u8 {
        return check(i8, 0, u140, 0);
    }
}.start, 1 };

pub const case_5410 = .{ struct {
    const View = struct { bytes: []const u8 };
    fn fill(text: []const u8, out: []u8) error{Short}!View {
        if (text.len == 0 or out.len < 2) return error.Short;
        out[1] = text[0];
        return .{ .bytes = out[1..2] };
    }
    fn make(comptime text: []const u8) u8 {
        comptime var buf: [3]u8 = undefined;
        const view = comptime fill(text, &buf) catch unreachable;
        return view.bytes[0];
    }
    pub fn start() u8 {
        return comptime make("*");
    }
}.start, 42 };

pub const case_5411 = .{ struct {
    pub fn main() u8 {
        const a = &[_:7]u8{ 8, 9 };
        const xs: [:7]const u8 = a;
        var p: *const [2:7]u8 = &.{ 1, 2 };
        p = xs;
        return p[1] + p[2];
    }
}.main, 16 };

pub const case_5412 = .{ struct {
    fn read(comptime Outer: type, comptime n: type, comptime next: type) u8 {
        const Inner = struct {
            x: u8,
            const k = n;
        };
        const U = union(enum) {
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
        return read(void, []const u8, []const u8) * 10 + read(void, []const u8, []u8);
    }
}.start, 12 };

pub const case_5413 = .{ struct {
    fn read(ptr: anytype) u8 {
        return @intFromFloat(ptr.*);
    }
    fn pass(x: anytype) u8 {
        return read(&x);
    }
    pub fn probe() u8 {
        return pass(@as(f80, 13)) + pass(@as(f128, 7));
    }
}.probe, 20 };

pub const case_5414 = .{ struct {
    const Entry = struct { n: u32, neighbor: u8 };
    fn read(mode: u8) error{ Denied, Unknown, Invalid }!u32 {
        switch (mode) {
            0 => return 23,
            1 => return error.Denied,
            2 => return error.Invalid,
            else => return error.Unknown,
        }
    }
    fn load(result: *Entry, mode: u8) error{ Denied, Unknown }!void {
        result.n = read(mode) catch |err| return switch (err) {
            error.Denied => |e| e,
            else => blk: {
                result.neighbor += 1;
                switch (err) {
                    error.Unknown => |e| break :blk e,
                    else => break :blk error.Denied,
                }
            },
        };
    }
    pub fn start() u8 {
        var result: Entry = .{ .n = 7, .neighbor = 17 };
        if (load(&result, 1)) return 1 else |err| if (err != error.Denied) return 2;
        if (load(&result, 2)) return 3 else |err| if (err != error.Denied) return 4;
        if (load(&result, 3)) return 5 else |err| if (err != error.Unknown) return 6;
        if (result.n != 7) return 7;
        load(&result, 0) catch return 8;
        return @intCast(result.n + result.neighbor);
    }
}.start, 42 };

pub const case_5415 = .{ struct {
    fn size(comptime T: type, ptr: *T) usize {
        const bytes: []align(@alignOf(T)) u8 = @ptrCast(ptr);
        return bytes.len;
    }
    fn first(comptime T: type, items: []T) usize {
        return size(T, &items[0]);
    }
    pub fn start() usize {
        const U = union(enum) { n: u32, empty };
        var arr = [_]U{.empty};
        return first(U, arr[0..]);
    }
}.start, 8 };

pub const case_5416 = .{ struct {
    const Mode = enum {
        never,
        always,
        fn select(self: @This(), val: anytype) ?u21 {
            return switch (self) {
                .never => null,
                .always => val,
            };
        }
    };
    const Options = struct { mode: Mode };
    fn use(o: Options, value: u16) u32 {
        if (o.mode.select(value)) |c| return c;
        return 3;
    }
    pub fn start() u32 {
        return use(.{ .mode = .never }, 9) + use(.{ .mode = .always }, 71);
    }
}.start, 74 };

pub const case_5417 = .{ struct {
    const File = struct { n: u32 };
    const Job = struct { file: File, data: []const []u8 };
    const Message = union(enum) { read: Job, stop };
    const Result = union(enum) { count: usize, stop };
    const Ops = struct { run: *const fn (?*anyopaque, Message) error{Bad}!Result };
    const Handle = struct { ptr: ?*anyopaque, ops: *const Ops };
    const R = struct { h: Handle, file: File, saved: []const []u8 };
    fn run(ctx: ?*anyopaque, msg: Message) error{Bad}!Result {
        _ = ctx;
        return .{ .count = msg.read.data[0][1] + msg.read.file.n };
    }
    fn send(file: File, h: Handle, data: []const []u8) error{Bad}!usize {
        return (try h.ops.run(h.ptr, .{ .read = .{ .file = file, .data = data } })).count;
    }
    fn gather(out: [][]u8, parts: []const []u8) void {
        for (parts, 0..) |buf, i| out[i] = buf;
    }
    fn read(r: *R, data: [][]u8) error{Bad}!usize {
        const h = r.h;
        var scratch: [2][]u8 = undefined;
        gather(&scratch, data);
        const dest = scratch[0..data.len];
        const n = try send(r.file, h, dest);
        return n;
    }
    pub fn start() u8 {
        const ops = Ops{ .run = run };
        var r = R{ .h = .{ .ptr = null, .ops = &ops }, .file = .{ .n = 2 }, .saved = &.{} };
        var bytes = [_]u8{ 7, 40 };
        var parts = [_][]u8{&bytes};
        return @intCast(read(&r, &parts) catch 0);
    }
}.start, 42 };

pub const case_5418 = .{ struct {
    const E = enum(u8) { a = 5, b = 42 };
    fn Table(comptime T: type) type {
        return struct {
            pub fn put(i: anytype, values: []T) void {
                values[i] = .b;
            }
        };
    }
    inline fn read() u8 {
        comptime {
            var values: [2]E = undefined;
            Table(E).put(@as(usize, 1), &values);
            return @backingInt(values[1]);
        }
    }
    pub fn start() u8 {
        return read();
    }
}.start, 42 };

pub const case_5419 = .{ struct {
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
        return check(8);
    }
}.start, 9 };

pub const case_5420 = .{ struct {
    fn probe(x: @Vector(2, i5), n: @Vector(2, u3)) u8 {
        const left = x << if (comptime @as(?u3, 5)) |b| n % @as(@Vector(2, u3), @splat(b)) else n;
        const right = x >> if (comptime @as(?u3, 5)) |b| n % @as(@Vector(2, u3), @splat(b)) else n;
        return if (left[0] == -16 and left[1] == 4 and right[0] == -1 and right[1] == 0) 42 else 1;
    }
    pub fn start() u8 {
        return probe(.{ -3, 1 }, .{ 4, 7 });
    }
}.start, 42 };

pub const case_5421 = .{ struct {
    const offset = 5;
    fn read(comptime n: u8) u8 {
        const c = n + offset;
        const S = struct {
            fn get() u8 {
                return c;
            }
        };
        return S.get();
    }
    pub fn start() u8 {
        const c = offset * 2;
        const S = struct {
            fn get() u8 {
                return c;
            }
        };
        return S.get() + read(3) + read(12);
    }
}.start, 35 };

pub const case_5422 = .{ struct {
    fn Box(comptime n: u8) type {
        return struct {
            pub const size = n;
        };
    }
    const Small = Box(1);
    const Other = Box(3);
    fn Choose(comptime T: type) type {
        const N = switch (T) {
            Small => 1,
            Large => 2,
            else => 3,
        };
        return struct {
            pub const value = N;
        };
    }
    pub fn start() u8 {
        const A = Choose(Small);
        const B = Choose(Large);
        const C = Choose(Other);
        return A.value * 100 + B.value * 10 + C.value;
    }
    const Large = Box(2);
}.start, 123 };

pub const case_5423 = .{ struct {
    fn mix(x: u32, comptime n: u5) u32 {
        return (x << n) | (x >> (32 - @as(u32, n)));
    }
    fn sum() u32 {
        var s: u32 = 0;
        for (0..9000) |i| s +%= mix(@intCast(i), 3);
        return s;
    }
    pub fn start() u32 {
        @setEvalBranchQuota(18001);
        return comptime sum();
    }
}.start, 323964000 };

pub const case_5424 = .{ struct {
    const E = @Enum(u8, .exhaustive, &.{"a"}, &.{7});
    const U = @Union(.auto, E, &.{"a"}, &.{u8}, &@splat(.{}));
    pub fn start() u8 {
        return @intFromBool(@sizeOf(U) != 0);
    }
}.start, 1 };

pub const case_5425 = .{ struct {
    const U = union(enum) { a: u8, b: void };
    const V = union(enum) { a: u8, b: void };
    const R = struct { u: U };
    fn seen(comptime T: type, comptime visited: []const type) bool {
        for (visited) |Prev| if (T == Prev) return true;
        return false;
    }
    pub fn start() u8 {
        return if (comptime !seen(U, &.{ R, V }) and seen(U, &.{ R, U })) 42 else 0;
    }
}.start, 42 };

pub const case_5426 = .{ struct {
    const Flags = packed struct(u8) { active: bool, padding: u3 = 0, count: u4 };
    pub fn start() u8 {
        var flags: [3]Flags = undefined;
        @memset(&flags, .{ .active = true, .count = 3 });
        return if (@as(u8, @bitCast(flags[2])) == 49) 42 else 1;
    }
}.start, 42 };

pub const case_5427 = .{ struct {
    const Info = struct {
        const Kind = enum { a, b };
    };
    const Parser = struct {
        const Iter = struct { src: [:0]const u8, kind: Info.Kind };
        fn iter(src: [:0]const u8) Iter {
            return .{ .src = src, .kind = .a };
        }
    };
    pub fn start() u8 {
        return Parser.iter("*").src[0];
    }
}.start, 42 };

pub const case_5428 = .{ struct {
    var trace: u16 = 0;
    fn mark(n: u16) void {
        trace = trace * 10 + n;
    }
    fn read(n: u8) error{ Lost, Busy }![]const u8 {
        if (n == 0) return error.Busy;
        if (n == 1) return error.Lost;
        return "4";
    }
    fn run(n: u8) error{ Lost, Abort, Busy } {
        defer mark(1);
        {
            errdefer mark(2);
            defer mark(3);
            const data = try read(n);
            mark(data[0] - '0');
        }
        return error.Abort;
    }
    pub fn start() u8 {
        if (run(0) != error.Busy or trace != 321) return 1;
        trace = 0;
        if (run(1) != error.Lost or trace != 321) return 2;
        trace = 0;
        if (run(2) != error.Abort or trace != 431) return 3;
        return 42;
    }
}.start, 42 };

pub const case_5429 = .{ struct {
    const Id = enum(i32) { unknown = 0, _ };
    const State = struct { id: Id };
    fn get(s: *State, n: i32) i32 {
        var cost: i32 = 1;
        const id: i32 = id: {
            const cached = @atomicLoad(Id, &s.id, .monotonic);
            if (cached != .unknown) break :id @backingInt(cached);
            const found = n + 1;
            cost = 4;
            @atomicStore(Id, &s.id, @fromBackingInt(found), .monotonic);
            break :id found;
        };
        return id + cost;
    }
    pub fn start() u8 {
        var s: State = .{ .id = .unknown };
        if (get(&s, 37) != 42) return 1;
        if (get(&s, 81) != 39) return 2;
        return @intCast(@backingInt(s.id));
    }
}.start, 38 };

pub const case_5430 = .{ struct {
    const Options = struct { reverse: bool = false };
    fn Set(comptime T: type) type {
        return struct {
            mask: T,
            fn iterator(self: *const @This(), comptime options: Options) Iterator(options) {
                return .{ .bits = self.mask };
            }
            fn Iterator(comptime options: Options) type {
                return Word(options.reverse);
            }
            fn Word(comptime reverse: bool) type {
                return struct {
                    bits: T,
                    fn next(self: *const @This()) T {
                        return if (reverse) self.bits + 1 else self.bits;
                    }
                };
            }
        };
    }
    pub fn start() u8 {
        var a: Set(u8) = .{ .mask = 3 };
        var first = a.iterator(.{});
        first = a.iterator(.{ .reverse = false });
        var second = a.iterator(.{ .reverse = true });
        return first.next() * 10 + second.next();
    }
}.start, 34 };

pub const case_5431 = .{ struct {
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
        return t.call(.{ .small = 19 });
    }
}.start, 119 };

pub const case_5432 = .{ struct {
    fn f(x: i21) u32 {
        return @intCast(x);
    }
    pub fn start() u32 {
        return f(1);
    }
}.start, 1 };

pub const case_5433 = .{ struct {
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
        return switch (O.M.Make(T)) {
            O.M.Other(u8) => 3,
            O.M.Make(u16) => 2,
            O.M.Make(u8) => 1,
            else => 4,
        };
    }
    pub fn start() u8 {
        const x: u8 = switch (O.M.Make(u8)) {
            O.M.Other(u8) => 3,
            O.M.Make(u16) => 2,
            O.M.Make(u8) => 1,
            else => 4,
        };
        return x * 125 + pick(u8) * 25 + pick(u16) * 5 + pick(i8);
    }
}.start, 164 };

pub const case_5434 = .{ struct {
    inline fn next(n: *usize) ?usize {
        while (n.* > 0) {
            n.* -= 1;
            if (n.* % 2 == 1) return n.*;
        }
        return null;
    }
    pub fn start() usize {
        var n: usize = 6;
        var sum: usize = 0;
        while (next(&n)) |i| sum += i;
        return sum;
    }
}.start, 9 };

pub const case_5435 = .{ struct {
    fn Wrap(comptime T: type) type {
        return struct {
            const Child = Inner(T);
            const Alias = Child;
            x: Alias,
            y: Child,
            comptime {
                if (@sizeOf(T) == 1) @compileError("small");
            }
        };
    }
    fn same(comptime A: type, comptime B: type) u8 {
        return if (A == B) 1 else 0;
    }
    pub fn start() u8 {
        return @sizeOf(Wrap(u16)) + @sizeOf(Wrap(u32)) +
            same(Wrap(u16), Wrap(i16)) + same(Wrap(u16), Wrap(u16));
    }
    const Inner = Make;
    fn Make(comptime C: type) type {
        return struct { data: C, flag: u8 };
    }
}.start, 25 };

pub const case_5436 = .{ struct {
    const Item = struct { name: @EnumLiteral() };
    fn make() Item {
        return .{ .name = .bar };
    }
    const Config = struct { items: []const Item = &.{}, T: type };
    const config: Config = .{ .T = u8, .items = &.{ .{ .name = .foo }, make() } };
    fn pick(comptime cfg: Config) u8 {
        return if (cfg.items[1].name == .bar) 42 else 5;
    }
    pub fn start() u8 {
        return pick(config);
    }
}.start, 42 };

pub const case_5437 = .{ struct {
    const R = struct { n: u32, m: u32 };
    fn make(n: u32) error{Bad}!R {
        if (n == 0) return error.Bad;
        return .{ .n = n, .m = 3 };
    }
    fn plain(n: u32) R {
        return .{ .n = n, .m = 4 };
    }
    fn pick(n: u32, flag: bool) R {
        return switch (n) {
            0 => plain(11),
            else => switch (n) {
                1 => if (flag) make(n) else plain(5),
                else => make(n - 2),
            },
        } catch unreachable;
    }
    pub fn start() u32 {
        return pick(0, false).n + pick(1, true).m * 10 + pick(1, false).n + pick(9, false).n;
    }
    pub fn bad() u32 {
        return pick(2, true).n;
    }
}.start, 53 };

pub const case_5438 = .{ struct {
    var saved: usize = 0;
    var global: u8 = 42;
    const Owner = struct { x: u8 };
    const Entry = struct { value: *u8 };
    fn get(owner: *Owner) error{Missing}!Entry {
        if (owner.x == 0) return error.Missing;
        return .{ .value = &owner.x };
    }
    fn read(args: anytype) u8 {
        saved = @intFromPtr(args[0].value);
        return args[0].value.*;
    }
    pub fn start() u8 {
        var unrelated: u8 = 10;
        saved = @intFromPtr(&unrelated);
        var owner: Owner = .{ .x = 9 };
        const e = get(&owner) catch return 0;
        return read(.{e});
    }
}.start, 9 };

pub const case_5439 = .{ struct {
    pub fn start() usize {
        const S = struct {
            var bytes: [17]u8 = undefined;
            fn count() usize {
                return bytes.len;
            }
        };
        return comptime S.count();
    }
}.start, 17 };

pub const case_5440 = .{ struct {
    fn walk(n: u8) !void {
        if (n >= 2) return try walk(n - 2);
        if (n == 1) return error.Odd;
    }
    pub fn start() u8 {
        walk(1) catch |e| return if (e == error.Odd) 1 else 2;
        return 0;
    }
}.start, 1 };

pub const case_5441 = .{ struct {
    const Spec = struct { value: u32 };
    var all: []const []const Spec = &.{};
    var cache: ?[]const []const Spec = null;
    pub fn start() u8 {
        if (cache != null) return 1;
        cache = all;
        if (cache) |table| {
            all = table;
            return @intCast(43 + all.len);
        }
        return 2;
    }
}.start, 43 };

pub const case_5442 = .{ struct {
    fn Bytes(comptime P: type) type {
        const info = @typeInfo(P).pointer;
        return @Pointer(.one, info.attrs, [@sizeOf(info.child)]u8, null);
    }
    fn bytes(p: anytype) Bytes(@TypeOf(p)) {
        return @ptrCast(p);
    }
    pub fn start() u8 {
        var x: u128 = 0x11000000000000000000000000000003;
        const b = bytes(&x);
        b[15] += 22;
        return @as(u8, @truncate(x >> 120)) + b[0];
    }
}.start, 42 };

pub const case_5443 = .{ struct {
    const Model = struct { n: u32, text: []const u8 };
    const Content = union(enum) { simple: Model, other };
    const Element = struct { model: Model, content: Content, desc: []const u8 };
    const del: Element = .{ .model = .{ .n = 42, .text = "abc" }, .content = .other, .desc = "delete" };
    const ins: Element = .{ .model = del.model, .content = del.content, .desc = "insert" };
    pub fn start() u32 {
        const e = ins;
        if (e.content != .other) return 1;
        if (e.model.text[1] != 'b') return 2;
        return e.model.n;
    }
}.start, 42 };

pub const case_5444 = .{ struct {
    const Data = union(enum) { one: []const u8, many: [2][]const u8 };
    const Row = struct { data: Data, index: usize };
    fn read(bytes: []const u8) usize {
        return bytes[0] + bytes.len;
    }
    fn pick(row: *Row) usize {
        return read(row.data.many[row.index]);
    }
    pub fn start() usize {
        var row = Row{ .data = .{ .many = .{ "!", "abcd" } }, .index = 0 };
        const a = pick(&row);
        row.index = 1;
        return 2 * a + pick(&row);
    }
}.start, 169 };

pub const case_5445 = .{ struct {
    inline fn load(comptime T: type, p: *const [16]u8) T {
        const n: T = @bitCast(p.*);
        return @byteSwap(n);
    }
    inline fn read(comptime T: type, b: []const u8) error{ Short, Bad }!T {
        if (b.len < 17) return error.Short;
        if (b[0] == 0) return error.Bad;
        return load(T, b[1..17]);
    }
    fn get(b: []const u8) error{ Bad, Other, Short }!u128 {
        return read(u128, b);
    }
    inline fn relay(b: []const u8) !u128 {
        return try get(b);
    }
    fn code(b: []const u8) u8 {
        const x = relay(b) catch |e| return if (e == error.Bad) 2 else if (e == error.Short) 3 else 4;
        if (x != 0x8001020304050607890a0b0c0d0e0f10) return 5;
        return 1;
    }
    pub fn start() u8 {
        if (code("_\x80\x01\x02\x03\x04\x05\x06\x07\x89\x0a\x0b\x0c\x0d\x0e\x0f\x10") != 1) return 11;
        if (code("\x000123456789abcdef") != 2) return 12;
        return code("_0123456789abcde");
    }
}.start, 3 };

pub const case_5446 = .{ struct {
    const Options = struct { index: u8 };
    const Parent = struct { options: Options, sibling: u8 };
    pub fn start() u8 {
        const p = Parent{ .options = .{ .index = 3 }, .sibling = 42 };
        return read(p);
    }
    fn read(parent: Parent) u8 {
        const field = &parent.options;
        const p: *const Parent = @fieldParentPtr("options", field);
        return p.sibling;
    }
}.start, 42 };

pub const case_5447 = .{ struct {
    pub fn start() u8 {
        const R = struct {
            comptime f: fn () u8 = one,
            comptime ptr: *const fn () u8 = one,
            fn one() u8 {
                return 21;
            }
            fn other() u8 {
                return 21;
            }
        };
        if (@sizeOf(R) != 0) return 1;
        const r: R = .{ .ptr = R.one };
        return r.f() + (r.ptr)();
    }
}.start, 42 };

pub const case_5448 = .{ struct {
    fn cost() comptime_int {
        var i: usize = 0;
        while (i < 600) : (i += 1) {}
        return 7;
    }
    inline fn costly(comptime T: type) T {
        return cost();
    }
    fn choose(comptime T: type, n: usize) T {
        var i: usize = 0;
        while (i < n) : (i += 1) {}
        if (i == 0) return costly(T);
        return 42;
    }
    pub fn start() u8 {
        return @intFromFloat(comptime choose(Float, 600));
    }
    const Float = f32;
}.start, 42 };

pub const case_5449 = .{ struct {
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
        comptime var n = 1;
        if (flag) {
            comptime bump(&n);
        }
        return n;
    }
}.answer, 1 };

pub const case_5450 = .{ struct {
    pub fn start() u8 {
        const Mixed = struct { T: type, n: u8 };
        const m: Mixed = .{ .T = i17, .n = 42 };
        var p: *const u8 = undefined;
        p = &m.n;
        return p.*;
    }
}.start, 42 };

pub const case_5451 = .{ struct {
    const Node = struct { payload: i32, children: []align(1) Node };
    const Peer = struct { payload: i32, children: []align(1) Peer };
    pub fn start() u8 {
        var nodes = [_]Node{.{ .payload = 42, .children = undefined }};
        const root = Node{ .payload = 0, .children = nodes[0..] };
        return @intCast(root.children[0].payload);
    }
}.start, 42 };

pub const case_5452 = .{ struct {
    const allow = true;
    fn pick(use_first: bool, a: *u32, b: *u32) error{Empty}!*u32 {
        const ptr = if (use_first) a else if (allow) b else return error.Empty;
        return ptr;
    }
    pub fn start() u32 {
        var a: u32 = 42;
        var b: u32 = 17;
        const p = pick(false, &a, &b) catch return 9;
        return p.*;
    }
}.start, 17 };

pub const case_5453 = .{ struct {
    fn Make(comptime n: usize) type {
        const Tag = @Int(.unsigned, n);
        comptime var values: [3]Tag = undefined;
        comptime for (0..values.len) |i| {
            values[i] = @intCast(3 - i);
        };
        return @Enum(Tag, .exhaustive, &.{ "a", "b", "c" }, &values);
    }
    pub fn start() u8 {
        const E = Make(2);
        return @as(u8, @backingInt(E.a)) * 14;
    }
}.start, 42 };

pub const case_5454 = .{ struct {
    const Entry = extern struct { ino: u64, off: u64, len: u16, kind: u8, name: [0]u8 };
    fn edit(buf: []align(8) u8, index: usize) usize {
        const entry: *align(1) Entry = @ptrCast(&buf[index]);
        const name: [*]u8 = &entry.name;
        name[1] += 3;
        return @intFromPtr(name) - @intFromPtr(buf.ptr);
    }
    pub fn start() usize {
        var data align(8) = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31 };
        const pos = edit(&data, 1);
        return pos * 100 + data[21];
    }
}.start, 2024 };

pub const case_5455 = .{ struct {
    fn wide(T: type) bool {
        comptime return @sizeOf(T) > 1;
    }
    pub fn start() u8 {
        if (!(comptime wide(u32)) or (comptime wide(u8))) return 1;
        return 42;
    }
}.start, 42 };

pub const case_5456 = .{ struct {
    const R = struct { saved: []u8, address: usize, ptr: [*]const u8 };
    fn gather(r: *R, out: [][]u8, parts: []const []u8) void {
        for (parts, 0..) |buf, i| out[i] = buf;
        out[parts.len] = r.saved[1..];
        r.* = .{ .saved = parts[0], .address = 0, .ptr = parts[0].ptr };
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

pub const case_5457 = .{ struct {
    fn count(n: usize) usize {
        return n;
    }
    inline fn name(comptime n: usize) *const [count(n):0]u8 {
        comptime {
            var buf: [count(n):0]u8 = undefined;
            buf[0] = 'x';
            buf[1] = 'y';
            buf[buf.len] = 0;
            const final = buf;
            return &final;
        }
    }
    pub fn start() u8 {
        const p = name(2);
        const q = comptime name(2);
        return p[1] - p[0] + p[2] + q[1] + q[2];
    }
}.start, 122 };

pub const case_5458 = .{ struct {
    const Content = struct { value: []const u8 };
    const Doc = union(enum) { text: []const u8, markup: Content };
    const Item = struct { label: []const u8, doc: ?Doc };
    fn fill(items: []Item, labels: []const []const u8) void {
        for (items, labels) |*it, c| {
            it.* = .{ .label = c, .doc = if (c.len == 0) null else .{ .markup = .{ .value = c } } };
        }
    }
    pub fn start() usize {
        var out: [2]Item = undefined;
        fill(&out, &.{ "", "hi" });
        const x = out[0];
        const y = out[1];
        if (x.doc != null) return 0;
        if (y.doc) |d| return d.markup.value.len;
        return 1;
    }
}.start, 2 };

pub const case_5459 = .{ struct {
    fn stop() noreturn {
        unreachable;
    }
    fn check(x: u8) !void {
        if (x == 2) return error.Bad;
    }
    inline fn pick(x: u8) !u8 {
        var n: u8 = 7;
        if (x != 0) {
            n += x;
            try check(x);
        } else stop();
        return n;
    }
    fn score(x: u8) u8 {
        return pick(x) catch 30;
    }
    pub fn start() u8 {
        return score(1) + score(2);
    }
}.start, 38 };

pub const case_5460 = .{ struct {
    fn pick(i: u8) u8 {
        var buf align(4) = "ab".*;
        const p: [*:0]align(4) u8 = &buf;
        var values = .{ p, @as(*const [2]u8, "cd"), @as([*:0]const u8, "ef") };
        _ = &values;
        comptime {
            if (@TypeOf(values[2], values[0]) != [*:0]align(1) const u8) unreachable;
            if (@TypeOf(values[1], values[0], values[2]) != [*]align(1) const u8) unreachable;
        }
        const r = switch (i) {
            0 => values[0],
            1 => values[1],
            else => values[2],
        };
        if (@TypeOf(r) != [*]align(1) const u8) return 0;
        return r[1];
    }
    pub fn start() u8 {
        return if (pick(0) == 'b' and pick(1) == 'd' and pick(2) == 'f') 42 else 0;
    }
}.start, 42 };

pub const case_5461 = .{ struct {
    fn alignOf(comptime T: type) comptime_int {
        const p = @typeInfo(T).pointer;
        return p.attrs.@"align" orelse @alignOf(p.child);
    }
    pub fn start() u8 {
        return alignOf(*const fn () void);
    }
}.start, 1 };

pub const case_5462 = .{ struct {
    var item = Item{ .name = "zc" };
    const Item = struct { name: []const u8 };
    const alias = &item;
    pub fn start() u8 {
        const old = alias.name[1];
        alias.name = "B";
        return old + alias.name[0];
    }
}.start, 165 };

pub const case_5463 = .{ struct {
    fn narrow(x: error{ A, B, Z }!u32) error{ Z, B }!u32 {
        return @errorCast(x);
    }
    fn observe(x: anytype) u32 {
        if (x) |payload| return payload else |err| return if (err == error.B) 41 else 42;
    }
    pub fn start() u32 {
        return observe(comptime narrow(error.Z));
    }
}.start, 42 };

pub const case_5464 = .{ struct {
    fn read(value: anytype) u8 {
        return value.read();
    }
    fn make(comptime n: usize) type {
        return struct {
            const Kind = union(enum) {
                empty,
                data: []const u8,
                pub fn read(self: @This()) u8 {
                    return self.data[1];
                }
            };
            fn get(text: []const u8) u8 {
                const item = Kind{ .data = text[n..] };
                return read(item);
            }
        };
    }
    pub fn start() u8 {
        return make(1).get(".!*");
    }
}.start, 42 };

pub const case_5465 = .{ struct {
    const R = struct { n: u32, neighbor: u8 };
    const U = union { val: R, other: u64 };
    const Q = struct { pad: u64, item: U };
    const Box = struct { inner: Q, count: u64 };
    pub fn start() u8 {
        var box: Box = .{ .count = 1, .inner = make() };
        box.inner.item.val.n = 23;
        if (box.count != 1 or box.inner.pad != 3) return 0;
        return @intCast(box.inner.item.val.n + box.inner.item.val.neighbor);
    }
    fn make() Q {
        return .{ .pad = 3, .item = U{ .val = .{ .n = 7, .neighbor = 19 } } };
    }
}.start, 42 };

pub const case_5466 = .{ struct {
    fn Item(comptime T: type) type {
        return struct { id: T };
    }
    fn second(items: []const Item(u16)) u8 {
        return @truncate(items[1].id);
    }
    pub fn start() u8 {
        const items = [_]Item(u16){ .{ .id = 7 }, .{ .id = 298 } };
        return second(&items);
    }
}.start, 42 };

pub const case_5467 = .{ struct {
    fn next(n: *u32) u32 {
        n.* += 1;
        return n.* + 300;
    }
    fn read(ptr: anytype) u32 {
        return ptr.*;
    }
    pub fn start() u32 {
        var n: u32 = 6;
        const result = read(&next(&n));
        return result * 10 + n;
    }
}.start, 3077 };

pub const case_5468 = .{ struct {
    fn widen(n: i8) i65 {
        return n;
    }
    fn signed(n: i128) i8 {
        return @intCast(n);
    }
    fn unsigned(n: i128) u64 {
        return @intCast(n);
    }
    pub fn start() u8 {
        return @intFromBool(widen(-42) == -42 and signed(-128) == -128);
    }
}.start, 1 };

pub const case_5469 = .{ struct {
    fn pick(a: i32, xs: anytype, b: i32) i32 {
        if (xs.len == 3) return a - b + xs[0] + xs[1] + 3;
        return a - b + xs[0] + xs[1] + 2;
    }
    fn pass(xs: anytype) i32 {
        return pick(20, xs, 3);
    }
    pub fn start() i32 {
        return pass(.{ @as(i32, -2), 9 });
    }
}.start, 26 };

pub const case_5470 = .{ struct {
    fn eq(comptime P: type, a: P, b: P) bool {
        return a == b;
    }
    inline fn same(a: anytype, b: anytype) bool {
        const P = @TypeOf(a, b);
        return eq(P, a, b);
    }
    fn run(comptime T: type) u8 {
        var x = T{ .n = 17 };
        var y = T{ .n = 35 };
        const child: @TypeOf(&x.b) = @fieldParentPtr("z", &x.b.z);
        if (!same(&x.b, child)) return 1;
        const parent: *const T = @fieldParentPtr("b", child);
        if (!same(&x, parent)) return 2;
        if (same(&y, parent)) return 3;
        return parent.n;
    }
    pub fn start() u8 {
        return run(struct { n: u8, b: struct { z: void = {} } = .{} });
    }
}.start, 17 };

pub const case_5471 = .{ struct {
    const Value = union(enum) { n: u64, none };
    const Other = union(enum) { n: u64, none };
    var words = [_]u64{ 9, 0, 42, 0 };
    fn Child(comptime T: type) type {
        return @FieldType(T, "key");
    }
    fn read(comptime T: type) []Child(T) {
        const bytes: [*]u8 = @ptrCast(&words);
        const ptr: [*]Value = @ptrCast(@alignCast(bytes));
        return ptr[0..2];
    }
    pub fn start() u64 {
        const ptr = &read(struct { key: Value })[1];
        return ptr.n;
    }
}.start, 42 };

pub const case_5472 = .{ struct {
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
    const Input = union(enum) { n: usize, bias: u8 };
    const Other = union(enum) { n: usize, bias: u8 };
    fn apply(x: Input, dest: *usize) void {
        dest.* += switch (x) {
            .n => |n| n,
            .bias => |b| 2 * b,
        };
    }
    pub fn start() usize {
        var out: usize = 3;
        const x: Input = .{ .n = 25 };
        const y: Input = .{ .bias = 7 };
        run(apply, .{ x, &out });
        run(apply, .{ y, &out });
        return out;
    }
}.start, 42 };

pub const case_5473 = .{ struct {
    inline fn check(comptime T: type) bool {
        switch (@typeInfo(T)) {
            .@"struct", .@"union" => return @hasDecl(T, "read"),
            else => return false,
        }
    }
    inline fn child(comptime T: type) bool {
        return switch (@typeInfo(T)) {
            .pointer => |p| check(p.child),
            else => false,
        };
    }
    pub fn start() u8 {
        const S = struct {
            pub fn read() void {}
        };
        return if (child([]S)) 42 else 7;
    }
}.start, 42 };

pub const case_5474 = .{ struct {
    fn identity(mode: enum(u8) { read = 7, write = 91 }) @TypeOf(mode) {
        return mode;
    }
    pub fn start() u8 {
        return @backingInt(identity(identity(.write)));
    }
}.start, 91 };

pub const case_5475 = .{ struct {
    fn classify(comptime T: type, a: T, b: T) u8 {
        if (@TypeOf(a) != @TypeOf(b)) return 9;
        switch (@typeInfo(@TypeOf(b))) {
            .null => return 1,
            .undefined => return 2,
            else => return 3,
        }
    }
    fn pair(a: anytype, b: anytype) u8 {
        return classify(@TypeOf(a, b), a, b);
    }
    pub fn start() u8 {
        const none: ?u32 = null;
        const unknown: ?u32 = undefined;
        if (@TypeOf(unknown, null) != ?u32) return 8;
        if (@TypeOf(none, null) != ?u32) return 4;
        if (@TypeOf(undefined, none) != ?u32) return 5;
        if (@TypeOf(null, undefined) != @TypeOf(null)) return 6;
        if (@TypeOf(undefined, @as(u16, 1)) != u16) return 7;
        return pair(null, null) * 10 + pair(undefined, undefined) + pair(undefined, null);
    }
}.start, 13 };

pub const case_5476 = .{ struct {
    fn read(fail: bool) error{Bad}!u128 {
        if (fail) return error.Bad;
        return 0x123456789abcdef0_0123456789abcdef;
    }
    fn relay(fail: bool) error{ Other, Bad }!u128 {
        const stored = read(fail);
        return stored;
    }
    pub fn start() u8 {
        if (@TypeOf(123, read(false)) != error{Bad}!u128) return 5;
        if (@TypeOf(read(true), error.Other) != error{ Other, Bad }!u128) return 6;
        const x = relay(false) catch return 1;
        if (x != 0x123456789abcdef0_0123456789abcdef) return 2;
        if (relay(true)) |_| return 3 else |err| if (err != error.Bad) return 4;
        return 42;
    }
}.start, 42 };

pub const case_5477 = .{ struct {
    const Leaf = packed struct { a: u32, b: u32, c: u32, d: u32 };
    const Other = packed struct { a: u32, b: u32, c: u32, d: u32 };
    fn make(x: u32, y: u32) Leaf {
        return .{ .a = x, .b = 2, .c = 3, .d = y };
    }
    pub fn start() u8 {
        var leaf = make(11, 23);
        const n = leaf.a + leaf.d;
        leaf = make(6, 2);
        return @intCast(n + leaf.a + leaf.d);
    }
}.start, 42 };

pub const case_5478 = .{ struct {
    const N = struct {
        pub fn Make(comptime T: type) type {
            return struct { a: T };
        }
        pub fn Other(comptime T: type) type {
            return struct { a: T };
        }
    };
    const O = struct {
        const M = struct {
            pub fn Make(comptime T: type) type {
                return struct { a: T };
            }
            pub fn Other(comptime T: type) type {
                return struct { a: T };
            }
        };
    };
    const A = O.M;
    fn pick(comptime T: type) u8 {
        return switch (O.M.Make(T)) {
            O.M.Other(u8) => 3,
            O.M.Make(u16) => 2,
            O.M.Make(u8) => 1,
            else => 4,
        };
    }
    pub fn start() u8 {
        const x: u8 = switch (O.M.Make(u8)) {
            O.M.Other(u8) => 3,
            O.M.Make(u16) => 2,
            O.M.Make(u8) => 1,
            else => 4,
        };
        return x * 125 + pick(u8) * 25 + pick(u16) * 5 + pick(i8);
    }
}.start, 164 };

pub const case_5479 = .{ struct {
    const Ref = enum(u8) { first = 1, last = 42 };
    fn run(comptime use: bool, raw: Ref) u8 {
        const a, const b = if (use) .{ Ref.first, raw } else .{ raw, undefined };
        if (use) return @backingInt(b) + @backingInt(a);
        return @backingInt(a);
    }
    pub fn start() u8 {
        return run(false, .last) + run(true, .last);
    }
}.start, 85 };

pub const case_5480 = .{ struct {
    noinline fn last(comptime T: type, comptime a: T, comptime b: T, comptime c: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T, comptime d: T, x: T) T {
        return a + b + c + d + x;
    }
    pub fn start() u8 {
        return last(u8, 1, 2, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 32);
    }
}.start, 42 };

pub const case_5481 = .{ struct {
    fn change(p: anytype) void {
        p.* = .{ .foo = .{ .x = 42 } };
    }
    fn read(v: anytype) u32 {
        return switch (v) {
            .none => 0,
            .foo => |f| f.x,
        };
    }
    pub fn start() u32 {
        const U = union(enum) { none, foo: struct { x: u32 } };
        var v: U = .none;
        change(&v);
        return read(v);
    }
}.start, 42 };

pub const case_5482 = .{ struct {
    const Hooks = struct { run: ?*const fn (u8) u8 = null, n: u8 = 17 };
    fn plus(n: u8) u8 {
        return n + 6;
    }
    fn read(input: Hooks) u8 {
        var h = input;
        h.n += 1;
        return if (h.run) |f| f(h.n) else h.n;
    }
    pub fn start() u8 {
        return read(.{}) + read(.{ .run = plus });
    }
}.start, 42 };

pub const case_5483 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 212, b, c = 23, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 165 };

pub const case_5484 = .{ struct {
    fn part() ?[]const u8 {
        return "ab";
    }
    fn get() error{Bad}!?[]const u8 {
        return part();
    }
    pub fn main() usize {
        const opt = get() catch return 11;
        if (opt) |v| return v.len;
        return 13;
    }
}.main, 2 };

pub const case_5485 = .{ struct {
    const Pixel = packed struct { r: u8, b: u8 };
    pub fn start() u8 {
        var a = [_]Pixel{ .{ .r = 40, .b = 1 }, undefined };
        a[1] = .{ .r = 3, .b = 2 };
        return a[0].r + a[1].b;
    }
}.start, 42 };

pub const case_5486 = .{ struct {
    const R = struct { empty: []const u8 = "", text: []const u8 = "ab" };
    fn make() R {
        return .{};
    }
    pub fn start() u8 {
        const r = make();
        if (r.empty.len != 0 or r.text.len != 2) return 1;
        return r.text[1];
    }
}.start, 98 };

pub const case_5487 = .{ struct {
    fn Alpha(comptime I: type) type {
        return packed struct {
            a: I,
            pub fn get(x: u8) @This() {
                return .{ .a = @truncate(x) };
            }
        };
    }
    const A = Alpha(u4);
    const U = union(enum) { x: struct {
        pub const T = A;
        n: u8,
    }, none };
    const R = struct { u: U };
    fn read(r: *const R) u8 {
        switch (r.u) {
            .x => |s| {
                const T = @TypeOf(s).T;
                return @as(u8, T.get(s.n).a) + 32;
            },
            .none => return 0,
        }
    }
    pub fn start() u8 {
        return read(&.{ .u = .{ .x = .{ .n = 26 } } });
    }
}.start, 42 };

pub const case_5488 = .{ struct {
    const T = struct { n: usize, next: ?*T = null };
    const O = struct { t: ?*T, c: ?*const T };
    fn sum(o: O) usize {
        return (if (o.t) |t| t.n else 1) + (if (o.c) |t| t.n else 2);
    }
    fn go(p: *anyopaque) usize {
        return sum(.{ .t = @ptrCast(@alignCast(p)), .c = null }) + sum(.{ .t = null, .c = @ptrCast(@alignCast(p)) });
    }
    pub fn start() u8 {
        var t: T = .{ .n = 18 };
        return @intCast(go(&t) + 3);
    }
}.start, 42 };

pub const case_5489 = .{ struct {
    const Item = struct { value: u8 };
    fn pick(n: u8) u8 {
        var x = Item{ .value = 0 };
        x, const y = pair: {
            var a = Item{ .value = n };
            defer a.value = 9;
            const b = Item{ .value = n + 4 };
            break :pair if (a.value == 1) .{ a, b } else .{ b, a };
        };
        return x.value * 10 + y.value;
    }
    pub fn start() u8 {
        return pick(1) * 2 + pick(2);
    }
}.start, 92 };

pub const case_5490 = .{ struct {
    fn widen(x: i3, y: u5) u8 {
        const a: i9 = @truncate(x);
        const b: u9 = @truncate(y);
        if (a != -3 or b != 31) return 1;
        const folded: i5 = @truncate(@as(i3, -4));
        if (folded != -4) return 2;
        return 0;
    }
    pub fn start() u8 {
        return widen(-3, 31);
    }
}.start, 0 };

pub const case_5491 = .{ struct {
    const Op = union(enum) { a: u32, b: u32 };
    fn view(comptime T: type, data: []T) []T {
        return data;
    }
    pub fn start() usize {
        var buf: [2]Op = undefined;
        const items = view(Op, &buf);
        for (items, 0..) |*op, i| {
            op.* = .{ .b = @intCast(i + 20) };
        }
        return items[0].b + items[1].b;
    }
}.start, 41 };

pub const case_5492 = .{ struct {
    fn Slot(comptime T: type) type {
        return struct { n: T };
    }
    fn make(comptime s: []const u8) [s.len]Slot(u8) {
        return .{ .{ .n = 7 }, .{ .n = 40 } };
    }
    fn read(comptime T: type, comptime slots: []const Slot(T)) usize {
        return slots[1].n + slots.len;
    }
    pub fn start() usize {
        const slots = comptime make("ab");
        return read(u8, &slots);
    }
}.start, 42 };

pub const case_5493 = .{ struct {
    fn wait(n: u8, ready: bool) i32 {
        var total: i32 = 1;
        switch (n) {
            0 => return 3,
            1 => {},
            else => while (true) {
                const timeout: i32 = t: {
                    if (ready) {
                        break :t 0;
                    }
                    break :t 17;
                };
                total += timeout + 4;
                break;
            },
        }
        return total;
    }
    pub fn start() i32 {
        return wait(0, false) + wait(1, true) + wait(2, true) + wait(3, false);
    }
}.start, 31 };

pub const case_5494 = .{ struct {
    const Edit = struct { line: u8, text: []const u8 };
    const Handler = struct {
        edits: [2]Edit,
        pub fn format(h: *Handler, k: u8) error{Bad}!?[]const Edit {
            if (k == 9) return error.Bad;
            return if (k == 0) null else h.edits[0..k];
        }
        pub fn plain(h: *Handler, k: u8) ?[]const Edit {
            return if (k == 0) null else h.edits[0..k];
        }
    };
    fn Returned(comptime name: []const u8) type {
        const func = @field(Handler, name);
        const R = switch (@typeInfo(@TypeOf(func))) {
            .@"fn" => |info| info.return_type.?,
            else => unreachable,
        };
        return switch (@typeInfo(R)) {
            .error_union, .error_set => R,
            else => error{}!R,
        };
    }
    fn call(h: *Handler, comptime name: []const u8, k: u8) Returned(name) {
        return @call(.auto, @field(Handler, name), .{ h, k });
    }
    fn score(value: ?[]const Edit) u8 {
        const edits = value orelse return 1;
        return edits[edits.len - 1].line + @as(u8, @intCast(edits.len));
    }
    pub fn start() u8 {
        var h: Handler = .{ .edits = .{ .{ .line = 7, .text = "a" }, .{ .line = 10, .text = "b" } } };
        var sum: u8 = 0;
        for ([_]u8{ 0, 1, 2, 9 }) |k| sum += if (call(&h, "format", k)) |v| score(v) else |_| 9;
        sum += if (call(&h, "plain", 2)) |v| score(v) else |_| 9;
        sum += if (call(&h, "plain", 0)) |v| score(v) else |_| 9;
        return sum - 1;
    }
}.start, 42 };

pub const case_5495 = .{ struct {
    const R = struct { n: u8 = 17 };
    fn get() R {
        return .{};
    }
    fn wrap() R {
        return get();
    }
    pub fn main() u8 {
        return wrap().n;
    }
}.main, 17 };

pub const case_5496 = .{ struct {
    pub fn start() u8 {
        const p = @as(*align(16) const volatile [4]u32, @ptrFromInt(32));
        if (@TypeOf(&p[2]) != *align(8) const volatile u32) return 1;
        return @intCast(@intFromPtr(&p[3]));
    }
}.start, 44 };

pub const case_5497 = .{ struct {
    pub fn start() u32 {
        const A = *u32;
        const B = *align(@alignOf(u32)) u32;
        const S = struct {
            fn read() u32 {
                comptime if (A == B) unreachable;
                var x: u32 = 37;
                const p: A = &x;
                const q: *const A = &p;
                const r: *const B = q;
                comptime if (@TypeOf(r.*) != B) unreachable;
                if (q != r) unreachable;
                const other: B = p;
                if (r == &other) unreachable;
                return r.*.*;
            }
        };
        return S.read();
    }
}.start, 37 };

pub const case_5498 = .{ struct {
    const net = struct {
        const Socket = struct {
            const SendError = error{ Closed, Full };
        };
    };
    fn send(n: u8) struct { ?(net.Socket.SendError || error{WouldBlock}), usize } {
        if (n == 1) return .{ error.WouldBlock, 7 };
        if (n == 2) return .{ error.Full, 14 };
        return .{ null, 21 };
    }
    pub fn start() u8 {
        const e, const a = send(1);
        const f, const b = send(2);
        const g, const c = send(3);
        if (e.? != error.WouldBlock) return 1;
        if (f.? != error.Full) return 2;
        if (g != null) return 3;
        return @intCast(a + b + c);
    }
}.start, 42 };

pub const case_5499 = .{ struct {
    pub fn start() u8 {
        const t = comptime b: {
            var x: i16 = -11;
            x += 2;
            break :b .{ x, 7, x < 0, {}, @as(u8, @intCast(-x)) };
        };
        const a = comptime b: {
            var y: u8 = 20;
            _ = &y;
            break :b .{ .high = y, .low = y + 1 };
        };
        if (@sizeOf(@TypeOf(t)) != 0 or @sizeOf(@TypeOf(a)) != 0) return 1;
        if (!t[2] or t[0] != -9 or @TypeOf(t[3]) != void) return 0;
        return a.high + a.low + t[1] + t[4];
    }
}.start, 57 };

pub const case_5500 = .{ struct {
    pub fn start() u8 {
        var buf: [4]u8 = "abcd".*;
        var slice: []u8 = &buf;
        var p: [*]u8 = slice.ptr;
        var slot = &p;
        _ = .{ &slice, &slot };
        var c: [*c]const [*c]u8 = slot;
        _ = &c;
        return c[0][2];
    }
}.start, 99 };

pub const case_5501 = .{ struct {
    fn make(fail: bool, n: f64) error{ Z, A }!@Vector(5, f64) {
        if (fail) return error.Z;
        return .{ 3, -7, 11, 19, n };
    }
    const V = @Vector(5, f64);
    fn forward(fail: bool, n: f64) error{ Z, A }!V {
        const y: error{ Z, A }!V = make(fail, n);
        return y;
    }
    pub fn start() u8 {
        var x: anyerror!@Vector(5, f64) = undefined;
        x = error.Other;
        if (x != error.Other) return 1;
        x = forward(false, 37);
        const v = x catch return 2;
        x = forward(true, 13);
        if (x != error.Z) return 3;
        x = .{ 1, 2, 3, 4, 5 };
        if (v[0] != 3 or v[1] != -7 or v[2] != 11 or v[3] != 19 or v[4] != 37) return 4;
        const w = x catch return 5;
        if (w[4] != 5) return 6;
        return 42;
    }
}.start, 42 };

pub const case_5502 = .{ struct {
    pub fn start() u8 {
        const T = @Struct(.@"packed", null, &.{ "Ax!"[1..2], "y" }, &.{ u8, u32 }, &.{ .{ .default_value_ptr = &@as(u8, 3) }, .{ .default_value_ptr = &@as(u32, 5) } });
        const info = @typeInfo(T).@"struct";
        if (info.layout != .@"packed" or @bitSizeOf(T) != 40) return 1;
        if (info.field_attrs[0].defaultValue(info.field_types[0]).? != 3) return 2;
        if (info.field_attrs[1].defaultValue(info.field_types[1]).? != 5) return 3;
        if (info.field_names[0].len != 1 or info.field_names[0][0] != 'x') return 4;
        return 42;
    }
}.start, 42 };

pub const case_5503 = .{ struct {
    const IO = struct {
        const Status = enum(u32) { ready, busy };
    };
    const Entry = struct {
        result: *Result,
        const Result = struct { status: IO.Status, bytes: ?[]u8 };
    };
    pub fn start() usize {
        var result: Entry.Result = undefined;
        var buf = [_]u8{ 8, 40 };
        write(.{ .result = &result }, &buf);
        const bytes = result.bytes orelse return 1;
        return bytes[1] + bytes.len;
    }
    fn write(e: Entry, _: []u8) void {
        e.result.bytes = null;
    }
}.start, 1 };

pub const case_5504 = .{ struct {
    const Ns = struct {
        pub const Row = struct { n: u8 };
    };
    const View = struct { bytes: [*:0]u8, rows: [*]Ns.Row };
    fn view(bytes: ?[*:0]u8, rows: ?[*]Ns.Row) error{ Bytes, Rows }!View {
        return .{
            .bytes = bytes orelse return error.Bytes,
            .rows = rows orelse return error.Rows,
        };
    }
    pub fn start() u8 {
        var bytes = [1:0]u8{7};
        var rows: [2]Ns.Row = undefined;
        rows[1].n = 35;
        if (view(null, null)) |_| return 1 else |err| if (err != error.Bytes) return 2;
        if (view(&bytes, null)) |_| return 3 else |err| if (err != error.Rows) return 4;
        const v = view(&bytes, &rows) catch return 5;
        return v.bytes[0] + v.rows[1].n;
    }
}.start, 42 };

pub const case_5505 = .{ struct {
    var x: u8 = 42;
    fn find() ?[*]u8 {
        var addr: usize = 0;
        while (true) {
            if (addr != 0) return @ptrFromInt(addr);
            addr = @intFromPtr(&x);
        }
    }
    pub fn start() u8 {
        return find().?[0];
    }
}.start, 42 };

pub const case_5506 = .{ struct {
    pub fn start() u8 {
        const a = [_]comptime_int{2};
        const c = a ++ [_]comptime_int{40};
        return c[0] + c[1];
    }
}.start, 42 };

pub const case_5507 = .{ struct {
    const R = struct { buf: ?[]u8 };
    const H = struct { ptr: *anyopaque, bytes: []u8 };
    fn forward(ctx: *anyopaque) u8 {
        var buf = [_]u8{41};
        var h = H{ .ptr = ctx, .bytes = &buf };
        var more = [_]u8{7};
        use(&h, &more);
        return buf[0];
    }
    pub fn start() u8 {
        var r = R{ .buf = null };
        return forward(&r);
    }
    fn use(h: *H, more: []u8) void {
        h.bytes[0] += more[0];
    }
}.start, 48 };

pub const case_5508 = .{ struct {
    pub fn start() u8 {
        const R = struct {
            x: u16,
            comptime {
                if (false) @compileError("check");
            }
        };
        return @sizeOf(R);
    }
}.start, 2 };

pub const case_5509 = .{ struct {
    pub fn start() i32 {
        const X = union(enum) { a, b: i32 };
        const x = X{ .a = {} };
        return switch (x) {
            .b => |b| b,
            .a => 17,
        };
    }
}.start, 17 };

pub const case_5510 = .{ struct {
    const Source = struct { x: u8, flag: bool };
    const Pair = struct { x: u8, y: u8 };
    const Out = struct { before: u8, flag: bool, pair: ?Pair, after: u8 };
    fn make(p: *Source, skip: bool) Out {
        return .{ .before = p.x, .flag = p.flag, .pair = pair: {
            p.x += 3;
            p.flag = false;
            if (skip) break :pair null;
            p.x += 2;
            break :pair .{ .x = p.x, .y = 5 };
        }, .after = p.x };
    }
    pub fn start() u8 {
        var p: Source = .{ .x = 34, .flag = true };
        const a = make(&p, true);
        if (a.before != 34 or !a.flag or a.pair != null or a.after != 37) return 1;
        const b = make(&p, false);
        if (b.before != 37 or b.flag or b.after != 42) return 2;
        return b.pair.?.x;
    }
}.start, 42 };

pub const case_5511 = .{ struct {
    const Host = struct { code: ?u32 = null };
    const Context = struct { host: *Host, value: ?u32 = null };
    const Top = struct { ctx: *Context };
    fn apply(t: *Top) void {
        if (t.ctx.value) |n| {
            if (n != 0 and t.ctx.host.code == null) t.ctx.host.code = 42;
        }
    }
    pub fn start() u8 {
        var h = Host{};
        var c = Context{ .host = &h, .value = 1 };
        var t = Top{ .ctx = &c };
        apply(&t);
        return @intCast(h.code orelse 1);
    }
}.start, 42 };

pub const case_5512 = .{ struct {
    fn run(key: u8, text: []const u8) usize {
        const word: []const u8, const changed: bool = pick: {
            if (key == 0) break :pick .{ "hi", true };
            if (key == 1) break :pick .{ "hello", false };
            break :pick .{ text, false };
        };
        if (changed) return word.len * 10;
        return word.len;
    }
    pub fn start() usize {
        return run(0, "") + run(1, "") + run(2, "abcdefghijklmnopq");
    }
}.start, 42 };

pub const case_5513 = .{ struct {
    fn mask(comptime bits: []const bool) type {
        return if (bits[1]) u32 else u8;
    }
    pub fn start() u8 {
        return @sizeOf(mask(&@as([3]bool, @splat(true)))) * 10 + @sizeOf(mask(&@as([2]bool, @splat(false))));
    }
}.start, 41 };

pub const case_5514 = .{ struct {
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
            fn put(self: *Self, value: T) void {
                self.last().* = value;
            }
        };
    }
    pub fn start() u8 {
        var a = [_]u8{ 3, 5, 7 };
        var b = [_]u32{ 11, 13 };
        var x = List(u8).init(&a);
        var y = List(u32).init(&b);
        x.put(23);
        y.put(70001);
        if (b[0] != 11 or b[1] != 70001) return 0;
        if (x.last().* != 23) return 0;
        return a[0] + a[1] + a[2];
    }
}.start, 31 };

pub const case_5515 = .{ struct {
    const Row = struct { n: u8 };
    fn get(r: Row) u8 {
        return r.n;
    }
    fn read(b: bool, r: Row) u8 {
        return get(if (b) r else .{ .n = 12 });
    }
    pub fn start() u8 {
        const r: Row = .{ .n = 30 };
        return read(true, r) + read(false, r);
    }
}.start, 42 };

pub const case_5516 = .{ struct {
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
}.wideEnds, 61 };

pub const case_5517 = .{ struct {
    fn Page(comptime width: usize) type {
        return struct {
            const Settings = struct { border: ?[8]u8 = null, size: usize = width };
            pub fn read(settings: Settings) usize {
                if (settings.border) |b| return b[5];
                return settings.size;
            }
        };
    }
    const Small = Page(17);
    pub fn start() usize {
        return Small.read(.{});
    }
}.start, 17 };

pub const case_5518 = .{ struct {
    const base = 8;
    const R = struct { x: u8 = 19, y: u16 = base + 1 };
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
}.main, 46 };

pub const case_5519 = .{ struct {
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
}.closed_ok, 70 };

pub const case_5520 = .{ struct {
    const H = struct {
        fn once(x: u32) u32 {
            return x;
        }
        fn twice(x: u32) u32 {
            return x * 2;
        }
        const run = &twice;
    };
    fn call(args: anytype) u32 {
        return @call(.auto, @field(H, "run"), args);
    }
    pub fn start() u32 {
        return call(.{@as(u64, 7)});
    }
}.start, 14 };

pub const case_5521 = .{ struct {
    const Mode = enum {
        a,
        b,
        const Op = fn (u8) u8;
        fn get(comptime mode: Mode) Op {
            return switch (mode) {
                .a => inc,
                .b => dec,
            };
        }
    };
    fn inc(n: u8) u8 {
        return n + 1;
    }
    fn dec(n: u8) u8 {
        return n - 1;
    }
    fn apply(f: *const Mode.Op, n: u8) u8 {
        return f(n);
    }
    pub fn start() u8 {
        const choice = Mode.a;
        return apply(choice.get(), 10);
    }
}.start, 11 };

pub const case_5522 = .{ struct {
    const Format = struct { columns: u8, lines: u8 };
    fn Layout(comptime n: u8) type {
        return struct {
            cells: [n]u8,
            const size = 2 * n;
        };
    }
    fn Page(comptime format: Format) type {
        return struct {
            const Line = Layout(format.columns);
            const width = Line.size * format.lines + 2;
            const Row = struct {
                line: Line,
                fn fill(row: Row) [width]u8 {
                    return @splat(row.line.cells[row.line.cells.len - 1]);
                }
            };
            fn init(byte: u8) Row {
                var line: Line = undefined;
                line.cells = @splat(byte);
                return .{ .line = line };
            }
        };
    }
    pub fn start() u8 {
        const row = P.init(7);
        const bytes = row.fill();
        return @intCast(bytes[bytes.len - 1] + bytes.len);
    }
    const P = Page(.{ .lines = 2, .columns = 8 });
}.start, 41 };

pub const case_5523 = .{ struct {
    const U = union(enum) { n: u8, empty: void };
    pub fn start() u8 {
        const u = U{ .n = 1 };
        return if (u == .n and u != .empty) 42 else 0;
    }
}.start, 42 };

pub const case_5524 = .{ struct {
    fn Outer(comptime T: type) type {
        return struct {
            x: T,
            fn move(self: @This()) Inner(T) {
                return .{ .x = self.x };
            }
            fn add(self: @This(), n: T) T {
                const inner = self.move();
                return inner.add(n, 2);
            }
        };
    }
    pub fn answer() u8 {
        const outer: Outer(u8) = .{ .x = 33 };
        return outer.add(7);
    }
    fn Inner(comptime T: type) type {
        return struct {
            x: T,
            fn add(self: @This(), a: T, b: T) T {
                return self.x + a - b;
            }
        };
    }
}.answer, 38 };

pub const case_5525 = .{
    struct {
        const K = enum(u8) { a = 3, b = 5 };
        const P = struct { x: u16, s: []const u8 };
        const B = struct { bytes: []const u8, ks: []const K, ps: []P, ss: []const []const u8, n: u32 = 0 };
        fn L(comptime T: type) type {
            return struct { items: []const T, own: []T, n: u32 = 0 };
        }
        noinline fn fill(o: []B, ks: []const K, ps: []P, ss: []const []const u8) void {
            for (o, 0..) |_, i| o[i] = .{ .bytes = ss[i], .ks = ks[i..], .ps = ps[0..i], .ss = ss[i..] };
        }
        noinline fn list(o: []L(P), ps: []P) void {
            for (o, 0..) |_, i| o[i] = .{ .items = ps[i..], .own = ps[0..i] };
        }
        pub fn start() u8 {
            var ps = [_]P{.{ .x = 4, .s = "abc" }};
            var o: [2]B = undefined;
            fill(&o, &.{ .a, .b }, &ps, &.{ "x", "yz" });
            o[1].ps[0].x += 1;
            var l: [2]L(P) = undefined;
            list(&l, &ps);
            l[1].own[0].x += 1; // 6
            var t: usize = l[1].own.len; // 1
            for (o) |b| {
                t += b.bytes.len + b.ss.len + b.n; // 3 + 3
                for (b.ks) |k| t += @backingInt(k); // 13
                for (b.ps) |x| t += x.x; // 6
            }
            for (l) |b| for (b.items) |x| {
                t += x.x + x.s.len; // 9
            };
            return @intCast(t + 7);
        }
    }.start,
    42,
};

pub const case_5526 = .{ struct {
    noinline fn check(comptime T: type, x: T, y: T) u8 {
        if ((x & y) != 112091630394352483958813044210103493120) return 1;
        if ((x | y) != 12554203470773361527671402305586088998477455379532051561146) return 2;
        if ((113427455640312821160607117168492587690 ^ x) != 12554203470773361527559310675191736514518642335321948068026) return 3;
        if (~x != 1512366075204170929049582354406559215) return 4;
        if (~y != 12554203470773361527558151390775020011044103771759576438101) return 5;
        return 42;
    }
    fn known(comptime T: type, comptime x: T, comptime y: T) u8 {
        if (~y != 12554203470773361527558151390775020011044103771759576438101) return 6;
        if ((x & y) != 112091630394352483958813044210103493120) return 7;
        if ((x | y) != 12554203470773361527671402305586088998477455379532051561146) return 8;
        if ((x ^ y) != 12554203470773361527559310675191736514518642335321948068026) return 9;
        if (~x != 1512366075204170929049582354406559215) return 10;
        return check(T, x, y);
    }
    pub fn start() u8 {
        return known(u193, 12554203470773361527670066480340128661275661306573662466576, 113427455640312821160607117168492587690);
    }
}.start, 42 };

pub const case_5527 = .{ struct {
    const Reader = struct {
        flag: bool,
        noinline fn read(r: *Reader, T: type) T {
            return if (r.flag) .yes else .no;
        }
    };
    pub fn start() u8 {
        var r = Reader{ .flag = true };
        const a = r.read(enum { no, yes });
        const b = r.read(enum { no, yes });
        if (a != .yes) return 1;
        return @backingInt(b);
    }
}.start, 1 };

pub const case_5528 = .{ struct {
    const Cell = struct {
        value: u32,
        fn bump(c: Cell) Cell {
            return .{ .value = c.value + 3 };
        }
    };
    fn Batch(comptime n: usize) type {
        return struct {
            const Self = @This();
            items: [n]Cell,
            fn map(b: Self, comptime op: fn (Cell) Cell) Self {
                var result: Self = undefined;
                inline for (0..n) |i| result.items[i] = op(b.items[i]);
                return result;
            }
            fn update(b: Self) Self {
                return map(b, Cell.bump);
            }
        };
    }
    pub fn start() u32 {
        const b = Batch(2){ .items = .{ .{ .value = 1 }, .{ .value = 6 } } };
        const result = b.update();
        return result.items[0].value * 10 + result.items[1].value;
    }
}.start, 49 };

pub const case_5529 = .{ struct {
    const Node = union(enum) { text: []const u8, byte: u8 };
    fn List(comptime T: type) type {
        return struct {
            items: []T,
            fn take(b: @This()) ![]T {
                return b.items;
            }
        };
    }
    fn len(items: anytype) u8 {
        return @intCast(items.len);
    }
    fn use(b: List(Node)) !u8 {
        const data = try b.take();
        return len(data);
    }
    pub fn start() u8 {
        var a = [_]Node{.{ .byte = 42 }};
        return use(.{ .items = &a }) catch 0;
    }
}.start, 1 };

pub const case_5530 = .{ struct {
    const Data = union(enum) { one: []const u8, many: [2][]const u8 };
    const Row = struct { data: Data, index: usize };
    fn read(out: *u8, bytes: []const u8) !void {
        if (bytes.len == 0) return error.Empty;
        out.* += bytes[0];
    }
    fn pick(out: *u8, row: Row) !void {
        switch (row.data) {
            .one => |s| try read(out, s),
            .many => |a| try read(out, a[row.index]),
        }
    }
    pub fn start() u8 {
        var out: u8 = 0;
        pick(&out, .{ .data = .{ .one = "!" }, .index = 0 }) catch return 1;
        pick(&out, .{ .data = .{ .many = .{ "", "\t" } }, .index = 1 }) catch return 2;
        return out;
    }
}.start, 42 };

pub const case_5531 = .{ struct {
    noinline fn read(x: u8) u8 {
        var value: union(enum) { found: bool, missing } = .missing;
        if (x == 7) value = .{ .found = true } else if (x == 4) value = .{ .found = false };
        return switch (value) {
            .missing => 2,
            .found => |b| if (b) 32 else 8,
        };
    }
    pub fn start() u8 {
        return read(7) + read(4) + read(5);
    }
}.start, 42 };

pub const case_5532 = .{ struct {
    const Row = extern struct { a: u8, b: u8 };
    fn rows(comptime T: type, data: []const u8) []const T {
        const P = @Pointer(.many, @typeInfo([]const u8).pointer.attrs, T, null);
        return @as(P, @ptrCast(data))[0..@divExact(data.len, @sizeOf(T))];
    }
    fn read() u8 {
        return rows(Row, "abcd")[1].a;
    }
    pub fn start() u8 {
        return comptime read();
    }
}.start, 99 };

pub const case_5533 = .{ struct {
    const P = struct { a: []const u8, b: []const u8, c: ?[]const u8 };
    const T = struct { x: u32 };
    const Q = struct { a: []const T, b: []const T };
    fn split(v: []const u8) P {
        return .{ .a = v[0..2], .b = v[1..], .c = v[3..] };
    }
    fn flip(p: P) P {
        return .{ .a = p.b, .b = p.a[1..], .c = null };
    }
    fn joined(p: P) bool {
        return p.a.ptr == p.b.ptr;
    }
    fn three(a: []const u8, b: []const u8, c: []const u8) [3][]const u8 {
        return .{ a[1..], b[1..], c };
    }
    fn rows(v: []const T) Q {
        return .{ .a = v[1..], .b = v };
    }
    fn known(comptime v: []const u8) usize {
        return v[0];
    }
    const j: [3]u8 = .{ 7, 8, 9 };
    const k: [3]u8 = .{ 7, 8, 9 };
    pub fn start() u8 {
        const p = comptime first();
        if (p.b.ptr != p.a.ptr + 1 or p.c.?.ptr != p.a.ptr + 3) return 1;
        const q = comptime flip(p);
        if (!comptime joined(q)) return 2;
        if (!joined(q) or q.a.ptr != p.b.ptr or known(p.c.?) != 100) return 3;
        const r = comptime three(&j, &k, &.{ 7, 8, 9 });
        if (r[0].ptr != j[1..].ptr or r[1].ptr != k[1..].ptr or r[0].ptr == r[1].ptr) return 4;
        if (r[2].ptr + 1 == r[0].ptr or r[2].ptr + 1 == r[1].ptr or r[2][2] != 9) return 5;
        if (@intFromPtr(file.a.ptr) != @intFromPtr(file.b.ptr) + 4 or file.a.ptr != file.a.ptr) return 6;
        return p.b[0] - 'a' + r[2][0] + @as(u8, @intCast(file.a[1].x)) + 25;
    }
    fn first() P {
        return split("abcd");
    }
    const file = rows(&.{ .{ .x = 7 }, .{ .x = 8 }, .{ .x = 19 } });
}.start, 52 };

pub const case_5534 = .{ struct {
    const After = struct {
        const factor = 8;
        const Inner = struct {};
    };
    const Outer = struct {
        const factor = 3;
        const Inner = struct {
            fn scale(x: u8) u8 {
                return x *% factor;
            }
        };
    };
    pub fn start() u8 {
        return Outer.Inner.scale(7);
    }
    const Before = struct {
        const factor = 2;
        const Inner = struct {};
    };
}.start, 21 };

pub const case_5535 = .{ struct {
    const R = struct { n: u8, tail: ?[]const u8 = null };
    fn parse(text: []const u8) !R {
        if (text.len == 0) return error.Empty;
        var result = R{ .n = text[0] };
        if (text.len > 1) result.tail = text[1..];
        return result;
    }
    fn read() R {
        return parse("x") catch unreachable;
    }
    const value: R = read();
    pub fn start() u8 {
        const v = value;
        return if (v.tail == null) v.n else v.tail.?[0];
    }
}.start, 120 };

pub const case_5536 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { value: T, name: []const u8 };
    }
    fn Select(comptime T: type) type {
        const boxes = [_]Box(T){ .{ .value = 1, .name = "cat" }, .{ .value = 7, .name = "planet" } };
        var count: usize = 0;
        for (boxes) |_| count += 1;
        var names: [count][]const u8 = undefined;
        var n: usize = 0;
        for (boxes) |box| {
            const name = box.name[n..box.name.len] ++ "!";
            names[n] = name;
            if (box.value == 7) return [name.len + name[0]]u8;
            n += 1;
        }
        return [n]u8;
    }
    pub fn start() u8 {
        return @sizeOf(Select(u8));
    }
}.start, 114 };

pub const case_5537 = .{ struct {
    const Value = union(enum) { n: usize, data: *const [16]u8, bytes: []const u8 };
    const Entry = struct { md5: [16]u8 = @splat(0) };
    fn parse(ok: bool, p: *const [16]u8) !Value {
        if (ok) return .{ .data = p };
        return .{ .n = 7 };
    }
    fn set(e: *Entry, ok: bool, p: *const [16]u8) !void {
        const v = try parse(ok, p);
        e.md5 = switch (v) {
            .data => |data| data.*,
            else => return error.Bad,
        };
    }
    pub fn start() u8 {
        var e: Entry = .{};
        const bytes = [16]u8{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 };
        set(&e, true, &bytes) catch return 222;
        set(&e, false, &bytes) catch return e.md5[0] + e.md5[7] + e.md5[15];
        return 223;
    }
}.start, 25 };

pub const case_5538 = .{ struct {
    fn check() void {
        var addr: usize = 0x1280;
        _ = &addr;
        _ = @as(*align(16) const fn (u32) u32, @ptrFromInt(addr));
    }
    pub fn start() u8 {
        comptime check();
        check();
        return 17;
    }
}.start, 17 };

pub const case_5539 = .{ struct {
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
        &.{ .num = 6 } };
}.start, 20 };

pub const case_5540 = .{ struct {
    fn List(T: type) type {
        return struct { items: []T, capacity: usize };
    }
    const Entry = union(enum) { node: *Node, empty };
    const Node = struct { children: List(?*Node), entries: List(?*const Entry), tag: u8 };
    fn read(p: *const Node) u8 {
        return p.tag;
    }
    pub fn start() u8 {
        var node: Node = undefined;
        node.tag = 43;
        return read(&node);
    }
}.start, 43 };

pub const case_5541 = .{ struct {
    fn Wrap(comptime T: type) type {
        return struct {
            const Child = Inner(T);
            const Alias = Child;
            x: Alias,
            y: Child,
            comptime {
                if (@sizeOf(T) == 1) @compileError("small");
            }
        };
    }
    fn same(comptime A: type, comptime B: type) u8 {
        return if (A == B) 1 else 0;
    }
    pub fn start() u8 {
        return @sizeOf(Wrap(u16)) + @sizeOf(Wrap(u32)) +
            same(Wrap(u16), Wrap(i16)) + same(Wrap(u16), Wrap(u16));
    }
    const Inner = Make;
    fn Make(comptime C: type) type {
        return struct {
            data: C,
        };
    }
}.start, 13 };

pub const case_5542 = .{ struct {
    const Other = struct { k: u8 };
    const U = union(enum) { v: u8, other: Other };
    fn F(comptime T: type) type {
        const E = error{Bad};
        return *const fn (u8) E!T;
    }
    inline fn fill(comptime T: type) void {
        comptime {
            var rows: [1]struct { []const u8, F(T) } = undefined;
            const f = struct {
                fn parse(x: u8) error{Bad}!T {
                    return .{ .v = x };
                }
            }.parse;
            rows[0] = .{ "foo", f };
            if ((rows[0][1](42) catch unreachable).v != 42) @compileError("wrong payload");
        }
    }
    pub fn start() u8 {
        fill(U);
        return 42;
    }
}.start, 42 };

pub const case_5543 = .{ struct {
    const Item = struct { n: usize };
    const Row = struct { items: ?[]Item, names: ?[]const []const u8, id: usize };
    fn view(bytes: [*]u8, n: usize) []Row {
        const rows: [*]Row = @ptrCast(@alignCast(bytes));
        return rows[0..n];
    }
    pub fn start() usize {
        var rows: [2]Row = undefined;
        rows[1].id = 40;
        const result = view(@ptrCast(&rows), 2);
        return result[1].id + result.len;
    }
}.start, 42 };

pub const case_5544 = .{ struct {
    const Options = struct { name: []const u8, width: u8 };
    fn Label(comptime opts: Options) type {
        return struct { bytes: [opts.width]u8 };
    }
    const Small = struct {
        pub const A = Label(.{ .name = "a", .width = 3 });
    };
    const Large = struct {
        pub const A = Label(.{ .name = "b", .width = 7 });
    };
    const T = Large.A;
    pub fn start() u8 {
        return @sizeOf(T) * 10 + @sizeOf(Large.A);
    }
}.start, 77 };

pub const case_5545 = .{ struct {
    const E = enum(u8) {
        a = 3,
        b = 7,
        _,
        const alias: @This() = .a;
    };
    fn pick(x: E) u8 {
        return switch (x) {
            .a => 1,
            else => |tag| @backingInt(tag),
        };
    }
    pub fn start() u8 {
        return pick(.a) + pick(.b) * 2 + pick(@fromBackingInt(5)) * 4 + pick(@fromBackingInt(6)) * 8;
    }
}.start, 83 };

pub const case_5546 = .{ struct {
    fn make() type {
        const c = 17;
        return struct {
            fn get() i32 {
                return c;
            }
        };
    }
    pub fn start() i32 {
        return make().get();
    }
}.start, 17 };

pub const case_5547 = .{ struct {
    fn add(n: u8) u8 {
        return n + 1;
    }
    inline fn make(comptime n: u8) u8 {
        comptime {
            return add(n);
        }
    }
    pub fn start() u8 {
        return make(12) + make(28);
    }
}.start, 42 };

pub const case_5548 = .{ struct {
    const Mode = union(enum) { on, impossible: u64, off };
    const R = struct { prefix: u64, mode: Mode };
    fn get() error{Denied}!Mode {
        return .on;
    }
    fn read(comptime T: type, m: Mode) T {
        if (m != .on) return 0;
        return 40 + @as(u8, @backingInt(m));
    }
    pub fn start() u8 {
        const mode = get() catch return 9;
        const r = R{ .prefix = 99, .mode = mode };
        return read(u8, r.mode);
    }
}.start, 40 };

pub const case_5549 = .{ struct {
    const Shapes = struct {
        pub fn Row(comptime n: usize) type {
            return struct { data: [n]u8 };
        }
        pub fn read(row: anytype) u8 {
            return row.data[2];
        }
    };
    const width = 3;
    const Table = struct {
        const Entry = Shapes.Row(width);
        fn get() u8 {
            return Shapes.read(Entry{ .data = "abc".* });
        }
    };
    pub fn start() u8 {
        return Table.get();
    }
}.start, 99 };

pub const case_5550 = .{ struct {
    const E = enum { a, b };
    fn stop() noreturn {
        unreachable;
    }
    fn detect(n: u8) ?E {
        return if (n == 1) .b else null;
    }
    fn run(n: u8) u8 {
        var t: ?E = null;
        t = detect(n) orelse {
            stop();
        };
        return if (t.? == .b) 42 else 0;
    }
    pub fn start() u8 {
        return run(1);
    }
}.start, 42 };

pub const case_5551 = .{ struct {
    const Reader = struct {
        link: *Link,
        bytes: []u8,
        fn get(r: *Reader, a: Handle) error{Empty}![]u8 {
            if (@intFromPtr(a.ptr) == 0) return error.Empty;
            if (r.bytes.len == 0) return error.Empty;
            return r.bytes;
        }
    };
    const Handle = struct { ptr: *anyopaque };
    const Link = struct { n: usize };
    fn open(r: *Reader) *Reader {
        saved = r.bytes;
        return r;
    }
    var n: usize = 0;
    var saved: []u8 = undefined;
    fn read() !usize {
        var bytes = [_]u8{42};
        var link = Link{ .n = 0 };
        var r = Reader{ .bytes = &bytes, .link = &link };
        const input = open(&r);
        const body = try input.get(.{ .ptr = &n });
        return body[0];
    }
    pub fn start() usize {
        return read() catch 0;
    }
}.start, 42 };

pub const case_5552 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const Item = struct { name: []const u8 };
            const List = struct {
                fn items(self: *List) []*Item {
                    _ = self;
                    return @as([*]*Item, undefined)[0..0];
                }
            };
            fn run() u8 {
                var list: List = undefined;
                for (list.items()) |item| return item.name[0];
                return 42;
            }
        };
        return S.run();
    }
}.start, 42 };

pub const case_5553 = .{ struct {
    const Padding = @Vector(16, u8);
    noinline fn same(_: Padding, comptime T: type, comptime x: T, y: T, z: T) bool {
        return x == y and y != z;
    }
    noinline fn forward(comptime T: type, comptime a: T, comptime b: T) bool {
        return same(undefined, T, a, a, b);
    }
    noinline fn distinct(comptime T: type, x: T) bool {
        return x[1] != x[0];
    }
    noinline fn vector(comptime T: type, comptime a: T) bool {
        return distinct(T, a);
    }
    noinline fn signed(comptime T: type, x: T) bool {
        return x[1] == -1 and x[0] != -1;
    }
    fn signedLanes(comptime T: type, comptime a: T) bool {
        return signed(T, a);
    }
    pub fn start() u8 {
        if (!forward(i257, -1, -(1 << 256) + 1)) return 1;
        if (!forward(u129, 1 << 128, 0)) return 2;
        if (!vector(@Vector(2, u257), .{ 0, 1 << 256 })) return 3;
        if (!vector(@Vector(3, bool), .{ false, true, false })) return 4;
        if (!vector(@Vector(4, u32), .{ 1, 2, 3, 4 })) return 5;
        if (!signedLanes(@Vector(2, i129), .{ (1 << 128) - 1, -1 })) return 6;
        if (!signedLanes(@Vector(2, i65), .{ (1 << 64) - 1, -1 })) return 7;
        return 42;
    }
}.start, 42 };

pub const case_5554 = .{ struct {
    fn fail(err: anytype) @TypeOf(err) {
        return err;
    }
    fn choose(first: bool) error{ Red, Blue }!void {
        if (first) return fail(error.Blue);
        return fail(error.Red);
    }
    fn code(first: bool) u32 {
        choose(first) catch |err| return if (err == error.Red) 2 else 7;
        return 0;
    }
    pub fn start() u32 {
        return code(true) * 10 + code(false);
    }
}.start, 72 };

pub const case_5555 = .{ struct {
    fn Pair(comptime T: type) type {
        return struct { a: T, b: T };
    }
    fn Other(comptime T: type) type {
        return struct { a: T, b: T };
    }
    fn make(comptime T: type) Pair(T) {
        return .{ .a = 3, .b = 8 };
    }
    fn check(comptime T: type, original: Pair(T)) T {
        var p = original;
        p = change(T, p, p.a);
        if (original.a != 3 or original.b != 8) return 0;
        return p.a * 10 + p.b;
    }
    pub fn start() u8 {
        return check(u8, make(u8));
    }
    fn change(comptime T: type, p: Pair(T), bias: T) Pair(T) {
        return .{ .a = p.b + bias, .b = p.a };
    }
}.start, 113 };

pub const case_5556 = .{ struct {
    const T = extern struct { size: usize, next: [*c]T = null };
    const U = extern struct { size: usize };
    var a: T = .{ .size = 20 };
    var b: T = .{ .size = 19, .next = &a };
    const fixed: T = .{ .size = 1 };
    var other: U = .{ .size = 1 };
    var p: *T = &a;
    fn load(x: *T) usize {
        return x.size;
    }
    pub fn start() u8 {
        p.size += 1;
        const l = p;
        l.size += 1;
        if (p.next != null) return @intCast(load(p));
        p = &b;
        return @intCast(p.size + p.next.*.size + 2);
    }
}.start, 43 };

pub const case_5557 = .{ struct {
    fn Make(comptime T: type) type {
        return packed struct { a: T };
    }
    const R = packed struct { r: u8, g: u8 };
    const A = Make(u8);
    fn choose(comptime T: type) u8 {
        return if (T == R) 2 else 40;
    }
    pub fn probe() u8 {
        return choose(A) + choose(R);
    }
}.probe, 42 };

pub const case_5558 = .{ struct {
    pub fn answer() u8 {
        comptime var n = 0;
        inline for (0..3) |_| {
            n += 1;
        }
        var digits: u8 = 0;
        inline while (n < 9) : (n += 1) {
            const digit: u8 = n;
            if (n == 4) continue;
            if (n == 6) break;
            digits = digits * 10 + digit;
        }
        return digits + n;
    }
}.answer, 41 };

pub const case_5559 = .{ struct {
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
        var p: ?*const Make(u8) = &a;
        var q: ?*const Other(u8) = &b;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_5560 = .{ struct {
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
        return 179;
    }
}.start, 176 };

pub const case_5561 = .{ struct {
    fn List(comptime T: type) type {
        return struct { item: T };
    }
    const Box = struct { buf: ?*List(u8) = null };
    fn run(buf: ?*List(u8)) u8 {
        var box: Box = .{};
        if (buf) |b| box.buf = b;
        if (box.buf == null) return 1;
        return if (box.buf) |b| b.item else 2;
    }
    pub fn start() u8 {
        var list: List(u8) = .{ .item = 41 };
        return run(&list) + run(null);
    }
}.start, 42 };

pub const case_5562 = .{ struct {
    fn ends(comptime T: type, comptime sentinel: T, expected: [:sentinel]const T, actual: [:sentinel]const T) T {
        return expected[expected.len] + actual[actual.len];
    }
    pub fn start() u16 {
        return ends(u8, 7, &.{}, &[_:7]u8{4});
    }
}.start, 14 };

pub const case_5563 = .{ struct {
    const E = error{Bad};
    fn read(comptime T: type, fail: bool) E!T {
        if (fail) return error.Bad;
        return 0x1.000000000000001p0;
    }
    fn relay(fail: bool) error{ Other, Bad }!f128 {
        return read(f128, fail);
    }
    pub fn start() u8 {
        const x = read(f80, false) catch return 1;
        const y = relay(false) catch return 2;
        if (relay(true)) |_| return 3 else |err| if (err != error.Bad) return 4;
        return if (x > 1.0 and y > 1.0) 42 else 5;
    }
}.start, 42 };

pub const case_5564 = .{ struct {
    fn code(comptime names: []const []const u8) u8 {
        if (names.len == 0) return 0;
        return @intCast(names[0].len * 10 + names[1].len + names[1][1]);
    }
    fn forward(comptime names: []const []const u8) u8 {
        return code(names);
    }
    fn explicit(comptime name: []const u8) u8 {
        return forward(&[_][]const u8{ "abcd", name });
    }
    pub fn start() u8 {
        return explicit("x\x00");
    }
}.start, 42 };

pub const case_5565 = .{ struct {
    pub fn start() u8 {
        const E = enum { a, b };
        const S = struct { e: E };
        const N = struct {
            fn read(s: S) u8 {
                return if (s.e == .b) 40 else 2;
            }
        };
        var runtime = true;
        _ = &runtime;
        if (N.read(.{ .e = if (!runtime) .a else .b }) != 40) return 1;
        if (N.read(.{ .e = if (runtime) .a else .b }) != 2) return 2;
        return N.read(.{ .e = if (runtime) .b else unreachable }) + 2;
    }
}.start, 42 };

pub const case_5566 = .{ struct {
    const U = union(enum) { a: u8, b: usize };
    fn make(ok: bool) error{Bad}!U {
        if (!ok) return error.Bad;
        return .{ .a = 42 };
    }
    fn set(p: *U, ok: bool) error{Bad}!void {
        p.* = try make(ok);
    }
    pub fn start() u8 {
        var u: U = .{ .b = 0 };
        set(&u, true) catch return 0;
        set(&u, false) catch return u.a;
        return 0;
    }
}.start, 42 };

pub const case_5567 = .{ struct {
    const Thing = struct {
        n: u8,
        pub const init: Thing = .{ .n = 37 };
    };
    const Config = struct { flag: bool, Item: type = Thing };
    fn Box(c: Config) type {
        return struct {
            x: @TypeOf(initial) = initial,
            const initial = if (c.flag) c.Item.init else Inner{};
            const Inner = struct { m: u8 = 5 };
        };
    }
    pub fn start() u8 {
        const b: Box(.{ .flag = true }) = .{};
        const a: Box(.{ .flag = false }) = .{};
        return b.x.n + a.x.m;
    }
}.start, 42 };

pub const case_5568 = .{ struct {
    fn Reply(comptime T: type) type {
        return struct { body: union(enum) { result: T, failed } };
    }
    fn send(comptime T: type, value: T) u8 {
        const msg: Reply(T) = .{ .body = .{ .result = value } };
        return if (msg.body.result == null) 13 else 29;
    }
    pub fn start() u8 {
        return send(?void, null) + send(?void, {});
    }
}.start, 42 };

pub const case_5569 = .{ struct {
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
        var p: ?*Make(u8) = null;
        var q: ?*Other(u8) = null;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_5570 = .{ struct {
    const Item = struct { n: u32, extra: u32 };
    fn next(n: *u32) error{Bad}!?Item {
        n.* += 1;
        if (n.* == 3) return null;
        if (n.* > 3) return error.Bad;
        return .{ .n = n.*, .extra = 20 };
    }
    fn find(n: *u32, target: u32) error{Bad}!u32 {
        while (try next(n)) |item| {
            switch (item.n) {
                1 => return item.extra + target,
                else => {},
            }
        }
        return 9;
    }
    fn check(start: u32) u32 {
        var n = start;
        const result = find(&n, 2) catch 70;
        return result + n;
    }
    pub fn run() u32 {
        return check(1);
    }
}.run, 12 };

pub const case_5571 = .{ struct {
    const R = struct { x: u32, y: u32 };
    fn f(i: usize) u8 {
        var a: [3]R = @splat(.{ .x = 1, .y = 2 });
        var l = &a[i];
        l.x = 40;
        return @intCast(a[i].x + l.y);
    }
    pub fn start() u8 {
        return f(1);
    }
}.start, 42 };

pub const case_5572 = .{ struct {
    const A = struct {
        const T = u16;
        fn add(n: u8) u8 {
            return n + 10;
        }
    };
    const B = struct {
        const T = u16;
        fn add(n: u8) u8 {
            return n + offset;
        }
    };
    fn identify(comptime tables: anytype, n: u8) u8 {
        if (tables.T != u16) return 0;
        if (tables.* == A) return tables.add(n);
        if (tables.* == B) return tables.add(n) + 1;
        return 0;
    }
    pub fn start() u8 {
        const tables = if (true) &A else &B;
        return identify(tables, 2) + identify(&B, 3);
    }
    const offset = 20;
}.start, 36 };

pub const case_5573 = .{
    struct {
        // The pass that looks for loops to expand runs one iteration of each. Its
        // partial sums reach these checks and must not reach the result.
        fn sq(comptime k: u16) u16 {
            return k * k;
        }
        const list = [_]u16{ 1, 2, 3 };
        fn sum(from: u16) u16 {
            var n = from;
            for ([_]u16{ 1, 2, 3 }) |k| n += sq(k);
            return n;
        }
        fn total() u16 {
            var table: [3]u16 = undefined;
            for (list, 0..) |k, i| table[i] = sq(k + 1); // 4, 9, 16
            var n: u16 = 0;
            for (table) |x| n += x;
            if (n != 29) unreachable;
            for (list) |k| n += sq(k - 1); // 5
            for (list) |a| {
                for (list) |b| n += sq(a + b); // 29, 50, 77
            }
            if (n != 190) unreachable;
            return n + sum(0) - sum(6);
        }
        fn unchecked() u16 {
            var n: u16 = 0;
            for (list) |k| n += sq(k); // 14
            for (list) |k| n += sq(k + 1); // 29
            for (list) |k| n += sq(k - 1); // 5
            return n;
        }
        const got = total();
        const again = unchecked();
        pub fn start() u8 {
            return @intCast(got + again - 190);
        }
    }.start,
    42,
};

pub const case_5574 = .{ struct {
    const Mode = enum { ptr, empty, skip, other, fail };
    fn run(mode: Mode, n: u32) u32 {
        var fallback: u32 = 6;
        done: {
            if (n == 0) break :done;
            fallback = 11;
            var x: u32 = n;
            const p: ?*u32, const count: u32 = switch (mode) {
                .ptr => blk: {
                    x += 2;
                    break :blk .{ &x, n + 3 };
                },
                .empty => .{ null, n + 5 },
                .skip, .other => break :done,
                .fail => return 17,
            };
            if (p) |q| return q.* + count;
            return count;
        }
        return fallback;
    }
    pub fn start() u32 {
        return run(.ptr, 7) + run(.empty, 4) + run(.skip, 1) + run(.other, 2) + run(.fail, 3) + run(.fail, 0);
    }
}.start, 73 };

pub const case_5575 = .{ struct {
    var saved: usize = 0;
    const Handle = struct { ptr: *anyopaque, call: *const fn (*anyopaque) u8 };
    const Buffer = struct {
        bytes: [2]u8,
        inline fn read(self: *Buffer, h: Handle) u8 {
            return self.bytes[1] + relay(h, self);
        }
    };
    fn leaf(p: *anyopaque) u8 {
        _ = p;
        return 5;
    }
    fn run(h: Handle) u8 {
        var b = Buffer{ .bytes = .{ 7, 37 } };
        return b.read(h);
    }
    pub fn start() u8 {
        var n: u8 = 3;
        return run(.{ .ptr = &n, .call = leaf });
    }
    fn relay(h: Handle, b: *Buffer) u8 {
        _ = b;
        return h.call(h.ptr);
    }
}.start, 42 };

pub const case_5576 = .{ struct {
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
        return if (either(2)) trace else 0;
    }
}.answer, 12 };

pub const case_5577 = .{ struct {
    const U = union(enum) { raw: []const u8, encoded: []const u8 };
    fn empty(u: U) bool {
        return switch (u) {
            .raw, .encoded => |bytes| bytes.len == 0,
        };
    }
    pub fn start() u8 {
        if (empty(.{ .raw = "a" })) return 1;
        if (!empty(.{ .encoded = "" })) return 2;
        return 42;
    }
}.start, 42 };

pub const case_5578 = .{ struct {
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
        _ = ops;
        if (@intFromPtr(&lend) == 0) return 0;
        return n;
    }
}.start, 42 };

pub const case_5579 = .{ struct {
    const Sink = struct { saved: []const u32 };
    const Handle = struct { ptr: *anyopaque };
    const Parser = struct {
        handle: Handle,
        extra: List,
        fn expr(p: *Parser, n: u32) !void {
            try p.extra.appendSlice(p.handle, &.{ n, n + 2 });
        }
    };
    pub fn start() u32 {
        var sink = Sink{ .saved = &.{} };
        var p = Parser{ .handle = .{ .ptr = &sink }, .extra = .{ .total = 0 } };
        p.expr(20) catch return 0;
        return p.extra.total;
    }
    const List = struct {
        total: u32,
        fn appendSlice(l: *List, h: Handle, words: []const u32) error{Bad}!void {
            const sink: *Sink = @ptrCast(@alignCast(h.ptr));
            if (sink.saved.len != 0) return error.Bad;
            l.total = words[0] + words[1];
            sink.saved = words;
        }
    };
}.start, 42 };

pub const case_5580 = .{ struct {
    const F = packed struct(u16) { low: u3 = 5, data: i8, active: bool, high: u4 = 2 };
    fn bits(f: F) u16 {
        return @bitCast(f);
    }
    fn pass(n: i8, active: bool) u16 {
        return bits(.{ .active = active, .data = n });
    }
    pub fn start() u32 {
        const a: u32 = pass(-2, true);
        const b: u32 = pass(3, false);
        return a * 65536 + b;
    }
}.start, 804593693 };

pub const case_5581 = .{ struct {
    const Item = struct { n: u32 };
    fn read(p: anytype) u32 {
        if (@TypeOf(p) != *const [2]Item) return 0;
        return p[1].n;
    }
    fn forward(v: anytype) u32 {
        return read(&v);
    }
    pub fn start() u32 {
        return forward([_]Item{ .{ .n = 13 }, .{ .n = 42 } });
    }
}.start, 42 };

pub const case_5582 = .{ struct {
    const Cell = struct { n: u32 };
    fn second(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
        return b;
    }
    pub fn start() usize {
        var a: [2]Cell = undefined;
        return view(&a).len;
    }
    fn view(a: []const Cell) []const Cell {
        return second(a, a);
    }
}.start, 2 };

pub const case_5583 = .{ struct {
    fn last(a: [2]u16) u16 {
        return a[1];
    }
    fn pair(a: [2]u16, b: [2]u16) u16 {
        return last(a) + last(b) * 10;
    }
    pub fn start() u16 {
        const a = [_]u16{ 3, 513 };
        const b: [2]u16 = [2]u16{ 3, 7 };
        const x = comptime pair(a, b);
        const z = comptime last(a);
        return x + z;
    }
}.start, 1096 };

pub const case_5584 = .{ struct {
    const Target = @This();
    const Feature = struct { n: u8 };
    const Other = struct { n: u8 };
    const Family = enum { alpha, beta };
    const alpha = struct {
        const all = [_]Feature{.{ .n = 40 }};
    };
    fn features(f: Family) []const Feature {
        return switch (f) {
            inline else => |family| &@field(Target, @tagName(family)).all,
        };
    }
    pub fn start() u8 {
        if (features(.alpha).len != 1 or features(.beta).len != 2) return 1;
        return features(.alpha)[0].n + features(.beta)[1].n;
    }
    const beta = struct {
        const all = [_]Feature{ .{ .n = 2 }, .{ .n = 7 } };
    };
}.start, 47 };

pub const case_5585 = .{ struct {
    const Item = struct { _: void align(32) = {}, index: usize };
    const Pool = struct { items: [3]Item, tail: usize };
    fn get(p: *Pool, i: usize) *Item {
        if (p.items.len != 3) unreachable;
        return &p.items[i];
    }
    pub fn start() usize {
        var data: [128]u8 align(32) = undefined;
        const p: *Pool = @ptrFromInt(@intFromPtr(&data));
        return @intFromPtr(get(p, 2)) - @intFromPtr(&data);
    }
}.start, 64 };

pub const case_5586 = .{ struct {
    fn read(p: [*c]const u8) u8 {
        var q: [*c]const u8 = p;
        q = q orelse "!";
        return q[0];
    }
    pub fn start() u8 {
        return read(null) + read("\x09");
    }
}.start, 42 };

pub const case_5587 = .{ struct {
    const table = blk: {
        var out: [3]u8 = undefined;
        for (0..3) |i| {
            var row: [2]u8 = @splat(7);
            row[0] += @intCast(i);
            out[i] = row[0] + row[1];
        }
        break :blk out;
    };
    pub fn start() u8 {
        return table[0] + table[2];
    }
}.start, 30 };

pub const case_5588 = .{ struct {
    fn read(comptime Outer: type, comptime n: u8, comptime next: u8) u8 {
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
        return read(void, 3, 3) * 10 + read(void, 3, 4);
    }
}.start, 12 };

pub const case_5589 = .{ struct {
    fn fill(T: type, out: *T, input: []const u8) error{Bad}!void {
        out.* = input;
    }
    fn read(T: type, input: []const u8) error{Bad}!T {
        var value: T = undefined;
        try fill(T, &value, input);
        return value;
    }
    pub fn start() usize {
        return (read([]const u8, "abc") catch return 0).len;
    }
}.start, 3 };

pub const case_5590 = .{ struct {
    fn choose(comptime T: type) u8 {
        return if (T == u8) 40 else 2;
    }
    pub fn start() u8 {
        const F = fn (comptime type) u8;
        const f: F = choose;
        return f(u8) + f(u16);
    }
}.start, 42 };

pub const case_5591 = .{ struct {
    const Row = struct { T: type, n: u8 };
    fn make(comptime T: type, comptime opts: struct { x: ?T = null }) Row {
        return .{ .T = T, .n = opts.x orelse 13 };
    }
    pub fn start() u8 {
        return make(u8, .{ .x = 42 }).n;
    }
}.start, 42 };

pub const case_5592 = .{ struct {
    const T = extern struct { data: [2]u8, post: u8 };
    pub fn main() u8 {
        const t = T{ .post = 17, .data = "ab".* };
        return t.data[1] + t.post;
    }
}.main, 115 };

pub const case_5593 = .{ struct {
    const std = @import("std");
    pub fn start() u8 {
        const E = @Enum(i8, .nonexhaustive, &.{ "low", "high" }, &.{ -3, 5 });
        const info = @typeInfo(E).@"enum";
        if (info.mode != std.builtin.Type.Enum.Mode.nonexhaustive) return 1;
        if (info.decl_names.len != 0 or @backingInt(E.low) != -3) return 2;
        const One = @Enum(u0, .exhaustive, &.{"only"}, &.{0});
        if (@backingInt(One.only) != 0) return 3;
        return @intCast(@backingInt(@as(E, @fromBackingInt(@intCast(42)))));
    }
}.start, 42 };

pub const case_5594 = .{ struct {
    const Table = struct { n: u8 };
    const Handle = struct { ptr: *anyopaque, table: *const Table };
    const Options = struct { handle: ?Handle = null };
    fn read(opts: Options) u8 {
        const h = opts.handle orelse return 5;
        const p: *u8 = @ptrCast(h.ptr);
        return p.* + h.table.n;
    }
    fn use(h: Handle) u8 {
        return read(.{ .handle = h }) + read(.{ .handle = null });
    }
    pub fn start() u8 {
        var n: u8 = 30;
        return use(.{ .ptr = &n, .table = &.{ .n = 7 } });
    }
}.start, 42 };

pub const case_5595 = .{ struct {
    const T = union(enum) { done, data: u8 };
    fn read(n: u8) error{ Again, Bad }!T {
        if (n == 0) return error.Again;
        if (n == 1) return .done;
        return error.Bad;
    }
    fn run(n: u8) error{Bad}!T {
        var i = n;
        while (true) {
            return read(i) catch |e| switch (e) {
                error.Again => {
                    i += 1;
                    continue;
                },
                else => |other| return other,
            };
        }
    }
    pub fn start() u8 {
        const t = run(0) catch return 1;
        if (t != .done) return 2;
        _ = run(2) catch return 9;
        return 3;
    }
}.start, 9 };

pub const case_5596 = .{ struct {
    const T = extern struct { pad: u32 = 9, size: u32, elements: [*c][*c]T = null };
    var self: T = .{ .size = 40, .elements = &link };
    var link: [*c]T = &self;
    pub fn start() u8 {
        const cells = self.elements;
        _ = &cells;
        link.*.elements.*.*.size += 1;
        link.*.elements.*.*.size = link.*.elements.*.*.size + 2;
        return @intCast(if (self.pad == 9) self.size else 1);
    }
}.start, 43 };

pub const case_5597 = .{ struct {
    pub fn start() usize {
        const S = struct {
            fn alignment() usize {
                return 8;
            }
            var bytes: [3]u8 align(alignment()) = @splat(7);
            fn read() usize {
                const p: *align(8) [3]u8 = &bytes;
                return @intFromPtr(p) % 8 + p[2];
            }
        };
        return S.read();
    }
}.start, 7 };

pub const case_5598 = .{ struct {
    fn Map(comptime V: type) type {
        return struct {
            const Self = @This();
            keys: [*]const []const u8,
            vals: [*]const V,
            len: u32,
            pub inline fn init(comptime list: anytype) Self {
                comptime {
                    var ks: [list.len][]const u8 = undefined;
                    var vs: [list.len]V = undefined;
                    for (list, 0..) |kv, i| {
                        ks[i] = kv.@"0";
                        vs[i] = kv.@"1";
                    }
                    const k = ks;
                    const v = vs;
                    return .{ .keys = &k, .vals = &v, .len = list.len };
                }
            }
            pub fn get(self: Self, s: []const u8) ?V {
                for (0..self.len) |i| if (self.keys[i].len == s.len) return self.vals[i];
                return null;
            }
        };
    }
    fn Custom(comptime T: type) type {
        return struct {
            const kvs = blk: {
                const KV = struct { []const u8, T };
                const names = @typeInfo(T).@"union".field_names;
                var a: [names.len - 1]KV = undefined;
                for (names[0 .. names.len - 1], &a) |n, *kv| kv.* = .{ n, @field(T, n) };
                break :blk a;
            };
            const map: Map(T) = .init(kvs);
            pub fn parse(s: []const u8) T {
                return map.get(s) orelse return @unionInit(T, "custom", s);
            }
        };
    }
    const E = union(enum) {
        a,
        bcd,
        custom: []const u8,
        pub const parse = Custom(@This()).parse;
    };
    pub fn start() u32 {
        const x = E.parse("xyz");
        const y = E.parse("hi");
        const z = E.parse("q");
        return @as(u32, if (x == .bcd) 30 else 0) + @as(u32, if (z == .a) 10 else 0) + @as(u32, @intCast(y.custom.len));
    }
}.start, 42 };

pub const case_5599 = .{ struct {
    fn Index(comptime E: type) type {
        return struct {
            const count = @typeInfo(E).@"enum".field_names.len;
        };
    }
    fn Bits(comptime n: usize) type {
        return struct { x: [n]u8 };
    }
    fn Table(comptime E: type) type {
        return struct {
            const I = Index(E);
            const B = Bits(I.count);
            bits: B,
            fn get(self: *const @This()) u8 {
                return self.bits.x[1];
            }
        };
    }
    pub fn start() u8 {
        const E = enum { a, b };
        const t: Table(E) = .{ .bits = .{ .x = .{ 3, 42 } } };
        return t.get();
    }
}.start, 42 };

pub const case_5600 = .{ struct {
    comptime {
        const a: ?u16 = 7;
        const b: comptime_int = a.?;
        if (b != 7) @compileError("bad payload");
    }
    pub fn start() u8 {
        return 0;
    }
}.start, 0 };

pub const case_5601 = .{ struct {
    fn peek(buf: []u8, n: u8) error{ End, Failed }![]u8 {
        buf[0] += 1;
        if (n == 1) return error.End;
        if (n == 2) return error.Failed;
        return buf[1..];
    }
    fn take(bytes: []u8) u8 {
        bytes[0] += 3;
        return @intCast(bytes.len);
    }
    fn read(buf: []u8, n: u8) error{Failed}!u8 {
        return take(peek(buf, n) catch |err| switch (err) {
            error.End => return 7,
            error.Failed => |e| return e,
        });
    }
    pub fn start() u8 {
        var buf = [_]u8{ 0, 6, 0 };
        const a = read(&buf, 0) catch return 1;
        const b = read(&buf, 1) catch return 2;
        const c = read(&buf, 2) catch 21;
        return a + b + c + buf[0] + buf[1];
    }
}.start, 42 };

pub const case_5602 = .{ struct {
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
        &.eight };
}.start, 26 };

pub const case_5603 = .{ struct {
    pub fn start() u8 {
        const a = [_]comptime_int{2};
        const c = .{@as(u8, 42)} ++ a;
        return c[0];
    }
}.start, 42 };

pub const case_5604 = .{ struct {
    const Row = struct { n: u8 };
    fn Choose(comptime T: type) type {
        return if (@typeInfo(T) == .pointer) u8 else u16;
    }
    fn Identity(comptime T: type) type {
        return T;
    }
    fn get(comptime T: type) Identity(Choose(T)) {
        return 42;
    }
    pub fn start() u8 {
        return get(*Row);
    }
}.start, 42 };

pub const case_5605 = .{ struct {
    fn Value(comptime T: type) type {
        return extern struct {
            raw: T,
            inline fn store(self: *@This(), value: T) void {
                @atomicStore(T, &self.raw, value, .release);
            }
            inline fn swap(self: *@This(), a: T, b: T, comptime weak: bool) ?T {
                if (weak) return @cmpxchgWeak(T, &self.raw, a, b, .acquire, .monotonic);
                return @cmpxchgStrong(T, &self.raw, a, b, .acquire, .monotonic);
            }
        };
    }
    const Word = packed struct(u64) { kind: u3, n: u61 };
    const Slot = struct { status: Value(Word) };
    fn check(s: *Slot) u8 {
        const a: Word = .{ .kind = 1, .n = 0x1000000000000000 };
        const b: Word = .{ .kind = 1, .n = 0 };
        s.status.store(a);
        const old = s.status.swap(b, b, true) orelse return 1;
        if (old.n != a.n or old.kind != 1) return 2;
        if (s.status.swap(a, b, false) != null) return 3;
        const again = s.status.swap(a, a, false) orelse return 4;
        if (again.n != 0 or again.kind != 1) return 5;
        return 42;
    }
    pub fn start() u8 {
        var s: Slot = undefined;
        return check(&s);
    }
}.start, 42 };

pub const case_5606 = .{ struct {
    const Choice = union(enum) { none, count: u8 };
    const Options = struct { choice: Choice };
    const Reader = struct {
        pos: u8,
        fn next(r: *Reader) u8 {
            r.pos += 1;
            return r.pos;
        }
    };
    fn value(o: Options) u8 {
        return switch (o.choice) {
            .none => 2,
            .count => |n| n,
        };
    }
    fn run(m: u8, n: u8) u8 {
        return value(.{ .choice = switch (m) {
            0 => .none,
            else => blk: {
                var r: Reader = .{ .pos = n };
                const v = r.next();
                break :blk switch (v) {
                    1 => .{ .count = 3 },
                    else => .{ .count = v },
                };
            },
        } });
    }
    pub fn start() u8 {
        return run(0, 255) + run(1, 0) + run(2, 36);
    }
}.start, 42 };

pub const case_5608 = .{ struct {
    const First = error{Empty};
    const Second = error{Full};
    fn Store(comptime T: type) type {
        return struct {
            const Row = struct {
                n: T,
                fn open(self: Row) Check.OpenError!Check {
                    if (self.n == 0) return error.Empty;
                    if (self.n > 5) return error.Full;
                    return .{ .count = self.n };
                }
            };
            const Check = struct {
                pub const OpenError = First || Second;
                count: T,
            };
        };
    }
    const Small = Store(u8);
    fn score(n: u8) u8 {
        const row = Small.Row{ .n = n };
        const check = row.open() catch |err| return switch (err) {
            error.Empty => 10,
            error.Full => 30,
        };
        return check.count;
    }
    pub fn start() u8 {
        if (score(0) != 10 or score(2) != 2 or score(6) != 30) return 0;
        return 42;
    }
}.start, 42 };

pub const case_5609 = .{ struct {
    fn List(comptime T: type) type {
        return struct {
            const Elem = switch (@typeInfo(T)) {
                .@"union" => |u| struct {
                    const Tag = u.tag_type orelse @compileError("untagged");
                    tags: Tag,
                },
                else => @compileError("not union"),
            };
            pub fn Field() type {
                return @FieldType(Elem, "tags");
            }
        };
    }
    const A = union(enum) { a: u32, b: []const u8 };
    const B = union(enum) { a: u32, b: []const u8 };
    pub fn start() u8 {
        if (List(A).Field() == List(B).Field()) return 1;
        return if (List(Selected).Field() == @typeInfo(A).@"union".tag_type.?) 17 else 42;
    }
    const Selected = B;
}.start, 42 };

pub const case_5610 = .{ struct {
    fn read(bytes: [12]u8) u8 {
        const words: [3]u32 = @bitCast(bytes);
        if (words[0] != 0x12345678 or words[1] != 0xabcdef00) return 1;
        return @truncate(words[2]);
    }
    pub fn start() u8 {
        var a = [3]u32{ 0x12345678, 0xabcdef00, 42 };
        const bytes: [12]u8 = @bitCast(a);
        a[0] = 0;
        if (bytes[0] != 0x78 or bytes[7] != 0xab) return 2;
        return read(bytes);
    }
}.start, 42 };

pub const case_5611 = .{ struct {
    const R = struct { a: usize };
    fn fill(r: *R, limit: usize) void {
        var i: usize = 0;
        while (i < limit) : (i += 1) {
            inline for (@typeInfo(R).@"struct".field_names, 0..) |name, j| {
                if (j == 0) {
                    @field(r, name) = i + 7;
                } else {
                    @field(@field(r, name).?, name) = i;
                }
            }
        }
    }
    pub fn start() usize {
        var r: R = .{ .a = 3 };
        fill(&r, 2);
        return r.a;
    }
}.start, 8 };

pub const case_5612 = .{ struct {
    fn Pair(comptime T: type) type {
        return struct { x: T, y: T };
    }
    fn make(x: anytype) Pair(@TypeOf(x)) {
        return .{ .x = x, .y = @trunc(x) };
    }
    pub fn start() u8 {
        inline for ([_]type{ f32, f80 }) |T| {
            const V = @Vector(2, T);
            var p: Pair(V) = undefined;
            p = make(V{ 1.5, -2.75 });
            if (p.x[0] != 1.5 or p.y[1] != -2.0) return 1;
        }
        return 42;
    }
}.start, 42 };

pub const case_5613 = .{ struct {
    fn read(n: u16) u16 {
        const Choice = union(enum) { off, on: u16 };
        const x = Choice{ .on = 999 };
        if (x != .on) return 0;
        const v = comptime switch (x) {
            .on => |value| value,
            else => 0,
        };
        return n + v;
    }
    pub fn start() u16 {
        return read(7);
    }
}.start, 1006 };

pub const case_5614 = .{ struct {
    const Pair = struct {
        a: u8,
        b: u8,
        fn init(a: u8, b: u8) Pair {
            return .{ .a = a, .b = b };
        }
    };
    const State = struct { prefix: u32, pair: Pair };
    var state: State = .{ .prefix = 9, .pair = .init(17, 25) };
    pub fn start() u8 {
        if (state.prefix != 9 or state.pair.a != 17) return 1;
        return state.pair.a + state.pair.b;
    }
}.start, 42 };

pub const case_5615 = .{ struct {
    const word = "B";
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
}.main, 147 };

pub const case_5616 = .{ struct {
    const rows = [_][]const u16{ &.{ 1, 2 }, &.{}, &.{3} };
    fn sum(comptime table: anytype) u16 {
        comptime {
            var n: u16 = 0;
            for (table) |row| {
                for (row) |x| n += x;
            }
            return n;
        }
    }
    pub fn start() u8 {
        return @intCast(comptime sum(rows) + 36);
    }
}.start, 42 };

pub const case_5617 = .{ struct {
    fn maybe(comptime T: type, present: bool) ?T {
        if (!present) return null;
        return @as(T, (1 << 256) + 3);
    }
    pub fn start() u8 {
        if (maybe(i258, false) != null) return 1;
        const n = maybe(i258, true) orelse return 2;
        if (-n != -(1 << 256) - 3) return 3;
        return 0;
    }
}.start, 0 };

pub const case_5618 = .{ struct {
    const U = union(enum) { empty, count: u16 };
    const Pair = struct { prefix: usize, item: U };
    fn make() Pair {
        return .{ .prefix = 3, .item = .{ .count = 17 } };
    }
    fn size(args: anytype) usize {
        return args[0].count;
    }
    fn measure(args: anytype) usize {
        const bytes: [size(args)]u8 = undefined;
        return bytes.len;
    }
    fn run() usize {
        const p = make();
        if (p.prefix == 0) return 1;
        return measure(.{p.item});
    }
    fn independent(n: usize) usize {
        const p = comptime make();
        return n + measure(.{p.item});
    }
    pub fn start() usize {
        const p = comptime make();
        return measure(.{p.item}) + (comptime run()) + (comptime independent(2));
    }
}.start, 53 };

pub const case_5619 = .{ struct {
    fn run(fail: bool, comptime E: type) E!void {
        if (fail) return error.Stop;
    }
    pub fn start() u8 {
        run(false, error{Stop}) catch return 1;
        run(true, error{ Other, Stop }) catch |err| {
            if (err == error.Stop) return 42;
            return 2;
        };
        return 3;
    }
}.start, 42 };

pub const case_5620 = .{ struct {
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
        return read(r, r.change());
    }
}.main, 65 };

pub const case_5621 = .{ struct {
    const E = error{ A, B, C };
    pub fn pick() u8 {
        return switch (E.B) {
            error.A, error.C => 9,
            error.B => 1,
        };
    }
}.pick, 1 };

pub const case_5622 = .{ struct {
    fn G(comptime T: type) type {
        return union(enum) { a: T, b };
    }
    const N = struct {
        fn G(comptime T: type) type {
            return union(enum) { a: T, b };
        }
    };
    const A = G(u8);
    fn value(x: A) u8 {
        return switch (x) {
            .a => |n| n,
            .b => 1,
        };
    }
    fn view(p: *const A) u8 {
        return switch (p.*) {
            .a => |n| n,
            .b => 1,
        };
    }
    fn put(p: *A, n: u8) void {
        p.* = .{ .a = n };
    }
    pub fn start() u8 {
        var x: A = .b;
        const p = &x;
        const before = view(p);
        put(p, 3);
        p.a += 1;
        return before * 100 + value(x) * 10 + view(&x) + value(.b) + view(&.{ .a = 6 }) + view(&.b);
    }
}.start, 152 };

pub const case_5623 = .{ struct {
    const E = enum(u8) { a = 5, b = 37 };
    pub fn start() u8 {
        const a = [_]E{.a};
        const c = .{.b} ++ a;
        return @backingInt(c[0]) + @backingInt(c[1]);
    }
}.start, 42 };

pub const case_5624 = .{ struct {
    fn make(comptime n: u8) [3]u8 {
        return .{ n, n + 1, n + 2 };
    }
    const bytes: [3]u8 = make(40);
    pub fn start() u8 {
        var buf: [4]u8 = undefined;
        buf[0..3].* = bytes;
        return buf[2];
    }
}.start, 42 };

pub const case_5625 = .{ struct {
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
        var b: Other(u8) = undefined;
        var p: ?*const Make(u8) = null;
        var q: ?*const Other(u8) = null;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_5626 = .{ struct {
    fn repeat(comptime n: usize, comptime m: usize, x: u32) [n]@Vector(m, u32) {
        return @splat(@splat(x));
    }
    pub fn start() u8 {
        const a = repeat(3, 5, 17);
        const b = comptime repeat(2, 3, 11);
        return @intCast(a[2][4] + b[1][2] + a.len * 10 + b.len);
    }
}.start, 60 };

pub const case_5627 = .{ struct {
    const end = 23;
    fn read() u8 {
        const a: [:end]const u8 = &.{};
        const b: [*:end]const u8 = a;
        comptime {
            if (a.len != 0 or a.ptr != b or a[0] != b[0]) unreachable;
        }
        return b[0];
    }
    pub fn main() u8 {
        return read();
    }
}.main, 23 };

pub const case_5628 = .{ struct {
    const Source = struct {
        const Fn = *align(1) const fn (u32) callconv(.c) u8;
        flags: usize,
        slot: extern union { handler: ?Fn, bits: usize },
    };
    fn add(x: u32) callconv(.c) u8 {
        return @intCast(x + 3);
    }
    pub fn start() u8 {
        const a = Source{ .flags = 4, .slot = .{ .handler = add } };
        return a.slot.handler.?(39);
    }
}.start, 42 };

pub const case_5629 = .{ struct {
    pub fn start() u8 {
        return f();
    }
    fn f() align(64) linksection(section) u8 {
        return 9;
    }
    const section = ".text";
}.start, 9 };

pub const case_5630 = .{ struct {
    const Mode = union(enum) {
        const Self = @This();
        quiet,
        loud,
        number: u8,
        fn eval(comptime self: Self, x: anytype) u8 {
            return switch (self) {
                .quiet => 0,
                .loud => x,
                .number => |n| n + x,
            };
        }
    };
    fn read(comptime mode: Mode, x: u8) u8 {
        return mode.eval(x);
    }
    pub fn start() u8 {
        return read(.loud, 10) + read(.{ .number = 19 }, 8);
    }
}.start, 37 };

pub const case_5631 = .{ struct {
    const Row = struct { number: u8 };
    const Other = struct { number: u8 };
    fn get(rows: []const Row) !?[]const Row {
        if (rows.len == 0) return error.Empty;
        return rows;
    }
    pub fn start() u8 {
        const rows = [_]Row{.{ .number = 42 }};
        if (get(&rows)) |result| {
            if (@TypeOf(result) != ?[]const Row) return 1;
            if (@TypeOf(result) == ?[]const Other) return 2;
            if (@TypeOf(result) == ?[]Row) return 4;
            return result.?[0].number;
        } else |_| return 3;
    }
}.start, 42 };

pub const case_5632 = .{ struct {
    const Format = struct { columns: u8, lines: u8 };
    fn Layout(comptime n: u8) type {
        return struct {
            cells: [n]u8,
            const size = 2 * n;
        };
    }
    fn Page(comptime format: Format) type {
        return struct {
            const Line = Layout(format.columns);
            const width = Line.size * format.lines + 2;
            const Row = struct {
                line: Line,
                fn fill(row: Row) [width]u8 {
                    return @splat(row.line.cells[row.line.cells.len - 1]);
                }
            };
            fn init(byte: u8) Row {
                var line: Line = undefined;
                line.cells = @splat(byte);
                return .{ .line = line };
            }
        };
    }
    pub fn start() u8 {
        const row = P.init(7);
        const bytes = row.fill();
        return @intCast(bytes[bytes.len - 1] + bytes.len);
    }
    const P = Page(.{ .lines = 2, .columns = 3 });
}.start, 21 };

pub const case_5633 = .{ struct {
    const Item = union(enum) { bytes: []const u8, empty };
    const Scratch = struct { buf: [2]u8 };
    pub fn start() u8 {
        const item = Queue(Item).get() catch return 0;
        return item.bytes[1];
    }
    fn Queue(Elem: type) type {
        return struct {
            fn get() error{Closed}!Elem {
                var scratch = Scratch{ .buf = .{ 7, 19 } };
                const items = [1]Elem{.{ .bytes = view(&scratch) }};
                return items[0];
            }
        };
    }
    fn view(p: *Scratch) []const u8 {
        _ = p;
        return "A+";
    }
}.start, 43 };

pub const case_5634 = .{ struct {
    const Catalog = union(enum) {
        items: []const Item,
        other: []const Item,
        const Item = struct { id: u8 };
        const sample: Catalog = .{ .items = &[2]Catalog.Item{ .{ .id = 7 }, .{ .id = 31 } } };
    };
    fn second(items: []const Catalog.Item) u8 {
        return items[1].id;
    }
    pub fn start() u8 {
        return second(Catalog.sample.items);
    }
}.start, 31 };

pub const case_5635 = .{ struct {
    const Item = struct {
        x: u8,
        fn member(item: Item, y: u8, z: u8) u8 {
            return item.x + y * 2 + z;
        }
    };
    const Other = struct {
        fn member(item: Item, y: u8, z: u8) u8 {
            return item.x + y + z * scale;
        }
    };
    pub fn start() u8 {
        const item = Item{ .x = 7 };
        const first = Item.member;
        const second = Other.member;
        return first(item, 3, 5) + second(item, 2, 4);
    }
    const scale = 5;
}.start, 47 };

pub const case_5636 = .{ struct {
    fn pick(skip: bool, k: u8) u8 {
        const ok = out: {
            if (skip) break :out false;
            switch (k) {
                0 => break :out true,
                else => break :out k == 7,
            }
        };
        return @intFromBool(ok);
    }
    pub fn start() u8 {
        return pick(true, 0) * 8 + pick(false, 0) * 4 + pick(false, 7) * 2 + pick(false, 3);
    }
}.start, 6 };

pub const case_5637 = .{ struct {
    pub fn start() u8 {
        return read();
    }
    fn read() u8 {
        const A = struct {
            const Item = struct { n: u8 };
        };
        const B = struct {
            const Alias = Item;
            const Item = extern struct { size: u8 = @sizeOf(Item), n: u16 };
        };
        const a: A.Item = .{ .n = 11 };
        const b: B.Alias = B.Item{ .n = 3 };
        return a.n + b.size;
    }
}.start, 15 };

pub const case_5638 = .{ struct {
    fn choose(t: bool) u8 {
        var a: [2:7]u8 = .{ 2, 3 };
        var b: [2:7]u8 = .{ 4, 5 };
        var c: [2]u8 = .{ 6, 8 };
        const tup = .{ 9, 10 };
        const x = if (t) a else b;
        const y = if (t) c else a;
        const z = if (t) tup else c;
        a[0] = 99;
        b[0] = 99;
        c[1] = 99;
        if (@TypeOf(x) != [2:7]u8 or @TypeOf(y) != [2]u8 or @TypeOf(z) != [2]u8) return 0;
        return x[0] + x[2] + y[1] + z[1];
    }
    pub fn start() u8 {
        return choose(true) + choose(false);
    }
}.start, 49 };

pub const case_5639 = .{ struct {
    var n: u8 = 0;
    fn attempt(bad: bool) error{Bad}!void {
        if (bad) return error.Bad;
    }
    fn work(bad: bool) !void {
        var x: u8 = 1;
        defer n += x;
        attempt(bad) catch |err| switch (err) {
            error.Bad => x += 3,
            else => |e| return e,
        };
        n *= 10;
    }
    pub fn start() u8 {
        work(false) catch unreachable;
        work(true) catch unreachable;
        return n;
    }
}.start, 14 };

pub const case_5640 = .{ struct {
    const Result = union(enum) { empty, bytes: []const u8 };
    const State = struct { input: []const u8, scratch: [2]u8 };
    fn read(s: *State) error{Empty}!Result {
        if (s.input.len == 0) return error.Empty;
        return .{ .bytes = s.input };
    }
    fn forward(input: []const u8) error{Empty}!Result {
        var state = State{ .input = input, .scratch = .{ 9, 7 } };
        return read(&state);
    }
    pub fn start() u8 {
        const result = forward("ab") catch return 0;
        return result.bytes[1];
    }
}.start, 98 };

pub const case_5641 = .{ struct {
    const T = enum { a, b, c };
    fn run(t: T, start_tag: T, flag: bool) u8 {
        var n: u8 = 40;
        outer: switch (t) {
            .a => {
                n += 1;
            },
            else => {
                inner: switch (start_tag) {
                    .a => {
                        n += 1;
                        continue :inner .b;
                    },
                    .b => {},
                    else => {
                        switch (flag) {
                            true => continue :outer .a,
                            false => unreachable,
                        }
                    },
                }
                n += 1;
            },
        }
        return n;
    }
    pub fn start() u8 {
        return run(.c, .c, true) + run(.c, .a, true) - 41;
    }
}.start, 42 };

pub const case_5642 = .{ struct {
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
        var b: Other(u8) = undefined;
        var p: ?*Make(u8) = null;
        var q: ?*Other(u8) = null;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_5643 = .{ struct {
    const R = struct { text: []const u8 };
    fn fill(r: *?R) void {
        if (r.* == null) r.* = .{ .text = "+" };
    }
    fn forward(input: ?R, out: *?R) void {
        var temp = input;
        fill(&temp);
        out.* = temp;
    }
    pub fn entry() u8 {
        var out: ?R = null;
        forward(null, &out);
        const first = out.?.text[0];
        forward(.{ .text = "A" }, &out);
        return first + out.?.text[0];
    }
}.entry, 108 };

pub const case_5644 = .{ struct {
    fn get(fail: bool) !u8 {
        if (fail) return error.Bad;
        return 21;
    }
    fn add(a: anytype, b: @TypeOf(a)) u8 {
        return (a catch 1) + (b catch 0);
    }
    pub fn start() u8 {
        if (add(get(true), get(false)) != 22) return 1;
        return add(get(false), get(false));
    }
}.start, 42 };

pub const case_5645 = .{ struct {
    const Item = struct { bytes: []const u8 };
    pub fn start() usize {
        var items = [_]Item{.{ .bytes = "x" }};
        return lend(&items);
    }
    fn lend(items: []Item) usize {
        var a = [_]u8{ 9, 8 };
        return use(items, &a);
    }
    fn use(items: anytype, bytes: []const u8) usize {
        return items[0].bytes.len + bytes.len;
    }
}.start, 3 };

pub const case_5646 = .{ struct {
    const Nodes = struct {
        const Member = packed struct(usize) {
            kind: Kind,
            n: @Int(.unsigned, @bitSizeOf(usize) - 2),
            const Kind = enum(u2) { one, two, three };
            fn make(x: usize) Member {
                return .{ .kind = .one, .n = @intCast(x) };
            }
            comptime {
                if (@alignOf(@This()) != 8) @compileError("alignment");
                if (@alignOf(Member) != @alignOf(@This())) @compileError("named alignment");
            }
        };
    };
    const Item = struct {
        id: usize,
        container: Container,
        const Container = union { prev: ?*Item, entry: *Nodes.Member };
        fn get() *Item {
            return @ptrCast(&words[0]);
        }
    };
    var words: [3]usize = .{ 9, 0, 1 };
    var target: usize = 74;
    pub fn start() usize {
        words[1] = @intFromPtr(&target);
        const p: *Item = .get();
        const entry = p.container.entry;
        if (entry.kind != .three or entry.n != 18) return 0;
        entry.n = 21;
        if (target != 86) return 1;
        entry.* = .make(17);
        return target;
    }
}.start, 68 };

pub const case_5647 = .{ struct {
    var n: u8 = 0;
    fn bump() void {
        n += 40;
    }
    fn run(cause: ?error{ Other, Canceled }) void {
        if (cause) |err| {
            switch (err) {
                error.Canceled => bump(),
                else => {},
            }
            n += 1;
        }
    }
    pub fn start() u8 {
        run(null);
        run(error.Other);
        run(error.Canceled);
        return n;
    }
}.start, 42 };

pub const case_5648 = .{ struct {
    const R = struct { saved: []u8, address: usize, ptr: [*]const u8 };
    fn gather(r: *R, out: [][]u8, parts: []const []u8) void {
        for (parts, 0..) |buf, i| out[i] = buf;
        out[parts.len] = r.saved[1..];
        save(r, parts[0]);
    }
    fn save(r: *R, p: []u8) void {
        r.saved = p;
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

pub const case_5649 = .{ struct {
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
}.optionalValue, 212 };

pub const case_5650 = .{ struct {
    const arch = @import("builtin").cpu.arch;
    const Code = switch (arch) {
        .arm => @compileError("unused"),
        else => enum(u16) { ok = 0, again = 260, _ },
    };
    fn decode(n: anytype) Code {
        const x: @Int(.signed, @typeInfo(@TypeOf(n)).int.bits) = @bitCast(n);
        return @fromBackingInt(@intCast(if (x > -4096 and x < 0) -x else 0));
    }
    pub fn start() u8 {
        if (decode(@as(i32, -4096)) != .ok) return 1;
        if (decode(@as(i32, -260)) != .again) return 2;
        if (decode(@as(i32, -4)) == Code.again) return 3;
        return @intCast(@backingInt(decode(@as(i32, -42))));
    }
}.start, 42 };

pub const case_5651 = .{ struct {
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
    pub fn start() usize {
        var a = [_]usize{ 7, 11 };
        run(add, .{ 24, &a[1] });
        return 2 * a[0] + a[1];
    }
}.start, 49 };

pub const case_5652 = .{ struct {
    const Item = struct { value: u8 };
    pub fn start() u8 {
        const Context = struct { item: Item = undefined, extra: u8 = 5 };
        var ctx = Context{};
        ctx.item = .{ .value = 37 };
        return ctx.item.value + ctx.extra;
    }
}.start, 42 };

pub const case_5653 = .{ struct {
    const Options = struct { wide: bool = false, width: u8 };
    fn Box(comptime opts: Options) type {
        return struct {
            pub const wide = opts.wide;
            pub const size = opts.width;
        };
    }
    const Small = struct {
        pub const Item = Box(.{ .width = 3 });
    };
    const Large = struct {
        pub const Item = Box(.{ .width = 6, .wide = true });
    };
    const items = [_]type{ Small.Item, Large.Item };
    pub fn start() u8 {
        var n: u8 = 0;
        inline for (items) |T| n = n * 10 + T.size + @intFromBool(T.wide);
        return n;
    }
}.start, 37 };

pub const case_5654 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const A = struct { f: *const fn (A) u8, n: u8 };
            fn foo(a: A) u8 {
                return a.n;
            }
        };
        var a: S.A = undefined;
        a.n = 78;
        a.f = S.foo;
        return a.f(a);
    }
}.start, 78 };

pub const case_5655 = .{ struct {
    pub fn start() u8 {
        const E = union(enum) { text: []const u8 };
        const W = union(enum) { item: E };
        const Source = E;
        var e = Source{ .text = "aI" };
        const row = .{W{ .item = e }};
        e = Source{ .text = "ab" };
        return row[0].item.text[1];
    }
}.start, 73 };

pub const case_5656 = .{ struct {
    const a = false;
    const b = true;
    const X = if (a or a or a) struct {
        const bit = 1;
    } else struct {
        const bit = 4;
    };
    const Y = if (b and a and @compileError("dead")) struct {
        const bit = 2;
    } else struct {
        const bit = 8;
    };
    const Z = if (a or b or @compileError("dead")) struct {
        const bit = 16;
    } else struct {
        const bit = 32;
    };
    pub fn start() u32 {
        return X.bit | Y.bit | Z.bit;
    }
}.start, 28 };

pub const case_5657 = .{ struct {
    fn table(rows: []?[*:0]const u8) error{Full}![]?[*:0]const u8 {
        return rows;
    }
    pub fn start() u8 {
        var rows = [_]?[*:0]const u8{ "*", null };
        const view = table(&rows) catch return 37;
        if (view.len != 2 or view[1] != null) return 2;
        return view[0].?[0];
    }
}.start, 42 };

pub const case_5658 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            const Self = @This();
            const Items = []T;
            items: Items,
            fn init() Self {
                return Self{ .items = &[_]T{} };
            }
        };
    }
    pub fn start() u8 {
        const b = Box([]align(16) u8).init();
        return @intCast(42 + b.items.len);
    }
}.start, 42 };

pub const case_5659 = .{ struct {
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
        saved = @intFromPtr(args[0].node);
        return 0;
    }
    var saved: usize = 0;
}.start, 2 };

pub const case_5660 = .{ struct {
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
        var a = A.init();
        a.put(Value{ .array = A.init() });
        const v = a.pop() orelse return 2;
        if (a.pop() != null) return 3;
        return @intFromBool(v == .array);
    }
}.start, 1 };

pub const case_5661 = .{ struct {
    fn List(T: type) type {
        return struct {
            items: []T,
            used: usize = 0,
            fn next(self: *@This()) *T {
                self.used += 1;
                return &self.items[self.used - 1];
            }
            fn put(self: *@This(), item: T) void {
                self.next().* = item;
            }
        };
    }
    pub fn start() usize {
        const Tag = enum { a, b };
        var tags: [2]Tag = undefined;
        tags[1] = .a;
        var list: List(Tag) = .{ .items = &tags };
        list.put(.b);
        if (tags[0] != .b or tags[1] != .a) return 0;
        return list.used;
    }
}.start, 1 };

pub const case_5662 = .{ struct {
    const Handle = struct { ptr: ?*anyopaque };
    const Reader = struct { ops: *const Ops, bytes: [2]u8 };
    const Result = struct { n: u8 };
    var saved: usize = 0;
    pub fn start() u8 {
        var reader = Reader{ .ops = &.{ .read = read }, .bytes = .{ 7, 42 } };
        const result = parse(.{ .ptr = null }, &reader) catch return 1;
        return result.n;
    }
    inline fn parse(h: Handle, reader: *Reader) error{Busy}!Result {
        if (h.ptr != null) return error.Busy;
        return .{ .n = relay(reader) };
    }
    fn relay(r: *Reader) u8 {
        return r.ops.read(r);
    }
    const Ops = struct { read: *const fn (*Reader) u8 };
    fn read(r: *Reader) u8 {
        return leaf(r);
    }
    fn leaf(r: *Reader) u8 {
        return r.bytes[0];
    }
}.start, 7 };

pub const case_5663 = .{ struct {
    fn Result(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .error_union => T,
            else => error{Bad}!T,
        };
    }
    fn wrap(comptime T: type, x: u8) Result(T) {
        if (x == 0) return error.Bad;
        return x;
    }
    pub fn start() u8 {
        if (wrap(u8, 0)) |_| return 1 else |err| if (err != error.Bad) return 2;
        return wrap(u8, 42) catch return 3;
    }
}.start, 42 };

pub const case_5664 = .{
    struct {
        const Nodes = struct {
            const Member = struct { n: usize };
        };
        const Item = struct {
            id: usize,
            container: Container,
            const Container = union { prev: ?*Item, entry: *Nodes.Member };
            fn get() *Item {
                return @ptrCast(&words[0]);
            }
        };
        // Debug layout: id, payload, active field index.
        var words: [3]usize = .{ 9, 0, 1 };
        var target: usize = 73;
        pub fn start() usize {
            words[1] = @intFromPtr(&target);
            const p: *Item = .get();
            const entry = p.container.entry;
            entry.n += 4;
            return target;
        }
    }.start,
    77,
};

pub const case_5665 = .{ struct {
    fn List(comptime n: usize) type {
        return struct {
            heads: [n]?*Item = @splat(null),
            const Item = struct { value: u8 };
        };
    }
    pub fn start() u8 {
        const L = List(3);
        var list = L{};
        var items: [1]L.Item = undefined;
        items[0].value = 17;
        list.heads[2] = &items[0];
        for (list.heads, 0..) |head, i| {
            list.heads[2] = null;
            items[0].value = 43;
            if (head) |it| return it.value + @as(u8, @intCast(i));
        }
        return 1;
    }
}.start, 45 };

pub const case_5666 = .{ struct {
    const Row = struct {
        value: u8,
        fn make(comptime count: u8, x: u8, data: *const [4]u8) Row {
            comptime var index: usize = undefined;
            comptime var extra: u8 = 1;
            comptime {
                index = count;
                while (index > 2) : (index -= 1) {}
                for (0..count) |_| extra += 2;
            }
            return .{ .value = data[index] + x + extra };
        }
    };
    pub fn start() u8 {
        const data: [4]u8 = .{ 1, 2, 30, 4 };
        return Row.make(3, 5, &data).value;
    }
}.start, 42 };

pub const case_5667 = .{ struct {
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
}.argumentFalse, 7 };

pub const case_5668 = .{ struct {
    fn Cell(comptime T: type) type {
        return struct { n: T };
    }
    pub fn start() u8 {
        const Outer = struct {
            const Inner = Cell(u16);
            item: Inner,
        };
        const v = Outer{ .item = .{ .n = 298 } };
        return @truncate(v.item.n);
    }
}.start, 42 };

pub const case_5669 = .{ struct {
    const Status = enum { disabled, allowed, expected };
    const Hint = union(enum) { bool: bool, options: struct { resolve: ?bool = null }, registration: struct { x: u32, resolve: ?bool = null } };
    fn hints(provider: ?Hint) u32 {
        const a: Status, const b: Status = if (provider) |hint| switch (hint) {
            .bool => |v| if (v) .{ .expected, .expected } else .{ .disabled, .disabled },
            inline .options, .registration => |options| .{
                .expected,
                if (options.resolve orelse false) .expected else .disabled,
            },
        } else .{ .disabled, .disabled };
        return @as(u32, @backingInt(a)) * 10 + @backingInt(b);
    }
    pub fn start() u8 {
        if (hints(.{ .bool = true }) != 22) return 1;
        if (hints(.{ .registration = .{ .x = 1 } }) != 20) return 2;
        return if (hints(.{ .options = .{ .resolve = true } }) == 22) 42 else 0;
    }
}.start, 42 };

pub const case_5670 = .{ struct {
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
    var box: Box(.{}) = .init;
}.start, 37 };

pub const case_5671 = .{ struct {
    const Id = union(enum) {
        empty,
        data: Data,
        const Data = struct { bytes: [32]u8, len: u8 };
    };
    fn make(bytes: []const u8) Id {
        var result: Id = .{ .data = .{ .bytes = undefined, .len = @intCast(bytes.len) } };
        @memcpy(result.data.bytes[0..bytes.len], bytes);
        return result;
    }
    pub fn start() u8 {
        const id = make("a(");
        return id.data.bytes[1] + id.data.len;
    }
}.start, 42 };

pub const case_5672 = .{ struct {
    const U = union(enum) { v: u8, none };
    fn read(x: u8) !U {
        if (x == 0) return error.Other;
        if (x == 1) return error.Bad;
        return .{ .v = x };
    }
    fn apply(f: *const fn (u8) error{ Bad, Missing, Other }!U, x: u8) u8 {
        const val = f(x) catch |e| switch (e) {
            error.Bad => return 1,
            error.Other => return 2,
            error.Missing => return 3,
        };
        return val.v;
    }
    pub fn start() u8 {
        return apply(read, 40) + apply(read, 0);
    }
}.start, 42 };

pub const case_5673 = .{ struct {
    const Config = struct { force: bool = false, mac: bool = false };
    const Sys = struct { comptime config: Config = .{ .force = true }, map: *const u32 };
    fn never(comptime S: type, s: *S) error{Bad}!u32 {
        if (S == Sys) @compileError("analyzed");
        return s.map.*;
    }
    fn path(comptime S: type, s: *S, k: u32) error{Bad}!u32 {
        fallback: {
            if (s.config.force and k != 1) break :fallback;
            const env: u32, var owned: bool = opt: {
                if (k == 1 and s.map.* == 8) break :opt .{ k, false };
                if (s.config.force) break :fallback;
                break :opt .{ try never(S, s), true };
            };
            if (owned) {
                owned = false;
                return env + 1;
            }
            return env;
        }
        return 10;
    }
    pub fn start() u8 {
        const e: u32 = 9;
        var s: Sys = .{ .map = &e };
        const a = path(Sys, &s, 1) catch return 1;
        const f: u32 = 8;
        s = .{ .map = &f };
        const b = path(Sys, &s, 1) catch return 2;
        const c = path(Sys, &s, 2) catch return 3;
        return @intCast(a * 3 + b * 2 + c);
    }
}.start, 42 };

pub const case_5674 = .{ struct {
    fn next(n: usize, fail: bool) error{ End, Failed }!usize {
        if (n < 7) return 3;
        if (fail) return error.Failed;
        return error.End;
    }
    fn sum(fail: bool) error{Failed}!usize {
        var n: usize = 2;
        while (true) {
            n += next(n, fail) catch |err| switch (err) {
                error.End => break,
                else => |e| return e,
            };
        }
        return n + 1;
    }
    pub fn start() u8 {
        const n = sum(false) catch return 1;
        if (n != 9) return 2;
        _ = sum(true) catch return 42;
        return 3;
    }
}.start, 42 };

pub const case_5675 = .{ struct {
    const Node = struct { parent: usize, n: u32 };
    fn get(nodes: []Node, i: usize) u32 {
        var current: *Node = &nodes[0];
        if (i != 0) current = &nodes[i];
        const original = current;
        var cur = original;
        while (cur.parent != 0) cur = &nodes[cur.parent];
        return cur.n;
    }
    pub fn start() u32 {
        var nodes = [_]Node{ .{ .parent = 0, .n = 17 }, .{ .parent = 0, .n = 42 }, .{ .parent = 1, .n = 5 } };
        if (get(&nodes, 0) != 17) return 0;
        return get(&nodes, 2);
    }
}.start, 42 };

pub const case_5676 = .{ struct {
    fn probe(comptime init: anytype) bool {
        var v: @TypeOf(init) = undefined;
        v = init;
        const p = &v[1];
        if (p != &v[0] or p.* != init[1]) return false;
        const old = p.*;
        v[1] = init[0];
        if (p.* == old or p.* != init[0] or old != init[1]) return false;
        p.* = 13;
        return v[0] == init[0] and v[1] == 13 and old != v[1];
    }
    pub fn start() u8 {
        return if (probe(@Vector(2, u128){ 0x80000000000000000000000000000005, 0x123456789abcdef00000000000000005 })) 42 else 0;
    }
}.start, 42 };

pub const case_5677 = .{ struct {
    const Other = struct { n: u8 };
    const Link = struct {
        n: u8,
        fn init(n: u8) Link {
            return .{ .n = n };
        }
    };
    const Result = struct { link: ?Link = null };
    fn parse(input: ?u8) u8 {
        const result: Result = .{ .link = if (input) |n| .init(n) else null };
        if (result.link) |l| return l.n;
        return 1;
    }
    pub fn start() u8 {
        return parse(41) + parse(null);
    }
}.start, 42 };

pub const case_5678 = .{ struct {
    fn make(T: type) error{Bad}!T {
        var u: T = undefined;
        fill(T, &u);
        return u;
    }
    fn fill(T: type, out: *T) void {
        init(out);
    }
    fn init(out: anytype) void {
        const info = @typeInfo(@TypeOf(out.*)).@"union";
        out.* = @unionInit(@TypeOf(out.*), info.field_names[1], undefined);
        write(&@field(out.*, info.field_names[1]));
    }
    fn write(dst: anytype) void {
        dst.* = "a*";
    }
    pub fn start() u8 {
        const U = union(enum) { empty, data: []const u8 };
        const u = make(U) catch return 1;
        return u.data[1];
    }
}.start, 42 };
/// An undefined bool is any byte in memory, but its integer is 0 or 1, so
/// the index is in range and its check may go.
pub const case_undefined_bool = .{ struct {
    const O = struct { flag: bool };
    var table: [2]u8 = .{ 42, 42 };
    noinline fn get(o: *const O) u8 {
        return table[@intFromBool(o.flag)];
    }
    pub fn start() u8 {
        var o: O = undefined;
        _ = &o;
        return get(&o);
    }
}.start, 42 };

pub const case_5679 = .{ struct {
    var index: usize = 1;
    fn at(i: usize) u32 {
        const v: @Vector(2, u32) = .{ 1, 2 };
        return (v + v)[i];
    }
    pub fn start() u8 {
        const flags: @Vector(3, bool) = .{ true, false, true };
        const S = struct { v: @Vector(4, u7) };
        const s: S = .{ .v = .{ 5, 6, 7, 8 } };
        if (flags[index] or !flags[index + 1]) return 1;
        if (s.v[index] != 6) return 2;
        return if (at(index) == 4 and at(0) == 2) 42 else 3;
    }
}.start, 42 };

pub const case_5680 = .{ struct {
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    pub fn start() u8 {
        comptime {
            var words: [3]u32 = .{ 1, 2, 3 };
            var p: [*]u16 = @ptrCast(&words[2]);
            p -= 3;
            check(p == @as([*]u16, @ptrCast(&words)) + 1);
            const S = extern struct { a: u32, b: [2]u16, c: u32 };
            var s: S = .{ .a = 1, .b = .{ 2, 3 }, .c = 4 };
            var q: [*]u32 = @ptrCast(&s.c);
            q -= 2;
            q[0] = 77;
            check(s.a == 77 and s.c == 4);
            const cp: *u32 = &s.c;
            const parent: *S = @fieldParentPtr("c", @as(*u32, @ptrCast(@alignCast(@as([*]u8, @ptrCast(cp))))));
            check(parent == &s);
        }
        return 42;
    }
}.start, 42 };

pub const case_5681 = .{ struct {
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    pub fn start() u8 {
        const A = struct { x: u32, y: u32 };
        const B = extern struct { lo: u16, hi: u16, last: u32 };
        const C = struct { first: u32, last: u32 };
        const a: A = .{ .x = 1, .y = 42 };
        const b: *const B = @ptrCast(&a);
        const c: *const C = @ptrCast(&a);
        comptime {
            check(&b.last != &a.y);
            check(&a.y != &c.last);
            check(&b.last != &c.last);
            check(&c.last == &c.last);
            const grid = [2][2]u8{ .{ 1, 2 }, .{ 3, 4 } };
            check(@as([*]const u8, @ptrCast(&grid)) + 2 == @as([*]const u8, &grid[1]));
        }
        return a.y;
    }
}.start, 42 };

pub const case_5682 = .{
    struct {
        fn check(ok: bool) void {
            if (!ok) unreachable;
        }
        pub fn start() u8 {
            comptime {
                // A view past the end is fine as long as nothing past it is used.
                var words: [3]u32 = .{ 1, 2, 3 };
                const halves: *[9]u16 = @as([*]u16, @ptrCast(&words))[1..10];
                halves[1] = 0x1234;
                halves[2] = 0xabcd;
                check(words[1] == 0xabcd1234);
                // A field keeps its type when stored to through a cast pointer.
                var s: struct { a: u32, b: u8 } = .{ .a = 1, .b = 2 };
                const signed: *i32 = @ptrCast(&s.a);
                signed.* = -1;
                check(s.a == 0xffffffff);
                // Payloads, union fields and packed fields as other types.
                var o: ?u32 = 5;
                @as(*[4]u8, @ptrCast(&o.?))[1] = 1;
                check(o.? == 0x105);
                var e: anyerror!u32 = 5;
                @as(*[4]u8, @ptrCast(&(e catch unreachable)))[1] = 1;
                check((e catch 0) == 0x105);
                var u: union(enum) { a: u32, b: u8 } = .{ .a = 5 };
                @as(*[4]u8, @ptrCast(&u.a))[1] = 1;
                check(u.a == 0x105);
            }
            return 42;
        }
    }.start,
    42,
};

pub const case_5683 = .{
    struct {
        fn check(ok: bool) void {
            if (!ok) unreachable;
        }
        pub fn start() u8 {
            comptime {
                // Pointers to memory have no bytes, but pointer types share them.
                var x: u32 = 3;
                var y: u32 = 4;
                var p: *u32 = &x;
                const view: *?*i32 = @ptrCast(&p);
                check(view.*.?.* == 3);
                view.* = @ptrCast(&y);
                check(p == &y);
                const Pair = extern struct { p: *u32, q: ?*u32 };
                var ptrs = [2]*u32{ &x, &x };
                const pair: *Pair = @ptrCast(&ptrs);
                check(pair.*.q.? == &x);
                pair.* = .{ .p = &x, .q = &y };
                check(ptrs[0] == &x and ptrs[1] == &y);
                var many: ?[*]const u8 = null;
                const c: *[*c]const u8 = @ptrCast(&many);
                check(c.* == null);
                c.* = "xy";
                check(many.?[1] == 'y');
                // What a widening view loads has the type it is viewed as.
                const Narrow = error{A};
                const narrow: Narrow!u8 = 4;
                const wide = @as(*const anyerror!u8, &narrow).*;
                check(@TypeOf(wide) == anyerror!u8);
                const opts = @as(*const [2]?*u32, @ptrCast(&ptrs)).*;
                check(opts[1].? == &y);
            }
            return 42;
        }
    }.start,
    42,
};

pub const case_5684 = .{ struct {
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    pub fn start() u8 {
        comptime {
            var x: u8 = 1;
            var addr: ?*const u8 = &x;
            const p = &addr.?;
            addr = null;
            check(@intFromPtr(@as(*allowzero const u8, @ptrCast(@as(*const ?*const u8, @ptrCast(p)).*))) == 0);
            addr = &x;
            check(p.* == &x);
            var e: anyerror!?*const u8 = &x;
            const q = &(e catch unreachable).?;
            e = error.A;
            const y: u8 = 8;
            e = &y;
            check(q.*.* == 8);
        }
        return 42;
    }
}.start, 42 };

pub const case_5685 = .{
    struct {
        const E = enum { a, b };
        const P = packed struct { a: u4, b: u4 };
        const U = union(enum) { x: u8, y };
        var byte: u8 = 5;
        var tag: E = .a;
        var flag = true;
        fn isComptime(comptime x: bool) void {
            _ = x;
        }
        fn equal(b: u8, a: ?u8) void {
            const n: u8 = undefined;
            const o: ?u8 = undefined;
            isComptime(b == n);
            isComptime(n != b);
            isComptime(n < b);
            isComptime(b == undefined);
            isComptime(a == o);
            isComptime(o != null);
            isComptime(!(o == null));
        }
        pub fn start() u8 {
            equal(byte, byte);
            isComptime(tag == @as(E, undefined));
            isComptime(@as(anyerror, error.A) != @as(anyerror, undefined));
            isComptime(flag == @as(bool, undefined));
            isComptime(&byte == @as(*u8, undefined));
            isComptime(P{ .a = 1, .b = 2 } == @as(P, undefined));
            isComptime(@as(U, undefined) == .x);
            isComptime(@as([*c]u8, undefined) < @as([*c]u8, &byte));
            // The range of the type decides, whatever the value.
            const n: u8 = undefined;
            return if (n < 256 and n != -1) 42 else 0;
        }
    }.start,
    42,
};

pub const case_5686 = .{ struct {
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    pub fn start() u8 {
        const Other = enum { a, b };
        const U = union(enum) { empty, data: u8, zero: u0, other: Other };
        const tagged: U = .zero;
        const init: U = .{ .zero = undefined };
        comptime {
            const S = struct { a: u0, b: u8, c: void };
            const s: [2]S = undefined;
            check(s[1].a + 0 == 0);
            const v: @Vector(3, u0) = undefined;
            check(@reduce(.Add, v) == 0);
            const One = union(enum) { none: noreturn, only: u0 };
            const one: One = undefined;
            check(one == .only and one.only == 0);
            const never: ?noreturn = undefined;
            check(never == null);
        }
        const x = switch (tagged) {
            .zero => |z| @as(u8, 21) + z,
            else => 1,
        };
        const y = switch (init) {
            .zero => |z| @as(u8, 21) + z,
            else => 1,
        };
        return x + y;
    }
}.start, 42 };

pub const case_5687 = .{
    struct {
        var byte: u8 = 200;
        fn check(ok: bool) void {
            if (!ok) unreachable;
        }
        pub fn start() u8 {
            const n: u8 = undefined;
            comptime {
                check(@addWithOverflow(n, 0)[1] == 0 and @addWithOverflow(0, n)[1] == 0);
                check(@subWithOverflow(n, 0)[1] == 0);
                const zero = @mulWithOverflow(0, n);
                check(zero[0] == 0 and zero[1] == 0 and @mulWithOverflow(n, 1)[1] == 0);
            }
            // Also when the other operand is only known at runtime.
            if (comptime @TypeOf(n) != u8) return 0;
            const sum = @addWithOverflow(byte, 0);
            const difference = @subWithOverflow(0, byte);
            if (sum[0] != 200 or sum[1] != 0 or difference[0] != 56 or difference[1] != 1) return 1;
            return 42;
        }
    }.start,
    42,
};

pub const case_5688 = .{ struct {
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    pub fn start() u8 {
        comptime {
            var p: [*]u8 = undefined;
            p += 1;
            p -= 1;
            var zeros = [2]u0{ 0, 0 };
            var q: [*]u0 = &zeros;
            q -= 1;
            check(q[0] == 0);
        }
        return 42;
    }
}.start, 42 };

pub const case_5689 = .{
    struct {
        var small: f32 = -0.0;
        var pair: @Vector(2, f32) = .{ 1, 2 };
        fn check(ok: bool) void {
            if (!ok) unreachable;
        }
        pub fn start() u8 {
            // f32 cannot hold 16777217, but does not need to.
            if (@min(small, 16777217, -3) != -3) return 1;
            if (@max(16777217, small, @as(f32, 33554432)) != 33554432) return 2;
            const v = @min(@Vector(2, i32){ 16777217, 3 }, pair, @Vector(2, i32){ 0, 16777217 });
            if (v[0] != 0 or v[1] != 2) return 3;
            comptime {
                check(@min(@as(f32, 1), 16777217) == 1);
                check(@max(3, 2.5, 1) == 3);
                const n: u8 = undefined;
                _ = @min(@as(u8, 3), n);
                _ = @max(@Vector(2, u8){ 1, 2 }, @as(@Vector(2, u8), undefined));
            }
            return 42;
        }
    }.start,
    42,
};

pub const case_5690 = .{ struct {
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    pub fn start() u8 {
        comptime {
            const single: u32 = 0x7f800123;
            const a: f32 = @bitCast(single);
            check(@as(u32, @bitCast(@floor(a))) == single);
            check(@as(u32, @bitCast(@ceil(a))) == single);
            check(@as(u32, @bitCast(@trunc(a))) == single);
            check(@as(u32, @bitCast(@round(a))) == single);
            const double: u64 = 0xfff0000000000123;
            const b: f64 = @bitCast(double);
            check(@as(u64, @bitCast(@floor(b))) == double);
        }
        return 42;
    }
}.start, 42 };

pub const case_5691 = .{ struct {
    const T = struct { u8, u16 };
    const N = @Tuple(&@as([11]type, @splat(u8)));
    pub fn start() u8 {
        if (!@hasField(T, "0") or !@hasField(T, "1") or @hasField(T, "2")) return 1;
        if (@hasField(T, "01") or @hasField(T, "00") or @hasField(T, "+1") or @hasField(T, "")) return 2;
        if (!@hasField(N, "10") or @hasField(N, "1_0") or @hasField(N, "0xa")) return 3;
        if (@hasField(T, "4294967296")) return 4;
        return 42;
    }
}.start, 42 };

pub const case_5692 = .{ struct {
    pub fn start() u8 {
        if (!@hasField([]const u8, "len") or !@hasField([:0]u8, "ptr") or @hasField([]u8, "x")) return 1;
        if (!@hasField([3]u8, "len") or @hasField([3]u8, "ptr")) return 2;
        return 42;
    }
}.start, 42 };

pub const case_5693 = .{ struct {
    fn read(x: *u8) u8 {
        switch (x.*) {
            inline 1, 2 => |*p| {
                if (@TypeOf(p) != *const u8) return 1;
                comptime if (p.* == 0) unreachable;
                x.* = 9;
                return p.*;
            },
            else => |*p| {
                if (@TypeOf(p) != *u8) return 2;
                p.* += 1;
                return x.*;
            },
        }
    }
    pub fn start() u8 {
        var a: u8 = 2;
        var b: u8 = 39;
        if (read(&a) != 2 or a != 9) return 3;
        return read(&b) + 2;
    }
}.start, 42 };

pub const case_5694 = .{ struct {
    const P = packed struct(u8) { a: u4, b: u4 };
    fn read(x: P) u8 {
        return switch (x) {
            .{ .a = 1, .b = 2 } => |v| comptime (v.a + @as(u8, v.b) * 10),
            inline .{ .a = 3, .b = 4 }, .{ .a = 5, .b = 6 } => |v| comptime (v.a + @as(u8, v.b) * 10),
            else => |v| v.a,
        };
    }
    pub fn start() u8 {
        if (read(.{ .a = 1, .b = 2 }) != 21) return 1;
        if (read(.{ .a = 3, .b = 4 }) != 43) return 2;
        if (read(.{ .a = 5, .b = 6 }) != 65) return 3;
        return read(.{ .a = 7, .b = 7 }) + 35;
    }
}.start, 42 };

pub const case_5695 = .{ struct {
    fn run(n: u8) u8 {
        return sw: switch (n) {
            1, 2 => |*p| continue :sw p.* + 5,
            3 => |*p| {
                _ = p;
                continue :sw 34;
            },
            else => |*p| p.*,
        };
    }
    pub fn start() u8 {
        return run(1) + run(3) + run(2) - 5;
    }
}.start, 42 };

pub const case_5696 = .{ struct {
    const S = struct { a: [0]type, b: u8, c: [0]fn (u8) noreturn };
    fn get(s: *const S) u8 {
        return s.b;
    }
    pub fn start() u8 {
        if (@sizeOf([0]fn (u8) noreturn) != 0 or @sizeOf([0]comptime_int) != 0) return 1;
        if (@sizeOf(S) != @alignOf(fn (u8) noreturn)) return 2;
        var s: S = .{ .a = .{}, .b = 41, .c = .{} };
        s.b += 1;
        return get(&s);
    }
}.start, 42 };

pub const case_5697 = .{ struct {
    const T = struct { i16, comptime i16 = -10, comptime []const u8 = "ab" };
    fn number() i16 {
        return 7;
    }
    pub fn start() i16 {
        const a = T{number()};
        const b = &T{ number(), -10 };
        const c: T = .{number()};
        const p: *const T = &.{number()};
        var d: T = undefined;
        d = .{number() * 4};
        if (a[1] != -10 or b[2][1] != 'b' or p[1] != -10) return 1;
        return a[0] + b[0] + c[0] + p[0] + d[0] - 14 + @as(i16, @intCast(a[2].len)) - 2;
    }
}.start, 42 };

pub const case_5698 = .{ struct {
    fn at(n: i32) usize {
        const p: [*c]u8 = n;
        return @intFromPtr(p);
    }
    fn wide(n: i64) usize {
        const p: [*c]align(1) const u32 = n;
        return @intFromPtr(p);
    }
    pub fn start() u8 {
        if (at(-1) != ~@as(usize, 0) or at(16) != 16 or wide(-7) != ~@as(usize, 6)) return 1;
        const known: [*c]u8 = @as(i8, -2);
        if (@intFromPtr(known) != ~@as(usize, 1)) return 2;
        if (@as([*c]u8, 0) != null) return 3;
        if (!@typeInfo([*c]u8).pointer.attrs.@"allowzero") return 4;
        return 42;
    }
}.start, 42 };

pub const case_5699 = .{ struct {
    const E = error{ A, Z };
    fn widen(x: ?error{Z}!u32) ?E!u32 {
        return x;
    }
    fn nested(x: error{A}!?*u8) E!?*const u8 {
        return x;
    }
    fn slices(x: ?error{Z}![]u8) ?anyerror![]const u8 {
        return x;
    }
    pub fn start() u32 {
        if (widen(null) != null) return 1;
        if (widen(error.Z).?) |_| return 2 else |e| if (e != error.Z) return 3;
        var b: u8 = 40;
        const n = nested(&b) catch return 4;
        b += 1;
        if (n.?.* != 41) return 5;
        if ((nested(null) catch return 6) != null) return 7;
        if (nested(error.A)) |_| return 8 else |e| if (e != error.A) return 9;
        var a = [_]u8{ 3, 4 };
        const s = (slices(&a) orelse return 10) catch return 11;
        a[1] = 1;
        if (s.len != 2) return 12;
        const known: ?error{Z}!u32 = 41;
        const wide: ?E!u32 = comptime known;
        const bad: ?error{Z}!u32 = error.Z;
        const wide_bad: ?E!u32 = comptime bad;
        if (wide_bad.?) |_| return 13 else |e| if (e != error.Z) return 14;
        return (widen(41).? catch return 15) + (wide.? catch return 16) - 41 + s[1];
    }
}.start, 42 };

pub const case_5700 = .{ struct {
    fn many(p: ??[*]u8) ??[*]const u8 {
        return p;
    }
    fn slice(p: ??[]u8) ??[]const u8 {
        return p;
    }
    fn array(p: [2]?[*]u8) [2]?[*]const u8 {
        return p;
    }
    fn vector(p: @Vector(2, *u8)) @Vector(2, *const u8) {
        return p;
    }
    fn tuple(p: struct { *u8, ?[*:0]u8 }) struct { *const u8, ?[*:0]const u8 } {
        return p;
    }
    fn state(p: ??[*]const u8) u8 {
        if (p == null) return 1;
        if (p.? == null) return 2;
        return p.?.?[1];
    }
    pub fn start() u8 {
        var a = [_:0]u8{ 17, 42 };
        if (state(many(null)) != 1) return 1;
        if (state(many(@as(?[*]u8, null))) != 2) return 2;
        if (state(many(&a)) != 42) return 3;
        if (slice(null) != null or slice(@as(?[]u8, null)).? != null or slice(&a).?.?[1] != 42) return 4;
        const arr = array(.{ null, &a });
        if (arr[0] != null or arr[1].?[0] != 17) return 5;
        const v = vector(.{ &a[1], &a[0] });
        if (v[0].* != 42 or v[1].* != 17) return 6;
        const t = tuple(.{ &a[0], &a });
        if (t[0].* != 17 or t[1].?[2] != 0) return 7;
        const inner: ?[*]const u8 = null;
        const known: ??[*]const volatile u8 = comptime @as(??[*]const u8, inner);
        if (known == null or known.? != null) return 8;
        return state(many(&a));
    }
}.start, 42 };

pub const case_5701 = .{ struct {
    fn one(p: *u16) *[1]u16 {
        return p;
    }
    fn nested(p: *[2]u16) *[1][2]u16 {
        return p;
    }
    fn c(p: *u16) *[1]c_ushort {
        return p;
    }
    pub fn start() u16 {
        var data = [_]u16{ 11, 0 };
        const s = @as(*[1:0]u16, &data[0]);
        s[0] += 1;
        if (s[1] != 0) return 1;
        one(&data[0])[0] += 10;
        nested(&data)[0][0] += 10;
        c(&data[0])[0] += 10;
        const x: u16 = 5;
        const k: *const [1]u16 = comptime &x;
        if (k[0] != 5) return 2;
        return data[0];
    }
}.start, 42 };

pub const case_5702 = .{
    struct {
        fn zero(p: *u32) *allowzero u32 {
            return p;
        }
        fn opt(p: ?*u32) ?*allowzero u32 {
            return p;
        }
        fn asZero(p: ?*u32) *allowzero u32 {
            return p;
        }
        fn asOpt(p: *allowzero u32) ?*u32 {
            return p;
        }
        fn fromC(p: [*c]u32) ?*u32 {
            return p;
        }
        fn toC(p: ?[*]u32) [*c]const u32 {
            return p;
        }
        fn any(p: *allowzero const u32) *const anyopaque {
            return p;
        }
        pub fn start() u32 {
            var x: u32 = 40;
            zero(&x).* += 1;
            // Address zero, wrapped: not null.
            if (opt(null) == null or @intFromPtr(opt(null).?) != 0) return 1;
            opt(&x).?.* += 1;
            if (@intFromPtr(asZero(null)) != 0 or asZero(&x).* != 42) return 2;
            if (asOpt(@ptrFromInt(0)) != null or asOpt(&x).?.* != 42) return 3;
            if (fromC(null) != null or fromC(&x).?.* != 42) return 4;
            if (toC(null) != null or toC(@ptrCast(&x))[0] != 42) return 5;
            if (any(&x) != @as(*const anyopaque, &x)) return 6;
            const known: ?*u32 = null;
            if (@intFromPtr(comptime @as(*allowzero u32, known)) != 0) return 7;
            return x;
        }
    }.start,
    42,
};

pub const case_5703 = .{ struct {
    const E = error{ A, Z };
    fn read(p: *const ?error{Z}!u8) *const ?E!u8 {
        return p;
    }
    fn slice(p: []const ?*u8) []const ?*const u8 {
        return p;
    }
    fn copy(out: []?E!u8, in: []const ?error{Z}!u8) void {
        @memcpy(out, in);
    }
    pub fn start() u8 {
        var x: ?error{Z}!u8 = error.Z;
        const p = read(&x);
        if (p.*.?) |_| return 1 else |e| if (e != error.Z) return 2;
        x = 40;
        var n: u8 = 1;
        const s = slice(&.{ null, &n });
        if (s[0] != null) return 3;
        n = 2;
        var out: [2]?E!u8 = undefined;
        copy(&out, &.{ x, null });
        if (out[1] != null) return 4;
        if ((out[0].? catch 0) != 40) return 5;
        const known: [2]?error{Z}!u8 = .{ null, 7 };
        const seen: []const ?E!u8 = comptime &known;
        if (comptime (seen[0] != null or (seen[1].? catch 0) != 7)) return 6;
        return (p.*.? catch return 7) + s[1].?.*;
    }
}.start, 42 };

pub const case_5704 = .{ struct {
    fn pick(c: bool, a: ??[*]u8, b: ??[*]const u8) u8 {
        const p = if (c) a else b;
        if (@TypeOf(p) != ??[*]const u8) return 0;
        return p.?.?[0];
    }
    fn pair(c: bool, a: [2]error{A}!*u8, b: [2]error{ A, B }!*const u8) u8 {
        const p = if (c) a else b;
        if (@TypeOf(p) != [2]error{ A, B }!*const u8) return 0;
        return (p[1] catch return 0).*;
    }
    pub fn start() u8 {
        var a = [_]u8{ 20, 1 };
        const b = [_]u8{ 1, 2 };
        return pick(true, &a, &b) + pick(false, &a, &b) + pair(true, .{ error.A, &a[0] }, .{ error.B, &b[0] }) + pair(false, .{ error.A, &a[0] }, .{ error.B, &b[0] });
    }
}.start, 42 };

pub const case_5705 = .{ struct {
    fn first(a: ??[*]const u8, b: *const volatile u8) ?error{Z}!u8 {
        return if (a) |p| (if (p) |q| q[0] + b.* else error.Z) else null;
    }
    const F = fn (??[*]u8, *u8) ?anyerror!u8;
    fn run(f: *const F, x: *u8) u8 {
        if (f(null, x) != null) return 1;
        if (f(@as(?[*]u8, null), x).?) |_| return 2 else |e| if (e != error.Z) return 3;
        return f(@as([*]u8, @ptrCast(x)), x).? catch 4;
    }
    pub fn start() u8 {
        var x: u8 = 21;
        const direct: F = first;
        const loaded = @as(*const *const F, @ptrCast(&@as(*const F, &first))).*;
        if (run(direct, &x) != 42 or run(loaded, &x) != 42) return 5;
        return run(&first, &x);
    }
}.start, 42 };

pub const case_5706 = .{ struct {
    fn stop(_: u8) noreturn {
        unreachable;
    }
    fn apply(comptime f: fn (u8) void) u8 {
        return if (@TypeOf(f) == fn (u8) void) 1 else 0;
    }
    fn call(run: bool, comptime f: fn (u8) void) u8 {
        if (run) f(1);
        return 41;
    }
    pub fn start() u8 {
        return apply(stop) + call(false, stop);
    }
}.start, 42 };

pub const case_5707 = .{ struct {
    const E = error{ A, Z };
    fn takes(p: ?*const u8) error{Z}!?*const u8 {
        return if (p == null) error.Z else p;
    }
    fn ies(x: u8) !u8 {
        if (x == 0) return error.A;
        return x;
    }
    fn wide(x: anyerror!u8) u8 {
        return x catch |e| if (e == error.A) 3 else 4;
    }
    inline fn inl(p: *const u8) error{Z}!u8 {
        return if (p.* != 0) p.* else error.Z;
    }
    const alias: fn (u8) E!u8 = ies;
    const Table = struct { f: fn (*u8) E!?*const volatile u8, g: fn (u8) E!u8, h: fn (E!u8) u8 };
    const table: Table = .{ .f = takes, .g = ies, .h = wide };
    const many = [_]fn (u8) anyerror!u8{ ies, struct {
        fn f(x: u8) error{}!u8 {
            return x * 2;
        }
    }.f };
    fn check(x: *u8) u8 {
        const p = table.f(x) catch return 1;
        if (@TypeOf(table.f(x)) != E!?*const volatile u8) return 2;
        if (p.?.* != x.*) return 3;
        if (table.g(0)) |_| return 4 else |e| if (e != error.A) return 5;
        if (@TypeOf(table.g(0)) != E!u8) return 6;
        if (table.h(error.A) != 3 or table.h(error.Z) != 4 or table.h(9) != 9) return 7;
        const i: fn (*const u8) callconv(.@"inline") E!u8 = inl;
        if ((i(x) catch return 8) != x.*) return 9;
        const local: fn (u8) E!u8 = ies;
        const ptr: *const fn (u8) E!u8 = &local;
        if ((ptr(5) catch return 10) != 5) return 11;
        if (ptr != @as(*const fn (u8) E!u8, &ies) or &alias != &ies) return 12;
        if (comptime (table.g(6) catch 0) != 6) return 13;
        if (comptime table.h(error.Z) != 4) return 14;
        const m = many[1](10) catch return 15;
        const r = @call(.never_inline, table.g, .{x.*}) catch return 16;
        const q = @call(.always_inline, table.g, .{1}) catch return 17;
        return m + r + q;
    }
    pub fn start() u8 {
        var x: u8 = 21;
        return check(&x);
    }
}.start, 42 };

pub const case_5708 = .{ struct {
    pub fn start() u8 {
        const builtin = @import("builtin");
        if (@hasDecl(builtin, "test_functions") or @hasDecl(builtin, "std")) return 1;
        return if (@hasDecl(builtin, "is_test") and !builtin.is_test) 42 else 2;
    }
}.start, 42 };

pub const case_5709 = .{ struct {
    pub fn start() u32 {
        var x: u32 = 15;
        var y: u8 = 7;
        _ = .{ &x, &y };
        const T = @TypeOf(.{ .foo = @as(i32, -1234), .len = y, .bar = x });
        var a: T = .{ .bar = x + 1, .len = y };
        a.bar += 1;
        if (a.foo != -1234 or @sizeOf(T) != 8) return 1;
        if (@offsetOf(T, "len") != 4 or @offsetOf(T, "bar") != 0) return 2;
        const b: T = .{ .bar = a.bar, .len = y };
        return b.bar + b.len;
    }
}.start, 24 };

pub const case_5710 = .{ struct {
    pub fn start() u32 {
        var x: u32 = 19;
        _ = &x;
        const t = .{ x, x };
        const a = .{ .small = @as(u8, @intCast(x)), .wide = x };
        const p: @TypeOf(&t) = @fieldParentPtr("1", &t[1]);
        const q: @TypeOf(&a) = @alignCast(@fieldParentPtr("small", &a.small));
        if (p != &t or q != &a) return 0;
        if (@intFromPtr(&a.small) - @intFromPtr(&a) != 4) return 1;
        return p[1] + q.wide;
    }
}.start, 38 };

pub const case_5711 = .{ struct {
    const Zero = struct { [0]u64, u8 };
    pub fn start() u8 {
        if (@sizeOf(Zero) != 1 or @alignOf(Zero) != 8) return 1;
        const Mixed = struct { u8, [0]u8, u16, void, u8 };
        if (@offsetOf(Mixed, "1") != 0 or @offsetOf(Mixed, "2") != 2 or @offsetOf(Mixed, "3") != 0) return 2;
        var a: u8 = 9;
        var b: u64 = 10;
        var c: u16 = 11;
        _ = .{ &a, &b, &c };
        const T = @TypeOf(.{ .a = a, .b = b, .in = .{ .c = c, .b = b, .a = a }, .c = c });
        if (@offsetOf(T, "b") != 0 or @offsetOf(T, "in") != 8 or @offsetOf(T, "c") != 24 or @offsetOf(T, "a") != 26) return 3;
        var list: [2]T = undefined;
        list[1] = .{ .a = 1, .b = 2, .in = .{ .c = 3, .b = 4, .a = 5 }, .c = 6 };
        const known: T = .{ .a = 1, .b = 2, .in = .{ .c = 3, .b = 4, .a = 5 }, .c = 6 };
        list[0] = known;
        for (&list) |*v| {
            if (v.a != 1 or v.b != 2 or v.in.c != 3 or v.in.b != 4 or v.in.a != 5 or v.c != 6) return 4;
        }
        return 42;
    }
}.start, 42 };

pub const case_5712 = .{ struct {
    pub fn start() usize {
        const x: f32 align(4) = 3;
        var y: f32 align(4) = 3;
        const z align(4) = y;
        y = z;
        if (@typeInfo(@TypeOf(&y)).pointer.attrs.@"align" != 4) return 1;
        if (@typeInfo(@TypeOf(&z)).pointer.attrs.@"align" != 4) return 2;
        return @typeInfo(@TypeOf(&x)).pointer.attrs.@"align".?;
    }
}.start, 4 };

pub const case_5713 = .{ struct {
    fn alignment(p: anytype) usize {
        return @typeInfo(@TypeOf(p)).pointer.attrs.@"align" orelse 0;
    }
    fn tried(a: *align(4) anyerror!u32, b: *anyerror!u32) !usize {
        return alignment(&(try a.*)) * 10 + alignment(&(try b.*));
    }
    pub fn start() usize {
        var o: ?u32 align(4) = 4;
        var n: ?u32 = 5;
        var e: anyerror!u32 align(4) = 4;
        var f: anyerror!u32 = 4;
        _ = .{ &o, &n, &e, &f };
        if (alignment(&o.?) != 4 or alignment(&n.?) != 0) return 1;
        if (o) |*q| if (alignment(q) != 4) return 2;
        return tried(&e, &f) catch 3;
    }
}.start, 40 };

pub const case_5714 = .{ struct {
    const E = enum { a, b, c };
    const S = struct { f: *const E };
    fn make() S {
        return .{ .f = &@as(E, .b) };
    }
    pub fn start() bool {
        return make().f.* == .b;
    }
}.start, 1 };

pub const case_5715 = .{ struct {
    const E = enum { a, b, c };
    const U = union(enum) { none, f: *const E };
    fn make() *const U {
        return &@as(U, .{ .f = &@as(E, .b) });
    }
    pub fn start() bool {
        return make().f.* == .b;
    }
}.start, 1 };

pub const case_5716 = .{ struct {
    const E = enum { a, b, c };
    fn make() ?[]const *const E {
        return &.{ &@as(E, .c), &@as(E, .b) };
    }
    pub fn start() bool {
        return make().?[1].* == .b;
    }
}.start, 1 };

pub const case_5717 = .{ struct {
    const U = packed union(i200) { bits: u200, signed: i200 };
    fn read(v: U) u8 {
        const n = @backingInt(v);
        if (v.signed != n) return 0;
        if (n == @as(i200, 10)) return 1;
        if (n == @as(i200, @bitCast(@as(u200, (1 << 199) + 11)))) return 2;
        if (n != @as(i200, @bitCast(@as(u200, (1 << 199) + 10)))) return 3;
        return 42;
    }
    pub fn start() u8 {
        return read(.{ .bits = (1 << 199) + 10 });
    }
}.start, 42 };

pub const case_5718 = .{ struct {
    fn Wide(n: u16) type {
        return struct {
            const Un = @Int(.unsigned, n);
            const Sn = @Int(.signed, n);
            const U = packed union(Sn) { bits: Un, signed: Sn };
            fn signed(v: U) Sn {
                return v.signed;
            }
            fn stored(v: *U, x: Un) bool {
                v.bits = x;
                return v.signed < 0 and v.signed == @as(Sn, @bitCast(x));
            }
            fn check() bool {
                var x: Un = (1 << (n - 1)) + 10;
                _ = &x;
                var u: U = .{ .bits = x };
                const want: Sn = @bitCast(x);
                return signed(u) == want and stored(&u, x + 1);
            }
        };
    }
    pub fn start() u8 {
        inline for (.{ 65, 100, 127, 128, 129, 200, 255, 256 }, 1..) |n, i| if (!Wide(n).check()) return i;
        return 42;
    }
}.start, 42 };

pub const case_5723 = .{ struct {
    fn swapped(comptime n: comptime_int, comptime I: type, values: [n]I, expected: [n]I) bool {
        var v: @Vector(n, I) = values;
        _ = &v;
        const got: [n]I = @byteSwap(v);
        for (got, expected) |a, b| if (a != b) return false;
        return true;
    }
    pub fn start() u8 {
        if (!swapped(3, u8, .{ 1, 2, 3 }, .{ 1, 2, 3 })) return 1;
        if (!swapped(2, u16, .{ 0x1234, 0xabcd }, .{ 0x3412, 0xcdab })) return 2;
        if (!swapped(3, u24, .{ 0x123456, 0xabcdef, 1 }, .{ 0x563412, 0xefcdab, 0x010000 })) return 3;
        if (!swapped(4, i32, .{ 0x12345678, -2, 0, 1 }, .{ 0x78563412, @bitCast(@as(u32, 0xfeffffff)), 0, 0x01000000 })) return 4;
        if (!swapped(5, u72, .{ 1, 2, 3, 0x112233445566778899, 5 }, .{ 1 << 64, 2 << 64, 3 << 64, 0x998877665544332211, 5 << 64 })) return 5;
        return 42;
    }
}.start, 42 };

pub const case_5724 = .{ struct {
    const Mixed = extern struct { a: f64, b: i32 };
    const Floats = extern struct { a: f32, b: f32, c: f32 };
    const Bytes = extern struct { a: u8, b: u8, c: u8 };
    const Big = extern struct { a: i64, b: i64, c: i32 };
    const Aligned = extern struct { a: i64 align(16) };
    fn sum(rounds: c_int, ...) callconv(.c) f64 {
        var list = @cVaStart();
        defer @cVaEnd(&list);
        var total: f64 = 0;
        for (0..@intCast(rounds)) |_| {
            const mixed = @cVaArg(&list, Mixed);
            const floats = @cVaArg(&list, Floats);
            const bytes = @cVaArg(&list, Bytes);
            const big = @cVaArg(&list, Big);
            const aligned = @cVaArg(&list, Aligned);
            const wide = @cVaArg(&list, i128);
            total = total * 3 + mixed.a + 2 * floats.a - floats.b + 5 * floats.c;
            total += @floatFromInt(7 * mixed.b + bytes.a + 2 * @as(i32, bytes.b) - bytes.c);
            total += @floatFromInt(big.a - 3 * big.b + 11 * @as(i64, big.c) + 13 * aligned.a);
            total += @floatFromInt(@as(i64, @intCast(wide >> 64)) - @as(i64, @truncate(wide)));
        }
        return total;
    }
    // The registers run out in the second round.
    pub fn start() u8 {
        const mixed: Mixed = .{ .a = 1.5, .b = 2 };
        const floats: Floats = .{ .a = 3.5, .b = 4, .c = 5 };
        const bytes: Bytes = .{ .a = 6, .b = 7, .c = 8 };
        const big: Big = .{ .a = 9, .b = 10, .c = 11 };
        const aligned: Aligned = .{ .a = 12 };
        const wide: i128 = (13 << 64) + 14;
        const round = 29.5 + 26 + 256 - 1;
        if (sum(1, mixed, floats, bytes, big, aligned, wide) != round) return 1;
        if (sum(3, mixed, floats, bytes, big, aligned, wide, mixed, floats, bytes, big, aligned, wide, mixed, floats, bytes, big, aligned, wide) != 13 * round) return 2;
        return 42;
    }
}.start, 42 };

/// A comptime loop, long enough for the evaluator to take over, that asks
/// for the types of run-time values.
pub const case_5719 = .{ struct {
    fn sum(x: u16, y: [3]u8) u32 {
        var a = y;
        _ = &a;
        return x + comptime blk: {
            var n: u32 = 0;
            for (0..600) |i| n += if (i % 2 == 0) @sizeOf(@TypeOf(x)) else a.len;
            break :blk n;
        };
    }
    pub fn start() u32 {
        return sum(7, .{ 1, 2, 3 });
    }
}.start, 1507 };

pub const case_5725 = .{ struct {
    noinline fn named(which: u8) ![40]u8 {
        if (which == 0) return error.OnlyInAConstant;
        if (which == 1) return error.AlsoOnlyThere;
        return @splat(which);
    }
    noinline fn length(which: u8) usize {
        _ = named(which) catch |err| return @errorName(err).len;
        return 0;
    }
    // The errors' numbers are first needed after the code is written.
    pub fn start() u8 {
        var which: u8 = 0;
        _ = &which;
        if (length(which) != 15 or length(which + 1) != 13 or length(which + 2) != 0) return 1;
        return 42;
    }
}.start, 42 };

pub const case_5726 = .{ struct {
    const Big = struct { a: [40]u64, n: u64 };
    var saved: *Big = undefined;
    var stack: [2]Big = undefined;
    fn bump() void {
        saved.n += 1000;
    }
    // What runs after the `return` changes the local, not the result.
    fn deferred(x: u64) Big {
        var r: Big = .{ .a = @splat(x), .n = 1 };
        saved = &r;
        defer bump();
        defer r.a[0] = 77;
        r.n = 5;
        return r;
    }
    fn either(x: u64) Big {
        var r: Big = .{ .a = @splat(x), .n = 1 };
        var q: Big = .{ .a = @splat(x + 1), .n = 2 };
        r.n += 1;
        q.n += 1;
        return if (x == 3) q else r;
    }
    fn failing(x: u64) error{ Three, Four }!Big {
        var r: Big = .{ .a = @splat(x), .n = 1 };
        if (x == 3) return error.Three;
        r.a[1] = 9;
        if (x == 4) try four();
        r.n += r.a[1];
        return r;
    }
    fn four() error{Four}!void {
        return error.Four;
    }
    fn maybe(x: u64) ?Big {
        var r: Big = .{ .a = @splat(x), .n = 1 };
        if (x == 3) return null;
        r.a[1] = 9;
        return r;
    }
    fn popped(at: usize) Big {
        const b = stack[at];
        stack[at].n = 0;
        stack[at].a[3] = 0;
        return b;
    }
    fn swapped(b: Big) Big {
        var r = b;
        r.a[0] = b.a[1];
        r.a[1] = b.a[0];
        return r;
    }
    fn searched(x: u64) Big {
        var last: Big = .{ .a = @splat(0), .n = 0 };
        for (0..9) |i| {
            var r: Big = .{ .a = @splat(i), .n = last.n };
            r.n += i;
            if (i == x) return r;
            last = r;
        }
        return last;
    }
    pub fn start() u8 {
        var x: u64 = 7;
        _ = &x;
        const d = deferred(x);
        if (d.n != 5 or d.a[0] != 7) return 1;
        if (either(x).n != 2 or either(3).n != 3 or either(3).a[39] != 4) return 2;
        if ((failing(x) catch return 3).n != 10) return 3;
        if (failing(3)) |_| return 4 else |err| if (err != error.Three) return 4;
        if (failing(4)) |_| return 5 else |err| if (err != error.Four) return 5;
        if (maybe(3) != null or maybe(x).?.a[1] != 9 or maybe(x).?.a[2] != 7) return 6;
        stack[1] = maybe(5).?;
        stack[1] = popped(1);
        if (stack[1].n != 1 or stack[1].a[3] != 5) return 7;
        stack[1] = swapped(stack[1]);
        if (stack[1].a[0] != 9 or stack[1].a[1] != 5) return 8;
        if (searched(4).n != 10 or searched(4).a[1] != 4 or searched(20).n != 36) return 9;
        return 42;
    }
}.start, 42 };

/// The result of a call whose type has one value is comptime-known.
pub const case_5727 = .{ struct {
    const U = union(enum) { only: u32 };
    var calls: u32 = 0;
    noinline fn tag(_: *const U) @typeInfo(U).@"union".tag_type.? {
        calls += 1;
        return .only;
    }
    pub fn start() u32 {
        var u: U = .{ .only = 3 };
        _ = &u;
        const name = @tagName(tag(&u));
        if (@TypeOf(name) != *const [4:0]u8 or name[3] != 'y') return 0;
        return calls * 10 + u.only;
    }
}.start, 13 };

/// A pointer to a field that is all of its packed struct is no bit pointer.
pub const case_5728 = .{ struct {
    const Inner = packed struct { word: u32 };
    const Outer = packed struct { inner: Inner };
    noinline fn bump(p: *u32) void {
        p.* += 1;
    }
    pub fn start() u32 {
        var o: Outer = .{ .inner = .{ .word = 40 } };
        bump(&o.inner.word);
        const p: *Inner = &o.inner;
        p.word += 1;
        return o.inner.word;
    }
}.start, 42 };

/// The least product of two values near the end of `u64` is past an `i128`,
/// which the proof of the addition's check computes with.
pub const case_5729 = .{ struct {
    noinline fn product(a: u64, b: u64) u64 {
        if (a < ~@as(u64, 1) or b < ~@as(u64, 1)) return 42;
        return a * b + 1;
    }
    pub fn start() u64 {
        return product(3, 4);
    }
}.start, 42 };

/// Static bytes past the bits of a packed value extend its backing integer,
/// not the field that wrote them.
pub const case_5730 = .{ struct {
    const U = packed union(u5) { a: u5, b: i5 };
    const S = packed struct(i5) { x: u2, y: i3 };
    const W = packed union(u24) { a: u24, b: i24 };
    var u: U = .{ .b = -1 };
    var s: S = .{ .x = 3, .y = -1 };
    var w: W = .{ .b = -1 };
    pub fn start() u32 {
        const u_byte: *const volatile u8 = @ptrCast(&u);
        const s_byte: *const volatile u8 = @ptrCast(&s);
        const w_bytes: [*]const volatile u8 = @ptrCast(&w);
        return @as(u32, u_byte.*) << 16 | @as(u32, s_byte.*) << 8 | w_bytes[3];
    }
}.start, 0x1fff00 };

/// A comptime loop that runs long enough to be lowered while it runs, with
/// `defer`s in it and in what it calls.
pub const case_5731 = .{ struct {
    inline fn swap(p: *u32, v: u32) u32 {
        defer p.* = v;
        return p.*;
    }
    pub fn start() u32 {
        return comptime blk: {
            @setEvalBranchQuota(10_000);
            var n: u32 = 0;
            var last: u32 = 0;
            for (0..2_000) |i| {
                defer n += 1;
                if (i % 4 == 0) continue;
                n += i - swap(&last, i);
            }
            break :blk n;
        };
    }
}.start, 3999 };

/// A field of a packed union, written through a pointer, extends by its own
/// sign and is read as the other.
pub const case_5732 = .{ struct {
    const U = packed union(u5) { a: u5, b: i5 };
    noinline fn write(p: *U, v: i5) void {
        p.b = v;
    }
    noinline fn full(p: *const U) bool {
        return p.a == 31;
    }
    pub fn start() u32 {
        var u: U = .{ .a = 0 };
        write(&u, -1);
        return @intFromBool(full(&u));
    }
}.start, 1 };

/// A long run-time `++`: the operands' sentinels, coercion, comptime-known
/// operands, and a result stored over its operands. Upstream copies the bytes
/// of `words ++ a` without widening them.
pub const case_5733 = .{ struct {
    noinline fn fill(first: u8) [20:9]u8 {
        var r: [20:9]u8 = undefined;
        for (&r, first..) |*p, i| p.* = @intCast(i);
        return r;
    }
    noinline fn same(p: anytype) @TypeOf(p) {
        return p;
    }
    pub fn start() u32 {
        var a = fill(1);
        const b: [20]u8 = fill(101);
        const words: [20]u16 = @splat(1000);
        // The left operand's sentinel gives way to the right's first element.
        const joined = a ++ b;
        if (joined[19] != 20 or joined[20] != 101 or joined[39] != 120 or joined[40] != 9) return 1;
        const ended = same(&b) ++ "tail";
        if (ended[19] != 120 or ended[20] != 't' or ended[24] != 0) return 2;
        const wide = same(&words) ++ same(&a);
        if (wide[19] != 1000 or wide[20] != 1 or wide[39] != 20 or wide[40] != 9) return 3;
        a[0] = 77;
        if (joined[0] != 1 or wide[20] != 1) return 4;
        var both: [40]u8 = joined;
        both = both[20..].* ++ both[0..20].*;
        if (both[0] != 101 or both[19] != 120 or both[20] != 1 or both[39] != 20) return 5;
        return 0;
    }
}.start, 0 };

/// `@mod` of floats whose signs differ. At comptime, the values Zig's releases
/// fold to, whichever compiler built bs; at run time, those of Zig's Debug
/// code, which on aarch64 is LLVM's and computes the same.
pub const case_5734 = .{ struct {
    fn all(comptime T: type, ab: [7][2]T) [7]T {
        var r: [7]T = undefined;
        for (&r, ab) |*x, y| x.* = @mod(y[0], y[1]);
        return r;
    }
    noinline fn same(p: anytype) @TypeOf(p) {
        return p;
    }
    /// Which elements differ, zeros by their signs too.
    fn differ(comptime T: type, a: [7]T, b: [7]T) u32 {
        var bits: u32 = 0;
        for (a, b, 0..) |x, y, i| {
            if (x != y or (x == 0 and 1 / x != 1 / y)) bits |= @as(u32, 1) << @intCast(i);
        }
        return bits;
    }
    pub fn start() u32 {
        inline for (.{ f16, f32, f64, f80, f128 }, 1..) |T, i| {
            // The last dividend is too small to move the divisor.
            const ab = [7][2]T{ .{ -6, 3 }, .{ -5, 3 }, .{ 5, 3 }, .{ 5, -3 }, .{ -5, -3 }, .{ -0.0, 3 }, .{ -@as(T, @floatCast(@as(f128, if (T == f16) 0x1p-24 else 0x1p-126))), 3 } };
            const folded = comptime all(T, ab);
            if (differ(T, folded, .{ 0, 1, 2, 2, -2, -0.0, 0 }) != 0) return i;
            const ran = all(T, same(&ab).*);
            if (@import("builtin").cpu.arch == .aarch64 and differ(T, folded, ran) != 0) return 10 + i;
        }
        return 0;
    }
}.start, 0 };
/// The sizes of types nested many deep, which took time exponential in the
/// depth.
pub const case_5735 = .{ struct {
    fn Nested(comptime kind: enum { optional, error_union, tuple }, comptime n: usize) type {
        var T = u8;
        for (0..n) |_| T = switch (kind) {
            .optional => ?T,
            .error_union => anyerror!T,
            .tuple => struct { T },
        };
        return T;
    }
    pub fn start() u32 {
        if (@sizeOf(Nested(.optional, 60)) != 61) return 1;
        if (@sizeOf(Nested(.error_union, 60)) != 122) return 2;
        if (@sizeOf(Nested(.tuple, 60)) != 1) return 3;
        return anon(@as(u8, @intCast(@returnAddress() & 1)), 20) - 1;
    }
    fn anon(x: anytype, comptime n: usize) u32 {
        return if (n == 0) @sizeOf(@TypeOf(x)) else anon(.{ .a = x }, n - 1);
    }
}.start, 0 };
/// The value of a loop whose `else` alone gives one is comptime-known.
pub const case_5736 = .{ struct {
    fn isNull(x: anytype) bool {
        return @TypeOf(x) == @TypeOf(null);
    }
    noinline fn pass(b: bool) bool {
        return b;
    }
    pub fn start() u32 {
        if (!isNull(for (0..2) |_| {} else null)) return 1;
        const n = while (pass(false)) {} else 5;
        const array: [n]u8 = @splat(1);
        const T = for ("ab") |_| {} else u16;
        return array.len + @sizeOf(T);
    }
}.start, 7 };
/// A null C pointer or address zero is a null optional at comptime too, and
/// an atomic load reads through a volatile pointer.
pub const case_5737 = .{ struct {
    noinline fn isNull(p: ?*const u8) bool {
        return p == null;
    }
    pub fn start() u32 {
        const c: [*c]const u8 = null;
        const zero: *allowzero const u8 = @ptrFromInt(0);
        if (!isNull(c)) return 1;
        if (!isNull(zero)) return 2;
        if (!comptime (@as(?*const anyopaque, c) == null)) return 3;
        if (comptime (@as(??*const u8, c) == null)) return 4;
        if (comptime (@as(?[*c]const u8, c) == null)) return 5;
        if (comptime (@as(?*const u8, @as([*c]const u8, "a")) == null)) return 6;
        var v: u8 = 7;
        const p: *volatile u8 = &v;
        return @atomicLoad(u8, p, .monotonic);
    }
}.start, 7 };
/// Operations on vectors without elements, whose results' types no element
/// gives, and an undefined non-exhaustive enum from its integer.
pub const case_5738 = .{ struct {
    const Open = enum(u8) { a, _ };
    pub fn start() u32 {
        const v: @Vector(0, i8) = .{};
        if (@TypeOf(-%v) != @Vector(0, i8)) return 1;
        if (@TypeOf(@abs(v)) != @Vector(0, u8)) return 2;
        if (@TypeOf(@popCount(v)) != @Vector(0, u4)) return 3;
        if (@TypeOf(@sqrt(@as(@Vector(0, f32), .{}))) != @Vector(0, f32)) return 4;
        comptime var e: Open = @fromBackingInt(undefined);
        e = .a;
        return @backingInt(e);
    }
}.start, 0 };
/// The address of a field or an element of a memory-mapped register is
/// comptime-known, as the register's is.
pub const case_5739 = .{ struct {
    const Bits = packed struct(u32) { low: u8, high: u24 };
    const Registers = extern struct { control: u32, bits: Bits, data: [3]u16, any: extern union { word: u32, bytes: [4]u8 } };
    const registers: *volatile Registers = @ptrFromInt(0x1000);
    const high = &registers.bits.high;
    const data = &registers.data[2];
    const byte = &registers.any.bytes[3];
    const third = &@as([*]volatile u32, @ptrFromInt(0x1000))[3];
    pub fn start() u32 {
        if (comptime (@intFromPtr(high) != 0x1004)) return 1;
        if (comptime (@intFromPtr(data) != 0x100c)) return 2;
        if (comptime (@intFromPtr(byte) != 0x1013)) return 3;
        if (comptime (@intFromPtr(third) != 0x100c)) return 4;
        return if (@as(*volatile Registers, @alignCast(@fieldParentPtr("bits", &registers.bits))) == registers) 0 else 5;
    }
}.start, 0 };
/// Peers resolve from all of them at once, as upstream: qualifiers,
/// sentinels, alignments and element types merge, whatever the order. A
/// field that is comptime in every tuple stays so.
pub const case_5740 = .{ struct {
    fn peer(comptime types: anytype, comptime T: type) bool {
        return comptime switch (types.len) {
            2 => @TypeOf(v(types[0]), v(types[1])) == T,
            3 => @TypeOf(v(types[0]), v(types[1]), v(types[2])) == T,
            else => unreachable,
        };
    }
    fn v(comptime T: type) T {
        unreachable;
    }
    fn same(b: bool, x: u8) u8 {
        const t = if (b) .{ 1, x } else .{ 1, @as(u16, 2) };
        return t[0] + @as(u8, @intCast(t[1]));
    }
    pub fn start() u32 {
        if (!peer(.{ *[2]u8, *const [2:0]u8 }, *const [2]u8)) return 1;
        if (!peer(.{ *[2]u8, *[3]u8, [*]const u8 }, [*]const u8)) return 2;
        if (!peer(.{ u8, [*c]u16 }, [*c]u16)) return 3;
        if (!peer(.{ anyerror!u8, [*c]u16, *const u16 }, anyerror![*c]const u16)) return 4;
        if (!peer(.{ *c_uint, *align(1) u32 }, *align(1) c_uint)) return 5;
        if (!peer(.{ [2:0]u8, struct { u8, u8 } }, [2]u8)) return 6;
        if (!peer(.{ ?u8, u16, ?u32 }, ?u32)) return 7;
        if (!peer(.{ *const struct { u8, u8 }, @TypeOf(&.{}) }, []const u8)) return 8;
        if (!peer(.{ error{A}, ?*u8, *allowzero const u8 }, error{A}!?*allowzero const u8)) return 9;
        return same(true, 6);
    }
}.start, 7 };
/// Pointer casts into optional slices, and order between a C pointer and
/// its peers, null among them. A pointer to an empty tuple is any slice.
pub const case_5741 = .{ struct {
    noinline fn bytes(p: ?*const [2]u32) ?[]const u8 {
        return @ptrCast(p);
    }
    noinline fn words(p: ?[]align(4) const u8) []const u32 {
        return @ptrCast(p);
    }
    noinline fn below(p: [*c]const u8, q: *const u8) bool {
        return p < q and q > p and null < p and p >= null;
    }
    const known: ?[]const u8 = @ptrCast(@as(?*const [2]u32, &.{ 1, 2 }));
    pub fn start() u32 {
        const x: [2]u32 = .{ 0x04030201, 2 };
        const b = bytes(&x).?;
        if (b.len != 8 or b[2] != 3) return 1;
        if (comptime known.?.len != 8) return 2;
        const w = words(@as([]align(4) const u8, @ptrCast(&x)));
        if (w.len != 2 or w[1] != 2) return 3;
        if (!below(&b[0], &b[1]) or below(&b[1], &b[0]) or below(null, &b[0])) return 4;
        const none = &.{};
        const text: [:0]u8 = none;
        return 7 + text[text.len];
    }
}.start, 7 };

/// A struct literal of run-time values without a type, joined with `null`, an
/// error, or the literal of another turn of the same place.
pub const case_5742 = .{ struct {
    var n: u32 = 3;
    noinline fn get() u32 {
        return n;
    }
    pub fn start() u8 {
        const a = get();
        const x = if (a > 2) .{ .a = a, .b = @as(u8, 2) } else null;
        if (x) |v| if (v.a != 3 or v.b != 2) return 1;
        const y = switch (a) {
            3 => .{ .r = a },
            4 => null,
            else => return 2,
        };
        if (y.?.r != 3) return 3;
        const z = for (0..3) |i| {
            if (i == 1) break .{ .i = i, .a = a };
        } else null;
        if (z.?.i != 1) return 4;
        const f = if (a > 2) .{ .a = a } else error.Bad;
        if ((f catch return 5).a != 3) return 6;
        return 42;
    }
}.start, 42 };

/// The rounding builtins hand a vector result type to their operand.
pub const case_5743 = .{ struct {
    pub fn start() u32 {
        const up: @Vector(2, f32) = @ceil(.{ 1.5, 2.25 });
        const down: ?@Vector(2, f32) = @floor(@splat(1.5));
        return @round(up[0] * 10 + up[1] + down.?[1]);
    }
}.start, 24 };
/// The address of a tuple's length.
pub const case_5744 = .{ struct {
    noinline fn read(p: *const usize) usize {
        return p.*;
    }
    pub fn start() usize {
        const t = .{ 1, true, 'a' };
        return read(&t.len);
    }
}.start, 3 };
/// An inline prong over a long range, whose values the branch quota bounds
/// at run time; a comptime-known operand makes one prong.
pub const case_5800 = .{ struct {
    noinline fn hundreds(x: u16) u16 {
        @setEvalBranchQuota(6000);
        return switch (x) {
            inline 0...4999 => |v| if (v % 100 == 0) comptime v / 100 else 0,
            else => 0,
        };
    }
    pub fn start() usize {
        const known = switch (@as(u32, 1 << 30)) {
            inline 0...0xffff_ffff => |v| [v >> 28]u8,
        };
        return hundreds(4200) + hundreds(4201) + @sizeOf(known);
    }
}.start, 46 };

pub const case_6400 = .{ struct {
    // Every lane differs, and `1e8 + 1 - 1e8 + 1` is 1 only from left to
    // right in f32.
    fn lanes(a: @Vector(4, f32), b: @Vector(2, f64), c: @Vector(16, i8), d: @Vector(8, u16)) u8 {
        const s = a + a;
        if (s[0] != 2e8 or s[1] != 2 or s[2] != -2e8 or s[3] != 2) return 1;
        const t = b * b;
        if (t[0] != 4 or t[1] != 9) return 2;
        const u = c +% c;
        if (u[0] != -2 or u[7] != 126 or u[15] != -128) return 3;
        const v = d +% d;
        if (v[0] != 65534 or v[5] != 10 or v[7] != 0) return 4;
        if (@reduce(.Add, a) != 1) return 5;
        if (@reduce(.Mul, b) != -6) return 6;
        return 42;
    }
    pub fn run() u8 {
        var c: @Vector(16, i8) = @splat(-1);
        c[7] = 63;
        c[15] = 64;
        return lanes(.{ 1e8, 1, -1e8, 1 }, .{ 2, -3 }, c, .{ 32767, 0, 0, 0, 0, 5, 0, 32768 });
    }
}.run, 42 };

pub const case_6401 = .{ struct {
    // Tags that count up from a negative or a large number, that a value
    // may leave, and that do not count up.
    const Low = enum(i8) { a = -2, bb, ccc, dddd };
    const High = enum(u64) { a = 0xffff_ffff_ffff_fffd, bb, ccc };
    const Open = enum(u8) { a = 7, bb, _ };
    const Mixed = enum(u16) { a = 9, bb = 8, ccc = 10 };
    fn len(e: anytype) usize {
        const name: [:0]const u8 = @tagName(e);
        return if (name[name.len] == 0 and name[0] == 'a' + @as(u8, @intCast(name.len - 1))) name.len else 100;
    }
    pub fn run() usize {
        var sum: usize = 0;
        for ([_]Low{ .a, .bb, .ccc, .dddd }) |e| sum = sum * 10 + len(e);
        for ([_]High{ .ccc, .bb, .a }) |e| sum = sum * 10 + len(e);
        for ([_]Open{ .bb, .a }) |e| sum = sum * 10 + len(e);
        for ([_]Mixed{ .a, .bb, .ccc }) |e| sum = sum * 10 + len(e);
        return sum;
    }
}.run, 123432121123 };

pub const case_6402 = .{ struct {
    // Tags in runs with gaps between them, at the ends of the tag type or
    // not, and names of tags in no order.
    const std = @import("std");
    const Ends = enum(i8) { z = 127, y = 126, a = -128, b = -127, mid = 0, m = 50, n = 51, o = 52 };
    const Inner = enum(u8) { c = 9, a = 7, b = 8, x = 40 };
    const Wide = enum(u100) { a = 5, b = 6, z = 1 << 70, y = (1 << 70) + 1 };
    const Far = enum(u32) { b = 1000, a = 1, c = 0xffff_ffff };
    fn same(comptime E: type) u8 {
        var n: u8 = 0;
        for (std.enums.values(E)) |e| {
            var int = @backingInt(e);
            const p: *volatile @TypeOf(int) = &int;
            const back: E = @fromBackingInt(p.*);
            const name = @tagName(back);
            if (back != e or name[name.len] != 0) return 100;
            if (std.meta.stringToEnum(E, name) == e) n += 1;
        }
        return n;
    }
    pub fn run() u8 {
        return same(Ends) * 10 + same(Inner) + same(Wide) + same(Far);
    }
}.run, 91 };

pub const case_6000 = .{ struct {
    // How far constants that a call initializes are from their type's
    // alignment, in frames that start at different multiples of 16 bytes.
    const S = struct { x: [2]u32 align(64), y: u64 };
    var rt: u64 = 3;
    var sink: ?*const anyopaque = null;
    noinline fn make(x: u64) anyerror!S {
        if (x == 100) return error.No;
        return .{ .x = .{ @intCast(x), 2 }, .y = x + rt };
    }
    noinline fn misaligned(comptime words: usize, depth: u64) u64 {
        var pad: [words]u64 = @splat(depth);
        sink = &pad;
        const a = make(depth);
        const bad = @intFromPtr(&a) % 64;
        const rest = if (depth == 0) 0 else misaligned(words, depth - 1);
        return bad + rest + pad[words - 1] - depth;
    }
    pub fn run() u64 {
        var sum: u64 = 0;
        inline for (.{ 2, 4, 6, 8, 10 }) |words| sum += misaligned(words, 4);
        return sum;
    }
}.run, 0 };

/// `inline else` enumerates an inferred error set, the integers no other
/// prong lists, whatever their width, and a packed struct's values; at
/// comptime an unnamed tag still takes the `_` prong beside it.
pub const case_5801 = .{ struct {
    fn fails(x: u8) !u8 {
        return switch (x) {
            0 => error.One,
            1 => error.Three,
            else => x,
        };
    }
    noinline fn nameLen(x: u8) usize {
        return fails(x) catch |err| switch (err) {
            inline else => |e| @errorName(e).len,
        };
    }
    noinline fn gaps(x: i40) i64 {
        return switch (x) {
            -1 << 39...-3, 0, 2...(1 << 39) - 1 => 0,
            inline else => |v| comptime v * 100,
        };
    }
    noinline fn bits(x: packed struct(u2) { a: bool, b: bool }) u8 {
        return switch (x) {
            .{ .a = true, .b = true } => 40,
            inline else => |v| if (v.b) 7 else 0,
        };
    }
    fn open(x: enum(u8) { a, b, _ }) u8 {
        return switch (x) {
            .a => 1,
            inline else => 2,
            _ => 3,
        };
    }
    pub fn start() i64 {
        if (nameLen(0) != 3 or nameLen(1) != 5 or nameLen(9) != 9) return 1;
        if (gaps(-3) != 0 or gaps(-2) != -200 or gaps(-1) != -100 or gaps(0) != 0 or gaps(1) != 100) return 2;
        if (bits(.{ .a = true, .b = true }) != 40 or bits(.{ .a = false, .b = true }) != 7) return 3;
        return comptime open(@fromBackingInt(9)) + @as(u8, 10) * open(.b);
    }
}.start, 23 };

// lnako: functions that return each other's errors, one of them `anyerror`.
pub const case_6403 = .{ struct {
    fn check(n: u8) anyerror!void {
        if (n == 0) return error.Zero;
    }
    fn first(n: u8) !u8 {
        if (n == 200) return error.Large;
        const v = try wrap(n - 1);
        return v;
    }
    fn wrap(n: u8) !u8 {
        return second(n);
    }
    fn second(n: u8) !u8 {
        try check(n);
        return first(n);
    }
    pub fn start() u8 {
        _ = first(3) catch |e| return if (e == error.Zero) 42 else 1;
        return 2;
    }
}.start, 42 };

// quicksilver: the result of a comptime call with an inferred error set, filled
// in place by one arm and stored whole by the others.
pub const case_6404 = .{ struct {
    const Kind = union(enum) { plain, sized: struct { n: u8, k: u16 = 2 } };
    fn pick(t: u8) !Kind {
        return switch (t) {
            0 => .plain,
            1 => .{ .sized = .{ .n = 5 } },
            else => error.Late,
        };
    }
    fn weigh(t: u8) u8 {
        const kind = pick(t) catch |e| return if (e == error.Late) 3 else 100;
        return switch (kind) {
            .plain => 30,
            .sized => |s| s.n + @as(u8, @intCast(s.k)),
        };
    }
    const known = weigh(0) + weigh(1) + weigh(2);
    pub fn start() u8 {
        if (@TypeOf(comptime pick(2)) != error{Late}!Kind) return 1;
        return known + 2;
    }
}.start, 42 };

// zigware: a field passed by value through a local pointer to it, read when
// the call is made, after the other argument.
pub const case_6405 = .{ struct {
    const Key = struct {
        pad: [6]u64 = @splat(0),
        v: u64,
        fn view(self: Key) u64 {
            return self.v;
        }
    };
    const Map = struct {
        a: u64,
        b: u64,
        c: u64,
        noinline fn add(self: *Map, n: u64) void {
            self.a += n;
        }
        noinline fn sum(self: Map, key: u64) u64 {
            return self.a + self.b + self.c + key;
        }
    };
    const Parent = struct {
        n: u64,
        map: Map,
        noinline fn keep(self: *Parent, key: *const Key) u64 {
            const map = &self.map;
            map.add(1);
            map.add(self.n);
            return map.sum(key.view());
        }
    };
    pub fn start() u8 {
        var p: Parent = .{ .n = 4, .map = .{ .a = 3, .b = 5, .c = 7 } };
        return @intCast(p.keep(&.{ .v = 22 }));
    }
}.start, 42 };
