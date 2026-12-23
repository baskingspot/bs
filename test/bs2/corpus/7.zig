pub const case_4200 = .{ struct {
    fn Offset(comptime n: comptime_int) type {
        return struct {
            fn apply(x: i16) i16 {
                return x + n;
            }
        };
    }
    pub fn answer() u8 {
        const A = Offset(-3);
        const B = Offset(7);
        return @intCast(B.apply(A.apply(40)));
    }
}.answer, 44 };

pub const case_4201 = .{ struct {
    const R = struct { data: []const u8, id: usize };
    pub fn start() usize {
        var buf: [48]u8 align(8) = undefined;
        const bytes: []u8 = &buf;
        const p: []R = @ptrCast(@alignCast(bytes));
        return p.len;
    }
}.start, 2 };

pub const case_4202 = .{ struct {
    const Location = struct { line: u64, file: []const u8 };
    const Item = struct { loc: ?Location };
    fn get(n: u8, file: []const u8) error{ Missing, Bad }!Location {
        if (n == 0) return error.Missing;
        if (n == 1) return error.Bad;
        return .{ .line = 3, .file = file };
    }
    fn make(n: u8) error{Bad}!Item {
        return .{ .loc = get(n, "Zig") catch |err| switch (err) {
            error.Missing => null,
            error.Bad => return error.Bad,
        } };
    }
    pub fn start() u8 {
        _ = make(2) catch return 1;
        return 0;
    }
}.start, 0 };

pub const case_4203 = .{ struct {
    const R = struct { data: []u8, id: usize };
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

pub const case_4204 = .{ struct {
    fn pick(n: usize) u16 {
        var result: ?u16 = null;
        if (n != 0) result = @intCast(n);
        return result orelse 7;
    }
    pub fn start() u16 {
        return pick(0) + pick(512);
    }
}.start, 519 };

pub const case_4205 = .{ struct {
    fn Box(comptime T: type) type {
        if (@typeInfo(T) != .int) @compileError("expected integer");
        return struct {
            value: T,
            fn widen(self: @This(), comptime U: type) Box(U) {
                return .{ .value = self.value };
            }
        };
    }
    pub fn start() u8 {
        const a = Box(u8){ .value = 21 };
        const b: Box(u16) = a.widen(u16);
        return @intCast(b.value * @sizeOf(@TypeOf(b.value)));
    }
}.start, 42 };

pub const case_4206 = .{ struct {
    const Range = struct { start: u32, end: u32 };
    var pool: [4]Range = undefined;
    const Allocator = struct {
        ok: bool,
        fn alloc(a: Allocator, comptime T: type, n: usize) error{Oom}![]T {
            if (!a.ok) return error.Oom;
            return pool[0..n];
        }
    };
    fn List(comptime T: type) type {
        return struct {
            items: []T,
            fn take(l: *@This()) error{Oom}![]T {
                return l.items;
            }
        };
    }
    const Handler = struct {
        allocator: Allocator,
        fn collect(h: *Handler, n: u32) ![]Range {
            if (n == 9) return error.Bad;
            const items = try h.allocator.alloc(Range, n);
            for (items, 0..) |*r, i| r.* = .{ .start = @intCast(i), .end = @intCast(i + 5) };
            var list: List(Range) = .{ .items = items };
            return try list.take();
        }
        fn total(h: *Handler, n: u32) u32 {
            const ranges = h.collect(n) catch (h.allocator.alloc(Range, 0) catch return 70);
            var t: u32 = 0;
            for (ranges) |r| t += r.end;
            return t;
        }
    };
    pub fn start() u8 {
        var h: Handler = .{ .allocator = .{ .ok = true } };
        if (h.total(9) != 0) return 1;
        return @intCast(24 + h.total(3));
    }
}.start, 42 };

pub const case_4207 = .{
    struct {
        const F = struct { pool: ?[]const [4]u8 = null };
        noinline fn pick(pool: ?[]const [4]u8, i: u32) ?u32 {
            const consts = pool orelse return null;
            if (i >= consts.len) return null;
            const mask = consts[i];
            var out: [4]u8 = undefined;
            for (mask, 0..) |m, k| out[k] = if (m < 4) m else 0x80;
            return @as(u32, out[0]) + out[3];
        }
        noinline fn find(f: *const F, i: u32) ?[]const [4]u8 {
            if (i == 9) return null;
            return f.pool;
        }
        pub fn start() u8 {
            const rows = [_][4]u8{ @splat(3), .{ 1, 2, 3, 20 } };
            const f: F = .{ .pool = &rows };
            if (pick(null, 0) != null) return 1;
            if (pick(f.pool, 2) != null) return 2;
            if (find(&f, 9) != null) return 3;
            const a = pick(f.pool, 1).?; // 129
            const b = pick(find(&f, 0), 0).?; // 6
            const c = pick((F{}).pool, 0);
            if (c != null) return 4;
            return @intCast(a - b - 81);
        }
    }.start,
    42,
};

pub const case_4208 = .{ struct {
    const Node = struct { next: ?*Node = null, value: u8 };
    var tail = Node{ .value = 13 };
    var node = Node{ .next = &tail, .value = 17 };
    pub fn start() u8 {
        return clear(&node) + clear(&node);
    }
    fn clear(head: ?*Node) u8 {
        defer if (head) |p| {
            p.next = null;
        };
        const p = head orelse return 0;
        const next = p.next orelse return 1;
        return next.value;
    }
}.start, 14 };

pub const case_4209 = .{ struct {
    const Src = error{ Z, A, B };
    const Dest = error{ B, Z };
    fn narrow(x: Src!i32) Dest!i32 {
        return @errorCast(x);
    }
    fn fail(x: Src) Dest!i32 {
        return @errorCast(x);
    }
    fn read(x: Src!i32) Dest!i32 {
        const saved: Dest!i32 = @errorCast(x);
        return try saved;
    }
    fn check() u8 {
        if ((narrow(-123456) catch return 1) != -123456) return 2;
        if ((read(0) catch return 3) != 0) return 4;
        if (narrow(error.Z)) |_| return 5 else |e| if (e != error.Z) return 6;
        if (fail(error.B)) |_| return 7 else |e| if (e != error.B) return 8;
        if (read(error.B)) |_| return 9 else |e| if (e != error.B) return 10;
        return 42;
    }
    pub fn start() u8 {
        if (check() != 42) return 11;
        return comptime check();
    }
}.start, 42 };

pub const case_4210 = .{ struct {
    const State = struct { saved: []const u8 };
    const Sink = struct { ctx: *anyopaque };
    fn put(sink: Sink, bytes: []u8, data: []const u8) void {
        const state: *State = @ptrCast(@alignCast(sink.ctx));
        bytes[0] = data[0] + 1;
        const other = State{ .saved = data };
        state.* = other;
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
}.start, 42 };

pub const case_4211 = .{ struct {
    fn check(comptime S: type, n: S, comptime D: type, expected: D) u8 {
        const x: D = @intCast(n);
        return @intFromBool(x == expected);
    }
    pub fn start() u8 {
        return check(u257, (1 << 128) - 1, u128, (1 << 128) - 1);
    }
}.start, 1 };

pub const case_4212 = .{ struct {
    const W = struct {
        y: u8,
        x: u8,
        fn add(w: *W, comptime fmt: []const u8, args: anytype) error{Bad}!void {
            if (fmt.len != 2 or args[1].len != 3 or args[1][2] != 't') return error.Bad;
            put(args[0], w, args[2]);
        }
        fn read(w: *const W, n: anytype) u8 {
            return get(w) + n;
        }
    };
    fn put(n: anytype, w: *W, m: u8) void {
        w.x += n * m;
    }
    fn get(w: *const W) u8 {
        return w.x;
    }
    pub fn start() u8 {
        var w = W{ .x = 3, .y = 7 };
        const text: []const u8 = "cat";
        w.add("ab", .{ @as(u8, 4), text, w.y }) catch unreachable;
        return w.read(@as(u8, 2)) + get(&w);
    }
}.start, 64 };

pub const case_4213 = .{ struct {
    fn read(a: [32]?usize, i: usize) usize {
        return a[i] orelse 1;
    }
    fn check(i: usize) u8 {
        if (@sizeOf(?usize) != 16 or @alignOf(?usize) != 8) return 2;
        if (@sizeOf([32]?usize) != 512 or @alignOf([32]?usize) != 8) return 3;
        var a: [32]?usize = @splat(null);
        a[i] = 0xffffffffffffffff;
        a[i + 1] = 0;
        const bytes: *const [512]u8 = @ptrCast(&a);
        if (bytes[472] != 0 or bytes[488] != 1 or bytes[504] != 1) return 4;
        if (a[i - 1] != null or a[i + 1].? != 0) return 5;
        if (a[i]) |*v| {
            if (v.* != 0xffffffffffffffff) return 6;
            v.* = 42;
        } else return 7;
        a[i + 1] = null;
        if (read(a, i + 1) != 1 or bytes[480] != 42) return 8;
        return @intCast(read(a, i));
    }
    pub fn start() u8 {
        return check(30);
    }
}.start, 42 };

pub const case_4214 = .{ struct {
    pub fn start() u8 {
        const types = [_]type{ @Int(.signed, @bitSizeOf(i32) - 1), @Int(.unsigned, @bitSizeOf(u16) - 5) };
        var bits: u8 = 0;
        inline for (types) |T| bits += @bitSizeOf(T);
        return bits;
    }
}.start, 42 };

pub const case_4215 = .{ struct {
    const Node = struct {
        const max_name_len = 16;
        name: [max_name_len]u8 align(@alignOf(usize)),
    };
    fn copy(dest: *align(@alignOf(usize)) [Node.max_name_len]u8, src: *align(@alignOf(usize)) const [Node.max_name_len]u8) void {
        const chunked_len = @divExact(dest.len, @sizeOf(usize));
        const d: *[chunked_len]usize = @ptrCast(dest);
        const s: *const [chunked_len]usize = @ptrCast(src);
        for (d, s) |*x, *y| x.* = @atomicLoad(usize, y, .monotonic);
    }
    pub fn start() u8 {
        var from: Node = .{ .name = @splat(21) };
        from.name[1] += 0;
        var to: Node = .{ .name = @splat(1) };
        copy(&to.name, &from.name);
        return to.name[0] + to.name[15];
    }
}.start, 42 };

pub const case_4216 = .{ struct {
    const Kind = enum {
        first,
        const Values = blk: {
            break :blk @Struct(.auto, null, &.{"count"}, &.{u16}, &.{.{}});
        };
    };
    const Options = struct { paths: ?[]const []const u8 = null, values: ?Kind.Values = null };
    fn make(T: type) error{Failed}!T {
        return .{ .values = .{ .count = 37 } };
    }
    pub fn probe() u8 {
        const opts = make(Options) catch return 1;
        if (opts.paths) |paths| return @intCast(paths.len);
        if (opts.values) |values| return @intCast(values.count);
        return 42;
    }
}.probe, 37 };

pub const case_4217 = .{ struct {
    const pad = 9;
    const expected = 4;
    fn width(comptime T: type) u8 {
        return @sizeOf(T);
    }
    pub fn start() u8 {
        const Local = struct {
            const Self = @This();
            comptime {}
            const Word = struct { x: u32 };
            fn read() u8 {
                return width(Self.Word) + @sizeOf(@This().Word);
            }
            comptime {
                if (@sizeOf(Word) != expected) @compileError("wrong width");
            }
        };
        return Local.read();
    }
}.start, 8 };

pub const case_4218 = .{ struct {
    const R = struct { n: u8 };
    pub fn start() u8 {
        var r: ?R = undefined;
        var e: anyerror!R = undefined;
        r = R{ .n = 12 };
        e = R{ .n = 30 };
        const payload = e catch unreachable;
        return r.?.n + payload.n;
    }
}.start, 42 };

pub const case_4219 = .{ struct {
    threadlocal var x: i32 = 9;
    pub fn start() i32 {
        return x;
    }
}.start, 9 };

pub const case_4220 = .{ struct {
    fn probe(v: @Vector(1, f16)) u8 {
        var copy = v;
        if (copy[0] != -1.5) return 1;
        copy[0] = 0.25;
        if (copy[0] != 0.25 or v[0] != -1.5) return 2;
        return 0;
    }
    pub fn main() u8 {
        return probe(.{-1.5});
    }
}.main, 0 };

pub const case_4221 = .{ struct {
    fn make(T: type) error{Missing}!*align(@alignOf(T)) T {
        return @ptrFromInt(256);
    }
    fn inspect(p: anytype) usize {
        return @sizeOf(@TypeOf(p.*)) + @intFromPtr(p);
    }
    fn check(T: type) u16 {
        const opt = @typeInfo(T).pointer.child;
        const U = @typeInfo(@typeInfo(opt).optional.child).pointer.child;
        const p = make(U) catch return 1;
        return @intCast(inspect(p));
    }
    pub fn start() u16 {
        return check(*const ?*const union { x: u32, y: u8 });
    }
}.start, 264 };

pub const case_4222 = .{ struct {
    fn Pair(comptime T: type) type {
        return struct { bits: T, words: []const T };
    }
    fn Buffer(comptime T: type) type {
        return struct {
            data: [2]T,
            fn make(self: *const @This()) Pair(T) {
                return .{ .bits = 3, .words = &self.data };
            }
        };
    }
    pub fn start() usize {
        var a = Buffer(u128){ .data = @splat(5) };
        a.data[1] = @as(u128, 13) << 64;
        const p = a.make();
        return p.words.len + @as(usize, @intCast(p.words[1] >> 64));
    }
}.start, 15 };

pub const case_4223 = .{ struct {
    const E = error{ Mid, Low };
    fn number(n: u32) E!u32 {
        return if (n == 5) error.Mid else n;
    }
    inline fn plain(n: u32) u32 {
        return n;
    }
    inline fn run(n: u32) error{Mid}!u32 {
        var k: u32 = n;
        while (k < 9 and blk: {
            k += 1;
            if (k == 5) return error.Mid;
            break :blk true;
        }) k += 1;
        return k;
    }
    pub fn start() u32 {
        return run(4) catch 42;
    }
}.start, 42 };

pub const case_4224 = .{ struct {
    fn f() !u8 {
        return error.B;
    }
    fn g() !u8 {
        return try comptime f();
    }
    pub fn main() u8 {
        const n = g() catch |e| {
            if (e == error.B) return 2;
            return 1;
        };
        return n;
    }
}.main, 2 };

pub const case_4225 = .{ struct {
    const bits: u32 = 0x81234567;
    const p: *const u32 = &bits;
    const view: *const f32 = @as(*const f32, @ptrCast(p));
    pub fn start() u8 {
        const x: f64 = 0x1.2345689abcdefp0;
        const low = @as(*const u32, @ptrCast(&x));
        if (low.* != 0x89abcdef) return 1;
        const back = @as(*const u32, @ptrCast(view));
        if (back.* != 0x81234567 or back != p) return 2;
        var y: f80 = 1.25;
        const alias: *c_longdouble = &y;
        alias.* += 2;
        const ro: *align(1) const f80 = alias;
        if (y != 3.25 or ro.* != 3.25) return 3;
        if (alias != &y or @intFromPtr(ro) != @intFromPtr(&y)) return 4;
        return 42;
    }
}.start, 42 };

pub const case_4226 = .{ struct {
    pub fn start() u32 {
        comptime var selected: u32 = 7;
        const alias = &selected;
        comptime var other: u32 = 8;
        _ = &other;
        return alias.*;
    }
}.start, 7 };

pub const case_4227 = .{ struct {
    const Op = *const fn (u8) u8;
    fn add(x: u8) u8 {
        return x + 5;
    }
    fn sub(x: u8) u8 {
        return x - 5;
    }
    fn make(comptime plus: bool) Op {
        return if (plus) add else sub;
    }
    pub fn start() u8 {
        const f = make(true);
        return f(37);
    }
}.start, 42 };

pub const case_4228 = .{ struct {
    const Text = struct { value: []const u8 };
    const Doc = union(enum) { plain: []const u8, rich: Text };
    const Item = struct { id: u32, doc: ?Doc = null };
    fn fill(items: []Item, i: usize, name: []const u8) void {
        items[i].doc = .{ .rich = .{ .value = name } };
    }
    pub fn start() u8 {
        var items = [_]Item{ .{ .id = 9 }, .{ .id = 7 } };
        fill(&items, 1, "*");
        if (items[0].doc != null or items[1].id != 7) return 1;
        if (items[1].doc) |doc| switch (doc) {
            .rich => |text| return text.value[0],
            .plain => return 2,
        };
        return 3;
    }
}.start, 42 };

pub const case_4229 = .{ struct {
    var y: u8 = 42;
    fn Box(comptime T: type) type {
        return struct {
            const Result = struct { ptr: *T };
            value: T,
            fn get(self: *@This()) error{Bad}!Result {
                return .{ .ptr = &self.value };
            }
        };
    }
    pub fn start() u8 {
        var x: u8 = 3;
        var box: Box(*u8) = .{ .value = &x };
        const r = box.get() catch return 1;
        if (r.ptr.*.* != 3) return 2;
        r.ptr.* = &y;
        return r.ptr.*.*;
    }
}.start, 42 };

pub const case_4230 = .{ struct {
    const Handle = struct { ptr: ?*anyopaque };
    const Message = struct { bytes: []const u8 };
    const Timeout = union(enum) { none, after: u8 };
    fn leaf(n: u8) u8 {
        return n + 1;
    }
    pub fn start() u8 {
        return run(leaf);
    }
    fn run(cb: *const fn (u8) u8) u8 {
        var bytes = [_]u8{ 7, 41 };
        const h = Handle{ .ptr = null };
        var msgs = [_]Message{.{ .bytes = &bytes }};
        const timeout = Timeout{ .after = 1 };
        return read(cb, h, &msgs, timeout);
    }
    inline fn read(cb: *const fn (u8) u8, h: Handle, msgs: []Message, timeout: Timeout) u8 {
        _ = timeout;
        _ = h;
        return relay(cb, msgs);
    }
    fn relay(cb: *const fn (u8) u8, msgs: []Message) u8 {
        return cb(msgs[0].bytes[1]);
    }
}.start, 42 };

pub const case_4231 = .{ struct {
    fn size(text: []const u8) !usize {
        if (text.len == 0) return error.Empty;
        return text.len;
    }
    fn make(comptime text: []const u8) *const [size(text) catch |err| @compileError(err):0]u16 {
        return comptime blk: {
            const n = size(text) catch |err| @compileError(err);
            var a: [n:0]u16 = @splat(2);
            a[1] = 0x1234;
            const final = a;
            a[1] = 1;
            break :blk &final;
        };
    }
    pub fn start() u16 {
        const p = make("ab");
        return p[0] + p[1] + p[2];
    }
}.start, 4662 };

pub const case_4232 = .{ struct {
    fn G(comptime T: type) type {
        return union(enum) {
            a: T,
            b,
            const Self = @This();
            fn init(n: T) Self {
                return .{ .a = n };
            }
            fn get(u: Self) T {
                return switch (u) {
                    .a => |n| n,
                    .b => 1,
                };
            }
            fn peek(u: *const Self) T {
                return switch (u.*) {
                    .a => |n| n,
                    .b => 1,
                };
            }
            fn set(u: *Self, n: T) void {
                u.* = .{ .a = n };
            }
            fn next(u: Self) Self {
                return .{ .a = u.get() + 1 };
            }
        };
    }
    pub fn start() u8 {
        var x: G(u8) = .init(2);
        const first = x.peek();
        x.set(3);
        var y = G(u16).init(400);
        y.a += 100;
        return first * 100 + x.next().get() * 10 + @as(u8, @intCast(y.peek() / 100)) + @sizeOf(G(u16));
    }
}.start, 249 };

pub const case_4233 = .{ struct {
    const Node = struct { value: u8 };
    const Heads = struct { left: ?*Node, right: ?*Node };
    const Box = struct { state: Heads };
    var a = Node{ .value = 3 };
    var b = Node{ .value = 7 };
    pub fn start() u8 {
        var box = Box{ .state = .{ .left = &a, .right = &b } };
        const total = edit(&box);
        if (box.state.left != null) return 1;
        if (box.state.right) |right| return total + right.value;
        return 2;
    }
    fn edit(box: *Box) u8 {
        var total: u8 = 0;
        const first = box.state.left;
        for ([_]*?*Node{ &box.state.left, &box.state.right }, 0..) |slot, i| {
            const current = slot.*;
            if (current) |node| total += node.value;
            if (i == 0) {
                slot.* = null;
                continue;
            }
            slot.* = first;
        }
        return total;
    }
}.start, 13 };

pub const case_4234 = .{ struct {
    fn read(mode: enum(u8) { a = 42, b = 91 }, other: @TypeOf(mode)) u8 {
        if (mode == other) return 0;
        return @backingInt(mode);
    }
    pub fn start() u8 {
        return read(.a, .b);
    }
}.start, 42 };

pub const case_4235 = .{ struct {
    fn read(comptime Outer: type, comptime n: E, comptime next: E) u8 {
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
        return read(void, .x, .x) * 10 + read(void, .x, .y);
    }
}.start, 12 };

pub const case_4236 = .{ struct {
    const Entry = struct { index: usize, weight: usize };
    fn entry(i: usize, w: usize) Entry {
        return Entry{ .index = i, .weight = w };
    }
    pub fn start() usize {
        const rows = comptime [_]Entry{ entry(1, 3), .{ .index = 0, .weight = 2 } };
        const values = [_]usize{ 6, 10 };
        var sum: usize = 0;
        inline for (rows) |row| sum += values[row.index] * row.weight;
        return sum;
    }
}.start, 42 };

pub const case_4237 = .{ struct {
    const A = enum(u6) {
        word = 2,
        pair = 3,
        _,
        fn make(n: usize) A {
            return @fromBackingInt(@intCast(@ctz(n)));
        }
        fn bytes(a: A) usize {
            return @as(usize, 1) << @backingInt(a);
        }
    };
    fn View(comptime T: type) type {
        return struct {
            const layout = blk: {
                var n: usize = 2;
                n *= 4;
                break :blk .{ .unit = A.make(n), .width = @sizeOf(T) };
            };
            fn get(buf: []align(8) u8) []align(layout.unit.bytes()) u8 {
                return buf;
            }
        };
    }
    pub fn start() usize {
        var buf: [8]u8 align(8) = undefined;
        const x = View(u32).get(&buf);
        return @typeInfo(@TypeOf(x)).pointer.attrs.@"align".?;
    }
}.start, 8 };

pub const case_4238 = .{ struct {
    const Info = packed struct(u8) { n: u7, flag: bool };
    fn run(wanted: bool, n: u7) u8 {
        var info: Info = undefined;
        init: {
            if (!wanted) break :init;
            info = .{ .n = n, .flag = false };
        }
        if (wanted) return @bitCast(info);
        return 17;
    }
    pub fn start() u8 {
        return run(false, 42) + run(true, 42);
    }
}.start, 59 };

pub const case_4239 = .{ struct {
    const V = union(enum) {
        n: u8,
        variant: Variant,
        option: ?*const V,
        result: Res,
        other: void,
        const Variant = struct { case: u32, payload: ?*const V };
        const Res = struct { is_ok: bool, payload: ?*const V };
    };
    fn get(v: V) error{Bad}!u32 {
        const cv: V.Variant = switch (v) {
            .variant => |vv| vv,
            .option => |opt| .{ .case = if (opt == null) 0 else 1, .payload = opt },
            .result => |r| .{ .case = if (r.is_ok) 0 else 1, .payload = r.payload },
            else => return error.Bad,
        };
        const p = cv.payload orelse return cv.case;
        return cv.case * 10 + p.n;
    }
    fn check(v: V, want: u32) bool {
        return (get(v) catch 99) == want;
    }
    pub fn start() u8 {
        var n: V = .{ .n = 12 };
        if (!check(n, 99)) return 4;
        var v: V = .{ .option = &n };
        _ = &v;
        _ = &n;
        if (!check(v, 22)) return 1;
        v = .{ .option = null };
        if (!check(v, 0)) return 2;
        v = .{ .result = .{ .is_ok = false, .payload = null } };
        if (!check(v, 1)) return 3;
        v = .{ .variant = .{ .case = 3, .payload = &n } };
        return @intCast(get(v) catch 5);
    }
}.start, 42 };

pub const case_4240 = .{ struct {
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
}.empty_error, 3 };

pub const case_4241 = .{ struct {
    pub fn start() u8 {
        var state: union(enum) { empty, seen, number: u8 } = .{ .number = 9 };
        state = .seen;
        return switch (state) {
            .empty => 1,
            .seen => 42,
            .number => |n| n,
        };
    }
}.start, 42 };

pub const case_4242 = .{ struct {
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

pub const case_4243 = .{ struct {
    const R = struct { comptime k: f32 = 1.5, x: u8 };
    pub fn start() u8 {
        var r: R = .{ .x = 42 };
        const info = @typeInfo(R).@"struct";
        if (info.field_attrs[0].defaultValue(f32)) |v| @field(&r, info.field_names[0]) = v;
        return r.x;
    }
}.start, 42 };

pub const case_4244 = .{ struct {
    fn assert(ok: bool) void {
        if (!ok) unreachable;
    }
    fn first(a: [3]u8) u8 {
        return a[0];
    }
    pub fn start() u8 {
        var a = [_]u8{ 4, 5, 6 };
        const ptr = &a;
        comptime assert(a.len == 3);
        comptime assert(ptr.len == 3);
        return ptr[1];
    }
}.start, 5 };

pub const case_4245 = .{ struct {
    const E = enum(u8) { a = 17 };
    const Alias = E;
    pub fn start() u8 {
        return @backingInt(Alias.a);
    }
}.start, 17 };

pub const case_4246 = .{ struct {
    const Lib = struct {
        pub const Cell = extern union { small: u8, word: u32 };
    };
    pub fn start() u8 {
        var v: Lib.Cell = undefined;
        v.small = 42;
        return v.small;
    }
}.start, 42 };

pub const case_4247 = .{ struct {
    const Level = enum(u32) { low = 1, high = 42 };
    fn Box(comptime T: type) type {
        return struct { value: T };
    }
    fn wrap(value: anytype) Box(@TypeOf(value)) {
        return Box(@TypeOf(value)){ .value = value };
    }
    fn run(level: Level) u32 {
        return @backingInt(wrap(level).value);
    }
    pub fn start() u32 {
        return run(.high);
    }
}.start, 42 };

pub const case_4248 = .{ struct {
    const E = enum(u64) { A, B = 0xf00000000000002a };
    fn pick(fail: bool) error{B}!E {
        var x: error{B}!E = undefined;
        if (fail) {
            x = error.B;
            return x;
        }
        x = .B;
        return x;
    }
    pub fn start() u8 {
        const x = pick(false) catch return 1;
        if (x != E.B) return 2;
        _ = pick(true) catch return 42;
        return 3;
    }
}.start, 42 };

pub const case_4249 = .{ struct {
    fn Tags(comptime T: type) type {
        inline for (0..350) |_| {}
        return @Enum(u1, .exhaustive, @typeInfo(T).@"struct".field_names, &.{ 0, 1 });
    }
    fn Table(comptime T: type) type {
        return struct {
            const Key = Tags(T);
            fn index(comptime k: Key) usize {
                inline for (0..400) |_| {}
                return @backingInt(k);
            }
        };
    }
    const A = struct { a: u8, b: u8 };
    const B = struct { b: u8, a: u8 };
    pub fn start() usize {
        inline for (0..400) |_| {}
        return Table(A).index(.b) + Table(A).index(.a) + Table(B).index(.a);
    }
}.start, 2 };

pub const case_4250 = .{ struct {
    const Table = struct { n: u64 };
    fn lookup(t: *Table) error{Bad}!*const Table {
        return t;
    }
    fn total(table: *Table) error{Bad}!u64 {
        const t = try lookup(table);
        return get(t);
    }
    pub fn start() u64 {
        var t = Table{ .n = 29 };
        return total(&t) catch 0;
    }
    fn get(t: *const Table) u64 {
        return t.n;
    }
}.start, 29 };

pub const case_4251 = .{ struct {
    var calls: u8 = undefined;
    var exits: u8 = 0;
    fn exhausted() u8 {
        exits += 1;
        return 9;
    }
    fn next(limit: u8) error{ End, Other }!u8 {
        const i = calls;
        calls += 1;
        if (i == limit) return error.Other;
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
        return probe(4, 0);
    }
}.start, 100 };

pub const case_4252 = .{ struct {
    fn copy(dst: anytype, src: anytype) void {
        dst.* = src.*;
    }
    fn bind(dst: anytype, src: anytype) void {
        dst.* = src;
    }
    fn clear(dst: anytype) void {
        dst.* = null;
    }
    fn save(addr: usize) u32 {
        const Item = struct { n: u32 };
        const Box = struct { a: *const ?*const Item, b: *const ?*const Item };
        var box = Box{ .a = &&.{ .n = 42 }, .b = &null };
        const out: *Box = @ptrFromInt(addr);
        copy(&out.a, &box.b);
        return 42;
    }
    pub fn start() u32 {
        var words: [2]usize = undefined;
        return save(@intFromPtr(&words));
    }
}.start, 42 };

pub const case_4253 = .{ struct {
    const Node = struct { children: []const @This(), n: usize };
    pub fn start() usize {
        const nodes = [_]Node{ .{ .children = &.{}, .n = 3 }, .{ .children = &.{}, .n = 42 } };
        const root = Node{ .children = &nodes, .n = 1 };
        return root.children[1].n + root.children[0].children.len;
    }
}.start, 42 };

pub const case_4254 = .{ struct {
    const E = enum(u32) { ok = 19, _ };
    fn get(n: u8) error{ Missing, Fatal }!?E {
        if (n == 0) return null;
        if (n == 1) return error.Missing;
        if (n == 2) return error.Fatal;
        return .ok;
    }
    fn recover(n: u8, count: *u8) error{Fatal}!u8 {
        const item = get(n) catch |err| switch (err) {
            error.Fatal => |e| return e,
            error.Missing => blk: {
                count.* += 1;
                break :blk null;
            },
        };
        if (item) |v| return @intCast(@backingInt(v));
        return 4;
    }
    pub fn start() u8 {
        var count: u8 = 0;
        const a = recover(0, &count) catch return 1;
        const b = recover(1, &count) catch return 2;
        const c = recover(3, &count) catch return 3;
        return recover(2, &count) catch return a + b + c + 15 * count;
    }
}.start, 42 };

pub const case_4255 = .{ struct {
    fn find(n: u32) ?u32 {
        return if (n > 7) null else n + 2;
    }
    fn f(n: u32) u32 {
        var j: u32 = n;
        if (n != 3 and b: {
            j = (find(j) orelse break :b false) + 1;
            break :b true;
        }) return j;
        return j + 100;
    }
    pub fn start() u8 {
        if (f(9) != 109) return 1;
        if (f(3) != 103) return 1;
        if (f(4) != 7) return 2;
        return 42;
    }
}.start, 42 };

pub const case_4256 = .{ struct {
    const Raw = struct { items: []u64 };
    const View = struct { items: []Slot };
    const Index = enum(u32) { done = 42, _ };
    const Node = struct { code: u32, tail: Index };
    const Slot = union { wide: u64, entry: Entry };
    const Entry = struct { node: Node };
    var calls: u32 = 0;
    fn idx(i: usize) usize {
        calls += 1;
        return i;
    }
    fn run(raw: *const anyopaque, i: usize) void {
        const v: *const View = @ptrCast(@alignCast(raw));
        v.items[idx(i)].entry.node.tail = .done;
    }
    pub fn start() u32 {
        var data = [_]u64{ 10, 1, 39, 1 };
        const raw = Raw{ .items = data[0..2] };
        run(&raw, 1);
        if (calls != 1 or data[0] != 10 or data[3] != 1) return 0;
        return if (data[2] == 0x2a00000027) 42 else 0;
    }
}.start, 42 };

pub const case_4257 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 156, b, c = 47, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 61 };

pub const case_4258 = .{ struct {
    const State = struct { max: u32 };
    inline fn read() usize {
        comptime {
            var state: State = undefined;
            state.max = 3;
            var slots: [state.max + 1]u32 = undefined;
            fill(&slots);
            return slots[2];
        }
    }
    pub fn start() usize {
        return read();
    }
    fn fill(a: []u32) void {
        a[2] = 11;
    }
}.start, 11 };

pub const case_4259 = .{ struct {
    noinline fn describe(comptime S: type) usize {
        const p = @typeInfo(S).pointer;
        if (p.size != .slice or p.attrs.@"align" != null) return 99;
        const attrs = p.attrs;
        const M = @Pointer(.many, attrs, u8, null);
        if (attrs.@"const" != (M == [*]const u8)) return 98;
        return switch (@typeInfo(S)) {
            .pointer => |info| switch (info.size) {
                .slice, .many => @sizeOf(info.child) + @as(usize, @intFromBool(attrs.@"const")),
                else => 97,
            },
            else => 96,
        };
    }
    pub fn start() usize {
        var a = [_]u16{ 1, 2 };
        const x: []u16 = &a;
        const y: []const u16 = x;
        return describe(@TypeOf(x)) * 10 + describe(@TypeOf(y));
    }
}.start, 23 };

pub const case_4260 = .{ struct {
    const S = struct { n: u32, c: ?[]const [2]u8 = null };
    fn get(s: *const S) u8 {
        return if (s.c) |c| c[c.len - 1][1] else 0;
    }
    fn cnt(s: S) usize {
        return (s.c orelse return 1).len;
    }
    pub fn start() u8 {
        var a = [_][2]u8{ .{ 1, 2 }, .{ 3, 37 } };
        var s: S = .{ .n = 1 };
        if (get(&s) != 0 or cnt(s) != 1) return 1;
        const p = &s;
        p.c = &a;
        a[1][1] += 1;
        if (cnt(s) != 2) return 2;
        const t = get(&s);
        var all = [_]S{ s, .{ .n = 5 } };
        all[1].c = all[0].c;
        var k: u8 = 0;
        for (all) |x| {
            const c = x.c orelse continue;
            k += @intCast(c.len);
        }
        p.c = null;
        return t + k + get(&s);
    }
}.start, 42 };

pub const case_4261 = .{ struct {
    fn F(comptime T: type) type {
        return struct {
            fn copy(dst: []T, src: []align(1) const T) void {
                @memcpy(dst, src);
            }
        };
    }
    pub fn start() u32 {
        var dst: [2]u32 = undefined;
        const src: [2]u32 align(1) = .{ 3, 42 };
        F(u32).copy(&dst, &src);
        return dst[1];
    }
}.start, 42 };

pub const case_4262 = .{ struct {
    const E = enum(u8) { a = 2, b = 3, _ };
    pub fn start() u8 {
        const x: E = @fromBackingInt(@intCast(1));
        return @backingInt(x);
    }
}.start, 1 };

pub const case_4263 = .{ struct {
    const Pos = struct { line: u32, col: u32 };
    const Range = struct { start: Pos, end: Pos };
    const Loc = struct { uri: []const u8, range: Range };
    const Info = struct { loc: Loc, message: []const u8 };
    fn grow(comptime T: type, bytes: []align(8) u8, len: usize) ?[]T {
        if (bytes.len < len * @sizeOf(T)) return null;
        return @ptrCast(@alignCast(bytes[0 .. len * @sizeOf(T)]));
    }
    pub fn start() u32 {
        var buf: [2 * @sizeOf(Info)]u8 align(8) = undefined;
        if (grow(Info, &buf, 3) != null) return 1;
        const rows = grow(Info, &buf, 2) orelse return 2;
        rows[0] = .{ .loc = .{ .uri = "ab", .range = .{ .start = .{ .line = 1, .col = 2 }, .end = .{ .line = 3, .col = 4 } } }, .message = "xyz" };
        rows[1] = rows[0];
        rows[1].loc.range.end.col = 30;
        return @as(u32, @intCast(rows.len * 2 + rows[1].loc.uri.len + rows[1].message.len)) + rows[1].loc.range.end.col + rows[1].loc.range.end.line;
    }
}.start, 42 };

pub const case_4264 = .{ struct {
    pub fn start() u8 {
        const U = union(enum) {
            empty,
            data: u8,
            zero: u0,
            other: Other,
            const Other = enum { a, b };
        };
        const v: U = .empty;
        return switch (v) {
            .empty => 7,
            .zero => |z| @as(u8, 11) + z,
            else => 2,
        };
    }
}.start, 7 };

pub const case_4265 = .{ struct {
    fn walk(T: type, seen: []const type, optional: bool) bool {
        return switch (@typeInfo(T)) {
            .pointer => |p| walk(p.child, seen, optional),
            .optional => |o| if (optional) false else walk(o.child, seen, true),
            .@"struct" => |s| {
                for (seen) |V| if (V == T) return true;
                for (s.field_types) |F| if (!walk(F, seen ++ .{T}, false)) return false;
                return true;
            },
            else => T == u8,
        };
    }
    fn same(T: type, U: type) bool {
        return T == U;
    }
    pub fn start() u8 {
        const Node = struct { next: ?*@This(), data: *?*u8 };
        if (!comptime walk(Node, &.{}, false)) return 1;
        if (comptime walk(*?*?*u8, &.{}, false)) return 2;
        if (!comptime same(??u8, ??u8)) return 3;
        if (comptime same(??u8, ??u16)) return 4;
        const Tree = struct { children: []const @This(), data: u8 };
        if (!comptime walk(Tree, &.{}, false)) return 5;
        return 42;
    }
}.start, 42 };

pub const case_4266 = .{ struct {
    fn Table(comptime n: comptime_int) type {
        return struct {
            const Row = [2 * n]u8;
            fn make() Row {
                return @splat(7);
            }
        };
    }
    pub fn start() u8 {
        const row = Table(3).make();
        return @intCast(row[5] + row.len);
    }
}.start, 13 };

pub const case_4267 = .{ struct {
    fn get(x: u64) u64 {
        return x;
    }
    const Field = struct { name: [:0]const u8, value: comptime_int };
    pub fn start() u64 {
        const f = Field{ .name = "abc", .value = 23 };
        return comptime get(f.value + f.name.len + f.name[1]);
    }
}.start, 124 };

pub const case_4268 = .{ struct {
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
        const x: anyerror!u64 = error.Lost;
        const n = if (x) |v| v else |e| switch (e) {
            else => |err| @intFromError(err),
        };
        if (n == 0 or n != number()) return 1;
        if (n == @intFromError(error.Other)) return 2;
        return 42;
    }
}.start, 42 };

pub const case_4269 = .{ struct {
    fn Index(comptime E: type) type {
        const len = @typeInfo(E).@"enum".field_names.len;
        @setEvalBranchQuota(10 + len);
        if (@typeInfo(E).@"enum".mode == .nonexhaustive) return struct {
            pub const Key = E;
            pub const count = 13;
        };
        if (len == 0) return struct {
            pub const Key = E;
            pub const count = 29;
        };
        @compileError("unexpected enum");
    }
    pub fn start() usize {
        const A = enum {};
        const B = enum(u4) { a, _ };
        const Empty = Index(A);
        const Open = Index(B);
        if (Empty.Key != A or Open.Key != B) return 1;
        return Empty.count + Open.count;
    }
}.start, 42 };

pub const case_4270 = .{ struct {
    pub fn start() u8 {
        return check(-1);
    }
    fn check(_: i140) u8 {
        return 42;
    }
}.start, 42 };

pub const case_4271 = .{ struct {
    fn Child(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .optional => |info| info.child,
            else => unreachable,
        };
    }
    fn Make(comptime T: type) type {
        const E = @Enum(u1, .exhaustive, &.{ "a", "b" }, &.{ 0, 1 });
        const U = @Union(.auto, E, &.{ "a", "b" }, &.{ T, u8 }, &.{ .{}, .{} });
        return struct { x: ?U };
    }
    pub fn start() u8 {
        var x: @FieldType(Make(u32), "x") = null;
        if (x != null) return 1;
        x = .{ .b = 3 };
        const U = Child(@TypeOf(x));
        x = @unionInit(U, "b", 42);
        const saved = x;
        x = null;
        if (x != null) return 2;
        return saved.?.b;
    }
}.start, 42 };

pub const case_4272 = .{ struct {
    const visible = false;
    const enabled = false;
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

pub const case_4273 = .{ struct {
    const Word = u32;
    const A = enum(u32) { first, second };
    const B = enum(u32) { first, second };
    const R = struct { a: A, b: A };
    const Key = enum { a, b };
    fn Child(comptime field: Key) type {
        return @FieldType(R, @tagName(field));
    }
    fn items(comptime field: Key, bytes: [*]u8, n: usize) []Child(field) {
        const F = Child(.a);
        if (n == 0) return &[_]F{};
        const p: [*]F = @ptrCast(@alignCast(bytes));
        return p[0..n];
    }
    pub fn start() usize {
        var data: [8]u64 = undefined;
        const bytes: [*]u8 = @ptrCast(&data);
        const xs = items(.b, bytes, 2);
        return @intFromPtr(&xs[1]) - @intFromPtr(&xs[0]) + items(.b, bytes, 0).len;
    }
}.start, 4 };

pub const case_4274 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { data: T };
    }
    fn wrap(rows: []const []const u8) Box([]const []const u8) {
        return .{ .data = rows };
    }
    pub fn start() u8 {
        return wrap(&.{"*"}).data[0][0];
    }
}.start, 42 };

pub const case_4275 = .{ struct {
    fn f(n: u7) u64 {
        const x = @as(u65, 3) << n;
        return @truncate(x >> 64);
    }
    pub fn start() u64 {
        return f(63);
    }
}.start, 1 };

pub const case_4276 = .{ struct {
    fn make(comptime T: type, n: u64) T {
        return @unionInit(T, "b", n);
    }
    pub fn start() u8 {
        const S = struct { u: union(enum(u2)) { a: u64, b: u64, c: noreturn } };
        var s: S = undefined;
        inline for (@typeInfo(S).@"struct".field_names, @typeInfo(S).@"struct".field_types) |name, T| {
            @field(s, name) = make(T, 42);
        }
        if (@backingInt(s.u) != 1) return 0;
        return @intCast(s.u.b);
    }
}.start, 42 };

pub const case_4277 = .{ struct {
    var count: u8 = 0;
    fn work() void {
        count += 1;
    }
    fn run(f: anytype) u8 {
        const Result = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
        const C = struct {
            fn invoke(out: *anyopaque) void {
                const ptr: *Result = @ptrCast(@alignCast(out));
                ptr.* = f();
            }
        };
        var word: u8 = 41;
        C.invoke(&word);
        return word + count;
    }
    pub fn start() u8 {
        return run(work);
    }
}.start, 42 };

pub const case_4278 = .{ struct {
    fn get(n: usize) ?usize {
        return if (n == 1) null else n;
    }
    fn read(value: anytype) usize {
        return value orelse 17;
    }
    pub fn start() usize {
        if (read(get(0)) != 0 or read(get(1)) != 17) return 99;
        return read(get(0x800000000000002a)) >> 1;
    }
}.start, 4611686018427387925 };

pub const case_4279 = .{ struct {
    fn forward(a: u8, b: u8, c: u8, d: u8, e: u8, x: ?usize, tail: u8) ?usize {
        if (a + b + c + d + e != tail) unreachable;
        return x;
    }
    fn take(x: ?usize, fallback: usize) usize {
        return x orelse fallback;
    }
    pub fn start() usize {
        return take(forward(1, 2, 3, 4, 5, input(), 15), 93);
    }
    fn input() ?usize {
        return 18446744073709551615;
    }
}.start, 18446744073709551615 };

pub const case_4280 = .{ struct {
    const Status = enum { disabled, allowed, expected };
    const Handler = struct {
        field: u32,
        pub fn open() void {}
        pub fn close() void {}
    };
    fn check(comptime H: type, first: bool) u32 {
        const open: Status = if (first) .expected else .disabled;
        const close: Status = if (first) .allowed else .expected;
        const missing: Status = if (first) .disabled else .allowed;
        var n: u32 = 0;
        inline for ([_][]const u8{ "open", "close", "missing" }, [_]Status{ open, close, missing }) |name, status| {
            n *= 10;
            switch (status) {
                .disabled => {
                    if (@hasDecl(H, name) or @hasField(H, name)) n += 1;
                },
                .allowed => n += 2,
                .expected => {
                    if (!@hasDecl(H, name) and !@hasField(H, name)) n += 3 else n += 4;
                },
            }
        }
        return n;
    }
    pub fn start() u8 {
        if (check(Handler, true) != 420) return 1;
        if (check(Handler, false) != 142) return 2;
        return 42;
    }
}.start, 42 };

pub const case_4281 = .{ struct {
    const Dest = error{B};
    fn narrow(x: error{ A, B }!u8) Dest!u8 {
        return @errorCast(x);
    }
    fn check() u8 {
        return narrow(error.B) catch 42;
    }
    pub fn start() u8 {
        return comptime check();
    }
}.start, 42 };

pub const case_4282 = .{ struct {
    const Table = struct { id: u8 };
    const Writer = struct { table: *const Table, buf: []u8, end: usize };
    const Entry = struct { writer: Writer, count: usize };
    fn view(bytes: []u8) usize {
        const a: []Entry = @ptrCast(@alignCast(bytes));
        a[1].writer.buf[0] = a[1].writer.table.id;
        return a.len;
    }
    pub fn start() u8 {
        var b = [_]u8{1};
        const t = Table{ .id = 42 };
        var a: [2]Entry = undefined;
        a[1] = .{ .writer = .{ .table = &t, .buf = &b, .end = 0 }, .count = 3 };
        if (view(@ptrCast(&a)) != 2) return 1;
        return b[0];
    }
}.start, 42 };

pub const case_4283 = .{ struct {
    fn width() ?comptime_int {
        return 16;
    }
    pub fn start() u8 {
        return bits();
    }
    fn bits() u8 {
        const Choice = if (width()) |n| struct {
            pub const size = n;
            pub const Item = @Vector(size, u8);
            var tag = [_]u8{3};
            const unused = @compileError("cold");
        } else struct {
            pub const size = @sizeOf(usize);
            pub const Item = usize;
            var tag = [_]u8{7};
        };
        const Alias = Choice;
        return Choice.size + @bitSizeOf(Alias.Item) + Alias.tag[0];
    }
}.start, 147 };

pub const case_4284 = .{ struct {
    fn Word(comptime base: comptime_int, comptime extra: comptime_int) type {
        return @Int(.unsigned, base + extra);
    }
    fn narrow(x: anytype, comptime n: comptime_int) Word(2, n - 1) {
        return @truncate(x);
    }
    pub fn start() u8 {
        const x: u16 = 253;
        return if (narrow(x, 2) == 5 and narrow(x, 6) == 125) 7 else 0;
    }
}.start, 7 };

pub const case_4285 = .{ struct {
    const V = union(enum) { n: u8, other: u16 };
    const U = union(enum) {
        n: u8,
        other: u16,
        inline fn init(x: u8) U {
            return .{ .n = x };
        }
    };
    pub fn start() u8 {
        var x: U = .init(42);
        x.n += 1;
        return x.n;
    }
}.start, 43 };

pub const case_4286 = .{ struct {
    const Key = enum(u16) { first = 300, second = 342 };
    fn Table(comptime K: type) type {
        return struct {
            pub fn lookup(base: anytype, key: K) u8 {
                if (key == .first) return 0;
                return @intCast(@backingInt(key) - base);
            }
        };
    }
    pub fn start() u8 {
        return Table(Key).lookup(@as(u16, 300), Key.second);
    }
}.start, 42 };

pub const case_4287 = .{ struct {
    const Table = union(enum) {
        rows: []const Row,
        single: u8,
        const Row = struct { value: u8 };
    };
    const State = struct { table: Table, index: u8 };
    const Pair = struct { left: State, right: State };
    fn read(pair: *Pair, comptime side: enum { left, right }) u8 {
        return switch (@field(pair, @tagName(side)).table) {
            .single => |value| value,
            .rows => |rows| rows[@field(pair, @tagName(side)).index].value,
        };
    }
    fn step(pair: *Pair, comptime side: enum { left, right }) void {
        switch (@field(pair, @tagName(side)).table) {
            .single => {},
            .rows => |rows| {
                const row = rows[@field(pair, @tagName(side)).index];
                @field(pair, @tagName(side)).index = row.value;
            },
        }
    }
    pub fn start() u8 {
        const rows = [_]Table.Row{ .{ .value = 9 }, .{ .value = 35 } };
        var pair = Pair{
            .left = .{ .table = .{ .single = 2 }, .index = 7 },
            .right = .{ .table = .{ .rows = &rows }, .index = 1 },
        };
        if (read(&pair, .left) != 2 or read(&pair, .right) != 35) return 1;
        step(&pair, .left);
        step(&pair, .right);
        return pair.left.index + pair.right.index;
    }
}.start, 42 };

pub const case_4288 = .{ struct {
    fn Make(comptime mode: Mode, comptime T: type) type {
        return struct {
            const Self = @This();
            path: []const T,
            fn init(path: []const T) Self {
                return .{ .path = path };
            }
            fn read(self: *Self) u8 {
                return self.path[@backingInt(mode)];
            }
        };
    }
    fn forward(comptime mode: Mode, path: []const u8) u8 {
        var it: Make(mode, u8) = .init(path);
        return it.read();
    }
    pub fn start() u8 {
        return forward(.a, "az") + forward(Mode.b, "bc");
    }
    const Mode = enum(u8) { a, b };
}.start, 196 };

pub const case_4289 = .{ struct {
    const Self = @This();
    const Table = struct { apply: *const fn (usize) usize };
    table: *const Table,
    buffer: []u8,
    end: usize = 41,
    fn next(n: usize) usize {
        return n + 1;
    }
    pub const empty: Self = .{ .table = &.{ .apply = next }, .buffer = &.{} };
    pub fn start() usize {
        var w: Self = .empty;
        w.end = w.table.apply(w.end);
        return w.end + w.buffer.len;
    }
}.start, 42 };

pub const case_4290 = .{ struct {
    fn check(comptime S: type, n: S, comptime D: type, expected: D) u8 {
        const x: D = @intCast(n);
        return @intFromBool(x == expected);
    }
    pub fn start() u8 {
        return check(u140, (1 << 127) - 1, i128, (1 << 127) - 1);
    }
}.start, 1 };

pub const case_4291 = .{ struct {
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
    }
}.start, 42 };

