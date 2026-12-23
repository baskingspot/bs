pub const case_600 = .{ struct {
    const State = opaque {};
    fn Slot(T: type) type {
        return struct { state: ?*State, value: T };
    }
    pub fn start() u8 {
        var slot: ?Slot(void) = null;
        if (slot) |*v| {
            _ = v;
            return 1;
        }
        return 42;
    }
}.start, 42 };

pub const case_601 = .{ struct {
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
}.failingFails, 7 };

pub const case_602 = .{ struct {
    const Packet = struct {
        fn count(n: u8) !u8 {
            if (n == 0) return error.Empty;
            return @divCeil(n, 7);
        }
        const len = 1 + (count(16) catch unreachable);
    };
    pub fn start() usize {
        const buf: [Packet.len]u8 = undefined;
        return buf.len;
    }
}.start, 4 };

pub const case_603 = .{ struct {
    fn fail(comptime err: anytype) @TypeOf(err) {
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

pub const case_604 = .{ struct {
    var trace: u32 = 0;
    fn attempt(n: u8) error{ A, B, C }!void {
        trace = trace * 10 + 2;
        if (n == 1) return error.A;
        if (n == 2) return error.B;
        if (n == 3) return error.C;
    }
    fn run(enabled: bool, n: u8) error{ C, Other, A }!void {
        trace = 1;
        if (enabled) attempt(n) catch |err| switch (err) {
            error.B => return error.Other,
            else => |e| return e,
        };
        trace = trace * 10 + 3;
    }
    pub fn start() u8 {
        run(false, 1) catch return 1;
        if (trace != 13) return 2;
        run(true, 0) catch return 3;
        if (trace != 123) return 4;
        if (run(true, 1)) return 5 else |e| if (e != error.A) return 6;
        if (trace != 12) return 7;
        if (run(true, 2)) return 8 else |e| if (e != error.Other) return 9;
        if (trace != 12) return 10;
        if (run(true, 3)) return 11 else |e| if (e != error.C) return 12;
        if (trace != 12) return 13;
        return 42;
    }
}.start, 42 };

pub const case_605 = .{ struct {
    fn copy(comptime T: type, noalias _: [*]T, noalias _: [*]const T) void {}
    fn bytes(noalias _: []u8) void {}
    comptime {
        _ = &copy;
        _ = &bytes;
    }
    pub fn start() u8 {
        return 42;
    }
}.start, 42 };

pub const case_606 = .{ struct {
    const Table = struct { n: u8 };
    var storage: Table align(4096) = undefined;
    pub fn start() u8 {
        storage = .{ .n = 42 };
        if (@intFromPtr(&storage) % 4096 != 0) return 1;
        return storage.n;
    }
}.start, 42 };

pub const case_607 = .{ struct {
    const Pair = struct { n: u8 };
    fn yes(p: Pair) !void {
        if (p.n == 7) return error.Seven;
    }
    fn no() anyerror!void {
        return error.Missing;
    }
    fn run(x: ?Pair) u8 {
        const ran = if (x) |p| yes(p) else no();
        ran catch |err| {
            if (err == error.Missing) return 40;
            return 2;
        };
        return 0;
    }
    pub fn start() u8 {
        if (run(null) != 40 or run(.{ .n = 7 }) != 2 or run(.{ .n = 1 }) != 0) return 1;
        return 42;
    }
}.start, 42 };

pub const case_608 = .{ struct {
    fn stop(msg: []const u8) noreturn {
        _ = msg;
        unreachable;
    }
    fn parse(x: usize) !usize {
        if (x == 0) return error.Invalid;
        return x;
    }
    fn check(x: usize) usize {
        const n = parse(x) catch stop("invalid");
        return n + 2;
    }
    pub fn start() usize {
        return check(40);
    }
}.start, 42 };

pub const case_609 = .{ struct {
    fn read(comptime Outer: type, comptime n: type, comptime next: type) u8 {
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
        return read(void, R, R) * 10 + read(void, R, S);
    }
}.start, 12 };

pub const case_610 = .{ struct {
    inline fn choose(x: u8, comptime stop: bool) error{Bad}!u8 {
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

pub const case_611 = .{ struct {
    fn f(_: [*]const u8, n: usize) usize {
        return n;
    }
    pub fn main() usize {
        return f("abc", 7);
    }
}.main, 7 };

pub const case_612 = .{ struct {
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
        return sum(.{ .a = .{ .bytes = "A" }, .b = .{ .bytes = "B" } });
    }
    const Pair = struct { a: Leaf, b: Leaf };
}.start, 133 };

pub const case_613 = .{ struct {
    fn pass(xs: anytype) @TypeOf(xs) {
        return part(xs);
    }
    inline fn id(xs: anytype) @TypeOf(xs) {
        return xs;
    }
    pub fn start() usize {
        var a = [_]u16{ 5, 300, 701 };
        const b = [_]u8{ 7, 17, 39 };
        const dst: []u16 = &a;
        const src: []const u16 = dst;
        const small: []const u8 = &b;
        const view = id(pass(dst));
        view[0] = 42;
        return a[0] + pass(src)[1] + pass(small)[0] + view.len;
    }
    fn part(xs: anytype) @TypeOf(xs) {
        return xs;
    }
}.start, 352 };

pub const case_614 = .{ struct {
    pub const marker = 0;
    const Box = struct {
        const Self = @This();
        const Nested = struct { item: u8 };
        const has_item = @hasField(Nested, "#item"[1..]);
        fn read() u8 {
            if (!has_item or !@hasField(Self, "value")) return 1;
            return if (@hasDecl(@This(), "marker")) 2 else 3;
        }
        value: u8,
    };
    pub fn answer() u8 {
        return Box.read();
    }
}.answer, 3 };

pub const case_615 = .{ struct {
    inline fn values(comptime F: type, comptime n: usize) @Vector(n, F) {
        comptime {
            var a: [n]F = undefined;
            for (&a, 2..) |*v, i| {
                v.* = switch (@typeInfo(F)) {
                    .float => @as(F, @floatFromInt(i)),
                    else => unreachable,
                };
            }
            return @as(@Vector(n, F), a);
        }
    }
    pub fn start() u8 {
        const v = values(f80, 3);
        const w = values(f128, 2);
        if (v[0] != 2 or v[2] != 4 or w[1] != 3) return 1;
        return 42;
    }
}.start, 42 };

pub const case_616 = .{ struct {
    const Err = error{ Full, Empty };
    fn push(n: u8) anyerror!void {
        if (n > 3) return error.Full;
        if (n == 0) return error.Empty;
    }
    fn run(n: u8) anyerror!void {
        push(n) catch |e| {
            return @as(anyerror!void, e);
        };
    }
    fn run2(n: u8) Err!void {
        push(n) catch |e| {
            return @as(Err!void, @errorCast(e));
        };
    }
    pub fn start() u8 {
        run(2) catch return 1;
        run(0) catch |e| {
            if (e != error.Empty) return 2;
        };
        run2(9) catch |e| {
            if (e != error.Full) return 5;
        };
        run(9) catch |e| {
            if (e == error.Full) return 42;
            return 3;
        };
        return 4;
    }
}.start, 42 };

pub const case_617 = .{ struct {
    const Writer = struct {
        buffer: []u8,
        saved: []u8,
        inline fn use(w: *Writer) u8 {
            return read(w);
        }
    };
    const File = struct { tag: usize, writer: Writer };
    const Lock = struct { file: *File };
    var file: File = .{ .tag = 0, .writer = .{ .buffer = &.{}, .saved = &.{} } };
    fn lock(buffer: []u8) Lock {
        file.writer.buffer = buffer;
        return .{ .file = &file };
    }
    fn unlock() void {
        file.writer.buffer = &.{};
    }
    pub fn start() u8 {
        var tmp = [_]u8{ 42, 7 };
        const l = lock(&tmp);
        defer unlock();
        return l.file.writer.use();
    }
    fn read(w: *Writer) u8 {
        return w.buffer[0];
    }
}.start, 42 };

pub const case_618 = .{ struct {
    const Sink = struct { saved: []u8 };
    const Buffer = struct {
        ctx: *anyopaque,
        bytes: []u8,
        fn add(self: *Buffer, i: usize) void {
            leaf(self, i);
        }
    };
    pub fn start() u8 {
        var original = [_]u8{1};
        var sink = Sink{ .saved = &original };
        return fill(&sink);
    }
    fn fill(sink: *Sink) u8 {
        var bytes = [_]u8{ 19, 22 };
        var buffer = Buffer{ .ctx = sink, .bytes = &bytes };
        var i: usize = 0;
        while (i < 2) : (i += 1) buffer.add(i);
        return bytes[0] + bytes[1];
    }
    fn leaf(b: *Buffer, i: usize) void {
        const out: *Sink = @ptrCast(@alignCast(b.ctx));
        const copy = out;
        if (i == 0) copy.saved = b.bytes else b.bytes[i] = copy.saved[0];
    }
}.start, 38 };

pub const case_619 = .{ struct {
    const visible = true;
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

pub const case_620 = .{ struct {
    const Extra = union(enum) { raw: []u8, encoded: []const u8 };
    const Part = union(enum) { raw: []const u8, encoded: []const u8 };
    const View = struct { part: Part, extra: ?Extra, port: ?u16 };
    fn consume(args: anytype) u8 {
        return args[0].part.raw[1];
    }
    fn check(view: View) u8 {
        return consume(.{view});
    }
    pub fn start() u8 {
        return check(.{ .part = .{ .raw = "a*" }, .extra = null, .port = null });
    }
}.start, 42 };

pub const case_621 = .{ struct {
    const Mode = union(enum) { stdin, paths: []const []const u8 };
    fn parse(args: []const []const u8) Mode {
        var mode: ?Mode = null;
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            mode = .{ .paths = args[i..] };
        }
        const result = mode orelse unreachable;
        return result;
    }
    pub fn start() u8 {
        return parse(&.{ "x", "*" }).paths[0][0];
    }
}.start, 42 };

pub const case_622 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            const Meta = packed struct { tag: u7, used: bool };
            metadata: ?[*]Meta = null,
            data: [*]T,
        };
    }
    const View = Table(u8);
    fn read(data: [*]u8, ok: bool) error{Empty}!View {
        if (!ok) return error.Empty;
        return .{ .data = data };
    }
    var output = [3]u8{ 0, 0, 0 };
    fn marker(value: anytype) u8 {
        switch (@typeInfo(@TypeOf(value))) {
            .optional => if (value) |p| return marker(p) else return ':',
            .pointer => |ptr| {
                const name = @typeName(ptr.child);
                return name[name.len - 4];
            },
            else => @compileError("unexpected metadata type"),
        }
    }
    fn report(args: anytype) void {
        output[0] = args[0][0];
        output[1] = marker(args[1].metadata);
        output[2] = '0' + args[1].data[1];
    }
    fn check(expected: anyerror, result: anytype) !void {
        if (result) |v| {
            report(.{ @errorName(expected), v });
            return error.Found;
        } else |err| {
            if (err != expected) return error.Wrong;
        }
    }
    pub fn start() u8 {
        var data = [2]u8{ 2, 7 };
        check(error.Empty, read(&data, false)) catch return 1;
        if (output[0] != 0) return 2;
        check(error.Empty, read(&data, true)) catch |err| {
            if (err != error.Found) return 3;
            if (output[0] != 'E' or output[1] != ':' or output[2] != '7') return 4;
            return 42;
        };
        return 5;
    }
}.start, 42 };

pub const case_623 = .{ struct {
    const Header = extern struct { len: u32, code: u32 };
    const Other = extern struct { code: u32, len: u32 };
    pub fn start() u32 {
        var bytes: [12]u8 align(4) = @splat(3);
        const h: *align(4) Other = @ptrCast(&bytes);
        h.* = .{ .code = 19, .len = 513 };
        return bytes[1] + h.code + bytes[8];
    }
}.start, 22 };

pub const case_624 = .{ struct {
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
        saved = bytes;
    }
}.start, 42 };

pub const case_625 = .{ struct {
    fn a() u8 {
        return 7;
    }
    fn b() u8 {
        return 9;
    }
    pub fn answer() u8 {
        const items = [_]*const @TypeOf(a){ &a, &b };
        var sum: u8 = 0;
        for (items) |f| sum += f();
        return sum;
    }
}.answer, 16 };

pub const case_626 = .{ struct {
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

pub const case_627 = .{ struct {
    fn read(a: []const u8, b: u8) usize {
        return a[0] + a.len * 10 + b;
    }
    pub fn start() usize {
        var fp = &read;
        _ = &fp;
        var a = [_]u8{ 1, 3 };
        const T = @Tuple(&.{ []const u8, u8 });
        var args: T = .{ &a, 1 };
        const saved = args;
        const first = @call(.auto, read, args);
        a[0] = 2;
        args[0] = "Z";
        const second = @call(.auto, fp, args);
        args = .{ "X", 3 };
        const third = @call(.auto, read, args);
        args = saved;
        if (first != 22 or third != 101) return 0;
        return second + @call(.auto, fp, args);
    }
}.start, 124 };

pub const case_628 = .{ struct {
    const Row = struct { n: usize, str: []const u8, ready: bool };
    fn mark(comptime T: type, seen: *[@typeInfo(T).@"struct".field_names.len]bool) void {
        seen[seen.len - 1] = true;
    }
    pub fn start() u8 {
        var flags = [_]bool{ false, false, false };
        mark(Row, &flags);
        if (flags[0] or flags[1]) return 1;
        return if (flags[2]) 42 else 2;
    }
}.start, 42 };

pub const case_629 = .{ struct {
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
        }
    };
}.start, 42 };

pub const case_630 = .{ struct {
    pub fn main() usize {
        const S = struct {
            const a = [_][]const []const u8{ &.{}, &.{ "ab", "c" } };
        };
        return S.a[0].len + S.a[1].len + S.a[1][0][1];
    }
}.main, 100 };

pub const case_631 = .{ struct {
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
        if (!same(sum, 180288085365792623645017427730) or !same(diff, 1569275433846670190958947355711772561342692549293499914358)) return 1;
        if ((comptime add(T, 90144042682896311822508713865, 90144042682896311822508713865)) != 180288085365792623645017427730) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(i191, 90144042682896311822508713865, 1569275433846670190958947355801916604025588861116008628223, 90144042682896311822508713865);
    }
}.start, 42 };

pub const case_632 = .{ struct {
    const T = u8;
    fn step(n: T) T {
        return n * 3 + 1;
    }
    const table = blk: {
        var out: [4]u8 = undefined;
        var n = 1;
        for (&out) |*entry| {
            entry.* = n;
            n = step(n);
        }
        break :blk out;
    };
    pub fn start() u8 {
        return table[0] + table[1] + table[2] + table[3];
    }
}.start, 58 };

pub const case_633 = .{ struct {
    const P = packed struct { lo: u8, hi: u8 };
    const U = union(enum) { x: P, y: u8 };
    const R = struct { item: U };
    fn set(r: *R, u: U) void {
        r.* = .{ .item = u };
    }
    pub fn start() u8 {
        var r: R = undefined;
        set(&r, .{ .x = .{ .lo = 7, .hi = 42 } });
        return r.item.x.hi;
    }
}.start, 42 };

pub const case_634 = .{ struct {
    fn f() void {}
    fn g() void {}
    const addr = @as(*const u8, @ptrCast(&f));
    pub fn start() u8 {
        const other = @as(*const u8, @ptrCast(&g));
        const same = @as(*const u8, @ptrCast(&f));
        if (comptime addr != same) return 1;
        if (comptime addr == other) return 2;
        return 3;
    }
}.start, 3 };

pub const case_635 = .{ struct {
    const Unused = enum(u8) { bad = Unused.bad };
    const E = enum(u8) {
        const n: @typeInfo(E).@"enum".tag_type = 0;
        a = if (false) E.missing else 2,
    };
    pub fn start() u8 {
        return @backingInt(E.a);
    }
}.start, 2 };

pub const case_636 = .{ struct {
    fn leave(_: *u16) void {}
    pub fn start() u8 {
        return probe(2);
    }
    fn probe(n: u8) u8 {
        var y: u16 = 77;
        leave(&y);
        var i: u8 = 0;
        var total: u16 = 0;
        while (i < n) : (i += 1) {
            total += y;
            y = undefined;
            if (n == 2) break;
            y = 9;
        }
        return @intCast(total);
    }
}.start, 77 };

pub const case_637 = .{ struct {
    fn id(comptime T: type, x: T) u32 {
        return x + 1;
    }
    pub fn start() u32 {
        return id(u16, 530) - 500;
    }
}.start, 31 };

pub const case_638 = .{ struct {
    fn width(comptime T: type) comptime_int {
        return @bitSizeOf(T);
    }
    fn Index(comptime E: type) type {
        return struct {
            const Tag = @typeInfo(E).@"enum".tag_type;
            pub const bits: comptime_int = width(Tag) + 1;
        };
    }
    pub fn start() u8 {
        const A = enum(u8) { a, _ };
        const B = enum(u32) { b, _ };
        const X = Index(A);
        const Y = Index(B);
        return X.bits + Y.bits;
    }
}.start, 42 };

pub const case_639 = .{ struct {
    fn Loop(comptime T: type) type {
        return struct {
            const Event = T;
            fn check() u8 {
                if (@hasField(Event, "winsize")) return 19;
                return 4;
            }
        };
    }
    const A = union(enum) { winsize: u8, key };
    const B = union(enum) { key, other };
    pub fn start() u8 {
        return Loop(A).check() + Loop(B).check();
    }
}.start, 23 };

pub const case_640 = .{ struct {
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
}.bodyFails, 1 };

pub const case_641 = .{ struct {
    fn clobber(n: u32) u32 {
        var a: [4]u32 = @splat(n);
        a[n] += 1;
        return a[n];
    }
    fn make(n: u32) []const u32 {
        const r = [_]u32{1} ++ tail;
        return r[n..];
    }
    pub fn start() u32 {
        const s = make(2);
        return clobber(3) * s[0];
    }
    const tail = [_]u32{ 7, 11 };
}.start, 44 };

pub const case_642 = .{ struct {
    const std = @import("std");
    const b = @import("builtin");
    fn inner(comptime cpu: std.Target.Cpu) u8 {
        if (!cpu.arch.isX86() or cpu.arch != .x86_64) return 1;
        if (cpu.has(.x86, .avx2)) return 2;
        if (cpu.hasAny(.x86, &.{ .prefer_256_bit, .avx2 })) return 3;
        if (!cpu.hasAll(.x86, &.{ .mmx, .sse2 })) return 4;
        if (!cpu.hasAny(.x86, &.{ .avx2, .sse2 })) return 6;
        if (cpu.hasAll(.x86, &.{ .sse2, .avx2 })) return 7;
        return if (cpu.has(.x86, .sse)) 42 else 5;
    }
    fn outer(comptime x: std.Target.Cpu) u8 {
        return inner(x);
    }
    pub fn answer() u8 {
        return comptime outer(b.cpu);
    }
}.answer, 42 };

pub const case_643 = .{ struct {
    const Row = struct { msg: []const u8 };
    fn read(i: u8) u8 {
        const r: Row = .{ .msg = blk: {
            if (i == 1) break :blk "A";
            if (i == 2) break :blk "xyz";
            unreachable;
        } };
        return r.msg[0];
    }
    pub fn start() u8 {
        if (read(1) != 'A') return 0;
        return read(2);
    }
}.start, 120 };

pub const case_644 = .{ struct {
    const U = union(enum) { again: u8, done, invalid };
    fn run(u: U) u8 {
        var n: u8 = 1;
        scan: switch (u) {
            .again => |v| {
                n += v;
                continue :scan .done;
            },
            .done => break :scan,
            .invalid => unreachable,
        }
        return n;
    }
    pub fn start() u8 {
        return run(.{ .again = 40 }) + run(.done);
    }
}.start, 42 };

pub const case_645 = .{ struct {
    pub fn answer() u8 {
        const S = struct {
            noinline fn append(n: *u8, digit: u8) void {
                n.* = n.* * 10 + digit;
            }
        };
        var n: u8 = 0;
        comptime var i: u8 = 1;
        inline while (i < 4) : (i += 1) {
            @call(.auto, S.append, .{ &n, i });
        }
        return n;
    }
}.answer, 123 };

pub const case_646 = .{ struct {
    const A = enum { byte, word };
    fn List(comptime T: type) type {
        return Aligned(T, null);
    }
    fn Aligned(comptime T: type, comptime a: ?A) type {
        if (a) |_| unreachable;
        return struct { items: []T };
    }
    const Store = struct { list: List(*anyopaque), depth: u32 };
    pub fn start() u8 {
        var store: Store = undefined;
        store.depth = 42;
        return @intCast(store.depth);
    }
}.start, 42 };

pub const case_647 = .{ struct {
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
    const B = ns.List(u8);
    pub fn start() u8 {
        const v = Value{ .array = A.init() };
        return @intFromBool(v == .array);
    }
}.start, 1 };

pub const case_648 = .{ struct {
    const Item = struct { n: usize };
    const Other = struct { n: usize };
    const Ctx = struct { count: usize };
    fn walk(ctx: anytype, comptime E: type, comptime cb: fn (*Item, @TypeOf(ctx)) E!void) E!void {
        var item: Item = .{ .n = 13 };
        try cb(&item, ctx);
    }
    fn add(item: *Item, ctx: *Ctx) !void {
        if (item.n == 0) return error.Stop;
        ctx.count += item.n;
    }
    pub fn start() usize {
        var ctx: Ctx = .{ .count = 29 };
        walk(&ctx, error{Stop}, add) catch return 1;
        return ctx.count;
    }
}.start, 42 };

pub const case_649 = .{ struct {
    const Long = struct { bytes: [16]u8, port: u32 };
    const Address = union(enum) { short: u16, long: Long };
    const Socket = struct {
        handle: Handle,
        address: Address,
        const Handle = i32;
    };
    pub fn start() u8 {
        return @sizeOf(Socket) + @offsetOf(Socket, "address");
    }
}.start, 32 };

pub const case_650 = .{ struct {
    const P = struct { tag: u8, child: i8 };
    pub fn start() u8 {
        const x = P{ .tag = 7, .child = -1 };
        const c = &x.child;
        const p: *const P = @fieldParentPtr("child", c);
        return p.tag;
    }
}.start, 7 };

