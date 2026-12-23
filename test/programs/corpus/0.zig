pub const case_0 = .{ struct {
    const S = struct { a: ?u0, b: ?void, c: ?noreturn };
    fn check(live: bool) u8 {
        var s = S{ .a = null, .b = {}, .c = null };
        if (live) s.a = 0;
        if (s.b != {} or s.c != null) unreachable;
        s.b = null;
        if (s.a == null) return 3;
        if (s.a.? != 0 or s.b != null) unreachable;
        return 7;
    }
    pub fn start() u8 {
        if (@sizeOf(S) != 2) unreachable;
        const a = comptime check(true);
        const b = comptime check(false);
        if (a != 7 or b != 3) unreachable;
        return check(true) * 10 + check(false);
    }
}.start, 73 };

pub const case_1 = .{ struct {
    fn probe(bytes: []const u8) u8 {
        const V = @Vector(8, u8);
        const mask = @as(V, bytes[0..8].*) == @as(V, @splat('x'));
        const lanes = V{ 0, 1, 2, 3, 4, 5, 7, 6 };
        const missing: V = @splat(255);
        return @reduce(.Min, @select(u8, mask, lanes, missing));
    }
    pub fn main() u8 {
        return probe(".......x");
    }
}.main, 6 };

pub const case_2 = .{ struct {
    var global: u8 = 30;
    fn bump(p: anytype) void {
        var result: error{Missing}!*u8 = error.Missing;
        result = p;
        const q = result catch return;
        q.* += 1;
    }
    pub fn start() u8 {
        var local: u8 = 10;
        bump(&local);
        bump(&global);
        return local + global;
    }
}.start, 42 };

pub const case_3 = .{ struct {
    noinline fn relay(n: u8) !void {
        try run(n);
    }
    noinline fn run(n: u8) !void {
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

pub const case_4 = .{ struct {
    fn view(rows: [][]const u8) [][]const u8 {
        return rows[1..];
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
}.main, 100 };

pub const case_5 = .{ struct {
    fn check(comptime V: type, comptime x: V, y: V, comptime W: type, comptime a: W, b: W) u8 {
        if (@reduce(.Min, x) != -3 or @reduce(.Min, y) != -3) return 1;
        if (@reduce(.Add, x) != -0xfffffffffffffffe or @reduce(.Add, y) != -0xfffffffffffffffe) return 2;
        const high = 0x100000000000000000000000000000001;
        if (@reduce(.Max, a) != high or @reduce(.Max, b) != high) return 3;
        if (@reduce(.Mul, a) != 6 or @reduce(.Mul, b) != 6) return 4;
        return 42;
    }
    fn run(comptime V: type, comptime x: V, comptime W: type, comptime a: W) u8 {
        return check(V, x, x, W, a, a);
    }
    pub fn main() u8 {
        return run(@Vector(3, i65), .{ -3, 0xffffffffffffffff, 6 }, @Vector(3, u129), .{ 2, 0x100000000000000000000000000000001, 3 });
    }
}.main, 42 };

pub const case_6 = .{ struct {
    fn Choice(comptime n: comptime_int) type {
        return union {
            data: Data,
            other: struct { x: u32 },
            const Data = struct { bytes: [n]u8 };
        };
    }
    const Item = union(enum) { a: Choice(2), b: Choice(4) };
    const Box = struct { prefix: u64, item: Item };
    fn write(box: *Box) u8 {
        switch (box.item) {
            inline else => |*p| {
                const d = &p.data;
                const P = @TypeOf(p.*);
                d.bytes[1] = 38;
                return @sizeOf(P.Data);
            },
        }
    }
    pub fn start() u8 {
        var box: Box = .{ .prefix = 0, .item = .{ .b = .{ .data = .{ .bytes = .{ 0, 0, 0, 0 } } } } };
        const size = write(&box);
        return size + box.item.b.data.bytes[1];
    }
}.start, 42 };

pub const case_7 = .{ struct {
    const Cell = struct {
        value: u32,
        fn join(a: Cell, b: Cell) Cell {
            return .{ .value = a.value * 10 + b.value };
        }
    };
    fn Batch(comptime n: u8) type {
        return struct {
            items: [n]Cell,
            const Self = @This();
            fn mapBinary(a: Self, b: Self, comptime op: fn (Cell, Cell) Cell) Self {
                var result: Self = undefined;
                inline for (0..n) |i| result.items[i] = op(a.items[i], b.items[i]);
                return result;
            }
            fn join(a: Self, b: Self) Self {
                return mapBinary(a, b, Cell.join);
            }
        };
    }
    pub fn start() u32 {
        const a = Batch(2){ .items = .{ .{ .value = 1 }, .{ .value = 4 } } };
        const b = Batch(2){ .items = .{ .{ .value = 3 }, .{ .value = 5 } } };
        const result = a.join(b);
        return result.items[1].value - result.items[0].value;
    }
}.start, 32 };

pub const case_8 = .{ struct {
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
        const observed = U.replace(&u, 29);
        if (u != .state) return 2;
        return observed + u.state.n + saved.old;
    }
}.start, 65 };

pub const case_9 = .{ struct {
    fn pick(bytes: []u8, first: usize) []u8 {
        var i = first;
        const selected = while (true) {
            const n = if (false) 0 else out: {
                const pos = i;
                if (pos < bytes.len) {
                    break bytes[pos..];
                }
                break :out pos;
            };
            i = n - 3;
        };
        return selected;
    }
    pub fn start() u8 {
        var data = [_]u8{ 9, 12, 31, 5 };
        const a = pick(&data, 5);
        a[1] = 11;
        return if (a.len == 2) a[0] + data[3] else 0;
    }
}.start, 42 };

pub const case_10 = .{ struct {
    const Edge = struct { a: u8, b: u8 };
    fn run(x: u8, y: u8) u8 {
        const e: Edge = if (x < y) .{ .a = x, .b = 10 } else if (x > y) .{ .a = y, .b = 20 } else {
            return 5;
        };
        return e.a + e.b;
    }
    pub fn start() u8 {
        return run(3, 7) + run(9, 4) + run(6, 6);
    }
}.start, 42 };

pub const case_11 = .{ struct {
    const Mode = enum { low, high };
    const initial = 5;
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
}.start, 64 };

pub const case_12 = .{ struct {
    const R = struct { value: ?i130 = null };
    fn read(p: *const R) u8 {
        const r = p.*;
        if (r.value) |v| return @intCast(v >> 128);
        return 41;
    }
    pub fn start() u8 {
        var r: R = undefined;
        const bytes: *[@sizeOf(R)]u8 = @ptrCast(&r);
        @memset(bytes, 0);
        const a = read(&r);
        bytes[16] = 1;
        bytes[@sizeOf(i130)] = 1;
        return a + read(&r);
    }
}.start, 42 };

pub const case_13 = .{ struct {
    pub fn main() usize {
        const S = struct { u32, u16, u8 };
        var data: S = .{ 7, 2, 9 };
        var n: usize = 0;
        inline for (&data, 0..) |*x, i| {
            n = n * 10 + x.*;
            x.* = i;
        }
        inline for (&data) |x| n = n * 10 + x;
        return n;
    }
}.main, 729012 };

pub const case_14 = .{ struct {
    const View = struct { bytes: []const u8 };
    fn fill(text: []const u8, out: []u8) !View {
        if (text.len > out.len) return error.Full;
        @memcpy(out[0..text.len], text);
        return .{ .bytes = out[0..text.len] };
    }
    fn make(comptime text: []const u8) [2]u8 {
        comptime var buf: [4]u8 = undefined;
        const view = comptime fill(text, &buf) catch unreachable;
        return view.bytes[0..view.bytes.len].*;
    }
    const input = "ab";
    pub fn start() u8 {
        const result = comptime make(input);
        return result[1] - result[0];
    }
}.start, 1 };

pub const case_15 = .{ struct {
    const E = enum(i20) { a = -524288, b = 17 };
    fn check(x: i20) u8 {
        const v: E = @fromBackingInt(x);
        return if (@backingInt(v) == x) 42 else 1;
    }
    pub fn start() u8 {
        return check(-524288);
    }
}.start, 42 };

pub const case_16 = .{ struct {
    var events: u8 = 0;
    fn close(fd: u8) void {
        events = 4 * events + fd;
    }
    fn work(early: bool, left: bool) u8 {
        var fd: u8 = 1;
        defer close(fd);
        fd += 1;
        if (early) return fd;
        defer fd += 1;
        defer close(fd);
        return if (left) fd else fd + 1;
    }
    pub fn start() u8 {
        const result = work(true, false);
        return events * 4 + result;
    }
}.start, 10 };

pub const case_17 = .{ struct {
    const Kind = enum { a, b };
    const Caller = struct { n: u8 };
    const Err = error{Bad};
    fn get(comptime k: Kind) fn (*Caller, u32) Err!void {
        return struct {
            fn f(c: *Caller, n: u32) Err!void {
                if (k == .b) c.n += @intCast(n);
            }
        }.f;
    }
    fn apply(comptime Sig: type, cb: *const Sig) u8 {
        var c: Caller = .{ .n = 40 };
        cb(&c, 2) catch return 1;
        return c.n;
    }
    pub fn start() u8 {
        if (apply(fn (*Caller, u32) Err!void, get(.a)) != 40) return 3;
        return apply(fn (*Caller, u32) Err!void, get(.b));
    }
}.start, 42 };

pub const case_18 = .{ struct {
    fn sum() u32 {
        var total: u32 = 0;
        for (0..10003) |day| {
            if (day & 1 != 0) total +%= 3;
            if (day & 2 == 0) total +%= 7;
        }
        return total;
    }
    pub fn start() u32 {
        @setEvalBranchQuota(10004);
        return comptime sum();
    }
}.start, 50017 };

pub const case_19 = .{ struct {
    const E = error{ A, B } || error{ B, C };
    fn run(ok: bool) E!void {
        if (!ok) return E.C;
    }
    pub fn start() u8 {
        if (run(true)) {} else |_| @panic("failed");
        if (run(true)) {} else |e| switch (e) {
            error.A, error.B, error.C => @panic("failed"),
        }
        if (run(false)) {
            @panic("succeeded");
        } else |e| switch (e) {
            E.A, E.B => @panic("wrong error"),
            E.C => {},
        }
        return 42;
    }
}.start, 42 };

pub const case_20 = .{ struct {
    const Item = struct { name: []const u8 };
    fn items() []*Item {
        return @as([*]*Item, undefined)[3..3];
    }
    pub fn start() u8 {
        var result: u8 = 7;
        for (items()) |item| result += item.name[0];
        return result;
    }
}.start, 7 };

pub const case_21 = .{ struct {
    const Row = struct { a: [2]u32 };
    fn change(out: anytype) void {
        if (@TypeOf(out.*) != [2]u32) unreachable;
        out[1] = 35;
    }
    fn first(a: *[2]u32) void {
        a[0] = 9;
    }
    fn fill(row: *Row) void {
        change(&@field(row, "a"));
        first(&@field(row, "a"));
    }
    pub fn start() u8 {
        var row = Row{ .a = .{ 7, 13 } };
        fill(&row);
        return @intCast(row.a[0] + row.a[1]);
    }
}.start, 44 };

pub const case_22 = .{ struct {
    fn score(x: anytype) u8 {
        return @bitSizeOf(@TypeOf(x));
    }
    pub fn start() u8 {
        const A = struct {
            var bit = false;
            fn put(x: anytype) void {
                bit = x;
            }
        };
        const B = struct {
            var bit: bool = true;
            fn put(x: anytype) void {
                bit = x;
            }
        };
        const a = &A.put;
        const b = &B.put;
        a(true);
        b(false);
        const f = &score;
        if (A.bit and !B.bit) return f(@as(u8, 10)) + f(@as(u4, 6));
        return 0;
    }
}.start, 12 };

pub const case_23 = .{ struct {
    fn check() u8 {
        var x: f32 = 0;
        const nan: f32 = @bitCast(@as(u32, 0x7fc00001));
        _ = @atomicRmw(f32, &x, .Min, nan, .seq_cst);
        const old = @atomicRmw(f32, &x, .Max, -0.0, .seq_cst);
        if (@as(u32, @bitCast(old)) != 0) return 1;
        if (@as(u32, @bitCast(x)) != 0x80000000) return 2;
        return 42;
    }
    pub fn start() u8 {
        return comptime check();
    }
}.start, 42 };

pub const case_24 = .{ struct {
    const Status = packed struct(u8) { low: u4, high: u4 };
    const State = struct {
        n: u8,
        fn bump(s: *State, by: u8) void {
            s.n += by;
        }
        fn load(s: *State) Status {
            return @bitCast(s.n);
        }
    };
    fn probe(key: u8) u8 {
        var s = State{ .n = 17 };
        const prior = s.load();
        const value = switch (key) {
            0 => unreachable,
            1 => a: {
                const delta = prior.high;
                s.bump(delta);
                break :a s.load();
            },
            2 => b: {
                s.bump(5);
                break :b prior;
            },
            else => unreachable,
        };
        return s.n + value.low;
    }
    pub fn start() u8 {
        if (probe(1) != 20 or probe(2) != 23) return 1;
        return 42;
    }
}.start, 42 };

pub const case_25 = .{ struct {
    const Item = struct { _: void align(32) = {}, link: *usize };
    const Pool = struct { items: [3]Item, tail: usize };
    fn get(p: *Pool, i: usize) *Item {
        if (p.items.len != 3) unreachable;
        return &p.items[i];
    }
    pub fn start() usize {
        var data: [128]u8 align(32) = undefined;
        const p: *Pool = @ptrFromInt(@intFromPtr(&data));
        return @intFromPtr(get(p, 1)) - @intFromPtr(&data);
    }
}.start, 32 };

pub const case_26 = .{ struct {
    const S = struct { n: ?i32 };
    var state: S = undefined;
    pub fn start() u8 {
        state.n = null;
        if (state.n) |_| return 1;
        state.n = 0;
        if (state.n) |n| {
            state.n = -1234;
            if (n != 0) return 2;
            if (state.n) |m| {
                state.n = null;
                if (m == -1234 and state.n == null) return 42;
            }
        }
        return 3;
    }
}.start, 42 };

pub const case_27 = .{ struct {
    const Root = union(enum) { a, b: u8 };
    pub fn start() usize {
        return switch (@typeInfo(Root)) {
            .@"union" => |u| u.field_names.len,
            else => 0,
        };
    }
}.start, 2 };

pub const case_28 = .{ struct {
    fn asc(a: anytype, b: anytype) bool {
        return a < b;
    }
    fn desc(a: anytype, b: anytype) bool {
        return a > b;
    }
    fn Tree(comptime Key: type, comptime less: anytype) type {
        return struct {
            root: ?*Node = null,
            state: State = .{},
            const State = struct { count: usize = 0 };
            pub const Item = struct { key: Key };
            pub const Node = struct { key: Key, parent: ?*Node, children: [2]?*Node };
            pub fn before(a: Key, b: Key) bool {
                return less(a, b);
            }
        };
    }
    const A = Tree(u64, asc);
    const N = A.Node;
    const B = Tree(u64, desc);
    const C = Tree(u64, asc);
    const D = Tree(i64, asc);
    pub fn start() u8 {
        if (A != C or A == B or A == D) return 1;
        if (N != C.Node or N == B.Node or N == D.Node) return 2;
        if (A.Item != B.Item or A.Item == D.Item) return 3;
        const tree = A{};
        if (@sizeOf(A) != 16 or @sizeOf([3]N) != 96) return 5;
        var nodes: [3]N = undefined;
        nodes[1].key = 3;
        if (!A.before(nodes[1].key, 7) or B.before(nodes[1].key, 7)) return 4;
        return @intCast(tree.state.count);
    }
}.start, 0 };

pub const case_29 = .{ struct {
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
        return comptime find(R{ .x = .{ 3, 4, 5 } }, R{ .x = .{ 3, 4, 5 } });
    }
}.start, 17 };

pub const case_30 = .{ struct {
    const Piece = union(enum) { raw: []const u8, decoded: []const u8 };
    const Item = struct { part: ?Piece = null };
    fn make(input: []const u8) Item {
        var it: Item = .{};
        if (input.len != 0) it.part = .{ .decoded = input };
        return it;
    }
    fn last(text: []const u8) u8 {
        return text[text.len - 1];
    }
    pub fn start() u8 {
        const item = make("abc");
        return last(item.part.?.decoded);
    }
}.start, 99 };

pub const case_31 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            var pair: [2]u8 = .{ 3, 31 };
            fn put(x: u8) void {
                pair = [2]u8{ x, 7 };
            }
        };
        const old = S.pair;
        S.put(11);
        return old[1] + S.pair[0];
    }
}.start, 42 };

pub const case_32 = .{ struct {
    const Color = union(enum) { none, index: u8, other: struct { value: *const Style }, name: []const u8 };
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

pub const case_33 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            value: T,
            const Flags = packed struct { code: u9, used: u1 };
            fn measure(_: @This()) usize {
                return @sizeOf(Flags) * 100 + @bitSizeOf(Flags);
            }
        };
    }
    pub fn start() usize {
        const table: Table(u32) = .{ .value = 7 };
        return table.measure();
    }
}.start, 210 };

pub const case_34 = .{ struct {
    const Types = struct {
        pub const Row = extern struct { pad: usize, n: usize };
    };
    const Info = extern struct { rows: [*]const Types.Row, count: usize };
    fn read(info: *const Info) usize {
        var total: usize = 0;
        for (info.rows[0..info.count]) |row| total += row.n;
        return total;
    }
    pub fn start() usize {
        var words = [4]usize{ 3, 13, 5, 29 };
        var header = [2]usize{ @intFromPtr(&words), 2 };
        const info: *const Info = @ptrFromInt(@intFromPtr(&header));
        return read(info);
    }
}.start, 42 };

pub const case_35 = .{ struct {
    const Kind = enum { low, high };
    const Choice = union(enum) { other: Kind, kind: Kind, T: type };
    const Row = struct { choice: Choice };
    fn make(comptime choice: Choice) Row {
        return Row{ .choice = choice };
    }
    const Table = struct {
        const rows = .{ .x = make(.{ .kind = .high }) };
    };
    fn read(comptime T: type, comptime name: []const u8) u8 {
        comptime {
            const row: Row = @field(T.rows, name);
            switch (row.choice) {
                .other => |v| switch (v) {
                    .low => return 1,
                    else => return 2,
                },
                else => return 42,
            }
        }
    }
    pub fn start() u8 {
        return comptime read(Table, "x");
    }
}.start, 42 };

pub const case_36 = .{ struct {
    const base = 11;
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
}.start, 20 };

pub const case_37 = .{ struct {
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
        return if (probe(@Vector(2, u256){ 0x8000000000000000000000000000000080000000000000000000000000000005, 0x23456789765432105555555555555555123456789abcdef00000000000000005 })) 42 else 0;
    }
}.start, 42 };

pub const case_38 = .{ struct {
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
        items[1].submission.node.next = 42;
        return items[1].submission.node.next + items[1].submission.op.action;
    }
}.start, 53 };

pub const case_39 = .{ struct {
    fn size(comptime T: type) u8 {
        return @sizeOf(T);
    }
    pub fn start() u8 {
        const U = struct {
            fn H(comptime T: type) type {
                return struct { x: T };
            }
            f0: H(*@This()),
            f1: H(**@This()),
        };
        return size(U);
    }
}.start, 16 };

pub const case_40 = .{ struct {
    fn ignore(comptime T: type, _: T) u8 {
        return 1;
    }
    pub fn start() u8 {
        return ignore(f128, 1.0) + ignore(f128, undefined);
    }
}.start, 2 };

pub const case_41 = .{ struct {
    fn read(comptime T: type, rows: []const T) u8 {
        return rows[rows.len - 1][1];
    }
    pub fn start() u8 {
        const a = [2][3]u8{ .{ 1, 2, 3 }, .{ 4, 42, 6 } };
        return read([3]u8, &a);
    }
}.start, 42 };

pub const case_42 = .{ struct {
    const State = enum { running, completed, detached };
    var calls: u8 = 0;
    fn stop() noreturn {
        unreachable;
    }
    fn swap(state: State) State {
        calls += 1;
        return state;
    }
    fn run(state: State) u8 {
        defer switch (swap(state)) {
            .running => {},
            .completed => unreachable,
            .detached => stop(),
        };
        return calls;
    }
    pub fn start() u8 {
        if (run(.running) != 0) return 9;
        return calls;
    }
}.start, 1 };

pub const case_43 = .{ struct {
    const R = struct {
        tiny: u8,
        large: u64,
        pub fn alpha() void {
            @compileError("unused");
        }
        const private = 42;
        pub const zebra = @compileError("unused");
    };
    pub fn start() u8 {
        const info = @typeInfo(R).@"struct";
        const d = info.decl_names;
        if (d.len != 2 or info.field_names.len != 2) return 0;
        if (info.field_types[0] != u8 or info.field_types[1] != u64) return 1;
        return d[0][0];
    }
}.start, 97 };

pub const case_44 = .{ struct {
    const Handle = struct { ptr: ?*anyopaque };
    const Result = struct { bytes: []const u8, count: u8 };
    fn init(h: Handle, bytes: []const u8) !Result {
        if (h.ptr != null) return error.Busy;
        return .{ .bytes = view(bytes), .count = bytes[0] };
    }
    fn wrap(h: Handle, end: usize) error{Busy}!Result {
        var buf = [_]u8{ 7, 19, 31 };
        const bytes = buf[1..end];
        if (init(h, bytes)) |r| return r else |err| return err;
    }
    pub fn start() u8 {
        const r = wrap(.{ .ptr = null }, 3) catch return 1;
        return r.bytes[0] + r.count;
    }
    fn view(bytes: []const u8) []const u8 {
        _ = bytes;
        return "A";
    }
}.start, 84 };

pub const case_45 = .{ struct {
    fn bits(comptime T: type, a: []const T) u8 {
        var result: u8 = 0;
        for (a) |b| result = result * 2 + @as(u8, @intFromBool(b));
        return result;
    }
    fn Mask(comptime T: type) type {
        return @Vector(@typeInfo(T).vector.len, bool);
    }
    inline fn cmp(comptime T: type, a: T, b: T) Mask(T) {
        return a < b;
    }
    pub fn main() u8 {
        const nan: f32 = @bitCast(@as(u32, 0x7fc00000));
        const mask = comptime cmp(@Vector(4, f32), .{ -2, -0.0, 1, nan }, .{ 1, 0.0, -2, 0 });
        const result = [4]bool{ mask[0], mask[1], mask[2], mask[3] };
        return bits(bool, &result);
    }
}.main, 8 };

pub const case_46 = .{ struct {
    const R = struct { text: []const u8 };
    pub fn start() u8 {
        var rows = [_]R{.{ .text = "aa" }};
        const before = rows ++ rows;
        rows[0].text = "abcd";
        return @intCast(before[1].text.len + 10 * rows[0].text.len);
    }
}.start, 42 };

pub const case_47 = .{ struct {
    const Kind = enum(u8) {
        int,
        opt = 42,
        fn classify(comptime T: type, comptime opt_in: bool) Kind {
            const k: Kind = switch (@typeInfo(T)) {
                .int => .int,
                .optional => |o| return classify(o.child, true),
                else => @compileError("bad"),
            };
            return if (opt_in) .opt else k;
        }
    };
    pub fn start() u8 {
        return @backingInt(comptime Kind.classify(?usize, false));
    }
}.start, 42 };

pub const case_48 = .{ struct {
    const Row = struct { n: u8, p: *u8 };
    fn change(copy: [1]Row, original: *Row) u8 {
        original.n = 99;
        copy[0].p.* += 2;
        return copy[0].n;
    }
    pub fn start() u8 {
        var x: u8 = 10;
        var rows = [1]Row{.{ .n = 30, .p = &x }};
        const n = change(rows, &rows[0]);
        return if (rows[0].n == 99) n + x else 0;
    }
}.start, 42 };

pub const case_49 = .{ struct {
    const State = struct { n: u8 };
    const Context = struct { ptr: *anyopaque, state: *State, buf: []u8 };
    const Options = struct { n: u8 };
    var saved: usize = 0;
    inline fn call(ctx: anytype, opt: Options) error{Bad}!void {
        return run(ctx, opt);
    }
    pub fn start() u8 {
        var state = State{ .n = 0 };
        var buf = [_]u8{40};
        call(Context{ .ptr = &state, .buf = &buf, .state = &state }, .{ .n = 2 }) catch return 0;
        return state.n;
    }
    fn run(ctx: Context, opt: Options) error{Bad}!void {
        if (opt.n == 0) return error.Bad;
        saved = @intFromPtr(ctx.buf.ptr);
        ctx.state.n = ctx.buf[0] + opt.n;
    }
}.start, 42 };

pub const case_50 = .{ struct {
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
        first.value += 1;
        return last.value;
    }
    pub fn start() u8 {
        return choose(&a, &b, true) + choose(&a, &b, false);
    }
}.start, 17 };

pub const case_51 = .{ struct {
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
}.propagate_error, 3 };

pub const case_52 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            var buf: [3]u8 = undefined;
        };
        S.buf[@sizeOf(u16)..][0] = 43;
        return S.buf[2];
    }
}.start, 43 };

pub const case_53 = .{ struct {
    const lib = @This();
    pub fn Value(comptime T: type) type {
        return extern struct {
            const Self = @This();
            raw: T,
            pub fn init(value: T) Self {
                return .{ .raw = value };
            }
        };
    }
    const Item = struct {
        const Status = packed struct(u32) { lo: u8, hi: u24 };
        status: lib.Value(Status),
        fn write(bytes: []u8) void {
            const p: *Item = @ptrCast(@alignCast(bytes));
            p.* = .{ .status = .init(.{ .lo = 39, .hi = 7 }) };
        }
    };
    pub fn start() u32 {
        var bytes: [4]u8 align(4) = .{ 1, 2, 3, 4 };
        Item.write(&bytes);
        return bytes[0] + bytes[1] * 3;
    }
}.start, 60 };

pub const case_54 = .{ struct {
    const Row = struct { n: u32 };
    const Box = struct { row: ?Row = null };
    const one: Box = .{ .row = .{ .n = 41 } };
    const two: Box = .{};
    fn read(b: Box) u32 {
        if (b.row) |r| return r.n;
        return 1;
    }
    pub fn start() u32 {
        return read(one) + read(two);
    }
}.start, 42 };

pub const case_55 = .{ struct {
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

pub const case_56 = .{ struct {
    const Outer = struct {
        const Options = struct {
            const Delta = struct { count: u64 };
        };
        const Entry = struct { opt: ?union(enum) { off, delta: Options.Delta }, n: u8 };
    };
    fn read(p: *const Outer.Entry) u8 {
        return p.n;
    }
    pub fn start() u8 {
        var bytes: [32]u8 align(8) = @splat(0);
        bytes[24] = 42;
        return read(@ptrCast(&bytes));
    }
}.start, 42 };

pub const case_57 = .{ struct {
    const Row = struct { name: []const u8 = "a" };
    fn sum(comptime x: ?[]const u8) u8 {
        var row: Row = .{};
        var n: u8 = 0;
        inline for (0..2) |_| {
            row.name = x orelse continue;
            n += 1;
        }
        return n + @as(u8, @intCast(row.name.len));
    }
    pub fn start() u8 {
        return sum(null) + sum("123456789012345678901234567890123456789");
    }
}.start, 42 };

pub const case_58 = .{ struct {
    fn Methods(comptime Owner: type, comptime Elem: type) type {
        const Word = [2]Elem;
        return packed struct(u0) {
            pub fn size() usize {
                return @sizeOf(Owner) + @sizeOf(Word);
            }
        };
    }
    fn Pair(comptime T: type) type {
        return extern struct { methods: Methods(@This(), T) = .{}, x: T, y: T };
    }
    const P = Pair(u8);
    const A = enum {
        one,
        pub fn fromByteUnits(n: usize) A {
            if (n != 1) unreachable;
            return .one;
        }
    };
    fn add(comptime a: A) u8 {
        return if (a == .one) 43 else 0;
    }
    fn loop(comptime S: type) u8 {
        switch (@typeInfo(S)) {
            .@"struct" => |info| {
                inline for (info.field_types, info.field_attrs) |T, attr| {
                    switch (@typeInfo(T)) {
                        .@"struct" => return add(.fromByteUnits(attr.@"align" orelse @alignOf(T))),
                        else => {},
                    }
                }
            },
            else => {},
        }
        return 0;
    }
    pub fn start() u8 {
        return loop(P);
    }
}.start, 43 };

pub const case_59 = .{ struct {
    fn Identity(comptime T: type) type {
        return T;
    }
    fn tail(xs: anytype, n: usize) ?Identity(Identity(@TypeOf(xs))) {
        if (n > xs.len) return null;
        return @ptrCast(@alignCast(xs[n..]));
    }
    pub fn start() u8 {
        var a = [_]u8{ 13, 211, 9 };
        const xs: []u8 = &a;
        if (tail(xs, 4) != null) return 1;
        const t = tail(xs, 1) orelse return 2;
        if (t.len != 2) return 3;
        return t[0];
    }
}.start, 211 };

pub const case_60 = .{ struct {
    fn none(comptime T: type) T {
        return null;
    }
    pub fn start() u32 {
        if (none(?*u8) != null or none([*c]u16) != null) return 0;
        return 42;
    }
}.start, 42 };

pub const case_61 = .{ struct {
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
        pub const Kind = enum { blank, end, word };
    };
}.start, 100 };

pub const case_62 = .{ struct {
    fn probe(x: @Vector(4, u32), n: u5) u8 {
        const a = x << @splat(n);
        const b = x >> @splat(1 +% n);
        if (a[0] != 0x80000000 or a[1] != 0 or a[2] != 0x80000000 or a[3] != 0) return 1;
        if (b[0] != 1 or b[1] != 8 or b[2] != 37 or b[3] != 42) return 2;
        return @intCast(b[3]);
    }
    pub fn main() u8 {
        return probe(.{ 1, 8, 37, 42 }, 31);
    }
}.main, 42 };

pub const case_63 = .{ struct {
    fn sum(limit: u8) u8 {
        var total: u8 = 0;
        var i: u8 = 0;
        while (i < limit) : (i += 1) {
            skip: {
                if (i == 1) break :skip;
                total += 10;
            }
            total += 1;
        }
        return total;
    }
    pub fn start() u8 {
        return sum(3);
    }
}.start, 23 };

pub const case_64 = .{ struct {
    fn split(x: i64) u8 {
        const pair: [2]u32 = @bitCast(x);
        return @intCast(pair[0] + (pair[1] >> 28));
    }
    pub fn start() u8 {
        return split(-0x2000000000000000 + 28);
    }
}.start, 42 };

pub const case_65 = .{ struct {
    const Out = struct { data: []u8, control: []u8 };
    const Header = extern struct { scratch: ?*anyopaque, control: ?*anyopaque, len: usize };
    fn replace(out: *Out, bytes: []u8, use: bool) void {
        var tmp = [_]u8{ 3, 4 };
        var h = Header{ .scratch = tmp[0..].ptr, .control = out.control.ptr, .len = 2 };
        if (!use) h.control = null;
        inspect(&h);
        out.* = .{ .data = bytes[1..], .control = if (h.control) |ptr| @as([*]u8, @ptrCast(ptr))[0..h.len] else out.control };
    }
    pub fn start() u8 {
        var a = [_]u8{ 6, 7, 8, 9 };
        var b = [_]u8{ 10, 11, 12, 13, 14 };
        var out = Out{ .data = &a, .control = &b };
        replace(&out, &a, false);
        if (out.data.len != 3 or out.data[0] != 7 or out.control.len != 5 or out.control[4] != 14) return 0;
        replace(&out, &a, true);
        if (out.control.len != 2) return 0;
        return out.control[1];
    }
    fn inspect(h: *Header) void {
        _ = h;
    }
}.start, 11 };

pub const case_66 = .{ struct {
    const State = struct { n: u8 };
    const Options = struct { state: ?*State = null };
    fn update(options: Options) void {
        if (options.state) |state| state.n += 2;
    }
    pub fn start() u8 {
        var state = State{ .n = 40 };
        update(.{});
        update(.{ .state = &state });
        return state.n;
    }
}.start, 42 };

pub const case_67 = .{ struct {
    const Loc = struct { n: u32 };
    const Work = struct {
        list: ?[]const union(enum) {
            a: Loc,
            b: struct { m: u32 },
        } = null,
        n: u32 = 0,
    };
    fn walk(value: anytype) u32 {
        const T = @TypeOf(value.*);
        switch (@typeInfo(T)) {
            .@"struct" => |info| {
                var n: u32 = 0;
                inline for (info.field_names, info.field_types) |name, F| {
                    if (F == []const u8) n += 100;
                    n += walk(&@field(value.*, name));
                }
                return n;
            },
            .@"union" => switch (value.*) {
                inline else => |*p| return walk(p),
            },
            .optional => {
                if (value.*) |*p| return walk(p);
                return 0;
            },
            .pointer => {
                var n: u32 = 0;
                for (value.*) |*p| n += walk(p);
                return n;
            },
            .int => return value.*,
            else => return 0,
        }
    }
    pub fn start() u8 {
        var w: Work = .{ .n = 2 };
        if (walk(&w) != 2) return 1;
        w.list = &.{ .{ .a = .{ .n = 10 } }, .{ .b = .{ .m = 30 } } };
        return @intCast(walk(&w));
    }
}.start, 42 };

pub const case_68 = .{ struct {
    fn second(comptime items: anytype) @TypeOf(items[1]) {
        return items[1];
    }
    pub fn start() u8 {
        return second("ab");
    }
}.start, 98 };

pub const case_69 = .{ struct {
    const Box = struct { data: []const []const u8 };
    fn set(b: *Box, data: []const []const u8) void {
        b.data = data;
    }
    pub fn start() u8 {
        var b = Box{ .data = &.{"!"} };
        apply(&b, &.{ "", "*" });
        return b.data[1][0];
    }
    fn apply(b: *Box, x: []const []const u8) void {
        set(b, x);
    }
}.start, 42 };

pub const case_70 = .{ struct {
    var events: u8 = 0;
    fn close(fd: u8) void {
        events = 4 * events + fd;
    }
    fn work(early: bool, left: bool) u8 {
        var fd: u8 = 1;
        defer close(fd);
        fd += 1;
        if (early) return fd;
        defer fd += 1;
        defer close(fd);
        return if (left) fd else fd + 1;
    }
    pub fn start() u8 {
        const result = work(false, false);
        return events * 4 + result;
    }
}.start, 47 };

pub const case_71 = .{ struct {
    fn table(rows: []?[*:0]const u8) error{Full}![]?[*:0]const u8 {
        return rows;
    }
    pub fn start() u8 {
        var rows = [_]?[*:0]const u8{"*"};
        const view = table(&rows) catch return 1;
        const item: ?[*:0]const u8 = view[0];
        return item.?[0];
    }
}.start, 42 };

pub const case_72 = .{ struct {
    const Item = extern struct { value: u32 };
    const Box = struct {
        const Choice = union(enum) { item: *Item, list: [*]u32 };
        fn choose(a: ?*Item, b: ?[*]u32) error{Missing}!u32 {
            const choice: Choice = if (a) |x| .{ .item = x } else if (b) |y| .{ .list = y } else return error.Missing;
            return switch (choice) {
                .item => |p| p.value,
                .list => |p| p[1],
            };
        }
    };
    pub fn start() u32 {
        var item = Item{ .value = 17 };
        var items = [_]u32{ 9, 25 };
        const first = Box.choose(&item, &items) catch return 0;
        const second = Box.choose(null, &items) catch return 0;
        _ = Box.choose(null, null) catch return first + second;
        return 0;
    }
}.start, 42 };

pub const case_73 = .{ struct {
    const E = enum(u16) { a = 513, b = 9 };
    const Other = enum(u16) { a = 513, b = 9 };
    fn same(comptime T: type, a: []const T, b: []const T) bool {
        return a[1] == b[0] and a[0] != b[0];
    }
    pub fn start() u8 {
        const items = [_]E{ .a, .b };
        return @intFromBool(same(E, &items, &.{.b}));
    }
}.start, 1 };

pub const case_74 = .{ struct {
    const Kind = enum(u8) { a = 4, b = 17 };
    fn View(comptime T: type) type {
        return struct { kind: Kind, items: []const T };
    }
    fn parse(comptime T: type, data: []const T) View(T) {
        return .{ .kind = .b, .items = data };
    }
    pub fn start() usize {
        const v = parse(u8, "abc");
        return @as(usize, @backingInt(v.kind)) + v.items.len;
    }
}.start, 20 };

pub const case_75 = .{ struct {
    fn pick(xs: anytype) u8 {
        const p = xs[0];
        if (!@typeInfo(@TypeOf(p)).pointer.attrs.@"const") p[1] = 40;
        const bytes: []const u8 = p;
        return bytes[1];
    }
    pub fn start() u8 {
        var a = [_]u8{ 0, 1 };
        const b = [_]u8{ 0, 2 };
        if (pick(.{&a}) != 40) return 99;
        return a[1] + pick(.{&b});
    }
}.start, 42 };

pub const case_76 = .{ struct {
    fn run(name: []const u8, note: ?[]const u8) u8 {
        var slots: [3]?struct { name: []const u8, note: ?[]const u8 } = @splat(null);
        slots[1] = .{ .name = name, .note = note };
        var n: u8 = 0;
        for (slots) |item| {
            if (item) |it| {
                n += it.name[0];
                if (it.note) |x| n += x[0];
            }
        }
        return n;
    }
    pub fn start() u8 {
        return run("\x10", "\x02") + run("\x18", null);
    }
}.start, 42 };

pub const case_77 = .{ struct {
    const V = union(enum) { n: u8, other: u16 };
    const U = union(enum) {
        n: u8,
        other: u16,
        fn init(x: u8) U {
            return .{ .n = x };
        }
    };
    pub fn start() u8 {
        const x: U = .init(42);
        return x.n;
    }
}.start, 42 };

pub const case_78 = .{ struct {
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
        return run(2);
    }
}.answer, 17 };