pub const case_4292 = .{ struct {
    fn f(x: []const u8) usize {
        const y: []u8 = @constCast(x);
        return y.len;
    }
    pub fn main() usize {
        return f("x");
    }
}.main, 1 };

pub const case_4293 = .{ struct {
    const E = error{Closed};
    fn Queue(comptime T: type) type {
        return struct {
            item: T,
            fn get(q: *@This(), closed: bool) E!T {
                if (closed) return error.Closed;
                return q.item;
            }
        };
    }
    pub fn start() u8 {
        var q: Queue(u8) = .{ .item = 42 };
        if (q.get(true)) |_| return 2 else |_| {}
        return q.get(false) catch return 1;
    }
}.start, 42 };

pub const case_4294 = .{ struct {
    const lib = struct {
        pub const io = struct {
            pub const Item = struct { x: u8 };
        };
    };
    fn Holder(comptime T: type) type {
        return struct { item: *lib.io.Item, n: T };
    }
    fn wrap(p: *lib.io.Item) !Holder(u8) {
        return .{ .item = p, .n = 42 };
    }
    pub fn start() u8 {
        var i = lib.io.Item{ .x = 2 };
        const h = wrap(&i) catch return 1;
        return h.item.x + h.n - 2;
    }
}.start, 42 };

pub const case_4295 = .{ struct {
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
        return read(void, Make(u8), Make(u8)) * 10 + read(void, Make(u8), Make(u16));
    }
}.start, 12 };

pub const case_4296 = .{ struct {
    const U = union(enum) { n: u8, empty };
    fn get(n: u8) error{Bad}!U {
        if (n == 1) return error.Bad;
        return .{ .n = n };
    }
    fn read(n: u8) error{Bad}!?U {
        var out: ?U = null;
        if (n != 0) out = try get(n);
        return out;
    }
    fn value(n: u8) u8 {
        const v = read(n) catch return 2;
        const u = v orelse return 5;
        return u.n;
    }
    pub fn start() u8 {
        if (value(0) != 5 or value(1) != 2) return 1;
        return value(42);
    }
}.start, 42 };

pub const case_4297 = .{ struct {
    const Handle = struct { userdata: ?*anyopaque };
    fn write(h: Handle, rows: []const []const u8) error{Oops}!usize {
        if (h.userdata == null) return error.Oops;
        return rows[0].len;
    }
    fn all(h: Handle, bytes: []const u8) error{Oops}!usize {
        var index: usize = 1;
        while (index < bytes.len) {
            index += try write(h, &.{bytes[index..]});
        }
        return index;
    }
    pub fn start() usize {
        var n: u8 = 7;
        return all(.{ .userdata = &n }, "hello") catch 0;
    }
}.start, 5 };

pub const case_4298 = .{ struct {
    fn other(n: u32) anyerror!void {
        if (n == 1) return error.Mid;
        if (n == 2) return error.Zed;
    }
    fn pick(f: *const fn (u32) anyerror!void, n: u32) anyerror!u32 {
        try f(n);
        return n;
    }
    fn compare(n: u32) u32 {
        var f: *const fn (u32) anyerror!void = &other;
        _ = &f;
        var v: anyerror!u32 = error.Alpha;
        v = if (f(n)) n else |e| e;
        const called: u32 = if (pick(f, n) == error.Zed) 1 else 0;
        const saved: u32 = if (v == error.Zed) 1 else 0;
        const reversed: u32 = if (error.Mid != v) 1 else 0;
        return called * 100 + saved * 10 + reversed;
    }
    pub fn success() u32 {
        return compare(0);
    }
    pub fn different() u32 {
        return compare(1);
    }
    pub fn equal() u32 {
        return compare(2);
    }
}.success, 1 };

pub const case_4299 = .{ struct {
    fn Slot(comptime T: type) type {
        return extern struct { n: T };
    }
    fn write(comptime T: type, slots: []Slot(T)) void {
        slots[1].n = 301;
    }
    fn read(comptime T: type, slots: []const Slot(T)) T {
        return slots[1].n;
    }
    pub fn start() u8 {
        var slots: [2]Slot(u16) = undefined;
        write(u16, &slots);
        return if (read(u16, &slots) == 301) 42 else 0;
    }
}.start, 42 };

pub const case_4300 = .{ struct {
    fn choose(comptime T: type, value: ?T, fallback: T) T {
        return value orelse fallback;
    }
    fn run(x: ?u8) u8 {
        return choose(u8, x, 19);
    }
    pub fn start() u8 {
        if (choose(bool, false, true)) return 1;
        return run(0) + run(null) + choose(u8, 23, 9);
    }
}.start, 42 };

pub const case_4301 = .{ struct {
    fn read(p: [*]const u8, i: u16) u8 {
        return p[i];
    }
    pub fn start() u8 {
        const a = [_]u8{ 3, 39 };
        const p = &a[0];
        return p.* + read(&a, 1);
    }
}.start, 42 };

pub const case_4302 = .{ struct {
    const T = extern struct { a: u32, x: u8 };
    pub fn start() usize {
        if (@hasDecl(anyopaque, "x")) return 1;
        if (@hasDecl(T, "x") or !@hasField(T, "x")) return 0;
        return @offsetOf(T, "x") + @bitOffsetOf(T, "x");
    }
}.start, 36 };

pub const case_4303 = .{ struct {
    fn Box(comptime T: type) type {
        const V = @Struct(.auto, null, &.{"n"}, &.{T}, &.{.{}});
        return struct { kind: union(enum) { data: V, none } };
    }
    pub fn start() u8 {
        var v: @FieldType(@FieldType(Box(u8), "kind"), "data") = undefined;
        v.n = 42;
        return v.n;
    }
}.start, 42 };

pub const case_4304 = .{ struct {
    const Item = struct { n: u8 };
    fn put(out: ?*?*Item, src: ?*Item) void {
        if (out) |p| p.* = src;
    }
    fn forward(out: ?*?*Item, src: ?*Item) void {
        put(out, src);
    }
    pub fn start() u8 {
        var t = Item{ .n = 42 };
        var v: ?*Item = null;
        forward(null, &t);
        forward(&v, &t);
        const r = v orelse return 1;
        forward(&v, null);
        if (v != null) return 2;
        return r.n;
    }
}.start, 42 };

pub const case_4305 = .{ struct {
    const Child = struct { n: u16 };
    const Parent = struct { left: ?Child = null, right: ?Child, guard: u8 };
    fn check() u8 {
        var c = Child{ .n = 513 };
        var p = Parent{ .right = c, .guard = 93 };
        c.n = 77;
        if (p.left != null or p.right.?.n != 513) unreachable;
        const old = p.right;
        const prev = p;
        p.left = p.right;
        if (p.right) |*v| v.n = 19;
        if (p.right.?.n != 19 or p.left.?.n != 513) unreachable;
        p.right = null;
        if (p.right != null or old.?.n != 513) unreachable;
        if (prev.left != null or prev.right.?.n != 513) unreachable;
        p.left = p.right;
        if (p.left != null) unreachable;
        p.right = .{ .n = 0 };
        if (p.right.?.n != 0) unreachable;
        return p.guard;
    }
    pub fn start() u8 {
        if (@sizeOf(Parent) != 10 or @alignOf(Parent) != 2) unreachable;
        if (comptime check() != 93) unreachable;
        return check();
    }
}.start, 93 };

pub const case_4306 = .{ struct {
    pub fn main() u8 {
        const U = extern union { head: extern struct { n: u32 }, bytes: [11]u8 };
        var a: ?U = .{ .bytes = @splat(37) };
        _ = &a;
        if (a == null) return 1;
        return a.?.bytes[10];
    }
}.main, 37 };

pub const case_4307 = .{ struct {
    const E = error{Lost} || error{Busy};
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

pub const case_4308 = .{ struct {
    const Outer = struct {
        buf: struct {
            n: u16,
            counts: [30]u16,
            pub const reset: @This() = .{ .n = 7, .counts = @splat(3) };
        },
        fn run(o: *Outer) void {
            const p = &o.buf;
            p.* = .{ .n = 4, .counts = @splat(5) };
        }
    };
    pub fn start() u16 {
        var o: Outer = .{ .buf = .{ .n = 1, .counts = @splat(2) } };
        o.run();
        return o.buf.n + o.buf.counts[29];
    }
}.start, 9 };

pub const case_4309 = .{ struct {
    fn scan(text: []const u8, skip: []const u8) ?usize {
        var i = text.len;
        outer: while (i != 0) {
            i -= 1;
            for (skip) |c| {
                if (text[i] == c) continue :outer;
            }
            return i;
        }
        return null;
    }
    pub fn start() u8 {
        if (scan("abba", "ab") != null) return 0;
        return @intCast(scan("abcba", "ab").?);
    }
}.start, 2 };

pub const case_4310 = .{ struct {
    const View = struct { saved: []const u8 };
    const Result = struct { n: u8 };
    const Other = struct { n: u8 };
    const E = error{ Closed, Failed };
    const Table = struct {
        read: *const fn (*View, []const u8) E!Result,
        save: *const fn (*View, []const u8) E!Alias,
    };
    fn read(v: *const View, bytes: []const u8) E!Result {
        return .{ .n = v.saved[0] + bytes[1] };
    }
    fn save(v: *View, bytes: []const u8) error{Closed}!Alias {
        v.saved = bytes;
        return .{ .n = bytes[0] };
    }
    fn lend(v: *View, table: *const Table) u8 {
        const r = table.read(v, &.{ v.saved[0], 7 }) catch return 0;
        return r.n;
    }
    pub fn start() u8 {
        const table: *const Table = &.{ .read = read, .save = save };
        var v = View{ .saved = "#" };
        return lend(&v, table);
    }
    const Alias = Result;
}.start, 42 };

pub const case_4311 = .{ struct {
    fn pick(first: bool) anyerror {
        if (first) return error.Z;
        return error.A;
    }
    fn wrap(first: bool, n: *u8) anyerror!u32 {
        errdefer n.* += 1;
        return pick(first);
    }
    pub fn start() u8 {
        var n: u8 = 40;
        if (wrap(false, &n)) |_| return 1 else |e| if (e != error.A) return 2;
        if (wrap(true, &n)) |_| return 3 else |e| if (e != error.Z) return 4;
        return n;
    }
}.start, 42 };

pub const case_4312 = .{ struct {
    const Char = struct { text: []const u8 = "!" };
    const Cell = struct { ch: Char = .{}, n: u8 };
    const Screen = struct { buf: []Cell, width: u16 };
    fn fill(screen: *Screen, cell: Cell) void {
        const end = @min(screen.width, screen.buf.len);
        @memset(screen.buf[1..end], cell);
    }
    pub fn start() u8 {
        var rows: [3]Cell = undefined;
        var screen = Screen{ .buf = &rows, .width = 3 };
        set(&screen);
        return rows[1].n + rows[2].ch.text[0];
    }
    fn set(screen: *Screen) void {
        fill(screen, Cell{ .n = 9 });
    }
}.start, 42 };

pub const case_4313 = .{ struct {
    const Index = u6;
    const Path = struct { prefix: Index, bytes: []const u8 };
    const Choice = union(enum) { empty, path: Path };
    const Options = struct { choice: Choice, code: u8 };
    fn read(o: Options) u8 {
        return if (o.choice == .empty) o.code else 0;
    }
    pub fn start() u8 {
        return read(.{ .choice = .empty, .code = 42 });
    }
}.start, 42 };

pub const case_4314 = .{ struct {
    fn Table(comptime enabled: bool) type {
        return struct {
            const Entry = struct {
                size: if (enabled) usize else void,
                flag: if (enabled) bool else void,
                tag: u8,
            };
            fn measure(_: @This()) usize {
                return @sizeOf(Entry);
            }
        };
    }
    pub fn start() usize {
        const a: Table(true) = .{};
        const b: Table(false) = .{};
        return a.measure() * 10 + b.measure();
    }
}.start, 161 };

pub const case_4315 = .{ struct {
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
    const width = 2;
}.start, 42 };

pub const case_4316 = .{ struct {
    fn get(n: u16) [2]u16 {
        return [_]u16{ n, n + 301 };
    }
    pub fn main() usize {
        const a = get(7);
        const b = get(9);
        return a[0] + b[1] + get(3).len;
    }
}.main, 319 };

pub const case_4317 = .{ struct {
    const Item = union(enum) { n: u32, other: u64 };
    fn read(items: []const ?Item) u8 {
        if (items[0] != null) return 2;
        const v = items[1] orelse return 1;
        return @intCast(v.n);
    }
    pub fn start() u8 {
        var items: [2]?Item = undefined;
        items[0] = null;
        items[1] = .{ .n = 42 };
        return read(&items);
    }
}.start, 42 };

pub const case_4318 = .{ struct {
    fn check(bad: bool) !void {
        if (bad) return error.Bad;
    }
    inline fn pick(k: u8, bad: bool) !u8 {
        const n: ?u64 = switch (k) {
            0 => null,
            1 => one: {
                try check(bad);
                break :one 11;
            },
            else => two: {
                try check(bad);
                break :two 22;
            },
        };
        return @intCast(n orelse 3);
    }
    fn call(k: u8, bad: bool) u8 {
        return pick(k, bad) catch 7;
    }
    pub fn start() u8 {
        if (call(0, true) != 3 or call(1, false) != 11 or call(2, false) != 22) return 1;
        return call(1, true) + call(2, true);
    }
}.start, 14 };

pub const case_4319 = .{ struct {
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
}.argumentTrue, 8 };

pub const case_4320 = .{ struct {
    const Entry = struct { name: [:0]const u8 };
    fn move(dst: [*]align(8) u8, src: []u8) usize {
        const ptr: [*]Entry = @ptrCast(dst);
        const items: []Entry = @ptrCast(@alignCast(src));
        @memcpy(ptr[0..items.len], items);
        return items.len;
    }
    pub fn start() usize {
        var src = [_]Entry{.{ .name = "abc" }};
        var dst: [1]Entry = undefined;
        const n = move(@ptrCast(&dst), @ptrCast(&src));
        return n + dst[0].name.len + dst[0].name[1];
    }
}.start, 102 };

pub const case_4321 = .{ struct {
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
        return Stack{ .h = h, .len = 1 };
    }
}.start, 43 };

pub const case_4322 = .{ struct {
    const std = @import("std");
    const builtin = @import("builtin");
    const choice: std.builtin.CallingConvention = switch (builtin.mode) {
        .safe, .fast => .@"inline",
        .debug, .small => .auto,
    };
    fn plus(n: u8) callconv(choice) u8 {
        return n + 2;
    }
    pub fn start() u8 {
        return plus(40);
    }
}.start, 42 };

pub const case_4323 = .{ struct {
    const Link = struct { value: u8 };
    const Node = struct { link: *Link, value: u8 };
    fn Pool(comptime T: type) type {
        return struct {
            const Ptr = *align(8) T;
            fn put(storage: *align(8) [16]u8, link: *Link) void {
                const item: Ptr = @ptrCast(storage);
                item.* = .{ .link = link, .value = 7 };
                item.link.value += item.value;
            }
        };
    }
    pub fn start() u8 {
        var storage: [16]u8 align(8) = undefined;
        var link = Link{ .value = 35 };
        Pool(Node).put(&storage, &link);
        return link.value;
    }
}.start, 42 };

pub const case_4324 = .{ struct {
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
        const Context = struct {
            value: usize,
            fn bump(self: *@This()) void {
                self.value += 7;
            }
        };
        var c: Context = .{ .value = 35 };
        run(Context.bump, .{&c});
        return c.value;
    }
}.start, 42 };

pub const case_4325 = .{ struct {
    const Mode = enum { low, high };
    const initial = 0;
    const Row = struct {
        mark: u8 = 3,
        words: [2]u16,
        width: ?usize = initial,
        mode: Mode = .high,
        fn bump(self: *@This()) void {
            self.words[1] = 11;
            self.mark += 1;
            self.width = 9;
            self.mode = .low;
        }
        fn score(self: *const @This()) usize {
            return self.width.? + self.words[1] + self.mark + @backingInt(self.mode);
        }
    };
    fn copy(r: Row) Row {
        return r;
    }
    pub fn start() usize {
        const a = Row{ .words = .{ 1, 7 } };
        var b = copy(a);
        b.bump();
        return a.score() + 2 * b.score();
    }
}.start, 59 };

pub const case_4326 = .{ struct {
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
    const k: [5]u8 = .{ 7, 8, 9, 10, 11 };
    const rows = [_]P{ row(&k), row(&j), row("abc\x1a"), row("abc\x00") };
}.start, 46 };

pub const case_4327 = .{ struct {
    inline fn put(comptime T: type, dst: *[@divExact(@typeInfo(T).int.bits, 8)]u8, x: T) void {
        dst.* = @bitCast(x);
    }
    fn write(bytes: []u8, bits: u128, at: usize) void {
        put(u128, bytes[at..][0..16], bits);
    }
    pub fn start() u8 {
        var a: [22]u8 = @splat(0x55);
        write(&a, 0xf102d334556677889abcdef0123456ab, 3);
        if (a[2] != 0x55 or a[19] != 0x55) return 1;
        if (a[3] != 0xab or a[10] != 0x9a or a[11] != 0x88) return 2;
        return a[18];
    }
}.start, 241 };

pub const case_4328 = .{ struct {
    const S = struct {
        items: ?[]const Child = null,
        const Child = union(enum) { n: u8, empty };
    };
    fn get(out: anytype) u8 {
        if (@TypeOf(out.*) != ?[]const S.Child) return 3;
        return if (out.* != null) 1 else 21;
    }
    fn read(out: anytype) u8 {
        return get(&@field(out, "items"));
    }
    fn typed(out: *S) u8 {
        return get(&@field(out, "items"));
    }
    pub fn start() u8 {
        var s: S = .{};
        return read(&s) + typed(&s);
    }
}.start, 42 };

pub const case_4329 = .{ struct {
    const Kind = enum(u32) {
        const Base = 41;
        const This = @This();
        first,
        middle = This.Base,
        last,
    };
    pub fn start() u8 {
        return @intCast(@backingInt(Kind.last));
    }
}.start, 42 };

pub const case_4330 = .{ struct {
    fn put(out: [][]u8, i: usize, x: []u8) void {
        out[i] = x;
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

pub const case_4331 = .{ struct {
    comptime {
        const a: anyerror!comptime_int = 7;
        const b: u16 = a catch unreachable;
        if (b != 7) @compileError("bad payload");
    }
    pub fn start() u8 {
        return 0;
    }
}.start, 0 };

pub const case_4332 = .{ struct {
    pub fn start() u8 {
        const x: f32 = @as(f16, blk: {
            if (false) {
                break :blk .{undefined};
            }
            break :blk 1.23;
        });
        return if (x == 1.23046875) 42 else 1;
    }
}.start, 42 };

pub const case_4333 = .{ struct {
    const U = union(enum) { name: struct { str: []const u8 }, none };
    fn initial() !U {
        return .none;
    }
    fn run(xs: []const u8) !u8 {
        var u = try initial();
        for (xs) |x| {
            if (x == 1) u = .{ .name = .{ .str = "*" } };
        }
        return if (u == .name) u.name.str[0] else 0;
    }
    pub fn start() u8 {
        if ((run("") catch return 1) != 0) return 2;
        return run("\x00\x01\x00") catch 3;
    }
}.start, 42 };

pub const case_4334 = .{ struct {
    const Box = struct {
        state: State,
        const State = struct {
            path: ?[]const u8 = null,
            fn create() State {
                return .{};
            }
            fn set(s: *State, text: []const u8) void {
                s.path = text;
            }
        };
    };
    pub fn main() u8 {
        const b = open() catch return 2;
        const path = b.state.path orelse return 3;
        return path[0];
    }
    fn open() !Box {
        var b = Box{ .state = .create() };
        b.state.set("K");
        var a = [_]u8{5};
        a[0] = 4;
        var copy = b.state;
        copy.set(&a);
        return b;
    }
}.main, 75 };

pub const case_4335 = .{ struct {
    const Mode = enum { other };
    fn Box(comptime T: type) type {
        return Make(T, null);
    }
    fn Make(comptime T: type, comptime mode: ?Mode) type {
        return struct {
            n: T,
            const choice = mode;
        };
    }
    fn put(b: *Box(u8), comptime n: u8) void {
        b.n = n;
    }
    pub fn start() u8 {
        var b: Box(u8) = .{ .n = 1 };
        put(&b, 42);
        return b.n;
    }
}.start, 42 };

pub const case_4336 = .{ struct {
    const R = struct { a: u8, b: u8 };
    fn pick(x: ?u8, y: ?u8) u8 {
        const v: R = c: {
            if (x) |n| {
                break :c .{ .a = n, .b = 2 };
            } else if (y) |n| {
                break :c .{ .a = 3, .b = n };
            } else {
                break :c .{ .a = 5, .b = 6 };
            }
        };
        return v.a + v.b;
    }
    pub fn start() u8 {
        return pick(10, 0) + pick(null, 16) + pick(null, null);
    }
}.start, 42 };

pub const case_4337 = .{ struct {
    const R = extern struct { a: u8, b: void = {}, c: u0 = 0, pad: [0]u32 = .{}, e: [12]void = @splat({}), f: u16 };
    pub fn start() usize {
        var r: R = .{ .a = 1, .f = 3 };
        if (@sizeOf(R) != 8 or @alignOf(R) != 4) return 1;
        if (@offsetOf(R, "b") != 1 or @offsetOf(R, "c") != 1) return 2;
        if (@offsetOf(R, "pad") != 4 or @offsetOf(R, "f") != 4) return 3;
        if (@intFromPtr(&r.e) - @intFromPtr(&r) != 4) return 4;
        return r.e.len;
    }
}.start, 12 };

pub const case_4338 = .{ struct {
    const Kind = enum { children, empty };
    const U = union(Kind) { children: Children, empty };
    const Children = struct { items: []const U };
    fn get() error{Failed}!U {
        return .empty;
    }
    pub fn start() u8 {
        const x = get() catch return 0;
        return if (x == .empty) 42 else 0;
    }
}.start, 42 };

pub const case_4339 = .{ struct {
    const View = struct { bytes: []u8, address: usize };
    const Ops = struct { release: *const fn (*anyopaque, []u8) void };
    const Pool = struct {
        ctx: *anyopaque,
        ops: *const Ops,
        inline fn free(self: Pool, buf: []u8) void {
            self.ops.release(self.ctx, buf);
        }
        fn destroy(self: Pool, ptr: anytype) void {
            const bytes: [*]u8 = @ptrCast(ptr);
            self.free(bytes[0..1]);
        }
    };
    fn lend(pool: Pool) u8 {
        var x: u8 = 40;
        pool.destroy(&x);
        return x;
    }
    pub fn start() u8 {
        var dst: View = undefined;
        return lend(.{ .ctx = &dst, .ops = &.{ .release = release } });
    }
    fn release(ctx: *anyopaque, buf: []u8) void {
        const dst: *View = @ptrCast(@alignCast(ctx));
        dst.address = @intFromPtr(buf.ptr);
    }
}.start, 40 };

pub const case_4340 = .{ struct {
    const hint: union(enum) { limited: u8, unlimited } = .{ .limited = 37 };
    const mode: @TypeOf(hint) = if (enabled) hint else .unlimited;
    fn read(n: u8) u8 {
        switch (mode) {
            .limited => |limit| return limit + n,
            .unlimited => return n,
        }
    }
    pub fn start() u8 {
        return read(5);
    }
    const enabled = true;
}.start, 42 };

pub const case_4341 = .{ struct {
    fn make() type {
        const c = 1;
        return struct {
            fn get() i32 {
                return c;
            }
        };
    }
    pub fn start() i32 {
        return make().get();
    }
}.start, 1 };

pub const case_4342 = .{ struct {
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
    }
    pub fn start() usize {
        const data = [_]u8{ 7, 38, 5 };
        const one: usize = 1;
        const h = Handle{ .ctx = null, .ptr = &one };
        run(read, .{ h, &data });
        return total;
    }
}.start, 42 };

pub const case_4343 = .{ struct {
    const Wide = extern struct { a: c_longlong, b: c_longdouble };
    const Explicit = extern struct { a: c_longlong align(8), b: c_longdouble };
    pub fn start() u8 {
        if (@alignOf(Wide) != 16 or @offsetOf(Wide, "b") != 16) return 1;
        if (@sizeOf(Wide) != 32) return 2;
        return @alignOf(Explicit);
    }
}.start, 16 };

pub const case_4344 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            closed: ?anyerror,
            fn pop(self: *@This(), empty: bool) !?T {
                if (empty) return if (self.closed) |err| err else null;
                return 42;
            }
        };
    }
    pub fn start() u8 {
        var q = Box(u8){ .closed = null };
        if ((q.pop(true) catch return 1) != null) return 2;
        const n = (q.pop(false) catch return 3).?;
        q.closed = error.Closed;
        _ = q.pop(true) catch |err| return if (err == error.Closed) n else 4;
        return 5;
    }
}.start, 42 };

pub const case_4345 = .{ struct {
    fn pick(n: u8) u8 {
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

pub const case_4346 = .{ struct {
    const Row = [2]u64;
    const initial = Row{ 7, 26 };
    fn total() u8 {
        comptime var row = initial;
        row[1] += 9;
        if (initial[1] != 26) return 0;
        return @intCast(row[1] + initial[0]);
    }
    pub fn start() u8 {
        return comptime total();
    }
}.start, 42 };

pub const case_4347 = .{ struct {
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
    fn read(a: []const u16, b: []const u8) u8 {
        return @as(u8, @intCast(a[1])) + b[0];
    }
    pub fn start() u8 {
        const a = [_]u16{ 7, 9 };
        return run(read, .{ &a, "!" });
    }
}.start, 42 };

pub const case_4348 = .{ struct {
    const Tag = enum { a, b };
    const Base = struct { tag: Tag };
    const A = struct { base: Base, n: u8 };
    const B = struct { n: u8, base: Base };
    const U = union(Tag) { a: *A, b: *B };
    fn unwrap(base: *Base) U {
        return switch (base.tag) {
            inline else => |tag| @unionInit(U, @tagName(tag), @alignCast(@fieldParentPtr("base", base))),
        };
    }
    fn read(first: *Base, last: *Base) u8 {
        var saved: *A = undefined;
        again: switch (unwrap(first)) {
            .a => |ptr| {
                saved = ptr;
                continue :again unwrap(last);
            },
            .b => break :again,
        }
        return saved.n;
    }
    pub fn start() u8 {
        var a = A{ .base = .{ .tag = .a }, .n = 17 };
        var b = B{ .base = .{ .tag = .b }, .n = 25 };
        if (read(&a.base, &b.base) != 17) unreachable;
        return unwrap(&a.base).a.n + unwrap(&b.base).b.n;
    }
}.start, 42 };

pub const case_4349 = .{ struct {
    fn Scalar(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .vector => |v| v.child,
            else => T,
        };
    }
    fn broadcast(comptime T: type, x: Scalar(T)) T {
        return switch (@typeInfo(T)) {
            .vector => @splat(x),
            else => x,
        };
    }
    fn probe(x: @Vector(2, i5), n: @Vector(2, u3)) u8 {
        const v = @shlExact(x, n);
        const result = v >> broadcast(@Vector(2, u3), 1);
        if (result[0] != -3 or result[1] != 6) return 1;
        return 42;
    }
    pub fn start() u8 {
        return probe(.{ -3, 3 }, .{ 1, 2 });
    }
}.start, 42 };

pub const case_4350 = .{ struct {
    fn check(value: u8) u8 {
        const msg = "unexpected " ++ @typeName(u8);
        if (value == 0) @compileError(msg);
        return value;
    }
    pub fn run() u8 {
        return comptime check(n);
    }
    const n = 37;
}.run, 37 };

pub const case_4351 = .{ struct {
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
}.dynamicOk, 400 };

pub const case_4352 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            const Hash = u64;
            const Entry = packed struct {
                const Bits = u7;
                key: Bits,
                used: u1,
                pub fn fingerprint(hash: Hash) Bits {
                    const shift = @typeInfo(Hash).int.bits - @typeInfo(Bits).int.bits;
                    return @truncate(hash >> shift);
                }
            };
            size: T = 0,
            fn read(self: @This(), hash: Hash) u8 {
                return self.size + Entry.fingerprint(hash);
            }
        };
    }
    pub fn start() u8 {
        const t: Table(u8) = .{};
        return t.read(0x5400000000000000);
    }
}.start, 42 };

