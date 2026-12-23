pub const case_3000 = .{ struct {
    noinline fn check(x: u8) !void {
        if (x == 0) return error.First;
        return error.Second;
    }
    pub fn start() u8 {
        if (check(0) != error.First) return 1;
        if (check(1) == error.First) return 2;
        const saved = check(1);
        saved catch |err| return switch (err) {
            error.First => 3,
            error.Second => 42,
        };
        return 4;
    }
}.start, 42 };

pub const case_3001 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            const Entry = struct {
                value: T,
                fn from(addr: *Entry) *Entry {
                    return addr;
                }
            };
            fn run(_: @This()) usize {
                var e: Entry = .{ .value = 42 };
                const got: *Entry = .from(&e);
                return got.value;
            }
        };
    }
    pub fn start() usize {
        const t: Table(usize) = .{};
        return t.run();
    }
}.start, 42 };

pub const case_3002 = .{ struct {
    const U = union { x: u32 };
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
        if (@TypeOf(cp) != *u32) return 2;
        if (@intFromPtr(cp) % 64 != 0) return 3;
        return ap.* + bp.* + cp.*;
    }
}.probe, 42 };

pub const case_3003 = .{ struct {
    const Inner = union(enum) { n: u8, skip };
    const Outer = union(enum) { one: Inner, skip };
    fn update(i: *Inner) void {
        i.n += 2;
    }
    fn apply(o: *Outer) void {
        switch (o.*) {
            .one => |*i| update(i),
            .skip => {},
        }
    }
    pub fn start() u8 {
        var o = Outer{ .one = .{ .n = 40 } };
        apply(&o);
        return o.one.n;
    }
}.start, 42 };

pub const case_3004 = .{ struct {
    const pad = 42;
    pub fn start() u8 {
        const x = 5;
        const U = union(enum) {
            a: u8,
            fn get() u8 {
                return x;
            }
        };
        const v = U{ .a = 7 };
        _ = v;
        return U.get();
    }
}.start, 5 };

pub const case_3005 = .{ struct {
    const U = union(enum) { none, number: usize, named: []const u8 };
    fn read(n: usize) !U {
        if (n == 0) return error.Z;
        if (n == 1) return error.A;
        return .{ .number = n };
    }
    fn check(result: anytype) u8 {
        if (result) |v| return @intCast(v.number) else |e| return if (e == error.Z) 5 else 12;
    }
    fn probe(n: usize) u8 {
        const result = read(n);
        return check(result);
    }
    pub fn start() u8 {
        return 2 * probe(0) + probe(1) + probe(20);
    }
}.start, 42 };

pub const case_3006 = .{ struct {
    fn apply(ctx: anytype, key: u32) u32 {
        return ctx.hash(key);
    }
    fn forward(ctx: anytype, key: u32) u32 {
        return apply(ctx, key);
    }
    pub fn start() u32 {
        const A = struct {
            fn hash(_: @This(), key: u32) u32 {
                return key + 13;
            }
        };
        const B = struct {
            fn hash(_: @This(), key: u32) u32 {
                return key * 3;
            }
        };
        return forward(A{}, 8) + forward(B{}, 7);
    }
}.start, 42 };

pub const case_3007 = .{ struct {
    fn next(from: usize) ?usize {
        return switch (from) {
            0 => 2,
            3 => 1,
            else => null,
        };
    }
    fn count(len: usize) isize {
        var j: isize = -1;
        var sum: isize = 0;
        while (j < len and b: {
            j = @as(isize, @intCast(next(@intCast(j + 1)) orelse break :b false)) + j + 1;
            break :b true;
        }) {
            sum += j + 1;
        }
        return sum;
    }
    pub fn start() u8 {
        if (count(0) != 3) return 1;
        return @intCast(count(5) * 5 + 2);
    }
}.start, 42 };

pub const case_3008 = .{
    struct {
        fn sq(comptime k: u16) u16 {
            return k * k;
        }
        const list = [_]u16{ 4, 1, 3 };
        fn total() u16 {
            var n: u16 = 0;
            for (list) |k| n += sq(k); // 26
            for (list) |@"for"| n += sq(@"for" - 1); // 13
            return n;
        }
        const got = total();
        pub fn start() u8 {
            return @intCast(got + 3);
        }
    }.start,
    42,
};

pub const case_3009 = .{ struct {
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
        return @as(usize, Units(10).label()) + @sizeOf(Shelf(80, 8));
    }
}.start, 36 };

pub const case_3010 = .{ struct {
    pub fn start() u8 {
        const State = struct {
            var held: bool = false;
        };
        const before = @cmpxchgWeak(bool, &State.held, true, false, .seq_cst, .seq_cst) orelse return 1;
        if (before or State.held) return 2;
        if (@cmpxchgStrong(bool, &State.held, false, true, .seq_cst, .seq_cst) != null) return 3;
        const after = @cmpxchgWeak(bool, &State.held, false, false, .seq_cst, .seq_cst) orelse return 4;
        if (!after or !State.held) return 5;
        return 42;
    }
}.start, 42 };

pub const case_3011 = .{ struct {
    const Flags = struct { first: u8 = 3, enabled: bool = true };
    const Row = struct { n: u32, flags: Flags = .{} };
    fn make(comptime n: u32) Row {
        return Row{ .n = n };
    }
    const Table = struct {
        const rows = .{ .x = make(0) };
    };
    fn add(comptime yes: bool, n: u8) u8 {
        return if (yes) n + 2 else n;
    }
    fn read(comptime T: type, comptime name: []const u8, n: u8) u8 {
        const row: Row = @field(T.rows, name);
        return add(row.flags.enabled, n);
    }
    pub fn start() u8 {
        return read(Table, "x", 40);
    }
}.start, 42 };

pub const case_3012 = .{ struct {
    const builtin = @import("builtin");
    fn allowed(allow_unsafe: bool) bool {
        return allow_unsafe and !builtin.omit_frame_pointer;
    }
    pub fn answer() u8 {
        if (allowed(false)) return 1;
        return if (allowed(true)) 42 else 2;
    }
}.answer, 42 };

pub const case_3013 = .{ struct {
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

pub const case_3014 = .{ struct {
    const Chunk = struct {
        name: *const [4:0]u8,
        id: u8,
        fn init(name: *const [4:0]u8) Chunk {
            return .{ .name = name, .id = name[2] };
        }
    };
    const Types = struct {
        const first = Chunk.init("IHDR");
    };
    fn read(c: Chunk) u8 {
        return c.name[3] + c.name[4];
    }
    pub fn start() u8 {
        return switch (@as(u8, 68)) {
            Types.first.id => Types.first.id + read(Types.first),
            else => 0,
        };
    }
}.start, 150 };

pub const case_3015 = .{ struct {
    pub fn start() u8 {
        var values = [_]f32{ -1.5, 2.25 };
        var signs: [2]bool = undefined;
        for (&values, &signs) |*value, *positive| {
            positive.* = value.* > 0;
            value.* = value.* * 2;
        }
        if (signs[0] or !signs[1]) return 1;
        return if (values[0] == -3 and values[1] == 4.5) 42 else 2;
    }
}.start, 42 };

pub const case_3016 = .{ struct {
    const Input = struct { n: u8, bytes: []const u8 };
    const Item = struct { value: u8, text: []const u8 };
    const Out = struct { item: ?Item, after: u8 };
    var calls: u8 = 0;
    fn get(have: bool) ?Input {
        calls += 1;
        if (have) return .{ .n = 38, .bytes = "xy" };
        return null;
    }
    fn make(have: bool) Out {
        return .{ .item = if (get(have)) |v| .{ .value = v.n, .text = v.bytes } else null, .after = calls };
    }
    pub fn start() u8 {
        const a = make(false);
        if (a.item != null or a.after != 1) return 1;
        const b = make(true);
        if (b.after != 2 or b.item.?.text[1] != 'y') return 2;
        return b.item.?.value + b.after + @as(u8, @intCast(b.item.?.text.len));
    }
}.start, 42 };

pub const case_3017 = .{ struct {
    const View = struct { path: ?[]const u8 };
    fn empty() View {
        return .{ .path = &.{} };
    }
    pub fn start() usize {
        const v = empty();
        const path = v.path orelse return 9;
        return path.len;
    }
}.start, 0 };

pub const case_3018 = .{ struct {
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
        return xs[1..];
    }
}.start, 725 };

pub const case_3019 = .{ struct {
    const Mode = enum(u8) { a, b, c };
    fn step(n: *u32, bad: bool) !void {
        n.* += 1;
        if (bad) return error.Stop;
    }
    inline fn run(mode: Mode, bad: bool, n: *u32) !u32 {
        var x: u32 = 1;
        switch (mode) {
            .a, .b => {},
            .c => {
                try step(n, bad);
                x += 3;
            },
        }
        n.* += 10;
        return x;
    }
    fn answer(k: u8) u32 {
        var n: u32 = 0;
        const a = run(.a, true, &n) catch return 1;
        const b = run(@fromBackingInt(k), false, &n) catch return 2;
        const c = run(@fromBackingInt(k), true, &n) catch 5;
        return a * 1000 + b * 100 + c * 10 + n;
    }
    pub fn start() u32 {
        return answer(2) - answer(0);
    }
}.start, 332 };

pub const case_3020 = .{ struct {
    const Pair = @Tuple(&.{ u8, u16 });
    fn diff(x: Pair) u16 {
        return x[1] - x[0];
    }
    fn forward(x: struct { u8, u16 }) u16 {
        return diff(x);
    }
    fn number() u8 {
        return 31;
    }
    pub fn main() u16 {
        const T = @Tuple(&.{ u8, u16 });
        const S = struct {
            fn read(x: T) u16 {
                return forward(x);
            }
        };
        const src = .{ 7, number() };
        return S.read(src) + S.read(.{ 3, 300 });
    }
}.main, 321 };

pub const case_3021 = .{ struct {
    const A = enum(u8) { zero, answer = 42 };
    const B = enum(u8) { answer = 42 };
    pub fn start() u8 {
        var x: ?A = undefined;
        x = .zero;
        if (x.? != A.zero) return 1;
        x = null;
        if (x != null) return 2;
        x = .answer;
        return @backingInt(x.?);
    }
}.start, 42 };

pub const case_3022 = .{ struct {
    const Box = struct {
        items: []const Item,
        const Item = struct { n: u8 };
        const View = struct { items: []const Item };
        fn view(self: *const Box) View {
            return .{ .items = self.items };
        }
    };
    fn sum(args: anytype) u8 {
        var result: u8 = 0;
        for (args[0].items) |item| result += item.n;
        return result;
    }
    pub fn start() u8 {
        const items = [_]Box.Item{ .{ .n = 13 }, .{ .n = 29 } };
        const box: Box = .{ .items = &items };
        return sum(.{box.view()});
    }
}.start, 42 };

pub const case_3023 = .{ struct {
    fn f(x: u8) u8 {
        return if (@inComptime()) x else 0;
    }
    fn next() u8 {
        return 1;
    }
    pub fn start() u8 {
        const args = .{@as(u8, 40)};
        const a = @call(.compile_time, f, args);
        const b = comptime @call(.always_tail, f, .{2});
        return a + b;
    }
}.start, 42 };

pub const case_3024 = .{ struct {
    const AF = struct {
        const Family = u16;
    };
    const Net = struct {
        const Child = extern struct { family: AF.Family, port: u16 };
        const Other = extern struct { family: AF.Family, port: u16 };
    };
    const U = extern union { addr: Net.Child, word: u32 };
    fn run(u: *const U) u16 {
        return read(&u.addr);
    }
    pub fn main() u16 {
        var u: U = undefined;
        u = U{ .addr = .{ .family = 7, .port = 43 } };
        return run(&u);
    }
    fn read(p: *const Net.Child) u16 {
        const u: *const U = @alignCast(@fieldParentPtr("addr", p));
        return if (@intFromPtr(u) == @intFromPtr(p)) p.port else 0;
    }
}.main, 43 };

pub const case_3025 = .{ struct {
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
        return field(u17, &bytes, 2, true);
    }
}.start, 26836 };

pub const case_3026 = .{ struct {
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
        return run(0);
    }
}.main, 0 };

pub const case_3027 = .{ struct {
    fn inc(x: u8) u8 {
        return x + 3;
    }
    fn dec(x: u8) u8 {
        return x - 2;
    }
    pub fn start() u8 {
        const table = [_]fn (u8) u8{ inc, dec };
        const f = table[1];
        return f(9);
    }
}.start, 7 };

pub const case_3028 = .{ struct {
    const Handle = struct { ctx: *anyopaque };
    const Writer = struct {
        n: u8,
        inline fn send(w: *Writer, h: Handle, data: []const u8) void {
            put(w, h, data);
        }
    };
    var saved: usize = 0;
    pub fn start() u8 {
        var w = Writer{ .n = 0 };
        var sink = Writer{ .n = 7 };
        var data = [_]u8{35};
        w.send(.{ .ctx = &sink }, &data);
        return w.n;
    }
    fn put(w: *Writer, h: Handle, data: []const u8) void {
        const src: *Writer = @ptrCast(@alignCast(h.ctx));
        w.n = src.n + data[0];
    }
}.start, 42 };

pub const case_3029 = .{ struct {
    fn select(comptime T: type, rows: []T, n: usize) error{Short}![]T {
        if (n > rows.len) return error.Short;
        return rows[0..n];
    }
    pub fn start() u8 {
        var rows = [2][3]u8{ .{ 1, 2, 3 }, .{ 4, 5, 6 } };
        const part: [][3]u8 = select([3]u8, &rows, 2) catch return 1;
        part[1][2] = 42;
        return rows[1][2];
    }
}.start, 42 };

pub const case_3030 = .{ struct {
    fn add(p: *c_int) void {
        p.* += 5;
    }
    fn read(n: i32) i32 {
        const Tag = enum(i8) { a = 27, b = -3, c = 11 };
        const T = @Int(.signed, 32);
        const U = union(Tag) { a: c_int, b: T, c: T };
        var u = U{ .b = n };
        const old = u;
        const ptr = switch (u) {
            .c => unreachable,
            .a, .b => |*p| p,
        };
        add(ptr);
        switch (u) {
            .b => |*p| {
                p.* += 1;
            },
            else => return 1,
        }
        if (@backingInt(u) != -3 or old.b != n or ptr.* != n + 6) return 2;
        return switch (u) {
            .a, .b => |v| v,
            .c => unreachable,
        };
    }
    pub fn start() i32 {
        return read(36);
    }
}.start, 42 };

pub const case_3031 = .{ struct {
    const R = struct { rows: []const []const u8 };
    const Index = enum(u32) { root, _ };
    fn set(out: anytype) void {
        if (@TypeOf(out.*) == Index) unreachable;
        out.* = &.{ "A", "B" };
    }
    pub fn start() u8 {
        var r: R = undefined;
        set(&@field(r, "rows"));
        return r.rows[1][0];
    }
}.start, 66 };

pub const case_3032 = .{ struct {
    const P = packed struct { x: f16 };
    fn add(x: f16) u16 {
        var p: P = .{ .x = x };
        p.x = p.x + 1.25;
        return @bitCast(p);
    }
    pub fn start() u64 {
        return add(-3.5);
    }
}.start, 49280 };

pub const case_3033 = .{ struct {
    const Action = struct {
        pub const Handler = *align(1) const fn (u8) callconv(.c) void;
        pub const Other = *const fn (u32, ?*anyopaque) callconv(.c) void;
        callback: extern union { one: ?Handler, two: ?Other, bits: usize },
        flags: u32,
    };
    const Codes = struct {
        pub const choice: ?Action.Handler = @ptrFromInt(1);
    };
    fn read(a: Action) usize {
        return a.callback.bits + a.flags;
    }
    pub fn start() u8 {
        const a = read(.{ .callback = .{ .one = Codes.choice }, .flags = 4 });
        const b = read(.{ .callback = .{ .two = null }, .flags = 5 });
        return @intCast(a * 7 + b);
    }
}.start, 40 };

pub const case_3034 = .{ struct {
    fn pass(xs: []const u32) []const u32 {
        return xs;
    }
    fn bytes(xs: []const u32) []align(4) u8 {
        return @ptrCast(@constCast(pass(xs)));
    }
    fn last(b: []u8) u8 {
        return b[b.len - 1];
    }
    pub fn main() u8 {
        var words = [_]u32{ 1, 2, 3 };
        const b: []u8 = @ptrCast(@constCast(pass(&words)));
        const c = bytes(&words);
        const p: [*]align(4) u8 = @ptrCast(@constCast(pass(&words)));
        if (b.len != 12 or c.len != 12) return 1;
        p[11] = 42;
        if (words[2] != 0x2a000003 or c[11] != 42 or b[11] != 42) return 2;
        return last(@ptrCast(@constCast(pass(&words))));
    }
}.main, 42 };

pub const case_3035 = .{ struct {
    const Mode = enum { other };
    fn List(comptime T: type) type {
        return Inner(T, null);
    }
    fn Inner(comptime T: type, comptime mode: ?Mode) type {
        if (mode) |_| @compileError("bad");
        return struct {
            const Self = @This();
            n: T,
            fn init(n: T) Self {
                return .{ .n = n };
            }
        };
    }
    const A = List(u8);
    pub fn start() u8 {
        const a = A.init(37);
        return a.n;
    }
}.start, 37 };

pub const case_3036 = .{ struct {
    const Value = extern union { n: u32, word: usize };
    const Val = union(enum) { empty, n: u32 };
    const Table = struct { refs: []Value, val: Val, max: ?u64 = null };
    const Runtime = struct { tables: []Table };
    fn read(t: Table) u8 {
        return @intCast(t.refs.len + 40);
    }
    fn get(rt: *Runtime, i: usize) u8 {
        return read(rt.tables[i]);
    }
    pub fn start() u8 {
        var refs: [2]Value = undefined;
        var arr = [_]Table{.{ .refs = &refs, .val = .empty }};
        var rt: Runtime = .{ .tables = &arr };
        return get(&rt, 0);
    }
}.start, 42 };

pub const case_3037 = .{ struct {
    const T = extern union {
        x: [2]u32,
    };
    pub fn start() usize {
        return @sizeOf(T);
    }
}.start, 8 };

pub const case_3038 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const View = struct { bytes: []const u8 };
            fn get() View {
                return .{ .bytes = "abc" };
            }
        };
        _ = S.get();
        return 9;
    }
}.start, 9 };

pub const case_3039 = .{ struct {
    const P = packed struct { x: u8 };
    const C = struct {
        const Op = struct {
            arg: Arg,
            const Arg = union(enum) { a: P, b: u8 };
        };
        fn read(comptime n: usize, rows: [n]Op) u8 {
            return switch (rows[0].arg) {
                .a => 0,
                .b => |v| v,
            };
        }
    };
    pub fn start() u8 {
        return C.read(1, .{.{ .arg = .{ .b = 42 } }});
    }
}.start, 42 };

pub const case_3040 = .{ struct {
    fn Page(comptime width: usize) type {
        return struct {
            pub const Settings = struct {
                label: ?[]const u8 = null,
                size: usize = width,
                border: ?[1]u16 = null,
            };
            pub fn read(settings: Settings) usize {
                if (settings.label) |label| return label.len;
                return settings.size;
            }
        };
    }
    const Small = Page(17);
    pub fn start() usize {
        return Small.read(.{ .label = "abc" });
    }
}.start, 3 };

pub const case_3041 = .{ struct {
    pub fn main() u8 {
        const E = enum(u8) { item = 3, end = 91 };
        var tags: [*:.end]const E = &[_:.end]E{.item};
        _ = &tags;
        const opts: [*:null]const ?i32 = &[_:null]?i32{0};
        const nums: [*:2.5]const f32 = &[_:2.5]f32{1.25};
        const bytes: [*:7]const u8 = @ptrCast(&[_:7]u8{2});
        if (bytes[1] != 7) return 0;
        if (opts[0] == null or opts[1] != null or nums[1] != 2.5) return 0;
        return @backingInt(tags[1]);
    }
}.main, 91 };

pub const case_3042 = .{ struct {
    var view: []const u8 = "xA";
    fn forward(x: anytype) void {
        save(x);
    }
    fn save(x: anytype) void {
        view = x;
    }
    pub fn start() u8 {
        const old = view;
        forward("abcde");
        if (old.len != 2 or view.len != 5) return 0;
        return old[1] + view[4];
    }
}.start, 166 };

pub const case_3043 = .{ struct {
    const Packet = struct {
        const Tag = enum(u16) { first = 513, last = 7, _ };
    };
    const Frame = struct {
        header: Header,
        const Header = struct { tags: []const Packet.Tag };
    };
    fn score(tags: []const Packet.Tag) usize {
        const frame: Frame = .{ .header = .{ .tags = tags } };
        var result: usize = 0;
        for (frame.header.tags, 0..) |tag, i| {
            const weight: usize = if (i == frame.header.tags.len - 1) 2 else 1;
            result += @backingInt(tag) * weight;
        }
        return result;
    }
    pub fn start() u8 {
        return @intFromBool(score(&.{ .first, .last }) != 527);
    }
}.start, 0 };

pub const case_3044 = .{ struct {
    const B = struct { x: [64]u8 align(64) };
    fn make() B {
        return .{ .x = @splat(5) };
    }
    fn bytes(n: usize) usize {
        return n;
    }
    inline fn alignment(comptime T: type) usize {
        return comptime bytes(@alignOf(T));
    }
    fn run(function: anytype) usize {
        const Result = @typeInfo(@TypeOf(function)).@"fn".return_type.?;
        return alignment(Result);
    }
    pub fn start() usize {
        return run(make);
    }
}.start, 64 };

pub const case_3045 = .{ struct {
    const Item = union(enum) {
        n: u8,
        empty,
        fn eql(a: *const Item, b: *const Item) bool {
            return a.n == b.n;
        }
    };
    const Other = union(enum) { n: u8, empty };
    fn make(n: u8) error{Bad}!Item {
        return .{ .n = n };
    }
    fn check(n: u8, m: u8) !bool {
        const first = try make(n);
        const second = try make(m);
        const item = Item{ .n = 42 };
        return item.eql(&first) or item.eql(&second);
    }
    pub fn start() u8 {
        if (!(check(42, 41) catch return 1)) return 2;
        if (!(check(41, 42) catch return 3)) return 4;
        if (check(41, 43) catch return 5) return 6;
        return 42;
    }
}.start, 42 };

pub const case_3046 = .{ struct {
    const Op = *const fn (u8) u8;
    fn Entry(comptime T: type) type {
        return struct {
            pub fn apply(n: T, op: Op) T {
                return op(n);
            }
        };
    }
    fn twice(n: u8) u8 {
        return n * 2;
    }
    pub fn start() u8 {
        return Entry(u8).apply(21, twice);
    }
}.start, 42 };

pub const case_3047 = .{ struct {
    fn leaf() align(8) u8 {
        return 42;
    }
    comptime {
        _ = @as(*align(2) const fn () u8, &leaf);
    }
    fn take(p: *align(8) const fn () u8) u8 {
        return p();
    }
    pub fn start() u8 {
        return take(leaf);
    }
}.start, 42 };

pub const case_3048 = .{ struct {
    fn run(n: u8) u32 {
        var x: u32 = undefined;
        const p: ?*u32 = switch (n) {
            1 => blk: {
                x = 10;
                break :blk &x;
            },
            else => blk: {
                x = 23;
                break :blk null;
            },
        };
        if (p) |q| q.* += 1;
        return x;
    }
    pub fn start() u32 {
        return run(1) * 100 + run(2);
    }
}.start, 1123 };

pub const case_3049 = .{ struct {
    const Meta = struct {
        fn Tag(comptime T: type) type {
            return @Enum(u8, .exhaustive, @typeInfo(T).@"struct".field_names, &.{ 3, 7 });
        }
        fn Values(comptime T: type) type {
            const names = @typeInfo(T).@"struct".field_names;
            return @Struct(.auto, null, names, &@splat(u8), &@splat(.{}));
        }
    };
    fn Flags(comptime Fields: type) type {
        return struct {
            pub const Field = Meta.Tag(Fields);
            pub const count = @typeInfo(Fields).@"struct".field_names.len;
            const Active = Meta.Values(Fields);
            pub fn read(v: Active) u8 {
                return v.b;
            }
        };
    }
    pub fn probe() u8 {
        const F = Flags(struct { a: u32, b: bool });
        return @backingInt(F.Field.b) + @as(u8, @intCast(F.count)) + F.read(.{ .a = 5, .b = 22 });
    }
}.probe, 31 };

pub const case_3050 = .{ struct {
    const Score = struct {
        points: u8,
        const initial = Score{ .points = 49 };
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
}.start, 42 };

pub const case_3051 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 247, b, c = 8, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 230 };

pub const case_3052 = .{ struct {
    const Item = struct { n: u8 };
    const E = error{ A, B };
    fn load(n: u8) E!Item {
        if (n == 0) return error.A;
        if (n == 1) return error.B;
        return .{ .n = n };
    }
    fn choose(n: u8) u8 {
        const result = load(n);
        var item = result catch |err| switch (err) {
            error.A => return 7,
            error.B => return 11,
        };
        item.n += 1;
        const original = result catch return 99;
        return item.n + original.n;
    }
    pub fn start() u8 {
        return choose(0) + choose(1) + choose(12);
    }
}.start, 43 };

pub const case_3053 = .{ struct {
    fn zero(value: anytype) bool {
        const result = switch (@typeInfo(@TypeOf(value))) {
            .optional => value == null,
            else => switch (@TypeOf(value)) {
                bool => value == false,
                u32, i32 => value == 0,
                []const u8 => value.len == 0,
                else => false,
            },
        };
        return result;
    }
    pub fn start() u8 {
        const empty: []const u8 = "";
        return if (zero(@as(u32, 0)) and !zero(true) and zero(empty)) 42 else 1;
    }
}.start, 42 };

pub const case_3054 = .{ struct {
    fn put(dst: []u32) void {
        dst[1] += 5;
    }
    pub fn start() u32 {
        const A = struct {
            var a = [_]u32{ 11, 17 };
            const view: []const u32 = &a;
        };
        const B = struct {
            var a: [2]u32 = .{ 21, 22 };
        };
        const ptr = &A.a;
        @memcpy(ptr, &B.a);
        put(&A.a);
        B.a[1] = 1;
        return A.view[1] * 10 + B.a[1];
    }
}.start, 271 };

pub const case_3055 = .{ struct {
    fn digit(p: *u8, n: u8) u16 {
        p.* = p.* * 10 + n;
        return n;
    }
    pub fn start() u8 {
        var x: u8 = 0;
        _ = [2]u8{ @intCast(digit(&x, 1)), @intCast(digit(&x, 2)) };
        return x;
    }
}.start, 12 };

pub const case_3056 = .{ struct {
    const info = struct {
        pub const single_threaded = true;
    };
    const builtin = info;
    pub fn answer() u8 {
        if (builtin.single_threaded) return 17;
        return 42;
    }
}.answer, 17 };

pub const case_3057 = .{ struct {
    var calls: u8 = 0;
    fn tick(x: bool) bool {
        calls += 1;
        return x;
    }
    fn run(x: bool, stop: bool) u8 {
        var n: u8 = 1;
        if (tick(x) and a: {
            if (stop) return 9;
            _ = tick(false);
            n += 2;
            break :a false;
        } and tick(true)) @compileError("and");
        if (!(tick(x) or b: {
            n += 4;
            break :b true;
        } or tick(false))) @compileError("or");
        return n;
    }
    pub fn answer() u8 {
        if (run(true, false) != 3 or calls != 3) return 0;
        if (run(false, true) != 5) return 0;
        if (run(true, true) != 9) return 0;
        return calls;
    }
}.answer, 6 };

pub const case_3058 = .{ struct {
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
        saved = input.data;
        return input.data[0] + p.*;
    }
}.start, 42 };

pub const case_3059 = .{ struct {
    const Entry = struct { tag: u64, x: i64, y: i64 };
    fn select(e: Entry) i64 {
        return if (e.tag == 7) e.x else e.y;
    }
    fn pick(tag: u64, value: i64) i64 {
        return select(.{
            .tag = tag,
            .x = switch (tag) {
                7 => value,
                else => undefined,
            },
            .y = switch (tag) {
                7 => undefined,
                else => value + 2,
            },
        });
    }
    pub fn answer() i64 {
        return pick(7, -11) + pick(8, 19);
    }
}.answer, 10 };

pub const case_3060 = .{ struct {
    fn split(out: []u64, comptime n: comptime_int) void {
        comptime var left = @abs(n);
        comptime var i = 0;
        inline while (true) : (i += 1) {
            out[i] = left & ((1 << 64) - 1);
            left >>= 64;
            if (left == 0) break;
        }
    }
    pub fn entry() u8 {
        var words: [3]u64 = undefined;
        split(&words, -0x1234_0000000000000000_fedcba9876543210);
        return @intFromBool(words[0] == 0xfedcba9876543210 and words[1] == 0 and words[2] == 0x1234);
    }
}.entry, 1 };

pub const case_3061 = .{ struct {
    fn Identity(comptime T: type) type {
        return T;
    }
    noinline fn pick(comptime T: type, x: T, comptime low: T) ?Identity(T) {
        if (x < low) return null;
        return @max(x, low);
    }
    pub fn start() u8 {
        if (pick(u8, 4, 5) != null) return 2;
        return pick(u8, 42, 5) orelse 1;
    }
}.start, 42 };

pub const case_3062 = .{ struct {
    const Flags = packed struct { a: bool = false, b: bool = false };
    const Entry = struct { meta: struct { flags: Flags, other: Flags = .{} }, desc: []const u8 };
    const entry: Entry = .{ .meta = .{ .flags = .{ .b = true } }, .desc = "hi" };
    fn read(f: Flags) u8 {
        return if (f.b and !f.a) 42 else 0;
    }
    pub fn start() u8 {
        if (read(entry.meta.other) != 0) return 1;
        return read(entry.meta.flags);
    }
}.start, 42 };

pub const case_3063 = .{ struct {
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
        return probe(4, 0);
    }
}.start, 100 };

pub const case_3064 = .{ struct {
    inline fn read(xs: anytype) u8 {
        return xs[0].n * 10 + xs[1].n;
    }
    fn project(comptime T: type, value: T) u8 {
        inline for (@typeInfo(@TypeOf(value)).@"struct".field_names) |name| {
            return read(@field(value, name));
        }
    }
    pub fn start() u8 {
        const Item = struct { n: u8 };
        const Row = struct { items: [2]Item };
        return project(Row, Row{ .items = .{ .{ .n = 4 }, .{ .n = 2 } } });
    }
}.start, 42 };

pub const case_3065 = .{ struct {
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
}.optionalSkips, 1001 };

pub const case_3066 = .{ struct {
    const Slot = packed struct { x: u8, y: u8 };
    fn edit(ctx: anytype) void {
        ctx.items[1].x += 3;
    }
    fn run(comptime T: type) u8 {
        const Context = struct { items: []T };
        var slots: [2]T = undefined;
        slots[1] = .{ .x = 39, .y = 7 };
        edit(Context{ .items = &slots });
        return slots[1].x;
    }
    pub fn start() u8 {
        return run(Slot);
    }
}.start, 42 };

pub const case_3067 = .{ struct {
    noinline fn g(k: u32) u32 {
        return k * 2;
    }
    var c: u32 = 0;
    noinline fn f(k: u32) u32 {
        const e = blk: {
            if (g(k) == 2) break :blk 50;
            if (k == 2) {
                break :blk g(k) + 7;
            }
            if (k == 4) break :blk k;
            c += 1;
            return 60;
        };
        return e + 1;
    }
    noinline fn h(k: u32, s: []const u8) usize {
        const e = blk: {
            if (k == 1) break :blk s[1..];
            if (k == 2) break :blk s;
            return 60;
        };
        return e.len;
    }
    pub fn start() u8 {
        return if (f(1) == 51 and f(2) == 12 and f(3) == 60 and f(4) == 5 and c == 1 and h(1, "abc") == 2 and h(2, "abc") == 3 and h(3, "abc") == 60) 42 else 1;
    }
}.start, 42 };

pub const case_3068 = .{ struct {
    fn make(comptime T: type) error{Bad}!T {
        if (T == u8) return 21;
        var t: T = undefined;
        inline for (@typeInfo(T).@"struct".field_types, 0..) |F, i| {
            t[i] = try make(F);
        }
        return t;
    }
    pub fn start() u8 {
        const T = @Tuple(&.{ u8, @Tuple(&.{ u8, u8 }) });
        const t = make(T) catch return 0;
        return t[0] + t[1][1];
    }
}.start, 42 };

pub const case_3069 = .{ struct {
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
}.firstOk, 4007 };

pub const case_3070 = .{ struct {
    fn twice(x: u8) u8 {
        return x * 2;
    }
    pub fn start() u8 {
        const T = comptime ty: {
            break :ty @Int(.unsigned, 8);
        };
        const n = comptime value: {
            var x: u8 = 7;
            x += 4;
            break :value twice(x);
        };
        const v = comptime empty: {
            if (false) break :empty 91;
        };
        const k = comptime early: {
            if (true) break :early 3;
        };
        if (T == u8 and v == {}) return n + k;
        return 0;
    }
}.start, 25 };

pub const case_3071 = .{ struct {
    fn clear(T: type, out: *T) void {
        out.* = null;
    }
    fn get(T: type, fail: bool) error{Bad}!T {
        var result: T = undefined;
        if (fail) return error.Bad;
        clear(T, &result);
        return result;
    }
    pub fn start() u8 {
        const Item = struct { n: u32 };
        const p = get(?*Item, false) catch return 1;
        if (p != null) return 2;
        _ = get(?*const Item, true) catch return 42;
        return 3;
    }
}.start, 42 };

pub const case_3072 = .{ struct {
    fn G(comptime T: type) type {
        return union(enum) { a: T, b };
    }
    const N = struct {
        fn G(comptime T: type) type {
            return union(enum) { a: T, b };
        }
    };
    const A = G(u8);
    fn value(x: G(u8)) u8 {
        return switch (x) {
            .a => |n| n,
            .b => 1,
        };
    }
    fn view(p: *const G(u8)) u8 {
        return switch (p.*) {
            .a => |n| n,
            .b => 1,
        };
    }
    fn put(p: *G(u8), n: u8) void {
        p.* = .{ .a = n };
    }
    pub fn start() u8 {
        var x: G(u8) = .b;
        const p = &x;
        const before = view(p);
        put(p, 3);
        p.a += 1;
        return before * 100 + value(x) * 10 + view(&x) + value(.b) + view(&.{ .a = 6 }) + view(&.b);
    }
}.start, 152 };

pub const case_3073 = .{ struct {
    const Point = struct { x: u32 };
    const cap = 3;
    fn Buffer(comptime T: type, comptime N: usize) type {
        return struct { items: [N]T = undefined, count: u32 };
    }
    pub fn start() u32 {
        const Helper = struct { points: Buffer(Point, cap), widths: Buffer(f32, cap) };
        var tmp = Helper{ .points = .{ .count = 2 }, .widths = .{ .count = 39 } };
        tmp.points.count += 1;
        return tmp.points.count + tmp.widths.count;
    }
}.start, 42 };

pub const case_3074 = .{ struct {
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
}.armOk, 4007 };

pub const case_3075 = .{ struct {
    fn assert(ok: bool) void {
        if (!ok) unreachable;
    }
    fn check(x: i192, n: u200) bool {
        return x <<| n == -1 << 191;
    }
    pub fn start() u8 {
        comptime assert(@as(i192, -1) <<| 192 == -1 << 191);
        comptime assert(@as(u140, 1) <<| 140 == (1 << 140) - 1);
        comptime assert(@as(i140, -3) <<| 65 == -3 << 65);
        var n: u200 = undefined;
        n = 1 << 160;
        if (!check(-1, n)) return 1;
        if (@as(u8, 1) <<| n != 255) return 2;
        return 0;
    }
}.start, 0 };