pub const case_651 = .{ struct {
    fn read(b: []align(2) const u8) usize {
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

pub const case_652 = .{ struct {
    const Child = struct {
        n: u8,
        pub const init: Child = .{ .n = 42 };
    };
    const disabled = false;
    const Parent = struct {
        child: if (disabled) void else Child = if (disabled) {} else .init,
    };
    pub fn start() u8 {
        var p: Parent = .{};
        p.child.n += 1;
        return p.child.n;
    }
}.start, 43 };

pub const case_653 = .{ struct {
    const Entry = struct { n: u8 };
    var entry: Entry = .{ .n = 97 };
    const Choice = union(enum(u64)) { small: *Entry, large: u64 };
    pub fn start() u8 {
        var v: Choice = undefined;
        v = .{ .small = &entry };
        const p = v.small;
        p.n += 2;
        return entry.n;
    }
}.start, 99 };

pub const case_654 = .{ struct {
    const Model = struct { name: []const u8 };
    const Data = struct {
        const model: Model = .{ .name = "xyz" };
    };
    const Counter = struct {
        n: u8,
        fn add(c: *Counter, n: u8) void {
            c.n += n;
        }
    };
    const State = struct { model: *const Model, counter: Counter };
    fn init() State {
        return make(&Data.model);
    }
    fn make(m: *const Model) State {
        return .{ .model = m, .counter = .{ .n = 5 } };
    }
    fn read(comptime x: State) u8 {
        return x.counter.n + @as(u8, @intCast(x.model.name.len));
    }
    pub fn start() u8 {
        comptime var x = init();
        const first = read(x);
        comptime x.counter.add(26);
        return first + read(x);
    }
}.start, 42 };

pub const case_655 = .{ struct {
    fn read(n: u32) !u32 {
        return if (n == 2) error.Bad else n;
    }
    fn run(n: u32) u32 {
        var sum: u32 = 1;
        var row: [2]u32 = .{ 0, 5 };
        row[0] = 1;
        const v = read(n) catch |err| switch (err) {
            error.Bad => arm: {
                sum += 3;
                break :arm 8;
            },
        };
        sum += v;
        return sum + row[1];
    }
    pub fn answer() u32 {
        return comptime run(1);
    }
}.answer, 7 };

pub const case_656 = .{ struct {
    const Cancelable = error{Canceled};
    const Timeout = union(enum) {
        none,
        pub const Error = error{Timeout};
    };
    const Gate = struct {
        const WaitError = Cancelable || Timeout.Error;
        fn waitTimed(ok: bool) WaitError!void {
            if (!ok) return error.Canceled;
        }
        fn wait(ok: bool) Cancelable!void {
            waitTimed(ok) catch |err| switch (err) {
                error.Timeout => unreachable,
                error.Canceled => |e| return e,
            };
        }
    };
    pub fn start() u8 {
        Gate.wait(true) catch return 1;
        Gate.wait(false) catch return 42;
        return 2;
    }
}.start, 42 };

pub const case_657 = .{ struct {
    const word = "DE";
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
}.main, 219 };

pub const case_658 = .{ struct {
    fn plus(n: u8) u8 {
        return n + 10;
    }
    const alias = plus;
    fn use(f: *const fn (u8) u8, n: u8) u8 {
        return f(n);
    }
    fn run(comptime tables: anytype, n: u8) u8 {
        return tables.indirect(n);
    }
    pub fn start() u8 {
        return use(&A.direct, 1) + use(&A.indirect, 2) + run(&A, 3);
    }
    const A = struct {
        fn direct(n: u8) u8 {
            return n + 3;
        }
        const indirect = selected;
        const selected = direct;
    };
}.start, 15 };

pub const case_659 = .{ struct {
    const Outer = struct {
        const Inner = struct {
            fn open() error{Busy}!*Inner {
                return error.Busy;
            }
            fn close(_: *Inner) void {}
        };
    };
    pub fn run() u8 {
        const p = Outer.Inner.open() catch return 17;
        p.close();
        return 1;
    }
}.run, 17 };

pub const case_660 = .{ struct {
    inline fn pick(a: bool, n: u8) ?u8 {
        var extra: u8 = 2;
        const text = blk: {
            if (a) {
                if (n == 0) return null;
                extra = 4;
                if (n == 1) {
                    break :blk "abc";
                }
                if (n == 2) return 0;
                extra = 6;
            }
            if (n == 4) return null;
            break :blk "hello";
        };
        return @as(u8, @intCast(text.len)) + extra;
    }
    noinline fn run(a: bool, n: u8) u8 {
        return pick(a, n) orelse 9;
    }
    pub fn start() u8 {
        return run(true, 0) + run(true, 1) + run(false, 1) + run(true, 2) + run(false, 4) + run(true, 3) - 1;
    }
}.start, 42 };

pub const case_661 = .{ struct {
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
        if (!same(sum, -3138550867693340381917894711603833208051177722232017256448) or !same(diff, 3138550867693340381917894711603833208051177722232017256447)) return 1;
        if ((comptime add(T, 3138550867693340381917894711603833208051177722232017256447, 1)) != -3138550867693340381917894711603833208051177722232017256448) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(i192, 3138550867693340381917894711603833208051177722232017256447, -3138550867693340381917894711603833208051177722232017256448, 1);
    }
}.start, 42 };

pub const case_662 = .{ struct {
    const Client = struct { names: []const []const u8, live: ?bool = null };
    const R = struct { client: ?Client = null };
    pub fn start() u8 {
        var r: R = .{};
        r.client = Client{ .names = &.{"*"}, .live = false };
        const c = r.client orelse return 1;
        if (c.live orelse true) return 2;
        return c.names[0][0];
    }
}.start, 42 };

pub const case_663 = .{ struct {
    fn size(v: anytype) usize {
        const info = @typeInfo(@TypeOf(v)).@"struct";
        if (info.field_types[0] != ?[]const u8) return 1;
        if (v.prefix) |prefix| return prefix.len;
        return v.text.len;
    }
    pub fn start() usize {
        const T = struct { prefix: ?[]const u8 = null, text: []const u8 = "abc" };
        return size(T{}) + size(T{ .prefix = "0123456789" }) * 4;
    }
}.start, 43 };

pub const case_664 = .{ struct {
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
        var p: ?*const Make(u8) = &a;
        var q: ?*const Make(i8) = &b;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_665 = .{ struct {
    pub fn main() u8 {
        return comptime check(error.A);
    }
    fn check(a: anyerror) u8 {
        if (a == error.A) return 42;
        return 1;
    }
}.main, 42 };

pub const case_666 = .{ struct {
    pub fn start() u8 {
        var a: [2]u8 = .{ 10, 40 };
        const p: [*c][2]u8 = &a;
        const elem = &p.*[1];
        if (@TypeOf(elem) != *u8) return 1;
        elem.* += 2;
        return a[1];
    }
}.start, 42 };

pub const case_667 = .{ struct {
    const Hover = struct { a: u32, b: []const u8 };
    const Either = union(enum) { one: Hover, many: []const Hover };
    fn emptyResult(comptime T: type) T {
        return switch (@typeInfo(T)) {
            .optional => null,
            else => @compileError("unsupported"),
        };
    }
    fn Result(comptime m: []const u8) type {
        if (m.len == 1) return ?Hover;
        if (m.len == 2) return ?[]const Hover;
        return ?Either;
    }
    const rows = [_]Hover{ .{ .a = 4, .b = "x" }, .{ .a = 7, .b = "yz" } };
    fn run(m: []const u8, n: u32, r: *anyopaque) !void {
        if (n == 0) return;
        if (n == 9) return error.Bad;
        if (m.len == 1) {
            const out: *?Hover = @ptrCast(@alignCast(r));
            out.* = .{ .a = n, .b = "abc" };
        } else if (m.len == 2) {
            const out: *?[]const Hover = @ptrCast(@alignCast(r));
            out.* = rows[0..n];
        } else {
            const out: *?Either = @ptrCast(@alignCast(r));
            if (n == 1) {
                out.* = .{ .one = .{ .a = 5, .b = "q" } };
            } else {
                out.* = .{ .many = &rows };
            }
        }
    }
    fn send(comptime m: []const u8, n: u32) !Result(m) {
        var result: Result(m) = emptyResult(Result(m));
        try run(m, n, @ptrCast(&result));
        return result;
    }
    fn sum(e: Either) u32 {
        return switch (e) {
            .one => |h| h.a + @as(u32, @intCast(h.b.len)),
            .many => |hs| hs[1].a * 2 + @as(u32, @intCast(hs.len)),
        };
    }
    fn get(n: u32) u32 {
        const r = send("aaa", n) catch null;
        const v = r orelse return 5;
        if (sum(v) != 16) return 6;
        return 7;
    }
    pub fn start() u8 {
        if (get(0) != 5) return 1;
        if (get(9) != 5) return 2;
        if (get(2) != 7) return 3;
        return 42;
    }
}.start, 42 };

pub const case_668 = .{ struct {
    const Loc = struct { n: u32 };
    const Row = struct { loc: Loc, value: ?Loc };
    pub fn start() u32 {
        var first: ?Row = null;
        var last: ?Row = null;
        var i: u32 = 1;
        while (i <= 3) : (i += 1) {
            const row = Row{ .loc = .{ .n = i * 10 }, .value = if (i == 1) Loc{ .n = 12 } else null };
            if (first == null) first = row;
            last = row;
        }
        const a = first orelse return 0;
        if (last.?.value != null) return 1;
        return a.value.?.n + last.?.loc.n;
    }
}.start, 42 };

pub const case_669 = .{ struct {
    fn get(comptime which: []const u8, present: bool) ?[:0]const u8 {
        if (!present) return null;
        return if (which.len == 1) "abc" else "";
    }
    pub fn start() u8 {
        const x = get("a", true) orelse return 1;
        const y = get("", true) orelse return 2;
        if (get("a", false) != null) return 3;
        return x[1] + x[x.len] + y[y.len];
    }
}.start, 98 };

pub const case_670 = .{ struct {
    fn view(comptime T: type, xs: []const T) []const T {
        return xs;
    }
    pub fn start() u8 {
        const flags = [_]u1{ 0, 1, 0 };
        const values = [_]i17{ 7, -65536, 9 };
        const zeros = [_]u0{ 0, 0 };
        if (view(u0, &zeros).len != 2) return 98;
        if (view(i17, &values)[1] != -65536) return 99;
        return view(u1, &flags)[1];
    }
}.start, 1 };

pub const case_671 = .{ struct {
    const Value = struct {
        ty: []const u8,
        payload: Payload,
        const Payload = union(enum) {
            tag: []const u8,
            variant: struct { name: []const u8, value: *const Payload },
        };
    };
    pub fn start() u8 {
        const tag: Value.Payload = .{ .tag = "green" };
        const v: Value = .{ .ty = "pkg.Item", .payload = .{ .variant = .{ .name = "color", .value = &tag } } };
        return v.payload.variant.value.tag[0];
    }
}.start, 103 };

pub const case_672 = .{ struct {
    const R = struct { label: []const u8 };
    fn get(comptime label: []const u8) R {
        return .{ .label = label };
    }
    fn data(i: u8) ![]const R {
        const prefix: []const R = &.{ comptime get("aaa"), comptime get("b"), comptime get("cc"), comptime get("dddd") };
        return switch (i) {
            0 => prefix[0..1] ++ prefix[2..3] ++ prefix[3..],
            1 => prefix[1..2] ++ prefix[3..],
            else => prefix[2..],
        };
    }
    pub fn start() usize {
        const a = data(0) catch unreachable;
        const b = data(1) catch unreachable;
        if (a[1].label[0] != 'c' or b[0].label[0] != 'b') return 0;
        return a[0].label.len * 10 + a[1].label.len + a[2].label.len + b.len + b[1].label.len;
    }
}.start, 42 };

pub const case_673 = .{ struct {
    const Failure = error{ Busy, Closed };
    const Item = struct { problem: ?Failure };
    fn classify(value: anytype) u8 {
        const T = @TypeOf(value);
        switch (@typeInfo(T)) {
            .optional => {},
            else => return 19,
        }
        if (value) |err| return if (err == error.Busy) 3 else 8;
        return 1;
    }
    fn inspect(item: Item) u8 {
        return classify(@field(item, "problem"));
    }
    pub fn start() u8 {
        return inspect(.{ .problem = error.Busy }) * 10 + inspect(.{ .problem = error.Closed }) + inspect(.{ .problem = null });
    }
}.start, 39 };

pub const case_674 = .{ struct {
    const Part = union(enum) { warn: []const u8, other };
    fn get(parts: []const Part) usize {
        const msg = for (parts) |part| {
            if (part == .warn) break part.warn;
        } else "";
        return msg.len;
    }
    pub fn start() u8 {
        const parts = [_]Part{ .other, .{ .warn = "abc" } };
        return @intCast(40 + get(&parts) + 10 * get(parts[0..1]));
    }
}.start, 43 };

pub const case_675 = .{ struct {
    const Table = struct {
        v: *const Fns,
        const Fns = struct { get: *const fn (t: *Table) u32 };
        const Impl = struct {
            base: Table,
            n: u32,
            fn init(n: u32) Impl {
                return .{ .base = .{ .v = &.{ .get = &Impl.get } }, .n = n };
            }
            fn get(t: *Table) u32 {
                const s: *Impl = @fieldParentPtr("base", t);
                return s.n;
            }
        };
    };
    fn clobber(n: u32) u32 {
        var a: [8]u32 = undefined;
        for (&a) |*p| p.* = n;
        return a[n];
    }
    pub fn start() u8 {
        var s: Table.Impl = .init(42);
        if (clobber(7) != 7) return 1;
        return @intCast(s.base.v.get(&s.base));
    }
}.start, 42 };

pub const case_676 = .{ struct {
    fn unpack(T: anytype, bits: u8) T {
        return @bitCast(bits);
    }
    noinline fn decode(T: type, bits: u8) T {
        return unpack(T, bits);
    }
    pub fn start() u8 {
        const Op = packed struct {
            n: u7,
            flag: bool,
        };
        const op = decode(Op, 42);
        return op.n;
    }
}.start, 42 };

pub const case_677 = .{ struct {
    const Mode = enum { invalid, skip, read };
    const Choice = union(enum) { none, count: u8 };
    const Options = struct { choice: Choice };
    fn value(o: Options) u8 {
        return switch (o.choice) {
            .none => 2,
            .count => |n| n,
        };
    }
    fn run(m: Mode, n: u8) u8 {
        return value(.{ .choice = switch (m) {
            .invalid => unreachable,
            .skip => .none,
            .read => .{ .count = n },
        } });
    }
    pub fn start() u8 {
        return run(.skip, 1) + run(.read, 40);
    }
}.start, 42 };

pub const case_678 = .{ struct {
    const E = error{};
    fn read() !u8 {
        const n = try comptime get(0x810000000000002a);
        if (n != try get(0x810000000000002a)) return 1;
        return @truncate(n);
    }
    pub fn start() u8 {
        return read() catch 2;
    }
    fn get(n: usize) E!usize {
        return n + 1;
    }
}.start, 43 };

pub const case_679 = .{ struct {
    fn get(mode: u8) !?u13 {
        if (mode == 0) return error.Bad;
        if (mode == 1) return null;
        return 0;
    }
    fn wide() error{Bad}!?u64 {
        return 0x8000000000000001;
    }
    fn ptr(p: *u8) !?*const u8 {
        return p;
    }
    pub fn start() u8 {
        var n: u8 = 42;
        const p = ptr(&n) catch return 3;
        const w = wide() catch return 4;
        if (w.? != 0x8000000000000001) return 5;
        const opt = get(0) catch return 11;
        if (opt == null) return 17;
        if (opt.? != 0) return 6;
        return p.?.*;
    }
}.start, 11 };

pub const case_680 = .{ struct {
    inline fn make(comptime T: type) T {
        inline for (0..498) |_| {}
        return 7;
    }
    pub fn start() u8 {
        const a = make(f32);
        const b = make(f32);
        inline for (0..1) |_| {}
        return @intFromFloat(a + b);
    }
}.start, 14 };

pub const case_681 = .{ struct {
    const Phase = enum { init, wait, ready };
    const Version = enum(u8) { old = 41, new = 42 };
    fn run(skip: bool, value: Version) u8 {
        var phase: Phase = if (skip) .ready else .init;
        var version: Version = undefined;
        while (true) {
            switch (phase) {
                .init => {
                    version = value;
                    phase = .wait;
                },
                .wait => phase = .ready,
                .ready => return if (version == .new) 42 else 41,
            }
        }
    }
    pub fn start() u8 {
        if (run(false, .old) != 41) return 0;
        return run(false, .new);
    }
}.start, 42 };

pub const case_682 = .{ struct {
    fn next(n: *u8) !?u8 {
        n.* += 1;
        if (n.* == 2) return error.Stop;
        return 1;
    }
    fn run(n: *u8) !void {
        for (0..3) |_| {
            _ = (try next(n)).?;
        }
    }
    pub fn start() u8 {
        var n: u8 = 0;
        run(&n) catch return n + 40;
        return 0;
    }
}.start, 42 };

pub const case_683 = .{ struct {
    const State = struct { n: u8 };
    const Other = struct { n: u8 };
    fn read(t: *State) u8 {
        return t.n;
    }
    fn other(t: *State) u8 {
        return t.n + 1;
    }
    inline fn consume(comptime f: anytype, args: anytype) u8 {
        return f(args[0]);
    }
    inline fn put(comptime f: anytype, args: anytype, bytes: []u8) u8 {
        const Args = @TypeOf(args);
        const Instance = struct {
            header: usize,
            args: Args,
            fn entry(raw: usize) callconv(.c) u8 {
                const self = @as(*@This(), @ptrFromInt(raw));
                return consume(f, self.args);
            }
        };
        const p: *Instance = @ptrCast(@alignCast(&bytes[0]));
        p.* = .{ .header = 9, .args = args };
        return Instance.entry(@intFromPtr(p));
    }
    fn run(t: *State, bytes: []u8) u8 {
        return put(read, .{t}, bytes) + put(other, .{t}, bytes);
    }
    pub fn start() u8 {
        var t: State = .{ .n = 42 };
        var bytes: [16]u8 align(8) = undefined;
        return run(&t, &bytes);
    }
}.start, 85 };

pub const case_684 = .{ struct {
    const Cpu = struct {
        const Model = struct { n: u8 };
    };
    const Other = struct { n: u8 };
    pub fn start() u8 {
        var array: [2]*const Cpu.Model = undefined;
        const item: Cpu.Model = .{ .n = 42 };
        array[1] = &item;
        const copy = array;
        const other: Cpu.Model = .{ .n = 9 };
        array[1] = &other;
        return copy[1].n;
    }
}.start, 42 };

pub const case_685 = .{ struct {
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
        const a = R{ .ops = &.{ .cb = safe } };
        other(a);
        return b.ops.cb(&out);
    }
}.start, 7 };

pub const case_686 = .{ struct {
    fn Handler(E: type) type {
        return *const fn (u8) E!void;
    }
    fn apply(E: type, h: Handler(E)) !void {
        try h(42);
    }
    fn check(x: u8) error{Bad}!void {
        if (x != 42) return error.Bad;
    }
    fn fail(_: u8) error{Other}!void {
        return error.Other;
    }
    pub fn start() u8 {
        apply(error{Bad}, check) catch return 0;
        apply(error{Other}, fail) catch return 42;
        return 1;
    }
}.start, 42 };

pub const case_687 = .{ struct {
    const Row = struct { v: u8 };
    fn get(i: u8) ?Row {
        if (i == 0) return null;
        return .{ .v = i };
    }
    fn read(i: u8, out: *u8) ?Row {
        return while (get(i)) |r| {
            out.* = 10;
            break r;
        } else blk: {
            out.* = 20;
            break :blk null;
        };
    }
    pub fn start() u8 {
        var n: u8 = 0;
        const row = read(42, &n).?;
        if (n != 10 or read(0, &n) != null or n != 20) return 1;
        return row.v;
    }
}.start, 42 };

pub const case_688 = .{ struct {
    const Outer = struct { key: struct {
        a: enum(u8) { zero, _ },
        b: enum(u8) { zero, one, _ },
        pub const Value = union(enum) { none, ready, pair: Pair };
        pub const Pair = struct { a: u8, b: u8 };
        pub fn pick(k: @This()) Value {
            return switch (k.a) {
                .zero => switch (k.b) {
                    .zero => .none,
                    .one => .ready,
                    _ => unreachable,
                },
                _ => .{ .pair = .{ .a = @backingInt(k.a), .b = @backingInt(k.b) } },
            };
        }
        pub fn get(k: @This()) u8 {
            return switch (k.pick()) {
                .none => 1,
                .ready => 2,
                .pair => |p| p.a + p.b,
            };
        }
    } };
    fn pick(a: u8, b: u8) u8 {
        const v: Outer = .{ .key = .{ .a = @fromBackingInt(a), .b = @fromBackingInt(b) } };
        return v.key.get();
    }
    pub fn start() u8 {
        if (pick(0, 0) != 1 or pick(0, 1) != 2) return 0;
        return pick(11, 31);
    }
}.start, 42 };

pub const case_689 = .{ struct {
    const Profile = enum { rgb, srgb };
    fn Color(p: Profile) type {
        return struct {
            const Self = @This();
            r: u8,
            fn init() Self {
                return .{ .r = if (p == .rgb) 2 else 39 };
            }
            fn convert(src: C) Self {
                return switch (src) {
                    inline .rgb, .srgb => |v| out: {
                        if (@TypeOf(v) == Self) break :out v;
                        break :out Self{ .r = v.r + 1 };
                    },
                };
            }
        };
    }
    const RGB = Color(.rgb);
    const SRGB = Color(.srgb);
    const C = union(enum) { rgb: RGB, srgb: SRGB };
    pub fn start() u8 {
        const cases = [_]struct { a: RGB, b: SRGB }{.{ .a = RGB.init(), .b = SRGB.init() }};
        return RGB.convert(.{ .rgb = cases[0].a }).r + RGB.convert(.{ .srgb = cases[0].b }).r;
    }
}.start, 42 };

pub const case_690 = .{ struct {
    fn Box(comptime n: usize) type {
        return struct {
            pub const width = n;
            base: u8,
            fn init(b: u8) @This() {
                return .{ .base = b };
            }
        };
    }
    fn read(comptime T: anytype, ctx: T, data: [T.width]u8) u8 {
        return ctx.base + data[T.width - 1];
    }
    pub fn start() u8 {
        const ctx = Box(3).init(14);
        return read(@TypeOf(ctx), ctx, .{ 1, 2, 9 });
    }
}.start, 23 };

pub const case_691 = .{ struct {
    inline fn pair(a: anytype, b: anytype) bool {
        return inner(@TypeOf(a, b), a, b);
    }
    fn inner(comptime T: type, a: T, b: T) bool {
        if (a.len != b.len) return false;
        for (a, b) |x, y| {
            if (x.len != y.len) return false;
            for (x, y) |m, n| if (m != n) return false;
        }
        return true;
    }
    fn check(rows: [][]const u8) u8 {
        if (!pair(&[_][]const u8{ "AB", "" }, rows)) return 1;
        if (pair(&[_][]const u8{ "AC", "" }, rows)) return 2;
        return 42;
    }
    pub fn start() u8 {
        var rows = [_][]const u8{ "AB", "" };
        return check(&rows);
    }
}.start, 42 };

pub const case_692 = .{ struct {
    const Value = union(enum) { one: u8, two: u8 };
    fn read(x: u8) error{Bad}!u8 {
        if (x == 0) return error.Bad;
        return x;
    }
    inline fn run(first: bool, x: u8) error{Bad}!u8 {
        const v = switch (first) {
            true => Value{ .one = try read(x) },
            false => Value{ .two = try read(x) },
        };
        return switch (v) {
            .one => |a| a,
            .two => |b| b + 1,
        };
    }
    fn call(first: bool, x: u8) u8 {
        return run(first, x) catch 3;
    }
    pub fn start() u8 {
        return call(true, 10) + call(false, 25) + call(true, 0) + call(false, 0);
    }
}.start, 42 };

pub const case_693 = .{ struct {
    pub fn main() u8 {
        var a: [0:37]u8 = undefined;
        var bytes: *[1]u8 = @ptrCast(&a);
        bytes[0] = 37;
        return a[a.len];
    }
}.main, 37 };

pub const case_694 = .{ struct {
    var gate: u32 = 0;
    fn opt(n: u32) ?u32 {
        return if (n == 3) null else n;
    }
    fn u(n: u32) ?u32 {
        return pick: {
            const v: ?u32 = blk: {
                if (n == 0) break :blk null;
                if (n == 1) {
                    gate += 1;
                    break :blk n + 6;
                }
                gate += 2;
                break :blk opt(n);
            };
            gate += 1;
            break :pick v;
        };
    }
    pub fn start() u8 {
        var bad: u32 = 0;
        if (u(0) != null) bad += 1;
        if (u(1).? != 7) bad += 1;
        if (u(3) != null) bad += 1;
        if (u(4).? != 4) bad += 1;
        if (gate != 9) return @intCast(100 + gate);
        return @intCast(42 + bad);
    }
}.start, 42 };

pub const case_695 = .{ struct {
    var cell: u8 align(8) = 41;
    fn read(i: usize) usize {
        const whole = @as(*align(8) [1]u8, &cell)[0..];
        const tail = @as(*align(8) [1]u8, &cell)[i..];
        if (@TypeOf(whole) != *align(8) [1]u8 or @TypeOf(tail) != []align(1) u8) return 1;
        if (tail.len != 0 or @intFromPtr(tail.ptr) != @intFromPtr(&cell) + 1) return 2;
        whole[0] += 1;
        return cell;
    }
    pub fn start() usize {
        return read(1);
    }
}.start, 42 };

pub const case_696 = .{ struct {
    const Table = struct { ptr: *anyopaque, call: *const fn (*anyopaque) void };
    const Holder = struct { t: *const Table };
    fn write(ctx: *anyopaque) void {
        const p: *u8 = @ptrCast(ctx);
        p.* = 42;
    }
    fn run(h: *const Holder) void {
        h.t.call(h.t.ptr);
    }
    pub fn start() u8 {
        var n: u8 = 0;
        var h: Holder = .{ .t = &.{ .ptr = &n, .call = write } };
        run(&h);
        return n;
    }
}.start, 42 };

pub const case_697 = .{ struct {
    const Item = struct { name: []const u8 };
    const Row = struct { items: []Item };
    fn view(comptime T: type, bytes: [*]align(8) u8) error{Failed}![]T {
        const p: [*]T = @ptrCast(bytes);
        return p[0..2];
    }
    fn count(comptime T: type, data: [*]align(8) u8) u8 {
        inline for (@typeInfo(T).@"struct".field_types) |Field| {
            const xs = view(@typeInfo(Field).pointer.child, data) catch return 1;
            return @intCast(xs.len + 40);
        }
        return 2;
    }
    pub fn start() u8 {
        var data: [32]u8 align(8) = undefined;
        return count(Row, &data);
    }
}.start, 42 };

pub const case_698 = .{ struct {
    pub fn start() u8 {
        var buf = [_]u8{ 2, 3 };
        if (get(&buf)) |p| {
            if (p[0] != 2) return 1;
            p[1] = 42;
        } else return 7;
        return buf[1];
    }
    fn get(xs: []u8) ?[*]u8 {
        return xs.ptr;
    }
}.start, 42 };

pub const case_699 = .{ struct {
    const Rule = union(enum) {
        pair: Pair,
        empty,
        const Pair = struct {
            a: u64,
            b: []const u8,
            fn init(a: u64) Pair {
                return .{ .a = a, .b = "!" };
            }
        };
        const fallback: Pair = .init(41);
        fn read(r: Rule) u64 {
            loop: switch (r) {
                .empty => continue :loop .{ .pair = fallback },
                .pair => |p| return p.a + p.b.len,
            }
        }
    };
    const Item = struct { rule: Rule };
    fn get(i: Item) u64 {
        return i.rule.read();
    }
    pub fn start() u64 {
        return get(.{ .rule = .empty });
    }
}.start, 42 };

pub const case_700 = .{ struct {
    const Kind = enum {
        raw,
        wrapped,
        const Metadata = union(Kind) {
            raw: void,
            wrapped: struct { count: u32 = 42 },
            fn init(kind: Kind) Metadata {
                return switch (kind) {
                    .wrapped => .{ .wrapped = .{} },
                    .raw => .raw,
                };
            }
            fn tag(m: Metadata) Kind {
                return m;
            }
        };
    };
    const Box = struct { metadata: Kind.Metadata };
    fn make(kind: Kind) Box {
        return .{ .metadata = .init(kind) };
    }
    pub fn start() u32 {
        const a = make(.raw);
        const b = make(.wrapped);
        if (a.metadata.tag() != .raw or b.metadata.tag() != .wrapped) return 0;
        return b.metadata.wrapped.count;
    }
}.start, 42 };

pub const case_701 = .{ struct {
    const Opt = struct { sel: []const union(enum) { a: u32, b: struct { x: u32, y: []const u8 } }, save: ?bool = null };
    const U = union(enum) { flag: bool, opt: Opt };
    fn count(o: Opt) u32 {
        var n: u32 = 0;
        for (o.sel) |s| n += switch (s) {
            .a => |v| v,
            .b => |b| b.x + @as(u32, @intCast(b.y.len)),
        };
        return n;
    }
    fn total(u: U) u32 {
        return switch (u) {
            .flag => |f| @intFromBool(f),
            .opt => |o| count(o),
        };
    }
    pub fn start() u32 {
        return total(.{ .opt = .{ .sel = &.{ .{ .a = 30 }, .{ .b = .{ .x = 8, .y = "abc" } } } } }) + total(.{ .flag = true });
    }
}.start, 42 };

pub const case_702 = .{ struct {
    const Item = struct { n: u8, ptr: ?*anyopaque = null, word: usize = 0 };
    const Flag = enum(u8) { no, yes };
    var saved: usize = 0;
    fn Params(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var types: [params.len]type = undefined;
        inline for (params, 0..) |param, i| types[i] = param.?;
        return @Tuple(&types);
    }
    fn run(function: anytype, args: Params(@TypeOf(function))) void {
        const Args = @TypeOf(args);
        const Handler = struct {
            fn invoke(ctx: *const anyopaque) void {
                const in: *const Args = @ptrCast(@alignCast(ctx));
                @call(.auto, function, in.*);
            }
        };
        Handler.invoke(&args);
    }
    pub fn start() u8 {
        const S = struct {
            inline fn check(a: *Item, path: []const u8, b: *Flag) void {
                b.* = .yes;
                a.n += path[0];
            }
        };
        var a = Item{ .n = 9 };
        var b: Flag = .no;
        run(S.check, .{ &a, "!", &b });
        return a.n + @backingInt(b);
    }
}.start, 43 };

pub const case_703 = .{ struct {
    const Alignment = enum(u6) { one, two, four, _ };
    const E = error{ Busy, Bad };
    const Future = opaque {};
    const Task = opaque {};
    const Box = struct { n: u8 };
    fn submit(user: ?*anyopaque, n: usize, a: Alignment, in: []const u8, b: Alignment, start: *const fn (*const anyopaque, *anyopaque) void) E!*Future {
        const src = Box{ .n = in[1] };
        var dst = Box{ .n = 0 };
        if (user == null and n == 7 and a == .four and b == .two) start(&src, &dst);
        if (dst.n == 33) return @ptrFromInt(0x1234_5678_9abc_def1);
        if (dst.n == 42) return error.Busy;
        return error.Bad;
    }
    fn copy(src: *const anyopaque, dst: *anyopaque) void {
        const x: *const Box = @ptrCast(@alignCast(src));
        const y: *Box = @ptrCast(@alignCast(dst));
        y.n = x.n;
    }
    pub fn run() u8 {
        const table = Table{ .concurrent = submit };
        const pending = table.concurrent(null, 7, .four, "A!", .two, copy);
        const first = pending catch return 3;
        if (@intFromPtr(first) != 0x1234_5678_9abc_def1) return 5;
        _ = table.concurrent(null, 7, .four, "A*", .two, copy) catch |err| return if (err == error.Busy) 42 else 2;
        return 1;
    }
    const Table = struct { concurrent: *const fn (?*anyopaque, usize, Alignment, []const u8, Alignment, *const fn (*const anyopaque, *anyopaque) void) E!*Future };
}.run, 42 };

pub const case_704 = .{ struct {
    const H = struct { pad: u64 = 9, n: u32 };
    const U = union(enum) { n: u32, none };
    noinline fn get(comptime T: type, p: ?*T) u32 {
        return if (p) |v| v.n else 1;
    }
    pub fn start() u32 {
        var h: H = .{ .n = 20 };
        var u: U = .{ .n = 300 };
        _ = .{ &h, &u };
        return get(H, &h) + get(H, null) + get(U, &u) + get(U, null);
    }
}.start, 322 };

pub const case_705 = .{ struct {
    pub fn start() u8 {
        comptime {
            var x: u32 = 0x80000001;
            const p = @as([*]i32, @ptrCast(&x));
            if (p[0] != -2147483647) unreachable;
            p[0] = -3;
            if (x != 0xfffffffd) unreachable;
            x = 37;
            if (p[0] != 37) unreachable;
        }
        return 42;
    }
}.start, 42 };

pub const case_706 = .{ struct {
    fn callback(_: u8, _: u32, _: u16) !void {}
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
}.start, 42 };

pub const case_707 = .{ struct {
    const U = union(enum) { a: u32, b: []const u8, c };
    const R = struct { n: u32, s: []const u8 };
    fn mk(i: u32) U {
        return if (i == 0) .c else if (i < 5) .{ .a = i } else .{ .b = "abc" };
    }
    fn f(i: u32) u32 {
        const u: U = mk(i);
        const r: R = switch (u) {
            .a => |x| .{ .n = x, .s = "q" },
            .b => |y| .{ .n = 9, .s = y },
            .c => return 100,
        };
        return r.n * 2 + @as(u32, @intCast(r.s.len));
    }
    fn g(i: u32) u32 {
        const H = union(enum) { a: u32, c: struct { x: u32, y: u32 } };
        const u: H = if (i == 1) .{ .a = i } else .{ .c = .{ .x = i, .y = 2 } };
        const r: R = switch (u) {
            .a => |x| .{ .n = x, .s = "q" },
            .c => |c| .{ .n = c.x, .s = "zz" },
        };
        return r.n + @as(u32, @intCast(r.s.len));
    }
    pub fn start() u8 {
        if (f(0) != 100 or f(3) != 7 or f(7) != 21 or g(1) != 2 or g(4) != 6) return 1;
        return 42;
    }
}.start, 42 };

pub const case_708 = .{ struct {
    const A = struct { n: u32 };
    const U = union(enum) { none, x: A, y: A };
    fn add(d: A) A {
        return .{ .n = d.n + 3 };
    }
    fn pick(u: U) ?A {
        return switch (u) {
            .none => null,
            .x => |d| d,
            .y => |d| add(d),
        };
    }
    fn run(u: U) u32 {
        const v = pick(u) orelse return 7;
        return v.n;
    }
    const Table = struct { call: *const fn (U) u32 };
    pub fn start() u32 {
        const t = Table{ .call = run };
        if (t.call(.none) != 7) return 1;
        if (t.call(.{ .x = .{ .n = 13 } }) != 13) return 2;
        return t.call(.{ .y = .{ .n = 39 } });
    }
}.start, 42 };

pub const case_709 = .{ struct {
    fn Row(comptime T: type) type {
        return struct { text: []const T };
    }
    fn make(comptime n: usize) [n]Row(u8) {
        const text = "x\x07";
        const rows = [2]Row(u8){ .{ .text = "!" }, .{ .text = text } };
        return rows;
    }
    fn read(i: usize) usize {
        const rows = comptime make(2);
        return rows[0].text[0] + rows[i].text[1] + rows[i].text.len;
    }
    pub fn start() usize {
        return read(1);
    }
}.start, 42 };

pub const case_710 = .{ struct {
    const A = struct { x: u8 = 42 };
    fn check(comptime T: type, p: ?*const anyopaque) u8 {
        if (p == null) return 1;
        return @as(*align(1) const T, @ptrCast(p.?)).*;
    }
    pub fn start() u8 {
        inline for (@typeInfo(A).@"struct".field_attrs) |a| return check(u8, a.default_value_ptr);
        return 0;
    }
}.start, 42 };

pub const case_711 = .{ struct {
    const Header = struct { len: u64, size: u4 };
    fn bad() error{Bad} {
        return error.Bad;
    }
    fn read(n: u32) error{Short}!u32 {
        if (n == 7) return error.Short;
        return n;
    }
    fn header(n: u32, m: u32) error{ Short, Bad }!Header {
        return switch (try read(n)) {
            0...0xfffffff0 - 1 => |v| .{ .len = v, .size = 4 },
            0xfffffff0...0xffffffff - 1 => bad(),
            0xffffffff => .{ .len = try read(m), .size = 12 },
        };
    }
    pub fn run() u32 {
        const a = header(0xffffffef, 7) catch return 1;
        if (a.len != 0xffffffef or a.size != 4) return 2;
        const b = header(0xffffffff, 23) catch return 3;
        if (b.len != 23 or b.size != 12) return 4;
        if (header(0xfffffff0, 7)) |_| return 5 else |e| if (e != error.Bad) return 6;
        if (header(7, 23)) |_| return 7 else |e| if (e != error.Short) return 8;
        if (header(0xffffffff, 7)) |_| return 9 else |e| if (e != error.Short) return 10;
        return 42;
    }
}.run, 42 };

pub const case_712 = .{ struct {
    fn pick(xs: anytype, i: usize) usize {
        return xs[0] + xs[1].len + xs[1][i] + xs[2];
    }
    fn pass(xs: anytype) usize {
        return pick(xs, 1);
    }
    fn run(s: []const u8) usize {
        return pass(.{ @as(usize, 2), s, 7 });
    }
    pub fn start() usize {
        return run("cat");
    }
}.start, 109 };

pub const case_713 = .{ struct {
    const Stream = struct { handle: u8, pending: []const u8 };
    const Entry = union(enum) { stream: Stream, server: u16 };
    fn get(addr: usize) error{Closed}!*Entry {
        if (addr == 0) return error.Closed;
        return @as(*Entry, @ptrFromInt(addr));
    }
    fn read(addr: usize) error{Closed}!u8 {
        const p = try get(addr);
        switch (p.*) {
            .stream => |*s| {
                s.handle += 1;
                return s.handle + @as(u8, @intCast(s.pending.len));
            },
            .server => |n| return @intCast(n),
        }
    }
    pub fn start() u8 {
        var e: Entry = .{ .stream = .{ .handle = 30, .pending = "abc" } };
        const x = read(@intFromPtr(&e)) catch return 1;
        if (x != 34 or e.stream.handle != 31) return 2;
        e = .{ .server = 8 };
        if (read(0)) |_| return 3 else |err| if (err != error.Closed) return 4;
        return x + (read(@intFromPtr(&e)) catch return 5);
    }
}.start, 42 };

pub const case_714 = .{ struct {
    const Index = enum(u32) { a = 3, b = 8 };
    const Data = union { pair: struct { Index, Index }, other: usize };
    fn combine(items: [2]Index) u32 {
        return @backingInt(items[0]) * 10 + @backingInt(items[1]);
    }
    pub fn start() u32 {
        const data = Data{ .pair = .{ .b, .a } };
        return combine(data.pair);
    }
}.start, 83 };

pub const case_715 = .{ struct {
    fn Width(comptime T: type, comptime x: ?T) type {
        return if (x != null) u8 else u16;
    }
    fn read(comptime T: type, comptime x: ?T, n: Width(T, x)) u8 {
        return @intCast(@sizeOf(@TypeOf(n)) * n);
    }
    pub fn start() u8 {
        return read([]const u8, "", 12) + read([]const u8, null, 15);
    }
}.start, 42 };

pub const case_716 = .{ struct {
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
        const b = [_]u32{9};
        const y: []const u32 = &b;
        return describe(@TypeOf(x)) * 10 + describe(@TypeOf(y));
    }
}.start, 25 };

pub const case_717 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            fn make(comptime T: type) type {
                return @Union(.auto, null, &.{"field"}, &.{T}, &.{.{}});
            }
        };
        const X = S.make(struct {});
        if (@sizeOf(X) != 0) return 4;
        const E = @Enum(noreturn, .exhaustive, &.{}, &.{});
        const U = @Union(.auto, E, &.{}, &.{}, &.{});
        const info = @typeInfo(U).@"union";
        if (info.field_names.len != 0 or info.tag_type.? != E) return 1;
        if (@typeInfo(info.tag_type.?).@"enum".tag_type != noreturn) return 2;
        const One = enum { only };
        const V = @Union(.auto, One, &.{"only"}, &.{u32}, &.{.{}});
        const v = @typeInfo(V).@"union";
        if (@typeInfo(v.tag_type.?).@"enum".tag_type != u0) return 3;
        return 42;
    }
}.start, 42 };

pub const case_718 = .{ struct {
    pub fn start() u8 {
        comptime var st = .{ .foo = &1, .bar = &2 };
        _ = &st;
        return @typeInfo(@TypeOf(st)).@"struct".field_names.len;
    }
}.start, 2 };

pub const case_719 = .{ struct {
    var buffer: [3]u8 = undefined;
    const Options = struct { buf: []u8 = &buffer };
    fn write(opts: Options) void {
        opts.buf[opts.buf.len - 1] = 42;
    }
    pub fn start() u8 {
        write(.{});
        return buffer[2];
    }
}.start, 42 };

pub const case_720 = .{ struct {
    pub fn start() u8 {
        const S = struct { tag: enum(u16) { a, _ } = @fromBackingInt(@intCast(999)) };
        const s: S = .{};
        return if (@backingInt(s.tag) == 999) 42 else 0;
    }
}.start, 42 };

pub const case_721 = .{ struct {
    const Footer = struct { n: u32 };
    fn check(first: ?*Footer, second: ?*Footer) u8 {
        var footer = first.?;
        const slot = @intFromPtr(&footer);
        if (slot == @intFromPtr(footer)) return 1;
        footer = second.?;
        if (slot != @intFromPtr(&footer)) return 2;
        if (@intFromPtr(footer) != @intFromPtr(second.?)) return 3;
        return 4;
    }
    pub fn start() u8 {
        var a = Footer{ .n = 5 };
        var b = Footer{ .n = 9 };
        return check(&a, &b);
    }
}.start, 4 };

pub const case_722 = .{ struct {
    fn read(b: []u8, present: bool, first: bool) u8 {
        const maybe = if (present) b.ptr else null;
        const p = if (first) maybe else if (present) b.ptr else null;
        const bytes = p orelse return 7;
        bytes[0] += 1;
        return bytes[0];
    }
    pub fn start() u8 {
        var b = [_]u8{16};
        return read(&b, true, false) + read(&b, true, true) + read(&b, false, false);
    }
}.start, 42 };

pub const case_723 = .{ struct {
    const Child = struct { id: u32 };
    const Kind = enum(u8) { first = 3, second = 11 };
    const Item = struct { label: []const u8, kind: ?Kind = null, edits: ?[]const Child = null };
    fn fill(items: []Item, i: usize, name: []const u8) void {
        items[i] = .{ .label = name, .kind = .second };
    }
    pub fn start() u8 {
        const edits = [_]Child{.{ .id = 37 }};
        var items = [_]Item{ .{ .label = "old", .kind = .first }, .{ .label = "a*b", .edits = &edits } };
        fill(&items, 1, items[1].label[1..2]);
        if (items[0].label.len != 3 or items[0].kind != .first) return 1;
        if (items[1].kind != .second or items[1].edits != null or items[1].label.len != 1) return 2;
        return items[1].label[0];
    }
}.start, 42 };

pub const case_724 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const data = [_]u8{ 2, 5, 8 };
            fn same(view: []const u8) bool {
                return &view[1] == &data[1];
            }
        };
        if (!comptime S.same(&S.data)) return 1;
        if (!S.same(&S.data)) return 2;
        return 3;
    }
}.start, 3 };

pub const case_725 = .{ struct {
    const U = union(enum) {
        n: u8,
        other: *const u8,
        inline fn init(x: ?*const u8) U {
            if (x) |ptr| return .{ .other = ptr };
            return .{ .n = 42 };
        }
    };
    pub fn start() u8 {
        const x: U = .init(null);
        return x.n;
    }
}.start, 42 };

pub const case_726 = .{ struct {
    const E = enum(u8) { a = 1, b = 3 };
    pub fn start() u8 {
        const x: E = @fromBackingInt(@intCast(1));
        return @backingInt(x);
    }
}.start, 1 };

pub const case_727 = .{ struct {
    fn labels(comptime T: type) []const [:0]const u8 {
        return switch (@typeInfo(T)) {
            .@"struct" => |info| info.field_names,
            else => comptime unreachable,
        };
    }
    const B = struct { n: u8, flag: bool };
    fn pick(args: A, other: B) u8 {
        const names = comptime labels(@TypeOf(other));
        if (@field(args, names[1])) return 99;
        return @field(args, names[0]);
    }
    const A = struct { flag: bool, n: u8 };
    pub fn start() u8 {
        return pick(.{ .flag = false, .n = 37 }, .{ .flag = true, .n = 4 });
    }
}.start, 37 };

pub const case_728 = .{ struct {
    fn read(comptime T: type, rows: []T) u8 {
        var total: u8 = 0;
        for (rows, 0..) |row, i| {
            rows[i][1] = 0;
            total += row[1];
        }
        return total;
    }
    pub fn start() u8 {
        var a = [2][3]u8{ .{ 1, 7, 3 }, .{ 4, 35, 6 } };
        return read([3]u8, &a) + a[0][1];
    }
}.start, 42 };

pub const case_729 = .{ struct {
    const H = struct { ctx: ?*anyopaque, saved: []u8, n: u8 };
    pub fn start() u8 {
        var h = H{ .ctx = null, .saved = &.{}, .n = 37 };
        return use(&h);
    }
    fn use(raw: ?*anyopaque) u8 {
        const h: *H = @ptrCast(@alignCast(raw));
        var b: [2]u8 = undefined;
        fill(h, &b);
        return b[0] + b[1];
    }
    fn fill(h: *H, b: []u8) void {
        b[0] = 4;
        b[1] = h.n;
    }
}.start, 41 };

pub const case_730 = .{ struct {
    const Doc = union(enum) { text: []const u8, content: Content };
    const Content = struct { value: []const u8 };
    const Out = struct { doc: ?Doc = null };
    noinline fn use(out: Out) u8 {
        const d = out.doc orelse return 2;
        return d.content.value[0];
    }
    fn read(src: ?[]const u8) u8 {
        return use(.{ .doc = if (src) |doc| .{ .content = .{ .value = doc } } else null });
    }
    pub fn start() u8 {
        return read("(") + read(null);
    }
}.start, 42 };

pub const case_731 = .{ struct {
    const Pair = enum(u8) { small = 3, large = 37 };
    pub fn start() u8 {
        return read(Pair);
    }
    inline fn score(comptime rows: anytype) u8 {
        comptime {
            return @backingInt(rows[1][1]) + @as(u8, @intCast(rows[0][0].len));
        }
    }
    fn read(T: type) u8 {
        const info = @typeInfo(T).@"enum";
        comptime var rows: [info.field_names.len]struct { []const u8, T } = undefined;
        inline for (info.field_names, info.field_values, 0..) |name, value, i| {
            rows[i] = .{ name, @fromBackingInt(@intCast(value)) };
        }
        return score(rows);
    }
}.start, 42 };

pub const case_732 = .{ struct {
    fn Shelf(comptime enabled: bool) type {
        const Mode = enum { idle, busy };
        const State = if (enabled) struct { mode: Mode = .busy, count: u8 = 7 } else struct { count: u32 = 32 };
        return struct { state: State = .{} };
    }
    pub fn start() usize {
        const S = Shelf(true);
        const shelf: S = .{};
        return @backingInt(shelf.state.mode);
    }
}.start, 1 };

pub const case_733 = .{ struct {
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
}.returnedEnds, 7 };

pub const case_734 = .{ struct {
    const Threaded = @This();
    busy_count: usize = 0,
    join_requested: bool = false,
    context: *anyopaque,
    var storage: u32 = 0;
    var other: u32 = 7;
    pub const init_single_threaded: Threaded = .{ .busy_count = 17, .context = &storage };
    var global_single_threaded_instance: Threaded = .init_single_threaded;
    pub const global_single_threaded: *Threaded = &global_single_threaded_instance;
    pub fn start() usize {
        const t = global_single_threaded;
        t.busy_count += 25;
        if (@intFromPtr(t.context) != @intFromPtr(&storage)) return 1;
        return global_single_threaded.busy_count;
    }
}.start, 42 };

pub const case_735 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            data: [*]const u32 = &ids,
            fn read() u8 {
                const x: @This() = .{};
                return @intCast(x.data[@backingInt(T.ok)]);
            }
            const ids = [2]u32{ 42, 15 };
        };
    }
    pub fn start() u8 {
        const A = @Enum(u8, .exhaustive, &.{"ok"}, &.{0});
        const B = @Enum(u8, .exhaustive, &.{"ok"}, &.{1});
        if (Box(A).read() != 42) return 1;
        return Box(B).read();
    }
}.start, 15 };

pub const case_736 = .{ struct {
    pub fn start() u8 {
        var mask = [3]bool{ false, true, false };
        _ = &mask;
        const a = @Vector(3, i8){ 1, -7, 3 };
        const b = [3]i16{ 300, 400, 500 };
        const v = @select(i16, mask, a, b);
        if (v[0] != 300 or v[1] != -7 or v[2] != 500) return 1;
        const x = @Vector(2, f64){ 1, -2 };
        const y = @Vector(2, f64){ -3, 4 };
        if (@select(f64, x < y, x, y)[1] != -2) return 2;
        const zeros = @select(u0, mask, undefined, undefined);
        comptime if (zeros[2] != 0) unreachable;
        var empty = @Vector(0, i32){};
        _ = &empty;
        const none = @select(i32, empty, empty, undefined);
        comptime if (@as(u0, @bitCast(none)) != 0) unreachable;
        return 0;
    }
}.start, 0 };

pub const case_737 = .{ struct {
    const base = 5;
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
}.main, 40 };

pub const case_738 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            fn get(p: *T, yes: anytype) ?*T {
                return if (yes) p else null;
            }
        };
    }
    const Item = struct { n: u8 };
    pub fn start() u8 {
        var item = Item{ .n = 11 };
        if (Box(Item).get(&item, false) != null) return 1;
        const p = Box(Item).get(&item, true) orelse return 2;
        p.n += 31;
        return item.n;
    }
}.start, 42 };

pub const case_739 = .{ struct {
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
        p.node().loc.end = 41;
        return @as(u8, @intCast(p.n.loc.end)) + p.calls;
    }
}.start, 42 };

pub const case_740 = .{ struct {
    const Identifier = union(enum) { number: u8, string: []const u8 };
    const Rpc = union(enum) {
        request: ID,
        other,
        pub const ID = Identifier;
    };
    fn parse(comptime T: type, x: u8) error{Bad}!T {
        if (x == 0) return null;
        if (x == 1) return error.Bad;
        return .{ .number = x };
    }
    fn get(x: u8) error{Bad}!u8 {
        var id: ?Rpc.ID = null;
        id = try parse(?Rpc.ID, x);
        const value = id orelse return 0;
        return value.number;
    }
    pub fn start() u8 {
        if ((get(0) catch return 2) != 0) return 3;
        if (get(1)) |_| return 4 else |err| if (err != error.Bad) return 5;
        return get(42) catch return 6;
    }
}.start, 42 };

pub const case_741 = .{ struct {
    fn run(take: bool, p: *u8) u8 {
        defer p.* += 1;
        var a = if (take) {
            p.* += 2;
            return 7;
        } else true;
        _ = &a;
        return if (a) 11 else 1;
    }
    fn fixed(p: *u8) u8 {
        defer p.* += 1;
        var a = if (2 < 1) false else {
            p.* += 4;
            return 13;
        };
        _ = &a;
        return 0;
    }
    pub fn start() u8 {
        var x: u8 = 0;
        const a = run(true, &x);
        const b = run(false, &x);
        const c = fixed(&x);
        return a + b + c + x;
    }
}.start, 40 };

pub const case_742 = .{ struct {
    const E = enum(u16) { a = 7, b = 42 };
    fn List(comptime T: type) type {
        return struct {
            items: []const T,
            fn at(self: *const @This(), i: usize) error{Bounds}!*const T {
                if (i >= self.items.len) return error.Bounds;
                return &self.items[i];
            }
        };
    }
    pub fn start() u16 {
        const list: List(E) = .{ .items = &.{ .a, .b } };
        const p = list.at(1) catch return 1;
        return @backingInt(p.*);
    }
}.start, 42 };

pub const case_743 = .{ struct {
    fn first() u8 {
        return 1;
    }
    fn second() u8 {
        return 8;
    }
    const Row = struct { f: *const fn () u8 };
    fn make(comptime impl: anytype) Row {
        const n: u8 = 17;
        const Storage = struct {
            pub const offset: u8 = n;
        };
        return .{ .f = struct {
            fn call() u8 {
                return impl() + Storage.offset;
            }
        }.call };
    }
    const rows: []const Row = &.{ make(first), make(second) };
    pub fn start() u8 {
        var sum: u8 = 0;
        for (rows) |row| sum += row.f();
        return sum;
    }
}.start, 43 };

pub const case_744 = .{ struct {
    const Kind = enum { low, high };
    const Choice = union(enum) { other: Kind, kind: Kind, T: type };
    const Row = struct { choice: Choice };
    fn make(comptime choice: Choice) Row {
        return Row{ .choice = choice };
    }
    const Table = struct {
        const rows = .{ .x = make(.{ .kind = .high }) };
    };
    fn read(comptime T: type, comptime name: []const u8, n: u8) u8 {
        switch (comptime @field(T.rows, name).choice) {
            .kind => return n + 2,
            else => @compileError("wrong arm"),
        }
    }
    pub fn start() u8 {
        return read(Table, "x", 40);
    }
}.start, 42 };