pub const case_4353 = .{ struct {
    fn left(x: u8) !u8 {
        if (x == 0) return error.Left;
        return x;
    }
    fn right(x: u8) !u8 {
        if (x == 0) return error.Right;
        return x + 1;
    }
    fn check(flag: bool, x: u8) u8 {
        const code = (if (flag) left(x) else right(x)) catch |err| return if (err == error.Left) 3 else 4;
        return code;
    }
    pub fn start() u8 {
        if (check(true, 0) != 3 or check(false, 0) != 4) return 1;
        return check(true, 19) + check(false, 22);
    }
}.start, 42 };

pub const case_4354 = .{ struct {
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
    fn read(a: []const u8, b: []const u8) u8 {
        return a[1] + b[0];
    }
    pub fn start() u8 {
        return run(read, .{ "AB", "!" });
    }
}.start, 99 };

pub const case_4355 = .{ struct {
    const Entry = struct { n: u8 };
    const Other = struct { n: u8 };
    var entry: Entry = .{ .n = 97 };
    var other: Other = .{ .n = 11 };
    const Root = struct {
        const Nested = struct {
            const Choice = union { small: *Entry, large: u64 };
        };
        fn bump(value: Nested.Choice) void {
            const p = value.small;
            p.n += 2;
        }
    };
    pub fn start() u8 {
        var e: Entry = .{ .n = 23 };
        Root.bump(.{ .small = &e });
        return e.n;
    }
}.start, 25 };

pub const case_4356 = .{ struct {
    fn read(v: [:null]const ?u8) u8 {
        if (v.len != 2 or v[0] != 0 or v[2] != null) return 1;
        return v[1].?;
    }
    pub fn main() u8 {
        var n: u8 = 42;
        _ = &n;
        if (read(&[_:null]?u8{ 0, n }) != 42) return 2;
        return read(&.{ 0, n });
    }
}.main, 42 };

pub const case_4357 = .{ struct {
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
        const opt = view(&xs, 3) catch return 11;
        if (opt) |part| {
            if (part.len == 0) return 17;
            return xs[1] + part.len + part[1];
        }
        return 13;
    }
}.main, 54 };

pub const case_4358 = .{ struct {
    const full = struct {
        const Case = struct {
            inl: ?u32,
            ast: Comp,
            const Comp = struct { values: []const u32, arrow: u32, target: u32 };
        };
    };
    const T = struct {
        d: []const u32,
        fn one(t: T, n: u32, buf: *[1]u32) full.Case {
            buf[0] = t.d[n];
            return .{ .inl = null, .ast = .{ .values = buf, .arrow = n, .target = 1 } };
        }
        fn case(t: *const T, n: u32) ?full.Case {
            return switch (t.d[n]) {
                0 => null,
                1 => .{ .inl = 3, .ast = .{ .values = t.d, .arrow = n, .target = 2 } },
                else => .{ .inl = null, .ast = .{ .values = t.d[0..n], .arrow = n, .target = 5 } },
            };
        }
    };
    pub fn start() u8 {
        const t: T = .{ .d = &.{ 1, 7, 9 } };
        return @intCast(go(&t, &.{ 0, 1, 2 }) + 42 - 17 - 3 - 2 - 1 - 5 - 1 - 8 - 5 - 2);
    }
    fn go(t: *const T, cs: []const u32) u32 {
        const sc: full.Case = t.case(cs[0]).?;
        return sc.ast.target + sc.inl.? + 40 - 1 + hold(t);
    }
    fn hold(t: *const T) u32 {
        var o = t.case(2);
        const c: full.Case = o.?;
        o.?.ast.target = 90;
        return if (c.ast.target == 5) 0 else 7;
    }
}.start, 42 };

pub const case_4359 = .{ struct {
    const Value = union(enum) { some: i16, none };
    fn parse(n: u8) Value {
        if (n == 0) return .none;
        return .{ .some = -@as(i16, n) };
    }
    const Big = union(enum) { some: i64, none };
    fn parseBig(n: u8) Big {
        if (n == 0) return .none;
        return .{ .some = n };
    }
    inline fn pick(a: bool, n: u8) ?u8 {
        const v = blk: {
            if (a) {
                switch (parse(n)) {
                    .some => |x| break :blk x,
                    else => return null,
                }
            }
            switch (parseBig(n)) {
                .some => |x| break :blk x + 10,
                else => return null,
            }
        };
        return @intCast(@abs(v) + 1);
    }
    noinline fn run(a: bool, n: u8) u8 {
        return pick(a, n) orelse 1;
    }
    pub fn start() u8 {
        return run(true, 8) + run(false, 20) + run(true, 0) + run(false, 0);
    }
}.start, 42 };

pub const case_4360 = .{ struct {
    const Kind = enum(u3) { bytes = 2 };
    const Header = packed struct(u32) {
        kind: Kind,
        field: u29,
        inline fn bits(comptime self: Header) u32 {
            const result = comptime b: {
                var raw: u32 = @bitCast(self);
                var buf: [5]u8 = undefined;
                const len: u3 = for (0..5) |i| {
                    if (raw < 128) {
                        buf[i] = @intCast(raw);
                        break i + 1;
                    } else {
                        buf[i] = 128 | @as(u8, @intCast(raw & 127));
                    }
                    raw >>= 7;
                } else unreachable;
                break :b read(.{buf[0..len]});
            };
            return result;
        }
    };
    inline fn read(args: anytype) u32 {
        const bytes = args[0];
        return bytes.len * 1000 + @as(u32, bytes[0]) * 10 + bytes[1];
    }
    pub fn start() u32 {
        const h: Header = .{ .kind = .bytes, .field = 37 };
        return h.bits();
    }
}.start, 3702 };

pub const case_4361 = .{ struct {
    pub fn start() u8 {
        const A = struct {
            fn addr(f: anytype) *const @TypeOf(f) {
                return &f;
            }
            fn value() u8 {
                return 19;
            }
            const list = &[_]*const fn () u8{addr(value)};
        };
        const B = struct {
            fn value() u8 {
                return 23;
            }
        };
        if (A.list[0] != &A.value or A.list[0] == &B.value) return 0;
        return A.list[0]();
    }
}.start, 19 };

pub const case_4362 = .{ struct {
    fn kind(v: anytype) u8 {
        const T = @TypeOf(v);
        switch (@typeInfo(T)) {
            .pointer => |info| switch (info.size) {
                .one => return if (info.attrs.@"const") 1 else 2,
                .slice => return 3,
                else => return 4,
            },
            else => return 5,
        }
    }
    fn same(a: anytype, b: anytype) bool {
        return @TypeOf(a) == @TypeOf(b);
    }
    pub fn start() u8 {
        const slice: []const u8 = "az";
        var data: [2]u8 = .{ 1, 2 };
        const fixed: [2]u8 = .{ 3, 4 };
        if (!same("az", "bc") or same("az", "abc") or same("az", slice)) return 98;
        if (same("az", &fixed) or same(&fixed, &data)) return 99;
        if (@typeInfo(@TypeOf("az")).pointer.size != .one) return 100;
        return kind("az") * 100 + kind(&data) * 10 + kind(slice);
    }
}.start, 123 };

pub const case_4363 = .{ struct {
    const chosen = add;
    fn add(_: void, x: u8, y: u8) u8 {
        return x + y;
    }
    fn sub(_: void, x: u8, y: u8) u8 {
        return x - y;
    }
    fn apply(comptime T: type, ctx: anytype, comptime op: fn (@TypeOf(ctx), T, T) T, x: T, y: T) T {
        return op(ctx, x, y);
    }
    inline fn pass(comptime f: fn (void, u8, u8) u8, x: u8) u8 {
        return apply(u8, {}, f, x, 3);
    }
    pub fn start() u8 {
        return pass(add, 20) + pass(sub, 22) + pass(chosen, 8);
    }
}.start, 53 };

pub const case_4364 = .{ struct {
    const Item = struct { n: u8 };
    const Other = struct { n: u8 };
    fn apply(comptime f: fn (Item, u8) u8) u8 {
        return f(Item{ .n = 37 }, 5);
    }
    fn add(item: Item, x: u8) u8 {
        return item.n + x;
    }
    pub fn start() u8 {
        return apply(add);
    }
}.start, 42 };

pub const case_4365 = .{ struct {
    const Node = struct { key: u8, next: ?*Node };
    const List = struct { first: ?*Node };
    fn endsHere(list: List) bool {
        return list.first.?.next.?.next == null;
    }
    pub fn start() u8 {
        var tail = Node{ .key = 42, .next = null };
        var middle = Node{ .key = 23, .next = &tail };
        var head = Node{ .key = 7, .next = &middle };
        const list = List{ .first = &head };
        if (endsHere(list)) return 1;
        const key = list.first.?.next.?.next.?.key;
        middle.next = null;
        if (!endsHere(list)) return 2;
        return key;
    }
}.start, 42 };

pub const case_4366 = .{ struct {
    fn check(P: type) u8 {
        const T = @typeInfo(@typeInfo(P).optional.child).pointer.child;
        const info = @typeInfo(T).@"struct";
        const F = info.field_types[0];
        if (F != info.field_types[1]) return 1;
        if (F == info.field_types[2]) return 2;
        if (F == info.field_types[3]) return 3;
        if (info.field_attrs[0].defaultValue(info.field_types[1])) |_| return 4;
        if (info.field_attrs[3].defaultValue(info.field_types[3])) |_| return 5;
        return 42;
    }
    pub fn start() u8 {
        const A = struct { n: u8 };
        const B = struct { n: u8 };
        const Box = struct { a: *const ?*const A, b: *const ?*const A, c: *const ?*const B, d: *const ?*const []const u8 };
        return check(?*Box);
    }
}.start, 42 };

pub const case_4367 = .{ struct {
    const Choice = union(enum) {
        other: void,
        n: u8,
        T: type,
        fn get(comptime self: Choice) u8 {
            switch (comptime self) {
                .n => |n| return n,
                else => return 0,
            }
        }
    };
    const Row = struct {
        choice: Choice,
        fn answer(comptime self: Row) u8 {
            return self.choice.get();
        }
    };
    fn make(comptime choice: Choice) Row {
        return Row{ .choice = choice };
    }
    const Table = struct {
        const rows = .{ .x = make(.{ .n = 42 }) };
    };
    fn read(comptime T: type, comptime name: []const u8) u8 {
        const row: Row = @field(T.rows, name);
        return row.answer();
    }
    pub fn start() u8 {
        return read(Table, "x");
    }
}.start, 42 };

pub const case_4368 = .{ struct {
    pub fn start() usize {
        var score: usize = 0;
        outer: inline for (0..3) |i| {
            inner: inline for (0..2) |j| {
                if (i == j + 1) break :inner;
            } else {
                continue :outer;
            }
            score = score * 10 + i + 1;
        }
        return score;
    }
}.start, 23 };

pub const case_4369 = .{ struct {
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
                return self.n + 53;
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
}.start, 25090 };

pub const case_4370 = .{ struct {
    const end = 17;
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
}.main, 17 };

pub const case_4371 = .{ struct {
    const View = struct { n: u8, bytes: [:0]const u8 };
    fn read(n: u8) u8 {
        var v = View{ .n = n, .bytes = undefined };
        v.bytes = "!";
        return v.n + v.bytes[0] + v.bytes[v.bytes.len];
    }
    pub fn start() u8 {
        return read(9);
    }
}.start, 42 };

pub const case_4372 = .{ struct {
    const S = struct { guard: u8, n: u8 };
    fn put(p: *u8) void {
        p.* = 7;
    }
    fn read(p: *const u8) u8 {
        return p.*;
    }
    const Box = struct { s: S };
    fn pass(p: *u8) ?*u8 {
        return p;
    }
    fn view(b: *Box) ?*u8 {
        return pass(&b.s.n);
    }
    pub fn start() u8 {
        var b = Box{ .s = .{ .guard = 11, .n = 3 } };
        view(&b).?.* = 19;
        return b.s.n;
    }
}.start, 19 };

pub const case_4373 = .{ struct {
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
}.start, 196 };

pub const case_4374 = .{ struct {
    const Values = struct {
        inline fn first(comptime T: type) T {
            return 1.25;
        }
    };
    const table = [_]f64{ Values.first(f64), 18446744073709551616, last() };
    fn read(x: f32) f32 {
        if (x < table.len) return @floatCast(table[@as(u8, @intFromFloat(x))]);
        return 0;
    }
    pub fn start() u8 {
        if (read(0) != 1.25 or read(1) != 0x1p64 or read(3) != 0) return 0;
        return @intFromFloat(read(2));
    }
    fn last() f64 {
        return 42;
    }
}.start, 42 };

pub const case_4375 = .{ struct {
    pub fn start() u8 {
        const p: [*]const bool = &[_]bool{true};
        return @intFromBool(p[0]);
    }
}.start, 1 };

pub const case_4376 = .{ struct {
    const V = @This();
    n: ?u8,
    inline fn read(comptime a: anytype) u8 {
        return (a[0][1].n orelse 0) + (a[1][1].n orelse 2);
    }
    const answer = blk: {
        break :blk read([_]struct { []const u8, V }{ .{ "xy", .{ .n = 40 } }, .{ "x", .{ .n = null } } });
    };
    pub fn start() u8 {
        return answer;
    }
}.start, 42 };

pub const case_4377 = .{ struct {
    fn first() !noreturn {
        return error.Zed;
    }
    fn second() !noreturn {
        return error.Alpha;
    }
    fn stop() noreturn {
        unreachable;
    }
    fn pick(n: u8) u8 {
        _ = switch (n) {
            0 => first(),
            1 => second(),
            else => stop(),
        } catch |err| return if (err == error.Zed) 12 else 30;
    }
    pub fn start() u8 {
        if (pick(0) != 12) return 0;
        return 12 + pick(1);
    }
}.start, 42 };

pub const case_4378 = .{ struct {
    fn Buffer(comptime n: usize) type {
        return struct {
            const Self = @This();
            items: [n]usize,
            used: usize,
            fn view(self: *const Self) []const Item {
                return self.items[0..self.used];
            }
        };
    }
    pub fn start() usize {
        const b: Buffer(3) = .{ .items = .{ 11, 40, 9 }, .used = 2 };
        const items = b.view();
        return items[1] + items.len;
    }
    const Item = usize;
}.start, 42 };

pub const case_4379 = .{ struct {
    const R = struct { n: u8 };
    fn pick(x: ?u8, a: *const R, b: *const R) error{Bad}!u8 {
        const ptr = blk: {
            const v = x orelse break :blk a;
            const y = v + 1;
            if (y == 3) {
                try check(y);
                break :blk a;
            }
            try check(y);
            break :blk b;
        };
        return ptr.n;
    }
    fn check(y: u8) error{Bad}!void {
        if (y == 4) return error.Bad;
    }
    pub fn start() u8 {
        const a = R{ .n = 3 };
        const b = R{ .n = 31 };
        return (pick(null, &a, &b) catch 0) + (pick(2, &a, &b) catch 0) +
            (pick(3, &a, &b) catch 5) + (pick(1, &a, &b) catch 0);
    }
}.start, 42 };

pub const case_4380 = .{ struct {
    const T = extern struct { pad: u32 = 9, size: u32, elements: [*c][*c]T = null };
    var self: T = .{ .size = 40, .elements = &link };
    var link: [*c]T = &self;
    pub fn start() u8 {
        const cells = self.elements;
        _ = &cells;
        cells.*.*.size += 1;
        cells.*.*.size = cells.*.*.size + 2;
        return @intCast(if (self.pad == 9) self.size else 1);
    }
}.start, 43 };

pub const case_4381 = .{ struct {
    fn store(comptime T: type, ctx: *anyopaque, value: T) void {
        const p: *T = @ptrCast(@alignCast(ctx));
        p.* = value;
    }
    pub fn start() u8 {
        var n: u8 = 1;
        store(u8, &n, 42);
        return n;
    }
}.start, 42 };

pub const case_4382 = .{ struct {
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
        return "A*";
    }
}.start, 42 };

pub const case_4383 = .{ struct {
    const U = union(enum) { x: u8, y: u8 };
    fn Key(comptime u: U) type {
        return struct {
            fn get() u8 {
                return u.x;
            }
        };
    }
    pub fn start() u8 {
        const A = Key(U{ .x = 17 });
        if (A != Key(.{ .x = 17 })) return 1;
        if (A == Key(.{ .y = 17 })) return 2;
        if (A == Key(.{ .x = 18 })) return 3;
        const S = struct {
            const E = extern union { x: u8, y: u8 };
            fn read(comptime e: E) u8 {
                return e.x;
            }
        };
        const e = S.E{ .x = 25 };
        return A.get() + S.read(e);
    }
}.start, 42 };

pub const case_4384 = .{ struct {
    const Item = struct { n: u8 };
    const State = struct {
        item: switch (@import("builtin").os.tag) {
            .wasi => void,
            else => ?Item,
        },
        x: u8,
    };
    fn init() State {
        return .{ .item = switch (@import("builtin").os.tag) {
            .wasi => unreachable,
            else => null,
        }, .x = 42 };
    }
    pub fn start() u8 {
        const state = init();
        return if (state.item == null) state.x else 1;
    }
}.start, 42 };

pub const case_4385 = .{ struct {
    fn read(xs: anytype) u8 {
        if (@FieldType(@TypeOf(xs), "1") != [*c]u8 or @FieldType(@TypeOf(xs), "2") != ?*u8) return 1;
        if (xs[0] != xs[2].? or xs[1] != null or xs[3] != null) return 0;
        return xs[0].*;
    }
    fn pass(xs: anytype) u8 {
        return read(xs);
    }
    fn check(p: *u8, c: [*c]u8, q: ?*u8, absent: ?*u8) u8 {
        const xs = .{ p, c, q, absent };
        return pass(xs);
    }
    pub fn start() u8 {
        var n: u8 = 42;
        return check(&n, null, &n, null);
    }
}.start, 42 };

pub const case_4386 = .{
    struct {
        noinline fn rank(comptime T: type, comptime a: T, comptime b: T) u8 {
            if (a < b) return 1;
            return if (a == b) 2 else 3;
        }
        noinline fn forward(comptime n: comptime_int) u8 {
            return rank(i257, n, 1 << 192);
        }
        pub fn start() u8 {
            return forward(1 << 192) * 10 + forward(0x1000000000000000000000000000000000000000000000000) +
                forward(-1 << 192) + forward(1 << 193) + rank(i257, -1 << 256, 0);
        }
        // rejected -0x10000000000000000000000000000000000000000000000000000000000000001
    }.start,
    27,
};

pub const case_4387 = .{ struct {
    const items = make: {
        var a: [7]u16 = undefined;
        for (&a, 0..) |*x, i| {
            if (i != 3) x.* = @intCast(i * i * 301 + 17);
        }
        defer a[5] = 0;
        break :make a;
    };
    pub fn main() u16 {
        return items[5];
    }
}.main, 7542 };

pub const case_4388 = .{ struct {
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
    pub const initial: Self = .{
        .n = 42,
    };
}.start, 42 };

pub const case_4389 = .{ struct {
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
        return probe(0, 0);
    }
}.start, 119 };

pub const case_4390 = .{ struct {
    const Op = struct {
        const Storage = union { free: Node, wide: u64 };
    };
    const Other = union { free: Node, wide: u64 };
    const Node = struct { prev: usize, next: usize };
    fn fill(items: []Op.Storage) void {
        for (items, 0..) |*item, i| item.* = .{ .free = .{ .prev = i, .next = i + 40 } };
        items[items.len - 1].free.prev = 2;
    }
    pub fn start() usize {
        var items: [2]Op.Storage = undefined;
        fill(&items);
        return items[0].free.next + items[1].free.prev;
    }
}.start, 42 };

pub const case_4391 = .{ struct {
    var seen: u8 = 0;
    fn note(err: error{Bad}) void {
        if (err == error.Bad) seen += 3;
    }
    fn get(b: u8) error{Bad}![]const u8 {
        if (b == 1) return error.Bad;
        return "%";
    }
    fn read(b: u8) u8 {
        const result: ?[]const u8 = dir: {
            if (b == 2) break :dir null;
            const n = b + 0;
            break :dir get(n) catch |err| {
                note(err);
                break :dir null;
            };
        };
        const text = result orelse return 1;
        return text[0];
    }
    pub fn start() u8 {
        return read(0) + read(1) + read(2) + seen;
    }
}.start, 42 };

pub const case_4392 = .{ struct {
    const Options = struct { Schema: type };
    const Rows = struct {
        pub const width = 3;
    };
    fn Grid(comptime n: usize) type {
        return struct {
            pub const width = n;
        };
    }
    const Wide = Grid(5);
    fn Page(comptime opts: Options) type {
        return struct {
            pub fn read() !struct { bytes: [opts.Schema.width]u8 } {
                return .{ .bytes = @splat(9) };
            }
        };
    }
    const A = Page(.{ .Schema = Rows });
    const B = Page(.{ .Schema = Wide });
    pub fn start() usize {
        const a = A.read() catch unreachable;
        const b = B.read() catch unreachable;
        return a.bytes.len * 10 + b.bytes.len;
    }
}.start, 35 };

pub const case_4393 = .{ struct {
    noinline fn pick(x: u8, log: *u32) ?u8 {
        defer mark(log, 4);
        var value: u8 = 3;
        if (x < 5) {
            defer mark(log, 1);
            if (x == 2) return 0;
            value = x + 10;
        } else {
            defer mark(log, 2);
            const n = maybe(x) catch return null;
            if (n > 8) return 80;
            value = n + 20;
        }
        mark(log, 3);
        return value;
    }
    fn maybe(x: u8) error{Bad}!u8 {
        if (x == 6) return error.Bad;
        return x + 1;
    }
    fn mark(log: *u32, n: u32) void {
        log.* = log.* * 10 + n;
    }
    fn run(x: u8) u32 {
        var log: u32 = 0;
        const y = pick(x, &log) orelse 99;
        return log * 100 + y;
    }
    pub fn start() u8 {
        if (run(1) != 13411 or run(2) != 1400) return 1;
        if (run(5) != 23426 or run(6) != 2499 or run(8) != 2480) return 2;
        return 42;
    }
}.start, 42 };

pub const case_4394 = .{ struct {
    const Rule = union(enum) { pair: struct { a: u8, b: u8 }, bytes: []const u8 };
    const Box = struct { rule: Rule };
    const Input = struct { text: []const u8 };
    fn make(src: *const Input) Box {
        return .{ .rule = .{ .bytes = src.text } };
    }
    fn send() Box {
        const src = Input{ .text = "abc" };
        return make(&src);
    }
    pub fn run() u8 {
        return switch (send().rule) {
            .pair => 0,
            .bytes => |b| b[1],
        };
    }
}.run, 98 };

pub const case_4395 = .{ struct {
    const Slot = packed struct {
        n: u16,
        const first: Slot = .{ .n = 2 };
        const last: Slot = .{ .n = 40 };
    };
    const Format = struct { slots: [2]Slot };
    pub fn start() u8 {
        const f: Format = .{ .slots = .{ .first, .last } };
        if (f.slots[0].n != 2) return 1;
        var sum: u16 = 0;
        for (f.slots) |slot| sum += slot.n;
        return @intCast(sum);
    }
}.start, 42 };

pub const case_4396 = .{ struct {
    const Api = struct {
        const Result = union(enum) { count: u8, none };
    };
    fn read(n: u8) error{Bad}!?Api.Result {
        if (n == 0) return null;
        if (n == 1) return error.Bad;
        return .{ .count = n };
    }
    pub fn start() u8 {
        const empty = read(0) catch return 1;
        if (empty != null) return 2;
        if (read(1)) |_| return 3 else |_| {}
        const value = read(42) catch return 4;
        if (value) |v| return switch (v) {
            .count => |n| n,
            .none => 6,
        };
        return 5;
    }
}.start, 42 };

pub const case_4397 = .{ struct {
    const Row = struct { count: u32 };
    fn update(args: anytype) void {
        args[0][1].count += @intCast(args[0].len);
    }
    fn use(rows: []Row) void {
        update(.{rows});
    }
    pub fn start() u32 {
        var rows = [_]Row{ .{ .count = 1 }, .{ .count = 40 } };
        use(&rows);
        return rows[1].count;
    }
}.start, 42 };

pub const case_4398 = .{ struct {
    const Doc = struct { on: ?bool = null, tag: []const u8 = "q" };
    const Info = struct { name: []const u8, doc: ?Doc = null, all: ?[]const []const u8 = null };
    const P = struct { id: ?i32 = null, info: ?Info = null };
    fn doc(n: u32) ?Doc {
        return if (n > 2) .{ .on = true, .tag = "xy" } else null;
    }
    fn load(n: u32) error{Bad}!?Info {
        if (n == 9) return error.Bad;
        if (n == 0) return null;
        return .{ .name = "abcdef"[0..n], .doc = doc(n) };
    }
    fn fill(p: *P, n: u32) !void {
        p.id = 3;
        p.info = try load(n);
    }
    fn read(n: u32) !P {
        var p: P = undefined;
        p.id = 3;
        p.info = try load(n);
        return p;
    }
    fn sum(p: P) u32 {
        const info = p.info orelse return 500;
        return @as(u32, @intCast(p.id.?)) + @as(u32, @intCast(info.name.len)) * 10 + (if (info.doc) |v| @as(u32, @intCast(v.tag.len)) * 100 + @intFromBool(v.on.?) else 0);
    }
    fn both(n: u32) !u32 {
        var p: P = undefined;
        try fill(&p, n);
        const q = try read(n);
        if (sum(p) != sum(q)) return 77;
        return sum(p);
    }
    pub fn start() u32 {
        if ((both(3) catch 0) != 234 or (both(9) catch 7) != 7) return 0;
        return 42;
    }
}.start, 42 };

pub const case_4399 = .{ struct {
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
}.returnedFirst, 5 };

pub const case_4400 = .{ struct {
    fn f(n: u7) u64 {
        const x = @as(u65, 3) << n;
        return @truncate(x >> 64);
    }
    pub fn start() u64 {
        return f(64);
    }
}.start, 1 };

pub const case_4401 = .{ struct {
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
}.select_argument, 2 };

pub const case_4402 = .{ struct {
    fn pick(addr: ?usize, comptime fallback: u8, flag: ?bool) u8 {
        const n = addr orelse return fallback;
        if (flag orelse return 5) return 6;
        return if (n == 0x8000000000000001) 37 else 7;
    }
    pub fn start() u8 {
        if (pick(null, 9, true) != 9) return 1;
        if (pick(0, 9, true) != 6) return 2;
        return pick(0, 9, null) + pick(0x8000000000000001, 9, false);
    }
}.start, 42 };

pub const case_4403 = .{ struct {
    fn Row(comptime T: type) type {
        return @Struct(.auto, null, &.{"x"}, &.{T}, &@splat(.{}));
    }
    const R = Row(u8);
    pub fn start() usize {
        return @sizeOf(R);
    }
}.start, 1 };

pub const case_4404 = .{ struct {
    fn Cell(comptime T: type) type {
        return extern struct {
            raw: T,
            const Self = @This();
            fn init(v: T) Self {
                return .{ .raw = v };
            }
            inline fn change(self: *Self, v: T) T {
                return @atomicRmw(T, &self.raw, .Xchg, v, .seq_cst);
            }
            inline fn read(self: *const Self) T {
                return @atomicLoad(T, &self.raw, .acquire);
            }
        };
    }
    pub fn start() u8 {
        var c = Cell(f32).init(-2.5);
        if (c.change(4.5) != -2.5 or c.read() != 4.5) return 2;
        return 42;
    }
}.start, 42 };

pub const case_4405 = .{ struct {
    fn Row(comptime bits: u16) type {
        const Item = @Int(.unsigned, bits);
        const Cells = [3]Item;
        return struct { cells: Cells = @splat(32) };
    }
    pub fn start() usize {
        const R = Row(16);
        const a: R = .{};
        const b: R = .{ .cells = @splat(7) };
        return @as(usize, a.cells[2]) + b.cells[0] + @sizeOf(R);
    }
}.start, 45 };

pub const case_4406 = .{ struct {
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
        saved = @intFromPtr(n);
        return n.*;
    }
}.start, 42 };

pub const case_4407 = .{ struct {
    const Handle = struct { ptr: ?*anyopaque };
    const Result = struct { bytes: []const u8, count: u8 };
    pub fn start() u8 {
        const r = wrap(.{ .ptr = null }) catch return 1;
        return r.bytes[1] + r.count;
    }
    fn wrap(h: Handle) error{Busy}!Result {
        var buf = [_]u8{ 7, 19 };
        return try init(h, &buf);
    }
    inline fn init(h: Handle, buf: []u8) error{Busy}!Result {
        if (h.ptr != null) return error.Busy;
        return .{ .bytes = view(buf), .count = buf[0] };
    }
    fn view(buf: []u8) []const u8 {
        _ = buf;
        return "AB";
    }
}.start, 73 };

pub const case_4408 = .{ struct {
    const U = union(enum) { text: [:0]const u8, number: u64 };
    fn read(u: *const U) error{Missing}![:0]const u8 {
        switch (u.*) {
            .text => |bytes| return bytes,
            else => return error.Missing,
        }
    }
    const Raw = struct { bytes: []const u8, tag: usize };
    pub fn start() usize {
        var data = Raw{ .bytes = "*X", .tag = 0 };
        const bytes = read(@ptrCast(&data)) catch return 0;
        return bytes[0] + bytes.len;
    }
}.start, 44 };

pub const case_4409 = .{ struct {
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
    fn read(x: u8) !u8 {
        if (x == 0) unreachable;
        return 9;
    }
}.main, 32 };

pub const case_4410 = .{ struct {
    fn check(fail: bool) error{Full}!void {
        if (fail) return error.Full;
    }
    fn edit(rows: [][]const u8, fail: bool) error{Full}!void {
        var i: usize = 0;
        {
            const saved = rows[i];
            defer rows[i] = saved;
            defer rows[3] = rows[0];
            rows[i] = saved[1..];
            i += 1;
            try check(fail);
            i += 1;
        }
        if (rows[2].len != 3) unreachable;
    }
    fn probe(fail: bool) u8 {
        var rows = [_][]const u8{ "abc", "x", "yz", "q" };
        const failed = if (edit(&rows, fail)) |_| false else |_| true;
        if (failed != fail or rows[3].len != 2 or rows[3][0] != 'b') return 0;
        if (rows[0].len != 2 or rows[0][0] != 'b') return 0;
        if (fail) return if (rows[1].len == 3 and rows[1][0] == 'a' and rows[2][0] == 'y') 20 else 0;
        if (rows[2][0] != 'a' or rows[1][0] != 'x') return 0;
        return 22;
    }
    pub fn start() u8 {
        return probe(false) + probe(true);
    }
}.start, 42 };

pub const case_4411 = .{ struct {
    fn fill(comptime T: type, value: T) @Vector(4, T) {
        return @splat(value);
    }
    const values = fill(u16, 21);
    pub fn start() u16 {
        const sum = values + values;
        return sum[2];
    }
}.start, 42 };

pub const case_4412 = .{ struct {
    const Kind = enum { one, two, other };
    fn check(n: u8, items: []const u8) u8 {
        const k: Kind = switch (n) {
            1 => .one,
            2 => for (items) |item| {
                if (item == 7) break .other;
            } else .two,
            else => .other,
        };
        return switch (k) {
            .one => 1,
            .two => 2,
            .other => 3,
        };
    }
    pub fn start() u8 {
        return check(1, "\x07") * 100 + check(2, "a") * 10 + check(2, "a\x07");
    }
}.start, 123 };

pub const case_4413 = .{ struct {
    fn run(bytes: []const u8) u32 {
        var n: u32 = 0;
        for (bytes) |c| {
            var local: u32 = c;
            n += local;
            local = undefined;
            local = 4;
            n += local;
        }
        return n;
    }
    pub fn start() u32 {
        return run("12");
    }
}.start, 107 };

pub const case_4414 = .{ struct {
    const R = struct { k: u64, x: u8 align(64), y: u16 align(2) };
    pub fn start() u8 {
        var r: R = undefined;
        r.x = 100;
        if (@sizeOf(R) != 64 or @offsetOf(R, "k") != 8 or @offsetOf(R, "y") != 16) return 1;
        if (@TypeOf(&r.x) != *align(64) u8 or @intFromPtr(&r.x) % 64 != 0) return 2;
        if (@TypeOf(&r.y) == *align(2) u16) return 42;
        return r.x;
    }
}.start, 42 };

pub const case_4415 = .{ struct {
    const data = [_]u8{ 91, 13, 37, 82, 99 };
    const Reader = struct {
        buffer: []u8,
        end: usize,
        fn fixed(input: []const u8) Reader {
            return .{ .buffer = @constCast(input), .end = input.len };
        }
    };
    var reader: Reader = .fixed(data[1..5]);
    pub fn start() usize {
        const bytes = reader.buffer;
        if (bytes.len != reader.end) return 0;
        if (bytes.len == 0) return @intFromBool(@intFromPtr(bytes.ptr) == 0xaaaa_aaaa_aaaa_aaaa);
        if (@intFromPtr(bytes.ptr) != @intFromPtr(&data[1])) return 2;
        return bytes.len * 100 + bytes[0] + bytes[bytes.len - 1];
    }
}.start, 512 };

pub const case_4416 = .{ struct {
    const T = extern struct { size: usize, next: [*c]T = null };
    const U = extern struct { size: usize };
    var a: T = .{ .size = 20 };
    var b: T = .{ .size = 19, .next = &a };
    const fixed: T = .{ .size = 1 };
    var other: U = .{ .size = 1 };
    var p: ?*T = &a;
    fn load(x: ?*T) usize {
        return x.?.size;
    }
    pub fn start() u8 {
        p.?.size += 1;
        const l = p;
        l.?.size += 1;
        if (p.?.next != null) return @intCast(load(p));
        p = &b;
        return @intCast(p.?.size + p.?.next.*.size + 2);
    }
}.start, 43 };

pub const case_4417 = .{ struct {
    fn first(comptime o: struct { text: ?[]const u8 = null }, fallback: u8) u8 {
        if (o.text) |text| return text[0];
        return fallback;
    }
    pub fn start() u8 {
        return first(.{}, 2) + first(.{ .text = "A" }, 0) + first(.{ .text = "B" }, 0);
    }
}.start, 133 };

pub const case_4418 = .{ struct {
    const E = enum { signed, unsigned, zig_backend };
    pub fn start() u8 {
        const tag = .signed;
        if (.signed != @typeInfo(i8).int.signedness) return 1;
        if (@typeInfo(u8).int.signedness != .unsigned) return 2;
        if (@import("builtin").zig_backend != .stage2_x86_64) return 3;
        if (E.zig_backend != .zig_backend or tag != E.signed) return 4;
        if (.two != .two or .hi == .ok) return 5;
        return 42;
    }
}.start, 42 };

pub const case_4419 = .{ struct {
    const Node = struct {
        const Index = enum(u32) { a = 9, b = 42, _ };
    };
    fn view(comptime n: usize, buffer: *[n]Node.Index) []Node.Index {
        return buffer[0..];
    }
    fn read(comptime n: usize, buffer: [n]Node.Index) u32 {
        return @backingInt(buffer[1]);
    }
    pub fn start() u32 {
        var buf: [2]Node.Index = undefined;
        buf[0] = .a;
        buf[1] = .a;
        const idx = view(2, &buf);
        idx[1] = .b;
        return read(2, buf);
    }
}.start, 42 };

pub const case_4420 = .{ struct {
    const Node = struct {
        const Index = u16;
        const Data = union { index: Index, byte: u8 };
    };
    pub fn start() usize {
        return @sizeOf(Node.Data);
    }
}.start, 4 };

pub const case_4421 = .{ struct {
    const Cell = extern union { word: u32, bytes: [12]u8 };
    fn fill(end: usize) u8 {
        var cells: [4]Cell = undefined;
        const view = (&cells)[1..end];
        const values = [_]u32{ 23, 19 };
        for (view, values) |*cell, value| cell.word = value;
        return @intCast(cells[1].word + cells[2].word);
    }
    pub fn start() u8 {
        return fill(3);
    }
}.start, 42 };

pub const case_4422 = .{ struct {
    var slot: ?[*]align(boundary) u8 = null;
    pub fn start() usize {
        const old = @atomicLoad(@TypeOf(slot), &slot, .unordered);
        const next: [*]align(16) u8 = @ptrFromInt(48);
        _ = @cmpxchgStrong(@TypeOf(slot), &slot, old, next, .monotonic, .monotonic);
        return @intFromPtr(@atomicLoad(@TypeOf(slot), &slot, .unordered));
    }
    const boundary = 16;
}.start, 48 };

pub const case_4423 = .{ struct {
    const Row = struct { T: type, n: bool };
    fn make(comptime T: type, comptime opts: struct { x: ?T = null }) Row {
        const ptr: ?*const anyopaque = if (opts.x) |v| @ptrCast(@alignCast(&v)) else null;
        return .{ .T = T, .n = ptr != null };
    }
    pub fn start() u8 {
        return if (make(bool, .{ .x = false }).n) 42 else 1;
    }
}.start, 42 };