pub const case_3076 = .{ struct {
    const empty = false;
    const Item = struct { n: u8 };
    const items: []const Item = if (empty) &[_]Item{} else &[_]Item{.{ .n = 40 }} ++ &[_]Item{.{ .n = 3 }};
    pub fn start() u8 {
        var sum: u8 = 0;
        for (items) |item| sum += item.n;
        return sum;
    }
}.start, 43 };

pub const case_3077 = .{ struct {
    const Node = struct {
        const Data = union { small: u8, wide: u64 };
    };
    fn get(x: u8) Node.Data {
        var data: [2]Node.Data = undefined;
        data[1] = .{ .small = x };
        return data[1];
    }
    pub fn start() u8 {
        const a = get(43);
        const b = get(9);
        if (b.small != 9) return 0;
        return a.small;
    }
}.start, 43 };

pub const case_3078 = .{ struct {
    const Outer = struct {
        const factor = @This().base;
        const base = 6;
        const Inner = struct {
            fn scale(x: u8) u8 {
                return x *% factor;
            }
        };
    };
    pub fn start() u8 {
        return Outer.Inner.scale(7);
    }
}.start, 42 };

pub const case_3079 = .{ struct {
    inline fn hasFn(comptime T: type, comptime name: []const u8) bool {
        if (!@hasDecl(T, name)) return false;
        return @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
    }
    fn parse(comptime T: type, n: u8) u8 {
        if (hasFn(T, "jsonParse")) return T.jsonParse(n);
        return n;
    }
    const Config = struct {
        pub fn jsonParse(n: u8) u8 {
            return n + 25;
        }
    };
    pub fn start() u8 {
        return comptime parse(Config, 17);
    }
}.start, 42 };

pub const case_3080 = .{ struct {
    fn choose(comptime invalid: bool, ok: bool) u8 {
        if (ok) return 42;
        var x: u8 = if (invalid) unreachable else 3;
        x += 1;
        return x;
    }
    pub fn start() u8 {
        return choose(false, false);
    }
}.start, 4 };

pub const case_3081 = .{ struct {
    const Offset = enum(u32) { _ };
    fn pick(found: bool, p: *const Offset, count: *u8) u32 {
        const fresh: Offset = @fromBackingInt(17);
        const result = if (found) h: {
            count.* += 1;
            const old = p.*;
            if (count.* == 1) count.* += 2;
            break :h old;
        } else fresh;
        return @backingInt(result);
    }
    pub fn start() u32 {
        const old: Offset = @fromBackingInt(22);
        var count: u8 = 0;
        if (pick(false, &old, &count) != 17 or count != 0) return 1;
        if (pick(true, &old, &count) != 22 or count != 3) return 2;
        return pick(true, &old, &count) + count;
    }
}.start, 26 };

pub const case_3082 = .{ struct {
    fn V(comptime T: type) type {
        return @Struct(.auto, null, &.{"x"}, &.{@Vector(4, T)}, &.{.{}});
    }
    fn Family(comptime T: type) type {
        return struct {
            const Vec = V(T);
        };
    }
    const A = Family(u8);
    pub fn start() u8 {
        const a: A.Vec = .{ .x = @splat(42) };
        return a.x[1];
    }
}.start, 42 };

pub const case_3083 = .{ struct {
    fn view(b: []u8, comptime end: u8) error{Short}![:end]u8 {
        if (b.len == 0) return error.Short;
        return b[0 .. b.len - 1 :end];
    }
    pub fn start() usize {
        var b = [_]u8{ 1, 2, 37 };
        const v = view(&b, 37) catch return 0;
        v[0] = 9;
        return b[0] + v.len + v[v.len];
    }
}.start, 48 };

pub const case_3084 = .{ struct {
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
    fn fill(slots: []Action.Slot) void {
        var a: [5]u8 = undefined;
        var q = Queue.init(slots);
        q.put(1, .{ .read = .{ .value = 31, .data = &.{&a} } });
    }
    pub fn start() u32 {
        var slots: [2]Action.Slot = undefined;
        fill(&slots);
        return slots[1].used.action.read.value;
    }
}.start, 31 };

pub const case_3085 = .{ struct {
    const Elem = struct { a: u8, b: u32, c: u16 align(16), d: u64 };
    const Scale = enum(i8) {
        small = -3,
        large = 7,
        fn units(self: Scale) usize {
            return if (self == .small) 8 else 16;
        }
    };
    pub fn start() u8 {
        const result = comptime blk: {
            const info = @typeInfo(Elem).@"struct";
            const Entry = struct { size: usize, index: usize, alignment: usize };
            var data: [info.field_names.len]Entry = undefined;
            var largest: usize = 1;
            for (info.field_types, info.field_attrs, 0..) |T, attrs, i| {
                data[i] = .{ .size = @sizeOf(T), .index = i, .alignment = attrs.@"align" orelse @alignOf(T) };
                largest = @max(largest, data[i].alignment);
            }
            for (1..data.len) |i| {
                const item = data[i];
                var j: usize = i;
                while (j > 0 and data[j - 1].alignment < item.alignment) : (j -= 1) {
                    data[j] = data[j - 1];
                }
                data[j] = item;
            }
            var bytes: [data.len]usize = undefined;
            var fields: [data.len]usize = undefined;
            for (data, 0..) |item, i| {
                bytes[i] = item.size;
                fields[i] = item.index;
            }
            const scale: Scale = if (largest == 8) .small else .large;
            break :blk .{ .bytes = bytes, .fields = fields, .scale = scale };
        };
        if (@TypeOf(result.scale) != Scale) return 6;
        if (result.fields[3] != 0 or result.bytes[3] != 1) return 1;
        if (@backingInt(result.scale) == -3) {
            if (result.fields[1] != 1 or result.fields[2] != 2) return 2;
            if (result.bytes[0] != 8 or result.bytes[2] != 2) return 3;
        } else {
            if (@backingInt(result.scale) != 7) return 7;
            if (result.fields[1] != 3 or result.fields[2] != 1) return 4;
            if (result.bytes[0] != 2 or result.bytes[2] != 4) return 5;
        }
        return @intCast(result.fields[0] * 10 + result.bytes[1] + result.scale.units());
    }
}.start, 44 };

pub const case_3086 = .{ struct {
    const Ctx = struct {};
    const Lock = struct { state: u8 = 3 };
    fn Map(comptime V: type, comptime C: type) type {
        return struct {
            const Self = @This();
            const Table = Storage(V, C);
            table: Table,
            ctx: C,
            tag: u8,
            fn init() Self {
                return .{ .table = .empty, .ctx = undefined, .tag = 1 };
            }
            fn get(self: Self, key: u8) ?V {
                return self.table.lookup(key, self.ctx);
            }
        };
    }
    pub fn start() u8 {
        var m = Map(u8, Ctx).init();
        m.tag = 2;
        if (m.get(0) != null) return 1;
        return (m.get(5) orelse 0) + m.tag;
    }
    fn Storage(comptime V: type, comptime C: type) type {
        return struct {
            const Self = @This();
            const Entry = struct { n: V };
            ptr: ?[*]Entry = null,
            lock: Lock = .{},
            n: V,
            fn lookup(self: Self, key: u8, ctx: C) ?V {
                return self.adapted(key, ctx);
            }
            fn adapted(self: Self, key: anytype, ctx: anytype) ?V {
                _ = ctx;
                if (key == 0) return null;
                return self.n + self.lock.state;
            }
            const empty: Self = .{ .ptr = null, .n = 37 };
        };
    }
}.start, 42 };

pub const case_3087 = .{ struct {
    const Flags = packed struct(u8) { code: u7, high: bool };
    fn get(n: u8) error{Bad}!u8 {
        if (n == 1) return error.Bad;
        return n;
    }
    inline fn read(n: u8) error{Bad}!u8 {
        const flags: Flags, const extra: bool = blk: {
            const initial: Flags = .{ .code = 3, .high = false };
            if (n == 0) break :blk .{ initial, false };
            const raw = try get(n);
            var other: Flags = initial;
            other = @bitCast(raw);
            break :blk .{ other, true };
        };
        return @as(u8, flags.code) + @as(u8, @intFromBool(flags.high)) + @as(u8, @intFromBool(extra));
    }
    fn probe(n: u8) u8 {
        return (read(n) catch 50) + 1;
    }
    pub fn start() u8 {
        return probe(0) + probe(1) + probe(165);
    }
}.start, 95 };

pub const case_3088 = .{ struct {
    const Item = struct { data: []const u8, flag: bool };
    const Items = [2]?Item;
    const Data = struct {
        items: Items,
        fn get(d: Data, i: usize) ?[]const u8 {
            return if (d.items[i]) |item| item.data else null;
        }
    };
    fn read(d: *Data, i: usize) ?[]const u8 {
        return d.get(i);
    }
    pub fn start() u8 {
        var d = Data{ .items = .{ null, Item{ .data = "a*", .flag = true } } };
        if (read(&d, 0) != null) return 1;
        return read(&d, 1).?[1];
    }
}.start, 42 };

pub const case_3089 = .{ struct {
    fn size(comptime T: type) usize {
        return @sizeOf(T);
    }
    pub fn start() u8 {
        const A = struct { comptime tag: u64 = 1, x: u32 };
        const B = struct { tag: u64 = 1, x: u32 };
        if (size(A) != 4) return 1;
        if (size(B) != 16) return 2;
        return 0;
    }
}.start, 0 };

pub const case_3090 = .{ struct {
    const Tag = enum { a, b, c };
    const Pair = struct { []const u8, Tag };
    pub fn probe() u32 {
        const rows = [_]Pair{ .{ "abc", .c }, .{ "x", .b } };
        if (rows[0][1] != .c or rows[1][0][0] != 'x') return 0;
        return @intCast(rows[0][0].len + @backingInt(rows[1][1]));
    }
}.probe, 4 };

pub const case_3091 = .{ struct {
    const View = struct { bytes: []const u8 };
    fn append(dest: []u8, src: []const u8) !void {
        if (dest.len < src.len) return error.Short;
        @memcpy(dest[0..src.len], src);
    }
    fn pick(dest: []u8, src: View, copy: bool) !u8 {
        const v = if (copy) blk: {
            const start = dest.len - 1;
            try append(dest[start..], src.bytes);
            break :blk View{ .bytes = dest[start..] };
        } else src;
        return v.bytes[0];
    }
    pub fn entry() u8 {
        var buf = [_]u8{ 2, 3 };
        if ((pick(&buf, .{ .bytes = "ab" }, false) catch return 1) != 'a' or buf[1] != 3) return 2;
        if ((pick(&buf, .{ .bytes = "x" }, true) catch return 3) != 'x' or buf[1] != 'x') return 4;
        _ = pick(&buf, .{ .bytes = "ab" }, true) catch return 42;
        return 5;
    }
}.entry, 42 };

pub const case_3092 = .{ struct {
    const T = struct { cb: *const fn (u8) u8 = chosen };
    const R = struct { ops: *const T };
    fn chosen(x: u8) u8 {
        return x + 4;
    }
    pub fn start() u8 {
        const r = R{ .ops = &.{ .cb = chosen } };
        return r.ops.cb(5);
    }
    fn fallback(_: u8) u8 {
        @compileError("bad body");
    }
}.start, 9 };

pub const case_3093 = .{ struct {
    const Params = struct { lanes: @Vector(4, i32), scale: u8 = 7 };
    pub fn start() u8 {
        const info = @typeInfo(Params).@"struct";
        inline for (info.field_types, info.field_attrs) |T, attr| {
            if (attr.defaultValue(T)) |val| return val;
        }
        return 0;
    }
}.start, 7 };

pub const case_3094 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const View = struct { bytes: []const u8 };
            fn get() View {
                return undefined;
            }
        };
        _ = S.get();
        return 9;
    }
}.start, 9 };

pub const case_3095 = .{ struct {
    fn get(n: u8) error{Bad}!u8 {
        if (n == 0) return error.Bad;
        return n + 3;
    }
    fn run(n: u8) u8 {
        var saved: u8 = 1;
        done: {
            const x = get(n) catch |err| {
                if (err == error.Bad) saved = 9;
                break :done;
            };
            return x + saved;
        }
        return saved;
    }
    pub fn start() u8 {
        return run(0) + run(29);
    }
}.start, 42 };

pub const case_3096 = .{ struct {
    fn diff(comptime T: type, a: []const T, b: []const T) T {
        if (a.ptr == b.ptr) return 0;
        return a[1] - b[0];
    }
    pub fn probe() u8 {
        return comptime diff(comptime_int, &.{ 7, 38 }, &.{-3});
    }
}.probe, 41 };

pub const case_3097 = .{ struct {
    const Item = union(enum) { x: u8, y };
    const Other = union(enum) { x: u8, y };
    const Lib = struct {
        fn List(comptime T: type) type {
            return struct {
                const E = T;
                x: u8,
            };
        }
    };
    fn get(comptime T: type, p: *Lib.List(?*T)) u8 {
        return p.x;
    }
    pub fn start() u8 {
        var p: Lib.List(?*Item) = .{ .x = 43 };
        return get(Item, &p);
    }
}.start, 43 };

pub const case_3098 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { result: T };
    }
    fn run(f: anytype) Box(@typeInfo(@TypeOf(f)).@"fn".return_type.?) {
        return .{ .result = f() };
    }
    fn answer() u8 {
        return 42;
    }
    pub fn start() u8 {
        return run(answer).result;
    }
}.start, 42 };

pub const case_3099 = .{ struct {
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
}.different, 0 };

pub const case_3100 = .{ struct {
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
        return width(u65, u128) catch 42;
    }
}.start, 1 };

pub const case_3101 = .{ struct {
    const Outer = struct {
        const Options = struct { n: u8 = 71 };
        const Inner = struct {
            fn read(arg: Options) u8 {
                return arg.n;
            }
        };
    };
    pub fn start() u8 {
        return Outer.Inner.read(.{});
    }
}.start, 71 };

pub const case_3102 = .{ struct {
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
}.selectedSaved, 2 };

pub const case_3103 = .{ struct {
    const cube: [2][3][2]i16 = .{
        .{ .{ 1, 2 }, .{ 3, 4 }, .{ 5, 6 } },
        [3][2]i16{ .{ 7, 8 }, .{ -32768, 10 }, .{ 11, 12 } },
    };
    fn read(i: usize, j: usize) i16 {
        return cube[i][j][0];
    }
    pub fn main() i16 {
        return if (read(1, 1) == -32768) read(0, 2) else 0;
    }
}.main, 5 };

pub const case_3104 = .{ struct {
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
            y = 9;
        }
        return @intCast(total);
    }
}.start, 86 };

pub const case_3105 = .{ struct {
    const Outer = struct {
        const Inner = packed struct {
            n: u6,
            const first: Inner = .{ .n = 2 };
            const last = Inner{ .n = 40 };
        };
    };
    pub fn start() u8 {
        const a = Outer.Inner.first;
        const b = Outer.Inner.last;
        return a.n + b.n;
    }
}.start, 42 };

pub const case_3106 = .{ struct {
    fn V(comptime T: type) type {
        return @Struct(.auto, null, &.{"x"}, &.{@Vector(4, T)}, &.{.{}});
    }
    fn Family(comptime T: type) type {
        return struct {
            const Vec = V(T);
        };
    }
    const A = Family(u8);
    const B = struct {
        const Inner = struct {
            x: A.Vec,
            fn make() Inner {
                return .{ .x = .{ .x = @splat(21) } };
            }
        };
    };
    const Mode = enum { a, b };
    fn run(comptime mode: Mode, n: usize) u8 {
        const T = switch (mode) {
            .a => A,
            .b => B.Inner,
        };
        var sum: u8 = 0;
        for (0..n) |_| {
            var v: T = undefined;
            v = T.make();
            sum += v.x.x[1];
        }
        return sum;
    }
    pub fn start() u8 {
        return run(.b, 2);
    }
}.start, 42 };

pub const case_3107 = .{ struct {
    const R = struct { a: ?u64, b: ?u64 };
    fn set(comptime field: []const u8, items: []R, i: u32, disc: u32, val: i64) error{Bad}!u32 {
        @field(items[i], field) = if (disc != 0) @bitCast(val) else null;
        return 0;
    }
    fn clear(comptime field: []const u8, item: *R) void {
        @field(item.*, field) = null;
    }
    pub fn start() u8 {
        var items = [_]R{ .{ .a = 17, .b = 7 }, .{ .a = 3, .b = 1 } };
        _ = set("b", &items, 1, 1, 25) catch return 2;
        _ = set("a", &items, 1, 0, 123) catch return 3;
        clear("b", &items[0]);
        if (items[1].a != null or items[0].b != null) return 4;
        return @intCast(items[0].a.? + items[1].b.?);
    }
}.start, 42 };

pub const case_3108 = .{ struct {
    fn next(i: *u32) !?u32 {
        if (i.* == 0) return null;
        if (i.* > 3) return error.BadInput;
        i.* -= 1;
        return i.*;
    }
    fn find(n: u32) !u32 {
        const result: struct { first: u32, last: u32 } = search: {
            var i = n;
            while (try next(&i)) |x| {
                if (x == 1) break :search .{ .first = x, .last = n };
            } else return error.Missing;
        };
        return result.first * 10 + result.last;
    }
    fn check(n: u32) u32 {
        return find(n) catch |err| switch (err) {
            error.Missing => 42,
            error.BadInput => 77,
        };
    }
    pub fn start() u32 {
        return check(1);
    }
}.start, 42 };

pub const case_3109 = .{ struct {
    fn walk(n: u8) !void {
        if (n >= 2) return try walk(n - 2);
        if (n == 1) return error.Odd;
    }
    pub fn start() u8 {
        walk(4) catch |e| return if (e == error.Odd) 1 else 2;
        return 0;
    }
}.start, 0 };

pub const case_3110 = .{ struct {
    const text = "!a:bcd:ef:";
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

pub const case_3111 = .{ struct {
    fn inc(x: u8) u8 {
        return x + 1;
    }
    fn twice(x: u8) u8 {
        return x * 2;
    }
    fn op(comptime T: type) type {
        return *const fn (T) u8;
    }
    inline fn sum(comptime T: type) u8 {
        comptime {
            var rows: [2]struct { []const u8, op(T) } = undefined;
            rows[0] = .{ "inc", inc };
            rows[1] = .{ "twice", twice };
            var n: u8 = 0;
            for (rows) |r| n += r[1](10) + @as(u8, @intCast(r[0].len));
            return n;
        }
    }
    pub fn start() u8 {
        return sum(u8) + 3;
    }
}.start, 42 };

pub const case_3112 = .{ struct {
    const Node = union(enum) { value: u32, empty };
    fn view(comptime T: type, items: []T) !struct { nodes: []T } {
        if (items.len == 0) return error.Empty;
        return .{ .nodes = items };
    }
    pub fn start() u32 {
        var nodes = [_]Node{ .empty, .{ .value = 42 } };
        const result = view(Node, &nodes) catch return 1;
        return switch (result.nodes[1]) {
            .value => |n| n,
            .empty => 0,
        };
    }
}.start, 42 };

pub const case_3113 = .{ struct {
    const Cell = extern struct { n: u32, extra: u16 };
    fn bump(items: anytype) void {
        items[1].n += 3;
    }
    fn read(items: anytype) usize {
        const info = @typeInfo(@TypeOf(items)).pointer;
        if (info.size != .slice) return 0;
        if (!info.attrs.@"const") return 1;
        return items[1].n + items.len + @alignOf(info.child);
    }
    pub fn start() usize {
        var cells: [3]Cell = undefined;
        const slice: []Cell = &cells;
        slice[1].n = 36;
        const view: []const Cell = slice;
        bump(slice);
        return read(view);
    }
}.start, 46 };

pub const case_3114 = .{ struct {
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
        const n = decode(3);
        return events + n;
    }
}.main, 235 };

pub const case_3115 = .{ struct {
    const Rows = [2]V;
    const V = @Vector(3, u16);
    fn rows() Rows {
        return @splat(@splat(5));
    }
    pub fn start() u8 {
        const r = rows();
        return @intCast(r[1][1] + r.len);
    }
}.start, 7 };

pub const case_3116 = .{ struct {
    pub fn start() u8 {
        var bits: [3:7]u4 = undefined;
        bits = @splat(9);
        bits[1] = 3;
        bits = @splat(bits[1] + 1);
        return @as(u8, bits[0]) + bits[1] + bits[2] + bits[3];
    }
}.start, 19 };

pub const case_3117 = .{ struct {
    fn maybe(comptime x: ?comptime_int) comptime_int {
        return x orelse 7;
    }
    fn checked(comptime x: error{}!comptime_int) comptime_int {
        return x catch unreachable;
    }
    pub fn start() u8 {
        return maybe(null) + maybe(39) + checked(-4);
    }
}.start, 42 };

pub const case_3118 = .{ struct {
    const E = error{ Bad, Other };
    fn read(comptime T: type, k: u8, v: ?f64) E!T {
        return switch (k) {
            1 => if (v) |x| @as(T, @floatCast(x)) else return E.Bad,
            else => E.Other,
        };
    }
    pub fn start() u8 {
        if (read(f32, 1, null)) |_| return 1 else |err| if (err != E.Bad) return 2;
        if (read(f32, 2, 9.0)) |_| return 3 else |err| if (err != E.Other) return 4;
        const v = read(f32, 1, 42.0) catch return 5;
        return @intFromFloat(v);
    }
}.start, 42 };

pub const case_3119 = .{ struct {
    const Kind = enum {
        small,
        large,
        fn Type(k: @This()) type {
            return switch (k) {
                .small => u8,
                .large => u32,
            };
        }
    };
    fn read(comptime kind: Kind, n: u8) error{Bad}!struct { kind.Type(), usize } {
        return .{ n, 5 };
    }
    pub fn start() usize {
        const a, const b = read(.small, 7) catch return 1;
        const c, const d = read(.large, 25) catch return 2;
        return a + b + c + d;
    }
}.start, 42 };

pub const case_3120 = .{ struct {
    const T = extern struct { pad: u32 = 9, size: u32, elements: [*c][*c]T = null };
    var self: T = .{ .size = 40, .elements = &link };
    var link: [*c]T = &self;
    pub fn start() u8 {
        const cells = self.elements;
        _ = &cells;
        self.elements[0].*.size += 1;
        self.elements[0].*.size = self.elements[0].*.size + 2;
        return @intCast(if (self.pad == 9) self.size else 1);
    }
}.start, 43 };

pub const case_3121 = .{ struct {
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
    const config: Options = .{ .enabled = false };
}.start, 7 };

pub const case_3122 = .{ struct {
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
        if (!same(sum, 180288085365792623645017427730) or !same(diff, 680564733751732884243852903041027709046)) return 1;
        if ((comptime add(T, 90144042682896311822508713865, 90144042682896311822508713865)) != 180288085365792623645017427730) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u129, 90144042682896311822508713865, 680564733841876926926749214863536422911, 90144042682896311822508713865);
    }
}.start, 42 };

pub const case_3123 = .{ struct {
    fn Select(U: type) type {
        return struct {
            const Field = enum { number, done };
            fn run(comptime field: Field, f: anytype, n: u8) u8 {
                const Context = struct {
                    fn start(x: u8) u8 {
                        const result = f(x);
                        const elem = @unionInit(U, @tagName(field), result);
                        if (elem == .done) {
                            const done = elem.done;
                            done catch return 2;
                            return 3;
                        }
                        const number = elem.number;
                        return number catch 4;
                    }
                };
                return Context.start(n);
            }
        };
    }
    fn finish(n: u8) error{Closed}!void {
        if (n == 0) return error.Closed;
    }
    fn count(n: u8) error{Bad}!u8 {
        if (n == 0) return error.Bad;
        return n;
    }
    fn other(n: u8) error{Other}!u8 {
        if (n == 0) return error.Other;
        return n;
    }
    pub fn start() u8 {
        const U = union(enum) { done: error{Closed}!void, number: error{Bad}!u8 };
        const S = Select(U);
        return S.run(.done, finish, 0) + S.run(.done, finish, 1) + S.run(.number, count, 33) + S.run(.number, count, 0);
    }
}.start, 42 };