pub const case_79 = .{ struct {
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
        var p: ?*Make(u8) = &a;
        var q: ?*Make(i8) = &b;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_80 = .{ struct {
    fn get(i: usize) [2]u64 {
        return data[i];
    }
    pub fn main() u8 {
        const x = get(1);
        if (x[0] != 0xffffffffffffffff or x[1] != 0x8102030405060708) return 0;
        return @intCast(get(0)[1] * 10 + get(2)[0]);
    }
    const data: [3][2]u64 = .{ [2]u64{ 1, 2 }, .{ 0xffffffffffffffff, 0x8102030405060708 }, .{ 4, 10 } };
}.main, 24 };

pub const case_81 = .{ struct {
    pub fn start() u16 {
        return @as(u9, 3) << 8;
    }
}.start, 256 };

pub const case_82 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            fn base(rows: []T) [*]T {
                return rows.ptr;
            }
            fn set(rows: []T, key: T) void {
                base(rows)[1] = key;
            }
        };
    }
    fn put(xs: [][]const u8) void {
        Table([]const u8).set(xs, "hello");
    }
    pub fn start() usize {
        var xs = [2][]const u8{ "a", "b" };
        put(&xs);
        return xs[1].len;
    }
}.start, 5 };

pub const case_83 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            n: u8,
            fn read() anyerror!u8 {
                return 31;
            }
            var value: @This() = undefined;
        };
        S.value = .{ .n = S.read() catch 0 };
        return S.value.n;
    }
}.start, 31 };

pub const case_84 = .{ struct {
    const R = struct { inner: struct { n: u8 }, m: u8 };
    var calls: u8 = 0;
    fn mark() void {
        calls += 1;
    }
    fn fill(buf: []u8) u8 {
        buf[0] = 37;
        return buf[0] + @as(u8, @intCast(buf.len));
    }
    fn pick(start: u8) error{Bad}!R {
        var i = start;
        while (true) {
            defer mark();
            var word: u64 = undefined;
            const m = fill(@ptrCast(&word));
            if (i == 0) {
                i += 1;
                continue;
            }
            if (i == 2) return error.Bad;
            return .{ .inner = .{ .n = calls }, .m = m };
        }
    }
    pub fn probe() u8 {
        const r = pick(0) catch return 0;
        _ = pick(2) catch return r.inner.n * 10 + r.m + calls;
        return 1;
    }
}.probe, 58 };

pub const case_85 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const Foo = struct { field: ?*const i32 };
            const glob: i32 = 999;
            fn optionalPtr() *const i32 {
                return &glob;
            }
            fn entry() u8 {
                const x = Foo{ .field = optionalPtr() };
                return @intFromBool(x.field.?.* == 999);
            }
        };
        if (comptime S.entry() != 1) unreachable;
        return S.entry();
    }
}.start, 1 };

pub const case_86 = .{ struct {
    fn scoped(comptime scope: @EnumLiteral()) type {
        return struct {
            fn value() u8 {
                return weight(scope);
            }
        };
    }
    fn weight(comptime scope: @EnumLiteral()) u8 {
        if (scope == .red) return 4;
        if (scope == .tan) return 2;
        return 7;
    }
    const default = scoped(other);
    const value = default.value;
    pub fn start() u8 {
        return scoped(.red).value() * 10 + value();
    }
    const other = .red;
}.start, 44 };

pub const case_87 = .{ struct {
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
    fn get(x: *u8, n: u8) !*u8 {
        try check(n);
        if (n == 2) return error.Second;
        return x;
    }
}.run, 30 };

pub const case_88 = .{ struct {
    fn write(comptime clear: bool, dest: *?anyerror) void {
        if (clear) dest.* = null else dest.* = error.Bad;
    }
    fn check(p: *const ?anyerror) bool {
        return p.* != null;
    }
    fn forward(out: *?anyerror) void {
        write(false, out);
    }
    pub fn start() u8 {
        var last: ?anyerror = null;
        forward(&last);
        if (!check(&last) or last.? != error.Bad) return 1;
        write(true, &last);
        return if (last == null) 37 else 2;
    }
}.start, 37 };

pub const case_89 = .{ struct {
    const Self = @This();
    items: [3]Node.Storage,
    marker: u8,
    var state: Self = .{ .items = undefined, .marker = 40 };
    pub fn start() u8 {
        const width = 2;
        return state.marker + width;
    }
    const Other = struct {
        const width = 5;
        comptime {
            @compileError("inactive");
        }
    };
    const Node = struct {
        const width = 120;
        const Storage = extern struct {
            a: u32,
            b: u32,
            name: [width]u8 align(@alignOf(usize)),
            comptime {
                if (@sizeOf(Storage) % 4 != 0) @compileError("stride");
            }
        };
    };
}.start, 42 };

pub const case_90 = .{ struct {
    const marker: usize = 0x580;
    fn pattern() comptime_int {
        return 0x35;
    }
    const mask: usize = pattern() << @ctz(marker);
    const offset = @ctz(marker);
    const leading = @clz(offset);
    const ones = @popCount(@as(i9, -4));
    pub fn start() usize {
        if (ones != 7) return 1;
        return mask + leading;
    }
}.start, 6788 };

pub const case_91 = .{ struct {
    fn run(count: u32) u32 {
        var left = count;
        var total: u32 = 0;
        while (true) {
            total += left + 1;
            if (left != 0) {
                left -= 1;
            } else {
                left = undefined;
                total += 1;
            }
            if (total == 11) break;
        }
        return total;
    }
    pub fn start() u32 {
        return run(3);
    }
}.start, 11 };

pub const case_92 = .{ struct {
    fn make(comptime n: u8) [3]u8 {
        return .{ n, n + 1, n + 2 };
    }
    const bytes: [3]u8 = make(51);
    pub fn start() u8 {
        var buf: [4]u8 = undefined;
        buf[0..3].* = bytes;
        return buf[2];
    }
}.start, 53 };

pub const case_93 = .{ struct {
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
        if (!same(sum, 0) or !same(diff, 730750818665451459101842416358141509827966271487)) return 1;
        if ((comptime add(T, 730750818665451459101842416358141509827966271487, 1)) != 0) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u159, 730750818665451459101842416358141509827966271487, 0, 1);
    }
}.start, 42 };

pub const case_94 = .{ struct {
    fn Cell(comptime T: type) type {
        return extern struct {
            pad: u32,
            raw: T,
            fn load(self: *const @This(), comptime acquire: bool) T {
                if (!acquire) return 0;
                return @atomicLoad(T, &self.raw, .acquire);
            }
        };
    }
    fn store(p: *u32, x: u32) void {
        p.* = x;
    }
    fn read(p: *const u32, timeout: ?u64) u32 {
        if (timeout) |n| return if (n == 0x100000001) p.* else 2;
        return 11;
    }
    fn wait(a: *Cell(u32), b: *Cell(u32), enabled: bool, ns: u64) u32 {
        const before = read(&a.raw, if (enabled) ns else null);
        store(&b.raw, 31);
        return before + a.load(true);
    }
    pub fn start() u8 {
        var a: Cell(u32) = .{ .pad = 1, .raw = 7 };
        var b: Cell(u32) = .{ .pad = 2, .raw = 9 };
        if (wait(&a, &b, false, 0) != 18) return 1;
        return @intCast(wait(&a, &a, true, 0x100000001));
    }
}.start, 38 };

pub const case_95 = .{ struct {
    const Item = struct { code: u64, value: u8 };
    const Table = struct {
        items: []Item,
        fn get(t: *const Table, code: u64) ?*const Item {
            return for (t.items) |*it| {
                if (it.code == code) break it;
            } else null;
        }
    };
    pub fn start() u8 {
        var items = [_]Item{ .{ .code = 3, .value = 7 }, .{ .code = 5, .value = 42 } };
        const t = Table{ .items = &items };
        if (t.get(6) != null) return 1;
        const found = t.get(5) orelse return 2;
        return found.value;
    }
}.start, 42 };

pub const case_96 = .{ struct {
    pub fn start() u16 {
        const x: u16 = comptime @intCast(513);
        return x >> 8;
    }
}.start, 2 };

pub const case_97 = .{ struct {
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
        var y: u8 = 1;
        pool.destroy(&y);
        return y;
    }
}.start, 3 };

pub const case_98 = .{ struct {
    fn widen(n: i8) i65 {
        return n;
    }
    fn signed(n: i128) i8 {
        return @intCast(n);
    }
    fn unsigned(n: i128) u64 {
        return @intCast(n);
    }
    pub fn start() u64 {
        return unsigned((1 << 64) - 1);
    }
}.start, 18446744073709551615 };

pub const case_99 = .{ struct {
    const ID = union(enum) { number: i64, text: []const u8 };
    const Response = struct { id: ?ID };
    fn get(n: u8) error{Bad}!?ID {
        if (n == 0) return null;
        return .{ .number = n };
    }
    fn message(n: u8) error{Bad}!Response {
        var id: ?ID = null;
        id = try get(n);
        return .{ .id = id };
    }
    pub fn start() u8 {
        const a = message(0) catch return 1;
        if (a.id != null) return 2;
        const b = message(42) catch return 3;
        return @intCast(b.id.?.number);
    }
}.start, 42 };

pub const case_100 = .{ struct {
    const Child = struct { n: u8 };
    const Parent = struct { before: u8, item: ?Child, after: u8 };
    var calls: u8 = 0;
    fn tick() u8 {
        calls += 1;
        return calls;
    }
    fn decide(skip: bool) bool {
        if (tick() != 2) unreachable;
        return skip;
    }
    fn make(skip: bool) Parent {
        return .{ .before = tick(), .item = if (decide(skip)) null else .{ .n = tick() }, .after = tick() };
    }
    pub fn start() u8 {
        const p = make(false);
        const middle: u8 = if (p.item) |v| v.n else 0;
        return p.before * 100 + middle * 10 + p.after;
    }
}.start, 134 };

pub const case_101 = .{ struct {
    const line = 8 * 2;
    const width: usize = 7;
    fn Container(comptime V: type, comptime op: fn (u8) u8) type {
        return struct {
            const Self = @This();
            const Child = V.Item;
            a: [width]u8,
            backup: ?[width]u8,
            child: ?Child,
            values: [3 * width]u8 align(line),
            n: u8,
            fn add(self: *Self) void {
                self.child = Child.init();
                self.backup = self.a;
                self.a[2] = 0;
            }
            pub fn init(n: u8) Self {
                return .{ .a = @splat(7), .backup = null, .child = null, .values = undefined, .n = op(n) };
            }
        };
    }
    fn Config(comptime T: type) type {
        return struct {
            const Item = T;
        };
    }
    fn Node(comptime k: usize) type {
        return struct {
            x: [k]u32,
            const Self = @This();
            fn init() Self {
                return .{ .x = undefined };
            }
        };
    }
    const api = @This();
    const Spec = Config(N);
    fn inc(n: u8) u8 {
        return n + 1;
    }
    const C = Container(Spec, inc);
    pub fn start() u8 {
        var c = C.init(41);
        if (c.child != null) return 1;
        if (c.backup != null) return 2;
        if (c.n != 42) return 3;
        c.add();
        if (c.child == null) return 4;
        if (c.backup == null or c.backup.?[2] != 7) return 5;
        return @sizeOf(@TypeOf(c));
    }
    const N = api.Node(3);
}.start, 64 };

pub const case_102 = .{ struct {
    const Row = extern struct { a: u8, b: u8 };
    fn rows(comptime T: type, data: []const u8) []const T {
        const P = @Pointer(.many, @typeInfo([]const u8).pointer.attrs, T, null);
        return @as(P, @ptrCast(data))[0..@divExact(data.len, @sizeOf(T))];
    }
    fn read() u8 {
        return rows(Row, "abcd")[1].a;
    }
    pub fn start() u8 {
        return read();
    }
}.start, 99 };

pub const case_103 = .{ struct {
    var calls: u8 = 0;
    fn tick(x: u32) u32 {
        calls += 1;
        return x;
    }
    fn run(x: u32, y: i8) u8 {
        if (!(0 <= tick(x))) @compileError("lower bound");
        if (0 > tick(x)) @compileError("strict");
        if (!(tick(x) >= 0)) @compileError("reversed");
        if (tick(x) < 0) @compileError("negative");
        if (y < -128 or 127 < y) @compileError("signed bounds");
        var n: u8 = 0;
        while (tick(x) < 0) : (n += 1) {} else n += 2;
        if (n != 2) return 0;
        if (x <= 0 and y < 0) return 1;
        return if (0 < x and y >= 0) 2 else 0;
    }
    pub fn answer() u8 {
        if (run(0, -1) != 1 or run(1, 0) != 2) return 0;
        return calls;
    }
}.answer, 10 };

pub const case_104 = .{ struct {
    fn shorter(_: void, a: []const u8, b: []const u8) bool {
        return a.len < b.len;
    }
    fn check(comptime T: type, items: []const T, ctx: anytype, comptime cmp: fn (@TypeOf(ctx), T, T) bool) u8 {
        const less = if (true) struct {
            fn compare(n: @TypeOf(ctx), x: T, y: T) bool {
                const lt = cmp(n, x, y);
                const gt = cmp(n, y, x);
                if (lt and gt) unreachable;
                return lt;
            }
        }.compare else cmp;
        if (less(ctx, items[0], items[1])) return 1;
        if (less(ctx, items[1], items[0])) return 42;
        return 2;
    }
    pub fn start() u8 {
        var words: [2][]const u8 = undefined;
        words[0] = "abc";
        words[1] = "z";
        return check([]const u8, words[0..2], {}, shorter);
    }
}.start, 42 };

pub const case_105 = .{ struct {
    fn get() error{Bad}!?[]const u8 {
        return null;
    }
    pub fn main() usize {
        const opt = get() catch return 11;
        if (opt) |v| return v.len;
        return 13;
    }
}.main, 13 };

pub const case_106 = .{ struct {
    pub fn start() u32 {
        const T = extern struct { tag: u8, data: u32 };
        comptime var x: T = undefined;
        const bytes: *[8]u8 = @ptrCast(&x);
        @memcpy(bytes, "abcdefgh");
        return x.data;
    }
}.start, 1751606885 };

pub const case_107 = .{ struct {
    const Item = union(enum) { a: u8, b: u8 };
    const Box = struct { item: Item, mode: u8 };
    const Kind = enum(u8) { small = 2, large = 5 };
    fn pick(box: *Box) u8 {
        const n, const k: Kind = out: switch (box.item) {
            inline else => |*p| switch (box.mode) {
                0 => {
                    p.* += 1;
                    break :out .{ p.*, .small };
                },
                1 => {
                    const v = p.* + 3;
                    break :out .{ v, .large };
                },
                else => unreachable,
            },
        };
        return n + @backingInt(k);
    }
    pub fn start() u8 {
        var x: Box = .{ .item = .{ .a = 7 }, .mode = 0 };
        var y: Box = .{ .item = .{ .b = 24 }, .mode = 1 };
        if (pick(&x) != 10 or x.item.a != 8) return 1;
        if (pick(&y) != 32 or y.item.b != 24) return 2;
        return 42;
    }
}.start, 42 };

pub const case_108 = .{ struct {
    const Tag = enum(u8) { a, b };
    const Packet = extern struct {
        tag: Tag,
        flags: packed struct(u16) { bits: u16 },
        header: extern struct { x: u8, bits: u16 align(1) },
    };
    inline fn width(T: type) u8 {
        return switch (@typeInfo(T)) {
            .@"enum" => |e| @bitSizeOf(e.tag_type),
            .@"struct" => |st| if (st.layout == .@"packed") @bitSizeOf(T) else @sizeOf(T) * 8,
            else => @compileError("unexpected type"),
        };
    }
    pub fn start() u8 {
        var n: u8 = 0;
        inline for (@typeInfo(Packet).@"struct".field_types) |F| n += width(F) + @sizeOf(F);
        return n;
    }
}.start, 54 };

pub const case_109 = .{ struct {
    const Item = struct {
        text: []const u8,
        inline fn count(self: *const Item) usize {
            return comptime self.text.len;
        }
    };
    const Rule = union(enum) { list: Item, other: void };
    const Attr = struct { rule: Rule };
    const Table = struct {
        len: u32,
        fn get(t: Table, name: []const u8) ?Attr {
            if (name.len != t.len) return null;
            return .{ .rule = .{ .list = .{ .text = "a*z" } } };
        }
    };
    const attrs = Table{ .len = 4 };
    pub fn start() u8 {
        const rule = comptime attrs.get("kind").?.rule;
        if (rule.list.count() != 3) return 1;
        const model = comptime attrs.get("kind").?;
        return model.rule.list.text[1];
    }
}.start, 42 };

pub const case_110 = .{ struct {
    fn read(comptime Outer: type, comptime n: comptime_int, comptime next: comptime_int) u8 {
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
        return read(void, -300, -300) * 10 + read(void, -300, 300);
    }
}.start, 12 };

pub const case_111 = .{ struct {
    const Entry = extern struct { n: u32 };
    fn view(comptime T: type, items: []T, comptime a: usize) error{Empty}![]align(if (a == 0) @alignOf(T) else a) T {
        if (items.len == 0) return error.Empty;
        return @alignCast(items);
    }
    fn read(bytes: []align(8) u8) u32 {
        return bytes[0];
    }
    fn get(items: []Entry) u32 {
        return items[0].n;
    }
    pub fn start() u32 {
        var bytes: [1]u8 align(8) = .{13};
        var items = [_]Entry{.{ .n = 29 }};
        const b = view(u8, &bytes, 8) catch return 1;
        const v = view(Entry, &items, 4) catch return 2;
        return read(b) + get(v);
    }
}.start, 42 };

pub const case_112 = .{ struct {
    pub fn main() u8 {
        const S = struct { x: u32 = "bad default" };
        _ = S;
        return 0;
    }
}.main, 0 };

pub const case_113 = .{ struct {
    const Node = struct {
        value: u8,
        threadlocal var current: ?*Node = null;
    };
    var first = Node{ .value = 11 };
    var other = Node{ .value = 23 };
    fn change() void {
        if (Node.current) |p| {
            Node.current = &other;
            p.value = 42;
        }
    }
    pub fn start() u8 {
        Node.current = &first;
        change();
        if (other.value != 23) return 1;
        return first.value;
    }
}.start, 42 };

pub const case_114 = .{ struct {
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
        return comptime duplicate("\xff\x00ab\xff");
    }
}.main, 1 };

pub const case_115 = .{ struct {
    const A = struct { x: u32 };
    const B = struct { x: u8 };
    fn width(comptime C: type) u8 {
        return 2 + @sizeOf(C);
    }
    pub fn start() u8 {
        return width(A) * 10 + width(B);
    }
}.start, 63 };

pub const case_116 = .{ struct {
    fn gate() bool {
        return false;
    }
    fn check() u8 {
        if (gate() and !@inComptime()) {
            inline for (0..1001) |_| {}
        }
        if (gate() or @inComptime()) return 42 else {
            inline for (0..1001) |_| {}
            return 0;
        }
    }
    pub fn start() u8 {
        const n = comptime check();
        inline for (0..997) |_| {}
        return n;
    }
}.start, 42 };

pub const case_117 = .{ struct {
    fn read(comptime T: type, p: *align(@alignOf(u32)) const T) T {
        return p.*;
    }
    pub fn start() u8 {
        var b: u8 align(4) = 42;
        return read(u8, &b);
    }
}.start, 42 };

pub const case_118 = .{ struct {
    const Node = struct { next: ?*const @This(), n: u8 };
    fn read(node: Node) u8 {
        const a = node.next orelse return 1;
        const b = a.next orelse return 2;
        if (b.next != null) return 3;
        return a.n * 10 + b.n;
    }
    pub fn start() u8 {
        return read(Node{ .n = 8, .next = &Node{ .n = 4, .next = &Node{ .n = 2, .next = null } } });
    }
}.start, 42 };

pub const case_119 = .{ struct {
    pub fn start() i64 {
        return @truncate((@as(i65, 1) << 64) >> 64);
    }
}.start, -1 };

pub const case_120 = .{ struct {
    const depth = 4;
    const Box = struct {
        rows: [depth + 1][3]u16,
        fn make() Box {
            return .{ .rows = undefined };
        }
    };
    pub fn start() u8 {
        var b = Box.make();
        b.rows[4][1] = 42;
        return @intCast(b.rows[4][1]);
    }
}.start, 42 };

pub const case_121 = .{ struct {
    const Options = struct { count: usize };
    fn Shelf(comptime opt: Options) type {
        return struct {
            fn width() usize {
                return 3;
            }
            pub const Row = struct {
                pub const size: usize = 1 + width() * opt.count;
                pub fn bytes() [size]u8 {
                    return @splat(0);
                }
            };
        };
    }
    const A = Shelf(.{ .count = 2 });
    const B = Shelf(.{ .count = 5 });
    pub fn start() usize {
        return A.Row.bytes().len * 10 + B.Row.bytes().len;
    }
}.start, 86 };

pub const case_122 = .{ struct {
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
        const F = f32;
        var data: [3]F = undefined;
        fill(F, &data);
        return if (data[2] == 2 and data[1] == 1) 42 else 0;
    }
}.start, 42 };

pub const case_123 = .{ struct {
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
}.triedBreaks, 203 };

pub const case_124 = .{ struct {
    var saved: usize = 0;
    fn publish(pair: struct { []const u8, []const u8 }) u8 {
        const second = pair[1];
        saved = @intFromPtr(second.ptr);
        return second[0];
    }
    pub fn start() u8 {
        var unrelated = [_]u8{10};
        saved = @intFromPtr(&unrelated);
        return publish(.{ "abc", "*" });
    }
}.start, 42 };

pub const case_125 = .{ struct {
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
    const Value = union(enum) { none, array: A, text: []const u8, object: u8 };
    const ns = @This();
    const A = ns.List(Value);
    fn change(a: *A, n: anytype) void {
        switch (a.items[n]) {
            .array => |*x| x.count += 5,
            else => {},
        }
    }
    pub fn start() usize {
        var a = A.init();
        a.put(Value{ .array = A.init() });
        change(&a, @as(usize, 0));
        return words[2];
    }
}.start, 47 };

pub const case_126 = .{ struct {
    inline fn f(x: u32) u32 {
        return x;
    }
    pub fn start() u32 {
        const p = &f;
        return p(42);
    }
}.start, 42 };

pub const case_127 = .{ struct {
    const label = make();
    fn read(args: anytype) u8 {
        return args[0][2];
    }
    pub fn start() u8 {
        return read(.{label});
    }
    fn make() *const [4]u8 {
        return "AxyB";
    }
}.start, 121 };

pub const case_128 = .{ struct {
    var calls: u8 = 0;
    fn cleanup() void {
        calls += 1;
    }
    fn sum(a: ?u8) u8 {
        var total: u8 = 0;
        var i: u8 = 0;
        retry: while (i < 3) : (i += 1) {
            add: {
                const x = a orelse break :add;
                defer cleanup();
                if (i == 1) continue :retry;
                total += x;
            }
            total += 1;
        }
        return total;
    }
    pub fn start() u8 {
        return sum(7) + sum(null) + calls;
    }
}.start, 22 };

pub const case_129 = .{ struct {
    const U = union(enum) { a: u8, b: u8 };
    const R = struct { a: *const U, extra: []const u8 = &.{} };
    fn sum(rs: []R) u8 {
        var result: u8 = 0;
        for (rs) |*r| {
            const p: [*]u8 = @constCast(r.extra.ptr);
            result = result * 2 + p[r.extra.len - 1];
        }
        return result;
    }
    pub fn main() u8 {
        var a: U = .{ .a = 3 };
        var rs = [2]R{
            .{ .a = &a, .extra = "a\x0b" },
            .{ .a = &a, .extra = "\x13" },
        };
        return sum(&rs);
    }
}.main, 41 };

pub const case_130 = .{ struct {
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
        const n = work(0) catch 8;
        if (events != 235) return 0;
        return n;
    }
}.start, 7 };

pub const case_131 = .{ struct {
    fn size(comptime T: type) u8 {
        return @sizeOf(T);
    }
    pub fn start() u8 {
        const U = union { x: *@This() };
        return size(U);
    }
}.start, 8 };

pub const case_132 = .{ struct {
    const Cell = struct { x: u32 };
    const Action = struct { ctx: *anyopaque, call: *const fn (*anyopaque, []u8) void };
    fn make(pointer: anytype, comptime op: fn (@TypeOf(pointer), []u8) void) Action {
        const Ptr = @TypeOf(pointer);
        const Gen = struct {
            fn invoke(raw: *anyopaque, buf: []u8) void {
                const ptr: Ptr = @ptrCast(@alignCast(raw));
                op(ptr, buf);
            }
        };
        return .{ .ctx = pointer, .call = Gen.invoke };
    }
    fn add(ptr: *Cell, buf: []u8) void {
        ptr.x += buf[0];
    }
    pub fn start() u32 {
        var c: Cell = .{ .x = 5 };
        const a = make(&c, add);
        var buf = [_]u8{14};
        a.call(a.ctx, &buf);
        return c.x;
    }
}.start, 19 };

pub const case_133 = .{ struct {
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
    var base: Kind = .{ .num = 5 };
}.start, 17 };

pub const case_134 = .{ struct {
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
    const rows = [_]P{ row(&k), row(&j), row("abc\x16"), row("abc\x00") };
}.start, 42 };

pub const case_135 = .{ struct {
    const Meta = struct { a: usize };
    const S = struct { field: *Meta = undefined, n: u8 = 42 };
    pub fn start() u8 {
        const x: S = .{};
        return x.n;
    }
}.start, 42 };

pub const case_136 = .{ struct {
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
}.optionalReturns, 3043 };

pub const case_137 = .{ struct {
    fn get(args: anytype) u64 {
        return (args[0] orelse 5) + (args[1] orelse 7);
    }
    fn call(a: ?u8, b: ?u64) u64 {
        return get(.{ a, b });
    }
    pub fn start() u64 {
        return call(10, null) + call(null, 20);
    }
}.start, 42 };

pub const case_138 = .{ struct {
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
        return pass(.{ .{ "a", @as(u8, 86), true, u16 }, .{ "b", 13, false, u32 }, .{} }, key);
    }
    pub fn start() u8 {
        return run('a') - run('b');
    }
}.start, 73 };

pub const case_139 = .{ struct {
    fn Pair(comptime T: type) type {
        return extern struct { a: T, b: T };
    }
    const Row = Pair(u8);
    fn rows(comptime T: type, data: []const u8) []const T {
        const P = @Pointer(.many, @typeInfo([]const u8).pointer.attrs, T, null);
        return @as(P, @ptrCast(data))[0..@divExact(data.len, @sizeOf(T))];
    }
    fn read() u8 {
        return rows(Row, "abcd")[1].a;
    }
    pub fn start() u8 {
        return read();
    }
}.start, 99 };

pub const case_140 = .{ struct {
    fn empty(items: anytype) usize {
        const T = @typeInfo(@TypeOf(items)).pointer.child;
        const p: *[0]T = @ptrFromInt(16);
        return @intFromPtr(p) + @sizeOf(T);
    }
    pub fn probe() u8 {
        const Item = struct { a: u32, b: u8 };
        const items: []const Item = &.{};
        return @intCast(empty(items));
    }
}.probe, 24 };

pub const case_141 = .{ struct {
    const Err = struct {
        token: u32,
        extra: union { none: void, offset: usize } = .{ .none = {} },
    };
    fn read(n: usize) usize {
        const e: Err = .{ .token = 1, .extra = .{ .offset = n } };
        return e.extra.offset;
    }
    pub fn start() usize {
        return read(42);
    }
}.start, 42 };

pub const case_142 = .{ struct {
    fn read(p: [*c]const u8) u8 {
        if (p) |value| return value.*;
        return 2;
    }
    pub fn start() u8 {
        const n: u8 = 40;
        const p: [*c]u32 = 0;
        var q = p + 10;
        if (q != 40 or 0 >= q or q <= p) return 1;
        q -= 10;
        if (q != null) return 2;
        return read(&n) + read(null);
    }
}.start, 42 };

pub const case_143 = .{ struct {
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
        box.row = rest[0];
    }
}.start, 42 };

pub const case_144 = .{ struct {
    const N = struct {
        v: u8,
        k: [3]u32,
        fn parent(n: N) ?N {
            return if (n.v > 9) .{ .v = n.v - 7, .k = n.k } else null;
        }
    };
    fn depth(node: N) u8 {
        var k: u8 = 0;
        var current: ?@TypeOf(node) = node;
        while (current) |n| : (current = n.parent()) k += n.v;
        return k;
    }
    pub fn start() u8 {
        return depth(.{ .v = 21, .k = @splat(1) }) + 0;
    }
}.start, 42 };

pub const case_145 = .{ struct {
    const B = struct {
        n: usize,
        _: void align(8) = {},
        next: ?*B,
        fn at() *B {
            return @ptrCast(&words[0]);
        }
    };
    var words: [3]usize = .{ 1, 3, 5 };
    pub fn start() usize {
        const p: *B = .at();
        p.* = .{ .n = 71, .next = null };
        return words[0] + words[1] * 2 + words[2] * 3;
    }
}.start, 86 };

pub const case_146 = .{ struct {
    const Item = struct { label: []const u8 };
    inline fn read(comptime rows: anytype) u32 {
        comptime {
            if (rows.len == 0) return 0;
            return rows[0][0][2] + rows[1][1];
        }
    }
    fn make() u32 {
        const items: []const Item = &.{ .{ .label = "abc" }, .{ .label = "ab" } };
        var rows: []const struct { []const u8, u32 } = &.{};
        for (items, 0..) |item, i| rows = rows ++ .{.{ item.label, @as(u32, @intCast(i)) }};
        return read(rows);
    }
    const result: u32 = make();
    pub fn start() u32 {
        return result;
    }
}.start, 100 };

pub const case_147 = .{ struct {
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
    noinline fn testIt(x: u8) u8 {
        return read(A{ .n = x });
    }
    pub fn start() u8 {
        return testIt(42);
    }
}.start, 42 };

pub const case_148 = .{ struct {
    fn read(p: anytype) u8 {
        return @truncate(p.* >> 64);
    }
    fn pass(v: anytype) u8 {
        return read(&v);
    }
    pub fn probe() u8 {
        return pass(@as(u96, 0x200000000000000004)) + pass(@as(u200, 0x090000000000000003));
    }
}.probe, 41 };

pub const case_149 = .{ struct {
    const E = enum(u8) {
        a = 3,
        b = 7,
        _,
        const alias: @This() = .a;
    };
    fn pick(x: E) u8 {
        return switch (x) {
            .a => 1,
            .b => 2,
            @fromBackingInt(@intCast(5)) => 3,
            _ => 4,
        };
    }
    pub fn start() u8 {
        return pick(.a) + pick(.b) * 2 + pick(@fromBackingInt(5)) * 4 + pick(@fromBackingInt(6)) * 8;
    }
}.start, 49 };

pub const case_150 = .{ struct {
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
        return @intCast(choose(.skip, 7) catch 3);
    }
}.start, 3 };

pub const case_151 = .{ struct {
    const U = union(enum) { n: u8, skip };
    const Row = struct { item: U };
    fn read(row: Row) u8 {
        return row.item.n;
    }
    fn apply(i: *const U) u8 {
        return read(.{ .item = i.* });
    }
    pub fn start() u8 {
        const i = U{ .n = 42 };
        return apply(&i);
    }
}.start, 42 };

pub const case_152 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const Foo = struct { a: i32 };
            var global: ?Foo = null;
            pub fn get() anyerror!*Foo {
                return &global.?;
            }
        };
        S.global = S.Foo{ .a = 13 };
        const p = S.get() catch unreachable;
        const old = S.global;
        if (p.a != 13) unreachable;
        S.global = S.Foo{ .a = 29 };
        const q = S.get() catch unreachable;
        p.a += 7;
        if (old.?.a != 13) unreachable;
        return @intCast(q.a);
    }
}.start, 36 };

pub const case_153 = .{ struct {
    const U = struct {
        a: u32,
        const x = 1;
    };
    const Sel = []const U;
    const S = struct { sel: ?Sel = null, n: u32 };
    const Sum = struct {
        total: u32 = 0,
        fn write(self: *Sum, v: anytype) error{Bad}!void {
            switch (@typeInfo(@TypeOf(v))) {
                .int => {
                    if (v == 99) return error.Bad;
                    self.total += v;
                },
                .optional => if (v) |p| try self.write(p),
                .pointer => for (v) |x| try self.write(x),
                .@"struct" => |info| inline for (info.field_names, info.field_types) |name, F| {
                    var emit = true;
                    if (@typeInfo(F) == .optional) {
                        if (@field(v, name) == null) emit = false;
                    }
                    if (emit) try self.write(@field(v, name));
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
        s.write(S{ .sel = &.{ .{ .a = 20 }, .{ .a = 10 } }, .n = 5 }) catch return 1;
        s.write(S{ .n = 7 }) catch return 2;
        return s.total;
    }
}.start, 42 };

pub const case_154 = .{ struct {
    const Mode = enum(u8) {
        cold,
        hot = 42,
        fn next(m: @This()) @This() {
            return switch (m) {
                .cold => .hot,
                .hot => .cold,
            };
        }
    };
    const State = struct { pad: u32, mode: Mode };
    fn edit(p: *State) void {
        p.mode = p.mode.next();
    }
    pub fn start() u8 {
        var state = State{ .pad = 7, .mode = .cold };
        edit(&state);
        return @backingInt(state.mode);
    }
}.start, 42 };

pub const case_155 = .{ struct {
    const Group = struct {
        const Item = struct {
            n: u32,
            fn read(bytes: []u8) u32 {
                const p: *Item = @ptrCast(@alignCast(bytes));
                return p.n;
            }
        };
    };
    pub fn start() u32 {
        var bytes: [8]u8 align(4) = .{ 37, 0, 0, 0, 51, 0, 0, 0 };
        return Group.Item.read(bytes[4..]);
    }
}.start, 51 };

pub const case_156 = .{ struct {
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
        const t = Table(type).make(.{ .{u16}, .{u13} });
        return @bitSizeOf(t.get(0).?) + @bitSizeOf(t.get(1).?);
    }
}.start, 29 };

pub const case_157 = .{ struct {
    const Options = struct { context: *anyopaque, source: []const u8 };
    const Color = enum { red, green };
    var saved: []const u8 = undefined;
    fn publish(data: []const u8) void {
        saved = data;
    }
    fn read(T: type, options: Options) error{Empty}!T {
        if (options.source.len == 0) return error.Empty;
        return if (options.source[0] == 42) .green else .red;
    }
    fn run() !u8 {
        var n: u8 = 1;
        var bytes = [_]u8{ 42, 3 };
        const value = try read(Color, .{ .context = &n, .source = &bytes });
        return if (value == .green) 42 else 0;
    }
    pub fn start() u8 {
        return run() catch 0;
    }
}.start, 42 };

pub const case_158 = .{ struct {
    pub fn start() u8 {
        const V = @Vector(8, i32);
        const S = struct {
            const values: [3]anyerror!V = .{ error.Z, @splat(42), error.A };
            fn check(i: usize) !u8 {
                const v = try values[i];
                return @intCast(v[7]);
            }
        };
        if ((S.check(0) catch 1) != 1) return 0;
        return S.check(1) catch 0;
    }
}.start, 42 };

pub const case_159 = .{ struct {
    const L = struct { bytes: [*]const u8, len: u32 };
    fn k(v: anytype) u8 {
        return v.*[1];
    }
    pub fn start() u8 {
        const b = [_]u8{ 1, 42 };
        var l: L = .{ .bytes = &b, .len = 2 };
        return k(&l.bytes);
    }
}.start, 42 };

pub const case_160 = .{ struct {
    const std = @import("std");
    const b = @import("builtin");
    const selected = b.cpu;
    fn inner(comptime cpu: std.Target.Cpu) u8 {
        if (!cpu.arch.isX86() or cpu.arch != .x86_64) return 1;
        if (cpu.has(.x86, .avx2)) return 2;
        if (cpu.hasAny(.x86, &.{ .prefer_256_bit, .avx2 })) return 3;
        if (!cpu.hasAll(.x86, &.{ .mmx, .sse2 })) return 4;
        if (!cpu.hasAny(.x86, &.{ .avx2, .sse2 })) return 6;
        if (cpu.hasAll(.x86, &.{ .sse2, .avx2 })) return 7;
        return 42;
    }
    pub fn answer() u8 {
        return inner(selected);
    }
    const unrelated = 1;
}.answer, 42 };

pub const case_161 = .{ struct {
    const R = struct { code: u16 };
    fn List(comptime T: type) type {
        return struct {
            items: []T,
            fn take(self: *@This()) error{Bad}![]T {
                return self.items;
            }
        };
    }
    fn get() ![]R {
        var list: List(R) = .{ .items = &.{} };
        return list.take();
    }
    pub fn start() u8 {
        const list = get() catch return 1;
        return if (list.len == 0) 42 else 2;
    }
}.start, 42 };

pub const case_162 = .{ struct {
    var trace: u8 = 0;
    fn mark(n: u8) void {
        trace = trace * 4 + n;
    }
    fn run(xs: []const u8, fail: bool) error{Closed}!void {
        if (xs.len >= 2) {
            var filled: usize = 0;
            errdefer {
                for (xs[0..filled]) |x| mark(x);
                mark(3);
            }
            filled = 2;
            if (fail) return error.Closed;
        }
    }
    pub fn start() u8 {
        const xs = [_]u8{ 1, 2, 1 };
        run(&xs, false) catch return 1;
        if (trace != 0) return 2;
        run(&xs, true) catch return trace;
        return 3;
    }
}.start, 27 };

pub const case_163 = .{ struct {
    const Row = struct { a: ?[]const u8, b: ?[]const u8 = null };
    fn check(comptime T: type) u8 {
        const info = @typeInfo(T).@"struct";
        const Field = @FieldType(T, "b");
        const missing = info.field_attrs[0];
        const present = info.field_attrs[1];
        if (comptime missing.defaultValue(Field)) |_| return 1;
        if (comptime present.defaultValue(Field)) |v| {
            if (comptime v == null) return 42;
        }
        return 0;
    }
    pub fn start() u8 {
        return check(Row);
    }
}.start, 42 };

pub const case_164 = .{ struct {
    const Row = struct { names: [][]const u8 };
    fn copy(dst: []Row, src: []const Row) void {
        @memcpy(dst[0..src.len], src);
    }
    fn escape(dst: []Row) void {
        var names = [_][]const u8{"a"};
        const src = [_]Row{.{ .names = &names }};
        @memcpy(dst[0..1], &src);
    }
    pub fn start() usize {
        var dst: [1]Row = undefined;
        escape(&dst);
        return dst[0].names.len;
    }
}.start, 1 };

pub const case_165 = .{ struct {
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
            n += size(pick(i) orelse break);
        }
        return i * 10 + n;
    }
}.start, 12 };