pub const case_4424 = .{ struct {
    fn Slot(comptime T: type) type {
        return struct { n: T };
    }
    fn View(comptime T: type, comptime slots: []const Slot(T)) type {
        return struct {
            fn count() usize {
                return slots.len;
            }
        };
    }
    pub fn start() usize {
        return View(u32, &[_]Slot(u32){}).count();
    }
}.start, 0 };

pub const case_4425 = .{ struct {
    inline fn scan(text: []const u8, end: *usize) error{Bad}!void {
        for (text, 0..) |c, i| {
            errdefer end.* = i;
            switch (c) {
                '!' => return error.Bad,
                '.' => break,
                else => {},
            }
        } else {
            defer end.* = text.len;
            if (end.* == 2) return error.Bad;
        }
    }
    pub fn start() usize {
        var end: usize = 99;
        scan("ok.", &end) catch return 0;
        if (end != 99) return 1;
        scan("ok", &end) catch return 4;
        if (end != 2) return 5;
        if (scan("some", &end)) |_| return 7 else |_| {}
        if (end != 4) return 6;
        scan("abc!d", &end) catch return end;
        return 2;
    }
}.start, 3 };

pub const case_4426 = .{ struct {
    fn left(n: u8) anyerror!void {
        if (n == 0) return error.Zebra;
        try right(n - 1);
    }
    fn right(n: u8) !void {
        if (n == 0) return error.Alpha;
        try left(n - 1);
    }
    fn read(n: u8) u8 {
        left(n) catch |err| return if (err == error.Zebra) 4 else if (err == error.Alpha) 2 else 3;
        return 1;
    }
    pub fn start() u8 {
        return 10 * read(2) + read(3);
    }
}.start, 42 };

pub const case_4427 = .{ struct {
    const T = union(enum) { x: u8, y: void };
    fn get(v: u8) ?struct { token: T, deferred: ?T = null } {
        if (v == 0) return null;
        return .{ .token = .{ .y = {} }, .deferred = .{ .x = v } };
    }
    const State = struct {
        item: ?T = null,
        fn put(self: *State, x: u8) void {
            const r = get(x) orelse return;
            if (r.deferred) |t| {
                self.item = t;
            }
        }
    };
    pub fn start() u8 {
        var s = State{};
        s.put(42);
        return s.item.?.x;
    }
}.start, 42 };

pub const case_4428 = .{ struct {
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
    const first = Pair.init(0);
    const second: Pair = make(first.get());
    pub fn start() u8 {
        return second.get() + first.get();
    }
}.start, 4 };

pub const case_4429 = .{ struct {
    const U = union(enum) { text: []const u8, other };
    const R = struct { data: U };
    fn replace(p: *const R, text: []const u8) u8 {
        var r = p.*;
        r.data.text = text;
        return r.data.text[0];
    }
    pub fn start() u8 {
        const r: R = .{ .data = .{ .text = "!" } };
        return replace(&r, "*");
    }
}.start, 42 };

pub const case_4430 = .{ struct {
    const R = extern struct {
        x: [31]Word,
        sp: Word,
        const Word = Register;
        const Register = u64;
    };
    pub fn start() usize {
        return @offsetOf(R, "sp");
    }
}.start, 248 };

pub const case_4431 = .{ struct {
    fn Box(comptime T: type) type {
        return Storage(T, u8);
    }
    fn Storage(comptime T: type, comptime N: type) type {
        return struct {
            n: N,
            pub const Element = T;
            fn add(self: *@This(), inc: N) void {
                self.n += inc;
            }
            fn read(self: *const @This()) N {
                return self.n;
            }
        };
    }
    const Byte = Box(Value);
    const Value = union(enum) { item: Byte, empty };
    pub fn start() u8 {
        const v = Value{ .item = .{ .n = 42 } };
        return read(&v);
    }
    fn read(v: *const Value) u8 {
        switch (v.*) {
            .empty => return 0,
            .item => |item| return item.read(),
        }
    }
}.start, 42 };

pub const case_4432 = .{ struct {
    fn read() bool {
        return false;
    }
    pub fn start() u8 {
        while (read()) {}
        return 42;
    }
}.start, 42 };

pub const case_4433 = .{ struct {
    const Kind = enum(u8) { first = 3, last = 45 };
    const Inner = union(enum) { empty, kind: Kind };
    const Choice = union(enum) { empty, nested: Inner, T: type };
    const Row = struct { choice: Choice };
    fn make(comptime c: Choice) Row {
        return Row{ .choice = c };
    }
    const Table = struct {
        pub const rows = .{ .x = make(.{ .nested = .{ .kind = .last } }) };
    };
    fn tag(comptime v: Inner, n: u8) u8 {
        switch (comptime v) {
            .kind => |k| return @backingInt(k) - n,
            else => return 1,
        }
    }
    fn read(comptime T: type, comptime name: []const u8, n: u8) u8 {
        const row: Row = @field(T.rows, name);
        switch (comptime row.choice) {
            .nested => |inner| return tag(inner, n),
            else => return 0,
        }
    }
    pub fn start() u8 {
        return read(Table, "x", 3);
    }
}.start, 42 };

pub const case_4434 = .{ struct {
    const Row = struct { bytes: []const u8 };
    fn select(n: u8) []const u8 {
        const data = [_]u8{n};
        const source = Row{ .bytes = &data };
        const row: Row = switch (n) {
            0 => source,
            else => .{ .bytes = "*" },
        };
        return if (row.bytes[0] == 0) "*" else "!";
    }
    pub fn start() u8 {
        return select(0)[0];
    }
}.start, 42 };

pub const case_4435 = .{ struct {
    const Reader = struct {
        pub const Failure = error{Closed};
        fn read(ok: bool) Failure!u8 {
            return if (ok) 39 else error.Closed;
        }
    };
    const Outer = struct {
        const Failure = error{Other};
        fn get(ok: bool) Reader.Failure!u8 {
            return 1 + try Reader.read(ok);
        }
    };
    pub fn start() u8 {
        return (Outer.get(true) catch 0) + (Outer.get(false) catch 2);
    }
}.start, 42 };

pub const case_4436 = .{ struct {
    const Handle = struct { ptr: *anyopaque, ops: *const Ops };
    const Ops = struct { read: *const fn (*anyopaque) u8 };
    const Owner = struct {
        child: Handle,
        ready: u8,
        fn handle(self: *Owner) Handle {
            return .{ .ptr = self, .ops = &.{ .read = read } };
        }
    };
    const Section = struct { bytes: []const u8 };
    fn load(child: Handle, bytes: []const u8) Section {
        var owner = Owner{ .child = child, .ready = 1 };
        const s = inner(owner.handle(), bytes) catch unreachable;
        return .{ .bytes = s.bytes };
    }
    pub fn start() u8 {
        var n: u8 = 23;
        return load(.{ .ptr = &n, .ops = &.{ .read = read } }, "*").bytes[0];
    }
    fn inner(h: Handle, bytes: []const u8) error{Bad}!Section {
        return .{ .bytes = try use(h, bytes) };
    }
    fn read(p: *anyopaque) u8 {
        const owner: *Owner = @ptrCast(@alignCast(p));
        return owner.ready;
    }
    const Methods = struct { drain: *const fn (*Child) u8 };
    const Child = struct { methods: *const Methods, n: usize };
    const Buffer = struct { h: Handle, child: Child };
    fn create(h: Handle, n: usize) error{Bad}!Buffer {
        return .{ .h = h, .child = .{ .methods = &.{ .drain = drain }, .n = n } };
    }
    fn use(h: Handle, bytes: []const u8) error{Bad}![]const u8 {
        var buf = try create(h, 1);
        if (relay(&buf.child) == 0) return error.Bad;
        return bytes;
    }
    fn relay(c: *Child) u8 {
        return c.methods.drain(c) * @as(u8, @intCast(c.n));
    }
    fn drain(c: *Child) u8 {
        const buf: *Buffer = @fieldParentPtr("child", c);
        return consume(buf);
    }
    var saved: []const u8 = "";
    fn consume(buf: *Buffer) u8 {
        const p: [*]const u8 = @ptrCast(buf.h.ptr);
        saved = p[0..1];
        return buf.h.ops.read(buf.h.ptr);
    }
}.start, 42 };

pub const case_4437 = .{ struct {
    const Unit = enum { small, large };
    fn scale(n: u64, comptime unit: Unit) u8 {
        const labels = " abcdefgh";
        const value = switch (unit) {
            .small => @min(n / comptime divisor(), labels.len - 1),
            .large => @min(n / 10, labels.len - 1),
        };
        return @intCast(value);
    }
    fn divisor() comptime_int {
        return 9;
    }
    pub fn start() u8 {
        return 10 * scale(45, .small) + scale(45, .large);
    }
}.start, 54 };

pub const case_4438 = .{ struct {
    fn count(comptime x: i93) u1 {
        return @popCount(@abs(x));
    }
    fn nested(x: u127) u8 {
        return @clz(@ctz(x));
    }
    pub fn start() u8 {
        const a: u1 = @clz(@as(i65, -1));
        const b: u1 = @ctz(@as(u128, 0x10000000000000002));
        const c: u1 = count(-18446744073709551616);
        if (a != 0 or b != 1 or c != 1) return 99;
        return nested(1);
    }
}.start, 7 };

pub const case_4439 = .{ struct {
    fn unwrap(value: anytype) u8 {
        if (value) |n| return @intCast(n >> 128);
        return 41;
    }
    const R = struct { n: ?i130 };
    fn run(p: *const R) u8 {
        const r = p.*;
        return unwrap(r.n);
    }
    pub fn start() u8 {
        var r: R = undefined;
        const bytes: *[@sizeOf(R)]u8 = @ptrCast(&r);
        @memset(bytes, 0);
        const a = run(&r);
        bytes[16] = 1;
        bytes[@sizeOf(i130)] = 1;
        return a + run(&r);
    }
}.start, 42 };

pub const case_4440 = .{ struct {
    var events: u32 = 0;
    fn mark(id: u32) void {
        events = events * 10 + id;
    }
    fn work(path: u8) error{Bad}!u8 {
        defer mark(1);
        errdefer mark(2);
        const x: u8 = out: {
            defer mark(3);
            errdefer mark(4);
            mark(5);
            if (path == 1) return 8;
            if (path == 2) return error.Bad;
            break :out 7;
        };
        mark(6);
        if (path == 3) return error.Bad;
        return x;
    }
    pub fn start() u8 {
        const n = work(0) catch 9;
        if (events != 5361) return 0;
        return n;
    }
}.start, 7 };

pub const case_4441 = .{ struct {
    const R = struct { x: u8 };
    const Other = struct { x: u8 };
    fn write(p: *R) void {
        p.x += 5;
    }
    fn forward(p: ?*R) void {
        write(p.?);
    }
    pub fn start() u8 {
        var r = R{ .x = 37 };
        forward(&r);
        return r.x;
    }
}.start, 42 };

pub const case_4442 = .{ struct {
    fn n() u8 {
        return 7;
    }
    pub fn start() u8 {
        comptime {
            if (false) return 9;
        }
        return 1;
    }
}.start, 1 };

pub const case_4443 = .{ struct {
    fn get() ?[:0]const u8 {
        return "ab";
    }
    pub fn start() u8 {
        const x = get().?;
        return x[x.len];
    }
}.start, 0 };

pub const case_4444 = .{ struct {
    const Options = struct { fd: ?i32 };
    fn lookup(p: *u8, found: bool) bool {
        p.* += 1;
        return found;
    }
    fn size(n: usize) u8 {
        return @intCast(n);
    }
    fn choose(options: Options, found: bool, p: *u8) u8 {
        const Action = enum { nothing, edit, delete, add };
        const action: Action = a: {
            const fd = options.fd orelse break :a .nothing;
            const exists = lookup(p, found);
            if (fd >= 0) {
                break :a if (exists) .edit else .add;
            } else {
                if (exists) break :a .delete;
            }
            break :a .nothing;
        };
        const count = size(b: {
            var len: usize = 10;
            switch (action) {
                .add => len += 1,
                .delete => len -= 1,
                .nothing, .edit => {},
            }
            break :b len;
        });
        return if (action == .edit) count + 20 else count;
    }
    pub fn start() u8 {
        var calls: u8 = 0;
        if (choose(.{ .fd = null }, true, &calls) != 10 or calls != 0) return 1;
        if (choose(.{ .fd = 0 }, true, &calls) != 30) return 2;
        if (choose(.{ .fd = -1 }, true, &calls) != 9) return 3;
        if (choose(.{ .fd = 2 }, false, &calls) != 11) return 4;
        if (choose(.{ .fd = -2 }, false, &calls) != 10) return 5;
        return calls + 38;
    }
}.start, 42 };

pub const case_4445 = .{ struct {
    const E = error{Short};
    fn take(a: []const u8, n: usize) E![]const u8 {
        if (a.len < n) return error.Short;
        return a[0..n];
    }
    fn choose(a: []const u8, flag: bool) []const u8 {
        return (if (flag) take(a, 2) else take(a, 3)) catch "!";
    }
    pub fn start() u8 {
        if (choose("abc", true).len != 2 or choose("abc", false).len != 3) return 1;
        if (choose("ab", false)[0] != '!') return 2;
        return 42;
    }
}.start, 42 };

pub const case_4446 = .{ struct {
    const Info = packed struct(u8) { n: u7, flag: bool };
    fn run(items: []const u8, force: bool) u8 {
        var has_item = false;
        for (items) |n| {
            if (n == 42) has_item = true;
        }
        var info: Info = undefined;
        for (items) |n| {
            if (n == 42) {
                info = .{ .n = @intCast(n), .flag = n != 0 };
            }
        }
        if (has_item or force) return info.n;
        return 17;
    }
    pub fn start() u8 {
        if (run(&.{ 42, 4 }, false) != 42 or run(&.{ 1, 2 }, false) != 17) return 1;
        return run(&.{}, false);
    }
}.start, 17 };

pub const case_4447 = .{ struct {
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
        const n = decode(6);
        return events + n;
    }
}.main, 236 };

pub const case_4448 = .{ struct {
    const E = enum { a, b };
    fn read(comptime T: type, input: T) u8 {
        var x: union(enum) { data: T, none } = .none;
        x = .{ .data = input };
        return switch (x) {
            .data => |v| if (v == .b) 42 else 1,
            .none => 0,
        };
    }
    pub fn start() u8 {
        return read(E, .b);
    }
}.start, 42 };

pub const case_4449 = .{ struct {
    fn add(comptime T: type, a: T, b: T) error{Overflow}!T {
        if (T == comptime_int) return a + b;
        const pair = @addWithOverflow(a, b);
        if (pair[1] != 0) return error.Overflow;
        return pair[0];
    }
    pub fn start() u8 {
        if (comptime_int != @TypeOf(1)) return 1;
        if (c_uint == u32 or usize == u64) return 2;
        if (@TypeOf(@as(u8, 0)) != u8) return 3;
        const x = add(u8, 255, 1) catch 20;
        return x + (add(u8, 19, 3) catch 0);
    }
}.start, 42 };

pub const case_4450 = .{ struct {
    const os = @import("builtin").os.tag;
    fn check() !void {
        const err = switch (os) {
            .wasi => error.BadPath,
            else => return error.Skip,
        };
        return err;
    }
    pub fn start() u8 {
        check() catch |err| return if (err == error.Skip) 42 else 1;
        return 0;
    }
}.start, 42 };

pub const case_4451 = .{ struct {
    const pad = 0;
    const k = 17;
    const count = 5;
    pub fn main() u8 {
        const Scope = struct {
            const Row = [count]u16;
        };
        const Item = struct { x: u8 = 3, comptime tag: u64 = k };
        const R = struct { items: [2]Item, bytes: [2]u8, comptime marker: u32 = 7 };
        const U = union { r: R };
        var p = "ab";
        var r = R{ .items = .{ .{}, .{ .x = 9 } }, .bytes = p.* };
        p = "xy";
        var u = U{ .r = r };
        _ = &u;
        r.bytes[0] = 0;
        r.items[0].x = 0;
        if (@sizeOf(R) != 4) return 1;
        return u.r.bytes[0] + u.r.items[0].x + u.r.items[1].x + @as(u8, @intCast(u.r.items[1].tag)) + @as(u8, @intCast(u.r.marker)) + p[2] + @sizeOf(Scope.Row);
    }
}.main, 143 };

pub const case_4452 = .{ struct {
    const R = struct { items: ?[]const struct { code: u16 } = null };
    fn get(comptime T: type, fail: bool) error{Bad}!T {
        if (fail) return error.Bad;
        return null;
    }
    fn run(fail: bool) error{Bad}!u8 {
        var r: R = undefined;
        const A = @typeInfo(R).@"struct".field_types[0];
        r.items = try get(A, fail);
        return if (r.items == null) 40 else 1;
    }
    pub fn start() u8 {
        return (run(false) catch 0) + (run(true) catch 2);
    }
}.start, 42 };

pub const case_4453 = .{ struct {
    const Range = struct { start: u64, end: u64 };
    const Header = struct { range: ?Range, label: []const u8 };
    fn read(n: u64) u64 {
        var h = Header{ .range = null, .label = "abc" };
        h.range = x: {
            if (n > 1) {
                break :x Range{ .start = n, .end = n + 7 };
            } else break :x null;
        };
        return if (h.range) |r| r.end else 2;
    }
    pub fn start() u64 {
        return read(8) + read(0);
    }
}.start, 17 };

pub const case_4454 = .{ struct {
    fn pick(a: []const []const []const u16) u16 {
        return a[1][1][0] + a[0][0][1];
    }
    fn read(n: u16) u16 {
        const a = [_][]const []const u16{
            &[_][]const u16{&[_]u16{ 1, 7 }},
            &[_][]const u16{ &[_]u16{2}, &[_]u16{n} },
        };
        return pick(&a);
    }
    pub fn main() u16 {
        return read(19) + comptime read(10);
    }
}.main, 43 };

pub const case_4455 = .{ struct {
    const Entry = struct { n: u32 };
    const Row = struct { extra: ?[]const Entry = null };
    fn count(row: anytype) u8 {
        if (row.extra) |xs| return @intCast(xs[0].n);
        return 3;
    }
    fn visit(rows: []const Row) u8 {
        for (rows) |r| return count(r);
        return 2;
    }
    pub fn start() u8 {
        return visit(&.{.{ .extra = &.{.{ .n = 42 }} }});
    }
}.start, 42 };

pub const case_4456 = .{ struct {
    const Point = struct { x: u32, y: u32 };
    const Row = struct { name: []const u8, range: struct { a: Point, b: Point } };
    fn restore(bytes: []u8) ?[]Row {
        return @ptrCast(@alignCast(bytes));
    }
    pub fn start() usize {
        var data = [_]Row{.{ .name = "abc", .range = .{ .a = .{ .x = 2, .y = 3 }, .b = .{ .x = 4, .y = 39 } } }};
        const r = restore(@ptrCast(&data)).?;
        if (r.len != 1) return 1;
        return r[0].range.b.y + r[0].name.len;
    }
}.start, 42 };

pub const case_4457 = .{ struct {
    const Store = struct { data: [2]u8 };
    const Dispatch = struct { call: *const fn (*Store) ?[*]u8 = op };
    fn op(s: *Store) ?[*]u8 {
        const v: []u8 = &s.data;
        return v.ptr;
    }
    fn run(x: *Store) ?[*]u8 {
        return op(x);
    }
    pub fn start() u8 {
        var a = Store{ .data = .{ 4, 9 } };
        const p = run(&a) orelse return 1;
        p[1] += 7;
        return a.data[1] + p[1];
    }
}.start, 32 };

pub const case_4458 = .{ struct {
    fn Repr(comptime Float: type) type {
        const bits = if (Float == f32) 23 else 52;
        return packed struct {
            pub const Mantissa = @Int(.unsigned, 1 + bits);
        };
    }
    fn count(bits: usize) usize {
        return @divCeil(bits, 8);
    }
    fn size(comptime Float: type) u32 {
        const R = Repr(Float);
        var bytes: [count(1 + @bitSizeOf(R.Mantissa))]u8 = undefined;
        bytes[0] = 0;
        return bytes.len;
    }
    pub fn start() u32 {
        return size(f32) * 10 + size(f64);
    }
}.start, 47 };

pub const case_4459 = .{ struct {
    fn Repr(comptime Float: type) type {
        const bits = if (Float == f32) 23 else 52;
        const exp = if (Float == f32) 8 else 11;
        return packed struct {
            pub const Normalized = struct {
                fraction: Fraction,
                exponent: Normalized.Exponent,
                pub const Fraction = @Int(.unsigned, bits);
                pub const Exponent = @Int(.signed, 1 + exp);
            };
        };
    }
    fn read(comptime Float: type, n: u64) u32 {
        const R = Repr(Float);
        const value: R.Normalized = .{ .fraction = @truncate(n), .exponent = -3 };
        if (value.exponent != -3) return 0;
        return @intCast(value.fraction);
    }
    pub fn start() u32 {
        return read(f32, 8388613) + read(f64, 37);
    }
}.start, 42 };

pub const case_4460 = .{ struct {
    fn run(a: ?[]const u8, b: bool) u8 {
        fallback: {
            const n: []const u8, var owned: bool = val: {
                if (a) |x| break :val .{ x, false };
                if (b) break :fallback;
                break :val .{ "\x0a", true };
            };
            if (owned) {
                owned = false;
                return n[0] + 1;
            }
            return n[0];
        }
        return 12;
    }
    pub fn start() u8 {
        return run("\x13", true) + run(null, true) + run(null, false);
    }
}.start, 42 };

pub const case_4461 = .{ struct {
    const E = enum(u8) { a = 42, b = 19 };
    const U = union(E) {
        a: []const u16,
        b: u8,
        const sample = .{ .val = @unionInit(U, @tagName(E.a), &.{ 1, 513, 3 }) };
    };
    fn read(u: U) u8 {
        if (u.a.len != 3 or u.a[1] != 513) return 0;
        return @backingInt(u);
    }
    pub fn start() u8 {
        return read(U.sample.val);
    }
}.start, 42 };

pub const case_4462 = .{ struct {
    fn Row(comptime K: type) type {
        return struct { key: K };
    }
    fn Child(comptime T: type) type {
        return @FieldType(T, "key");
    }
    pub fn start() usize {
        return @sizeOf(Child(Row([]const u8)));
    }
}.start, 16 };

pub const case_4463 = .{ struct {
    const Counter = struct {
        n: u8,
        fn add(self: *Counter, n: u8) void {
            self.n += n;
        }
    };
    var first: Counter = undefined;
    var second: Counter = undefined;
    const Mode = union(enum) {
        skip,
        collect: *Counter,
        fn put(comptime self: @This(), n: u8) void {
            switch (self) {
                .skip => {},
                .collect => |c| c.add(n),
            }
        }
    };
    fn write(comptime mode: Mode, n: u8) void {
        mode.put(n);
    }
    pub fn start() u8 {
        first = .{ .n = 1 };
        second = .{ .n = 2 };
        write(.{ .collect = &first }, 11);
        write(.{ .collect = &second }, 16);
        return 2 * first.n + second.n;
    }
}.start, 42 };

pub const case_4464 = .{ struct {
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
        run(1, 3) catch return 818;
        return count;
    }
}.start, 128 };

pub const case_4465 = .{ struct {
    const Node = struct {
        value: u8,
        threadlocal var current: ?*Node = null;
    };
    const Slot = struct { node: ?*Node };
    fn get() error{Missing}!Slot {
        const n = Node.current orelse return .{ .node = null };
        return .{ .node = n };
    }
    var node = Node{ .value = 42 };
    pub fn start() u8 {
        if ((get() catch return 1).node != null) return 2;
        Node.current = &node;
        const slot = get() catch return 3;
        const n = slot.node orelse return 4;
        return n.value;
    }
}.start, 42 };

pub const case_4466 = .{ struct {
    pub fn answer() u8 {
        return @intFromFloat(1);
    }
}.answer, 1 };

pub const case_4467 = .{ struct {
    const Index = enum(u32) { first = 0, last = 42 };
    const Reader = struct {
        fail: bool,
        fn next(r: *Reader, i: Index) error{Bad}!?Index {
            if (r.fail) return error.Bad;
            if (i == .first) return .last;
            return null;
        }
        fn begin(_: *Reader) error{Bad}!?Index {
            return .first;
        }
        inline fn walk(r: *Reader) error{Bad}!?Index {
            var res = try r.begin() orelse return null;
            while (try r.next(res)) |suffix| {
                res = suffix;
            }
            return res;
        }
    };
    pub fn start() u32 {
        var r = Reader{ .fail = false };
        const a = r.walk() catch return 1;
        r.fail = true;
        _ = r.walk() catch return @backingInt(a orelse .first);
        return 2;
    }
}.start, 42 };

pub const case_4468 = .{ struct {
    const Mode = enum { low, high };
    fn score(comptime o: struct { label: ?[]const u8 = null, mode: Mode = .low, n: u8 = 7, enabled: bool = true }) u8 {
        if (o.label != null) return 1;
        if (o.enabled and o.mode == .high) return o.n;
        return 3;
    }
    pub fn start() u8 {
        return score(.{}) + score(.{ .mode = .high, .n = 7 }) +
            score(.{ .n = 7, .mode = .high }) + score(.{ .label = "" }) + score(.{ .label = "x" });
    }
}.start, 19 };

pub const case_4469 = .{ struct {
    const Inner = struct {
        n: u8,
        fn init(fail: bool) !Inner {
            if (fail) return error.Busy;
            return .{ .n = 31 };
        }
    };
    const Outer = struct {
        const Self = @This();
        inner: Inner = .{ .n = 0 },
        extra: u8,
        fn init(fail: bool) !Self {
            return Self{ .inner = try .init(fail), .extra = 4 };
        }
    };
    fn read(fail: bool) !u8 {
        const value = try Outer.init(fail);
        return value.inner.n + value.extra;
    }
    pub fn start() u8 {
        return (read(false) catch 1) + (read(true) catch 7);
    }
}.start, 42 };

pub const case_4470 = .{ struct {
    const Root = union { a: u8 };
    const Alias = Root;
    pub fn start() u8 {
        const U = union(enum) { A, B: i32 };
        if (@typeInfo(U) != .@"union") return 1;
        if (@typeInfo(union(enum) { a: void, b: bool }) != .@"union") return 2;
        return switch (@typeInfo(Alias)) {
            .@"union" => 42,
            else => 3,
        };
    }
}.start, 42 };

pub const case_4471 = .{ struct {
    const Field = struct { name: []const u8, T: type };
    const fields: []const Field = &.{ .{ .name = "a", .T = u8 }, .{ .name = "ok", .T = u16 } };
    const Row = struct { n: usize };
    const rows = [_]Row{.{ .n = 2 }};
    fn matches(a: []const u8) bool {
        return a.len == rows[0].n;
    }
    fn lookup(comptime fs: []const Field) u8 {
        for (fs, 0..) |f, i| if (matches(f.name)) return @intCast(i);
        @compileError("not found");
    }
    pub fn start() u8 {
        return comptime lookup(fields);
    }
}.start, 1 };

pub const case_4472 = .{ struct {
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
        if (!same(sum, -1569275433846670190958947355801916604025588861116008628218) or !same(diff, 1569275433846670190958947355801916604025588861116008628217)) return 1;
        if ((comptime add(T, 1569275433846670190958947355711772561342692549293499914358, 90144042682896311822508713872)) != -1569275433846670190958947355801916604025588861116008628218) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(i191, 1569275433846670190958947355711772561342692549293499914358, -1569275433846670190958947355711772561342692549293499914359, 90144042682896311822508713872);
    }
}.start, 42 };

pub const case_4473 = .{ struct {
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
        const B = Table(u8, &[_]R{ R.init(2, Ops.add("C")), R.init(7, Ops.inc) });
        return A.apply(0) + A.apply(1) + B.apply(0) * 2 + B.apply(1);
    }
}.start, 221 };

pub const case_4474 = .{ struct {
    const R = enum(u4) { rax, rsi, rdi, r8, r9 };
    const pool = [_]R{ .rdi, .r8, .rsi };
    fn slots(comptime regs: []const R) []const u16 {
        comptime {
            var ids: [regs.len]u16 = undefined;
            var n: usize = 0;
            for (regs) |r| {
                for (pool, 0..) |p, i| {
                    if (p == r) {
                        ids[n] = i;
                        n += 1;
                    }
                }
            }
            const out = ids[0..n].*;
            return &out;
        }
    }

    pub fn start() u8 {
        const a = comptime slots(&.{ .rsi, .r9, .rdi });
        const b = comptime slots(&.{});
        const c = comptime slots(&.{.r8});
        if (a.len != 2 or b.len != 0 or c.len != 1) return 1;
        return @intCast(a[0] * 20 + a[1] + c[0] + 1);
    }
}.start, 42 };

pub const case_4475 = .{ struct {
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
}.empty_ok, 9 };

pub const case_4476 = .{ struct {
    const Caller = struct { n: u32 };
    const Fault = error{Bad};
    fn host(c: *Caller) Fault!u32 {
        return c.n;
    }
    fn apply(c: *Caller, comptime Sig: type, cb: *const Sig) !u32 {
        return cb(c);
    }
    fn pass(c: *Caller, comptime Sig: type, cb: *const Sig) !u32 {
        return apply(c, Sig, cb);
    }
    pub fn start() u8 {
        var c: Caller = .{ .n = 42 };
        return @intCast(pass(&c, fn (*Caller) Fault!u32, host) catch return 1);
    }
}.start, 42 };

pub const case_4477 = .{ struct {
    const U = union(enum) { off, on, unknown: []const u8 };
    fn set(a: []U, value: anytype) void {
        a[1] = value;
    }
    pub fn start() u8 {
        return comptime blk: {
            const V = U;
            const KV = struct { []const u8, V };
            var rows: [1]KV = undefined;
            rows[0] = .{ "on", .on };
            var a: [2]U = undefined;
            set(&a, rows[0][1]);
            break :blk if (a[1] == .on) 42 else 1;
        };
    }
}.start, 42 };

pub const case_4478 = .{ struct {
    const Items = struct {
        pub const a = 9;
        const skip = 10;
        pub const b = 41;
    };
    const Tag = make(Items);
    const U = union(Tag) { a: void, b: u8 };
    fn make(comptime T: type) type {
        return @Enum(u1, .exhaustive, @typeInfo(T).@"struct".decl_names, &.{ 0, 1 });
    }
    fn get(u: U) u8 {
        return u.b + @backingInt(u);
    }
    pub fn start() u8 {
        return get(.{ .b = 41 });
    }
}.start, 42 };

pub const case_4479 = .{ struct {
    const base = 3;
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
}.start, 49 };

pub const case_4480 = .{ struct {
    const View = struct { text: []const u8 };
    fn read(args: anytype) u8 {
        if (args[0]) |v| return v.text[1];
        return 2;
    }
    fn run(text: ?[]const u8) u8 {
        return read(.{if (text) |t| View{ .text = t } else null});
    }
    pub fn start() u8 {
        return run(null) + run("x(");
    }
}.start, 42 };

pub const case_4481 = .{ struct {
    fn Page(comptime width: usize) type {
        return struct {
            pub const Settings = struct {
                label: ?[]const u8 = null,
                size: usize = width,
                border: ?[8]u8 = null,
            };
            pub fn read(settings: Settings) usize {
                if (settings.label) |label| return label.len;
                return settings.size;
            }
        };
    }
    const Small = Page(17);
    pub fn start() usize {
        return Small.read(.{});
    }
}.start, 17 };

pub const case_4482 = .{ struct {
    fn Pair(T: type) type {
        return struct { a: T, b: T };
    }
    const Cell = Pair(u32);
    const initial: Cell = .{ .a = 9, .b = 11 };
    const Inner = struct { prefix: u32, cell: Cell = initial };
    const Outer = struct { guard: u32, inner: Inner };
    fn reset(p: *Outer) void {
        const value = Cell{ .a = 17, .b = 25 };
        p.inner.cell = value;
    }
    fn apply(raw: *anyopaque) void {
        reset(@ptrCast(@alignCast(raw)));
    }
    pub fn start() u32 {
        var words = [_]u32{ 15, 7, 1, 2 };
        apply(&words);
        if (words[0] != 15 or words[1] != 7 or words[2] != 17) return 1;
        return words[2] + words[3];
    }
}.start, 42 };

pub const case_4483 = .{ struct {
    const pad = 1;
    fn pick(comptime x: f32, p: *const [2]u8, comptime o: struct { last: bool = false }) u8 {
        if (o.last) return p[1];
        if (@as(u32, @bitCast(x)) != 0) return p[0];
        return 1;
    }
    pub fn start() u8 {
        return pick(0.0, "AZ", .{}) + pick(-0.0, "AZ", .{ .last = false }) + pick(-0.0, "AZ", .{ .last = true });
    }
}.start, 156 };

pub const case_4484 = .{ struct {
    const Mode = union(enum) { off, on: u8 };
    inline fn pick(m: Mode) u8 {
        const e: enum { no, yes } = switch (m) {
            .off => undefined,
            .on => .yes,
        };
        if (m == .on) return if (e == .yes) 39 else 0;
        return 3;
    }
    pub fn start() u8 {
        return pick(.off) + pick(.{ .on = 1 });
    }
}.start, 42 };

pub const case_4485 = .{ struct {
    const Word = u8;
    const A = union { pair: struct { Word, Word }, second: u8 };
    const B = union { pair: struct { Word, Word }, second: u8 };
    const R = struct { a: A, b: A };
    const Key = enum { a, b };
    fn Child(comptime field: Key) type {
        return @FieldType(R, @tagName(field));
    }
    fn items(comptime field: Key, bytes: [*]u8, n: usize) []Child(field) {
        const F = Child(.a);
        if (n == 0) return &[_]F{};
        const p: [*]F = @ptrCast(@alignCast(bytes));
        return p[0..n];
    }
    pub fn start() usize {
        var data: [8]u64 = undefined;
        const bytes: [*]u8 = @ptrCast(&data);
        const xs = items(.b, bytes, 2);
        xs[1] = .{ .second = 42 };
        const copy = xs[1];
        xs[1] = .{ .second = 3 };
        return copy.second;
    }
}.start, 42 };

pub const case_4486 = .{ struct {
    fn step(comptime n: u8, x: u8) !void {
        if (n == 0) {
            if (x != 42) return error.Bad;
            return;
        }
        try relay(n - 1, x);
    }
    inline fn relay(comptime n: u8, x: u8) !void {
        try forward(n, x);
    }
    inline fn forward(comptime n: u8, x: u8) !void {
        try step(n, x);
    }
    pub fn probe() u8 {
        step(6, 42) catch return 1;
        step(6, 41) catch |err| {
            if (err == error.Bad) return 42;
        };
        return 0;
    }
}.probe, 42 };

pub const case_4487 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            const Value = T;
            fn get(comptime initial: ?Value) u8 {
                return if (initial) |v| (if (v) @as(u8, 36) else 5) else 1;
            }
        };
    }
    pub fn start() u8 {
        return Table(bool).get(null) + Table(bool).get(false) + Table(bool).get(true);
    }
}.start, 42 };

pub const case_4488 = .{ struct {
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
    fn other(_: R) void {}
    pub fn start() u8 {
        var buf = [_]u8{ 1, 2 };
        var out = View{ .bytes = &buf };
        const b = R{ .ops = &.{} };
        other(b);
        var a = R{ .ops = &.{ .cb = safe } };
        other(a);
        a.ops = b.ops;
        return a.ops.cb(&out);
    }
}.start, 7 };

pub const case_4489 = .{ struct {
    pub fn start() u8 {
        const cases = [_]struct { text: []const u8, want: u64 = 0, err: ?anyerror = null }{
            .{ .text = "ab", .want = 40 },
            .{ .text = "c", .err = error.Bad },
        };
        var sum: u8 = 0;
        for (cases) |item| {
            if (item.err) |err| {
                if (err != error.Bad or item.want != 0) return 1;
            } else sum += @intCast(item.want + item.text.len);
        }
        return sum;
    }
}.start, 42 };

pub const case_4490 = .{ struct {
    const Handle = struct { ptr: *anyopaque, ops: *const Ops };
    const Ops = struct { read: *const fn (*anyopaque) u8 };
    const Owner = struct {
        child: Handle,
        ready: u8,
        fn handle(self: *Owner) Handle {
            return .{ .ptr = self, .ops = &.{ .read = read } };
        }
    };
    const Section = struct { bytes: []const u8 };
    fn load(child: Handle, bytes: []const u8) Section {
        var owner = Owner{ .child = child, .ready = 1 };
        const s = inner(owner.handle(), bytes) catch unreachable;
        return .{ .bytes = s.bytes };
    }
    pub fn start() u8 {
        var n: u8 = 23;
        return load(.{ .ptr = &n, .ops = &.{ .read = read } }, "*").bytes[0];
    }
    fn inner(h: Handle, bytes: []const u8) error{Bad}!Section {
        return .{ .bytes = try use(h, bytes) };
    }
    fn read(p: *anyopaque) u8 {
        const owner: *Owner = @ptrCast(@alignCast(p));
        return owner.ready;
    }
    const Methods = struct { drain: *const fn (*Child) u8 };
    const Child = struct { methods: *const Methods, n: usize };
    const Buffer = struct { h: Handle, child: Child };
    fn create(h: Handle, n: usize) error{Bad}!Buffer {
        return .{ .h = h, .child = .{ .methods = &.{ .drain = drain }, .n = n } };
    }
    fn use(h: Handle, bytes: []const u8) error{Bad}![]const u8 {
        var buf = try create(h, 1);
        if (relay(&buf.child) == 0) return error.Bad;
        return bytes;
    }
    fn relay(c: *Child) u8 {
        return c.methods.drain(c) * @as(u8, @intCast(c.n));
    }
    fn drain(c: *Child) u8 {
        const buf: *Buffer = @fieldParentPtr("child", c);
        return consume(buf);
    }
    var saved: []const u8 = "";
    fn consume(buf: *Buffer) u8 {
        return buf.h.ops.read(buf.h.ptr);
    }
}.start, 42 };

pub const case_4491 = .{ struct {
    const E = error{OutOfOrder};
    fn less(_: void, a: u8, b: u8) bool {
        return a < b;
    }
    const cmp = less;
    fn update(comptime T: type, noalias x: *T, ctx: anytype, comptime before: fn (@TypeOf(ctx), T, T) bool, y: T) E!T {
        if (before(ctx, y, x.*)) return error.OutOfOrder;
        x.* = y;
        return y;
    }
    pub fn start() u8 {
        var x: u8 = 12;
        const first = update(u8, &x, {}, cmp, 42) catch return 1;
        if (first != 42) return 2;
        return update(u8, &x, {}, cmp, 7) catch return x;
    }
}.start, 42 };