pub const case_3124 = .{ struct {
    const Op = struct {
        const Index = enum(u32) { none = 21, other = 7, _ };
        const List = struct {
            head: Index,
            tail: Index,
            const empty: List = .{ .head = .none, .tail = .none };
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
}.start, 42 };

pub const case_3125 = .{ struct {
    const Map = struct {
        vals: [*]const u32,
        inline fn init() Map {
            comptime {
                var a: [2]u32 = undefined;
                a[0] = 12;
                a[1] = 40;
                const final = a;
                return .{ .vals = &final };
            }
        }
    };
    const Row = struct { n: u8 };
    fn addend() u8 {
        return 3;
    }
    const List = struct { rows: []const Row, map: Map, callback: *const fn () u8 };
    const Item = struct { rule: union(enum) { plain, list: List }, desc: []const u8 };
    const Catalog = struct {
        pub const item: Item = .{ .rule = .{ .list = .{ .callback = addend, .map = .init(), .rows = &.{.{ .n = 2 }} } }, .desc = "abc" };
    };
    const Box = struct {
        items: []const Item,
        fn init(items: []const Item) Box {
            return .{ .items = items };
        }
    };
    const box: Box = .init(&.{Catalog.item});
    fn pick(v: Item) u32 {
        return v.rule.list.map.vals[1] + v.rule.list.rows[0].n;
    }
    pub fn start() u32 {
        return pick(box.items[0]) + box.items[0].rule.list.callback();
    }
}.start, 45 };

pub const case_3126 = .{ struct {
    const Pool = struct {
        const Error = error{Full};
    };
    fn Box(comptime T: type) type {
        return struct {
            const Self = @This();
            items: []T,
            fn at(self: *Self) *T {
                return &self.items[0];
            }
            fn get(self: *Self, fail: bool) Pool.Error!*T {
                if (fail) return error.Full;
                return self.at();
            }
            fn put(self: *Self, item: T, fail: bool) Pool.Error!void {
                const slot = try self.get(fail);
                slot.* = item;
            }
        };
    }
    fn run(comptime T: type, bytes: T) u8 {
        var rows: [1]T = undefined;
        var box: Box(T) = .{ .items = &rows };
        box.put(bytes, false) catch return 1;
        box.put(bytes, true) catch return rows[0][0];
        return 2;
    }
    pub fn start() u8 {
        var bytes: [1]u8 align(16) = .{42};
        return run([]align(16) u8, &bytes);
    }
}.start, 42 };

pub const case_3127 = .{ struct {
    inline fn from(comptime T: type) error{Bad}!*align(@alignOf(T)) T {
        return @ptrFromInt(4088);
    }
    pub fn start() usize {
        const p = from([0]u64) catch return 1;
        if (@TypeOf(p) != *align(8) [0]u64) return 2;
        if (@TypeOf(p) == *[0]u64) return 3;
        return @intFromPtr(p) + p.len;
    }
}.start, 4088 };

pub const case_3128 = .{ struct {
    const Flags = packed struct {
        a: bool = false,
        b: bool = false,
        const none: Flags = .{};
    };
    fn get(f: Flags) u8 {
        return if (f.a) 30 else 12;
    }
    fn read(b: bool) u8 {
        return get(if (b) .{ .a = true } else .none);
    }
    pub fn start() u8 {
        return read(true) + read(false);
    }
}.start, 42 };

pub const case_3129 = .{ struct {
    const State = struct { saved: []const u8 };
    const Sink = struct { ctx: *anyopaque };
    fn put(sink: Sink, bytes: []u8, data: []const u8) void {
        const state: *State = @ptrCast(@alignCast(sink.ctx));
        bytes[0] = data[0] + 1;
        state.saved.ptr = bytes.ptr;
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

pub const case_3130 = .{ struct {
    fn read(comptime T: type) u8 {
        const U = union(enum) { a: T, b: bool };
        const V = union(enum) { a: T, b: bool };
        var u: U = .{ .a = 1 };
        var v: V = .{ .a = 1 };
        _ = .{ &u, &v };
        const x: u8 = switch (@TypeOf(v)) {
            U => 1,
            V => 2,
            else => 3,
        };
        const y: u8 = switch (@TypeOf(u)) {
            V => 1,
            U => 2,
            else => 3,
        };
        const z: u8 = switch (@TypeOf(u)) {
            V, u32 => 1,
            else => 3,
        };
        return x * 100 + y * 10 + z;
    }
    pub fn start() u8 {
        return if (read(u32) == read(u8)) read(u8) else 0;
    }
}.start, 223 };

pub const case_3131 = .{ struct {
    fn put(out: [][]u8, i: usize, x: []u8) void {
        out[i] = x;
    }
    const Ops = struct { put: *const fn ([][]u8, usize, []u8) void = put };
    pub fn start() u8 {
        const ops = Ops{};
        _ = ops;
        return 0;
    }
}.start, 0 };

pub const case_3132 = .{ struct {
    pub fn start() u8 {
        var x: u3 = 7;
        _ = &x;
        return ~x;
    }
}.start, 0 };

pub const case_3133 = .{ struct {
    const Field = struct { id: usize, T: type };
    const fields: []const Field = &.{
        .{ .id = 3, .T = u32 }, .{ .id = 1, .T = u8 }, .{ .id = 2, .T = u16 },
    };
    fn matches(a: usize, b: usize) bool {
        return a == b;
    }
    fn lookup(comptime fs: []const Field, comptime id: usize) usize {
        for (fs, 0..) |f, i| if (matches(f.id, id)) return i;
        @compileError("not found");
    }
    fn select(comptime fs: []const Field, comptime ids: []const usize) [ids.len]usize {
        var indexes: [ids.len]usize = undefined;
        for (ids, 0..) |id, i| indexes[i] = lookup(fs, id);
        return indexes;
    }
    fn pick(comptime fs: []const Field, comptime ids: []const usize) [ids.len]Field {
        var result: [ids.len]Field = undefined;
        const indexes = select(fs, ids);
        for (indexes, 0..) |idx, i| result[i] = fs[idx];
        return result;
    }
    fn run() u8 {
        @setEvalBranchQuota(2200);
        inline for (0..27) |_| {
            const a = pick(fields, &.{ 2, 1, 2, 3, 2, 1, 2, 3, 2, 1 });
            if (a[0].id != 2 or a[3].id != 3) return 0;
        }
        return 42;
    }
    pub fn start() u8 {
        return comptime run();
    }
}.start, 42 };

pub const case_3134 = .{ struct {
    const Wide = packed struct { lo: u64, hi: u8 };
    const Enabled = bool;
    const Weight = f32;
    const Pair = u128;
    const Tail = u7;
    fn read(w: Wide, ok: bool, n: f32, x: u128, tail: Tail) u8 {
        if (!ok or n != 1.5 or x != 0x10000000000000003 or w.lo != 17) return 0;
        return w.hi + tail;
    }
    fn apply(cb: *const fn (Wide, Enabled, Weight, Pair, u7) u8) u8 {
        const w = Wide{ .lo = 17, .hi = 73 };
        return cb(w, true, 1.5, 0x10000000000000003, 8);
    }
    pub fn start() u8 {
        return apply(read);
    }
}.start, 81 };

pub const case_3135 = .{ struct {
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
}.failingReturns, 42 };

pub const case_3136 = .{ struct {
    const Pixel = packed struct { a: u8, b: u8 };
    const Color = union(enum) { rgb: Pixel, none };
    const Opaque = struct { color: Color };
    const Pattern = union(enum) { none, solid: Opaque };
    const State = struct { pat: Pattern = .{ .solid = .{ .color = .{ .rgb = .{ .a = 40, .b = 2 } } } }, n: u8 };
    fn make() State {
        return .{ .n = 1 };
    }
    pub fn start() u8 {
        const s = make();
        return s.pat.solid.color.rgb.a + s.pat.solid.color.rgb.b;
    }
}.start, 42 };

pub const case_3137 = .{ struct {
    pub fn probe() u64 {
        const Child = packed struct { a: u64, b: u9 };
        const P = packed struct { lo: u61, child: Child, hi: u4 };
        var p: P = .{ .lo = 123, .child = .{ .a = 0x8123456789abcdef, .b = 420 }, .hi = 13 };
        const old = p.child;
        p.child = Child{ .a = 0, .b = 7 };
        if (p.lo != 123 or p.hi != 13 or p.child.a != 0 or p.child.b != 7) return 1;
        if (old.b != 420) return 2;
        return old.a;
    }
}.probe, 9305357566071262703 };

pub const case_3138 = .{ struct {
    fn read(v: @Vector(4, f32)) u8 {
        _, const a, _, const b = v;
        return @intFromFloat(a * 10 + b);
    }
    pub fn start() u8 {
        return read(.{ 1, 2.5, 3, 4 });
    }
}.start, 29 };

pub const case_3139 = .{ struct {
    const Entry = union(enum) { n: u32, no };
    const List = []const Entry;
    const Row = struct { extra: ?List = null };
    fn count(xs: anytype) u8 {
        if (xs) |items| return @intCast(items.len);
        return 42;
    }
    fn visit(rows: []const Row) u8 {
        for (rows) |r| return count(r.extra);
        return 2;
    }
    pub fn start() u8 {
        return visit(&.{.{}});
    }
}.start, 42 };

pub const case_3140 = .{ struct {
    const Buf = struct { data: []const u8, tag: u64 };
    const Box = struct { items: []Buf };
    const View = struct { items: []Item };
    const Item = struct { op: Op };
    const Op = union(enum) {
        const Payload = struct { data: []const u8 };
        a: Payload,
        b: Payload,
    };
    fn run(raw: *const anyopaque) u8 {
        const v: *const View = @ptrCast(@alignCast(raw));
        const item = &v.items[0];
        return read(item.op);
    }
    pub fn start() u8 {
        var bytes = [_]u8{ 19, 0 };
        var data = [_]Buf{.{ .data = &bytes, .tag = 1 }};
        const raw = Box{ .items = &data };
        bytes[1] = 121;
        return run(&raw);
    }
    fn read(op: Op) u8 {
        switch (op) {
            .a => |p| return p.data[0],
            .b => |*p| return p.data[1],
        }
    }
}.start, 121 };

pub const case_3141 = .{ struct {
    fn combine(xs: anytype) usize {
        return xs[0] + xs[1].len + xs[2];
    }
    fn reorder(xs: anytype) usize {
        return combine(.{ @field(xs, "10"), xs.@"1", @field(xs, "0") });
    }
    fn run(n: usize, s: []const u8) usize {
        return reorder(.{ n, s, 2, 3, 4, 5, 6, 7, 8, 9, 31 });
    }
    pub fn start() usize {
        return run(8, "abc");
    }
}.start, 42 };

pub const case_3142 = .{ struct {
    const S = extern struct { n: u16 };
    fn read(a: anytype, b: @TypeOf(a)) u16 {
        return a.n + b.n;
    }
    fn weak(p: *align(1) const S, q: *const S) u16 {
        return read(p, q);
    }
    pub fn start() u16 {
        const a = S{ .n = 13 };
        const b = S{ .n = 29 };
        return weak(&a, &b);
    }
}.start, 42 };

pub const case_3143 = .{ struct {
    fn View(comptime P: type) type {
        const info = @typeInfo(P).pointer;
        if (@alignOf(info.child) != 2) @compileError("wrong alignment");
        return @Pointer(.slice, info.attrs, u16, null);
    }
    fn view(items: anytype) View(@TypeOf(items)) {
        return items;
    }
    fn total() u8 {
        var data = [3]u16{ 2, 5, 11 };
        var sum: u8 = 0;
        for (1..4) |n| sum += @intCast(view(data[0..n]).len);
        return sum;
    }
    pub fn start() u8 {
        return comptime total();
    }
}.start, 6 };

pub const case_3144 = .{ struct {
    const Iter = struct {
        index: ?usize = 37,
        fn next(self: *Iter) void {
            self.index.? += 4;
        }
    };
    pub fn start() usize {
        var it: Iter = .{};
        it.next();
        return it.index.?;
    }
}.start, 41 };

pub const case_3145 = .{ struct {
    const Tag = enum { a, b, c };
    const Pair = struct { []const u8, Tag };
    inline fn score(comptime rows: anytype) u32 {
        return @intCast(rows[1][0].len + @backingInt(rows[0][1]));
    }
    pub fn probe() u32 {
        const rows = [_]Pair{ .{ "abc", .c }, .{ "x", .b } };
        return score(rows) + score([_]Pair{ .{ "q", .a }, .{ "four", .c } });
    }
}.probe, 7 };

pub const case_3146 = .{ struct {
    pub fn start() u8 {
        const a = View(u8){ .items = "ab" };
        const b = View(u16){ .items = &[_]u16{ 4, 513 } };
        const c = View(f32){ .items = &[_]f32{ 1.5, 2.5 } };
        const d = View(u3){ .items = &[_]u3{ 2, 7 } };
        if (b.items[1] != 513) return 0;
        if (c.items[1] != 2.5) return 1;
        if (d.items[1] != 7) return 2;
        return a.items[a.index];
    }
    fn View(comptime T: type) type {
        return struct { items: []const T, index: usize = 1 };
    }
}.start, 98 };

pub const case_3147 = .{ struct {
    const R = extern struct {
        tag: u8,
        data: u8 align(@max(@alignOf(?*anyopaque), 4)),
    };
    pub fn start() usize {
        return @offsetOf(R, "data") + @sizeOf(R);
    }
}.start, 24 };

pub const case_3148 = .{ struct {
    const R = struct { flag: bool = true, x: i8 = -3 };
    var a: R = .{ .x = -2 };
    var b: R = undefined;
    pub fn start() u8 {
        const x = &a.x;
        b = a;
        a = .{ .x = 11 };
        const first = x.*;
        a = .{};
        if (!a.flag) return 0;
        return @intCast(first + x.* + b.x);
    }
}.start, 6 };

pub const case_3149 = .{ struct {
    const Entry = struct { n: u8 };
    fn next(n: u8) error{Bad}!?Entry {
        if (n == 0) return error.Bad;
        if (n == 1) return null;
        return .{ .n = n };
    }
    fn get(n: u8) u8 {
        while (next(n) catch null) |e| return e.n;
        return 1;
    }
    pub fn start() u8 {
        return get(0) + get(1) + get(40);
    }
}.start, 42 };

pub const case_3150 = .{ struct {
    const Kind = enum {
        first,
        second,
        const Values = blk: {
            const n: u8 = 42;
            break :blk @Struct(.auto, null, &.{"count"}, &.{u8}, &.{.{ .default_value_ptr = &n }});
        };
    };
    pub fn probe() u8 {
        const v: Kind.Values = Kind.Values{};
        return @field(v, "count") - @field(Kind.Values{ .count = 7 }, "count");
    }
}.probe, 35 };

pub const case_3151 = .{ struct {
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
    const Float = f128;
}.start, 42 };

pub const case_3152 = .{ struct {
    const pair = U{ .pair = Point{ .x = 32, .y = 3 } };
    const Point = struct { x: i32, y: i32 };
    const U = union(enum) { empty, small: u8, pair: Point };
    const small = U{ .small = 13 };
    fn read(u: U) u8 {
        return switch (u) {
            U.pair => |pt| @intCast(pt.x - pt.y),
            U.small => |n| n,
            else => unreachable,
        };
    }
    pub fn start() u8 {
        return read(pair) + read(small);
    }
}.start, 42 };

pub const case_3153 = .{ struct {
    fn read(comptime Outer: type, comptime n: bool, comptime next: bool) u8 {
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
        return read(void, true, true) * 10 + read(void, true, false);
    }
}.start, 12 };

pub const case_3154 = .{ struct {
    fn get(T: type, xs: []u8, mode: u8) error{Bad}!T {
        if (mode == 0) return error.Bad;
        if (mode == 1) return null;
        var out: T = undefined;
        out = xs[1..];
        return out;
    }
    pub fn start() u8 {
        var xs = [_]u8{ 9, 17 };
        const opt = get(?[]u8, &xs, 2) catch return 1;
        opt.?[0] += 25;
        const none = get(?[]u8, &xs, 1) catch return 2;
        if (none != null) return 3;
        _ = get(?[]u8, &xs, 0) catch return xs[1];
        return 4;
    }
}.start, 42 };

pub const case_3155 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            const Self = @This();
            value: T,
            inline fn init(comptime n: T) Self {
                comptime {
                    const self = Self{ .value = n };
                    return self;
                }
            }
            fn get(self: Self) T {
                return self.value;
            }
        };
    }
    const B = Box(u8);
    const box: B = blk: {
        const n = 41;
        break :blk .init(n + 1);
    };
    pub fn start() u8 {
        return box.get();
    }
}.start, 42 };

pub const case_3156 = .{ struct {
    fn pick(a: i32, xs: anytype, b: i32) i32 {
        if (xs.len == 3) return a - b + xs[0] + xs[1] + 3;
        return a - b + xs[0] + xs[1] + 2;
    }
    fn pass(xs: anytype) i32 {
        return pick(20, xs, 3);
    }
    pub fn start() i32 {
        return pass(.{ @as(i16, -4), 6 });
    }
}.start, 21 };

pub const case_3157 = .{ struct {
    fn offset(x: i32) i32 {
        return x - 7;
    }
    const width: i16 = 7;
    const scale: i32 = 3;
    const left: i32 = @mod(offset(5) * scale, width);
    const right: i32 = @mod(offset(9) * scale, width);
    const remainder: i32 = @rem(offset(5) * scale, width);
    const quotient: i32 = @divFloor(-8, offset(10));
    pub fn start() u8 {
        if (left != 1) return 1;
        if (right != 6) return 2;
        if (remainder != -6) return 3;
        if (quotient != -3) return 4;
        return 0;
    }
}.start, 0 };

pub const case_3158 = .{ struct {
    const J = struct { x: u32, next: ?*J, list: []const u8 };
    fn get(p: *anyopaque) ?*J {
        return @ptrCast(@alignCast(p));
    }
    fn getc(p: *const anyopaque) ?*const J {
        return @ptrCast(@alignCast(p));
    }
    pub fn start() u8 {
        var j: J = .{ .x = 20, .next = null, .list = "ab" };
        const p = get(&j) orelse return 1;
        p.x += 20;
        const q = getc(&j) orelse return 2;
        return @intCast(q.x + q.list.len);
    }
}.start, 42 };

pub const case_3159 = .{ struct {
    const U = union(enum) { n: u8, skip };
    const Row = struct { value: U };
    fn make(n: u8) error{Bad}!U {
        if (n == 0) return error.Bad;
        return .{ .n = n };
    }
    fn apply(o: *Row, yes: bool, n: u8) error{Bad}!void {
        const other: U = .{ .n = 12 };
        o.value = if (yes) try make(n) else other;
    }
    pub fn start() u8 {
        var o = Row{ .value = .skip };
        apply(&o, true, 30) catch return 1;
        const n = o.value.n;
        apply(&o, false, 0) catch return 2;
        return n + o.value.n;
    }
}.start, 42 };

pub const case_3160 = .{ struct {
    const T = struct { call: *const fn (u8) u8 = two };
    const R = struct { ops: *const T };
    fn make() R {
        return .{ .ops = &.{ .call = two } };
    }
    fn defaults() R {
        return .{ .ops = &.{} };
    }
    pub fn start() u8 {
        const a = defaults().ops;
        const b = make();
        return b.ops.call(a.call(5));
    }
    fn two(x: u8) u8 {
        return x * 3;
    }
}.start, 45 };

pub const case_3161 = .{ struct {
    pub fn start() usize {
        const S = struct {
            var bytes: [1024]u8 = undefined;
            fn count() usize {
                return bytes.len;
            }
        };
        return comptime S.count();
    }
}.start, 1024 };

pub const case_3162 = .{ struct {
    pub fn read(rows: [*]const [*:0]const u8) u8 {
        return rows[1][0];
    }
    pub fn start() u8 {
        const rows = [2][*:0]const u8{ "a", "*" };
        return read(&rows);
    }
}.start, 42 };

pub const case_3163 = .{ struct {
    const S = struct {
        const Tag = enum(u8) { a = 5, b = 33 };
        const U = union(Tag) { a: u8, b: u8 };
        fn make(b: bool) U {
            if (b) return .{ .b = 42 };
            return .{ .a = 1 };
        }
    };
    pub fn start() u8 {
        return switch (S.make(true)) {
            .a => 0,
            .b => |n| n,
        };
    }
}.start, 42 };

pub const case_3164 = .{ struct {
    const Pair = struct { a: u8, b: u8 };
    const U = union { pair: Pair, other: u16 };
    fn update(rows: []U, i: usize) void {
        rows[i].pair = .{ .a = 17, .b = 25 };
    }
    pub fn start() u8 {
        var rows = [_]U{ .{ .other = 5 }, .{ .pair = .{ .a = 1, .b = 2 } } };
        update(&rows, 1);
        return rows[1].pair.a + rows[1].pair.b;
    }
}.start, 42 };

pub const case_3165 = .{ struct {
    const U = union(enum) {
        a: u8,
        b,
        pub fn read() void {}
    };
    inline fn check(comptime T: type, comptime name: []const u8) bool {
        if (!@hasDecl(T, name)) return false;
        if (@typeInfo(@TypeOf(@field(T, name))) != .@"fn") return false;
        return @hasField(T, "a") and !@hasField(T, name);
    }
    pub fn start() u8 {
        if (check(U, "a")) return 1;
        return if (check(U, "read")) 42 else 2;
    }
}.start, 42 };

pub const case_3166 = .{ struct {
    const VM = struct { rows: []const []const u32, total: u32 = 0 };
    fn item(vm: *VM, data: u32) anyerror!void {
        if (data < 10) {
            vm.total += data;
            return;
        }
        if (data < 20) return row(vm, data - 10);
        return fail(data);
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
    fn other(n: u32) anyerror!void {
        return if (n == 25) error.Unsupported else error.Other;
    }
    fn fail(n: u32) anyerror!void {
        var f: *const fn (u32) anyerror!void = &other;
        _ = &f;
        return f(n);
    }
}.inner, 32 };

pub const case_3167 = .{ struct {
    const Value = union(enum) { empty, text: []const u8 };
    fn read(n: anytype) !?Value {
        if (n == 0) return error.Bad;
        if (n == 1) return null;
        return .{ .text = "a*" };
    }
    fn pick(n: u8) !u8 {
        const v = try read(n) orelse return 7;
        return v.text[1];
    }
    pub fn start() u8 {
        if ((pick(0) catch 3) != 3) return 1;
        if ((pick(1) catch 3) != 7) return 2;
        return pick(2) catch 3;
    }
}.start, 42 };

pub const case_3168 = .{ struct {
    const A = extern struct { x: u8, y: u8 };
    const B = struct { x: u8, y: u8 };
    fn seed() A {
        return .{ .x = 1, .y = 30 };
    }
    fn make(comptime T: type) T {
        switch (@typeInfo(T)) {
            .@"struct" => |info| {
                var v: T = if (info.layout == .@"extern") seed() else undefined;
                v.x = 6;
                if (info.layout != .@"extern") v.y = 0;
                return v;
            },
            else => unreachable,
        }
    }
    pub fn start() u8 {
        const a = make(A);
        const b = make(B);
        return a.x + a.y + b.x + b.y;
    }
}.start, 42 };

pub const case_3169 = .{ struct {
    const S = struct { x: u8 };
    fn read(p: *const S) u8 {
        return p.x;
    }
    fn write(p: *S) void {
        p.x = 1;
    }
    pub fn start() u8 {
        var n: u8 = 7;
        const p = &S{ .x = n };
        n += 3;
        if (!@typeInfo(@TypeOf(p)).pointer.attrs.@"const") return 0;
        const copy = p.*;
        const q: *const S = &.{ .x = n };
        return copy.x + read(p) + read(&S{ .x = n }) + q.x + (&S{ .x = 2 }).x;
    }
}.start, 36 };

pub const case_3170 = .{ struct {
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
        return check(0) + check(1);
    }
}.start, 14 };

pub const case_3171 = .{ struct {
    fn count(ok: bool) error{Missing}!usize {
        if (!ok) return error.Missing;
        return 0x1234567800000025;
    }
    fn read(ok: bool) u8 {
        const value = count(ok);
        if (value) |n| return if (n == 0x1234567800000025) 37 else 1 else |err| return if (err == error.Missing) 5 else 2;
    }
    pub fn start() u8 {
        return read(true) + read(false);
    }
}.start, 42 };

pub const case_3172 = .{ struct {
    fn next(n: *u8) error{Bad}!?[]const u8 {
        n.* += 1;
        if (n.* == 1) return "";
        if (n.* == 2) return "ab";
        if (n.* == 3) return null;
        return error.Bad;
    }
    fn scan(seed: u8) !u8 {
        var n = seed;
        var sum: u8 = 0;
        while (try next(&n)) |part| {
            sum += 1;
            if (part.len == 2) sum += part[1] - 'a';
            if (part.len == 0) break;
        }
        return sum;
    }
    fn check(seed: u8) u8 {
        return scan(seed) catch |err| switch (err) {
            error.Bad => 39,
        };
    }
    pub fn start() u8 {
        return check(0) + check(3);
    }
}.start, 40 };

pub const case_3173 = .{ struct {
    fn f(x: i9) i64 {
        return x *% 2;
    }
    pub fn start() i64 {
        return f(-256);
    }
}.start, 0 };

pub const case_3174 = .{ struct {
    fn check(value: anytype) u8 {
        const v = value catch |e| return if (e == error.Bad) 5 else 0;
        return v.code;
    }
    fn run() u8 {
        const S = struct {
            const U = union(enum) { empty: void, code: u8 };
            fn choose(i: u8) !U {
                return switch (i) {
                    1 => U{ .empty = {} },
                    2 => U{ .code = 17 },
                    else => return error.Bad,
                };
            }
        };
        if (S.choose(1)) |v| {
            _ = v.empty;
        } else |e| switch (e) {
            error.Bad => return 0,
        }
        return check(S.choose(2)) + check(S.choose(3));
    }
    pub fn start() u8 {
        return run() + (comptime run());
    }
}.start, 44 };

pub const case_3175 = .{ struct {
    const Version = struct {
        pre: ?[]const u8 = null,
        build: ?[]const u8 = null,
    };
    fn parse(input: []const u8) Version {
        var v = Version{};
        if (v.pre != null) return v;
        v.pre = input[1..];
        v.build = input[input.len..];
        return v;
    }
    pub fn start() usize {
        var v = parse("-rc");
        const copy = v;
        v.pre = null;
        if (v.pre != null) return 1;
        const empty = copy.build orelse return 2;
        const pre = copy.pre orelse return 3;
        return pre[0] + pre.len + empty.len;
    }
}.start, 116 };

pub const case_3176 = .{ struct {
    comptime {
        const a: anyerror!u16 = 7;
        const b: comptime_int = a catch unreachable;
        if (b != 7) @compileError("bad payload");
    }
    pub fn start() u8 {
        return 0;
    }
}.start, 0 };

pub const case_3177 = .{ struct {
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
        z.bytes[1] = x.n + y.n;
    }
}.start, 42 };

pub const case_3178 = .{ struct {
    const Kind = union(enum) {
        c,
        num: u32,
        const eight: @This() = .{ .num = 9 };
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
}.start, 43 };

pub const case_3179 = .{ struct {
    fn Box(comptime T: type) type {
        const E = @Enum(noreturn, .exhaustive, &.{}, &.{});
        const U = @Union(.auto, E, &.{}, &.{}, &.{});
        return struct { n: T, x: ?U };
    }
    pub fn start() u8 {
        var x: @FieldType(Box(u8), "x") = null;
        x = null;
        const r: Box(u8) = .{ .n = 42, .x = x };
        return if (r.x == null and @sizeOf(Box(u8)) == 1 and @sizeOf(Box(u32)) == 4) r.n else 5;
    }
}.start, 42 };

pub const case_3180 = .{ struct {
    const Result = struct { value: u32 };
    fn read(n: u32) Result {
        while (true) switch (@as(u8, 1)) {
            0 => continue,
            else => return .{ .value = n + 3 },
        };
    }
    pub fn start() u32 {
        return read(39).value;
    }
}.start, 42 };

pub const case_3181 = .{ struct {
    const Pair = struct { x: u32, y: u32 };
    const Output = struct { pair: Pair };
    var calls: u32 = 0;
    fn make(n: u32) error{Stopped}!Output {
        return .{ .pair = pair: {
            if (n == 0) return error.Stopped;
            calls += 1;
            break :pair .{ .x = n, .y = calls };
        } };
    }
    pub fn start() u32 {
        const out = make(41) catch return 1;
        _ = make(0) catch return out.pair.x + out.pair.y * calls;
        return 2;
    }
}.start, 42 };

pub const case_3182 = .{ struct {
    fn matches(comptime T: type, xs: []const T, p: T) bool {
        return xs[0] != p and xs[1] == p;
    }
    fn check(xs: []const [*]u8, p: [*]u8) bool {
        return matches([*]u8, xs, p);
    }
    pub fn start() u8 {
        var bytes: [2]u8 = .{ 1, 2 };
        const xs: [2][*]u8 = .{ &bytes, bytes[1..].ptr };
        return @intFromBool(check(&xs, bytes[1..].ptr));
    }
}.start, 1 };

pub const case_3183 = .{ struct {
    const Item = struct { n: u8, text: ?[]const u8 };
    const Data = struct {
        const Payload = struct { item: Item };
    };
    const U = union { num: u8, data: Data.Payload };
    const R = struct { state: U };
    fn read(r: R, ptr: *R) u8 {
        ptr.* = .{ .state = U{ .num = 19 } };
        return r.state.data.item.n + r.state.data.item.text.?[0];
    }
    pub fn start() u8 {
        var r: R = .{ .state = U{ .data = .{ .item = .{ .n = 57, .text = "A" } } } };
        return read(r, &r);
    }
}.start, 122 };

pub const case_3184 = .{ struct {
    noinline fn addSize(comptime T: type, x: usize) usize {
        return x + @sizeOf(T);
    }
    pub fn start() usize {
        var sum: usize = 0;
        inline for (.{
            u8,
            u32,
            u8,
        }, 2..) |T, i| {
            const next = addSize(T, i);
            var term: usize = next;
            term *= i;
            sum += term;
        }
        return sum;
    }
}.start, 47 };

pub const case_3185 = .{ struct {
    fn probe(b: bool) u8 {
        const name = "New name?";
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
}.start, 72 };

pub const case_3186 = .{ struct {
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
        return call(.{@as(u64, 5)});
    }
}.start, 10 };

pub const case_3187 = .{ struct {
    fn view(p: [*]const u8) []const u8 {
        return p[0..1];
    }
    pub fn main() usize {
        return view("abc").len;
    }
}.main, 1 };

pub const case_3188 = .{ struct {
    pub fn start() u32 {
        return try f();
    }
    fn f() error{}!u32 {
        return 123;
    }
}.start, 123 };

pub const case_3189 = .{ struct {
    const allow = false;
    fn pick(use_first: bool, a: *u32, b: *u32) error{Empty}!*u32 {
        const ptr = if (use_first) a else if (allow) b else return error.Empty;
        return ptr;
    }
    pub fn start() u32 {
        var a: u32 = 42;
        var b: u32 = 17;
        const p = pick(true, &a, &b) catch return 9;
        return p.*;
    }
}.start, 42 };

pub const case_3190 = .{ struct {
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
        return call(.{@as(u64, 5)});
    }
}.start, 5 };

pub const case_3191 = .{ struct {
    var sink: ?*anyopaque = null;
    const Handle = struct { ctx: ?*anyopaque };
    fn use(args: anytype) u8 {
        return if (args[0].ctx != null) 42 else 0;
    }
    pub fn start() u8 {
        var n: u8 = 3;
        const handle = Handle{ .ctx = &n };
        return use(.{handle});
    }
}.start, 42 };

pub const case_3192 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            const Values = blk: {
                break :blk @Struct(.auto, null, &.{"x"}, &.{T}, &.{.{}});
            };
            pub fn read(v: Values) u16 {
                return v.x;
            }
        };
    }
    pub fn probe() u16 {
        const A = Box(u8);
        const B = Box(u16);
        return A.read(.{ .x = 2 }) + B.read(.{ .x = 300 });
    }
}.probe, 302 };

pub const case_3193 = .{ struct {
    fn check(comptime P: type) bool {
        return switch (@typeInfo(P)) {
            .@"struct", .@"enum", .@"union", .@"opaque" => @hasDecl(P, "inner_spec"),
            else => false,
        };
    }
    const Some = struct {
        pub const inner_spec = true;
    };
    const None = struct {};
    fn pick(comptime P: type) u8 {
        if (check(P)) return P.inner_spec;
        return 43;
    }
    pub fn start() u8 {
        if (!check(Some)) return 1;
        if (check(None)) return 2;
        if (check(u8)) return 3;
        return comptime pick(u8);
    }
}.start, 43 };

pub const case_3194 = .{ struct {
    const Pair = packed struct { lo: u8, hi: u8 };
    fn bytes(a: anytype) []u8 {
        const A = @typeInfo(@TypeOf(a)).pointer.child;
        const T = @typeInfo(A).array.child;
        const p: [*]u8 = @ptrCast(a);
        return p[0 .. a.len * @sizeOf(T)];
    }
    pub fn start() u8 {
        var x: Pair = undefined;
        var b = bytes(@as(*[1]Pair, &x));
        b[1] = 42;
        return x.hi;
    }
}.start, 42 };

pub const case_3195 = .{ struct {
    const Rule = union(enum) { reg: u8, none, expression: []const u8 };
    const Range = struct { start: usize, len: u8 };
    const Row = struct {
        offset: u64 = 17,
        rule: Rule = .none,
        columns: Range = .{ .start = undefined, .len = 25 },
    };
    const Vm = struct { current: Row, cached: ?Row };
    fn reset(vm: *Vm) void {
        vm.current = .{};
        vm.cached = null;
    }
    fn run(vm: *Vm) u8 {
        vm.cached = vm.current;
        if (vm.cached == null) return 1;
        reset(vm);
        if (vm.cached != null) return 2;
        return 0;
    }
    pub fn start() u8 {
        var vm: Vm = undefined;
        vm.current.offset = 91;
        vm.current.columns.start = 12;
        vm.current.columns.len = 3;
        vm.current.rule = .{ .reg = 8 };
        if (run(&vm) != 0) return 3;
        if (vm.current.rule != .none) return 4;
        return @as(u8, @intCast(vm.current.offset)) + vm.current.columns.len;
    }
}.start, 42 };

pub const case_3196 = .{ struct {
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
    const file: [4]u8 = .{ 7, 8, 9, 10 };
}.start, 17 };

pub const case_3197 = .{ struct {
    fn Page(comptime n: u8) type {
        return struct {
            pub const Row = struct { bytes: [n]u8 };
            pub const Reader = struct {
                pub fn read() Row {
                    return .{ .bytes = @splat(9) };
                }
            };
        };
    }
    const A = Page(3);
    pub fn start() u8 {
        const a = A.Reader.read();
        return a.bytes[2];
    }
}.start, 9 };

pub const case_3198 = .{ struct {
    inline fn alignment(comptime T: type) usize {
        return @alignOf(T);
    }
    fn Box(comptime T: type) type {
        return struct {
            result: T,
            fn wait(b: *@This()) T {
                if (alignment(T) != 2) unreachable;
                return b.result;
            }
        };
    }
    pub fn start() u8 {
        const T = @typeInfo(@TypeOf(work)).@"fn".return_type.?;
        var ok = Box(T){ .result = {} };
        ok.wait() catch return 2;
        var bad = Box(T){ .result = error.Z };
        bad.wait() catch |e| return if (e == error.Z) 42 else 3;
        return 4;
    }
    fn work() !void {
        return error.Z;
    }
}.start, 42 };

pub const case_3199 = .{ struct {
    fn first() !void {
        inline for (0..520) |_| {}
    }
    fn second() !void {
        inline for (0..520) |_| {}
    }
    fn walk(n: u8) anyerror!void {
        if (n != 0) try walk(n - 1);
        try first();
        try second();
    }
    pub fn start() u8 {
        walk(1) catch return 1;
        return 42;
    }
}.start, 42 };

pub const case_3200 = .{ struct {
    fn member(x: u8) bool {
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

pub const case_3201 = .{ struct {
    fn same(a: []const u8, b: []const u8) bool {
        return a.len == b.len;
    }
    const Row = struct { a: u8, bb: u8 };
    comptime {
        const names = @typeInfo(Row).@"struct".field_names;
        var hits: usize = 0;
        outer: for (names) |a| {
            for (names) |b| {
                hits += 1;
                if (same(a, b)) continue :outer;
            }
            hits += 100;
        }
        if (hits != 3) @compileError("wrong target");
    }
    pub fn start() u8 {
        return 42;
    }
}.start, 42 };

pub const case_3202 = .{ struct {
    const offset = 7;
    fn make(comptime n: u8) type {
        const c: u8 = n + offset;
        return struct {
            fn get() u8 {
                return c + n;
            }
        };
    }
    pub fn start() u8 {
        const c = 3;
        return make(2).get() * c + make(9).get();
    }
}.start, 58 };

pub const case_3203 = .{ struct {
    const unrelated = 9;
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

pub const case_3204 = .{ struct {
    fn probe(x: u8) error{ Busy, Full }!bool {
        if (x == 1) return error.Busy;
        return error.Full;
    }
    noinline fn grow(x: u8) error{ Busy, Full }!void {
        if (x == 0 or (try probe(x))) return;
    }
    fn check(x: u8) u8 {
        var failed = false;
        grow(x) catch |err| {
            if (err != error.Full) return 3;
            failed = true;
        };
        return if (failed) 2 else 1;
    }
    pub fn main() u8 {
        return check(0) * 100 + check(1) * 10 + check(2);
    }
}.main, 132 };

pub const case_3205 = .{ struct {
    fn KindOf(comptime T: type) type {
        _ = T;
        return enum(u2) { a, b };
    }
    const Outer = packed struct {
        field: Outer.Inner,
        comptime {
            if (@sizeOf(Outer) != 1) @compileError("bad size");
        }
        const Index = enum(u1) { a, b };
        const Inner = packed struct {
            tag: Inner.Tag,
            index: Index,
            payload: Inner.Payload,
            const Payload = packed union { a: u5, b: u5 };
            const Tag = KindOf(Inner.Payload);
        };
    };
    pub fn start() u8 {
        return @bitSizeOf(Outer);
    }
}.start, 8 };

pub const case_3206 = .{ struct {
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
            1 => null,
            else => b(),
        }) |m| return m.n;
        return 0;
    }
}.start, 50 };

pub const case_3207 = .{ struct {
    const Args = struct {
        pub const E = enum(u32) { _ };
        pub const sentinel = Opt(@as(Args.E, @fromBackingInt(@intCast(43))));
        pub fn Opt(comptime d: anytype) type {
            const VT = if (@TypeOf(d) == Args.E) Args.E else bool;
            return extern struct {
                pub const val: Args.E = d;
                value: VT,
            };
        }
    };
    fn get(comptime T: type) u8 {
        return @intCast(@backingInt(T.val));
    }
    pub fn start() u8 {
        return get(Args.sentinel);
    }
}.start, 43 };

pub const case_3208 = .{ struct {
    fn find(n: usize) error{UnknownField}!usize {
        var seen: usize = 0;
        inline for (0..3) |i| {
            seen += 1;
            if (i == n) break;
        } else {
            return error.UnknownField;
        }
        return seen;
    }
    pub fn start() usize {
        if ((find(0) catch return 1) != 1) return 2;
        if ((find(2) catch return 3) != 3) return 4;
        return find(3) catch |err| switch (err) {
            error.UnknownField => 42,
        };
    }
}.start, 42 };

pub const case_3209 = .{ struct {
    const Types = struct {
        const Reader = struct { n: usize };
    };
    const Context = struct { byte: u8, reader: Types.Reader, vec: [1][]u8 };
    const Streams = extern struct {
        len: u32,
        fn alignment() usize {
            return @alignOf(Context);
        }
    };
    pub fn start() usize {
        return Streams.alignment();
    }
}.start, 8 };

pub const case_3210 = .{ struct {
    const Writer = struct { bytes: []u8, end: usize };
    const Storage = union { x: u32, y: u32 };
    const Stream = struct { pad: []Storage, writer: *Writer };
    const Raw = struct { pad: []u32, writer: *Writer };
    fn reset(w: *Stream) void {
        w.writer.end = 42;
    }
    fn edit(raw: *anyopaque) void {
        const stream: *Stream = @ptrCast(@alignCast(raw));
        reset(stream);
    }
    pub fn start() usize {
        var bytes: [3]u8 = undefined;
        var writer: Writer = .{ .bytes = &bytes, .end = 9 };
        var pad = [_]u32{1};
        var stream: Raw = .{ .pad = &pad, .writer = &writer };
        edit(&stream);
        return writer.end;
    }
}.start, 42 };

pub const case_3211 = .{ struct {
    fn Grid(comptime n: usize) type {
        return struct {
            const Field = switch (n) {
                2 => enum { x, y },
                3 => enum { y, x, z },
                else => unreachable,
            };
            fn idx(comptime name: []const u8) u8 {
                return @backingInt(@field(Field, &.{name[0]}));
            }
        };
    }
    pub fn start() u8 {
        return 41 + Grid(2).idx("y") - Grid(3).idx("y");
    }
}.start, 42 };

pub const case_3212 = .{ struct {
    var trace: u16 = 0;
    fn mark(x: u8) u8 {
        trace = trace * 10 + x;
        return x;
    }
    pub fn main() u16 {
        const i = 2;
        const x = .{ mark(3), false, @as(u16, mark(7)), mark(1) }[i];
        return trace + x;
    }
}.main, 378 };

pub const case_3213 = .{ struct {
    const Item = union(enum) { a: u32, b: u8 };
    const Other = union(enum) { a: u32, b: u8 };
    fn Queue(Elem: type) type {
        return struct {
            bytes: []u8,
            pub fn init(buf: []Elem) @This() {
                return .{ .bytes = @ptrCast(buf) };
            }
        };
    }
    pub fn start() usize {
        var buf: [3]Item = undefined;
        const q: Queue(Item) = .init(&buf);
        q.bytes[23] = 18;
        const view: Queue(Item) = .init(&buf);
        return q.bytes.len + view.bytes[23];
    }
}.start, 42 };

pub const case_3214 = .{ struct {
    const Box = struct {
        pad: u8,
        flags: Flags,
        const Flags = packed struct(u8) {
            bits: u8,
            fn init(x: u8) Flags {
                return @bitCast(x);
            }
            fn value(self: Flags) u8 {
                return @bitCast(self);
            }
        };
    };
    fn set(arg: ?*Box, x: u8) u8 {
        if (arg) |box| {
            box.flags = .init(x);
            return box.flags.value() + box.pad;
        }
        return 0;
    }
    pub fn start() u8 {
        var box = Box{ .pad = 5, .flags = .{ .bits = 1 } };
        return set(&box, 37);
    }
}.start, 42 };

pub const case_3215 = .{ struct {
    const A = enum { big };
    fn F(comptime T: type, comptime alignment: ?A) type {
        if (alignment) |_| @compileError("bad");
        return struct {
            const Self = @This();
            val: T,
            fn init(n: T) error{Empty}!Self {
                if (n == 0) return error.Empty;
                return .{ .val = n };
            }
        };
    }
    fn read(n: u8) error{Empty}!u8 {
        var f: F(u8, null) = try .init(n);
        f.val += 1;
        return f.val;
    }
    pub fn start() u8 {
        return (read(37) catch 0) + (read(0) catch 4);
    }
}.start, 42 };

pub const case_3216 = .{ struct {
    fn get(xs: []u8, n: usize) ?[*]u8 {
        xs[0] += 1;
        if (n > xs.len) return null;
        return xs.ptr;
    }
    fn fill(xs: []u8, n: usize) error{Short}!void {
        const buf = (get(xs, n) orelse return error.Short)[0..n];
        buf[buf.len - 1] = 40;
    }
    pub fn start() u8 {
        var a = [_]u8{ 0, 1, 2 };
        fill(&a, 2) catch return 1;
        fill(&a, 4) catch return a[0] + a[1];
        return 3;
    }
}.start, 42 };

pub const case_3217 = .{ struct {
    const E = enum(i8) { a = 9, b = -2, c = 3 };
    fn swap(comptime T: type, items: []T) void {
        const tmp = items[0];
        items[0] = items[items.len - 1];
        items[items.len - 1] = tmp;
    }
    fn Select(comptime T: type) type {
        var values = @typeInfo(T).@"enum".field_values[0..3].*;
        const before = values;
        swap(comptime_int, values[1..]);
        if (values[0] != 9 or values[1] != 3 or values[2] != -2) @compileError("wrong swap");
        if (before[1] != -2 or before[2] != 3) @compileError("aliased copy");
        return u32;
    }
    pub fn start() usize {
        return @sizeOf(Select(E));
    }
}.start, 4 };

pub const case_3218 = .{ struct {
    const Ctx = struct {};
    const Lock = struct { state: u8 = 3 };
    fn Map(comptime V: type, comptime C: type) type {
        return struct {
            const Self = @This();
            const Table = Storage(V, C);
            table: Table,
            ctx: C,
            tag: u8,
            fn init() Self {
                return .{ .table = .empty, .ctx = undefined, .tag = 1 };
            }
            fn get(self: Self, key: u8) ?V {
                return self.table.lookup(key, self.ctx);
            }
        };
    }
    pub fn start() u8 {
        var m = Map(u8, Ctx).init();
        m.tag = 2;
        if (m.get(0) != null) return 1;
        return (m.get(5) orelse 0) + m.tag;
    }
    fn Storage(comptime V: type, comptime C: type) type {
        return struct {
            const Self = @This();
            const Entry = struct { n: V };
            ptr: ?[*]Entry = null,
            lock: Lock = .{},
            n: V,
            fn lookup(self: Self, key: u8, ctx: C) ?V {
                return self.adapted(key, ctx);
            }
            fn adapted(self: Self, key: anytype, ctx: anytype) ?V {
                _ = ctx;
                if (key == 0) return null;
                return self.n + self.lock.state;
            }
            const empty: Self = .{ .ptr = null, .n = 11 };
        };
    }
}.start, 16 };

pub const case_3219 = .{ struct {
    fn result(ok: bool) u8 {
        return @intFromBool(!ok);
    }
    fn check(x: u65, y: i128) u8 {
        return result(x != -123 and -123 <= x and !(x < -123) and
            y < 1 << 127 and (1 << 127) > y and !(y == 1 << 127));
    }
    pub fn start() u8 {
        return check(0, (1 << 127) - 1);
    }
}.start, 0 };

pub const case_3220 = .{ struct {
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
    const other = .sky;
}.start, 47 };

pub const case_3221 = .{ struct {
    fn Fields(comptime T: type) type {
        return struct {
            const Elem = switch (@typeInfo(T)) {
                .@"struct" => T,
                .@"union" => |u| struct {
                    const Tag = u.tag_type.?;
                    tags: Tag,
                    data: u32,
                },
                else => unreachable,
            };
            fn count() usize {
                return len(Elem);
            }
        };
    }
    fn len(comptime T: type) usize {
        return @typeInfo(T).@"struct".field_names.len;
    }
    pub fn start() usize {
        return Fields(union(enum) { a: u8, b: u32, c: void }).count();
    }
}.start, 2 };

pub const case_3222 = .{ struct {
    fn make() !u8 {
        return 42;
    }
    pub fn start() u8 {
        return make() catch 0;
    }
}.start, 42 };

pub const case_3223 = .{ struct {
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
        saved = @intFromPtr(h.ptr);
    }
    pub fn start() usize {
        const data = [_]u8{ 7, 38, 5 };
        const one: usize = 1;
        const h = Handle{ .ctx = null, .ptr = &one };
        run(read, .{ h, &data });
        return total;
    }
}.start, 42 };

pub const case_3224 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            const View = struct { items: []T };
            fn count(items: []T, _: anytype) usize {
                const view = View{ .items = items };
                return view.items.len;
            }
            inline fn size(comptime n: usize) usize {
                comptime {
                    var items: [n]T = undefined;
                    return count(&items, n);
                }
            }
        };
    }
    pub fn start() usize {
        return Box(void).size(42);
    }
}.start, 42 };