pub const case_166 = .{ struct {
    const Pair = struct { u32, u32 };
    fn make(n: u32) Pair {
        return .{ n - 1, n };
    }
    pub fn start() u32 {
        const p = make(15);
        return p[0] * 3 + p[1];
    }
}.start, 57 };

pub const case_167 = .{ struct {
    const chosen = sub;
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
}.start, 47 };

pub const case_168 = .{ struct {
    const Command = enum(u16) { help = 1, math = 42 };
    const Other = enum(u16) { help = 1, math = 42 };
    fn Items(comptime T: type) type {
        var types: [1]type = undefined;
        types[0] = ?T;
        return @Tuple(&types);
    }
    fn clear(items: anytype) void {
        inline for (items) |*item| {
            switch (@typeInfo(@TypeOf(item.*))) {
                .optional => item.* = null,
                else => unreachable,
            }
        }
    }
    pub fn start() u16 {
        var items: Items(Command) = undefined;
        items[0] = Command.help;
        clear(&items);
        if (items[0] != null) return 1;
        var numbers: Items(isize) = undefined;
        numbers[0] = 17;
        clear(&numbers);
        if (numbers[0] != null) return 2;
        const slot = &items[0];
        slot.* = Command.math;
        return @backingInt(items[0] orelse return 0);
    }
}.start, 42 };

pub const case_169 = .{ struct {
    fn width() usize {
        return 4;
    }
    fn Row(comptime n: usize) type {
        if (n != 4) @compileError("wrong width");
        return @Struct(.auto, null, &.{"x"}, &.{u32}, &@splat(.{}));
    }
    const R = Row(width());
    fn size() usize {
        return @sizeOf(R);
    }
    pub fn start() usize {
        return @sizeOf(R) + comptime size();
    }
}.start, 8 };

pub const case_170 = .{ struct {
    fn add(x: u8) u8 {
        return x + 3;
    }
    fn sub(x: u8) u8 {
        return x - 1;
    }
    fn Result(comptime ops: anytype) type {
        return struct {
            n: u8,
            fn read(self: @This()) u8 {
                return ops.second(self.n);
            }
        };
    }
    fn parse(comptime ops: anytype, n: u8) Result(ops) {
        return .{ .n = ops.first(n) };
    }
    pub fn start() u8 {
        const a = parse(.{ .first = add, .second = sub }, 10);
        const b = parse(.{ .first = sub, .second = sub }, 20);
        return a.read() + b.read();
    }
}.start, 30 };

pub const case_171 = .{ struct {
    fn count(x: anytype, y: anytype) usize {
        return 10 * x.len + y.len;
    }
    pub fn start() usize {
        return count(.{ 4, 5 }, .{});
    }
}.start, 20 };

pub const case_172 = .{ struct {
    const E = error{ A, B };
    const Alias: type = E;
    const Open = E || anyerror;
    pub fn start() u8 {
        const a: Alias = error.A;
        const b: anyerror = a;
        if (@TypeOf(a) != E or @TypeOf(b) != Open) return 1;
        if (@TypeOf(error.A, error.B) != Alias) return 2;
        if (@TypeOf(@field(Alias, "A")) != Alias or @typeInfo(E) != .error_set) return 3;
        const x: E = undefined;
        const y: error{C} = undefined;
        if (@TypeOf(x, y) != error{ C, B, A } or @TypeOf(y, b) != anyerror) return 4;
        return 42;
    }
}.start, 42 };

pub const case_173 = .{ struct {
    const Row = struct { bytes: []const u8 };
    pub fn start() usize {
        const rows: [3]Row = .{ .{ .bytes = "ab" }, .{ .bytes = "" }, .{ .bytes = "cdef" } };
        var result: usize = 0;
        inline for (rows) |row| {
            var buffer: [row.bytes.len]u8 = undefined;
            _ = &buffer;
            result = result * 10 + buffer.len;
        }
        return result;
    }
}.start, 204 };

pub const case_174 = .{ struct {
    pub fn start() u8 {
        var a: [2:0]u8 = .{ 1, 2 };
        var b: [2]u8 = .{ 3, 4 };
        var v: @Vector(2, u64) = .{ 5, 6 };
        _ = .{ &a, &b, &v };
        const t = .{ 7, 8 };
        comptime {
            if (@TypeOf(a) != [2:0]u8 or @TypeOf(v) != @Vector(2, u64)) @compileError("binding");
            if (@TypeOf(a, a) != [2:0]u8 or @TypeOf(a, b) != [2]u8) @compileError("sentinel");
            if (@TypeOf(b, v) != @Vector(2, u64) or @TypeOf(v, b) != @Vector(2, u64)) @compileError("lane");
            if (@TypeOf(t, b) != [2]u8 or @TypeOf(v, t) != @Vector(2, u64)) @compileError("tuple");
            if (@TypeOf(t, b, v) != @Vector(2, u64) or @TypeOf(v, t, b) != @Vector(2, u64)) @compileError("three");
        }
        return b[1];
    }
}.start, 4 };

pub const case_175 = .{ struct {
    noinline fn check(n: u8) anyerror!void {
        if (n == 33) return error.Bad;
    }
    inline fn compute(x: u8) anyerror!u8 {
        const v: f64 = blk: {
            if (x > 30) {
                try check(x);
                break :blk @as(f64, 40);
            }
            break :blk @floatFromInt(x);
        };
        return @intFromFloat(v);
    }
    noinline fn run(x: u8) u8 {
        return compute(x) catch 12;
    }
    pub fn start() u8 {
        return run(38) + run(33) + run(25);
    }
}.start, 77 };

pub const case_176 = .{ struct {
    const Limit = union(enum) {
        none,
        relative: u32,
        absolute: u32,
        fn convert(t: Limit) Limit {
            return switch (t) {
                .none => .none,
                .relative => |n| .{ .absolute = n + 2 },
                .absolute => |n| .{ .absolute = n },
            };
        }
    };
    pub fn start() u32 {
        const empty = Limit.convert(.none);
        if (empty != .none) return 1;
        return Limit.convert(.{ .relative = 40 }).absolute;
    }
}.start, 42 };

pub const case_177 = .{ struct {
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
        const n = work(1) catch 8;
        if (events != 1235) return 0;
        return n;
    }
}.start, 7 };

pub const case_178 = .{ struct {
    pub fn start() u8 {
        comptime var i: u8 = 0;
        const x = inline while (i < 3) : (i += 1) {
            if (i == 2) break @as(u8, 11);
        };
        return x;
    }
}.start, 11 };

pub const case_179 = .{ struct {
    fn Tag(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .@"union" => |info| info.tag_type orelse unreachable,
            .@"enum" => |info| info.tag_type,
            else => unreachable,
        };
    }
    const U = union(enum) {
        a: u8,
        pub const foo = 1;
    };
    const E = enum {
        a,
        pub const bar = 2;
    };
    const V = union(E) { a: u8 };
    pub fn start() u8 {
        if (!@hasDecl(U, "foo") or @hasDecl(Tag(U), "foo")) return 1;
        if (!@hasDecl(Tag(V), "bar")) return 3;
        return if (@hasField(Tag(U), "a")) 42 else 2;
    }
}.start, 42 };

pub const case_180 = .{ struct {
    fn hold(comptime T: type, x: T) T {
        return x;
    }
    fn read(src: []const u8) u16 {
        const bytes: @Vector(8, u8) = src[0..8].*;
        const words = hold(@Vector(8, u16), bytes);
        var dst: [8]u16 = undefined;
        dst[0..8].* = words;
        return dst[1] + dst[7];
    }
    pub fn start() u16 {
        return comptime read("a\xffbcdef\x80");
    }
}.start, 383 };

pub const case_181 = .{ struct {
    fn get(T: type, mode: u8) !?T {
        if (mode == 0) return error.Bad;
        if (mode == 1) return null;
        return @splat(7);
    }
    fn read(mode: u8) u32 {
        const opt = get(@Vector(4, u32), mode) catch return 11;
        if (opt == null) return 17;
        const a = opt.?;
        return a[0] + a[1] + a[2] + a[3];
    }
    pub fn start() u32 {
        if (read(0) != 11) return 1;
        if (read(1) != 17) return 2;
        return read(2);
    }
}.start, 28 };

pub const case_182 = .{ struct {
    const Word = i31;
    const P = packed struct(u0) {};
    pub fn start() usize {
        return @bitSizeOf(P);
    }
}.start, 0 };

pub const case_183 = .{ struct {
    fn Buffer(comptime T: type) type {
        return struct {
            pub fn first(items: []T, comptime n: usize) *[n]T {
                return items[0..n];
            }
        };
    }
    pub fn start() usize {
        var items = [_]u16{ 1, 2, 3 };
        const pair = Buffer(u16).first(&items, 2);
        pair[1] = 500;
        return items[1] + pair.len;
    }
}.start, 502 };

pub const case_184 = .{ struct {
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
        const r = make(Format.Result(5)) catch return 1;
        return r.data.bytes.len + r.data.size + r.note.len;
    }
}.start, 15 };

pub const case_185 = .{ struct {
    const Lib = struct {
        pub const Point = struct { x: u32 };
    };
    const Path = struct {
        const Point = Lib.Point;
        const Segment = struct { commands: []const Point };
    };
    fn fill(segments: []Path.Segment, points: []Path.Point) void {
        for (segments) |*segment| segment.commands = points;
    }
    pub fn start() u32 {
        var points = [_]Path.Point{.{ .x = 42 }};
        var segments: [1]Path.Segment = undefined;
        fill(&segments, &points);
        return segments[0].commands[0].x;
    }
}.start, 42 };

pub const case_186 = .{ struct {
    const U = union(enum) { small: u32, wide: u64 };
    fn pick(i: usize) u32 {
        var items: [2]U = undefined;
        items[i] = U{ .small = 39 };
        const slot = &items[i];
        const p = &slot.small;
        p.* += 3;
        return p.*;
    }
    pub fn start() u32 {
        return pick(1);
    }
}.start, 42 };

pub const case_187 = .{ struct {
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
    }
}.start, 42 };

pub const case_188 = .{ struct {
    const Packet = struct { bytes: [16]u8 };
    pub fn start() u8 {
        var words = [_]u16{ 0x1203, 4, 5, 6, 7, 8, 9, 0x150a };
        const packet = Packet{ .bytes = @bitCast(words) };
        words[0] = 0;
        return packet.bytes[0] + packet.bytes[1] + packet.bytes[15];
    }
}.start, 42 };

pub const case_189 = .{ struct {
    const Entry = struct { id: u32 };
    fn open(n: u8) error{ Retry, Missing, Denied }!Entry {
        if (n == 0) return error.Retry;
        if (n == 1) return error.Missing;
        if (n == 2) return error.Denied;
        return .{ .id = n };
    }
    fn find(n: u8) !?Entry {
        return found: {
            var first = true;
            again: while (true) {
                if (first) {
                    break :found open(n) catch |err| switch (err) {
                        error.Retry => {
                            first = false;
                            continue :again;
                        },
                        error.Missing => return null,
                        error.Denied => |e| return e,
                    };
                } else return .{ .id = 3 };
            }
        };
    }
    fn check(n: u8) u32 {
        const entry = find(n) catch return 7;
        return if (entry) |e| e.id else 5;
    }
    pub fn start() u32 {
        return check(0) * 1000 + check(1) * 100 + check(2) * 10 + check(9);
    }
}.start, 3579 };

pub const case_190 = .{ struct {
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
                x: u8 = 12,
            };
        };
    };
    pub fn start() u8 {
        return Outer.run();
    }
}.start, 17 };

pub const case_191 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            x: i32,
            y: i32,
            const c = @This(){ .x = 1, .y = 2 };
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
}.start, 13 };

pub const case_192 = .{ struct {
    pub fn start() u8 {
        comptime if (false) @compileError("effect");
        return 11;
    }
}.start, 11 };

pub const case_193 = .{ struct {
    fn Shape(comptime T: type, comptime Lane: type) type {
        return switch (@typeInfo(T)) {
            .vector => |v| @Vector(v.len, Lane),
            else => Lane,
        };
    }
    fn sign(x: anytype) Shape(@TypeOf(x), bool) {
        const I = Shape(@TypeOf(x), i32);
        const zero: I = if (@typeInfo(I) == .vector) @splat(0) else 0;
        return @as(I, @bitCast(x)) < zero;
    }
    pub fn start() u8 {
        if (!sign(@as(f32, -0.0)) or sign(@as(f32, 0.0))) return 1;
        const v = sign(@as(@Vector(4, f32), .{ -0.0, 0.0, 3.25, -2.5 }));
        if (!v[0] or v[1] or v[2] or !v[3]) return 2;
        return 0;
    }
}.start, 0 };

pub const case_194 = .{ struct {
    fn probe(comptime T: type, x: @Vector(3, T)) u8 {
        const a: @Vector(3, u1) = @intFromBool(x);
        const b = @intFromBool(!x);
        const c: [3]bool = ~x;
        if (a[0] != 1 or a[1] != 1 or a[2] != 0) return 1;
        if (b[0] != 0 or b[1] != 0 or b[2] != 1) return 2;
        if (c[0] or c[1] or !c[2]) return 3;
        return 0;
    }
    pub fn main() u8 {
        if (comptime probe(bool, [3]bool{ true, true, false }) != 0) return 4;
        return probe(bool, [3]bool{ true, true, false });
    }
}.main, 0 };

pub const case_195 = .{ struct {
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
        const selected = alias;
    };
}.start, 29 };

pub const case_196 = .{ struct {
    const Errors = struct {
        const Failure = error{Stopped};
    };
    fn Box(comptime T: type) type {
        return struct {
            const Self = @This();
            const Fail = Errors.Failure;
            value: T,
            fn check(self: *Self) Fail!void {
                if (self.value == 13) return error.Stopped;
            }
        };
    }
    pub fn start() u8 {
        var box: Box(u8) = .{ .value = 13 };
        box.check() catch return 43;
        return 1;
    }
}.start, 43 };

pub const case_197 = .{ struct {
    const Result = union(enum) { empty, bytes: []const u8 };
    fn load(input: []const u8) error{Empty}!Result {
        if (input.len == 0) return error.Empty;
        return .{ .bytes = input };
    }
    fn read(first: bool) error{Empty}!u8 {
        const result = if (first) try load("!") else try load("\x09");
        return result.bytes[0];
    }
    pub fn start() u8 {
        return (read(true) catch return 0) + (read(false) catch return 0);
    }
}.start, 42 };

pub const case_198 = .{ struct {
    const Pool = struct {
        const Entry = packed struct(usize) {
            flags: u2,
            high: u62,
            fn next(self: Entry) ?*Entry {
                return @ptrFromInt(@as(usize, self.high) << 2);
            }
        };
    };
    const Thread = struct { free: ?*Pool.Entry, _: void align(8) = {} };
    fn pop(t: *Thread) ?*Pool.Entry {
        if (t.free) |ent| {
            t.free = ent.next();
            return ent;
        }
        return null;
    }
    pub fn start() u8 {
        const item: Pool.Entry = .{ .flags = 0, .high = 0 };
        if (item.next() != null) return 4;
        var end: usize = 0;
        var data: usize = @intFromPtr(&end) | 3;
        var address: usize = @intFromPtr(&data);
        const t: *Thread = @ptrFromInt(@intFromPtr(&address));
        if (@intFromPtr(pop(t)) != @intFromPtr(&data)) return 1;
        if (@intFromPtr(pop(t)) != @intFromPtr(&end)) return 2;
        if (pop(t) != null) return 3;
        return 42;
    }
}.start, 42 };

pub const case_199 = .{ struct {
    fn f(n: u32, stop: u32) u32 {
        var j: u32 = 0;
        var s: u32 = 0;
        while (j < n and b: {
            j += 3;
            break :b j != 30;
        }) {
            if (j == stop) break;
            s += 1;
        }
        return s * 100 + j;
    }
    fn g(n: u32) u32 {
        var j: u32 = 0;
        var t: u32 = 0;
        for (0..n) |_| {
            if (t < 10 and b: {
                j += 1;
                break :b j % 2 == 0;
            }) t += 5;
            while (b: {
                j += 1;
                break :b j % 3 != 0;
            }) t += 1;
        }
        return t * 100 + j;
    }
    pub fn start() u8 {
        if (f(0, 1) != 0) return 1;
        if (f(20, 9) != 209) return 2;
        return @intCast(g(1) - 61);
    }
}.start, 42 };

pub const case_200 = .{ struct {
    const Item = struct { n: u8 };
    const E = error{Bad};
    fn load(n: u8) E!Item {
        if (n == 0) return error.Bad;
        return .{ .n = n };
    }
    fn add(out: *u8, n: u8) void {
        out.* += n;
    }
    fn choose(b: bool, out: *u8, n: u8) u8 {
        const result = if (b) blk: {
            var x = n;
            defer add(out, x);
            x += 1;
            break :blk load(x);
        } else blk: {
            const x = n;
            defer add(out, 7);
            break :blk load(x);
        };
        const item = result catch return 99;
        return item.n;
    }
    pub fn start() u8 {
        var out: u8 = 0;
        if (choose(true, &out, 4) != 5 or out != 5) return 1;
        if (choose(false, &out, 2) != 2 or out != 12) return 2;
        if (choose(false, &out, 0) != 99 or out != 19) return 3;
        return 42;
    }
}.start, 42 };

pub const case_201 = .{ struct {
    const Types = struct {
        const Item = struct { value: u32 };
    };
    const Ptr = if (Types.Item == noreturn) noreturn else *const Types.Item;
    const U = union(enum) { empty, item: Ptr };
    fn wrap(x: *const Types.Item) U {
        return .{ .item = x };
    }
    pub fn start() u32 {
        const x = Types.Item{ .value = 42 };
        const u = wrap(&x);
        if (@sizeOf(U) != 16 or @alignOf(U) != 8) return 1;
        return switch (u) {
            .item => |p| p.value,
            .empty => 0,
        };
    }
}.start, 42 };

pub const case_202 = .{ struct {
    const Value = union(enum) { none, n: usize, bytes: []const u8 };
    fn number() ?Value {
        return .{ .n = 42 };
    }
    fn next(i: anytype, input: Value) error{Bad}!?Value {
        if (i < 3) return null;
        var v = input;
        if (i == 3) v = number().?;
        return v;
    }
    fn parse() error{Bad}!Value {
        var i: usize = 0;
        while (i < 5) : (i += 1) {
            return try next(i, Value{ .bytes = "abc" }) orelse continue;
        }
        return .none;
    }
    pub fn start() usize {
        const value = parse() catch return 0;
        return value.n;
    }
}.start, 42 };

pub const case_203 = .{ struct {
    noinline fn check(comptime T: type, x: T, y: T) u8 {
        if ((x & y) != 112091630394352483958813044210103493120) return 1;
        if ((x | y) != 680388193012633093199493705467518958266) return 2;
        if ((113427455640312821160607117168492587690 ^ x) != 568296562618280609240680661257415465146) return 3;
        if (~x != 1512366075204170929049582354406559215) return 4;
        if (~y != 567137278201564105766142097695043835221) return 5;
        return 42;
    }
    fn known(comptime T: type, comptime x: T, comptime y: T) u8 {
        if (~y != 567137278201564105766142097695043835221) return 6;
        if ((x & y) != 112091630394352483958813044210103493120) return 7;
        if ((x | y) != 680388193012633093199493705467518958266) return 8;
        if ((x ^ y) != 568296562618280609240680661257415465146) return 9;
        if (~x != 1512366075204170929049582354406559215) return 10;
        return check(T, x, y);
    }
    pub fn start() u8 {
        return known(u129, 679052367766672755997699632509129863696, 113427455640312821160607117168492587690);
    }
}.start, 42 };

pub const case_204 = .{ struct {
    pub fn start() u8 {
        var total: u8 = 0;
        for ([_][3]u256{ .{ 1, 2 << 200, 3 }, .{ 4, 5 << 200, 6 } }) |row| {
            if (@TypeOf(row) != [3]u256) return 1;
            total *= 6;
            total += @truncate(row[0]);
            total += @truncate(row[1] >> 200);
            total += @truncate(row[2]);
        }
        return total;
    }
}.start, 51 };

pub const case_205 = .{ struct {
    fn consume(_: void, _: void, _: void) void {}
    pub fn start() u8 {
        var a = [4]u8{ 1, 2, 3, 4 };
        var b = [4]u8{ 10, 20, 30, 40 };
        consume(@memset(a[1..3], 7), @memcpy(&b, &a), @memmove(b[1..4], b[0..3]));
        return b[0] + 2 * b[1] + 3 * b[2] + 4 * b[3];
    }
}.start, 52 };

pub const case_206 = .{ struct {
    const Buffer = struct {
        bytes: []u8,
        end: usize = 0,
        fn put(self: *@This(), byte: u8) void {
            self.bytes[self.end] = byte;
            self.end += 1;
        }
    };
    fn init(bytes: []u8) Buffer {
        return .{ .bytes = bytes };
    }
    pub fn main() usize {
        var a = [_]u8{ 3, 5, 7, 9 };
        const original = init(a[1..3]);
        var b: Buffer = original;
        var c = original;
        c.put(13);
        if (original.bytes[0] != 13) return 1;
        b.put(11);
        b.put(17);
        if (original.end != 0 or c.end != 1) return 2;
        return a[0] + a[1] + a[2] + a[3] + b.end;
    }
}.main, 42 };

pub const case_207 = .{ struct {
    const V = union(enum) { none, int: u8, arr: []const V };
    fn pick(a: []const V) u8 {
        const r: V = blk: {
            break :blk switch (a[0]) {
                .int => a[0],
                else => break :blk .none,
            };
        };
        return switch (r) {
            .int => |n| n,
            else => 9,
        };
    }
    pub fn start() u8 {
        if (pick(&.{.none}) != 9) return 1;
        return pick(&.{.{ .int = 42 }});
    }
}.start, 42 };

pub const case_208 = .{ struct {
    const R = struct { n: u8 };
    pub fn start() u8 {
        return @sizeOf(R);
    }
}.start, 1 };

pub const case_209 = .{ struct {
    var calls: u8 = 0;
    var exits: u8 = 0;
    fn next(x: u8) ?u8 {
        calls += 1;
        if (x == 'x') return null;
        return 7;
    }
    fn finish() void {
        exits += 1;
    }
    inline fn fold(bytes: []const u8) u8 {
        defer finish();
        var sum: u8 = 0;
        for (bytes) |x| {
            if (x == '_') {
                sum += 1;
            } else {
                sum += next(x) orelse return sum;
            }
        }
        return sum;
    }
    pub fn start() u8 {
        const n = fold("a_bxc");
        return n + calls * 10 + exits;
    }
}.start, 46 };

pub const case_210 = .{ struct {
    fn select(comptime pairs: anytype) u8 {
        var keys: [pairs.len][]const u8 = undefined;
        inline for (pairs, 0..) |pair, i| keys[i] = pair[0];
        if (pairs[0][0].len != 3 or keys[0][1] != 0 or keys[0][2] != 255) return 1;
        return keys[1][0] - 'o' + pairs[0][1];
    }
    pub fn start() u8 {
        return comptime select(.{ .{ &.{ 'c', 0, 255 }, 42 }, .{ "ox", 7 } });
    }
}.start, 42 };

pub const case_211 = .{ struct {
    const Format = enum { rgb, rgba };
    const Pixel = packed struct(u8) {
        r: u8,
        pub const format: Format = .rgb;
    };
    fn check(comptime T: type) u8 {
        return switch (T.format) {
            .rgba => 42,
            else => 1,
        };
    }
    pub fn start() u8 {
        return check(Pixel);
    }
}.start, 1 };

pub const case_212 = .{ struct {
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
}.equal, 111 };

pub const case_213 = .{ struct {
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
    const choose = false;
}.start, 11 };

pub const case_214 = .{ struct {
    fn pick(x: f80) u8 {
        const y, const i: ?usize = pair: {
            if (x < 4) {
                if (x < 1) return 31;
                break :pair .{ x, null };
            } else {
                const z = x + 2;
                if (z < 8) {
                    break :pair .{ z, 0 };
                } else {
                    break :pair .{ z * 2, 3 };
                }
            }
        };
        const n: u8 = @intFromFloat(y);
        if (i) |idx| return n + @as(u8, @intCast(idx));
        return n + 10;
    }
    pub fn start() u8 {
        return pick(0) + pick(2) + pick(4) + pick(6);
    }
}.start, 68 };

pub const case_215 = .{ struct {
    const Ops = struct { read: *const fn (?*anyopaque, *const Name, Options) Error!Result };
    const Handle = struct { ctx: ?*anyopaque, ops: *const Ops };
    const Options = struct { bias: u32, pad: u32 };
    const Error = error{ Bad, Other };
    const Result = struct { value: u32, pad: u32 };
    const Name = struct {
        bytes: [4]u8,
        fn read(n: *const Name, h: Handle, options: Options) Error!Result {
            return h.ops.read(h.ctx, n, options);
        }
    };
    fn make(p: *anyopaque) Handle {
        return .{ .ctx = p, .ops = &.{ .read = read } };
    }
    fn run(h: Handle) u32 {
        const n: Name = .{ .bytes = .{ 40, 0, 0, 0 } };
        const result = n.read(h, .{ .bias = 2, .pad = 0 }) catch return 0;
        return result.value;
    }
    pub fn start() u32 {
        var saved: usize = 0;
        return invoke(&saved);
    }
    fn invoke(p: *anyopaque) u32 {
        return run(make(p));
    }
    fn read(ctx: ?*anyopaque, n: *const Name, options: Options) Error!Result {
        const saved: *usize = @ptrCast(@alignCast(ctx.?));
        saved.* = 2;
        return .{ .value = n.bytes[0] + options.bias, .pad = 0 };
    }
}.start, 42 };

pub const case_216 = .{ struct {
    const enabled = true;
    inline fn stop() noreturn {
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

pub const case_217 = .{ struct {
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

pub const case_218 = .{ struct {
    pub fn start() u8 {
        return 1;
    }
    comptime {
        const T = struct { a: u16, b: u16 };
        var arr: [2]T = .{ .{ .a = 1, .b = 2 }, .{ .a = 3, .b = 4 } };
        const bytes: [*]align(2) u8 = @ptrCast(&arr);
        const view: *T = @ptrCast(bytes + 4);
        if (view.a != 3) unreachable;
    }
}.start, 1 };

pub const case_219 = .{ struct {
    fn step(bad: bool, n: *u32) !void {
        n.* += 1;
        if (bad) return error.Bad;
    }
    inline fn pick(first: bool, bad: bool, x: []const u8, y: []const u8, n: *u32) !u32 {
        const bytes: []const u8 = out: {
            if (first) {
                break :out x;
            }
            try step(bad, n);
            break :out y;
        };
        n.* += 10;
        return bytes[0] + @as(u32, @intCast(bytes.len));
    }
    fn call(first: bool, bad: bool, n: *u32) u32 {
        return pick(first, bad, "a", "xyz", n) catch 7;
    }
    pub fn start() u32 {
        var n: u32 = 0;
        const a = call(true, true, &n);
        const b = call(false, false, &n);
        const c = call(false, true, &n);
        return a * 10 + b + c + n;
    }
}.start, 1132 };

pub const case_220 = .{ struct {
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
                return self.x + a + b;
            }
        };
    }
}.answer, 42 };

pub const case_221 = .{ struct {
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
        return run(0);
    }
}.start, 8 };

pub const case_222 = .{ struct {
    fn read(p: *const u32) u32 {
        return p.*;
    }
    pub fn main() u32 {
        var a = [_]u8{ 13, 2, 3, 4, 5, 7 };
        const bytes: []u8 = a[1..5];
        const words: [*]align(1) u32 = @ptrCast(bytes);
        words[0] +%= 0x8395a7b9;
        if (a[0] != 13 or a[5] != 7) return 0;
        return @as(u32, a[1]) | (@as(u32, a[2]) << 8) | (@as(u32, a[3]) << 16) | (@as(u32, a[4]) << 24);
    }
}.main, 2291772091 };

pub const case_223 = .{ struct {
    fn scan(bytes: []const u8) u8 {
        var total: u8 = 0;
        for (bytes) |c| {
            const n = switch (c) {
                '0'...'9' => |d| d - '0',
                '+' => {
                    total += 10;
                    continue;
                },
                '!' => return total,
                else => {
                    total += 20;
                    continue;
                },
            };
            total += n;
        }
        return 0;
    }
    pub fn start() u8 {
        return scan("5+x7!8");
    }
}.start, 42 };

pub const case_224 = .{ struct {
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
}.missing, 2 };

pub const case_225 = .{ struct {
    const U = union(enum) { text: []const u8, data: struct { name: []const u8 } };
    const Row = struct { n: u8, value: U };
    fn read(bytes: []u8) u8 {
        const rows: []Row = @ptrCast(@alignCast(bytes));
        return rows[0].n;
    }
    pub fn start() u8 {
        var bytes: [32]u8 align(8) = undefined;
        @memset(&bytes, 42);
        return read(&bytes);
    }
}.start, 42 };

pub const case_226 = .{ struct {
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
        run(1, 0) catch return 818;
        return count;
    }
}.start, 42 };

pub const case_227 = .{ struct {
    fn count(x: anytype, y: anytype) usize {
        return 10 * x.len + y.len;
    }
    pub fn start() usize {
        return count(.{4}, .{5});
    }
}.start, 11 };

pub const case_228 = .{ struct {
    const Loc = struct { start: u32, end: u32 };
    const Node = struct { loc: Loc = undefined, index: u32, next: u32 = 0, tag: enum(u8) { a, b } = .a };
    const Event = union(enum) { exit: *const Node, done };
    const Ast = struct { nodes: []const Node };
    fn dist(ast: Ast, event: Event) u8 {
        switch (event) {
            .exit => |node| return @intCast(node - ast.nodes.ptr),
            .done => return 0,
        }
    }
    pub fn start() u8 {
        const nodes = [_]Node{ .{ .index = 5 }, .{ .index = 6 }, .{ .index = 7 } };
        return 40 + dist(.{ .nodes = &nodes }, .{ .exit = &nodes[2] });
    }
}.start, 42 };

pub const case_229 = .{ struct {
    const Word = u8;
    const A = enum(u8) { first, second };
    const B = enum(u8) { first, second };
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
}.start, 1 };

pub const case_230 = .{ struct {
    const State = union(enum) { empty, value: u32 };
    fn update(s: *State) void {
        var i: u32 = 0;
        while (i < 3) : (i += 1) {
            defer switch (s.*) {
                .value => |*v| v.* = v.* + i,
                else => {},
            };
            if (i == 1) continue;
        }
    }
    pub fn start() u32 {
        var s: State = .{ .value = 39 };
        update(&s);
        return s.value;
    }
}.start, 42 };

pub const case_231 = .{ struct {
    const Family = enum { bad, good };
    const Arch = enum {
        first,
        second,
        inline fn family(a: Arch) Family {
            return switch (a) {
                .first => .good,
                .second => .bad,
            };
        }
    };
    fn load(x: *const usize, _: usize) usize {
        return x.*;
    }
    fn run(count: usize) usize {
        @setEvalBranchQuota(100000);
        var x: usize = 0;
        for (0..count) |n| x = load(&x, n);
        return x;
    }
    fn read(a: Arch) usize {
        return switch (a.family()) {
            .good => 42,
            .bad => comptime run(8200),
        };
    }
    pub fn start() usize {
        return comptime read(.first);
    }
}.start, 42 };

pub const case_232 = .{ struct {
    const Width = u16;
    const U = union(enum) {
        data: Word,
        end,
        const Word = Width;
    };
    pub fn start() u16 {
        return read();
    }
    fn read() u16 {
        const v = U{ .data = 300 };
        return v.data;
    }
}.start, 300 };

pub const case_233 = .{ struct {
    const Identifier = union(enum) { number: i64, string: []const u8 };
    const Rpc = union(enum) {
        request: ID,
        other,
        pub const ID = Identifier;
    };
    pub fn start() u8 {
        var id: ?Rpc.ID = null;
        if (id != null) return 1;
        id = .{ .number = 42 };
        const first = id orelse return 2;
        id = null;
        if (id != null) return 3;
        return @intCast(first.number);
    }
}.start, 42 };

pub const case_234 = .{ struct {
    fn reverse(comptime T: type, p: *T) void {
        const bits: u32 = @bitCast(p.*);
        p.* = @bitCast(@byteSwap(bits));
    }
    pub fn start() u32 {
        var x: f32 = @bitCast(@as(u32, 0x41234567));
        reverse(f32, &x);
        return @bitCast(x);
    }
}.start, 1732584257 };

pub const case_235 = .{ struct {
    fn foo() callconv(.avr_signal) void {}
    pub fn start() u8 {
        return 42;
    }
}.start, 42 };

pub const case_236 = .{ struct {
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
        var p: ?*const Make(u8) = &a;
        var q: ?*const Other(u8) = &b;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_237 = .{ struct {
    const Item = packed struct(u16) { value: u12, bits: u4 };
    pub fn start() u8 {
        var rows: [2][3]Item = undefined;
        rows[0][2] = .{ .value = 37, .bits = 1 };
        rows[1][0] = .{ .value = 99, .bits = 5 };
        rows[1][1] = rows[0][2];
        return @intCast(rows[1][1].value + rows[1][0].bits);
    }
}.start, 42 };

pub const case_238 = .{ struct {
    const I = enum(u8) {
        byte,
        pub const Literal = i130;
        pub fn fits(t: I, value: Literal) bool {
            return t == .byte and value >= 0 and value < 256;
        }
    };
    pub fn start() u8 {
        return if (I.byte.fits(42)) 42 else 0;
    }
}.start, 42 };

pub const case_239 = .{ struct {
    fn add(a: u8, b: u8) u8 {
        return a + b;
    }
    fn dispatch(comptime T: type, args: anytype) u8 {
        return switch (@typeInfo(T)) {
            .int => @call(.auto, add, .{@as(u8, 40)} ++ args),
            else => 0,
        };
    }
    pub fn start() u8 {
        return dispatch(u8, .{@as(u8, 2)});
    }
}.start, 42 };

pub const case_240 = .{ struct {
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
        return switch (v) {
            .data => |n| n,
            else => 0,
        };
    }
}.start, 37 };

pub const case_241 = .{ struct {
    const View = struct { bytes: []const u8, n: u8 };
    pub fn start() u8 {
        var v = View{ .bytes = "!", .n = 0 };
        run(&v, "#");
        return v.n + v.bytes[0];
    }
    fn run(v: *View, keep: []const u8) void {
        var local = [_]u8{ 1, 7 };
        v.bytes = keep;
        read(v, &local);
    }
    inline fn read(v: *View, bytes: []const u8) void {
        helper(v, bytes);
    }
    fn helper(v: *View, bytes: []const u8) void {
        v.n = bytes[0];
    }
}.start, 36 };

pub const case_242 = .{ struct {
    fn Future(T: type) type {
        return struct { id: usize, result: T };
    }
    fn Loop(T: type) type {
        return struct { event: T, thread: ?Future(void) = null };
    }
    pub fn start() usize {
        const loop: Loop(u8) = .{ .event = 18 };
        return @sizeOf(@TypeOf(loop)) + loop.event;
    }
}.start, 42 };

pub const case_243 = .{ struct {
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
        const n = fold(i8, "\x01\x03\x00", true) catch |e| {
            if (e == error.Bad) return 1;
            return 2;
        };
        return @bitCast(n);
    }
}.start, 2 };