pub const case_745 = .{ struct {
    fn read(_: u8, _: *u8) error{EndOfStream}!void {
        return error.EndOfStream;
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
}.main, 26 };

pub const case_746 = .{ struct {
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
    const skip = true;
    const input: i8 = -1;
}.start, 42 };

pub const case_747 = .{ struct {
    const Outer = enum { first, second };
    const Root = Outer;
    pub fn start() u8 {
        const v = Item{ .kind = .first };
        return @backingInt(v.kind);
    }
    const Item = struct {
        kind: Kind,
        const Inner = enum { second, first };
        const Kind = Inner;
    };
}.start, 1 };

pub const case_748 = .{ struct {
    const label = make();
    fn read(args: anytype) u8 {
        return args[0][2];
    }
    pub fn start() u8 {
        return read(.{label});
    }
    fn make() *const [4]u8 {
        return "AxzB";
    }
}.start, 122 };

pub const case_749 = .{ struct {
    const Inner = struct { data: [2]u8 };
    const Outer = struct { inner: Inner };
    const Box = struct { view: []u8 };
    fn publish(b: *Box, s: *Outer) void {
        b.view = &s.inner.data;
    }
    fn run(b: *Box, x: *Outer) void {
        publish(b, x);
    }
    pub fn start() u8 {
        var a = Outer{ .inner = .{ .data = .{ 4, 9 } } };
        var other = [_]u8{ 1, 2 };
        var b = Box{ .view = &other };
        run(&b, &a);
        return b.view[1];
    }
}.start, 9 };

pub const case_750 = .{ struct {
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
    fn write(e: Entry, xs: []u8) void {
        e.result.bytes = xs;
    }
}.start, 42 };

pub const case_751 = .{ struct {
    const Flags = struct { stop: bool };
    const S = struct { comptime flags: Flags = .{ .stop = true }, n: u8 };
    fn bad() u8 {
        @compileError("unreachable fallback");
    }
    fn run(s: *S, a: ?u8) u8 {
        fallback: {
            const n: u8, const owned: bool = val: {
                if (a) |x| break :val .{ x, false };
                if (s.flags.stop) break :fallback;
                break :val .{ bad(), true };
            };
            return if (owned) 1 else n;
        }
        return s.n;
    }
    pub fn start() u8 {
        var s: S = .{ .n = 23 };
        return run(&s, 19) + run(&s, null);
    }
}.start, 42 };

pub const case_752 = .{ struct {
    const P = struct { bytes: []u8, n: usize };
    const Inner = union(enum) { saved: P, empty };
    const Kind = union(enum) { input: P, output: Inner };
    const Row = struct { kind: Kind };
    fn convert(r: Row) !Row {
        return switch (r.kind) {
            .input => |p| .{ .kind = .{ .output = .{ .saved = p } } },
            else => r,
        };
    }
    pub fn start() u8 {
        var bytes = [_]u8{ 3, 39 };
        var r = Row{ .kind = .{ .input = .{ .bytes = &bytes, .n = 2 } } };
        const a = convert(r) catch return 0;
        r.kind.input.n = 0;
        const p = a.kind.output.saved;
        p.bytes[1] += 1;
        return @intCast(bytes[1] + p.n);
    }
}.start, 42 };

pub const case_753 = .{ struct {
    pub fn start() u8 {
        const S = @Int(.signed, 1);
        if (S != i1 or S == u1) return 1;
        if (@Vector(3, S) != @Vector(3, i1)) return 2;
        if (@Vector(3, S) == @Vector(3, u1)) return 3;
        return 42;
    }
}.start, 42 };

pub const case_754 = .{ struct {
    fn count(T: type) u8 {
        switch (@typeInfo(T)) {
            inline .@"struct", .@"enum" => |info| return info.field_names.len,
            else => return 0,
        }
    }
    pub fn start() u8 {
        const S = struct { x: u8, y: u8 };
        const E = enum { a, b, c, d };
        return count(E) * 10 + count(S);
    }
}.start, 42 };

pub const case_755 = .{ struct {
    fn read() error{}!u8 {
        return 42;
    }
    fn lookup(comptime T: type) ?*const fn () error{}!T {
        if (T == void) return null;
        return read;
    }
    pub fn start() u8 {
        if (null != lookup(void)) return 1;
        const cb = lookup(u8).?;
        return cb() catch 2;
    }
}.start, 42 };

pub const case_756 = .{ struct {
    const Item = struct { id: usize, scores: ?[3]u16 = null };
    fn pick(item: Item) usize {
        if (item.scores) |v| return item.id + v[0] + v[2];
        return item.id * 2;
    }
    pub fn start() usize {
        return pick(.{ .id = 5 }) + pick(.{ .id = 3, .scores = .{ 12, 8, 17 } });
    }
}.start, 42 };

pub const case_757 = .{ struct {
    const E = enum(u32) { a, b, c };
    const Other = enum(u32) { a, b, c };
    const Data = union { left: struct { E, E }, right: struct { u32, E } };
    fn set(p: *Data, n: u8) void {
        const ptr = switch (n) {
            1 => &p.left[0],
            2 => &p.right[1],
            else => unreachable,
        };
        ptr.* = .c;
    }
    pub fn start() u8 {
        var a = Data{ .left = .{ .a, .b } };
        var b = Data{ .right = .{ 42, .a } };
        set(&a, 1);
        set(&b, 2);
        if (a.left[1] != .b or a.left[0] != .c or b.right[1] != .c) return 1;
        return @intCast(b.right[0]);
    }
}.start, 42 };

pub const case_758 = .{ struct {
    const Item = struct { n: u8 };
    fn check(n: u8) !u8 {
        const empty: anyerror!?u8 = null;
        if ((try empty) != null) return 1;
        const zero: anyerror!?u8 = 0;
        if ((try zero).? != 0) return 2;
        var item = Item{ .n = n };
        const saved: anyerror!?Item = item;
        item.n = 9;
        return (saved catch unreachable).?.n;
    }
    pub fn start() u8 {
        return check(37) catch unreachable;
    }
}.start, 37 };

pub const case_759 = .{ struct {
    const Bytes = []const u8;
    fn size(xs: Bytes) usize {
        return xs.len;
    }
    fn pick(x: bool) usize {
        var view: Bytes = "start";
        view = if (x) "A" else "z";
        const old = view;
        view = if (x) "" else "abc";
        return old[0] + size(if (x) old else view);
    }
    pub fn main() usize {
        return pick(true) + pick(false);
    }
}.main, 191 };

pub const case_760 = .{ struct {
    fn Pair(comptime K: type, comptime V: type) type {
        return struct { key: K, value: V };
    }
    fn Wrap(comptime K: type, comptime V: type) type {
        return Pair(V, K);
    }
    const Entry = Wrap(u8, u16);
    fn make(n: u8) error{Bad}!Entry {
        if (n == 0) return error.Bad;
        return .{ .key = 300, .value = n };
    }
    pub fn start() u16 {
        const e = make(7) catch return 1;
        return e.key + e.value - 265;
    }
}.start, 42 };

pub const case_761 = .{ struct {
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
        for (0..2) |_| {
            if (u == .state) return u.state.n + saved.old;
            if (u.replace(31) != 31) return 1;
        }
        return 2;
    }
}.start, 38 };

pub const case_762 = .{ struct {
    fn read() anyerror!i32 {
        return 9;
    }
    pub fn start() u8 {
        _ = read() catch unreachable;
        return 42;
    }
}.start, 42 };

pub const case_763 = .{ struct {
    comptime {
        var c: [*c]u8 = 0;
        c = 42;
        const p: *u8 = c;
        if (@intFromPtr(p) != 42) @compileError("wrong address");
    }
    pub fn start() u8 {
        return 0;
    }
}.start, 0 };

pub const case_764 = .{ struct {
    const A = enum(u6) {
        small = 1,
        natural = 3,
        large = 4,
        _,
        pub fn units(a: A) usize {
            return @as(usize, 1) << @backingInt(a);
        }
    };
    const Error = error{Empty};
    fn get(comptime T: type, comptime opt: ?A) Error!*align(if (opt) |a| a.units() else @alignOf(T)) T {
        const bytes: [*]align(16) u8 = @ptrFromInt(64);
        const a: A = opt orelse .natural;
        const p: *align(a.units()) T = @ptrCast(bytes);
        return p;
    }
    fn forward(comptime T: type, comptime opt: ?A) Error!*align(@alignOf(T)) T {
        return get(T, opt);
    }
    pub fn start() usize {
        const R = struct { n: u8 };
        const Box = struct { link: *const ?*const R };
        const b: Box = .{ .link = &null };
        const T = @TypeOf(b.link.*);
        const x = get(T, null) catch return 1;
        const y = get(T, .small) catch return 2;
        const z = forward(T, .large) catch return 3;
        return 10 * @typeInfo(@TypeOf(x)).pointer.attrs.@"align".? + @typeInfo(@TypeOf(y)).pointer.attrs.@"align".? + @typeInfo(@TypeOf(z)).pointer.attrs.@"align".?;
    }
}.start, 90 };

pub const case_765 = .{ struct {
    const R = struct { value: u32 };
    fn Table(comptime V: type) type {
        return struct {
            fn read(v: V) u8 {
                return if (v) |r| @intCast(r.value) else 2;
            }
        };
    }
    pub fn start() u8 {
        const T = Table(?R);
        return T.read(null) + T.read(.{ .value = 40 });
    }
}.start, 42 };

pub const case_766 = .{ struct {
    const Task = struct { cb: u32, set: u32 = 0, result: ?u32 = null };
    fn List(comptime T: type) type {
        return struct {
            items: []T,
            const Self = @This();
            fn one(self: *Self) *T {
                self.items.len += 1;
                return &self.items[self.items.len - 1];
            }
            fn append(self: *Self, item: T) void {
                const p = self.one();
                p.* = item;
            }
        };
    }
    pub fn start() u8 {
        var mem: [3]?Task = .{ null, null, null };
        const m: []?Task = &mem;
        var l: List(?Task) = .{ .items = m[0..0] };
        l.append(null);
        l.append(.{ .cb = 20, .result = 5 });
        const t: Task = .{ .cb = 17 };
        l.append(t);
        if (l.items.len != 3 or l.items[0] != null) return 1;
        return @intCast(l.items[1].?.cb + l.items[1].?.result.? + l.items[2].?.cb);
    }
}.start, 42 };

pub const case_767 = .{ struct {
    var log: [8]u8 = @splat(0);
    var n: usize = 0;
    fn put(c: u8) void {
        log[n] = c;
        n += 1;
    }
    fn f(ids: []const u32) error{Bad}!u32 {
        const c: u32 = blk: {
            if (ids.len == 0) break :blk 5;
            var k: u32 = 0;
            defer {
                put('d');
                k = 100;
            }
            errdefer put('e');
            for (ids) |id| {
                if (id >= 30) return error.Bad;
                k += id;
            }
            break :blk k;
        };
        put('x');
        return c;
    }
    pub fn start() u8 {
        if (f(&.{31})) |_| return 1 else |_| {}
        if (n != 2 or log[0] != 'e' or log[1] != 'd') return 2;
        n = 0;
        if ((f(&.{}) catch return 3) != 5) return 4;
        if (n != 1 or log[0] != 'x') return 5;
        n = 0;
        const r = f(&.{ 20, 22 }) catch return 6;
        if (n != 2 or log[0] != 'd' or log[1] != 'x') return 7;
        return @intCast(r);
    }
}.start, 42 };

pub const case_768 = .{ struct {
    fn fill(comptime T: type, n: u8) T {
        return @splat(n);
    }
    pub fn start() u32 {
        const a = fill([3:7]u8, 11);
        const b = comptime fill([3:9]u8, 13);
        if (a.len != 3 or a[2] != 11 or a[3] != 7) return 0;
        if (b.len != 3 or b[2] != 13) return 1;
        return b[3];
    }
}.start, 9 };

pub const case_769 = .{ struct {
    const A = enum(u6) {
        word = 2,
        pair = 3,
        fn pick(a: A) A {
            return a;
        }
        fn bytes(a: A) usize {
            return @as(usize, 1) << @backingInt(a);
        }
    };
    fn View(comptime T: type, comptime unit: A) type {
        return struct {
            const alignment: A = A.pick(unit);
            const count = @sizeOf(T);
            const Ptr = *align(alignment.bytes()) T;
            fn get(p: *align(8) u32) error{Bad}!Ptr {
                return p;
            }
            fn array(p: *align(8) [4]u8) error{Bad}!*align(alignment.bytes()) [count]u8 {
                return p;
            }
        };
    }
    pub fn start() usize {
        const V = View(u32, .word);
        var n: u32 align(8) = 42;
        const p = V.get(&n) catch return 1;
        return @typeInfo(@TypeOf(p)).pointer.attrs.@"align".?;
    }
}.start, 4 };

pub const case_770 = .{ struct {
    const Point = struct { x: u32 };
    fn Box(comptime T: type, comptime N: usize) type {
        return struct { items: [N]T = undefined, x: u32 };
    }
    fn draw(point: *Box(Point, 3)) void {
        const Helper = struct { ptr: @TypeOf(point) };
        const h = Helper{ .ptr = point };
        h.ptr.x += 2;
    }
    pub fn start() u32 {
        var p = Box(Point, 3){ .x = 40 };
        draw(&p);
        return p.x;
    }
}.start, 42 };

pub const case_771 = .{ struct {
    fn pick(comptime T: type, a: []const T, b: []const T) T {
        if (a.len != b.len) return a[1];
        return b[1];
    }
    pub fn start() u16 {
        const xs = [_]u16{ 9, 530, 33 };
        return pick(u16, xs[0..], xs[1..]) - 500 + pick(u8, "xy", "\x05z") + pick(u8, "x\x07", "");
    }
}.start, 159 };

pub const case_772 = .{ struct {
    pub fn start() u8 {
        if (check(@as(u8, 0)) == error.First) return 1;
        if (check(@as(u16, 1)) != error.Second) return 2;
        if (check(@as(u8, 1)) == error.Second) return 3;
        if (error.First != check(@as(u8, 1))) return 4;
        return 0;
    }
    noinline fn check(x: anytype) !void {
        if (@TypeOf(x) == u16) return error.Second;
        if (x != 0) return error.First;
    }
}.start, 0 };

pub const case_773 = .{ struct {
    const State = union(enum) { init: bool, done };
    fn read(x: State) u8 {
        var flag: bool = undefined;
        again: switch (x) {
            .init => |v| {
                flag = v;
                continue :again .done;
            },
            .done => break :again,
        }
        return if (flag) 40 else 2;
    }
    pub fn start() u8 {
        return read(.{ .init = true }) + read(.{ .init = false });
    }
    pub fn bad() u8 {
        return read(.done);
    }
}.start, 42 };