pub const case_3225 = .{ struct {
    fn same(x: anytype, y: anytype) bool {
        return @TypeOf(x) == @TypeOf(y);
    }
    pub fn start() u8 {
        return @intFromBool(same(.{true}, .{7}));
    }
}.start, 0 };

pub const case_3226 = .{ struct {
    const View = struct { bytes: []const u8 };
    fn read(comptime absent: u8, v: ?View) u8 {
        const view = v orelse return absent;
        return view.bytes[1];
    }
    fn forward(v: ?View) u8 {
        return read(5, v);
    }
    pub fn entry() u8 {
        const view = View{ .bytes = "a%" };
        return forward(view) + forward(null);
    }
}.entry, 42 };

pub const case_3227 = .{ struct {
    const Types = struct {
        const Value = struct { n: i96 };
    };
    const Choice = union(enum) { low, value: Types.Value, high };
    const Options = struct { choice: Choice };
    const R = struct { n: u8 };
    var trace: u32 = 0;
    fn make(n: u8) R {
        trace = trace * 10 + n;
        return .{ .n = n };
    }
    fn fromWide(n: i96) R {
        return make(@intCast(n - 0x10000000000000000));
    }
    fn pick(choice: Choice) R {
        return switch (choice) {
            .high => make(9),
            .low => make(2),
            .value => |v| fromWide(v.n),
        };
    }
    fn run(opts: Options) u8 {
        return pick(opts.choice).n;
    }
    pub fn start() u8 {
        if (run(.{ .choice = .low }) != 2) return 1;
        if (run(.{ .choice = .{ .value = .{ .n = 0x10000000000000005 } } }) != 5) return 2;
        if (run(.{ .choice = .high }) != 9) return 3;
        return if (trace == 259) 42 else 4;
    }
}.start, 42 };

pub const case_3228 = .{ struct {
    pub fn start() u8 {
        comptime var bytes align(2) = [_]u8{ 1, 2, 3, 4, 5, 6 };
        const S = extern struct { x: u32 align(2), z: u8 };
        comptime var p = @as(*S, @ptrCast(&bytes));
        const q = &p.z;
        const old = q.*;
        q.* = 37;
        return bytes[4] + old;
    }
}.start, 42 };

pub const case_3229 = .{ struct {
    const Item = struct { n: u8 };
    fn get(p: *const Item) u8 {
        return p.n;
    }
    fn sum(items: []const *const Item) u8 {
        var total: u8 = 0;
        for (items) |p| total += get(p);
        return total;
    }
    pub fn start() u8 {
        return sum(&.{ &.{ .n = 13 }, &.{ .n = 29 } });
    }
}.start, 42 };

pub const case_3230 = .{ struct {
    const Pair = packed struct { a: u7, b: u8 };
    const Word = packed struct { lo: u5, pair: Pair, hi: u4 };
    pub fn probe() u32 {
        var word: Word = @bitCast(@as(u24, 0xaffff3));
        const pair: *align(2:5:4) Pair = &word.pair;
        pair.* = .{ .a = 9, .b = 0x52 };
        pair.b += 1;
        const read: *align(1:5:4) const Pair = pair;
        if (@TypeOf(&read.b) != *align(1:12:4) const u8 or read.b != 0x53) return 0;
        return @as(u24, @bitCast(word));
    }
}.probe, 10826035 };

pub const case_3231 = .{ struct {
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
    const T = Small.A;
    pub fn start() u8 {
        return @sizeOf(T) * 10 + @sizeOf(Large.A);
    }
}.start, 35 };

pub const case_3232 = .{ struct {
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
        const args = .{Wrap{ .view = x.view() }};
        take(args);
        return saved;
    }
    noinline fn consume(words: []usize) void {
        saved = words[1];
    }
}.start, 42 };

pub const case_3233 = .{ struct {
    const Page = struct {
        const width = 3;
        const Options = struct { line: ?[width]u8 = null };
        fn read(title: []const u8, options: Options) u8 {
            if (title.len != 4) return 0;
            if (options.line) |line| return line[2];
            return 0;
        }
    };
    pub fn start() u8 {
        return Page.read(card.name, .{ .line = card.text.* });
    }
    const Card = struct { name: []const u8, text: *const [Page.width]u8 };
    const card = Card{ .name = "card", .text = "ab!" };
}.start, 33 };

pub const case_3234 = .{ struct {
    const text = "xAZ";
    const end = 2;
    pub fn probe() usize {
        const part = comptime blk: {
            const b = text;
            break :blk b[1..end];
        };
        const a = "!" ++ part;
        const b = part ++ "?";
        return a.len + a[1] + b[b.len - 2];
    }
}.probe, 132 };

pub const case_3235 = .{ struct {
    const Mode = enum { high, low };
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
}.start, 60 };

pub const case_3236 = .{ struct {
    var events: u8 = 0;
    fn mark(id: u8) void {
        errdefer events = 0;
        events = events * 4 + id;
    }
    fn work(ok: bool, limit: u8) !u8 {
        defer {
            mark(1);
        }
        errdefer {
            mark(2);
        }
        defer {
            var i: u8 = 0;
            while (i < limit) : (i += 1) {
                if (i < 2) continue;
                if (i == 3) break;
            }
            mark(i);
        }
        return if (ok) events else error.Bad;
    }
    pub fn start() u8 {
        var offset: u8 = 1;
        const n = work(false, 7) catch |err| recover: {
            if (err != error.Bad) return 0;
            offset = 10;
            break :recover 2;
        };
        return events + n + offset;
    }
}.start, 69 };

pub const case_3237 = .{ struct {
    const Format = enum(u8) { a = 1, b = 2, c = 4, d = 8 };
    fn pick(opt: ?Format, n: u8) u8 {
        const fallback = .d;
        const f: Format = opt orelse blk: {
            if (n == 0) {
                break :blk .a;
            } else if (n == 1) {
                break :blk .b;
            } else if (n == 2) {
                break :blk .c;
            } else {
                break :blk fallback;
            }
        };
        return @backingInt(f);
    }
    pub fn start() u8 {
        return pick(null, 0) + pick(null, 1) * 2 + pick(null, 2) * 3 + pick(null, 3) * 4 + pick(.b, 0);
    }
}.start, 51 };

pub const case_3238 = .{ struct {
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
}.nothingContinues, 1121 };

pub const case_3239 = .{ struct {
    const unrelated = 123;
    fn Box(comptime T: type) type {
        return struct {
            data: *const Data,
            const Data = struct {
                pad: u64 = 0,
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

pub const case_3240 = .{ struct {
    const Event = union(enum) { key: u32, ready };
    fn Queue(comptime T: type, comptime n: usize) type {
        return struct { buf: [n]T = undefined, closed: ?anyerror = null };
    }
    pub fn start() usize {
        const q: Queue(Event, 3) = .{};
        return if (q.closed == null) @sizeOf(@TypeOf(q)) else 0;
    }
}.start, 28 };

pub const case_3241 = .{ struct {
    fn Page(comptime size: usize) type {
        return struct {
            const width = size;
            pub const Row = struct {
                base: u8,
                pub fn make() Row {
                    return .{ .base = 5 };
                }
                fn read(comptime n: usize, data: ?[n]u8) u8 {
                    if (data) |bytes| return bytes[2];
                    return 12;
                }
                pub fn forward(self: Row, data: ?[width]u8) u8 {
                    return self.base + read(width, data);
                }
            };
        };
    }
    const Small = Page(3);
    pub fn start() u8 {
        const row = Small.Row.make();
        return row.forward(null) + row.forward(.{ 1, 2, 20 });
    }
}.start, 42 };

pub const case_3242 = .{ struct {
    const Token = union(enum) { str: []const u8, end };
    fn next(b: bool) error{Bad}!Token {
        if (b) return .{ .str = "abc" };
        return error.Bad;
    }
    fn read(b: bool, clear: bool) error{Bad}!usize {
        var tok: ?Token = try next(b);
        const old = tok.?;
        if (clear) tok = null;
        if (tok == null) return old.str.len;
        return tok.?.str.len + 10;
    }
    pub fn start() usize {
        if ((read(true, true) catch return 1) != 3) return 2;
        if ((read(false, false) catch 42) != 42) return 3;
        return read(true, false) catch 4;
    }
}.start, 13 };

pub const case_3243 = .{ struct {
    const std = @import("std");
    const b = @import("builtin");
    fn inner(comptime cpu: std.Target.Cpu) u8 {
        if (!cpu.arch.isX86() or cpu.arch != .x86_64) return 1;
        if (cpu.has(.x86, .avx2)) return 2;
        if (cpu.hasAny(.x86, &.{ .prefer_256_bit, .avx2 })) return 3;
        if (!cpu.hasAll(.x86, &.{ .mmx, .sse2 })) return 4;
        if (!cpu.hasAny(.x86, &.{ .avx2, .sse2 })) return 6;
        if (cpu.hasAll(.x86, &.{ .sse2, .avx2 })) return 7;
        return if (cpu.has(.x86, .sse4_2)) 42 else 5;
    }
    fn outer(comptime x: std.Target.Cpu) u8 {
        return inner(x);
    }
    pub fn answer() u8 {
        return comptime outer(b.cpu);
    }
}.answer, 5 };

pub const case_3244 = .{ struct {
    const Math = struct {
        fn Shift(comptime T: type) type {
            const bits: u16 = @typeInfo(T).int.bits;
            const count = 16 - @clz(bits - 1);
            return @Int(.unsigned, count);
        }
    };
    fn shift(x: anytype, y: Math.Shift(@TypeOf(x))) @TypeOf(x) {
        return x <<| y;
    }
    pub fn start() u8 {
        return @truncate(shift(@as(u128, 3), 127));
    }
}.start, 255 };

pub const case_3245 = .{ struct {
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
        b[0] = h.n;
        b[1] = 5;
    }
}.start, 42 };

pub const case_3246 = .{ struct {
    fn scan(n: u8) u8 {
        const x = found: {
            var i = n;
            while (true) {
                if (i > 4) {
                    i -= 1;
                    continue;
                }
                break :found i + 7;
            }
        };
        return x + 2;
    }
    pub fn start() u8 {
        if (scan(6) != 13) return 1;
        return scan(2);
    }
}.start, 11 };

pub const case_3247 = .{ struct {
    inline fn pair(a: anytype, b: anytype) u8 {
        return inner(@TypeOf(a, b), a, b);
    }
    fn inner(comptime T: type, a: T, b: T) u8 {
        if (@typeInfo(T).array.child != @TypeOf(a[0])) return 0;
        return a[0][1] + b[1][0];
    }
    pub fn start() u8 {
        const a = [2][2]u8{ .{ 1, 7 }, .{ 2, 3 } };
        const b = [2][2]u8{ .{ 4, 5 }, .{ 35, 6 } };
        return pair(a, b);
    }
}.start, 42 };

pub const case_3248 = .{ struct {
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
        return width(u0, u0) catch 42;
    }
}.start, 1 };

pub const case_3249 = .{ struct {
    const Part = struct {
        pub const Name = struct {
            bytes: [4]u8,
            pub fn fromSlice(text: []const u8) Name {
                var result: Name = undefined;
                @memcpy(result.bytes[0..text.len], text);
                return result;
            }
        };
    };
    pub fn start() u8 {
        const a = Part.Name.fromSlice("abc*");
        return a.bytes[3];
    }
}.start, 42 };

pub const case_3250 = .{ struct {
    fn count(items: anytype) usize {
        const info = @typeInfo(@TypeOf(items)).pointer;
        return if (info.size == .slice) items.len else 0;
    }
    fn List(comptime T: type) type {
        return struct {
            const Slice = []T;
            items: Slice,
            fn reset(self: *@This(), buf: anytype) void {
                self.items.ptr = buf.ptr;
            }
            fn at(self: *@This(), i: usize) *T {
                return &self.items[i];
            }
            fn init(buf: []u8) @This() {
                return .{ .items = @ptrCast(buf) };
            }
        };
    }
    pub fn start() u8 {
        const Flag = packed struct(u8) { x: bool, y: bool, spare: u6 };
        var flags = [_]u8{ 1, 2 };
        var list = List(Flag).init(&flags);
        var other = [_]u8{ 2, 1 };
        const replacement = List(Flag).init(&other);
        list.reset(replacement.items);
        var n: u8 = 0;
        for (0..count(list.items)) |i| {
            if (list.items[i].y and !list.at(i).x) n += @intCast(i + 42);
        }
        return n;
    }
}.start, 42 };

pub const case_3251 = .{ struct {
    fn Make(comptime T: type, comptime seed: T, comptime flip: bool) type {
        return struct {
            const table = fill: {
                var a: [7]T = undefined;
                for (&a, 0..) |*p, i| {
                    var n: T = i;
                    if (flip) {
                        n ^= seed;
                    } else {
                        n += seed;
                    }
                    p.* = n;
                }
                break :fill a;
            };
            fn get(i: u8) T {
                return table[i];
            }
        };
    }
    const X = Make(u8, 7, true);
    const Y = Make(u8, 7, false);
    pub fn main() u8 {
        return X.get(3) + Y.get(5);
    }
}.main, 16 };

pub const case_3252 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            values: [2]T,
            pub fn get(self: @This(), i: usize) T {
                return self.values[i];
            }
        };
    }
    const Item = struct { n: u32 };
    const all = blk: {
        var ac: Table(Item) = undefined;
        ac.values[0] = .{ .n = 13 };
        ac.values[1] = .{ .n = 42 };
        break :blk ac;
    };
    pub fn start() u32 {
        return all.get(1).n;
    }
}.start, 42 };

pub const case_3253 = .{ struct {
    fn Box(comptime V: type) type {
        return struct {
            const Inner = struct { vals: [*]const V, n: u8 };
            inner: *const Inner,
            inline fn make() @This() {
                comptime {
                    const names = @typeInfo(V).@"enum".field_names;
                    var work: [names.len]V = undefined;
                    for (&work, @typeInfo(V).@"enum".field_values) |*x, i| x.* = @fromBackingInt(@intCast(i));
                    const final = work;
                    var result: @This() = undefined;
                    result.inner = &.{ .vals = &final, .n = 7 };
                    return result;
                }
            }
        };
    }
    pub fn start() u8 {
        const E = @Enum(u8, .exhaustive, &.{"red"}, &.{5});
        const x = Box(E).make();
        return x.inner.n + @as(u8, @backingInt(x.inner.vals[0]));
    }
}.start, 12 };

pub const case_3254 = .{ struct {
    const Item = struct { n: u8 };
    const Row = struct { item: ?Item };
    fn read(args: anytype) u8 {
        if (args[0]) |item| return item.n;
        if (args[1]) |item| return item.n + 2;
        return 0;
    }
    fn check(ok: bool) error{Missing}!void {
        if (!ok) return error.Missing;
    }
    fn run(a: Row, b: Row) u8 {
        check(a.item != null) catch return read(.{ a.item, b.item });
        return 1;
    }
    pub fn start() u8 {
        return run(.{ .item = null }, .{ .item = .{ .n = 40 } });
    }
}.start, 42 };

pub const case_3255 = .{ struct {
    const Kind = enum(u8) { low = 3, high = 45 };
    const Choice = union(enum) { kind: Kind, T: type };
    const Row = struct { choice: Choice };
    fn make(comptime choice: Choice) Row {
        return Row{ .choice = choice };
    }
    const Table = struct {
        const rows = .{ .x = make(.{ .kind = .low }), .y = make(.{ .kind = .high }) };
    };
    fn read(comptime T: type, comptime name: []const u8) u8 {
        const row: Row = @field(T.rows, name);
        return @backingInt(row.choice.kind);
    }
    pub fn start() u8 {
        return read(Table, "y");
    }
}.start, 45 };

pub const case_3256 = .{ struct {
    pub fn main() u16 {
        const R = struct { a: [2][3]u16 };
        var rows = [_][3]u16{ .{ 1, 2, 3 }, [3]u16{ 4, 5, 6 } };
        const r = R{ .a = rows };
        rows[1][2] = 9;
        return r.a[0][1] * 10 + r.a[1][2];
    }
}.main, 26 };

pub const case_3257 = .{ struct {
    const a = [_]u8{1} ++ [_]u8{2};
    pub fn start() usize {
        return @sizeOf(@TypeOf(a));
    }
}.start, 2 };

pub const case_3258 = .{ struct {
    const Data = struct { state: enum { unused, ready }, n: u8 };
    const Buffer = struct {
        n: u8,
        bufs: [3][8]u8,
        vecs: [3][1][]u8,
        data: [3]Data,
    };
    fn run(b: *Buffer) u8 {
        for (&b.vecs, &b.bufs, 0..) |*vec, *buf, i| {
            vec.* = .{buf[i..]};
            buf[i] = @intCast(i + 5);
        }
        b.vecs[1][0][1] = 9;
        return b.bufs[1][2] + b.vecs[2][0][0] + @as(u8, @intCast(b.vecs[1][0].len + b.vecs[2][0].len));
    }
    pub fn start() u8 {
        var b: Buffer = undefined;
        b.bufs[1][2] = 13;
        b.n = 0;
        b.vecs[0][0] = &.{};
        return run(&b) + 13;
    }
}.start, 42 };

pub const case_3259 = .{ struct {
    const Long = struct { bytes: [4]u8, port: u32 };
    const Address = union(enum) { short: u16, long: Long };
    const Socket = struct {
        handle: Handle,
        address: Address,
        const Handle = i32;
    };
    pub fn start() u8 {
        return @sizeOf(Socket) + @offsetOf(Socket, "address");
    }
}.start, 20 };

pub const case_3260 = .{ struct {
    const first = false;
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
}.start, 8 };

pub const case_3261 = .{ struct {
    pub fn start() u32 {
        const Ops = struct {
            const Table = struct { (fn () u32), (fn (u32) u32) };
            fn seed() u32 {
                return 19;
            }
            fn twice(n: u32) u32 {
                return n * 2;
            }
            const ops: Table = .{ seed, twice };
        };
        const n = Ops.ops[0]();
        return Ops.ops[1](n + 2);
    }
}.start, 42 };

pub const case_3262 = .{ struct {
    var freed: u32 = 0;
    fn look(n: u32) error{ Canceled, Missing }!?u32 {
        if (n == 1) return error.Canceled;
        if (n == 2) return error.Missing;
        return if (n == 3) null else n;
    }
    fn path(n: u32, user: bool) error{Canceled}!u32 {
        fallback: {
            const env: u32, var owned: bool = opt: {
                if (n > 9) break :opt .{ n, false };
                if (!user) break :fallback;
                const env = look(n) catch |err| switch (err) {
                    error.Canceled => |e| return e,
                    else => break :fallback,
                } orelse break :fallback;
                break :opt .{ env, true };
            };
            defer if (owned) {
                freed += 1;
            };
            if (env == 5) {
                owned = false;
                return 50;
            }
            return env;
        }
        return 100;
    }
    fn code(n: u32, user: bool) u32 {
        return path(n, user) catch 7;
    }
    pub fn start() u8 {
        const sum = code(4, true) + code(1, true) + code(2, true);
        return if (sum == 111 and freed == 1) 42 else 1;
    }
}.start, 42 };

pub const case_3263 = .{ struct {
    const Model = struct { n: u8 };
    const Data = struct {
        const alpha: Model = .{ .n = 17 };
        const beta: Model = .{ .n = 25 };
    };
    fn read(k: u8, b: bool) u8 {
        if (select(k, b)) |m| return m.n;
        return 0;
    }
    pub fn start() u8 {
        return read(1, true) + read(2, false) + read(3, false);
    }
    fn select(k: u8, b: bool) ?*const Model {
        return switch (k) {
            1 => &Data.alpha,
            2 => if (b) &Data.alpha else &Data.beta,
            else => null,
        };
    }
}.start, 42 };

pub const case_3264 = .{ struct {
    pub fn main() u32 {
        const xs: []const u8 = "abcdef";
        const p: [*]align(1) const u32 = @ptrCast(xs);
        return p[0];
    }
}.main, 1684234849 };

pub const case_3265 = .{ struct {
    pub fn start() u8 {
        var a: u8 = undefined;
        var b: u32 = undefined;
        _ = &a;
        _ = &b;
        if (@TypeOf(a, b) != u32) return 1;
        if (@TypeOf(@as([*c]u16, null).*) != u16) return 2;
        if (@TypeOf(&@as([*c]const u16, null).*) != *const u16) return 3;
        return 4;
    }
}.start, 4 };

pub const case_3266 = .{ struct {
    inline fn combine(comptime V: type, x: V) @typeInfo(V).vector.child {
        return @reduce(.Xor, x);
    }
    fn check(comptime V: type, comptime input: V, expected: @typeInfo(V).vector.child) bool {
        const folded = comptime combine(V, input);
        return folded == expected and combine(V, input) == expected;
    }
    pub fn main() u8 {
        if (!check(@Vector(3, bool), .{ false, true, false }, true)) return 1;
        if (!check(@Vector(3, bool), .{ true, false, true }, false)) return 2;
        if (!check(@Vector(3, i8), .{ -8, 5, 2 }, -1)) return 3;
        return 42;
    }
}.main, 42 };

pub const case_3267 = .{ struct {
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
        const bytes: []u8 = @ptrCast(&words);
        return @intFromBool(words[1] == 0 and words[2] == 42 and bytes[24] == 1);
    }
}.start, 1 };

pub const case_3268 = .{ struct {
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
        const args = .{x.handle()} ++ extra;
        @call(.auto, take, args);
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

pub const case_3269 = .{ struct {
    const unused = 123;
    fn sum(n: u8) u32 {
        var a = n;
        var b: u16 = 11;
        var c: u32 = 1000;
        if (n != 0) {
            a += 1;
            b += a;
            c += b;
        }
        return c + b + a;
    }
    pub fn answer() u32 {
        return sum(1);
    }
}.answer, 1028 };

pub const case_3270 = .{ struct {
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
        return dst;
    }
}.main, 42 };

pub const case_3271 = .{ struct {
    const Ast = struct {
        const Index = u32;
    };
    fn Box(comptime T: type) type {
        return struct {
            data: []T,
            const Result = struct { ptr: *T };
            fn first(self: @This()) Result {
                return .{ .ptr = &self.data[0] };
            }
        };
    }
    pub fn start() u32 {
        const Node = struct { x: Ast.Index, next: ?*@This() };
        var data = [_]Node{.{ .x = 42, .next = null }};
        const b: Box(Node) = .{ .data = &data };
        return b.first().ptr.x;
    }
}.start, 42 };

pub const case_3272 = .{ struct {
    const Buf = struct { p: []const u8, opt: ?*const u32 = null, n: u32 };
    const Lst = struct { items: [][]const u8, cap: usize };
    const T = struct { a: Buf, b: Lst, k: u32 };
    var store: [512]u8 align(16) = undefined;
    fn mk(comptime E: type, n: usize) []E {
        const p: [*]align(@alignOf(E)) E = @ptrCast(@alignCast(raw()));
        return p[0..n];
    }
    fn raw() [*]u8 {
        return &store;
    }
    pub fn start() u8 {
        var names = [_][]const u8{ "ab", "cde" };
        const v: u32 = 9;
        const s = mk(T, 2);
        for (s, 0..) |*x, i| x.* = .{ .a = .{ .p = "xyz", .opt = &v, .n = @intCast(i) }, .b = .{ .items = names[i..], .cap = 4 }, .k = 7 };
        const r = s[1];
        return @intCast(r.a.p.len + r.a.opt.?.* + r.a.n + r.b.items[0].len + r.b.items.len + s[0].b.items.len + s[0].k + r.k + r.b.cap + 5);
    }
}.start, 42 };

pub const case_3273 = .{ struct {
    fn h(s: []const u8) u64 {
        return @call(.always_inline, g, .{ s, 9 });
    }
    fn g(s: []const u8, seed: u64) u64 {
        var r = seed;
        const rest = s.len & 7;
        if (rest > 0) {
            var k: u64 = 0;
            @memcpy(@as([*]u8, @ptrCast(&k))[0..rest], s[0..]);
            r ^= k;
            r *%= 0x9e37;
        }
        return r;
    }
    const t = blk: {
        var x: [255]u8 = undefined;
        for (&x, 0..) |*p, i| p.* = @truncate(h(&.{ i, i, i }) | 1);
        break :blk x;
    };
    pub fn start() u8 {
        var n: u8 = 5;
        _ = &n;
        const a: u64 = n;
        if (t[n] != @as(u8, @truncate(((9 ^ (a | a << 8 | a << 16)) *% 0x9e37) | 1))) return 1;
        return 42;
    }
}.start, 42 };

pub const case_3274 = .{ struct {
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
}.valuedOk, 401 };

pub const case_3275 = .{ struct {
    const V = @Vector(4, u32);
    pub fn start() u32 {
        const x: V = .{ 3, 5, 7, 11 };
        return read(&x);
    }
    fn read(x: *const V) u32 {
        return x.*[2];
    }
}.start, 7 };

pub const case_3276 = .{ struct {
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
}.wideReturns, 13 };

pub const case_3277 = .{ struct {
    const xs = [_]u16{ 11, 502 };
    fn get() []const u16 {
        return &xs;
    }
    pub fn main() usize {
        return get()[1];
    }
}.main, 502 };

pub const case_3278 = .{ struct {
    const Dep = struct { n: usize };
    const Row = struct { value: *Dep, flag: ?u8 };
    fn entries(bytes: [*]align(8) u8, n: usize) []Row {
        const ptr: [*]Row = @ptrCast(bytes);
        return ptr[0..n];
    }
    pub fn start() usize {
        var buf: [64]u8 align(8) = undefined;
        const rows = entries(&buf, 2);
        return @intFromPtr(rows.ptr + 1) - @intFromPtr(rows.ptr);
    }
}.start, 16 };

pub const case_3279 = .{ struct {
    fn top(x: u32) !void {
        if (x == 0) return error.A;
        other(x - 1) catch |err| return err;
    }
    fn other(x: u32) anyerror!void {
        if (x == 1) return error.B;
        top(x) catch |err| return if (err == error.A) error.C else err;
    }
    pub fn start() u32 {
        top(1) catch |err| return switch (err) {
            error.C => 7,
            else => 8,
        };
        return 0;
    }
}.start, 7 };

pub const case_3280 = .{ struct {
    noinline fn read(comptime T: type, v: T) u8 {
        const a: u80 = @bitCast(v[0]);
        const b: u80 = @bitCast(v[2]);
        if (a != 0x80000000000000000000) return 1;
        if (b != 0x3fff8000000000000001) return 2;
        return 42;
    }
    fn forward(comptime T: type, v: T) u8 {
        return read(T, v);
    }
    inline fn identity(comptime T: type, x: T) T {
        return x;
    }
    fn known(comptime T: type, comptime x: T) u8 {
        const y = comptime identity(T, x);
        return forward(T, y);
    }
    pub fn start() u8 {
        return known(@Vector(3, f80), .{ -0.0, 2.0, 0x1.0000000000000002p0 });
    }
}.start, 42 };

pub const case_3281 = .{ struct {
    const Uri = []const u8;
    const Row = struct {
        uri: ?Uri = null,
        source: Uri,
        engine: EngineKind,
        pub const EngineKind = []const u8;
    };
    fn make() type {
        var fields: [2]type = undefined;
        fields[0] = Row;
        fields[1] = void;
        return @Union(.auto, enum { row, other }, &.{ "row", "other" }, &fields, &@splat(.{}));
    }
    pub fn start() u8 {
        return @sizeOf(make());
    }
}.start, 56 };

pub const case_3282 = .{ struct {
    const Row = struct { n: u8 };
    fn Slice(comptime T: type) type {
        return []align(@alignOf(T)) T;
    }
    pub fn start() u8 {
        const ptr = @typeInfo([]const Row).pointer;
        const S = Slice(ptr.child);
        return if (@typeInfo(S).pointer.child == Row) 42 else 1;
    }
}.start, 42 };

pub const case_3283 = .{ struct {
    const Item = struct { data: []const u8, flag: bool };
    const Items = [3]?Item;
    const Data = struct { items: Items };
    fn read(i: usize) u8 {
        var items: [3]?Item = @splat(null);
        items[i] = .{ .data = "a*", .flag = true };
        const d = Data{ .items = items };
        items[i] = .{ .data = "bc", .flag = false };
        if (items[i].?.flag) return 1;
        const item = d.items[i] orelse return 2;
        return item.data[1];
    }
    pub fn start() u8 {
        return read(1);
    }
}.start, 42 };

pub const case_3284 = .{ struct {
    fn Box(comptime V: type) type {
        return struct {
            const Self = @This();
            const Data = struct { keys: [*]const []const u8, vals: [*]const V, len: usize };
            inner: *const Data,
            inline fn init(comptime names: anytype) Self {
                comptime {
                    var keys: [names.len][]const u8 = undefined;
                    var vals: [names.len]V = undefined;
                    for (names, 0..) |name, i| keys[i] = name;
                    const final = keys;
                    const values = vals;
                    _ = &vals;
                    return .{ .inner = &.{ .keys = &final, .vals = &values, .len = names.len } };
                }
            }
            fn words(self: Self) []const []const u8 {
                return self.inner.keys[0..self.inner.len];
            }
        };
    }
    const Outer = struct {
        const table = Box(void).init(.{ "aa", "three", "x" });
    };
    const other = Box(void).init(.{ "three", "seven" });
    comptime {
        const words = Outer.table.words();
        if (words.len != 3 or words[1][2] != 'r') @compileError("wrong table");
        if (words[1].ptr != other.words()[0].ptr) @compileError("lost literal");
        if (words[1].ptr == other.words()[1].ptr) @compileError("merged literals");
    }
    pub fn start() usize {
        const length = comptime blk: {
            var longest = 0;
            for (Outer.table.words()) |word| {
                if (word.len > longest) longest = word.len;
            }
            break :blk longest;
        };
        return length;
    }
}.start, 5 };

pub const case_3285 = .{ struct {
    fn pair(n: u8) [2]u8 {
        return "000102"[n * 2 ..][0..2].*;
    }
    fn digits(n: u8) [2]u8 {
        return .{ @intCast('0' + n / 10), @intCast('0' + n % 10) };
    }
    pub fn main() u8 {
        const a: [2]u8 = pair(1);
        var b = digits(73);
        b[0..2].* = pair(2);
        return a[1] + b[1] + digits(73)[0];
    }
}.main, 154 };

pub const case_3286 = .{ struct {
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
        box.table = rest;
    }
}.start, 42 };

pub const case_3287 = .{ struct {
    const State = union(enum) { more, count: u16, done };
    const Item = struct { state: State, last: bool };
    fn update(item: *Item) void {
        item.state = if (item.last) .done else .more;
    }
    fn run(last: bool) u8 {
        var item: Item = .{ .state = .{ .count = 9 }, .last = last };
        update(&item);
        return switch (item.state) {
            .more => 4,
            .done => 2,
            .count => 0,
        };
    }
    pub fn start() u8 {
        return run(false) * 10 + run(true);
    }
}.start, 42 };

pub const case_3288 = .{ struct {
    const Encoding = enum { chunked, none };
    const Options = struct { length: ?u64 };
    fn check(n: u64) !void {
        if (n != 14) return error.BadLength;
    }
    fn read(opts: Options) u8 {
        return @intCast(opts.length orelse 9);
    }
    fn run(enc: Encoding, n: u64) !u8 {
        return read(.{ .length = switch (enc) {
            .chunked => null,
            .none => len: {
                try check(n);
                break :len 14;
            },
        } });
    }
    pub fn start() u8 {
        if ((run(.chunked, 3) catch return 1) != 9) return 2;
        if ((run(.none, 14) catch return 3) != 14) return 4;
        _ = run(.none, 3) catch return 42;
        return 5;
    }
}.start, 42 };

pub const case_3289 = .{ struct {
    const Options = struct { index: u8 };
    const Parent = struct { options: Options, sibling: u8 };
    pub fn start() u8 {
        const p = Parent{ .options = .{ .index = 3 }, .sibling = 42 };
        return read(&p.options);
    }
    fn read(field: *const Options) u8 {
        const p: *const Parent = @fieldParentPtr("options", field);
        return p.sibling;
    }
}.start, 42 };

pub const case_3290 = .{ struct {
    const R = struct { value: u32 };
    fn Table(comptime V: type) type {
        return struct {
            fn values(p: [*]align(8) u8) [*]V {
                return @ptrCast(p);
            }
        };
    }
    pub fn start() u8 {
        var data: [16]u8 align(8) = undefined;
        const p = Table(?R).values(&data);
        p[1] = .{ .value = 42 };
        const slot = &p[0];
        slot.* = undefined;
        p[0] = null;
        if (p[0] != null) return 1;
        return @intCast(p[1].?.value);
    }
}.start, 42 };

pub const case_3291 = .{ struct {
    fn last(items: anytype) u8 {
        return items[items.len - 1];
    }
    fn total() u8 {
        var data = [4]u8{ 2, 5, 11, 23 };
        var sum: u8 = 0;
        for (1..4) |n| sum += last(data[1..][0..n]);
        return sum;
    }
    pub fn start() u8 {
        return comptime total();
    }
}.start, 39 };

pub const case_3292 = .{ struct {
    const lib = struct {
        pub const Item = struct { x: u8 };
    };
    const Holder = struct { item: *lib.Item = undefined, n: u8 };
    fn wrap(p: *lib.Item) !Holder {
        return .{ .item = p, .n = 42 };
    }
    pub fn start() u8 {
        var i = lib.Item{ .x = 2 };
        const h = wrap(&i) catch return 1;
        return h.item.x + h.n - 2;
    }
}.start, 42 };

pub const case_3293 = .{ struct {
    fn Table(comptime n: comptime_int) type {
        return struct {
            const Row = [2 * n]u8;
            fn make() Row {
                return @splat(7);
            }
        };
    }
    pub fn start() u8 {
        const row = Table(5).make();
        return @intCast(row[5] + row.len);
    }
}.start, 17 };

pub const case_3294 = .{ struct {
    fn check(x: u8) u8 {
        const S = struct { a: bool, b: [2]u8 };
        const v: S = .{ .a = false, .b = .{ 4, 7 } };
        if (v.a) @compileError("runtime flag");
        return v.b[1] + x;
    }
    pub fn start() u8 {
        return check(5);
    }
}.start, 12 };