pub const case_4492 = .{ struct {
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
        work(.skip) catch return 1;
        if (events != 79) return 2;
        return 42;
    }
}.start, 42 };

pub const case_4493 = .{ struct {
    fn last(_: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, x: anytype) u8 {
        return x.n;
    }
    fn run(comptime T: type) T {
        const R = struct { n: T };
        const r = R{ .n = 42 };
        return last(r, r, r, r, r, r, r, r, r, r, r, r, r, r, r, r);
    }
    pub fn start() u8 {
        return run(u8);
    }
}.start, 42 };

pub const case_4494 = .{ struct {
    const Entry = struct { id: u32 };
    fn open(n: u8) error{ Retry, Missing, Denied }!Entry {
        if (n == 0) return error.Retry;
        if (n == 1) return error.Missing;
        if (n == 2) return error.Denied;
        return .{ .id = n };
    }
    fn find(n: u8) !u32 {
        var i = n;
        while (true) {
            const item = open(i) catch |err| switch (err) {
                error.Retry, error.Missing => |e| if (e == error.Retry) {
                    i = 3;
                    continue;
                } else return error.Bad,
                error.Denied => none: {
                    break :none null;
                },
            };
            if (item) |v| return v.id;
            return 9;
        }
    }
    pub fn start() u32 {
        if ((find(2) catch 7) != 9) return 2;
        if ((find(1) catch 7) != 7) return 1;
        return (find(0) catch 7) * 10 + (find(4) catch 7);
    }
}.start, 34 };

pub const case_4495 = .{ struct {
    fn stop(_: anyerror) noreturn {
        unreachable;
    }
    fn read(n: u8) error{ Skip, Fail }![:0]const u8 {
        if (n == 0) return error.Skip;
        if (n == 1) return "*";
        return error.Fail;
    }
    fn run(n: u8) u8 {
        var i = n;
        while (true) : (i += 1) {
            const src = read(i) catch |err| switch (err) {
                error.Skip => continue,
                else => stop(err),
            };
            return src[0];
        }
    }
    pub fn start() u8 {
        return run(0);
    }
}.start, 42 };

pub const case_4496 = .{ struct {
    const T = extern struct { size: usize, elements: [*c][*c]T = null };
    var self: T = .{ .size = 40, .elements = &link };
    var link: [*c]T = &self;
    var word: u32 = 1;
    const fixed: [*c]u32 = &word;
    pub fn start() u8 {
        fixed.* += 1;
        fixed[0] += 1;
        self.elements.*.*.size += word;
        return @intCast(link.*.size);
    }
}.start, 43 };

pub const case_4497 = .{ struct {
    noinline fn pick(x: i8, n: anytype, words: []const i16, comptime limit: i257, y: i16) i16 {
        return if (n == limit) words[0] + x else words[1] + y;
    }
    pub fn start() u8 {
        const words = [_]i16{ -300, 510 };
        var sum: i16 = 0;
        inline for (.{ -1 << 256, 0, 1 << 256 }) |n| {
            sum += pick(-7, n, &words, -1 << 256, -310);
        }
        return @intCast(sum);
    }
}.start, 93 };

pub const case_4498 = .{ struct {
    inline fn splat(comptime T: type, rhs: T) T {
        return @splat(rhs[0]);
    }
    fn check(comptime T: type, comptime x: T) bool {
        const v = comptime splat(T, x);
        return v[0] == x[0] and v[1] == x[0] and v[2] == x[0];
    }
    pub fn start() u8 {
        if (!check(@Vector(3, i65), .{ -(1 << 64), 3, 9 })) return 1;
        if (!check(@Vector(3, u129), .{ (1 << 128) + 5, 6, 8 })) return 2;
        if (!check(@Vector(3, f128), .{ -0x1.0000000000000000000000000001p0, 0.5, 2.0 })) return 3;
        return 42;
    }
}.start, 42 };

pub const case_4499 = .{ struct {
    fn follow(p: anytype) u32 {
        return if (p.next == p) 42 else 1;
    }
    pub fn start() u32 {
        const U = union(enum) {
            const Self = @This();
            n: u32,
            next: ?*Self,
        };
        const R = struct { u: U };
        var r = R{ .u = U{ .next = null } };
        if (r.u.next != null) return 2;
        r.u.next = &r.u;
        return follow(r.u.next.?);
    }
}.start, 42 };

pub const case_4500 = .{ struct {
    const Cpu = struct {
        const Arch = enum(u8) { arm, x86 = 42 };
    };
    const Query = struct { arch: ?Cpu.Arch = null };
    fn get() Query {
        return .{ .arch = .x86 };
    }
    pub fn start() u8 {
        const q = get();
        return @backingInt(q.arch.?);
    }
}.start, 42 };

pub const case_4501 = .{ struct {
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
}.loopFailsLate, 106 };

pub const case_4502 = .{ struct {
    fn check(comptime S: type, n: S, comptime D: type, expected: D) u8 {
        const x: D = @intCast(n);
        return @intFromBool(x == expected);
    }
    pub fn start() u8 {
        return check(i140, 1 << 138, u256, 1 << 138);
    }
}.start, 1 };

pub const case_4503 = .{ struct {
    fn byte(comptime x: ?u8) u8 {
        return x orelse 7;
    }
    fn forward(comptime x: ?u8) u8 {
        return byte(x);
    }
    pub fn start() u8 {
        return forward(null) + forward(0) + forward(35);
    }
}.start, 42 };

pub const case_4504 = .{ struct {
    threadlocal var x: i32 = 7;
    pub fn start() i32 {
        return x;
    }
}.start, 7 };

pub const case_4505 = .{ struct {
    fn check(x: u8) !u8 {
        if (x == 7) return error.Bad;
        return x;
    }
    fn sum(bytes: []const u8) !u8 {
        var total: u8 = 0;
        for (bytes) |b| {
            if (b != 0) {
                if (b == 9) return error.Other;
                switch (b) {
                    1 => total += 2,
                    2 => total += 3,
                    else => _ = try check(b),
                }
                total += 1;
            }
        }
        return total;
    }
    fn run(bytes: []const u8) u8 {
        const n = sum(bytes) catch |e| {
            if (e == error.Bad) return 10;
            return 20;
        };
        return n;
    }
    pub fn main() u8 {
        return run("\x01\x00\x02\x03");
    }
}.main, 8 };

pub const case_4506 = .{ struct {
    const Api = struct {
        const Handle = u32;
    };
    const Item = struct { id: u8, handle: Api.Handle };
    pub fn start() u8 {
        var item: Item = undefined;
        item.id = 37;
        const items = one(&item);
        if (items.len != 1) return 0;
        item.id = 41;
        return items[0].id;
    }
    fn one(p: *const Item) []const Item {
        return p[0..1];
    }
}.start, 41 };

pub const case_4507 = .{ struct {
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    fn checked(a: anytype, b: anytype) @TypeOf(a) {
        check(@reduce(.And, a <= b));
        return a;
    }
    pub fn start() u8 {
        const a = @Vector(3, f32){ 1, 42, -3 };
        const b = @Vector(3, f32){ 2, 42, 0 };
        return @intFromFloat(checked(a, b)[1]);
    }
}.start, 42 };

pub const case_4508 = .{ struct {
    const R = extern struct { n: isize };
    fn run() u8 {
        var x: anyerror!isize = 1;
        _ = &x;
        const r = R{ .n = x catch undefined };
        return @intFromBool(r.n == 1);
    }
    pub fn start() u8 {
        return run() + comptime run();
    }
}.start, 2 };

pub const case_4509 = .{ struct {
    const Mode = union(enum) {
        off,
        on: u8,
        fn score(m: Mode, n: u8) u8 {
            return m.on + n;
        }
        fn read(m: *const Mode) u8 {
            return m.on;
        }
        fn set(m: *Mode) u8 {
            m.on = 7;
            return m.on;
        }
        fn aligned(m: *align(8) const Mode) u8 {
            return m.on;
        }
    };
    pub fn start() u8 {
        var m: Mode = undefined;
        m = Mode{ .on = 35 };
        const n = m.score(m.set());
        if (m.read() != 7) return 1;
        return n;
    }
}.start, 42 };

pub const case_4510 = .{ struct {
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
        run(&.{ 0, 1, 0 });
        return trace;
    }
    fn handle(_: u8) noreturn {
        unreachable;
    }
}.start, 679 };

pub const case_4511 = .{ struct {
    fn Offset(comptime n: comptime_int) type {
        return struct {
            fn apply(x: i16) i16 {
                return x + n;
            }
        };
    }
    pub fn answer() u8 {
        const A = Offset(-3);
        const B = Offset(5);
        return @intCast(B.apply(A.apply(40)));
    }
}.answer, 42 };

pub const case_4512 = .{ struct {
    const E = error{Closed};
    fn read(comptime T: type, v: T) u8 {
        _ = v catch return 40;
        return 2;
    }
    pub fn start() u8 {
        return read(E!void, error.Closed) + read(E!void, {});
    }
}.start, 42 };

pub const case_4513 = .{ struct {
    fn read(skip: bool, n: u8) u8 {
        var total = n;
        fallback: {
            if (skip and n == 4) break :fallback;
            total += 1;
            if (total > 8) return 1;
            return total;
        }
        return total;
    }
    pub fn start() u8 {
        return read(true, 4) * 10 + read(false, 1);
    }
}.start, 42 };

pub const case_4514 = .{ struct {
    fn last(comptime n: comptime_int, slots: [n][*]const u8) u8 {
        return slots[n - 1][1];
    }
    pub fn start() u8 {
        const slots = [2][*]const u8{ "ab", "cd" };
        return last(2, slots);
    }
}.start, 100 };

pub const case_4515 = .{ struct {
    const E = error{ Z, A };
    fn check(x: ?E, y: ?error{ A, Z }, z: ?anyerror) u8 {
        var saved: ?E = x;
        if (saved != null) return 1;
        saved = error.Z;
        if (saved != y or saved == z) return 2;
        if (@TypeOf(saved) != ?error{ A, Z } or ?error{} == ?anyerror) return 3;
        var open: ?anyerror = null;
        open = saved;
        if (open.? != y.? or @sizeOf(@TypeOf(open)) != 2) return 4;
        return 42;
    }
    pub fn start() u8 {
        return check(null, error.Z, error.A);
    }
}.start, 42 };

pub const case_4516 = .{ struct {
    pub fn start() u8 {
        return bits();
    }
    fn bits() u8 {
        const Choice = if (@as(?comptime_int, null)) |n| struct {
            pub const size = n;
            pub const Item = @Vector(size, u8);
            var tag = [_]u8{3};
            const unused = @compileError("cold");
        } else struct {
            pub const size = @sizeOf(usize);
            pub const Item = usize;
            var tag = [_]u8{7};
        };
        const Alias = Choice;
        return Choice.size + @bitSizeOf(Alias.Item) + Alias.tag[0];
    }
}.start, 79 };

pub const case_4517 = .{ struct {
    fn f(xs: []const u8, n: usize) usize {
        return xs.len + n;
    }
    pub fn main() usize {
        return f("abc", 7);
    }
}.main, 10 };

pub const case_4518 = .{ struct {
    const Paths = struct { path: ?[:0]const u8 = null };
    fn read(paths: Paths) u8 {
        if (paths.path) |path| return @intCast(path.len);
        return 37;
    }
    pub fn start() u8 {
        return read(.{}) + read(.{ .path = "hello" }) + read(.{ .path = "" });
    }
}.start, 42 };

pub const case_4519 = .{ struct {
    const E = enum(i8) { a = -2, b, c };
    fn check(x: i8) u8 {
        const v: E = @fromBackingInt(x);
        return if (@backingInt(v) == x) 42 else 1;
    }
    pub fn start() u8 {
        return check(0);
    }
}.start, 42 };

pub const case_4520 = .{ struct {
    fn pick(b: bool) u8 {
        const x = if (b) {};
        _ = x;
        return 7;
    }
    pub fn start() u8 {
        return pick(true);
    }
}.start, 7 };

pub const case_4521 = .{ struct {
    fn Box(comptime T: type, comptime value: T) type {
        return struct {
            n: T,
            pub fn init() @This() {
                return .{ .n = value };
            }
        };
    }
    pub fn start() u8 {
        return @intCast(Item.init().n >> 120);
    }
    const Item = Box(u128, 0x87000000000000000000000000000003);
}.start, 135 };

pub const case_4522 = .{ struct {
    var calls: u8 = undefined;
    var exits: u8 = 0;
    fn exhausted() u8 {
        exits += 1;
        return 9;
    }
    fn next(limit: u8) ?u8 {
        const i = calls;
        calls += 1;
        if (i == limit) return null;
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
        } else exhausted();
        return sum * 10000 + steps * 1000 + @as(u32, calls) * 100 + @as(u32, exits) * 10 + found;
    }
    pub fn start() u32 {
        return probe(4, 2);
    }
}.start, 2302 };

pub const case_4523 = .{ struct {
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
        return Table(3).get();
    }
}.start, 48 };

pub const case_4524 = .{ struct {
    const unrelated = 0;
    fn Node(comptime T: type) type {
        return struct {
            value: T,
            next: ?*Node(T),
            fn get(n: *const Node(T)) T {
                return n.value;
            }
        };
    }
    pub fn start() u8 {
        var a = Node(u8){ .value = 42, .next = null };
        var b = Node(u32){ .value = 513, .next = null };
        return if (b.get() == 513) a.get() else 0;
    }
}.start, 42 };

pub const case_4525 = .{ struct {
    const E = enum { ok, fail, other };
    fn mark(log: *u32, n: u32) void {
        log.* = log.* * 10 + n;
    }
    fn pick(log: *u32, code: E) error{Busy}!u8 {
        defer mark(log, 5);
        errdefer mark(log, 4);
        const result: E = if (false) @compileError("unused") else blk: {
            defer mark(log, 2);
            errdefer mark(log, 1);
            const err = code;
            if (err == .ok) return 7;
            if (err == .fail) return error.Busy;
            break :blk err;
        };
        mark(log, 3);
        return if (result == .other) 8 else 0;
    }
    pub fn start() u8 {
        var log: u32 = 0;
        const a = pick(&log, .ok) catch return 1;
        if (a != 7 or log != 25) return 2;
        log = 0;
        const b = pick(&log, .fail) catch 9;
        if (b != 9 or log != 1245) return 3;
        log = 0;
        const c = pick(&log, .other) catch return 4;
        if (c != 8 or log != 235) return 5;
        return 42;
    }
}.start, 42 };

pub const case_4526 = .{ struct {
    const Handle = struct { ctx: *anyopaque };
    const Item = struct { value: u32 };
    var count: u8 = 5;
    var saved: usize = 0;
    fn read(h: Handle) u8 {
        const n: *u8 = @ptrCast(h.ctx);
        return n.*;
    }
    pub fn start() u32 {
        return run(.{ .ctx = &count });
    }
    fn run(h: Handle) u32 {
        var bytes = [_]u8{ 5, 9 };
        var sum: u32 = 0;
        for (0..2) |i| {
            if (make(h, bytes[i..])) |item| {
                sum += item.value;
            } else |err| {
                if (err == error.Denied) sum += 20;
            }
        }
        return sum;
    }
    inline fn make(h: Handle, bytes: []const u8) error{Denied}!Item {
        if (bytes[0] == read(h)) return error.Denied;
        return .{ .value = bytes[0] };
    }
}.start, 29 };

pub const case_4527 = .{ struct {
    fn Queue(comptime T: type) type {
        return struct {
            const State = union(enum) {
                ready,
                reading: Cursor,
                const Cursor = struct { text: []const u8, index: usize };
            };
            state: State = .ready,
            value: T,
        };
    }
    pub fn start() u8 {
        const a = Queue(u8){ .value = 7 };
        const b = Queue(u8){ .state = .{ .reading = .{ .text = "#A", .index = 0 } }, .value = 2 };
        return switch (a.state) {
            .ready => a.value + b.state.reading.text[0],
            .reading => 1,
        };
    }
}.start, 42 };

pub const case_4528 = .{ struct {
    fn Message(comptime T: type) type {
        return union(enum) { a: T, b: u32 };
    }
    const Msg = Message(u8);
    fn Wrapper(comptime T: type) type {
        return struct { data: T };
    }
    fn wrap(m: Msg) Wrapper(Msg) {
        return .{ .data = m };
    }
    pub fn start() u8 {
        return wrap(.{ .a = 42 }).data.a;
    }
}.start, 42 };

pub const case_4529 = .{ struct {
    pub fn start() u8 {
        const Item = struct { x: u8 = 9, y: u32 = 55, comptime k: u64 = 7 };
        const Batch = struct { items: [3]Item };
        const b = Batch{ .items = .{Item{ .x = 24 }} ++ @as([2]Item, @splat(.{})) };
        if (@sizeOf(Batch) != 24 or b.items[0].x != 24 or b.items[2].k != 7 or b.items[1].y != 55) return 1;
        return b.items[0].x + b.items[1].x + b.items[2].x;
    }
}.start, 42 };

pub const case_4530 = .{ struct {
    fn same(comptime T: type, a: T, b: T) bool {
        return a == b;
    }
    fn check(a: anytype, b: anytype) bool {
        const x = a catch return false;
        const y = b catch return false;
        return same(@TypeOf(x, y), x, y);
    }
    pub fn start() u8 {
        var a: error{Foo} = error.Foo;
        var b: *const [5:0]u8 = @ptrFromInt(4096);
        var c: ?[*:0]u8 = null;
        var x: u8 = 0;
        _ = .{ &a, &b, &c, &x };
        const ptr = switch (x) {
            0 => b,
            1 => a,
            else => c,
        };
        const nil = switch (x) {
            0 => c,
            1 => a,
            else => b,
        };
        if (!check(ptr, ptr) or !check(nil, nil)) return 1;
        if (check(nil, ptr) or check(ptr, nil)) return 2;
        return 42;
    }
}.start, 42 };

pub const case_4531 = .{ struct {
    const disabled = false;
    const fallback = false;
    const Inner = struct { value: u8 };
    const Other = struct { field: u16 };
    const ParseError = error{Bad};
    const ReadError = error{Busy};
    const Reader = struct {
        const Selected = switch (@import("builtin").os.tag) {
            .linux => if (!disabled or fallback) Inner else Other,
            else => Other,
        };
        inner: Selected,
        const Error = ParseError || ReadError;
        fn read(ok: bool) Error!Reader {
            if (!ok) return error.Busy;
            return .{ .inner = .{ .value = 40 } };
        }
    };
    pub fn start() u8 {
        const r = Reader.read(true) catch return 0;
        _ = Reader.read(false) catch |e| switch (e) {
            error.Bad => return 1,
            error.Busy => return r.inner.value + 2,
        };
        return 0;
    }
}.start, 42 };

pub const case_4532 = .{ struct {
    fn half(x: f32) f32 {
        return x / 2;
    }
    fn pick(x: f32) f32 {
        const y = blk: {
            if (x < 1 and x > -1) {
                break :blk 0.0;
            } else {
                break :blk half(@abs(x));
            }
        };
        return y;
    }
    pub fn start() u8 {
        return @intFromFloat(pick(0.5) + pick(-8));
    }
}.start, 4 };

pub const case_4533 = .{ struct {
    const Header = struct {
        const Kind = enum(u8) { a = 7, b = 40, _ };
    };
    const Other = enum(u8) { b = 40 };
    const U = union(enum) {
        empty,
        found: struct { text: []const u8, kind: Header.Kind },
    };
    fn read(value: U) u8 {
        return switch (value) {
            .empty => 0,
            .found => |v| @intCast(@backingInt(v.kind) + v.text.len),
        };
    }
    pub fn start() u8 {
        return read(.{ .found = .{ .text = "ab", .kind = Header.Kind.b } });
    }
}.start, 42 };

pub const case_4534 = .{ struct {
    const Value = struct { n: u32 };
    const Attr = struct { value: ?Value };
    fn select(input: ?Attr) u32 {
        var attrs: [2]?Attr = @splat(null);
        attrs[1] = input;
        const kind: enum { js, module, mime } = if (attrs[1]) |attr| blk: {
            const v = attr.value orelse break :blk .js;
            const n = v.n;
            if (n == 1) {
                break :blk .module;
            }
            if (n == 2) {
                break :blk .mime;
            }
            if (n == 5) return 2;
            break :blk .mime;
        } else .js;
        return switch (kind) {
            .js => 1,
            .module => 10,
            .mime => 30,
        };
    }
    pub fn missing() u32 {
        return select(null) + select(.{ .value = null });
    }
    pub fn present() u32 {
        return select(.{ .value = .{ .n = 5 } }) + select(.{ .value = .{ .n = 1 } }) + select(.{ .value = .{ .n = 3 } });
    }
}.present, 42 };

pub const case_4535 = .{ struct {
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
        var p: ?*const Make(u8) = null;
        var q: ?*const Make(i8) = null;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_4536 = .{ struct {
    fn code(err: anytype) u32 {
        if (@typeInfo(@TypeOf(err)) != .error_set) unreachable;
        if (err == error.Bad) return 3;
        return 7;
    }
    fn read(input: anytype) u32 {
        var n: u32 = 1;
        done: {
            const payload = input catch |err| {
                n = code(err);
                break :done;
            };
            _ = payload;
            n += 8;
        }
        return n;
    }
    pub fn start() u32 {
        const a: error{ Other, Bad }!void = error.Bad;
        const b: error{ Other, Bad }!void = {};
        const c: error{ Other, Bad }!void = error.Other;
        return read(a) * 100 + read(b) * 10 + read(c);
    }
}.start, 397 };

pub const case_4537 = .{ struct {
    const Tags = struct {
        const Op = enum(u32) { a = 1, b = 769 };
    };
    const Context = struct {
        const Ops = struct {
            const Op = union(Tags.Op) { a: u32, b: u32 };
        };
    };
    fn view(comptime T: type, data: []T) []T {
        return data;
    }
    pub fn start() u32 {
        const Op = Context.Ops.Op;
        var buf: [2]Op = undefined;
        const items = view(Op, &buf);
        items[0] = .{ .a = 13 };
        items[1] = .{ .b = 29 };
        return items[0].a + items[1].b;
    }
}.start, 42 };

pub const case_4538 = .{ struct {
    const Uri = []u8;
    const R = struct { uri: ?Uri = null };
    pub fn start() u8 {
        inline for (@typeInfo(R).@"struct".field_types) |F| {
            if (@typeInfo(F).optional.child == []const u8) return 42;
        }
        return 1;
    }
}.start, 1 };

pub const case_4539 = .{ struct {
    fn read() error{Bad}![]const u8 {
        return "a";
    }
    fn get() error{Bad}!?[]const u8 {
        return try read();
    }
    pub fn main() usize {
        const opt = get() catch return 11;
        if (opt) |v| return v.len;
        return 13;
    }
}.main, 1 };

pub const case_4540 = .{ struct {
    fn Args(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var fields: [params.len]type = undefined;
        inline for (params, 0..) |arg, i| fields[i] = arg.?;
        return @Tuple(&fields);
    }
    const Input = struct { n: u8 };
    fn process(input: Input, scale: u8) u8 {
        return input.n * scale;
    }
    fn Box(T: type) type {
        return struct {
            n: T,
            const Self = @This();
            fn read(self: *Self, f: anytype, args: Args(@TypeOf(f))) u8 {
                const Context = struct {
                    box: *Self,
                    args: @TypeOf(args),
                    fn start(ptr: *const anyopaque) u8 {
                        const ctx: *const @This() = @ptrCast(@alignCast(ptr));
                        return @call(.auto, f, ctx.args);
                    }
                };
                const ctx: Context = .{ .box = self, .args = args };
                return ctx.box.n + ctx.args[1] + Context.start(&ctx);
            }
        };
    }
    pub fn start() u8 {
        var box: Box(u8) = .{ .n = 18 };
        return box.read(process, .{ .{ .n = 7 }, 3 });
    }
}.start, 42 };

pub const case_4541 = .{ struct {
    const Child = struct { n: usize };
    const Parent = struct {
        child: Child,
        link: ?*Child,
        run: *const fn (*const anyopaque, *anyopaque) void,
        pos: usize,
        bytes: [2]u8,
        fn input(p: *Parent) [*]u8 {
            const base: [*]u8 = @ptrCast(p);
            return base[p.pos..];
        }
        fn output(p: *Parent) [*]u8 {
            const base: [*]u8 = @ptrCast(p);
            return base[p.child.n..];
        }
    };
    fn apply(c: *Child) void {
        const p: *Parent = @fieldParentPtr("child", c);
        p.run(p.input(), p.output());
    }
    fn copy(src: *const anyopaque, dst: *anyopaque) void {
        const a: *const u8 = @ptrCast(src);
        const b: *u8 = @ptrCast(dst);
        b.* = a.* + 7;
    }
    pub fn start() u8 {
        const pos = @offsetOf(Parent, "bytes");
        var p = Parent{ .child = .{ .n = pos + 1 }, .pos = pos, .link = null, .run = copy, .bytes = .{ 35, 1 } };
        apply(&p.child);
        return p.bytes[1];
    }
}.start, 42 };

pub const case_4542 = .{ struct {
    const Handle = struct { ptr: ?*anyopaque };
    const Row = struct { bytes: []const u8 };
    var saved: []const u8 = undefined;
    pub fn start() u8 {
        return process(.{ .ptr = null }) catch 1;
    }
    fn process(h: Handle) !u8 {
        var state = State{ .n = 0 };
        var buf = [_]u8{ 21, 4 };
        const row = Row{ .bytes = &buf };
        var i: usize = 0;
        while (i < 2) : (i += 1) try add(h, &state, row.bytes);
        return state.n;
    }
    const State = struct { n: u8 };
    inline fn add(h: Handle, state: *State, bytes: []const u8) !void {
        if (h.ptr != null) return error.Bad;
        state.n += bytes[0];
    }
}.start, 42 };

pub const case_4543 = .{ struct {
    fn Box(comptime U: type) type {
        return struct {
            n: U,
            pub fn init(n: U) @This() {
                return .{ .n = n };
            }
        };
    }
    const Item = Box(u8);
    fn make(comptime T: anytype, n: anytype) T {
        return T.init(n);
    }
    fn read(comptime T: anytype) u8 {
        return make(T, @as(u8, 7)).n;
    }
    pub fn start() u8 {
        return read(Item);
    }
}.start, 7 };

pub const case_4544 = .{ struct {
    fn high(x: u64) u128 {
        return @as(u128, x) << 64;
    }
    fn masked(comptime T: type, comptime mask: T, x: u64) u64 {
        return @truncate((high(x) & mask) >> 64);
    }
    pub fn start() u64 {
        return masked(u128, 42 << 64, 63);
    }
}.start, 42 };

pub const case_4545 = .{ struct {
    fn read() u64 {
        var a = @as(struct { u16, u32 }, undefined) ++ [1]u64{7} ++ @as(struct { u8 }, undefined);
        a[0] = 1;
        a[1] = 2;
        a[3] = 4;
        return a[0] + a[1] * 2 + a[2] * 3 + a[3] * 4;
    }
    pub fn main() u64 {
        return read() + comptime read();
    }
}.main, 84 };

pub const case_4546 = .{ struct {
    fn lookup(n: u8) error{Missing}![]const u8 {
        if (n == 0) unreachable;
        if (n == 1) return "ab";
        return error.Missing;
    }
    fn fallback(n: u8) []const u8 {
        if (n != 2) unreachable;
        return "xyz";
    }
    fn choose(name: ?[]const u8, n: u8) u8 {
        const text = name orelse lookup(n) catch fallback(n);
        if (text[n] != "tbz"[n]) unreachable;
        return @intCast(text.len);
    }
    pub fn start() u8 {
        return 100 * choose("t", 0) + 10 * choose(null, 1) + choose(null, 2);
    }
}.start, 123 };

pub const case_4547 = .{ struct {
    fn size(x: ?[]allowzero const u8, bias: usize) usize {
        if (@sizeOf(@TypeOf(x)) != @sizeOf(?[]allowzero const u8)) unreachable;
        if (x == null) return 9;
        return x.?.len + bias;
    }
    fn forward(x: ?[]allowzero const u8) usize {
        var bias: usize = 3;
        while (x) |part| {
            bias += 1 + part.len;
            break;
        }
        return size(x, bias);
    }
    fn check() u8 {
        var a = "abc";
        _ = &a;
        const b: ?[:0]const u8 = a;
        return b.?[2];
    }
    pub fn start() u8 {
        const p: [*]allowzero const u8 = @ptrFromInt(0);
        if (forward(p[0..0]) != 4 or forward(null) != 9 or size("ab", 3) != 5) unreachable;
        if (comptime check() != 99) unreachable;
        return check();
    }
}.start, 99 };

pub const case_4548 = .{ struct {
    const State = struct { value: u32 };
    fn slot(comptime T: type, mem: ?*anyopaque) error{Empty}!*T {
        return @ptrCast(@alignCast(mem orelse return error.Empty));
    }
    fn valid(ptr: anytype) bool {
        const info = @typeInfo(@TypeOf(ptr)).pointer;
        return info.size == .one and !info.attrs.@"const" and @sizeOf(info.child) == 8 and @alignOf(info.child) == 8;
    }
    fn run(args: anytype) u8 {
        const Args = @TypeOf(args);
        var out: Args = undefined;
        const ptr = slot(Args, &out) catch return 1;
        if (!valid(ptr)) return 3;
        ptr.* = args;
        ptr[0].value += ptr[1];
        _ = slot(Args, null) catch return @intCast(out[0].value);
        return 2;
    }
    pub fn start() u8 {
        var state: State = .{ .value = 35 };
        return run(.{ &state, @as(u8, 7) });
    }
}.start, 42 };

pub const case_4549 = .{ struct {
    fn forward(a: u8, b: u8, c: u8, d: u8, e: u8, x: ?usize, tail: u8) ?usize {
        if (a + b + c + d + e != tail) unreachable;
        return x;
    }
    fn take(x: ?usize, fallback: usize) usize {
        return x orelse fallback;
    }
    pub fn start() usize {
        return take(forward(1, 2, 3, 4, 5, input(), 15), 93);
    }
    fn input() ?usize {
        return null;
    }
}.start, 93 };

pub const case_4550 = .{ struct {
    fn change(comptime T: type, comptime a: T, comptime b: T) struct { delta: T, total: T } {
        var n = a;
        n -= b;
        return .{ .total = a + b, .delta = n };
    }
    fn sample(comptime T: type, comptime n: T) struct { count: T, limit: comptime_int } {
        return .{ .count = n, .limit = 1 << 80 };
    }
    pub fn start() u8 {
        const down = change(comptime_int, 3, 10);
        const up = change(comptime_int, 19, 4);
        const mixed = sample(i16, -23);
        const fixed = change(i32, 6, 8);
        if (down.delta != -7 or down.total != 13) return 1;
        if (up.delta != 15 or up.total != 23) return 2;
        if (mixed.count != -23 or mixed.limit != 1208925819614629174706176) return 3;
        if (fixed.delta != -2 or fixed.total != 14) return 4;
        return 0;
    }
}.start, 0 };

pub const case_4551 = .{ struct {
    const View = struct { bytes: []const u8, n: u8 };
    fn read(args: anytype) u8 {
        return args[0].bytes[1] + args[0].n;
    }
    fn forward(args: anytype) u8 {
        return read(args);
    }
    fn run(v: View) u8 {
        var copy = v;
        const args = .{copy};
        copy.n = 20;
        return forward(args);
    }
    pub fn start() u8 {
        return run(.{ .bytes = "a!", .n = 9 });
    }
}.start, 42 };

pub const case_4552 = .{ struct {
    const Tag = enum { a, b, c };
    const Simple = struct { extra: []const Tag = &.{} };
    const Content = union(enum) { simple: Simple, other };
    const Element = struct { content: Content };
    const canvas: Element = .{ .content = .{ .simple = .{ .extra = &.{ .a, .c, .b } } } };
    pub fn start() u8 {
        const e = canvas;
        if (e.content.simple.extra[1] != .c) return 1;
        return 42;
    }
}.start, 42 };

pub const case_4553 = .{ struct {
    const Row = struct { text: []const u8 };
    const Input = union(enum) { data: []const u8, done };
    const Handle = struct { ptr: *anyopaque };
    const Options = struct { count: usize };
    pub fn start() u8 {
        var x: u8 = 3;
        const row = make(.{ .ptr = &x }, .{ .count = 2 }) catch return 0;
        return row.text[1];
    }
    fn make(h: Handle, opts: Options) !Row {
        var buf = [_]u8{ 3, 7 };
        var row: Row = undefined;
        for (0..opts.count) |_| {
            inline for (@typeInfo(Row).@"struct".field_names) |name| {
                @field(row, name) = try read(h, .{ .data = &buf }, opts);
            }
        }
        return row;
    }
    fn read(h: Handle, input: Input, opts: Options) ![]const u8 {
        const p: *u8 = @ptrCast(h.ptr);
        if (input.data.len != opts.count or input.data[0] != p.*) return error.Bad;
        return "ok";
    }
}.start, 107 };

pub const case_4554 = .{ struct {
    fn find(target: usize) error{Missing}!usize {
        const count = for (0..5) |i| {
            if (i == target) break i + 1;
        } else {
            @branchHint(.cold);
            return error.Missing;
        };
        return count;
    }
    pub fn start() usize {
        const a = find(3) catch return 1;
        _ = find(5) catch return a + 38;
        return 2;
    }
}.start, 42 };

pub const case_4555 = .{ struct {
    const Id = enum(u32) { first, second };
    const Other = enum(u32) { first, second };
    const Out = extern struct { n: usize };
    const Callback = *align(1) const fn (Id, *Out) callconv(.c) usize;
    var slot: ?Callback = &read;
    pub fn start() usize {
        var out: Out = .{ .n = 17 };
        const f = slot.?;
        return f(.second, &out);
    }
    fn read(id: Id, out: *Out) callconv(.c) usize {
        return if (id == .second) out.n else 0;
    }
}.start, 17 };

pub const case_4556 = .{ struct {
    pub fn probe() u8 {
        const P = packed struct { lo: u64, hi: u64, end: u0 };
        var p: P = undefined;
        p.hi = 42;
        return p.end;
    }
}.probe, 0 };

pub const case_4557 = .{ struct {
    const E = error{ First, Second };
    noinline fn fail(k: u8) E {
        return if (k == 1) error.First else error.Second;
    }
    noinline fn erased(f: *const fn (*const anyopaque) u8, p: *const anyopaque) u8 {
        return f(p);
    }
    fn log(args: anytype) u8 {
        return erased(struct {
            fn format(p: *const anyopaque) u8 {
                const a = @as(*const @TypeOf(args), @ptrCast(@alignCast(p))).*;
                return @as(u8, @intCast(a[0].len)) + a[0][1] + a[1] + (if (a[2] == error.Second) @as(u8, 10) else 3);
            }
        }.format, &args);
    }
    pub fn start() u8 {
        var n: u8 = 7;
        _ = &n;
        return log(.{ "a\x02", n, fail(1) }) + log(.{ "a\x08c", n, fail(2) });
    }
}.start, 42 };

pub const case_4558 = .{ struct {
    const V = union(enum) { n: u8, other: u16 };
    const U = union(enum) {
        n: u8,
        other: u16,
        fn init(x: u8) U {
            return .{ .n = x };
        }
    };
    pub fn start() u8 {
        var x: U = .init(42);
        x.n += 1;
        return x.n;
    }
}.start, 43 };

pub const case_4559 = .{ struct {
    pub fn start() u8 {
        const Row = [2]u129;
        const rows = [_]Row{ .{ 1 << 128, 7 }, .{ 0, 13 }, .{ 1 << 128, 20 } };
        for (&rows, 0..) |*row, i| {
            if (@intFromPtr(row) - @intFromPtr(&rows) != i * 64) return 2;
        }
        var total: u8 = 0;
        for (rows) |row| {
            if (@TypeOf(row) != Row) return 1;
            total += @truncate(row[0] >> 128);
            total += @truncate(row[1]);
        }
        return total;
    }
}.start, 42 };

pub const case_4560 = .{ struct {
    const E = enum(u8) { skip, gray = 5, red = 13 };
    fn run() u8 {
        const names = @typeInfo(E).@"enum".field_names[1..];
        var n: u8 = 0;
        for (names, 0..) |name, i| n += @intCast((i + 1) * @backingInt(@field(E, name)));
        return n;
    }
    fn byte(lo: usize) u8 {
        return @typeInfo(E).@"enum".field_names[lo..][0][1];
    }
    pub fn start() u8 {
        return (comptime run()) + byte(1);
    }
}.start, 145 };

pub const case_4561 = .{ struct {
    const Word = u32;
    const A = union { pair: struct { Word, Word }, second: u8 };
    const B = union { pair: struct { Word, Word }, second: u8 };
    const R = struct { a: A, b: A };
    const Key = enum { a, b };
    fn Child(comptime field: Key) type {
        return @FieldType(R, @tagName(field));
    }
    fn items(comptime field: Key, bytes: [*]u8, n: usize) []Child(field) {
        const F = Child(.a);
        if (n == 0) return &[_]F{};
        const p: [*]F = @ptrCast(@alignCast(bytes));
        return p[0..n];
    }
    pub fn start() usize {
        var data: [8]u64 = undefined;
        const bytes: [*]u8 = @ptrCast(&data);
        const xs = items(.b, bytes, 2);
        xs[1] = .{ .second = 42 };
        const copy = xs[1];
        xs[1] = .{ .second = 3 };
        return copy.second;
    }
}.start, 42 };

pub const case_4562 = .{ struct {
    fn read(name: ?[]const u8, n: anytype) usize {
        const bytes = name orelse return n;
        if (bytes.len == 0) return 3;
        return bytes[1] + bytes.len;
    }
    pub fn start() usize {
        return read(null, 4) + read("", 1) + read("a!", 2);
    }
}.start, 42 };

pub const case_4563 = .{ struct {
    pub fn start() u8 {
        const U = union(enum) {
            b: u8,
            a,
            var u: @This() = .a;
        };
        return @intFromBool(U.u == .a);
    }
}.start, 1 };

pub const case_4564 = .{ struct {
    inline fn width(comptime T: type) u16 {
        return switch (@typeInfo(T)) {
            .array => |a| switch (@typeInfo(a.child)) {
                .int => |i| i.bits,
                else => 3,
            },
            else => 5,
        };
    }
    pub fn start() u8 {
        if (width([2]u17) != 17) return 1;
        if (width([2]f32) != 3) return 2;
        if (width(u17) != 5) return 3;
        return 0;
    }
}.start, 0 };

pub const case_4565 = .{ struct {
    fn take(comptime T: type, _: T) void {}
    fn yes() bool {
        return true;
    }
    pub fn start() u8 {
        take(type, if (true) u8 else u32);
        return 7;
    }
}.start, 7 };

pub const case_4566 = .{ struct {
    fn Shelf(comptime enabled: bool) type {
        const Mode = enum(u8) { idle = 3, busy = 15 };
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
        return shelf.state.read(.{ .count = 9 });
    }
}.start, 24 };

pub const case_4567 = .{ struct {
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
}.forward_error, 2 };

pub const case_4568 = .{ struct {
    fn fail(x: u8) error{ Bad, Other } {
        if (x == 0) return error.Other;
        return error.Bad;
    }
    fn use(f: *const fn (u8) error{ Absent, Bad, Other }) u8 {
        if (f(0) != error.Other) return 1;
        if (f(1) != error.Bad) return 2;
        return 42;
    }
    pub fn start() u8 {
        return use(fail);
    }
}.start, 42 };

pub const case_4569 = .{ struct {
    const Map = *const fn (anyerror) anyerror;
    fn Box(comptime Sig: type) type {
        return struct { cb: *const Sig, data: ?*anyopaque = null, map: ?Map = null };
    }
    const Caller = struct { n: u32 };
    const Fault = error{Bad};
    fn incr(c: *Caller) Fault!u32 {
        return c.n + 1;
    }
    fn apply(comptime Sig: type, cb: *const Sig) u8 {
        const b: Box(Sig) = .{ .cb = cb };
        if (b.map != null or b.data != null) return 1;
        var c: Caller = .{ .n = 41 };
        return @intCast(b.cb(&c) catch return 3);
    }
    pub fn start() u8 {
        return apply(fn (*Caller) Fault!u32, incr);
    }
}.start, 42 };

pub const case_4570 = .{ struct {
    const T = extern struct { pad: u32 = 9, size: u32, elements: [*c][*c]T = null };
    var self: T = .{ .size = 40, .elements = &link };
    var link: [*c]T = &self;
    pub fn start() u8 {
        const cells = self.elements;
        _ = &cells;
        self.elements[0][0].size += 1;
        self.elements[0][0].size = self.elements[0][0].size + 2;
        return @intCast(if (self.pad == 9) self.size else 1);
    }
}.start, 43 };

pub const case_4571 = .{ struct {
    fn calc(b: bool, n: u16) u16 {
        const x = blk: {
            if (b) break :blk 1;
            if (n == 0) unreachable;
            break :blk n + 2;
        };
        return x;
    }
    pub fn start() u16 {
        return calc(true, 0) + calc(false, 39);
    }
}.start, 42 };

pub const case_4572 = .{ struct {
    const Other = struct { n: u32 };
    const Item = struct {
        n: u32,
        fn make(n: u32) [2]Item {
            var a: [2]Item = undefined;
            a[0] = .{ .n = 7 };
            a[1] = .{ .n = n };
            return a;
        }
        const table = init: {
            @setEvalBranchQuota(2000);
            break :init make(35);
        };
        fn read() u32 {
            return sum(&table);
        }
    };
    pub fn start() u32 {
        return Item.read();
    }
    fn sum(a: *const [2]Item) u32 {
        return a[0].n + a[1].n;
    }
}.start, 42 };

pub const case_4573 = .{ struct {
    const Sink = struct { saved: []const u8 };
    const View = struct { ctx: *anyopaque, bytes: []const u8 };
    pub fn start() u8 {
        var sink = Sink{ .saved = "z" };
        return run(&sink);
    }
    fn run(ctx: *anyopaque) u8 {
        var buf = [_]u8{ 7, 11 };
        const x = View{ .ctx = ctx, .bytes = &buf };
        const y = View{ .ctx = ctx, .bytes = "\x0d\x0b" };
        var n: u8 = 0;
        for (0..2) |i| n += sum(x, y, i);
        return n;
    }
    fn sum(a: anytype, b: anytype, i: usize) u8 {
        return a.bytes[i] + b.bytes[i];
    }
}.start, 42 };

pub const case_4574 = .{ struct {
    const U = union { n: u32 };
    pub fn start() usize {
        return @sizeOf(?U);
    }
}.start, 8 };

pub const case_4575 = .{ struct {
    fn view(rows: [][]const u8) [][]const u8 {
        return rows;
    }
    fn forward(rows: [][]const u8) [][]const u8 {
        return view(rows);
    }
    pub fn main() usize {
        var rows = [_][]const u8{ "A", "bc", "XYZ" };
        const result = forward(&rows);
        const old = result[0];
        result[0] = result[1];
        result[1] = old;
        return rows[0][0] + rows[1].len * 10 + result.len + forward(&rows)[0].len;
    }
}.main, 113 };

pub const case_4576 = .{ struct {
    fn pick(comptime bytes: anytype, i: usize) u8 {
        return bytes[i];
    }
    fn read(args: anytype, i: usize) u8 {
        return pick(args[0], i);
    }
    fn forward(comptime a: anytype, i: usize) u8 {
        return read(.{a}, i);
    }
    pub fn start() u8 {
        const a: [3]u8 = "abc".*;
        return forward(a, 1);
    }
}.start, 98 };

pub const case_4577 = .{ struct {
    const Item = struct { n: u32 };
    const table = [3]Item{ .{ .n = 7 }, .{ .n = 35 }, .{ .n = 111 } };
    fn make(n: u32) [2]Item {
        return .{ .{ .n = 7 }, .{ .n = n } };
    }
    fn sum(a: *const [2]Item) u32 {
        return a[0].n + a[1].n;
    }
    fn pick(use_table: bool, n: u32) u32 {
        var local: [2]Item = undefined;
        const selected = if (use_table) table[0..2] else build: {
            local = make(n);
            break :build &local;
        };
        return sum(selected);
    }
    pub fn start() u32 {
        return pick(true, 1) - pick(false, 9);
    }
}.start, 26 };

pub const case_4578 = .{ struct {
    const bias = 1;
    const extra = 0;
    const Header = extern struct {
        const start_offset = @offsetOf(@This(), "value");
        size: u8 = @sizeOf(@This()) + bias,
        pos: u8 = start_offset + extra,
        value: u32,
    };
    const Packet = struct { header: Header, tail: u64 };
    pub fn start() u8 {
        const p = Packet{ .header = .{ .value = 0, .pos = 3 }, .tail = 0 };
        return p.header.size + p.header.pos;
    }
}.start, 12 };

pub const case_4579 = .{ struct {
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
        if (!same(sum, 6) or !same(diff, 6277101735386680763835789423207666416102355444464034512889)) return 1;
        if ((comptime add(T, 6277101735386680763835789423117522373419459132641525799030, 90144042682896311822508713872)) != 6) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u192, 6277101735386680763835789423117522373419459132641525799030, 90144042682896311822508713865, 90144042682896311822508713872);
    }
}.start, 42 };