pub const case_774 = .{ struct {
    const Tree = struct {
        slots: [3]Level(2),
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
}.start, 40 };

pub const case_775 = .{ struct {
    const Match = *const fn ([]const u8) ?usize;
    fn count(s: []const u8) ?usize {
        return if (s.len == 0) null else s.len;
    }
    fn run(f: Match, s: []const u8) usize {
        return f(s) orelse 39;
    }
    pub fn start() u8 {
        return @intCast(run(count, "abc") + run(count, ""));
    }
}.start, 42 };

pub const case_776 = .{ struct {
    fn choose(flag: bool, a: *const u8, b: [*c]u8) u8 {
        const p = if (flag) a else b;
        if (@TypeOf(p) != [*c]const u8) return 0;
        const q: *const u8 = p;
        return q.*;
    }
    pub fn start() u8 {
        var x: u8 = 11;
        var y: u8 = 20;
        return 2 * choose(true, &x, &y) + choose(false, &x, &y);
    }
}.start, 42 };

pub const case_777 = .{ struct {
    fn Fields(comptime E: type, comptime T: type, comptime fallback: ?T) type {
        const ptr: ?*const anyopaque = if (fallback) |v| @ptrCast(&v) else null;
        const labels = @typeInfo(E).@"enum".field_names;
        return @Struct(.auto, null, labels, &@splat(T), &@splat(.{ .default_value_ptr = ptr }));
    }
    fn size(comptime E: type, comptime holes: comptime_int) comptime_int {
        var last: comptime_int = -1;
        const info = @typeInfo(E).@"enum";
        for (info.field_names, info.field_values) |_, value| {
            if (value > last) last = value;
        }
        if (last + 1 - info.field_names.len > holes) @compileError("too sparse");
        return last + 1;
    }
    pub fn build(comptime E: type, comptime T: type, comptime fallback: ?T, comptime holes: comptime_int, items: Fields(E, T, fallback)) [size(E, holes)]T {
        const n = comptime size(E, holes);
        var out: [n]T = @splat(fallback orelse undefined);
        inline for (@typeInfo(@TypeOf(items)).@"struct".field_names) |name| {
            const key = @field(E, name);
            const i = @as(usize, @intCast(@backingInt(key)));
            out[i] = @field(items, name);
        }
        return out;
    }
    fn required(comptime E: type, comptime T: type, comptime holes: comptime_int, items: Fields(E, T, null)) [size(E, holes)]T {
        return build(E, T, null, holes, items);
    }
    pub fn start() i32 {
        const E = enum(i4) { a = 4, b = 6, c = 2 };
        var value: bool = false;
        _ = &value;
        const array = required(E, bool, 4, .{ .a = true, .b = value, .c = true });
        return if (array[4] and !array[6] and array[2]) 42 else 1;
    }
}.start, 42 };

pub const case_778 = .{ struct {
    fn score(input: []const u8) u8 {
        var n: u8 = 0;
        for (input) |c| {
            if (switch (c) {
                0 => break,
                '!' => true,
                else => false,
            }) n += 40;
            n += 1;
        }
        return n;
    }
    pub fn start() u8 {
        return score("a!\x00!");
    }
}.start, 42 };

pub const case_779 = .{ struct {
    const Item = struct { n: u8 };
    const Ty = struct { x: u64 };
    const E = error{Bad};
    fn get(n: u8) E!?struct { Item, ?Ty } {
        if (n == 1) return null;
        return try inner(n);
    }
    fn inner(n: u8) E!?struct { Item, ?Ty } {
        if (n == 0) return error.Bad;
        if (n == 2) return .{ .{ .n = n }, null };
        return .{ .{ .n = n }, .{ .x = 3 } };
    }
    fn read(n: u8) u8 {
        const pair = (get(n) catch return 1) orelse return 2;
        const ty = pair[1] orelse return pair[0].n;
        return @intCast(pair[0].n + ty.x);
    }
    fn sum(n: u8) E!u8 {
        var i: u8 = 1;
        var total: u8 = 0;
        while (i < n) : (i += 1) {
            const item, const opt = try get(i) orelse continue;
            total += item.n;
            const ty = opt orelse continue;
            total += @intCast(ty.x);
        }
        return total;
    }
    pub fn start() u8 {
        if ((sum(4) catch return 1) != 8) return 2;
        return read(0) + read(1) + read(2) + read(34);
    }
}.start, 42 };

pub const case_780 = .{ struct {
    const Level = enum(u8) { info = 13, err = 29 };
    const Item = struct { tag: union(enum) { first, second: u8 } };
    const Report = struct { level: ?Level = null };
    fn write(out: *Report, item: Item) void {
        out.* = .{ .level = switch (item.tag) {
            .first => .info,
            else => .err,
        } };
    }
    pub fn start() u8 {
        var out: Report = .{};
        write(&out, .{ .tag = .first });
        if (out.level != .info) return 1;
        write(&out, .{ .tag = .{ .second = 5 } });
        return if (out.level == .err) 42 else 2;
    }
}.start, 42 };

pub const case_781 = .{ struct {
    const Mode = enum {
        add,
        sub,
        inline fn apply(comptime mode: Mode, x: u8) u8 {
            return switch (mode) {
                .add => x + 3,
                .sub => x - 2,
            };
        }
    };
    fn adjust(comptime T: type, n: T) u8 {
        const result: u8 = switch (T) {
            u8 => blk: {
                const mode = Mode.sub;
                if (n < 2) return 30;
                break :blk mode.apply(n);
            },
            else => @compileError("unused"),
        };
        return Mode.add.apply(result);
    }
    pub fn start() u8 {
        return adjust(u8, 11) + adjust(u8, 1);
    }
}.start, 42 };

pub const case_782 = .{ struct {
    const Item = struct { n: u8 };
    fn parse(c: u8, n: *usize) error{Bad}!Item {
        errdefer n.* = 40;
        if (c == '!') return error.Bad;
        n.* = 1;
        return Item{ .n = c };
    }
    fn append(item: Item) error{Bad}!void {
        if (item.n == '?') return error.Bad;
    }
    fn read(text: []const u8, out: *usize) error{Bad}!void {
        var i: usize = 0;
        while (i != text.len) {
            var n: usize = undefined;
            errdefer out.* = i + n;
            try append(try parse(text[i], &n));
            i += n;
        }
    }
    pub fn start() usize {
        var out: usize = 0;
        read("ab!", &out) catch {};
        if (out != 42) return 1;
        read("abc?", &out) catch return out;
        return 2;
    }
}.start, 4 };

pub const case_783 = .{ struct {
    fn Selected() type {
        var methods: []const [:0]const u8 = &.{};
        methods = methods ++ [1][:0]const u8{"one"};
        methods = methods ++ [1][:0]const u8{"two!"};
        const names: []const []const u8 = methods ++ .{"other"};
        return [names[0].len + names[1].len + names[2].len]u8;
    }
    pub fn start() u8 {
        return @sizeOf(Selected()) + 30;
    }
}.start, 42 };

pub const case_784 = .{ struct {
    const Wrapper = struct { T: type, n: comptime_int };
    fn wrap(comptime T: type) Wrapper {
        return Wrapper{ .n = 35, .T = T };
    }
    pub fn start() u8 {
        const w = wrap(i32);
        if (w.T != i32 or wrap(u8).T != u8) return 1;
        return w.n + 7;
    }
}.start, 42 };

pub const case_785 = .{ struct {
    const Input = struct { n: u8 };
    const View = struct { bytes: []const u8 };
    const Builder = struct {
        ptr: *const Input,
        bytes: []const u8,
        fn view(self: *const Builder) View {
            return .{ .bytes = self.bytes };
        }
    };
    const State = struct { data: View };
    fn make(flag: bool) error{Oops}!State {
        const input: Input = .{ .n = 4 };
        const other: View = .{ .bytes = "" };
        const builder: Builder = .{ .ptr = &input, .bytes = "*" };
        return .{ .data = if (flag) other else builder.view() };
    }
    pub fn start() u8 {
        const a = make(true) catch return 1;
        const b = make(false) catch return 2;
        return @intCast(a.data.bytes.len + b.data.bytes[0]);
    }
}.start, 42 };

pub const case_786 = .{ struct {
    fn choose(comptime o: struct { text: ?[]const u8 = null, skip: bool = false }) u8 {
        const x = answer: {
            if (o.text) |text| attempt: {
                if (o.skip) break :attempt;
                break :answer text.len;
            }
            break :answer 7;
        };
        return x;
    }
    pub fn start() u8 {
        return choose(.{}) + choose(.{ .text = "abc" }) + choose(.{ .text = "a", .skip = true });
    }
}.start, 17 };

pub const case_787 = .{ struct {
    fn ends(comptime T: type, comptime sentinel: T, expected: [:sentinel]const T, actual: [:sentinel]const T) T {
        return expected[expected.len] + actual[actual.len];
    }
    pub fn start() u16 {
        return ends(u16, 7, &.{}, &[_:7]u16{4});
    }
}.start, 14 };

pub const case_788 = .{ struct {
    const E = enum(u32) { empty, item, _ };
    fn pick(xs: []const u8) u8 {
        var total: u8 = 0;
        for (xs) |x| {
            var tag: E = .empty;
            var payload: E = undefined;
            if (x != 0) {
                tag = .item;
                payload = if (x == 3) @fromBackingInt(@intCast(3)) else @fromBackingInt(@intCast(39));
            }
            if (tag != .empty or x == bad) total += @intCast(@backingInt(payload));
        }
        return total;
    }
    pub fn start() u8 {
        return pick(&.{ 3, 0, 39 });
    }
    const bad = 1;
}.start, 42 };

pub const case_789 = .{ struct {
    const Other = union(enum) { raw: []const u8, decoded: []const u8 };
    const Piece = union(enum) {
        raw: []const u8,
        decoded: []const u8,
        pub const fallback: Piece = .{ .decoded = "123" };
    };
    const Item = struct { part: Piece = Piece.fallback };
    pub fn start() u8 {
        const it: Item = .{};
        return it.part.decoded[1];
    }
}.start, 50 };

pub const case_790 = .{ struct {
    const E = enum(u8) {
        a = 3,
        b = 7,
        _,
        const alias: @This() = .a;
    };
    fn pick(x: E) u8 {
        return switch (x) {
            .alias => 1,
            inline else => |tag| @backingInt(tag) - 5,
            @as(E, @fromBackingInt(@intCast(5))) => 3,
            _ => 4,
        };
    }
    pub fn start() u8 {
        return pick(.a) + pick(.b) * 2 + pick(@fromBackingInt(5)) * 4 + pick(@fromBackingInt(6)) * 8;
    }
}.start, 49 };

pub const case_791 = .{ struct {
    fn View(comptime P: type, comptime end: u8) type {
        return @Pointer(.slice, @typeInfo(P).pointer.attrs, u8, end);
    }
    fn view(p: anytype, comptime end: u8, n: usize) View(@TypeOf(p), end) {
        return p[0..n :end];
    }
    pub fn start() u8 {
        const bytes: []const u8 = "*";
        return view(bytes.ptr, 0, 1)[0];
    }
}.start, 42 };

pub const case_792 = .{ struct {
    const Kind = enum(u8) {
        low,
        high,
        fn isHigh(k: Kind) bool {
            return k == .high;
        }
    };
    const Options = struct {
        const code = 7;
        comptime {
            if (!current.isHigh()) @compileError("invalid options");
        }
        const current: Kind = .high;
    };
    pub fn start() u8 {
        return Options.code;
    }
}.start, 7 };

pub const case_793 = .{ struct {
    fn View(comptime T: type) type {
        return struct {
            fn read(x: *const T) u8 {
                return x[2];
            }
            fn first(rows: []const T) ?*const T {
                if (rows.len == 0) return null;
                return &rows[0];
            }
        };
    }
    pub fn start() u8 {
        const a = [1][3]u8{.{ 1, 2, 42 }};
        const V = View([3]u8);
        if (V.first(&.{}) != null) return 0;
        return V.read(V.first(&a).?);
    }
}.start, 42 };

pub const case_794 = .{ struct {
    fn pick(a: anytype, b: anytype, c: anytype) @TypeOf(c, a, b) {
        return a;
    }
    pub fn start() u8 {
        const a = @Vector(3, f32){ 1, 42, 3 };
        const b = @Vector(3, f64){ 4, 5, 6 };
        const x = pick(a, b, a);
        const y = comptime pick(b, a, b);
        if (@TypeOf(x) != @Vector(3, f64) or @TypeOf(y) != @Vector(3, f64)) return 1;
        if (y[2] != 6) return 2;
        return @intFromFloat(x[1]);
    }
}.start, 42 };

pub const case_795 = .{ struct {
    fn add(comptime T: type, a: T, b: anytype) T {
        return a + b;
    }
    fn read(a: i16, b: []const u8) i16 {
        return a + b[1];
    }
    pub fn start() i16 {
        const generic = .{ i16, @as(i8, -60), @as(u8, 4) };
        const args = .{ @call(.auto, add, generic), "ab" };
        return @call(.auto, read, args);
    }
}.start, 42 };

pub const case_796 = .{ struct {
    inline fn unwrap(x: ?i64, fallback: i64) i64 {
        return x orelse fallback;
    }
    fn take(x: ?i64) i64 {
        return unwrap(x, 42);
    }
    pub fn start() u8 {
        const absent = comptime take(null);
        const zero = comptime take(0);
        if (absent != 42 or zero != 0) return 1;
        if (take(null) != absent or take(0) != zero) return 2;
        if (take(-9223372036854775808) != -9223372036854775808) return 3;
        return 42;
    }
}.start, 42 };

pub const case_797 = .{ struct {
    const V = @Vector(4, u8);
    fn Width(comptime T: type) type {
        return if (@typeInfo(T) == .vector) V else u8;
    }
    fn run(a: anytype, b: Width(@TypeOf(a))) u8 {
        return (a + b)[2];
    }
    pub fn start() u8 {
        return run(V{ 1, 2, 3, 4 }, @as(V, @splat(39)));
    }
}.start, 42 };

pub const case_798 = .{ struct {
    const Kind = enum(u8) { low = 3, high = 40 };
    const Choice = union(enum) { other: void, kind: Kind, T: type };
    const Row = struct { choice: Choice };
    fn make(comptime choice: Choice) Row {
        return Row{ .choice = choice };
    }
    const Table = struct {
        const rows = .{ .x = make(.{ .kind = .high }) };
    };
    fn add(comptime row: Row, n: u8) u8 {
        switch (comptime row.choice) {
            .kind => |k| return n + @backingInt(k),
            else => @compileError("wrong arm"),
        }
    }
    fn read(comptime T: type, comptime name: []const u8, n: u8) u8 {
        const row: Row = @field(T.rows, name);
        return add(row, n) + add(@field(T.rows, name), n + 1);
    }
    pub fn start() u8 {
        return read(Table, "x", 2);
    }
}.start, 85 };

pub const case_799 = .{ struct {
    const Pair = struct { a: u8 = 5, b: u8 = 7 };
    inline fn make() Pair {
        comptime {
            var pair = Pair{};
            pair.b += pair.a;
            return pair;
        }
    }
    pub fn start() u8 {
        const result = make();
        return result.a * 6 + result.b;
    }
}.start, 42 };

pub const case_800 = .{ struct {
    const unit = {};
    fn clear(p: *void) void {
        p.* = {};
    }
    fn part(n: usize) []align(8) void {
        return @as([*]align(8) void, undefined)[3..n];
    }
    pub fn start() usize {
        var x = unit;
        clear(&x);
        const a = part(12);
        clear(&a[8]);
        return a.len + part(3).len;
    }
}.start, 9 };

pub const case_801 = .{ struct {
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

pub const case_802 = .{ struct {
    const U = union(enum(u2)) { a: u64, b: u64, c: noreturn };
    const E = enum(u2) { a, b };
    fn make(comptime T: type, tag: E, n: u64) T {
        return if (T == U) switch (tag) {
            inline else => |t| @unionInit(T, @tagName(t), n),
        } else unreachable;
    }
    pub fn start() u64 {
        const x = make(U, .b, 37);
        const y = make(U, .a, 5);
        return x.b + y.a;
    }
}.start, 42 };

pub const case_803 = .{ struct {
    fn dec(x: u8) error{End}!u8 {
        if (x == 2) return error.End;
        return x - 1;
    }
    pub fn start() u8 {
        var x: u8 = 6;
        var steps: u8 = 0;
        while (steps < 8) : (steps += 1) {
            x = dec(x) catch break;
        }
        return steps * 10 + x;
    }
}.start, 42 };

pub const case_804 = .{ struct {
    const Store = struct {
        const Reader = struct {
            const Open = error{Missing};
            const Read = error{Empty};
        };
        const Item = struct {
            const Failure = Reader.Open || Reader.Read;
            fn read() Failure!void {
                return error.Missing;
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
}.start, 11 };

pub const case_805 = .{ struct {
    const Row = struct { n: u8 };
    const E = error{Bad};
    noinline fn get(n: u8) E!Row {
        if (n == 1) return error.Bad;
        return .{ .n = n };
    }
    noinline fn opt(n: u8) E!?u8 {
        if (n == 0) return null;
        if (n == 4) return error.Bad;
        if (n == 5) return 1;
        return n + 1;
    }
    inline fn choose(a: bool, n: u8) E!?Row {
        const response = blk: {
            if (a and n != 0) {
                break :blk try get(n);
            }
            const next = (try opt(n)) orelse return null;
            break :blk try get(next);
        };
        return response;
    }
    noinline fn run(a: bool, n: u8) u8 {
        const row = (choose(a, n) catch return 1) orelse return 2;
        return row.n;
    }
    pub fn start() u8 {
        return run(false, 0) + run(true, 1) + run(false, 2) + run(true, 34) + run(false, 4) + run(false, 5);
    }
}.start, 42 };

pub const case_806 = .{ struct {
    const A = enum(u6) {
        word = 2,
        pair = 3,
        fn pick(a: A) A {
            return a;
        }
        fn bytes(a: A) usize {
            return @as(usize, 1) << @backingInt(a);
        }
    };
    fn View(comptime T: type, comptime unit: A) type {
        return struct {
            const alignment: A = A.pick(unit);
            const count = @sizeOf(T);
            const Ptr = *align(alignment.bytes()) T;
            fn get(p: *align(8) u32) error{Bad}!Ptr {
                return p;
            }
            fn array(p: *align(8) [4]u8) error{Bad}!*align(alignment.bytes()) [count]u8 {
                return p;
            }
        };
    }
    pub fn start() usize {
        const V = View(u32, .pair);
        var n: u32 align(8) = 42;
        const p = V.get(&n) catch return 1;
        return @typeInfo(@TypeOf(p)).pointer.attrs.@"align".?;
    }
}.start, 8 };

pub const case_807 = .{ struct {
    const Options = struct { addr: ?usize, context: ?*u8 };
    fn read(o: Options) u8 {
        const n = o.addr orelse return 7;
        return if (n == 0) 11 else if (n == 0x8000000000000001) 13 else 17;
    }
    fn pick(o: Options) u8 {
        return read(.{
            .addr = a: {
                if (o.addr) |a| break :a a;
                if (o.context != null) break :a null;
                break :a @returnAddress();
            },
            .context = o.context,
        });
    }
    pub fn start() u8 {
        var n: u8 = 0;
        if (pick(.{ .addr = 0, .context = &n }) != 11) return 1;
        if (pick(.{ .addr = 0x8000000000000001, .context = null }) != 13) return 2;
        return pick(.{ .addr = null, .context = &n });
    }
}.start, 7 };

pub const case_808 = .{ struct {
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
    const item: Item = .{ .content = .{ .custom = .{ .f = get } } };
}.start, 42 };

pub const case_809 = .{ struct {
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
        if (!same(sum, 6) or !same(diff, 680564733841876926926749214863536422905)) return 1;
        if ((comptime add(T, 680564733751732884243852903041027709046, 90144042682896311822508713872)) != 6) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u129, 680564733751732884243852903041027709046, 90144042682896311822508713865, 90144042682896311822508713872);
    }
}.start, 42 };

pub const case_810 = .{ struct {
    const Header = extern struct { signature: [2]u8 align(1), count: u16 align(1) };
    fn read(n: u8) !Header {
        var buf = [4]u8{ 1, 2, n, 0 };
        const bytes = buf[0..];
        const header: *align(1) Header = @ptrCast(bytes.ptr);
        return header.*;
    }
    pub fn start() u8 {
        const h = read(40) catch return 0;
        return @intCast(h.count + h.signature[1]);
    }
}.start, 42 };

pub const case_811 = .{ struct {
    const Value = union(enum) { n: u32, m: u64 };
    fn set(p: *?[]Value, v: []Value) void {
        p.* = v;
    }
    pub fn start() u8 {
        var a: [2]Value = .{ .{ .n = 20 }, .{ .m = 22 } };
        var o: ?[]Value = null;
        set(&o, &a);
        const s = o orelse return 1;
        return @intCast(s[0].n + s[1].m);
    }
}.start, 42 };

pub const case_812 = .{ struct {
    const State = struct { saved: []const u8 };
    const Sink = struct { ctx: *anyopaque };
    fn put(sink: Sink, bytes: []u8, data: []const u8) void {
        const state: *State = @ptrCast(@alignCast(sink.ctx));
        bytes[0] = data[0] + 1;
        const other = State{ .saved = bytes };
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
}.start, 43 };

pub const case_813 = .{ struct {
    fn read(n: u8, item: *u8) error{ Skip, Lost, Bad }!*u8 {
        if (n == 1) return error.Skip;
        if (n == 2) return error.Lost;
        if (n == 3) return error.Bad;
        return item;
    }
    fn choose(n: u8, item: *u8, other: *u8) error{ Bad, Lost }!*u8 {
        if (n != 0) attempt: {
            return read(n, item) catch |err| switch (err) {
                error.Skip => break :attempt,
                else => |e| return e,
            };
        }
        return other;
    }
    fn probe(n: u8) u8 {
        var a: u8 = 7;
        var b: u8 = 9;
        const value = choose(n, &a, &b) catch |err| return if (err == error.Lost) 4 else 5;
        return value.*;
    }
    pub fn start() u8 {
        if (probe(0) != 9 or probe(1) != 9 or probe(2) != 4 or probe(3) != 5) return 0;
        return probe(4);
    }
}.start, 7 };

pub const case_814 = .{ struct {
    inline fn swap(comptime T: type, x: T) T {
        return @byteSwap(x);
    }
    fn probe(comptime T: type, x: T) u8 {
        const a = swap(T, x);
        if (a[0] != 0x23 << 128 or a[1] != 1) return 1;
        return 0;
    }
    fn check(comptime T: type, comptime x: T) u8 {
        const a = comptime swap(T, x);
        if (a[0] != 0x23 << 128 or a[1] != 1) return 2;
        return probe(T, x);
    }
    pub fn main() u8 {
        return check(@Vector(2, u136), .{ 0x23, 1 << 128 });
    }
}.main, 0 };

pub const case_815 = .{ struct {
    pub fn start() usize {
        const S = struct {
            const E = enum(E.IntTag) {
                const IntTag = u16;
                a,
                b,
            };
        };
        const val: S.E = .b;
        return @sizeOf(S.E) + @backingInt(val);
    }
}.start, 3 };

pub const case_816 = .{ struct {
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
}.bodyRuns, 302 };

pub const case_817 = .{ struct {
    const Str = []const u8;
    const S = struct {
        const a = [_][2]Str{ .{ "x", "xx" }, .{ "yy", "y" } };
        const b = [_][2]Str{ .{ "1", "2" }, .{ "3", "4" } };
        fn get(v: bool, i: usize, j: usize) Str {
            const m = switch (v) {
                true => a,
                false => b,
            };
            return m[i][j];
        }
    };
    pub fn start() u8 {
        if (S.get(true, 1, 0)[1] != 'y') return 1;
        return S.get(false, 0, 1)[0];
    }
}.start, 50 };

pub const case_818 = .{ struct {
    const depth = 1;
    const Page = struct {
        const width = 3;
        const Options = struct { line: ?[width]u8 = null };
        rows: [depth + 1][width]u8,
        value: u8,
        fn make(options: Options) Page {
            if (options.line) |line| return .{ .rows = undefined, .value = line[2] };
            return .{ .rows = undefined, .value = 5 };
        }
    };
    pub fn start() u8 {
        if (Page.make(.{}).rows.len != 2) return 0;
        return Page.make(.{}).value + Page.make(.{ .line = .{ 1, 2, 37 } }).value;
    }
}.start, 42 };

pub const case_819 = .{ struct {
    pub fn start() u8 {
        var n: u8 = 0;
        inline for (0..4) |i| {
            comptime {
                if (i == 1 or i == 3) {
                    continue;
                }
            }
            n += 20 + i;
        }
        return n;
    }
}.start, 42 };

pub const case_820 = .{ struct {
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
        return run(1);
    }
}.main, 18 };

pub const case_821 = .{ struct {
    fn pick(comptime T: type, present: bool) ?T {
        if (present) return .ok;
        return null;
    }
    pub fn start() u8 {
        const A = @Enum(u8, .exhaustive, &.{"ok"}, &.{42});
        const B = @Enum(u8, .exhaustive, &.{"ok"}, &.{42});
        if (pick(A, false) != null) return 1;
        if (pick(B, false) != null) return 2;
        const value: A = pick(A, true).?;
        return @backingInt(value);
    }
}.start, 42 };

pub const case_822 = .{ struct {
    const Point = struct { x: u32, y: u32 };
    fn Buffer(comptime T: type, comptime N: usize) type {
        return struct {
            const Self = @This();
            items: [N]T = undefined,
            count: usize,
            fn init(n: usize) Self {
                return .{ .count = n };
            }
        };
    }
    pub fn start() usize {
        var buf = Buffer(Point, 3).init(2);
        buf.items[2] = .{ .x = 11, .y = 40 };
        return buf.count + buf.items[2].y;
    }
}.start, 42 };

pub const case_823 = .{ struct {
    fn f() u32 {
        return 0;
    }
    pub fn probe() u8 {
        const T = fn () u32;
        const a: T = undefined;
        const b: *const T = undefined;
        if (@TypeOf(a, b) != *const fn () u32) return 1;
        if (@TypeOf(b, a) != *const fn () u32) return 2;
        if (@TypeOf(f, &f) != *const fn () u32) return 3;
        return 42;
    }
}.probe, 42 };

pub const case_824 = .{ struct {
    const Point = struct { x: u32, y: u32 };
    fn read(p: Point) u8 {
        var a: ?Point, const b: u8 = .{ p, 2 };
        const n: u8 = @intCast(a.?.x);
        a = null;
        return if (a == null) n + b else 1;
    }
    pub fn start() u8 {
        return read(.{ .x = 40, .y = 9 });
    }
}.start, 42 };

pub const case_825 = .{ struct {
    fn mix(t: anytype, comptime bias: u8, v: anytype, x: u8) u8 {
        return @max(t[0], v[1]) + x + bias;
    }
    pub fn start() u8 {
        return mix(.{@as(u8, 7)}, 2, @Vector(2, u8){ 3, 31 }, 9);
    }
}.start, 42 };

pub const case_826 = .{ struct {
    fn add(n: *u8) void {
        n.* += 2;
    }
    fn pick(x: u8) u8 {
        var n = x;
        switch (x) {
            1, 2 => add(&n),
            else => undefined,
        }
        return n;
    }
    pub fn start() u8 {
        return pick(1) + pick(39);
    }
}.start, 42 };

pub const case_827 = .{ struct {
    fn Box(comptime T: type) type {
        return Storage(T, u8);
    }
    fn Storage(comptime T: type, comptime N: type) type {
        return struct {
            bytes: [*]const N,
            pub const Element = T;
        };
    }
    const Byte = Box(U);
    const U = union(enum) { data: Byte, none };
    pub fn start() u8 {
        var a = [_]u8{ 11, 21 };
        const u = U{ .data = .{ .bytes = &a } };
        a[1] = 42;
        return u.data.bytes[1];
    }
}.start, 42 };

pub const case_828 = .{ struct {
    const Map = struct {
        key: u8,
        fn get(self: Map, key: u8) u8 {
            return if (key == self.key) 42 else 0;
        }
    };
    const Owner = struct {
        fn make() Map {
            if (!@inComptime()) unreachable;
            return .{ .key = 3 };
        }
        const map = make();
        fn lookup(k: u8) u8 {
            return map.get(k);
        }
    };
    pub fn start() u8 {
        return Owner.lookup(3) + Owner.lookup(4) * 2;
    }
}.start, 42 };

pub const case_829 = .{ struct {
    const Handler = struct {
        n: u32,
        pub fn plain(h: *Handler, k: u32) u32 {
            return h.n + k;
        }
        pub fn maybe(h: *const Handler, k: u32) !u32 {
            if (k > 9) return error.Big;
            return h.n * k;
        }
        pub fn nothing(h: *Handler, k: u32) void {
            h.n += k;
        }
        pub fn free(k: u32) u32 {
            return k;
        }
    };
    fn Result(comptime H: type, comptime name: []const u8) type {
        if (!@hasDecl(H, name) and !@hasField(H, name)) @compileError("missing " ++ name);
        const func = @field(H, name);
        const Func = switch (@typeInfo(@TypeOf(func))) {
            .pointer => |info| switch (info.size) {
                .one => info.child,
                .many, .slice, .c => @TypeOf(func),
            },
            else => @TypeOf(func),
        };
        const Return = switch (@typeInfo(Func)) {
            .@"fn" => |info| info.return_type.?,
            else => @compileError("not a function"),
        };
        return switch (@typeInfo(Return)) {
            .error_union, .error_set => Return,
            else => error{}!Return,
        };
    }
    fn call(ptr: anytype, comptime name: []const u8, args: anytype) Result(@TypeOf(ptr.*), name) {
        const H = @TypeOf(ptr.*);
        const func = @field(H, name);
        const info = switch (@typeInfo(@TypeOf(func))) {
            .pointer => |info| switch (info.size) {
                .one => @typeInfo(info.child).@"fn",
                .many, .slice, .c => comptime unreachable,
            },
            .@"fn" => |info| info,
            else => comptime unreachable,
        };
        if (info.param_types.len >= 1) switch (info.param_types[0].?) {
            H, *H, *const H => {},
            else => return @call(.auto, func, args),
        } else return @call(.auto, func, args);
        return switch (info.param_types[0].?) {
            H => @call(.auto, func, .{ptr.*} ++ args),
            *H, *const H => @call(.auto, func, .{ptr} ++ args),
            else => comptime unreachable,
        };
    }
    pub fn start() u8 {
        var h: Handler = .{ .n = 5 };
        var sum: u32 = 0;
        if (call(&h, "plain", .{@as(u32, 6)})) |r| sum += r else |_| return 1;
        if (call(&h, "nothing", .{@as(u32, 2)})) |r| {
            if (@TypeOf(r) != void) return 9;
        } else |_| return 2;
        if (call(&h, "maybe", .{@as(u32, 3)})) |r| sum += r else |_| return 3;
        if (call(&h, "maybe", .{@as(u32, 10)})) |_| return 4 else |e| if (e != error.Big) return 5;
        if (call(&h, "free", .{@as(u32, 11)})) |r| sum += r else |_| return 6;
        return @intCast(sum);
    }
}.start, 43 };

pub const case_830 = .{ struct {
    const Store = struct { gen: u64, next: ?*Store, n: u8 };
    const Handle = struct { store: ?*Store };
    fn get(h: *Handle) u8 {
        return (h.store orelse return 1).n;
    }
    fn deep(h: *Handle) ?u8 {
        return ((h.store orelse return null).next orelse return 9).n;
    }
    fn set(h: *Handle, v: u8) void {
        (h.store orelse return).n += v - 5;
    }
    pub fn start() u8 {
        var h: Handle = .{ .store = null };
        if (get(&h) != 1 or deep(&h) != null) return 2;
        var b: Store = .{ .gen = 1, .next = null, .n = 20 };
        var a: Store = .{ .gen = 1, .next = &b, .n = 5 };
        h.store = &a;
        set(&h, 22);
        return get(&h) + (deep(&h) orelse 0);
    }
}.start, 42 };

pub const case_831 = .{ struct {
    const Config = union(enum) {
        pub const keys = &.{ "ab", "cdef" };
    };
    const Options = struct { keys: []const []const u8 = Config.keys };
    noinline fn check(o: Options) u8 {
        return if (o.keys.len == 2 and o.keys[0][1] == 'b' and o.keys[1][2] == 'e') 42 else 0;
    }
    pub fn start() u8 {
        return check(.{});
    }
}.start, 42 };

pub const case_832 = .{ struct {
    const Io = struct {
        pub const Cancelable = error{Canceled};
    };
    pub fn start() u8 {
        const U = union(enum) { foo: bool, bar: Io.Cancelable!void, baz: error{Ignored}!u8 };
        const V = union(enum) { sleeper: Io.Cancelable!void };
        return @sizeOf([4]U) + @sizeOf(V) + @alignOf(U);
    }
}.start, 28 };

pub const case_833 = .{ struct {
    const Outer = struct {
        const Rng = struct { a: u32, b: u32 };
        const ns = struct {
            const inner = struct {
                const P = struct { r: Rng, l: ?u32 = null, text: []const u8 };
                const Q = struct { text: []const u8 };
            };
        };
        const Doc = struct {
            const U = union(enum) { p: ns.inner.P, q: ns.inner.Q };
        };
    };
    fn total(comptime T: type) u32 {
        var n: u32 = 0;
        const info = @typeInfo(T).@"union";
        inline for (info.field_names, info.field_types) |name, F| n += @as(u32, name.len) + @typeInfo(F).@"struct".field_names.len;
        return n;
    }
    pub fn start() u32 {
        return total(Outer.Doc.U) + 36;
    }
}.start, 42 };

pub const case_834 = .{ struct {
    noinline fn pad(y: u8, x: u8) u8 {
        return x + @sizeOf(@TypeOf(y));
    }
    pub fn start() u8 {
        return pad(undefined, 71);
    }
}.start, 72 };

pub const case_835 = .{ struct {
    fn read(a: []const u8, b: u8) usize {
        return a[0] + a.len * 10 + b;
    }
    pub fn start() usize {
        var fp = &read;
        _ = &fp;
        var a = [_]u8{ 1, 3 };
        const T = @Tuple(&.{ []const u8, u8 });
        var args: T = .{ &a, 1 };
        const saved = args;
        const first = @call(.auto, read, args);
        a[0] = 2;
        args[0] = "abc";
        const second = @call(.auto, fp, args);
        args = .{ "X", 3 };
        const third = @call(.auto, read, args);
        args = saved;
        if (first != 22 or third != 101) return 0;
        return second + @call(.auto, fp, args);
    }
}.start, 151 };

pub const case_836 = .{ struct {
    const Row = struct { offset: u64, bytes: []const u8 };
    const Vm = struct { cached: ?Row, current: Row };
    const Raw = extern struct { words: [8]u64 };
    pub fn start() u64 {
        var bytes = [_]u8{ 2, 11 };
        var raw = Raw{ .words = .{ 0, 0, 0, 0, 30, @intFromPtr(&bytes), 2, 0 } };
        const other = raw;
        raw.words[4] = 1;
        return save(@ptrCast(&raw), @ptrCast(&other));
    }
    fn save(vm: *Vm, src: *const Vm) u64 {
        vm.cached = src.current;
        vm.current.offset = 9;
        return vm.cached.?.offset + vm.cached.?.bytes[1];
    }
}.start, 41 };

pub const case_837 = .{ struct {
    const Pair = extern struct { a: u8, b: u8 };
    fn read(p: *const Pair) u8 {
        return p.b;
    }
    fn pick(word: *const u16) u8 {
        return read(@ptrCast(word));
    }
    pub fn start() u8 {
        return comptime pick(&0x2a17);
    }
}.start, 42 };

pub const case_838 = .{ struct {
    const builtin = @import("builtin");
    pub fn start() u8 {
        const S = extern struct {
            f: *const fn () callconv(if (builtin.target.cpu.arch == .x86) .auto else .c) u8,
            fn get() callconv(if (builtin.target.cpu.arch == .x86_64) .c else .auto) u8 {
                return 42;
            }
        };
        var s: S = undefined;
        s.f = S.get;
        return s.f();
    }
}.start, 42 };

pub const case_839 = .{ struct {
    fn other() u32 {
        const r = (struct { a: u32 = 12 }){};
        return r.a;
    }
    pub fn main() u32 {
        return other();
    }
}.main, 12 };

pub const case_840 = .{ struct {
    const Slot = packed struct { x: u8, y: u8 };
    fn read(comptime T: type, item: T) u8 {
        var cache: [4]T = undefined;
        cache[3] = item;
        return cache[3].y;
    }
    pub fn start() u8 {
        return read(Slot, Slot{ .x = 3, .y = 42 });
    }
}.start, 42 };

pub const case_841 = .{ struct {
    fn copy(dst: anytype, src: anytype) void {
        dst.* = src.*;
    }
    fn bind(dst: anytype, src: anytype) void {
        dst.* = src;
    }
    fn clear(dst: anytype) void {
        dst.* = null;
    }
    pub fn start() u32 {
        const Item = struct { n: u32 };
        const Box = struct { a: *const ?*const Item, b: *const ?*const Item };
        var box = Box{ .a = &&.{ .n = 42 }, .b = &null };
        const empty = Box{ .a = &null, .b = &null };
        copy(&@field(box, "b"), &box.a);
        copy(&box.a, &empty.b);
        if (box.a.* != null) return 1;
        return box.b.*.?.n;
    }
}.start, 42 };

pub const case_842 = .{ struct {
    pub fn main() usize {
        const xs: []const void = &.{ {}, {}, {} };
        const dst: []const void = @ptrCast(xs);
        return dst.len;
    }
}.main, 3 };

pub const case_843 = .{ struct {
    const E = enum(noreturn) {};
    pub fn start() u8 {
        return @intFromBool(@typeInfo(E).@"enum".tag_type == noreturn);
    }
}.start, 1 };

pub const case_844 = .{ struct {
    const Row = struct { T: type, n: u8 };
    const Config = struct { T: type, items: []const Row };
    fn Box(comptime cfg: Config) type {
        const Value = cfg.items[0].T;
        return struct { value: Value };
    }
    const a: Config = .{ .T = u8, .items = &.{.{ .T = u8, .n = 4 }} };
    const b: Config = .{ .T = u8, .items = &.{.{ .T = u8, .n = 2 }} };
    const c: Config = .{ .T = u8, .items = &.{.{ .T = u16, .n = 4 }} };
    pub fn start() u8 {
        return if (Box(a) == Box(b) and Box(a) != Box(c)) 42 else 1;
    }
}.start, 42 };

pub const case_845 = .{ struct {
    const U = union(enum) { a: u8, b: u8 };
    const Box = struct {
        n: u8,
        noinline fn read(u: U, delta: u8, comptime add: bool) Box {
            switch (u) {
                .a => |x| return .{ .n = if (add) x + delta else x - delta },
                .b => |x| return read(.{ .a = x }, delta, add),
            }
        }
    };
    pub fn start() u8 {
        return Box.read(.{ .b = 20 }, 3, true).n + Box.read(.{ .b = 20 }, 1, false).n;
    }
}.start, 42 };

pub const case_846 = .{ struct {
    const Sink = struct { saved: []const u8 };
    pub fn start() u8 {
        var sink = Sink{ .saved = "" };
        return lend(&sink);
    }
    fn lend(sink: *Sink) u8 {
        var bytes = [_]u8{ 7, comptime value() };
        return read(sink, &bytes);
    }
    fn read(sink: *Sink, bytes: []const u8) u8 {
        sink.saved = bytes;
        return sink.saved[0];
    }
    fn value() u8 {
        return 42;
    }
}.start, 7 };

pub const case_847 = .{ struct {
    const Mode = enum { other };
    const Table = struct { inc: *const fn (u8) u8 };
    const table: Table = .{ .inc = add };
    fn add(n: u8) u8 {
        return n + 1;
    }
    const Handle = struct { ptr: *anyopaque, tag: u8, vt: *const Table };
    fn make(ptr: *anyopaque) Handle {
        return .{ .ptr = ptr, .tag = 12, .vt = &table };
    }
    const Cell = struct {
        n: u8,
        fn view(self: *Cell) Handle {
            return make(self);
        }
    };
    var left: Cell = undefined;
    var right: Cell = undefined;
    const selected = if (choose) left.view() else right.view();
    fn List(comptime T: type) type {
        return Make(T, null);
    }
    fn Make(comptime T: type, comptime mode: ?Mode) type {
        return struct {
            const Self = @This();
            const Slice = if (mode) |_| []const T else []T;
            items: Slice,
            handle: Handle,
            pub fn init(h: Handle) Self {
                return Self{ .items = &[_]T{}, .handle = h };
            }
        };
    }
    var data: [4]u32 = undefined;
    pub fn start() u8 {
        const S = struct {
            const h = selected;
            var list = List(u32).init(h);
        };
        if (S.list.items.len != 0) return 0;
        S.list.items = data[0..];
        S.list.items.len = 2;
        const n: u8 = @intCast(S.list.items.len);
        const vt = S.list.handle.vt;
        const tag = vt.inc(S.list.handle.tag);
        if (@intFromPtr(S.list.handle.ptr) == @intFromPtr(&left)) return tag + n;
        if (@intFromPtr(S.list.handle.ptr) == @intFromPtr(&right)) return tag - n;
        return 0;
    }
    const choose = true;
}.start, 15 };

pub const case_848 = .{ struct {
    const W = struct {
        x: u8,
        fn set(w: *W, n: anytype) void {
            w.x = n;
        }
    };
    fn get(w: *const W, n: anytype) u8 {
        return w.x + n;
    }
    pub fn start() u8 {
        const w = W{ .x = 6 };
        return get(&w, @as(u8, 3));
    }
}.start, 9 };

pub const case_849 = .{ struct {
    fn get() u8 {
        return 1;
    }
    const S = struct {
        x: u8 = get(),
        const unused: u8 = true;
    };
    pub fn main() u8 {
        const v: S = undefined;
        _ = v;
        return 0;
    }
}.main, 0 };

pub const case_850 = .{ struct {
    fn go(n: u8) u8 {
        var count = n;
        var sum: u8 = 0;
        var direction: enum { enter, leave } = .enter;
        outer: while (count != 0) {
            sw: switch (direction) {
                .enter => {
                    sum += 5;
                    direction = .leave;
                    continue :sw .leave;
                },
                .leave => {
                    if (count == 1) return sum;
                    direction = .enter;
                    count -= 1;
                    continue :outer;
                },
            }
        }
        return 2;
    }
    pub fn start() u8 {
        return go(0) + go(8);
    }
}.start, 42 };

pub const case_851 = .{ struct {
    const Item = struct { data: []u8 };
    const U = union(enum) { item: Item, empty };
    fn make(v: ?Item) U {
        return .{ .item = v.? };
    }
    pub fn start() u8 {
        var buf = [_]u8{ 2, 40 };
        const u = make(.{ .data = &buf });
        return u.item.data[0] + u.item.data[1];
    }
}.start, 42 };

pub const case_852 = .{ struct {
    fn read(n: u32) u32 {
        var i = n;
        var seen = false;
        var last: u32 = undefined;
        while (i != 0) : (i -= 1) {
            if (i > 1) {
                seen = true;
                last = i;
            }
        }
        return if (seen) last else 7;
    }
    pub fn start() u32 {
        return read(0) + read(1) + read(4);
    }
}.start, 16 };

pub const case_853 = .{ struct {
    const R = struct {
        a: u8 = @as(u8, @bitCast(@as(i8, -3))),
        b: i8 = @as(i8, @bitCast(@as(u8, 241))),
    };
    pub fn start() u8 {
        const r = R{};
        return r.a +% @as(u8, @intCast(-r.b));
    }
}.start, 12 };

pub const case_854 = .{ struct {
    fn first() void {}
    fn second() void {}
    fn same(comptime T: type, a: T, b: T) bool {
        return a == b;
    }
    inline fn check(a: anytype, b: anytype) bool {
        return same(@TypeOf(a, b), a, b);
    }
    pub fn start() u8 {
        return @intFromBool(check(first, first) and !check(first, second));
    }
}.start, 1 };

pub const case_855 = .{ struct {
    fn get() ![]const u8 {
        return "ab";
    }
    pub fn main() usize {
        const v = get() catch return 0;
        return v[1];
    }
}.main, 98 };

pub const case_856 = .{ struct {
    fn Scalar(comptime T: type) type {
        return T;
    }
    fn identity(comptime T: type, x: Scalar(T)) T {
        return x;
    }
    inline fn quotient(comptime T: type, a: T, b: T) T {
        return @divFloor(a, b);
    }
    fn check(comptime T: type, comptime a: T, comptime b: T, want: T) bool {
        const expected = comptime quotient(T, a, b);
        return @TypeOf(expected) == T and expected == identity(T, want);
    }
    pub fn start() u8 {
        if (!check(f80, -5, 2, -3)) return 1;
        if (!check(f128, 0x1.0000000000000000000000000001p113, 2, 0x1.0000000000000000000000000001p112)) return 2;
        return 42;
    }
}.start, 42 };

pub const case_857 = .{ struct {
    const E = enum { ac };
    const text = @tagName(E.ac);
    const ptr: [*:0]const u8 = text;
    pub fn main() u8 {
        if (@TypeOf(text) != *const [2:0]u8) return 1;
        if (@TypeOf(ptr) != [*:0]const u8) return 2;
        return ptr[0..text.len][1] + ptr[text.len];
    }
}.main, 99 };

pub const case_858 = .{ struct {
    fn pick(a: bool, n: u64) u8 {
        var x: ?u64 = if (a) n else null;
        const y = if (a) x else n;
        if (!a) x = if (n == 0) null else n;
        if (y != n) unreachable;
        if (x) |v| return if (v == n) 1 else unreachable;
        return 3;
    }
    pub fn start() u8 {
        return pick(true, 0) + pick(false, 0) + pick(false, 0xffffffffffffffff);
    }
}.start, 5 };

pub const case_859 = .{ struct {
    fn Word(comptime T: type) type {
        return struct {
            fn high(x: T) u8 {
                return @intCast(x >> 64);
            }
        };
    }
    pub fn start() u8 {
        return Word(u128).high(@as(u128, 27) << 64);
    }
}.start, 27 };

pub const case_860 = .{ struct {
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
        const m = Mode{ .on = 35 };
        return m.read();
    }
}.start, 35 };

pub const case_861 = .{ struct {
    const Entry = struct { row: ?struct { offset: u8, bytes: []const u8 } };
    fn fill(p: *Entry) void {
        p.row = .{ .offset = 2, .bytes = "(" };
    }
    fn read(p: *Entry) u8 {
        const row = p.row orelse return 1;
        return row.bytes[0] + row.offset;
    }
    pub fn start() u8 {
        var e: Entry = .{ .row = null };
        fill(&e);
        return read(&e);
    }
}.start, 42 };

pub const case_862 = .{ struct {
    const Info = struct { size: u64, kind: u8 };
    fn read(n: u8) error{ Missing, Denied }!Info {
        if (n == 0) return error.Missing;
        if (n == 1) return error.Denied;
        return .{ .size = n, .kind = 2 };
    }
    fn get(n: u8) !u8 {
        const info = read(n) catch |err| switch (err) {
            error.Missing => Info{ .size = 0, .kind = 40 },
            else => return err,
        };
        return info.kind;
    }
    pub fn start() u8 {
        if (get(1)) |_| return 1 else |err| if (err != error.Denied) return 2;
        return (get(0) catch return 3) + (get(2) catch return 4);
    }
}.start, 42 };

pub const case_863 = .{ struct {
    const Box = struct { n: u8, result: void };
    fn finish(b: *Box) void {
        b.n += 1;
        return @field(b, "result");
    }
    pub fn run() u8 {
        var b: Box = .{ .n = 41, .result = {} };
        finish(&b);
        return b.n;
    }
}.run, 42 };

pub const case_864 = .{ struct {
    const T = struct { cb: *const fn (u8) u8 = fallback };
    const R = struct { ops: *const T };
    fn chosen(x: u8) u8 {
        return x + 4;
    }
    pub fn start() u8 {
        const r = R{ .ops = &.{ .cb = chosen } };
        return r.ops.cb(5);
    }
    fn fallback(x: u8) u8 {
        return x * 2;
    }
}.start, 9 };

pub const case_865 = .{ struct {
    fn Box(T: type) type {
        return struct { ptr: ?*u32, value: T };
    }
    const Store = struct {
        var box: Box(void) = undefined;
        fn save(p: *u32) void {
            box = .{ .ptr = p, .value = {} };
        }
        fn read() u32 {
            return box.ptr.?.*;
        }
    };
    pub fn start() u32 {
        var n: u32 = 42;
        Store.save(&n);
        return Store.read();
    }
}.start, 42 };

pub const case_866 = .{ struct {
    pub fn start() u8 {
        const T = struct { comptime u8 = 17, []const u8 };
        const info = @typeInfo(T).@"struct";
        if (info.field_attrs[1].defaultValue(info.field_types[1]) != null) return 1;
        return info.field_attrs[0].defaultValue(u8).?;
    }
}.start, 17 };

pub const case_867 = .{ struct {
    const R = extern struct {
        x: [31]Word,
        sp: Word,
        const Word = Register;
        const Register = u32;
    };
    pub fn start() usize {
        return @offsetOf(R, "sp");
    }
}.start, 124 };

pub const case_868 = .{ struct {
    const Pair = struct {
        const Owner = @This();
        fn get(x: u8) !u8 {
            if (x == 0) return error.Bad;
            return x;
        }
        fn read(x: u8) !u8 {
            return try @call(.always_inline, Owner.get, .{x});
        }
        fn check(x: u8) u8 {
            return @call(.always_inline, Owner.read, .{x}) catch 17;
        }
    };
    pub fn start() u8 {
        return Pair.check(0) + Pair.check(25);
    }
}.start, 42 };

pub const case_869 = .{ struct {
    fn outer(p: anytype) u8 {
        return if (p) |q| q.*.* else 1;
    }
    pub fn start() u8 {
        return outer(@as(?*const *const u8, &&17)) + outer(@as(?*const *const u8, null));
    }
}.start, 18 };

pub const case_870 = .{ struct {
    fn narrow(x: error{ A, B, Z }!u32) error{ Z, B }!u32 {
        return @errorCast(x);
    }
    fn observe(x: anytype) u32 {
        if (x) |payload| return payload else |err| return if (err == error.B) 41 else 42;
    }
    pub fn start() u32 {
        return observe(comptime narrow(0xfedcba98));
    }
}.start, 4275878552 };

pub const case_871 = .{ struct {
    const Bar = extern struct { handle: i32 };
    pub fn start() u8 {
        return read(make(42));
    }
    fn make(n: i32) Bar {
        return .{ .handle = n };
    }
    fn read(b: Bar) u8 {
        return @intCast(b.handle);
    }
}.start, 42 };

pub const case_872 = .{ struct {
    const E = error{ Red, Blue, Green };
    fn find(e: error{ Green, Red, Other }) u8 {
        for ([_]E{ error.Green, error.Red }, [_]u8{ 40, 2 }) |candidate, n| {
            if (candidate == e) return n;
        }
        return 0;
    }
    pub fn start() u8 {
        if (find(error.Red) != 2 or find(error.Other) != 0) return 1;
        return find(error.Green) + 2;
    }
}.start, 42 };

pub const case_873 = .{ struct {
    const State = struct { last: ?struct { n: u64, items: []u8 }, after: u8 };
    fn read(s: *const State) u8 {
        if (s.last == null) return s.after;
        return @intCast(s.last.?.n);
    }
    const Raw = extern struct { words: [4]u64, byte: u8 };
    pub fn start() u8 {
        const data = Raw{ .words = .{ 0, 0, 0, 0 }, .byte = 17 };
        const full = Raw{ .words = .{ 23, 1, 0, 1 }, .byte = 11 };
        return read(@ptrCast(&data)) + read(@ptrCast(&full));
    }
}.start, 40 };

pub const case_874 = .{ struct {
    const Reader = struct {
        bytes: []const u8,
        fn read(self: *@This()) !u8 {
            if (self.bytes.len == 0) return error.Empty;
            if (self.bytes[0] == '-') return error.Invalid;
            return self.bytes[0];
        }
    };
    fn parse(comptime text: []const u8) u8 {
        var r: Reader = .{ .bytes = text };
        const b = r.read() catch |err| @compileError(@errorName(err));
        if (b != '.') @compileError("bad '" ++ &[1]u8{b} ++ "'");
        return b;
    }
    pub fn start() u8 {
        const b = comptime parse(".");
        return b;
    }
}.start, 46 };

pub const case_875 = .{ struct {
    const Key = enum(u8) { a = 17, b = 29 };
    fn alignment(comptime T: type, n: u8) u8 {
        return @alignOf(T) + n;
    }
    fn Table(comptime K: type) type {
        return struct {
            size: u32 = 0,
            const Self = @This();
            fn score(key: K) u8 {
                return alignment(Self, @backingInt(key));
            }
        };
    }
    pub fn start() u8 {
        return Table(Key).score(.b);
    }
}.start, 33 };

pub const case_876 = .{ struct {
    const Comp = struct { path: []const u8, name: []const u8 };
    const It = struct {
        n: u32,
        fn prev(i: *It) ?Comp {
            if (i.n == 0) return null;
            i.n -= 1;
            return .{ .path = "abc"[0..i.n], .name = "x" };
        }
        fn root(_: *It) ?[]const u8 {
            return "root";
        }
    };
    fn ok(s: []const u8) error{E}!bool {
        return s.len != 1;
    }
    fn go() error{E}!usize {
        var it: It = .{ .n = 3 };
        var did = false;
        var total: usize = 0;
        while (true) {
            const dir = if (it.prev()) |comp| comp.path else blk: {
                if (did) break :blk null;
                did = true;
                break :blk it.root();
            } orelse break;
            if (!try ok(dir)) continue;
            total = total * 10 + dir.len;
        }
        return total;
    }
    pub fn start() u8 {
        return if ((go() catch return 1) == 204) 42 else 2;
    }
}.start, 42 };

pub const case_877 = .{ struct {
    const Row = struct {
        a: u8,
        b: u8,
        pub const selected = .{ .b = true };
    };
    pub fn start() u8 {
        const row = Row{ .a = 3, .b = 42 };
        if (comptime @hasField(Row, "selected")) return 1;
        if (comptime !@hasDecl(Row, "selected")) return 2;
        inline for (@typeInfo(Row).@"struct".field_names) |name| {
            if (comptime !@hasField(@TypeOf(Row.selected), name)) continue;
            return @field(row, name);
        }
        return 0;
    }
}.start, 42 };

pub const case_878 = .{ struct {
    const Outer = struct {
        const Inner = struct {
            const Kind = enum(@Int(.unsigned, bits)) { end = (1 << bits) - 1, _ };
            const bits = 12;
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
}.start, 12 };

pub const case_879 = .{
    struct {
        fn clamp(n: i96) u64 {
            if (@TypeOf(@max(0, n)) != u95) unreachable;
            return @intCast(@max(0, n));
        }
        fn limit(n: i65) u64 {
            return @max(n, 0);
        }
        fn check(a: i128, b: i128) bool {
            return @min(a, b) == a and @max(b, a) == b and @min(b, 0, a) == a and @max(0, a, b) == b;
        }
        fn ordered(a: i128, b: i128) bool {
            return @min(a, b) == a and @max(a, b) == b;
        }
        pub fn start() u8 {
            if (clamp(-39614081257132168796771975168) != 0 or clamp(-1) != 0 or clamp(42) != 42) return 1;
            if (!check(-170141183460469231731687303715884105728, 170141183460469231731687303715884105727)) return 2;
            if (!check(-18446744073709551615, 18446744073709551616)) return 3;
            // 7 > 1 in the low word, but 7 < 2^64 + 1. Equal high words need unsigned low comparison.
            if (!ordered(7, 18446744073709551617) or !ordered(-18446744073709551609, -1)) return 4;
            if (limit(-18446744073709551616) != 0 or limit(18446744073709551615) != 18446744073709551615) return 5;
            return 42;
        }
    }.start,
    42,
};

pub const case_880 = .{ struct {
    fn Machine(comptime T: type) type {
        return struct {
            const Mode = union(enum) {
                idle,
                reading: Cursor,
                const Cursor = struct { bytes: []const u8, pos: usize };
            };
            mode: Mode = .idle,
            bias: T,
            fn next(self: *@This()) T {
                switch (self.mode) {
                    .idle => return 0,
                    .reading => |cursor| return self.read(cursor),
                }
            }
            fn read(self: *@This(), cursor: Mode.Cursor) T {
                return self.bias + cursor.bytes[cursor.pos];
            }
        };
    }
    pub fn start() u8 {
        var m = Machine(u8){ .bias = 1, .mode = .{ .reading = .{ .bytes = "a)", .pos = 1 } } };
        return m.next();
    }
}.start, 42 };

pub const case_881 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const T: type = undefined;
        };
        return if (@TypeOf(S.T) == type and @TypeOf(undefined) != type) 42 else 0;
    }
}.start, 42 };

pub const case_882 = .{ struct {
    const Key = enum(u32) { first = 7, second = 42, _ };
    const Other = enum(u32) { first = 7, second = 42, _ };
    fn Table(comptime K: type, comptime P: type) type {
        return struct {
            const Entry = struct { key: *P };
            fn get(keys: []K) error{Empty}!Entry {
                if (keys.len == 0) return error.Empty;
                return .{ .key = &keys[0] };
            }
        };
    }
    pub fn start() u32 {
        var keys: [2]Key = undefined;
        keys[1] = .first;
        const entry = Table(Key, Key).get(keys[1..]) catch return 1;
        if (entry.key.* != .first) return 2;
        entry.key.* = .second;
        return @backingInt(keys[1]);
    }
}.start, 42 };

pub const case_883 = .{ struct {
    const Writer = struct {
        buffer: []u8,
        saved: []u8,
        inline fn use(w: *Writer) u8 {
            return read(w);
        }
    };
    const File = struct { tag: usize, writer: Writer };
    const Lock = struct { file: *File };
    var file: File = .{ .tag = 0, .writer = .{ .buffer = &.{}, .saved = &.{} } };
    fn lock(buffer: []u8) Lock {
        file.writer.buffer = buffer;
        return .{ .file = &file };
    }
    fn unlock() void {
        file.writer.buffer = &.{};
    }
    pub fn start() u8 {
        var tmp = [_]u8{ 42, 7 };
        const l = lock(&tmp);
        defer unlock();
        return l.file.writer.use();
    }
    fn read(w: *Writer) u8 {
        w.saved = w.buffer;
        return w.buffer[0];
    }
}.start, 42 };

pub const case_884 = .{ struct {
    fn apply(ctx: anytype, comptime cb: fn (@TypeOf(ctx)) u8) u8 {
        return cb(ctx);
    }
    pub fn start() u8 {
        var a: [2][3]u8 = undefined;
        a[1][2] = 17;
        return apply(&a, read);
    }
    fn read(a: *const [2][3]u8) u8 {
        return a[1][2];
    }
}.start, 17 };

pub const case_885 = .{ struct {
    fn Make(comptime T: type) type {
        const U = struct { a: T };
        return U;
    }
    fn Other(comptime T: type) type {
        const U = struct { a: T };
        return U;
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

pub const case_886 = .{ struct {
    fn f(x: i63) i64 {
        return x *% 2;
    }
    pub fn start() i64 {
        return f(-4611686018427387904);
    }
}.start, 0 };

pub const case_887 = .{ struct {
    const Action = struct {
        pub const Handler = *align(8) const fn (u8) callconv(.c) void;
        pub const Other = *const fn (u32, ?*anyopaque) callconv(.c) void;
        callback: extern union { one: ?Handler, two: ?Other, bits: usize },
        flags: u32,
    };
    const Codes = struct {
        pub const choice: ?Action.Handler = @ptrFromInt(8);
    };
    fn read(a: Action) usize {
        return a.callback.bits + a.flags;
    }
    pub fn start() u8 {
        const a = read(.{ .callback = .{ .one = Codes.choice }, .flags = 4 });
        const b = read(.{ .callback = .{ .two = null }, .flags = 5 });
        return @intCast(a * 7 + b);
    }
}.start, 89 };

pub const case_888 = .{ struct {
    const Item = struct { x: u8 };
    const Opt = struct { cached: ?*Item = null };
    fn get(p: *Item, fail: bool) error{Bad}!*Item {
        if (fail) return error.Bad;
        return p;
    }
    fn pick(o: Opt, p: *Item, fail: bool) error{Bad}!u8 {
        const selected = o.cached orelse b: {
            const bad = fail;
            break :b try get(p, bad);
        };
        return selected.x;
    }
    pub fn start() u8 {
        var a = Item{ .x = 13 };
        var b = Item{ .x = 29 };
        const x = pick(.{ .cached = &a }, &b, true) catch return 1;
        const y = pick(.{}, &b, false) catch return 2;
        if (pick(.{}, &b, true)) |_| return 3 else |_| {}
        return x + y;
    }
}.start, 42 };

pub const case_889 = .{ struct {
    fn alignment() usize {
        return 8;
    }
    pub fn start() usize {
        var a: [3]u8 align(4), var b: [3]u8 align(alignment()) = .{ @splat(2), @splat(5) };
        return @intFromPtr(&a) % 4 + @intFromPtr(&b) % 8 + a[0] + b[2];
    }
}.start, 7 };

pub const case_890 = .{ struct {
    pub fn start() usize {
        const text: *const [6]u8 = comptime rows: {
            const buf: [2][3]u8 = @splat("abc".*);
            break :rows @ptrCast(&buf);
        };
        return text.len + text[2] + text[3];
    }
}.start, 202 };

pub const case_891 = .{ struct {
    const State = union(enum) { idle, count: u8, done };
    const Table = struct { n: u8 };
    const Item = struct { table: *const Table };
    fn make(flag: bool) Item {
        const state: State = if (flag) .{ .count = 12 } else .idle;
        return .{ .table = switch (state) {
            .idle => &.{ .n = 9 },
            .count => &.{ .n = 4 },
            .done => unreachable,
        } };
    }
    pub fn start() u8 {
        const a = make(false);
        const b = make(true);
        return a.table.n * 10 + b.table.n;
    }
}.start, 94 };

pub const case_892 = .{ struct {
    fn ident(n: usize) usize {
        return n;
    }
    fn build(n: usize) u8 {
        var i: usize = 0;
        while (i < n) : (i = ident(i + 1)) {}
        return @truncate(i);
    }
    const R = struct { n: u8 };
    const Other = struct { n: u8 };
    fn run(comptime T: type) u8 {
        const names = @typeInfo(T).@"struct".decl_names;
        var ptrs: [names.len]*const R = undefined;
        for (names, 0..) |name, i| ptrs[i] = &@field(T, name);
        return ptrs[0].n - ptrs[1].n + ptrs[2].n;
    }
    pub fn start() u8 {
        return comptime run(Items);
    }
    const Items = struct {
        pub const a: R = .{ .n = build(499) };
        pub const b: R = .{ .n = build(350) };
        pub const c: R = .{ .n = build(351) };
    };
}.start, 244 };

pub const case_893 = .{ struct {
    const Row = struct { offset: u64, bytes: []const u8 };
    const Vm = struct { cached: ?Row, current: Row };
    const Raw = extern struct { words: [8]u64 };
    pub fn start() u64 {
        var bytes = [_]u8{ 2, 11 };
        var raw = Raw{ .words = .{ 0, 0, 0, 0, 30, @intFromPtr(&bytes), 2, 0 } };
        return save(@ptrCast(&raw));
    }
    fn save(vm: *Vm) u64 {
        var local = [_]u8{ 3, 4 };
        const row = Row{ .offset = 1, .bytes = &local };
        vm.cached = row;
        local[1] = 41;
        const n = vm.cached.?.offset + vm.cached.?.bytes[1];
        vm.cached = null;
        return n;
    }
}.start, 42 };

pub const case_894 = .{ struct {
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
        return ctx.apply("") catch |err| return if (err == error.Empty) 7 else 1;
    }
}.start, 7 };

pub const case_895 = .{ struct {
    const E = error{ Bad, End };
    fn read(done: bool) E!u8 {
        if (done) return error.End;
        return 41;
    }
    fn check(done: bool, expected: ?E) E!u8 {
        while (true) {
            const n = read(done) catch |err| {
                if (expected) |e| {
                    if (err == e) return 1;
                }
                return err;
            };
            if (n != 0) return n;
        }
    }
    pub fn start() u8 {
        const a = check(false, null) catch return 2;
        const b = check(true, error.End) catch return 3;
        _ = check(true, error.Bad) catch |err| {
            if (err == error.End) return a + b;
            return 4;
        };
        return 5;
    }
}.start, 42 };

pub const case_896 = .{ struct {
    inline fn runtime(comptime T: type, comptime x: T) T {
        if (@inComptime()) return x;
        return struct {
            var data: T = x;
        }.data;
    }
    inline fn sum(comptime T: type, comptime bits: comptime_int, _: T) @typeInfo(T).vector.child {
        comptime var v: T = @splat(1);
        v[0] = @exp2(bits);
        const old = v;
        v[2] = -v[0];
        v[3] = @exp2(-bits);
        if (old[2] != 1) return 9;
        return @reduce(.Add, runtime(T, v));
    }
    fn check(comptime T: type, comptime bits: comptime_int, comptime x: T, comptime want: comptime_float) bool {
        const expected = comptime sum(T, bits, x);
        if (expected != want) return false;
        return sum(T, bits, x) == expected;
    }
    pub fn start() u8 {
        if (!check(@Vector(4, f16), 11, undefined, 0x1p-11)) return 1;
        if (!check(@Vector(4, f128), 113, undefined, 0x1p-113)) return 2;
        return 42;
    }
}.start, 42 };

pub const case_897 = .{ struct {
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
}.wideContinues, 601 };

pub const case_898 = .{ struct {
    fn read() anyerror!u16 {
        return 42;
    }
    fn f() !u16 {
        const x: u16 = try read();
        return x;
    }
    pub fn start() u16 {
        return f() catch 0;
    }
}.start, 42 };

pub const case_899 = .{ struct {
    fn update(items: []u8) void {
        if (items.len == 1) {
            items[0] *= 2;
            return;
        }
        items[0] += items[1];
    }
    fn compute() u8 {
        var a = [2]u8{ 4, 5 };
        update(a[0..1]);
        update(a[1..2]);
        update(&a);
        update(a[0..1]);
        return a[0];
    }
    pub fn start() u8 {
        return comptime compute();
    }
}.start, 36 };

pub const case_900 = .{ struct {
    fn limit() u13 {
        return 93;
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
}.start, 75 };

pub const case_901 = .{ struct {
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
    const prices = Row{ 5, 19 };
}.start, 19 };

pub const case_902 = .{ struct {
    const Tags = struct {
        const Op = enum(u8) { a = 1, b = 3 };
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

pub const case_903 = .{ struct {
    pub fn main() u8 {
        var c: u16 = 300;
        _ = &c;
        const f = &[_:0x1234]u16{c};
        const g = @as(*const [4]u8, @ptrCast(f));
        if (g[0] != 44 or g[1] != 1) return 1;
        if (g[2] != 52 or g[3] != 18) return 2;
        return 0;
    }
}.main, 0 };

pub const case_904 = .{ struct {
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
        const E = @Enum(u8, .exhaustive, &.{ "green", "red", "blue" }, &.{ 3, 7, 12 });
        return Box(E).read();
    }
}.start, 3 };

pub const case_905 = .{ struct {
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
        if (!same(sum, 180288085365792623645017427730) or !same(diff, 6277101735386680763835789423117522373419459132641525799030)) return 1;
        if ((comptime add(T, 90144042682896311822508713865, 90144042682896311822508713865)) != 180288085365792623645017427730) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u192, 90144042682896311822508713865, 6277101735386680763835789423207666416102355444464034512895, 90144042682896311822508713865);
    }
}.start, 42 };

pub const case_906 = .{ struct {
    const P = packed struct { lo: u3, gap: u2 = undefined, hi: u3 };
    fn read(p: *const P) u8 {
        return p.gap;
    }
    pub fn probe() u8 {
        var p: P = undefined;
        p.gap = 3;
        p = P{ .hi = 6, .lo = 2 };
        p.gap = 1;
        return @bitCast(p);
    }
}.probe, 202 };

pub const case_907 = .{ struct {
    fn bits(comptime T: type, a: []const T) u8 {
        var result: u8 = 0;
        for (a) |b| result = result * 2 + @as(u8, @intFromBool(b));
        return result;
    }
    fn probe(x: i32) u8 {
        const a: @Vector(4, i32) = .{ x, -1, 0, 42 };
        const b: @Vector(4, i32) = .{ 0, -1, -1, 43 };
        const lt: @Vector(4, bool) = a < b;
        var p: @Vector(4, bool) = [4]bool{ false, false, true, true };
        const q: @Vector(4, bool) = .{ true, false, true, false };
        const both: [4]bool = p & q;
        const either: [4]bool = p | q;
        const diff = p ^ q;
        p[0] = true;
        if (bits(bool, &both) != 2 or bits(bool, &either) != 11) return 6;
        if (!@reduce(.And, diff == lt)) return 7;
        if (bits(bool, &@as([4]bool, ~diff)) != 6) return 8;
        return 0;
    }
    pub fn main() u8 {
        return probe(-2147483648);
    }
}.main, 0 };

pub const case_908 = .{ struct {
    const Flags = packed struct(u8) { active: bool = false, code: u7 = 21 };
    fn choose(n: u8) Flags {
        return if (n == 0) .{ .active = true } else .{};
    }
    fn encode(n: u7) Flags {
        return if (n != 0) .{ .active = true, .code = n } else .{};
    }
    pub fn start() u8 {
        if (@as(u8, @bitCast(encode(85))) != 171) return 1;
        if (@as(u8, @bitCast(encode(0))) != 42) return 2;
        const a: u8 = @bitCast(choose(0));
        const b: u8 = @bitCast(choose(1));
        return if (a == 43) b else 0;
    }
}.start, 42 };

pub const case_909 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            n: usize,
            fn Child(comptime field: []const u8) type {
                return @FieldType(T, field);
            }
            fn items(self: @This(), comptime field: []const u8) []Child(field) {
                const F = Child(field);
                if (self.n == @sizeOf(F)) return &[_]F{};
                unreachable;
            }
        };
    }
    fn Map(comptime K: type) type {
        return struct {
            const Data = struct { key: K, value: u32 };
            list: Table(Data),
            fn read(self: @This()) usize {
                return self.list.items("key").len;
            }
        };
    }
    const Key = struct { []const u8, []const u8 };
    pub fn start() usize {
        const m: Map(Key) = .{ .list = .{ .n = 32 } };
        return m.read();
    }
}.start, 0 };