pub const case_3295 = .{ struct {
    pub fn main() u8 {
        const Src = [2][2]@Vector(4, u5);
        const a: Src = .{
            .{ .{ 3, 19, 7, 31 }, .{ 2, 30, 10, 17 } },
            .{ .{ 4, 21, 26, 12 }, .{ 6, 27, 1, 23 } },
        };
        const Dest = [5]@Vector(2, u8);
        const expected: Dest = .{ .{ 0x63, 0x9e }, .{ 0x2f, 0xbc }, .{ 0x8a, 0xa4 }, .{ 0x6a, 0x66 }, .{ 0x76, 0xb8 } };
        const S = struct {
            fn check(src: Src) bool {
                const b: Dest = @bitCast(src);
                for (b, expected) |got, want| {
                    if (got[0] != want[0] or got[1] != want[1]) return false;
                }
                return true;
            }
        };
        if (!comptime S.check(a)) return 0;
        return @intFromBool(S.check(a));
    }
}.main, 1 };

pub const case_3296 = .{ struct {
    const Item = struct { n: u8 };
    fn get(p: *const Item) u8 {
        return p.n;
    }
    fn read(slot: *const *const Item) u8 {
        return get(slot.*);
    }
    pub fn start() u8 {
        var item: Item = .{ .n = 42 };
        const ptr: *const Item = &item;
        return read(&ptr);
    }
}.start, 42 };

pub const case_3297 = .{ struct {
    fn Args(comptime K: type, comptime V: type, comptime default: ?V) type {
        _ = default;
        return @Struct(.auto, null, @typeInfo(K).@"enum".field_names, &@splat(V), &@splat(.{}));
    }
    const Row = struct { label: []const u8, cb: *const fn (u8) u8 };
    fn plus(n: u8) u8 {
        return n + 1;
    }
    fn twice(n: u8) u8 {
        return n * 2;
    }
    const Item = struct {
        rows: []const Row,
        inline fn index(self: Item, name: []const u8) usize {
            inline for (self.rows, 0..) |row, i| {
                if (row.label.ptr == name.ptr) return i;
            }
            @compileError("missing");
        }
        fn init(rows: []const Row) Item {
            return .{ .rows = rows };
        }
    };
    const a: Item = .init(&.{ .{ .label = "a", .cb = twice }, .{ .label = "b", .cb = plus } });
    const b: *const Item = &.{ .rows = &.{.{ .label = "b", .cb = twice }} };
    fn Table(comptime K: type, comptime T: type) type {
        return struct {
            const Self = @This();
            const Value = T;
            values: [2]Value,
            fn init(args: Args(K, Value, null)) Self {
                var self: Self = undefined;
                self.values[0] = args.x;
                self.values[1] = args.y;
                return self;
            }
            fn get(self: Self, i: usize) Value {
                return self.values[i];
            }
        };
    }
    const Kind = enum { x, y };
    const all: Table(Kind, *const Item) = .init(.{ .x = &a, .y = b });
    pub fn start() u8 {
        const item = comptime all.get(0);
        const n = comptime item.index("b");
        return item.rows[n].cb(39) + all.get(1).rows[0].cb(1);
    }
}.start, 42 };

pub const case_3298 = .{ struct {
    const Row = struct { n: u8 };
    const S = struct { bytes: ?[]const u8 = null, rows: []const Row = &.{} };
    fn matches(a: anytype, b: @TypeOf(a)) bool {
        return (a == null) == (b == null);
    }
    pub fn start() u8 {
        const info = @typeInfo(S).@"struct";
        const bytes: *const info.field_types[0] = @ptrCast(@alignCast(info.field_attrs[0].default_value_ptr.?));
        const rows: *const info.field_types[1] = @ptrCast(@alignCast(info.field_attrs[1].default_value_ptr.?));
        const some: ?[]const u8 = "x";
        if (matches(some, bytes.*) or !matches(bytes.*, null)) return 1;
        return if (rows.*.len == 0) 42 else 2;
    }
}.start, 42 };

pub const case_3299 = .{ struct {
    const Handle = struct { ptr: ?*anyopaque };
    const Reader = struct { ops: *const Ops, bytes: [2]u8 };
    const Result = struct { n: u8 };
    var saved: usize = 0;
    pub fn start() u8 {
        var other: u8 = 0;
        send(.{ .write = ignore }, &other);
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
        return r.bytes[1];
    }
    const Sink = struct { write: *const fn (*anyopaque) void };
    fn ignore(p: *anyopaque) void {
        _ = p;
    }
    fn send(sink: Sink, p: *anyopaque) void {
        sink.write(p);
    }
}.start, 42 };

pub const case_3300 = .{ struct {
    const Fd = i32;
    const unused = 0;
    fn take(x: Fd) i32 {
        return x;
    }
    pub fn start() u8 {
        return @intCast(-take(-42));
    }
}.start, 42 };

pub const case_3301 = .{ struct {
    fn read(ok: bool) ![]const u8 {
        if (!ok) return error.Bad;
        return "abc";
    }
    fn size(ok: bool) !usize {
        return (try read(ok)).len;
    }
    fn add(ok: bool) !usize {
        return 10 + (try size(ok));
    }
    pub fn main() usize {
        return (add(true) catch 1) + (add(false) catch 7);
    }
}.main, 20 };

pub const case_3302 = .{ struct {
    const Row = struct { data: union(enum) { yes: struct { bytes: []const u8 }, no } };
    noinline fn get(n: u8) error{Bad}!?[]const u8 {
        if (n == 0) return error.Bad;
        if (n == 1) return null;
        return "abc";
    }
    noinline fn choose(n: u8) error{Bad}!?Row {
        return .{ .data = .{ .yes = .{ .bytes = (try get(n)) orelse return null } } };
    }
    fn read(n: u8) u8 {
        const row = (choose(n) catch return 10) orelse return 29;
        return @intCast(row.data.yes.bytes.len);
    }
    pub fn start() u8 {
        return read(0) + read(1) + read(2);
    }
}.start, 42 };

pub const case_3303 = .{ struct {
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
        if (s.name) |name| dest.n = name[index];
    }
}.start, 42 };

pub const case_3304 = .{ struct {
    fn check(comptime T: type) u8 {
        var x: T = 0x1.0000000000000001p0;
        const before = @max(1.0, x, -1.0);
        x = -2.5;
        if (@TypeOf(before) != comptime_float or before <= 1.0) return 1;
        if (@min(x, before) != -2.5) return 2;
        return 42;
    }
    pub fn start() u8 {
        return comptime check(comptime_float);
    }
}.start, 42 };

pub const case_3305 = .{ struct {
    const Mode = enum { fast, slow };
    const State = union(enum) {
        none,
        size: u64,
        count: usize,
        pub const initial: State = .{ .count = 7 };
    };
    fn run(mode: ?Mode, size: ?u64) u8 {
        const state: State = if (mode) |m| switch (m) {
            .fast => .initial,
            .slow => .none,
        } else if (size) |n| .{ .size = n } else .initial;
        return switch (state) {
            .none => 1,
            .size => |n| @intCast(n),
            .count => |n| @intCast(n),
        };
    }
    pub fn start() u8 {
        if (run(.fast, 3) != 7 or run(.slow, null) != 1) return 0;
        return run(null, 5) * 10 + run(null, null);
    }
}.start, 57 };

pub const case_3306 = .{ struct {
    const Index = enum(u32) { _ };
    fn stop() noreturn {
        unreachable;
    }
    fn parse() !?Index {
        return @fromBackingInt(23);
    }
    pub fn start() u32 {
        const root = (parse() catch return 0) orelse {
            stop();
        };
        return @backingInt(root);
    }
}.start, 23 };

pub const case_3307 = .{ struct {
    var saved: ?*const fn () u8 = null;
    fn set(f: ?*const fn () u8) void {
        saved = f;
    }
    fn answer() u8 {
        return 42;
    }
    pub fn start() u8 {
        set(answer);
        const n = saved.?();
        set(null);
        return if (saved == null) n else 1;
    }
}.start, 42 };

pub const case_3308 = .{ struct {
    const Mode = union(enum) { off, on, value: u32 };
    const State = struct { mode: Mode };
    var state: State = .{ .mode = .off };
    pub fn start() u8 {
        state.mode = .on;
        return if (state.mode == .on) 42 else 1;
    }
}.start, 42 };

pub const case_3309 = .{ struct {
    pub fn start() u8 {
        const E = error{ Z, A };
        const S = struct {
            fn choose(n: u8) ?E {
                if (n == 2) return E.A;
                return if (n == 0) null else E.Z;
            }
        };
        if (null != S.choose(0)) return 1;
        if (error.Z != S.choose(1).?) return 2;
        if (error.A != S.choose(2).?) return 3;
        return 42;
    }
}.start, 42 };

pub const case_3310 = .{ struct {
    const E = enum(u8) { short = 9, x = 3, _ };
    fn lookup(n: u8) ?[:0]const u8 {
        const info = @typeInfo(E).@"enum";
        return inline for (info.field_names, info.field_values) |name, value| {
            if (n == value) break name;
        } else null;
    }
    pub fn start() u8 {
        const name = lookup(3) orelse return 42;
        return name[0] + @as(u8, @intCast(name.len));
    }
}.start, 121 };

pub const case_3311 = .{ struct {
    fn read(ptr: anytype) u8 {
        const T = comptime @typeInfo(@TypeOf(ptr)).pointer.child;
        return @sizeOf(T);
    }
    pub fn start() u8 {
        const n: u16 = 1;
        return read(&n);
    }
}.start, 2 };

pub const case_3312 = .{ struct {
    fn Shape(comptime T: type, comptime U: type) type {
        return switch (@typeInfo(T)) {
            .vector => |v| @Vector(v.len, U),
            else => U,
        };
    }
    inline fn second(comptime T: type, _: T, y: T) Shape(T, f80) {
        return y;
    }
    fn outer(comptime T: type, comptime a: T, comptime b: T) u8 {
        return probe(T, a, b);
    }
    pub fn start() u8 {
        return outer(@Vector(2, f80), .{ 3.5, 7.25 }, .{ -2.5, 11.25 });
    }
    noinline fn probe(comptime T: type, comptime a: T, comptime b: T) u8 {
        const y = comptime second(T, a, b);
        if (y[0] != -2.5 or y[1] != 11.25) return 1;
        return 42;
    }
}.start, 42 };

pub const case_3313 = .{ struct {
    fn read(comptime T: type, a: []const T, b: []const T) T {
        return a[0] + b[1];
    }
    const Table = struct {
        const text = "xy";
        fn get() u8 {
            return read(u8, "ab", text);
        }
    };
    pub fn start() u8 {
        return Table.get();
    }
}.start, 218 };

pub const case_3314 = .{ struct {
    const Types = struct {
        pub const Mode = enum(u32) { a, b };
    };
    fn Record(comptime enabled: bool) type {
        return struct { mode: if (enabled) Types.Mode else void, tag: u8 };
    }
    pub fn start() usize {
        const a: Record(true) = undefined;
        const b: Record(false) = undefined;
        return @sizeOf(@TypeOf(a)) * 10 + @sizeOf(@TypeOf(b));
    }
}.start, 81 };

pub const case_3315 = .{ struct {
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
            pub const n = 49;
        }} });
        if (table.get(2) != null) return 1;
        return table.get(0).?.n - table.get(1).?.n;
    }
}.start, 42 };

pub const case_3316 = .{ struct {
    const Mode = enum { a, b };
    fn Make(comptime mode: ?Mode) type {
        return struct {
            pub fn score() u8 {
                if (mode) |m| {
                    if (m == .a) return 5;
                    return 11;
                }
                return 2;
            }
        };
    }
    const A = Make(null);
    const B = Make(.a);
    pub fn start() u8 {
        return A.score() + B.score() + Make(.b).score() * 6;
    }
}.start, 73 };

pub const case_3317 = .{ struct {
    pub fn start() u8 {
        const S = struct { tag: enum(u128) { a, b = 1 << 90, _ } = .b };
        var s: S = .{};
        if (@backingInt(s.tag) != 1 << 90) return 0;
        const copy = s;
        s.tag = .a;
        return if (@backingInt(s.tag) == 0 and @backingInt(copy.tag) == 1 << 90) 42 else 1;
    }
}.start, 42 };

pub const case_3318 = .{ struct {
    fn once(n: *u8) error{Bad}!u8 {
        n.* += 1;
        return n.*;
    }
    pub fn start() u8 {
        var n: u8 = 20;
        const saved = once(&n);
        const x = (if (true) saved else @compileError("dead")) catch |e| switch (e) {
            error.Bad => return 0,
        };
        return n + x;
    }
}.start, 42 };

pub const case_3319 = .{ struct {
    const Flags = packed struct(u8) { enabled: bool = false, level: u7 = 2 };
    const Options = struct { key: ?u8 };
    pub fn start() u8 {
        return read(.{ .key = 7 }) * 10 + read(.{ .key = null });
    }
    fn read(options: Options) u8 {
        const flags: Flags = if (options.key != null) .{ .enabled = true } else .{};
        return @bitCast(flags);
    }
}.start, 54 };

pub const case_3320 = .{ struct {
    fn pair(present: bool) error{Bad}!?struct { u8, u8 } {
        return if (present) .{ 12, 13 } else null;
    }
    fn run(present: bool) !u8 {
        const a, const b = try pair(present) orelse .{ 1, 16 };
        return a + b;
    }
    pub fn start() u8 {
        return (run(true) catch return 1) + (run(false) catch return 2);
    }
}.start, 42 };

pub const case_3321 = .{ struct {
    const Doc = struct { uri: []const u8 };
    const Pos = struct { offset: u32 };
    const Request = struct { doc: Doc, pos: Pos };
    fn read(value: anytype) u8 {
        return value.doc.uri[value.pos.offset];
    }
    fn check(req: Request) u8 {
        return read(.{ .doc = req.doc, .pos = req.pos });
    }
    pub fn start() u8 {
        return check(.{ .doc = .{ .uri = "a*" }, .pos = .{ .offset = 1 } });
    }
}.start, 42 };

pub const case_3322 = .{ struct {
    inline fn work(a: bool, b: bool) !bool {
        const yes = if (a) blk: {
            if (b) return error.Early;
            break :blk true;
        } else false;
        return !yes;
    }
    fn read(a: bool, b: bool) u8 {
        const x = work(a, b) catch return 9;
        return if (x) 11 else 4;
    }
    pub fn start() u8 {
        return read(false, true) + read(true, false) * 2 + read(true, true) * 3;
    }
}.start, 46 };

pub const case_3323 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            const Entry = struct { data: *T, tag: u8 };
            fn entry(p: *void) Entry {
                return .{ .data = p, .tag = 42 };
            }
        };
    }
    fn address(p: anytype) usize {
        if (@typeInfo(@TypeOf(p)).pointer.child != void) return 0;
        return @intFromPtr(p);
    }
    pub fn start() u8 {
        var byte: u8 = 7;
        const p: *void = @ptrCast(&byte);
        const v = Table(void).entry(p);
        if (@sizeOf(@TypeOf(v)) != 16) return 1;
        v.data.* = {};
        if (byte != 7) return 2;
        if (address(v.data) != @intFromPtr(p)) return 3;
        return v.tag;
    }
}.start, 42 };

pub const case_3324 = .{ struct {
    const Data = union(enum) { number: u64, text: []const u8 };
    const Rpc = union(enum) {
        response: Response,
        pub const Response = struct {
            result: union(enum) { yes: ?Data, no: u8 },
            id: u16,
        };
    };
    fn Message(comptime T: type) type {
        return union(enum) {
            request: T,
            response: Rpc.Response,
            pub fn get(x: T) error{Bad}!@This() {
                return .{ .request = x };
            }
        };
    }
    pub fn start() u8 {
        const m = Message(u8).get(42) catch return 1;
        if (m.request != 42) return 2;
        return @sizeOf(Rpc.Response);
    }
}.start, 48 };

pub const case_3325 = .{ struct {
    const R = struct { items: ?[3]u8 = null };
    fn get(comptime T: type, absent: bool) error{Bad}!T {
        return switch (absent) {
            true => null,
            false => try bytes(),
        };
    }
    fn bytes() error{Bad}![3]u8 {
        return [3]u8{ 7, 9, 40 };
    }
    fn run(absent: bool) error{Bad}!u8 {
        var r: R = undefined;
        const A = @typeInfo(R).@"struct".field_types[0];
        r.items = try get(A, absent);
        return if (r.items) |a| a[2] else 2;
    }
    pub fn start() u8 {
        return (run(false) catch 0) + (run(true) catch 0);
    }
}.start, 42 };

pub const case_3326 = .{ struct {
    fn same(a: anytype, b: @TypeOf(a)) bool {
        return a == b and !(a != b);
    }
    pub fn start() u8 {
        return if (same(null, null)) 7 else 0;
    }
}.start, 7 };

pub const case_3327 = .{ struct {
    const Scope = struct {
        const U = union(enum) {
            x: u8,
            no,
            pub fn read() u8 {
                return 42;
            }
        };
        const Row = struct { items: ?[]const U };
    };
    fn run(comptime T: type) u8 {
        inline for (@typeInfo(T).@"struct".field_types) |F| {
            const E = @typeInfo(@typeInfo(F).optional.child).pointer.child;
            return E.read();
        }
        return 1;
    }
    pub fn start() u8 {
        return run(Scope.Row);
    }
}.start, 42 };

pub const case_3328 = .{ struct {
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
        const S = packed union(u16) { x: i16, y: u16 };
        return if (storage(S) == i16) 42 else if (storage(S) == u16) 7 else 0;
    }
}.start, 7 };

pub const case_3329 = .{ struct {
    const U = union(enum) { a: struct { n: u8, m: u8 }, b: u8 };
    const R = struct { u: U, k: u8 = 1 };
    fn read(x: u8) u8 {
        const val: u8, const flag: bool, const r: R = if (x != 0) choice: {
            const y = x + 1;
            break :choice .{ y, false, .{ .u = .{ .a = .{ .n = x, .m = y } } } };
        } else choice: {
            const y = x + 2;
            break :choice .{ y, true, .{ .u = .{ .b = y } } };
        };
        return val + r.k + switch (r.u) {
            .a => |a| a.m,
            .b => |b| if (flag) b else unreachable,
        };
    }
    pub fn start() u8 {
        return read(17) + read(0);
    }
}.start, 42 };

pub const case_3330 = .{ struct {
    const VM = struct { rows: []const []const u32, total: u32 = 0 };
    fn item(vm: *VM, data: u32) anyerror!void {
        if (data < 10) {
            vm.total += data;
            return;
        }
        if (data < 20) return row(vm, data - 10);
        return fail(data);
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
    fn other(n: u32) anyerror!void {
        return if (n == 25) error.Unsupported else error.Other;
    }
    fn fail(n: u32) anyerror!void {
        var f: *const fn (u32) anyerror!void = &other;
        _ = &f;
        return f(n);
    }
}.missing, 41 };

pub const case_3331 = .{ struct {
    const U = union(enum) { a: u8, b: u8 };
    const Pair = struct { x: u8, y: *const U };
    const V = union(enum) { n: Pair, other: u8 };
    const Row = struct { dst: V };
    fn get(rows: []const Row) u8 {
        return rows[0].dst.n.x;
    }
    fn read(p: *const U) u8 {
        return get(&.{.{ .dst = switch (p.*) {
            .a => |x| .{ .n = .{ .x = x, .y = p } },
            .b => .{ .other = 4 },
        } }});
    }
    pub fn probe() u8 {
        return read(&.{ .a = 42 });
    }
}.probe, 42 };

pub const case_3332 = .{ struct {
    const Item = struct { n: u32 };
    fn Elem(comptime T: type) type {
        switch (@typeInfo(T)) {
            .array => |a| return a.child,
            else => unreachable,
        }
    }
    fn read(p: anytype) u32 {
        const Slice = []const Elem(@typeInfo(@TypeOf(p)).pointer.child);
        return @as(Slice, p)[1].n;
    }
    pub fn start() u32 {
        return read(&[_]Item{ .{ .n = 13 }, .{ .n = 42 } });
    }
}.start, 42 };

pub const case_3333 = .{ struct {
    fn List(comptime n: usize) type {
        return struct {
            heads: [n]?*Item = @splat(null),
            marker: u8 = 41,
            const Item = struct { value: u8 };
        };
    }
    pub fn start() u8 {
        const list = List(3){};
        if (list.heads[0] != null or list.heads[1] != null or list.heads[2] != null) return 1;
        return list.marker;
    }
}.start, 41 };

pub const case_3334 = .{ struct {
    fn pass(p: *const u32) usize {
        return address(p);
    }
    pub fn start() usize {
        return pass(@ptrFromInt(44));
    }
    fn address(p: *const anyopaque) usize {
        return @intFromPtr(p);
    }
}.start, 44 };

pub const case_3335 = .{ struct {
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
    }
}.start, 42 };

pub const case_3336 = .{ struct {
    fn f(x: i4) i64 {
        return x *| -1;
    }
    pub fn start() i64 {
        return f(-8);
    }
}.start, 7 };

pub const case_3337 = .{ struct {
    const U = union(enum) { n: u8, none };
    fn read(x: ?u8) u8 {
        const v: U = if (x) |n| blk: {
            break :blk .{ .n = n };
        } else .none;
        return switch (v) {
            .n => |n| n,
            .none => 2,
        };
    }
    pub fn start() u8 {
        return read(40) + read(null);
    }
}.start, 42 };

pub const case_3338 = .{ struct {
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
        const c = Counter(.{ .track = true }){};
        return @intCast(c.total + @sizeOf(@TypeOf(c)));
    }
}.start, 53 };

pub const case_3339 = .{ struct {
    fn copy(comptime T: type, rows: []const []const T, out: []T) error{Empty}![]T {
        if (rows.len == 0) return error.Empty;
        out[0] = rows[1][0];
        return out;
    }
    pub fn start() u8 {
        var bytes: [1]u8 = .{0};
        const result = copy(u8, &[_][]const u8{ "abc", "A" }, &bytes) catch return 1;
        result[0] += 1;
        return bytes[0];
    }
}.start, 66 };

pub const case_3340 = .{ struct {
    const Row = struct { T: type, n: u8 };
    const Config = struct { name: @EnumLiteral(), rows: []const Row };
    fn make(comptime T: type) Row {
        return .{ .T = T, .n = 42 };
    }
    const cfg: Config = .{ .name = .bar, .rows = &.{
        make(u8), make(u8), make(u8), make(u8),
        make(u8), make(u8), make(u8), make(u8),
    } };
    fn matches(comptime v: Config) bool {
        return v.name == .bar;
    }
    fn run(comptime arg: Row, x: u8) u8 {
        inline for (0..160) |_| {
            if (comptime !matches(cfg)) return 1;
        }
        return x + arg.n;
    }
    pub fn start() u8 {
        return run(.{ .T = u8, .n = 2 }, 40);
    }
}.start, 42 };

pub const case_3341 = .{ struct {
    fn run(fail: bool) error{Bad}!void {
        if (fail) return error.Bad;
    }
    fn choose(n: u8) error{Bad}!void {
        return switch (n) {
            0 => try run(false),
            1 => try run(true),
            else => run(false),
        };
    }
    pub fn start() u8 {
        choose(0) catch return 1;
        choose(2) catch return 2;
        choose(1) catch return 42;
        return 3;
    }
}.start, 42 };

pub const case_3342 = .{ struct {
    const Arg = union(enum) { count: u8, info: struct { size: u8, offset: usize } };
    fn read(op: u8) !?Arg {
        if (op == 4) return .{ .count = 11 };
        if (op == 5) return .{ .info = .{ .size = 17, .offset = 42 } };
        return null;
    }
    fn size(op: u8) !u8 {
        const arg = try read(op);
        const n = switch (op) {
            1, 2 => @sizeOf(usize),
            3, 4 => arg.?.count,
            5, 6 => arg.?.info.size,
            else => unreachable,
        };
        return n;
    }
    pub fn start() u8 {
        if ((size(1) catch return 4) != 8) return 1;
        if ((size(4) catch return 5) != 11) return 2;
        if ((size(5) catch return 6) != 17) return 3;
        return 0;
    }
}.start, 0 };

pub const case_3343 = .{ struct {
    noinline fn read(comptime T: type, v: T) u8 {
        const a: u128 = @bitCast(v[0]);
        const b: u128 = @bitCast(v[2]);
        if (a != 0x80000000000000000000000000000000) return 1;
        if (b != 0x3fff0000000000000000000000000001) return 2;
        return 42;
    }
    fn forward(comptime T: type, v: T) u8 {
        return read(T, v);
    }
    inline fn identity(comptime T: type, x: T) T {
        return x;
    }
    fn known(comptime T: type, comptime x: T) u8 {
        const y = comptime identity(T, x);
        return forward(T, y);
    }
    pub fn start() u8 {
        return known(@Vector(3, f128), .{ -0.0, 2.0, 0x1.0000000000000000000000000001p0 });
    }
}.start, 42 };

pub const case_3344 = .{ struct {
    pub fn start() u8 {
        var x: u8 = 7;
        const y = ((val: {
            x += 5;
            break :val x + 1;
        }));
        return x + y;
    }
}.start, 25 };

pub const case_3345 = .{ struct {
    const Bits = packed struct {
        part: @Int(.unsigned, @sizeOf(u32)),
    };
    comptime {
        _ = @as(Bits, undefined);
    }
    pub fn start() usize {
        return @bitSizeOf(Bits);
    }
}.start, 4 };

pub const case_3346 = .{ struct {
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
        _ = sink;
        return bytes[1];
    }
    fn value() u8 {
        return 42;
    }
}.start, 42 };

pub const case_3347 = .{ struct {
    const Root = extern union { a: u8 };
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

pub const case_3348 = .{ struct {
    pub fn start() u8 {
        const R = struct { x: u8 };
        const N = struct {
            fn read(v: void, r: *R, comptime T: type) T {
                _ = @as(void, v);
                return r.x;
            }
        };
        var r: R = .{ .x = 43 };
        return N.read({}, &r, u8);
    }
}.start, 43 };

pub const case_3349 = .{ struct {
    const State = struct { n: u8 };
    const Holder = struct { state: *State, saved: State };
    fn make(p: *State) Holder {
        return .{ .state = p, .saved = p.* };
    }
    pub fn start() u8 {
        var state = State{ .n = 19 };
        var holder: ?Holder = null;
        while (state.n < 22) : (state.n += 1) {
            if (holder) |h| {
                if (h.saved.n + 1 != h.state.n) return 0;
                holder = null;
            }
            holder = make(&state);
        }
        return holder.?.saved.n * 2;
    }
}.start, 42 };

pub const case_3350 = .{ struct {
    const Kind = enum {
        a,
        b,
        fn Box(comptime k: Kind) type {
            return struct {
                x: u8,
                const kind = k;
            };
        }
        fn get(comptime k: Kind, b: *Box(k)) !u8 {
            return b.x;
        }
    };
    pub fn start() u8 {
        var b = Kind.Box(.a){ .x = 42 };
        return Kind.a.get(&b) catch 0;
    }
}.start, 42 };

pub const case_3351 = .{ struct {
    const Header = struct { x: u64 };
    fn read(bytes: []align(@alignOf(Header)) u8) u8 {
        return bytes[1];
    }
    pub fn start() u8 {
        var bytes: [2]u8 align(8) = .{ 4, 91 };
        return read(&bytes);
    }
}.start, 91 };

pub const case_3352 = .{ struct {
    fn scalar(p: anytype) u8 {
        if (@TypeOf(p) == *?u32 or @TypeOf(p) == *const ?u16) unreachable;
        return @intCast(p.* orelse 7);
    }
    pub fn start() u8 {
        return scalar(@as(*const ?u32, &null)) + scalar(@as(*const ?u32, &23));
    }
}.start, 30 };

pub const case_3353 = .{ struct {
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
        const result = work(false, true);
        return events * 4 + result;
    }
}.start, 46 };

pub const case_3354 = .{ struct {
    fn make(comptime T: type) [3]T {
        return .{ 1, 513, 7 };
    }
    fn get(comptime T: type, index: usize) T {
        const table = comptime b: {
            break :b make(T);
        };
        return table[index];
    }
    pub fn start() u16 {
        return get(u16, 1);
    }
}.start, 513 };

pub const case_3355 = .{ struct {
    fn check() u8 {
        var x: f16 = 1234.0;
        _ = &x;
        if (@as(f32, 1234.0) != x) return 1;
        if (@as(f64, 1234.0) != x) return 2;
        if (@as(f128, 1234.0) != x) return 3;
        if (x >= @as(f128, 1234.0 + 0x1p-90)) return 4;
        return 42;
    }
    pub fn start() u8 {
        if (comptime check() != 42) return 5;
        return check();
    }
}.start, 42 };

pub const case_3356 = .{ struct {
    const Tags = struct {
        const Op = enum(u8) { a = 3, b = 28 };
    };
    const Context = struct {
        const Ops = struct {
            const Op = union(Tags.Op) { a: u32, b: u32 };
        };
    };
    fn use(comptime T: type) u32 {
        const op = T{ .b = 42 };
        return op.b + @backingInt(@as(Tags.Op, op));
    }
    pub fn start() u32 {
        const Op = Context.Ops.Op;
        return use(Op);
    }
}.start, 70 };

pub const case_3357 = .{ struct {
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
}.conditionOk, 10 };

pub const case_3358 = .{ struct {
    const ID = union(enum) { number: i64, string: []const u8 };
    const Response = struct { id: ?ID };
    fn read(args: anytype) u8 {
        if (args[0]) |id| switch (id) {
            .number => |n| return @intCast(n),
            .string => |text| return text[0],
        };
        return 1;
    }
    fn handle(r: Response) u8 {
        return read(.{r.id});
    }
    pub fn start() u8 {
        return handle(.{ .id = .{ .number = 20 } }) + handle(.{ .id = .{ .string = "\x15" } }) + handle(.{ .id = null });
    }
}.start, 42 };

pub const case_3359 = .{ struct {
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
        return if (child(*S)) 42 else 7;
    }
}.start, 42 };

pub const case_3360 = .{ struct {
    const Box = struct {
        const Span = extern struct {
            a: u64,
            b: u64,
            c: u64,
            inline fn make(x: u64) Span {
                return .{ .a = x, .b = x + delta, .c = 17 };
            }
        };
    };
    const Item = Box.Span;
    inline fn spans(T: type) []const Item {
        return comptime switch (@typeInfo(T)) {
            .int => blk: {
                var list: []const Item = &.{};
                list = list ++ .{Item.make(9)};
                list = list ++ .{Item.make(27)};
                break :blk list;
            },
            else => unreachable,
        };
    }
    pub fn start() u64 {
        const list = spans(u32);
        return list[0].a + list[1].b + list[0].c;
    }
    const delta = 8;
}.start, 61 };

pub const case_3361 = .{ struct {
    const Hidden = struct { field: @compileError("unexpected layout") };
    fn Selected() type {
        var types: [2]type = undefined;
        types[0] = Hidden;
        types[1] = u16;
        return types[1];
    }
    pub fn start() u8 {
        return @sizeOf(Selected()) + 40;
    }
}.start, 42 };

pub const case_3362 = .{ struct {
    const E = enum(u8) { a = 2, b = 17, c = 255 };
    fn check(x: u8) u8 {
        const v: E = @fromBackingInt(x);
        return if (@backingInt(v) == x) 42 else 1;
    }
    pub fn start() u8 {
        return check(255);
    }
}.start, 42 };

pub const case_3363 = .{ struct {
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
        saved = @intFromPtr(ctx);
        return null;
    }
}.start, 42 };

pub const case_3364 = .{ struct {
    const Sink = struct { n: u8, bytes: []const u8 };
    pub fn start() u8 {
        var out = Sink{ .n = 0, .bytes = "" };
        lend(&out, 2);
        return out.n;
    }
    fn lend(s: *anyopaque, n: usize) void {
        var tmp = [_]u8{ 7, 35 };
        for (0..2) |_| read(s, tmp[0..n]);
    }
    fn read(s: *anyopaque, b: []const u8) void {
        const out: *Sink = @ptrCast(@alignCast(s));
        for (0..2) |i| {
            out.n = b[i];
        }
    }
}.start, 35 };

pub const case_3365 = .{ struct {
    pub fn main() u16 {
        const R = extern struct { a: [2][3]u16 };
        var rows = [_][3]u16{ .{ 1, 2, 3 }, [3]u16{ 4, 5, 6 } };
        const r = R{ .a = rows };
        rows[1][2] = 9;
        return r.a[0][1] * 10 + r.a[1][2];
    }
}.main, 26 };

pub const case_3366 = .{ struct {
    const E = enum(u8) { a = 2, b = 3, c = 255 };
    fn check(x: u8) u8 {
        const v: E = @fromBackingInt(x);
        return if (@backingInt(v) == x) 42 else 1;
    }
    pub fn start() u8 {
        return check(3);
    }
}.start, 42 };

pub const case_3367 = .{ struct {
    const VM = struct { last: ?[:0]u8 = null, tag: u8 };
    pub fn start() u8 {
        const empty: VM = .{ .tag = 0 };
        if (empty.last != null) return 1;
        var bytes: [1:0]u8 = .{42};
        const vm: VM = .{ .tag = 1, .last = &bytes };
        if (vm.last) |buf| buf[0] += vm.tag;
        return bytes[0];
    }
}.start, 43 };

pub const case_3368 = .{ struct {
    const In = struct { label: []const u8, doc: ?[]const u8 };
    const Out = struct { label: Label, doc: ?Doc = null };
    const Label = union(enum) { string: []const u8, pair: struct { u32, u32 } };
    const Doc = union(enum) { text: []const u8, content: Content };
    const Content = struct { value: []const u8 };
    fn fill(dst: []Out, src: []const In) void {
        for (dst, src) |*d, item| {
            d.* = .{
                .label = .{ .string = item.label },
                .doc = if (item.doc) |doc| .{ .content = .{ .value = doc } } else null,
            };
        }
    }
    pub fn start() u8 {
        var dst: [2]Out = undefined;
        fill(&dst, &.{ .{ .label = "x", .doc = "*" }, .{ .label = "a", .doc = null } });
        if (dst[1].doc != null) return 1;
        const entry = dst[0];
        const doc = entry.doc orelse return 2;
        return doc.content.value[0];
    }
}.start, 42 };

pub const case_3369 = .{ struct {
    fn Child(comptime T: type) type {
        return @FieldType(T, "hash");
    }
    fn Table(comptime enabled: bool) type {
        return struct {
            const Hash = if (enabled) u32 else void;
            const Data = struct { hash: Hash };
            fn width() usize {
                return @sizeOf(Child(Data));
            }
        };
    }
    pub fn start() usize {
        return Table(false).width();
    }
}.start, 0 };

pub const case_3370 = .{ struct {
    pub fn start() u32 {
        const S = struct {
            arr: [2]u32 = .{ 3, 7 },
            fn change(self: *@This()) u32 {
                const old = self.arr;
                self.arr[1] = 9;
                return old[0] + old[1] * 10;
            }
        };
        var value = S{};
        const result = value.change();
        return result + value.arr[1];
    }
}.start, 82 };

pub const case_3371 = .{ struct {
    fn add(n: *u8, x: u8) error{Zero}!void {
        if (x == 0) return error.Zero;
        n.* += x;
    }
    fn run(limit: u8) u8 {
        var n: u8 = 0;
        var i: u8 = 0;
        while (i < limit) : (i += 1) {
            switch (i) {
                1 => n += 10,
                else => arm: {
                    if (i == 0) continue;
                    const x = i * 2;
                    break :arm add(&n, x) catch unreachable;
                },
            }
            n += 1;
        }
        return n;
    }
    pub fn start() u8 {
        return run(4);
    }
}.start, 23 };

pub const case_3372 = .{ struct {
    fn measure(comptime xs: []const union(enum) { n: usize, text: []const u8 }) usize {
        return comptime outer: {
            var bytes: [
                size: {
                    var count = 0;
                    for (xs) |x| count += switch (x) {
                        .n => |n| n,
                        .text => |t| t.len,
                    };
                    break :size count;
                }
            ]u8 = undefined;
            @memset(&bytes, 0);
            break :outer bytes.len;
        };
    }
    pub fn start() usize {
        return measure(&.{ .{ .n = 5 }, .{ .text = "abc" } });
    }
}.start, 8 };