pub const case_244 = .{ struct {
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
                n *= 2;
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
}.start, 4 };

pub const case_245 = .{ struct {
    const S = struct { a: u8 };
    pub fn start() u8 {
        if (false) {
            var x: S = .{ .a = 1 };
            _ = @cmpxchgStrong(S, &x, .{ .a = 1 }, .{ .a = 2 }, .seq_cst, .seq_cst);
        }
        var y: u8 = 5;
        _ = @cmpxchgStrong(u8, &y, 5, 42, .seq_cst, .seq_cst);
        return y;
    }
}.start, 42 };

pub const case_246 = .{ struct {
    const H = struct { n: u32 };
    const U = union(enum) { none, wide: [3]u64, n: u32 };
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

pub const case_247 = .{ struct {
    fn read(p: [*c]const u16) u16 {
        if (null == p) return 3;
        return p[0];
    }
    pub fn start() u16 {
        var a = [_]u16{ 11, 22 };
        const p: [*c]u16 = &a;
        p[1] = 39;
        const q: [*c]u16 = null;
        if (q != null or p == null) return 1;
        return read(&a[1]) + read(q);
    }
}.start, 42 };

pub const case_248 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { data: T };
    }
    fn wrap(paths: []const []const u8) Box([]const []const u8) {
        return .{ .data = paths };
    }
    pub fn start() u8 {
        return wrap(&.{ "abc", "*" }).data[1][0];
    }
}.start, 42 };

pub const case_249 = .{ struct {
    const Packet = extern struct {
        bits: packed struct(u8) { status: Status, _: u6 = 0 },
        const Status = enum(u2) { idle, busy };
    };
    comptime {
        const Bits = @typeInfo(Packet).@"struct".field_types[0];
        if (@bitSizeOf(Bits) != 8) @compileError("bad size");
    }
    pub fn start() u8 {
        return @sizeOf(Packet);
    }
}.start, 1 };

pub const case_250 = .{ struct {
    const R = struct { n: u8, inner: struct { v: u8 } };
    fn run(count: u8) u8 {
        var i: u8 = 0;
        var sum: u8 = 0;
        while (i < count) : (i += 1) {
            switch (i) {
                100 => return 0,
                else => {
                    const r: R = .{ .n = i, .inner = .{ .v = 13 } };
                    sum += r.n + r.inner.v;
                },
            }
        }
        return sum;
    }
    pub fn probe() u8 {
        return run(3);
    }
}.probe, 42 };

pub const case_251 = .{ struct {
    const amount: usize = 567;
    const R = struct { p: *const usize = &amount };
    fn reset(r: *R) void {
        const info = @typeInfo(R).@"struct";
        if (info.field_attrs[0].defaultValue(info.field_types[0])) |p| r.p = p;
    }
    pub fn start() usize {
        const info = @typeInfo(R).@"struct";
        const p = info.field_attrs[0].defaultValue(info.field_types[0]) orelse return 1;
        const r = R{};
        if (r.p != p or p != &amount) return 2;
        var dest: R = undefined;
        reset(&dest);
        return dest.p.*;
    }
}.start, 567 };

pub const case_252 = .{ struct {
    inline fn hasFn(comptime T: type, comptime name: []const u8) bool {
        if (!@hasDecl(T, name)) return false;
        return @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
    }
    fn parse(comptime T: type, n: u8) u8 {
        if (hasFn(T, "jsonParse")) return T.jsonParse(n);
        return n;
    }
    const Config = struct {};
    pub fn start() u8 {
        return comptime parse(Config, 17);
    }
}.start, 17 };

pub const case_253 = .{ struct {
    const T = extern struct {
        x: ?[*]u8,
    };
    pub fn start() usize {
        return @sizeOf(T);
    }
}.start, 8 };

pub const case_254 = .{ struct {
    fn code(err: anyerror) u8 {
        return if (err == error.Closed) 31 else if (err == error.Other) 12 else 0;
    }
    fn map(err: anyerror) u8 {
        return code(if (err == error.Canceled) error.Closed else err);
    }
    pub fn start() u8 {
        return map(error.Canceled) + map(error.Other);
    }
}.start, 43 };

pub const case_255 = .{ struct {
    const A = enum(u8) { first = 7, last = 35 };
    const B = enum(u8) { first = 7, last = 35 };
    const Alias = A;
    pub fn start() u8 {
        var item: Alias = undefined;
        item = A.last;
        return @backingInt(item);
    }
}.start, 35 };

pub const case_256 = .{ struct {
    fn read(x: anytype) u8 {
        const r = x catch return 42;
        return r.n;
    }
    pub fn start() u8 {
        const E = error{A};
        const R = struct { n: u8 };
        const x: error{A}!R = E.A;
        return read(x);
    }
}.start, 42 };

pub const case_257 = .{ struct {
    fn sum(x: u16, w: [2]u16) u16 {
        var t: [2][2]u16 = .{ .{ 1, 2 }, .{ 2, 3 } };
        var n: u16 = 1;
        for (t) |row| {
            n = n * 4 + row[0];
            t = .{ .{ x, x }, .{ x, x } };
        }
        return n + t[1][0] * 5 - (w[0] + x) / 2;
    }
    pub fn start() u16 {
        return sum(5, .{ 5, 5 });
    }
}.start, 42 };

pub const case_258 = .{ struct {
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
    pub fn start() i32 {
        const E = enum(i4) { a = 4, b = 6, c = 2 };
        var value: bool = false;
        _ = &value;
        const array = build(E, bool, true, 4, .{ .a = true, .b = value });
        return if (array[4] and !array[6] and array[2] and array[0]) 42 else 1;
    }
}.start, 42 };

pub const case_259 = .{ struct {
    const A = u5;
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
}.start, 42 };

pub const case_260 = .{ struct {
    const State = struct { ptr: *anyopaque, n: u8 };
    const Outer = struct { child: State = .{ .ptr = undefined, .n = 1 } };
    fn wrap(x: State) Outer {
        return .{ .child = x };
    }
    pub fn start() u8 {
        var n: u8 = 0;
        return wrap(.{ .ptr = &n, .n = 42 }).child.n;
    }
}.start, 42 };

pub const case_261 = .{ struct {
    fn f(x: u65) u32 {
        return @truncate(x);
    }
    pub fn start() u32 {
        return f(1);
    }
}.start, 1 };

pub const case_262 = .{ struct {
    const Extra = union(enum) { raw: []const u8, encoded: []const u8 };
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

pub const case_263 = .{ struct {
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
        const r = R{ .ops = &.{} };
        return r.ops.cb(&out);
    }
}.start, 7 };

pub const case_264 = .{ struct {
    const Mode = enum { skip, take };
    fn fill(comptime mode: Mode) u8 {
        var slot: u8 = 9;
        inline for (0..1) |_| {
            slot = switch (mode) {
                .skip => continue,
                .take => 30,
            };
            slot += 3;
        }
        return slot;
    }
    pub fn start() u8 {
        return fill(.skip) + fill(.take);
    }
}.start, 42 };

pub const case_265 = .{ struct {
    pub fn start() u8 {
        return adjust(10, .pos) + adjust(8, .neg);
    }
    fn adjust(x: u8, comptime sign: enum { pos, neg }) u8 {
        if (sign == .neg) return x - 3;
        return x + 1;
    }
}.start, 16 };

pub const case_266 = .{ struct {
    pub fn start() u8 {
        const Item = struct { x: u32 };
        const Scope = struct {
            fn run() u8 {
                const Batch = struct { items: [@sizeOf(Item)]Item };
                const b = Batch{ .items = undefined };
                return @sizeOf(Batch) + b.items.len;
            }
        };
        return Scope.run();
    }
}.start, 20 };

pub const case_267 = .{ struct {
    const Tag = enum(u4) { a, b, c };
    const Idx = enum(u32) { root, _ };
    const Scope = struct {
        const Data = packed union(u32) { ast_node: Idx, tok: u32 };
        data: packed struct(u64) { tag: Tag, x: bool, y: bool, _: u26 = undefined, data: Data },
        loc: u32,
    };
    fn begin(out: *Scope, tag: Tag, data: Scope.Data, loc: u32) void {
        out.* = .{ .data = .{ .tag = tag, .x = true, .y = false, .data = data }, .loc = loc };
    }
    fn go(out: *Scope, n: Idx) void {
        begin(out, .c, .{ .ast_node = n }, 7);
    }
    pub fn start() u8 {
        var s: Scope = undefined;
        go(&s, @fromBackingInt(9));
        if (s.data.tag != .c or !s.data.x or s.data.y or @backingInt(s.data.data.ast_node) != 9) return 1;
        begin(&s, .b, .{ .tok = 30 }, 5);
        return @intCast(s.data.data.tok + s.loc + 7);
    }
}.start, 42 };

pub const case_268 = .{ struct {
    fn choose(v: ?u8, cancel: bool) u8 {
        fallback: {
            const n: u8, var owned: bool = pair: {
                if (v) |x| break :pair .{ x, false };
                if (cancel) break :fallback;
                break :pair .{ 17, true };
            };
            if (owned) {
                owned = false;
                return n + 1;
            }
            return n;
        }
        return 3;
    }
    pub fn start() u8 {
        return choose(21, true) + choose(null, true) + choose(null, false);
    }
}.start, 42 };

pub const case_269 = .{ struct {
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
        var p: ?*Make(u8) = null;
        var q: ?*Make(i8) = null;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_270 = .{ struct {
    fn Box(comptime V: type) type {
        return struct {
            inline fn read() usize {
                comptime {
                    const names = @typeInfo(V).@"enum".field_names;
                    var n: usize = 0;
                    for (names) |name| n = n * 10 + name.len;
                    return n;
                }
            }
        };
    }
    pub fn start() usize {
        const E = @Enum(u8, .exhaustive, &.{ "red", "green", "blue" }, &.{ 3, 7, 12 });
        return Box(E).read();
    }
}.start, 354 };

pub const case_271 = .{ struct {
    fn tail(comptime E: type, tags: []const E) []const E {
        return tags[1..];
    }
    pub fn start() u8 {
        const E = enum(u16) { a = 511, b = 42 };
        const tags = tail(E, &.{ .a, .b });
        return if (tags.len == 1 and tags[0] == E.b) 42 else 1;
    }
}.start, 42 };

pub const case_272 = .{ struct {
    const A = struct { x: u8 };
    const U = union(enum) { v: u8, none };
    fn Func(comptime T: type, comptime S: type) type {
        const E = error{Bad};
        return *const fn (v: S, a: A) E!T;
    }
    fn Box(comptime T: type) type {
        return struct {
            pub const Value = T;
            n: u32,
        };
    }
    pub fn start() u8 {
        const F = Func(U, *A);
        const G = Func(u8, u16);
        const B = Box(F);
        const C = Box(G);
        if (B == C) return 1;
        if (B != Box(Func(U, *A))) return 2;
        return @sizeOf(B.Value) + @sizeOf(C.Value) + 26;
    }
}.start, 42 };

pub const case_273 = .{ struct {
    const R = struct {
        a: u8,
        fn make(x: u8) anyerror!?anyerror!@This() {
            if (x == 0) return error.No;
            if (x == 1) return null;
            if (x == 2) return @This(){ .a = 7 };
            return .{ .a = x };
        }
    };
    fn bytes() ?anyerror![2]u8 {
        return .{ 3, 5 };
    }
    fn read(x: u8) !u8 {
        const r = try (try R.make(x)).?;
        const b = try bytes().?;
        return r.a + b[1];
    }
    pub fn start() u8 {
        const absent = R.make(1) catch return 99;
        if (absent != null) return 98;
        const a = read(0) catch 10;
        const b = read(2) catch return 97;
        const c = read(15) catch return 96;
        return a + b + c;
    }
}.start, 42 };

pub const case_274 = .{ struct {
    fn check(p: [*]align(1) u64, i: usize, comptime P: type) usize {
        if (@TypeOf(&p[1]) != *align(1) u64) return 1;
        if (@TypeOf(&p[i]) != P) return 2;
        return @intFromPtr(&p[i]) - @intFromPtr(p);
    }
    pub fn start() usize {
        var buf: [4]u64 align(1) = undefined;
        return check(&buf, 3, *align(1) u64);
    }
}.start, 24 };

pub const case_275 = .{ struct {
    const Point = struct { x: u32, y: u32 };
    fn read(i: anytype, rows: []const []const Point) u32 {
        return rows[i][1].y;
    }
    fn draw(points: []const Point) u32 {
        return read(@as(usize, 0), &[_][]const Point{points});
    }
    pub fn start() u32 {
        return draw(&[_]Point{ .{ .x = 1, .y = 2 }, .{ .x = 3, .y = 42 } });
    }
}.start, 42 };

pub const case_276 = .{ struct {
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

pub const case_277 = .{ struct {
    var n: i32 = 42;
    var a: [1]*i32 = undefined;
    fn get(comptime T: type) error{Bad}![]T {
        return a[0..];
    }
    pub fn start() u8 {
        const xs = get(*i32) catch return 1;
        xs[0] = &n;
        return @intCast(xs[0].*);
    }
}.start, 42 };

pub const case_278 = .{ struct {
    const State = struct { max: u32 };
    inline fn size() usize {
        comptime {
            var state: State = undefined;
            state.max = 1;
            state.max = 3;
            state.max = if (state.max == 3) 5 else 8;
            return @sizeOf([state.max + 1]u32);
        }
    }
    pub fn start() usize {
        return size();
    }
}.start, 24 };

pub const case_279 = .{ struct {
    fn Row(comptime n: usize) type {
        return struct { data: [n]u8 };
    }
    fn read(row: ?Row(3)) u8 {
        if (row) |r| return r.data[2];
        return 5;
    }
    fn forward(comptime n: usize, row: ?Row(n)) u8 {
        return read(row);
    }
    pub fn start() u8 {
        return forward(3, null) + forward(3, .{ .data = .{ 1, 2, 37 } });
    }
}.start, 42 };

pub const case_280 = .{ struct {
    const Handle = struct { ctx: ?*anyopaque };
    const Source = struct { bytes: []const u8 };
    const Result = struct { bytes: []const u8, count: u8 };
    var saved: []const u8 = "";
    pub fn start() u8 {
        const out = make(.{ .ctx = null }, .{ .bytes = "!" }) catch return 1;
        return out.bytes[0] + out.count;
    }
    fn make(h: Handle, incoming: Source) error{Bad}!Result {
        var data = [_]u8{ 5, 9 };
        const src = Source{ .bytes = &data };
        return try combine(h, src, incoming);
    }
    inline fn combine(h: Handle, local: Source, other: Source) error{Bad}!Result {
        if (h.ctx != null) return error.Bad;
        return .{ .bytes = view(local, other), .count = local.bytes[1] };
    }
    fn view(local: Source, other: Source) []const u8 {
        _ = local;
        return other.bytes;
    }
}.start, 42 };

pub const case_281 = .{ struct {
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
        T = u32;
        if (*Old != *u8 or U != u8 or Middle != u16) return 2;
        return @sizeOf(p.*);
    }
}.start, 4 };

pub const case_282 = .{ struct {
    const A = struct { items: []const union(enum) { n: u8, b: bool }, save: ?bool = null };
    const B = struct { n: u32 = 7, save: ?bool = null };
    const U = union(enum) { a: A, b: B };
    const Status = enum { off, on };
    const C = struct { x: ?U = null };
    fn check(c: C) u8 {
        var state: Status = .off;
        if (c.x) |u| switch (u) {
            inline .a, .b => |options| {
                state = if (options.save orelse false) .on else .off;
            },
        };
        return if (state == .on) 40 else 2;
    }
    pub fn start() u8 {
        return check(.{}) + check(.{ .x = .{ .b = .{ .save = true } } });
    }
}.start, 42 };

pub const case_283 = .{ struct {
    const Choice = union(enum) { left, right, other: []u8 };
    pub fn start() u8 {
        var v: Choice = .left;
        var seen: u8 = 0;
        inline for (0..3) |_| {
            if (v == .right) seen += 1;
            inline for (0..1) |_| v = .right;
        }
        return if (v == .right) seen + 40 else 0;
    }
}.start, 42 };

pub const case_284 = .{ struct {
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
    const Kind = enum(u8) { first = 31, last = 7 };
    const Item = struct { n: u8 };
    const Index = enum(u8) { none = 255, _ };
    fn read(item: *Item, n: usize, kind: Kind, index: Index) u8 {
        return item.n + @as(u8, @intCast(n)) + @backingInt(kind) + @backingInt(index);
    }
    pub fn start() u8 {
        var item = Item{ .n = 2 };
        return run(read, .{ &item, 5, .last, @as(Index, @fromBackingInt(4)) });
    }
}.start, 18 };

pub const case_285 = .{ struct {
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
        var p: ?*Make(u8) = &a;
        var q: ?*Other(u8) = &b;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_286 = .{ struct {
    fn double(x: u8) u8 {
        return x * 2;
    }
    const Ops = struct {
        payload: []const u8,
        const Owner = @This();
        fn read() u8 {
            const Row = struct { n: u8 = 17 };
            const row = Row{};
            const bytes = [_]u8{ row.n, 1 };
            var n: u8 = @truncate(@as(u16, @bitCast(bytes)));
            @call(.always_inline, Owner.update, .{ u8, &n, double });
            return n;
        }
        fn update(comptime T: type, noalias p: *T, comptime op: fn (T) T) void {
            p.* = @call(.always_inline, op, .{p.*}) + 3;
        }
    };
    pub fn start() u8 {
        return Ops.read();
    }
}.start, 37 };

pub const case_287 = .{ struct {
    var saved: u8 = 0;
    fn save(x: u8) void {
        saved = x;
    }
    fn choose(n: u8) u8 {
        var total: u8 = 1;
        const a: u8, const b: u8 = pair: {
            var best: u8 = n;
            defer save(best);
            if (best < 10) best += 3;
            total += 4;
            break :pair .{ best, total };
        };
        return a + b + total + saved;
    }
    pub fn start() u8 {
        return choose(6);
    }
}.start, 28 };

pub const case_288 = .{ struct {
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
        return run("b");
    }
}.start, 105 };

pub const case_289 = .{ struct {
    const Item = struct {
        n: u8,
        fn make(n: u8) error{Empty}!Item {
            if (n == 0) return error.Empty;
            return .{ .n = n };
        }
        fn add(self: Item, other: Item) u8 {
            return self.n + other.n;
        }
    };
    const Store = struct {
        const base = Item.make(37) catch unreachable;
        fn read(item: Input) u8 {
            return base.add(item);
        }
    };
    pub fn start() u8 {
        return Store.read(.{ .n = 5 });
    }
    const Input = Item;
}.start, 42 };

pub const case_290 = .{ struct {
    const Mask = packed struct { a: bool = true, b: bool = true };
    const first: Mask = .{ .b = false };
    const Row = struct { name: []const u8, flags: Mask = .{} };
    const rows = [_]Row{ .{ .name = "ab" }, .{ .name = "c", .flags = first } };
    pub fn start() u8 {
        var n: u8 = 0;
        for (rows) |r| {
            if (r.flags.a) n += 20;
            if (r.flags.b) n += @intCast(r.name.len);
        }
        return n;
    }
}.start, 42 };

pub const case_291 = .{ struct {
    noinline fn relay(n: u8) !void {
        try run(n);
    }
    noinline fn run(n: u8) !void {
        if (n == 1) return error.Alpha;
        if (n == 2) return error.Zebra;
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
}.start, 36 };

pub const case_292 = .{ struct {
    fn View(comptime T: type) type {
        return struct { items: []const T };
    }
    pub fn start() u8 {
        const Item = struct { value: u8 };
        const data = [_]Item{ .{ .value = 13 }, .{ .value = 42 } };
        const view = View(Item){ .items = &data };
        return view.items[1].value;
    }
}.start, 42 };

pub const case_293 = .{ struct {
    const Cmd = struct {
        pad: u64,
        mode: Mode,
        const Mode = union(enum) { a: u8, b };
    };
    fn mutate(m: *Cmd.Mode) void {
        m.* = .{ .a = 42 };
    }
    fn update(cmd: *Cmd) void {
        mutate(&cmd.mode);
    }
    pub fn start() u8 {
        var cmd: Cmd = .{ .pad = 11, .mode = .b };
        update(&cmd);
        return if (cmd.pad == 11) cmd.mode.a else 1;
    }
}.start, 42 };

pub const case_294 = .{ struct {
    const Node = struct {
        const Parent = enum(u8) { unused = 254, none = 255, _ };
    };
    const State = struct { parents: [3]Node.Parent };
    var state: State = undefined;
    pub fn start() u8 {
        @memset(&state.parents, .unused);
        return if (state.parents[2] == .unused) 42 else 1;
    }
}.start, 42 };

pub const case_295 = .{ struct {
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
        const n = work(1) catch 8;
        if (events != 12346) return 0;
        return n;
    }
}.start, 17 };

pub const case_296 = .{ struct {
    const State = struct { n: u32 };
    const Slot = struct { item: *State };
    fn cleanup(ptr: anytype) void {
        if (@sizeOf(@TypeOf(ptr.*)) != 8) unreachable;
    }
    fn invoke(cb: *const fn (?*anyopaque) callconv(.c) ?*anyopaque, arg: ?*anyopaque) void {
        _ = cb(arg);
    }
    fn run(comptime f: anytype, args: anytype, ctx: *anyopaque) void {
        const Args = @TypeOf(args);
        const Instance = struct {
            fn entry(raw: ?*anyopaque) callconv(.c) ?*anyopaque {
                const ptr: *Args = @ptrCast(@alignCast(raw));
                defer cleanup(ptr);
                @call(.auto, f, ptr.*);
                return null;
            }
        };
        invoke(Instance.entry, ctx);
    }
    fn write(out: *State) void {
        out.n = 42;
    }
    pub fn start() u32 {
        var n = State{ .n = 0 };
        var slot = Slot{ .item = &n };
        run(write, .{&n}, &slot);
        return n.n;
    }
}.start, 42 };

pub const case_297 = .{ struct {
    fn pair(p: *const f32) u8 {
        const a = @as([*]const f32, @ptrCast(p));
        if (a[0] != 6.5 or a[1] != -3.25) return 0;
        return 42;
    }
    fn read(i: usize) u8 {
        const a = [_][3]f32{ .{ 1, 2, 3 }, .{ 4, 6.5, -3.25 } };
        return pair(&a[i][1]);
    }
    pub fn main() u8 {
        return read(1);
    }
}.main, 42 };

pub const case_298 = .{ struct {
    var calls: u8 = 0;
    var exits: u8 = 0;
    fn input() ?i32 {
        calls += 1;
        if (calls == 1) return -7;
        if (calls == 3) return 0;
        return null;
    }
    fn close() void {
        exits += 1;
    }
    fn bound() u8 {
        defer close();
        const fd = input() orelse return 2;
        return @intCast(fd + 10);
    }
    fn cast() u8 {
        defer close();
        return @intCast(input() orelse return 2);
    }
    pub fn start() u8 {
        if (bound() != 3 or bound() != 2) return 90;
        if (cast() != 0 or cast() != 2) return 91;
        if (calls != 4 or exits != 4) return 92;
        return 42;
    }
}.start, 42 };

pub const case_299 = .{ struct {
    fn Plain(comptime T: type) type {
        const info = @typeInfo(T).pointer;
        return @Pointer(.slice, info.attrs, info.child, null);
    }
    fn take(items: anytype) error{Bad}!@TypeOf(items) {
        return items;
    }
    fn view(items: anytype) error{Bad}!Plain(@TypeOf(items)) {
        return try take(items);
    }
    pub fn start() u8 {
        var n: u8 = 35;
        const slots = [_]*u8{ &n, &n };
        const s: []const *u8 = &slots;
        const result = view(s) catch return 1;
        result[1].* += 7;
        return n;
    }
}.start, 42 };

pub const case_300 = .{ struct {
    pub fn start() u8 {
        const x: f32 = @as(u32, 1);
        return @intFromBool(x == 0);
    }
}.start, 0 };

pub const case_301 = .{ struct {
    fn Bytes(comptime P: type) type {
        return *const [@sizeOf(@typeInfo(P).pointer.child)]u8;
    }
    fn view(p: anytype) Bytes(@TypeOf(p)) {
        return @ptrCast(p);
    }
    fn read(key: anytype) usize {
        const bytes = view(&key);
        return bytes.len + bytes[0] + 2 * bytes[1] + bytes[bytes.len - 1];
    }
    pub fn start() usize {
        const v: @Vector(4, u32) = .{ 0x0302, 5, 13, 0x07000000 };
        const p: *const [5]u8 = @ptrFromInt(0x0401);
        return read(v) + read(p);
    }
}.start, 48 };

pub const case_302 = .{ struct {
    const Item = struct { desc: []const u8 };
    const Table = struct {
        rows: [2]Item,
        pub fn init() Table {
            return .{ .rows = .{ .{ .desc = "ab" }, .{ .desc = "bz" } } };
        }
        pub fn get(self: Table) Item {
            return self.rows[1];
        }
    };
    const all: Table = .init();
    pub fn start() u8 {
        return all.get().desc[1];
    }
}.start, 122 };

pub const case_303 = .{ struct {
    fn load(x: *const usize, _: usize) usize {
        return x.*;
    }
    fn run(seed: usize) usize {
        var x = seed;
        for (0..350) |n| x = load(&x, n);
        return x;
    }
    const a = blk: {
        break :blk .{ .x = run(12) };
    };
    const b = blk: {
        break :blk .{ .x = run(13) };
    };
    const c = blk: {
        break :blk .{ .x = run(17) };
    };
    pub fn start() usize {
        return a.x + b.x + c.x;
    }
}.start, 42 };

pub const case_304 = .{ struct {
    const R = struct { name: ?[]const u8, id: u8, short: ?u8 = null };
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

pub const case_305 = .{ struct {
    fn bytes(x: anytype) [@typeInfo(@TypeOf(x)).int.bits / 3]u8 {
        return @splat(9);
    }
    pub fn start() usize {
        const a = bytes(@as(u8, 1));
        const b = bytes(@as(u16, 2));
        return a.len * 10 + b.len;
    }
}.start, 25 };

pub const case_306 = .{ struct {
    const R = struct { n: u8, text: []const u8 };
    const Handle = struct { ptr: *anyopaque };
    const Input = union(enum) { data: []const u8, done };
    pub fn start() u8 {
        var x: u8 = 3;
        return run(.{ .ptr = &x }) catch 0;
    }
    fn run(h: Handle) !u8 {
        var buf = [_]u8{18};
        var n: u8 = 0;
        for (0..2) |_| n += (try read(h, .{ .data = &buf })).n;
        return n;
    }
    fn read(h: Handle, input: Input) error{Bad}!R {
        return .{ .n = try number(h, input), .text = "ok" };
    }
    var saved: []const u8 = undefined;
    fn number(h: Handle, input: Input) error{Bad}!u8 {
        const p: *u8 = @ptrCast(h.ptr);
        return input.data[0] + p.*;
    }
}.start, 42 };

pub const case_307 = .{ struct {
    const Kind = enum(u8) {
        named = 2,
        _,
        fn make(n: u8) Kind {
            return @fromBackingInt(n);
        }
    };
    fn read(comptime k: Kind) u8 {
        return @backingInt(k);
    }
    fn forward(comptime k: ?Kind) u8 {
        const tag = k orelse return 3;
        return read(tag);
    }
    pub fn start() u8 {
        return forward(.make(11)) + forward(.make(26)) + forward(.named) + forward(null);
    }
}.start, 42 };

pub const case_308 = .{ struct {
    const Bad = error{Empty};
    const Other = enum { a, b, c };
    fn reader(comptime T: type) fn ([]const u8) Bad!T {
        return struct {
            fn read(input: []const u8) Bad!T {
                if (input.len == 0) return error.Empty;
                return .b;
            }
        }.read;
    }
    pub fn start() u8 {
        const E = enum { a, b, c };
        const tag = reader(E)("b") catch return 2;
        return if (tag == E.b) 42 else 1;
    }
}.start, 42 };

pub const case_309 = .{ struct {
    fn bits(comptime T: type, a: []const T) u8 {
        var result: u8 = 0;
        for (a) |b| result = result * 2 + @as(u8, @intFromBool(b));
        return result;
    }
    fn Mask(comptime T: type) type {
        return @Vector(@typeInfo(T).vector.len, bool);
    }
    inline fn cmp(comptime T: type, a: T, b: T) Mask(T) {
        return a == b;
    }
    pub fn main() u8 {
        const nan: f32 = @bitCast(@as(u32, 0x7fc00000));
        const mask = comptime cmp(@Vector(4, f32), .{ -2, -0.0, 1, nan }, .{ 1, 0.0, -2, 0 });
        const result = [4]bool{ mask[0], mask[1], mask[2], mask[3] };
        return bits(bool, &result);
    }
}.main, 4 };

pub const case_310 = .{ struct {
    fn sub(x: comptime_int, y: comptime_int) u8 {
        return x - y;
    }
    pub fn start() u8 {
        return comptime sub(51, 9);
    }
}.start, 42 };

pub const case_311 = .{ struct {
    fn swap(comptime V: type, a: *V, b: *V) void {
        const tmp = a.*;
        a.* = b.*;
        b.* = tmp;
    }
    fn Table(comptime T: type) type {
        return struct {
            const Self = @This();
            const Rows = struct { values: [*]const T, len: u32 };
            const empty = [0]T{};
            const rows = Rows{ .values = &empty, .len = 0 };
            data: *const Rows = &rows,
            fn count(self: Self) u32 {
                return self.data.len;
            }
            fn get(self: Self, i: usize) ?T {
                if (i >= self.data.len) return null;
                return self.data.values[i];
            }
            const Context = struct { data: []T };
            fn copy(slice: []T, entries: anytype) usize {
                for (entries, 0..) |row, i| {
                    slice[i] = row.@"1";
                }
                swap(T, &slice[0], &slice[1]);
                const ctx = Context{ .data = slice };
                return ctx.data.len;
            }
            inline fn fromEntries(comptime entries: anytype) Self {
                comptime {
                    var data: [entries.len]T = undefined;
                    const slice: []T = &data;
                    const n = copy(slice, entries);
                    const final = data;
                    var self = Self{};
                    self.data = &.{ .values = &final, .len = @intCast(n) };
                    return self;
                }
            }
            inline fn init() Self {
                comptime {
                    const self = Self{};
                    return self;
                }
            }
        };
    }
    fn Func(comptime T: type) type {
        return *const fn (u8) error{Bad}!T;
    }
    const Item = struct { n: u8 };
    fn Payload() type {
        var types: [2]type = undefined;
        types[0] = void;
        types[1] = Item;
        return @Union(.auto, enum { none, x }, &.{ "none", "x" }, &types, &@splat(.{}));
    }
    inline fn make(comptime U: type) Table(Func(U)) {
        comptime {
            const F = Func(U);
            const Field = @typeInfo(U).@"union".field_types[1];
            var entries: [2]struct { []const u8, F } = undefined;
            const f = struct {
                fn parse(x: u8) !U {
                    return .{ .x = Field{ .n = x } };
                }
            }.parse;
            entries[0] = .{ "hi", f };
            entries[1] = .{ "x", struct {
                fn parse(x: u8) !U {
                    if (x == 0) return error.Bad;
                    return .{ .x = Field{ .n = x + 1 } };
                }
            }.parse };
            return .fromEntries(entries);
        }
    }
    pub fn start() u8 {
        const U = Payload();
        const populated = make(U);
        if (populated.count() != 2) return 2;
        const M = Table(Func(U));
        const map = M.init();
        if (map.data.len != 0 or populated.get(2) != null) return 1;
        const f = populated.get(0) orelse return 3;
        const v = f(41) catch return 4;
        _ = f(0) catch return v.x.n;
        return 5;
    }
}.start, 42 };

pub const case_312 = .{ struct {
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
    fn init(n: u8, p: *Params) error{Zero}!Handle {
        if (n == 0) return error.Zero;
        p.bytes[0] = n;
        return .{ .bytes = view(p), .count = p.bytes[0] };
    }
    fn view(p: *Params) []const u8 {
        _ = p;
        return "AC";
    }
}.start, 74 };

pub const case_313 = .{ struct {
    fn increment(p: *[1]u16) void {
        p[0] += 11;
    }
    fn view(p: *const u16) *const [1]u16 {
        return p;
    }
    fn one(comptime T: type, p: *T) *[1]T {
        return p;
    }
    pub fn start() u16 {
        var x: u16 = 19;
        const p = &x;
        increment(p);
        const a = @as(*[1]u16, &x);
        a[0] += 7;
        return x + view(p)[0];
    }
}.start, 74 };

pub const case_314 = .{ struct {
    fn Make(comptime op: anytype) type {
        return struct {
            fn run() u8 {
                return pair(u8, 9, 4);
            }
            fn pair(comptime T: type, comptime x: T, y: T) T {
                const a = comptime op(T, x, x);
                return a + op(T, x, y);
            }
        };
    }
    inline fn add(comptime T: type, a: T, b: T) T {
        return a + b;
    }
    pub fn answer() u8 {
        const A = Make(add);
        return A.run();
    }
}.answer, 31 };

pub const case_315 = .{ struct {
    const Item = struct { value: u32 };
    const Other = struct { value: u32 };
    pub fn start() u32 {
        var grid: [2][2]Item = undefined;
        for (0..2) |i| {
            grid[i] = [2]Item{ .{ .value = 11 }, .{ .value = 31 } };
        }
        return grid[0][0].value + grid[1][1].value;
    }
}.start, 42 };

pub const case_316 = .{ struct {
    fn get(n: u16) [3]u16 {
        var a = [_]u16{ n, n, 0 };
        a[1] += 301;
        return a;
    }
    pub fn main() usize {
        const a = get(7);
        const b = get(9);
        return a[0] + b[1] + get(3).len;
    }
}.main, 320 };

pub const case_317 = .{ struct {
    const E = error{Missing};
    const Section = enum { a, b };
    const Item = struct {
        header: struct { id: Section, bytes: []const u8 },
        cached: ?(E!Data),
        lookup: ?union(enum) { direct: struct { a: usize, b: usize }, list: []usize },
        status: enum { a, b, c, d },
        marker: u8,
        const Data = struct { n: usize };
    };
    fn put(memory: []u8) void {
        const p: *Item = @ptrCast(@alignCast(memory.ptr));
        p.marker = 42;
    }
    pub fn start() u8 {
        var bytes: [88]u8 align(8) = undefined;
        bytes[81] = 3;
        put(&bytes);
        return bytes[81];
    }
}.start, 42 };

pub const case_318 = .{ struct {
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
        const p: *const fn () u8 = &S.alias;
        return p();
    }
}.start, 7 };

pub const case_319 = .{ struct {
    const FiberID = u32;
    const Fiber = struct {
        const Key = struct { id: u64 };
        const Wait = union(enum) { none, join: FiberID, io: Key };
        wait: Wait,
    };
    fn read(f: Fiber) u8 {
        return @intCast(f.wait.join);
    }
    pub fn start() u8 {
        return read(.{ .wait = .{ .join = 43 } });
    }
}.start, 43 };

pub const case_320 = .{ struct {
    const Flag = struct {
        fn Item() type {
            return bool;
        }
    };
    fn flag(comptime T: type, x: T.Item()) @TypeOf(x) {
        return x;
    }
    pub fn start() u8 {
        return @intFromBool(flag(Flag, true));
    }
}.start, 1 };

pub const case_321 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            fn choose(comptime T: type) type {
                const Result = blk: {
                    if (@sizeOf(T) <= @sizeOf(u16)) break :blk void;
                    break :blk T;
                };
                return Result;
            }
        };
        const A = S.choose(u16);
        if (A != void) return 1;
        if (S.choose(u32) != u32) return 2;
        return 42;
    }
}.start, 42 };

pub const case_322 = .{ struct {
    const Item = union(enum) { n: u8, group: []const Item };
    fn read(out: *u8, x: Item) error{Bad}!void {
        switch (x) {
            .group => |g| out.* = g[1].n,
            .n => return error.Bad,
        }
    }
    pub fn start() u8 {
        var data: [2]Item = undefined;
        data[0] = .{ .n = 12 };
        data[1] = .{ .n = 42 };
        var out: u8 = 0;
        read(&out, .{ .group = &data }) catch return 1;
        return out;
    }
}.start, 42 };

pub const case_323 = .{ struct {
    const State = struct { done: bool, code: u8 };
    fn read(n: u8) error{ End, Bad, Full }!u8 {
        if (n == 0) return error.End;
        if (n == 1) return error.Bad;
        if (n == 2) return error.Full;
        return n;
    }
    fn parse(s: *State, n: u8) error{ Invalid, Full, End }!u8 {
        return read(n) catch |err| switch (err) {
            error.End => {
                if (s.done) {
                    return error.End;
                } else {
                    s.code = 6;
                    return error.Invalid;
                }
            },
            error.Full => |e| return e,
            else => {
                s.code = 7;
                return error.Invalid;
            },
        };
    }
    fn probe(n: u8, done: bool) u8 {
        var s: State = .{ .done = done, .code = 0 };
        return parse(&s, n) catch |e| switch (e) {
            error.End => 1,
            error.Invalid => s.code,
            error.Full => 2,
        };
    }
    pub fn start() u8 {
        return probe(0, true) * 100 + probe(0, false) * 10 + probe(1, true) + probe(2, false) + probe(5, false);
    }
}.start, 174 };

pub const case_324 = .{ struct {
    fn f(x: u24) u24 {
        return ~x;
    }
    pub fn start() u32 {
        return f(1);
    }
}.start, 16777214 };

pub const case_325 = .{ struct {
    fn choose(i: u8) u8 {
        const a = [2]u8{ 10, 32 };
        const r = if (i < 2) [2]u8{ a[i], 0 } else [2]u8{ a[i - 2], 1 };
        const q = switch (i) {
            1 => [2]u8{ a[i], 0 },
            else => r,
        };
        return q[0];
    }
    pub fn start() u8 {
        return choose(1) + choose(2);
    }
}.start, 42 };

pub const case_326 = .{ struct {
    const Small = struct {
        const width = 1;
    };
    const Large = struct {
        const width = 3;
    };
    fn size(comptime T: anytype, comptime text: *const [T.width * 2:0]u8) usize {
        return text.len;
    }
    pub fn start() usize {
        return 10 * size(Small, "ab") + size(Large, "abcdef");
    }
}.start, 26 };

pub const case_327 = .{ struct {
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
        return field(u12, &bytes, 5, false);
    }
}.start, 2253 };

pub const case_328 = .{ struct {
    fn Index(comptime E: type) type {
        return struct {
            pub const Key = E;
        };
    }
    fn Set(comptime E: type) type {
        return struct {
            const I = Index(E);
            const Key = I.Key;
            pub fn sum(keys: []const Key) u8 {
                var n: u8 = 0;
                for (keys) |k| n += @backingInt(k);
                return n;
            }
        };
    }
    pub fn start() u8 {
        const A = enum(u8) { x = 13, y = 29 };
        const B = enum(u8) { x = 13, y = 29 };
        if (A == B) return 0;
        return Set(A).sum(&[_]A{ .x, .y });
    }
}.start, 42 };

pub const case_329 = .{ struct {
    fn get(input: ?[]const u8) error{Bad}!?[]const u8 {
        return input;
    }
    fn read(input: ?[]const u8, n: *u8) error{Bad}!void {
        const text: ?[]const u8 = blk: {
            const message = try get(input) orelse break :blk null;
            defer n.* += 2;
            n.* += message[0];
            break :blk null;
        };
        if (text != null) return error.Bad;
    }
    pub fn start() u8 {
        var n: u8 = 0;
        read(null, &n) catch return 1;
        read("(", &n) catch return 2;
        return n;
    }
}.start, 42 };

pub const case_330 = .{ struct {
    const arch = @import("builtin").cpu.arch;
    const Word = u32;
    const Mask = [bits / @bitSizeOf(Word)]Word;
    const Action = struct {
        const Handler = *align(1) const fn (u8) callconv(.c) void;
        const Other = *const fn (u32, ?*anyopaque) callconv(.c) void;
        callback: extern union { one: ?Handler, two: ?Other },
        mask: Mask,
        flags: switch (arch) {
            .x86_64 => u64,
            else => u16,
        },
    };
    pub const R = struct { action: if (disabled) void else Action };
    const disabled = false;
    const bits = 96;
    pub fn start() u8 {
        return @sizeOf(R);
    }
}.start, 32 };

pub const case_331 = .{ struct {
    const Op = union(enum) { read: usize, write: usize, invalid };
    const Result = union(enum) { count: usize, status: u8 };
    const Table = struct { call: *const fn (Op) error{Canceled}!Result };
    fn call(op: Op) error{Canceled}!Result {
        return switch (op) {
            .read => .{ .count = 0x100000003 },
            .write => .{ .status = 42 },
            .invalid => unreachable,
        };
    }
    pub fn start() u8 {
        const table = Table{ .call = call };
        const a = table.call(.{ .read = 1 }) catch return 1;
        const b = table.call(.{ .write = 2 }) catch return 2;
        if (a != .count or a.count != 0x100000003 or b != .status) return 3;
        return b.status;
    }
}.start, 42 };

pub const case_332 = .{ struct {
    const Report = struct { failure: ?error{ Alpha, Missing, Other } };
    fn count(ok: bool) error{ Missing, Other }!usize {
        if (!ok) return error.Missing;
        return 9;
    }
    fn read(ok: bool) u8 {
        const result = count(ok);
        const report: Report = .{ .failure = if (result) |_| null else |err| err };
        if (report.failure) |err| return if (err == error.Missing) 37 else 1;
        return 5;
    }
    pub fn start() u8 {
        return read(false) + read(true);
    }
}.start, 42 };

pub const case_333 = .{ struct {
    inline fn fromBits(comptime T: type, comptime bits: comptime_int) T {
        const U = @Int(.unsigned, @bitSizeOf(T));
        if (@TypeOf(bits) != comptime_int) unreachable;
        return @bitCast(@as(U, bits));
    }
    fn negative(x: anytype) bool {
        return switch (@typeInfo(@TypeOf(x))) {
            .float => |f| @as(@Int(.signed, f.bits), @bitCast(x)),
            else => unreachable,
        } < 0;
    }
    pub fn start() u8 {
        const a = fromBits(f32, @as(u32, 0xffffffff));
        const b = fromBits(f64, @as(u64, 0xffffffffffffffff));
        if (@TypeOf(a) != f32 or @TypeOf(b) != f64 or @TypeOf(a, b) != f64) return 1;
        if (@as(u32, @bitCast(a)) != 0xffffffff or @as(u64, @bitCast(b)) != 0xffffffffffffffff) return 2;
        if (!negative(a) or negative(-b)) return 3;
        return 42;
    }
}.start, 42 };

pub const case_334 = .{ struct {
    pub fn probe() usize {
        var x: u32 align(1) = 17;
        const p: *align(1) u32 = &x;
        var y: u8 align(64) = undefined;
        const before = @intFromPtr(&y);
        y = 21;
        p.* += y;
        if (before % 64 != 0 or before != @intFromPtr(&y)) return 0;
        if (@typeInfo(@TypeOf(&y)).pointer.attrs.@"align".? != 64) return 1;
        return x + @typeInfo(@TypeOf(&x)).pointer.attrs.@"align".?;
    }
}.probe, 39 };

pub const case_335 = .{ struct {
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
        const opt = get(2) catch return 11;
        if (opt == null) return 17;
        if (opt.? != 0) return 6;
        return p.?.*;
    }
}.start, 42 };