pub const case_910 = .{ struct {
    const Box = struct { data: ?*anyopaque };
    inline fn pack(ptr: *u8) error{Oops}!Box {
        var b: Box = undefined;
        b.data = ptr;
        return b;
    }
    pub fn start() u8 {
        var x: u8 = 23;
        const b = pack(&x) catch return 1;
        const p: *u8 = @ptrCast(b.data.?);
        p.* += 19;
        return x;
    }
}.start, 42 };

pub const case_911 = .{ struct {
    const H = struct { n: u32 };
    const U = union(enum) { n: u32, none };
    noinline fn get(comptime T: type, p: ?*T) u32 {
        return if (p) |v| v.n else 1;
    }
    pub fn start() u32 {
        var h: H = .{ .n = 20 };
        var u: U = .{ .n = 300 };
        _ = .{ &h, &u };
        return get(H, &h) + get(H, null) + get(U, &u) + get(U, null);
    }
}.start, 322 };

pub const case_912 = .{ struct {
    fn limit(comptime T: type) comptime_int {
        return -@as(comptime_int, @bitSizeOf(T));
    }
    fn Index(comptime T: type) type {
        return struct {
            const minimum = limit(T);
            fn offset(n: T) u8 {
                return @intCast(n - minimum);
            }
        };
    }
    pub fn start() u8 {
        return Index(i8).offset(34);
    }
}.start, 42 };

pub const case_913 = .{ struct {
    fn View(comptime P: type) type {
        const info = @typeInfo(P).pointer;
        return @Pointer(.slice, info.attrs, info.child, null);
    }
    fn view(memory: anytype) View(@TypeOf(memory)) {
        return memory;
    }
    fn release(memory: anytype) usize {
        const bytes: []u8 = @ptrCast(view(memory));
        return bytes.len;
    }
    fn check(comptime T: type, storage: [*]align(2) u8, count: usize) u8 {
        const ptr: [*]align(@alignOf(T)) T = @ptrCast(storage);
        const rows = ptr[0..count];
        const bytes = release(rows);
        if (bytes != count * @sizeOf(T)) return 1;
        return @intCast(bytes);
    }
    pub fn start() u8 {
        var buf: [42]u8 align(2) = undefined;
        return check([3]u16, &buf, 7);
    }
}.start, 42 };

pub const case_914 = .{ struct {
    fn offset(x: u8) u8 {
        return x + 1;
    }
    const R = struct {
        const high = @max(offset(10), 8);
        const low = @min(offset(3), 9, 6);
        n: u8 = high + low,
    };
    pub fn start() u8 {
        return (R{}).n;
    }
}.start, 15 };

pub const case_915 = .{ struct {
    const Mode = enum { a, b, c };
    const Info = struct { mode: ?Mode = null, n: u8 = 3 };
    inline fn check(T: type) void {
        if (!can(T)) @compileError("no");
    }
    inline fn can(T: type) bool {
        comptime return inner(T, false);
    }
    fn inner(T: type, nested: bool) bool {
        return switch (@typeInfo(T)) {
            .int, .@"enum" => true,
            .optional => |o| !nested and inner(o.child, true),
            .@"struct" => |s| for (s.field_types) |F| {
                if (!inner(F, false)) break false;
            } else true,
            else => false,
        };
    }
    fn count(v: anytype) u8 {
        comptime check(@TypeOf(v));
        switch (@typeInfo(@TypeOf(v))) {
            .@"struct" => |s| {
                var n: u8 = 0;
                inline for (s.field_names) |name| n += count(@field(v, name));
                return n;
            },
            .optional => return if (v) |x| count(x) else 20,
            .@"enum" => return @backingInt(v),
            else => return v,
        }
    }
    pub fn start() u8 {
        var v: Info = .{};
        const n = count(v);
        v.mode = .c;
        return n + count(v) + 14;
    }
}.start, 42 };

pub const case_916 = .{ struct {
    pub fn main() u16 {
        var a = [_]u8{ 3, 5 };
        var i: usize = 0;
        i, a[i] = .{ 1, 7 };
        a[1], a[0] = a;
        var x, const y: u16 = a;
        x, a[1] = .{ a[1], x };
        return @as(u16, a[0]) * 1000 + y * 100 + @as(u16, x) * 10 + a[1];
    }
}.main, 5777 };

pub const case_917 = .{ struct {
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
        saved = @intFromPtr(h.ctx);
        z.bytes[1] = x.n + y.n;
    }
}.start, 42 };

pub const case_918 = .{ struct {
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
}.pointer, 10204 };

pub const case_919 = .{ struct {
    const Kind = union(enum) {
        num: u32,
        c,
        const eight: @This() = .{ .num = 8 };
    };
    fn read(k: *const Kind) u8 {
        return switch (k.*) {
            .num => |n| @intCast(n),
            .c => 30,
        };
    }
    fn tag() *const Kind {
        return &.c;
    }
    pub fn start() u8 {
        return read(tag()) + read(&.eight) + read(&.{ .num = 4 });
    }
}.start, 42 };

pub const case_920 = .{ struct {
    pub fn start() u8 {
        const n: comptime_int = -(1 << 160);
        const p: *const [1][1]comptime_int = @ptrCast(&n);
        const q: *const comptime_int = @ptrCast(p);
        comptime if (q.* != n) unreachable;
        const a: [1]comptime_int = .{42};
        const r: *const comptime_int = @ptrCast(&a);
        return r.*;
    }
}.start, 42 };

pub const case_921 = .{ struct {
    pub fn main() u8 {
        const @":1" = struct { a: u8 = @as(u8, 3) };
        const B = struct { a: u8 = 5 };
        const r = @":1"{};
        const b = B{};
        return r.a * 10 + b.a;
    }
}.main, 35 };

pub const case_922 = .{ struct {
    const Context = struct {
        pub const Word = usize;
    };
    const Rule = union(enum) { skip, value: usize, other: usize };
    fn sum(x: usize) usize {
        var rules: [3]Rule = undefined;
        rules[0] = .{ .value = x };
        rules[1] = .{ .skip = {} };
        rules[2] = .{ .other = 5 };
        const regs = [_]usize{ 2, 11, 7 };
        var total: usize = 0;
        for (regs, rules) |reg, rule| {
            const result: union(enum) { same, val: Context.Word } = switch (rule) {
                .skip => done: {
                    break :done .same;
                },
                .value => |v| done: {
                    const next = v + 1;
                    break :done .{ .val = next };
                },
                .other => |v| .{ .val = v },
            };
            switch (result) {
                .same => {},
                .val => |v| total += reg * v,
            }
        }
        return total;
    }
    pub fn entry() usize {
        return sum(3);
    }
}.entry, 43 };

pub const case_923 = .{ struct {
    const Mode = enum { first, second };
    fn read(ok: bool) error{Short}![]const u8 {
        if (!ok) return error.Short;
        return "good";
    }
    fn render(mode: Mode) error{Short}![]const u8 {
        return switch (mode) {
            .first => read(true),
            .second => read(false),
        };
    }
    fn size(mode: Mode) usize {
        const text = render(mode) catch |err| switch (err) {
            error.Short => "bad",
        };
        return text.len + text[0];
    }
    pub fn start() usize {
        return 2 * size(.first) + size(.second);
    }
}.start, 315 };

pub const case_924 = .{ struct {
    const count = 2;
    pub fn start() usize {
        const S = struct {
            const Item = u16;
            const Row = [count + 1]Item;
        };
        return @sizeOf(S.Row);
    }
}.start, 6 };

pub const case_925 = .{ struct {
    const Item = struct { pad: u8, len: u8 };
    const Box = struct { item: Item };
    fn choose(comptime side: enum { left, right }) u8 {
        var box: Box = .{ .item = .{ .pad = 5, .len = 9 } };
        var item: Item = .{ .pad = 3, .len = 23 };
        var p: *Item = switch (side) {
            .left => &box.item,
            .right => &item,
        };
        p.len += 2;
        const before = item.len;
        p = &item;
        p.len = 31;
        return box.item.len * 2 + before + item.len;
    }
    pub fn start() u8 {
        if (choose(.left) != 76) return 0;
        return choose(.right);
    }
}.start, 74 };

pub const case_926 = .{ struct {
    fn plus(x: u8) u8 {
        return x + 1;
    }
    fn Box(comptime T: type, comptime f: fn (u8) u8) type {
        return struct {
            fn value() u8 {
                return f(@backingInt(T.ok));
            }
        };
    }
    fn wrap(comptime T: type) type {
        return Box(T, plus);
    }
    pub fn start() u8 {
        const A = @Enum(u8, .exhaustive, &.{"ok"}, &.{41});
        const B = @Enum(u8, .exhaustive, &.{"ok"}, &.{41});
        if (wrap(A) == wrap(B)) return 1;
        if (wrap(A) != wrap(A)) return 2;
        return wrap(A).value();
    }
}.start, 42 };

pub const case_927 = .{ struct {
    fn narrow(x: error{ A, B, Z }!u32) error{ Z, B }!u32 {
        return @errorCast(x);
    }
    fn observe(x: anytype) u32 {
        if (x) |payload| return payload else |err| return if (err == error.B) 41 else 42;
    }
    pub fn start() u32 {
        return observe(narrow(error.Z));
    }
}.start, 42 };

pub const case_928 = .{ struct {
    const Value = union(enum) {
        item: u8,
        empty,
        pub fn make() !@This() {
            @compileError("unused");
        }
    };
    pub fn start() u8 {
        const R = @typeInfo(@TypeOf(Value.make)).@"fn".return_type.?;
        return if (@typeInfo(R).error_union.payload == Value) 42 else 1;
    }
}.start, 42 };

pub const case_929 = .{ struct {
    const Buffer = struct { n: u8, bufs: [3][8]u8, vecs: [3][1][]u8 };
    fn fill(b: *Buffer, i: u2) u8 {
        const vec = &b.vecs[i];
        vec.* = .{&b.bufs[i]};
        vec[0][2] = 30;
        return total(vec);
    }
    fn total(vecs: []const []u8) u8 {
        var n: u8 = 0;
        for (vecs) |v| n += v[2] + @as(u8, @intCast(v.len));
        return n;
    }
    pub fn start() u8 {
        var b: Buffer = undefined;
        b.n = 4;
        return fill(&b, 1) + b.n;
    }
}.start, 42 };

pub const case_930 = .{ struct {
    fn run(fail: bool, comptime E: type) E!void {
        if (fail) return error.Stop;
    }
    pub fn start() u8 {
        run(false, error{Stop}) catch return 1;
        run(true, anyerror) catch |err| {
            if (err == error.Stop) return 42;
            return 2;
        };
        return 3;
    }
}.start, 42 };

pub const case_931 = .{ struct {
    const Mode = enum(u32) { fast = 1, slow = 7 };
    const S = struct { a: ?Mode = null, b: ?Mode = .slow, c: ?Mode };
    fn fill(comptime T: type, r: *T) u32 {
        const info = @typeInfo(T).@"struct";
        var missing: u32 = 0;
        inline for (info.field_names, info.field_types, info.field_attrs) |name, F, attrs| {
            if (attrs.defaultValue(F)) |v| {
                @field(r, name) = v;
            } else missing += 1;
        }
        return missing;
    }
    pub fn start() u32 {
        var s: S = .{ .a = .fast, .b = null, .c = .fast };
        if (fill(S, &s) != 1) return 1;
        if (s.a != null or s.c != .fast) return 2;
        return @backingInt(s.b.?) + 35;
    }
}.start, 42 };

pub const case_932 = .{ struct {
    fn count(args: anytype) usize {
        return args[0][1] + args[1];
    }
    inline fn label(args: anytype) *const [count(args):0]u8 {
        comptime {
            var buf: [count(args):0]u8 = @splat('x');
            buf[0] = args[0][0];
            const final = buf;
            return &final;
        }
    }
    fn make(comptime prefix: []const u8) usize {
        const text = label(.{ prefix, 3 });
        return text.len;
    }
    pub fn start() usize {
        return make("a!");
    }
}.start, 36 };

pub const case_933 = .{ struct {
    fn table(rows: []?[*:0]const u8) error{Full}![]const ?[*]const u8 {
        return rows;
    }
    pub fn start() u8 {
        var rows = [_]?[*:0]const u8{ "*", null };
        const view = table(&rows) catch return 37;
        if (view.len != 2 or view[1] != null) return 2;
        return view[0].?[0];
    }
}.start, 42 };

pub const case_934 = .{ struct {
    const U = union(enum) {
        n: u8,
        other: *const u8,
        inline fn init(x: ?*const u8) U {
            if (x) |ptr| return .{ .other = ptr };
            return .{ .n = 42 };
        }
    };
    pub fn start() u8 {
        const a: u8 = 12;
        var x: U = .init(&a);
        _ = &x;
        return x.other.*;
    }
}.start, 12 };

pub const case_935 = .{ struct {
    const b = @import("builtin");
    const sections: ?[count][]const u8 = switch (b.target.ofmt) {
        .elf => .{ ".rodata", ".data" },
        else => @compileError("unused"),
    };
    const section = sections.?[slot];
    var counter: u8 linksection(section) = 19;
    pub fn main() u8 {
        counter += 3;
        return counter;
    }
    const count = 2;
    const slot = 1;
}.main, 22 };

pub const case_936 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            fn get(value: anytype, present: bool) ?T {
                return if (present) value else null;
            }
        };
    }
    pub fn start() u8 {
        return Table(u0).get(@as(u0, 0), true) orelse return 99;
    }
}.start, 0 };

pub const case_937 = .{ struct {
    fn Machine(T: type) type {
        return struct {
            const Value = union(enum) { num: T, other, record: struct { addr: T, bytes: []const u8 } };
            fn wrap(x: anytype) Value {
                return .{ .num = x };
            }
            fn take(n: u8) error{Bad}!u8 {
                return if (n == 7) error.Bad else n;
            }
            pub fn read(n: u8) error{Bad}!?Value {
                if (n == 0) return error.Bad;
                if (n == 1) return null;
                if (n == 2) return .other;
                return switch (n) {
                    3, 4 => switch (n) {
                        3 => wrap(@as(u32, 12345)),
                        else => wrap(@as(u32, 42)),
                    },
                    6, 7 => blk: {
                        const x = try take(n);
                        break :blk .{ .num = x + 10 };
                    },
                    5 => .{ .num = 17 },
                    else => null,
                };
            }
            pub fn forward(n: u8) error{Bad}!?Value {
                return read(n);
            }
        };
    }
    fn pick(n: u8) error{Bad}!u32 {
        const value = try Machine(u32).forward(n) orelse return 7;
        switch (value) {
            .num => |v| return v,
            else => return 9,
        }
    }
    fn check(n: u8) u32 {
        return pick(n) catch 3;
    }
    pub fn start() u32 {
        if (check(0) != 3) return 1;
        if (check(1) != 7) return 2;
        if (check(2) != 9) return 3;
        if (check(4) != 42) return 4;
        return check(3);
    }
    pub fn blocks() u32 {
        if (check(5) != 17 or check(7) != 3) return 1;
        if (check(8) != 7) return 2;
        return check(6);
    }
}.start, 12345 };

pub const case_938 = .{ struct {
    const A = struct { n: u8, pad: u8 };
    fn read(a: anytype) u8 {
        return a.n;
    }
    pub fn start() u8 {
        const a = A{ .n = 3, .pad = 9 };
        const b = B{ .n = 5, .pad = 1 };
        return read(a) * 10 + read(b);
    }
    const B = struct { n: u8, pad: u8 };
}.start, 35 };

pub const case_939 = .{ struct {
    const E = enum(u32) { x = 42, y = 3 };
    fn view(comptime T: type, bytes: [*]align(4) u8, n: usize) error{Empty}![]align(@alignOf(T)) T {
        const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        return ptr[0..n];
    }
    fn stride(rows: anytype) u8 {
        const info = @typeInfo(@TypeOf(rows)).pointer;
        return @sizeOf(info.child) + @alignOf(info.child);
    }
    inline fn check(bytes: [*]align(4) u8) u8 {
        const pairs = view([2]E, bytes, 3) catch return 1;
        if (stride(pairs) != 12) return 2;
        pairs[2] = .{ .y, .x };
        const flat = @as([*]E, @ptrCast(pairs))[0 .. pairs.len * 2];
        if (flat[4] != .y or flat[5] != .x) return 3;
        return if (pairs[2][1] == .x) bytes[20] else 0;
    }
    pub fn start() u8 {
        var bytes: [24]u8 align(4) = undefined;
        return check(&bytes);
    }
}.start, 42 };

pub const case_940 = .{ struct {
    const Outer = struct {
        const Item = struct {
            n: u8,
            const Result = union(enum) { empty, item: Item };
            fn get(n: u8) Result {
                if (n == 0) return .empty;
                return .{ .item = .{ .n = n } };
            }
        };
        fn read(n: u8) u8 {
            switch (Item.get(n)) {
                .item => |v| return v.n,
                .empty => return 3,
            }
        }
    };
    pub fn start() u8 {
        return Outer.read(39) + Outer.read(0);
    }
}.start, 42 };

pub const case_941 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            data: *const Data,
            const Data = struct { item: T };
            fn make() Data {
                return .{ .item = 42 };
            }
            fn read() T {
                const data = Box(u16).make();
                const box: @This() = .{ .data = &data };
                return box.data.item;
            }
        };
    }
    pub fn start() u8 {
        return @intCast(Box(u16).read());
    }
}.start, 42 };

pub const case_942 = .{ struct {
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    fn scan(comptime text: []const u8) u8 {
        comptime var i = 0;
        inline while (true) {
            if (i >= text.len) break;
            comptime check(text[i] != '!');
            i += 1;
        }
        return i;
    }
    pub fn start() u8 {
        return scan("");
    }
}.start, 0 };

pub const case_943 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            fn read() u8 {
                const item = Item.make();
                return first(item.bytes[1..4]);
            }
            fn first(bytes: anytype) u8 {
                return bytes[0];
            }
            const Item = struct {
                types: [3]type,
                bytes: [5]u8,
                fn make() @This() {
                    comptime var item: Item = undefined;
                    item.bytes = @splat(42);
                    return item;
                }
            };
        };
        return S.read();
    }
}.start, 42 };

pub const case_944 = .{ struct {
    const Entry = packed struct(u16) { n: u15, flag: bool };
    const Table = struct { inner: struct { entries: [3]Entry, count: u8 } };
    fn make() !Table {
        var t: Table = undefined;
        t.inner.count = 17;
        return t;
    }
    pub fn start() u8 {
        const t = make() catch return 0;
        return t.inner.count;
    }
}.start, 17 };

pub const case_945 = .{ struct {
    const Choice = union(enum) { a: u8, bee: bool };
    fn labels(comptime T: type) []const [:0]const u8 {
        return switch (@typeInfo(T)) {
            .@"union" => |u| u.field_names,
            else => comptime unreachable,
        };
    }
    fn read(comptime T: ?type) u8 {
        if (T) |V| {
            inline for (comptime labels(V)) |name| {
                if (name.len == 3) return name[0];
            }
        }
        return 0;
    }
    pub fn start() u8 {
        return read(Choice);
    }
}.start, 98 };

pub const case_946 = .{ struct {
    const Peer = struct { x: u32 };
    const Row = struct { n: i64, peer: *Peer };
    fn read(comptime T: type, fail: bool) !T {
        if (fail) return error.No;
        return if (T == i32) -7 else 0x100000001;
    }
    fn fill(rows: []Row, narrow: bool, fail: bool) !void {
        rows[1].n = if (narrow) try read(i32, fail) else try read(i64, fail);
    }
    pub fn start() u8 {
        var rows: [2]Row = undefined;
        fill(&rows, true, false) catch return 1;
        if (rows[1].n != -7) return 2;
        fill(&rows, false, false) catch return 3;
        if (fill(&rows, true, true)) return 4 else |err| if (err != error.No) return 5;
        if (fill(&rows, false, true)) return 6 else |err| if (err != error.No) return 7;
        return if (rows[1].n == 0x100000001) 42 else 8;
    }
}.start, 42 };

pub const case_947 = .{ struct {
    var count: u8 = 1;
    fn f() *u8 {
        var x: u8 = 42;
        const ptr = &x;
        count = count * 2 + 1;
        return ptr;
    }
    fn discard() void {
        _ = f();
    }
    pub fn start() u8 {
        discard();
        const p = f();
        _ = p;
        return count;
    }
}.start, 7 };

pub const case_948 = .{ struct {
    pub fn start() u8 {
        var a: [4:0]u8 = undefined;
        const b: [4]u8 = undefined;
        var p: [*:0]u8 = undefined;
        _ = &p;
        const q: [*]const u8 = "ok";
        const c: [*c]u8 = &a;
        comptime {
            if (@TypeOf(&a, p) != [*:0]u8 or @TypeOf(p, &a) != [*:0]u8) unreachable;
            if (@TypeOf(&a, &b) != *const [4]u8 or @TypeOf(&b, &a) != *const [4]u8) unreachable;
            if (@TypeOf(p, q) != [*]const u8 or @TypeOf(q, p) != [*]const u8) unreachable;
            if (@TypeOf(c, q) != [*c]const u8 or @TypeOf(q, c) != [*c]const u8) unreachable;
        }
        return 42;
    }
}.start, 42 };

pub const case_949 = .{ struct {
    const Failure = error{ Closed, Full };
    const Pair = struct { err: ?Failure, count: usize };
    const Output = struct { pair: Pair };
    var calls: u8 = 0;
    fn mark() void {
        calls += 1;
    }
    fn send(n: u8) struct { ?(Failure || error{ Canceled, WouldBlock }), usize } {
        if (n == 1) return .{ error.Canceled, 0 };
        if (n == 2) return .{ error.Canceled, 5 };
        if (n == 3) return .{ error.Full, 7 };
        if (n == 4) return .{ error.Closed, 9 };
        return .{ null, 21 };
    }
    fn probe(n: u8) error{Canceled}!Output {
        return .{ .pair = o: {
            const send_err, const sent = send(n);
            if (send_err) |err| switch (err) {
                error.Canceled => |e| if (sent == 0) {
                    return e;
                } else {
                    mark();
                    break :o .{ .err = null, .count = sent };
                },
                error.WouldBlock => unreachable,
                else => |e| break :o .{ .err = e, .count = sent },
            };
            break :o .{ .err = null, .count = sent };
        } };
    }
    pub fn start() u8 {
        const ok = probe(0) catch return 1;
        if (ok.pair.err != null or ok.pair.count != 21) return 2;
        const a = probe(3) catch return 3;
        if (a.pair.err.? != error.Full or a.pair.count != 7) return 4;
        const b = probe(4) catch return 5;
        if (b.pair.err.? != error.Closed or b.pair.count != 9) return 6;
        if (probe(1)) |_| return 7 else |e| if (e != error.Canceled) return 8;
        if (calls != 0) return 9;
        const partial = probe(2) catch return 10;
        if (partial.pair.err != null or partial.pair.count != 5) return 11;
        if (calls != 1) return 12;
        return 42;
    }
}.start, 42 };

pub const case_950 = .{ struct {
    const Value = union(enum) { raw: []const u8, encoded: []const u8 };
    const Other = union(enum) { raw: []const u8, encoded: []const u8 };
    const Wrapper = struct { data: Value };
    fn wrap(v: anytype) Wrapper {
        return .{ .data = v };
    }
    var saved: []const u8 = "";
    pub fn start() u8 {
        var input = "a*".*;
        return read(.{wrap(@as(Value, .{ .encoded = &input }))});
    }
    fn read(args: anytype) u8 {
        saved = args[0].data.encoded;
        return args[0].data.encoded[1];
    }
}.start, 42 };

pub const case_951 = .{ struct {
    const Row = struct { n: u8 };
    fn pair(rows: []Row) error{Empty}!struct { []Row, []const u8 } {
        if (rows.len == 0) return error.Empty;
        return .{ rows, "ab" };
    }
    pub fn start() u8 {
        var data = [_]Row{.{ .n = 40 }};
        const rows, const text = pair(&data) catch return 1;
        rows[0].n += @intCast(text.len);
        return data[0].n;
    }
}.start, 42 };

pub const case_952 = .{ struct {
    inline fn find(a: anytype, b: @TypeOf(a)) usize {
        const pos: usize = pos: {
            var i: usize = 0;
            while (i < a.x.len) : (i += 1) {
                if (a.x[i] != b.x[i]) break :pos i;
            }
            break :pos if (a.x.len == b.x.len) return 17 else i;
        };
        return pos;
    }
    const R = struct { x: [3]u8 };
    pub fn start() usize {
        return comptime find(R{ .x = .{ 3, 4, 5 } }, R{ .x = .{ 3, 6, 5 } });
    }
}.start, 1 };

pub const case_953 = .{ struct {
    const E = error{ Alpha, Beta, Zed };
    const P = union(enum) { a: u8, b: u32 };
    const R = struct { v: u32, w: u64 = 1 };
    fn tagged(x: u8) !P {
        if (x == 1) return error.Zed;
        if (x == 2) return error.Beta;
        return .{ .b = x };
    }
    fn record(x: u8) !R {
        if (x == 1) return error.Zed;
        if (x == 2) return error.Beta;
        return .{ .v = x };
    }
    fn empty(x: u8) !void {
        if (x == 1) return error.Zed;
        if (x == 2) return error.Beta;
    }
    fn one(x: u8) !void {
        if (x == 1) return error.Zed;
    }
    fn code(e: E) u8 {
        return switch (e) {
            error.Alpha => 1,
            error.Beta => 2,
            error.Zed => 3,
        };
    }
    fn go(x: u8, p: *const fn (u8) E!P, r: *const fn (u8) E!R, v: *const fn (u8) E!void, o: *const fn (u8) E!void) u8 {
        const a = if (p(x)) |ok| ok.b * 10 else |e| code(e);
        const b = if (r(x)) |ok| ok.v * 10 else |e| code(e);
        const c = if (v(x)) |_| 4 else |e| code(e);
        const d = if (o(x)) |_| 5 else |e| code(e);
        return @intCast(a + b + c * 3 + d);
    }
    pub fn start() u8 {
        return go(X, tagged, record, empty, one);
    }
    const X = 3;
}.start, 77 };

pub const case_954 = .{ struct {
    const T = usize;
    fn guard(n: u8) error{Denied}!void {
        if (n == 0) return error.Denied;
    }
    fn get(n: u8) error{Missing}!T {
        if (n == 1) return error.Missing;
        return n;
    }
    fn run(n: u8) u8 {
        const v = blk: {
            guard(n) catch |e| break :blk e;
            break :blk get(n);
        } catch |e| {
            return switch (e) {
                error.Denied => 7,
                error.Missing => 10,
            };
        };
        return @intCast(v);
    }
    pub fn start() u8 {
        return run(0) * 2 + run(1) + run(18);
    }
}.start, 42 };

pub const case_955 = .{ struct {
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
    var base: Kind = .{ .num = 3 };
}.start, 11 };

pub const case_956 = .{ struct {
    const Left = struct { x: u8 };
    const Right = struct { x: u8 };
    fn pick(_: u8, _: Left) u8 {
        return 42;
    }
    pub fn start() u8 {
        return pick(0, .{ .x = 1 });
    }
}.start, 42 };

pub const case_957 = .{ struct {
    fn clear(comptime T: type) void {
        comptime var buf: T = undefined;
        const ptr: *void = @ptrCast(&buf);
        ptr.* = {};
    }
    pub fn start() usize {
        clear(void);
        clear([0]u32);
        clear([4]u0);
        clear(packed struct(u0) {});
        const a: *void = undefined;
        const b: *[0]u32 = undefined;
        const c: *[4]void = undefined;
        if (a.* != {}) return 9;
        return b.*.len + c.*.len;
    }
}.start, 4 };

pub const case_958 = .{ struct {
    const E = enum(i16) { none, left = -513, right = 1025 };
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
}.start, 1537 };

pub const case_959 = .{ struct {
    fn write(out: []u16, items: []const u16) void {
        const v: @Vector(8, u16) = items[0..8].*;
        out[1..9].* = v;
    }
    pub fn start() u16 {
        var out = [_]u16{ 3, 0, 0, 0, 0, 0, 0, 0, 0, 7 };
        write(&out, &.{ 1, 2, 3, 4, 5, 6, 7, 513 });
        return out[0] + out[1] + out[8] + out[9];
    }
}.start, 524 };

pub const case_960 = .{ struct {
    const Page = struct {
        fn width(n: u8) usize {
            return @as(usize, n) + 1;
        }
        fn last(comptime n: u8, data: *const [width(n)]u8) u8 {
            return data[data.len - 1];
        }
    };
    pub fn start() u8 {
        return Page.last(2, &.{ 1, 2, 7 }) + Page.last(1, &.{ 4, 9 });
    }
}.start, 16 };

pub const case_961 = .{ struct {
    fn get(n: usize) ?usize {
        return if (n == 1) null else n;
    }
    fn read(value: anytype) usize {
        return value orelse 17;
    }
    pub fn start() usize {
        if (read(get(0)) != 0 or read(get(1)) != 17) return 99;
        return read(get(0x800000000000002a)) >> 63;
    }
}.start, 1 };

pub const case_962 = .{ struct {
    fn Bits(comptime T: type) type {
        return switch (T) {
            f32, f64 => u64,
            f80, f128 => u128,
            else => unreachable,
        };
    }
    fn Box(comptime T: type) type {
        const N = Bits(T);
        return struct { n: N, other: Bits(T), mark: bool };
    }
    fn make(comptime T: type, ok: bool) ?Box(T) {
        if (!ok) return null;
        return .{ .n = 0x290000000000000001, .other = 0x10000000000000002, .mark = true };
    }
    pub fn run() u8 {
        const b = make(f80, true) orelse return 0;
        return if (b.mark and b.other == 0x10000000000000002 and b.n == 0x290000000000000001) 42 else 1;
    }
}.run, 42 };

pub const case_963 = .{ struct {
    const U = packed union { x: u32 };
    pub fn probe() u32 {
        var a: U = .{ .x = 7 };
        var b: U align(1) = .{ .x = 12 };
        var c: U align(64) = .{ .x = 23 };
        const ap = &a.x;
        const bp = &b.x;
        const cp = &c.x;
        comptime {
            if (@TypeOf(&b.x) != *align(1) u32) @compileError("weak alignment");
        }
        if (@TypeOf(ap) != *u32 or @TypeOf(bp) != *align(1) u32) return 1;
        if (@TypeOf(cp) != *align(64) u32) return 2;
        if (@intFromPtr(cp) % 64 != 0) return 3;
        return ap.* + bp.* + cp.*;
    }
}.probe, 42 };

pub const case_964 = .{ struct {
    const H = struct {};
    fn use(args: anytype) u8 {
        return if (args[0] == H) 42 else 1;
    }
    fn check(comptime T: type) u8 {
        return use(.{T});
    }
    pub fn start() u8 {
        return check(H);
    }
}.start, 42 };

pub const case_965 = .{ struct {
    fn List(comptime Key: type) type {
        return struct {
            const Node = struct { key: Key, next: ?*Node, children: [2]?*Node };
            fn link(node: *Node, next: ?*Node) void {
                node.next = next;
                node.children = [_]?*Node{ null, null };
            }
        };
    }
    const L = List(u8);
    const Item = L.Node;
    pub fn start() u8 {
        var items: [2]Item = undefined;
        items[1].key = 42;
        L.link(&items[0], &items[1]);
        const key = items[0].next.?.key;
        if (items[0].children[0] != null or items[0].children[1] != null) return 2;
        var other: Item = undefined;
        other.key = 17;
        L.link(&items[0], &other);
        if (items[0].next.?.key != 17) return 3;
        L.link(&items[0], null);
        if (items[0].next != null) return 1;
        return key;
    }
}.start, 42 };

pub const case_966 = .{ struct {
    const Item = struct {
        n: u8,
        fn bump(p: *Item) void {
            p.n += 2;
        }
    };
    const Box = struct { item: Item };
    fn make() !Item {
        return .{ .n = 23 };
    }
    fn choose(comptime side: enum { left, right }) !u8 {
        var box: Box = .{ .item = .{ .n = 9 } };
        var item: Item = if (side == .right) try make() else undefined;
        var p: *Item = switch (side) {
            .left => &box.item,
            .right => &item,
        };
        p.bump();
        return if (side == .right) item.n else box.item.n;
    }
    pub fn start() u8 {
        return (choose(.left) catch return 1) + (choose(.right) catch return 2);
    }
}.start, 36 };

pub const case_967 = .{ struct {
    fn Pick(comptime T: type) type {
        return struct {
            const name: []const u8 = if (@hasField(T, "other")) "other" else "custom";
            pub fn get(v: T) u8 {
                return @field(v, name);
            }
        };
    }
    const A = struct { other: u8, custom: u8 };
    const B = struct { custom: u8 };
    pub fn start() u8 {
        return Pick(A).get(.{ .other = 40, .custom = 3 }) + Pick(B).get(.{ .custom = 2 });
    }
}.start, 42 };

pub const case_968 = .{ struct {
    fn read(comptime Outer: type, comptime n: bool, comptime next: bool) u8 {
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
        return read(void, true, true) * 10 + read(void, true, false);
    }
}.start, 12 };

pub const case_969 = .{ struct {
    fn view(x: *u32) *i32 {
        const p = @as(*i32, @ptrCast(x));
        return p;
    }
    pub fn start() u32 {
        var x: u32 = 7;
        const p = view(&x);
        p.* = 42;
        return x;
    }
}.start, 42 };

pub const case_970 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { value: T };
    }
    fn Calc(comptime T: type) type {
        const Item = Box(T);
        return struct {
            fn sum(a: Item, b: anytype, c: Item) T {
                return a.value + b.value + c.value;
            }
        };
    }
    pub fn start() u8 {
        const a = Box(u8){ .value = 14 };
        return Calc(u8).sum(a, a, a);
    }
}.start, 42 };

pub const case_971 = .{ struct {
    fn List(comptime T: type) type {
        return struct {
            const Slice = struct {
                n: u8,
                fn items(self: Slice) u8 {
                    return self.n + @sizeOf(T);
                }
            };
            n: u8,
            fn slice(self: @This()) Slice {
                return .{ .n = self.n };
            }
        };
    }
    fn Map(comptime K: type) type {
        return struct {
            const Data = struct { key: K };
            const DataList = List(Data);
            entries: DataList,
            fn count(self: @This()) u8 {
                const slice = self.entries.slice();
                return slice.items();
            }
        };
    }
    pub fn start() u8 {
        const E = enum(u16) { a };
        const m = Map(E){ .entries = .{ .n = 40 } };
        return m.count();
    }
}.start, 42 };

pub const case_972 = .{ struct {
    const Item = union(enum) { x: u8, y: bool };
    const Items = []const Item;
    const R = struct { n: u8, items: ?Items = null };
    fn make(x: u8) R {
        return .{ .n = x };
    }
    pub fn start() u8 {
        const r = make(42);
        if (r.items != null) return 1;
        return r.n;
    }
}.start, 42 };

pub const case_973 = .{ struct {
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
        const n = decode(4);
        return events + n;
    }
}.main, 235 };

pub const case_974 = .{ struct {
    const Grid = struct {
        cells: [2][3]u32 = [2][3]u32{ .{ 2, 3, 5 }, .{ 7, 11, 13 } },
        labels: [2]u32 = [2]u32{ 17, 19 },
    };
    pub fn start() u8 {
        const grid = Grid{};
        return @intCast(grid.cells[0][2] + grid.cells[1][0] + grid.cells[1][2] + grid.labels[1]);
    }
}.start, 44 };