pub const case_3373 = .{ struct {
    fn mk(g: []i128, n: usize) []i128 {
        return g[0..n];
    }
    fn opt(g: []i128, n: usize) ?[]i128 {
        return if (n > g.len) null else g[0..n];
    }
    fn many(g: []const u128) u128 {
        return g[1];
    }
    pub fn start() u8 {
        var g = [_]i128{ -1, 7, 36 };
        const s = mk(&g, 3);
        s[0] *= -1;
        if (opt(&g, 4) != null) return 1;
        const o = opt(&g, 2) orelse return 2;
        var u = [_]u128{ 0, 5 };
        o[1] = @intCast(many(&u));
        return @intCast(s[2] + s[0] + g[1]);
    }
}.start, 42 };

pub const case_3374 = .{ struct {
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
        return check(2) * 2 + check(3);
    }
}.start, 77 };

pub const case_3375 = .{ struct {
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
    const tail = [_]u32{ 7, 10 };
}.start, 40 };

pub const case_3376 = .{ struct {
    fn first() !void {
        return error.Zed;
    }
    fn second() !void {
        return error.Alpha;
    }
    fn read(n: u8) u8 {
        _ = switch (n) {
            0 => first(),
            1 => second(),
            else => {},
        } catch |err| {
            return if (err == error.Zed) 11 else 29;
        };
        return 2;
    }
    pub fn start() u8 {
        if (read(0) != 11 or read(1) != 29) return 0;
        return 40 + read(2);
    }
}.start, 42 };

pub const case_3377 = .{ struct {
    fn fill(out: []u8, i: usize, n: u8) !u8 {
        out[i] = n;
        return 1;
    }
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    pub fn start() u8 {
        comptime var result: [2]u8 = undefined;
        comptime check((fill(&result, 1, 12) catch unreachable) == 1);
        comptime check((fill(&result, 0, 3) catch unreachable) == 1);
        return result[0] * 10 + result[1];
    }
}.start, 42 };

pub const case_3378 = .{ struct {
    pub fn start() u8 {
        return n;
    }
    var n: u8 align(64) linksection(section) = 9;
    const section = ".data";
}.start, 9 };

pub const case_3379 = .{ struct {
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
        const m = &rows[index(2)];
        if (!pair(m)) return 1;
        if (single(&m[index(1)]) != 0x123456789abcdef) return 3;
        return calls;
    }
}.start, 2 };

pub const case_3380 = .{ struct {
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
        const n = work(2) catch 9;
        if (events != 54321) return 0;
        return n;
    }
}.start, 9 };

pub const case_3381 = .{ struct {
    fn read(comptime T: type, raw: u8) u8 {
        const info = @typeInfo(T).int;
        const bits: u7, var fits: bool = switch (info.signedness) {
            .signed => blk: {
                const sign: i7 = -1;
                break :blk .{ @bitCast(sign), raw > 1 };
            },
            .unsigned => blk: {
                const ok = raw < 128;
                break :blk .{ 0, ok };
            },
        };
        if (raw == 0) fits = false;
        return if (fits) blk: {
            @branchHint(.likely);
            break :blk bits;
        } else 5;
    }
    pub fn start() u8 {
        return read(i16, 245) + read(u32, 249);
    }
}.start, 132 };

pub const case_3382 = .{ struct {
    const U = union(enum) { a: u8, b: u8 };
    fn Box(comptime T: type) type {
        return packed struct {
            n: T,
            const Self = @This();
            fn read(u: U) Self {
                return switch (u) {
                    .a => |x| .{ .n = x },
                    .b => |x| read(.{ .a = x + 1 }),
                };
            }
        };
    }
    pub fn start() u8 {
        return Box(u8).read(.{ .b = 41 }).n;
    }
}.start, 42 };

pub const case_3383 = .{ struct {
    const Tag = enum(u32) { none = 17, item = 301 };
    fn read(bad: bool) !u8 {
        if (bad) return error.Bad;
        return 9;
    }
    fn tag(n: u8) Tag {
        return if (n == 9) .item else .none;
    }
    inline fn pick(outer: bool, inner: bool, bad: bool) !u32 {
        const t: Tag = if (outer) blk: {
            if (!inner) break :blk .none;
            break :blk tag(try read(bad));
        } else .none;
        return @backingInt(t) + 1;
    }
    fn run(a: bool, b: bool, bad: bool) u32 {
        return pick(a, b, bad) catch 7;
    }
    pub fn start() u32 {
        if (run(true, true, true) != 7) return 1;
        if (run(true, true, false) != 302) return 2;
        if (run(false, true, true) != 18) return 3;
        return run(true, false, true);
    }
}.start, 18 };

pub const case_3384 = .{ struct {
    fn next(p: *u32) u32 {
        p.* += 1;
        return p.*;
    }
    pub fn main() u8 {
        var left: u32 = 0;
        var right: u32 = 1;
        const x = (@Vector(3, u32){ 9, next(&left), 4 } + @Vector(3, u32){ 7, next(&right), 6 })[1];
        if (left != 1 or right != 2 or x != 3) return 1;
        const a: @Vector(3, f32) = .{ 2, 9, -7 };
        const b: @Vector(3, f32) = .{ 3, 4, 2 };
        if (@divTrunc(a, b)[2] != -3 or @divFloor(a, b)[2] != -4) return 2;
        return @intFromFloat((a * b)[1]);
    }
}.main, 36 };

pub const case_3385 = .{ struct {
    const Mode = enum { low, high };
    fn score(comptime o: struct { label: ?[]const u8 = null, mode: Mode = .high, n: u8 = 7, enabled: bool = true }) u8 {
        if (o.label != null) return 1;
        if (o.enabled and o.mode == .high) return o.n;
        return 3;
    }
    pub fn start() u8 {
        return score(.{}) + score(.{ .mode = .high, .n = 7 }) +
            score(.{ .n = 7, .mode = .high }) + score(.{ .label = "" }) + score(.{ .label = "x" });
    }
}.start, 23 };

pub const case_3386 = .{ struct {
    const Ns = struct {
        pub const Entry = extern struct { tag: u8, pad: usize };
    };
    const Info = struct { entries: [*]Ns.Entry };
    const Wrapper = struct { info: Info };
    fn wrap(info: Info) Wrapper {
        return .{ .info = info };
    }
    pub fn start() u8 {
        var a: [2]Ns.Entry = undefined;
        a[0].tag = 7;
        a[1].tag = 35;
        const info: Info = .{ .entries = &a };
        const w = wrap(info);
        return w.info.entries[0].tag + w.info.entries[1].tag;
    }
}.start, 42 };

pub const case_3387 = .{ struct {
    const U = union(enum) { number: u8, other };
    const Api = struct {
        pub fn Payload(comptime T: type) type {
            const names = [_][]const u8{ "alpha", "beta" };
            if (names.len == 2) return ?T;
            unreachable;
        }
    };
    fn get(n: u8) error{Bad}!Api.Payload(U) {
        return .{ .number = n };
    }
    fn Result(comptime f: anytype) type {
        return @typeInfo(@TypeOf(f)).@"fn".return_type.?;
    }
    fn invoke(comptime f: anytype, n: u8) Result(f) {
        return f(n);
    }
    pub fn start() u8 {
        var n: u8 = 40;
        n += 2;
        const item = invoke(get, n) catch return 5;
        return item.?.number;
    }
}.start, 42 };

pub const case_3388 = .{ struct {
    fn choose(ok: bool) u32 {
        var x: error{Bad}!u32 = undefined;
        if (ok) {
            x = 123;
        } else {
            x = error.Bad;
        }
        const val = x catch v: {
            @branchHint(.cold);
            break :v 456;
        };
        return val;
    }
    pub fn start() u32 {
        return choose(true) * 2 + choose(false);
    }
}.start, 702 };

pub const case_3389 = .{ struct {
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
        return split("afcd");
    }
    const file = rows(&.{ .{ .x = 7 }, .{ .x = 8 }, .{ .x = 9 } });
}.start, 46 };

pub const case_3390 = .{ struct {
    const Part = union(enum) { a: []const u8, b: []const u8 };
    fn check(x: ?Part) u8 {
        return if (x == null) 42 else 1;
    }
    pub fn start() u8 {
        if (check(.{ .a = "" }) != 1) return 2;
        return check(@as(?Part, null));
    }
}.start, 42 };

pub const case_3391 = .{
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
        // rejected 1 << 256
    }.start,
    27,
};

pub const case_3392 = .{ struct {
    const Entry = struct { tag: u8, bytes: []const u8 };
    const Context = struct { item: Entry };
    fn parse(bytes: []const u8, n: u8) error{Invalid}!?Entry {
        if (n == 0) return null;
        return .{ .tag = n, .bytes = bytes };
    }
    fn select(bytes: []const u8) error{Invalid}![]const u8 {
        var ctx: Context = .{ .item = undefined };
        var i: u8 = 0;
        while (i < 3) : (i += 1) {
            var next = (try parse(bytes, i)) orelse continue;
            if (i == 2) return ctx.item.bytes;
            ctx.item = next;
            next.tag = 19;
        }
        return error.Invalid;
    }
    pub fn start() u8 {
        const result = select("a*") catch return 1;
        return result[1];
    }
}.start, 42 };

pub const case_3393 = .{ struct {
    fn nothing(p: *u8) ?noreturn {
        p.* += 1;
        return null;
    }
    fn check() u8 {
        var n: u8 = 1;
        if (nothing(&n)) |_| @compileError("live");
        nothing(&n) orelse return n;
        @compileError("continued");
    }
    pub fn start() u8 {
        if (@sizeOf(?noreturn) != 0) unreachable;
        if (comptime check() != 3) unreachable;
        return check();
    }
}.start, 3 };

pub const case_3394 = .{ struct {
    const Value = union(enum) { none, n: u64 };
    fn Row(comptime K: type) type {
        return struct { key: K };
    }
    fn Child(comptime T: type) type {
        return @FieldType(T, "key");
    }
    pub fn start() usize {
        return @sizeOf(Child(Row(Value)));
    }
}.start, 16 };

pub const case_3395 = .{ struct {
    fn pair(comptime T: type, x: T) struct { usize, usize } {
        var i: usize = 0;
        while (i < x) : (i += 1) {
            if (i == 5) return .{ x, i };
        }
        return .{ i, 0 };
    }
    pub fn start() usize {
        const p = pair(usize, 47);
        return p[0] - p[1];
    }
}.start, 42 };

pub const case_3396 = .{ struct {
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
        const p = get(*const ?*const struct { u8 }, false) catch return 1;
        if (@intFromPtr(p) != @intFromPtr(&saved)) return 2;
        if (p.* != null) return 5;
        _ = get(*const ?*const struct { u8 }, true) catch |err| {
            if (err == error.Missing) return 42;
            return 3;
        };
        return 4;
    }
}.start, 42 };

pub const case_3397 = .{ struct {
    fn Meta(comptime T: type, comptime n: comptime_int) type {
        return struct {
            pub const Item = T;
            pub const width = n;
        };
    }
    fn Case(comptime T: type, comptime n: comptime_int) type {
        return struct {
            pub const A = Meta(T, n);
            x: u8,
        };
    }
    const F = struct { a: u8 };
    const U = union(enum) { a: Case(F, 2), b: Case(F, 5) };
    fn calc(u: *U) u8 {
        switch (u.*) {
            inline else => |*p| {
                const P = @TypeOf(p.*).A;
                return p.x + comptime (3 * P.width);
            },
        }
    }
    pub fn main() u8 {
        var a: U = .{ .a = .{ .x = 13 } };
        var b: U = .{ .b = .{ .x = 19 } };
        return 2 * calc(&a) + calc(&b);
    }
}.main, 72 };

pub const case_3398 = .{ struct {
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
        const p = get(*const ?*const []u8, false) catch return 1;
        if (@intFromPtr(p) != @intFromPtr(&saved)) return 2;
        if (p.* != null) return 5;
        _ = get(*const ?*const []u8, true) catch |err| {
            if (err == error.Missing) return 42;
            return 3;
        };
        return 4;
    }
}.start, 42 };

pub const case_3399 = .{ struct {
    fn small(x: anytype) u4 {
        return @intCast(x / 10);
    }
    fn digits(x: anytype) @TypeOf(x) {
        const T = @Int(.unsigned, 16);
        return @as(comptime_int, small(@as(T, x)));
    }
    pub fn start() u8 {
        return digits(123);
    }
}.start, 12 };

pub const case_3400 = .{ struct {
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
        const value = run(2) catch 6;
        return log * 10 + value;
    }
}.start, 2398 };

pub const case_3401 = .{ struct {
    fn Ptr(comptime T: type) type {
        return *T;
    }
    pub fn start() u8 {
        if (Ptr(Ptr(i16)) != **i16) return 1;
        if (Ptr(*const i16) == *const *i16) return 2;
        return 0;
    }
}.start, 0 };

pub const case_3402 = .{ struct {
    const P = struct { total: u32, tag: u8, child: u8 };
    fn add(c: *u8) void {
        const p: *P = @alignCast(@fieldParentPtr("child", c));
        p.tag += c.*;
    }
    pub fn start() u8 {
        var p = P{ .total = 1, .tag = 7, .child = 13 };
        add(&p.child);
        return p.tag + @offsetOf(P, "child");
    }
}.start, 25 };

pub const case_3403 = .{ struct {
    const Box = switch (@import("builtin").cpu.arch) {
        .x86_64 => struct {
            pub const item = 7;
        },
        else => struct {},
    };
    pub fn answer() u8 {
        return if (@hasDecl(Box, "item")) 23 else 5;
    }
}.answer, 23 };

pub const case_3404 = .{ struct {
    fn read(a: *const [2]u8, p: *u8) u8 {
        const before = a.*;
        p.* = 21;
        if (@as(u16, @bitCast(before)) != 0x1401) return 0;
        return before[1] + a.*[1];
    }
    fn first(p: *const [2]u8) u8 {
        return p[0];
    }
    pub fn start() u8 {
        var a = [_]u8{ 1, 20 };
        return read(&a, &a[1]) + first(&.{ 1, 9 });
    }
}.start, 42 };

pub const case_3405 = .{ struct {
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
    const t: Table(u8) = .make(.{ .{lo}, .{hi} });
    const lo: u8 = 7;
    const hi: u8 = 11;
    fn has(i: usize, x: u8) bool {
        return t.get(i).? == x;
    }
    fn unrolled() u8 {
        comptime var n: u8 = 0;
        inline for (.{ 0, 1 }) |i| {
            if (comptime has(i, lo)) n = i;
        }
        return n;
    }
    fn folded() u8 {
        return if (comptime has(0, hi)) 1 else 0;
    }
    fn folded2() u8 {
        return if (comptime has(1, lo)) 1 else 0;
    }
    fn indexed(i: usize) u8 {
        return t.get(i).?;
    }
    fn indexed2(i: usize) u8 {
        return t.get(i).? - hi;
    }
    pub fn start() u8 {
        return 37 + folded() + folded2() + unrolled() + indexed(1) - lo + indexed2(0) + 2;
    }
}.start, 42 };

pub const case_3406 = .{ struct {
    fn Entry(comptime T: type) type {
        return struct { key: *T };
    }
    pub fn start() u8 {
        var a = [3]u8{ 1, 2, 3 };
        const e = Entry([3]u8){ .key = &a };
        e.key[1] = 42;
        return a[1];
    }
}.start, 42 };

pub const case_3407 = .{ struct {
    const Token = struct {
        n: u8,
        fn init(fail: bool) error{Busy}!Token {
            if (fail) return error.Busy;
            return .{ .n = 35 };
        }
    };
    fn read(fail: bool) error{Busy}!u8 {
        const n = while (true) {
            const token: Token = try .init(fail);
            break token.n;
        };
        return n;
    }
    pub fn start() u8 {
        return (read(false) catch 1) + (read(true) catch 7);
    }
}.start, 42 };

pub const case_3408 = .{ struct {
    var c: u32 = 0;
    fn put(p: *u64, v: u64) void {
        p.* = v;
    }
    pub fn start() u8 {
        var r: u64 = 0;
        put(&r, 0xfedcba9876543210);
        const a = @as(*const u32, @ptrCast(&r)).*;
        const b = @as(*const u8, @ptrCast(&r)).*;
        const d = @as(*const i16, @ptrCast(&r)).*;
        const w = @as(*u32, @ptrCast(&r));
        w.* = 7;
        if (a != 0x76543210 or b != 0x10 or d != 0x3210) return 1;
        if (r != 0xfedcba9800000007) return 2;
        put(&r, @intFromPtr(&c));
        const q = @as(*const *u32, @ptrCast(&r)).*;
        q.* = 43;
        return @intCast(c);
    }
}.start, 43 };

pub const case_3409 = .{ struct {
    fn check(comptime T: type) u8 {
        var cap: T = 31;
        const a = @min(@as(u16, 256), cap, 65535);
        cap = 32;
        const b = @min(65535, @as(u16, 256), cap);
        if (@TypeOf(a) != u5 or @TypeOf(b) != u6) return 1;
        if (a != 31 or b != 32) return 2;
        return 42;
    }
    pub fn start() u8 {
        return comptime check(comptime_int);
    }
}.start, 42 };

pub const case_3410 = .{ struct {
    const types = struct {
        const Word = usize;
    };
    const Bag = struct { words: []types.Word, count: usize };
    fn bag(words: []usize) Bag {
        return .{ .words = words, .count = words.len };
    }
    pub fn start() usize {
        var words = [_]usize{ 2, 42 };
        const b = bag(&words);
        return b.count;
    }
}.start, 2 };

pub const case_3411 = .{ struct {
    fn read(p: *const f32) f32 {
        return p.*;
    }
    fn check(x: f32, y: f32, flag: bool, original: *u8, n: u8) u8 {
        const p = &x;
        const b = &flag;
        const copy = &n;
        if (b.*) {
            if (p != &x or p == &y or original == copy) return 1;
            original.* = 9;
        }
        if (read(p) != 12.34 or p.* != x) return 2;
        return copy.* + original.*;
    }
    pub fn start() u8 {
        var n: u8 = 33;
        return check(12.34, 12.34, true, &n, n);
    }
}.start, 42 };

pub const case_3412 = .{ struct {
    const Ns = opaque {
        pub const Entry = extern struct { n: u32 };
    };
    const Raw = extern struct { n: u16, ptr: [*c]const Ns.Entry };
    fn read(r: *Raw) []const Ns.Entry {
        return if (r.n == 0) &[_]Ns.Entry{} else r.ptr[0..r.n];
    }
    pub fn start() u8 {
        const rows = [_]Ns.Entry{.{ .n = 41 }};
        var r: Raw = undefined;
        r = .{ .n = 1, .ptr = &rows };
        const first = read(&r)[0].n;
        r.n = 0;
        return @intCast(first + @as(u32, @intFromBool(read(&r).len == 0)));
    }
}.start, 42 };

pub const case_3413 = .{ struct {
    const Flags = packed struct { a: bool = true, b: bool = false, c: bool = false, d: bool = false };
    const Alias = Flags;
    const Other = packed struct { a: bool, b: bool, c: bool, d: bool };
    fn read(f: Flags, n: u8) u8 {
        return if (f.a and f.c and !f.d) n else 0;
    }
    pub fn start() u8 {
        return apply(read);
    }
    fn apply(cb: *const fn (Alias, u8) u8) u8 {
        return cb(.{ .c = true }, 59);
    }
}.start, 59 };

pub const case_3414 = .{ struct {
    const Source = struct { value: u8 };
    const Handle = struct { ptr: *const Source };
    const State = struct { pad: usize, handle: Handle };
    const Context = struct { state: *State };
    const shared = Source{ .value = 41 };
    fn install(ctx: Context) void {
        var scratch = Source{ .value = 7 };
        ctx.state.handle = make(&scratch);
    }
    pub fn start() u8 {
        var state: State = undefined;
        state.pad = 1;
        install(.{ .state = &state });
        return state.handle.ptr.value + @as(u8, @intCast(state.pad));
    }
    fn make(p: *const Source) Handle {
        _ = p;
        return .{ .ptr = &shared };
    }
}.start, 42 };

pub const case_3415 = .{ struct {
    const Item = struct { name: ?[]const u8 };
    const Other = struct { name: ?[]const u8 };
    fn List(comptime T: type) type {
        return struct {
            const Self = @This();
            const Slice = []T;
            items: Slice,
            fn init(buf: Slice) Self {
                return .{ .items = buf[0..0] };
            }
            fn next(self: *Self) error{Full}!*T {
                self.items.len += 1;
                return &self.items[self.items.len - 1];
            }
            fn push(self: *Self, x: T) void {
                const slot = self.next() catch return;
                slot.* = x;
            }
        };
    }
    pub fn start() u8 {
        var buf: [2]Item = undefined;
        var list = List(Item).init(&buf);
        list.push(.{ .name = "abc" });
        list.push(.{ .name = "xy" });
        if (list.items.len != 2 or buf[0].name.?[1] != 'b') return 1;
        return buf[1].name.?[1];
    }
}.start, 121 };

pub const case_3416 = .{ struct {
    fn classify(comptime T: type, comptime end: T) u8 {
        if (end != null) return 1;
        if (@TypeOf(end) != T) return 3;
        if (T == ?[*:0]const u8) return 40;
        return 2;
    }
    fn forward(comptime T: type, comptime end: T) u8 {
        return classify(?[*:0]const u8, end);
    }
    pub fn start() u8 {
        return forward(?[*:0]u8, null) +
            classify(?[*:0]u8, null);
    }
}.start, 42 };

pub const case_3417 = .{ struct {
    const Item = struct { x: u8 };
    fn first(x: u8) error{First}!Item {
        if (x != 1) return error.First;
        return .{ .x = 11 };
    }
    fn second(x: u8) error{Second}!Item {
        if (x != 2) return error.Second;
        return .{ .x = 24 };
    }
    fn read(x: u8) error{First}!u8 {
        const item = first(x) catch |err| (second(x) catch return err);
        return item.x;
    }
    pub fn start() u8 {
        return (read(1) catch 0) + (read(2) catch 0) + (read(3) catch 7);
    }
}.start, 42 };

pub const case_3418 = .{ struct {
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
}.prong_named, 12 };

pub const case_3419 = .{ struct {
    const Long = struct { bytes: [4]u8, port: u32 };
    const Address = union(enum) { long: Long, short: u16 };
    const Socket = struct {
        handle: Handle,
        address: Address,
        const Handle = u32;
    };
    fn address(n: u16) Address {
        return .{ .short = n };
    }
    fn make(n: u16) Socket {
        return .{ .handle = 7, .address = address(n) };
    }
    pub fn start() u32 {
        const item = make(513);
        var copy = item;
        copy.handle = 11;
        return item.handle + copy.address.short + @sizeOf(Socket);
    }
}.start, 536 };

pub const case_3420 = .{ struct {
    const Scope = struct {
        const Namespace = struct { n: u8 };
    };
    fn view(comptime T: type, bytes: [*]align(8) u8, n: usize) error{Empty}![]align(@alignOf(T)) T {
        const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        return ptr[0..n];
    }
    inline fn check(bytes: [*]align(8) u8) u8 {
        const ptrs = view(*Scope.Namespace, bytes, 2) catch return 1;
        var a: Scope.Namespace = .{ .n = 19 };
        var b: Scope.Namespace = .{ .n = 23 };
        ptrs[0] = &a;
        ptrs[1] = &b;
        return ptrs[0].n + ptrs[1].n;
    }
    pub fn start() u8 {
        var bytes: [16]u8 align(8) = undefined;
        return check(&bytes);
    }
}.start, 42 };

pub const case_3421 = .{ struct {
    fn scan(text: []const u8, end: *usize) error{Bad}!void {
        var i: usize = 0;
        while (i != text.len) : (i += 1) {
            errdefer end.* = i + 1;
            if (text[i] == '!') return error.Bad;
        }
    }
    fn run() usize {
        var end: usize = 99;
        scan("ok", &end) catch return 0;
        if (end != 99) return 1;
        scan("abc!d", &end) catch return end;
        return 2;
    }
    pub fn start() usize {
        return comptime run();
    }
}.start, 4 };

pub const case_3422 = .{ struct {
    pub fn start() u8 {
        const S = struct { x: f80 = -1.5 };
        const s: S = .{};
        return if (@as(u80, @bitCast(s.x)) == 0xbfffc000000000000000) 42 else 0;
    }
}.start, 42 };

pub const case_3423 = .{ struct {
    const Msg = struct {
        data: []u8,
        control: []u8,
        flags: Flags,
        n: u8,
        const Flags = packed struct(u8) { bits: u8 };
        pub const init: Msg = .{ .data = undefined, .control = &.{}, .flags = undefined, .n = 5 };
    };
    pub fn start() u8 {
        var bytes = [_]u8{42};
        const a: [3]Msg = @splat(Msg{ .data = undefined, .control = &bytes, .flags = undefined, .n = 5 });
        return a[2].control[0];
    }
}.start, 42 };

pub const case_3424 = .{ struct {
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
}.answer, 42 };

pub const case_3425 = .{ struct {
    const S = struct { x: u8, y: i16 };
    const flags = [_]bool{ true, false, true };
    const items = [_]S{ .{ .x = 7, .y = -2 }, .{ .x = 1, .y = 3 } };
    fn make() [3]u16 {
        return .{ 4, 5, 6 };
    }
    fn flag(x: bool) u32 {
        return @intFromBool(x);
    }
    fn item(x: S) u32 {
        return @intCast(x.x + x.y);
    }
    fn int(x: u16) u32 {
        return x;
    }
    fn fold(comptime table: anytype, comptime weigh: anytype, k: u32) u32 {
        var n: u32 = k;
        for (table) |x| n += weigh(x);
        return n;
    }
    pub fn start() u8 {
        var k: u32 = 0;
        _ = &k;
        if (fold(flags, flag, k) != 2 or fold([_]bool{}, flag, k) != 0) return 4;
        if (fold(items, item, k) != 9 or fold([_]S{.{ .x = 1, .y = 1 }}, item, k) != 2) return 5;
        return @intCast(fold(make(), int, k) + fold(make() ++ make(), int, k) - 3);
    }
}.start, 42 };

pub const case_3426 = .{ struct {
    const Options = struct { flag: bool = false, code: usize = 3 };
    const State = struct { options: Options = .{} };
    pub fn start() usize {
        var state: State = .{};
        var n: usize = 0;
        for ([2]bool{ true, false }) |b| {
            state.options = .{ .flag = b };
            n += state.options.code + @intFromBool(state.options.flag);
            state.options.code = 9;
        }
        return n;
    }
}.start, 7 };

pub const case_3427 = .{ struct {
    const Handle = opaque {};
    const Other = opaque {};
    fn use(p: *Handle) u8 {
        return @truncate(@intFromPtr(p));
    }
    fn read(xs: anytype) u8 {
        return use(xs[0]);
    }
    fn pass(xs: anytype) u8 {
        return read(xs);
    }
    fn open() error{Busy}!*Handle {
        return @ptrFromInt(42);
    }
    pub fn start() u8 {
        const p = open() catch return 1;
        return pass(.{p});
    }
}.start, 42 };

pub const case_3428 = .{ struct {
    const Dest = error{ B, Z };
    fn encode(x: error{ Z, A }) u16 {
        return @intFromError(x);
    }
    fn check(x: anyerror, y: error{ A, Z }) u8 {
        const code = @intFromError(x);
        if (@TypeOf(code) != u16 or code == 0) return 1;
        if (code != encode(error.Z) or code != @intFromError(y)) return 2;
        if (code == @intFromError(error.A)) return 3;
        if (@intFromError(anyerror.Only) == @intFromError(@field(anyerror, "Other"))) return 7;
        const decoded = @errorFromInt(code);
        if (@TypeOf(decoded) != anyerror or decoded != error.Z) return 4;
        const narrowed: Dest = @errorCast(decoded);
        if (narrowed != error.Z) return 5;
        return 42;
    }
    pub fn start() u8 {
        if (check(error.Z, error.Z) != 42) return 6;
        return comptime check(error.Z, error.Z);
    }
}.start, 42 };

pub const case_3429 = .{ struct {
    const text = @typeName(u8);
    const ptr: [*:0]const u8 = text;
    pub fn main() u8 {
        if (@TypeOf(text) != *const [2:0]u8) return 1;
        if (@TypeOf(ptr) != [*:0]const u8) return 2;
        return ptr[0..text.len][1] + ptr[text.len];
    }
}.main, 56 };

pub const case_3430 = .{ struct {
    pub fn main() u8 {
        var a: [3]u8 = [1]u8{1} ++ [2]u8{ 2, 3 };
        a[1] = 7;
        return a[0] + a[1] * 10 + a[2];
    }
}.main, 74 };

pub const case_3431 = .{ struct {
    const Format = enum { rgb, rgba };
    const Pixel = packed struct(u8) {
        r: u8,
        pub const format: Format = .rgba;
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
}.start, 42 };

pub const case_3432 = .{ struct {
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
        return field(u12, &bytes, 5, true);
    }
}.start, 3354 };

pub const case_3433 = .{ struct {
    const Style = struct { x: u32, y: u32 };
    const Renderer = struct { before: u32, style: Style, after: u32 };
    fn reset(r: *Renderer) void {
        r.style = undefined;
    }
    pub fn start() u8 {
        var r: Renderer = .{ .before = 13, .style = .{ .x = 7, .y = 9 }, .after = 29 };
        reset(&r);
        return @intCast(r.before + r.after);
    }
}.start, 42 };

pub const case_3434 = .{ struct {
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
    const Item = u8;
}.start, 12 };

pub const case_3435 = .{ struct {
    const Sink = struct {
        fn flush(_: Sink) !void {}
    };
    const State = struct {
        sink: Sink = .{},
        n: u8,
        fn flush(self: *State) anyerror!void {
            try self.sink.flush();
            if (self.n == 0) return error.Zebra;
            self.n -= 1;
            try self.step();
        }
        fn step(self: *State) anyerror!void {
            if (self.n == 1) return error.Alpha;
            try self.flush();
        }
    };
    fn run(n: u8) u8 {
        var s: State = .{ .n = n };
        s.flush() catch |e| return if (e == error.Zebra) 4 else if (e == error.Alpha) 2 else 3;
        return 0;
    }
    pub fn start() u8 {
        return 10 * run(1) + run(3);
    }
}.start, 42 };

pub const case_3436 = .{ struct {
    const os = @import("builtin").os.tag;
    const R = struct { n: u8 };
    fn make(n: u8) R {
        return .{ .n = n };
    }
    fn pick(b: bool) R {
        return switch (b) {
            true => make(7),
            false => make(13),
        };
    }
    fn plain(b: bool) R {
        return switch (os) {
            .linux => pick(b),
            else => @compileError("unused"),
        };
    }
    fn checked(b: bool) error{Bad}!R {
        if (!b) return error.Bad;
        return make(19);
    }
    fn platform(b: bool) error{Bad}!R {
        return switch (os) {
            .windows => make(3),
            else => return checked(b),
        };
    }
    pub fn start() u8 {
        const a = platform(true) catch return 1;
        _ = platform(false) catch return plain(true).n + 2 * plain(false).n + a.n;
        return 2;
    }
}.start, 52 };

pub const case_3437 = .{ struct {
    const Fd = i32;
    fn take(x: Fd) i32 {
        return x;
    }
    pub fn start() u8 {
        return @intCast(-take(-42));
    }
}.start, 42 };

pub const case_3438 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const key = 7;
            fn choose(comptime T: type) type {
                return switch (key) {
                    6 => struct { field: T.missing },
                    7 => T,
                    else => unreachable,
                };
            }
        };
        if (S.choose(u16) != u16) return 1;
        return 42;
    }
}.start, 42 };

pub const case_3439 = .{ struct {
    fn shift() u8 {
        return 127;
    }
    noinline fn high(comptime n: u128) u8 {
        if (n == 0xffffffffffffffffffffffffffffffff) return 4;
        return if (n >= 1 << 127) 2 else 1;
    }
    fn relay(comptime T: type, comptime n: T) u8 {
        return high(n);
    }
    pub fn start() u8 {
        return relay(u128, 1 << shift()) + relay(u128, 0x80000000000000000000000000000000) +
            high(0) + high(0xffffffffffffffffffffffffffffffff);
    }
}.start, 9 };

pub const case_3440 = .{ struct {
    fn find(s: []const u8) []const u8 {
        const rest = found: {
            const line = s[1..];
            for (line, 0..) |c, i| {
                if (c != ' ') break :found line[0..i];
            }
            break :found line;
        };
        return rest;
    }
    pub fn start() u8 {
        return @intCast(find("x   ab").len * 10 + find("x      ").len * 2);
    }
}.start, 42 };

pub const case_3441 = .{ struct {
    const E = enum(u8) { a = 3, b = 17 };
    const U = union(E) { a, b };
    const Open = enum(u8) { a = 3, b = 17, _ };
    const V = union(Open) { a: u32, b };
    fn read(t: E) u8 {
        const x: U = t;
        return @backingInt(x);
    }
    pub fn start() u8 {
        const tag: Open = @fromBackingInt(17);
        const v: V = tag;
        return read(E.a) + @backingInt(v);
    }
}.start, 20 };