pub const case_336 = .{ struct {
    const E = error{ A, B };
    comptime {
        _ = E;
        var x: u16 = 2;
        var y = @errorFromInt(x);
        _ = .{ &x, &y };
    }
    pub fn start() u8 {
        return 42;
    }
}.start, 42 };

pub const case_337 = .{ struct {
    fn probe(comptime x: anytype) u8 {
        x catch |e| return if (e == error.Lost) 7 else 1;
        return 5;
    }
    pub fn start() u8 {
        if (probe(@as(anyerror!void, {})) != 5) return 1;
        if (probe(@as(anyerror!void, error.Other)) != 1) return 2;
        if (probe(@as(error{Lost}!void, error.Lost)) != 7) return 3;
        if (probe(@as(anyerror!void, error.Lost)) != 7) return 4;
        return probe(@as(anyerror!void, {}));
    }
}.start, 5 };

pub const case_338 = .{ struct {
    fn budget(n: u32) u32 {
        return n + 10;
    }
    pub fn start() u8 {
        comptime {
            @setEvalBranchQuota(2 * budget(500));
            var n: u32 = 0;
            while (n < 1001) : (n += 1) {}
        }
        return 17;
    }
}.start, 17 };

pub const case_339 = .{ struct {
    fn swap(comptime T: type, a: *T, b: *T) void {
        const x: []u8 = @ptrCast(a);
        const y: []u8 = @ptrCast(b);
        for (x, y) |*left, *right| {
            const tmp = left.*;
            left.* = right.*;
            right.* = tmp;
        }
    }
    pub fn start() u8 {
        var a: u8 = 2;
        var b: u8 = 40;
        var data = [_]*u8{ &a, &b };
        swap(*u8, &data[0], &data[1]);
        return data[0].* + data[1].* * 2;
    }
}.start, 44 };

pub const case_340 = .{ struct {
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
        return check(i129, 90144042682896311822508713865, 340282366920938463463374607431768211455, 90144042682896311822508713865);
    }
}.start, 42 };

pub const case_342 = .{ struct {
    const E = enum(u12) { a, b, c };
    const Tag = @typeInfo(E).@"enum".tag_type;
    fn decode(x: Tag) E {
        return @fromBackingInt(x);
    }
    pub fn start() u8 {
        if (decode(1) != .b) return 0;
        return @bitSizeOf(Tag);
    }
}.start, 12 };

pub const case_343 = .{ struct {
    fn names(comptime T: type) []const [:0]const u8 {
        return switch (@typeInfo(T)) {
            .@"enum" => |i| i.field_names,
            .error_set => |i| i.error_names.?,
            else => unreachable,
        };
    }
    fn all(comptime T: type) *const [names(T).len]T {
        return comptime blk: {
            const keys = names(T);
            var tmp: [keys.len]T = undefined;
            for (keys, 0..) |key, i| tmp[i] = @field(T, key);
            const final = tmp;
            tmp[0] = @field(T, keys[1]);
            break :blk &final;
        };
    }
    pub fn start() u8 {
        const E = enum(i16) { first = -5, second = 275 };
        const a = all(E);
        if (a.len != 2 or a[0] != .first or a[1] != .second) return 1;
        const b = all(error{ A, B });
        if (b.len != 2 or b[1] != error.B) return 2;
        return 42;
    }
}.start, 42 };

pub const case_344 = .{ struct {
    fn view(comptime T: type, bytes: [*]align(8) u8, n: usize) []align(8) T {
        const p: [*]align(8) T = @ptrCast(bytes);
        return p[0..n];
    }
    fn resize(xs: anytype, n: usize) ?[]align(8) void {
        var copy = xs;
        copy.len = n;
        return copy;
    }
    pub fn start() usize {
        const xs = view(void, @ptrFromInt(16), 13);
        const ys = resize(xs, 29) orelse return 1;
        if (xs.len != 13 or @intFromPtr(ys.ptr) != 16) return 2;
        const bytes: []align(8) u8 = @ptrCast(ys);
        if (bytes.len != 0) return 3;
        return ys.len;
    }
}.start, 29 };

pub const case_345 = .{ struct {
    fn Index(comptime E: type) type {
        return struct {
            pub fn key(i: usize) E {
                const n = @as(isize, @bitCast(i)) - 3;
                return @as(E, @fromBackingInt(@intCast(@as(@typeInfo(E).@"enum".tag_type, @intCast(n)))));
            }
        };
    }
    pub fn start() u8 {
        const E = enum(i4) { b = -2, a = -3 };
        const I = Index(E);
        return if (I.key(1) == E.b and I.key(0) == E.a) 42 else 0;
    }
}.start, 42 };

pub const case_346 = .{ struct {
    fn copy(n: *u8) error{Full}![]const u8 {
        n.* += 1;
        if (n.* == 2) return error.Full;
        return "new";
    }
    fn insert(n: *u8) error{Full}!u8 {
        var items = [_][]const u8{"a"};
        if (n.* < 2) {
            items[0] = copy(n) catch |err| {
                if (items[0].len == 1 and items[0][0] == 'a') n.* += 10;
                return err;
            };
        }
        return items[0][2];
    }
    pub fn start() u8 {
        var n: u8 = 0;
        const last = insert(&n) catch return 1;
        if (n != 1 or last != 'w') return 2;
        return insert(&n) catch |err| {
            if (err != error.Full or n != 12) return 3;
            return 42;
        };
    }
}.start, 42 };

pub const case_347 = .{ struct {
    fn read(comptime T: type, x: T, y: T) usize {
        if (x != null) return 1;
        return if (y) |row| row.name.len else 17;
    }
    inline fn pair(x: anytype, y: anytype) usize {
        const T = @TypeOf(x, y);
        return read(T, x, y);
    }
    pub fn start() usize {
        const Row = struct { name: []const u8, id: u32 };
        const row = Row{ .name = "abc", .id = 8 };
        return pair(@as(?Row, null), @as(?Row, null)) + pair(@as(?Row, null), row);
    }
}.start, 20 };

pub const case_348 = .{ struct {
    fn Group(comptime n: usize) type {
        return struct {
            const Self = @This();
            bytes: [n]u8,
            fn pair(self: Self, comptime k: u32) struct { item: Self, count: u32 } {
                return .{ .item = self, .count = k };
            }
        };
    }
    const Row = Group(3);
    const Long = Group(5);
    pub fn start() u32 {
        const r = Row{ .bytes = .{ 1, 2, 10 } };
        const l = Long{ .bytes = .{ 3, 4, 5, 6, 22 } };
        const a = r.pair(7);
        const b = l.pair(3);
        return a.item.bytes[2] + a.count + b.item.bytes[4] + b.count;
    }
}.start, 42 };

pub const case_349 = .{ struct {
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
        const value = run(0, 2) catch 6;
        if (log != 123) return 0;
        return value;
    }
}.start, 11 };

pub const case_350 = .{ struct {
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
}.conditionReturns, 71 };

pub const case_351 = .{ struct {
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
                saved = @intFromPtr(b);
                a.word = @intFromPtr(b);
                if (a.word != saved) unreachable;
            }
        };
        var a = Item{ .n = 9 };
        var b: Flag = .no;
        run(S.check, .{ &a, "!", &b });
        return a.n + @backingInt(b);
    }
}.start, 43 };

pub const case_352 = .{ struct {
    const Kind = union(enum) { num: u32, ident: []const u8, other };
    const Node = struct { kind: Kind };
    const Entry = struct { doc: ?[]const u8 };
    const Checker = struct {
        entry: Entry,
        fn lookup(c: *const Checker, name: []const u8) ?Entry {
            return if (name.len == 3) c.entry else null;
        }
        fn docOf(c: *const Checker, given: ?[]const u8, value: ?*const Node) usize {
            const doc: ?[]const u8 = given orelse blk: {
                if (value) |v| {
                    if (v.kind == .ident) {
                        if (c.lookup(v.kind.ident)) |src| break :blk src.doc;
                    } else if (v.kind == .num) {
                        const n = v.kind.num;
                        if (n > 5) break :blk "number";
                        break :blk "no";
                    }
                }
                break :blk null;
            };
            return if (doc) |d| d.len else 1;
        }
    };
    pub fn start() u8 {
        const c: Checker = .{ .entry = .{ .doc = "docs1" } };
        const abc: Node = .{ .kind = .{ .ident = "abc" } };
        const ab: Node = .{ .kind = .{ .ident = "ab" } };
        const seven: Node = .{ .kind = .{ .num = 7 } };
        const two: Node = .{ .kind = .{ .num = 2 } };
        const other: Node = .{ .kind = .other };
        var n = c.docOf("0123456789012345678901234", null) + c.docOf(null, null);
        n += c.docOf(null, &abc) + c.docOf(null, &ab) + c.docOf(null, &seven) + c.docOf(null, &two) + c.docOf(null, &other);
        return @intCast(n + 2);
    }
}.start, 43 };

pub const case_353 = .{ struct {
    const Mode = enum(u8) {
        cold,
        hot = 19,
        fn next(m: @This()) @This() {
            return switch (m) {
                .cold => .hot,
                .hot => .cold,
            };
        }
    };
    const State = struct { pad: u32, mode: Mode };
    fn edit(p: *State) void {
        p.mode = p.mode.next();
    }
    pub fn start() u8 {
        var state = State{ .pad = 7, .mode = .cold };
        edit(&state);
        return @backingInt(state.mode);
    }
}.start, 19 };

pub const case_354 = .{ struct {
    fn width(comptime T: type) comptime_int {
        return @bitSizeOf(T);
    }
    fn Methods(comptime Owner: type, comptime Elem: type) type {
        const n = width(Elem) + width(Elem) + width(Elem) + width(Elem) + width(Elem);
        return packed struct(u0) {
            pub fn size() usize {
                return @sizeOf(Owner) + n;
            }
        };
    }
    fn Pair(comptime T: type) type {
        return extern struct { methods: Methods(@This(), T) = .{}, a: T, b: T };
    }
    const P = Pair(u8);
    fn make(a: u8) P {
        return .{ .a = a, .b = 35 };
    }
    pub fn start() u8 {
        if (@sizeOf(P) != 2) return 1;
        const v = make(7);
        return v.a + v.b;
    }
}.start, 42 };

pub const case_355 = .{ struct {
    fn Pair(comptime T: type) type {
        return struct { a: T, b: T };
    }
    fn read(p: Pair(u16)) u16 {
        return p.a + p.b;
    }
    pub fn start() u16 {
        const p: Pair(u16) = .{ .a = 7, .b = 513 };
        return read(p);
    }
}.start, 520 };

pub const case_356 = .{ struct {
    fn Scalar(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .vector => |v| v.child,
            else => T,
        };
    }
    fn run(comptime T: type, a: Scalar(T), b: Scalar(T)) Scalar(T) {
        const rem = struct {
            fn rem(x: Scalar(T), y: Scalar(T)) Scalar(T) {
                return @rem(x, y);
            }
        }.rem;
        return rem(a, b);
    }
    pub fn start() u8 {
        return if (comptime run(@Vector(2, f32), -7.5, 4.0) == -3.5) 42 else 1;
    }
}.start, 42 };

pub const case_357 = .{ struct {
    var data = [_]u8{ 3, 9 };
    pub fn start() u8 {
        data[0] = data[1];
        return data[0];
    }
}.start, 9 };

pub const case_358 = .{ struct {
    fn List(comptime T: type) type {
        return struct { items: []T = &[_]T{} };
    }
    pub fn start() usize {
        const list: List(u32) = .{};
        return list.items.len + 42;
    }
}.start, 42 };

pub const case_359 = .{ struct {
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
}.copiedLast, 24303 };

pub const case_360 = .{ struct {
    fn Box(comptime T: type) type {
        const P = @Pointer(.many, @typeInfo(T).pointer.attrs, u8, 0);
        return struct { ptr: P, len: usize };
    }
    fn box(x: anytype) Box(@TypeOf(x)) {
        return .{ .ptr = x.ptr, .len = x.len };
    }
    pub fn start() u8 {
        const b = box("abc");
        return b.ptr[b.len - 1];
    }
}.start, 99 };

pub const case_361 = .{ struct {
    const Alias = i64;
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

pub const case_362 = .{ struct {
    fn bits(comptime T: type, a: []const T) u8 {
        var result: u8 = 0;
        for (a) |b| result = result * 2 + @as(u8, @intFromBool(b));
        return result;
    }
    fn Mask(comptime T: type) type {
        return @Vector(@typeInfo(T).vector.len, bool);
    }
    inline fn cmp(comptime T: type, a: T, b: T) Mask(T) {
        return a >= b;
    }
    pub fn main() u8 {
        const nan: f32 = @bitCast(@as(u32, 0x7fc00000));
        const mask = comptime cmp(@Vector(4, f32), .{ -2, -0.0, 1, nan }, .{ 1, 0.0, -2, 0 });
        const result = [4]bool{ mask[0], mask[1], mask[2], mask[3] };
        return bits(bool, &result);
    }
}.main, 6 };

pub const case_363 = .{ struct {
    const P = packed struct { y: u5, x: u3 };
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
}.start, 10 };

pub const case_364 = .{ struct {
    noinline fn pad(_: u8, x: u8) u8 {
        return x;
    }
    pub fn start() u8 {
        return pad(undefined, 71);
    }
}.start, 71 };

pub const case_365 = .{ struct {
    const Location = struct { line: u64, file: []const u8 };
    const Item = struct { loc: ?Location };
    fn get(n: u8, file: []const u8) error{ Missing, Bad }!Location {
        if (n == 0) return error.Missing;
        if (n == 1) return error.Bad;
        return .{ .line = 3, .file = file };
    }
    fn read(item: Item) u8 {
        const loc = item.loc orelse return 7;
        return loc.file[1];
    }
    fn check(n: u8) u8 {
        return read(.{ .loc = get(n, "Zig") catch null });
    }
    pub fn start() u8 {
        return check(0) + check(2);
    }
}.start, 112 };

pub const case_366 = .{ struct {
    fn unused(_: anytype) u8 {
        @compileError("unused");
    }
    fn add(x: anytype) u8 {
        return x + 7;
    }
    const table = [_]fn (anytype) u8{ unused, add };
    pub fn start() u32 {
        const info = @typeInfo(@TypeOf(table[1])).@"fn";
        if (!info.is_generic or info.param_types[0] != null) return 0;
        const x = table[1](@as(u8, 10));
        if (info.return_type == u8) return x + 8;
        return x + 16;
    }
}.start, 25 };

pub const case_367 = .{ struct {
    const E = enum { one, six };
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
}.start, 226 };

pub const case_368 = .{ struct {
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
        return 9223372036854775808;
    }
}.start, 9223372036854775808 };

pub const case_369 = .{ struct {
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
        const value: [4:0]u8 = undefined;
        return check(&value, "[4:0]u8@");
    }
}.start, 0 };

pub const case_370 = .{ struct {
    const R = struct { value: u8 };
    const T = union(enum) { name: R, tag: void, skip: void };
    fn next(n: *u8) ?T {
        if (n.* == 0) return null;
        n.* -= 1;
        if (n.* == 1) return .{ .name = .{ .value = 42 } };
        if (n.* == 0) return .{ .tag = {} };
        return .{ .skip = {} };
    }
    fn name(n: *u8) ?R {
        return while (next(n)) |t| {
            switch (t) {
                .name => |v| break v,
                .tag => break null,
                else => continue,
            }
        } else null;
    }
    pub fn start() u8 {
        var n: u8 = 3;
        const a = name(&n) orelse return 1;
        if (name(&n) != null or n != 0) return 2;
        if (name(&n) != null) return 3;
        return a.value;
    }
}.start, 42 };

pub const case_371 = .{ struct {
    var trace: u8 = 0;
    fn mark(n: u8) void {
        trace = trace * 4 + n;
    }
    fn active(enabled: bool) bool {
        mark(2);
        return enabled;
    }
    fn check(fail: bool) error{Closed}!void {
        if (fail) return error.Closed;
    }
    fn run(enabled: bool, fail: bool) error{Closed}!void {
        defer mark(1);
        errdefer if (active(enabled)) {
            mark(3);
        };
        defer mark(1);
        try check(fail);
    }
    pub fn start() u8 {
        run(true, false) catch return 1;
        if (trace != 5) return 2;
        trace = 0;
        run(false, true) catch {};
        if (trace != 25) return 3;
        trace = 0;
        run(true, true) catch {};
        return trace;
    }
}.start, 109 };

pub const case_372 = .{ struct {
    fn pack(a: u8, b: u8) u8 {
        return a * 10 + b;
    }
    fn swap(a: u8, b: u8) u8 {
        return b * 10 + a;
    }
    pub fn start() u8 {
        var fp = &pack;
        const args = .{ 4, 2 };
        const a = @call(.never_tail, fp, args);
        fp = &swap;
        return a - @call(.never_inline, fp, .{ 4, 2 });
    }
}.start, 18 };

pub const case_373 = .{ struct {
    pub fn start() usize {
        const Row = struct { label: []const u8, T: type };
        const rows = [_]Row{
            .{ .label = "ab", .T = struct { n: u16 } },
            .{ .T = struct { n: u64 }, .label = "xyz" },
        };
        var total: usize = 0;
        inline for (rows) |row| total += row.label.len * @sizeOf(row.T);
        return total;
    }
}.start, 28 };

pub const case_374 = .{ struct {
    const Key = enum { bad, found, missing, other };
    const Row = struct { n: u8, name: []const u8 };
    const E = error{Bad};
    noinline fn get(n: u8) E!?Row {
        if (n == 0) return error.Bad;
        if (n == 1) return null;
        return .{ .n = n, .name = "ok" };
    }
    noinline fn choose(key: Key) E!?Row {
        const response = switch (key) {
            .bad => try get(0),
            .found => try get(37),
            .missing => try get(1),
            else => null,
        };
        return response;
    }
    fn run(key: Key) u8 {
        const row = (choose(key) catch return 1) orelse return 2;
        return row.n;
    }
    pub fn start() u8 {
        return run(.bad) + run(.missing) + run(.other) + run(.found);
    }
}.start, 42 };

pub const case_375 = .{ struct {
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
        const g = read(4, 1) catch return 7;
        _ = read(4, 3) catch return g + 8;
        return 0;
    }
}.start, 8 };

pub const case_376 = .{ struct {
    const Kind = enum { stored, fixed, invalid };
    const State = union(enum) { header, stored: u16, fixed };
    fn run(kind: Kind, n: u16) u16 {
        const init: State = .header;
        sw: switch (init) {
            .header => {
                const len = n + 7;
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
}.start, 48 };

pub const case_377 = .{ struct {
    pub fn start() u8 {
        const S = struct { u: union(enum(u1)) { a: noreturn, b: void } = .{ .b = {} }, x: u8 = 41 };
        const s: S = .{};
        if (@sizeOf(S) != 1 or s.u == .a or s.u != .b) return 0;
        return s.x + @as(u8, @backingInt(s.u));
    }
}.start, 42 };

pub const case_378 = .{ struct {
    const Op = struct {
        const Index = enum(u32) { none = 21, other = 7, _ };
        const List = struct {
            head: Index,
            tail: Index,
            const empty: List = .{ .head = .none, .tail = .other };
        };
    };
    const Batch = struct { list: Op.List };
    fn init() Batch {
        return .{ .list = .empty };
    }
    pub fn start() u32 {
        const b = init();
        return @backingInt(b.list.head) + @backingInt(b.list.tail);
    }
}.start, 28 };

pub const case_379 = .{ struct {
    const Outcome = enum(usize) { found = 257, exhausted = 5 };
    fn pick(n: usize) u8 {
        const result: Outcome = while (n != 0) {
            break .found;
        } else .exhausted;
        return if (result == .found) 7 else 2;
    }
    pub fn main() u8 {
        return pick(1) + 2 * pick(0);
    }
}.main, 11 };

pub const case_380 = .{ struct {
    const U = union(enum) { n: i64, children: []const U };
    fn List(comptime Item: type) type {
        return struct {
            fn empty() error{Bad}![]Item {
                return &[_]Item{};
            }
        };
    }
    fn read(comptime T: type, fail: bool) error{Bad}!T {
        if (fail) return error.Bad;
        return try List(@typeInfo(T).pointer.child).empty();
    }
    fn run(fail: bool) usize {
        inline for (@typeInfo(U).@"union".field_types, 0..) |T, i| {
            if (i == 1) {
                const items = read(T, fail) catch return 42;
                return items.len;
            }
        }
        return 1;
    }
    pub fn start() usize {
        if (run(false) != 0) return 2;
        return run(true);
    }
}.start, 42 };

pub const case_381 = .{ struct {
    const allow = false;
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
}.start, 9 };

pub const case_382 = .{ struct {
    fn Box(comptime V: type) type {
        return struct {
            const View = struct { vals: []V };
            inline fn read() usize {
                comptime {
                    var vals: [3]V = undefined;
                    vals = .{ .red, .green, .blue };
                    const a = View{ .vals = &vals };
                    const b = View{ .vals = &vals };
                    vals = undefined;
                    a.vals[0] = .green;
                    return @backingInt(b.vals[0]);
                }
            }
        };
    }
    pub fn start() usize {
        const E = @Enum(u8, .exhaustive, &.{ "red", "green", "blue" }, &.{ 3, 7, 12 });
        return Box(E).read();
    }
}.start, 7 };

pub const case_383 = .{ struct {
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
    fn count(args: anytype) usize {
        return args[0].len;
    }
    fn read(b: *Box) usize {
        return count(.{b.list.items});
    }
    pub fn start() u8 {
        var a = [2]Box.S{ .{ .n = 4 }, .{ .n = 2 } };
        var b = Box{ .list = .{ .items = &a, .capacity = 2 } };
        return @intCast(40 + read(&b));
    }
}.start, 42 };

pub const case_384 = .{ struct {
    fn view(b: []u8, comptime end: u8) error{Short}![:end]const u8 {
        if (b.len == 0) return error.Short;
        return b[0 .. b.len - 1 :end];
    }
    pub fn start() usize {
        var b = [_]u8{ 1, 2, 37 };
        const v = view(&b, 37) catch return 0;
        return v[v.len];
    }
}.start, 37 };

pub const case_385 = .{ struct {
    const R = struct { data: []const u8, id: usize };
    fn edit(raw: [*]u8, n: usize) usize {
        const p: []R = @ptrCast(@alignCast(raw[0..n]));
        const q: []const R = @ptrCast(@alignCast(raw[0..72]));
        if (p.len != 2 or q.len != 3) return 0;
        p[1].id = 37;
        return q[1].id + q[1].data[1];
    }
    pub fn start() usize {
        var items: [3]R = undefined;
        items[1] = .{ .data = "xy", .id = 17 };
        return edit(@ptrCast(&items), 48);
    }
}.start, 158 };

pub const case_386 = .{ struct {
    const Table = struct {
        codes: [5]u16,
        widths: [5]u4,
        const init: Table = .{
            .codes = @as([3]u16, undefined) ++ .{ 513, 7 },
            .widths = @as([4]u4, @splat(3)) ++ .{12},
        };
    };
    pub fn start() u16 {
        var a: Table = .init;
        a.codes[0] = 19;
        if (a.widths[3] != 3 or a.widths[4] != 12) return 1;
        return a.codes[0] + a.codes[3] - a.codes[4];
    }
}.start, 525 };

pub const case_387 = .{ struct {
    const V = struct { output: []const u8 = "" };
    const S = struct { preview: ?V = null };
    fn clear(s: *S) void {
        if (s.preview) |*v| {
            v.output = "";
        }
    }
    pub fn start() usize {
        var empty: S = .{};
        clear(&empty);
        var s: S = .{ .preview = .{ .output = "abc" } };
        clear(&s);
        const n = s.preview.?.output.len;
        s.preview.?.output = "abcd";
        return n * 10 + s.preview.?.output.len;
    }
}.start, 4 };

pub const case_388 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            pub const Row = struct { n: usize, flag: u8 };
            pub const Other = struct { n: usize, flag: u8 };
            var rows: [3]Row = @splat(.{ .n = 9, .flag = 2 });
            fn write() void {
                rows[1] = Row{ .n = 91, .flag = 15 };
            }
        };
        S.write();
        if (S.rows[1].n != 91 or S.rows[2].flag != 2) return 0;
        return @as(u8, @intCast(S.rows[0].n)) + S.rows[1].flag;
    }
}.start, 24 };