pub const case_975 = .{ struct {
    fn read(x: u8) !u8 {
        if (x == 0) return error.Bad;
        return x;
    }
    fn apply(f: *const fn (u8) error{ Bad, Other }!u8, x: u8) u8 {
        return f(x) catch |e| switch (e) {
            error.Bad => 1,
            error.Other => 2,
        };
    }
    pub fn start() u8 {
        return apply(read, 41) + apply(read, 0);
    }
}.start, 42 };

pub const case_976 = .{ struct {
    const a = [_:7]u8{44};
    fn end(p: anytype) u8 {
        return p[p.len];
    }
    pub fn start() u8 {
        return end(&a) + end(&[_:7]u8{33}) + end("e") + end("");
    }
}.start, 14 };

pub const case_977 = .{ struct {
    fn left(n: u8) anyerror!void {
        try right(n);
    }
    fn right(n: u8) !void {
        if (n == 0) return error.Zebra;
        return error.Alpha;
    }
    pub fn start() u8 {
        left(3) catch |e| switch (e) {
            error.Zebra => return 1,
            error.Alpha => return 42,
            else => return 2,
        };
        return 0;
    }
}.start, 42 };

pub const case_978 = .{ struct {
    const E = error{ Bad, Other };
    fn choose(n: u8) ?E!u32 {
        if (n == 0) return null;
        if (n == 1) return error.Other;
        return @as(E!u32, n - 2);
    }
    fn read(n: u8) error{ Bad, Other, Extra }!u32 {
        const x = try choose(n).?;
        return x + 42;
    }
    pub fn start() u8 {
        const x = read(1) catch |err| return if (err == error.Other) 17 else 9;
        return @intCast(x);
    }
}.start, 17 };

pub const case_979 = .{ struct {
    const S = struct { n: u8 };
    const Tag = enum { first, second, third };
    fn read(tag: Tag) u8 {
        var v: S = node: switch (tag) {
            .first => continue :node .second,
            .third => break :node .{ .n = 10 },
            .second => break :node .{ .n = 40 },
        };
        v.n += 2;
        return v.n;
    }
    pub fn start() u8 {
        return if (read(.third) == 12) read(.first) else 0;
    }
}.start, 42 };

pub const case_980 = .{ struct {
    pub fn probe() u16 {
        const P = packed struct {
            low: u3,
            middle: packed struct { head: u2, value: u5, tail: u1 },
            high: u5,
            var words: [3]u16 = @splat(0xa5d3);
        };
        @as(*P, @ptrCast(&P.words[1])).middle.value = 9;
        if (P.words[0] != 0xa5d3 or P.words[2] != 0xa5d3) return 0;
        return P.words[1];
    }
}.probe, 42291 };

pub const case_981 = .{ struct {
    const n: u256 = (1 << 255) + (11 << 138) + 42;
    pub fn start() u8 {
        if (@as(u8, @truncate(n)) != 42) return 1;
        if (n >> 255 != 1) return 2;
        return @truncate(n >> 138);
    }
}.start, 11 };

pub const case_982 = .{ struct {
    const Row = struct { x: u32, y: u32 };
    fn sum(comptime n: usize, rows: [n]Row, bytes: [n][2]u8) u32 {
        var total: u32 = 0;
        for (rows, bytes, 0..) |row, pair, i| {
            total += row.y + pair[i];
        }
        return total;
    }
    pub fn start() u32 {
        const a = Row{ .x = 8, .y = 11 };
        const b = Row{ .x = 9, .y = 23 };
        return sum(2, .{ a, b }, .{ .{ 3, 7 }, .{ 1, 5 } });
    }
}.start, 42 };

pub const case_983 = .{ struct {
    pub fn start() u32 {
        var t = true;
        var a: error{ Z, A } = error.Z;
        _ = .{ &a, &t };
        const b = @as(u32, 0xfedcba98);
        const x = if (t) a else b;
        const y = if (t) b else a;
        if (@TypeOf(x) != error{ Z, A }!u32 or @TypeOf(x) != @TypeOf(y)) return 1;
        if (x != error.Z) return 2;
        return y catch 3;
    }
}.start, 4275878552 };

pub const case_984 = .{ struct {
    fn pair(comptime T: type, data: []const T) struct { T, T } {
        return .{ data[1], data[0] };
    }
    pub fn start() u16 {
        const a, const b = pair(u16, &[_]u16{ 14, 513 });
        return a - b;
    }
}.start, 499 };

pub const case_985 = .{ struct {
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
        return check(11);
    }
}.start, 21 };

pub const case_986 = .{ struct {
    const R = struct {
        g: ?Nested,
        const Other = struct {
            inner: Inner,
            const Inner = struct { a: u8 };
        };
        const Nested = struct {
            inner: Inner,
            const Inner = struct { a: u8 };
        };
    };
    pub fn start() u8 {
        const F = @typeInfo(R).@"struct".field_types[0];
        const Child = @typeInfo(F).optional.child;
        return if (Child == R.Nested) 41 else 0;
    }
}.start, 41 };

pub const case_987 = .{ struct {
    fn get(a: *[2][5]u8, ok: bool) !*[2][5]u8 {
        if (!ok) return error.Empty;
        return a;
    }
    fn run(a: *[2][5]u8, ok: bool) !u8 {
        const p = try get(a, ok);
        p[1][3] = 19;
        return p.len * 10 + p[0].len;
    }
    pub fn start() u8 {
        var a: [2][5]u8 = undefined;
        const n = run(&a, true) catch return 1;
        const m = run(&a, false) catch 7;
        return n + m + a[1][3];
    }
}.start, 51 };

pub const case_988 = .{ struct {
    const Wide = u256;
    const large: u256 = (37 << 192) + 5;
    pub fn start() u8 {
        var total: u8 = 0;
        for ([_]Wide{ 1, large - 1 }) |x| {
            total += @truncate(x >> 192);
            total += @truncate(x);
        }
        return total;
    }
}.start, 42 };

pub const case_989 = .{ struct {
    pub fn start() u8 {
        const a = @Vector(0, i8){};
        const b = @Vector(0, i16){};
        const sum = a + b;
        const diff = b - a;
        if (@TypeOf(sum) != @Vector(0, i16) or @TypeOf(diff) != @Vector(0, i16)) return 1;
        return 42;
    }
}.start, 42 };

pub const case_990 = .{ struct {
    const Slot = struct { value: ?*const u8, id: u8 };
    fn leak(out: []Slot, choose_local: bool) void {
        var local = [_]Slot{.{ .value = null, .id = 0 }};
        var data: u8 = 5;
        const slots: []Slot = if (choose_local) local[0..] else out;
        for (slots) |*slot| slot.* = .{ .value = &data, .id = data };
    }
    pub fn main() u8 {
        var out = [_]Slot{.{ .value = null, .id = 0 }};
        leak(&out, true);
        return out[0].id;
    }
}.main, 0 };

pub const case_991 = .{ struct {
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
        const B = Label(.{ .name = "cx", .width = 7 });
        return A.read() + B.read();
    }
}.start, 107 };

pub const case_992 = .{ struct {
    const Id = enum(u6) {
        zero = 0,
        _,
        fn from(n: u6) Id {
            return @fromBackingInt(n);
        }
    };
    const Status = packed struct(u8) { tag: u2, id: Id };
    fn read(s: Status) u8 {
        return @bitCast(s);
    }
    pub fn start() u8 {
        return read(.{ .tag = 1, .id = .from(11) });
    }
}.start, 45 };

pub const case_993 = .{ struct {
    fn square(comptime n: comptime_int) comptime_int {
        var result = 3;
        for (0..n) |_| {
            result *= result;
        }
        return result;
    }
    pub fn start() u16 {
        return square(0) + square(3);
    }
}.start, 6564 };

pub const case_994 = .{ struct {
    fn left(n: u8) anyerror!void {
        if (n == 0) return error.Zebra;
        if (n == 1) return error.Alpha;
        try left(n - 1);
    }
    pub fn start() u8 {
        left(3) catch |e| switch (e) {
            error.Zebra => return 1,
            error.Alpha => return 42,
            else => return 2,
        };
        return 0;
    }
}.start, 42 };

pub const case_995 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 177, b, c = 38, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 100 };

pub const case_996 = .{ struct {
    inline fn consume(comptime f: anytype, args: anytype) u8 {
        return f(args[0], args[1]);
    }
    inline fn put(comptime f: anytype, args: anytype, bytes: []u8) u8 {
        const Args = @TypeOf(args);
        const Instance = struct {
            header: usize,
            args: Args,
            fn entry(raw: usize) callconv(.c) u8 {
                const self = @as(*@This(), @ptrFromInt(raw));
                return consume(f, self.args);
            }
        };
        const p: *Instance = @ptrCast(@alignCast(&bytes[0]));
        p.* = .{ .header = 9, .args = args };
        return Instance.entry(@intFromPtr(p));
    }
    fn run(i: usize) u8 {
        const State = struct {
            n: u8,
            fn read(t: *@This(), index: usize) u8 {
                return t.n + @as(u8, @intCast(index));
            }
        };
        var t = State{ .n = 37 };
        var bytes: [24]u8 align(8) = undefined;
        return put(State.read, .{ &t, i }, &bytes);
    }
    pub fn start() u8 {
        return run(5);
    }
}.start, 42 };

pub const case_997 = .{ struct {
    fn View(comptime T: type) type {
        const info = @typeInfo(T).pointer;
        return @Pointer(.slice, info.attrs, info.child, null);
    }
    fn identity(x: anytype) View(@TypeOf(x)) {
        return x;
    }
    fn read(memory: anytype) usize {
        const p = @typeInfo(@TypeOf(memory)).pointer;
        if (p.size != .slice or p.child != ?u32) @compileError("wrong child");
        if (!p.attrs.@"const") @compileError("expected const");
        return p.attrs.@"align".? + memory.len;
    }
    pub fn start() usize {
        var a = [_]?u32{ null, 42 };
        return forward(?u32, &a);
    }
    fn pass(comptime T: type, x: []T) error{Bad}![]align(@alignOf(T)) T {
        const ptr: [*]align(@alignOf(T)) T = @ptrCast(x.ptr);
        return ptr[0..x.len];
    }
    fn forward(comptime T: type, a: []T) usize {
        const natural: []T = pass(T, a) catch unreachable;
        const view: []align(1) const ?u32 = natural;
        return read(identity(view));
    }
}.start, 3 };

pub const case_998 = .{ struct {
    const U = union(enum) { n: u8, none };
    const R = struct { u: U, b: u8 };
    fn read(cond: bool, r: R) u8 {
        const v: R = if (cond) r else .{
            .u = switch (r.u) {
                .none => .{ .n = 2 },
                else => r.u,
            },
            .b = r.b,
        };
        return v.u.n;
    }
    pub fn start() u8 {
        return read(false, .{ .u = .{ .n = 40 }, .b = 0 }) + read(false, .{ .u = .none, .b = 3 });
    }
}.start, 42 };

pub const case_999 = .{ struct {
    fn pick(a: i32, xs: anytype, b: i32) i32 {
        if (xs.len == 3) return a - b + xs[0] + xs[1] + 3;
        return a - b + xs[0] + xs[1] + 2;
    }
    fn pass(xs: anytype) i32 {
        return pick(20, xs, 3);
    }
    pub fn start() i32 {
        return pass(.{ @as(i16, -2), 9 });
    }
}.start, 26 };

pub const case_1000 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const A = struct {
                pub fn get() error{}!usize {
                    return 42;
                }
            };
            const B = struct {
                pub fn get() error{Bad}!usize {
                    return error.Bad;
                }
            };
            fn Wrap(comptime T: type) type {
                return struct {
                    fn read() !u8 {
                        return @intCast(try T.get());
                    }
                };
            }
        };
        const Reader = S.Wrap(S.B);
        return Reader.read() catch 17;
    }
}.start, 17 };

pub const case_1001 = .{ struct {
    const State = struct { n: u8 };
    fn read(args: anytype) u8 {
        return args[0][0].n;
    }
    fn run(t: *const State) u8 {
        const row = .{ t, t, t, t, t, t, t, t };
        return read(.{ row, row, row, row, row, row, row, row, t });
    }
    pub fn start() u8 {
        const state: State = .{ .n = 42 };
        return run(&state);
    }
}.start, 42 };

pub const case_1002 = .{ struct {
    const P = packed struct { a: u1, b: u1 };
    fn check(p: P) !void {
        switch (p) {
            .{ .a = 1, .b = 1 } => return error.Bad,
            inline else => |x| {
                if (x != P{ .a = 0, .b = 1 }) return error.Bad;
            },
        }
    }
    pub fn start() u8 {
        check(.{ .a = 0, .b = 1 }) catch return 1;
        return 42;
    }
}.start, 42 };

pub const case_1003 = .{ struct {
    var calls: u8 = 0;
    fn mark(n: u8) u8 {
        calls += 1;
        return n + 2;
    }
    fn pick(first: bool, input: u8) u8 {
        const x = blk: {
            if (first) {
                break :blk switch (input) {
                    0, 1 => @as(u8, 3),
                    else => 4,
                };
            } else {
                const n = mark(input);
                break :blk n + n;
            }
        };
        return x;
    }
    pub fn start() u8 {
        const a = pick(true, 1);
        const b = pick(false, 17);
        return a + b + calls;
    }
}.start, 42 };

pub const case_1004 = .{ struct {
    const Row = struct { key: u8, id: u16 };
    pub fn main() u8 {
        var rows = [_]Row{ .{ .key = 2, .id = 513 }, .{ .key = 1, .id = 7 }, .{ .key = 1, .id = 31 } };
        const tail = rows[1..];
        var i: usize = 0;
        while (i < tail.len) : (i += 1) {
            var j = i + 1;
            while (j > 0 and rows[j].key < rows[j - 1].key) : (j -= 1) {
                const old = tail[j - 1];
                rows[j] = rows[j - 1];
                rows[j - 1] = old;
            }
        }
        tail[1] = rows[2];
        if (rows[0].id != 7 or rows[1].id != 31 or rows[2].id != 513) return 1;
        if (rows[0].key != 1 or rows[1].key != 1 or rows[2].key != 2) return 2;
        return 0;
    }
}.main, 0 };

pub const case_1005 = .{ struct {
    const Tag = enum { a, b };
    const Other = enum { a, b };
    const Item = struct { tag: ?Tag = null };
    pub fn start() u8 {
        var item: Item = .{};
        set(&item);
        return get(&item);
    }
    fn get(item: *const Item) u8 {
        const tag = item.tag orelse return 7;
        return if (tag == .b) 42 else 0;
    }
    fn set(item: *Item) void {
        item.tag = Tag.b;
    }
}.start, 42 };

pub const case_1006 = .{ struct {
    const A = enum(u8) { first = 2, last = 17 };
    const Alias = A;
    pub fn start() u8 {
        var item: Alias = .first;
        const before = @backingInt(item);
        item = .last;
        return before + @backingInt(item);
    }
}.start, 19 };

pub const case_1007 = .{ struct {
    fn Pair(comptime T: type) type {
        return struct { T, u16 };
    }
    const Reader = struct {
        count: u16,
        fn make(comptime T: type, value: anytype, n: u16) Pair(T) {
            return .{ @as(T, @intCast(value)), n };
        }
        fn read(self: *Reader, comptime T: type, n: u16) !Pair(T) {
            if (n == 0) return error.Empty;
            return make(T, n, self.count);
        }
    };
    fn check(r: *Reader) !u8 {
        const a, const b = try r.read(u5, 19);
        const c, const d = try r.read(u32, 513);
        if (a != 19 or b != 301 or c != 513 or d != 301) return 1;
        return 42;
    }
    pub fn start() u8 {
        var r = Reader{ .count = 301 };
        _ = r.read(u5, 0) catch |err| {
            if (err != error.Empty) return 2;
            return check(&r) catch return 3;
        };
        return 4;
    }
}.start, 42 };

pub const case_1008 = .{ struct {
    const Other = struct { x: u8 };
    const S = struct {
        x: u8,
        pub fn get(_: S) u8 {
            return 42;
        }
    };
    pub fn start() u8 {
        var s = S{ .x = 1 };
        return s.get();
    }
}.start, 42 };

pub const case_1009 = .{ struct {
    pub fn start() u8 {
        var x: @Vector(2, u16) = .{ 140, 40 };
        const y: @Vector(2, u64) = .{ 5, 100 };
        var z: @Vector(2, u32) = .{ 10, 300 };
        _ = .{ &x, &z };
        const lo = @min(x, y, z);
        const hi = @max(x, y, z);
        if (@TypeOf(lo) != @Vector(2, u7) or @TypeOf(hi) != @Vector(2, u32)) return 1;
        if (@TypeOf(lo, hi) != @Vector(2, u32)) return 2;
        if (lo[0] != 5 or lo[1] != 40 or hi[0] != 140 or hi[1] != 300) return 3;
        const a = @Vector(2, i32){ -1, 2147483647 };
        const b = @Vector(2, u32){ 4294967295, 0 };
        const left = @min(a, b);
        const right = @max(b, a);
        if (left[0] != -1 or left[1] != 0 or right[0] != 4294967295 or right[1] != 2147483647) return 4;
        const mixed = @min(@Vector(2, u32){ z[0], 1 }, @Vector(2, u16){ 3, 7 });
        const lane = @max(mixed[1], 0);
        if (@TypeOf(mixed) != @Vector(2, u3) or @TypeOf(lane) != u3) return 5;
        if (mixed[0] != 3 or lane != 1) return 6;
        return 42;
    }
}.start, 42 };

pub const case_1010 = .{ struct {
    const src = @embedFile("builtin");
    pub fn start() u8 {
        return if (src.len > 0 and src[src.len] == 0) 42 else 0;
    }
}.start, 42 };

pub const case_1011 = .{ struct {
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
        return @as(usize, Units(10).label()) + @sizeOf(Shelf(90, 3));
    }
}.start, 46 };

pub const case_1012 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { value: T };
    }
    fn read(comptime T: type, box: ?*Box(u8)) T {
        if (box) |b| return b.value;
        return 5;
    }
    pub fn start() u8 {
        var box: Box(u8) = .{ .value = 37 };
        return read(u8, null) + read(u8, &box);
    }
}.start, 42 };

pub const case_1013 = .{ struct {
    pub fn start() u8 {
        return add(&count, step);
    }
    fn add(n: *u8, by: u8) addrspace(.generic) u8 {
        n.* += by;
        return n.*;
    }
    const step: u8 addrspace(.generic) = 7;
    var count: u8 addrspace(.generic) = 12;
}.start, 19 };

pub const case_1014 = .{ struct {
    const E = enum(u8) { ok = 42 };
    const F = enum(u8) { ok = 42 };
    fn read(comptime T: type, p: *align(4) const T) u8 {
        return @backingInt(p.*);
    }
    pub fn start() u8 {
        var b: E align(4) = .ok;
        return read(E, &b);
    }
}.start, 42 };

pub const case_1015 = .{ struct {
    fn inc(x: u8) u8 {
        return x + 2;
    }
    fn dec(x: u8) u8 {
        return x - 3;
    }
    const Op = struct { name: []const u8, apply: fn (u8) u8 };
    const ops = [_]Op{.{ .name = "d", .apply = dec }};
    pub fn start() u8 {
        return ops[0].apply(10);
    }
}.start, 7 };

pub const case_1016 = .{ struct {
    fn choose(a: u8, b: u8) u8 {
        var n: u8 = 1;
        const result = if (a >= 7) yes: {
            n += 8;
            if (b > 0) {
                n += 3;
                break :yes b == 2;
            } else {
                n += 6;
            }
            break :yes false;
        } else no: {
            n += 18;
            break :no false;
        };
        return if (result) n + 20 else n;
    }
    pub fn start() u8 {
        if (choose(7, 2) != 32 or choose(7, 1) != 12) return 1;
        if (choose(7, 0) != 15 or choose(6, 2) != 19) return 2;
        return 42;
    }
}.start, 42 };

pub const case_1017 = .{ struct {
    const Kind = enum(u8) { small = 4, large = 7, number = 3 };
    const Item = struct {
        const Value = union(Kind) { small: void, large: void, number: u8 };
    };
    fn read(kind: Kind, n: u8) u8 {
        const value: Item.Value = switch (kind) {
            inline else => |tag| @unionInit(Item.Value, @tagName(tag), {}),
            .number => blk: {
                const sum = n + 3;
                break :blk .{ .number = sum };
            },
        };
        return switch (value) {
            .small => 1,
            .large => 6,
            .number => |x| x,
        };
    }
    pub fn start() u8 {
        if (read(.small, 0) != 1 or read(.large, 0) != 6) return 0;
        return read(.number, 39);
    }
}.start, 42 };

pub const case_1018 = .{ struct {
    const U = union(enum) { n: u8, skip };
    fn replace(items: []U) void {
        for (items, 0..) |*item, i| {
            defer item.* = .{ .n = @intCast(i + 20) };
            if (i == 0) continue;
            item.* = .{ .n = 1 };
        }
    }
    pub fn start() u8 {
        var items = [_]U{ .skip, .skip };
        replace(&items);
        return items[0].n + items[1].n;
    }
}.start, 41 };

pub const case_1019 = .{ struct {
    fn size(comptime scope: @EnumLiteral()) u8 {
        const name: []const u8 = comptime @tagName(scope);
        return @intCast(name.len);
    }
    pub fn start() u8 {
        return 10 * size(.ping) + size(.io);
    }
}.start, 42 };

pub const case_1020 = .{ struct {
    const First = error{Empty};
    const Second = error{Full};
    fn Store(comptime limit: u8) type {
        return struct {
            pub const Row = struct {
                n: u8,
                pub fn make(n: u8) Row {
                    return .{ .n = n };
                }
                pub const CheckError = Check.OpenError || Check.ReadError;
                pub fn check(self: Row) CheckError!void {
                    if (self.n == 0) return error.Empty;
                    if (self.n > limit) return error.Full;
                }
            };
            pub const Check = struct {
                pub const OpenError = First;
                pub const ReadError = Second;
            };
        };
    }
    const Small = Store(5);
    fn score(n: u8) u8 {
        const row = Small.Row.make(n);
        row.check() catch |err| return switch (err) {
            error.Empty => 10,
            error.Full => 30,
        };
        return 2;
    }
    pub fn start() u8 {
        if (score(0) != 10 or score(5) != 2 or score(6) != 30) return 0;
        return 42;
    }
}.start, 42 };

pub const case_1021 = .{ struct {
    const A = error{ X, Y };
    const B = A || error{Z};
    const Fail = union(enum) { none, a: A, b: B, c: error{ Q, Z } };
    const G = struct { n: u8, fail: Fail };
    var g: G = .{ .n = 4, .fail = .none };
    fn pick(k: u8) B!u8 {
        return if (k == 1) error.Z else k;
    }
    fn set(k: u8) void {
        if (pick(k)) |v| {
            g.fail = .{ .a = if (v == 0) error.X else error.Y };
        } else |e| {
            g.fail = .{ .b = e };
        }
    }
    fn score(f: Fail) u8 {
        return switch (f) {
            .none => 0,
            .a => |e| switch (e) {
                error.X => 1,
                error.Y => 2,
            },
            .b => |e| if (e == error.Z) 10 else 3,
            .c => |e| if (e == error.Q) 20 else 5,
        };
    }
    pub fn start() u8 {
        var t: u8 = score(g.fail);
        set(0);
        t += score(g.fail);
        set(1);
        t += score(g.fail);
        set(2);
        t += score(g.fail);
        g.fail = .{ .c = error.Q };
        const copy = g.fail;
        t += score(copy) + g.n;
        return if (copy == .c) t + 5 else 0;
    }
}.start, 42 };

pub const case_1022 = .{ struct {
    const K3 = [3]u8;
    fn Ctx(comptime K: type) type {
        return struct {
            fn eql(self: @This(), a: K, b: K, i: usize) bool {
                _ = self;
                _ = i;
                return a[0] == b[0] and a[2] == b[2];
            }
        };
    }
    fn Map(comptime K: type, comptime V: type, comptime C: type) type {
        return struct {
            keys: []const K,
            vals: []const V,
            const Self = @This();
            fn find(self: Self, key: K) ?V {
                return self.findA(key, C{});
            }
            fn findA(self: Self, key: anytype, ctx: anytype) ?V {
                for (self.keys, 0..) |*k, i| {
                    if (checkedEql(ctx, key, k.*, i)) return self.vals[i];
                }
                return null;
            }
            inline fn checkedEql(ctx: anytype, a: anytype, b: K, i: usize) bool {
                return ctx.eql(a, b, i);
            }
        };
    }
    pub fn start() u8 {
        const k: [2]K3 = .{ .{ 1, 2, 3 }, .{ 4, 5, 6 } };
        const v: [2]u32 = .{ 40, 42 };
        const m: Map(K3, u32, Ctx(K3)) = .{ .keys = &k, .vals = &v };
        if (m.find(.{ 1, 5, 6 }) != null) return 1;
        return @intCast(m.find(.{ 4, 5, 6 }) orelse 0);
    }
}.start, 42 };

pub const case_1023 = .{ struct {
    const Key = enum(u32) { one, _ };
    const Value = struct { index: u32 };
    fn List(comptime T: type) type {
        return struct {
            const Slice = struct {
                len: usize,
                fn count(self: Slice) usize {
                    return self.len + @sizeOf(T);
                }
            };
            len: usize,
            fn slice(self: @This()) Slice {
                return .{ .len = self.len };
            }
        };
    }
    fn Map(comptime K: type, comptime V: type) type {
        return struct {
            const Entry = struct { key: K, value: V };
            entries: List(Entry),
            fn size(self: @This()) usize {
                const s = self.entries.slice();
                return s.count();
            }
        };
    }
    pub fn start() usize {
        const m: Map(Key, Value) = .{ .entries = .{ .len = 34 } };
        return m.size();
    }
}.start, 42 };

pub const case_1024 = .{ struct {
    const E = error{Cold};
    fn read() (error{Hot} || E) {
        return error.Hot;
    }
    fn cold() error{Cold} {
        return error.Cold;
    }
    fn invoke(f: *const fn () (E || error{Hot})) u8 {
        return if (f() == error.Hot) 40 else 2;
    }
    pub fn start() u8 {
        return invoke(read) + invoke(cold);
    }
}.start, 42 };

pub const case_1025 = .{ struct {
    const R = struct { x: u8 };
    fn inc(a: anytype) @TypeOf(a) {
        return .{ .x = a.x + 1 };
    }
    pub fn start() u8 {
        return inc(R{ .x = 41 }).x;
    }
}.start, 42 };

pub const case_1026 = .{ struct {
    inline fn flip(comptime T: type, x: T) T {
        return ~x;
    }
    noinline fn pass(comptime T: type, x: T) T {
        return x;
    }
    fn check(x: i140) i140 {
        return pass(i140, flip(i140, x));
    }
    pub fn start() u8 {
        const a = check(-(1 << 139) + 7);
        const b = check(-2);
        if (a != (1 << 139) - 8 or b != 1) return 1;
        if (pass(u256, 1 << 255) != 1 << 255) return 2;
        const folded = comptime flip(i140, (1 << 139) - 8);
        if (folded != -(1 << 139) + 7) return 3;
        return 42;
    }
}.start, 42 };

pub const case_1027 = .{ struct {
    pub fn start() u8 {
        const Child = struct { y: u8 };
        const Parent = struct { x: ?Child };
        var p = Parent{ .x = Child{ .y = 127 } };
        _ = &p;
        return p.x.?.y;
    }
}.start, 127 };

pub const case_1028 = .{ struct {
    const A = struct { n: u8 };
    fn width(n: u8) u8 {
        return n + 1;
    }
    fn Make(comptime n: u8) type {
        const bits = width(n);
        const T = @Int(.unsigned, bits);
        return T;
    }
    fn read(a: anytype) Make(7) {
        return a.n;
    }
    pub fn start() u8 {
        const x: u8 = 14;
        var out: u8 = 0;
        inline for (0..3) |_| out +%= read(A{ .n = x });
        return out;
    }
}.start, 42 };

pub const case_1029 = .{ struct {
    fn View(comptime T: type) type {
        return struct { items: []const T };
    }
    fn same(a: anytype, b: @TypeOf(a)) bool {
        if (@typeInfo(@TypeOf(a)).pointer.size != .one) unreachable;
        return a == b;
    }
    fn check(comptime T: type, a: []const T) u8 {
        const v = View(T){ .items = a };
        if (same(v.items[0], a[1])) return 1;
        if (!same(v.items[1], a[1])) return 2;
        return 0;
    }
    fn probe() u8 {
        var bits: @Vector(2, usize) = .{ 42, 56 };
        _ = &bits;
        const v: @Vector(2, *anyopaque) = @ptrFromInt(bits);
        const a: [2]*anyopaque = v;
        return check(*anyopaque, &a);
    }
    pub fn start() u8 {
        return probe() + comptime probe();
    }
}.start, 0 };

pub const case_1030 = .{ struct {
    const Item = struct { data: []const u8, flag: bool };
    const Items = [3]?Item;
    const Data = struct { items: Items };
    fn read(d: *Data) u8 {
        var n: u8 = 0;
        for (d.items) |opt| {
            d.* = undefined;
            if (opt) |item| if (item.flag) {
                n += item.data[1];
            };
        }
        return n;
    }
    pub fn start() u8 {
        var d = Data{ .items = .{ null, Item{ .data = "a*", .flag = true }, Item{ .data = "bb", .flag = false } } };
        return read(&d);
    }
}.start, 42 };

pub const case_1031 = .{ struct {
    pub fn answer() u8 {
        var n: u8 = 0;
        for (0..6) |_| {
            @setEvalBranchQuota(2000);
            n += 7;
        }
        return n;
    }
}.answer, 42 };

pub const case_1032 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 163, b, c = 44, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 74 };

pub const case_1033 = .{ struct {
    fn get(n: u8) error{Missing}!u3 {
        if (n == 0) return error.Missing;
        return @intCast(n);
    }
    fn add(n: u8) usize {
        var sum: usize = 10;
        sum += get(n) catch get(2) catch unreachable;
        return sum;
    }
    pub fn start() usize {
        return add(5) * 2 + add(0);
    }
}.start, 42 };

pub const case_1034 = .{ struct {
    fn Make(comptime T: type) type {
        return struct {
            pub fn get(comptime sign: enum { pos, neg }) T {
                const U = @Int(.unsigned, @bitSizeOf(T));
                const x: T = @bitCast(@as(U, 0x7f800000));
                if (sign == .neg) return -x;
                return x;
            }
        };
    }
    const A = Make(f32);
    const B = Make(f64);
    pub fn start() u8 {
        if (@as(u32, @bitCast(A.get(.pos))) != 0x7f800000) return 1;
        if (@as(u32, @bitCast(A.get(.neg))) != 0xff800000) return 2;
        if (@as(u64, @bitCast(B.get(.neg))) != 0x800000007f800000) return 3;
        if (@as(u64, @bitCast(B.get(.pos))) != 0x7f800000) return 4;
        return 42;
    }
}.start, 42 };

pub const case_1035 = .{ struct {
    fn pick(comptime x: f32, p: *const [2]u8, comptime o: struct { last: bool = false }) u8 {
        if (o.last) return p[1];
        if (@as(u32, @bitCast(x)) != 0) return p[0];
        return 1;
    }
    pub fn start() u8 {
        return pick(0.0, "AZ", .{}) + pick(-0.0, "AZ", .{ .last = false }) + pick(-0.0, "AZ", .{ .last = true });
    }
}.start, 156 };

pub const case_1036 = .{ struct {
    pub fn start() usize {
        comptime var T: type = u8;
        comptime var U = u8;
        const p = &T;
        const q: *type = p;
        const view: *const type = p;
        if (@TypeOf(p) != *type or q == &U) return 1;
        const Old = T;
        q.* = u16;
        const Middle = view.*;
        T = u64;
        if (*Old != *u8 or U != u8 or Middle != u16) return 2;
        return @sizeOf(p.*);
    }
}.start, 8 };

pub const case_1037 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            n: T,
            inline fn make() @This() {
                comptime {
                    return .{ .n = 42 };
                }
            }
            fn get(self: @This()) T {
                return self.n;
            }
        };
    }
    const box = Box(u8).make();
    pub fn start() u8 {
        return box.get();
    }
}.start, 42 };

pub const case_1038 = .{ struct {
    fn Shelf(comptime n: u8) type {
        const labels = [_]u5{ 3, 2, 1, 4 };
        return struct {
            pub const length = n;
            pub fn label(index: usize) u5 {
                return labels[index];
            }
        };
    }
    const A = Shelf(12);
    pub fn start() u8 {
        return A.length + A.label(3);
    }
}.start, 16 };

pub const case_1039 = .{ struct {
    fn Scalar(comptime T: type) type {
        return @typeInfo(T).vector.child;
    }
    fn fill(comptime T: type, x: Scalar(T)) T {
        return @splat(x);
    }
    fn check(comptime T: type, x: T, y: f80) u8 {
        const v = -@max(@abs(x), fill(T, y));
        const bits: u80 = @bitCast(v[0]);
        return if (bits == @as(u80, @bitCast(@as(f80, -3)))) 42 else 0;
    }
    pub fn start() u8 {
        const V = @Vector(1, f80);
        if (check(V, V{-3}, 2) != 42) return 1;
        return check(V, V{1}, 3);
    }
}.start, 42 };

pub const case_1040 = .{ struct {
    const P = struct { x: u8, y: u8 };
    const Q = struct { x: u8, y: u8 };
    const U = union(enum(u32)) { none = 50, data: P, done = 7 };
    pub fn start() u8 {
        const u = U{ .data = P{ .x = 6, .y = 11 } };
        if (@typeInfo(U).@"union".field_names.len != 3 or @backingInt(u) != 51) return 1;
        return u.data.y;
    }
}.start, 11 };

pub const case_1041 = .{ struct {
    const Node = struct {
        const Index = enum(u8) { first = 13, second = 42, _ };
    };
    fn view(bytes: []u8) []Node.Index {
        return @ptrCast(bytes);
    }
    pub fn start() u8 {
        var data = [_]u8{ 13, 7, 19 };
        const indices = view(data[0..2]);
        indices[1] = .second;
        if (indices[0] != .first or indices.len != 2 or data[2] != 19) return 0;
        return data[1];
    }
}.start, 42 };

pub const case_1042 = .{ struct {
    const Step = struct {
        pub const Index = enum(u32) { a, b, _ };
    };
    const State = struct { rows: []const []const Step.Index = &.{} };
    fn init() State {
        return .{};
    }
    pub fn start() u8 {
        const s = init();
        return if (s.rows.len == 0) 42 else 1;
    }
}.start, 42 };

pub const case_1043 = .{ struct {
    const Node = struct { prev: ?*Node = null, next: ?*Node = null };
    var first = Node{};
    var middle = Node{};
    var last = Node{};
    fn setNext(n: *Node, x: ?*Node) void {
        n.next = x;
    }
    fn link(a: *Node, b: *Node, c: *Node) void {
        b.prev = a;
        b.next = c;
    }
    fn unlink(b: *const Node) void {
        if (b.prev) |a| {
            a.next = b.next;
        }
    }
    pub fn start() u8 {
        link(&first, &middle, &last);
        unlink(&middle);
        if (@intFromPtr(first.next) != @intFromPtr(&last)) return 1;
        setNext(&middle, null);
        unlink(&middle);
        return if (first.next == null) 42 else 2;
    }
}.start, 42 };

pub const case_1044 = .{ struct {
    const Item = struct { text: []const u8 };
    fn parse(comptime bytes: []const u8) Item {
        const copy = bytes[0..bytes.len].*;
        return .{ .text = &copy };
    }
    pub fn start() usize {
        const a = comptime parse("");
        return a.text.len;
    }
}.start, 0 };

pub const case_1045 = .{ struct {
    const Action = struct {
        pub const Context = struct { n: u32 = 0, only: ?[]const Kind = null };
        pub const Kind = union(enum) {
            empty,
            quickfix,
            custom_value: []const u8,
            pub fn len(k: Kind) usize {
                return if (k == .custom_value) k.custom_value.len else 1;
            }
        };
    };
    fn describe(comptime T: type) u8 {
        var n: u8 = 0;
        inline for (@typeInfo(T).@"struct".field_types) |F| {
            n += switch (@typeInfo(F)) {
                .optional => |o| switch (@typeInfo(o.child)) {
                    .pointer => |p| if (p.size == .slice and p.child == Action.Kind) 40 else 0,
                    else => 0,
                },
                .int => 2,
                else => 0,
            };
        }
        return n;
    }
    pub fn start() u8 {
        return describe(Action.Context);
    }
}.start, 42 };

pub const case_1046 = .{ struct {
    fn fail() !void {
        return @errorCast(error.Z);
    }
    pub fn start() u32 {
        const E = @typeInfo(@TypeOf(fail())).error_union.error_set;
        const names = @typeInfo(@typeInfo(@TypeOf(fail())).error_union.error_set).error_set.error_names.?;
        if (names.len != 1) return 1;
        const ok: E!u32 = @errorCast(@as(error{}!u32, 123));
        return (ok catch return 2) + names[0][0];
    }
}.start, 213 };

pub const case_1047 = .{ struct {
    const Box = struct {
        const Item = @This();
        n: u8 = 39,
        fn make() !Item {
            var value = Item{};
            value.n += 3;
            return value;
        }
    };
    pub fn run() u8 {
        const box = Box.make() catch return 1;
        return box.n;
    }
}.run, 42 };

pub const case_1048 = .{ struct {
    const E = error{ Z, A, M };
    fn check(n: u64) u8 {
        var x: E!u64 = n;
        const first: u64 = x catch |e| switch (e) {
            error.A => 1,
            else => 2,
        };
        if (first != n) return 3;
        x = error.Z;
        const second: u64 = if (x) |*v| v.* else |e| switch (e) {
            error.A => 4,
            error.M, error.Z => |err| @intFromError(@as(error{ Z, M }, err)),
        };
        if (second != @intFromError(error.Z) or second == @intFromError(error.A)) return 5;
        x = error.M;
        const third: u64 = x catch |e| switch (e) {
            error.A => 6,
            else => |err| @intFromError(@as(error{ M, Z }, err)),
        };
        if (third != @intFromError(error.M)) return 7;
        return 42;
    }
    pub fn start() u8 {
        if (check(0xfedcba9876543210) != 42) return 8;
        return comptime check(0);
    }
}.start, 42 };

pub const case_1049 = .{ struct {
    fn pick(xs: anytype, i: usize) usize {
        return xs[0] + xs[1].len + xs[1][i] + xs[2];
    }
    fn pass(xs: anytype) usize {
        return pick(xs, 1);
    }
    fn run(s: []const u8) usize {
        return pass(.{ @as(usize, 2), s, 7 });
    }
    pub fn start() usize {
        return run("horse");
    }
}.start, 125 };

pub const case_1050 = .{ struct {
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
        return probe(4, 4);
    }
}.start, 54508 };

pub const case_1051 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            x: i32,
            y: i32,
            const c = @This(){ .x = 7, .y = 2 };
            var v: @This() = c;
        };
        var p = &S.c;
        if (p != &S.c or p == &S.v) return 0;
        S.v.x += S.v.y;
        if (p.x != S.c.x) return 0;
        const before = p.x;
        p = &S.v;
        return @intCast(before * 10 + p.x);
    }
}.start, 79 };