pub const case_3442 = .{ struct {
    const E = enum(u32) { a = 2, b = 10 };
    fn pick(x: ?u8) error{Bad}!u8 {
        const value = outer: {
            if (x) |v| inner: {
                if (v == 1) break :inner;
                const n = if (v != 2) token: {
                    break :token v + 1;
                } else break :inner;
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

pub const case_3443 = .{ struct {
    const Row = struct { name: [:0]const u8, T: type };
    const rows: []const Row = &.{ .{ .name = "a", .T = u8 }, .{ .name = "bb", .T = u32 } };
    fn indexes(comptime rs: []const Row, comptime names: []const []const u8) [names.len]usize {
        var out: [names.len]usize = undefined;
        for (names, 0..) |name, i| out[i] = @intFromBool(name.len == rs[1].name.len);
        return out;
    }
    fn select(comptime rs: []const Row, comptime names: []const []const u8) [names.len]Row {
        var out: [names.len]Row = undefined;
        const ids = indexes(rs, names);
        for (ids, 0..) |id, i| out[i] = rs[id];
        return out;
    }
    fn sizes(comptime rs: []const Row) u8 {
        return @sizeOf(rs[0].T) * 10 + @sizeOf(rs[1].T);
    }
    pub fn start() u8 {
        return sizes(&select(rows, &.{ "a", "bb" }));
    }
}.start, 14 };

pub const case_3444 = .{ struct {
    const Token = opaque {};
    fn Box(comptime T: type) type {
        return struct { token: ?*Token, result: T };
    }
    fn answer() !void {
        return error.No;
    }
    fn units(n: usize) u8 {
        return @intCast(n);
    }
    inline fn alignment(comptime T: type) u8 {
        return comptime units(@alignOf(T));
    }
    pub fn start() u8 {
        const T = @typeInfo(@TypeOf(answer)).@"fn".return_type.?;
        return @sizeOf(Box(T)) + @sizeOf(T) + alignment(T);
    }
}.start, 20 };

pub const case_3445 = .{ struct {
    pub fn main() u8 {
        const table = comptime t: {
            const a: [3]u8 = @splat(7);
            const b: [2]u8 = .{ 0, 11 };
            break :t a ++ b;
        };
        return table[2] + table[3] + table[4];
    }
}.main, 18 };

pub const case_3446 = .{ struct {
    const T = struct {
        code: u8,
        fn attempt(t: *T) error{ Bad, Retry }!void {
            if (t.code == 1) return error.Bad;
            if (t.code == 2) return error.Retry;
        }
    };
    fn lookup(t: *T, cause: ?error{ Bad, Retry }) error{ Failed, Retry }!void {
        defer t.code += 1;
        return t.attempt() catch |e| switch (e) {
            error.Bad => switch (cause.?) {
                error.Retry => |r| return r,
                else => return error.Failed,
            },
            error.Retry => |err| return err,
        };
    }
    fn read(n: u8) u8 {
        var t = T{ .code = n };
        lookup(&t, error.Bad) catch |err| switch (err) {
            error.Failed => return t.code + 8,
            error.Retry => return t.code + 27,
        };
        return t.code + 1;
    }
    pub fn start() u8 {
        if (read(0) != 2) return 0;
        if (read(1) != 10) return 1;
        return read(2);
    }
}.start, 30 };

pub const case_3447 = .{ struct {
    const T = extern struct { data: [2:73]u8 };
    pub fn main() u8 {
        const t = T{ .data = .{ 3, 5 } };
        return t.data[t.data.len];
    }
}.main, 73 };

pub const case_3448 = .{ struct {
    const U = union(enum) { number: u8, other };
    fn get(n: u8) error{Bad}!?U {
        if (n == 0) return null;
        return .{ .number = n };
    }
    fn send(comptime T: type, value: T) u8 {
        return if (value) |r| r.number else 2;
    }
    fn run(n: u8) u8 {
        if (get(n)) |item| return send(?U, item) else |_| return 5;
    }
    pub fn start() u8 {
        return run(0) + run(40);
    }
}.start, 42 };

pub const case_3449 = .{ struct {
    const Reader = struct { bytes: []u8, seek: usize };
    const Buffers = struct { input: *Reader, a: []u8, b: []u8, count: usize };
    var saved: usize = 0;
    pub fn start() u8 {
        var data = [_]u8{ 5, 7 };
        var input = Reader{ .bytes = &data, .seek = 1 };
        var pair = Buffers{ .input = &input, .a = &data, .b = &data, .count = 35 };
        var out = [_]u8{7};
        set(&pair, &out);
        if (saved == @intFromPtr(&data)) return pair.a[0];
        return @intCast(saved + pair.a[0]);
    }
    fn set(pair: *Buffers, out: []u8) void {
        saved = pair.count;
        pair.a = out;
        out[0] = pair.input.bytes[1];
    }
}.start, 42 };

pub const case_3450 = .{ struct {
    const R = struct { n: u8 };
    fn List(comptime T: type) type {
        return struct {
            const Slice = []T;
            items: Slice,
            view: []const T,
            pub const empty: @This() = .{ .items = &.{}, .view = &.{} };
        };
    }
    pub fn start() u8 {
        const list: List(?R) = .empty;
        return @intCast(42 + list.items.len + list.view.len);
    }
}.start, 42 };

pub const case_3451 = .{ struct {
    const U = union(enum) { a, b, data: u8 };
    fn run(x: u8) u8 {
        const y = switch (x) {
            0 => .a,
            1 => .b,
            else => U{ .data = x },
        };
        return switch (y) {
            .a => 1,
            .b => 3,
            .data => |v| v,
        };
    }
    pub fn start() u8 {
        return run(0) + run(1) + run(38);
    }
}.start, 42 };

pub const case_3452 = .{ struct {
    fn count(comptime T: type) switch (@typeInfo(T)) {
        .@"struct" => comptime_int,
        else => unreachable,
    } {
        return switch (@typeInfo(T)) {
            .@"struct" => |info| info.field_names.len,
            else => unreachable,
        };
    }
    pub fn start() u8 {
        const n = count(@TypeOf(.{}));
        comptime {
            if (n != 0) unreachable;
        }
        return count(struct { a: u8, b: bool });
    }
}.start, 2 };

pub const case_3453 = .{ struct {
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
    const extra = 2;
}.start, 44 };

pub const case_3454 = .{ struct {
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
        buf.child.methods = &.{ .drain = escape };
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
    fn escape(c: *Child) u8 {
        const buf: *Buffer = @fieldParentPtr("child", c);
        const p: [*]const u8 = @ptrCast(buf.h.ptr);
        saved = p[0..1];
        return 1;
    }
}.start, 42 };

pub const case_3455 = .{ struct {
    const Item = struct { n: u8 };
    const Mode = enum { some, none, fail };
    fn pick(item: *Item, comptime mode: Mode) !?*Item {
        if (mode == .fail) return error.Bad;
        if (mode == .none) return null;
        return item;
    }
    const Box = struct { ptr: ?*Item };
    fn read() !u8 {
        var item = Item{ .n = 10 };
        var box = Box{ .ptr = null };
        box.ptr = try pick(&item, .some);
        if (box.ptr == null) return 2;
        box.ptr = try pick(&item, .none);
        if (box.ptr != null) return 4;
        box.ptr = try pick(&item, .fail);
        return 5;
    }
    pub fn start() u8 {
        return read() catch 42;
    }
}.start, 42 };

pub const case_3456 = .{ struct {
    const R = struct { a: ?u64, b: ?u64 };
    const S = struct { a: ?u64, b: ?u64 };
    fn setter(comptime field: []const u8) fn ([]R, u32, u32, i64) error{Bad}!u32 {
        return struct {
            fn set(items: []R, i: u32, disc: u32, val: i64) error{Bad}!u32 {
                @field(items[i], field) = if (disc != 0) @bitCast(val) else null;
                return 0;
            }
        }.set;
    }
    pub fn start() u8 {
        var items = [_]R{ .{ .a = 17, .b = null }, .{ .a = null, .b = 1 } };
        _ = setter("b")(&items, 1, 1, 25) catch return 2;
        return @intCast(items[0].a.? + items[1].b.?);
    }
}.start, 42 };

pub const case_3457 = .{ struct {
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
        saved = @intFromPtr(args[1].ctx);
        return args[0].n + p.n;
    }
}.start, 42 };

pub const case_3458 = .{ struct {
    fn keep(a: [2]u8, alias: []u8) [2]u8 {
        alias[0] = 41;
        return a;
    }
    fn flip(a: [2]u8) [2]u8 {
        return .{ a[1], a[0] };
    }
    fn again(a: [2]u8) [2]u8 {
        return flip(a);
    }
    pub fn main() u8 {
        var a = [_:7]u8{ 3, 19 };
        const saved = a;
        var b = again(keep(a, &a));
        b[0] += 5;
        return b[0] + 2 * b[1] + a[0] + saved[0] + saved[2];
    }
}.main, 81 };

pub const case_3459 = .{ struct {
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
    const t: Table(u8) = .make(.{ .{lo}, .{hi} });
    const lo: u8 = 7;
    const hi: u8 = 9;
    fn has(i: usize, x: u8) bool {
        return t.get(i).? == x;
    }
    fn unrolled() u8 {
        comptime var n: u8 = 0;
        inline for (.{ 0, 1 }) |i| {
            if (comptime has(i, lo)) n = i;
        }
        return n;
    }
    fn folded() u8 {
        return if (comptime has(0, hi)) 1 else 0;
    }
    fn folded2() u8 {
        return if (comptime has(1, lo)) 1 else 0;
    }
    fn indexed(i: usize) u8 {
        return t.get(i).?;
    }
    fn indexed2(i: usize) u8 {
        return t.get(i).? - hi;
    }
    pub fn start() u8 {
        return 37 + folded() + folded2() + unrolled() + indexed(1) - lo + indexed2(0) + 2;
    }
}.start, 42 };

pub const case_3460 = .{ struct {
    fn Box(comptime n: usize) type {
        return struct {
            data: [n]u32 align(16),
            fn read(self: *@This()) u32 {
                var copy: [2]u32 = self.data;
                self.data[0] = 15;
                copy[1] = 20;
                if (self.data[0] != 15 or copy[1] != 20) return 0;
                return copy[0] + self.data[1];
            }
        };
    }
    const Pair = Box(2);
    pub fn start() u32 {
        var box: Pair = .{ .data = .{ 12, 30 } };
        return box.read();
    }
}.start, 42 };

pub const case_3461 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { n: T, bytes: ?[:0]const u8 = null };
    }
    pub fn start() u8 {
        var b = Box(u8){ .n = 33 };
        b.bytes = "abcd";
        return b.n + @as(u8, @intCast(b.bytes.?.len));
    }
}.start, 37 };

pub const case_3462 = .{ struct {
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
        return r.bytes[1];
    }
}.start, 42 };

pub const case_3463 = .{ struct {
    fn difference(x: [2]i16) i16 {
        return x[1] - x[0];
    }
    pub fn main() i16 {
        var a = [_]i16{ -37, 52 };
        const saved = a;
        a[0] = 29;
        return difference(saved) - difference(a);
    }
}.main, 66 };

pub const case_3464 = .{ struct {
    pub fn start() u32 {
        const S = struct { foo: ?*const struct { a: u32 = 39, b: u32 } };
        var x: S = .{ .foo = null };
        x.foo = &.{ .b = 3 };
        return x.foo.?.a + x.foo.?.b;
    }
}.start, 42 };

pub const case_3465 = .{ struct {
    const Id = u64;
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

pub const case_3466 = .{ struct {
    const Catalog = union(enum) {
        items: []const Item,
        other: []const Item,
        const Item = struct { id: u8 };
        const sample: Catalog = .{ .items = &[2]Catalog.Item{ .{ .id = 7 }, .{ .id = 46 } } };
    };
    fn second(items: []const Catalog.Item) u8 {
        return items[1].id;
    }
    pub fn start() u8 {
        return second(Catalog.sample.items);
    }
}.start, 46 };

pub const case_3467 = .{ struct {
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
                return self.get(fail);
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

pub const case_3468 = .{ struct {
    fn pick(a: i32, xs: anytype, b: i32) i32 {
        if (xs.len == 3) return a - b + xs[0] + xs[1] + 3;
        return a - b + xs[0] + xs[1] + 2;
    }
    fn pass(xs: anytype) i32 {
        return pick(20, xs, 3);
    }
    pub fn start() i32 {
        return pass(.{ @as(i16, -2), 6 });
    }
}.start, 23 };

pub const case_3469 = .{ struct {
    pub fn start() u8 {
        const x = 5;
        const U = union(enum) {
            a: u8,
            fn get() u8 {
                return x;
            }
        };
        const v = U{ .a = 7 };
        _ = v;
        return U.get();
    }
}.start, 5 };

pub const case_3470 = .{ struct {
    fn Factory(comptime T: type) type {
        return struct {
            fn empty() ?T {
                return null;
            }
            fn full() ?T {
                return @as(T, undefined);
            }
        };
    }
    pub fn start() u8 {
        if (Factory(void).empty() != null) unreachable;
        return if (Factory(void).full() != null) 42 else 0;
    }
}.start, 42 };

pub const case_3471 = .{ struct {
    const f: f32 = (50 + 5) / 5.0;
    pub fn start() u8 {
        return @intFromFloat(f);
    }
}.start, 11 };

pub const case_3472 = .{ struct {
    fn fail() !void {
        return @errorCast(error.A);
    }
    pub fn start() u32 {
        const E = @typeInfo(@TypeOf(fail())).error_union.error_set;
        const names = @typeInfo(@typeInfo(@TypeOf(fail())).error_union.error_set).error_set.error_names.?;
        if (names.len != 1) return 1;
        const ok: E!u32 = @errorCast(@as(error{}!u32, 123));
        return (ok catch return 2) + names[0][0];
    }
}.start, 188 };

pub const case_3473 = .{ struct {
    const Node = struct { n: u8, link: *const Node };
    const node: Node = .{ .link = &node, .n = 42 };
    pub fn start() u8 {
        return node.link.n;
    }
}.start, 42 };

pub const case_3474 = .{ struct {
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
        return if (child(*[2]S)) 42 else 7;
    }
}.start, 7 };

pub const case_3475 = .{ struct {
    fn pick(c: u8) u8 {
        const value = blk: {
            if (c == 1) {
                break :blk '\n';
            } else if (c == 2) {
                break :blk 0;
            } else {
                break :blk c;
            }
        };
        return value;
    }
    pub fn start() u8 {
        if (pick(1) != 10) return 1;
        if (pick(2) != 0) return 2;
        return pick(42);
    }
}.start, 42 };

pub const case_3476 = .{ struct {
    const Row = struct { name: []const u8 };
    const Box = struct {
        list: []const Row,
        fn init(items: []const Row) Box {
            return .{ .list = items };
        }
        inline fn idx(b: Box, name: []const u8) u32 {
            inline for (b.list, 0..) |r, i| {
                if (r.name.ptr == name.ptr) return i;
            }
            @compileError("missing");
        }
    };
    const a: Box = .init(&.{ .{ .name = "abc" }, .{ .name = "foo" } });
    pub fn start() u32 {
        return a.idx("foo") + 41;
    }
}.start, 42 };

pub const case_3477 = .{ struct {
    const T = extern struct { size: usize, next: [*c]T = null };
    const U = extern struct { size: usize };
    var a: T = .{ .size = 20 };
    var b: T = .{ .size = 19, .next = &a };
    const fixed: T = .{ .size = 1 };
    var other: U = .{ .size = 1 };
    var p: [*c]T = &b;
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
}.start, 21 };

pub const case_3478 = .{ struct {
    const U = union(enum) { next, value: u8 };
    fn walk(first: *U, last: *U) u8 {
        var p = first;
        while (true) switch (p.*) {
            .next => p = last,
            .value => |*v| {
                v.* += 1;
                return v.*;
            },
        };
    }
    pub fn start() u8 {
        var tail = U{ .value = 41 };
        var head: U = .next;
        return walk(&head, &tail);
    }
}.start, 42 };

pub const case_3479 = .{ struct {
    const U = union(enum) { v: u8, w: u8 };
    fn F(comptime T: type) type {
        const E = error{Bad};
        return *const fn (u8) E!T;
    }
    inline fn fill(comptime T: type) void {
        comptime {
            const fields = @typeInfo(T).@"union".field_names;
            var rows: [2]struct { []const u8, F(T) } = undefined;
            for (fields, 0..) |name, i| {
                const f = struct {
                    fn parse(x: u8) !T {
                        return @unionInit(T, name, x);
                    }
                }.parse;
                rows[i] = .{ name, f };
            }
            if ((rows[0][1](17) catch unreachable).v != 17) @compileError("first");
            if ((rows[1][1](42) catch unreachable).w != 42) @compileError("second");
        }
    }
    pub fn start() u8 {
        fill(U);
        return 42;
    }
}.start, 42 };

pub const case_3480 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            data: *const Data,
            const Data = struct {
                pad: u64 = 0,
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

pub const case_3481 = .{ struct {
    fn pick(comptime T: type, a: []const T, b: []const T) u16 {
        if (a.len != b.len) return a[1];
        return b[1];
    }
    pub fn start() u16 {
        const xs = [_]u16{ 9, 530, 33 };
        return pick(u16, xs[0..], xs[1..]) - 500 + pick(u8, "xy", "\x05z") + pick(u8, "x\x07", "");
    }
}.start, 159 };

pub const case_3482 = .{ struct {
    const Item = struct { n: u8 };
    fn pick(take: bool) u8 {
        var x: ?Item = if (take) Item{ .n = 4 } else null;
        const old = x;
        if (!take) x = Item{ .n = 8 };
        if ((old != null) != take) unreachable;
        return x.?.n;
    }
    pub fn start() u8 {
        return pick(true) * 10 + pick(false);
    }
}.start, 48 };

pub const case_3483 = .{ struct {
    const k = 11;
    const count = 3;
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
}.main, 133 };

pub const case_3484 = .{ struct {
    const Item = struct { n: u8 };
    fn find(items: []Item, n: u8) u8 {
        const found = out: {
            for (items) |*item| {
                if (item.n == n) break :out item;
            }
            break :out null;
        };
        if (found) |item| return item.n;
        return 2;
    }
    pub fn start() u8 {
        var items = [_]Item{ .{ .n = 3 }, .{ .n = 40 } };
        return find(&items, 40) + find(&items, 9);
    }
}.start, 42 };

pub const case_3485 = .{ struct {
    var state: u8 = 9;
    fn write(dst: *u8) void {
        dst.* = 42;
    }
    fn run() void {
        write(&state);
    }
    pub fn start() u8 {
        run();
        return state;
    }
}.start, 42 };

pub const case_3486 = .{ struct {
    fn List(T: type) type {
        return struct {
            items: []T,
            fn put(self: *@This(), item: T) void {
                self.items[0] = item;
            }
        };
    }
    pub fn start() u8 {
        var slots: [1]?[]u8 = .{null};
        var list: List(?[]u8) = .{ .items = &slots };
        var bytes = [_]u8{43};
        list.put(&bytes);
        return list.items[0].?[0];
    }
}.start, 43 };

pub const case_3487 = .{ struct {
    const bias = 1;
    const extra = 251;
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

pub const case_3488 = .{ struct {
    const Entry = struct { id: u32 };
    fn open(n: u8) error{ Retry, Missing, Denied }!Entry {
        if (n == 0) return error.Retry;
        if (n == 1) return error.Missing;
        if (n == 2) return error.Denied;
        return .{ .id = n };
    }
    fn find(n: u8) !u32 {
        var i: u8 = 0;
        outer: while (i < 2) : (i += 1) {
            var first = true;
            again: while (true) {
                const item = open(if (first) n else 3) catch |err| switch (err) {
                    error.Retry => {
                        first = false;
                        continue :again;
                    },
                    error.Missing => continue :outer,
                    error.Denied => |e| return e,
                };
                return item.id;
            }
        }
        return 5;
    }
    pub fn start() u32 {
        return (find(0) catch 7) * 10 + (find(1) catch 7);
    }
}.start, 35 };

pub const case_3489 = .{ struct {
    fn wrap(dst: []u8) error{Empty}![]const u8 {
        if (dst.len == 0) return error.Empty;
        var src = [_]u8{ 41, 1 };
        return copy(dst, &src);
    }
    pub fn start() u8 {
        var buf = [_]u8{0};
        const bytes = wrap(&buf) catch return 1;
        return bytes[0] + 1;
    }
    fn copy(dst: []u8, src: []const u8) []const u8 {
        dst[0] = src[0];
        return dst;
    }
}.start, 42 };

pub const case_3490 = .{ struct {
    fn check(comptime T: type, a: T, b: T) !void {
        if (a != b) return error.Different;
    }
    pub fn start() u8 {
        const E = @Enum(u8, .exhaustive, &.{ "a", "b" }, &.{ 5, 42 });
        check(E, E.a, E.a) catch return 1;
        check(E, E.a, E.b) catch return 42;
        return 2;
    }
}.start, 42 };

pub const case_3491 = .{ struct {
    const Row = struct { names: [][]const u8 };
    fn copy(dst: []Row, src: []const Row) void {
        @memcpy(dst[0..src.len], src);
    }
    fn escape(dst: []Row) void {
        var names = [_][]const u8{"a"};
        const src = [_]Row{.{ .names = &names }};
        copy(dst, &src);
    }
    pub fn start() usize {
        var dst: [1]Row = undefined;
        escape(&dst);
        return dst[0].names.len;
    }
}.start, 1 };

pub const case_3492 = .{ struct {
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
        const Reader = S.Wrap(S.A);
        return Reader.read() catch 17;
    }
}.start, 42 };

pub const case_3493 = .{ struct {
    const Row = struct { weight: u64, text: []const u8 };
    const rows = [_]Row{ .{ .weight = 3, .text = "" }, .{ .text = "ab", .weight = 7 } };
    fn sum() u64 {
        var n: u64 = 0;
        for (rows) |row| {
            n += row.weight * row.text.len;
            for (row.text) |byte| n += byte;
        }
        return n;
    }
    pub fn start() u64 {
        return sum() + (comptime sum());
    }
}.start, 418 };

pub const case_3494 = .{ struct {
    const A = struct {
        n: u8,
        fn get(self: A) !u8 {
            if (self.n == 0) return error.Empty;
            return self.n;
        }
    };
    fn run(a: A) error{Empty}!u8 {
        return try a.get();
    }
    pub fn start() u8 {
        const value = run(.{ .n = 37 }) catch return 1;
        return run(.{ .n = 0 }) catch value + 5;
    }
}.start, 42 };

pub const case_3495 = .{ struct {
    const T = extern union {
        x: *const fn () callconv(.c) void,
    };
    pub fn start() usize {
        return @sizeOf(T);
    }
}.start, 8 };

pub const case_3496 = .{ struct {
    pub fn start() u8 {
        var bytes = [_]u8{ 1, 2, 3, 4, 5, 6 };
        inline for (0..2) |i| {
            @memmove(bytes[i..][0..3], bytes[i + 1 ..][0..3]);
        }
        return bytes[0] * 10 + bytes[3];
    }
}.start, 25 };

pub const case_3497 = .{ struct {
    const U = union(enum) { value: u8, none };
    const R = struct { u: U, n: u8 };
    fn convert(r: R) !R {
        return switch (r.u) {
            .value => |n| .{ .u = .none, .n = n },
            else => r,
        };
    }
    pub fn start() u8 {
        const a = convert(.{ .u = .{ .value = 40 }, .n = 7 }) catch return 0;
        const b = convert(.{ .u = .none, .n = 2 }) catch return 0;
        return a.n + b.n;
    }
}.start, 42 };

pub const case_3498 = .{ struct {
    const Flags = packed struct(u8) { shift: bool = false, bits: u7 = 0 };
    const Key = struct { code: u32, mods: Flags = .{} };
    fn run(mask: u8) u8 {
        var key: Key = .{ .code = 7 };
        key.mods = @bitCast(mask -| 1);
        return @bitCast(key.mods);
    }
    pub fn start() u8 {
        return run(0) + run(172);
    }
}.start, 171 };

pub const case_3499 = .{ struct {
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
        var h = box.b.*;
        bind(&box.b, &h);
        const saved = box.b;
        if (saved.* != null) return 1;
        h = box.a.*;
        return saved.*.?.n;
    }
}.start, 42 };

pub const case_3500 = .{ struct {
    pub fn start() usize {
        const U = union(enum) {};
        return @sizeOf(*U);
    }
}.start, 8 };

pub const case_3501 = .{ struct {
    const R = extern struct { a: u32, b: u32 };
    fn read(p: *align(16) R) u32 {
        if (@TypeOf(&p.a) != *align(16) u32 or @TypeOf(&p.b) != *align(4) u32) unreachable;
        return p.b;
    }
    pub fn start() u32 {
        var r: R align(16) = .{ .a = 1, .b = 42 };
        return read(&r);
    }
}.start, 42 };

pub const case_3502 = .{ struct {
    fn other() u32 {
        const r = (struct { a: u32 = 12 }){};
        return r.a;
    }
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

pub const case_3503 = .{ struct {
    const Item = union(enum) { code: u8, empty };
    fn Box(comptime T: type, comptime small: bool) type {
        if (small) return u8;
        return struct {
            value: T,
            fn read(self: @This()) u8 {
                return self.value.code;
            }
        };
    }
    pub fn start() u8 {
        const b = Box(Item, false){ .value = .{ .code = 42 } };
        return b.read();
    }
}.start, 42 };

pub const case_3504 = .{ struct {
    const Node = struct { n: u8 };
    fn read(p: *const ?*Node) ?*Node {
        return p.*;
    }
    fn set(p: *?*Node) void {
        p.* = read(p);
    }
    pub fn start() u8 {
        var slot: ?*Node = null;
        set(&slot);
        return 42;
    }
}.start, 42 };

pub const case_3505 = .{ struct {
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
        saved = @intFromPtr(item.buf.ptr);
        return item.buf[0] + offset;
    }
    pub fn start() u8 {
        var buf = [_]u8{39};
        var item = Item{ .buf = &buf, .context = null };
        return run(read, .{ &item, 3 });
    }
}.start, 42 };

pub const case_3506 = .{ struct {
    fn Context(comptime K: type) type {
        return struct {
            pub const read = make(K, @This());
        };
    }
    fn make(comptime K: type, comptime C: type) fn (C, K) u8 {
        return struct {
            fn read(_: C, key: K) u8 {
                return @intCast(key[1]);
            }
        }.read;
    }
    fn apply(ctx: anytype, key: anytype) u8 {
        return ctx.read(key);
    }
    pub fn start() u8 {
        const ctx = Context([3]u8){};
        const key = [3]u8{ 1, 42, 5 };
        return apply(ctx, key);
    }
}.start, 42 };

pub const case_3507 = .{ struct {
    const Event = union(enum) { ready, data: usize, text: []const u8 };
    fn Queue(comptime T: type) type {
        return struct {
            buf: [2]T = undefined,
            index: usize = 1,
            fn pop(self: *@This()) T {
                const event = self.buf[self.index];
                if (self.index != 0) self.index = 0;
                return event;
            }
        };
    }
    pub fn start() u8 {
        var q: Queue(Event) = undefined;
        q.index = 1;
        q.buf[1] = .{ .data = 42 };
        const event = q.pop();
        return @intCast(event.data + q.index);
    }
}.start, 42 };

pub const case_3508 = .{ struct {
    const A = extern struct { n: u8 };
    const B = extern struct { n: u8 };
    const Out = struct { second: bool, n: u8 };
    fn classify(x: anytype) Out {
        return .{
            .second = switch (@TypeOf(x)) {
                A => false,
                B => true,
                else => @compileError("bad type"),
            },
            .n = x.n,
        };
    }
    pub fn start() u8 {
        const a = classify(A{ .n = 11 });
        const b = classify(B{ .n = 31 });
        if (a.second or !b.second) return 0;
        return a.n + b.n;
    }
}.start, 42 };

pub const case_3509 = .{ struct {
    const Inner = packed struct {
        n: u6,
        const none: Inner = .{ .n = 40 };
    };
    const Item = packed struct { flag: u2, inner: Inner = .none };
    const item: Item = .{ .flag = 2 };
    pub fn start() u8 {
        const v = item;
        return @as(u8, v.inner.n) + v.flag;
    }
}.start, 42 };

pub const case_3510 = .{ struct {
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
        w.buffer = w.buffer[1..];
        return w.buffer[0];
    }
}.start, 7 };

pub const case_3511 = .{ struct {
    fn View(comptime T: type) type {
        return struct {
            fn measure() u8 {
                return @sizeOf([*]T);
            }
        };
    }
    pub fn start() u8 {
        return View(u32).measure() + View([2]u32).measure() + View(void).measure();
    }
}.start, 24 };

pub const case_3512 = .{ struct {
    const Block = struct { slice: [:null]const ?[*:0]const u8 };
    const T = struct {
        block: Block,
        pub const initial: T = init: {
            const b: Block = .{ .slice = &.{} };
            break :init .{ .block = b };
        };
    };
    pub fn start() u8 {
        const t: T = .initial;
        return if (t.block.slice.len == 0 and t.block.slice[0] == null) 42 else 0;
    }
}.start, 42 };

pub const case_3513 = .{ struct {
    fn size(v: anytype) usize {
        const info = @typeInfo(@TypeOf(v)).@"struct";
        var sum: usize = 0;
        inline for (info.field_names, info.field_types) |name, T| {
            if (T == usize) sum += @field(v, name) else sum += @field(v, name).len;
        }
        return sum;
    }
    fn pass(v: anytype) usize {
        return size(v);
    }
    pub fn start() usize {
        const T = struct { []const u8, usize };
        return pass(T{ "abc", 39 });
    }
}.start, 42 };

pub const case_3514 = .{ struct {
    fn check(fail: bool, n: *u8) error{Bad}!void {
        defer n.* += 1;
        return if (fail) error.Bad else {};
    }
    pub fn start() u8 {
        var n: u8 = 0;
        check(false, &n) catch return 0;
        check(true, &n) catch return n;
        return 3;
    }
}.start, 2 };

pub const case_3515 = .{ struct {
    fn run() !u8 {
        const Label = struct { text: []const u8 };
        const Result = union(enum) {
            none,
            bytes: []const u8,
            fn forward(self: @This()) @This() {
                return self;
            }
        };
        const Input = union(enum) {
            label: Label,
            empty,
            fn read(self: @This()) !Result {
                switch (self) {
                    .label => |v| return .{ .bytes = v.text },
                    .empty => return error.Empty,
                }
            }
        };
        const Box = struct { input: Input };
        var box: Box = .{ .input = .{ .label = .{ .text = "a*" } } };
        _ = &box;
        const result = try box.input.read();
        const copy = result.forward();
        switch (copy) {
            .bytes => |bytes| return bytes[1],
            else => return 0,
        }
    }
    pub fn start() u8 {
        return run() catch 1;
    }
}.start, 42 };

pub const case_3516 = .{ struct {
    fn choose(comptime invalid: bool, ok: bool) u8 {
        if (ok) return 42;
        var x: u8 = if (invalid) unreachable else 3;
        x += 1;
        return x;
    }
    pub fn start() u8 {
        return choose(true, true);
    }
}.start, 42 };

pub const case_3517 = .{ struct {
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
            const base = Item.make(0x2a_0000000000000000_0000000000000000_0000000000000007) catch unreachable;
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
}.start, 42 };

pub const case_3518 = .{ struct {
    const Handle = struct { ptr: ?*anyopaque };
    const Message = struct { bytes: []const u8 };
    const Timeout = union(enum) { none, after: u8 };
    pub fn start() u8 {
        var bytes = [_]u8{ 7, 42 };
        const h = Handle{ .ptr = null };
        var msgs = [_]Message{.{ .bytes = &bytes }};
        const timeout = Timeout{ .after = 1 };
        var total: u8 = 0;
        for (0..2) |_| {
            const err, const count = read(9, h, &msgs, timeout);
            if (err != null) return 2;
            total += @intCast(count);
        }
        return total;
    }
    fn read(n: u8, h: Handle, msgs: []Message, timeout: Timeout) struct { ?error{Full}, usize } {
        _ = timeout;
        _ = n;
        return .{ null, next(h, msgs) };
    }
    fn next(h: Handle, msgs: []Message) u8 {
        _ = h;
        return msgs[0].bytes[0];
    }
}.start, 14 };

pub const case_3519 = .{ struct {
    const width = 24;
    const File = struct { path: []const u8, size: u64, digest: [width]u8 };
    const Info = struct { bytes: []const u8 };
    const Module = struct { offset: usize, name: []const u8, info: ?(error{Bad}!Info) };
    fn lend(files: []const File, dst: []Module, src: []Module) usize {
        return measure(files) + copy(dst, src);
    }
    pub fn start() usize {
        var f: [2]File = undefined;
        var a: [2]Module = undefined;
        var b: [2]Module = undefined;
        f[1].size = 13;
        b[1].offset = 29;
        return lend(&f, &a, &b);
    }
    fn measure(items: anytype) usize {
        const view: []const u8 = @ptrCast(items);
        if (!@typeInfo(@TypeOf(items)).pointer.attrs.@"const") return 0;
        return view.len + items[1].size;
    }
    fn copy(dst: anytype, src: anytype) usize {
        const bytes: []u8 = @ptrCast(dst);
        const out: []Module = @ptrCast(@alignCast(bytes));
        @memcpy(out, src);
        return out[1].offset + bytes.len;
    }
}.start, 250 };

pub const case_3520 = .{ struct {
    const Location = struct { file: []const u8 };
    const Symbol = struct { location: ?Location };
    const Output = struct { file: []const u8, n: u8 };
    fn make(bytes: []const u8) Symbol {
        return .{ .location = if (bytes.len == 0) null else .{ .file = bytes } };
    }
    pub fn start() u8 {
        var out = Output{ .file = "z", .n = 0 };
        lend(&out);
        return out.n;
    }
    fn lend(out: *Output) void {
        var bytes = [_]u8{ 3, 42 };
        relay(out, make(&bytes));
    }
    fn relay(out: *Output, symbol: Symbol) void {
        bridge(out, symbol);
    }
    fn bridge(out: *anyopaque, symbol: Symbol) void {
        if (symbol.location) |sl| consume(out, sl);
    }
    fn consume(out: *anyopaque, sl: Location) void {
        const dest: *Output = @ptrCast(@alignCast(out));
        dest.file = sl.file;
    }
}.start, 0 };

pub const case_3521 = .{ struct {
    const Other = union(enum) { raw: []const u8, decoded: []const u8 };
    const Piece = union(enum) {
        raw: []const u8,
        decoded: []const u8,
        pub const fallback: Piece = .{ .decoded = "xyz" };
    };
    const Item = struct { part: Piece = Piece.fallback };
    pub fn start() u8 {
        const it: Item = .{ .part = .{ .raw = "abc" } };
        return it.part.raw[1];
    }
}.start, 98 };

pub const case_3522 = .{ struct {
    fn address(comptime T: type, value: T) usize {
        const ptr = value catch return 1;
        return @intFromPtr(ptr.?);
    }
    pub fn start() usize {
        const E = error{ Z, A };
        var a: E = error.Z;
        var b: *const [5:0]u8 = @ptrFromInt(4096);
        var c: ?[*:0]u8 = null;
        var x: u8 = 0;
        _ = .{ &a, &b, &c, &x };
        const T = E!?[*:0]const u8;
        if (@TypeOf(a, b, c) != T or @TypeOf(a, c, b) != T) return 1;
        if (@TypeOf(b, a, c) != T or @TypeOf(b, c, a) != T) return 2;
        if (@TypeOf(c, a, b) != T or @TypeOf(c, b, a) != T) return 3;
        const err = switch (x) {
            0 => a,
            1 => b,
            else => c,
        };
        const ptr = switch (x) {
            0 => b,
            1 => c,
            else => a,
        };
        const nil = switch (x) {
            0 => c,
            1 => a,
            else => b,
        };
        if (@TypeOf(err) != T or err != error.Z) return 4;
        const absent = nil catch return 5;
        if (absent != null) return 6;
        return address(@TypeOf(err, ptr), ptr);
    }
}.start, 4096 };

pub const case_3523 = .{ struct {
    pub fn main() u8 {
        var a = [3]f16{ -1.5, 0.25, 42.5 };
        var v: @Vector(3, f32) = a;
        a[0] = 0;
        const b: [3]f64 = v;
        v[2] = 0;
        if (b[0] != -1.5 or b[1] != 0.25 or b[2] != 42.5) return 1;
        return 42;
    }
}.main, 42 };

pub const case_3524 = .{ struct {
    fn split(comptime T: type, ok: bool, text: []const T) ?struct { []const T, []const T } {
        if (!ok) return null;
        return .{ text[0..1], text[1..] };
    }
    fn read(pair: struct { []const u8, []const u8 }, left: bool) u8 {
        const first = pair[0];
        const second = pair[1];
        return if (left) first[0] else second[0];
    }
    fn score(comptime T: type, a: T, b: T) u8 {
        if (a) |x| return read(x, true);
        if (b) |x| return read(x, false);
        return 3;
    }
    inline fn compare(a: anytype, b: anytype) u8 {
        const T = @TypeOf(a, b);
        return score(T, a, b);
    }
    pub fn start() u8 {
        const present = split(u8, true, "AB");
        return compare(null, split(u8, false, "abc")) + compare(null, present) + compare(present, null);
    }
}.start, 134 };

pub const case_3525 = .{ struct {
    const R = struct { empty: []const u8 = "", text: []const u8 = "ac" };
    fn make() R {
        return .{};
    }
    pub fn start() u8 {
        const r = make();
        if (r.empty.len != 0 or r.text.len != 2) return 1;
        return r.text[1];
    }
}.start, 99 };

pub const case_3526 = .{ struct {
    inline fn a() comptime_int {
        return 2;
    }
    inline fn b() comptime_int {
        return 1 << (a() - 1);
    }
    inline fn c() comptime_int {
        return 1 << (b() + 0);
    }
    inline fn d() comptime_int {
        return 1 << (c() - 2);
    }
    inline fn e() comptime_int {
        return 1 << (d() - 1);
    }
    inline fn f() comptime_int {
        return 1 << (e() - 5);
    }
    inline fn g() comptime_int {
        return 1 << (f() - 1);
    }
    pub fn answer() u16 {
        return g();
    }
}.answer, 128 };

pub const case_3527 = .{ struct {
    const offset = 5;
    fn make(comptime n: u8) type {
        const c: u8 = n + offset;
        return struct {
            fn get() u8 {
                return c + n;
            }
        };
    }
    pub fn start() u8 {
        const c = 3;
        return make(2).get() * c + make(9).get();
    }
}.start, 50 };

pub const case_3528 = .{ struct {
    fn labels(comptime T: type) []const [:0]const u8 {
        return switch (@typeInfo(T)) {
            .@"struct" => |info| info.field_names,
            .@"union" => |info| info.field_names,
            .@"enum" => |info| info.field_names,
            .error_set => |info| info.error_names.?,
            else => comptime unreachable,
        };
    }
    fn read(i: usize) u8 {
        const E = enum { a, b };
        const Errors = error{Bad};
        const U = union { x: u8, y: void };
        const S = struct { a: bool, long: u8 };
        const tags = labels(E);
        const errors = labels(Errors);
        const variants = labels(U);
        if (tags[i][0] != 'b' or errors[0][1] != 'a' or variants[i][0] != 'y') return 2;
        const names = labels(S);
        if (names.len != 2 or names[i].len != 4) return 1;
        return names[i][2];
    }
    pub fn start() u8 {
        return read(1);
    }
}.start, 110 };

pub const case_3529 = .{ struct {
    const E = enum(u8) { _ };
    pub fn start() u8 {
        return @sizeOf(E);
    }
}.start, 1 };

pub const case_3530 = .{ struct {
    fn emit(comptime x: u8, i: usize) u8 {
        return @intCast(x + i);
    }
    fn fill(out: [*]u8, start: usize) void {
        const text = "abcd";
        inline for (out, text[1..3], start..5) |*p, c, i| p.* = emit(c, i);
    }
    pub fn main() usize {
        var out: [2]u8 = undefined;
        fill(&out, 3);
        return @as(usize, out[0]) * 256 + out[1];
    }
}.main, 25959 };

pub const case_3531 = .{ struct {
    const b = @import("builtin");
    pub fn start() u8 {
        const backend = @tagName(b.zig_backend);
        if (backend.len != 13 or backend[7] != 'x') return 1;
        return @tagName(b.target.os.tag)[0];
    }
}.start, 108 };

pub const case_3532 = .{ struct {
    fn leaf() u8 {
        return 7;
    }
    fn mid() u8 {
        return leaf();
    }
    pub fn start() u8 {
        var n: u8 = 0;
        inline for (0..6) |_| n += comptime mid();
        return n;
    }
}.start, 42 };

pub const case_3533 = .{ struct {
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
        return read(void, Make(u8), Make(u8)) * 10 + read(void, Make(u8), Make(u16));
    }
}.start, 12 };

pub const case_3534 = .{ struct {
    const Row = [2]u64;
    const initial = Row{ 7, 26 };
    fn Table(comptime row: Row) type {
        return struct {
            fn read() u64 {
                return row[1];
            }
        };
    }
    fn rows() Row {
        comptime var row = initial;
        inline for (&row) |*item| item.* += 9;
        const A = Table(row);
        row[1] = 7;
        const B = Table(row);
        return Row{ A.read(), B.read() };
    }
    pub fn start() u8 {
        const a = rows();
        return @intCast(a[0] + a[1]);
    }
}.start, 42 };

pub const case_3535 = .{ struct {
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
        return read(Meta.Tag(A).first);
    }
}.start, 17 };

pub const case_3536 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            fn get(value: anytype, present: bool) ?T {
                return if (present) value else null;
            }
        };
    }
    pub fn start() u8 {
        return Table(u5).get(@as(u5, 23), true) orelse return 99;
    }
}.start, 23 };