pub const case_4580 = .{ struct {
    const Zero = @Int(.unsigned, 0);
    const Wide = @Int(.unsigned, 73);
    const Long = @Int(.unsigned, 129);
    const Huge = @Int(.signed, 65535);
    fn echo(x: Wide) !Wide {
        return x;
    }
    fn copy(x: Long) Long {
        return x;
    }
    fn zero() Zero {
        return 0;
    }
    pub fn start() u32 {
        if (zero() != 0 or @sizeOf(Zero) != 0) return 1;
        if (@bitSizeOf(Huge) != 65535 or @sizeOf(Huge) != 8192) return 2;
        const x = echo(0x10000000000000002) catch return 3;
        if (x != 0x10000000000000002 or @sizeOf(Wide) != 16) return 4;
        if (copy(1 << 128) != 1 << 128 or @sizeOf(Long) != 32) return 5;
        return 42;
    }
}.start, 42 };

pub const case_4581 = .{ struct {
    fn read(xs: []const u8) u32 {
        const p = @as([*]align(1) const u16, @ptrCast(xs.ptr));
        return p[0];
    }
    pub fn main() u32 {
        return read("abcd");
    }
}.main, 25185 };

pub const case_4582 = .{ struct {
    fn Make(comptime T: type) type {
        return struct {
            data: *const Data = &empty,
            const Data = struct { n: T };
            const empty = Data{ .n = 21 };
            inline fn init() @This() {
                comptime {
                    return @This(){};
                }
            }
        };
    }
    const List = struct { map: Make(u32) };
    const Box = struct {
        items: []const List,
        fn init(items: []const List) Box {
            return .{ .items = items };
        }
    };
    const a: Box = .init(&.{
        .{ .map = blk: {
            break :blk .init();
        } },
        .{ .map = blk: {
            break :blk .init();
        } },
    });
    pub fn start() u32 {
        return a.items[0].map.data.n + a.items[1].map.data.n;
    }
}.start, 42 };

pub const case_4583 = .{ struct {
    const offset = 7;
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
}.start, 43 };

pub const case_4584 = .{ struct {
    fn identity(comptime T: type, x: T) T {
        return x;
    }
    fn edit(comptime T: type, input: T) T {
        var v = input;
        v[1] = -11;
        return identity(T, v);
    }
    fn check(comptime T: type, comptime x: T, comptime y: T) u8 {
        const a = comptime edit(T, x);
        const b = comptime edit(T, y);
        if (a[0] != -7 or a[1] != -11 or a[2] != 1 << 256) return 1;
        if (b[0] != 42 or b[1] != -11 or b[2] != -1) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(@Vector(3, i258), .{ -7, 8, 1 << 256 }, .{ 42, 5, -1 });
    }
}.start, 42 };

pub const case_4585 = .{ struct {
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
    const Value = union(enum) { none, array: u32, object: u8 };
    const ns = @This();
    const A = ns.List(Value);
    pub fn start() u8 {
        const a = A.init();
        return @intFromBool(a.items.len == 0 or a.items[a.items.len - 1] == .array);
    }
}.start, 1 };

pub const case_4586 = .{ struct {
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
}.save_error, 2028 };

pub const case_4587 = .{ struct {
    const E = enum(u8) { A = 0, B = 42 };
    fn pick(n: u8) error{B}!?E {
        var x: error{B}!?E = error.B;
        if (n == 0) return x;
        x = null;
        if (n == 1) return x;
        x = .A;
        return x;
    }
    fn read(n: u8) u8 {
        var x: error{B}!?E = undefined;
        x = pick(n);
        const old = x catch return 3;
        x = .B;
        if (old == null) return 7;
        if (old.? != E.A) return 99;
        const latest = x catch return 98;
        return @backingInt(latest.?);
    }
    pub fn start() u8 {
        return read(0) + read(1) + read(2);
    }
}.start, 52 };

pub const case_4588 = .{ struct {
    inline fn f(x: u8) u8 {
        if (x == 0) return 7;
        return if (x == 1) 8 else x;
    }
    fn run(x: u8) u8 {
        return f(x) + f(x + 1);
    }
    pub fn start() u8 {
        return run(0) + run(1);
    }
}.start, 25 };

pub const case_4589 = .{ struct {
    pub fn start() u8 {
        const P = packed struct { lo: u3, hi: u5 };
        var p = P{ .lo = 2, .hi = 11 };
        const raw: *u8 = @ptrCast(&p);
        raw.* = 0x35;
        p.hi += 1;
        return raw.*;
    }
}.start, 61 };

pub const case_4590 = .{ struct {
    const Cause = error{ Other, Canceled };
    fn attempt(fail: bool) error{Failed}!void {
        if (fail) return error.Failed;
    }
    fn run(fail: bool, cause: ?Cause, count: *u8) error{Canceled}!void {
        attempt(fail) catch |err| switch (err) {
            error.Failed => switch (cause.?) {
                error.Canceled => |e| return e,
                else => {},
            },
        };
        count.* += 1;
    }
    pub fn start() u8 {
        var n: u8 = 0;
        run(false, null, &n) catch return 1;
        run(true, error.Other, &n) catch return 2;
        run(true, error.Canceled, &n) catch return 40 + n;
        return 3;
    }
}.start, 42 };

pub const case_4591 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            fn A() type {
                return struct { a: u8 = 0 };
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
}.start, 37 };

pub const case_4592 = .{ struct {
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
    pub fn start() u8 {
        var buf = [_]u8{ 1, 2 };
        var out = View{ .bytes = &buf };
        const r = R{ .ops = &.{ .cb = safe } };
        return r.ops.cb(&out);
    }
    fn expose(q: *anyopaque) callconv(.c) u8 {
        return lend(q);
    }
}.start, 42 };