pub const case_1052 = .{ struct {
    fn count(x: anytype, y: anytype) usize {
        return 10 * x.len + y.len;
    }
    pub fn start() usize {
        return count(.{}, .{ 4, 5 });
    }
}.start, 2 };

pub const case_1053 = .{ struct {
    fn read(opts: struct { group: ?u32 = null }) u32 {
        return opts.group orelse 7;
    }
    fn choose(comptime enabled: bool, n: u29) u32 {
        return read(.{ .group = if (comptime enabled) n else null });
    }
    pub fn start() u32 {
        return choose(false, 5) + choose(true, 9);
    }
}.start, 16 };

pub const case_1054 = .{ struct {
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
        var b: Make(u8) = undefined;
        var p: ?*Make(u8) = &a;
        var q: ?*Make(u8) = &b;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 1 };

pub const case_1055 = .{ struct {
    const Src = struct {
        at: u32,
        const Error = error{ Eof, Bad };
        fn next(s: *Src) Error!u32 {
            if (s.at == 0) return error.Eof;
            s.at -= 1;
            if (s.at == 5) return error.Bad;
            return s.at;
        }
    };
    fn ParseError(comptime S: type) type {
        return error{ Missing, Deep } || S.Error;
    }
    const L18 = struct { next: L17 };
    const L17 = struct { next: L16 };
    const L16 = struct { next: L15 };
    const L15 = struct { next: L14 };
    const L14 = struct { next: L13 };
    const L13 = struct { next: L12 };
    const L12 = struct { next: L11 };
    const L11 = struct { next: L10 };
    const L10 = struct { next: L9 };
    const L9 = struct { next: L8 };
    const L8 = struct { next: L7 };
    const L7 = struct { next: L6 };
    const L6 = struct { next: L5 };
    const L5 = struct { next: L4 };
    const L4 = struct { next: L3 };
    const L3 = struct { next: L2 };
    const L2 = struct { next: L1 };
    const L1 = struct { next: u32 };
    fn parse(comptime T: type, s: anytype) ParseError(@TypeOf(s.*))!T {
        const n = try s.next();
        switch (@typeInfo(T)) {
            .int => return n,
            .@"struct" => |info| {
                if (n == 99) return error.Missing;
                var r: T = undefined;
                inline for (info.field_names, info.field_types) |name, F| @field(r, name) = try parse(F, s);
                return r;
            },
            else => comptime unreachable,
        }
    }
    fn code(at: u32) u32 {
        var s: Src = .{ .at = at };
        _ = parse(L18, &s) catch |e| return switch (e) {
            error.Eof => 1,
            error.Bad => 2,
            error.Missing => 3,
            error.Deep => 4,
        };
        return s.at;
    }
    pub fn start() u32 {
        return if (code(1) == 1 and code(6) == 2 and code(100) == 3) 42 else 0;
    }
}.start, 42 };

pub const case_1056 = .{ struct {
    const Item = union(enum) { skip, number: u32 };
    fn Box(comptime T: type) type {
        return struct {
            entries: *const Entries = &initial,
            const Entries = struct { values: [*]const T, len: u32 };
            const empty = [0]T{};
            const initial = Entries{ .values = &empty, .len = 0 };
            pub fn init() @This() {
                return .{};
            }
            pub fn size(self: @This()) u32 {
                return self.entries.len;
            }
        };
    }
    const box: Box(Item) = .init();
    pub fn start() u8 {
        return @intCast(box.size());
    }
}.start, 0 };

pub const case_1057 = .{ struct {
    const unrelated = 1;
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

pub const case_1058 = .{ struct {
    const E = enum(u6) {
        small = 1,
        large = 4,
        _,
        pub fn bytes(a: E) usize {
            return @as(usize, 2) << @backingInt(a);
        }
    };
    const Error = error{Oops};
    inline fn take(self: []u32, comptime T: type, comptime alignment: ?E, n: usize, address: usize) Error![]align(if (alignment) |a| a.bytes() else @alignOf(T)) T {
        _ = n;
        _ = address;
        return self;
    }
    fn many(self: []u32, comptime size: usize, comptime alignment: E, n: usize, address: usize) Error![*]align(alignment.bytes()) u8 {
        _ = size;
        _ = n;
        _ = address;
        const ptr: [*]align(4) u8 = @ptrCast(self.ptr);
        return ptr;
    }
    fn forward(self: []u32, comptime T: type, comptime alignment: ?E, n: usize) Error![]align(if (alignment) |a| a.bytes() else @alignOf(T)) T {
        return take(self, T, alignment, n, 0);
    }
    pub fn start() usize {
        var x = [_]u32{ 11, 22 };
        const a = forward(&x, u32, .small, 2) catch return 9;
        const b = many(&x, 4, .small, 2, 0) catch return 8;
        const c = forward(&x, u32, null, 2) catch return 7;
        return 10 * @typeInfo(@TypeOf(a)).pointer.attrs.@"align".? + @typeInfo(@TypeOf(b)).pointer.attrs.@"align".? + b[0] + a.len + @typeInfo(@TypeOf(c)).pointer.attrs.@"align".?;
    }
}.start, 61 };

pub const case_1059 = .{ struct {
    const U = union(enum) {
        const Item = struct { n: u8, name: ?[]const u8 = null };
        a: ?Item,
        other,
    };
    const Box = struct { value: U };
    fn read(box: Box) u8 {
        switch (box.value) {
            .a => |opt| if (opt) |p| return p.n,
            .other => return 0,
        }
        return 11;
    }
    pub fn start() u8 {
        const a: Box = .{ .value = .{ .a = .{ .n = 31 } } };
        const b: Box = .{ .value = .{ .a = null } };
        return read(a) + read(b);
    }
}.start, 42 };

pub const case_1060 = .{ struct {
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
        var p: ?*const Make(u8) = null;
        var q: ?*const Make(i8) = null;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_1061 = .{ struct {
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
    const U = union(enum) { x: u8, y: bool };
    const V = union(enum) { x: u8, y: bool };
    const Meta = struct { Params: ?type, T: type };
    pub fn start() u8 {
        const t = Table(Meta).make(.{
            .{Meta{ .Params = U, .T = ?V }},
            .{Meta{ .Params = V, .T = ?U }},
        });
        return if (t.get(0).?.T == ?U and t.get(1).?.T == ?V and t.get(0).?.Params.? == V and t.get(0).?.T != ?V) 42 else 0;
    }
}.start, 42 };

pub const case_1062 = .{ struct {
    const Params = struct { bytes: [2]u8 };
    const Handle = struct { bytes: []const u8, count: u8 };
    var saved: usize = 0;
    pub fn start() u8 {
        const h = wrap(7) catch return 1;
        return h.bytes[1] + h.count;
    }
    fn wrap(n: u8) error{Zero}!Handle {
        var scratch = [_]u8{n};
        saved = @intFromPtr(&scratch);
        defer saved = 0;
        var p = Params{ .bytes = .{ 11, 19 } };
        return try init(n, &p);
    }
    inline fn init(n: u8, p: *Params) error{Zero}!Handle {
        if (n == 0) return error.Zero;
        p.bytes[0] = n;
        return .{ .bytes = view(p), .count = p.bytes[0] };
    }
    fn view(p: *Params) []const u8 {
        _ = p;
        return "AB";
    }
}.start, 73 };

pub const case_1063 = .{ struct {
    inline fn fromBits(comptime T: type, comptime bits: comptime_int) T {
        const U = @Int(.unsigned, @bitSizeOf(T));
        if (@TypeOf(bits) != comptime_int) unreachable;
        return @bitCast(@as(U, bits));
    }
    fn probe(i: u64) u8 {
        const inf = comptime fromBits(f32, 0x7f800000);
        const neg = comptime -fromBits(f64, 0x7ff0000000000000);
        const nan = comptime fromBits(f32, 0x7f800000) * 0;
        if (!(i < inf) or !(neg <= i) or i == inf) return 1;
        if (nan >= i or i < nan or !(nan != i)) return 2;
        if (@TypeOf(nan) != f32 or nan == nan) return 3;
        return 42;
    }
    pub fn start() u8 {
        return probe(0xffffffffffffffff);
    }
}.start, 42 };

pub const case_1064 = .{ struct {
    const E = error{Full};
    fn get(comptime T: type, p: *T, fail: bool) E!*T {
        if (fail) return error.Full;
        return p;
    }
    fn borrow(comptime T: type, p: *T) !*const T {
        return try get(T, p, false);
    }
    pub fn start() u16 {
        var x: u16 = 513;
        return (borrow(u16, &x) catch return 1).*;
    }
}.start, 513 };

pub const case_1065 = .{ struct {
    fn match(n: usize) usize {
        var sum: usize = 0;
        inline for (0..3) |i| {
            sum += 1;
            if (n == i) break;
        } else {
            var extra: usize = 9;
            extra += 1;
            sum += extra;
            if (n == 4) return 20;
        }
        return sum;
    }
    pub fn start() usize {
        return match(0) + match(1) * 4 + match(3) + match(4);
    }
}.start, 42 };

pub const case_1066 = .{ struct {
    const Mode = enum { high, low };
    const initial = 0;
    const Row = struct {
        mark: u8 = 3,
        words: [2]u8,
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
}.start, 60 };

pub const case_1067 = .{ struct {
    fn matches(x: anytype, comptime Expected: type) bool {
        const T = @Int(.signed, @bitSizeOf(@TypeOf(x)));
        return T == Expected;
    }
    pub fn start() u8 {
        if (!matches(@as(u13, 1), i13)) return 1;
        if (!matches(@as(u32, 1), i32)) return 2;
        return 0;
    }
}.start, 0 };

pub const case_1068 = .{ struct {
    fn Data(comptime T: type) type {
        return struct {
            width: ?f32 = null,
            data: T,
            fn init(width: ?f32, data: T) @This() {
                return .{ .width = width, .data = data };
            }
        };
    }
    fn read(d: Data(u32)) u32 {
        return d.data + @as(u32, @intFromFloat(d.width orelse 7));
    }
    pub fn start() u32 {
        return read(Data(u32).init(null, 2)) + read(Data(u32).init(0, 4)) + read(Data(u32).init(25, 4));
    }
}.start, 42 };

pub const case_1069 = .{ struct {
    const U = union(enum) { data: Data, end };
    const Data = struct { child: *U, n: u8 };
    fn update(d: *Data) void {
        d.child.data.n = 42;
    }
    pub fn start() u8 {
        var end: U = .end;
        var u = U{ .data = .{ .child = &end, .n = 3 } };
        var d = Data{ .child = &u, .n = 9 };
        update(&d);
        return u.data.n;
    }
    pub fn bad() u8 {
        var end: U = .end;
        var d = Data{ .child = &end, .n = 9 };
        update(&d);
        return d.n;
    }
}.start, 42 };

pub const case_1070 = .{ struct {
    const B = struct { x: [32]u8 align(32) };
    fn make() B {
        return .{ .x = @splat(7) };
    }
    fn run(function: anytype, out: *B) void {
        const Result = @typeInfo(@TypeOf(function)).@"fn".return_type.?;
        const S = struct {
            fn start(result: *anyopaque) void {
                const ptr: *Result = @ptrCast(@alignCast(result));
                ptr.* = @call(.auto, function, .{});
            }
        };
        S.start(@ptrCast(out));
    }
    pub fn start() u8 {
        var a: B = undefined;
        run(make, &a);
        return a.x[31];
    }
}.start, 7 };

pub const case_1071 = .{ struct {
    const P = struct { total: u32, child: u8, tag: u8 };
    fn add(c: *u8) void {
        const p: *P = @alignCast(@fieldParentPtr("child", c));
        p.tag += c.*;
    }
    pub fn start() u8 {
        var p = P{ .total = 1, .tag = 7, .child = 13 };
        add(&p.child);
        return p.tag + @offsetOf(P, "child");
    }
}.start, 24 };

pub const case_1072 = .{ struct {
    const fmt: []const u8 = "x\x03\x00\x07\x0b";
    fn read(bytes: []const u8) u8 {
        return bytes[0] * 2 + bytes[1] * 3 + bytes[2] * 5;
    }
    pub fn main() u8 {
        comptime var literal: []const u8 = "";
        inline for (0..3) |i| {
            const start = i + 1;
            const end = start + 1;
            literal = literal ++ fmt[start..end];
        }
        const saved = literal;
        literal = "";
        literal = literal ++ fmt[4..5];
        if (saved.len != 3 or literal.len != 1) return 99;
        return read(saved) + literal[0];
    }
}.main, 52 };

pub const case_1073 = .{ struct {
    const A = struct {};
    const B = struct {};
    const Alias = B;
    const Impl = B;
    pub fn start() u8 {
        const n = switch (Impl) {
            A => 11,
            Alias => 42,
            else => unreachable,
        };
        return n;
    }
}.start, 42 };

pub const case_1074 = .{ struct {
    const T = struct {
        n: u8,
        pub const initial: T = init: {
            const n: u8 = if (false) 1 else 41;
            break :init .{ .n = n };
        };
    };
    pub fn start() u8 {
        var t: T = .initial;
        t.n += 1;
        return t.n;
    }
}.start, 42 };

pub const case_1075 = .{ struct {
    const Table = struct { read: *const fn () u32, scale: *const fn (u32) u32 };
    const Handle = struct { vtable: *const Table };
    fn triple(n: u32) u32 {
        return n * 3;
    }
    const initial: Handle = .{ .vtable = &.{ .scale = triple, .read = read } };
    pub fn start() u32 {
        const vt = initial.vtable.*;
        return vt.scale(vt.read());
    }
    fn read() u32 {
        return 14;
    }
}.start, 42 };

pub const case_1076 = .{ struct {
    const T = extern struct { data: [2]u8, post: u8 };
    pub fn main() u8 {
        const t = T{ .post = 17, .data = [2:99]u8{ 5, 8 } };
        return t.data[1] + t.post;
    }
}.main, 25 };

pub const case_1077 = .{ struct {
    const R = struct { p: ?*i32 = null };
    pub fn start() u8 {
        var n: i32 = 7;
        var r = R{ .p = null };
        if (r.p != null) unreachable;
        r.p = &n;
        const old = r;
        r.p = null;
        old.p.?.* += 35;
        if (r.p != null) unreachable;
        return @intCast(n);
    }
}.start, 42 };

pub const case_1078 = .{ struct {
    fn get() error{Bad}![]const u8 {
        return error.Bad;
    }
    pub fn start() u8 {
        const T = @TypeOf(error.Bad, get());
        return if (@typeInfo(T).error_union.payload == []const u8) 42 else 1;
    }
}.start, 42 };

pub const case_1079 = .{ struct {
    const A = struct {
        var n: u16 = 5;
        fn inc() void {
            n += 3;
        }
    };
    const B = struct {
        var n: u16 = 9;
    };
    const Selected = A;
    pub fn start() u16 {
        Selected.n *= 2;
        A.inc();
        return A.n * 10 + B.n;
    }
}.start, 139 };

pub const case_1080 = .{ struct {
    fn count(comptime regs: []const u16) usize {
        comptime {
            var n: usize = 0;
            for (regs) |r| {
                if (r == 4 or r == 3) n += 1;
            }
            return n;
        }
    }
    const list = [_]u16{ 4, 1, 3 };
    pub fn start() u8 {
        const n = comptime (count(&.{ 4, 3, 1 }) * 10 + count(&list) * 10 + count(&.{}) + count(list[0..1]) + 1);
        return @intCast(n);
    }
}.start, 42 };

pub const case_1081 = .{ struct {
    const R = struct { value: i130, bits: u16 };
    fn width(p: *const R) u16 {
        const r = p.*;
        return r.bits + @as(u16, @intCast(r.value >> 128));
    }
    pub fn start() u16 {
        var r: R = undefined;
        const bytes: *[@sizeOf(R)]u8 = @ptrCast(&r);
        @memset(bytes, 0);
        bytes[@offsetOf(R, "value") + 16] = 1;
        r.bits = 129;
        return width(&r);
    }
}.start, 130 };

pub const case_1082 = .{ struct {
    const Unit = enum(i32) { _ };
    fn read(n: i8) error{Bad}!i8 {
        if (n == 0) return error.Bad;
        return n;
    }
    fn decode(flag: bool, n: i8) error{Bad}!i32 {
        const unit: Unit = switch (flag) {
            true => @fromBackingInt(@intCast(try read(n))),
            false => @fromBackingInt(@intCast(try read(-2))),
        };
        return @backingInt(unit);
    }
    pub fn start() u32 {
        const a = decode(true, 40) catch return 1;
        const b = decode(false, 0) catch return 2;
        _ = decode(true, 0) catch return @intCast(a - b);
        return 3;
    }
}.start, 42 };

pub const case_1083 = .{ struct {
    fn width(n: u8) u8 {
        return n + 1;
    }
    fn Make(comptime n: u8) type {
        const bits = width(n);
        const T = @Int(.unsigned, bits);
        return T;
    }
    fn read(comptime n: u8, v: Make(n)) u8 {
        return v;
    }
    noinline fn testIt(x: u8) u8 {
        return read(7, x);
    }
    pub fn start() u8 {
        return testIt(42);
    }
}.start, 42 };

pub const case_1084 = .{ struct {
    const T = extern struct { size: usize, next: [*c]T = null };
    const U = extern struct { size: usize };
    var a: T = .{ .size = 20 };
    var b: T = .{ .size = 19, .next = &a };
    const fixed: T = .{ .size = 1 };
    var other: U = .{ .size = 1 };
    var p: *T = &b;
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
}.start, 21 };

pub const case_1085 = .{ struct {
    fn get(n: u8) error{Missing}!u8 {
        if (n == 1) return error.Missing;
        return n;
    }
    fn run(n: u8) u8 {
        const v = blk: {
            break :blk get(n);
        } catch |e| {
            return switch (e) {
                error.Missing => 17,
            };
        };
        return v;
    }
    pub fn start() u8 {
        return run(1) + run(25);
    }
}.start, 42 };

pub const case_1086 = .{ struct {
    const Parent = enum(u8) { unused = 255, none = 254, _ };
    fn Elem(comptime T: type) type {
        return @typeInfo(T).pointer.child;
    }
    inline fn sentinel(comptime T: type) ?Elem(T) {
        switch (@typeInfo(T)) {
            .pointer => |info| switch (info.size) {
                .many, .slice => return if (info.size == .many) @fromBackingInt(1) else null,
                else => {},
            },
            else => {},
        }
        @compileError("no sentinel");
    }
    fn count(slice: anytype) usize {
        if (slice.len == 0 and sentinel(@TypeOf(slice)) == null) return 7;
        return slice.len;
    }
    pub fn start() u8 {
        var parents: [3]Parent = .{ .unused, .none, @fromBackingInt(3) };
        parents[0] = .none;
        var n: usize = 0;
        const p: []const Parent = parents[n..];
        n = 3;
        return @intCast(count(p) + count(parents[n..]) + 32);
    }
}.start, 42 };

pub const case_1087 = .{ struct {
    const ns = struct {
        const P = struct { a: u8 };
    };
    const Q = struct { a: u8 };
    const Alias = ns.P;
    const U = union(enum) { q: []const Q, p: []const ns.P, alias: []const Alias, mutable: []Q };
    fn Row(comptime T: type) type {
        return struct { value: T };
    }
    fn Value(comptime T: type) type {
        return @FieldType(T, "value");
    }
    pub fn start() u32 {
        const types = @typeInfo(U).@"union".field_types;
        if (types[0] != []const Q or types[1] != types[2]) return 1;
        if (types[0] == types[1] or types[0] == types[3]) return 2;
        if (Value(Row([]const Q)) != types[0] or Value(Row([]Q)) == types[0]) return 3;
        return 42;
    }
}.start, 42 };

pub const case_1088 = .{ struct {
    const Wrapper = struct {
        const U = union(enum) {
            n: u8,
            other: bool,
            fn add(self: U, total: *u8, n: u8) void {
                if (n == 0) return;
                switch (self) {
                    .n => |x| total.* += x,
                    else => {},
                }
                self.add(total, n - 1);
            }
        };
    };
    pub fn start() u8 {
        var total: u8 = 0;
        const u: Wrapper.U = .{ .n = 14 };
        u.add(&total, 3);
        return total;
    }
}.start, 42 };

pub const case_1089 = .{ struct {
    fn List(comptime T: type) type {
        return struct {
            const Node = @This();
            value: T,
            prev: ?*Node = null,
            next: ?*Node = null,
            fn unlink(n: *Node) void {
                if (n.prev) |p| {
                    p.next = n.next;
                }
            }
            fn run() u8 {
                var a = Node{ .value = 1 };
                var b = Node{ .value = 42 };
                var mid = Node{ .value = 2 };
                mid.prev = @ptrFromInt(@intFromPtr(&a));
                mid.next = @ptrFromInt(@intFromPtr(&b));
                unlink(&mid);
                return a.next.?.value;
            }
        };
    }
    pub fn start() u8 {
        return List(u8).run();
    }
}.start, 42 };

pub const case_1090 = .{ struct {
    fn Matrix(comptime n: usize) type {
        return struct {
            const width = n + 1;
            const Block = struct { rows: [3][width]u16 };
            fn size() u8 {
                return @sizeOf(Block);
            }
        };
    }
    pub fn start() u8 {
        return Matrix(4).size();
    }
}.start, 30 };

pub const case_1091 = .{ struct {
    const E = error{ Z, Bad };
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

pub const case_1092 = .{ struct {
    inline fn hasFn(comptime T: type, comptime name: []const u8) bool {
        if (!@hasDecl(T, name)) return false;
        return @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
    }
    fn Methods(comptime T: type) type {
        return struct {
            pub fn show(a: T) u8 {
                return switch (a) {
                    .foo => 40,
                    .text => |s| @intCast(s.len),
                };
            }
        };
    }
    const U = union(enum) {
        foo,
        text: []const u8,
        pub const show = Methods(@This()).show;
        pub const limit: u8 = 4;
    };
    fn write(value: anytype) u8 {
        const T = @TypeOf(value);
        if (hasFn(T, "limit") or hasFn(T, "nope")) return 1;
        return if (hasFn(T, "show")) value.show() else 2;
    }
    pub fn start() u8 {
        return write(U{ .foo = {} }) + write(U{ .text = "ab" });
    }
}.start, 42 };

pub const case_1093 = .{ struct {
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
}.argumentWrites, 60 };

pub const case_1094 = .{ struct {
    const Options = struct { name: []const u8, width: u8 };
    fn Label(comptime opts: Options) type {
        return struct { bytes: [opts.width]u8 };
    }
    const Small = struct {
        pub const A = Label(.{ .name = "a", .width = 3 });
    };
    const Large = struct {
        pub const A = Label(.{ .name = "b", .width = 5 });
    };
    const T = Large.A;
    pub fn start() u8 {
        return @sizeOf(T) * 10 + @sizeOf(Large.A);
    }
}.start, 55 };

pub const case_1095 = .{ struct {
    const Handle = struct { ctx: *anyopaque };
    const Item = struct {
        bytes: [2]u8,
        inline fn finish(self: *Item, h: Handle) void {
            const saved: *usize = @ptrCast(@alignCast(h.ctx));
            saved.* = self.bytes[1];
            self.* = undefined;
        }
    };
    fn make() Item {
        return .{ .bytes = .{ 9, 42 } };
    }
    fn run(h: Handle) void {
        var item = make();
        item.finish(h);
    }
    fn invoke(p: *anyopaque) void {
        run(.{ .ctx = p });
    }
    pub fn start() usize {
        var saved: usize = 0;
        invoke(&saved);
        return saved;
    }
}.start, 42 };

pub const case_1096 = .{ struct {
    fn Make(comptime T: anytype) type {
        return struct {
            fn width() u8 {
                return @sizeOf(T);
            }
        };
    }
    fn read(ns: anytype) u8 {
        return ns.width();
    }
    const Outer = struct {
        fn run() u8 {
            return read(Inner.Box);
        }
        const Inner = struct {
            const Box = Make(Item);
            const Item = extern struct { x: u64 };
        };
    };
    pub fn start() u8 {
        return Outer.run();
    }
}.start, 8 };

pub const case_1097 = .{ struct {
    const Packet = struct {
        const size = 3;
        fn make() [size]u8 {
            var out: [size]u8 = undefined;
            out[2] = 39;
            return out;
        }
    };
    pub fn start() usize {
        const size = 8;
        const data = Packet.make();
        if (data.len == size) return 1;
        return data.len + data[2];
    }
}.start, 42 };

pub const case_1098 = .{ struct {
    pub fn start() u8 {
        const flag: bool = undefined;
        const bit: u1 = undefined;
        const n: usize = undefined;
        if (@TypeOf(flag) != bool) return 1;
        if (@TypeOf(bit) != u1) return 2;
        if (@TypeOf(n) != usize) return 3;
        const x: u16 = undefined;
        var y: u32 = 1000000;
        _ = &y;
        const lo = @min(x, y);
        const hi = @max(y, x);
        return @sizeOf(@TypeOf(lo)) * 10 + @sizeOf(@TypeOf(hi));
    }
}.start, 24 };

pub const case_1099 = .{ struct {
    const Entry = extern struct { pad: usize, name: [*:0]const u8 };
    fn read(maybe: ?*const Entry) u8 {
        const entry = maybe orelse return 1;
        const name: ?[*:0]const u8 = entry.name;
        return name.?[1];
    }
    pub fn start() u8 {
        const entry: Entry = .{ .pad = 17, .name = "A*" };
        return read(&entry);
    }
}.start, 42 };

pub const case_1100 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            const I = if (@bitSizeOf(T) < 8) u8 else T;
            value: I,
            pub fn read(x: I) I {
                const b: @This() = .{ .value = x };
                return b.value +% 1;
            }
        };
    }
    const A = Box(u3);
    const B = Box(u11);
    pub fn start() u8 {
        return A.read(20) + @as(u8, @intCast(B.read(2047)));
    }
}.start, 21 };

pub const case_1101 = .{ struct {
    fn distance() comptime_int {
        var high: u80 = 0;
        high -%= 1;
        var bits = high +% 0x5_0000_0000_0000_0401;
        var total: u8 = 0;
        while (bits != 0) {
            const zeros = @ctz(bits);
            total += zeros;
            bits >>= @intCast(zeros);
            bits -%= 1;
        }
        return total;
    }
    pub fn start() u8 {
        return distance();
    }
}.start, 66 };

pub const case_1102 = .{ struct {
    const Kind = enum { a, b, c };
    fn pick(k: Kind) !u8 {
        const n: u8 = switch (k) {
            .a => 5,
            .b => 17,
            else => return error.Unknown,
        };
        return n + 1;
    }
    pub fn start() u8 {
        const a = pick(.b) catch return 1;
        const b = pick(.c) catch 23;
        return a + b;
    }
}.start, 41 };

pub const case_1103 = .{ struct {
    const info = @import("builtin");
    const builtin = info;
    pub fn answer() u8 {
        if (builtin.single_threaded) return 17;
        return 42;
    }
}.answer, 42 };

pub const case_1104 = .{ struct {
    const Item = union(enum) { number: u8, stop };
    var calls: u8 = 0;
    fn next() ?Item {
        calls += 1;
        if (calls == 1) return .{ .number = 40 };
        if (calls == 2) return .stop;
        return null;
    }
    pub fn start() u8 {
        var sum: u8 = 0;
        while (next()) |item| {
            switch (item) {
                .number => |n| sum += n,
                .stop => break,
            }
        }
        return sum + calls;
    }
}.start, 42 };

pub const case_1105 = .{ struct {
    fn set(q: *?u32, n: u64) void {
        q.* = @intCast(n);
    }
    pub fn start() u8 {
        var v: ?u32 = null;
        set(&v, 42);
        return @intCast(v.?);
    }
}.start, 42 };

pub const case_1106 = .{ struct {
    fn pointed(comptime T: type, a: T, b: T) bool {
        const p = @typeInfo(T).pointer;
        if (@typeInfo(p.child) != .@"union") return false;
        return a.* == .b and b.* == .b;
    }
    inline fn pointers(a: anytype, b: anytype) bool {
        return pointed(@TypeOf(a, b), a, b);
    }
    fn inspect(comptime T: type, a: T, b: T) bool {
        return a.a.* == .b and pointers(a.a, b.a);
    }
    inline fn pair(a: anytype, b: anytype) bool {
        return inspect(@TypeOf(a, b), a, b);
    }
    pub fn start() u8 {
        const N = struct {
            const A = union(enum) { b: B, c: C };
            const B = struct {};
            const C = struct { a: *const A };
        };
        const leaf = N.A{ .b = .{} };
        const node = N.A{ .c = .{ .a = &leaf } };
        return if (node.c.a.* == .b and pair(node.c, node.c)) 42 else 0;
    }
}.start, 42 };

pub const case_1107 = .{ struct {
    var saved: usize = 0;
    const Pool = extern struct {
        next: ?*Pool,
        comptime {
            if (@sizeOf(Pool) != 8) @compileError("bad size");
        }
        fn addr(p: *Pool) usize {
            saved = @intFromPtr(p);
            return @intFromPtr(p);
        }
    };
    const Thread = struct { first: ?*Pool, _: void align(8) = {} };
    fn get(t: *Thread) usize {
        return t.first.?.addr();
    }
    fn next(p: *Pool) ?*Pool {
        return p.next;
    }
    pub fn start() u8 {
        var data = Pool{ .next = null };
        var address: usize = @intFromPtr(&data);
        const t: *Thread = @ptrFromInt(@intFromPtr(&address));
        if (get(t) != @intFromPtr(&data)) return 1;
        if (next(t.first.?) != null) return 2;
        return 42;
    }
}.start, 42 };

pub const case_1108 = .{ struct {
    const pad = 42;
    pub fn start() u8 {
        return read();
    }
    fn read() u8 {
        const A = struct {
            const Item = struct { n: u8 };
        };
        const B = struct {
            const Alias = Item;
            const Item = extern struct { size: u8 = @sizeOf(Item), n: u32 };
        };
        const a: A.Item = .{ .n = 11 };
        const b: B.Alias = B.Item{ .n = 3 };
        return a.n + b.size;
    }
}.start, 19 };

pub const case_1109 = .{ struct {
    const Outer = struct {
        const Info = struct { n: u32, extra: ?u32 = null };
        const Choice = union(enum) { item: Info, discard };
    };
    fn empty(comptime T: type) []const T {
        return &.{};
    }
    pub fn start() u8 {
        return @intCast(empty(Outer.Choice).len + 42);
    }
}.start, 42 };

pub const case_1110 = .{ struct {
    fn check(x: u16) anyerror!void {
        if (x != 512) return error.Bad;
    }
    fn apply(comptime T: type, f: *const fn (T) anyerror!void, x: T) anyerror!void {
        try f(x);
    }
    pub fn start() u8 {
        apply(u16, check, 512) catch return 1;
        apply(u16, check, 513) catch return 42;
        return 2;
    }
}.start, 42 };

pub const case_1111 = .{ struct {
    inline fn get() u8 {
        comptime {
            var n: u8 = 0;
            for (0..7) |i| {
                if (i == 3) continue;
                n += 7;
            }
            return n;
        }
    }
    pub fn start() u8 {
        return get();
    }
}.start, 42 };

pub const case_1112 = .{ struct {
    fn Block(comptime n: usize) type {
        return struct { bytes: [n]u8 };
    }
    fn make(comptime T: type) error{Bad}!T {
        const info = @typeInfo(T).@"struct";
        inline for (info.field_types, 0..) |F, i| {
            if (@sizeOf(F) != i + 2) return error.Bad;
        }
        return .{ .a = .{ .bytes = .{ 1, 2 } }, .b = .{ .bytes = .{ 3, 4, 40 } } };
    }
    pub fn start() u8 {
        const out = make(struct { a: Block(2), b: Block(3) }) catch return 1;
        return out.a.bytes[1] + out.b.bytes[2];
    }
}.start, 42 };

pub const case_1113 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            pub const Entry = struct {
                pub const Fail = Peer.Fail || error{Busy};
            };
            pub const Peer = struct {
                pub const Fail = error{Empty};
            };
            value: T,
        };
    }
    const Small = Box(u8);
    const Mode = enum { small, large };
    fn Pick(comptime mode: Mode) type {
        return switch (mode) {
            .small => Small,
            else => @compileError("unknown"),
        };
    }
    const Failure = error{Closed} || Pick(.small).Entry.Fail;
    fn run() Failure!void {
        return error.Empty;
    }
    pub fn start() u8 {
        run() catch |e| switch (e) {
            error.Empty => return 42,
            error.Busy, error.Closed => return 1,
        };
        return 0;
    }
}.start, 42 };

pub const case_1114 = .{ struct {
    pub fn start() u8 {
        var x: ?[]const u8 = null;
        put(&x);
        return 0;
    }
    fn put(p: *?[]const u8) void {
        var buf = [_]u8{ 1, 2 };
        set(p, &buf);
    }
    fn set(p: *?[]const u8, bytes: []const u8) void {
        p.* = bytes;
    }
}.start, 0 };

pub const case_1115 = .{ struct {
    const Kind = enum { none, other };
    const U = union(enum) { a: u8, b: u8 };
    const S = struct {
        k: Kind,
        u: U,
        fn get(s: *const S) U {
            return switch (s.k) {
                .none => s.u,
                else => .{ .b = 3 },
            };
        }
    };
    pub fn probe() u8 {
        const s: S = .{ .k = .none, .u = .{ .a = 42 } };
        return s.get().a;
    }
}.probe, 42 };

pub const case_1116 = .{ struct {
    const U = union(enum) { a: u8, b: u32 };
    const Other = union(enum) { a: u8, b: u32 };
    fn same(a: anytype, b: @TypeOf(a)) bool {
        return a.ptr == b.ptr and a.len == b.len;
    }
    pub fn start() u8 {
        var a: [2]U = undefined;
        const x: []U = &a;
        var b: [2]U = undefined;
        const y: []U = &b;
        return if (same(x, x) and !same(x, y) and !same(x, x[0..1])) 42 else 1;
    }
}.start, 42 };

pub const case_1117 = .{ struct {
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
        const item = Item.make(.small, false);
    };
    pub fn start() u8 {
        const it = Shelf.item;
        if (it.ready or it.kind != .special) return 0;
        return @intCast(@backingInt(it.size));
    }
}.start, 3 };

pub const case_1118 = .{ struct {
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
        var p: ?*const Make(u8) = null;
        var q: ?*const Make(u8) = null;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 1 };

pub const case_1119 = .{ struct {
    fn Level(comptime n: usize) type {
        return struct {
            x: [1 << n]u16 = @splat(1024),
            fn read(self: *@This()) u16 {
                return self.x[(1 << n) - 1];
            }
        };
    }
    pub fn start() u8 {
        var v: Level(2) = .{};
        return @intCast(v.read() / 32);
    }
}.start, 32 };

pub const case_1120 = .{ struct {
    const L = struct { bytes: [*]u8, len: u32 };
    fn k(v: anytype) u8 {
        return switch (@typeInfo(@TypeOf(v.*))) {
            .pointer => |p| if (p.size == .many) 40 else 1,
            .int => 2,
            else => 3,
        };
    }
    fn walk(v: anytype) u8 {
        var n: u8 = 0;
        inline for (@typeInfo(@TypeOf(v.*)).@"struct".field_names) |name| {
            const p = &@field(v.*, name);
            n += k(p);
        }
        return n;
    }
    pub fn start() u8 {
        var b = [_]u8{ 1, 2 };
        var l: L = .{ .bytes = &b, .len = 2 };
        return walk(&l);
    }
}.start, 42 };

pub const case_1121 = .{ struct {
    fn G(comptime T: type) type {
        return union(enum) { a: T, b };
    }
    fn plain(n: u16) G(u16) {
        return .{ .a = n };
    }
    fn optional(n: u8) ?G(u8) {
        return if (n == 0) null else .{ .a = n };
    }
    fn fallible(n: u8) error{Zero}!G(u8) {
        return if (n == 0) error.Zero else .{ .a = n };
    }
    pub fn start() u8 {
        var x = plain(500);
        const p: *G(u16) = &x;
        p.a += 100;
        const y: G(u8) = optional(4) orelse .b;
        const z: G(u8) = fallible(3) catch .b;
        const none: u8 = if (optional(0) == null) 1 else 0;
        const tag = G(u8).b;
        const failed: u8 = if (fallible(0)) |_| 0 else |_| 1;
        return @as(u8, @intCast(x.a / 100)) * 20 + y.a * 10 + z.a + none + failed + @intFromBool(tag == .b);
    }
}.start, 166 };

pub const case_1122 = .{ struct {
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
    pub fn start() u8 {
        const table = Table(type).make(.{ .{struct {
            pub const n = 7;
        }}, .{struct {
            pub const n = 13;
        }} });
        if (table.get(2) != null) return 1;
        return table.get(0).?.n - table.get(1).?.n;
    }
}.start, 6 };

pub const case_1123 = .{ struct {
    const Box = struct {
        const Tag = enum {
            small,
            large,
            fn get(tag: Tag, n: u8) Box {
                return .{ .tag = tag, .item = .make(tag, n) };
            }
        };
        const Row = struct { n: u8, tag: Tag = .small };
        const Item = union {
            row: Row,
            wide: u32,
            fn make(tag: Tag, n: u8) Item {
                return switch (tag) {
                    .small => .{ .row = .{ .n = n } },
                    .large => .{ .wide = n },
                };
            }
        };
        tag: Tag,
        item: Item,
    };
    pub fn start() u8 {
        const a = Box.Tag.get(.small, 17);
        const b = Box.Tag.get(.large, 25);
        if (a.item.row.tag != .small or b.tag != .large) return 0;
        return @intCast(a.item.row.n + b.item.wide);
    }
}.start, 42 };

pub const case_1124 = .{ struct {
    const Entry = struct { x: u32 };
    const Other = struct { x: u32 };
    const Fail = error{Busy};
    const Ops = struct { call: *const fn ([]const Entry) Fail!Entry };
    fn check(ops: Ops) u8 {
        const ptr = @typeInfo(@TypeOf(ops.call)).pointer;
        const f = @typeInfo(ptr.child).@"fn";
        if (f.param_types[0].? != []const Entry) return 1;
        if (f.param_types[0].? == []const Other) return 2;
        if (f.return_type.? != Fail!Entry) return 3;
        if (f.return_type.? == Fail!Other) return 4;
        return 42;
    }
    pub fn start() u8 {
        return check(undefined);
    }
}.start, 42 };

pub const case_1125 = .{ struct {
    const limit = 254;
    const Node = struct {
        const Index = enum(u8) { _ };
        const Link = enum(u8) { none = limit + 1, _ };
        fn at(i: Node.Index) *Node.Link {
            return &table.slots[@backingInt(i)];
        }
    };
    const Table = struct { slots: [3]Node.Link };
    var table: Table = .{ .slots = undefined };
    pub fn start() u8 {
        @atomicStore(Node.Link, Node.at(@fromBackingInt(2)), @fromBackingInt(42), .monotonic);
        @atomicStore(Node.Link, Node.at(@fromBackingInt(0)), .none, .monotonic);
        return @backingInt(@atomicLoad(Node.Link, Node.at(@fromBackingInt(2)), .monotonic));
    }
}.start, 42 };

pub const case_1126 = .{ struct {
    const State = struct { last: ?struct { n: u64, items: []const u8 }, after: u8 };
    fn read(bytes: [*]u8, len: usize) u8 {
        const rows: [*]State = @ptrCast(@alignCast(bytes));
        var n: u8 = 0;
        for (rows[0..len]) |*s| {
            if (s.last) |*lr| {
                n += @intCast(lr.n);
            } else {
                n += s.after;
            }
        }
        return n;
    }
    pub fn start() u8 {
        var data = [_]u64{ 0, 0, 0, 0, 17, 23, 1, 0, 1, 11 };
        return read(@ptrCast(&data), 2);
    }
}.start, 40 };

pub const case_1127 = .{ struct {
    const U = union(enum) { a: u8, b: u8 };
    const Result = union(enum) {
        a: u8,
        b: u8,
        fn init(u: U, n: u8) error{Bad}!Result {
            if (n == 8) return error.Bad;
            if (n != 0) return init(u, n - 1);
            return .{ .a = u.a };
        }
    };
    pub fn probe() u8 {
        const r = Result.init(.{ .a = 42 }, 3) catch return 0;
        return r.a;
    }
}.probe, 42 };

pub const case_1128 = .{ struct {
    const E = error{cd};
    const text = @errorName(E.cd);
    const ptr: [*:0]const u8 = text;
    pub fn main() u8 {
        if (@TypeOf(text) != *const [2:0]u8) return 1;
        if (@TypeOf(ptr) != [*:0]const u8) return 2;
        return ptr[0..text.len][1] + ptr[text.len];
    }
}.main, 100 };

pub const case_1129 = .{ struct {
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
    const R = error{ Lost, Oops }!E;
}.start, 31 };

pub const case_1130 = .{ struct {
    const Table = struct { values: [3][]const u8 = undefined };
    fn init() Table {
        var t: Table = .{};
        t.values[0] = "ab";
        t.values[2] = "(";
        return t;
    }
    const table = init();
    pub fn start() u8 {
        return table.values[2][0] + @as(u8, @intCast(table.values[0].len));
    }
}.start, 42 };

pub const case_1131 = .{ struct {
    fn hold(comptime T: type, v: T) T {
        return v;
    }
    fn read(items: []const u16) u16 {
        const V = @Vector(8, u16);
        const v: V = items[0..8].*;
        const result = hold(V, v);
        return result[7];
    }
    pub fn start() u16 {
        return read(&.{ 1, 2, 3, 4, 5, 6, 7, 513 });
    }
}.start, 513 };

pub const case_1132 = .{ struct {
    fn size(args: anytype) usize {
        return 1 + @as(usize, @intFromBool(args[0] > 0));
    }
    inline fn label(args: anytype) *const [size(args):0]u8 {
        comptime {
            var buf: [size(args):0]u8 = undefined;
            buf[0] = 'a';
            if (buf.len > 1) buf[1] = 'b';
            buf[buf.len] = 0;
            const final = buf;
            return &final;
        }
    }
    pub fn start() u8 {
        const E = @Enum(u8, .exhaustive, names: {
            var names: [2][]const u8 = undefined;
            for (&names, 0..) |*name, i| name.* = label(.{i});
            break :names &names;
        }, &.{ 9, 33 });
        return @backingInt(E.a) + @backingInt(E.ab);
    }
}.start, 42 };

pub const case_1133 = .{ struct {
    fn run(i: usize) u8 {
        var v = [_]@Vector(3, u8){ .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 7, 8, 9 }, .{ 10, 11, 12 } };
        @memmove(v[i..].ptr, v[0..2]);
        @memcpy(v[3..].ptr, v[2..3]);
        if (v[1][2] != 3 or v[3][0] != 4) return 3;
        @memset(v[0..2], v[3]);
        return v[0][0] * 10 + v[1][2];
    }
    pub fn main() u8 {
        return run(1);
    }
}.main, 46 };