pub const case_3537 = .{ struct {
    fn read(v: anytype) u8 {
        return v.a.x + v.b[1].x + v.c.y;
    }
    const C = struct { y: u8 = 9 };
    pub fn start() u8 {
        return read(.{ .a = .{ .x = 30 }, .b = .{ 7, .{ .x = 3 } }, .c = C{} });
    }
}.start, 42 };

pub const case_3538 = .{ struct {
    const U = union(enum) {
        const Item = struct { n: u8 };
        a: ?Item,
        other,
    };
    fn read(u: *const U) u8 {
        switch (u.*) {
            .a => |opt| if (opt) |p| return p.n,
            .other => return 0,
        }
        return 11;
    }
    pub fn start() u8 {
        const u: U = .{ .a = .{ .n = 31 } };
        const v: U = .{ .a = null };
        return read(&u) + read(&v);
    }
}.start, 42 };

pub const case_3539 = .{ struct {
    fn f(x: i4) i64 {
        return x *% 2;
    }
    pub fn start() i64 {
        return f(-8);
    }
}.start, 0 };

pub const case_3540 = .{ struct {
    const Root = @This();
    const Item = struct { n: u8 };
    const Other = struct { n: u8 };
    const Family = enum { alpha, beta };
    const Kind = enum {
        a,
        b,
        inline fn family(k: Kind) Family {
            return switch (k) {
                .a => .beta,
                .b => .alpha,
            };
        }
    };
    fn pick(k: Kind) *const Item {
        return switch (k) {
            inline else => |v| &@field(Root, @tagName(v.family())).table.item,
        };
    }
    pub fn start() u8 {
        return 10 * pick(.a).n + pick(.b).n;
    }
    const alpha = struct {
        const table = struct {
            const item: Item = .{ .n = 2 };
        };
    };
    const beta = struct {
        const table = struct {
            const item: Item = .{ .n = 7 };
        };
    };
}.start, 72 };

pub const case_3541 = .{ struct {
    fn write(out: anytype) void {
        if (@TypeOf(out.*) == []const u8) {
            out.* = "ok";
        } else if (@TypeOf(out.*) == bool) {
            out.* = true;
        } else if (@TypeOf(out.*) == u32) {
            out.* = 1234;
        } else out.* = .b;
    }
    fn update(T: type, value: *T) void {
        inline for (@typeInfo(T).@"struct".field_names) |name| write(&@field(value, name));
    }
    pub fn start() u8 {
        const Config = struct { mode: enum { a, b }, other: enum { b, a }, text: []const u8, flag: bool, count: u32 };
        var value: Config = .{ .mode = .a, .other = .a, .text = "", .flag = false, .count = 0 };
        update(Config, &value);
        if (value.text.len != 2 or !value.flag or value.count != 1234) return 1;
        return if (value.mode == .b and value.other == .b) 42 else 3;
    }
}.start, 42 };

pub const case_3542 = .{ struct {
    fn relay() !void {
        errdefer @compileError("reachable");
        return try leaf();
    }
    pub fn start() u8 {
        relay() catch return 1;
        return 42;
    }
    fn leaf() error{}!void {}
}.start, 42 };

pub const case_3543 = .{ struct {
    comptime {
        const x: u8 = 4;
        _ = @shlWithOverflow(x, 0);
        _ = @divExact(x, 2);
    }
    pub fn start() u8 {
        return 7;
    }
}.start, 7 };

pub const case_3544 = .{ struct {
    fn update(comptime T: type, p: *T) void {
        switch (@typeInfo(T)) {
            .@"struct" => |info| inline for (info.field_types, info.field_names) |F, name| {
                if (F != u16) update(F, &@field(p, name));
            },
            .@"union" => |info| {
                const q = &@field(p, info.field_names[1]);
                q.* = @byteSwap(q.*);
            },
            else => unreachable,
        }
    }
    pub fn start() u16 {
        const Inner = extern struct { u: extern union { a: u16, b: u16 } };
        const Outer = extern struct { guard: u16, inner: Inner };
        var r = Outer{ .guard = 9, .inner = .{ .u = .{ .b = 0x1234 } } };
        update(Outer, &r);
        if (r.guard != 9) return 0;
        return r.inner.u.b;
    }
}.start, 13330 };

pub const case_3545 = .{ struct {
    const Node = struct { v: u32 };
    const Map = struct { bytes: [*]u8, ptr: ?*Node, len: usize };
    const R = struct { src: [:0]u8, map: Map, count: usize };
    fn view(p: [*]align(8) u8) []R {
        const x: [*]R = @ptrCast(p);
        return x[0..2];
    }
    pub fn start() usize {
        var data: [128]u8 align(8) = undefined;
        const p = view(&data);
        return @intFromPtr(p.ptr + 1) - @intFromPtr(p.ptr);
    }
}.start, 48 };

pub const case_3546 = .{ struct {
    fn leaf(x: u32) !void {
        if (x == 2) return error.B;
    }
    fn middle(x: u32) !void {
        leaf(x) catch |err| return err;
    }
    fn top(x: u32) !void {
        if (x == 0) return error.A;
        middle(x) catch |err| return err;
        top(x - 1) catch |err| {
            if (err == error.A) return error.C;
            return err;
        };
    }
    fn code(x: u32) u32 {
        top(x) catch |err| return switch (err) {
            error.A => 1,
            error.B => 2,
            error.C => 3,
        };
        return 0;
    }
    pub fn start() u32 {
        return code(0) * 1000 + code(1) * 100 + code(2) * 10 + code(4);
    }
}.start, 1322 };

pub const case_3547 = .{ struct {
    pub fn start() u8 {
        var x: u8 = 42;
        _ = &x;
        const S = struct { n: @TypeOf(x + 250) };
        const value: S = .{ .n = x };
        return value.n;
    }
}.start, 42 };

pub const case_3548 = .{ struct {
    const Buffer = struct { len: u32 = 2, data: [4]u32 = undefined };
    threadlocal var buf: Buffer = .{};
    pub fn start() u8 {
        buf.data[1] = 40;
        return @intCast(buf.data[1] + buf.len);
    }
}.start, 42 };

pub const case_3549 = .{ struct {
    const Version = struct {
        major: usize = 1,
        pre: ?[]const u8 = null,
        build: ?[]const u8 = null,
    };
    fn parse(input: []const u8) Version {
        var v = Version{};
        if (v.pre != null) return v;
        v.pre = input[1..];
        v.build = input[input.len..];
        return v;
    }
    pub fn start() usize {
        var v = parse("-rc");
        const copy = v;
        v.pre = null;
        if (v.pre != null) return 1;
        const empty = copy.build orelse return 2;
        const pre = copy.pre orelse return 3;
        return pre[0] + pre.len + empty.len;
    }
}.start, 116 };

pub const case_3550 = .{ struct {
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
}.blocks, 16 };

pub const case_3551 = .{ struct {
    const Tag = enum { a, b, c };
    fn run(t: Tag) u32 {
        var i: u32 = 0;
        var score: u32 = 0;
        while (i < 3) : (i += 1) {
            if (i == 1) {
                score += 10;
            } else sw: switch (t) {
                .a => continue :sw .c,
                .b => {
                    score += 2;
                },
                .c => {
                    score += 5;
                },
            }
            score += 1;
        }
        return score;
    }
    pub fn start() u32 {
        return run(.a);
    }
}.start, 23 };

pub const case_3552 = .{ struct {
    fn probe(bytes: []const u8) u8 {
        const V = @Vector(8, u8);
        const mask = @as(V, bytes[0..8].*) == @as(V, @splat('x'));
        const lanes = V{ 0, 1, 2, 3, 4, 5, 6, 7 };
        const high: V = @splat(255);
        const selected = @select(u8, mask, lanes, high);
        if (selected[6] != 255 or selected[7] != 7) return 1;
        return @reduce(.Max, selected);
    }
    pub fn main() u8 {
        return probe(".......x");
    }
}.main, 255 };

pub const case_3553 = .{ struct {
    const Format = struct { columns: u8, lines: u8 };
    fn Page(comptime format: Format) type {
        return struct {
            fn width() usize {
                return if (format.columns == 3) 5 else 7;
            }
            const Row = struct {
                cells: [size]u8,
                const size = width() * format.lines;
            };
            const Reader = struct {
                fn read(input: Row) u8 {
                    var row: Row = undefined;
                    row.cells = input.cells;
                    return @intCast(row.cells[row.cells.len - 1] + row.cells.len);
                }
            };
            fn init(byte: u8) Row {
                return .{ .cells = @splat(byte) };
            }
        };
    }
    pub fn start() u8 {
        const row = P.init(8);
        return P.Reader.read(row);
    }
    const P = Page(.{ .lines = 4, .columns = 3 });
}.start, 28 };

pub const case_3554 = .{ struct {
    const Tag = enum { a, b, c };
    fn run(t: Tag) u32 {
        var i: u32 = 0;
        var score: u32 = 0;
        while (i < 3) : (i += 1) {
            if (i == 1) {
                score += 10;
            } else sw: switch (t) {
                .a => continue :sw .b,
                .b => {
                    score += 2;
                },
                .c => {
                    score += 5;
                },
            }
            score += 1;
        }
        return score;
    }
    pub fn start() u32 {
        return run(.a);
    }
}.start, 17 };

pub const case_3555 = .{ struct {
    const R = struct { pair: struct { usize, usize }, last: usize };
    fn step(i: usize, stop: usize) error{ Wait, Full }!void {
        if (i == stop) return error.Wait;
        if (i == 7) return error.Full;
    }
    fn mark(p: *usize) usize {
        p.* += 10;
        return 9;
    }
    fn pick(n: usize, stop: usize) usize {
        var x: usize = 4;
        var calls: usize = 0;
        done: {
            const r: R = .{ .pair = for (0..n) |i| {
                step(i, stop) catch |err| switch (err) {
                    error.Wait => {
                        if (i != 0) break .{ 3, i };
                        x += 17;
                        break :done;
                    },
                    else => break .{ 5, i },
                };
                x += 1;
            } else .{ mark(&calls), n }, .last = mark(&calls) };
            x += r.pair.@"0" * 100 + r.pair.@"1";
        }
        return x + 21 + calls * 1000;
    }
    pub fn start() usize {
        if (pick(0, 0) != 20925) return 1;
        if (pick(3, 1) != 10327) return 2;
        return pick(3, 0);
    }
}.start, 42 };

pub const case_3556 = .{ struct {
    const Scope = struct {
        label: ?Label = null,
        const Label = struct { token: u8, used: bool = false };
    };
    fn make() Scope {
        return .{};
    }
    fn run(n: ?u8) u8 {
        var scope = make();
        if (n) |token| scope.label = .{ .token = token };
        const label = scope.label orelse return 7;
        return if (label.used) 0 else label.token;
    }
    pub fn start() u8 {
        return run(null) + run(42);
    }
}.start, 49 };

pub const case_3557 = .{ struct {
    const Range = struct { start: u64, end: u64 };
    const Header = struct { range: ?Range, label: []const u8 };
    const Value = union(enum) { addr: u64, offset: u64, bad: u8 };
    fn bad() error{Bad} {
        return error.Bad;
    }
    fn low(n: u64) error{ Missing, Bad }!u64 {
        if (n == 0) return error.Missing;
        if (n == 1) return error.Bad;
        return n;
    }
    fn high(v: *const Value, n: u64) ?*const Value {
        if (n == 2) return null;
        return v;
    }
    fn read(v: *const Value, n: u64) !u64 {
        var h = Header{ .range = null, .label = "abc" };
        h.range = x: {
            if (low(n)) |a| {
                if (high(v, n)) |b| {
                    const end = switch (b.*) {
                        .addr => |e| e,
                        .offset => |off| a + off,
                        else => return bad(),
                    };
                    break :x Range{ .start = a, .end = end };
                } else break :x null;
            } else |err| {
                if (err != error.Missing) return err;
                break :x null;
            }
        };
        return if (h.range) |r| r.end else 2;
    }
    pub fn start() u64 {
        var v: Value = undefined;
        v = .{ .offset = 7 };
        const sum = (read(&v, 8) catch 100) + (read(&v, 0) catch 101) + (read(&v, 1) catch 4) + (read(&v, 2) catch 102);
        v = .{ .bad = 0 };
        return sum + (read(&v, 9) catch 8);
    }
}.start, 31 };

pub const case_3558 = .{ struct {
    var calls: u8 = 0;
    fn tick(i: usize) usize {
        calls += 1;
        return i;
    }
    fn run(a: [0]u8) u8 {
        var i: usize = 0;
        return while (tick(i) < a.len) : (i += 1) {
            if (a[i] != 0) break 3;
        } else 17;
    }
    pub fn start() u8 {
        const n = run(.{});
        return n + calls;
    }
}.start, 18 };

pub const case_3559 = .{ struct {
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
        if (h.ctx != null) return error.Bad;
        return combine(src, incoming);
    }
    fn combine(local: Source, other: Source) Result {
        return .{ .bytes = view(local, other), .count = local.bytes[1] };
    }
    fn view(local: Source, other: Source) []const u8 {
        _ = local;
        return other.bytes;
    }
}.start, 42 };

pub const case_3560 = .{ struct {
    const Choice = union(enum) { a: bool, b: u8 };
    const Other = union(enum) { a: bool, b: u8 };
    const Result = struct { value: ?Choice };
    pub fn start() u8 {
        const r = Result{ .value = null };
        if (?Choice != @TypeOf(r.value)) return 1;
        if (@TypeOf(r.value) == ?Other) return 2;
        if (?Choice == Choice) return 3;
        return 42;
    }
}.start, 42 };

pub const case_3561 = .{ struct {
    var events: u32 = 0;
    fn mark(id: u32) void {
        events = events * 10 + id;
    }
    const Info = struct { kind: u8, size: usize };
    fn read(path: u8) error{ Missing, Bad, Done }!Info {
        mark(5);
        if (path == 1) return error.Missing;
        if (path == 2) return error.Bad;
        if (path == 3) return error.Done;
        return .{ .kind = 7, .size = 42 };
    }
    fn check(kind: u8) bool {
        mark(6);
        return kind == 7;
    }
    fn work(path: u8) error{Bad}!u8 {
        defer mark(1);
        errdefer mark(2);
        const found = out: {
            defer mark(3);
            errdefer mark(4);
            const info = read(path) catch |err| switch (err) {
                error.Missing => {
                    mark(7);
                    break :out false;
                },
                error.Done => return 3,
                else => |e| return e,
            };
            break :out check(info.kind);
        };
        mark(8);
        return if (found) 1 else 2;
    }
    pub fn start() u8 {
        const n = work(3) catch 9;
        if (events != 531) return 0;
        return n;
    }
}.start, 3 };

pub const case_3562 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const Item = struct { n: u8 };
            var ptr: *Item = undefined;
            fn set() void {
                ptr.* = .{ .n = 42 };
            }
        };
        var x: S.Item = .{ .n = 1 };
        S.ptr = &x;
        const old = x;
        S.set();
        return old.n + x.n;
    }
}.start, 43 };

pub const case_3563 = .{ struct {
    fn Result(comptime T: type) type {
        return anyerror!T;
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

pub const case_3564 = .{ struct {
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
        return size(Words(u128, 129));
    }
}.start, 32 };

pub const case_3565 = .{ struct {
    pub fn start() u8 {
        const C = struct {
            const Arg = opaque {};
            const Other = opaque {};
            ptr: *Arg,
            apply: *const fn (*Arg) void,
        };
        const S = struct {
            x: u8,
            fn bump(self: *@This()) void {
                self.x += 7;
            }
        };
        var value = S{ .x = 9 };
        var c = C{ .ptr = @ptrCast(&value), .apply = @ptrCast(&S.bump) };
        c.apply(c.ptr);
        return value.x;
    }
}.start, 16 };

pub const case_3566 = .{ struct {
    fn trim(s: []const u8, prefix: ?[]const u8) u8 {
        const value = switch (s.len == 2) {
            false => s,
            true => out: {
                const original = s[0..];
                const p = prefix orelse break :out original;
                if (s[0] == p[0]) break :out original[p.len..];
                break :out original;
            },
        };
        return @intCast(value.len + value[0]);
    }
    pub fn start() u8 {
        if (trim("ab", null) != 99 or trim("cd", "x") != 101) return 0;
        return trim("a*", "a");
    }
}.start, 43 };

pub const case_3567 = .{ struct {
    const U = union(enum) { data: ?*@This(), n: u8 };
    pub fn start() u8 {
        var a = U{ .n = 11 };
        const u = U{ .data = &a };
        a.n = 42;
        return u.data.?.n;
    }
}.start, 42 };

pub const case_3568 = .{ struct {
    const Choice = union(enum) { a: void, T: type };
    const Row = struct { number: ?u32, kind: Choice };
    fn make(comptime n: ?u32) Row {
        return Row{ .number = n, .kind = .a };
    }
    const Table = struct {
        pub const rows = .{ .x = make(42), .y = make(0) };
    };
    fn read(comptime T: type, comptime name: []const u8) u32 {
        const row: Row = @field(T.rows, name);
        const n = comptime row.number.?;
        return n;
    }
    pub fn start() u32 {
        return read(Table, "x") - read(Table, "y");
    }
}.start, 42 };

pub const case_3569 = .{ struct {
    const E = enum(u32) { x = 42, y = 3 };
    fn size(comptime T: type) u8 {
        return @sizeOf(T) + @alignOf(T);
    }
    pub fn start() u8 {
        return size([2]E);
    }
}.start, 12 };

pub const case_3570 = .{ struct {
    pub fn start() u32 {
        const S = extern struct { x: u32, y: u32 };
        const y: u32 = 123;
        const p: *const S = @fieldParentPtr("x", &y);
        _ = p;
        return y;
    }
}.start, 123 };

pub const case_3571 = .{ struct {
    const Shape = struct {
        const size = 2;
    };
    fn read(comptime text: [:0]const u8) u8 {
        return text[3] + text[text.len];
    }
    fn last(comptime Maker: anytype, comptime text: *const [Maker.size * 2:0]u8) u8 {
        return read(text);
    }
    pub fn start() u8 {
        return last(Shape, "abc*");
    }
}.start, 42 };

pub const case_3572 = .{ struct {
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
        const before = read(&a.raw, if (!enabled) null else ns);
        store(&b.raw, 41);
        return before + a.load(true);
    }
    pub fn start() u8 {
        var a: Cell(u32) = .{ .pad = 1, .raw = 7 };
        var b: Cell(u32) = .{ .pad = 2, .raw = 9 };
        if (wait(&a, &b, false, 0) != 18) return 1;
        return @intCast(wait(&a, &a, true, 0x100000001));
    }
}.start, 48 };

pub const case_3573 = .{ struct {
    const U = union(enum) { value: u8, none };
    fn get(n: u8) ?U {
        return if (n == 0) null else U{ .value = n };
    }
    fn run(initial: U, n: u8) u8 {
        var v = initial;
        v = get(n) orelse return 2;
        return v.value;
    }
    pub fn start() u8 {
        return run(.none, 40) + run(.none, 0);
    }
}.start, 42 };

pub const case_3574 = .{ struct {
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
        return r.borrow(r.change());
    }
}.main, 39 };

pub const case_3575 = .{ struct {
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
        if (!same(sum, 0) or !same(diff, 231584178474632390847141970017375815706539969331281128078915168015826259279871)) return 1;
        if ((comptime add(T, 231584178474632390847141970017375815706539969331281128078915168015826259279871, 1)) != 0) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u257, 231584178474632390847141970017375815706539969331281128078915168015826259279871, 0, 1);
    }
}.start, 42 };

pub const case_3576 = .{ struct {
    const Node = struct {
        const Parent = enum(u8) { none = 255, _ };
        fn parent(i: usize) *Node.Parent {
            return &table.slots[i];
        }
    };
    const Table = struct { slots: [2]Node.Parent };
    var table: Table = .{ .slots = undefined };
    pub fn start() u8 {
        const slot = Node.parent(1);
        @atomicStore(Node.Parent, Node.parent(1), @fromBackingInt(42), .monotonic);
        return @backingInt(@atomicLoad(Node.Parent, slot, .monotonic));
    }
}.start, 42 };

pub const case_3577 = .{ struct {
    fn check(n: u16) u8 {
        const a: @Vector(4, u16) = .{ 4, 8, 65532, n };
        const p: @Vector(4, *u32) = @ptrFromInt(a);
        const b = @intFromPtr(p);
        if (b[0] != 4 or b[1] != 8 or b[2] != 65532 or b[3] != n) return 1;
        return 0;
    }
    pub fn start() u8 {
        return check(12);
    }
}.start, 0 };

pub const case_3578 = .{ struct {
    pub fn start() u8 {
        const E = @Enum(u8, .exhaustive, &.{ "red", "green", "blue" }, &.{ 3, 7, 12 });
        const names = @typeInfo(E).@"enum".field_names;
        var a: [2][]const u8 = names[1..names.len].*;
        a[0] = a[1];
        return a[0][2] + names[1][0];
    }
}.start, 220 };

pub const case_3579 = .{ struct {
    var n: u8 = 0;
    fn mark() void {
        n += 1;
    }
    fn attempt(bad: bool) error{Bad}!void {
        n *= 2;
        if (bad) return error.Bad;
        n += 3;
    }
    fn work(active: bool, bad: bool) void {
        if (active) {
            defer mark();
            defer attempt(bad) catch {};
            n += 5;
        }
    }
    pub fn start() u8 {
        work(false, false);
        work(true, false);
        work(true, true);
        return n;
    }
}.start, 39 };

pub const case_3580 = .{ struct {
    const Node = union(enum) {
        items: []const @This(),
        n: u8,
        end,
        fn check(node: @This()) !void {
            switch (node) {
                .items => |items| return try check(items[0]),
                .n => |n| if (n == 7) return error.Seven,
                .end => return error.End,
            }
        }
    };
    fn pair(a: Node, n: u8, b: Node) !void {
        switch (a) {
            .items => |items| return try pair(b, n, items[0]),
            .n => |value| if (value == n) return error.Same,
            .end => return error.End,
        }
    }
    fn read(n: u8) u8 {
        Node.check(.{ .n = n }) catch |err| return if (err == error.Seven) 2 else 5;
        return 10;
    }
    pub fn start() u8 {
        const tree: Node = .{ .items = &[1]Node{.{ .items = &[1]Node{.{ .end = {} }} }} };
        const leaf: Node = .{ .n = 9 };
        var n: u8 = 9;
        _ = &n;
        pair(leaf, n, tree) catch |err| if (err == error.Same) {
            n = 20;
        };
        Node.check(tree) catch |err| return (if (err == error.End) @as(u8, 10) else 0) + n + read(7) + read(6);
        return 1;
    }
}.start, 42 };

pub const case_3581 = .{ struct {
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
        while (i < 2) : (i += 1) try state.add(h, row.bytes);
        return state.n;
    }
    const State = struct {
        n: u8,
        inline fn add(state: *State, h: Handle, bytes: []const u8) !void {
            if (h.ptr != null) return error.Bad;
            state.n += bytes[0];
        }
    };
}.start, 42 };

pub const case_3582 = .{ struct {
    const A = struct {
        pub fn get(x: u8) u8 {
            return x + 1;
        }
    };
    const U = union(enum) { x: struct {
        pub const T = A;
        n: u8,
    }, none };
    const R = struct { u: U };
    fn read(r: *const R) u8 {
        return switch (r.u) {
            .x => |s| @TypeOf(s).T.get(s.n),
            .none => 0,
        };
    }
    pub fn start() u8 {
        return read(&.{ .u = .{ .x = .{ .n = 41 } } });
    }
}.start, 42 };

pub const case_3583 = .{ struct {
    const S = struct { id: u32, body: []const u8 };
    const M = struct {
        items: []const S,
        fn find(m: *const M, id: u32) ?S {
            for (m.items) |s| if (s.id == id) return s;
            return null;
        }
    };
    fn pick(m: *const M, id: u32) u32 {
        const opt = blk: {
            const opt = m.find(id);
            if (opt) |s| {
                if (s.body.len == 1 and s.body[0] == 0) break :blk null;
            }
            break :blk opt;
        };
        if (opt == null) return 1;
        return opt.?.id + @as(u32, @intCast(opt.?.body.len));
    }
    pub fn start() u8 {
        const items = [_]S{ .{ .id = 3, .body = "\x00" }, .{ .id = 7, .body = "abc" }, .{ .id = 25, .body = "abcde" } };
        const m: M = .{ .items = &items };
        return @intCast(pick(&m, 3) + pick(&m, 4) + pick(&m, 7) + pick(&m, 25));
    }
}.start, 42 };

pub const case_3584 = .{ struct {
    var n: u8 = 42;
    var slots: [1]*u8 = undefined;
    fn get(T: type) u8 {
        const P = @typeInfo(T).pointer;
        const Q = @typeInfo(P.child).pointer;
        const R = @typeInfo(Q.child).pointer;
        if (P.attrs.@"const" or !Q.attrs.@"const" or R.attrs.@"const") return 1;
        var slot: P.child = undefined;
        slot = &slots[0];
        const p = slot.*;
        return p.*;
    }
    pub fn start() u8 {
        slots[0] = &n;
        return get(**const *u8);
    }
}.start, 42 };

pub const case_3585 = .{ struct {
    const Index = enum(u8) {
        _,
        fn number(i: Index) u8 {
            return @backingInt(i);
        }
    };
    fn run(has: bool, busy: bool, i: Index) u8 {
        var occupied = busy;
        const index, const placeholder = inst: {
            if (!has) break :inst .{ undefined, false };
            if (!occupied) {
                occupied = true;
                break :inst .{ i, false };
            }
            break :inst .{ @as(Index, @fromBackingInt(@intCast(42))), true };
        };
        if (!has) return @intFromBool(occupied);
        return index.number() + @as(u8, @intFromBool(placeholder)) + @as(u8, @intFromBool(occupied));
    }
    pub fn start() u8 {
        const i: Index = @fromBackingInt(@intCast(9));
        return run(false, false, i) + run(true, false, i) + run(true, true, i);
    }
}.start, 54 };

pub const case_3586 = .{ struct {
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
        return width(i86, i128) catch 42;
    }
}.start, 1 };

pub const case_3587 = .{ struct {
    fn index(n: u64) usize {
        return @intCast(n);
    }
    inline fn pick(T: type) []const u8 {
        return comptime switch (@typeInfo(T)) {
            .int => blk: {
                var s: []const u8 = "abc";
                var i: u64 = 1;
                i += 1;
                s = s[index(i)..];
                break :blk s;
            },
            else => unreachable,
        };
    }
    pub fn start() u8 {
        return pick(u8)[0];
    }
}.start, 99 };

pub const case_3588 = .{ struct {
    inline fn boolNot(comptime T: type, rhs: T) T {
        return !rhs;
    }
    fn unary(comptime op: anytype, rhs: bool) bool {
        return op(bool, rhs);
    }
    pub fn start() u8 {
        return if (unary(boolNot, false)) 42 else 1;
    }
}.start, 42 };

pub const case_3589 = .{ struct {
    fn read(comptime T: type, names: []const T) u8 {
        if (names.len == 0) return 1;
        return names[1][1];
    }
    pub fn start() u8 {
        const O = opaque {
            pub const x = 1;
            pub const aZ = 2;
        };
        const E = opaque {};
        return read([:0]const u8, @typeInfo(O).@"opaque".decl_names) + read([:0]const u8, @typeInfo(E).@"opaque".decl_names);
    }
}.start, 91 };

pub const case_3590 = .{ struct {
    fn Payload() type {
        var types: [2]type = undefined;
        types[0] = void;
        types[1] = u8;
        return @Union(.auto, enum { none, x }, &.{ "none", "x" }, &types, &@splat(.{}));
    }
    pub fn start() u8 {
        const U = Payload();
        const names = @typeInfo(U).@"union".field_names;
        const name = names[1];
        const f = struct {
            fn parse(x: u8) !U {
                if (x == 0) return error.Bad;
                return @unionInit(U, name, x);
            }
        }.parse;
        const v = f(42) catch return 1;
        _ = f(0) catch return v.x;
        return 2;
    }
}.start, 42 };

pub const case_3591 = .{ struct {
    fn read(n: u8) u8 {
        const rows = .{ .{ "one", n }, .{ "two", n + 1 } };
        comptime {
            if (rows.len != 2) unreachable;
        }
        return n;
    }
    pub fn start() u8 {
        return read(42);
    }
}.start, 42 };

pub const case_3592 = .{ struct {
    fn Tag(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .@"union" => |info| info.tag_type orelse unreachable,
            .@"enum" => |info| info.tag_type,
            else => unreachable,
        };
    }
    const E = enum(u32) { only = 33 };
    const U = union(E) { only: u8 };
    const V = union(enum) { only: u8 };
    pub fn start() u8 {
        if (Tag(U) != E or Tag(Tag(U)) != u32 or Tag(Tag(V)) != u0) return 1;
        if (@sizeOf(U) != 1 or @sizeOf(E) != 4) return 2;
        var u: U = undefined;
        u = U{ .only = 9 };
        const t: E = u;
        if (@backingInt(t) != 33 or @backingInt(u) != 33 or u != .only) return 3;
        return switch (u) {
            .only => |v| v,
        };
    }
}.start, 9 };

pub const case_3593 = .{ struct {
    const Ns = struct {
        pub const Entry = extern struct { tag: u8, pad: usize };
    };
    const Info = extern struct { entries: [*c]Ns.Entry };
    fn sum(items: []Ns.Entry) u8 {
        const info: Info = .{ .entries = items.ptr };
        return info.entries[0].tag + info.entries[1].tag;
    }
    pub fn start() u8 {
        var a: [2]Ns.Entry = undefined;
        a[0].tag = 7;
        a[1].tag = 35;
        return sum(&a);
    }
}.start, 42 };

pub const case_3594 = .{ struct {
    const raw: u32 = 0x80000000;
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
}.start, 0 };

pub const case_3595 = .{ struct {
    fn check(comptime S: type, n: S, comptime D: type, expected: D) u8 {
        const x: D = @intCast(n);
        return @intFromBool(x == expected);
    }
    pub fn start() u8 {
        return check(i257, -(1 << 139), i140, -(1 << 139));
    }
}.start, 1 };

pub const case_3596 = .{ struct {
    fn unpack(raw: u8) u8 {
        const Byte = packed struct { bits: u7, more: bool };
        var b: Byte = undefined;
        b = @bitCast(raw);
        if (!b.more) return 0;
        const first = b.bits;
        b = @bitCast(@as(u8, 126));
        if (b.more) return 1;
        const last: i7 = @bitCast(b.bits);
        return @intCast(@as(i16, first) + last);
    }
    pub fn start() u8 {
        return unpack(0xe5);
    }
}.start, 99 };

pub const case_3597 = .{ struct {
    const State = struct { n: u8 };
    fn read(args: anytype) u8 {
        return args[0][0].n;
    }
    fn run(t: *const State) u8 {
        const row = .{ t, t, t, t, t, t, t, t };
        return read(.{ row, row, row, row, row, row, row, row });
    }
    pub fn start() u8 {
        const state: State = .{ .n = 42 };
        return run(&state);
    }
}.start, 42 };

pub const case_3598 = .{ struct {
    const Payload = struct { value: u8 };
    const Symbol = union(enum) { empty, item: Payload };
    const Node = struct { symbol: Symbol };
    fn read(node: *const Node) u8 {
        switch (node.symbol) {
            .empty => return 0,
            .item => |*payload| {
                return payload.value;
            },
        }
    }
    pub fn start() u8 {
        var n = Node{ .symbol = .{ .item = .{ .value = 42 } } };
        return read(&n);
    }
}.start, 42 };

pub const case_3599 = .{ struct {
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
        _ = ctx;
        buf[0] += 2;
    }
}.start, 42 };