pub const case_4593 = .{ struct {
    fn Methods(comptime Owner: type, comptime Elem: type) type {
        const Word = [2]Elem;
        return packed struct(u0) {
            comptime {
                if (@FieldType(Owner, "methods") != @This()) @compileError("wrong");
            }
            comptime {
                if (@bitOffsetOf(Owner, "y") != 3) @compileError("offset");
            }
            pub fn size() usize {
                return @sizeOf(Owner) + @sizeOf(Word);
            }
        };
    }
    const P = packed struct { methods: Methods(@This(), u3) = .{}, x: u3, y: u5 };
    const U = union(enum) { data: []P, empty };
    fn count(a: anytype) u8 {
        return @intCast(a.len + @sizeOf(@typeInfo(@TypeOf(a)).pointer.child));
    }
    fn read(u: U) u8 {
        return switch (u) {
            .data => |data| count(data),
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

pub const case_4594 = .{ struct {
    fn check(comptime T: type, a: T, b: T) bool {
        return a[0] == null and b[0] == null;
    }
    inline fn pair(a: anytype, b: anytype) bool {
        return check(@TypeOf(a, b), a, b);
    }
    pub fn start() u8 {
        const a = .{null};
        const b = @Vector(1, ?*u8){null};
        return @intFromBool(pair(a, b) and pair(b, a));
    }
}.start, 1 };

pub const case_4595 = .{ struct {
    fn read(fail: bool) error{Bad}!i128 {
        if (fail) return error.Bad;
        return -0x123456789abcdef0_0123456789abcdef;
    }
    fn check(comptime T: type, a: T, b: T, c: T) u8 {
        const x = a catch return 1;
        const y = b catch return 2;
        if (x != y) return 3;
        if (c) |_| return 4 else |err| if (err != error.Bad) return 5;
        return 42;
    }
    pub fn start() u8 {
        return check(error{ Absent, Bad }!i128, -0x123456789abcdef0_0123456789abcdef, read(false), read(true));
    }
}.start, 42 };

pub const case_4596 = .{ struct {
    const R = struct { x: u32 };
    fn read(p: *const R) u32 {
        return p.x;
    }
    fn bump(p: *align(1) R) void {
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

pub const case_4597 = .{ struct {
    const A = packed struct(u16) { r: u8, b: u8 };
    const B = packed struct(u16) { b: u8, r: u8 };
    fn Make(T: type) type {
        return struct {
            fn run(x: u8) T {
                const v: T = .{ .r = x, .b = 2 };
                return v;
            }
        };
    }
    pub fn start() u8 {
        return Make(A).run(40).r + Make(B).run(1).b;
    }
}.start, 42 };

pub const case_4598 = .{ struct {
    const S = extern struct { n: u16 };
    fn read(a: anytype, b: @TypeOf(a)) u16 {
        return a.n + b.n;
    }
    fn weak(p: *align(1) const S, q: *const S) u16 {
        return read(p, p) + read(q, q);
    }
    pub fn start() u16 {
        const a = S{ .n = 13 };
        const b = S{ .n = 29 };
        return weak(&a, &b);
    }
}.start, 84 };

pub const case_4599 = .{ struct {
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
        const n = work(2) catch 8;
        if (events != 7645) return 0;
        return n;
    }
}.start, 8 };

pub const case_4600 = .{ struct {
    const a: u8 = b: {
        var x: u8 = 6;
        defer x = 8;
        x += 3;
        break :b x;
    };
    pub fn start() u8 {
        return a;
    }
}.start, 9 };

pub const case_4601 = .{ struct {
    fn make(comptime T: type) error{Bad}!T {
        var r: T = undefined;
        r.items = null;
        r.other = null;
        r.x = 42;
        return r;
    }
    pub fn start() u8 {
        const R = struct {
            items: ?[]const struct { code: u16 } = null,
            other: ?struct { ok: bool = true } = null,
            x: u8,
            fn read(self: *const @This()) u8 {
                return if (self.items == null) self.x else 1;
            }
        };
        const r = make(R) catch return 3;
        return r.read();
    }
}.start, 42 };

pub const case_4602 = .{ struct {
    fn pick(comptime T: type, comptime n: u8) u8 {
        const v = switch (n) {
            0 => @as(u8, 7),
            else => @as([]const T, &[_]T{}),
        };
        return @sizeOf(@TypeOf(v));
    }
    pub fn start() u8 {
        return pick(u32, 0) + 2 * pick(u32, 1);
    }
}.start, 33 };

pub const case_4603 = .{ struct {
    const Choice = union(enum) { a: u8, b: bool };
    fn Result(comptime T: ?type) type {
        return struct { value: if (T) |V| ?V else void, n: u8 };
    }
    fn make(comptime T: ?type, n: u8) !Result(T) {
        return Result(T){ .value = if (T != null) null else {}, .n = n };
    }
    pub fn start() u8 {
        const a = make(Choice, 13) catch unreachable;
        const b = make(null, 6) catch unreachable;
        if (a.value != null) return 1;
        return a.n + b.n;
    }
}.start, 19 };

pub const case_4604 = .{ struct {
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
        if (!same(sum, 180288085365792623645017427730) or !same(diff, 730750818665451459011698373675245198005457557622)) return 1;
        if ((comptime add(T, 90144042682896311822508713865, 90144042682896311822508713865)) != 180288085365792623645017427730) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u159, 90144042682896311822508713865, 730750818665451459101842416358141509827966271487, 90144042682896311822508713865);
    }
}.start, 42 };

pub const case_4605 = .{ struct {
    const fallback = "ax";
    fn second(comptime bytes: []const u8) u8 {
        return bytes[1];
    }
    fn choose(comptime fmt: []const u8) u8 {
        const selected = comptime if (fmt.len > 0 and fmt[0] == '?') "bc" else fallback;
        return second(selected);
    }
    pub fn main() u8 {
        return choose("?") + choose("");
    }
}.main, 219 };

pub const case_4606 = .{ struct {
    fn erase(x: ?u8) bool {
        const ptr: ?*const anyopaque = if (x) |v| @ptrCast(@alignCast(&v)) else null;
        return ptr != null;
    }
    pub fn start() u8 {
        return if (erase(9) and !erase(null)) 42 else 1;
    }
}.start, 42 };

pub const case_4607 = .{ struct {
    const Empty = struct {};
    const Other = struct {};
    pub fn start() u8 {
        var e = Empty{};
        const absent: ?*Empty = null;
        if (absent != null) unreachable;
        const present: ?*Empty = &e;
        if (present == null) unreachable;
        return 7;
    }
}.start, 7 };

pub const case_4608 = .{ struct {
    const raw: u32 = 0xffc01234;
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

pub const case_4609 = .{ struct {
    pub fn start() u8 {
        const Item = struct { x: u32 };
        const Batch = struct { items: [3]Item, view: []const Item };
        const b = Batch{ .items = undefined, .view = &.{Item{ .x = 7 }} };
        return @sizeOf(Batch) + @as(u8, @intCast(b.view[0].x));
    }
}.start, 39 };

pub const case_4610 = .{ struct {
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
        var x: U = .init(&a);
        _ = &x;
        return @intCast(x.other.* >> 8);
    }
}.start, 2 };

pub const case_4611 = .{ struct {
    const Child = struct { n: u32 };
    const Parent = struct { pad: u32, child: Child };
    fn add(c: *Child, next: *Parent) u32 {
        var p: *Parent = @fieldParentPtr("child", c);
        const first = p.pad;
        p = next;
        return first + p.pad;
    }
    pub fn start() u32 {
        var a = Parent{ .pad = 23, .child = .{ .n = 5 } };
        var b = Parent{ .pad = 19, .child = .{ .n = 2 } };
        return add(&a.child, &b);
    }
}.start, 42 };

pub const case_4612 = .{ struct {
    fn check() u8 {
        const Op = union(enum) {
            empty,
            direct: B,
            offset: C,
            const B = struct { inner: struct { x: i96 }, flag: bool };
            const C = struct { inner: struct { x: i96 }, flag: bool };
            fn read(op: @This()) i64 {
                switch (op) {
                    .empty => {
                        return -9223372036854775808;
                    },
                    .direct => |b| {
                        const x = b.inner.x;
                        return @intCast(@divTrunc(x, 100));
                    },
                    .offset => |c| {
                        const a = get() catch unreachable;
                        const b = a.x + c.inner.x;
                        return @intCast(@divTrunc(b, 100));
                    },
                }
            }
            fn get() anyerror!struct { x: i96 } {
                return .{ .x = 999999999 };
            }
        };
        if (Op.read(.{ .empty = {} }) != -9223372036854775808) return 1;
        if (Op.read(.{ .direct = .{ .inner = .{ .x = -922337203685477580799 }, .flag = false } }) != -9223372036854775807) return 2;
        if (Op.read(.{ .offset = .{ .inner = .{ .x = 123456789101112131415 }, .flag = true } }) != 1234567891021121314) return 3;
        return 42;
    }
    pub fn start() u8 {
        return check();
    }
}.start, 42 };

pub const case_4613 = .{ struct {
    const State = struct {
        target: union(enum) {
            none,
            jump: u8,
            const Tag = @This();
            pub fn fmt(tag: Tag, src: []const u8) Tag.Formatter {
                return .{ .tag = tag, .src = src };
            }
            const Formatter = struct { tag: Tag, src: []const u8 };
        },
    };
    pub fn start() u8 {
        const st: State = .{ .target = .{ .jump = 40 } };
        const out = st.target.fmt("ab");
        return out.tag.jump + @as(u8, @intCast(out.src.len));
    }
}.start, 42 };

pub const case_4614 = .{ struct {
    const fill: *const [4]u8 = &@splat('Q');
    const text = rows: {
        const part = "abc";
        const buf: [2][part.len]u8 = @splat(part.*);
        const flat: []const u8 = @ptrCast(&buf);
        break :rows flat ++ "!";
    };
    fn read(a: []const u8, b: []const u8) usize {
        return a.len + a[3] + b.len + b[3] + b[5] + b[6];
    }
    pub fn start() usize {
        return read(fill, text);
    }
}.start, 321 };

pub const case_4615 = .{ struct {
    const Piece = union(enum) { raw: []const u8, decoded: []const u8 };
    const Item = struct { part: ?Piece = null };
    fn make(input: []const u8) !Item {
        if (input.len == 1) return error.Empty;
        var it: Item = .{};
        it.part = .{ .decoded = input };
        return it;
    }
    fn last(text: []const u8) u8 {
        return text[text.len - 1];
    }
    fn sum(comptime names: anytype) !u8 {
        var n: u8 = 0;
        inline for (names) |name| n += last((try make(":" ++ name)).part.?.decoded);
        return n;
    }
    pub fn start() u8 {
        return sum(.{ "A", "BC" }) catch 9;
    }
}.start, 132 };

pub const case_4616 = .{ struct {
    const Callback = *align(1) const fn (usize) callconv(.c) usize;
    fn one(n: usize) callconv(.c) usize {
        return n + 1;
    }
    fn two(n: usize) callconv(.c) usize {
        return n * 2;
    }
    fn wrong() callconv(.c) usize {
        return 0;
    }
    pub fn start() usize {
        if (slot == null) return 41;
        const f = slot.?;
        slot = null;
        if (slot != null) return 0;
        slot = f;
        if (slot.? != f) return 1;
        return f(7);
    }
    var slot: ?Callback = &two;
}.start, 14 };

pub const case_4617 = .{ struct {
    pub fn start() u8 {
        const Node = struct {
            const Self = @This();
            next: *const fn (u8) Self,
            padding: u64 = 17,
            n: u8,
            fn make(n: u8) Self {
                return .{ .next = make, .n = n };
            }
        };
        const a = Node.make(11);
        const b = a.next(23);
        if (b.next != Node.make) return 1;
        return a.n + b.n;
    }
}.start, 34 };

pub const case_4618 = .{ struct {
    const Node = struct { base: u32 };
    const State = struct { node: ?*Node };
    fn pick(s: *State) u32 {
        const base = &s.node.?.base;
        base.* += 2;
        return base.*;
    }
    pub fn start() u8 {
        var node: Node = .{ .base = 19 };
        var s: State = .{ .node = &node };
        const n = pick(&s);
        return @intCast(n + node.base);
    }
}.start, 42 };

pub const case_4619 = .{ struct {
    const A = extern struct { x: u32 };
    const B = extern struct { x: u8 };
    fn make(comptime T: type) T {
        return .{ .x = @sizeOf(T) };
    }
    pub fn start() u8 {
        const a: A = make(A);
        const b: B = make(B);
        return @intCast(a.x * 10 + b.x);
    }
}.start, 41 };

pub const case_4620 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 240, b, c = 11, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 217 };

pub const case_4621 = .{ struct {
    fn change(a: *[3]u4) void {
        a[1] +%= 3;
    }
    fn sum(a: *const [3]u4) u8 {
        return @as(u8, a[0]) + @as(u8, a[1]) * 10 + a[2];
    }
    pub fn start() u8 {
        var a: [3]u4 = .{ 9, 15, 13 };
        change(&a);
        return sum(&a);
    }
}.start, 42 };

pub const case_4622 = .{ struct {
    fn check(b: bool) error{Bad}!void {
        if (b) return error.Bad;
    }
    fn run(n: u8) u8 {
        var x: u8 = 1;
        done: {
            defer x += 10;
            check(n > 0) catch |err| {
                defer x += 5;
                if (err == error.Bad) x += 2;
                check(n > 1) catch break :done;
                x += 4;
                break :done;
            };
            x += 8;
        }
        return x;
    }
    pub fn start() u8 {
        return run(0) + run(1) * 3 + run(2) * 4;
    }
}.start, 157 };

pub const case_4623 = .{ struct {
    const Stamp = struct { ns: u8 };
    const Pair = struct { a: ?Stamp, b: Stamp };
    fn read(x: anytype) u8 {
        if (@typeInfo(@TypeOf(x)) == .optional) return if (x) |v| v.ns else 7;
        return x.ns;
    }
    fn inspect(x: Pair) u8 {
        var n: u8 = 0;
        inline for (@typeInfo(@TypeOf(x)).@"struct".field_names) |name| n += read(@field(x, name));
        return n;
    }
    pub fn start() u8 {
        return inspect(.{ .a = .{ .ns = 19 }, .b = .{ .ns = 11 } }) + inspect(.{ .a = null, .b = .{ .ns = 5 } });
    }
}.start, 42 };

pub const case_4624 = .{ struct {
    fn List(comptime T: type) type {
        return struct {
            const Slice = []T;
            items: Slice,
            capacity: usize,
        };
    }
    const Box = struct {
        list: List(S),
        const S = struct { n: u64 };
    };
    fn length(comptime T: type, actual: T) usize {
        return actual.len;
    }
    inline fn read(a: anytype, b: anytype) usize {
        return length(@TypeOf(a, b), b);
    }
    pub fn start() u8 {
        var a: [2]Box = undefined;
        const s: []Box = &a;
        return @intCast(40 + read(&a, s));
    }
}.start, 42 };

pub const case_4625 = .{ struct {
    fn pair(x: usize) struct { usize, usize } {
        return .{ x, 5 };
    }
    inline fn check(a: anytype, b: anytype) usize {
        const T = @TypeOf(a, b);
        return diff(T, a, b);
    }
    fn diff(comptime T: type, a: T, b: T) usize {
        return b[0] - a[1];
    }
    pub fn start() usize {
        return check(.{ 3, 5 }, pair(47));
    }
}.start, 42 };

pub const case_4626 = .{ struct {
    fn tick(n: *u8, digit: u8) void {
        n.* = n.* * 10 + digit;
    }
    pub fn start() u8 {
        var n: u8 = 0;
        var pair: ?struct { void, void } = null;
        if (pair != null) unreachable;
        pair = .{ tick(&n, 4), tick(&n, 2) };
        const old = pair;
        pair = null;
        if (old == null or pair != null) unreachable;
        return n;
    }
}.start, 42 };

pub const case_4627 = .{ struct {
    const Ns = struct {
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
    };
    pub fn start() usize {
        return Ns.count();
    }
}.start, 10 };

pub const case_4628 = .{ struct {
    fn probe(b: bool) u8 {
        const name = "New name!";
        const S = struct {
            fn read(fail: bool) !u8 {
                if (fail) return @field(anyerror, name);
                return 9;
            }
        };
        return S.read(b) catch |err| return @errorName(err)[8];
    }
    pub fn start() u8 {
        return probe(true) + probe(false);
    }
}.start, 42 };

pub const case_4629 = .{ struct {
    const A = struct {};
    const B = struct {};
    const Alias = B;
    const Impl = A;
    pub fn start() u8 {
        const n = switch (Impl) {
            A => 11,
            Alias => 42,
            else => unreachable,
        };
        return n;
    }
}.start, 11 };

pub const case_4630 = .{ struct {
    const Ui = struct {
        const Mode = union(enum) { off, on, count: u32 };
    };
    const Table = struct { call: *const fn (?Ui.Mode) u8 };
    fn read(m: ?Ui.Mode) u8 {
        if (m == null) return 17;
        if (m.? == .off) return 4;
        return @intCast(m.?.count);
    }
    fn forward(m: ?Ui.Mode) u8 {
        return read(m);
    }
    pub fn start() u8 {
        const table = Table{ .call = forward };
        return table.call(null) + table.call(.off) + table.call(.{ .count = 42 });
    }
}.start, 63 };

pub const case_4631 = .{ struct {
    const Item = struct { a: u8, bb: u8 };
    comptime {
        for (@typeInfo(Item).@"struct".field_names) |name| {
            if (name.len <= 2) continue;
            @compileError("long name");
        }
    }
    pub fn start() u8 {
        return 42;
    }
}.start, 42 };

pub const case_4632 = .{ struct {
    fn walk(n: u8) !void {
        if (n >= 2) return try walk(n - 2);
        if (n == 1) return error.Odd;
    }
    pub fn start() u8 {
        walk(2) catch |e| return if (e == error.Odd) 1 else 2;
        return 0;
    }
}.start, 0 };

pub const case_4633 = .{ struct {
    const Header = struct {
        n: u32,
        data: Data,
        const Data = packed struct(u16) { a: u15, b: bool };
    };
    fn put(memory: []u8, offset: usize) void {
        const p: *Header = @ptrCast(@alignCast(memory[offset..].ptr));
        p.n = 0x11223344;
    }
    pub fn start() u8 {
        var bytes: [12]u8 align(4) = @splat(3);
        put(&bytes, 4);
        return bytes[0] + bytes[6];
    }
}.start, 37 };

pub const case_4634 = .{ struct {
    fn choose(comptime A: type, comptime B: type) u8 {
        const a = @typeInfo(A).int;
        const b = @typeInfo(B).int;
        return switch (@as(union(enum) { shift: u8, mask: u8 }, switch (a.signedness) {
            .signed => switch (b.signedness) {
                .signed => .{ .shift = b.bits - a.bits },
                .unsigned => .{ .mask = a.bits - @intFromBool(a.bits <= b.bits) },
            },
            .unsigned => .{ .mask = a.bits },
        })) {
            .shift => |n| n,
            .mask => |n| n + 32,
        };
    }
    pub fn start() u8 {
        return choose(i8, u16) + choose(i8, i11);
    }
}.start, 42 };

pub const case_4635 = .{ struct {
    const E = enum(u8) { first, last = 42 };
    const A = struct { x: E = .last };
    fn check(p: ?*const anyopaque) u8 {
        return @as(*const u8, @ptrCast(p.?)).*;
    }
    pub fn start() u8 {
        inline for (@typeInfo(A).@"struct".field_attrs) |a| return check(a.default_value_ptr);
        return 0;
    }
}.start, 42 };

pub const case_4636 = .{ struct {
    var events: u32 = 0;
    fn mark(id: u32) void {
        events = events * 10 + id;
    }
    fn read(n: u8) u16 {
        mark(1);
        return n + 11;
    }
    fn work(path: u8) error{Bad}!u8 {
        defer mark(6);
        errdefer mark(5);
        const x: u8 = out: {
            defer mark(3);
            const n = read(path);
            switch (path) {
                0 => break :out @intCast(n),
                1 => {
                    mark(2);
                    break :out @intCast(n + 5);
                },
                2 => return error.Bad,
                else => |v| return v + 20,
            }
        };
        mark(4);
        return x;
    }
    pub fn start() u8 {
        const n = work(0) catch 8;
        if (events != 1346) return 0;
        return n;
    }
}.start, 11 };

pub const case_4637 = .{ struct {
    fn replace(dst: *[2]u8, src: *const [2]u8) void {
        dst.* = src.*;
    }
    pub fn main() u8 {
        var a = [_:7]u8{ 1, 21 };
        const saved = a[0..].*;
        a[1] = 30;
        replace(&a, &saved);
        a[0] = 18;
        return saved[0] + a[1] + saved[2] + a[2] + a[0];
    }
}.main, 54 };

pub const case_4638 = .{ struct {
    const base = 29;
    const expected = 34;
    pub fn start() u8 {
        const R = struct { a: u8 = base, b: u8 };
        const r = R{ .b = 5 };
        if (r.a + r.b != expected) @compileError("lost constant");
        var changed = r;
        changed.b = 7;
        return changed.a + changed.b;
    }
}.start, 36 };

pub const case_4639 = .{ struct {
    fn read(x: u8) error{Bad}!u8 {
        const State = struct {
            var n: u8 = 0;
        };
        State.n += x;
        if (x == 0) return error.Bad;
        return State.n;
    }
    fn apply(f: *const fn (u8) error{ Absent, Bad }!u8, x: u8) u8 {
        return f(x) catch |e| switch (e) {
            error.Bad => 2,
            error.Absent => 90,
        };
    }
    pub fn start() u8 {
        _ = read(30) catch unreachable;
        return apply(read, 10) + apply(read, 0);
    }
}.start, 42 };

pub const case_4640 = .{ struct {
    fn finish(count: *u8) void {
        count.* += 5;
    }
    fn poll(enabled: bool, input: u8) u8 {
        var count: u8 = 1;
        if (enabled) attempt: {
            var n = input;
            while (true) {
                switch (n) {
                    0 => {
                        finish(&count);
                        break :attempt;
                    },
                    1 => {
                        count += 2;
                        n -= 1;
                        continue;
                    },
                    else => return 17,
                }
            }
        }
        return count + 10;
    }
    pub fn start() u8 {
        if (poll(false, 0) != 11) return 1;
        if (poll(true, 0) != 16) return 2;
        if (poll(true, 1) != 18) return 3;
        return poll(true, 2);
    }
}.start, 17 };

pub const case_4641 = .{ struct {
    const Node = struct { next: ?*Node = null, value: u8 };
    var a = Node{ .value = 3 };
    var b = Node{ .value = 7 };
    fn sum(heads: Heads) u8 {
        var total: u8 = 0;
        for ([_]?*Node{ heads.left, null, heads.right }) |first| {
            var it = first;
            while (it) |node| {
                it = node.next;
                total += node.value;
            }
        }
        return total;
    }
    pub fn start() u8 {
        return sum(.{ .left = &a, .right = &b });
    }
    const Heads = struct { left: ?*Node, right: ?*Node };
}.start, 10 };

pub const case_4642 = .{ struct {
    const Node = struct { next: ?*Node = null, value: u8 };
    const Box = struct { pad: usize, state: State };
    var node = Node{ .value = 43 };
    fn first(b: *const Box) ?*Node {
        return @atomicLoad(?*Node, &b.state.head, .acquire);
    }
    pub fn start() u8 {
        const b = Box{ .pad = 0, .state = .{ .spare = null, .head = &node } };
        const p = first(&b) orelse return 1;
        return p.value;
    }
    const State = struct { spare: ?*Node, head: ?*Node };
}.start, 43 };

pub const case_4643 = .{ struct {
    fn update(out: *u32, n: u32) u8 {
        out.* = n;
        return 5;
    }
    inline fn consume(args: anytype) u8 {
        return update(args[0], args[1]);
    }
    inline fn put(args: anytype, bytes: []u8) u8 {
        const Args = @TypeOf(args);
        const Instance = struct {
            header: usize,
            args: Args,
            fn entry(raw: usize) callconv(.c) u8 {
                const self = @as(*@This(), @ptrFromInt(raw));
                return consume(self.args);
            }
        };
        const p: *Instance = @ptrCast(@alignCast(&bytes[0]));
        p.* = .{ .header = 9, .args = args };
        return Instance.entry(@intFromPtr(p));
    }
    pub fn start() u8 {
        var bytes: [16]u8 align(8) = undefined;
        var n: u32 = 0;
        const out: *u32 = &n;
        const result = put(.{ out, @as(u32, 37) }, &bytes);
        return result + @as(u8, @intCast(n));
    }
}.start, 42 };

pub const case_4644 = .{ struct {
    const Item = enum {
        empty,
        first,
        second,
        forbidden,
        fn get(self: Item) ?Item {
            if (self == .forbidden) unreachable;
            return if (self == .empty) null else self;
        }
        fn fallback(a: Item, b: Item) Item {
            if (a != .empty or b != .empty) unreachable;
            return .empty;
        }
    };
    fn choose(a: Item, b: Item) Item {
        return a.get() orelse b.get() orelse .fallback(a, b);
    }
    pub fn start() u8 {
        if (choose(.first, .forbidden) != .first) return 1;
        if (choose(.empty, .second) != .second) return 2;
        if (choose(.empty, .empty) != .empty) return 3;
        return 42;
    }
}.start, 42 };

pub const case_4645 = .{ struct {
    fn first() error{First}!void {
        return error.First;
    }
    fn second() error{Second}!void {
        return error.Second;
    }
    fn read(n: u8) u8 {
        _ = switch (n) {
            0 => first(),
            1 => second(),
            else => {},
        } catch |err| {
            return if (err == error.First) 30 else 10;
        };
        return 2;
    }
    pub fn start() u8 {
        if (read(0) != 30 or read(1) != 10 or read(2) != 2) return 0;
        return 42;
    }
}.start, 42 };

pub const case_4646 = .{ struct {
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

pub const case_4647 = .{ struct {
    fn read(t: anytype) u8 {
        if (@TypeOf(t[0]) != f80 or @TypeOf(t[1]) != f128) return 1;
        if (@as(u80, @bitCast(t[0])) != 0x8000_0000000000000000) return 2;
        if (@as(u128, @bitCast(t[1])) != 0x7fff800000000001_0123456789abcdef) return 3;
        return 42;
    }
    fn forward(t: anytype) u8 {
        return read(t);
    }
    fn pack(a: f80, b: f128) u8 {
        return forward(.{ a, b });
    }
    pub fn answer() u8 {
        return pack(-0.0, @bitCast(@as(u128, 0x7fff800000000001_0123456789abcdef)));
    }
}.answer, 42 };

pub const case_4648 = .{ struct {
    fn file() void {}
    const Outer = struct {
        fn file() void {}
    };
    fn address(ptr: *const anyopaque) usize {
        return @intFromPtr(ptr);
    }
    pub fn start() u8 {
        const S = struct {
            fn a(_: ?struct { x: u8 }) void {}
            fn b(_: error{}!struct { x: u8 }) void {}
            fn packedPtr(_: *packed struct { x: u8 }) void {}
            fn nested(_: *struct { x: *packed struct { x: u8 } }) void {}
        };
        const a: *const anyopaque = &S.a;
        const b: *const anyopaque = &S.b;
        const c: *const anyopaque = &file;
        const fp: *const fn () void = &file;
        const alias: *const anyopaque = fp;
        const other: *const anyopaque = &Outer.file;
        if (a == b or c == a) return 1;
        if (@intFromPtr(a) != @intFromPtr(&S.a)) return 2;
        if (c != alias or c == other) return 3;
        if (address(&S.packedPtr) == address(&S.nested)) return 4;
        return 42;
    }
}.start, 42 };

pub const case_4649 = .{ struct {
    const Pair = struct { id: u8, value: u64 };
    var trace: u32 = 0;
    fn make(id: u8) Pair {
        trace = trace * 10 + id;
        return .{ .id = id, .value = @as(u64, id) * 10000000000 };
    }
    pub fn start() u8 {
        var pairs: [2]Pair = undefined;
        pairs = .{ make(3), make(7) };
        if (trace != 37) return 1;
        if (pairs[0].id != 3 or pairs[0].value != 30000000000) return 2;
        if (pairs[1].id != 7 or pairs[1].value != 70000000000) return 3;
        return 42;
    }
}.start, 42 };

pub const case_4650 = .{ struct {
    fn f(x: anytype) @TypeOf(x) {
        return x;
    }
    pub fn start() u8 {
        return f(3);
    }
}.start, 3 };

pub const case_4651 = .{ struct {
    const Item = struct { uri: []const u8, n: u32 };
    const Open = struct { doc: Item, k: u32 };
    fn ParamsType(comptime m: []const u8) type {
        if (m[0] == 'e') return void;
        return Open;
    }
    fn show(ptr: *const anyopaque, comptime m: []const u8) u32 {
        const p: *const ParamsType(m) = @ptrCast(@alignCast(ptr));
        return p.doc.n + p.k + @as(u32, @intCast(p.doc.uri.len));
    }
    fn send(total: *u32, comptime m: []const u8, params: ParamsType(m)) void {
        if (m[0] == 'e') {
            total.* += 1;
        } else total.* += show(@ptrCast(&params), m);
    }
    pub fn start() u8 {
        var t: u32 = 0;
        const uri: []const u8 = "abc";
        send(&t, "exit", {});
        send(&t, "open", .{ .doc = .{ .uri = uri, .n = 30 }, .k = 8 });
        return @intCast(t);
    }
}.start, 42 };

pub const case_4652 = .{ struct {
    fn Cell(comptime T: type) type {
        return extern struct {
            raw: T,
            const Self = @This();
            fn init(v: T) Self {
                return .{ .raw = v };
            }
            inline fn change(self: *Self, v: T) T {
                return @atomicRmw(T, &self.raw, .Xchg, v, .seq_cst);
            }
            inline fn read(self: *const Self) T {
                return @atomicLoad(T, &self.raw, .acquire);
            }
        };
    }
    pub fn start() u8 {
        var c = Cell(?*u8).init(null);
        if (c.change(@as(?*u8, @ptrFromInt(3))) != null or c.read() == null) return 4;
        return 42;
    }
}.start, 42 };

pub const case_4653 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            value: T,
            fn has(self: @This(), n: T) bool {
                return self.value == n;
            }
        };
    }
    const box: Box(u8) = .{ .value = 21 };
    pub fn start() u8 {
        return if (comptime box.has(21) and !box.has(1)) 42 else 0;
    }
}.start, 42 };

pub const case_4654 = .{ struct {
    fn check(expected: anyerror, n: anytype) u8 {
        if (expected != error.Empty) return 7;
        return n;
    }
    pub fn start() u8 {
        return check(error.Empty, @as(u8, 3)) * 10 + check(error.Short, @as(u8, 5));
    }
}.start, 37 };

pub const case_4655 = .{ struct {
    const Row = [2]u64;
    fn row(n: comptime_int) Row {
        return Row{ n, n + 7 };
    }
    fn Table(comptime values: Row, index: comptime_int) type {
        return struct {
            fn get() u8 {
                return @intCast(values[index]);
            }
        };
    }
    const T = Table(row(35), 1);
    pub fn start() u8 {
        return T.get();
    }
}.start, 42 };

pub const case_4656 = .{ struct {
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
    const B = Make(u8, .{ .mask = 3, .flip = true, .seed = 9 });
}.start, 28 };

pub const case_4657 = .{ struct {
    pub fn start() u8 {
        const xs: []const u8 = &.{ 1, 42 };
        const p: [*]const u8 = @alignCast(xs.ptr);
        return p[1];
    }
}.start, 42 };

pub const case_4658 = .{ struct {
    const Index = enum(u32) { item = 12, _ };
    const Count = packed struct(u32) { len: u31, present: bool };
    const Data = union { pair: struct { Index, Count }, raw: u64 };
    pub fn start() u32 {
        const data = Data{ .pair = .{ .item, Count{ .len = 30, .present = true } } };
        const first, const second = data.pair;
        return if (second.present) @backingInt(first) + second.len else 0;
    }
}.start, 42 };

pub const case_4659 = .{ struct {
    const Outer = struct {
        buf: struct {
            n: u16,
            counts: [30]u16,
            pub const reset: @This() = .{ .n = 7, .counts = @splat(8) };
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
}.start, 15 };

pub const case_4660 = .{ struct {
    const R = extern struct { n: u32 };
    const U = extern union { r: R, word: u32 };
    fn addr(p: ?*R) usize {
        return @intFromPtr(p);
    }
    pub fn start() u8 {
        var u: U = undefined;
        u.word = 42;
        return @intFromBool(addr(&u.r) == @intFromPtr(&u));
    }
}.start, 1 };

pub const case_4661 = .{ struct {
    fn Alpha(comptime T: type) type {
        return packed struct { a: T };
    }
    const A = Alpha(u8);
    const U = union(enum) { alpha: []A, other: u8 };
    const V = union(enum) { alpha: A, other: u8 };
    fn read(v: V) u8 {
        switch (v) {
            inline .alpha => |px| {
                const T = @TypeOf(px);
                var arr: [2]T = @splat(px);
                const u: U = @unionInit(U, "alpha", &arr);
                return u.alpha[1].a;
            },
            else => return 0,
        }
    }
    pub fn probe() u8 {
        return read(.{ .alpha = .{ .a = 42 } });
    }
}.probe, 42 };

pub const case_4662 = .{ struct {
    pub fn probe() u8 {
        const P = packed struct {
            lo: u63,
            x: u8,
            hi: u1,
            var a: @This() = undefined;
            var b: @This() = undefined;
        };
        P.a.x = 213;
        return P.a.x;
    }
}.probe, 213 };

pub const case_4663 = .{ struct {
    const E = enum { x };
    fn check(e: E) void {
        while (true) {
            if (e == E.x) {
                break;
            }
            @compileError("unreachable");
        }
    }
    pub fn start() u8 {
        check(.x);
        return 42;
    }
}.start, 42 };

pub const case_4664 = .{ struct {
    fn Table(comptime T: type) type {
        return struct { values: [2]T };
    }
    const Item = struct { n: ?[]const u8 };
    const all = blk: {
        var ac: Table(Item) = undefined;
        ac.values[1] = .{ .n = "x*" };
        break :blk ac;
    };
    fn items() []const Item {
        return all.values[1..];
    }
    const Rule = union(enum) { again, first, last };
    fn count(r: Rule) usize {
        const view = loop: switch (r) {
            .again => continue :loop .first,
            .first => items(),
            .last => {
                break :loop all.values[0..];
            },
        };
        return view.len;
    }
    pub fn start() u32 {
        if (count(.again) != 1 or count(.last) != 2) return 2;
        const x = items();
        if (x.len != 1) return 1;
        return x[0].n.?[1];
    }
}.start, 42 };

pub const case_4665 = .{ struct {
    const Handle = struct { ctx: *anyopaque };
    const Out = struct { n: u8, saved: []const u8 };
    pub fn start() u8 {
        var out = Out{ .n = 0, .saved = "" };
        run(.{ .ctx = &out }, true);
        return out.n;
    }
    fn run(h: Handle, flag: bool) void {
        const row = if (flag) [3]u8{ 1, 42, 3 } else [3]u8{ 4, 5, 6 };
        for (0..2) |_| take(row, h);
    }
    fn take(row: [3]u8, h: Handle) void {
        const out: *Out = @ptrCast(@alignCast(h.ctx));
        out.n = row[1];
    }
}.start, 42 };

pub const case_4666 = .{ struct {
    const unused = 5;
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

pub const case_4667 = .{ struct {
    const Item = struct { n: u8 };
    const Box = struct { item: Item };
    fn read(n: u8) error{ Missing, Bad }!Item {
        if (n == 0) return error.Missing;
        if (n == 1) return error.Bad;
        return .{ .n = n };
    }
    fn check(n: u8) u8 {
        var box = Box{ .item = .{ .n = 7 } };
        search: {
            box.item = read(n) catch |err| switch (err) {
                error.Missing, error.Bad => break :search,
            };
            return box.item.n + 10;
        }
        return box.item.n;
    }
    pub fn start() u8 {
        return check(0) + check(1) + check(3);
    }
}.start, 27 };

pub const case_4668 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            entries: *const Entries = &empty,
            const Entries = struct { values: [*]const T, len: u32 };
            const values = [0]T{};
            const empty = Entries{ .values = &values, .len = 0 };
        };
    }
    fn F(comptime T: type) type {
        return *const fn (u8) error{Bad}!T;
    }
    inline fn fill(comptime T: type) Table(F(T)) {
        comptime {
            return Table(F(T)){};
        }
    }
    pub fn start() u8 {
        const m = fill(u8);
        return if (m.entries.len == 0) 42 else 1;
    }
}.start, 42 };

pub const case_4669 = .{ struct {
    pub fn start() u8 {
        return comptime blk: {
            var x: [3]packed struct { a: u8, b: void } = undefined;
            x[2] = .{ .a = 19, .b = {} };
            x[1] = .{ .a = 5, .b = {} };
            break :blk x[2].a - x[1].a;
        };
    }
}.start, 14 };

pub const case_4670 = .{ struct {
    fn callback(_: u8, _: u16, _: u16) !void {}
    fn Tail(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var types: [params.len - 1]type = undefined;
        inline for (1..params.len) |i| types[i - 1] = params[i].?;
        return @Tuple(&types);
    }
    fn width(comptime f: anytype, args: Tail(@TypeOf(f))) u8 {
        return @intCast(args[0] + args[1] + @sizeOf(@TypeOf(args[0])));
    }
    pub fn start() u8 {
        return width(callback, .{ 30, 8 });
    }
}.start, 40 };

pub const case_4671 = .{ struct {
    const Value = union(enum) { empty, real: f128 };
    fn read(v: Value) u8 {
        return if (v.real == 1.5) 17 else if (v.real == -2.5) 25 else 1;
    }
    pub fn start() u8 {
        return read(.{ .real = 1.5 }) + read(.{ .real = -2.5 });
    }
}.start, 42 };

pub const case_4672 = .{ struct {
    fn choose(n: u8, fallback: []const u8) ?[]const u8 {
        return inline for (0..2) |i| {
            if (n == i) break null;
        } else fallback;
    }
    pub fn start() u8 {
        if (choose(1, "x") != null) return 1;
        const some = choose(2, "") orelse return 2;
        if (some.len != 0) return 3;
        return 42;
    }
}.start, 42 };

pub const case_4673 = .{ struct {
    const Location = struct { column: u64, file: []const u8 };
    const Other = struct { column: u64, file: []const u8 };
    const Symbol = struct { location: ?Location };
    pub fn start() u8 {
        var buf: [2]Symbol = undefined;
        buf[0] = Symbol{ .location = null };
        buf[1] = Symbol{ .location = .{ .column = 319, .file = "abc" } };
        if (buf[0].location != null) return 1;
        const loc = buf[1].location orelse return 2;
        buf[1] = Symbol{ .location = null };
        if (buf[1].location != null or loc.column != 319) return 3;
        return loc.file[1];
    }
}.start, 98 };

pub const case_4674 = .{ struct {
    const expected = 4;
    fn width(comptime T: type) u8 {
        return @sizeOf(T);
    }
    pub fn start() u8 {
        const Local = struct {
            const Self = @This();
            comptime {}
            const Word = struct { x: u32 };
            fn read() u8 {
                return width(Self.Word) + @sizeOf(@This().Word);
            }
            comptime {
                if (@sizeOf(Word) != expected) @compileError("wrong width");
            }
        };
        return Local.read();
    }
}.start, 8 };

pub const case_4675 = .{ struct {
    const U = union(enum) { leaf: u8, link: *U, skip, bad };
    fn find(u: *U) ?*U {
        return switch (u.*) {
            .leaf => u,
            .link => |child| {
                if (child == u) {
                    return null;
                } else {
                    return find(child);
                }
            },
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

pub const case_4676 = .{ struct {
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
        for (0..2) |_| {
            var v = View{ .items = input };
            for (0..2) |i| {
                if (i == 1) return v.items;
                if (i == 0) v.set(input) catch return input;
            }
        }
        return input;
    }
}.start, 33 };

pub const case_4677 = .{ struct {
    fn leaf() u8 {
        return 4;
    }
    fn mid() u8 {
        return leaf();
    }
    inline fn add(n: u8) u8 {
        const a = comptime mid();
        return n + a;
    }
    pub fn start() u8 {
        return add(38);
    }
}.start, 42 };

pub const case_4678 = .{ struct {
    fn scan(x: ?u8) u8 {
        const result: u8 = blk: {
            if (x) |n| {
                const limit = n + 1;
                if (limit < 20) {
                    const score = limit * 2;
                    if (score > 10) {
                        break :blk score;
                    }
                }
            }
            break :blk 2;
        };
        return result;
    }
    pub fn start() u8 {
        return scan(null) + scan(20) + scan(4) + scan(17);
    }
}.start, 42 };

pub const case_4679 = .{ struct {
    const Kind = enum { first, last };
    const Config = struct { limit: usize };
    fn Table(comptime config: Config) type {
        return struct {
            const bound = config.limit;
            const Index = @Int(.unsigned, config.limit);
            const Entry = struct {
                n: [bound]usize,
                fn data(self: *Entry, i: Index, kind: Kind) *[bound]usize {
                    self.n[i] = @backingInt(kind);
                    return &self.n;
                }
            };
            fn read(ptr: *[bound]usize) usize {
                return ptr.len * 10 + ptr[1];
            }
            fn run(_: @This()) usize {
                var e: Entry = undefined;
                return read(e.data(1, .last));
            }
        };
    }
    pub fn start() usize {
        const t: Table(.{ .limit = 5 }) = .{};
        return t.run();
    }
}.start, 51 };

pub const case_4680 = .{ struct {
    fn Result(comptime T: type) type {
        return error{ Mid, Big }!T;
    }
    noinline fn get(comptime T: type, k: u32) Result(T) {
        if (k > 9) return error.Big;
        return 7;
    }
    pub fn start() u8 {
        const saved = get(u8, 10);
        return if (saved) |x| x else |e| if (e == error.Big) 42 else 3;
    }
}.start, 42 };

pub const case_4681 = .{ struct {
    const Row = struct { n: u32 };
    const Table = struct {
        rows: []const Row,
        fn init(rows: []const Row) Table {
            return .{ .rows = rows };
        }
        fn get(t: Table, i: usize) ?Row {
            if (i >= t.rows.len) return null;
            return t.rows[i];
        }
        fn number(t: Table, i: usize) ?usize {
            if (i >= t.rows.len) return null;
            return t.rows[i].n;
        }
    };
    const a: Table = .init(&.{ .{ .n = 21 }, .{ .n = 42 } });
    fn select(i: usize) u32 {
        switch (i) {
            a.number(1).? => return 42,
            else => return 0,
        }
    }
    pub fn start() u32 {
        const row = comptime a.get(1).?;
        if ((comptime a.number(0).?) != 21) return 1;
        return select(row.n);
    }
}.start, 42 };

pub const case_4682 = .{ struct {
    const Location = struct { file: []const u8 };
    const Symbol = struct { name: ?[]const u8, location: ?Location };
    fn measure(items: anytype) usize {
        const info = @typeInfo(@TypeOf(items)).pointer;
        const T = info.child;
        const bytes: []u8 = @ptrCast(items);
        @memset(bytes, undefined);
        if (bytes.len != items.len * @sizeOf(T)) return 0;
        return bytes.len + @alignOf(info.child);
    }
    fn lend(items: []Symbol) usize {
        return measure(items);
    }
    pub fn start() usize {
        var a: [2]Symbol = undefined;
        const items: []Symbol = &a;
        return measure(items);
    }
}.start, 88 };

pub const case_4683 = .{ struct {
    const P = struct { x: u8 };
    const Q = struct { y: u16, z: u8 = 1 };
    const U = union(enum) { p: P, q: Q, r: u32, s: []const u8, t: []const P, u: ?u32 };
    fn total(comptime T: type) u32 {
        var n: u32 = 0;
        const info = @typeInfo(T).@"union";
        inline for (info.field_names, info.field_types) |name, F| n += @as(u32, name.len) + @sizeOf(F);
        return n;
    }
    pub fn start() u32 {
        return total(U) - 13;
    }
}.start, 42 };

pub const case_4684 = .{ struct {
    const P = struct { a: u32, b: u32 };
    const U = union(enum) { n: u8, pair: P, other: void };
    const Row = struct { a: u8, payload: ?U, z: u8 };
    fn convert(n: u8) error{Bad}!U {
        if (n == 0) return error.Bad;
        if (n == 1) return .{ .pair = .{ .a = 3, .b = 4 } };
        return .{ .n = n };
    }
    inline fn build(c: ?u8) error{Bad}!Row {
        return .{ .a = 1, .payload = if (c) |p| try convert(p) else null, .z = 9 };
    }
    fn check(c: ?u8) u8 {
        const row = build(c) catch return 100;
        if (row.a != 1 or row.z != 9) return 200;
        const u = row.payload orelse return 50;
        return switch (u) {
            .n => |v| v,
            .pair => |p| @intCast(p.a + p.b),
            .other => 0,
        };
    }
    pub fn start() u8 {
        if (check(null) != 50) return 1;
        if (check(0) != 100) return 2;
        if (check(1) != 7) return 3;
        return check(42);
    }
}.start, 42 };

pub const case_4685 = .{ struct {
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
        work(.{ .recover = 1 }) catch return 1;
        if (events != 1234679) return 2;
        return 42;
    }
}.start, 42 };

pub const case_4686 = .{ struct {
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
    const file: [4]u8 = .{ 7, 20, 22, 10 };
}.start, 42 };

pub const case_4687 = .{ struct {
    fn accept(n: u8) !bool {
        if (n == 0) return error.Bad;
        return n > 1;
    }
    inline fn sum(xs: []const u8) !u8 {
        var n: u8 = 0;
        for (xs) |x| {
            if (!(try accept(x))) continue;
            n += x;
        }
        return n;
    }
    fn run(xs: []const u8) u8 {
        return sum(xs) catch 2;
    }
    pub fn start() u8 {
        return run("\x01\x28") + run("\x03\x00\x04");
    }
}.start, 42 };

pub const case_4688 = .{ struct {
    fn check(comptime T: type, a: T, b: T) bool {
        const Tag = @typeInfo(T).@"union".tag_type.?;
        if (@as(Tag, a) != @as(Tag, b)) return false;
        switch (a) {
            inline else => |payload, tag| return payload == @field(b, @tagName(tag)),
        }
    }
    inline fn pair(a: anytype, b: anytype) bool {
        return check(@TypeOf(a, b), a, b);
    }
    pub fn start() u8 {
        const U = union(enum) { a: void, b: void, c: comptime_int };
        return @intFromBool(pair(U{ .a = {} }, .a) and !pair(U{ .a = {} }, .b));
    }
}.start, 1 };

pub const case_4689 = .{ struct {
    const Point = struct { x: u8, y: u8 };
    fn Store(comptime T: type) type {
        return struct {
            pub const Item = T;
            pub const Entry = struct { data: Item };
            pub const Pair = struct {
                entry: Entry,
                pub fn make(x: u8) Pair {
                    return .{ .entry = .{ .data = .{ .x = x, .y = 7 } } };
                }
            };
        };
    }
    pub fn start() u8 {
        const S = Store(Point);
        const pair = S.Pair.make(35);
        return pair.entry.data.x - pair.entry.data.y;
    }
}.start, 28 };

pub const case_4690 = .{ struct {
    pub fn start() u8 {
        if (@TypeOf(if (true) @panic("stop") else {}) != noreturn) return 1;
        if (@TypeOf(if (false) @panic("stop") else {}) != void) return 2;
        if (@TypeOf(@breakpoint()) != void) return 3;
        return 42;
    }
}.start, 42 };

pub const case_4691 = .{ struct {
    const Owner = struct { n: u8 };
    fn Box(comptime T: type) type {
        return struct { owner: *Owner, value: T };
    }
    fn get(p: *Owner, fail: bool) error{Bad}!*Owner {
        if (fail) return error.Bad;
        return p;
    }
    fn read(p: *Owner, fail: bool) error{Bad}!u8 {
        const b = Box(u8){ .owner = try get(p, fail), .value = 10 };
        return b.owner.n + b.value;
    }
    pub fn start() u8 {
        var owner = Owner{ .n = 32 };
        if (read(&owner, true)) |_| return 1 else |_| {}
        return read(&owner, false) catch return 2;
    }
}.start, 42 };

pub const case_4692 = .{ struct {
    fn change(ctx: anytype) void {
        mutate(ctx);
    }
    fn mutate(ctx: anytype) void {
        if (ctx.longer(1, 0)) ctx.move(0, 1);
    }
    fn Box(comptime V: type) type {
        return struct {
            const Context = struct {
                keys: [][]const u8,
                vals: []V,
                pub fn longer(c: @This(), a: usize, b: usize) bool {
                    return c.keys[a].len > c.keys[b].len;
                }
                pub fn move(c: @This(), a: usize, b: usize) void {
                    c.vals[a] = c.vals[b];
                }
            };
            inline fn read() u8 {
                comptime {
                    const names = @typeInfo(V).@"enum".field_names;
                    var keys: [names.len][]const u8 = names[0..names.len].*;
                    var vals: [names.len]V = undefined;
                    for (&vals, @typeInfo(V).@"enum".field_values) |*x, i| x.* = @fromBackingInt(@intCast(i));
                    change(Context{ .keys = &keys, .vals = &vals });
                    return @backingInt(vals[0]);
                }
            }
        };
    }
    pub fn start() u8 {
        const E = @Enum(u8, .exhaustive, &.{ "red", "green", "blue" }, &.{ 3, 7, 12 });
        return Box(E).read();
    }
}.start, 7 };

pub const case_4693 = .{ struct {
    var log: u32 = 0;
    fn mark(n: u32) void {
        log = log * 10 + n;
    }
    fn check(ok: bool) void {
        mark(if (ok) 4 else 5);
    }
    fn run(n: u32) error{Failed}!u32 {
        defer mark(9);
        check(7 == switch (n) {
            0 => return error.Failed,
            1, 2 => |v| {
                defer mark(3);
                mark(v);
                return 8;
            },
            3 => @as(u32, 6),
            else => |v| v,
        });
        return 1;
    }
    pub fn start() u32 {
        log = 0;
        const value = run(7) catch 6;
        return log * 10 + value;
    }
}.start, 491 };

pub const case_4694 = .{ struct {
    fn Bits(comptime n: u16) type {
        return packed struct(Mask) {
            const Mask = @Int(.unsigned, n);
            mask: Mask,
        };
    }
    const Row = struct { a: Bits(32), b: Bits(128), c: u32 };
    fn read(x: u128, y: u32) u8 {
        var r: Row = undefined;
        r.c = 2;
        r.a = @bitCast(y);
        r.b = @bitCast(x);
        if (r.b.mask != 0x12345678abcdef000000000000000027) return 4;
        return @intCast(r.a.mask + r.c + @as(u8, @truncate(r.b.mask)));
    }
    pub fn start() u8 {
        return read(0x12345678abcdef000000000000000027, 1);
    }
}.start, 42 };

pub const case_4695 = .{ struct {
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
    const mod = struct {
        const Partial = struct { a: u32, b: ?u32 = null };
        const Whole = struct { a: u32 };
    };
    const Doc = struct {
        const Event = union(enum) { partial: mod.Partial, whole: mod.Whole };
        const Change = struct { n: u32, events: []const Event };
    };
    fn run() error{Full}!u32 {
        var es = [_]Doc.Event{ .{ .partial = .{ .a = 1, .b = 2 } }, .{ .whole = .{ .a = 4 } } };
        var w: W = .{};
        try w.write(Doc.Change{ .n = 1, .events = &es });
        return @intCast(w.n - 4);
    }
    pub fn start() u8 {
        return @intCast(run() catch 1);
    }
}.start, 42 };

pub const case_4696 = .{ struct {
    const S = struct {
        fn make(comptime T: type) fn () type {
            return (struct {
                fn get() type {
                    return T;
                }
            }).get;
        }
    };
    pub fn start() u8 {
        const a = S.make(u16);
        const b = S.make(u64);
        if (a() != u16 or b() != u64) @compileError("wrong capture");
        return @sizeOf(S.make(u32)());
    }
}.start, 4 };

pub const case_4697 = .{ struct {
    const pad: usize = 63;
    const last = ~@as(u64, 0) >> pad;
    const narrow = ~@as(u5, 4) >> 1;
    const signed = ~@as(i5, 4) >> 1;
    const zero = ~@as(u0, 0) >> 0;
    pub fn main() u32 {
        if (last != 1) return 1;
        if (narrow != 13) return 2;
        if (signed != -3) return 3;
        if (zero != 0) return 4;
        return 0;
    }
}.main, 0 };

pub const case_4698 = .{ struct {
    const Address = union(enum) {
        small: u16,
        large: u32,
        pub const Family = @typeInfo(Address).@"union".tag_type.?;
    };
    const Options = struct { family: ?Address.Family = null };
    fn read(o: Options) u8 {
        if (o.family == .small) return 1;
        if (.large == o.family) return 2;
        if (o.family != null) return 3;
        return 0;
    }
    pub fn start() u8 {
        if (read(.{ .family = .small }) != 1 or read(.{ .family = .large }) != 2) return 1;
        return read(.{});
    }
}.start, 0 };

pub const case_4699 = .{ struct {
    fn Result(T: type) type {
        return switch (@typeInfo(T)) {
            .int => u8,
            else => T,
        };
    }
    fn root(x: anytype) Result(@TypeOf(x)) {
        return @sqrt(x);
    }
    pub fn start() u8 {
        const y = root(0.0625);
        if (@TypeOf(y) != comptime_float or y != 0.25) return 1;
        return 42;
    }
}.start, 42 };

pub const case_4700 = .{ struct {
    const enabled = true;
    fn read(ok: bool) error{Bad}![]const u8 {
        if (!ok) return error.Bad;
        return "*";
    }
    fn text(ok: bool) []const u8 {
        return read(ok) catch @panic("missing");
    }
    pub fn start() u8 {
        return text(enabled)[0];
    }
}.start, 42 };

pub const case_4701 = .{ struct {
    const items = [_]u16{ 1, 2, 3, 4, 5, 6, 7 };
    pub fn main() u16 {
        return items[5];
    }
}.main, 6 };

pub const case_4702 = .{ struct {
    const E = enum(u8) { a = 9, b = 42 };
    fn read(T: type, fail: bool) error{Bad}!T {
        if (fail) return error.Bad;
        return .b;
    }
    pub fn start() u8 {
        const v = read(E, false) catch return 1;
        if (v != E.b) return 2;
        _ = read(E, true) catch return @backingInt(v);
        return 3;
    }
}.start, 42 };

pub const case_4703 = .{ struct {
    const Kind = enum { single, double };
    const Item = struct { data: [:0]u8, kind: Kind };
    fn read(a: ?*Item, b: ?*Item) u8 {
        const bytes: [:0]u8, const kind = if (a) |first| .{
            first.data, first.kind,
        } else if (b) |second| .{
            second.data, .double,
        } else return 3;
        bytes[0] += 1;
        return if (kind == .single) bytes[0] else bytes[0] * 2;
    }
    pub fn start() u8 {
        var x = [_:0]u8{8};
        var y = [_:0]u8{14};
        var a: Item = .{ .data = &x, .kind = .single };
        var b: Item = .{ .data = &y, .kind = .single };
        return read(&a, &b) + read(null, &b) + read(null, null);
    }
}.start, 42 };

pub const case_4704 = .{ struct {
    const Handle = struct { ptr: ?*anyopaque };
    const Result = struct { bytes: []const u8, count: u8 };
    pub fn start() u8 {
        const r = wrap(.{ .ptr = null }) catch return 1;
        return r.bytes[1] + r.count;
    }
    fn wrap(h: Handle) error{Busy}!Result {
        var buf = [_]u8{ 7, 19 };
        return try init(h, &buf);
    }
    inline fn init(h: Handle, buf: []u8) error{Busy}!Result {
        if (h.ptr != null) return error.Busy;
        return .{ .bytes = view(buf), .count = buf[0] };
    }
    fn view(buf: []u8) []const u8 {
        _ = buf;
        return "AC";
    }
}.start, 74 };

pub const case_4705 = .{ struct {
    fn mix(t: anytype, v: anytype, x: u8) u8 {
        const p = t[0];
        p[1] = v[0];
        return t[1] + x;
    }
    pub fn start() u8 {
        var a = [_]u8{ 0, 1 };
        const n = mix(.{ &a, @as(u8, 7) }, @Vector(2, u8){ 26, 31 }, 9);
        return n + a[1];
    }
}.start, 42 };

pub const case_4706 = .{ struct {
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
        if (!same(sum, 0) or !same(diff, 340282366920938463463374607431768211455)) return 1;
        if ((comptime add(T, 340282366920938463463374607431768211455, 1)) != 0) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u128, 340282366920938463463374607431768211455, 0, 1);
    }
}.start, 42 };

pub const case_4707 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            values: [*]const T = &empty,
            count: u8 = 42,
            const empty = [0]T{};
        };
    }
    pub fn start() u8 {
        const Item = struct { contents: []const u8 };
        const table = Table(Item){};
        return table.count;
    }
}.start, 42 };

pub const case_4708 = .{ struct {
    fn Box(comptime T: type, comptime value: T) type {
        return struct {
            n: T,
            pub fn init() @This() {
                return .{ .n = value };
            }
        };
    }
    pub fn start() u8 {
        return @intCast(Item.init().n >> 120);
    }
    const Item = Box(u128, 0x07000000000000000000000000000003);
}.start, 7 };

pub const case_4709 = .{ struct {
    fn read(args: anytype) u8 {
        const v = args[0];
        if (v[1] != null) return 1;
        return v[0].?.* * 10 + v[2].?.*;
    }
    pub fn start() u8 {
        const bytes = [_]u8{ 2, 4 };
        const v: @Vector(3, ?*const u8) = [_]?*const u8{ &bytes[1], null, &bytes[0] };
        return read(.{v});
    }
}.start, 42 };

pub const case_4710 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            fn get() u8 {
                return 7;
            }
            const alias = get;
            inline fn add(x: u8) u8 {
                return x + 3;
            }
        };
        var p = &S.alias;
        _ = &p;
        return (&S.add)(p());
    }
}.start, 10 };

pub const case_4711 = .{ struct {
    fn copy(n: u8, value: *u8) anyerror!void {
        if (n == 0) return error.Empty;
        if (n == 1) return error.Small;
        try visit(n - 2, value);
    }
    fn visit(n: u8, value: *u8) anyerror!void {
        copy(n, value) catch |err| {
            value.* = if (err == error.Empty) 40 else if (err == error.Small) 2 else 0;
        };
    }
    fn read(n: u8) u8 {
        var value: u8 = 0;
        copy(n, &value) catch return 1;
        return value;
    }
    pub fn start() u8 {
        return read(2) + read(3);
    }
}.start, 42 };

pub const case_4712 = .{ struct {
    const R = struct { n: u32, neighbor: u8 };
    const U = union { val: R, other: u64 };
    const Q = struct { pad: u64, item: U };
    const Box = struct { inner: Q, count: u64 };
    pub fn start() u8 {
        var box: Box = .{ .count = 1, .inner = make() };
        const p = &box.inner.item;
        p.val.n = 23;
        if (box.count != 1 or box.inner.pad != 3) return 0;
        return @intCast(box.inner.item.val.n + box.inner.item.val.neighbor);
    }
    fn make() Q {
        return .{ .pad = 3, .item = U{ .val = .{ .n = 7, .neighbor = 19 } } };
    }
}.start, 42 };

pub const case_4713 = .{ struct {
    var seen: u8 = 0;
    const U = union(enum) { y: u16, z, x: u8 };
    fn choose(b: u8) u8 {
        const u: U = if (b == 0) .{ .x = 40 } else .{ .y = 5 };
        const result: U = outer: {
            if (b == 2) {
                seen += 1;
                break :outer null;
            }
            break :outer switch (u) {
                .y => |n| blk: {
                    seen += @intCast(n);
                    break :blk null;
                },
                else => u,
            };
        } orelse return 1;
        return result.x;
    }
    pub fn start() u8 {
        return choose(0) + choose(1) + choose(2) + seen;
    }
}.start, 48 };

pub const case_4714 = .{ struct {
    fn handle(h: Handle) Handle {
        return h;
    }
    const Handle = struct { ptr: ?*anyopaque };
    var storage: [8]u8 = undefined;
    var saved: []const u8 = undefined;
    fn alloc(h: Handle, n: usize) error{Bad}![]u8 {
        if (h.ptr != null) return error.Bad;
        return storage[0..n];
    }
    fn get(h: Handle, x: []const u8, y: []const u8) ![]const u8 {
        const result = try join(handle(h), &.{ x, y });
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
}.start, 42 };

pub const case_4715 = .{ struct {
    fn different() u8 {
        return 2;
    }
    fn inner(comptime T: type, a: T, b: T) u8 {
        if (a != b) return different();
        return 40;
    }
    inline fn pair(a: anytype, b: anytype) u8 {
        return inner(@TypeOf(a, b), a, b);
    }
    fn check(comptime A: type) u8 {
        const a = A{ .n = 3 };
        const b = A{ .n = 5 };
        const p: *const A = @fieldParentPtr("marker", &a.marker);
        return pair(&a, p) + pair(&b, p);
    }
    pub fn start() u8 {
        return check(struct { n: u8, marker: void = {} });
    }
}.start, 42 };

pub const case_4716 = .{ struct {
    fn read(comptime T: type, comptime a: T, comptime b: T, xs: [:b]const T) T {
        return xs[xs.len] + a + b;
    }
    pub fn start() u16 {
        return read(u16, 3, 999, &.{8});
    }
}.start, 2001 };

pub const case_4717 = .{ struct {
    const Row = struct {
        pub const size = 90;
    };
    const size = 80;
    fn Make(comptime Container: type) type {
        const n = Container.Row.size;
        return struct {
            pub const width = n;
        };
    }
    pub fn start() usize {
        return Make(A).width;
    }
    const A = struct {
        pub const Row = struct {
            pub const size = 13;
        };
    };
}.start, 13 };

pub const case_4718 = .{ struct {
    const Pair = struct { x: u8, y: u8 };
    const Row = struct { data: Pair, keep: u8 };
    const Table = struct { left: Row, right: Row };
    fn fill(t: *Table, n: u8) void {
        var i: u8 = 0;
        while (i < n) : (i += 1) {
            const p = &@field(t.*, "right");
            p.data = .{ .x = i + 1, .y = i + 5 };
        }
    }
    pub fn start() u8 {
        var t = Table{
            .left = .{ .data = .{ .x = 1, .y = 2 }, .keep = 9 },
            .right = .{ .data = .{ .x = 4, .y = 6 }, .keep = 8 },
        };
        fill(&t, 3);
        if (t.left.data.x != 1 or t.left.data.y != 2 or t.left.keep != 9) return 1;
        if (t.right.keep != 8) return 2;
        return t.right.data.x * 10 + t.right.data.y;
    }
}.start, 37 };

pub const case_4719 = .{ struct {
    const Pair = struct { a: u8, b: u8 };
    fn check(fail: bool) !void {
        if (fail) return error.Bad;
    }
    inline fn choose(first: bool, fail: bool) !u8 {
        const pair = pick: {
            if (first) {
                try check(fail);
                break :pick Pair{ .a = 13, .b = 1 };
            }
            try check(fail);
            break :pick Pair{ .a = 21, .b = 7 };
        };
        return pair.a + pair.b;
    }
    fn run(first: bool, fail: bool) u8 {
        return choose(first, fail) catch 0;
    }
    pub fn start() u8 {
        if (run(true, true) != 0 or run(false, true) != 0) return 0;
        return run(true, false) + run(false, false);
    }
}.start, 42 };

pub const case_4720 = .{ struct {
    const Handle = opaque {};
    const E = error{ Busy, Broken };
    const Box = struct { handle: ?*Handle };
    const Table = struct { open: *const fn ([]const u8) E!*Handle };
    fn Id(comptime T: type) type {
        return T;
    }
    fn create(t: Table, comptime T: type, n: Id(T)) E!Box {
        var data = [_]u8{n};
        _ = &data;
        var box: Box = undefined;
        box.handle = try t.open(&data);
        return box;
    }
    pub fn run() u8 {
        const t = Table{ .open = open };
        const a = create(t, u8, 1) catch return 2;
        if (@intFromPtr(a.handle.?) != 4096) return 3;
        _ = create(t, u8, 0) catch |e| return if (e == error.Busy) 42 else 4;
        return 5;
    }
    fn open(data: []const u8) E!*Handle {
        if (data[0] == 0) return error.Busy;
        return @ptrFromInt(4096);
    }
}.run, 42 };

pub const case_4721 = .{ struct {
    const S = struct { x: u0 };
    pub fn start() u8 {
        const a: anyerror!S = .{ .x = 0 };
        comptime {
            if ((a catch unreachable).x != 0) unreachable;
        }
        comptime {
            var c: anyerror!S = .{ .x = 0 };
            _ = &c;
            if ((c catch unreachable).x != 0) unreachable;
        }
        var b: anyerror!S = .{ .x = 0 };
        if ((b catch return 1).x != 0) unreachable;
        b = error.Bad;
        _ = b catch return 42;
        return 2;
    }
}.start, 42 };

pub const case_4722 = .{ struct {
    inline fn scan(n: u8) u8 {
        var i: u8 = 0;
        while (i < n) : (i += 1) {
            if (n == 1) return 35;
            if (true) unreachable;
        }
        return 7;
    }
    fn run(n: u8) u8 {
        return scan(n);
    }
    pub fn start() u8 {
        return run(0) + run(1);
    }
}.start, 42 };

pub const case_4723 = .{ struct {
    const Case = enum { lower, upper };
    fn digitChar(x: u8, case: Case) u8 {
        return switch (x) {
            0...9 => x + '0',
            10...35 => x + ((if (case == .upper) @as(u8, 'A') else @as(u8, 'a')) - 10),
            else => unreachable,
        };
    }
    fn last(value: anytype, base: u8, case: Case) u8 {
        const info = @typeInfo(@TypeOf(value)).int;
        const bits = comptime @max(info.bits, 8);
        const U = @Int(.unsigned, bits);
        const magnitude: U = @abs(value);
        return digitChar(@intCast(magnitude % base), case);
    }
    pub fn start() u8 {
        if (last(@as(i16, -32768), 10, .lower) != '8') return 1;
        if (last(@as(u4, 15), 16, .upper) != 'F') return 2;
        return last(@as(u8, 26), 16, .lower);
    }
}.start, 97 };

pub const case_4724 = .{ struct {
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
            const I = if (@bitSizeOf(Word) <= 16) u32 else Word;
        };
    }
    const A = Make(u8);
    const B = Make(u16);
    pub fn start() u8 {
        return A.read() + B.read();
    }
}.start, 66 };