pub const case_1134 = .{ struct {
    const E = enum { first, second };
    const Other = enum { first, second };
    fn Box(comptime V: type) type {
        return struct {
            item: V,
            fn get(self: @This()) ?V {
                return self.item;
            }
        };
    }
    fn same(a: anytype, b: anytype) bool {
        const T = @TypeOf(a, b);
        return @as(T, a) == @as(T, b);
    }
    fn check(box: anytype) bool {
        return same(E.second, box.get().?);
    }
    pub fn start() u8 {
        const box = Box(E){ .item = .second };
        return if (check(box)) 42 else 1;
    }
}.start, 42 };

pub const case_1135 = .{ struct {
    const R = struct { v: *const V };
    const V = struct { n: usize };
    fn make() R {
        return .{ .v = &V{ .n = 3 } };
    }
    fn relay() R {
        const r = make();
        return .{ .v = r.v };
    }
    pub fn start() usize {
        const p = relay().v;
        const copy = p.*;
        return copy.n + relay().v.*.n;
    }
}.start, 6 };

pub const case_1136 = .{ struct {
    fn cold(comptime T: type) T {
        @compileError("cold");
    }
    fn id(comptime T: type, x: T) T {
        return x;
    }
    pub fn start() u32 {
        return id(u8, 3) + id(u16, 530) - 500 + id(u8, 9);
    }
}.start, 42 };

pub const case_1137 = .{ struct {
    fn Result(comptime T: type) type {
        return anyerror!T;
    }
    noinline fn get(comptime T: type, k: u32) Result(T) {
        if (k > 9) return error.Mid;
        return 7;
    }
    pub fn start() u8 {
        const saved = get(u8, 10);
        return if (saved) |x| x else |e| if (e == error.Big) 42 else 3;
    }
}.start, 3 };

pub const case_1138 = .{ struct {
    fn leaf(comptime T: type, comptime x: T) u8 {
        _ = x;
        return @bitSizeOf(T);
    }
    fn pass(comptime T: type, comptime x: T) u8 {
        return leaf(T, x);
    }
    pub fn start() u8 {
        return pass(i1, undefined) + pass(i1, 0) + pass(i1, undefined);
    }
}.start, 3 };

pub const case_1139 = .{ struct {
    fn read(p: *u8, fail: bool) error{Bad}!u8 {
        p.* += 1;
        if (fail) return error.Bad;
        return 9;
    }
    fn run(p: *u8, fail: bool) error{Lost}!u8 {
        errdefer p.* += 10;
        const x = read(p, fail) catch {
            p.* *= 3;
            return error.Lost;
        };
        p.* += x;
        return x;
    }
    pub fn start() u8 {
        var p: u8 = 0;
        const a = run(&p, true) catch 4;
        if (a != 4 or p != 13) return 1;
        const b = run(&p, false) catch 5;
        return b + p;
    }
}.start, 32 };

pub const case_1140 = .{ struct {
    fn Box(comptime V: type) type {
        return struct {
            const Data = struct { keys: [*]const []const u8, values: [*]const V, len: u32 };
            fn size() u8 {
                return @sizeOf(Data);
            }
        };
    }
    pub fn start() u8 {
        const T = @Enum(u0, .exhaustive, &.{"ok"}, &.{0});
        return Box(T).size();
    }
}.start, 24 };

pub const case_1141 = .{ struct {
    fn read(n: u8) !u8 {
        if (n == 0) return error.Short;
        if (n == 1) return error.Empty;
        return n;
    }
    fn check(expected: anyerror, result: anytype) !void {
        if (result) |n| {
            if (n == 37) return error.Found;
            return error.BadByte;
        } else |err| {
            if (expected != err) return error.Wrong;
        }
    }
    pub fn start() u8 {
        const short = read(0);
        const bad = read(1);
        const good = read(37);
        check(error.Short, short) catch return 5;
        check(error.Empty, bad) catch return 1;
        check(error.Other, bad) catch |err| {
            if (err != error.Wrong) return 2;
            check(error.Empty, good) catch |e| return if (e == error.Found) 42 else 3;
        };
        return 4;
    }
}.start, 42 };

pub const case_1142 = .{ struct {
    fn narrow(x: error{ A, B, Z }!u32) error{ Z, B }!u32 {
        return @errorCast(x);
    }
    fn observe(x: anytype) u32 {
        if (x) |payload| return payload else |err| return if (err == error.B) 41 else 42;
    }
    pub fn start() u32 {
        return observe(comptime narrow(error.B));
    }
}.start, 41 };

pub const case_1143 = .{ struct {
    fn ends(comptime T: type, comptime sentinel: T, expected: [:sentinel]const T, actual: [:sentinel]const T) T {
        return expected[expected.len] + actual[actual.len];
    }
    pub fn start() u16 {
        return ends(u8, 0, "abc", "");
    }
}.start, 0 };

pub const case_1144 = .{ struct {
    inline fn read(comptime rows: anytype) u32 {
        comptime {
            if (rows.len != 2) return 0;
            return rows[0][0][1] + rows[1][1];
        }
    }
    const result: u32 = read(&[_]struct { []const u8, u32 }{ .{ "a!", 1 }, .{ "bar", 9 } });
    pub fn start() u32 {
        return result;
    }
}.start, 42 };

pub const case_1145 = .{ struct {
    const Mode = enum { a, b };
    fn Queue(T: type) type {
        return Inner(T, null);
    }
    fn Inner(T: type, comptime mode: ?Mode) type {
        return struct {
            count: u8,
            pub const Item = T;
            pub const kind = mode;
        };
    }
    fn use(q: *Queue([]const u8)) u8 {
        return q.count;
    }
    pub fn start() u8 {
        var q = Queue([]const u8){ .count = 42 };
        return use(&q);
    }
}.start, 42 };

pub const case_1146 = .{ struct {
    const rows: [3][2]u64 = .{ .{ 1, 2 }, .{ 3, 4 }, .{ 0xfedcba9876543210, 0x123456789abcdef } };
    var calls: u8 = 0;
    fn index(i: usize) usize {
        calls += 1;
        return i;
    }
    fn pair(m: *const [2]u64) bool {
        return m[0] == 0xfedcba9876543210 and m[1] == 0x123456789abcdef;
    }
    fn single(m: *const [1]u64) u64 {
        return m[0];
    }
    pub fn start() u8 {
        const m = &rows[index(1)];
        if (!pair(m)) return 1;
        if (single(&m[index(1)]) != 0x123456789abcdef) return 3;
        return calls;
    }
}.start, 1 };

pub const case_1147 = .{ struct {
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
}.conditionFalse, 6 };

pub const case_1148 = .{ struct {
    const A = union(enum) { n: i64, children: []const A };
    const B = union(enum) { n: i64, children: []const C };
    const C = union(enum) { flag: bool, children: []B };
    fn List(comptime T: type) type {
        return struct { items: []T };
    }
    fn check(comptime U: type, comptime Child: type, comptime read_only: bool) usize {
        inline for (@typeInfo(U).@"union".field_types, 0..) |T, i| {
            if (i == 1) {
                const ptr = @typeInfo(T).pointer;
                if (ptr.child != Child) return 1;
                if (ptr.attrs.@"const" != read_only) return 2;
                if (@sizeOf(List(ptr.child)) != 16) return 3;
                return @sizeOf(T);
            }
        }
        return 0;
    }
    pub fn start() usize {
        return check(A, A, true) + check(B, C, true) + check(C, B, false);
    }
}.start, 48 };

pub const case_1149 = .{ struct {
    fn view(comptime T: type, bytes: [*]u8, n: usize) []T {
        return @ptrCast(@alignCast(bytes[0 .. n * 8]));
    }
    pub fn start() i32 {
        var a: i32 = 5;
        var b: i32 = 37;
        var slots = [_]*i32{ &a, &b };
        const bytes: [*]align(8) u8 = @ptrCast(&slots);
        const out = view(*i32, bytes, 2);
        if (out.len != 2) return 1;
        out[1].* += out[0].*;
        return b;
    }
}.start, 42 };

pub const case_1150 = .{ struct {
    pub fn start() u8 {
        const T = opaque {
            const Self = @This();
            pub const n = 7;
            pub fn value() u8 {
                if (@typeInfo(@This()).@"opaque".decl_names.len != 2) return 0;
                return 31;
            }
        };
        const Alias = T;
        if (Alias.Self != T) return 1;
        if (T == opaque {}) return 2;
        if (@hasDecl(T, "Self")) return 3;
        if (@typeInfo(T).@"opaque".decl_names.len != 2) return 4;
        return Alias.value() + T.n;
    }
}.start, 38 };

pub const case_1151 = .{ struct {
    const Tag = enum { a, b };
    fn check(fail: bool) !void {
        if (fail) return error.Bad;
    }
    inline fn pick(comptime T: type, tag: Tag, fail: bool) !T {
        const a: u8, const b: u8 = switch (tag) {
            .a => blk: {
                try check(fail);
                break :blk .{ @as(u8, 10), 2 };
            },
            .b => .{ @as(u8, 20), 3 },
        };
        return a + b;
    }
    fn run(tag: Tag, fail: bool) u8 {
        return pick(u8, tag, fail) catch 7;
    }
    pub fn start() u8 {
        return run(.a, true) + run(.a, false) + run(.b, true);
    }
}.start, 42 };

pub const case_1152 = .{ struct {
    const Pool = struct {
        const Error = error{Full};
    };
    fn List(comptime T: type) type {
        return struct {
            const Self = @This();
            const Slice = []T;
            items: Slice,
            fn init(buf: Slice) Self {
                return .{ .items = buf };
            }
            fn tail(self: *Self, index: usize) Pool.Error![]T {
                if (index >= self.items.len) return error.Full;
                return self.items[index..];
            }
            fn put(self: *Self, index: usize, value: T) Pool.Error!void {
                const rest = try self.tail(index);
                rest[0] = value;
            }
        };
    }
    pub fn start() u8 {
        var a = [_]u8{ 3, 5, 7 };
        var b = [_]u32{ 11, 13 };
        var x = List(u8).init(&a);
        var y = List(u32).init(&b);
        x.put(2, 23) catch return 1;
        y.put(1, 70001) catch return 2;
        if (a[0] != 3 or a[1] != 5 or a[2] != 23) return 3;
        if (b[0] != 11 or b[1] != 70001) return 4;
        y.put(2, 42) catch return 0;
        return 5;
    }
}.start, 0 };

pub const case_1153 = .{ struct {
    const S = struct { comptime skip: u8 = 3, rows: ?[]const []u16 };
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
}.start, 1 };

pub const case_1154 = .{ struct {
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
        const a = comptime parse(71);
        if (a.n != 9 or a.text.len != 3) return 1;
        if (a.text[0] != 0 or a.text[1] != 255) return 2;
        return a.text[2];
    }
}.start, 71 };

pub const case_1155 = .{ struct {
    pub fn answer() u8 {
        comptime var i = -2;
        comptime var sum = 7;
        inline while (i < 5) : (i += 2) sum += i;
        return sum;
    }
}.answer, 11 };

pub const case_1156 = .{ struct {
    const State = struct { saved: []const u8 };
    const Sink = struct { ctx: *anyopaque };
    fn put(sink: Sink, bytes: []u8, data: []const u8) void {
        const state: *State = @ptrCast(@alignCast(sink.ctx));
        bytes[0] = data[0] + 1;
        state.saved.ptr = data.ptr;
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

pub const case_1157 = .{ struct {
    const Kind = enum { one, two };
    const Options = struct { a: Kind = .two, b: Kind, c: ?u8 = null };
    fn mask(comptime T: type) u8 {
        var result: u8 = 0;
        inline for (@typeInfo(T).@"struct".field_attrs) |attr| {
            result = result * 2 + @as(u8, @intFromBool(attr.default_value_ptr != null));
        }
        return result;
    }
    pub fn start() u8 {
        return comptime mask(Options);
    }
}.start, 5 };

pub const case_1158 = .{ struct {
    const n: u256 = 57896044618658097711785492504343956365778998422107188125197978074871104536618;
    pub fn start() u8 {
        if (@as(u8, @truncate(n)) != 42) return 1;
        if (n >> 255 != 1) return 2;
        return @truncate(n >> 138);
    }
}.start, 7 };

pub const case_1159 = .{ struct {
    const U = union(enum) { n: u8, other };
    fn read(u: *const U) u8 {
        ignore: {
            switch (u.*) {
                .n => |n| if (n == 5) {
                    break :ignore;
                },
                else => {},
            }
            return 1;
        }
        return 40;
    }
    pub fn start() u8 {
        var a = U{ .n = 5 };
        var b = U{ .n = 6 };
        var c: U = .other;
        return read(&a) + read(&b) + read(&c);
    }
}.start, 42 };

pub const case_1160 = .{ struct {
    const Tag = enum { a, b };
    const Other = enum { a, b };
    const Item = struct { tag: ?Tag = null };
    pub fn start() u8 {
        var item: Item = .{};
        set(&item);
        return get(&item);
    }
    fn get(item: *const Item) u8 {
        const tag = item.tag orelse return 7;
        return if (tag == .b) 42 else 0;
    }
    fn set(item: *Item) void {
        item.tag = null;
    }
}.start, 7 };

pub const case_1161 = .{ struct {
    const Row = extern struct { n: u32 };
    const Other = extern struct { n: u32 };
    fn read(addr: usize, tag: u8) u32 {
        var row: ?*Row = null;
        var i: usize = 0;
        while (i < 2) : (i += 1) {
            switch (tag) {
                1 => row = @as(?*Row, @ptrFromInt(addr)),
                else => {},
            }
        }
        const r = row orelse return 0;
        return r.n;
    }
    pub fn start() u32 {
        var item = Row{ .n = 42 };
        if (read(0, 1) != 0) return 1;
        if (read(@intFromPtr(&item), 0) != 0) return 2;
        return read(@intFromPtr(&item), 1);
    }
}.start, 42 };

pub const case_1162 = .{ struct {
    fn Row(comptime T: type) type {
        return @Struct(.auto, null, &.{"v"}, &.{T}, &@splat(.{}));
    }
    fn check() bool {
        var types = [_]type{ u8, i8 };
        for (0..2) |i| {
            const T = Row(u8);
            types[i] = T;
        }
        return types[0] == Row(u8) and types[1] != Row(i8);
    }
    pub fn start() u8 {
        return if (comptime check()) 42 else 0;
    }
}.start, 42 };

pub const case_1163 = .{ struct {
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
        var p: ?*Make(u8) = &a;
        var q: ?*Make(u8) = &b;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 1 };

pub const case_1164 = .{ struct {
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
        if (!same(sum, 6) or !same(diff, 340282366920938463463374607431768211449)) return 1;
        if ((comptime add(T, 340282366830794420780478295609259497590, 90144042682896311822508713872)) != 6) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u128, 340282366830794420780478295609259497590, 90144042682896311822508713865, 90144042682896311822508713872);
    }
}.start, 42 };

pub const case_1165 = .{ struct {
    const Item = struct { name: []const u8 };
    const Node = struct { next: ?*Node };
    fn clear(node: *Node) void {
        node.next = null;
    }
    fn reuse(p: *Item) void {
        clear(@ptrCast(p));
    }
    fn Pool(comptime T: type) type {
        return struct {
            const Ptr = *align(8) T;
            fn put(bytes: *align(8) [16]u8) u8 {
                const p: Ptr = @ptrCast(bytes);
                p.* = .{ .name = "*" };
                const result = p.name[0];
                reuse(p);
                return result;
            }
        };
    }
    pub fn start() u8 {
        var bytes: [16]u8 align(8) = undefined;
        const result = Pool(Item).put(&bytes);
        return if (bytes[0] == 0) result else 1;
    }
}.start, 42 };

pub const case_1166 = .{ struct {
    fn sum(comptime x: ?u8) u8 {
        var n: u8 = 0;
        inline for (0..2) |_| {
            n += 1;
            const short = x orelse continue;
            n += short;
        }
        return n;
    }
    pub fn start() u8 {
        return sum(null) + sum(19);
    }
}.start, 42 };

pub const case_1167 = .{ struct {
    const Handle = struct { userdata: ?*anyopaque, table: *const u8 };
    const State = enum(u32) { unset, set };
    const Other = enum(u32) { unset, set };
    fn notify(io: Handle, n: *usize, state: *State) void {
        if (io.userdata != null) return;
        n.* += io.table.*;
        state.* = .set;
    }
    fn invoke(comptime f: anytype, args: anytype) u8 {
        @call(.auto, f, args);
        return 1;
    }
    inline fn run(comptime f: anytype, args: anytype, bytes: []u8) u8 {
        const Args = @TypeOf(args);
        const Packet = struct {
            args: Args,
            count: u32,
            fn entry(raw: usize) callconv(.c) u8 {
                const self = @as(*@This(), @ptrFromInt(raw));
                return invoke(f, self.args);
            }
        };
        if (@offsetOf(Packet, "count") != 32 or @sizeOf(Packet) != 40) return 0;
        const p: *Packet = @ptrCast(@alignCast(&bytes[0]));
        p.* = .{ .args = args, .count = 2 };
        return Packet.entry(@intFromPtr(p));
    }
    const inc: u8 = 7;
    fn execute(io: Handle, out: *State) usize {
        var n: usize = 35;
        var bytes: [40]u8 align(8) = undefined;
        if (run(notify, .{ io, &n, out }, &bytes) != 1) return 0;
        return n;
    }
    pub fn start() usize {
        var state: State = .unset;
        const n = execute(.{ .userdata = null, .table = &inc }, &state);
        return if (state == .set) n else 0;
    }
}.start, 42 };

pub const case_1168 = .{ struct {
    const E = error{Failed};
    fn apply(ctx: anytype, comptime Err: type, comptime cb: fn (@TypeOf(ctx)) Err!void) Err!void {
        return cb(ctx);
    }
    fn increment(n: *usize) E!void {
        n.* += 1;
    }
    pub fn start() u8 {
        var n: usize = 16;
        apply(&n, E, increment) catch return 0;
        return @intCast(n);
    }
}.start, 17 };

pub const case_1169 = .{ struct {
    fn Words(comptime T: type, comptime n: usize) type {
        return extern struct {
            const Self = @This();
            items: [n]T,
            pub const filled: Self = .{ .items = @splat(0) };
        };
    }
    fn read(comptime W: type) u8 {
        var w = W.filled;
        _ = &w;
        return w.items.len;
    }
    pub fn start() u8 {
        return read(Words(u128, 0));
    }
}.start, 0 };

pub const case_1170 = .{ struct {
    var saved: usize = 0;
    const Pool = extern struct {
        next: ?*Pool,
        comptime {
            if (@sizeOf(Pool) != 8) @compileError("bad size");
        }
        fn addr(p: *Pool) usize {
            return @intFromPtr(p);
        }
    };
    const Thread = struct { first: ?*Pool, _: void align(8) = {} };
    fn get(t: *Thread) usize {
        return t.first.?.addr();
    }
    fn next(p: *Pool) ?*Pool {
        return p.next;
    }
    pub fn start() u8 {
        var data = Pool{ .next = null };
        var address: usize = @intFromPtr(&data);
        const t: *Thread = @ptrFromInt(@intFromPtr(&address));
        if (get(t) != @intFromPtr(&data)) return 1;
        if (next(t.first.?) != null) return 2;
        return 42;
    }
}.start, 42 };

pub const case_1171 = .{ struct {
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
        return switch (N.Make(T)) {
            N.Other(u8) => 3,
            N.Make(u16) => 2,
            N.Make(u8) => 1,
            else => 4,
        };
    }
    pub fn start() u8 {
        const x: u8 = switch (N.Make(u8)) {
            N.Other(u8) => 3,
            N.Make(u16) => 2,
            N.Make(u8) => 1,
            else => 4,
        };
        return x * 125 + pick(u8) * 25 + pick(u16) * 5 + pick(i8);
    }
}.start, 164 };

pub const case_1172 = .{ struct {
    const Row = struct { n: u32 };
    const Cursor = struct { cur: ?Row };
    fn get(c: *Cursor) ?Row {
        return c.cur;
    }
    pub fn start() u32 {
        var c: Cursor = .{ .cur = null };
        if (get(&c) != null) return 1;
        c.cur = .{ .n = 42 };
        const x = get(&c).?;
        c.cur.?.n = 1;
        return x.n;
    }
}.start, 42 };

pub const case_1173 = .{ struct {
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
        return remap(bytes, 1, 0);
    }
}.start, 0 };

pub const case_1174 = .{ struct {
    const R = struct {
        tiny: u8,
        large: u64,
        pub const zebra = @compileError("unused");
        const private = 42;
        pub fn alpha() void {
            @compileError("unused");
        }
    };
    pub fn start() u8 {
        const info = @typeInfo(R).@"struct";
        const d = info.decl_names;
        if (d.len != 2 or info.field_names.len != 2) return 0;
        if (info.field_types[0] != u8 or info.field_types[1] != u64) return 1;
        return d[0][0];
    }
}.start, 122 };

pub const case_1175 = .{ struct {
    fn first(comptime T: type, stop: bool) error{Absent}!u8 {
        var n: u8 = 0;
        while (true) {
            n += 1;
            if (stop) break;
            if (@hasField(T, "value")) {
                n += 10;
            } else {
                return error.Absent;
            }
            break;
        }
        return n;
    }
    pub fn start() u8 {
        const T = struct { other: u8 };
        const n = first(T, true) catch return 2;
        _ = first(T, false) catch return n + 41;
        return 3;
    }
}.start, 42 };

pub const case_1176 = .{ struct {
    const Row = struct { data: []const u8, opt: ?struct { n: u64, cols: []u8 } };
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
}.start, 74 };

pub const case_1177 = .{ struct {
    const Types = struct {
        fn Shift(comptime T: type) type {
            return T;
        }
    };
    const S = struct {
        const ShiftInt = Types.Shift(u6);
        fn run(n: ShiftInt) u8 {
            const shift: ShiftInt = n;
            return shift;
        }
    };
    fn read(n: usize) u8 {
        var i: usize = 0;
        while (i < n) : (i += 1) {}
        return S.run(42);
    }
    pub fn start() u8 {
        return comptime read(998);
    }
}.start, 42 };

pub const case_1178 = .{ struct {
    const Point = struct { x: u32 };
    fn Box(comptime T: type, comptime N: usize) type {
        return struct { items: [N]T = undefined, x: u32 };
    }
    fn draw(point: ?*Box(Point, 3)) void {
        const Helper = struct { ptr: ?*Box(Point, 3) };
        const h = Helper{ .ptr = point };
        if (h.ptr) |p| p.x += 2;
    }
    pub fn start() u32 {
        var p = Box(Point, 3){ .x = 40 };
        draw(null);
        draw(&p);
        return p.x;
    }
}.start, 42 };

pub const case_1179 = .{ struct {
    fn ends(comptime T: type, comptime sentinel: T, expected: [:sentinel]const T, actual: [:sentinel]const T) T {
        return expected[expected.len] + actual[actual.len];
    }
    pub fn start() u16 {
        return ends(u16, 999, &.{ 1, 2 }, &[_:999]u16{});
    }
}.start, 1998 };

pub const case_1180 = .{ struct {
    fn Shape(comptime w: usize, comptime h: usize) type {
        return struct {
            const width = w;
            const pos = .{ .x = w, .y = h };
        };
    }
    fn fill(comptime T: type, comptime N: usize, out: *[N * T.width]u8) void {
        const point = T.pos;
        out[out.len - 1] = 10 * point.x + point.y;
    }
    const A = Shape(4, 2);
    pub fn start() u8 {
        var b: [12]u8 = undefined;
        fill(A, 3, &b);
        return b[11];
    }
}.start, 42 };

pub const case_1181 = .{ struct {
    inline fn fromBits(comptime T: type, comptime bits: comptime_int) T {
        const U = @Int(.unsigned, @bitSizeOf(T));
        if (@TypeOf(bits) != comptime_int) unreachable;
        return @bitCast(@as(U, bits));
    }
    fn bump(n: *u8) f32 {
        n.* += 1;
        return 2;
    }
    fn probe(i: i32, x: f32) u8 {
        const nan = fromBits(f32, 0xffc00001);
        const neg = fromBits(f128, 0xffff000000000000_0000000000000000);
        var count: u8 = 40;
        if (bump(&count) <= nan) comptime unreachable;
        if (!(nan != bump(&count))) comptime unreachable;
        if (neg >= i) comptime unreachable;
        if (!(i > neg)) comptime unreachable;
        if (x == fromBits(f32, 0x7f800000)) return count;
        return 0;
    }
    pub fn start() u8 {
        const finite = comptime probe(1, 2);
        return finite + probe(-1, fromBits(f32, 0x7f800000));
    }
}.start, 42 };

pub const case_1182 = .{ struct {
    const Index = enum(u32) { first = 0, last = 14 };
    fn take(n: u8) ?u8 {
        return if (n == 0) null else n;
    }
    fn get(n: u8) error{Bad}!Index {
        if (n == 3) return error.Bad;
        return .first;
    }
    inline fn inner(key: u8, n: u8) error{Bad}!u32 {
        const item = switch (key) {
            0 => null,
            4 => blk: {
                if (take(n)) |_| {
                    const value = try get(n);
                    break :blk value;
                } else {
                    break :blk null;
                }
            },
            1, 2 => blk: {
                if (take(n)) |_| {
                    if (take(n / 4)) |_| {
                        if (n == 4) {
                            return 6;
                        } else {
                            return 1;
                        }
                    } else {
                        const value = try get(n);
                        _ = try get(n + 1);
                        break :blk value;
                    }
                } else {
                    break :blk null;
                }
            },
            else => return 7,
        };
        return @backingInt(item orelse Index.last);
    }
    fn read(key: u8, n: u8) error{Bad}!u32 {
        return inner(key, n);
    }
    pub fn start() u32 {
        const a = read(0, 1) catch return 1;
        const b = read(1, 0) catch return 2;
        const c = read(2, 1) catch return 3;
        const d = read(3, 3) catch return 4;
        return a + b + c + d;
    }
}.start, 35 };

pub const case_1183 = .{ struct {
    const Mode = enum { low, high };
    const Row = struct { T: type, n: u8 };
    fn pick(comptime T: type, comptime opts: struct { x: ?T = null }) Row {
        const ptr: ?*const anyopaque = if (opts.x) |v| @ptrCast(@alignCast(&v)) else null;
        return .{ .T = T, .n = if (ptr != null) 21 else 0 };
    }
    const Config = struct { items: []const Row, T: type };
    const config: Config = .{ .T = u8, .items = &.{ pick(Mode, .{ .x = .high }), pick([]const []const u8, .{ .x = &.{} }), pick([]const []const u8, .{}) } };
    fn read(comptime c: Config) u8 {
        if (c.items[0].T != Mode or c.items[2].n != 0) return 1;
        return c.items[0].n + c.items[1].n;
    }
    pub fn start() u8 {
        return read(config);
    }
}.start, 42 };

pub const case_1184 = .{ struct {
    const Pair = struct { a: u8, b: u8 };
    const State = struct { pair: Pair };
    fn update(p: *State, key: u8) void {
        var i: u8 = 0;
        while (i < 2) : (i += 1) {
            inline for (@typeInfo(Pair).@"struct".field_names) |name| {
                if (name[0] == key) @field(p.pair, name) = i + 6;
            }
        }
    }
    fn run(key: u8) u8 {
        var state = State{ .pair = .{ .a = 3, .b = 5 } };
        update(&state, key);
        return state.pair.a * 10 + state.pair.b;
    }
    pub fn probe() u8 {
        if (run('x') != 35) return 0;
        return run('b');
    }
}.probe, 37 };

pub const case_1185 = .{ struct {
    fn choose(comptime T: type, x: anytype) type {
        _ = x;
        return T;
    }
    fn bad() void {
        var n: u32 = 1;
        _ = &n;
        _ = choose(u8, n);
    }
    pub fn start() u8 {
        if (false) bad();
        return 7;
    }
}.start, 7 };

pub const case_1186 = .{ struct {
    fn attempt(p: *u8, fail: bool) error{Busy}!void {
        p.* += 2;
        if (fail) return error.Busy;
    }
    fn wait(p: *u8, fail: bool) void {
        defer p.* *= 3;
        return attempt(p, fail) catch unreachable;
    }
    fn run(fail: bool) u8 {
        var n: u8 = 5;
        wait(&n, fail);
        return n;
    }
    pub fn start() u8 {
        return run(false);
    }
}.start, 21 };

pub const case_1187 = .{ struct {
    const Item = struct { n: u32 };
    fn get(comptime T: type, n: u32) !T {
        if (n == 0) return null;
        if (n == 1) return error.Bad;
        return Item{ .n = n };
    }
    fn read(n: u32) u32 {
        const maybe = get(?Item, n) catch return 2;
        const item = maybe orelse return 4;
        return item.n;
    }
    pub fn start() u32 {
        return read(36) + read(0) + read(1);
    }
}.start, 42 };

pub const case_1188 = .{ struct {
    fn pass(a: ?[]align(16) u32) !?[]align(16) const u32 {
        return a;
    }
    fn read(a: ?[]align(16) u32) usize {
        const q = pass(a) catch return 1;
        if (q == null) return 2;
        const v = q.?;
        if (@TypeOf(v.ptr) != [*]align(16) const u32) return 3;
        return @intFromPtr(v.ptr) + v.len;
    }
    fn run(n: usize) usize {
        const p: [*]align(16) u32 = @ptrFromInt(16);
        return read(p[0..n]);
    }
    pub fn start() usize {
        return read(null) + run(0) + run(5);
    }
}.start, 39 };

pub const case_1189 = .{ struct {
    const R = struct { items: []u32, mark: usize };
    pub fn start() usize {
        var x = [_]u32{ 3, 7 };
        var y = [_]u32{11};
        var a = R{ .items = &x, .mark = 13 };
        var b = R{ .items = &y, .mark = 17 };
        swap(R, &a, &b);
        return b.mark;
    }
    fn swap(comptime T: type, a: *T, b: *T) void {
        var copy = a.*;
        const bytes: []u8 = @ptrCast(&copy);
        b.mark = bytes.len;
    }
}.start, 24 };

pub const case_1190 = .{ struct {
    const Child = struct { n: *usize };
    const First = struct { first: Child, pad: usize };
    const Last = struct { pad: usize, last: Child };
    var saved: usize = 0;
    fn publish(c: *Child) void {
        const p: *First = @fieldParentPtr("first", c);
        saved = @intFromPtr(p.first.n);
    }
    fn inc(c: *Child) void {
        c.n.* += 1;
    }
    fn invoke(cb: *const fn (*Child) void, c: *Child) void {
        cb(c);
    }
    pub fn start() usize {
        var other: First = .{ .first = .{ .n = &saved }, .pad = 0 };
        invoke(&publish, &other.first);
        var n: usize = 41;
        var b: Last = .{ .last = .{ .n = &n }, .pad = 0 };
        invoke(&inc, &b.last);
        return n;
    }
}.start, 42 };

pub const case_1191 = .{ struct {
    fn use(comptime T: type, comptime x: T, comptime y: T) void {
        _ = struct {
            const a: T = y;
            comptime {
                _ = x + a;
            }
        };
    }
    comptime {
        use(@Vector(2, u8), .{ 170, 170 }, .{ 1, 2 });
    }
    pub fn start() u8 {
        return 7;
    }
}.start, 7 };

pub const case_1192 = .{ struct {
    const E = error{ X, Longer };
    fn give() anyerror {
        return error.Longer;
    }
    fn view(e: anyerror) [:0]const u8 {
        return @errorName(e);
    }
    fn initial(e: error{ Longer, X }) u8 {
        return @errorName(e)[0];
    }
    pub fn start() u8 {
        const a = view(give());
        if (a.len != 6 or a[5] != 'r' or a[a.len] != 0) return 1;
        if (initial(error.X) != 'X' or initial(error.Longer) != 'L') return 2;
        const b = @errorName(error.X);
        if (b.len != 1 or b[1] != 0) return 3;
        return 42;
    }
}.start, 42 };

pub const case_1193 = .{ struct {
    const S = blk: {
        break :blk @Struct(.auto, null, &.{"x"}, &.{u8}, &.{.{}});
    };
    fn read(p: *const S) u8 {
        return p.x;
    }
    pub fn start() u8 {
        const s: S = .{ .x = 42 };
        return read(&s);
    }
}.start, 42 };

pub const case_1194 = .{ struct {
    const Cell = struct { n: u32 };
    const Holder = struct { ptr: *Cell };
    pub fn start() u32 {
        var h: Holder = undefined;
        return run(&h);
    }
    fn run(h: *Holder) u32 {
        var cell: Cell = .{ .n = 9 };
        h.ptr = &cell;
        h.ptr.n += 33;
        return cell.n;
    }
}.start, 42 };

pub const case_1195 = .{ struct {
    const V = @Vector(2, u8);
    fn sum(a: V, b: V) V {
        return a + b;
    }
    fn apply(x: anytype, comptime E: type, comptime op: fn (@TypeOf(x), @TypeOf(x)) if (E == void) @TypeOf(x) else E!@TypeOf(x)) if (E == void) @TypeOf(x) else E!@TypeOf(x) {
        return op(x, x);
    }
    pub fn start() u8 {
        return apply(V{ 7, 13 }, void, sum)[1];
    }
}.start, 26 };

pub const case_1196 = .{ struct {
    fn run(f: anytype) u16 {
        const Result = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
        const C = struct {
            fn invoke(out: *anyopaque) void {
                const ptr: *Result = @ptrCast(@alignCast(out));
                ptr.* = f();
            }
        };
        var word: u16 = 65535;
        C.invoke(&word);
        return word;
    }
    fn ok() !void {}
    fn fail() !void {
        return error.Busy;
    }
    pub fn start() u8 {
        if (run(ok) != 0) return 1;
        const code = run(fail);
        return if (code != 0 and code != 65535) 42 else 2;
    }
}.start, 42 };

pub const case_1197 = .{ struct {
    fn check(n: u8) error{First}!void {
        if (n == 1) return error.First;
    }
    fn read(result: anytype) u8 {
        if (result) |p| {
            return p.*;
        } else |err| {
            if (err == error.First) return 5;
            if (err == error.Second) return 7;
            return 0;
        }
    }
    fn invoke(f: *const fn (*u8, u8) anyerror!*u8) u8 {
        var x: u8 = 30;
        if (read(f(&x, 1)) != 5) return 1;
        if (read(f(&x, 2)) != 7) return 2;
        return read(f(&x, 0));
    }
    pub fn run() u8 {
        return invoke(get);
    }
    fn get(x: *u8, n: u8) error{ First, Second }!*u8 {
        try check(n);
        if (n == 2) return error.Second;
        return x;
    }
}.run, 30 };

pub const case_1198 = .{ struct {
    const Count = enum(usize) {
        answer = 42,
        _,
        fn number(c: Count) usize {
            return @backingInt(c);
        }
    };
    const Leaf = struct { n: usize };
    const Data = struct { count: Count };
    const Wrap = struct { ptr: *Data, child: Leaf };
    var saved: usize = 0;
    fn use(w: *Data) void {
        saved = w.count.number();
    }
    fn read(child: *Leaf) void {
        const w: *Wrap = @alignCast(@fieldParentPtr("child", child));
        const ptr = w.ptr;
        use(ptr);
    }
    pub fn start() usize {
        var other: Data = .{ .count = .answer };
        var w: Wrap = .{ .ptr = &other, .child = .{ .n = 7 } };
        read(&w.child);
        return saved;
    }
}.start, 42 };

pub const case_1199 = .{ struct {
    fn f() callconv(.c) u8 {
        unreachable;
    }
    pub fn probe() usize {
        const S = struct {
            fn empty() !void {}
        };
        const R = @typeInfo(@TypeOf(S.empty)).@"fn".return_type.?;
        if (@typeInfo(@typeInfo(R).error_union.error_set).error_set.error_names.?.len != 0) return 1;
        if (@alignOf(@TypeOf(f)) != 1) return 2;
        const info = @typeInfo(@TypeOf(f)).@"fn";
        if (info.return_type == u8) return 8;
        return 16;
    }
}.probe, 8 };