pub const case_389 = .{ struct {
    const Root = union(enum) { a, b: u8 };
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

pub const case_390 = .{ struct {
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
    pub fn start() usize {
        const V = Table(u0);
        if (V.find()) |p| return V.addr(p);
        return 0;
    }
}.start, 42 };

pub const case_391 = .{ struct {
    const Part = struct {
        n: u8,
        pub const none: Part = .{ .n = 19 };
    };
    const Result = struct { first: u8, part: Part };
    fn get(text: []const u8) error{Empty}!Part {
        if (text.len == 0) return error.Empty;
        return .{ .n = text[0] };
    }
    fn resolve(input: ?[]const u8) error{Empty}!Result {
        return .{ .first = 5, .part = b: {
            const text = input orelse break :b .none;
            const sub = text[1..];
            break :b try get(sub);
        } };
    }
    pub fn start() u8 {
        const a = resolve(null) catch return 1;
        const b = resolve("a!") catch return 2;
        _ = resolve("x") catch return a.part.n + b.part.n + b.first;
        return 0;
    }
}.start, 57 };

pub const case_392 = .{ struct {
    var saved: usize = 0;
    var global: u8 = 42;
    const Owner = struct { x: u8 };
    const Entry = struct { value: *u8 };
    fn get(owner: *Owner) error{Missing}!Entry {
        if (owner.x == 0) return error.Missing;
        return .{ .value = &global };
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
}.start, 42 };

pub const case_393 = .{ struct {
    const Footer = struct { value: usize };
    fn addr(p: *Footer) u8 {
        const a = @intFromPtr(&p);
        if (a == @intFromPtr(p)) return 1;
        if (a != @intFromPtr(&p)) return 2;
        const q: *const usize = @ptrFromInt(a);
        return if (q.* == @intFromPtr(p)) 42 else 3;
    }
    pub fn start() u8 {
        var x: Footer = .{ .value = 4 };
        return addr(&x);
    }
}.start, 42 };

pub const case_394 = .{ struct {
    const Key = enum(u32) { _ };
    const Value = union(enum) { empty, data: struct { keys: []const Key, bias: u32 } };
    fn make(words: []const u32) Value {
        return .{ .data = .{ .keys = @ptrCast(words), .bias = 3 } };
    }
    pub fn start() u8 {
        const data = make(&.{ 7, 39 }).data;
        if (data.keys.len != 2) return 1;
        return @intCast(@backingInt(data.keys[1]) + data.bias);
    }
}.start, 42 };

pub const case_395 = .{ struct {
    fn Box(comptime Writer: type) type {
        return struct {
            const Self = @This();
            data: [2]u8,
            const offset: Self = Self{ .data = @splat(5) };
            pub const initial = init: {
                var b: Self = undefined;
                Writer.fill(&b.data);
                break :init b;
            };
            pub fn read() u8 {
                var copy = Self.initial.data;
                var delta = Self.offset.data;
                delta[1] = 0;
                copy[0] += delta[0] + delta[1];
                return copy[0] + copy[1] + initial.data[0];
            }
        };
    }
    const B = Box(Ops);
    pub fn start() u8 {
        return B.read();
    }
    const Ops = struct {
        fn fill(out: *[2]u8) void {
            out[0] = 3;
            out[1] = 8;
        }
    };
}.start, 19 };

pub const case_396 = .{ struct {
    const Inst = struct {
        const Declaration = struct {
            const Unwrapped = struct {
                const Linkage = enum { normal, other };
            };
            const Flags = struct {
                const Id = enum {
                    a,
                    b,
                    fn linkage(id: Id) Declaration.Unwrapped.Linkage {
                        return switch (id) {
                            .a => .normal,
                            .b => .other,
                        };
                    }
                };
            };
        };
    };
    pub fn start() u8 {
        return if (Inst.Declaration.Flags.Id.b.linkage() == .other) 42 else 0;
    }
}.start, 42 };

pub const case_397 = .{ struct {
    fn read(comptime T: type, skip: bool) T {
        const has = comptime @typeInfo(@TypeOf(@field(T, "make"))) == .@"fn";
        if (has and !skip) return T.make();
        return .{ .value = 41 };
    }
    pub fn start() u8 {
        const Local = struct {
            value: u8,
            pub fn make() @This() {
                var v = read(@This(), true);
                v.value += 1;
                return v;
            }
        };
        return read(Local, false).value;
    }
}.start, 42 };

pub const case_398 = .{ struct {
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
        null };
}.start, 152 };

pub const case_399 = .{ struct {
    fn checked(n: u16) error{TooWide}!u16 {
        if (n > 64) return error.TooWide;
        return n + 1;
    }
    fn check(comptime T: type, comptime Floor: type, comptime Cap: type) !bool {
        const sign = @typeInfo(T).int.signedness;
        const A = @Int(sign, @max(8, try checked(@bitSizeOf(T))));
        const B = @Int(sign, @min(try checked(@bitSizeOf(T)), 8));
        return A == Floor and B == Cap;
    }
    pub fn start() u8 {
        if (!(check(u3, u8, u4) catch false)) return 1;
        if (!(check(i9, i10, i8) catch false)) return 2;
        return 3;
    }
}.start, 3 };

pub const case_400 = .{ struct {
    fn pop(n: *u8) ?u8 {
        if (n.* == 0) return null;
        n.* -= 1;
        return n.*;
    }
    fn run(n: *u8, fail: bool) error{Bad}!void {
        if (n.* < 100) {
            errdefer _ = pop(n).?;
            if (fail) return error.Bad;
        }
    }
    pub fn start() u8 {
        var n: u8 = 43;
        run(&n, false) catch return 0;
        run(&n, true) catch return n;
        return 0;
    }
}.start, 42 };

pub const case_401 = .{ struct {
    fn Box(T: type) type {
        return struct { n: T };
    }
    const Host = struct { buf: ?*Box(u8) = null };
    fn set(h: *Host, src: ?*Box(u8)) void {
        if (src) |b| h.buf = b else h.buf = null;
    }
    pub fn start() u8 {
        var h = Host{};
        var b = Box(u8){ .n = 42 };
        set(&h, &b);
        const p = h.buf orelse return 1;
        set(&h, null);
        if (h.buf != null) return 2;
        return p.n;
    }
}.start, 42 };

pub const case_402 = .{ struct {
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
    const Selected = A;
}.start, 17 };

pub const case_403 = .{ struct {
    const Options = struct { size: ?u64, label: []const u8 = "" };
    const options: Options = .{ .size = 23 };
    pub fn start() usize {
        const size = options.size orelse return 7;
        const State = struct {
            threadlocal var buf: [size]u8 = undefined;
        };
        return State.buf.len;
    }
}.start, 23 };

pub const case_404 = .{ struct {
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
}.typedErrors, 102 };

pub const case_405 = .{ struct {
    fn next(p: *usize) usize {
        const n = p.*;
        p.* += 1;
        return n;
    }
    pub fn main() usize {
        var n: usize = 0;
        var result: usize = 0;
        for (next(&n)..next(&n), next(&n).., next(&n)..next(&n)) |_, i, j| result = i * 100 + j * 10;
        return result + n;
    }
}.main, 235 };

pub const case_406 = .{ struct {
    fn width(x: anytype) @TypeOf(x) {
        const T = @Int(if (x < 0) .signed else .unsigned, @max(16, if (x == 0) 0 else x));
        return @bitSizeOf(T);
    }
    pub fn start() u8 {
        return width(23) + width(0);
    }
}.start, 39 };

pub const case_407 = .{ struct {
    const State = struct { done: bool, code: u8 };
    fn read(n: u8) error{ End, Bad, Full }!u8 {
        if (n == 0) return error.End;
        if (n == 1) return error.Bad;
        if (n == 2) return error.Full;
        return n;
    }
    fn parse(s: *State, n: u8) error{ Invalid, Full, End }!u8 {
        return read(n) catch |err| switch (err) {
            error.End => {
                if (s.done) {
                    return error.End;
                } else {
                    s.code = 3;
                    return error.Invalid;
                }
            },
            error.Full => |e| return e,
            else => {
                s.code = 7;
                return error.Invalid;
            },
        };
    }
    fn probe(n: u8, done: bool) u8 {
        var s: State = .{ .done = done, .code = 0 };
        return parse(&s, n) catch |e| switch (e) {
            error.End => 1,
            error.Invalid => s.code,
            error.Full => 2,
        };
    }
    pub fn start() u8 {
        return probe(0, true) * 100 + probe(0, false) * 10 + probe(1, true) + probe(2, false) + probe(5, false);
    }
}.start, 144 };

pub const case_408 = .{ struct {
    const Item = struct { value: u8 };
    fn List(comptime T: type) type {
        return struct {
            const Self = @This();
            items: []T,
            fn init() Self {
                return Self{ .items = &[_]T{} };
            }
        };
    }
    pub fn start() usize {
        return List(Item).init().items.len;
    }
}.start, 0 };

pub const case_409 = .{ struct {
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
    fn run() !u8 {
        var a = A.init();
        a.put(Value{ .array = A.init() });
        const v = try pass(@as(u8, 1), a.pop().?) orelse return 2;
        return @intFromBool(v == .array);
    }
    pub fn start() u8 {
        return run() catch 3;
    }
}.start, 1 };

pub const case_410 = .{ struct {
    const E = enum(u8) { a = 1, b = 42, _ };
    fn choose(comptime left: bool, x: E, y: @TypeOf(x)) @TypeOf(x, y) {
        return if (left) x else y;
    }
    pub fn start() u8 {
        return @backingInt(choose(false, .a, .b));
    }
}.start, 42 };

pub const case_411 = .{ struct {
    fn Table(comptime T: type) type {
        const bits = if (T == u8) 4 else 8;
        return struct {
            const Delta = @Int(.signed, bits);
            const Code = enum(@Int(.unsigned, bits)) {
                mid = (1 << (bits - 1)) - 1,
                high = (1 << bits) - 2,
                _,
                fn number(self: Code) Delta {
                    return @bitCast(@backingInt(self) -% @backingInt(Code.mid));
                }
            };
            const Entry = struct {
                offset: i32,
                fn limit(self: Entry) i32 {
                    return self.offset + comptime Code.high.number();
                }
            };
        };
    }
    fn limit(comptime T: type) i32 {
        const R = Table(T);
        const e: R.Entry = .{ .offset = 2 };
        return e.limit();
    }
    pub fn start() i32 {
        return limit(u8) + limit(u16);
    }
}.start, 138 };

pub const case_412 = .{ struct {
    const Msg = struct { extra: union { offset: usize, none: void } = .{ .none = {} } };
    fn read(m: Msg) usize {
        return m.extra.offset;
    }
    pub fn start() usize {
        return read(.{ .extra = .{ .offset = 47 } });
    }
}.start, 47 };

pub const case_413 = .{ struct {
    const T = struct {
        const Index = enum(u32) { _ };
    };
    fn merge(a: []const T.Index, b: []const T.Index, out: []T.Index) u32 {
        var o: u32 = 0;
        var i: usize = 0;
        var j: usize = 0;
        while (i < a.len and j < b.len) {
            const x = a[i];
            const y = b[j];
            if (@backingInt(x) < @backingInt(y)) {
                i += 1;
            } else if (@backingInt(x) > @backingInt(y)) {
                j += 1;
            } else {
                out[o] = x;
                o += 1;
                i += 1;
                j += 1;
            }
        }
        return o;
    }
    pub fn start() u8 {
        var out: [4]T.Index = undefined;
        const n = merge(&.{ @fromBackingInt(1), @fromBackingInt(12), @fromBackingInt(20), @fromBackingInt(28) }, &.{ @fromBackingInt(2), @fromBackingInt(12), @fromBackingInt(28), @fromBackingInt(40) }, &out);
        return @intCast(@backingInt(out[0]) + @backingInt(out[1]) + n);
    }
}.start, 42 };

pub const case_414 = .{ struct {
    fn step(p: *u8) error{Full}!bool {
        p.* += 1;
        if (p.* == 5) return error.Full;
        return p.* != 3;
    }
    fn run(p: *u8) error{Full}!bool {
        return done: {
            const saved = p.*;
            if (try step(p) and try step(p)) break :done true;
            p.* = saved;
            break :done false;
        };
    }
    pub fn start() u8 {
        var n: u8 = 0;
        if (!(run(&n) catch return 1)) return 2;
        if (run(&n) catch return 3) return 4;
        var k: u8 = 3;
        _ = run(&k) catch return n * 10 + k;
        return 6;
    }
}.start, 25 };

pub const case_415 = .{ struct {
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
}.triedFails, 1 };

pub const case_416 = .{ struct {
    const E = enum { a, b };
    fn stop() noreturn {
        unreachable;
    }
    fn detect(n: u8) ?E {
        return if (n == 1) .b else null;
    }
    fn run(n: u8) u8 {
        const t: E = switch (n) {
            0 => .a,
            else => detect(n) orelse stop(),
        };
        return if (t == .b) 42 else 0;
    }
    pub fn start() u8 {
        return run(1);
    }
}.start, 42 };

pub const case_417 = .{ struct {
    const Outer = struct {
        const Item = packed struct(u8) {
            kind: Item.Kind,
            bits: u7,
            const Kind = enum(u1) { a, b };
            const U = union(Item.Kind) { a: u8, b };
            fn get(u: Item.U) u8 {
                return switch (u) {
                    .a => |n| n,
                    .b => 2,
                };
            }
        };
    };
    pub fn start() u8 {
        return Outer.Item.get(.{ .a = 40 }) + Outer.Item.get(.b);
    }
}.start, 42 };

pub const case_418 = .{ struct {
    fn pick(comptime T: type) u8 {
        return switch (T) {
            u1, u29 => 1,
            i128 => 2,
            u80, u128 => 3,
            else => 4,
        };
    }
    pub fn start() u8 {
        if (pick(i1) != 4 or pick(i29) != 4) return 1;
        if (pick(u1) != 1 or pick(u29) != 1) return 2;
        if (pick(i128) != 2 or pick(u128) != 3 or pick(u80) != 3) return 3;
        return switch (i29) {
            u29 => @compileError("unsigned"),
            else => switch (void) {
                void => 42,
                else => @compileError("not void"),
            },
        };
    }
}.start, 42 };

pub const case_419 = .{ struct {
    fn make() fn (u8) u8 {
        comptime {
            return struct {
                fn add(x: u8) u8 {
                    return x + 7;
                }
            }.add;
        }
    }
    pub fn start() u8 {
        const f = make();
        return f(35);
    }
}.start, 42 };

pub const case_420 = .{ struct {
    fn same(a: anytype, b: @TypeOf(a)) bool {
        return a == b;
    }
    fn read(comptime T: type, a: T, b: T) u8 {
        const info = @typeInfo(@TypeOf(a)).array;
        if (info.child != *const u8 or info.len != 2) return 0;
        if (!same(a[0], b[0]) or same(a[0], b[1])) return 1;
        return a[0].* * 2 + b[1].*;
    }
    fn pair(a: anytype, b: anytype) u8 {
        return read(@TypeOf(a, b), a, b);
    }
    pub fn start() u8 {
        var x: u8 = 9;
        var y: u8 = 24;
        var a = [_]*u8{ &x, &y };
        _ = &a;
        const b = [_]*const u8{ &x, &y };
        return pair(a, b);
    }
}.start, 42 };

pub const case_421 = .{ struct {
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
    const Input = struct { n: usize, bias: u8 };
    const Other = struct { n: usize, bias: u8 };
    fn apply(x: Input, factor: u8, dest: *usize) void {
        dest.* += x.n * factor + x.bias;
    }
    pub fn start() usize {
        var out: usize = 3;
        const x: Input = .{ .n = 7, .bias = 4 };
        run(apply, .{ x, 5, &out });
        return out;
    }
}.start, 42 };

pub const case_422 = .{ struct {
    const Ast = struct {
        const Index = u32;
    };
    pub fn start() u32 {
        const Node = struct { x: Ast.Index, next: ?*@This() };
        var b: Node = .{ .x = 1, .next = null };
        var a: Node = .{ .x = 9, .next = null };
        a.next = &b;
        const val: Node = .{ .x = 42, .next = null };
        a.next.?.* = val;
        return b.x;
    }
}.start, 42 };

pub const case_423 = .{ struct {
    const E = enum(i33) { x };
    fn Tag(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .@"enum" => |info| info.tag_type,
            else => @compileError("expected enum"),
        };
    }
    pub fn start() u8 {
        const One = enum { x };
        if (@TypeOf(One) != type) return 3;
        if (Tag(One) != u0) return 1;
        const Huge = enum(u257) { x };
        if (Tag(Huge) != u257 or @sizeOf(Huge) != @sizeOf(u257)) return 4;
        if (Tag(E) != i33) return 2;
        return 42;
    }
}.start, 42 };

pub const case_424 = .{ struct {
    const Text = struct { s: []const u8 };
    fn raw(comptime s: []const u8) Text {
        return .{ .s = s };
    }
    fn fill(comptime n: usize) []const u8 {
        const a: [n]u8 = @splat('a');
        return &a;
    }
    fn pad(comptime n: usize) Text {
        const v = if (n == 0) "" else fill(n);
        return raw(v);
    }
    pub fn start() u8 {
        const t = comptime pad(4);
        return if (t.s.len == 4 and t.s[3] == 'a') 42 else 0;
    }
}.start, 42 };

pub const case_425 = .{ struct {
    fn read() u32 {
        const S = struct { bytes: [6:0]u8 };
        const obj = S{ .bytes = "!ABCD?".* };
        return @as(*align(1) const u32, @ptrCast(obj.bytes[1..5])).*;
    }
    pub fn start() u32 {
        const word = comptime read();
        if (word != 0x44434241) unreachable;
        return read();
    }
}.start, 1145258561 };

pub const case_426 = .{ struct {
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
        const value = run(1, 0) catch 6;
        if (log != 3) return 0;
        return value;
    }
}.start, 13 };

pub const case_427 = .{ struct {
    const Outer = struct {
        const U = union(enum) { one: u8, two: void };
        const Tag = enum {
            a,
            b,
            fn which(t: Tag) @typeInfo(U).@"union".tag_type.? {
                return switch (t) {
                    .a => .one,
                    .b => .two,
                };
            }
        };
    };
    pub fn start() u8 {
        return @backingInt(Outer.Tag.b.which());
    }
}.start, 1 };

pub const case_428 = .{ struct {
    const Border = struct {
        where: union(enum) { none, all, other: Locations } = .none,
        const Locations = packed struct { top: bool = false, left: bool = false };
    };
    fn read(b: Border) u8 {
        const loc: Border.Locations = switch (b.where) {
            .none => return 1,
            .all => .{ .top = true, .left = true },
            .other => |loc| loc,
        };
        return if (loc.top) 40 else if (loc.left) 1 else 0;
    }
    pub fn start() u8 {
        return read(.{}) + read(.{ .where = .all }) + read(.{ .where = .{ .other = .{ .left = true } } });
    }
}.start, 42 };

pub const case_429 = .{ struct {
    comptime {
        const x: f32 = undefined;
        @setFloatMode(.strict);
        _ = x / 2.0;
    }
    pub fn start() u8 {
        return 7;
    }
}.start, 7 };

pub const case_430 = .{ struct {
    const arch = @import("builtin").cpu.arch;
    const Code = switch (arch) {
        .arm => @compileError("unused"),
        else => enum(u16) { ok = 0, again = 4, _ },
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
}.start, 2 };

pub const case_431 = .{ struct {
    const Value = union(enum) { none, ptr: *usize };
    const State = struct { n: usize };
    fn get(s: *State) error{Bad}!?Value {
        s.n += 1;
        return .{ .ptr = &s.n };
    }
    fn parse() error{Bad}!Value {
        var state = State{ .n = 9 };
        return try get(&state) orelse unreachable;
    }
    pub fn start() usize {
        const value = parse() catch return 0;
        return if (value == .none) 42 else 0;
    }
}.start, 0 };

pub const case_432 = .{ struct {
    const E = enum(u8) {
        low = 5,
        high = 42,
        fn choose(n: usize) E {
            return if (n > 4) .high else .low;
        }
    };
    const Other = enum(u8) { low = 5, high = 42 };
    const selected: E = .choose(4);
    pub fn start() u8 {
        return @backingInt(selected);
    }
}.start, 5 };

pub const case_433 = .{ struct {
    fn Half(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .int => |info| @Int(.unsigned, (info.bits + 1) / 2),
            else => T,
        };
    }
    fn low(x: anytype) Half(@TypeOf(x)) {
        return @truncate(x);
    }
    pub fn start() u16 {
        return @as(u16, low(@as(u16, 0x1234))) + low(@as(u32, 0x1234));
    }
}.start, 4712 };

pub const case_434 = .{ struct {
    const Arg = union(enum) { a: u8, b: u8 };
    const Row = struct { arg: Arg };
    fn run(flags: [2]bool) u8 {
        var n: u8 = 0;
        for (0..1) |_| {
            var rows: [2]Row = undefined;
            for (flags, 0..) |f, i| {
                rows[i].arg = switch (f) {
                    true => .{ .a = 40 },
                    false => .{ .b = 2 },
                };
            }
            n += rows[0].arg.a + rows[1].arg.b;
        }
        return n;
    }
    pub fn start() u8 {
        return run(.{ true, false });
    }
}.start, 42 };

pub const case_435 = .{ struct {
    fn read(T: type, fail: bool) error{Bad}!T {
        if (fail) return error.Bad;
        if (@typeInfo(T).vector.len == 0) return T{};
        if (@typeInfo(T).vector.child == bool) return .{ true, false, true };
        return .{ 5, 42, 9 };
    }
    pub fn start() u8 {
        const e = read(@Vector(0, bool), false) catch return 1;
        if (@TypeOf(e) != @Vector(0, bool)) return 2;
        const b = read(@Vector(3, bool), false) catch return 3;
        if (!b[0] or b[1] or !b[2]) return 4;
        const a = read(@Vector(3, u8), false) catch return 5;
        _ = read(@Vector(0, u8), true) catch return a[1];
        return 6;
    }
}.start, 42 };

pub const case_436 = .{ struct {
    const Batch = struct { rows: [][2]u32, index: usize };
    fn read(b: Batch) u32 {
        const row = b.rows[b.index * 2];
        return row[1];
    }
    pub fn start() u32 {
        var data = [4][2]u32{ .{ 1, 2 }, .{ 3, 4 }, .{ 5, 42 }, .{ 7, 19 } };
        return read(.{ .rows = &data, .index = 1 });
    }
}.start, 42 };

pub const case_437 = .{ struct {
    fn Index(comptime E: type) type {
        const n = @typeInfo(E).@"enum".field_names.len;
        return struct {
            pub const count: comptime_int = n;
        };
    }
    fn Storage(comptime n: usize) type {
        return struct { bytes: [n]u8 };
    }
    fn Map(comptime E: type) type {
        return struct {
            const Indexer = Index(E);
            const Bits = Storage(Indexer.count);
            bits: Bits,
        };
    }
    pub fn start() u8 {
        const A = enum { x, y };
        const B = enum { a, b, c, d };
        return @sizeOf(Map(B)) * 10 + @sizeOf(Map(A));
    }
}.start, 42 };

pub const case_438 = .{ struct {
    const Item = struct {
        n: u8,
        fn get(self: Item, fail: bool) error{Busy}!Item {
            if (fail) return error.Busy;
            return self;
        }
    };
    fn read(item: Item, fail: bool) error{Busy}!u8 {
        var copy = try item.get(fail);
        copy.n += 5;
        return item.n + copy.n;
    }
    pub fn start() u8 {
        const item = Item{ .n = 15 };
        return (read(item, false) catch 1) + (read(item, true) catch 7);
    }
}.start, 42 };

pub const case_439 = .{ struct {
    fn double(x: u8) u8 {
        return x * 2;
    }
    const Ops = struct {
        payload: []const u8,
        const Owner = @This();
        fn read() u8 {
            const Row = struct { n: u8 = 17 };
            const row = Row{};
            const bytes = [_]u8{ row.n, 1 };
            var n: u8 = @truncate(@as(u16, @bitCast(bytes)));
            @call(.always_inline, Owner.update, .{ u8, &n, double });
            return n;
        }
        fn update(comptime T: type, noalias p: *T, comptime op: fn (T) T) void {
            p.* = @call(.always_inline, op, .{p.*}) + 8;
        }
    };
    pub fn start() u8 {
        return Ops.read();
    }
}.start, 42 };

pub const case_440 = .{ struct {
    noinline fn check(comptime T: type, x: T, y: T) u8 {
        if ((x & y) != 112091630394352483958813044210103493120) return 1;
        if ((x | y) != -176540829243833727255509396017464646) return 2;
        if ((-226854911280625642302767490263275623766 ^ x) != -112268171223596317686068553606120957766) return 3;
        if (~x != -338770000845734292534325025077361652241) return 4;
        if (~y != 226854911280625642302767490263275623765) return 5;
        return 42;
    }
    fn known(comptime T: type, comptime x: T, comptime y: T) u8 {
        if (~y != 226854911280625642302767490263275623765) return 6;
        if ((x & y) != 112091630394352483958813044210103493120) return 7;
        if ((x | y) != -176540829243833727255509396017464646) return 8;
        if ((x ^ y) != -112268171223596317686068553606120957766) return 9;
        if (~x != -338770000845734292534325025077361652241) return 10;
        return check(T, x, y);
    }
    pub fn start() u8 {
        return known(i129, 338770000845734292534325025077361652240, -226854911280625642302767490263275623766);
    }
}.start, 42 };

pub const case_441 = .{ struct {
    fn mark(p: *u8, digit: u8) u32 {
        p.* = p.* * 10 + digit;
        return digit;
    }
    fn read(xs: anytype) u8 {
        if (@TypeOf(xs[1]) != u32) return 99;
        return @intCast(xs[1]);
    }
    fn run(flag: bool) u8 {
        var n: u8 = 0;
        const v = read(.{ mark(&n, 1), if (flag) mark(&n, 2) else mark(&n, 3), mark(&n, 4) });
        if (v != (if (flag) @as(u8, 2) else @as(u8, 3))) return 0;
        return n;
    }
    pub fn start() u8 {
        return if (run(true) == 124) run(false) else 0;
    }
}.start, 134 };

pub const case_442 = .{ struct {
    inline fn make(comptime E: type, comptime nums: []const comptime_int) []const E {
        comptime {
            var a: [nums.len]E = undefined;
            for (&a, nums) |*e, n| e.* = @fromBackingInt(@intCast(n));
            const final = a;
            return &final;
        }
    }
    inline fn tags(comptime E: type) []const E {
        return comptime make(E, @typeInfo(E).@"enum".field_values);
    }
    fn dense(comptime T: type) type {
        for (tags(T), 0..) |value, i| {
            if (@backingInt(value) != i) break;
        } else {
            return T;
        }
        return void;
    }
    pub fn start() u8 {
        const E = enum(i16) { a = -511, b = 42 };
        const items = tags(E);
        const One = enum { only };
        const singleton = tags(One);
        if (singleton.len != 1 or singleton[0] != One.only) return 2;
        const U = union(enum) { x: u8, y: void, z: bool };
        const Tag = @typeInfo(U).@"union".tag_type.?;
        const generated = tags(Tag);
        if (generated.len != 3 or generated[2] != Tag.z) return 3;
        if (dense(Tag) != Tag) return 4;
        return if (items.len == 2 and items[0] == E.a and items[1] == E.b) 42 else 1;
    }
}.start, 42 };

pub const case_443 = .{ struct {
    pub fn start() u8 {
        inline for ([_]type{ f80, f128 }) |T| {
            comptime var x: T = undefined;
            x = 0x1.0000000000000001p0;
            if (@TypeOf(x) != T or (x == 1.0) != (T == f80)) return 1;
            x = -3.5;
            if (x != -3.5) return 2;
        }
        return 42;
    }
}.start, 42 };

pub const case_444 = .{ struct {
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
        direction: Direction = .forward,
    };
}.start, 149 };

pub const case_445 = .{ struct {
    const Table = struct { x: [3]f64, f: fn (f64) f64, scale: f64, enabled: bool };
    fn twice(x: f64) f64 {
        return 2.0 * x;
    }
    fn make(comptime r: f64, comptime f: fn (f64) f64) Table {
        var t: Table = undefined;
        t.f = f;
        t.scale = r;
        t.enabled = true;
        t.x[0] = t.scale;
        for (t.x[1..3], 0..) |*entry, i| entry.* = t.f(t.x[i]);
        return t;
    }
    const table = blk: {
        break :blk make(5.25, twice);
    };
    fn read(comptime t: Table) u8 {
        if (!t.enabled or t.scale != 5.25) return 1;
        return @intFromFloat(t.f(t.x[2]));
    }
    pub fn start() u8 {
        return read(table);
    }
}.start, 42 };

pub const case_446 = .{ struct {
    fn clamp(x: f80) f80 {
        return @min(2.0, x, 1.5);
    }
    pub fn start() u8 {
        inline for ([_]type{ f80, f128 }) |T| {
            const x: comptime_float = @max(1e-6, @as(T, 0.5));
            if (x != 0.5) return 1;
            const y = @min(@as(T, 3.0), -0.25);
            if (@TypeOf(y) != T or y != -0.25) return 2;
        }
        if (clamp(3.0) != 1.5 or clamp(-1.0) != -1.0) return 3;
        return 42;
    }
}.start, 42 };

pub const case_447 = .{ struct {
    const Cpu = struct {
        const Feature = struct {
            const Set = struct {
                n: [len]u8,
                const len = @divCeil(needed, 8);
                const needed = 15;
                const empty: Set = .{ .n = @splat(17) };
            };
            pub fn Methods(comptime F: type) type {
                return struct {
                    pub fn build(features: []const F) Set {
                        if (features.len == 0) return Set.empty;
                        return .{ .n = .{ 0, @backingInt(features[0]) } };
                    }
                };
            }
        };
    };
    const Owner = Cpu.Feature;
    const Flag = enum(u8) { fast = 42 };
    const Wrong = enum(u8) { fast = 42 };
    const make = Owner.Methods(Flag).build;
    pub fn start() u8 {
        return make(&.{.fast}).n[1];
    }
}.start, 42 };

pub const case_448 = .{ struct {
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
        saved = @intFromPtr(bytes.ptr);
        return .{ .value = bytes[0] };
    }
}.start, 29 };

pub const case_449 = .{ struct {
    const Z = struct {};
    fn bump(p: []u8) void {
        p[0] += 1;
    }
    fn pick(before: [2]u8, _: void, _: Z, n: u128, after: []const u8) u8 {
        return before[0] * 10 + after[0] + @as(u8, @truncate(n >> 64));
    }
    fn run(cb: *const fn ([2]u8, void, Z, u128, []const u8) u8) u8 {
        var a = [_]u8{ 3, 8 };
        return cb(a, bump(&a), .{}, 0x80000000000000009, &a);
    }
    pub fn start() u8 {
        return run(pick);
    }
}.start, 42 };

pub const case_450 = .{ struct {
    var saved: usize = 0;
    const Handle = struct {
        ctx: *anyopaque,
        get: *const fn (*anyopaque) u8,
        inline fn select(h: Handle, items: anytype, n: usize) error{Bad}!@TypeOf(items) {
            if (h.get(h.ctx) != n) return error.Bad;
            saved = @intFromPtr(items.ptr);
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

pub const case_451 = .{ struct {
    const A = opaque {};
    const B = opaque {};
    fn keep(p: *A) *A {
        var q = p;
        _ = &q;
        return q;
    }
    pub fn start() u32 {
        var x: u32 = 37;
        const a: *A = @ptrCast(&x);
        const saved: *const A = keep(a);
        const view: *const u32 = @ptrCast(@alignCast(saved));
        const erased: ?*align(@alignOf(u32)) anyopaque = &x;
        var current: *align(4) anyopaque = &x;
        current = erased.?;
        const write: *u32 = @ptrCast(current);
        write.* += 5;
        return view.*;
    }
}.start, 42 };

pub const case_452 = .{ struct {
    const R = struct { n: u8 };
    pub fn start() u8 {
        const original = R{ .n = 17 };
        var copy = if (true) original else R{ .n = 30 };
        copy.n += 3;
        return original.n + copy.n;
    }
}.start, 37 };

pub const case_453 = .{ struct {
    const A = struct {
        fn twice(n: u8) u8 {
            return n * 2;
        }
        const B = struct {
            fn run(n: anytype) u8 {
                const Ops = struct {
                    fn calc(x: anytype) u8 {
                        return twice(x);
                    }
                };
                return Ops.calc(n);
            }
        };
    };
    pub fn start() u8 {
        return A.B.run(@as(u8, 21));
    }
}.start, 42 };

pub const case_454 = .{ struct {
    const Opt = enum(u32) { none = 0xffffffff, _ };
    const S = struct {
        head: packed struct(u32) { tag: Tag, _: u30 = undefined },
        ch: Ch,
        pub const Tag = enum(u2) { a, b, c };
        pub const Ch = union {
            pub const len = 4;
            small: [len]Opt,
            other: struct { start: u32, end: u32 },
        };
    };
    noinline fn fill(s: *S, tag: S.Tag) void {
        s.* = .{ .head = .{ .tag = tag }, .ch = .{ .small = @splat(.none) } };
    }
    pub fn start() u8 {
        var s: S = undefined;
        fill(&s, .c);
        if (s.head.tag != .c or s.ch.small[0] != .none or s.ch.small[3] != .none) return 1;
        s.ch.small[2] = @fromBackingInt(9);
        if (s.ch.small[1] != .none or @backingInt(s.ch.small[2]) != 9) return 2;
        s.ch = .{ .other = .{ .start = 5, .end = 37 } };
        return @intCast(s.ch.other.start + s.ch.other.end);
    }
}.start, 42 };

pub const case_455 = .{ struct {
    const P = packed struct(i16) { x: u7, y: u9 = 325 };
    const U = extern union { n: u32, p: *anyopaque };
    pub fn start() u8 {
        const p = @typeInfo(P).@"struct";
        if (p.layout != .@"packed" or p.backing_integer != i16) return 1;
        if (p.field_attrs[1].defaultValue(p.field_types[1]).? != 325) return 2;
        const u = @typeInfo(U).@"union";
        if (u.layout != .@"extern" or u.field_types[1] != *anyopaque) return 3;
        if (u.field_types[0] != u32 or u.field_attrs[1].@"align" != null) return 4;
        const t = @typeInfo(@TypeOf(.{ "zig", @as(u16, 511) })).@"struct";
        const text = t.field_attrs[0].defaultValue(t.field_types[0]).?;
        if (text[1] != 'i') return 5;
        if (t.field_attrs[1].defaultValue(t.field_types[1]).? != 511) return 6;
        const f = @typeInfo(fn (u8, u32) void).@"fn";
        if (f.param_types[1].? != u.field_types[0]) return 7;
        const a = @typeInfo(@TypeOf(.{ .n = @as(u8, 43) })).@"struct";
        return @as(*const u8, @ptrCast(a.field_attrs[0].default_value_ptr)).*;
    }
}.start, 43 };

pub const case_456 = .{ struct {
    fn advance(ptr: anytype, n: usize) ?@TypeOf(ptr) {
        if (n == 0) return null;
        return @alignCast(ptr + n);
    }
    pub fn start() usize {
        const ptr: [*]align(8) const u16 = @ptrFromInt(32);
        if (advance(ptr, 0) != null) return 1;
        const next: [*]align(8) const u16 = advance(ptr, 4).?;
        return @intFromPtr(next);
    }
}.start, 40 };

pub const case_457 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 205, b, c = 26, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 152 };

pub const case_458 = .{ struct {
    const Key = enum(u8) { a = 6, b = 39 };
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
}.start, 26 };

pub const case_459 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { value: T };
    }
    fn Other(comptime T: type) type {
        return struct { value: T };
    }
    fn Calc(comptime T: type) type {
        const Item = Box(T);
        return struct {
            fn run(a: anytype) Item {
                var r = switch (@TypeOf(a)) {
                    Other(T) => Item{ .value = 9 },
                    Item => a,
                    else => @compileError("unexpected"),
                };
                r.value += 1;
                return r;
            }
        };
    }
    pub fn start() u8 {
        const a = Box(u8){ .value = 41 };
        const b = Calc(u8).run(a);
        return b.value + (a.value - 41);
    }
}.start, 42 };

pub const case_460 = .{ struct {
    const W = struct {
        path: ?[]u8 = null,
        fn set(w: *@This(), x: []u8) void {
            w.path = x[1..];
        }
    };
    pub fn start() u8 {
        var buf = [_]u8{ 3, 42 };
        return read(&W.set, &buf).?[0];
    }
    fn read(cb: *const fn (*W, []u8) void, x: []u8) ?[]u8 {
        var w = W{};
        cb(&w, x);
        return w.path;
    }
}.start, 42 };

pub const case_461 = .{ struct {
    const Word = usize;
    const Table = struct { a: [6]Word, b: [6]u8 };
    const table: Table = init: {
        var b: [6]u8 = @splat(0);
        var a: [6]Word = @splat(0);
        for (2..6) |i| {
            b[i] = @intCast(i + 3);
            a[i] = i * b[i];
        }
        break :init Table{ .a = a, .b = b };
    };
    fn pick(i: u8) usize {
        const copy = table;
        return table.a[i] + copy.b[i];
    }
    pub fn start() usize {
        return pick(0) + pick(2) + pick(5);
    }
}.start, 63 };

pub const case_462 = .{ struct {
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
        const p = &v;
        return p.get(v.set(x));
    }
}.start, 8 };

pub const case_463 = .{ struct {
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
    const Result = struct { handle: Handle, n: u8 };
    fn run(h: Handle) Result {
        var b = Buffer{ .bytes = .{ 7, 37 } };
        const n = b.read(h);
        return .{ .handle = h, .n = n };
    }
    pub fn start() u8 {
        var n: u8 = 3;
        return run(.{ .ptr = &n, .call = leaf }).n;
    }
    fn relay(h: Handle, b: *Buffer) u8 {
        _ = b;
        return h.call(h.ptr);
    }
}.start, 42 };

pub const case_464 = .{ struct {
    const A = struct {};
    const B = struct {};
    const Impl = B;
    fn choose(p: anytype, present: bool) switch (Impl) {
        A => u8,
        B => ?*anyopaque,
        else => @compileError("unhandled type"),
    } {
        if (present) return p;
        return null;
    }
    pub fn start() u8 {
        var n: u8 = 42;
        if (choose(&n, false) != null) return 1;
        const p: *u8 = @ptrCast(choose(&n, true) orelse return 2);
        return p.*;
    }
}.start, 42 };

pub const case_465 = .{ struct {
    fn diff(a: anytype, b: @TypeOf(a)) u8 {
        return switch (a) {
            inline else => |v, tag| return v[1] - @field(b, @tagName(tag))[0],
        };
    }
    fn read(comptime T: type, items: []const T) u8 {
        if (T == u8) return 1;
        return diff(items[0], items[1]);
    }
    pub fn start() u8 {
        const U = union(enum) { x: [2]u8, y: [3]u8 };
        const arr = [_]U{ .{ .y = .{ 1, 50, 3 } }, .{ .y = .{ 8, 2, 5 } } };
        return read(U, &arr);
    }
}.start, 42 };

pub const case_466 = .{ struct {
    const Inner = struct { keys: [*]const []const u8, len: usize };
    const Outer = struct { inner: *const Inner };
    inline fn make() Outer {
        comptime {
            const E = @Enum(u8, .exhaustive, &.{ "red", "green" }, &.{ 3, 7 });
            const names = @typeInfo(E).@"enum".field_names;
            var keys: [names.len][]const u8 = names[0..names.len].*;
            keys[0] = keys[1];
            const final = keys;
            return .{ .inner = &.{ .keys = &final, .len = names.len } };
        }
    }
    pub fn start() u8 {
        const x = make();
        if (x.inner.keys[0].ptr != x.inner.keys[1].ptr) unreachable;
        return x.inner.keys[0][1];
    }
}.start, 114 };

pub const case_467 = .{ struct {
    fn List(comptime n: usize) type {
        return struct {
            heads: [n]?*Item = @splat(null),
            const Item = struct { value: u8 };
        };
    }
    fn visit(value: anytype) u8 {
        switch (@typeInfo(@TypeOf(value))) {
            .array => |a| {
                if (@typeInfo(a.child) != .optional) return 2;
                return scan(&value);
            },
            else => unreachable,
        }
    }
    fn scan(ptr: anytype) u8 {
        for (ptr, 0..) |head, i| if (head) |it| return it.value + @as(u8, @intCast(i));
        return 1;
    }
    pub fn start() u8 {
        const L = List(3);
        var list = L{};
        var items: [1]L.Item = undefined;
        items[0].value = 40;
        list.heads[2] = &items[0];
        return visit(@field(list, "heads"));
    }
}.start, 42 };

pub const case_468 = .{ struct {
    const Token = struct { loc: struct { start: u32, end: u32 } };
    pub fn start() u32 {
        var n: u32 = 0;
        var i: u32 = 0;
        while (i < 4) : (i += 1) {
            var tok: Token = .{ .loc = .{ .start = i, .end = 1 } };
            if (i == 2) tok.loc = .{ .start = tok.loc.start, .end = 39 };
            n += tok.loc.end;
        }
        return n;
    }
}.start, 42 };

pub const case_469 = .{ struct {
    fn sum(limit: u8) u8 {
        var total: u8 = 0;
        var i: u8 = 0;
        while (i < limit) : (i += 1) {
            const a: u8, const b = pair: {
                if (i == 1) break :pair .{ 7, i };
                break :pair .{ i, @as(u8, 2) };
            };
            total += a + b;
        }
        return total;
    }
    pub fn start() u8 {
        return sum(3);
    }
}.start, 14 };

pub const case_470 = .{ struct {
    const Kind = enum { a, b, c, d };
    const R = struct {
        mask: @TypeOf(default) = default,
        const default: [@typeInfo(Kind).@"enum".field_names.len]bool = b: {
            var bits: [@typeInfo(Kind).@"enum".field_names.len]bool = @splat(false);
            bits[@backingInt(Kind.b)] = true;
            bits[@backingInt(Kind.d)] = true;
            break :b bits;
        };
    };
    fn make() R {
        return .{};
    }
    pub fn start() u8 {
        const r = make();
        if (r.mask[0] or !r.mask[1] or r.mask[2] or !r.mask[3]) return 1;
        return 42;
    }
}.start, 42 };