pub const case_4725 = .{ struct {
    const Parent = @This();
    id: u32,
    fn read(comptime T: type, items: []const T) u32 {
        return items[1].parent.id + items[1].tag;
    }
    pub fn main() u32 {
        const Item = struct {
            parent: Parent,
            tag: u8,
            fn update(n: u32, items: []@This()) void {
                for (items) |*item| item.parent.id += n;
            }
        };
        var items: [2]Item = undefined;
        items[1] = .{ .parent = .{ .id = 34 }, .tag = 3 };
        Item.update(5, items[1..]);
        return read(Item, &items);
    }
}.main, 42 };

pub const case_4726 = .{ struct {
    fn from() *align(16) const [3]u16 {
        return @ptrFromInt(32);
    }
    pub fn start() usize {
        const p = from();
        if (@TypeOf(p) != *align(16) const [3]u16) return 1;
        return @intFromPtr(p) + p.len;
    }
}.start, 35 };

pub const case_4727 = .{ struct {
    const Pair = [2]u64;
    fn Box(comptime pair: Pair) type {
        return struct {
            const Self = @This();
            values: Pair,
            total: u128 = (1 << 80) | 23,
            pub fn init() Self {
                return .{ .values = pair };
            }
        };
    }
    const seed = Pair{ 4, 7 };
    const A = Box(seed);
    pub fn start() u8 {
        const a = A.init();
        if (a.total != 0x100000000000000000017) return 0;
        return @intCast(a.values[0] + 2 * a.values[1]);
    }
}.start, 18 };

pub const case_4728 = .{ struct {
    const Reason = union(enum) { missing, invalid: usize };
    const Parsed = union(enum) { ok, failure: Reason };
    fn parse(n: usize) error{Bad}!Parsed {
        if (n == 0) return error.Bad;
        if (n == 1) return .ok;
        if (n == 2) return .{ .failure = .missing };
        return .{ .failure = .{ .invalid = n + 10 } };
    }
    fn read(n: usize) usize {
        const p = parse(n) catch |err| switch (err) {
            error.Bad => return 5,
        };
        switch (p) {
            .ok => return 7,
            .failure => |r| switch (r) {
                .missing => return 9,
                .invalid => |i| return i,
            },
        }
    }
    pub fn start() usize {
        return read(0) + 2 * read(1) + 3 * read(2) + 4 * read(3);
    }
}.start, 98 };

pub const case_4729 = .{ struct {
    fn f(x: u24) u24 {
        return x *| 2;
    }
    pub fn start() u32 {
        return f(1);
    }
}.start, 2 };

pub const case_4730 = .{ struct {
    const A = enum(u8) { write = 42 };
    const B = enum(u8) { write = 42 };
    fn take(x: A) u8 {
        return @backingInt(x);
    }
    inline fn pass(x: A) u8 {
        return take(x);
    }
    pub fn start() u8 {
        return pass(.write);
    }
}.start, 42 };

pub const case_4731 = .{ struct {
    pub fn main() i16 {
        const a = [_:-17]i16{};
        return a[0] + 20;
    }
}.main, 3 };

pub const case_4732 = .{ struct {
    fn Items(comptime items: []const u8) type {
        var n: usize = 0;
        for (items) |_| n += 1;
        var types: [n]type = undefined;
        types[0] = u8;
        return @Tuple(&types);
    }
    fn make(comptime items: []const u8, x: u8) Items(items) {
        var res: Items(items) = undefined;
        res[0] = x;
        return res;
    }
    pub fn start() u8 {
        return make("a", 42)[0];
    }
}.start, 42 };

pub const case_4733 = .{ struct {
    const Store = struct {
        const Reader = struct {
            const Open = error{Missing};
            const Read = error{Empty};
        };
        const Item = struct {
            const Failure = Reader.Open || Reader.Read;
            fn read() Failure!void {
                return error.Empty;
            }
        };
    };
    pub fn start() u8 {
        Store.Item.read() catch |err| switch (err) {
            error.Missing => return 11,
            error.Empty => return 42,
        };
        return 0;
    }
}.start, 42 };

pub const case_4734 = .{ struct {
    fn check(p: [*]align(8) u8, i: usize, comptime P: type) usize {
        if (@TypeOf(&p[0]) != *align(8) u8) return 1;
        if (@TypeOf(&p[i]) != P) return 2;
        return @intFromPtr(&p[i]) - @intFromPtr(p);
    }
    pub fn start() usize {
        var buf: [4]u8 align(8) = undefined;
        return check(&buf, 3, *align(1) u8);
    }
}.start, 3 };

pub const case_4735 = .{ struct {
    const Node = struct { x: u8 };
    fn Wrap(comptime T: type) type {
        return struct {
            fn get(n: T) u8 {
                return n[0].x;
            }
        };
    }
    pub fn start() u8 {
        const n = Node{ .x = 43 };
        return Wrap([]const Node).get(&.{n});
    }
}.start, 43 };

pub const case_4736 = .{ struct {
    const R = struct {
        x: u16,
        _: void align(8) = {},
        fn at() *R {
            return @ptrFromInt(40);
        }
    };
    pub fn start() usize {
        return @intFromPtr(R.at());
    }
}.start, 40 };

pub const case_4737 = .{ struct {
    pub fn start() u8 {
        const a: @Vector(2, usize) = .{ 4, 0 };
        const p: @Vector(2, [*c]u32) = @ptrFromInt(a);
        const b = @intFromPtr(p);
        return @intFromBool(b[0] != 4 or b[1] != 0);
    }
}.start, 0 };

pub const case_4738 = .{ struct {
    fn check(comptime S: type, n: S, comptime D: type, expected: D) u8 {
        const x: D = @intCast(n);
        return @intFromBool(x == expected);
    }
    pub fn start() u8 {
        return check(i140, -64, i7, -64);
    }
}.start, 1 };

pub const case_4739 = .{ struct {
    fn count(args: anytype) usize {
        return args[0];
    }
    inline fn name(args: anytype) *const [count(args):0]u8 {
        comptime {
            var buf: [count(args):0]u8 = undefined;
            buf[0] = 'x';
            buf[1] = 'y';
            const final = buf;
            return &final;
        }
    }
    fn Make(comptime n: usize) type {
        var names: [n][]const u8 = undefined;
        for (&names) |*item| item.* = name(.{@as(usize, 2)});
        return @Struct(.@"extern", null, &names, &@splat(u32), &@splat(.{}));
    }
    pub fn start() usize {
        return @sizeOf(Make(1));
    }
}.start, 4 };

pub const case_4740 = .{ struct {
    const Key = union(enum) { first, second };
    const Other = union(enum) { first, second };
    const Node = struct { x: u8 };
    const F = fn (Key, *Node) anyerror!Node;
    fn apply(f: F, k: Key, n: *Node) !u8 {
        const r = try f(k, n);
        return r.x;
    }
    pub fn start() u8 {
        var n = Node{ .x = 43 };
        if ((apply(get, .second, &n) catch 44) != 44) return 1;
        return apply(get, .first, &n) catch 2;
    }
    fn get(k: Key, n: *Node) !Node {
        if (k == .second) return error.Bad;
        return n.*;
    }
}.start, 43 };

pub const case_4741 = .{ struct {
    const Reader = struct {
        bias: u8,
        fn read(self: Reader, out: *u8, bytes: *const [16]u8) void {
            out.* = self.bias + bytes[0] + bytes[15];
        }
    };
    pub fn start() u8 {
        const reader = Reader{ .bias = 6 };
        var a: u8 = 1;
        var b: u8 = 2;
        reader.read(&a, &@splat(0));
        reader.read(&b, &@splat(15));
        return a + b;
    }
}.start, 42 };

pub const case_4742 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            const Elem = switch (@typeInfo(T)) {
                .@"struct" => T,
                else => unreachable,
            };
            const names = @typeInfo(Elem).@"struct".field_names;
            const View = struct { ptrs: [names.len][*]u8 };
            fn count() usize {
                const v: View = undefined;
                return v.ptrs.len;
            }
        };
    }
    pub fn start() usize {
        return Table(struct { a: u8, b: u32 }).count();
    }
}.start, 2 };

pub const case_4743 = .{ struct {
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
        return probe(@Vector(2, u256){ 0x8000000000000000000000000000000000000000000000000000000000000005, 5 });
    }
}.start, 42 };

pub const case_4744 = .{ struct {
    var calls: u8 = undefined;
    var exits: u8 = 0;
    fn exhausted() u8 {
        exits += 1;
        return 9;
    }
    fn next(limit: u8) ?u8 {
        const i = calls;
        calls += 1;
        if (i == limit) return null;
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
        } else exhausted();
        return sum * 10000 + steps * 1000 + @as(u32, calls) * 100 + @as(u32, exits) * 10 + found;
    }
    pub fn start() u32 {
        return probe(4, 4);
    }
}.start, 54519 };

pub const case_4745 = .{ struct {
    const Item = struct { n: u8 };
    pub fn start() u8 {
        var cases = [2][2]Item{ .{ .{ .n = 1 }, .{ .n = 2 } }, .{ .{ .n = 3 }, .{ .n = 4 } } };
        var sum: u8 = 0;
        for (&cases) |*row| {
            for (row.*) |item| {
                row.*[1].n += 5;
                sum += item.n;
            }
        }
        return sum + cases[0][1].n + cases[1][1].n;
    }
}.start, 36 };

pub const case_4746 = .{ struct {
    const Event = union(enum) { count: u8, done };
    const V = struct { next: *const fn (u8) anyerror!?Event };
    fn next(n: u8) anyerror!?Event {
        if (n == 0) return null;
        if (n == 1) return error.End;
        if (n == 2) return error.Other;
        return .{ .count = n };
    }
    fn forward(v: *const V, n: u8) !?Event {
        return v.next(n);
    }
    fn read(v: *const V, n: u8) !u8 {
        const event = (try forward(v, n)) orelse return 1;
        return event.count;
    }
    fn call(v: *const V, n: u8) u8 {
        return read(v, n) catch |err| {
            if (err == error.End) return 2;
            if (err == error.Other) return 3;
            return 0;
        };
    }
    pub fn start() u8 {
        const v = V{ .next = next };
        if (call(&v, 0) != 1 or call(&v, 1) != 2) return 0;
        if (call(&v, 2) != 3) return 0;
        return call(&v, 42);
    }
}.start, 42 };

pub const case_4747 = .{ struct {
    const Slot = packed struct { x: u8, y: u8 };
    const Other = packed struct { x: u8, y: u8 };
    fn apply(comptime T: type, items: []T, ctx: anytype, comptime less: fn (@TypeOf(ctx), T, T) bool) void {
        if (less(ctx, items[0], items[1])) items[1].x += 3;
    }
    fn cmp(_: bool, lhs: Slot, rhs: Slot) bool {
        return lhs.x < rhs.x;
    }
    const Format = struct { slots: [2]Slot };
    fn read(format: *const Format) u8 {
        var slots = format.slots;
        apply(Slot, &slots, false, cmp);
        return slots[1].x + format.slots[1].x;
    }
    pub fn start() u8 {
        const f: Format = .{ .slots = .{ .{ .x = 3, .y = 4 }, .{ .x = 9, .y = 6 } } };
        return read(&f);
    }
}.start, 21 };

pub const case_4748 = .{ struct {
    const Result = struct { n: u32 };
    const Item = struct { label: []const u8 };
    inline fn make(items: []const Item) Result {
        var rows: []const struct { []const u8, u32 } = &.{};
        for (items, 0..) |item, i| rows = rows ++ .{.{ item.label, @as(u32, @intCast(i)) }};
        return .{ .n = rows[0][0][2] + rows[1][1] };
    }
    const result: Result = make(&.{ .{ .label = "abc" }, .{ .label = "ab" } });
    pub fn start() u32 {
        return result.n;
    }
}.start, 100 };

pub const case_4749 = .{ struct {
    fn read(comptime Outer: type, comptime T: type, comptime Next: type) u8 {
        const P = struct { x: T };
        const U = struct { a: P, b: bool };
        const V = struct { a: P, b: bool };
        if (Outer == void) return read(U, Next, Next) * 5 + read(V, Next, Next);
        return switch (Outer) {
            u8, P => 4,
            V => 1,
            U => 2,
            else => 3,
        };
    }
    pub fn start() u8 {
        return read(void, u8, u8) * 10 + read(void, u8, u16);
    }
}.start, 128 };

pub const case_4750 = .{ struct {
    fn read(comptime fmt: []const u8) u8 {
        return fmt[1] + fmt[3];
    }
    fn format(comptime T: type) u8 {
        const part = if (T == u8) "A" else "B";
        return read("[" ++ part ++ ":" ++ part ++ "]");
    }
    pub fn main() u8 {
        return format(u16) - format(u8);
    }
}.main, 2 };

pub const case_4751 = .{ struct {
    const api = struct {
        pub const Instruction = packed struct { op: u8, arg: u24 };
    };
    const Instruction = api.Instruction;
    const Fiber = struct { program: []const Instruction, tag: u8 };
    fn read(f: Fiber) u8 {
        return f.tag + @as(u8, @intCast(f.program.len));
    }
    pub fn start() u8 {
        return read(.{ .program = &.{}, .tag = 43 });
    }
}.start, 43 };

pub const case_4752 = .{ struct {
    fn make(v: u8) [3]u8 {
        return .{ v, 3, 9 };
    }
    fn read(v: u8) ![3]u8 {
        if (v == 0) return error.Empty;
        return make(v);
    }
    pub fn start() u8 {
        const a = read(4) catch return 1;
        _ = read(0) catch return a[0] + a[2];
        return 2;
    }
}.start, 13 };

pub const case_4753 = .{ struct {
    pub fn start() u16 {
        const S = struct {
            inline fn requireKnown(x: anytype) @TypeOf(x) {
                if (!@inComptime()) comptime unreachable;
                return x;
            }
            inline fn widen(x: anytype) requireKnown(u16) {
                if (@inComptime()) return 0;
                return x;
            }
        };
        return S.widen(513);
    }
}.start, 513 };

pub const case_4754 = .{ struct {
    const Key = union(enum) { none, named: []const u8 };
    fn find(comptime T: type, comptime key: []const u8) ?comptime_int {
        inline for (@typeInfo(T).@"struct".field_names, 0..) |name, i| {
            if (name[0] == key[0]) return i;
        }
        return null;
    }
    fn read(xs: anytype, comptime key: Key) u8 {
        const value = switch (key) {
            .none => 0,
            .named => |name| blk: {
                const i = comptime find(@TypeOf(xs), name) orelse unreachable;
                break :blk @field(xs, name) + i;
            },
        };
        return value;
    }
    fn run(x: u8, y: u8) u8 {
        return read(.{ .a = x, .b = y }, .{ .named = "b" });
    }
    pub fn start() u8 {
        return run(3, 7);
    }
}.start, 8 };

pub const case_4755 = .{ struct {
    fn Grid(comptime T: type) type {
        return extern struct { data: [2][3]T };
    }
    const Matrix = Grid(f32);
    pub fn start() u8 {
        const m = Matrix{ .data = .{ .{ 1, 2, 3.5 }, .{ 4, 38.5, 6 } } };
        return @intFromFloat(m.data[0][2] + m.data[1][1]);
    }
}.start, 42 };

pub const case_4756 = .{ struct {
    var gate: u32 = 0;
    fn wide(n: u32) ?u64 {
        const v = blk: {
            if (n == 0) {
                gate += 1;
                break :blk null;
            }
            if (n == 1) {
                gate += 1;
                break :blk @as(u64, n) << 40;
            }
            break :blk @as(?u64, if (n == 2) null else n);
        };
        return v;
    }
    fn b(n: u32) ?bool {
        const v = blk: {
            if (n == 0) {
                gate += 1;
                break :blk null;
            }
            gate += 1;
            break :blk n == 1;
        };
        return v;
    }
    pub fn start() u8 {
        var bad: u32 = 0;
        if (wide(0) != null or wide(2) != null) bad += 1;
        if (wide(1).? != 1 << 40 or wide(5).? != 5) bad += 1;
        if (b(0) != null or !b(1).? or b(2).?) bad += 1;
        if (gate != 5) return @intCast(100 + gate);
        return @intCast(42 + bad);
    }
}.start, 42 };

pub const case_4757 = .{ struct {
    fn Tile(comptime Spec: type) type {
        return struct {
            cells: [Spec.rows]u8,
            fn init(line: [Spec.width / 3]u8) @This() {
                return .{ .cells = .{ 1, 2, 3, 4, line[7] } };
            }
        };
    }
    const Grid = struct {
        const width: usize = 24;
        const rows = (width - 4) / 5 + 1;
        fn make(line: [width / 3]u8) Tile(Grid) {
            return Tile(Grid).init(line);
        }
    };
    const Strip = struct {
        const width: usize = 32;
        const rows = width / 8;
        fn make(line: [width / 8]u8) Tile(Strip) {
            return .{ .cells = line };
        }
    };
    pub fn start() u8 {
        const tile = Grid.make(.{ 1, 2, 3, 4, 5, 6, 7, 13 });
        const strip = Strip.make(.{ 8, 9, 10, 29 });
        return tile.cells[4] + strip.cells[3];
    }
}.start, 42 };

pub const case_4758 = .{ struct {
    fn Container(comptime T: type) type {
        return struct {
            const Row = struct { data: [*]const T, n: u8 };
            const empty = [0]T{};
            const row = Row{ .data = &empty, .n = 42 };
            ref: *const Row = &row,
            fn read() u8 {
                const self = @This(){};
                return self.ref.n;
            }
        };
    }
    const Item = struct { n: type };
    const C = Container(Item);
    pub fn start() u8 {
        return comptime C.read();
    }
}.start, 42 };

pub const case_4759 = .{ struct {
    const Id = struct { value: u8 };
    fn Item(comptime T: type) type {
        return struct { id: T };
    }
    fn count(s: []const u8) usize {
        return s.len - 1;
    }
    fn make(comptime s: []const u8) [count(s)]Item(Id) {
        return .{ .{ .id = .{ .value = 7 } }, .{ .id = .{ .value = 40 } } };
    }
    pub fn start() usize {
        const items = comptime make("abc");
        return items[1].id.value + items.len;
    }
}.start, 42 };

pub const case_4760 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            rows: [3]T,
            pub fn get(self: @This(), i: usize) T {
                return self.rows[i];
            }
        };
    }
    const Item = struct { name: ?[]const u8 };
    const all = blk: {
        var table: Table(Item) = undefined;
        table.rows[1] = .{ .name = null };
        table.rows[2] = .{ .name = "xy" };
        break :blk table;
    };
    pub fn start() u8 {
        if (all.get(1).name != null) return 1;
        return all.get(2).name.?[1];
    }
}.start, 121 };

pub const case_4761 = .{ struct {
    const Mode = enum { small, large };
    fn pair(mode: Mode) !struct { u8, u32 } {
        return .{
            switch (mode) {
                .small => 20,
                .large => 22,
            },
            switch (mode) {
                .small => 513,
                .large => 0xffffffff,
            },
        };
    }
    fn read() !u8 {
        const a, const b = try pair(.small);
        const c, const d = try pair(.large);
        if (b != 513 or d != 0xffffffff) return 1;
        return a + c;
    }
    pub fn start() u8 {
        return read() catch return 2;
    }
}.start, 42 };

pub const case_4762 = .{ struct {
    fn Narrow(comptime T: type) type {
        const bits: u16 = @typeInfo(T).int.bits;
        const width = 16 - @clz(bits - 1);
        return @Int(.unsigned, width);
    }
    fn low(comptime T: type, x: T) Narrow(T) {
        return @truncate(x);
    }
    pub fn start() u8 {
        return @as(u8, low(u16, 0x412a)) + low(u64, 0x412a);
    }
}.start, 52 };

pub const case_4763 = .{ struct {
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
        return probe(4, 0);
    }
}.start, 100 };

pub const case_4764 = .{ struct {
    const U = union { pair: [2]u8, T: type };
    pub fn start() u8 {
        const x: u8 = 19;
        const u = U{ .pair = .{ 3, x } };
        return u.pair[1];
    }
}.start, 19 };

pub const case_4765 = .{ struct {
    const Child = struct { inner: struct { n: u8 } };
    const R = struct { child: ?Child, guard: u8 };
    fn fill(count: u8) u8 {
        var p = R{ .child = null, .guard = 39 };
        var i: u8 = 0;
        while (i < count) : (i += 1) {
            if (i == 0) {
                p.guard += 1;
            } else {
                p.child = .{ .inner = .{ .n = i } };
            }
        }
        return p.child.?.inner.n + p.guard;
    }
    pub fn probe() u8 {
        return fill(3);
    }
}.probe, 42 };

pub const case_4766 = .{ struct {
    fn fill(comptime T: type, comptime end: T, bytes: [*]align(8) u8, n: usize) error{Bad}![:end]T {
        const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        const table = ptr[0 .. n + 1];
        table[n] = end;
        return table[0..n :end];
    }
    fn first(p: [*:0]const u8) u8 {
        return p[0] + p[1];
    }
    fn read(argv: [*:null]const ?[*:0]const u8) u8 {
        if (argv[1] != null or argv[3] != null) return 2;
        return first(argv[0].?) + first(argv[2].?);
    }
    fn forward(argv: [*:null]?[*:0]const u8) u8 {
        const result = read(argv);
        argv[1] = "a";
        return result;
    }
    pub fn start() u8 {
        var buf: [32]u8 align(8) = undefined;
        const a = fill(?[*:0]const u8, null, &buf, 3) catch return 1;
        a[0] = "!";
        a[1] = null;
        a[2] = "\t";
        const result = forward(a.ptr);
        if (a[1].?[0] != 'a') return 3;
        return result;
    }
}.start, 42 };

pub const case_4767 = .{ struct {
    const Id = u16;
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

pub const case_4768 = .{ struct {
    const Other = struct { field: u32 };
    fn read(v: anytype) u8 {
        const T = @TypeOf(v);
        if (T == Other) return 1;
        if (Other == T) return 2;
        if (@hasDecl(T, "missing")) return 3;
        if (!@hasDecl(T, "k")) return 4;
        return 42;
    }
    pub fn start() u8 {
        const Tag = enum { none };
        const U = union(Tag) {
            none: struct {},
            pub const k = 1;
        };
        return read(U{ .none = .{} });
    }
}.start, 42 };

pub const case_4769 = .{ struct {
    const moved = 42;
    fn asc(n: u8, x: u8, y: u8) bool {
        return x + n < y;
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
}.start, 12 };

pub const case_4770 = .{ struct {
    const Region = struct { base: [*]align(16) const u8 };
    pub fn start() u8 {
        var data: [2]u8 align(32) = .{ 1, 42 };
        const r = Region{ .base = &data };
        return r.base[1];
    }
}.start, 42 };

pub const case_4771 = .{ struct {
    const Src = error{ A, B };
    fn narrow(x: Src!u8) error{B}!u8 {
        return @errorCast(x);
    }
    pub fn start() u8 {
        return narrow(error.B) catch 42;
    }
}.start, 42 };

pub const case_4772 = .{ struct {
    const ns = struct {
        const inner = struct {
            fn Result(comptime T: type, comptime _: bool) type {
                return T;
            }
        };
    };
    fn Result(comptime _: type, comptime _: bool) type {
        return u8;
    }
    var log: u32 = 0;
    fn mark(n: u32) void {
        log = log * 10 + n;
    }
    fn limit(n: usize, comptime flag: bool) ns.inner.Result(usize, flag) {
        mark(3);
        return n;
    }
    const List = struct { items: []u8, capacity: usize };
    const Writer = struct {
        buffer: []u8,
        end: usize,
        fn print(w: *Writer, fail: bool) error{WriteFailed}!void {
            mark(1);
            w.end = 1;
            if (fail) return error.WriteFailed;
            w.end = 2;
        }
    };
    const Owner = struct {
        writer: Writer,
        fn take(a: *Owner) List {
            const w = &a.writer;
            const result: List = .{ .items = w.buffer[0..limit(w.end, true)], .capacity = w.buffer.len };
            w.buffer = &.{};
            w.end = 0;
            return result;
        }
    };
    fn write(out: *List, fail: bool) error{OutOfMemory}!void {
        var aw: Owner = .{ .writer = .{ .buffer = out.items, .end = 0 } };
        defer mark(@intCast(out.items.len + 4));
        defer out.* = aw.take();
        defer mark(2);
        return aw.writer.print(fail) catch |err| switch (err) {
            error.WriteFailed => return error.OutOfMemory,
        };
    }
    pub fn start() u8 {
        var bytes = [_]u8{ 9, 8 };
        var out: List = .{ .items = &bytes, .capacity = 2 };
        write(&out, false) catch return 1;
        if (log != 1236) return 2;
        write(&out, true) catch {
            if (log != 12361235) return 3;
            return out.items[0];
        };
        return 4;
    }
}.start, 9 };

pub const case_4773 = .{ struct {
    fn Cell(comptime T: type) type {
        return extern struct {
            raw: T,
            const Self = @This();
            fn init(v: T) Self {
                return .{ .raw = v };
            }
            inline fn change(self: *Self, v: T) T {
                return @atomicRmw(T, &self.raw, .Xchg, v, .seq_cst);
            }
            inline fn read(self: *const Self) T {
                return @atomicLoad(T, &self.raw, .acquire);
            }
        };
    }
    pub fn start() u8 {
        const E = enum(usize) { a, b };
        var c = Cell(E).init(.b);
        if (c.change(.a) != .b or c.read() != .a) return 1;
        return 42;
    }
}.start, 42 };

pub const case_4774 = .{ struct {
    var saved: usize = 0;
    inline fn scan(bytes: []const u8, out: *usize) error{Bad}!void {
        for (bytes) |c| {
            errdefer out.* = @intFromPtr(bytes.ptr);
            if (c == 42) return error.Bad;
        }
    }
    pub fn start() u8 {
        run();
        return @intFromBool(saved != 0);
    }
    fn run() void {
        scan("*", &saved) catch {};
    }
}.start, 1 };

pub const case_4775 = .{ struct {
    fn f(x: u32) u32 {
        return x;
    }
    pub fn start() u32 {
        const p: ?fn (u32) u32 = f;
        return p.?(42);
    }
}.start, 42 };

pub const case_4776 = .{ struct {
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
        if (!same(sum, 180288085365792623645017427730) or !same(diff, 231584178474632390847141970017375815706539969331190984036232271704003750566006)) return 1;
        if ((comptime add(T, 90144042682896311822508713865, 90144042682896311822508713865)) != 180288085365792623645017427730) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u257, 90144042682896311822508713865, 231584178474632390847141970017375815706539969331281128078915168015826259279871, 90144042682896311822508713865);
    }
}.start, 42 };

pub const case_4777 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            n: T,
            pub fn make(n: u256) error{Empty}!@This() {
                if (n == 0) return error.Empty;
                return .{ .n = @truncate(n >> 192) };
            }
        };
    }
    const Store = struct {
        const Item = Box(u8);
        const Defaults = struct {
            const base = Item.make(0x11_0000000000000000_0000000000000000_0000000000000007) catch unreachable;
        };
        fn read() u8 {
            return get(Defaults.base);
        }
        fn get(item: Item) u8 {
            return item.n;
        }
    };
    const Other = struct { n: u8 };
    pub fn start() u8 {
        return Store.read();
    }
}.start, 17 };

pub const case_4778 = .{ struct {
    const data = [_]u8{ 91, 13, 37, 82, 99 };
    const Reader = struct {
        buffer: []u8,
        end: usize,
        fn fixed(input: []const u8) Reader {
            return .{ .buffer = @constCast(input), .end = input.len };
        }
    };
    var reader: Reader = .fixed(&.{});
    pub fn start() usize {
        const bytes = reader.buffer;
        if (bytes.len != reader.end) return 0;
        if (bytes.len == 0) return @intFromBool(@intFromPtr(bytes.ptr) == 0xaaaa_aaaa_aaaa_aaaa);
        if (@intFromPtr(bytes.ptr) != @intFromPtr(&data[1])) return 2;
        return bytes.len * 100 + bytes[0] + bytes[bytes.len - 1];
    }
}.start, 1 };

pub const case_4779 = .{ struct {
    const Row = struct {
        kind: Row.Kind = @fromBackingInt(42),
        const Kind = enum(u8) { low = 3, high = 42 };
    };
    pub fn start() u8 {
        const info = @typeInfo(Row).@"struct";
        if (info.field_attrs[0].defaultValue(info.field_types[0])) |v| return @backingInt(v);
        return 1;
    }
}.start, 42 };

pub const case_4780 = .{ struct {
    const Entry = struct {
        const Attr = struct { id: u64 };
        const Other = struct { id: u64 };
        fields: []Attr,
    };
    fn count(e: Entry) usize {
        return e.fields.len;
    }
    pub fn start() usize {
        var storage: [3]Entry.Attr = undefined;
        return count(.{ .fields = &storage });
    }
}.start, 3 };

pub const case_4781 = .{ struct {
    fn Box(comptime Context: type, comptime skip: bool) type {
        return struct {
            const Selected = if (skip) void else Context;
            const Index = if (skip) u32 else void;
            const width = @sizeOf(Index);
            fn size(_: @This()) usize {
                return @sizeOf(Selected) + width;
            }
        };
    }
    const C = struct { x: u64 };
    pub fn start() usize {
        const a: Box(C, false) = .{};
        const b: Box(C, true) = .{};
        return a.size() + 3 * b.size();
    }
}.start, 20 };

pub const case_4782 = .{ struct {
    fn choose(t: bool) i32 {
        const a = [3]i32{ 1, 2, 3 };
        const b = .{ 4, 5, 6 };
        var x = if (t) a else b;
        var y = if (t) b else a;
        x[0] += 10;
        y[1] += 20;
        return x[0] + y[1] * 2 + a[0] + a[1];
    }
    pub fn start() i32 {
        return choose(true) + choose(false) * 2;
    }
}.start, 186 };

pub const case_4783 = .{ struct {
    fn add(v: anytype) u8 {
        return v + 1;
    }
    fn apply(comptime enabled: bool) u8 {
        const f: if (enabled) fn (anytype) u8 else void = if (enabled) add else {};
        return if (enabled) f(@as(u8, 41)) else 0;
    }
    pub fn start() u8 {
        return apply(true) + apply(false);
    }
}.start, 42 };

pub const case_4784 = .{ struct {
    const Status = enum { existed, created };
    const Other = enum { existed, created };
    const Table = struct { create: *const fn () error{Denied}!Status };
    pub fn start() u8 {
        const t = Table{ .create = create };
        const status = t.create() catch return 1;
        return if (status == .created) 42 else 2;
    }
    fn create() error{Denied}!Status {
        return .created;
    }
}.start, 42 };

pub const case_4785 = .{ struct {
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
        return probe(4, 0);
    }
}.start, 100 };

pub const case_4786 = .{ struct {
    const R = struct { a: u8 };
    fn read(fail: bool) !u8 {
        var r: anyerror!R = .{ .a = 37 };
        if (fail) r = error.No;
        return (try r).a;
    }
    pub fn start() u8 {
        const a = read(true) catch 5;
        const b = read(false) catch return 99;
        return a + b;
    }
}.start, 42 };

pub const case_4787 = .{ struct {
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
        const n = decode(8);
        return events + n;
    }
}.main, 235 };

pub const case_4788 = .{ struct {
    fn read(x: u8) anyerror!usize {
        if (x == 0) return error.SkipZigTest;
        if (x == 1) return error.Bad;
        return 500;
    }
    fn decode(x: u8) usize {
        const n = read(x) catch |e| {
            const alias = e;
            const skip = error.SkipZigTest;
            if (skip == alias) return 11;
            return 23;
        };
        return n;
    }
    pub fn main() usize {
        return decode(0) * 10 + decode(1) + decode(2);
    }
}.main, 633 };

pub const case_4789 = .{ struct {
    fn last(stop: usize) u8 {
        var value: f64 = undefined;
        for (3..8) |i| {
            value = @floatFromInt(i);
            if (i == stop) break;
        }
        return @intFromFloat(value);
    }
    pub fn start() u8 {
        return last(5) * 7 + last(12);
    }
}.start, 42 };

pub const case_4790 = .{ struct {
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
    const offset = 26;
}.start, 42 };

pub const case_4791 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { n: T };
    }
    fn Entry(comptime V: type) type {
        return struct { value: V };
    }
    fn Value(comptime E: type) type {
        return @FieldType(E, "value");
    }
    fn get(comptime E: type, e: E) Value(E) {
        return e.value;
    }
    pub fn start() u8 {
        const E = Entry(Box(u8));
        const e: E = .{ .value = .{ .n = 42 } };
        return get(E, e).n;
    }
}.start, 42 };

pub const case_4792 = .{ struct {
    fn F(comptime T: type) type {
        const E = error{Bad};
        return *const fn (u8) E!T;
    }
    fn read(x: u8) error{Bad}!u8 {
        return x;
    }
    pub fn start() u8 {
        comptime {
            var rows: [1]struct { []const u8, F(u8) } = undefined;
            rows[0] = .{ "foo", read };
            if ((rows[0][1](42) catch 1) != 42) @compileError("wrong callback");
        }
        return 42;
    }
}.start, 42 };

pub const case_4793 = .{ struct {
    fn count(comptime limit: u8, initial: u8) u8 {
        comptime var remaining = limit;
        remaining +%= 2;
        var total = initial;
        inline while (remaining > 0) : (remaining -= 1) {
            total += remaining;
        }
        return total;
    }
    pub fn start() u8 {
        return count(255, 7) + count(1, 2);
    }
}.start, 16 };

pub const case_4794 = .{ struct {
    fn probe(x: i8) u8 {
        var buf = [_]i8{ x, 1, -128 };
        const samples: @Vector(3, i8) = buf;
        buf[0] = 0;
        const fill: @Vector(8, i8) = @splat(-17);
        const routed = @shuffle(i8, samples, fill, @Vector(3, i32){ 2, -8, 0 });
        var wide: @Vector(3, i16) = routed;
        wide[1] = 42;
        if (wide[0] != -128 or wide[2] != -31 or routed[1] != -17) return 1;
        return @intCast(wide[1]);
    }
    pub fn main() u8 {
        return probe(-31);
    }
}.main, 42 };

pub const case_4795 = .{ struct {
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
        const choice = Mode.b;
        return apply(choice.get(), 10);
    }
}.start, 9 };

pub const case_4796 = .{ struct {
    const S = struct {
        const Mode = enum { low, high };
        fn pick(comptime T: type, comptime opts: struct { mode: Mode = .high, label: [:0]const u8 = "", x: ?T = null, short: ?u8 = null }) u8 {
            if (opts.mode == .low) return 1;
            return if (opts.x orelse true) 0 else opts.short.? + @as(u8, @intCast(opts.label.len));
        }
    };
    pub fn start() u8 {
        return S.pick(bool, .{ .x = false, .label = "ab", .short = 40 });
    }
}.start, 42 };

pub const case_4797 = .{ struct {
    fn check(x: u32, y: u64) u16 {
        const T = *const [2:999]u16;
        const a: T = &.{ @intCast(x), @truncate(y) };
        return a[0] + a[1] + a[2];
    }
    pub fn main() u16 {
        return check(513, 65992);
    }
}.main, 1968 };

pub const case_4798 = .{ struct {
    fn Make(comptime n: usize) type {
        var names: [n][]const u8 = undefined;
        for (&names, 0..) |*name, i| name.* = if (i == 0) "left" else "right";
        return @Struct(.@"extern", null, &names, &@splat(u32), &@splat(.{}));
    }
    fn size(comptime T: type) usize {
        return @sizeOf(T);
    }
    pub fn start() usize {
        return size(Make(2));
    }
}.start, 8 };

pub const case_4799 = .{ struct {
    fn maybe(comptime T: type, ok: bool) ?T {
        if (!ok) return null;
        return 1.25;
    }
    fn forward(ok: bool) ?f80 {
        return maybe(f80, ok);
    }
    pub fn run() u8 {
        if (forward(false) != null) return 1;
        const x = forward(true) orelse return 2;
        if (x != 1.25) return 3;
        if (maybe(f128, true)) |y| return if (y == 1.25) 42 else 4;
        return 5;
    }
}.run, 42 };