pub const case_471 = .{ struct {
    fn get(v: bool) error{Bad}!?[:'\n']const u8 {
        if (!v) return null;
        const bytes = "*\n";
        return bytes[0..1 :'\n'];
    }
    pub fn start() u8 {
        if ((get(false) catch return 1) != null) return 2;
        const line = (get(true) catch return 3) orelse return 4;
        if (line[line.len] != '\n') return 5;
        return line[0];
    }
}.start, 42 };

pub const case_472 = .{ struct {
    const Kind = enum(u32) { first = 1, _ };
    const Header = extern struct { kind: Kind, size: u64 };
    pub fn start() u8 {
        inline for (@typeInfo(Header).@"struct".field_types) |T| {
            switch (@typeInfo(T)) {
                .@"enum" => |e| return @bitSizeOf(e.tag_type),
                else => {},
            }
        }
        return 0;
    }
}.start, 32 };

pub const case_473 = .{ struct {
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
    }
}.start, 42 };

pub const case_474 = .{ struct {
    fn pick(x: f128) u8 {
        const y, const i: ?usize = pair: {
            if (x < 4) {
                if (x < 1) return 31;
                break :pair .{ x, null };
            } else {
                const z = x + 2;
                if (z < 8) {
                    break :pair .{ z, 0 };
                } else {
                    break :pair .{ z * 2, 3 };
                }
            }
        };
        const n: u8 = @intFromFloat(y);
        if (i) |idx| return n + @as(u8, @intCast(idx));
        return n + 10;
    }
    pub fn start() u8 {
        return pick(0) + pick(2) + pick(4) + pick(6);
    }
}.start, 68 };

pub const case_475 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            fn read(base: anytype, key: T, extra: u8) u8 {
                return base + key + extra;
            }
        };
    }
    pub fn start() u8 {
        return Table(u0).read(@as(u8, 30), 0, 5);
    }
}.start, 35 };

pub const case_476 = .{ struct {
    fn address(comptime data: []const u8) *const []const u8 {
        return &struct {
            const held: []const u8 = data;
        }.held;
    }
    pub fn start() u8 {
        const word = "abab";
        return if (address(word[0..2]) == address(word[0..1])) 31 else 43;
    }
}.start, 43 };

pub const case_477 = .{ struct {
    const Action = extern struct { pad: usize, flags: u32 };
    fn inspect(noalias act: ?*const Action) u32 {
        if (act) |new| return new.flags;
        return 2;
    }
    pub fn start() u32 {
        const a = Action{ .pad = 82, .flags = 5 };
        const b = Action{ .pad = 39, .flags = 8 };
        return inspect(&a) + inspect(&b) + inspect(null);
    }
}.start, 15 };

pub const case_478 = .{ struct {
    pub fn start() u8 {
        return adjust(10, .pos) + adjust(8, .neg);
    }
    fn adjust(x: u8, comptime sign: enum { neg, pos }) u8 {
        if (sign == .neg) return x - 3;
        return x + 1;
    }
}.start, 16 };

pub const case_479 = .{ struct {
    fn bits(comptime T: type, a: []const T) u8 {
        var result: u8 = 0;
        for (a) |b| result = result * 2 + @as(u8, @intFromBool(b));
        return result;
    }
    fn Mask(comptime T: type) type {
        return @Vector(@typeInfo(T).vector.len, bool);
    }
    inline fn cmp(comptime T: type, a: T, b: T) Mask(T) {
        return a <= b;
    }
    pub fn main() u8 {
        const nan: f32 = @bitCast(@as(u32, 0x7fc00000));
        const mask = comptime cmp(@Vector(4, f32), .{ -2, -0.0, 1, nan }, .{ 1, 0.0, -2, 0 });
        const result = [4]bool{ mask[0], mask[1], mask[2], mask[3] };
        return bits(bool, &result);
    }
}.main, 12 };

pub const case_480 = .{ struct {
    const F = packed struct { mode: Mode, active: bool };
    pub fn start() usize {
        return @bitSizeOf(F);
    }
    const Mode = enum(u5) { a, b };
}.start, 6 };

pub const case_481 = .{ struct {
    pub fn probe() usize {
        var x align(32) = @as(u32, 17);
        const p: *u32 = &x;
        p.* += 2;
        if (@typeInfo(@TypeOf(p)).pointer.attrs.@"align" != null) return 0;
        return @intFromPtr(p) % 32 + x;
    }
}.probe, 19 };

pub const case_482 = .{ struct {
    const Handle = struct { ptr: ?*anyopaque };
    const Result = struct { bytes: []const u8, count: u8 };
    fn tail(buf: []const u8) ?[]const u8 {
        if (buf.len < 2) return null;
        return buf[1..];
    }
    fn init(h: Handle, bytes: []const u8) !Result {
        if (h.ptr != null) return error.Busy;
        return .{ .bytes = view(bytes), .count = bytes[0] };
    }
    fn wrap(h: Handle) error{ Busy, Short }!Result {
        var buf = [_]u8{ 7, 19 };
        const bytes = tail(&buf) orelse return error.Short;
        if (init(h, bytes)) |r| return r else |err| return err;
    }
    pub fn start() u8 {
        const r = wrap(.{ .ptr = null }) catch return 1;
        return r.bytes[0] + r.count;
    }
    fn view(bytes: []const u8) []const u8 {
        _ = bytes;
        return "A";
    }
}.start, 84 };

pub const case_483 = .{ struct {
    fn f(x: i21) i64 {
        return x *% 2;
    }
    pub fn start() i64 {
        return f(-1048576);
    }
}.start, 0 };

pub const case_484 = .{ struct {
    fn read(xs: anytype, tail: u8) u8 {
        const first: void = xs[0];
        _ = first;
        if (xs.len == 1) return tail;
        return xs[1] - tail;
    }
    pub fn start() u8 {
        return read(.{{}}, 5) + read(.{ {}, @as(u8, 40) }, 3);
    }
}.start, 42 };

pub const case_485 = .{ struct {
    pub fn start() u8 {
        const S = struct { x: u8, y: u8 };
        var a: S = .{ .x = 7, .y = 11 };
        const p = &a;
        var b = p.*;
        const q = &b;
        q.x = 2;
        p.y = 3;
        return a.x + b.y + q.x;
    }
}.start, 20 };

pub const case_486 = .{ struct {
    const Flags = packed struct(u16) { low: u8, high: u8 };
    fn combine(args: anytype) u8 {
        const flags = args[1];
        return args[0] + flags.high;
    }
    fn read(bits: u16) u8 {
        const flags: Flags = @bitCast(bits);
        return combine(.{ @as(u8, 2), flags });
    }
    pub fn start() u8 {
        return read(0x2803);
    }
}.start, 42 };

pub const case_487 = .{ struct {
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
    fn get(x: *u8, n: u8) anyerror!*u8 {
        try check(n);
        if (n == 2) return error.Second;
        return x;
    }
}.run, 30 };

pub const case_488 = .{ struct {
    const Node = struct { next: ?*Node };
    const List = struct { first: ?*Node };
    var saved: usize = 0;
    const Item = struct {
        context: *anyopaque,
        bytes: []const u8,
        node: Node,
        fn visit(item: *Item) void {
            saved = saved * 10 + (item.bytes[0] - '0');
        }
    };
    fn walk(list: *List) void {
        var next = list.first;
        while (next) |node| {
            const item: *Item = @alignCast(@fieldParentPtr("node", node));
            next = node.next;
            item.visit();
        }
    }
    pub fn start() usize {
        var context: usize = 0;
        var b: Item = .{ .context = &context, .bytes = "2", .node = .{ .next = null } };
        var a: Item = .{ .context = &context, .bytes = "4", .node = .{ .next = &b.node } };
        var list: List = .{ .first = &a.node };
        walk(&list);
        return saved;
    }
}.start, 42 };

pub const case_489 = .{ struct {
    noinline fn raw(comptime n: usize, x: @Int(.signed, n)) @Int(.unsigned, n) {
        return @as(@Int(.unsigned, n), @bitCast(x));
    }
    noinline fn signed(comptime n: usize, x: @Int(.unsigned, n)) @Int(.signed, n) {
        return @as(@Int(.signed, n), @bitCast(x));
    }
    pub fn start() u8 {
        inline for (.{ 64, 65, 128, 129, 193 }) |n| {
            const half = 1 << (n - 1);
            if (raw(n, -half + 37) != half + 37) return 1;
            if (signed(n, half + 37) != -half + 37) return 2;
        }
        return 0;
    }
}.start, 0 };

pub const case_490 = .{ struct {
    const U = union(enum) { small: u32, large: u64 };
    fn eql(a: *const U, b: *const U) bool {
        return switch (a.*) {
            .small => |x| switch (b.*) {
                .small => |y| x == y,
                else => false,
            },
            .large => |x| switch (b.*) {
                .large => |y| x == y,
                else => false,
            },
        };
    }
    pub fn start() u8 {
        var a = U{ .small = 7 };
        var b = U{ .small = 8 };
        var c = U{ .large = 7 };
        var d = U{ .large = 0x100000007 };
        if (!eql(&a, &a) or eql(&a, &b)) return 1;
        if (!eql(&d, &d) or eql(&c, &d)) return 2;
        if (eql(&a, &c) or eql(&c, &a)) return 3;
        return 0;
    }
}.start, 0 };

pub const case_491 = .{ struct {
    const base = 11;
    const expected = 16;
    pub fn start() u8 {
        const R = struct { a: u8 = base, b: u8 };
        const r = R{ .b = 5 };
        if (r.a + r.b != expected) @compileError("lost constant");
        var changed = r;
        changed.b = 7;
        return changed.a + changed.b;
    }
}.start, 18 };

pub const case_492 = .{ struct {
    const Item = struct { text: []const u8 };
    fn make(n: u8) !Item {
        if (n == 0) return error.Skip;
        if (n == 3) return error.Bad;
        var buf = [_]u8{ n, 4 };
        const item = read(&buf);
        return item;
    }
    pub fn start() u32 {
        var sum: u32 = 0;
        var n: u8 = 0;
        while (n < 4) : (n += 1) {
            if (make(n)) |item| {
                sum += item.text[0];
            } else |err| switch (err) {
                error.Skip => continue,
                else => return sum + 1,
            }
        }
        return 99;
    }
    fn read(bytes: []const u8) Item {
        return .{ .text = if (bytes[0] == 1) "A" else "B" };
    }
}.start, 132 };

pub const case_493 = .{ struct {
    const Loc = struct { line: u32, uri: []const u8 };
    const Def = union(enum) { loc: Loc, links: []const Loc };
    var bad: u32 = 0;
    fn find(n: u32, links: []const Loc) error{Bad}!?Def {
        if (n == 0) return error.Bad;
        if (n == 1) return null;
        if (n == 2) return .{ .loc = .{ .line = 9, .uri = "abc" } };
        return .{ .links = links };
    }
    fn request(out: *anyopaque, n: u32, links: []const Loc) void {
        const r: *?Def = @ptrCast(@alignCast(out));
        r.* = find(n, links) catch |err| {
            if (err == error.Bad) bad += 1;
            return;
        };
    }
    fn score(d: ?Def) u32 {
        const v = d orelse return 1;
        return switch (v) {
            .loc => |l| l.line + @as(u32, @intCast(l.uri.len)),
            .links => |s| s[1].line + @as(u32, @intCast(s.len)),
        };
    }
    pub fn start() u8 {
        const links = [_]Loc{ .{ .line = 9, .uri = "abc" }, .{ .line = 4, .uri = "z" } };
        var d: ?Def = null;
        request(&d, 2, &links);
        request(&d, 0, &links);
        const a = score(d);
        request(&d, 1, &links);
        const b = score(d);
        request(&d, 3, &links);
        return @intCast(a + b + score(d) + bad * 23);
    }
}.start, 42 };

pub const case_494 = .{ struct {
    const Stamp = struct { n: i96 };
    const R = struct { item: ?Stamp, other: Stamp };
    fn make(skip: bool, n: i128) R {
        return .{ .item = if (skip) null else .{ .n = @intCast(n) }, .other = .{ .n = @intCast(n - 1) } };
    }
    pub fn start() u8 {
        const r = make(true, 0x800000000000000000000000);
        if (r.item != null) return 1;
        return 37;
    }
}.start, 37 };

pub const case_495 = .{ struct {
    const View = struct { bytes: []u8 };
    const Table = struct { n: u32 };
    const Reader = struct {
        table: *const Table,
        context: ?*anyopaque,
        view: View,
        fn size(r: *Reader) u32 {
            return r.table.n + r.view.bytes[0];
        }
    };
    fn discard(view: *View) u32 {
        const r: *Reader = @alignCast(@fieldParentPtr("view", view));
        return r.size();
    }
    pub fn start() u32 {
        var bytes = [_]u8{ 5, 9 };
        const table = Table{ .n = 37 };
        var reader = Reader{ .table = &table, .context = null, .view = .{ .bytes = &bytes } };
        return discard(&reader.view);
    }
}.start, 42 };

pub const case_496 = .{ struct {
    const Location = struct { line: u64, file: []const u8 };
    const Item = struct { loc: ?Location };
    fn get(n: u8, file: []const u8) error{ Missing, Bad }!Location {
        if (n == 0) return error.Missing;
        if (n == 1) return error.Bad;
        return .{ .line = 3, .file = file };
    }
    fn read(item: Item) u8 {
        const loc = item.loc orelse return 7;
        return loc.file[1];
    }
    fn check(n: u8) u8 {
        var seen: u8 = 1;
        const value = read(.{ .loc = get(n, "Zig") catch |err| switch (err) {
            error.Missing => a: {
                seen += 3;
                break :a null;
            },
            else => b: {
                seen += 9;
                break :b null;
            },
        } });
        return value + seen;
    }
    pub fn start() u8 {
        return check(0) * 2 + check(1) + check(2);
    }
}.start, 145 };

pub const case_497 = .{ struct {
    const C = struct { n: u8 };
    const Other = struct { n: u8 };
    const P = struct { tag: u8, child: C, other: Other };
    fn get(p: *const P) u8 {
        return p.tag;
    }
    fn read(c: *const C) u8 {
        const p: *const P = @fieldParentPtr("child", c);
        return get(p);
    }
    pub fn start() u8 {
        const p = P{ .tag = 31, .child = .{ .n = 3 }, .other = .{ .n = 17 } };
        return read(&p.child);
    }
}.start, 31 };

pub const case_498 = .{ struct {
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

pub const case_499 = .{ struct {
    noinline fn f(x: u129, y: u129) u8 {
        return @intFromBool(x * y == 1 << 128);
    }
    pub fn start() u8 {
        return f(1 << 64, 1 << 64);
    }
}.start, 1 };

pub const case_500 = .{ struct {
    fn Message(comptime T: type) type {
        return union(enum) {
            request: Request,
            none,
            pub const Request = struct {
                n: Params,
                pub const Params = T;
            };
            const State = union(enum) { request: Request.Params, other };
            pub fn size() u8 {
                return @sizeOf(State);
            }
        };
    }
    fn make(comptime T: type) type {
        var fields: [2]type = undefined;
        fields[0] = T;
        fields[1] = void;
        return @Union(.auto, enum(u8) { num = 9, other = 2 }, &.{ "num", "other" }, &fields, &@splat(.{}));
    }
    pub fn start() u8 {
        const small = Message(make(u8)).size();
        const big = Message(make(u64)).size();
        return small * 10 + big;
    }
}.start, 54 };

pub const case_501 = .{ struct {
    const data = [_]u8{ 11, 39, 13, 8 };
    const View = struct { bytes: []const u8 };
    const T = struct {
        view: View,
        pub const initial: T = init: {
            const buf: []const u8 = &data;
            break :init .{ .view = .{ .bytes = buf[1..] } };
        };
    };
    pub fn start() u8 {
        const t: T = .initial;
        if (@intFromPtr(t.view.bytes.ptr) != @intFromPtr(&data[1])) return 1;
        return 39 + @as(u8, @intCast(t.view.bytes.len));
    }
}.start, 42 };

pub const case_502 = .{ struct {
    const Item = struct {
        n: u8,
        fn inc(self: *Item) void {
            self.n += 1;
        }
    };
    const Box = struct { item: Item };
    fn update(b: *const Box) void {
        @constCast(&b.item).inc();
    }
    pub fn start() u8 {
        var box: Box = .{ .item = .{ .n = 41 } };
        update(&box);
        return box.item.n;
    }
}.start, 42 };

pub const case_503 = .{ struct {
    const S = struct {
        x: u8,
        const item: *const @This() = &.{ .x = 38 };
    };
    pub fn start() u8 {
        const value: *const S = .item;
        return value.x;
    }
}.start, 38 };

pub const case_504 = .{ struct {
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
        const box = Box(E){ .item = .first };
        return if (check(box)) 42 else 1;
    }
}.start, 1 };

pub const case_505 = .{ struct {
    pub fn start() usize {
        return @alignOf(comptime_int);
    }
}.start, 1 };

pub const case_506 = .{ struct {
    const Kind = enum(u32) {
        a = 1,
        b = 40,
        _,
        pub const count = 2;
    };
    const Obj = struct { missing: ?Kind, empty: ?Kind = null, set: ?Kind = .b };
    pub fn start() u8 {
        const info = @typeInfo(Obj).@"struct";
        var n: u8 = 0;
        inline for (info.field_types, info.field_attrs) |T, attrs| {
            if (attrs.defaultValue(T)) |v| {
                if (v) |tag| n += @intCast(@backingInt(tag)) else n += 2;
            }
        }
        return n;
    }
}.start, 42 };

pub const case_507 = .{ struct {
    const A = extern struct { x: u8 };
    const B = extern struct { x: u8 };
    fn make(comptime T: type) T {
        return .{ .x = @sizeOf(T) };
    }
    pub fn start() u8 {
        const a: A = make(A);
        const b: B = make(B);
        return @intCast(a.x * 10 + b.x);
    }
}.start, 11 };

pub const case_508 = .{ struct {
    const Header = extern struct { kind: u16, value: u16 };
    const U = extern union { header: Header, bytes: [5]u8 };
    fn fill(h: *Header, n: u16) void {
        h.* = .{ .kind = n, .value = n + 1 };
    }
    fn read(u: *const U) u16 {
        return u.header.value;
    }
    pub fn main() u16 {
        var items: [2]U = undefined;
        fill(&items[0].header, 12);
        fill(&items[1].header, 31);
        return read(&items[0]) * 3 + read(&items[1]);
    }
}.main, 71 };

pub const case_509 = .{ struct {
    const View = struct { bytes: []const u8 };
    fn read(comptime absent: u8, v: ?View) u8 {
        const view = v orelse return absent;
        return view.bytes[1];
    }
    fn forward(v: ?View) u8 {
        return read(5, v);
    }
    fn local(n: u8) u8 {
        const a = [_]u8{ 0, n };
        return forward(.{ .bytes = &a });
    }
    pub fn entry() u8 {
        return local(4);
    }
}.entry, 4 };

pub const case_510 = .{ struct {
    const Node = struct { next: ?*Node = null, value: u8 };
    var last = Node{ .value = 21 };
    var middle = Node{ .value = 7, .next = &last };
    var first = Node{ .value = 2, .next = &middle };
    fn find(node: *Node) ?*Node {
        var cur = node;
        while (true) {
            if (cur.next) |next| {
                if (next.value == 21) return next;
                cur = next;
            } else return null;
        }
    }
    fn end(node: *Node) *Node {
        var cur = node;
        while (cur.next) |next| cur = next;
        return cur;
    }
    pub fn start() u8 {
        return find(&first).?.value + end(&first).value;
    }
}.start, 42 };

pub const case_511 = .{ struct {
    fn read(n: u8) error{Bad}!u32 {
        if (n == 2) return error.Bad;
        return n * 10;
    }
    fn decode(flag: u8) error{Bad}!u32 {
        const value: ?u32 = if (flag > 0) b: {
            const size = flag + 1;
            break :b try read(size);
        } else null;
        return value orelse 2;
    }
    pub fn start() u32 {
        const a = decode(0) catch return 1;
        const b = decode(3) catch return 3;
        _ = decode(1) catch return a + b;
        return 4;
    }
}.start, 42 };

pub const case_512 = .{ struct {
    fn Params(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var types: [params.len]type = undefined;
        inline for (params, 0..) |param, i| types[i] = param.?;
        return @Tuple(&types);
    }
    const P = struct { x: usize };
    const V = struct { y: usize };
    fn task(p: *P, v: ?V) void {
        if (v) |a| {
            p.x += a.y;
        } else p.x *= 2;
    }
    fn invoke(f: anytype, args: Params(@TypeOf(f))) void {
        @call(.auto, f, args);
    }
    fn erased(comptime f: anytype, args: Params(@TypeOf(f))) void {
        const Args = @TypeOf(args);
        const Handler = struct {
            fn enter(ctx: *const anyopaque) void {
                const ptr: *const Args = @ptrCast(@alignCast(ctx));
                @call(.auto, f, ptr.*);
            }
        };
        Handler.enter(&args);
    }
    pub fn start() usize {
        var p: P = .{ .x = 3 };
        const v: ?V = .{ .y = 12 };
        invoke(task, .{ &p, v });
        invoke(task, .{ &p, null });
        erased(task, .{ &p, v });
        erased(task, .{ &p, null });
        return p.x;
    }
}.start, 84 };

pub const case_513 = .{ struct {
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
                .a => |*p| bump(p),
                .b => unreachable,
            }
            sum += 1;
        }
        return sum + u.a;
    }
}.start, 8 };

pub const case_514 = .{ struct {
    const R = extern struct {
        tag: u8,
        data: u8 align(@max(@alignOf(?*anyopaque), 16)),
    };
    pub fn start() usize {
        return @offsetOf(R, "data") + @sizeOf(R);
    }
}.start, 48 };

pub const case_515 = .{ struct {
    const E = enum(u8) { short = 9, x = 3, _ };
    fn lookup(n: u8) ?[:0]const u8 {
        const info = @typeInfo(E).@"enum";
        return inline for (info.field_names, info.field_values) |name, value| {
            if (n == value) break name;
        } else null;
    }
    pub fn start() u8 {
        const name = lookup(1) orelse return 42;
        return name[0] + @as(u8, @intCast(name.len));
    }
}.start, 42 };

pub const case_516 = .{ struct {
    const Transport = struct {
        vtable: *const VTable,
        const ReadError = error{Missing};
        const VTable = struct { read: *const fn (*Transport, u8) ReadError![]const u8 };
        const Stdio = struct {
            transport: Transport,
            fn init() Stdio {
                return .{ .transport = .{ .vtable = &.{ .read = &Stdio.read } } };
            }
            fn read(_: *Transport, n: u8) ReadError![]const u8 {
                if (n == 0) return error.Missing;
                return "*";
            }
        };
    };
    pub fn start() u8 {
        var s = Transport.Stdio.init();
        return (s.transport.vtable.read(&s.transport, 1) catch return 1)[0];
    }
}.start, 42 };

pub const case_518 = .{ struct {
    fn check(comptime U: type, x: anytype) !void {
        if (@TypeOf(@abs(x)) != U) @compileError("wrong magnitude type");
        if (@abs(x) != 1) return error.Wrong;
    }
    fn run(enabled: bool, x: c_longlong) !u8 {
        if (!@import("builtin").cpu.arch.isSpirV()) try check(c_ulong, @as(c_ulong, 1));
        if (enabled) try check(c_ulonglong, x);
        return 3;
    }
    pub fn start() u8 {
        const a = run(false, -2) catch return 1;
        const b = run(true, -1) catch return 2;
        return a + b + (run(true, -2) catch 36);
    }
}.start, 42 };

pub const case_519 = .{ struct {
    fn fill(b: []u8) void {
        b[0] = 7;
        b[1] = 2;
    }
    pub fn start() u16 {
        var x: u16 = undefined;
        const p = &x;
        fill(@ptrCast(&x));
        return p.*;
    }
}.start, 519 };

pub const case_520 = .{ struct {
    const Box = struct {
        const Item = @This();
        n: u8 = 17,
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
}.run, 20 };

pub const case_521 = .{ struct {
    fn pick(comptime take: bool) u8 {
        const value = outer: {
            if (true) inner: {
                if (take) break :outer 13;
                if (!take) break :inner;
                @compileError("after break");
            }
            if (take) @compileError("fallback");
            break :outer 23;
        };
        return value;
    }
    pub fn start() u8 {
        return pick(true) + pick(false);
    }
}.start, 36 };

pub const case_522 = .{ struct {
    const Handle = struct { ptr: ?*anyopaque };
    var storage: [4]u8 = undefined;
    var saved: []const u8 = undefined;
    fn alloc(h: Handle, n: usize) error{Bad}![]u8 {
        if (h.ptr != null) return error.Bad;
        return storage[0..n];
    }
    fn get(h: Handle, n: usize) error{Bad}![]const u8 {
        var buf = [_]u8{ 7, 42, 3 };
        return duplicate(h, u8, buf[0..n]);
    }
    pub fn main() u8 {
        const v = get(.{ .ptr = null }, 2) catch return 0;
        return v[1];
    }
    fn duplicate(h: Handle, comptime T: type, src: []const T) error{Bad}![]const T {
        const dst = try alloc(h, src.len);
        @memcpy(dst, src);
        saved = src[dst.len - 1 ..];
        return dst;
    }
}.main, 42 };

pub const case_523 = .{ struct {
    const Outer = struct {
        const Item = union(enum) { num: u8, miss };
    };
    fn read(n: u8, items: []const Outer.Item) error{Bad}!?[]const Outer.Item {
        if (n == 0) return null;
        if (n == 1) return error.Bad;
        return items;
    }
    fn run(n: u8) u8 {
        const items = [_]Outer.Item{ .miss, .{ .num = 39 } };
        const slice = (read(n, &items) catch return 1) orelse return 2;
        return slice[1].num;
    }
    pub fn start() u8 {
        return run(0) + run(1) + run(2);
    }
}.start, 42 };

pub const case_524 = .{ struct {
    const Row = extern struct { n: u32 };
    const Other = extern struct { n: u32 };
    fn read(addr: usize, tag: u8) u32 {
        var row: ?*Row = null;
        var i: usize = 0;
        while (i < 2) : (i += 1) {
            switch (tag) {
                1 => row = @ptrFromInt(addr),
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

pub const case_525 = .{ struct {
    const Id = enum(u6) { none = 0, all = 63 };
    const Status = packed struct(u8) { tag: u2, id: Id };
    fn read(s: Status) u8 {
        return @bitCast(s);
    }
    fn choose(b: bool) u8 {
        return read(.{ .tag = 2, .id = if (b) .all else .none });
    }
    pub fn start() u8 {
        return choose(true) - choose(false);
    }
}.start, 252 };

pub const case_526 = .{ struct {
    fn leave(_: *u16) void {}
    inline fn bad() u16 {
        var y: u16 = 77;
        leave(&y);
        y = undefined;
        return y;
    }
    pub fn start() u16 {
        const z: @TypeOf(bad()) = 14;
        return z;
    }
}.start, 14 };

pub const case_527 = .{ struct {
    const Scope = struct {
        label: ?Label = null,
        const Label = struct { token: u32, used: bool = false };
    };
    fn init() Scope {
        return .{};
    }
    fn pick(x: ?u32) u8 {
        var scope = init();
        if (x) |token| scope.label = .{ .token = token };
        const l = scope.label orelse return 2;
        return if (l.used) 0 else @intCast(l.token);
    }
    pub fn start() u8 {
        return pick(40) + pick(null);
    }
}.start, 42 };

pub const case_528 = .{ struct {
    const E = enum(i20) { a = -5, b, c = 1 << 17, _ };
    fn check(n: @typeInfo(E).@"enum".tag_type) u8 {
        const e: E = @fromBackingInt(n);
        if (@TypeOf(@backingInt(e)) != i20) return 1;
        if (@backingInt(e) != -524287) return 2;
        return switch (e) {
            .a, .b, .c => 3,
            _ => 42,
        };
    }
    pub fn start() u8 {
        const info = @typeInfo(E).@"enum";
        if (info.mode != .nonexhaustive or info.field_names.len != 3) return 4;
        if (info.field_values[1] != -4 or @backingInt(E.c) != 131072) return 5;
        return check(-524287);
    }
}.start, 42 };

pub const case_529 = .{ struct {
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
    const Mode = enum(u8) { b, a };
}.start, 220 };

pub const case_530 = .{ struct {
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
            const initial = init: {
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

pub const case_531 = .{ struct {
    const Item = struct { ast: struct { token: u32 } };
    fn value(flag: bool, item: Item) u8 {
        const Kind = enum { decl, field };
        const kind: Kind, const token = switch (flag) {
            true => blk: {
                var full = item;
                full.ast.token += 1;
                break :blk .{ .field, full.ast.token };
            },
            false => .{ .decl, @as(u32, 2) },
        };
        return if (kind == .field) @intCast(token) else @intCast(token + 1);
    }
    pub fn start() u8 {
        const item: Item = .{ .ast = .{ .token = 38 } };
        return value(true, item) + value(false, item);
    }
}.start, 42 };

pub const case_532 = .{ struct {
    fn Box(comptime n: u16) type {
        return packed struct(Mask) {
            const Mask = @Int(.unsigned, n);
            bits: Mask,
        };
    }
    fn Alias(comptime n: usize) type {
        return Box(n);
    }
    inline fn same(a: anytype, b: anytype) bool {
        const T = @TypeOf(a, b);
        return equal(T, a, b);
    }
    fn equal(comptime T: type, a: T, b: T) bool {
        return a == b;
    }
    pub fn start() u8 {
        if (!same(Box(0), Alias(0))) return 1;
        if (same(Box(0), Alias(5))) return 2;
        return 42;
    }
}.start, 42 };

pub const case_533 = .{ struct {
    const Action = struct {
        pub const Handler = *align(1) const fn (u8) callconv(.c) void;
        pub const Other = *const fn (u32, ?*anyopaque) callconv(.c) void;
        callback: extern union { one: ?Handler, two: ?Other, bits: usize },
        flags: u32,
    };
    const Codes = struct {
        pub const choice: ?Action.Handler = @ptrFromInt(13);
    };
    fn read(a: Action) usize {
        return a.callback.bits + a.flags;
    }
    pub fn start() u8 {
        const a = read(.{ .callback = .{ .one = Codes.choice }, .flags = 4 });
        const b = read(.{ .callback = .{ .two = null }, .flags = 5 });
        return @intCast(a * 7 + b);
    }
}.start, 124 };

pub const case_534 = .{ struct {
    const VM = struct { rows: []const []const u32, total: u32 = 0 };
    fn item(vm: *VM, data: u32) anyerror!void {
        if (data < 10) {
            vm.total += data;
            return;
        }
        if (data < 20) return row(vm, data - 10);
        return error.Unsupported;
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
}.missing, 41 };

pub const case_535 = .{ struct {
    inline fn check(args: anytype, bytes: []u8, offset: usize) bool {
        const Args = @TypeOf(args);
        const Instance = struct { args: Args, n: u32 };
        const p: *Instance = @ptrCast(@alignCast(&bytes[offset]));
        return @intFromPtr(p) == @intFromPtr(&bytes[offset]);
    }
    fn run(offset: usize, a: u16, b: u64) u8 {
        var bytes: [32]u8 align(8) = undefined;
        if (!check(.{a}, &bytes, 4)) return 1;
        if (!check(.{b}, &bytes, offset)) return 2;
        return 42;
    }
    pub fn start() u8 {
        return run(8, 1, 2);
    }
}.start, 42 };

pub const case_536 = .{ struct {
    const Name = struct { text: []const u8 };
    const Rule = union(enum) {
        none,
        list: List,
        const List = struct { names: []const Name };
    };
    const Item = struct { rule: Rule };
    const Box = struct {
        items: []const Item,
        fn init(items: []const Item) Box {
            return .{ .items = items };
        }
        fn get(b: Box, i: usize) ?Item {
            if (i >= b.items.len) return null;
            return b.items[i];
        }
    };
    const box: Box = .init(&.{ .{ .rule = .none }, .{ .rule = .{ .list = .{ .names = &.{ .{ .text = "a" }, .{ .text = "bye" } } } } } });
    pub fn start() usize {
        const list = comptime box.get(1).?.rule.list;
        return list.names[1].text.len;
    }
}.start, 3 };

pub const case_537 = .{ struct {
    var n: u8 = 2;
    fn bump() void {
        n += 3;
    }
    fn read(early: bool) u8 {
        defer n *= 2;
        if (early) return n;
        defer bump();
        n += 1;
        return n;
    }
    fn write(early: bool) void {
        defer bump();
        if (early) return;
        n += 2;
    }
    fn fail(b: bool) !u8 {
        defer n += 1;
        if (b) return error.Bad;
        return 0;
    }
    pub fn start() u8 {
        const a = read(true);
        const b = read(false);
        write(true);
        write(false);
        return fail(true) catch a + b + n;
    }
}.start, 32 };

pub const case_538 = .{ struct {
    const Self = @This();
    items: [3]Node.Storage,
    marker: u8,
    var state: Self = .{ .items = undefined, .marker = 40 };
    pub fn start() u8 {
        const width = 2;
        return state.marker + width;
    }
    const Other = struct {
        const width = 5;
        comptime {
            @compileError("inactive");
        }
    };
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
}.start, 42 };

pub const case_539 = .{ struct {
    const U = union(enum) { a: u8, b: u8 };
    fn check(n: u8) !u8 {
        if (n == 4) return error.Bad;
        return n;
    }
    fn carry(u: U) !U {
        return u;
    }
    inline fn get(u: U) !U {
        return switch (try carry(u)) {
            .a => |x| blk: {
                break :blk .{ .a = try check(x) };
            },
            .b => |x| .{ .b = x },
        };
    }
    fn run(u: U) u8 {
        const v = get(u) catch return 11;
        return switch (v) {
            .a => |x| x,
            .b => |x| x,
        };
    }
    pub fn start() u8 {
        return run(.{ .a = 4 }) + run(.{ .b = 20 }) + run(.{ .a = 12 });
    }
}.start, 43 };

pub const case_540 = .{ struct {
    fn Reader(comptime T: type) type {
        return struct {
            fn last(data: *const [3]T) T {
                return data[2];
            }
        };
    }
    pub fn start() u8 {
        const data = [3]f32{ 1, 2, 42 };
        return @intFromFloat(Reader(f32).last(&data));
    }
}.start, 42 };

pub const case_541 = .{ struct {
    const Row = struct { text: []const u8 };
    fn Envelope(comptime T: type) type {
        return struct { payload: ?T };
    }
    fn send(comptime T: type, value: T) u8 {
        const msg: Envelope(T) = .{ .payload = value };
        const empty: Envelope(T) = .{ .payload = null };
        if (empty.payload != null) return 1;
        return msg.payload.?.text[1];
    }
    pub fn start() u8 {
        return send(Row, .{ .text = "x*" });
    }
}.start, 42 };

pub const case_542 = .{ struct {
    pub fn start() u8 {
        const S = struct { x: usize, y: u8 };
        comptime {
            var a: [5]S = undefined;
            for (&a, 0..) |*elem, i| {
                elem.* = .{ .x = i, .y = 19 };
            }
            var p: [*]S = @ptrCast(&a);
            p += 2;
            p[1] = .{ .x = 41, .y = 53 };
            a[2].x = 97;
            if (a[0].x != 0 or a[0].y != 19) unreachable;
            if (a[1].x != 1 or a[1].y != 19) unreachable;
            if (a[2].x != 97 or a[2].y != 19) unreachable;
            if (p[0].x != 97) unreachable;
            if (a[3].x != 41 or a[3].y != 53) unreachable;
            if (p[1].x != 41) unreachable;
            if (a[4].x != 4 or a[4].y != 19) unreachable;
            if (p[2].x != 4) unreachable;
            p -= 1;
            p[1] = .{ .x = 42, .y = 54 };
            a[1].x = 98;
            if (a[0].x != 0 or a[0].y != 19) unreachable;
            if (a[1].x != 98 or a[1].y != 19) unreachable;
            if (p[0].x != 98) unreachable;
            if (a[2].x != 42 or a[2].y != 54) unreachable;
            if (p[1].x != 42) unreachable;
            if (a[3].x != 41 or a[3].y != 53) unreachable;
            if (p[2].x != 41) unreachable;
            if (a[4].x != 4 or a[4].y != 19) unreachable;
            if (p[3].x != 4) unreachable;
            p += 2;
            p[1] = .{ .x = 43, .y = 55 };
            a[3].x = 99;
            if (a[0].x != 0 or a[0].y != 19) unreachable;
            if (a[1].x != 98 or a[1].y != 19) unreachable;
            if (a[2].x != 42 or a[2].y != 54) unreachable;
            if (a[3].x != 99 or a[3].y != 53) unreachable;
            if (p[0].x != 99) unreachable;
            if (a[4].x != 43 or a[4].y != 55) unreachable;
            if (p[1].x != 43) unreachable;
            p -= 3;
            p[1] = .{ .x = 44, .y = 56 };
            a[0].x = 100;
            if (a[0].x != 100 or a[0].y != 19) unreachable;
            if (p[0].x != 100) unreachable;
            if (a[1].x != 44 or a[1].y != 56) unreachable;
            if (p[1].x != 44) unreachable;
            if (a[2].x != 42 or a[2].y != 54) unreachable;
            if (p[2].x != 42) unreachable;
            if (a[3].x != 99 or a[3].y != 53) unreachable;
            if (p[3].x != 99) unreachable;
            if (a[4].x != 43 or a[4].y != 55) unreachable;
            if (p[4].x != 43) unreachable;
        }
        return 42;
    }
}.start, 42 };

pub const case_543 = .{ struct {
    const fmt: []const u8 = "x\x07\x00\x03\x0b";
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
}.main, 40 };

pub const case_544 = .{ struct {
    fn Row(comptime n: usize) type {
        return struct {
            const Self = @This();
            cells: [n]u8,
            used: usize,
            pub const blank: Self = .{ .cells = @splat(40), .used = n };
        };
    }
    fn Table(comptime n: usize) type {
        return struct {
            const Line = Row(n);
            row: Line,
        };
    }
    fn Page(comptime n: usize) type {
        return struct {
            const Data = Table(n);
            const Entry = Data.Line;
            fn read() usize {
                const data = Data{ .row = Entry.blank };
                return data.row.cells[0] + data.row.used;
            }
        };
    }
    pub fn start() usize {
        return Page(width).read();
    }
    const width = 3;
}.start, 43 };

pub const case_545 = .{ struct {
    fn Row(comptime T: type) type {
        return struct { value: ?T, id: u8 };
    }
    const R = Row(?u16);
    fn read(r: R) u16 {
        if (r.id != 7) return 3;
        const inner = r.value orelse return 1;
        return inner orelse 2;
    }
    fn wrap(p: ?u16) u16 {
        return read(.{ .id = 7, .value = p });
    }
    pub fn start() u8 {
        if (read(.{ .id = 7, .value = null }) != 1) return 4;
        if (wrap(null) != 2 or wrap(0) != 0 or wrap(0x8123) != 0x8123) return 5;
        return 42;
    }
}.start, 42 };

pub const case_546 = .{ struct {
    const U = union { small: u32, wide: u64 };
    fn pick(i: usize) u32 {
        var items: [2]U = undefined;
        items[i] = U{ .small = 39 };
        const slot = &items[i];
        const p = &slot.small;
        p.* += 3;
        return p.*;
    }
    pub fn start() u32 {
        return pick(1);
    }
}.start, 42 };

pub const case_547 = .{ struct {
    const S = struct { a: u8, b: u8, c: u8, d: u8 };
    fn Backing(comptime max: comptime_int) type {
        return if (max == 3) u2 else u8;
    }
    const Tag = blk: {
        var count: usize = 0;
        for (@typeInfo(S).@"struct".field_types) |T| {
            count += @sizeOf(T);
        }
        const Int = Backing(count - 1);
        var names: [count][]const u8 = undefined;
        var values: [count]Int = undefined;
        var i: usize = 0;
        for (@typeInfo(S).@"struct".field_names) |name| {
            names[i] = name;
            values[i] = count - 1 - i;
            i += 1;
        }
        break :blk @Enum(Int, .exhaustive, &names, &values);
    };
    fn read(comptime tag: Tag) u8 {
        return @backingInt(tag);
    }
    pub fn start() u8 {
        return read(.b);
    }
}.start, 2 };

pub const case_548 = .{ struct {
    const Row = struct { n: *const u8 };
    const E = error{Bad};
    noinline fn get(n: u8, items: []const Row) E!?[]const Row {
        if (n == 0) return null;
        if (n == 1) return error.Bad;
        return items;
    }
    fn choose(n: u8, items: []const Row) E!?Row {
        const response = blk: {
            const a = try get(n, items);
            if (a) |b| {
                if (b.len != 0) break :blk b[0];
            }
            break :blk null;
        };
        return response;
    }
    noinline fn run(n: u8, items: []const Row) u8 {
        const row = (choose(n, items) catch return 1) orelse return 2;
        return row.n.*;
    }
    pub fn start() u8 {
        var n: u8 = 30;
        const items = [_]Row{.{ .n = &n }};
        n += 7;
        return run(0, &items) + run(1, &items) + run(2, &items) + run(2, &.{});
    }
}.start, 42 };

pub const case_549 = .{ struct {
    const Rule = union(enum) { none, offset: u8, literal: u8 };
    fn read(n: u8, count: *u8) error{Bad}!u8 {
        count.* += 1;
        if (n == 0) return error.Bad;
        return n + 1;
    }
    const Entry = struct { rule: Rule };
    fn compute(entry: *const Entry, count: *u8) !u8 {
        const cfa = switch (entry.rule) {
            .none => return error.Bad,
            .offset => |n| cfa: {
                const x = try read(n, count);
                break :cfa try read(x, count);
            },
            .literal => |n| n,
        };
        return cfa + 2;
    }
    fn check(entry: Entry) u8 {
        var count: u8 = 0;
        const n = compute(&entry, &count) catch return count;
        return n + count;
    }
    pub fn run() u8 {
        if (check(.{ .rule = .{ .offset = 4 } }) != 10) return 1;
        if (check(.{ .rule = .{ .offset = 0 } }) != 1) return 2;
        if (check(.{ .rule = .{ .literal = 7 } }) != 9) return 3;
        return 42;
    }
}.run, 42 };

pub const case_550 = .{ struct {
    fn read(comptime text: [:0]const u8) u8 {
        return text[0] + text[text.len];
    }
    pub fn start() u8 {
        const second = "bee";
        const rows = [_]struct { id: usize, name: [:0]const u8 }{
            .{ .id = 1, .name = "A" }, .{ .id = 2, .name = second },
        };
        var sum: u8 = 0;
        inline for (rows) |row| sum += read(row.name);
        return sum;
    }
}.start, 163 };

pub const case_551 = .{ struct {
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
        const value: [12]i16 = undefined;
        return check(&value, "[12]i16@");
    }
}.start, 0 };

pub const case_552 = .{ struct {
    fn mask(x: u8) u8 {
        var pair = @addWithOverflow(x, 15);
        if (pair[1] != 0) pair[0] &= 0xf8;
        pair[1] ^= 1;
        return pair[0] + pair[1];
    }
    pub fn start() u8 {
        return mask(252) + mask(18);
    }
}.start, 42 };

pub const case_553 = .{ struct {
    const Items = struct {
        calls: u8,
        fn next(self: *Items) ?[]const u8 {
            self.calls += 1;
            if (self.calls == 1) return "";
            if (self.calls == 2) return "abc";
            return null;
        }
    };
    fn check(it: *Items) error{ End, NonEmpty }!u8 {
        if ((it.next() orelse return error.End).len != 0) return error.NonEmpty;
        return 39;
    }
    pub fn start() u8 {
        var it = Items{ .calls = 0 };
        const n = check(&it) catch return 1;
        if (it.calls != 1) return 2;
        if (check(&it)) |_| return 3 else |err| if (err != error.NonEmpty) return 4;
        if (it.calls != 2) return 5;
        if (check(&it)) |_| return 6 else |err| if (err != error.End) return 7;
        return n + it.calls;
    }
}.start, 42 };

pub const case_554 = .{ struct {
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
        const out: *View = @ptrCast(@alignCast(q));
        out.bytes = v.bytes;
        return v.bytes[1];
    }
}.start, 42 };

pub const case_555 = .{ struct {
    const Value = union(enum) { none, ptr: *usize };
    const State = struct { n: usize };
    fn get(s: *State) error{Bad}!?Value {
        s.n += 1;
        return .none;
    }
    fn parse() error{Bad}!Value {
        var state = State{ .n = 9 };
        return try get(&state) orelse unreachable;
    }
    pub fn start() usize {
        const value = parse() catch return 0;
        return if (value == .none) 42 else 0;
    }
}.start, 42 };

pub const case_556 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            fn Identity(comptime T: type) type {
                return T;
            }
            const A = struct { b: Identity(?*B) };
            const B = struct { a: ?*A };
        };
        var a: S.A = .{ .b = null };
        var b: S.B = .{ .a = &a };
        a.b = &b;
        return if (a.b == &b and b.a == &a) 42 else 0;
    }
}.start, 42 };

pub const case_557 = .{ struct {
    fn view(p: *const [3:7]u8) [:7]const u8 {
        return p;
    }
    pub fn start() u8 {
        const p: *const [3:7]u8 = &@splat(35);
        const q: *const [3]u8 = p;
        const v = view(p);
        return q[2] + v[v.len];
    }
}.start, 42 };

pub const case_558 = .{ struct {
    fn width(comptime T: type) comptime_int {
        return @bitSizeOf(T);
    }
    fn Methods(comptime Owner: type, comptime Elem: type) type {
        const n = width(Elem) + width(Elem) + width(Elem) + width(Elem) + width(Elem);
        return packed struct(u0) {
            pub fn size() usize {
                return @sizeOf(Owner) + n;
            }
        };
    }
    const P = packed struct { m0: Methods(@This(), u3) = .{}, m1: Methods(@This(), u3) = .{}, m2: Methods(@This(), u3) = .{}, m3: Methods(@This(), u3) = .{}, m4: Methods(@This(), u3) = .{}, m5: Methods(@This(), u3) = .{}, m6: Methods(@This(), u3) = .{}, m7: Methods(@This(), u3) = .{}, m8: Methods(@This(), u3) = .{}, m9: Methods(@This(), u3) = .{}, m10: Methods(@This(), u3) = .{}, m11: Methods(@This(), u3) = .{}, m12: Methods(@This(), u3) = .{}, m13: Methods(@This(), u3) = .{}, m14: Methods(@This(), u3) = .{}, m15: Methods(@This(), u3) = .{}, m16: Methods(@This(), u3) = .{}, m17: Methods(@This(), u3) = .{}, m18: Methods(@This(), u3) = .{}, m19: Methods(@This(), u3) = .{}, m20: Methods(@This(), u3) = .{}, m21: Methods(@This(), u3) = .{}, m22: Methods(@This(), u3) = .{}, m23: Methods(@This(), u3) = .{}, m24: Methods(@This(), u3) = .{}, m25: Methods(@This(), u3) = .{}, m26: Methods(@This(), u3) = .{}, m27: Methods(@This(), u3) = .{}, m28: Methods(@This(), u3) = .{}, m29: Methods(@This(), u3) = .{}, m30: Methods(@This(), u3) = .{}, m31: Methods(@This(), u3) = .{}, m32: Methods(@This(), u3) = .{}, m33: Methods(@This(), u3) = .{}, m34: Methods(@This(), u3) = .{}, m35: Methods(@This(), u3) = .{}, m36: Methods(@This(), u3) = .{}, m37: Methods(@This(), u3) = .{}, m38: Methods(@This(), u3) = .{}, m39: Methods(@This(), u3) = .{}, m40: Methods(@This(), u3) = .{}, m41: Methods(@This(), u3) = .{}, m42: Methods(@This(), u3) = .{}, m43: Methods(@This(), u3) = .{}, m44: Methods(@This(), u3) = .{}, m45: Methods(@This(), u3) = .{}, m46: Methods(@This(), u3) = .{}, m47: Methods(@This(), u3) = .{}, m48: Methods(@This(), u3) = .{}, m49: Methods(@This(), u3) = .{}, m50: Methods(@This(), u3) = .{}, m51: Methods(@This(), u3) = .{}, m52: Methods(@This(), u3) = .{}, m53: Methods(@This(), u3) = .{}, m54: Methods(@This(), u3) = .{}, m55: Methods(@This(), u3) = .{}, m56: Methods(@This(), u3) = .{}, m57: Methods(@This(), u3) = .{}, m58: Methods(@This(), u3) = .{}, m59: Methods(@This(), u3) = .{}, m60: Methods(@This(), u3) = .{}, m61: Methods(@This(), u3) = .{}, m62: Methods(@This(), u3) = .{}, m63: Methods(@This(), u3) = .{}, m64: Methods(@This(), u3) = .{}, m65: Methods(@This(), u3) = .{}, m66: Methods(@This(), u3) = .{}, m67: Methods(@This(), u3) = .{}, m68: Methods(@This(), u3) = .{}, m69: Methods(@This(), u3) = .{}, m70: Methods(@This(), u3) = .{}, m71: Methods(@This(), u3) = .{}, m72: Methods(@This(), u3) = .{}, m73: Methods(@This(), u3) = .{}, m74: Methods(@This(), u3) = .{}, m75: Methods(@This(), u3) = .{}, m76: Methods(@This(), u3) = .{}, m77: Methods(@This(), u3) = .{}, m78: Methods(@This(), u3) = .{}, m79: Methods(@This(), u3) = .{}, m80: Methods(@This(), u3) = .{}, m81: Methods(@This(), u3) = .{}, m82: Methods(@This(), u3) = .{}, m83: Methods(@This(), u3) = .{}, m84: Methods(@This(), u3) = .{}, m85: Methods(@This(), u3) = .{}, m86: Methods(@This(), u3) = .{}, m87: Methods(@This(), u3) = .{}, m88: Methods(@This(), u3) = .{}, m89: Methods(@This(), u3) = .{}, m90: Methods(@This(), u3) = .{}, m91: Methods(@This(), u3) = .{}, m92: Methods(@This(), u3) = .{}, m93: Methods(@This(), u3) = .{}, m94: Methods(@This(), u3) = .{}, m95: Methods(@This(), u3) = .{}, m96: Methods(@This(), u3) = .{}, m97: Methods(@This(), u3) = .{}, m98: Methods(@This(), u3) = .{}, m99: Methods(@This(), u3) = .{}, m100: Methods(@This(), u3) = .{}, m101: Methods(@This(), u3) = .{}, m102: Methods(@This(), u3) = .{}, m103: Methods(@This(), u3) = .{}, m104: Methods(@This(), u3) = .{}, x: u8 };
    const Q = packed struct { m0: Methods(@This(), u3) = .{}, m1: Methods(@This(), u3) = .{}, m2: Methods(@This(), u3) = .{}, m3: Methods(@This(), u3) = .{}, m4: Methods(@This(), u3) = .{}, m5: Methods(@This(), u3) = .{}, m6: Methods(@This(), u3) = .{}, m7: Methods(@This(), u3) = .{}, m8: Methods(@This(), u3) = .{}, m9: Methods(@This(), u3) = .{}, m10: Methods(@This(), u3) = .{}, m11: Methods(@This(), u3) = .{}, m12: Methods(@This(), u3) = .{}, m13: Methods(@This(), u3) = .{}, m14: Methods(@This(), u3) = .{}, m15: Methods(@This(), u3) = .{}, m16: Methods(@This(), u3) = .{}, m17: Methods(@This(), u3) = .{}, m18: Methods(@This(), u3) = .{}, m19: Methods(@This(), u3) = .{}, m20: Methods(@This(), u3) = .{}, m21: Methods(@This(), u3) = .{}, m22: Methods(@This(), u3) = .{}, m23: Methods(@This(), u3) = .{}, m24: Methods(@This(), u3) = .{}, m25: Methods(@This(), u3) = .{}, m26: Methods(@This(), u3) = .{}, m27: Methods(@This(), u3) = .{}, m28: Methods(@This(), u3) = .{}, m29: Methods(@This(), u3) = .{}, m30: Methods(@This(), u3) = .{}, m31: Methods(@This(), u3) = .{}, m32: Methods(@This(), u3) = .{}, m33: Methods(@This(), u3) = .{}, m34: Methods(@This(), u3) = .{}, m35: Methods(@This(), u3) = .{}, m36: Methods(@This(), u3) = .{}, m37: Methods(@This(), u3) = .{}, m38: Methods(@This(), u3) = .{}, m39: Methods(@This(), u3) = .{}, m40: Methods(@This(), u3) = .{}, m41: Methods(@This(), u3) = .{}, m42: Methods(@This(), u3) = .{}, m43: Methods(@This(), u3) = .{}, m44: Methods(@This(), u3) = .{}, m45: Methods(@This(), u3) = .{}, m46: Methods(@This(), u3) = .{}, m47: Methods(@This(), u3) = .{}, m48: Methods(@This(), u3) = .{}, m49: Methods(@This(), u3) = .{}, m50: Methods(@This(), u3) = .{}, m51: Methods(@This(), u3) = .{}, m52: Methods(@This(), u3) = .{}, m53: Methods(@This(), u3) = .{}, m54: Methods(@This(), u3) = .{}, m55: Methods(@This(), u3) = .{}, m56: Methods(@This(), u3) = .{}, m57: Methods(@This(), u3) = .{}, m58: Methods(@This(), u3) = .{}, m59: Methods(@This(), u3) = .{}, m60: Methods(@This(), u3) = .{}, m61: Methods(@This(), u3) = .{}, m62: Methods(@This(), u3) = .{}, m63: Methods(@This(), u3) = .{}, m64: Methods(@This(), u3) = .{}, m65: Methods(@This(), u3) = .{}, m66: Methods(@This(), u3) = .{}, m67: Methods(@This(), u3) = .{}, m68: Methods(@This(), u3) = .{}, m69: Methods(@This(), u3) = .{}, m70: Methods(@This(), u3) = .{}, m71: Methods(@This(), u3) = .{}, m72: Methods(@This(), u3) = .{}, m73: Methods(@This(), u3) = .{}, m74: Methods(@This(), u3) = .{}, m75: Methods(@This(), u3) = .{}, m76: Methods(@This(), u3) = .{}, m77: Methods(@This(), u3) = .{}, m78: Methods(@This(), u3) = .{}, m79: Methods(@This(), u3) = .{}, m80: Methods(@This(), u3) = .{}, m81: Methods(@This(), u3) = .{}, m82: Methods(@This(), u3) = .{}, m83: Methods(@This(), u3) = .{}, m84: Methods(@This(), u3) = .{}, m85: Methods(@This(), u3) = .{}, m86: Methods(@This(), u3) = .{}, m87: Methods(@This(), u3) = .{}, m88: Methods(@This(), u3) = .{}, m89: Methods(@This(), u3) = .{}, m90: Methods(@This(), u3) = .{}, m91: Methods(@This(), u3) = .{}, m92: Methods(@This(), u3) = .{}, m93: Methods(@This(), u3) = .{}, m94: Methods(@This(), u3) = .{}, m95: Methods(@This(), u3) = .{}, m96: Methods(@This(), u3) = .{}, m97: Methods(@This(), u3) = .{}, m98: Methods(@This(), u3) = .{}, m99: Methods(@This(), u3) = .{}, m100: Methods(@This(), u3) = .{}, m101: Methods(@This(), u3) = .{}, m102: Methods(@This(), u3) = .{}, m103: Methods(@This(), u3) = .{}, m104: Methods(@This(), u3) = .{}, x: u16 };
    pub fn start() u8 {
        return @bitSizeOf(P) + @bitSizeOf(Q) + 18;
    }
}.start, 42 };

pub const case_559 = .{ struct {
    const Key = enum(u8) { a = 11, b = 31 };
    fn Context(comptime K: type) type {
        return struct {
            const T = K;
        };
    }
    fn Table(comptime K: type, comptime C: type) type {
        return struct {
            v: u8,
            noinline fn get(self: *const @This(), key: K) u8 {
                const k: C.T = key;
                return self.v + @backingInt(k);
            }
        };
    }
    pub fn start() u8 {
        const x: Table(Key, Context(Key)) = .{ .v = 4 };
        const y: Table(Key, Context(Key)) = .{ .v = 6 };
        return x.get(.a) + y.get(.b);
    }
}.start, 52 };

pub const case_560 = .{ struct {
    const Command = struct {
        const Lang = enum { first, second };
        fn parse(n: u8) u8 {
            var choice: ?Lang = null;
            if (n != 0) choice = .second;
            const v = choice orelse return 2;
            return if (v == .second) 40 else 0;
        }
    };
    pub fn start() u8 {
        return Command.parse(1) + Command.parse(0);
    }
}.start, 42 };

pub const case_561 = .{ struct {
    fn decode(T: anytype, x: u8) T {
        return @fromBackingInt(x);
    }
    fn wrap(T: type, x: u8) T {
        return decode(T, x);
    }
    pub fn start() u8 {
        return @backingInt(wrap(enum(u8) { a, b }, 1));
    }
}.start, 1 };

pub const case_562 = .{ struct {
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
        return scan("ab");
    }
}.start, 2 };

pub const case_563 = .{ struct {
    fn fail(p: *u8) anyerror {
        p.* += 1;
        return error.Bad;
    }
    pub fn start() u8 {
        var n: u8 = 19;
        fail(&n) catch {};
        fail(&n) catch {
            n *= 2;
        };
        return n;
    }
}.start, 42 };

pub const case_564 = .{ struct {
    pub fn start() u8 {
        const U = union {
            x: u8,
            y: u16,
            fn set(self: *@This()) void {
                self.* = @unionInit(@This(), "x", 53);
            }
        };
        var u = U{ .y = 259 };
        u.set();
        return u.x;
    }
}.start, 53 };

pub const case_565 = .{ struct {
    fn inner(n: u8, out: *u8) error{ Failed, Invalid }!u8 {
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

pub const case_566 = .{ struct {
    const Other = struct { x: u8 };
    const S = struct {
        x: u8,
        pub fn get(_: *S) u8 {
            return 42;
        }
    };
    pub fn start() u8 {
        var s = S{ .x = 1 };
        return s.get();
    }
}.start, 42 };

pub const case_567 = .{ struct {
    const Options = struct { enabled: bool, size: u8 };
    fn Make(comptime opts: Options) type {
        return struct {
            const size = opts.size;
            const enabled = opts.enabled;
            fn read() u8 {
                return if (enabled) size else 2;
            }
        };
    }
    pub fn start() u8 {
        return Make(.{ .enabled = true, .size = 5 }).read() * 10 + Make(.{ .enabled = false, .size = 9 }).read();
    }
}.start, 52 };

pub const case_568 = .{ struct {
    noinline fn score(comptime T: type, comptime a: T) u8 {
        const bits: u32 = @bitCast(a[0]);
        return if (bits == 0x80000000) 7 else 3;
    }
    pub fn start() u8 {
        return score(@Vector(1, f32), .{0.0}) + score(@Vector(1, f32), .{0.0});
    }
}.start, 6 };

pub const case_569 = .{ struct {
    var storage: [4]usize = undefined;
    fn reserve(comptime T: type, buf: [*]align(8) u8, n: usize) error{Full}![]align(@alignOf(T)) T {
        if (n > 2) return error.Full;
        const ptr: [*]align(@alignOf(T)) T = @ptrCast(buf);
        return ptr[0..n];
    }
    fn fill(name: [:0]const u8, n: usize) error{Full}![]const [:0]const u8 {
        const rows = try reserve([:0]const u8, @ptrCast(&storage), n);
        rows[0] = "";
        rows[1] = name;
        return rows;
    }
    pub fn start() u8 {
        if (fill("bad", 3)) |_| return 3 else |_| {}
        const rows = fill("x*", 2) catch return 1;
        if (rows[0].len != 0 or rows[1].len != 2) return 2;
        return rows[1][1];
    }
}.start, 42 };

pub const case_570 = .{ struct {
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
    pub fn start() u8 {
        const t = Table(Meta).make(.{
            .{Meta{ .name = "first", .T = u8 }},
            .{Meta{ .name = null, .T = u16 }},
        });
        if (t.get(2) != null or t.get(0).?.name != null) return 1;
        return if (t.get(0).?.T == u16 and t.get(1).?.T == u8 and t.get(1).?.name.?.len == 5) 42 else 0;
    }
}.start, 42 };

pub const case_571 = .{ struct {
    pub fn start() usize {
        comptime var a: []const u16 = &.{ 1, 2 };
        a.len = undefined;
        a.len = 2;
        return a.*.len;
    }
}.start, 2 };

pub const case_572 = .{ struct {
    const Item = union(enum) { empty, value: u8 };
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
        var data = [_]Item{.empty};
        var list = List(Item){ .items = &data };
        list.set(.{ .value = 42 });
        return data[0].value;
    }
}.start, 42 };

pub const case_573 = .{ struct {
    pub fn probe() u8 {
        const P = packed struct { a: u4, b: u4 };
        const p: P = .{ .a = 2, .b = 11 };
        var f: @TypeOf(&p.b) = undefined;
        f = &p.b;
        var r: *const P = undefined;
        r = @fieldParentPtr("b", f);
        return @intFromBool(r == &p);
    }
}.probe, 1 };

pub const case_574 = .{ struct {
    pub fn main() u8 {
        const v: @Vector(4, u8) = @splat(1);
        return @intFromBool(@reduce(.Or, v == v));
    }
}.main, 1 };

pub const case_575 = .{ struct {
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
        r.saved = incoming;
    }
}.start, 42 };

pub const case_576 = .{ struct {
    const Child = struct { n: u8 };
    const Parent = struct { before: u8, item: ?Child, after: u8 };
    var calls: u8 = 0;
    fn tick() u8 {
        calls += 1;
        return calls;
    }
    fn decide(skip: bool) bool {
        if (tick() != 2) unreachable;
        return skip;
    }
    fn make(skip: bool) Parent {
        return .{ .before = tick(), .item = if (decide(skip)) null else .{ .n = tick() }, .after = tick() };
    }
    pub fn start() u8 {
        const p = make(true);
        const middle: u8 = if (p.item) |v| v.n else 0;
        return p.before * 100 + middle * 10 + p.after;
    }
}.start, 103 };

pub const case_577 = .{ struct {
    const Out = struct { data: []u8, control: []u8 };
    pub fn start() u8 {
        var a = [_]u8{ 6, 7, 8, 9 };
        var b = [_]u8{ 10, 11, 12, 13, 14 };
        var out = Out{ .data = &a, .control = &b };
        replace(&out, &a, false);
        if (out.data.len != 3 or out.data[0] != 7 or out.control.len != 5 or out.control[4] != 14) return 0;
        replace(&out, &a, true);
        if (out.control.len != 2) return 0;
        return out.control[1];
    }
    fn replace(out: *Out, bytes: []u8, use: bool) void {
        var tmp = [_]u8{ 3, 4 };
        const pair = Out{ .data = &tmp, .control = out.control };
        out.* = .{ .data = bytes[1..], .control = if (use) pair.control[0..2] else out.control };
    }
}.start, 11 };

pub const case_578 = .{ struct {
    const moved = 1;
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

pub const case_579 = .{ struct {
    const Token = struct {
        pub const Tag = enum(u16) { a, b };
    };
    pub const Entry = struct {
        extra: union { none: void, expected: Token.Tag, offset: u8 } = .{ .none = {} },
        token: u32,
    };
    pub fn start() usize {
        return @sizeOf(Entry);
    }
}.start, 8 };

pub const case_580 = .{ struct {
    fn pick(i: u8) ?[]const u8 {
        if (i == 1) return null;
        return "x";
    }
    fn score(bytes: []const u8) u8 {
        return @intCast(bytes.len);
    }
    pub fn start() u8 {
        var i: u8 = 0;
        var n: u8 = 0;
        while (i < 3) : (i += 1) {
            const v = score(pick(i) orelse continue);
            n += v;
        }
        return n;
    }
}.start, 2 };

pub const case_581 = .{ struct {
    const Node = struct { next: ?*Node = null, value: u8 };
    var a = Node{ .value = 5 };
    var b = Node{ .value = 17 };
    fn link(head: *Node, tail: ?*Node) void {
        const first: *Node, const next: ?*Node = pair: {
            break :pair .{ head, tail };
        };
        first.next = next;
    }
    pub fn start() u8 {
        var tmp = Node{ .value = 3 };
        link(&a, &tmp);
        return a.next.?.value;
    }
}.start, 3 };

pub const case_582 = .{ struct {
    pub fn start() u8 {
        const Trio = packed struct { a: u8, b: u8, c: u8 };
        const Pair = packed struct { x: Trio, y: Trio };
        const Word = packed struct(u64) { pad: u16, pair: Pair };
        const Large = packed struct { x: Pair, y: Trio, z: u8 };
        if (@bitSizeOf(Pair) != 48 or @sizeOf(Pair) != @sizeOf(u48)) return 1;
        if (@bitSizeOf(Large) != 80 or @sizeOf(Large) != @sizeOf(u80)) return 2;
        if (@offsetOf(Large, "z") != 9 or @bitOffsetOf(Large, "z") != 72) return 3;
        const pair = @as(Word, @fromBackingInt(0x123456789abcdef0)).pair;
        if (pair.x.a != 0xbc or pair.y.c != 0x12) return 4;
        return pair.y.a;
    }
}.start, 86 };

pub const case_583 = .{ struct {
    const Data = struct {
        pub const Item = struct { num: u8 };
    };
    fn Parser(comptime T: type) type {
        return struct {
            pub fn read(v: T, add: anytype) u8 {
                return switch (v) {
                    .n => |n| n.num + add,
                    .no => 0,
                };
            }
        };
    }
    const R = union(enum) {
        n: Data.Item,
        no,
        pub const read = Parser(@This()).read;
    };
    fn get(v: R) u8 {
        return v.read(@as(u8, 2));
    }
    pub fn start() u8 {
        return get(.{ .n = .{ .num = 40 } });
    }
}.start, 42 };

pub const case_584 = .{ struct {
    fn read(comptime xs: []const union(enum) { n: u64, bytes: []const u8 }) u64 {
        return xs[0].n + 2 * xs[1].n;
    }
    pub fn start() u64 {
        const S = struct { n: u128 = (17 << 64) | 8 };
        const s: S = .{};
        return read(&.{ .{ .n = @truncate(s.n) }, .{ .n = @intCast(s.n >> 64) } });
    }
}.start, 42 };

pub const case_585 = .{ struct {
    const Item = struct { n: u8 };
    fn edit(items: []const Item) void {
        const mutable: []Item = @constCast(items);
        mutable[1].n += 2;
    }
    pub fn start() u8 {
        var a = [_]Item{ .{ .n = 9 }, .{ .n = 41 } };
        edit(&a);
        return a[1].n;
    }
}.start, 43 };

pub const case_586 = .{ struct {
    inline fn scan(name: []const u8) u8 {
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

pub const case_587 = .{ struct {
    pub fn start() usize {
        const U = union {};
        return @sizeOf(*U);
    }
}.start, 8 };

pub const case_588 = .{ struct {
    pub fn start() usize {
        const U = packed union {};
        return @sizeOf(*U);
    }
}.start, 8 };

pub const case_589 = .{ struct {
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
        const T = Sized("xyz");
        return n + @sizeOf(T);
    }
}.start, 44 };

pub const case_590 = .{ struct {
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
}.armSaved, 207 };

pub const case_591 = .{ struct {
    fn probe(x: i5) u8 {
        const V = @Vector(4, i5);
        const a: V = .{ 0, x, 4, -1 };
        const b: V = .{ -1, 3, 6, 8 };
        const l: @Vector(4, u3) = @clz(a);
        const r = @ctz(a);
        const p = @popCount(a);
        const nested = @clz(p);
        if (l[0] != 5 or l[1] != 0 or l[2] != 2) return 1;
        if (r[0] != 5 or r[1] != 4 or r[2] != 2) return 2;
        if (p[1] != 1 or p[3] != 5 or nested[1] != 2) return 3;
        const inv = ~a;
        const both = a & b;
        const either = a | b;
        const diff = a ^ b;
        if (inv[1] != 15 or inv[2] != -5 or both[2] != 4) return 4;
        if (either[1] != -13 or diff[2] != 2 or diff[3] != -9) return 5;
        return 0;
    }
    pub fn main() u8 {
        return probe(-16);
    }
}.main, 0 };

pub const case_592 = .{ struct {
    fn f(x: i21) i64 {
        return x *| -1;
    }
    pub fn start() i64 {
        return f(-1048576);
    }
}.start, 1048575 };

pub const case_593 = .{ struct {
    const enabled = false;
    const State = struct { guard: if (enabled) u32 else void = if (enabled) 99 else {}, code: u8 = 43 };
    pub fn main() u8 {
        const state: State = .{};
        return state.code;
    }
}.main, 43 };

pub const case_594 = .{ struct {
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
}.loopFails, 312 };

pub const case_595 = .{ struct {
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
        const opt = get(1) catch return 11;
        if (opt == null) return 17;
        if (opt.? != 0) return 6;
        return p.?.*;
    }
}.start, 17 };

pub const case_596 = .{ struct {
    const Entry = extern struct { tag: u8 };
    const Iter = struct { current: ?*Entry };
    var item: Entry = .{ .tag = 35 };
    fn init(n: usize, ptr: ?*Entry) Iter {
        const found = search: {
            var i: usize = 0;
            while (i < n) : (i += 1) {
                if (i == 1) break :search ptr;
            }
            return .{ .current = null };
        };
        return .{ .current = found };
    }
    fn read(n: usize) u8 {
        const iter = init(n, &item);
        const entry = iter.current orelse return 7;
        return entry.tag;
    }
    pub fn start() u8 {
        return read(1) + read(2);
    }
}.start, 42 };

pub const case_597 = .{ struct {
    const Item = struct { n: u8, m: u8 };
    const Row = struct { item: Item };
    fn set(dst: []Dest, row: Row) void {
        inline for (@typeInfo(Row).@"struct".field_names) |name| {
            dst[1] = @field(row, name);
        }
    }
    pub fn start() u8 {
        var items = [2]Dest{ .{ .n = 1, .m = 3 }, .{ .n = 5, .m = 7 } };
        set(&items, .{ .item = .{ .n = 4, .m = 2 } });
        return items[0].n + items[1].n * 10 + items[1].m;
    }
    const Dest = Item;
}.start, 43 };

pub const case_598 = .{ struct {
    const Lock = extern struct { state: u32 };
    const Outer = struct {
        x: Box(u16),
        fn Box(comptime T: type) type {
            return struct { lock: Lock, v: ?T };
        }
    };
    pub fn start() u8 {
        return @sizeOf(Outer) + 34;
    }
}.start, 42 };

pub const case_599 = .{ struct {
    const Data = struct {
        const Item = union(enum) { skip, use: []const u8 };
    };
    fn Box(comptime T: type) type {
        return struct {
            value: usize,
            const Context = struct { slots: []T };
            fn size(n: anytype, slots: []T) usize {
                const ctx = Context{ .slots = slots };
                return ctx.slots.len + n;
            }
            pub inline fn init() @This() {
                comptime {
                    var slots: [2]T = undefined;
                    return .{ .value = size(@as(usize, 40), &slots) };
                }
            }
        };
    }
    const box: Box(Data.Item) = .init();
    pub fn start() u8 {
        const x = box;
        return @intCast(x.value);
    }
}.start, 42 };

pub const case_5720 = .{
    struct {
        // Each `continue` knows its next case, or picks it from a byte.
        const State = enum { start, number, word, end, bad };
        fn count(text: [:0]const u8) u32 {
            var i: usize = 0;
            var n: u32 = 0;
            state: switch (State.start) {
                .start => switch (text[i]) {
                    0 => continue :state .end,
                    '0'...'9' => continue :state .number,
                    'a'...'z' => continue :state .word,
                    else => continue :state .bad,
                },
                .number => {
                    i += 1;
                    if (text[i] >= '0' and text[i] <= '9') continue :state .number;
                    n += 1;
                    continue :state .start;
                },
                .word => {
                    i += 1;
                    if (text[i] >= 'a' and text[i] <= 'z') continue :state .word;
                    n += 100;
                    continue :state .start;
                },
                .end => {},
                .bad => return 7,
            }
            return n;
        }
        pub fn start() u32 {
            return count("12ab3c") + 1000 * count("1 a");
        }
    }.start,
    7202,
};

pub const case_5721 = .{ struct {
    fn run(code: []const u8) u32 {
        var pc: usize = 0;
        var acc: u32 = 1;
        return vm: switch (code[0]) {
            0 => {
                pc += 1;
                acc += 1;
                continue :vm code[pc];
            },
            1 => {
                pc += 1;
                acc *%= 3;
                continue :vm code[pc];
            },
            2...9 => |x| {
                pc += 1;
                acc +%= x;
                continue :vm code[pc];
            },
            200 => acc,
            else => |x| if (x == 77) continue :vm 5 else x,
        };
    }
    pub fn start() u32 {
        return run(&.{ 0, 1, 7, 2, 0, 200 }) + 100 * run(&.{ 1, 1, 77, 200 }) + 10_000 * run(&.{ 1, 31 });
    }
}.start, 311416 };

pub const case_5722 = .{ struct {
    fn halve(x: i8) i32 {
        var n: i32 = 0;
        return s: switch (x) {
            -128...-2 => |v| {
                n += v;
                continue :s @divTrunc(v, 2);
            },
            -1, 0, 1 => n,
            else => |v| {
                n += 1;
                continue :s -v;
            },
        };
    }
    const Item = union(enum) { a: u32, b: u8, c };
    fn follow(x: Item) i32 {
        var n: u32 = 0;
        return s: switch (x) {
            .a => |v| {
                n += v;
                if (v > 100) continue :s .c;
                continue :s .{ .b = @intCast(v + 1) };
            },
            .b => |v| {
                n += v;
                continue :s .{ .a = @as(u32, v) * 3 };
            },
            .c => @intCast(n),
        };
    }
    pub fn start() i32 {
        return halve(-128) * 1000 + halve(5) * 10 + follow(.{ .a = 1 });
    }
}.start, -253667 };
