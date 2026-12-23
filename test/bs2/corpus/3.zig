pub const case_1800 = .{ struct {
    const Inner = struct { keys: [*]const []const u8, len: usize };
    const Outer = struct { inner: *const Inner };
    inline fn make() Outer {
        comptime {
            const E = @Enum(u8, .exhaustive, &.{ "red", "green" }, &.{ 3, 7 });
            const names = @typeInfo(E).@"enum".field_names;
            var keys: [names.len][]const u8 = names[0..names.len].*;
            keys[1] = keys[0];
            const final = keys;
            return .{ .inner = &.{ .keys = &final, .len = names.len } };
        }
    }
    pub fn start() u8 {
        const x = make();
        if (x.inner.keys[0].ptr != x.inner.keys[1].ptr) unreachable;
        return x.inner.keys[0][1];
    }
}.start, 101 };

pub const case_1801 = .{ struct {
    const Other = struct { n: usize };
    const Handle = struct {
        n: usize,
        fn open(n: usize) error{Denied}!Handle {
            if (n == 0) return error.Denied;
            return .{ .n = n };
        }
    };
    const Server = struct { guard: usize, handle: Handle };
    fn install(s: *Server, n: usize) error{Denied}!void {
        s.handle = try .open(n);
    }
    pub fn start() usize {
        var server = Server{ .guard = 7, .handle = .{ .n = 3 } };
        install(&server, 35) catch return 1;
        install(&server, 0) catch return server.guard + server.handle.n;
        return 2;
    }
}.start, 42 };

pub const case_1802 = .{ struct {
    fn check(comptime T: type, comptime v: T) u8 {
        const With = struct { value: T, n: u8 };
        var w: With = undefined;
        w = .{ .value = v, .n = 4 };
        const S = struct { x: ?T };
        var s: S = .{ .x = null };
        if (s.x == v) unreachable;
        s.x = w.value;
        if (s.x == null or s.x != v) unreachable;
        _ = s.x.?;
        return w.n;
    }
    pub fn start() u8 {
        const n = comptime check(void, {});
        return n + check(void, {});
    }
}.start, 8 };

pub const case_1803 = .{ struct {
    fn change(a: []u8) u8 {
        a[0] = 31;
        return 7;
    }
    fn read(x: [3]u8, n: u8, y: [2]u8, a: []u8) u8 {
        a[1] = 43;
        return x[0] + x[1] + n + y[0] + y[1] + a[1];
    }
    pub fn main() u8 {
        var a = [_]u8{ 3, 11, 19 };
        return read(a, change(&a), a[0..2].*, &a);
    }
}.main, 106 };

pub const case_1804 = .{ struct {
    const Worker = struct {
        const Code = enum(u62) {
            zero = 0,
            _,
            const Pair = packed struct(usize) { low: u2, high: Code };
            fn expand(self: Code) usize {
                const value: Pair = .{ .low = 0, .high = self };
                return @bitCast(value);
            }
            fn mutate(self: *Code) void {
                self.* = .zero;
            }
        };
    };
    const State = packed struct(usize) { flags: u2, code: Worker.Code };
    fn read(before: *const State) usize {
        return before.code.expand();
    }
    fn change(word: usize) usize {
        var before: State = @bitCast(word);
        return read(&before);
    }
    pub fn start() usize {
        return change(0x8123456789abcdef);
    }
}.start, 9305357566071262700 };

pub const case_1805 = .{ struct {
    const P = struct { x: u32, y: u32 };
    const State = union(enum) { initial, hit: struct { point: P, flag: bool } };
    fn read(out: *u8, state: State) error{Bad}!void {
        var point: ?P, const flag: bool = switch (state) {
            .initial => .{ null, false },
            .hit => |h| .{ h.point, h.flag },
        };
        if (point) |pt| {
            point = null;
            out.* = if (flag) @intCast(pt.x) else 1;
            return;
        }
        try read(out, .{ .hit = .{ .point = .{ .x = 42, .y = 4 }, .flag = true } });
    }
    pub fn start() u8 {
        var n: u8 = 0;
        read(&n, .initial) catch return 1;
        return n;
    }
}.start, 42 };

pub const case_1806 = .{ struct {
    pub fn start() u8 {
        var x: u3 = 7;
        _ = &x;
        return x << 1;
    }
}.start, 6 };

pub const case_1807 = .{ struct {
    const Types = struct {
        pub fn Result(T: type) type {
            return T;
        }
    };
    const Table = struct {
        fn widen(n: u2) u8 {
            return @as(u8, n) + 10;
        }
        const values = blk: {
            var out: [4]u8 = undefined;
            for (0.., &out) |i, *v| v.* = widen(i);
            break :blk out;
        };
        fn get(i: usize) Types.Result(u8) {
            return values[i];
        }
    };
    pub fn start() u8 {
        return Table.get(3);
    }
}.start, 13 };

pub const case_1808 = .{ struct {
    pub fn start() u8 {
        const Node = struct { next: ?*const @This() };
        var n: Node = .{ .next = null };
        _ = &n;
        return @intFromBool(n.next == null);
    }
}.start, 1 };

pub const case_1809 = .{ struct {
    const arch = struct {
        pub fn isThumb() bool {
            return true;
        }
    };
    pub fn answer() u8 {
        return if (arch.isThumb()) 19 else 3;
    }
}.answer, 19 };

pub const case_1810 = .{ struct {
    const A = struct {
        const Kind = @This();
        n: u8 = 8,
        fn get() u8 {
            const a = Kind{};
            return a.n;
        }
    };
    const B = struct {
        const Kind = struct {
            m: u8 = 51,
        };
        m: u8 = 37,
        fn get() u8 {
            const b = Kind{};
            return b.m;
        }
    };
    pub fn run() u8 {
        return B.get() - A.get();
    }
}.run, 43 };

pub const case_1811 = .{ struct {
    fn view(comptime P: type, comptime n: usize, addr: usize) error{Full}![]u16 {
        const T = @typeInfo(P).pointer.child;
        const alignment = 8;
        const ptr: *align(alignment) [n]T = @ptrFromInt(addr);
        return ptr;
    }
    pub fn start() u8 {
        const empty = view([]u16, 0, 18446744073709551608) catch return 1;
        if (empty.len != 0 or @intFromPtr(empty.ptr) != 18446744073709551608) return 2;
        const x = view([]u16, 3, 32) catch return 3;
        return @intCast(@intFromPtr(x.ptr) + x.len);
    }
}.start, 35 };

pub const case_1812 = .{ struct {
    const moved = 0;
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

pub const case_1813 = .{ struct {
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
        if (!same(sum, 180288085365792623645017427730) or !same(diff, 115792089237316195423570985008687907853269984665550419996774687696090620926070)) return 1;
        if ((comptime add(T, 90144042682896311822508713865, 90144042682896311822508713865)) != 180288085365792623645017427730) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(i257, 90144042682896311822508713865, 115792089237316195423570985008687907853269984665640564039457584007913129639935, 90144042682896311822508713865);
    }
}.start, 42 };

pub const case_1814 = .{ struct {
    pub fn main() u8 {
        const a: [:7]const u8 = &.{ 5, 6 };
        const b = a[1..];
        comptime {
            if (@TypeOf(a[1]) != u8 or a[2] != 7) unreachable;
            if (b[0] != 6 or b[1] != 7) unreachable;
        }
        const p: [*:7]const u8 = a;
        return p[2.. :7][0];
    }
}.main, 7 };

pub const case_1815 = .{ struct {
    const Src = error{ B, C };
    fn narrow(x: Src!u8) error{B}!u8 {
        return @errorCast(x);
    }
    pub fn start() u8 {
        return narrow(error.B) catch 42;
    }
}.start, 42 };

pub const case_1816 = .{ struct {
    const R = struct { n: u8 };
    fn Box(comptime T: type) type {
        return struct {
            item: T,
            pub fn get(self: *@This(), i: usize) error{Bounds}!*T {
                if (i != 1) return error.Bounds;
                return &self.item;
            }
        };
    }
    pub fn start() u8 {
        var b = Box(?R){ .item = null };
        const p = b.get(1) catch return 2;
        p.* = .{ .n = 42 };
        const x = b.item orelse return 1;
        return x.n;
    }
}.start, 42 };

pub const case_1817 = .{ struct {
    fn tail(xs: [:0]const u8) [:0]const u8 {
        return xs[1..];
    }
    fn shift(xs: [:0]u8) usize {
        @memset(xs, 9);
        if (xs[xs.len] != 0) return 1;
        @memmove(xs, "abc");
        @memmove(xs[1..], xs[0..2]);
        const v = tail(xs);
        return xs.len + v.len + v[1] + v[v.len];
    }
    pub fn main() usize {
        var a = [_:0]u8{ 1, 2, 3 };
        return shift(&a);
    }
}.main, 103 };

pub const case_1818 = .{ struct {
    const Row = struct {
        a: u8,
        b: u8,
        fn make(a: u8, b: u8) Row {
            return .{ .a = a, .b = b };
        }
    };
    const rows = [_]Row{ Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(1, 2), Row.make(40, 2) };
    fn read(i: usize) u8 {
        return rows[i].a + rows[0].b;
    }
    pub fn start() u8 {
        return read(999);
    }
}.start, 42 };

pub const case_1819 = .{ struct {
    pub fn start() u8 {
        comptime {
            var x: ?i32 = null;
            x = 2;
            x.? *= 10;
            if (x.? != 20) @compileError("wrong payload");
        }
        return 0;
    }
}.start, 0 };

pub const case_1820 = .{ struct {
    const Item = struct { n: u8 };
    fn Pair(comptime K: type, comptime V: type) type {
        return struct {
            const Result = struct { key: *K, value: *V };
            fn get(k: *u64, v: *Item) error{Missing}!Result {
                return .{ .key = k, .value = v };
            }
        };
    }
    pub fn start() u8 {
        var key: u64 = 1;
        var item: Item = .{ .n = 2 };
        const pair = Pair(u64, Item).get(&key, &item) catch return 0;
        pair.key.* = 301;
        pair.value.n = 42;
        return if (key == 301) item.n else 0;
    }
}.start, 42 };

pub const case_1821 = .{ struct {
    const Outer = struct {
        const Table = struct {
            saved: [3]Row,
            const Row = struct { prefix: u16, weight: u4 };
            fn fill(rows: []Row) void {
                rows[rows.len - 1] = .{ .prefix = 37, .weight = 5 };
            }
            fn run(n: usize) u16 {
                var rows: [3]Row = undefined;
                fill(rows[0..n]);
                const table: Table = .{ .saved = rows };
                rows[1].prefix = 0;
                return table.saved[1].prefix + table.saved[1].weight;
            }
        };
    };
    pub fn start() u16 {
        return Outer.Table.run(2);
    }
}.start, 42 };

pub const case_1822 = .{ struct {
    const b = @import("builtin");
    pub fn answer() u8 {
        if (b.position_independent_executable) return if (b.position_independent_code) 42 else 1;
        return if (b.position_independent_code) 2 else 17;
    }
}.answer, 17 };

pub const case_1823 = .{ struct {
    fn run(n: ?u8, p: *u8) u8 {
        const x: ?u8 = if (n) |v| blk: {
            p.* = 1;
            defer p.* = 2;
            p.* = 3;
            break :blk v;
        } else null;
        return (x orelse 0) + p.*;
    }
    pub fn start() u8 {
        var n: u8 = 0;
        return run(40, &n);
    }
}.start, 42 };

pub const case_1824 = .{ struct {
    fn score(c: u8) u8 {
        const a = switch (c) {
            0 => false,
            1 => true,
            else => null,
        };
        const b = switch (c) {
            0 => null,
            else => false,
        };
        if (a) |v| return if (v) 10 else if (b == null) 2 else 0;
        return if (b orelse true) 0 else 30;
    }
    pub fn start() u8 {
        return score(0) + score(1) + score(2);
    }
}.start, 42 };

pub const case_1825 = .{ struct {
    fn twice(n: u8) u8 {
        return n * 2;
    }
    pub fn start() u8 {
        const t = comptime b: {
            var n: u8 = 4;
            n += 1;
            break :b .{ n, 3, twice(n) };
        };
        var sum: u8 = 0;
        inline for (t) |v| sum = sum * 2 + v;
        return sum;
    }
}.start, 36 };

pub const case_1826 = .{ struct {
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
        return run("\x09\x07");
    }
}.main, 20 };

pub const case_1827 = .{ struct {
    const Item = union(enum) { a: u8, b: u16 };
    const List = struct { items: []Item };
    fn read(items: []const Item) u8 {
        return items[0].a + @as(u8, @intCast(items.len));
    }
    pub fn start() u8 {
        var data = [_]Item{ .{ .a = 40 }, .{ .b = 9 } };
        const list = List{ .items = &data };
        return read(list.items);
    }
}.start, 42 };

pub const case_1828 = .{ struct {
    fn walk(n: u8) !void {
        if (n >= 2) return try walk(n - 2);
        if (n == 1) return error.Odd;
    }
    pub fn start() u8 {
        walk(3) catch |e| return if (e == error.Odd) 1 else 2;
        return 0;
    }
}.start, 1 };

pub const case_1829 = .{ struct {
    const E = enum(u8) { a = 1, _ };
    pub fn start() u8 {
        const e: E = @bitCast(@as(u8, 31));
        return @backingInt(e);
    }
}.start, 31 };

pub const case_1830 = .{ struct {
    const Key = union(enum) { a: u8, b: u8, none };
    const Row = struct { n: u8 };
    const E = error{Bad};
    noinline fn get(n: u8) E!?struct { Row, u8 } {
        if (n == 0) return null;
        if (n == 1) return error.Bad;
        return .{ .{ .n = n }, 1 };
    }
    fn parse(n: u8) Key {
        if (n == 4) return .none;
        if (n == 2) return .{ .b = n };
        return .{ .a = n };
    }
    noinline fn direct(n: u8) E!?Row {
        return .{ .n = n + 1 };
    }
    fn choose(n: u8) E!?Row {
        const response = switch (parse(n)) {
            .b => |x| try direct(x),
            .a => |x| blk: {
                const row, const extra = try get(x) orelse break :blk null;
                const next = row.n + extra;
                break :blk Row{ .n = next };
            },
            else => null,
        } orelse return null;
        return response;
    }
    noinline fn run(n: u8) u8 {
        const row = (choose(n) catch return 1) orelse return 2;
        return row.n;
    }
    pub fn start() u8 {
        return run(0) + run(1) + run(33) + run(2) + run(4);
    }
}.start, 42 };

pub const case_1831 = .{ struct {
    pub fn start() u8 {
        const p: *align(1) fn () void = @ptrFromInt(37);
        return @intCast(@intFromPtr(p));
    }
}.start, 37 };

pub const case_1832 = .{ struct {
    const Row = struct { n: u8 };
    const S = struct { rows: []const Row = &.{}, required: []const Row };
    pub fn start() u8 {
        const info = @typeInfo(S).@"struct";
        if (info.field_attrs[1].defaultValue(info.field_types[1]) != null) return 1;
        const rows = info.field_attrs[0].defaultValue(info.field_types[0]) orelse return 2;
        return if (rows.len == 0) 42 else 3;
    }
}.start, 42 };

pub const case_1833 = .{ struct {
    const Key = extern struct { id: u32, bytes: [2]u8 };
    fn Make(key: Key) type {
        return struct {
            pub fn read() u8 {
                return key.bytes[1];
            }
        };
    }
    fn visit(comptime T: type) void {
        _ = &@field(T, "Item");
    }
    pub fn start() u8 {
        visit(@This());
        return Item.read();
    }
    pub const Item = Make(.{ .id = 17, .bytes = [_]u8{ 1, 91 } });
}.start, 91 };

pub const case_1834 = .{ struct {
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
        const n = fold(i8, "\x01\x02\x07", false) catch |e| {
            if (e == error.Bad) return 1;
            return 2;
        };
        return @bitCast(n);
    }
}.start, 127 };

pub const case_1835 = .{ struct {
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
    const enabled = false;
}.start, 5 };

pub const case_1836 = .{ struct {
    fn fail(err: anytype) @TypeOf(err) {
        return err;
    }
    fn choose(first: bool) error{ Red, Blue }!void {
        if (first) return fail(error.Red);
        return fail(error.Red);
    }
    fn code(first: bool) u32 {
        choose(first) catch |err| return if (err == error.Red) 2 else 7;
        return 0;
    }
    pub fn start() u32 {
        return code(true) * 10 + code(false);
    }
}.start, 22 };

pub const case_1837 = .{ struct {
    const Pair = struct { a: u32, b: u32 };
    fn update(p: *volatile u32) *const volatile u32 {
        p.* += 11;
        return p;
    }
    pub fn start() u8 {
        var pair = Pair{ .a = 20, .b = 37 };
        const first: *volatile u32 = &pair.a;
        var p = first;
        const saved = update(p);
        p = &pair.b;
        p.* = saved.* + p.*;
        if (@TypeOf(p) != *volatile u32 or @TypeOf(saved) != *const volatile u32) return 1;
        if (first != saved or p == first or pair.a != 31 or pair.b != 68) return 2;
        return @intCast(p.*);
    }
}.start, 68 };

pub const case_1838 = .{ struct {
    fn score(e: anytype) u8 {
        if (@TypeOf(e) != anyerror) return 0;
        return if (e == error.First) 4 else 2;
    }
    fn pair(args: anytype) u8 {
        return score(args[0]) * 10 + score(args[1]);
    }
    fn forward(a: anyerror, b: anyerror) u8 {
        return pair(.{ a, b });
    }
    pub fn start() u8 {
        return forward(error.First, error.Second);
    }
}.start, 42 };

pub const case_1839 = .{ struct {
    var events: u32 = 0;
    fn mark(n: u32) void {
        events = events * 10 + n;
    }
    fn fail() error{Bad}!void {
        return error.Bad;
    }
    fn work(n: u8) error{Bad}!void {
        defer mark(1);
        if (n < 4) {
            errdefer {
                mark(2);
                mark(3);
            }
            defer mark(4);
            if (n == 0) return;
            if (n == 1) return error.Bad;
            if (n == 2) {
                defer mark(5);
                try fail();
            }
        }
        mark(6);
        return error.Bad;
    }
    fn run(n: u8) u32 {
        events = 0;
        work(n) catch return events;
        return events + 100;
    }
    pub fn start() u8 {
        if (run(0) != 141) return 1;
        if (run(1) != 4231) return 2;
        if (run(2) != 54231) return 3;
        if (run(3) != 461) return 4;
        return 42;
    }
}.start, 42 };

pub const case_1840 = .{ struct {
    fn id(p: *const bool) *const bool {
        return p;
    }
    fn read(p: anytype) u8 {
        return p.*;
    }
    fn choose(flag: bool, n: u8, other: [*c]u8) u8 {
        const t = .{ flag, n };
        const p = id(&t[0]);
        const owner: @TypeOf(&t) = @fieldParentPtr("0", p);
        if (owner != &t) return 0;
        const q = if (p.*) &owner[1] else other;
        if (@TypeOf(q) != [*c]const u8) return 1;
        return read(@as(*const u8, q));
    }
    pub fn start() u8 {
        var x: u8 = 20;
        return 2 * choose(true, 11, &x) + choose(false, 11, &x);
    }
}.start, 42 };

pub const case_1841 = .{ struct {
    const R = struct { x: u8 };
    fn add(a: anytype, b: anytype) @TypeOf(a, b) {
        return .{ .x = a.x + b.x };
    }
    fn run(a: R, b: R) R {
        return add(a, b);
    }
    pub fn start() u8 {
        return run(.{ .x = 40 }, .{ .x = 2 }).x;
    }
}.start, 42 };

pub const case_1842 = .{ struct {
    const Form = union(enum) { string: [:0]const u8, other: u64 };
    fn take(bytes: []u8, comptime end: u8) error{Short}![:end]u8 {
        if (bytes.len == 0) return error.Short;
        return bytes[0 .. bytes.len - 1 :end];
    }
    fn parse(bytes: []u8) error{Short}!Form {
        return .{ .string = try take(bytes, 0) };
    }
    fn read(p: [:0]const u8) u8 {
        return p[0] + p[1] + p[p.len];
    }
    pub fn start() u8 {
        var bytes = [_]u8{ 4, 7, 0 };
        const form = parse(&bytes) catch return 0;
        bytes[0] = 35;
        return read(form.string);
    }
}.start, 42 };

pub const case_1843 = .{ struct {
    fn choose(t: bool) u8 {
        var a: ?@Vector(3, u8) = .{ 0, 7, 11 };
        var b: @Vector(3, u8) = .{ 29, 3, 5 };
        if (@TypeOf(a, b) != ?@Vector(3, u8) or @TypeOf(b, a) != ?@Vector(3, u8)) return 1;
        const x = if (t) a else b;
        const y = if (t) b else a;
        a = null;
        const z = if (t) b else a;
        b[0] = 99;
        if ((z != null) != t) return 2;
        return x.?[0] + y.?[1] + x.?[2];
    }
    pub fn start() u8 {
        if (choose(true) != 14 or choose(false) != 41) return 1;
        return 42;
    }
}.start, 42 };

pub const case_1844 = .{ struct {
    const Long = struct { bytes: [16]u8, port: u32 };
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
}.start, 548 };

pub const case_1845 = .{ struct {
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
        return width(u1, u1) catch 42;
    }
}.start, 1 };

pub const case_1846 = .{ struct {
    pub fn start() u32 {
        const A = struct {
            const F = ?*const fn (@This()) void;
            bits: u321,
        };
        const B = struct {
            const F = ?*const fn (@This()) void;
            bits: u321,
        };
        const f: B.F = @ptrFromInt(0x100000);
        if (@TypeOf(f.?) == *const fn (A) void) return 41;
        if (@TypeOf(f.?) == *const fn (B) void) return 42;
        return 0;
    }
}.start, 42 };

pub const case_1847 = .{ struct {
    const Piece = union(enum) { raw: []const u8, decoded: []const u8 };
    const Item = struct { count: usize, part: ?Piece };
    fn make(input: []const u8) Item {
        return .{ .count = 1, .part = .{ .decoded = input } };
    }
    pub fn start() u8 {
        const item = make("abc");
        const text = item.part.?.decoded;
        return text[item.count];
    }
}.start, 98 };

pub const case_1848 = .{ struct {
    const Choice = union(enum) { a: bool, b: u8 };
    fn Result(comptime T: ?type) type {
        return struct { value: if (T) |V| ?V else void };
    }
    fn read(set: bool) u8 {
        var r = Result(Choice){ .value = null };
        if (set) r.value = @unionInit(Choice, "b", 31);
        if (r.value) |*v| {
            if (v.* == .b) return v.b + 4;
        }
        return 7;
    }
    pub fn start() u8 {
        return read(true) + read(false);
    }
}.start, 42 };

pub const case_1849 = .{ struct {
    const Value = union(enum) { item: u8, empty };
    fn Box(comptime T: type) type {
        return Storage(T, true);
    }
    fn Storage(comptime T: type, comptime enabled: bool) type {
        return struct {
            pub const Element = T;
            pub const active = enabled;
        };
    }
    pub fn start() u8 {
        if (Storage(Value, false).active) return 1;
        return if (Box(Value).active) 42 else 2;
    }
}.start, 42 };

pub const case_1850 = .{ struct {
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
}.argumentPlain, 11 };

pub const case_1851 = .{ struct {
    const len = 4;
    const A = struct {};
    fn Result(comptime T: type) type {
        return if (@typeInfo(T) == .vector or T == A) @Vector(len, u8) else u8;
    }
    fn make(comptime T: type, n: u8) Result(T) {
        return if (@typeInfo(T) == .vector or T == A) @splat(n) else n;
    }
    pub fn start() u8 {
        return make(A, 40)[2] + make(u16, 2);
    }
}.start, 42 };

pub const case_1852 = .{ struct {
    const T = extern struct { size: usize, next: [*c]T = null };
    const U = extern struct { size: usize };
    var a: T = .{ .size = 20 };
    var b: T = .{ .size = 19, .next = &a };
    const fixed: T = .{ .size = 1 };
    var other: U = .{ .size = 1 };
    var p: ?*T = &b;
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
}.start, 21 };

pub const case_1853 = .{ struct {
    const answer = switch (out: {
        var n = 0;
        defer n = 91;
        break :out n;
    }) {
        else => |v| v + 10,
    };
    pub fn start() u8 {
        return answer;
    }
}.start, 10 };

pub const case_1854 = .{ struct {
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
        var a: First = .{ .first = .{ .n = &n }, .pad = 0 };
        invoke(&publish, &a.first);
        return n;
    }
}.start, 41 };

pub const case_1855 = .{ struct {
    const View = struct { digits: *const [3]u8 = "abc" };
    pub fn start() u8 {
        var digits = [3]u8{ 7, 11, 13 };
        const view = View{ .digits = &digits };
        digits[1] = 42;
        return view.digits[1];
    }
}.start, 42 };

pub const case_1856 = .{ struct {
    fn check(p: [*]align(32) [6]u8, n: usize) usize {
        const a = p + 12;
        const b = p - 8;
        const c = p + n;
        if (@typeInfo(@TypeOf(a)).pointer.attrs.@"align" != 8) return 1;
        if (@typeInfo(@TypeOf(b)).pointer.attrs.@"align" != 16) return 2;
        if (@typeInfo(@TypeOf(c)).pointer.attrs.@"align" != 2) return 3;
        return @intFromPtr(c) - @intFromPtr(b);
    }
    pub fn start() usize {
        return check(@ptrFromInt(1024), 5);
    }
}.start, 78 };

pub const case_1857 = .{ struct {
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
        const E = @Enum(u0, .exhaustive, &.{"red"}, &.{0});
        const x = Box(E).make();
        return x.inner.n + @as(u8, @backingInt(x.inner.vals[0]));
    }
}.start, 7 };

pub const case_1858 = .{ struct {
    const Entry = struct { name: []const u8 };
    fn get(ok: bool) ?[]const u8 {
        if (ok) return "abc";
        return null;
    }
    fn read(ok: bool) !Entry {
        return Entry{ .name = get(ok) orelse return error.Missing };
    }
    pub fn start() u8 {
        const e = read(true) catch return 1;
        _ = read(false) catch return @intCast(39 + e.name.len);
        return 2;
    }
}.start, 42 };

pub const case_1859 = .{ struct {
    const Options = struct { base: u8 };
    fn Page(comptime opts: Options) type {
        return struct {
            pub const Reader = struct {
                n: u8,
                pub fn init(data: u8) !Reader {
                    return .{ .n = data + opts.base };
                }
            };
        };
    }
    const A = Page(.{ .base = 3 });
    const B = Page(.{ .base = 2 });
    pub fn start() u8 {
        const a = A.Reader.init(2) catch unreachable;
        const b = B.Reader.init(7) catch unreachable;
        return a.n * 10 + b.n;
    }
}.start, 59 };

pub const case_1860 = .{ struct {
    const Item = struct { value: u32 };
    fn number() error{ A, B }!u64 {
        return 0x100000001;
    }
    fn item() error{ A, B }!Item {
        return error.B;
    }
    fn Box(T: type) type {
        return struct {
            result: T,
            fn take(b: *@This()) T {
                const bytes: []u8 = @ptrCast(&b.result);
                if (bytes.len != @sizeOf(T)) unreachable;
                return b.result;
            }
        };
    }
    fn run(f: anytype) Box(@typeInfo(@TypeOf(f)).@"fn".return_type.?) {
        const T = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
        const C = struct {
            fn write(out: *anyopaque) void {
                const ptr: *T = @ptrCast(@alignCast(out));
                ptr.* = f();
            }
        };
        var b: Box(T) = undefined;
        C.write(&b);
        return b;
    }
    pub fn start() u8 {
        var a = run(number);
        if ((a.take() catch return 1) != 0x100000001) return 2;
        var b = run(item);
        if (b.take()) |_| return 3 else |e| if (e != error.B) return 4;
        return 42;
    }
}.start, 42 };

pub const case_1861 = .{ struct {
    const Handle = struct { ptr: *anyopaque, ops: *const Ops };
    const Ops = struct { read: *const fn (*anyopaque) u8 };
    const Owner = struct {
        child: Handle,
        ready: u8,
        fn handle(self: *Owner) Handle {
            return .{ .ptr = self, .ops = &.{ .read = read } };
        }
    };
    const Output = struct { value: u8 };
    fn load(child: Handle) u8 {
        var owner = Owner{ .child = child, .ready = 213 };
        var out = Output{ .value = 0 };
        fill(child, owner.handle(), &out) catch unreachable;
        return out.value;
    }
    var n: u8 = 23;
    pub fn start() u8 {
        return load(.{ .ptr = &n, .ops = &.{ .read = read } });
    }
    fn read(p: *anyopaque) u8 {
        const owner: *Owner = @ptrCast(@alignCast(p));
        return owner.ready;
    }
    fn fill(other: Handle, h: Handle, out: *Output) error{Bad}!void {
        try write(h, other, out);
    }
    var saved: usize = 0;
    fn write(h: Handle, other: Handle, out: *Output) error{Bad}!void {
        out.value = ~h.ops.read(h.ptr);
        saved = @intFromPtr(other.ptr);
    }
}.start, 42 };

pub const case_1862 = .{ struct {
    fn wrap(comptime T: type, x: T) ?T {
        return x;
    }
    pub fn start() u8 {
        return @intFromFloat(wrap(f32, 1) orelse 0);
    }
}.start, 1 };

pub const case_1863 = .{ struct {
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
    const B = Grid(.{ .height = 9, .width = 5 });
}.start, 25 };

pub const case_1864 = .{ struct {
    const pad = 0;
    fn pick(comptime T: type, a: []const T, b: []const T) T {
        if (a.len != b.len) return a[1];
        return b[0];
    }
    pub fn start() u16 {
        const xs = [_]u16{ 9, 530, 33 };
        return pick(u16, xs[0..], xs[1..]) - 500 + pick(u8, "xy", "\x05z") + pick(u8, "x\x07", "");
    }
}.start, 42 };

pub const case_1865 = .{ struct {
    const Tag = enum { a, b };
    const U = @Union(.auto, Tag, &.{ "a", "b" }, &.{ u32, bool }, &@splat(.{}));
    const V = @Union(.auto, Tag, &.{ "a", "b" }, &.{ u32, u8 }, &@splat(.{}));
    pub fn start() u8 {
        var u: U = .{ .a = 1 };
        var v: V = .{ .a = 1 };
        _ = .{ &u, &v };
        const x: u8 = switch (@TypeOf(u)) {
            V => 1,
            U => 2,
            else => 3,
        };
        const y: u8 = switch (@TypeOf(v)) {
            U => 1,
            V => 2,
            else => 3,
        };
        const z: u8 = switch (@TypeOf(v)) {
            U, u32 => 1,
            else => 3,
        };
        return x * 100 + y * 10 + z;
    }
}.start, 223 };

pub const case_1866 = .{ struct {
    fn address(ptr: anytype) usize {
        return @intFromPtr(ptr);
    }
    pub fn start() usize {
        return address(@as([*:null]const [*c]const u8, @ptrFromInt(8))) + address(@as([*:null][*c]u16, @ptrFromInt(32)));
    }
}.start, 40 };

pub const case_1867 = .{ struct {
    const Row = struct { label: []const u8 };
    fn fill(comptime n: usize) [n]Row {
        return .{ .{ .label = "left" }, .{ .label = "right" } };
    }
    fn Box(comptime n: usize) type {
        return struct { items: [n]Row = fill(n) };
    }
    pub fn start() u8 {
        const b = Box(2){};
        return b.items[1].label[1] - b.items[0].label[1];
    }
}.start, 4 };

pub const case_1868 = .{ struct {
    fn second(p: *u64, n: u64) void {
        p.* = n;
    }
    fn write(p: *u64, n: u64) void {
        p.* = n;
    }
    fn collect(dest: *[2]u64) void {
        var x: u64 = undefined;
        write(&x, 37);
        var y: u64 = undefined;
        second(&y, 5);
        dest[0] = x;
        dest[1] = y;
    }
    pub fn start() u8 {
        var a: [2]u64 = undefined;
        collect(&a);
        return @intCast(a[0] - a[1]);
    }
}.start, 32 };

pub const case_1869 = .{ struct {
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
}.typedOk, 4001 };

pub const case_1870 = .{ struct {
    const U = union(enum) { n: u8, empty };
    fn get(out: anytype) u8 {
        if (@TypeOf(out.*) != []const U) return 3;
        const n = out.*.len;
        out.* = &.{};
        return @intCast(n + 41);
    }
    pub fn start() u8 {
        var items: []const U = &.{.empty};
        const result = get(&items);
        return if (items.len == 0) result else 1;
    }
}.start, 42 };

pub const case_1871 = .{ struct {
    const E = enum(u128) { zero, high = (1 << 80) + 7 };
    inline fn tags(comptime T: type, comptime nums: []const comptime_int) []const T {
        comptime {
            var a: [nums.len]T = undefined;
            for (&a, nums) |*e, n| e.* = @fromBackingInt(@intCast(n));
            const final = a;
            return &final;
        }
    }
    fn lookup(comptime T: type, n: anytype) ?T {
        const items = comptime tags(T, @typeInfo(T).@"enum".field_values);
        for (items) |t| {
            if (@backingInt(t) == n) return t;
        }
        return null;
    }
    pub fn start() u8 {
        if (lookup(E, @as(u128, 7)) != null) return 1;
        if ((lookup(E, @as(u128, 0)) orelse E.high) != .zero) return 2;
        if ((lookup(E, @as(u128, (1 << 80) + 7)) orelse E.zero) != .high) return 3;
        if ((lookup(E, @as(u128, 7)) orelse E.high) != .high) return 4;
        return 42;
    }
}.start, 42 };

pub const case_1872 = .{ struct {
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
        return "AC";
    }
}.start, 74 };

pub const case_1873 = .{ struct {
    pub fn start() u8 {
        const S = struct { u: union(enum(u2)) { a: u64, b: u64, c: noreturn } = .{ .b = 42 } };
        const s: S = .{};
        if (@backingInt(s.u) != 1) return 0;
        return @intCast(s.u.b);
    }
}.start, 42 };

pub const case_1874 = .{ struct {
    comptime {
        var n = @as(u32, 1);
        @atomicStore(u32, &n, 3, .release);
        n += 1;
        if (@atomicLoad(u32, &n, .acquire) != 4) unreachable;
    }
    fn store(p: *u8) void {
        return @atomicStore(u8, p, 254, .seq_cst);
    }
    fn run() u8 {
        var x: u8 = 12;
        store(&x);
        const old = @atomicRmw(u8, &x, .Add, 5, .acq_rel);
        if (old != 254 or x != 3) return 1;
        _ = @atomicRmw(u8, &x, .Sub, 5, .release);
        if (@atomicLoad(u8, &x, .acquire) != 254) return 2;
        if (@atomicRmw(u8, &x, .Xchg, 21, .monotonic) != 254) return 3;
        if (@atomicRmw(u8, &x, .Nand, 7, .release) != 21 or x != 250) return 4;
        _ = @atomicRmw(u8, &x, .Min, 21, .seq_cst);
        return x;
    }
    pub fn start() u8 {
        return run() + (comptime run());
    }
}.start, 42 };

pub const case_1875 = .{ struct {
    fn Table(comptime width: usize) type {
        return struct {
            const stride = width + 1;
            const Row = struct {
                fn offset(i: usize) usize {
                    return stride * i;
                }
            };
            fn run() usize {
                return Row.offset(3);
            }
        };
    }
    pub fn start() usize {
        return Table(13).run() - Table(3).run();
    }
}.start, 30 };

pub const case_1876 = .{ struct {
    const Owner = struct { n: u8 };
    const Item = union(enum) {
        float: f64,
        extra: Owner,
        code: u8,
        pub fn init(fail: anytype) error{Bad}!@This() {
            if (fail) return error.Bad;
            return .{ .code = 42 };
        }
    };
    fn Box(comptime T: type) type {
        return struct { value: T };
    }
    fn Owned(comptime T: type) type {
        return struct {
            owner: *Owner,
            value: T,
            pub fn read(self: @This()) u8 {
                return self.owner.n;
            }
        };
    }
    fn missing(comptime T: type) error{Bad}!Owned(T) {
        return error.Bad;
    }
    fn item(comptime T: type, fail: bool) error{Bad}!T {
        return T.init(fail);
    }
    fn make(comptime T: type, fail: bool) error{Bad}!Box(T) {
        return .{ .value = try item(T, fail) };
    }
    pub fn start() u8 {
        if (missing(Item)) |_| return 4 else |err| if (err != error.Bad) return 5;
        var owner = Owner{ .n = 7 };
        const owned = Owned(Item){ .owner = &owner, .value = .{ .code = 6 } };
        if (owned.owner.n != 7) return 6;
        if (owned.read() != 7) return 7;
        const b = make(Item, false) catch return 1;
        if (make(Item, true)) |_| return 2 else |err| if (err != error.Bad) return 3;
        return b.value.code;
    }
}.start, 42 };

pub const case_1877 = .{ struct {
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
}.recursive, 3512 };

pub const case_1878 = .{ struct {
    fn get(buf: []u8, fail: bool) ![]u8 {
        if (fail) return error.Stop;
        return buf;
    }
    const Slot = struct { data: []const u8 };
    fn put(out: *Slot, buf: []u8, fail: bool, count: *u8) !void {
        errdefer count.* += 10;
        out.data = get(buf, fail) catch |err| {
            count.* += 1;
            return err;
        };
    }
    pub fn start() u8 {
        var buf = [_]u8{ 31, 9 };
        var out = Slot{ .data = "old" };
        var count: u8 = 0;
        put(&out, &buf, true, &count) catch |err| {
            if (err != error.Stop or out.data.len != 3) return 1;
        };
        put(&out, &buf, false, &count) catch return 2;
        return count + out.data[0];
    }
}.start, 42 };

pub const case_1879 = .{ struct {
    const Msg = struct {
        data: []u8,
        control: []u8,
        flags: Flags,
        n: u8,
        const Flags = packed struct(u8) { bits: u8 };
        pub const init: Msg = .{ .data = undefined, .control = &.{}, .flags = undefined, .n = 5 };
    };
    pub fn start() u8 {
        var a: [3]Msg = @splat(.init);
        a[1].n = 32;
        if (a[0].control.len != 0 or a[2].control.len != 0) return 1;
        return a[0].n + a[1].n + a[2].n;
    }
}.start, 42 };

pub const case_1880 = .{ struct {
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
}.copiedOk, 400103 };

pub const case_1881 = .{ struct {
    const Thread = struct {
        id: u8,
        var current: ?*Thread = null;
        fn read() u8 {
            return if (current) |ptr| ptr.id else 0;
        }
    };
    const Other = struct { id: u8 };
    var t = Thread{ .id = 61 };
    pub fn start() u8 {
        Thread.current = &t;
        return Thread.read();
    }
}.start, 61 };

pub const case_1882 = .{ struct {
    const Value = struct { n: u32 };
    fn Map(comptime V: type) type {
        return struct {
            const Header = struct { values: [*]V, cap: u32 };
            pub fn size() u8 {
                return @sizeOf(Header);
            }
        };
    }
    pub fn start() u8 {
        return Map(?Value).size();
    }
}.start, 16 };

pub const case_1883 = .{ struct {
    const Set = struct {
        ints: [2]u8,
        const empty: Set = .{ .ints = @splat(42) };
    };
    const Query = struct { add: Set = .empty };
    pub fn start() u8 {
        const q: Query = .{};
        return q.add.ints[1];
    }
}.start, 42 };

pub const case_1884 = .{ struct {
    const F = *const fn (usize) usize;
    const G = *const fn (u32) usize;
    const C = *const fn (usize) callconv(.c) usize;
    var slot: ?F = null;
    pub fn start() u8 {
        _ = @atomicLoad(?Alias, &slot, .acquire);
        return 0;
    }
    const Alias = *const fn (usize) usize;
}.start, 0 };

pub const case_1885 = .{ struct {
    const P = struct { x: u32, y: u32 = 2 };
    fn read(p: *P) u32 {
        return p.x + p.y;
    }
    pub fn start() u8 {
        const a: *P = @constCast(&P{ .x = 18 });
        const b: *const P = &.{ .x = 20 };
        return @intCast(read(a) + read(@constCast(b)));
    }
}.start, 42 };

pub const case_1886 = .{ struct {
    fn read(p: anytype) u8 {
        return p.*.n;
    }
    fn visit(link: anytype) u8 {
        if (link) |p| return read(p);
        return 3;
    }
    fn forward(args: anytype) u8 {
        return visit(args[0]);
    }
    fn start(x: anytype) u8 {
        return forward(.{x.next});
    }
    pub fn main() u8 {
        const Node = struct { next: ?*const @This(), n: u8 };
        const a: Node = .{ .next = &.{ .next = null, .n = 39 }, .n = 2 };
        const b: Node = .{ .next = null, .n = 12 };
        return start(a) + start(b);
    }
}.main, 42 };

pub const case_1887 = .{ struct {
    fn read(p: *const u8) u8 {
        return p.*;
    }
    pub fn start() u8 {
        var a: u8 = 3;
        var b: u8 = 11;
        var p: *u8 = &a;
        const first = p;
        p = &b;
        p.* = first.* + 5;
        return a + read(p);
    }
}.start, 11 };

pub const case_1888 = .{ struct {
    fn probe(x: u8) u8 {
        var a = [3]u8{ x, 0, 128 };
        var v: @Vector(3, i16) = a;
        a[0] = 0;
        v[1] = -32768;
        const b: [3]i32 = v;
        v[2] = -1;
        if (b[0] != 255 or b[1] != -32768 or b[2] != 128) return 1;
        v = a;
        if (v[0] != 0 or v[2] != 128) return 2;
        var c: [3]i32 = undefined;
        c = v;
        return @intCast(c[2] - 86);
    }
    pub fn main() u8 {
        return probe(255);
    }
}.main, 42 };

pub const case_1889 = .{ struct {
    const P = packed struct(u32) { data: u32 };
    fn Box(comptime T: type) type {
        return struct {
            const Entry = struct { ptr: *T };
            fn get(items: []T) error{Bad}!Entry {
                return .{ .ptr = &items[1] };
            }
        };
    }
    pub fn start() u32 {
        var p: [1][2]P = undefined;
        p[0][0] = .{ .data = 7 };
        p[0][1] = .{ .data = 42 };
        const e = Box(P).get(&p[0]) catch unreachable;
        return e.ptr.data;
    }
}.start, 42 };

pub const case_1890 = .{ struct {
    const View = struct { n: u8, bytes: [:0]const u8 = undefined };
    fn read(n: u8) u8 {
        var v = View{ .n = n };
        v.bytes = "!";
        return v.n + v.bytes[0] + v.bytes[v.bytes.len];
    }
    pub fn start() u8 {
        return read(9);
    }
}.start, 42 };

pub const case_1891 = .{ struct {
    const Name = struct { bytes: []const u8 };
    pub fn start() u8 {
        return pick("ab")[0];
    }
    fn pick(bytes: []const u8) []const u8 {
        var found: ?Name = null;
        var i: usize = 0;
        while (i < bytes.len) : (i += 1) {
            found = .{ .bytes = bytes[i..] };
        }
        if (found) |name| return name.bytes;
        return bytes;
    }
}.start, 98 };

pub const case_1892 = .{ struct {
    fn f() callconv(.c) u16 {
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
}.probe, 16 };

pub const case_1893 = .{ struct {
    fn g(comptime x: u8) u8 {
        return x;
    }
    fn f(x: u8) u8 {
        return if (@inComptime()) x else 0;
    }
    fn next() u8 {
        return 1;
    }
    pub fn start() u8 {
        const args = .{42};
        return @call(.auto, g, args);
    }
}.start, 42 };

pub const case_1894 = .{ struct {
    const Row = struct { number: u8 };
    const rows = [_]Row{.{ .number = 42 }};
    fn get(n: u8) !?[]const Row {
        if (n == 0) return null;
        if (n == 1) return error.Bad;
        if (n == 2) return error.Other;
        return &rows;
    }
    fn Result(comptime f: anytype) type {
        return @typeInfo(@TypeOf(f)).@"fn".return_type.?;
    }
    fn invoke(comptime f: anytype, n: u8) Result(f) {
        return f(n);
    }
    pub fn start() u8 {
        if ((invoke(get, 0) catch return 1) != null) return 2;
        if (invoke(get, 1)) |_| return 3 else |e| if (e != error.Bad) return 4;
        if (invoke(get, 2)) |_| return 6 else |e| if (e != error.Other) return 7;
        const item = invoke(get, 42) catch return 5;
        return item.?[0].number;
    }
}.start, 42 };

pub const case_1895 = .{ struct {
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
}.optionalTrue, 106106 };

pub const case_1896 = .{ struct {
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
        return 1;
    }
}.start, 1 };

pub const case_1897 = .{ struct {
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
        var j: u8 = 0;
        while (j < n) : (j += 1) {
            full(b);
        }
        return x;
    }
    pub fn start() u16 {
        return run(1);
    }
}.start, 2313 };

pub const case_1898 = .{ struct {
    const Handle = struct { ctx: *anyopaque };
    const Writer = struct {
        bytes: []const u8,
        inline fn send(w: *Writer, h: Handle, data: []const u8) void {
            put(w, h, data[0]);
        }
    };
    var saved: usize = 0;
    pub fn start() u8 {
        var w = Writer{ .bytes = "!" };
        var sink = Writer{ .bytes = "#" };
        var data = [_]u8{7};
        w.send(.{ .ctx = &sink }, &data);
        return w.bytes[0] + data[0];
    }
    fn put(w: *Writer, h: Handle, b: u8) void {
        const src: *Writer = @ptrCast(@alignCast(h.ctx));
        if (b == 7) w.bytes = src.bytes;
    }
}.start, 42 };

pub const case_1899 = .{ struct {
    const S = struct { pair: struct { a: u8, b: u16 } = .{ .b = 513, .a = 3 } };
    pub fn start() u16 {
        const info = @typeInfo(S).@"struct";
        if (info.field_attrs[0].default_value_ptr) |ptr| {
            const default: *const info.field_types[0] = @ptrCast(@alignCast(ptr));
            return default.*.b - default.*.a;
        }
        return 1;
    }
}.start, 510 };

pub const case_1900 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            const Row = struct {
                x: T,
                fn alignment() usize {
                    return @alignOf(Row);
                }
            };
            fn run() usize {
                return Row.alignment();
            }
        };
    }
    pub fn start() usize {
        return Table(u8).run() * 10 + Table(u64).run();
    }
}.start, 18 };

pub const case_1901 = .{ struct {
    const S = struct {
        x: u8,
        const item: *const @This() = &.{ .x = 21 };
    };
    pub fn start() u8 {
        const value: *const S = .item;
        return value.x;
    }
}.start, 21 };

pub const case_1902 = .{ struct {
    const Value = union(enum) { reg: u8, generic: usize, other: usize };
    const State = struct { value: Value };
    fn read(state: State) error{Invalid}!usize {
        const value = state.value;
        const ptr: *const usize = switch (value) {
            .generic => |addr| @ptrFromInt(addr),
            else => return error.Invalid,
        };
        return ptr.*;
    }
    pub fn entry() usize {
        const x: usize = 123;
        const good = read(.{ .value = .{ .generic = @intFromPtr(&x) } }) catch return 1;
        const bad = read(.{ .value = .{ .reg = 0 } }) catch 7;
        const other = read(.{ .value = .{ .other = 0 } }) catch 11;
        return good + bad + other;
    }
}.entry, 141 };

pub const case_1903 = .{ struct {
    const Node = struct { items: []*Node = &.{} };
    fn get(node: *Node, present: bool) ?[]*Node {
        if (present) return node.items;
        return null;
    }
    pub fn start() u8 {
        var node: Node = .{};
        if (get(&node, false) != null) return 1;
        const items: []const *const Node = get(&node, true) orelse &.{&node};
        return if (items.len == 0) 43 else 3;
    }
}.start, 43 };

pub const case_1904 = .{ struct {
    pub fn start() u8 {
        const Op = struct { apply: fn (u8) u8 };
        const S = struct {
            fn run(comptime op: Op) u8 {
                return op.apply(11);
            }
            fn step(x: u8) u8 {
                return x + 7;
            }
        };
        return S.run(Op{ .apply = S.step });
    }
}.start, 18 };

pub const case_1905 = .{ struct {
    const A = enum(u8) { first = 7, last = 35 };
    const B = enum(u8) { first = 7, last = 35 };
    const Alias = A;
    pub fn start() u8 {
        var item: Alias = .first;
        const before = @backingInt(item);
        item = .last;
        return before + @backingInt(item);
    }
}.start, 42 };

pub const case_1906 = .{ struct {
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
        @memset(rows, .init);
    }
}.start, 42 };

pub const case_1907 = .{ struct {
    const a = [_][]const []const u8{ &.{"a"}, &.{ "bc", "xyz" } };
    fn read() usize {
        return a[1].len + a[1][1].len + a[1][1][1];
    }
    pub fn main() usize {
        const folded = comptime read();
        return if (read() == folded) folded else 0;
    }
}.main, 126 };

pub const case_1908 = .{ struct {
    fn shift(x: u9, n: u4) u16 {
        return x << n;
    }
    pub fn start() u16 {
        return shift(3, 8);
    }
}.start, 256 };

pub const case_1909 = .{ struct {
    const Kind = u32;
    fn List(comptime ElemArg: type) type {
        return struct {
            slice: []const Elem,
            const Elem = ElemArg;
            fn init(s: []const u32) @This() {
                return .{ .slice = @ptrCast(s) };
            }
        };
    }
    const D = struct { steps: List(Kind) };
    fn get(d: D) []const Kind {
        return d.steps.slice;
    }
    pub fn start() u8 {
        var n: u32 = 0;
        for (get(.{ .steps = .init(&.{ 12, 30 }) })) |k| n += k;
        return @intCast(n);
    }
}.start, 42 };

pub const case_1910 = .{ struct {
    const Pair = struct { a: usize, b: usize };
    const Kind = enum(u32) { first, second };
    const Value = union(enum) { none, pair: Pair, kind: Kind };
    const Box = struct { item: ?Value };
    fn read(box: Box) u8 {
        var n: u8 = 1;
        if (box.item) |item| {
            switch (item) {
                .none => {},
                .pair => |p| {
                    n = @intCast(p.b);
                },
                .kind => |k| {
                    n = if (k == .second) 9 else 3;
                },
            }
        }
        return n;
    }
    pub fn start() u8 {
        return read(.{ .item = .{ .pair = .{ .a = 7, .b = 32 } } }) +
            read(.{ .item = .{ .kind = .second } }) + read(.{ .item = null });
    }
}.start, 42 };

pub const case_1911 = .{ struct {
    const T = extern struct {
        x: [2]u32,
    };
    pub fn start() usize {
        return @sizeOf(T);
    }
}.start, 8 };

pub const case_1912 = .{ struct {
    fn Byte(comptime n: u8) type {
        return packed struct {
            x: u8,
            pub fn add(x: u8) u8 {
                return x + n;
            }
        };
    }
    const A = Byte(2);
    const U = union(enum) { a: A, b: u8 };
    fn read(u: U) u8 {
        return switch (u) {
            .a => |a| @TypeOf(a).add(a.x),
            .b => |b| b,
        };
    }
    pub fn start() u8 {
        return read(.{ .a = .{ .x = 40 } });
    }
}.start, 42 };

pub const case_1913 = .{ struct {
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
        bytes[16] = 11;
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
}.start, 48 };

pub const case_1914 = .{ struct {
    const E = error{ Empty, Failed };
    fn get(n: u8, bytes: []u8) E![]u8 {
        if (n == 0) return error.Empty;
        if (n == 1) return error.Failed;
        return bytes[1..];
    }
    fn select(n: u8, bytes: []u8, allow: bool) E!usize {
        const item = get(n, bytes) catch |err| switch (err) {
            error.Empty => {
                if (allow) {
                    bytes[0] = 9;
                    return error.Empty;
                } else {
                    return error.Failed;
                }
            },
            error.Failed => |e| return e,
        };
        return item[0] + item.len;
    }
    pub fn start() u8 {
        var buf = [_]u8{ 0, 40, 3 };
        if ((select(2, &buf, true) catch return 1) != 42) return 2;
        if (select(1, &buf, true)) |_| return 3 else |e| if (e != error.Failed) return 4;
        if (select(0, &buf, false)) |_| return 5 else |e| if (e != error.Failed) return 6;
        if (buf[0] != 0) return 7;
        if (select(0, &buf, true)) |_| return 8 else |e| if (e != error.Empty) return 9;
        if (buf[0] != 9) return 10;
        return 42;
    }
}.start, 42 };

pub const case_1915 = .{ struct {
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
    const X = 1;
}.start, 18 };

pub const case_1916 = .{ struct {
    const Handle = struct { ptr: ?*anyopaque };
    var storage: [8]u8 = undefined;
    var saved: []const u8 = undefined;
    fn alloc(h: Handle, n: usize) error{Bad}![]u8 {
        if (h.ptr != null) return error.Bad;
        return storage[0..n];
    }
    fn get(h: Handle, x: []const u8, y: []const u8) ![]const u8 {
        const result = try join(h, &.{ x, y });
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

pub const case_1917 = .{ struct {
    fn f(x: i9) i64 {
        return x *| -1;
    }
    pub fn start() i64 {
        return f(-256);
    }
}.start, 255 };

pub const case_1918 = .{ struct {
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
        const r: *R = @ptrCast(@alignCast(h.ptr));
        r.buf = more;
    }
}.start, 41 };

pub const case_1919 = .{ struct {
    fn pick(skip: bool, n: u8) u8 {
        var buf: [2]u8 = undefined;
        var maybe = if (skip) null else fill: {
            buf = .{ n, 9 };
            break :fill &buf;
        };
        const data = maybe orelse return 3;
        maybe = null;
        if (maybe != null) return 4;
        data[1] += data[0];
        return buf[1];
    }
    fn read(take: bool, buf: *const [2]u8) u8 {
        const maybe = if (take) buf else null;
        if (@TypeOf(maybe) != @TypeOf(null, buf)) return 6;
        const data = maybe orelse return 1;
        if (@TypeOf(data) != *const [2]u8) return 8;
        return data[1];
    }
    pub fn start() u8 {
        const buf = [2]u8{ 4, 7 };
        return pick(true, 5) + pick(false, 22) + read(true, &buf) + read(false, &buf);
    }
}.start, 42 };

pub const case_1920 = .{ struct {
    fn id(xs: []u8) ?[*]u8 {
        return xs.ptr;
    }
    fn read(cb: *const fn ([]u8) ?[*]const u8) u8 {
        var buf = [_]u8{ 3, 17 };
        return cb(&buf).?[1];
    }
    pub fn start() u8 {
        return read(id);
    }
}.start, 17 };

pub const case_1921 = .{ struct {
    const Ns = struct {
        pub const Entry = extern struct { tag: u8 };
    };
    const Info = extern struct { child: ?*Ns.Entry, other: u8 };
    fn read(info: *const Info) u8 {
        const child = info.child orelse return info.other;
        return child.tag;
    }
    var item: Ns.Entry = .{ .tag = 35 };
    pub fn start() u8 {
        const a: Info = .{ .child = &item, .other = 99 };
        const b: Info = .{ .child = null, .other = 7 };
        return read(&a) + read(&b);
    }
}.start, 42 };

pub const case_1922 = .{ struct {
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
    const card = Card{ .name = "card", .text = "ab*" };
}.start, 42 };

pub const case_1923 = .{ struct {
    fn mark(p: *u32) void {
        p.* += 1;
    }
    fn get(bad: bool) error{Bad}!u8 {
        if (bad) return error.Bad;
        return 7;
    }
    fn run(n: u8, bad: bool, hits: *u32) error{Bad}!u8 {
        var i = n;
        while (i != 0) {
            i -= 1;
            errdefer mark(hits);
            if (i != 0) continue;
            return get(bad);
        }
        return 2;
    }
    pub fn start() u32 {
        var hits: u32 = 0;
        const a = run(0, true, &hits) catch return 1;
        const b = run(2, false, &hits) catch return 2;
        const c = run(3, true, &hits) catch 9;
        return hits * 100 + a + b + c;
    }
}.start, 118 };

pub const case_1924 = .{ struct {
    fn get(a: *[2]u8, comptime n: usize) error{Short}!*[n]u8 {
        if (a[0] == 0) return error.Short;
        return a;
    }
    fn run(a: *[2]u8) void {
        const text = "x*".*;
        (get(a, text.len) catch undefined).* = text;
    }
    pub fn start() u8 {
        var a = [_]u8{ 1, 23 };
        run(&a);
        return a[1];
    }
}.start, 42 };

pub const case_1925 = .{ struct {
    fn update(dst: []u8, enabled: bool) u8 {
        const result: ?[]u8 = if (enabled) blk: {
            const buf = dst[1..];
            @memset(buf, 0);
            buf[0] = 39;
            break :blk buf;
        } else null;
        if (result) |buf| {
            buf[0] += 1;
            return buf[0];
        }
        return dst[0];
    }
    pub fn start() u8 {
        var bytes = [_]u8{ 2, 0 };
        const answer = update(&bytes, true) + update(&bytes, false);
        return if (bytes[1] == 40) answer else 1;
    }
}.start, 42 };

pub const case_1926 = .{ struct {
    fn id(comptime T: type, x: T) T {
        return x;
    }
    pub fn start() u8 {
        const V = @Vector(3, u0);
        return @intFromBool(@reduce(.And, id(V, .{ 0, 0, 0 }) == V{ 0, 0, 0 }));
    }
}.start, 1 };

pub const case_1927 = .{ struct {
    const data: packed struct { x: u5, y: u3 } = undefined;
    pub fn start() u8 {
        return @intFromBool(@TypeOf(&data.y) == *align(1:5:1) const u3);
    }
}.start, 1 };

pub const case_1928 = .{ struct {
    fn run(n: u8) anyerror!void {
        if (n == 0) return @as(anyerror!void, error.Bad);
        return @as(anyerror!void, {});
    }
    pub fn start() u8 {
        run(1) catch return 1;
        run(0) catch |e| if (e == error.Bad) return 42;
        return 2;
    }
}.start, 42 };

pub const case_1929 = .{ struct {
    fn Slot(T: type) type {
        return struct {
            pending: ?*anyopaque,
            result: T,
            fn get(f: *@This()) T {
                const p = f.pending orelse return f.result;
                const value: *u8 = @ptrCast(p);
                f.result[31] = value.*;
                f.pending = null;
                return f.result;
            }
        };
    }
    pub fn start() u8 {
        var f: Slot([32]u8) = .{ .pending = null, .result = @splat(5) };
        f.result[31] = 11;
        const a = f.get();
        var n: u8 = 37;
        f.pending = &n;
        const b = f.get();
        if (a[31] != 11 or b[0] != 5 or f.pending != null) return 1;
        return a[0] + b[31];
    }
}.start, 42 };

pub const case_1930 = .{ struct {
    const Empty = struct {};
    const Item = struct { x: u16 };
    fn Context(comptime T: type) type {
        return struct {
            pub const Key = T;
        };
    }
    fn Box(comptime C: type) type {
        return struct { context: C, tag: u8 };
    }
    fn same(comptime A: type, comptime B: type) u8 {
        return if (A == B) 10 else 0;
    }
    fn width(comptime C: type) u8 {
        return @sizeOf(Box(C));
    }
    pub fn start() u8 {
        return width(Item) + width(Empty) + width(Context(u8)) +
            same(Context(u8), Context(u8)) + same(Context(u8), Context(u16)) + same(Empty, Context(u8));
    }
}.start, 16 };

pub const case_1931 = .{ struct {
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
}.wideReturns, 6 };

pub const case_1932 = .{ struct {
    fn choose(comptime T: type, x: T, ok: bool) error{Bad}!T {
        if (!ok) return error.Bad;
        return x;
    }
    fn check(ok: bool) error{Bad}!u8 {
        const n = try choose(u256, (1 << 232) + 42, ok);
        if (n != (1 << 232) + 42) return 1;
        return @truncate(n);
    }
    pub fn start() u8 {
        if ((check(false) catch 3) != 3) return 2;
        return check(true) catch 4;
    }
}.start, 42 };

pub const case_1933 = .{ struct {
    fn get(ok: bool) error{Bad}![]const u8 {
        if (!ok) return error.Bad;
        return "*";
    }
    fn read(comptime T: type, v: T) u8 {
        const bytes = v catch return 2;
        return bytes[0];
    }
    inline fn pair(a: anytype, b: anytype) u8 {
        const T = @TypeOf(a, b);
        return read(T, a) + read(T, b);
    }
    pub fn start() u8 {
        return pair(error.Bad, get(true));
    }
}.start, 44 };

pub const case_1934 = .{ struct {
    fn read(x: *u16) u8 {
        return @truncate(x.*);
    }
    pub fn start() u8 {
        const T = struct { a: u8, b: struct { c: u16 align(1) } };
        const init: T = .{ .a = 9, .b = .{ .c = 0x122a } };
        var t: T = init;
        if (@sizeOf(T) != 3 or @TypeOf(&t.b.c) != *align(1) u16) return 1;
        if (t.a != 9 or t.b.c != 0x122a) return 2;
        t.b.c = 0;
        return @truncate(init.b.c);
    }
}.start, 42 };

pub const case_1935 = .{ struct {
    fn List(comptime n: usize) type {
        return struct {
            const Self = @This();
            heads: [n]?*Item = @splat(null),
            const Other = struct { value: u8 };
            const Item = struct { value: u8 };
            fn read(item: *Item) u8 {
                return item.value;
            }
            fn first(self: *Self) u8 {
                for (self.heads) |head| if (head) |item| return read(item);
                return 1;
            }
        };
    }
    pub fn start() u8 {
        const L = List(3);
        var list = L{};
        var items: [1]L.Item = undefined;
        items[0].value = 57;
        list.heads[2] = &items[0];
        return list.first();
    }
}.start, 57 };

pub const case_1936 = .{ struct {
    const List = struct { items: []const u8 };
    const Tree = struct { list: List };
    const Doc = struct { tree: ?Tree = null };
    fn make(v: []const u8) error{Bad}!Tree {
        if (v.len == 0) return error.Bad;
        return .{ .list = .{ .items = v } };
    }
    fn read(v: []const u8) !u8 {
        var d: Doc = .{};
        const tree = try make(v);
        d.tree = tree;
        if (d.tree) |t| return t.list.items[0];
        return 0;
    }
    pub fn start() u8 {
        return read("*") catch 1;
    }
}.start, 42 };

pub const case_1937 = .{ struct {
    const Cpu = struct {
        const Arch = enum(u8) { x86, arm = 42 };
    };
    const Query = struct { arch: ?Cpu.Arch = null };
    fn get() Query {
        return .{ .arch = .x86 };
    }
    pub fn start() u8 {
        const q = get();
        return @backingInt(q.arch.?);
    }
}.start, 0 };

pub const case_1938 = .{ struct {
    pub fn start() u8 {
        const limit: usize = 1000;
        const Item = struct {
            n: u8,
            fn check(i: usize) bool {
                return i < limit;
            }
        };
        var item: Item = .{ .n = 39 };
        item.n += 3;
        return item.n;
    }
}.start, 42 };

pub const case_1939 = .{ struct {
    const Entry = struct { id: u64 };
    const Table = struct { entries: []Entry };
    fn lookup(t: *Table) error{Bad}!*const Table {
        return t;
    }
    fn total(table: *Table) error{Bad}!u64 {
        const t = try lookup(table);
        var sum: u64 = 0;
        for (t.entries) |e| sum += e.id;
        return sum;
    }
    pub fn start() u64 {
        var storage: [2]Entry = undefined;
        storage[0].id = 13;
        storage[1].id = 7;
        var t = Table{ .entries = &storage };
        return total(&t) catch 0;
    }
}.start, 20 };

pub const case_1940 = .{ struct {
    fn pick(a: i32, xs: anytype, b: i32) i32 {
        if (xs.len == 3) return a - b + xs[0] + xs[1] + 3;
        return a - b + xs[0] + xs[1] + 2;
    }
    fn pass(xs: anytype) i32 {
        return pick(20, xs, 3);
    }
    pub fn start() i32 {
        return pass(.{ read(), 6 });
    }
    fn read() i16 {
        return -2;
    }
}.start, 23 };

pub const case_1941 = .{ struct {
    noinline fn check(comptime T: type, x: T, y: T) u8 {
        if ((x & y) != 112091630394352483958813044210103493120) return 1;
        if ((x | y) != -176540829243833727255509396017464646) return 2;
        if ((-6277101735386680763722361967567353594941748327295541925206 ^ x) != -112268171223596317686068553606120957766) return 3;
        if (~x != -6277101735386680763834277057132462245173305862109627953681) return 4;
        if (~y != 6277101735386680763722361967567353594941748327295541925205) return 5;
        return 42;
    }
    fn known(comptime T: type, comptime x: T, comptime y: T) u8 {
        if (~y != 6277101735386680763722361967567353594941748327295541925205) return 6;
        if ((x & y) != 112091630394352483958813044210103493120) return 7;
        if ((x | y) != -176540829243833727255509396017464646) return 8;
        if ((x ^ y) != -112268171223596317686068553606120957766) return 9;
        if (~x != -6277101735386680763834277057132462245173305862109627953681) return 10;
        return check(T, x, y);
    }
    pub fn start() u8 {
        return known(i193, 6277101735386680763834277057132462245173305862109627953680, -6277101735386680763722361967567353594941748327295541925206);
    }
}.start, 42 };

pub const case_1942 = .{ struct {
    fn load(fail: bool) error{Bad}!u8 {
        if (fail) return error.Bad;
        return 8;
    }
    const S = struct {
        fn run(fail: bool, stop: bool) !u8 {
            var n: u8 = 3;
            exit: {
                const x = load(fail) catch |err| {
                    if (stop) return err;
                    break :exit;
                };
                n += x;
            }
            return n;
        }
    };
    fn outer(fail: bool, stop: bool) error{Bad}!u8 {
        return try S.run(fail, stop);
    }
    pub fn start() u8 {
        return (outer(true, true) catch 21) + (outer(true, false) catch 40) + (outer(false, true) catch 60);
    }
}.start, 35 };

pub const case_1943 = .{ struct {
    const Iter = struct { n: u8 };
    fn read(path: u8) error{ Missing, Bad }!Iter {
        if (path == 1) return error.Missing;
        if (path == 2) return error.Bad;
        return .{ .n = 5 };
    }
    fn run(path: u8) error{ Missing, Bad }!u8 {
        var total: u8 = 1;
        var i: u8 = 0;
        while (i < 2) : (i += 1) {
            done: {
                var iter = read(path) catch |err| {
                    if (err != error.Missing) return err;
                    break :done;
                };
                iter.n += i;
                total += iter.n;
            }
            total += 1;
        }
        return total;
    }
    pub fn start() u8 {
        if ((run(0) catch 0) != 14) return 1;
        if ((run(1) catch 0) != 3) return 2;
        if (run(2)) |_| return 3 else |err| if (err != error.Bad) return 4;
        return 0;
    }
}.start, 0 };

pub const case_1944 = .{ struct {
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

pub const case_1945 = .{ struct {
    fn pick(x: f32) u8 {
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

pub const case_1946 = .{ struct {
    const Size = union(enum) { one, named: []const u8 };
    const Item = struct { size: Size, flag: bool };
    fn result(name: []const u8) struct { Size, bool } {
        return .{ .{ .named = name }, true };
    }
    fn set(item: *Item) void {
        item.size, item.flag = result("abc");
    }
    pub fn start() u8 {
        var item: Item = undefined;
        set(&item);
        const size, _ = result("abcdefghij");
        if (!item.flag) return 1;
        const old = item.size.named.len;
        item.size = switch (size) {
            .one => .one,
            .named => |name| .{ .named = name },
        };
        return @intCast(29 + old + item.size.named.len);
    }
}.start, 42 };

pub const case_1947 = .{ struct {
    const Msg = struct { extra: union { offset: usize, none: void } = .{ .none = {} } };
    fn read(m: Msg) usize {
        _ = m.extra.none;
        return 31;
    }
    pub fn start() usize {
        return read(.{});
    }
}.start, 31 };

pub const case_1948 = .{ struct {
    const E = enum(u8) { a = 3 };
    pub fn start() u8 {
        const v: E = @fromBackingInt(3);
        return @backingInt(v);
    }
}.start, 3 };

pub const case_1949 = .{ struct {
    const U = union(enum) { none, number: usize, named: []const u8 };
    const Pair = struct { a: U, b: U };
    const Reader = struct {
        bytes: []const u8,
        i: usize,
        fn read(self: *@This()) !U {
            if (self.i == self.bytes.len) return error.End;
            self.i += 1;
            if (self.i == 1) return .{ .number = 513 };
            return .{ .named = self.bytes[1..] };
        }
    };
    fn parse(comptime bytes: []const u8) Pair {
        var reader: Reader = .{ .bytes = bytes, .i = 0 };
        const a = reader.read() catch |err| {
            if (err == error.End) unreachable;
            unreachable;
        };
        const b = reader.read() catch unreachable;
        return .{ .a = a, .b = b };
    }
    pub fn main() usize {
        const p = comptime parse("abc");
        return p.a.number + p.b.named[0];
    }
}.main, 611 };

pub const case_1950 = .{ struct {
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
}.reachedError, 5 };

pub const case_1951 = .{ struct {
    fn make(comptime T: type, comptime end: T, fail: bool) error{Bad}![:end]const T {
        if (fail) return error.Bad;
        return &.{"abc"};
    }
    pub fn start() u8 {
        const a = make(?[*:0]const u8, null, false) catch return 1;
        if (a.len != 1 or a[0].?[2] != 'c') return 4;
        if (a[a.len] != null) return 2;
        _ = make(?[*:0]const u8, null, true) catch return 42;
        return 3;
    }
}.start, 42 };

pub const case_1952 = .{ struct {
    fn Box(comptime T: type) type {
        const Value = @Struct(.auto, null, &.{"n"}, &.{T}, &.{.{}});
        return struct { kind: union(enum) { none, data: Value } };
    }
    pub fn start() u8 {
        return if (@sizeOf(Box(u32)) == 8) 42 else 1;
    }
}.start, 42 };

pub const case_1953 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            pub const Row = struct { n: usize, flag: u8 };
            pub const Other = struct { n: usize, flag: u8 };
            var rows: [3]Row = @splat(.{ .n = 41, .flag = 2 });
            fn write() void {
                rows[1] = Row{ .n = 91, .flag = 15 };
            }
        };
        S.write();
        if (S.rows[1].n != 91 or S.rows[2].flag != 2) return 0;
        return @as(u8, @intCast(S.rows[0].n)) + S.rows[1].flag;
    }
}.start, 56 };

pub const case_1954 = .{ struct {
    const platform = @import("builtin");
    const output = platform.output_mode;
    fn object() u8 {
        return 2;
    }
    fn library() u8 {
        return 3;
    }
    fn mode() u8 {
        if (output == .Exe and platform.link_mode == .static) return if (platform.is_test) 1 else 0;
        return switch (output) {
            .Obj => object(),
            .Lib => library(),
            .Exe => 4,
        };
    }
    pub fn answer() u8 {
        return mode();
    }
    test "selected" {
        if (mode() != 1) return error.Bad;
    }
}.answer, 0 };

pub const case_1955 = .{ struct {
    fn Words(comptime T: type) type {
        return struct {
            const Word = T;
            fn bit(n: u7) Word {
                return @as(Word, 1) << n;
            }
            pub fn high(n: u7) u8 {
                return @intCast(bit(n) >> 64);
            }
        };
    }
    pub fn start() u8 {
        return Words(u128).high(69);
    }
}.start, 32 };

pub const case_1956 = .{ struct {
    const Index = enum(u32) { a = 9, b = 42, _ };
    fn cast(words: []const u32, comptime T: type) []const T {
        return @ptrCast(words[1..]);
    }
    pub fn start() u32 {
        const words = [_]u32{ 111, 9, 42 };
        const indices = cast(&words, Index);
        if (indices.len != 2) return 0;
        return @backingInt(indices[1]);
    }
}.start, 42 };

pub const case_1957 = .{ struct {
    fn f(b: bool) anyerror!void {
        if (b) return error.Bad;
    }
    fn choose(b: bool) u8 {
        const x = if (f(b)) 1 else |_| @as(u8, 7);
        return x;
    }
    pub fn start() u8 {
        return choose(false) * 10 + choose(true);
    }
}.start, 17 };

pub const case_1958 = .{ struct {
    fn score(x: anytype) u8 {
        return @as(u8, @intCast(x)) + @bitSizeOf(@TypeOf(x));
    }
    fn forward(x: anytype) u8 {
        return score(switch (@typeInfo(@TypeOf(x))) {
            .int => |info| switch (info.signedness) {
                .unsigned => x,
                .signed => @as(u8, @intCast(x)),
            },
            else => @compileError("not an integer"),
        });
    }
    pub fn start() u8 {
        return forward(@as(u16, 11)) + forward(@as(i16, 7));
    }
}.start, 42 };

pub const case_1959 = .{ struct {
    const Item = union(enum) { n: u8, stop };
    const State = struct { count: u8 };
    const E = error{Bad};
    fn even(s: *State, t: Item) E!void {
        switch (t) {
            .n => |v| try odd(s, .{ .n = v }),
            .stop => return,
        }
    }
    fn odd(s: *State, t: Item) E!void {
        switch (t) {
            .n => |v| {
                if (v == 0) return;
                s.count += 7;
                try even(s, .{ .n = v - 1 });
            },
            .stop => return error.Bad,
        }
    }
    pub fn start() u8 {
        var s = State{ .count = 0 };
        even(&s, .{ .n = 6 }) catch return 1;
        return s.count;
    }
}.start, 42 };

pub const case_1960 = .{ struct {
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
        q.parent = h.ctx;
    }
}.start, 42 };

pub const case_1961 = .{ struct {
    inline fn add(comptime T: type, a: T, b: T) T {
        return a +% b;
    }
    inline fn sub(comptime T: type, a: T, b: T) T {
        return a -| b;
    }
    inline fn mul(comptime T: type, a: T, b: T) T {
        return a *| b;
    }
    fn check(comptime T: type, comptime a: T, comptime b: T) u8 {
        const sum = comptime add(T, a, b);
        const diff = comptime sub(T, a, b);
        const product = comptime mul(T, a, b);
        if (sum[0] != -(1 << 256) + 1 or sum[1] != -(1 << 256) + 2 or sum[2] != -8) return 1;
        if (diff[0] != (1 << 256) - 3 or diff[1] != -(1 << 256) or diff[2] != -2) return 2;
        if (product[0] != (1 << 256) - 1 or product[1] != -(1 << 256) or product[2] != 15) return 3;
        return 42;
    }
    pub fn start() u8 {
        return check(@Vector(3, i257), .{ (1 << 256) - 1, -(1 << 256), -5 }, .{ 2, 2, -3 });
    }
}.start, 42 };

pub const case_1962 = .{ struct {
    fn pick(x: u8) u8 {
        var used = false;
        const value, const flag = pair: {
            if (x == 0) break :pair .{ undefined, false };
            if (x == 1) {
                used = true;
                break :pair .{ x, false };
            }
            break :pair .{ x + 1, true };
        };
        if (x == 0) return 0;
        if (used == flag) return 0;
        return value;
    }
    pub fn start() u8 {
        return pick(0) + pick(1) + pick(40);
    }
}.start, 42 };

pub const case_1963 = .{ struct {
    fn run(comptime f: anytype, x: u8) @typeInfo(@TypeOf(f)).@"fn".return_type.? {
        const F = @typeInfo(@TypeOf(f)).@"fn";
        if (@typeInfo(F.param_types[0].?) == .int) return f(x);
        unreachable;
    }
    fn wide(x: u8) u16 {
        return 256 + @as(u16, x);
    }
    fn odd(x: u8) bool {
        return x & 1 != 0;
    }
    pub fn start() u8 {
        return if (run(odd, 3) and run(wide, 7) == 263) 42 else 1;
    }
}.start, 42 };

pub const case_1964 = .{ struct {
    fn run(stop: u8) u8 {
        var i: u8 = 0;
        var n: u8 = 0;
        retry: while (i < 4) : (i += 1) {
            if (i < stop) {
                n += 3;
                continue :retry;
            }
            n += 1;
        }
        return n;
    }
    pub fn start() u8 {
        return run(2) * 10 + run(0);
    }
}.start, 84 };

pub const case_1965 = .{ struct {
    inline fn read(comptime T: type, bytes: *const [4]u8) T {
        var res: T = undefined;
        const dest: []u8 = @ptrCast(&res);
        @memcpy(dest, bytes);
        return res;
    }
    pub fn start() u8 {
        const Packet = extern struct {
            prefix: u8,
            bits: packed struct(u16) { low: u9, flag: bool, high: u6 } align(1),
            suffix: u8,
        };
        const p = read(Packet, "\x0b\x80\x02\x1e");
        return p.prefix + p.suffix + @as(u8, @intFromBool(p.bits.flag));
    }
}.start, 42 };

pub const case_1966 = .{ struct {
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
        var p: ?*const Make(u8) = &a;
        var q: ?*const Make(i8) = &b;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 2 };

pub const case_1967 = .{ struct {
    const Node = struct {
        const Index = enum(u8) { x = 42, y = 7 };
    };
    const Group = struct {
        const Proto = struct {
            value: u8,
            const Item = struct { value: ?Node.Index };
            const Iterator = struct {
                proto: *const Proto,
                fn next(self: @This()) ?Item {
                    const v: Node.Index = if (self.proto.value == 42) .x else .y;
                    return Item{ .value = v };
                }
            };
            fn iterate(self: *const Proto) Iterator {
                return .{ .proto = self };
            }
        };
    };
    pub fn start() u8 {
        const p = Group.Proto{ .value = 42 };
        const it = p.iterate();
        return @backingInt(it.next().?.value.?);
    }
}.start, 42 };

pub const case_1968 = .{ struct {
    const E = enum { a, b, c };
    const Tag = @typeInfo(E).@"enum".tag_type;
    fn decode(x: Tag) E {
        return @fromBackingInt(x);
    }
    pub fn start() u8 {
        if (decode(1) != .b) return 0;
        return @bitSizeOf(Tag);
    }
}.start, 2 };

pub const case_1969 = .{ struct {
    var slot: ?[*]u8 = null;
    pub fn start() usize {
        var bytes: [4]u8 = undefined;
        _ = @cmpxchgStrong(@TypeOf(slot), &slot, null, &bytes, .monotonic, .monotonic);
        return 0;
    }
}.start, 0 };

pub const case_1970 = .{ struct {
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

pub const case_1971 = .{ struct {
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
}.save_ok, 60608 };

pub const case_1972 = .{ struct {
    fn count(n: u16) f32 {
        if (!@inComptime()) unreachable;
        var i: u16 = 0;
        while (i < n) : (i += 1) {}
        return @floatFromInt(i);
    }
    fn bits(comptime x: anytype) u32 {
        return @bitCast(x);
    }
    pub fn start() u32 {
        return bits(comptime @max(count(998), count(0)));
    }
}.start, 1148813312 };

pub const case_1973 = .{ struct {
    fn read(n: u8) error{Empty}!u8 {
        if (n == 0) return error.Empty;
        return n;
    }
    fn parse(n: u8, p: *u8) error{Empty}!u8 {
        defer p.* += 10;
        return read(n) catch |err| switch (err) {
            error.Empty => {
                p.* += 1;
                return 3;
            },
        };
    }
    pub fn start() u8 {
        var x: u8 = 0;
        const a = parse(0, &x) catch return 1;
        const b = parse(18, &x) catch return 2;
        return a + b + x;
    }
}.start, 42 };

pub const case_1974 = .{ struct {
    const Cpu = struct {
        const Model = struct { n: u8 };
    };
    const Other = struct { n: u8 };
    fn items(comptime T: type) []const *const Cpu.Model {
        _ = T;
        return &.{};
    }
    fn forward() []const *const Cpu.Model {
        return items(u8);
    }
    pub fn answer() usize {
        return forward().len + 42;
    }
}.answer, 42 };

pub const case_1975 = .{ struct {
    fn replace(p: anytype) void {
        if (@typeInfo(@TypeOf(p)).pointer.attrs.@"const") return;
        p.* = "world!";
    }
    fn pick(xs: [][]const u8) void {
        replace(&xs[0]);
    }
    pub fn start() usize {
        var xs = [1][]const u8{"hello"};
        pick(&xs);
        return xs[0].len;
    }
}.start, 6 };

pub const case_1976 = .{ struct {
    const Handle = struct { ctx: *anyopaque };
    var total: u32 = 0;
    const R = struct {
        id: u32,
        fn add(self: R, h: Handle) void {
            const n: *u32 = @ptrCast(@alignCast(h.ctx));
            n.* += self.id;
        }
    };
    pub fn start() u32 {
        return run(.{ .ctx = &total });
    }
    fn run(h: Handle) u32 {
        var i: u32 = 0;
        while (i < 3) : (i += 1) {
            var saved: ?R = null;
            defer if (saved) |*v| v.add(h);
            const r = R{ .id = i + 10 };
            if (i != 1) saved = r;
        }
        return total;
    }
}.start, 22 };

pub const case_1977 = .{ struct {
    const Sink = struct { ptr: *anyopaque };
    const State = struct {
        link: *usize,
        data: [4]usize,
        fn step(self: *State, out: Sink, i: usize) void {
            const dst: *usize = @ptrCast(@alignCast(out.ptr));
            self.data[i] = self.data[i - 1];
            dst.* = self.data[i];
        }
    };
    fn run(out: Sink, i: usize) void {
        var x: usize = 19;
        var state: State = .{ .link = &x, .data = .{ 1, 42, 3, 4 } };
        state.step(out, i);
    }
    pub fn start() usize {
        var n: usize = 0;
        run(.{ .ptr = &n }, 2);
        return n;
    }
}.start, 42 };

pub const case_1978 = .{ struct {
    const Result = union(enum) { x: u32, y: u64 };
    fn make(n: u32) Result {
        return .{ .x = n };
    }
    fn set(out: ?*?Result, n: u32) bool {
        if (out) |p| {
            if (n == 0) p.* = null else p.* = make(n);
            return true;
        }
        return false;
    }
    fn forward(out: ?*?Result, n: u32) bool {
        return set(out, n);
    }
    pub fn start() u8 {
        var x: ?Result = null;
        if (forward(null, 23)) return 1;
        if (!forward(&x, 42)) return 2;
        const before = x orelse return 3;
        if (!forward(&x, 7) or x.?.x != 7) return 4;
        if (!forward(&x, 0) or x != null) return 5;
        return @intCast(before.x);
    }
}.start, 42 };

pub const case_1979 = .{ struct {
    const Item = extern struct { n: u8 };
    const Vec = extern struct { size: usize, data: ?[*]Item };
    fn get(a: []Item) u8 {
        const v = Vec{ .size = a.len, .data = if (a.len > 0) a.ptr else null };
        const arr = v.data orelse return 1;
        return arr[1].n;
    }
    pub fn start() u8 {
        var a = [2]Item{ .{ .n = 7 }, .{ .n = 41 } };
        return get(&a) + get(&.{});
    }
}.start, 42 };

pub const case_1980 = .{ struct {
    var x = @as(u4, 9);
    const P = packed struct { lo: u4, hi: u4 };
    pub fn probe() u8 {
        const a = P{ .hi = x, .lo = 3 };
        x = 5;
        const b = P{ .lo = x, .hi = a.hi };
        return @bitCast(b);
    }
}.probe, 149 };

pub const case_1981 = .{ struct {
    const E = enum(u8) { a, b };
    const T = extern union { x: E };
    pub fn start() usize {
        return @sizeOf(T);
    }
}.start, 1 };

pub const case_1982 = .{ struct {
    const Item = struct { n: u8 };
    fn get(n: u8) error{Bad}!Item {
        if (n == 0) return error.Bad;
        return .{ .n = n };
    }
    fn stop(_: anyerror) noreturn {
        unreachable;
    }
    fn read(n: u8) u8 {
        const item = switch (n) {
            0 => Item{ .n = 1 },
            else => get(n) catch |err| {
                stop(err);
            },
        };
        return item.n;
    }
    pub fn start() u8 {
        return read(41) + read(0);
    }
}.start, 42 };

pub const case_1983 = .{ struct {
    const F = fn () ?*const F;
    const Node = struct { next: ?*Node };
    const Pair = union { link: *Pair, callback: fn () void };
    pub fn start() usize {
        return @sizeOf(Node);
    }
}.start, 8 };

pub const case_1984 = .{ struct {
    const Child = struct { xs: []usize };
    const R = struct { child: Child };
    fn build(xs: []usize) R {
        var tmp = [_]usize{ 13, 8 };
        return .{ .child = if (xs.len != 0) .{ .xs = xs } else .{ .xs = &tmp } };
    }
    pub fn start() usize {
        var a = [_]usize{2};
        return build(&a).child.xs.len;
    }
}.start, 1 };

pub const case_1985 = .{ struct {
    pub fn start() u8 {
        var data = [_]u16{ 31, 42 };
        const xs: []u16 = &data;
        const addr = @intFromPtr(&xs);
        if (addr == @intFromPtr(xs.ptr)) return 1;
        if (addr != @intFromPtr(&xs)) return 2;
        return @intCast(xs[1]);
    }
}.start, 42 };

pub const case_1986 = .{ struct {
    const A = enum(u8) { ok = 42 };
    const B = enum(u8) { ok = 42 };
    fn pick() !?A {
        return .ok;
    }
    pub fn start() u8 {
        const x = forward() catch return 1;
        return @backingInt(x.?);
    }
    fn forward() !?A {
        return pick();
    }
}.start, 42 };

pub const case_1987 = .{ struct {
    inline fn pair(a: anytype, b: anytype) bool {
        return inner(@TypeOf(a, b), a, b);
    }
    fn inner(comptime T: type, a: T, b: T) bool {
        return (a catch return false) == (b catch return false);
    }
    fn check(actual: error{Missing}!bool) bool {
        return pair(true, actual);
    }
    pub fn start() u8 {
        if (!check(true) or check(false) or check(error.Missing)) return 1;
        return 42;
    }
}.start, 42 };

pub const case_1988 = .{ struct {
    fn read(n: i32) i32 {
        const X = union(enum) { b: i32, a };
        var x = X{ .b = n };
        _ = &x;
        switch (x) {
            .a => unreachable,
            .b => |b| return 50 + b,
        }
    }
    pub fn start() i32 {
        return read(-8);
    }
}.start, 42 };

pub const case_1989 = .{ struct {
    const Pair = struct { a: u8, b: u8 };
    const Value = union(enum) { one: u8, two: Pair };
    fn run(x: u8) u8 {
        const v = switch (x) {
            0 => Value{ .one = 2 },
            else => Value{ .two = Pair{ .a = x, .b = 3 } },
        };
        return switch (v) {
            .one => |a| a,
            .two => |p| p.a + p.b,
        };
    }
    pub fn start() u8 {
        return run(0) + run(37);
    }
}.start, 42 };

pub const case_1990 = .{ struct {
    fn edit(args: anytype) usize {
        const names = @typeInfo(@TypeOf(args)).@"struct".field_names;
        const dst = @field(args, names[0]);
        const src = @field(args, names[1]);
        dst[1] = @field(args, names[2]);
        return src[1] + src.len;
    }
    fn run(a: []u8, b: []const u8, n: u8) usize {
        return edit(.{ a, b, n });
    }
    pub fn start() usize {
        var a = [_]u8{ 7, 9 };
        return run(&a, &a, 31);
    }
}.start, 33 };

pub const case_1991 = .{ struct {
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
        var p: ?*const Make(u8) = &a;
        var q: ?*const Make(u8) = &b;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 1 };

pub const case_1992 = .{ struct {
    pub fn start() u8 {
        const Inner = union { some: u8, none: void };
        const Wrapper = struct { prefix: u32, inner: Inner };
        const val: Wrapper = .{ .prefix = 1, .inner = .{ .none = {} } };
        comptime if (val.inner.none != {}) @compileError("expected void");
        const full: Wrapper = .{ .prefix = 4, .inner = .{ .some = 37 } };
        comptime if (full.inner.some != 37) @compileError("expected payload");
        return 39;
    }
}.start, 39 };

pub const case_1993 = .{ struct {
    fn narrow(x: error{ A, B, Z }!u32) error{ Z, B }!u32 {
        return @errorCast(x);
    }
    fn observe(x: anytype) u32 {
        if (x) |payload| return payload else |err| return if (err == error.B) 41 else 42;
    }
    pub fn start() u32 {
        return observe(narrow(error.B));
    }
}.start, 41 };

pub const case_1994 = .{ struct {
    const K = enum { a, b };
    const U = union(K) { a: u8, b: usize };
    fn fail(comptime T: type) error{Missing}!*align(@alignOf(T)) T {
        return error.Missing;
    }
    pub fn start() u8 {
        _ = fail(U) catch return 42;
        return 0;
    }
}.start, 42 };

pub const case_1995 = .{ struct {
    const View = union(enum) { range: struct { buf: []u8, n: usize }, empty };
    fn view(b: []u8) View {
        return @unionInit(View, "range", .{ .buf = b[1..], .n = b.len - 1 });
    }
    pub fn start() u8 {
        var b = [_]u8{ 3, 40, 1 };
        const v = view(&b);
        v.range.buf[0] += 2;
        return b[1];
    }
}.start, 42 };

pub const case_1996 = .{ struct {
    fn List(comptime T: type) type {
        return struct {
            const Self = @This();
            items: []T,
            fn add(self: *Self) error{Full}!*T {
                if (self.items.len == 0) return error.Full;
                return self.last();
            }
            fn last(self: *Self) *T {
                return &self.items[self.items.len - 1];
            }
        };
    }
    pub fn start() u8 {
        var a = [_]bool{ false, false };
        var list: List(bool) = .{ .items = &a };
        const p = list.add() catch unreachable;
        p.* = true;
        return @intFromBool(a[1]);
    }
}.start, 1 };

pub const case_1997 = .{ struct {
    const Result = struct { total: u32, last: u32 };
    fn poll(out: *u32, left: u32) u32 {
        out.* += 5;
        return left;
    }
    fn read(count: u32) error{Failed}!Result {
        var left = count;
        var total: u32 = 7;
        var out: u32 = 11;
        while (true) switch (poll(&out, left)) {
            0 => return .{ .total = total, .last = out },
            else => {
                total += left;
                left -= 1;
                continue;
            },
        };
    }
    pub fn start() u32 {
        const a = read(0) catch return 1;
        const b = read(3) catch return 2;
        return a.last * 10000 + b.last * 100 + b.total;
    }
}.start, 163113 };

pub const case_1998 = .{ struct {
    fn fail(n: u16) anyerror!u8 {
        const err = @errorFromInt(n);
        return err;
    }
    fn use(f: *const fn (u16) anyerror!u8, x: u16) u8 {
        return f(x) catch |e| {
            if (e == error.Other) return 40;
            if (e == error.Bad) return 2;
            return 3;
        };
    }
    pub fn start() u8 {
        return use(fail, @intFromError(error.Other)) + use(fail, @intFromError(error.Bad));
    }
}.start, 42 };

pub const case_1999 = .{ struct {
    const E = enum(u8) {
        a,
        b = 41,
        none = 255,
        _,
        const count = @typeInfo(@This()).@"enum".field_names.len - 1;
        fn add(n: usize) usize {
            return n + count;
        }
    };
    pub fn start() usize {
        return E.add(40);
    }
}.start, 42 };

pub const case_2000 = .{ struct {
    fn count(args: anytype) usize {
        return args[0][1] + args[0].len;
    }
    inline fn label(args: anytype) *const [count(args):0]u8 {
        comptime {
            var buf: [count(args):0]u8 = @splat('x');
            buf[0] = args[0][0];
            const final = buf;
            return &final;
        }
    }
    pub fn start() usize {
        return comptime b: {
            var bytes: [4]u8 = undefined;
            bytes[1] = 9;
            bytes[2] = 3;
            const text = label(.{bytes[1..3]});
            break :b text.len + text[0];
        };
    }
}.start, 14 };

pub const case_2001 = .{ struct {
    pub fn start() u32 {
        const S = struct {
            fn make(comptime n: u32) type {
                return opaque {
                    const value = n;
                };
            }
        };
        return S.make(57).value - S.make(15).value;
    }
}.start, 42 };

pub const case_2002 = .{ struct {
    const Device = extern struct { rx: [*c]u32, tx: [*c]const u16, index: u8 };
    threadlocal var device = Device{ .rx = 0, .tx = 0x123456780, .index = 0xab };
    fn read(p: [*c]const Device) u8 {
        if (p.*.rx != null or p.*.tx != 0x123456780) return 0;
        return p.*.index;
    }
    pub fn start() u8 {
        return read(&device);
    }
}.start, 171 };

pub const case_2003 = .{ struct {
    const pair = U{ .pair = Point{ .x = 32, .y = 7 } };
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
}.start, 38 };

pub const case_2004 = .{ struct {
    fn match(keys: []const []const u8, ids: []const u8) u8 {
        var buffer: [2][]const u8 = undefined;
        const values = buffer[0..keys.len];
        for (values) |*slot| slot.len = 0;
        const bytes = [_]u8{ 42, 43 };
        var total: u8 = 0;
        for (ids) |id| {
            const key, const slot = for (keys, values) |k, *v| {
                if (k[0] == id) break .{ k, v };
            } else continue;
            if (slot.len != 0) continue;
            const reply = bytes[0..key.len];
            slot.* = reply;
            total += values[1][0];
        }
        return total;
    }
    pub fn main() u8 {
        const keys = [_][]const u8{ "ab", "c" };
        return match(&keys, "cxc");
    }
}.main, 42 };

pub const case_2005 = .{ struct {
    fn one(single: *[1]u8) void {
        single[0] = 5;
    }
    fn write(i: usize) u8 {
        var rows: [2][3]u8 = undefined;
        fill(&rows[i]);
        one(&rows[0][2]);
        return rows[0][2] + rows[1][2];
    }
    pub fn start() u8 {
        return write(1);
    }
    fn fill(row: *[3]u8) void {
        row[2] = 37;
    }
}.start, 42 };

pub const case_2006 = .{ struct {
    pub fn start() u8 {
        const T = extern struct { a: u32, b: i32 };
        const Holder = extern struct { rw: *volatile T, ro: *const volatile T, plain: *T };
        var h: *const Holder = undefined;
        if (@TypeOf(&h.rw.a) != *volatile u32 or @TypeOf(&h.rw.b) != *volatile i32) return 1;
        if (@TypeOf(&h.ro.b) != *const volatile i32 or @TypeOf(&h.ro.b) == *volatile i32) return 2;
        if (@TypeOf(&h.plain.a) != *u32 or @TypeOf(&h.rw.a) == *u32) return 3;
        return 0;
    }
}.start, 0 };

pub const case_2007 = .{ struct {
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
    pub fn start() u8 {
        var a = A.init();
        a.put(Value{ .array = A.init() });
        var value = a.pop().?;
        a.put(value);
        value = Value{ .object = 12 };
        return @intFromBool(words[2] == 42 and a.pop().? == .array);
    }
}.start, 1 };

pub const case_2008 = .{ struct {
    pub fn start() usize {
        var sum: usize = 0;
        inline for (.{}) |_| @compileError("empty");
        inline for (.{ 7, 3, 5 }, 0..) |n, i| sum = sum * 3 + n + i;
        inline for (.{ true, false, true }) |b| sum = sum * 2 + @intFromBool(b);
        inline for (.{ 3.5, @as(f32, 1.5) }) |x| sum += @as(usize, @intFromFloat(x));
        return sum;
    }
}.start, 665 };

pub const case_2009 = .{ struct {
    const Op = enum { take, invert };
    fn read(p: *const u8, op: Op) u8 {
        const v = p.*;
        return switch (op) {
            .take => v,
            .invert => v ^ 255,
        };
    }
    fn add(comptime n: u8) u8 {
        return n + 1;
    }
    fn next(x: u8) u8 {
        return add(x);
    }
    fn run() u8 {
        const bytes = [_]u8{ 3, 8, 251 };
        return next(read(&bytes[0], .take)) + next(read(&bytes[1], .take)) + next(read(&bytes[2], .invert));
    }
    pub fn start() u8 {
        return comptime run();
    }
}.start, 18 };

pub const case_2010 = .{ struct {
    pub fn start() u8 {
        const Dep = enum {
            git,
            http,
            const Dep = @This();
            const Version = union(Dep) {
                git: Git,
                http: void,
                const Git = enum {
                    branch,
                    tag,
                    fn frozen(self: Git) bool {
                        return self == .tag;
                    }
                };
            };
        };
        var a: Dep.Version.Git = .tag;
        var b: Dep.Version.Git = .branch;
        return if (a.frozen() and !b.frozen()) 42 else 0;
    }
}.start, 42 };

pub const case_2011 = .{ struct {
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
        const n = decode(7);
        return events + n;
    }
}.main, 16 };

pub const case_2012 = .{ struct {
    fn bump(n: *u8) !void {
        n.* += 1;
        if (n.* > 2) return error.Bad;
    }
    inline fn read(ok: bool) !u8 {
        if (!ok) return error.Bad;
        return 9;
    }
    pub fn main() u8 {
        var n: u8 = 1;
        bump(&n) catch unreachable;
        _ = read(true) catch unreachable;
        return n;
    }
}.main, 2 };

pub const case_2013 = .{ struct {
    const P = packed struct { x: f64 };
    fn add(x: f64) u64 {
        var p: P = .{ .x = x };
        p.x = p.x + 1.25;
        return @bitCast(p);
    }
    pub fn start() u64 {
        return add(-3.5);
    }
}.start, 13835621005235585024 };

pub const case_2014 = .{ struct {
    pub fn probe() u8 {
        const t = @typeInfo(@TypeOf(.{ true, "abXd" })).@"struct";
        const attrs = t.field_attrs[1];
        const text = attrs.defaultValue(t.field_types[1]).?;
        return comptime text[2];
    }
}.probe, 88 };

pub const case_2015 = .{ struct {
    const P = union(enum) { inc: u8, dec: u8 };
    const Q = union(enum) { dec: u8, inc: u8 };
    inline fn table(comptime T: type) usize {
        comptime {
            const info = @typeInfo(T).@"union";
            var n: usize = 0;
            for (info.field_names, info.field_types, 0..) |name, F, i| {
                const f = struct {
                    fn parse(x: u8) T {
                        return @unionInit(T, name, @as(F, x) + 1);
                    }
                }.parse;
                const v = f(10);
                n = n * 2 + @as(usize, if (v == .inc) 5 else 7) + i;
            }
            return n;
        }
    }
    pub fn start() usize {
        return table(P) * 100 + table(Q);
    }
}.start, 1820 };

pub const case_2016 = .{ struct {
    const Path = struct {
        start: union(enum) { decl: []const u8, file: []const u8 },
        fn init(value: @FieldType(Path, "start")) Path {
            return .{ .start = value };
        }
    };
    pub fn start() usize {
        const p = Path.init(.{ .decl = "abc" });
        return p.start.decl.len;
    }
}.start, 3 };

pub const case_2017 = .{ struct {
    fn a(n: u32) anyerror!void {
        if (n == 0) return error.A;
        b(n - 1) catch |e| return if (e == error.B) error.X else e;
    }
    fn b(n: u32) anyerror!void {
        if (n == 0) return error.B;
        c(n - 1) catch |e| {
            if (e == error.X) return;
            return e;
        };
    }
    fn c(n: u32) anyerror!void {
        if (n == 0) return error.C;
        a(n - 1) catch |e| return e;
    }
    fn code(n: u32) u32 {
        a(n) catch |e| return switch (e) {
            error.A => 1,
            error.B => 2,
            error.C => 3,
            error.X => 4,
            else => 5,
        };
        return 6;
    }
    pub fn both() u32 {
        return code(1) * 10 + code(2);
    }
    pub fn start() u32 {
        return code(3) * 10 + code(4);
    }
}.both, 43 };

pub const case_2018 = .{ struct {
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
        pair.b = out;
    }
}.start, 42 };

pub const case_2019 = .{ struct {
    const Failure = error{ NoData, Bad };
    const Cursor = struct {
        const Result = union(enum) { frame: usize, end, failure: struct { address: usize, err: Failure } };
        fn next(x: usize) Result {
            if (x == 0) return .end;
            return .{ .failure = .{ .address = x, .err = error.Bad } };
        }
    };
    fn check(x: usize) usize {
        switch (Cursor.next(x)) {
            .frame => |n| return n,
            .end => return 0,
            .failure => |v| return switch (v.err) {
                error.NoData => 1,
                error.Bad => v.address,
            },
        }
    }
    pub fn start() usize {
        return check(42) + check(0);
    }
}.start, 42 };

pub const case_2020 = .{ struct {
    const Table = struct {
        const Entry = struct {
            const Index = enum(u32) {
                _,
                fn convert(i: @This(), table: *const Table) File.Offset {
                    return @fromBackingInt(@backingInt(i) + table.base);
                }
            };
        };
        const File = extern struct {
            const Offset = enum(u32) { _ };
        };
        base: u32,
    };
    pub fn start() u8 {
        const i: Table.Entry.Index = @fromBackingInt(11);
        const table = Table{ .base = 31 };
        return @intCast(@backingInt(i.convert(&table)));
    }
}.start, 42 };

pub const case_2021 = .{ struct {
    const Order = enum { little, big };
    fn put(p: *[20]u8, x: u160, order: Order) void {
        p.* = switch (order) {
            .little => @bitCast(x),
            .big => @bitCast(@byteSwap(x)),
        };
    }
    pub fn start() u8 {
        var buf: [24]u8 = @splat(42);
        const x = 0x0102030405060708090a0b0c0d0e0f1011121314;
        put(buf[0..20], x, .little);
        if (buf[0] != 20 or buf[8] != 12 or buf[19] != 1) return 1;
        put(buf[0..20], x, .big);
        if (buf[0] != 1 or buf[8] != 9 or buf[19] != 20) return 2;
        return buf[20];
    }
}.start, 42 };

pub const case_2022 = .{ struct {
    const Pair = struct {
        a: u8,
        b: u8,
        fn init(n: u8) Pair {
            return .{ .a = n, .b = n + (3) };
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
}.start, 78 };

pub const case_2023 = .{ struct {
    fn probe(n: u8) u8 {
        var x: error{ Z, A }!u8 = n;
        if (n == 1) x = error.Z;
        if (n == 2) x = error.A;
        if (x) |v| return v else |e| switch (e) {
            error.A => return 3,
            error.Z => return 7,
        }
    }
    pub fn start() u8 {
        return probe(1) * 4 + probe(2) + probe(11);
    }
}.start, 42 };

pub const case_2024 = .{ struct {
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
    var saved: []const u8 = "";
    fn read(bytes: []const u8, dest: *usize) void {
        dest.* += bytes.len + bytes[1];
        saved = bytes;
    }
    pub fn start() usize {
        const data = [_]u8{ 7, 38, 5 };
        var n: usize = 1;
        run(read, .{ &data, &n });
        return n;
    }
}.start, 42 };

pub const case_2025 = .{ struct {
    fn leak() *i32 {
        var x: u32 = 0;
        const p = @as(*i32, @ptrCast(&x));
        return p;
    }
    pub fn start() u8 {
        _ = leak();
        return 1;
    }
}.start, 1 };

pub const case_2026 = .{ struct {
    const Shapes = struct {
        pub fn Row(comptime n: usize) type {
            return struct { cell: Cell(n) };
        }
        pub fn Cell(comptime size: usize) type {
            return struct {
                const Self = @This();
                data: [size]u8,
                pub fn make(x: u8) Self {
                    return .{ .data = @splat(x) };
                }
            };
        }
        pub fn read(row: anytype) u8 {
            return row.cell.data[2];
        }
    };
    const width: usize = 3;
    const Table = struct {
        const Entry = Shapes.Row(width);
        const Cell = Shapes.Cell;
        fn get() u8 {
            return Shapes.read(Entry{ .cell = Cell(width).make(37) });
        }
    };
    pub fn start() u8 {
        return Table.get();
    }
}.start, 37 };

pub const case_2027 = .{ struct {
    pub fn start() u8 {
        const U = union {
            f: fn () u8,
            fn a() u8 {
                return 12;
            }
            fn b() u8 {
                return 30;
            }
            fn bad(_: u8) u8 {
                return 1;
            }
        };
        comptime var x: U = .{ .f = U.a };
        const first = x.f();
        x.f = U.b;
        if (x.f == U.a) return 0;
        return first + x.f();
    }
}.start, 42 };

pub const case_2028 = .{ struct {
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
        if (!same(sum, -340282366920938463463374607431768211450) or !same(diff, 340282366920938463463374607431768211449)) return 1;
        if ((comptime add(T, 340282366830794420780478295609259497590, 90144042682896311822508713872)) != -340282366920938463463374607431768211450) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(i129, 340282366830794420780478295609259497590, -340282366830794420780478295609259497591, 90144042682896311822508713872);
    }
}.start, 42 };

pub const case_2029 = .{ struct {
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
        return 17;
    }
}.start, 17 };

pub const case_2030 = .{ struct {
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
        return &output;
    }
}.start, 42 };

pub const case_2031 = .{ struct {
    fn Box(comptime Key: type) type {
        return struct {
            const Self = @This();
            const Item = struct { value: Key };
            const Entry = struct {
                key: Key,
                owner: *Self,
                state: union(enum) { found: ?*Item, removed },
                fn matches(self: *Entry, item: ?*Item) bool {
                    return switch (self.state) {
                        .found => |p| p == item,
                        .removed => false,
                    };
                }
                fn check(self: *Entry, item: ?*Item) bool {
                    var current: ?*Item = undefined;
                    switch (self.state) {
                        .found => |p| current = p,
                        .removed => return false,
                    }
                    return current == item;
                }
            };
            fn get(self: *Self, key: Key, item: ?*Item) Entry {
                return Entry{ .key = key, .owner = self, .state = .{ .found = item } };
            }
        };
    }
    const B = Box(u8);
    const Other = Box(i8);
    const ItemType = B.Item;
    pub fn start() u8 {
        var box = B{};
        var items: [2]ItemType = undefined;
        var entry = box.get(42, &items[0]);
        if (!entry.matches(&items[0]) or entry.matches(&items[1])) return 1;
        var empty = box.get(0, null);
        if (!empty.matches(null)) return 2;
        if (!entry.check(&items[0]) or !empty.check(null)) return 3;
        entry.state = .removed;
        if (entry.check(null)) return 4;
        return entry.key;
    }
}.start, 42 };

pub const case_2032 = .{ struct {
    fn check(comptime C: type, comptime D: type, a: i8, b: u128, c: C, d: D) u8 {
        const x: i140 = @intCast(a);
        const y: i255 = @intCast(b);
        const z: i256 = @truncate(c);
        const low: u140 = @truncate(d);
        if (x != -128 or y != (1 << 128) - 1) return 1;
        if (z != -(1 << 139) or low != (1 << 139) + 129) return 2;
        const back: i140 = @intCast(z);
        const byte: i8 = @truncate(x);
        const pair: u128 = @intCast(y);
        const small: u7 = @truncate(d);
        if (back != c or byte != -128 or pair != b or small != 1) return 3;
        return 42;
    }
    pub fn start() u8 {
        return check(i140, u257, -128, (1 << 128) - 1, -(1 << 139), (1 << 256) + (1 << 139) + 129);
    }
}.start, 42 };

pub const case_2033 = .{ struct {
    fn Page(comptime n: u8) type {
        return struct {
            const Cell = struct {
                pub fn read() u8 {
                    return n;
                }
            };
            pub const Reader = struct {
                value: u8,
                pub fn read() u8 {
                    var r: Reader = undefined;
                    r.value = Cell.read();
                    return r.value;
                }
            };
        };
    }
    const A = Page(13);
    pub fn start() u8 {
        return A.Reader.read();
    }
}.start, 13 };

pub const case_2034 = .{ struct {
    pub fn start() u8 {
        return n;
    }
    const n: u8 align(32) linksection(section) = 9;
    const section = ".rodata";
}.start, 9 };

pub const case_2035 = .{ struct {
    const Outer = struct {
        const Inner = struct {
            n: usize,
            u: U,
            const U = union { small: u8, big: usize };
        };
        fn size() usize {
            return @sizeOf(Inner);
        }
    };
    pub fn start() usize {
        return Outer.size();
    }
}.start, 24 };

pub const case_2036 = .{ struct {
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
        return check(3);
    }
}.start, 13 };

pub const case_2037 = .{ struct {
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
        return bytes[0];
    }
}.start, 7 };

pub const case_2038 = .{ struct {
    const unused = 42;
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

pub const case_2039 = .{ struct {
    fn List(comptime T: type) type {
        return Make(T, null);
    }
    const Mode = enum { special };
    fn Make(comptime T: type, comptime mode: ?Mode) type {
        return struct {
            const Slice = if (mode) |_| []const T else []T;
            items: Slice,
            fn init() @This() {
                return .{ .items = &[_]T{} };
            }
            fn pop(self: *@This()) ?T {
                if (self.items.len == 0) return null;
                const value = self.items[self.items.len - 1];
                self.items[self.items.len - 1] = undefined;
                self.items.len -= 1;
                return value;
            }
        };
    }
    pub fn start() u8 {
        var data = [_]?u32{ null, 0, 0xffffffff };
        var list = List(?u32).init();
        list.items = &data;
        if (list.pop().? != @as(u32, 0xffffffff)) return 1;
        if (list.pop().? != @as(u32, 0)) return 2;
        if (list.pop().? != null) return 3;
        if (list.pop() != null) return 4;
        return 42;
    }
}.start, 42 };

pub const case_2040 = .{ struct {
    const E = error{ Missing, Bad };
    fn low(n: u8) E!u8 {
        if (n == 0) return error.Missing;
        if (n == 1) return error.Bad;
        return n;
    }
    fn high(n: u8) ?u8 {
        return if (n == 2) null else n + 2;
    }
    fn add(lo: u8, hi: u8) E!u8 {
        if (lo == 3) return error.Bad;
        return lo + hi;
    }
    fn range(n: u8) E!u8 {
        var out: u8 = 7;
        const added = if (low(n)) |lo| yes: {
            if (high(n)) |hi| {
                out = try add(lo, hi);
                break :yes true;
            }
            out += 4;
            break :yes false;
        } else |err| no: {
            if (err != error.Missing) return err;
            break :no false;
        };
        return if (added) out else out + 1;
    }
    pub fn start() u8 {
        if ((range(0) catch 100) != 8) return 1;
        if ((range(1) catch 101) != 101) return 2;
        if ((range(2) catch 102) != 12) return 3;
        if ((range(3) catch 103) != 103) return 4;
        return range(20) catch 104;
    }
}.start, 42 };

pub const case_2041 = .{ struct {
    fn f(x: u24) u24 {
        return x + 1;
    }
    pub fn start() u32 {
        return f(1);
    }
}.start, 2 };

pub const case_2042 = .{ struct {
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
}.prong_other, 23 };

pub const case_2043 = .{ struct {
    fn fill(out: []u8) error{Empty}!u3 {
        if (out.len == 0) return error.Empty;
        out[0] = 42;
        return 1;
    }
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    inline fn make() [1]u8 {
        comptime var result: [1]u8 = undefined;
        comptime check((fill(&result) catch |err| @compileError(@errorName(err))) == result.len);
        return result;
    }
    pub fn start() u8 {
        return make()[0];
    }
}.start, 42 };

pub const case_2044 = .{ struct {
    fn last(_: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, _: anytype, x: anytype) u8 {
        return x.n;
    }
    fn run(comptime T: type) T {
        const R = struct { n: T };
        const r = R{ .n = 42 };
        return last(r, r, r, r, r, r, r, r, r, r, r, r, r, r, r, r, r);
    }
    pub fn start() u8 {
        return run(u8);
    }
}.start, 42 };

pub const case_2045 = .{ struct {
    pub fn answer() u8 {
        const U = union(enum) { a: u32, b: u64 };
        var u: U = undefined;
        u = .{ .b = 0xFFFF_FFFF_0000_0000 };
        var n: u32 = 42;
        _ = &n;
        u = .{ .a = n };
        const v = switch (u) {
            .b, .a => |x| x,
        };
        if (@TypeOf(v) != u64) return 1;
        return if (v == 42) 42 else 2;
    }
}.answer, 42 };

pub const case_2046 = .{ struct {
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
        if (h.ptr == null) return .{ error.Full, n };
        return .{ null, msgs[0].bytes[1] };
    }
}.start, 2 };

pub const case_2047 = .{ struct {
    fn access(n: u8) error{ NotFound, Denied }!void {
        if (n == 1) return error.NotFound;
        if (n == 2) return error.Denied;
    }
    fn count(items: []const u8, check: bool) u8 {
        var sum: u8 = 0;
        for (items) |n| {
            if (check) {
                const exists = blk: {
                    access(n) catch |err| switch (err) {
                        error.NotFound => break :blk false,
                        else => continue,
                    };
                    break :blk true;
                };
                if (exists) continue;
            }
            sum += 14;
        }
        return sum;
    }
    pub fn start() u8 {
        return count(&.{ 0, 1, 2, 3, 1 }, true) + count(&.{5}, false);
    }
}.start, 42 };

pub const case_2048 = .{ struct {
    fn run(x: u8) u8 {
        var n = x;
        while (n > 0) {
            @branchHint(.unlikely);
            n -= 1;
            if (n == 2) continue;
            if (n <= 2) break;
        }
        return n;
    }
    pub fn start() u8 {
        return run(4) + run(0);
    }
}.start, 1 };

pub const case_2049 = .{ struct {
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
        return "B";
    }
}.start, 85 };

pub const case_2050 = .{ struct {
    pub fn main() u8 {
        const v = @Vector(3, i32){ 3, -1, 4 };
        const mask = v > @as(@Vector(3, i32), @splat(0));
        comptime {
            if (@TypeOf(mask) != @Vector(3, bool)) @compileError("mask");
        }
        const parity = @reduce(.Xor, mask);
        comptime {
            if (@TypeOf(parity) != bool) @compileError("parity");
        }
        return @intFromBool(parity);
    }
}.main, 0 };

pub const case_2051 = .{ struct {
    const above: f16 = 0x1.00200000000000000001p0;
    const sub: f16 = @floatCast(@as(f64, 0x1.0000000000001p-25));
    fn convert(comptime T: type, x: f64) T {
        return @floatCast(x);
    }
    pub fn start() u8 {
        if (@as(u16, @bitCast(above)) != 0x3c01) return 1;
        if (@as(u16, @bitCast(sub)) != 1) return 2;
        if (@as(u16, @bitCast(@as(f16, 0x1.002p0))) != 0x3c00) return 3;
        if (@as(u16, @bitCast(@as(f16, 0x1.006p0))) != 0x3c02) return 4;
        if (@as(u16, @bitCast(@as(f16, -0x1p-25))) != 0x8000) return 5;
        if (@as(u16, @bitCast(@as(f16, 0x1.ffcp-15))) != 0x400) return 6;
        if (@as(u16, @bitCast(@as(f16, @floatFromInt(65520)))) != 0x7c00) return 7;
        const x: f16 = @floatCast(@as(f32, 0x1.8p-24));
        if (@as(u16, @bitCast(x)) != 2 or @as(f32, x) != 0x1p-23) return 8;
        if (@as(f16, 1) + 0x1p-11 != 1) return 9;
        if (@round(@as(f16, -2.5)) != -3) return 10;
        const nan: f16 = @bitCast(@as(u16, 0xfd23));
        if (@as(u16, @bitCast(@abs(nan))) != 0x7d23) return 11;
        const y = comptime convert(f16, 0x1.0020000000001p0);
        if (@as(u16, @bitCast(y)) != 0x3c01) return 12;
        return 42;
    }
}.start, 42 };

pub const case_2052 = .{ struct {
    const Event = *opaque {};
    const cc: @import("std").builtin.CallingConvention = .{ .x86_64_win = .{} };
    fn visit(comptime T: type) void {
        _ = &@field(T, "Notify");
    }
    pub fn start() u8 {
        visit(@This());
        return 7;
    }
    pub const Notify = *const fn (Event, *anyopaque) callconv(cc) void;
}.start, 7 };

pub const case_2053 = .{ struct {
    fn List(comptime T: type) type {
        return struct {
            const Slice = []const T;
            items: Slice,
        };
    }
    const Value = union(enum) { number: u32, empty };
    fn inspect(items: anytype) usize {
        if (items.len == 0) return 42;
        return items[0].number;
    }
    fn read(list: anytype) usize {
        return inspect(list.items);
    }
    pub fn start() usize {
        return read(List(Value){ .items = &.{} });
    }
}.start, 42 };

pub const case_2054 = .{ struct {
    fn Schema(comptime T: type) type {
        return struct {
            const Elem = switch (@typeInfo(T)) {
                .@"struct" => T,
                else => @compileError("not a record"),
            };
            const columns = @typeInfo(Elem).@"struct".field_names;
            fn count() usize {
                return columns.len;
            }
        };
    }
    pub fn start() usize {
        return Schema(Row).count();
    }
    const Row = struct { a: u32, b: u16 };
}.start, 2 };

pub const case_2055 = .{ struct {
    fn Impl(comptime T: type, comptime fail: bool) type {
        return struct {
            pub fn parse(n: anytype) error{Bad}!T {
                if (fail) return error.Bad;
                return .{ .n = n };
            }
        };
    }
    const U = union(enum) {
        n: u8,
        empty,
        pub const parse = Impl(@This(), false).parse;
    };
    fn read(comptime T: type, n: u8) error{Bad}!T {
        if (@typeInfo(@TypeOf(@field(T, "parse"))) != .@"fn") return error.Bad;
        return T.parse(n);
    }
    pub fn start() u8 {
        const u = read(U, 42) catch return 1;
        return u.n;
    }
}.start, 42 };

pub const case_2056 = .{ struct {
    const Pair = struct { a: u32, b: u32 };
    fn next(n: *u32) error{TooFar}!?Pair {
        n.* += 1;
        if (n.* == 3) return null;
        if (n.* > 3) return error.TooFar;
        return .{ .a = n.*, .b = 20 };
    }
    fn find(seed: u32) error{Bad}!u32 {
        var n = seed;
        while (next(&n) catch return error.Bad) |pair| {
            switch (pair.a) {
                2 => return pair.a + pair.b,
                else => continue,
            }
        }
        return n;
    }
    pub fn start() u32 {
        const a = find(0) catch return 1;
        const b = find(2) catch return 2;
        const c = find(3) catch 17;
        return a + b + c;
    }
}.start, 42 };

pub const case_2057 = .{ struct {
    const Mode = union(enum) { off, impossible: noreturn, on };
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
}.start, 42 };

pub const case_2058 = .{ struct {
    const Result = struct { handle: u16, file: struct { handle: u8 } };
    fn open(n: u32) error{Bad}!Result {
        if (n == 0) return error.Bad;
        return .{ .handle = @intCast(n + 1), .file = .{ .handle = @intCast(n) } };
    }
    pub fn start() u16 {
        const r = open(0) catch return 0;
        return r.handle + r.file.handle;
    }
}.start, 0 };

pub const case_2059 = .{ struct {
    const Kind = enum {
        raw,
        wrapped,
        const Metadata = union(Kind) {
            raw: void,
            wrapped: struct { count: u32 = 17 },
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
}.start, 17 };

pub const case_2060 = .{ struct {
    const U = union(enum) { n: u32, other: u64 };
    const x = U{ .n = 13 };
    const y = U{ .n = 29 };
    const data = [_]U{ x, y };
    noinline fn read(i: usize) u32 {
        switch (data[i]) {
            .n => |*p| return p.*,
            else => unreachable,
        }
    }
    pub fn start() u32 {
        switch (data[0]) {
            .n => |*p| return p.* + read(1),
            else => unreachable,
        }
    }
}.start, 42 };

pub const case_2061 = .{ struct {
    const Tag = enum(u6) { small = 1, large = 37, _ };
    const Other = enum(u6) { large = 37, _ };
    const Item = struct { prefix: u8, tag: Tag };
    const Entry = struct { item: *Item };
    fn set(entry: Entry, tag: Tag) void {
        entry.item.tag = tag;
    }
    pub fn start() u8 {
        var item = Item{ .prefix = 5, .tag = .small };
        set(.{ .item = &item }, .large);
        return item.prefix + @backingInt(item.tag);
    }
}.start, 42 };

pub const case_2062 = .{ struct {
    const Other = struct { n: u8 };
    const Row = struct {
        n: u8,
        pub const first = Row{ .n = 17 };
    };
    fn read(row: Row) u8 {
        return row.n;
    }
    fn Table(comptime R: type) type {
        return struct {
            const Entry = R;
            const Cursor = struct {
                fn get() u8 {
                    return read(Entry.first);
                }
            };
        };
    }
    pub fn start() u8 {
        return Table(Row).Cursor.get();
    }
}.start, 17 };

pub const case_2063 = .{ struct {
    fn width(x: anytype, y: @TypeOf(x).Inner()) u8 {
        return @bitSizeOf(@TypeOf(y));
    }
    pub fn start() u8 {
        const A = struct {
            fn Inner() type {
                return u9;
            }
        };
        const B = struct {
            fn Inner() type {
                return u32;
            }
        };
        return width(A{}, 300) + width(B{}, 300);
    }
}.start, 41 };

pub const case_2064 = .{ struct {
    const Op = struct { apply: fn (u8) u8, n: u8 };
    fn inc(n: u8) u8 {
        return n + 1;
    }
    fn dec(n: u8) u8 {
        return n - 1;
    }
    fn make(comptime f: fn (u8) u8, comptime n: u8) Op {
        var op: Op = undefined;
        op.apply = inc;
        op.n = n;
        op.apply = f;
        return op;
    }
    const a = make(inc, 3);
    const b = make(dec, 3);
    fn run(comptime op: Op) u8 {
        return op.apply(op.n);
    }
    pub fn start() u8 {
        return run(a) * 10 + run(b);
    }
}.start, 42 };

pub const case_2065 = .{ struct {
    const Iter = struct {
        state: union(enum) { enter: struct { from: u32, next: u32 }, done: u32 },
        fn advance(it: *Iter) void {
            it.state.enter = .{ .from = it.state.enter.next, .next = 29 };
        }
    };
    pub fn start() u8 {
        var it: Iter = .{ .state = .{ .enter = .{ .from = 7, .next = 13 } } };
        it.advance();
        return @intCast(it.state.enter.from + it.state.enter.next);
    }
}.start, 42 };

pub const case_2066 = .{ struct {
    pub fn start() u8 {
        const Header = extern struct { tag: u8, len: u16 };
        var buf: [5]u8 align(2) = .{ 0, 1, 2, 3, 4 };
        const p: *align(1) Header = @ptrCast(buf[1..]);
        buf[3] = 9;
        if (p.len != 0x0409) return 0;
        const Bits = packed struct { low: u5, high: u12 };
        const word: u32 = 0xfffe0543;
        const b: *const Bits = @ptrCast(&word);
        return @intCast(b.high);
    }
}.start, 42 };

pub const case_2067 = .{ struct {
    fn probe(d: u32) u32 {
        const v = @divExact(@Vector(2, u32){ 12, 15 }, @Vector(2, u32){ 3, d });
        return v[0];
    }
    pub fn start() u32 {
        return probe(5);
    }
}.start, 4 };

pub const case_2068 = .{ struct {
    const Kind = enum { none, pair, letter };
    inline fn parse(bytes: []const u8) error{Invalid}!u8 {
        const kind: Kind = aug: {
            if (bytes.len == 0) break :aug .none;
            if (bytes[0] == 'z') break :aug .letter;
            if (bytes.len == 2) break :aug .pair;
            return error.Invalid;
        };
        return switch (kind) {
            .none => 1,
            .letter => 3,
            .pair => 8,
        };
    }
    fn probe(bytes: []const u8) u8 {
        return (parse(bytes) catch 20) + 1;
    }
    pub fn start() u8 {
        return probe("") + probe("zz") + probe("eh") + probe("X");
    }
}.start, 36 };

pub const case_2069 = .{ struct {
    fn Result(comptime T: type) type {
        return union(enum) {
            item: T,
            none,
            const Self = @This();
            pub fn get(x: T) error{Bad}!Self {
                if (x == 0) return error.Bad;
                return .{ .item = x };
            }
        };
    }
    pub fn start() u8 {
        const A = Result(u8);
        const B = Result(u32);
        if (A.get(0)) |_| return 1 else |err| if (err != error.Bad) return 2;
        const a = A.get(2) catch return 3;
        const b = B.get(296) catch return 4;
        return a.item + @as(u8, @truncate(b.item));
    }
}.start, 42 };

pub const case_2070 = .{ struct {
    fn pick(x: u8, bytes: []const u8) ?[]const u8 {
        if (x == 0) return null;
        return bytes[1..];
    }
    fn run(n: u8, xs: ?[]const u8) u8 {
        var count: u8 = 0;
        const value: ?[]const u8 = outer: {
            if (n == 0) {
                break :outer null;
            }
            inner: {
                const bytes = xs orelse break :inner;
                if (bytes.len < 2) break :inner;
                for (bytes) |x| {
                    count += 1;
                    if (x == 1) continue;
                    if (pick(x, bytes)) |view| break :outer view;
                }
                if (xs) |again| {
                    if (pick(n - 1, again)) |view| break :outer view;
                }
                count += 10;
            }
            count += 20;
            break :outer null;
        };
        if (value) |v| return count + @as(u8, @intCast(v.len)) + v[0];
        return count;
    }
    pub fn start() u8 {
        if (run(0, "abc") != 0) return 1;
        if (run(1, null) != 20 or run(1, "a") != 20) return 2;
        if (run(1, "\x01\x00") != 32) return 3;
        if (run(2, "\x01\x00") != 3) return 4;
        return run(1, "\x00\x26\x04");
    }
}.start, 42 };

pub const case_2071 = .{ struct {
    const R = struct { data: []const []const u8 };
    fn wrap(rows: []const []const u8) R {
        return .{ .data = rows };
    }
    fn length(args: anytype) usize {
        return args[0].data[1].len;
    }
    inline fn build(args: anytype) [length(args)]u8 {
        return @splat(3);
    }
    pub fn start() usize {
        return comptime build(.{wrap(&.{ "abc", "****" })}).len * 10 + build(.{wrap(&.{ "", "ab" })}).len;
    }
}.start, 42 };

pub const case_2072 = .{ struct {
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
        return shelf.state.read(.{ .count = 7 });
    }
}.start, 22 };

pub const case_2073 = .{ struct {
    const Base = struct {
        pub const Errors = error{Bad} || error{Other};
    };
    const R = union(enum) {
        n: u8,
        empty,
        const E = Base.Errors;
        fn check(self: *R) E!void {
            switch (self.*) {
                .empty => return E.Bad,
                .n => {},
            }
        }
    };
    pub fn start() u8 {
        var v: R = .empty;
        v.check() catch |err| return if (err == error.Bad) 42 else 1;
        return 0;
    }
}.start, 42 };

pub const case_2074 = .{ struct {
    fn add(ctx: u8, x: u8) u8 {
        return ctx + x;
    }
    fn sub(ctx: u8, x: u8) u8 {
        return ctx - x;
    }
    fn apply(ctx: anytype, comptime op: fn (@TypeOf(ctx), u8) u8) u8 {
        return op(ctx, 5);
    }
    fn run(ctx: u8) u8 {
        return apply(ctx, add) + apply(ctx, sub);
    }
    pub fn start() u8 {
        return comptime run(21);
    }
}.start, 42 };

pub const case_2075 = .{ struct {
    const Copier = struct {
        ctx: *anyopaque,
        fn copy(self: *const Copier, old: []const u8) ![]const u8 {
            const count: *u8 = @ptrCast(self.ctx);
            count.* += 1;
            if (old.len == 0) return error.Empty;
            return "*";
        }
    };
    const Iterator = struct {
        items: [][]const u8,
        fn first(self: *Iterator) ?*[]const u8 {
            if (self.items.len == 0) return null;
            return &self.items[0];
        }
    };
    fn update(ctx: *anyopaque, items: [][]const u8) error{Empty}!void {
        const copier = Copier{ .ctx = ctx };
        var bytes = [_]u8{7};
        var tmp = [_][]const u8{&bytes};
        var src = Iterator{ .items = &tmp };
        var dst = Iterator{ .items = items };
        if (dst.first()) |out| out.* = try copier.copy(src.first().?.*);
    }
    pub fn start() u8 {
        var items = [_][]const u8{"a"};
        var count: u8 = 0;
        update(&count, &items) catch return 0;
        return items[0][0];
    }
}.start, 42 };

pub const case_2076 = .{ struct {
    const max = 8;
    const Row = extern struct { a: u32, b: u32, name: [max]u8 align(8) };
    fn root(dest: *Row, src: *align(1) const Row) void {
        dest.* = .{
            .a = src.a,
            .b = src.b,
            .name = if (src.name[0] == 0) dest.name else src.name,
        };
    }
    pub fn start() u8 {
        var bytes: [17]u8 = undefined;
        for (&bytes, 0..) |*b, i| b.* = @intCast(i);
        var out: Row = .{ .a = 0, .b = 0, .name = @splat(20) };
        bytes[9] = 0;
        root(&out, @ptrCast(bytes[1..]));
        const kept = out.name[2];
        bytes[9] = 1;
        root(&out, @ptrCast(bytes[1..]));
        return kept + out.name[2] + out.name[0] + @as(u8, @truncate(out.a)) + 9;
    }
}.start, 42 };

pub const case_2077 = .{ struct {
    const View = struct { items: []u8 };
    const Cell = struct { view: View };
    pub fn start() u8 {
        var cells: [2]Cell = undefined;
        var data = [_]u8{ 5, 37 };
        put(&cells, &data);
        return cells[0].view.items[0] + cells[1].view.items[0];
    }
    fn put(buf: []Cell, incoming: []u8) void {
        const bytes = incoming;
        for (buf, 0..) |_, i| {
            buf[i] = .{ .view = .{ .items = bytes[i..] } };
        }
    }
}.start, 42 };

pub const case_2078 = .{ struct {
    const Tags = struct {
        const Op = enum(u8) { a = 3, b = 19 };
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
}.start, 61 };

pub const case_2079 = .{ struct {
    const E = error{Busy};
    const Outer = struct {
        inner: Inner,
        const Inner = struct {
            n: u8,
            fn open(p: *Inner) E!*Inner {
                return p;
            }
            fn read(p: *const Inner) u8 {
                return p.n;
            }
        };
    };
    pub fn run() u8 {
        var outer = Outer{ .inner = .{ .n = 42 } };
        const p = Outer.Inner.open(&outer.inner) catch return 1;
        return p.read();
    }
}.run, 42 };

pub const case_2080 = .{ struct {
    const Tok = enum { null, begin, bad };
    const Value = union(enum) { null, integer: u32, text: []const u8 };
    const Src = struct {
        at: u8,
        fn peek(s: *Src) error{Eof}!Tok {
            return switch (s.at) {
                0 => .null,
                1, 2 => .begin,
                3 => .bad,
                else => error.Eof,
            };
        }
        fn next(s: *Src) error{Eof}!Tok {
            const t = try s.peek();
            s.at += 10;
            return t;
        }
    };
    const Out = struct { method: u8, params: ?Value };
    const E = error{ Eof, Unexpected };
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    fn load(s: *Src) E!Value {
        if (s.at == 2) return .{ .text = "abc" };
        return .{ .integer = s.at };
    }
    fn read(s: *Src) E!Out {
        const params = switch (try s.peek()) {
            .null => blk: {
                check(try s.next() == .null);
                break :blk .null;
            },
            .begin => try load(s),
            else => return error.Unexpected,
        };
        return .{ .method = 7, .params = params };
    }
    fn code(at: u8) u32 {
        var s: Src = .{ .at = at };
        const r = read(&s) catch |e| return if (e == error.Eof) 100 else 200;
        return s.at + switch (r.params.?) {
            .null => @as(u32, 1),
            .integer => |n| n + 5,
            .text => |t| @as(u32, @intCast(t.len)) + 7,
        };
    }
    fn plain(at: u8) error{ Eof, Unexpected }!u32 {
        var s: Src = .{ .at = at };
        const n = switch (try s.peek()) {
            .null => blk: {
                check(try s.next() == .null);
                break :blk s.at;
            },
            .begin => @as(u32, at),
            else => return error.Unexpected,
        };
        return n + 1;
    }
    pub fn start() u32 {
        if (code(0) != 11 or code(2) != 12 or code(3) != 200 or (plain(0) catch 0) != 11) return 0;
        return 42;
    }
}.start, 42 };

pub const case_2081 = .{ struct {
    const FileEntry = struct { path: []const u8, md5: [16]u8 = @as([16]u8, @splat(13)) };
    fn take(entry: FileEntry) u8 {
        return entry.path[0] + entry.md5[0] + entry.md5[7] + entry.md5[15];
    }
    pub fn start() u8 {
        return take(.{ .path = "A" }) + take(.{ .path = "B", .md5 = @splat(7) });
    }
}.start, 191 };

pub const case_2082 = .{ struct {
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
        return 10 * size(Box(0)) + size(Box(5));
    }
}.start, 1 };

pub const case_2083 = .{ struct {
    const Card = struct { items: []const Item };
    const Item = struct { id: usize, code: *const [3]u8 };
    const card = Card{ .items = &[_]Item{
        .{ .id = 2, .code = "abc" },
        .{ .id = 5, .code = "def" },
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
}.start, 701 };

pub const case_2084 = .{ struct {
    pub fn start() u32 {
        const A = struct {
            const F = ?*const fn (@This()) void;
            bits: u321,
        };
        const B = struct {
            const F = ?*const fn (@This()) void;
            bits: u321,
        };
        const f: A.F = @ptrFromInt(0x100000);
        if (@TypeOf(f.?) == *const fn (A) void) return 41;
        if (@TypeOf(f.?) == *const fn (B) void) return 42;
        return 0;
    }
}.start, 41 };

pub const case_2085 = .{ struct {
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
        return comptime read(U.sample.val);
    }
}.start, 42 };

pub const case_2086 = .{ struct {
    const Device = struct {
        pub const Handle = i32;
    };
    fn read(n: i32) u8 {
        return @intCast(50 + n);
    }
    fn apply(cb: *const fn (Device.Handle) u8) u8 {
        return cb(-7);
    }
    pub fn start() u8 {
        return apply(read);
    }
}.start, 43 };

pub const case_2087 = .{ struct {
    fn bad(_: noreturn) void {}
    pub fn start() u8 {
        return 42;
    }
}.start, 42 };

pub const case_2088 = .{ struct {
    const E = enum(u32) { low = 3, high = 39, _ };
    const U = union(enum) { none, typed: struct { inst: E }, inferred: E };
    const Box = struct { u: U };
    fn pick(box: Box) u8 {
        const value, const flag = switch (box.u) {
            .none => unreachable,
            .typed => |t| .{ t.inst, false },
            .inferred => |v| .{ v, true },
        };
        if (flag and value != .high) unreachable;
        return @intCast(@backingInt(value));
    }
    pub fn start() u8 {
        return pick(.{ .u = .{ .typed = .{ .inst = .low } } }) + pick(.{ .u = .{ .inferred = .high } });
    }
}.start, 42 };

pub const case_2089 = .{ struct {
    const Header = struct {
        cache: ?Cache,
        version: u8,
        const Cache = struct { data: []const u8 };
    };
    pub fn start() usize {
        const h = Header{ .cache = null, .version = 3 };
        return h.version;
    }
}.start, 3 };

pub const case_2090 = .{ struct {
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
        state.saved = bytes;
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

pub const case_2091 = .{ struct {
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
    var slot: ?Callback = &one;
}.start, 8 };

pub const case_2092 = .{ struct {
    const U = union(enum) { n: u8, other };
    pub fn start() u8 {
        const cases = [_]struct { U, []const u8 }{
            .{ .{ .n = 37 }, "abc" },
            .{ .other, "xy" },
        };
        var total: u8 = 0;
        for (cases) |item| {
            switch (item[0]) {
                .n => |n| total += n,
                .other => {},
            }
            total += @intCast(item[1].len);
        }
        return total;
    }
}.start, 42 };

pub const case_2093 = .{ struct {
    fn move(row: *[5]u32) void {
        row[4] = 7 + row[1];
        row[1] = 0;
    }
    const totals: [5]u32 = init: {
        var counts: [5]u32 = @splat(0);
        for (0..4) |i| {
            var row: [5]u32 = @splat(0);
            row[i] = @intCast(i + 1);
            move(&row);
            var pos = i;
            while (row[pos] == 0) pos += 1;
            for (0..5) |j| {
                if (j != i and row[j] != 0) {
                    counts[j] += row[j];
                    counts[i] += @intCast(pos);
                }
            }
        }
        break :init counts;
    };
    pub fn start() u32 {
        return totals[1] * 100 + totals[4];
    }
}.start, 430 };

pub const case_2094 = .{ struct {
    fn count(args: anytype, other: anytype) usize {
        const ArgsType = @TypeOf(args);
        const info = @typeInfo(ArgsType);
        if (info != .@"struct") @compileError("expected struct");
        const field_names = info.@"struct".field_names;
        if (!info.@"struct".is_tuple) return 99;
        return field_names.len * 10 + @typeInfo(@TypeOf(other)).@"struct".field_names.len;
    }
    pub fn start() usize {
        return count(.{ @as(i16, 7), true }, .{4});
    }
}.start, 21 };

pub const case_2095 = .{ struct {
    fn run(f: *const fn (u8) u8, v: u8) u8 {
        return f(v);
    }
    fn call(comptime n: u8, v: u8) u8 {
        return run(struct {
            fn add(x: u8) u8 {
                return n + x;
            }
        }.add, v);
    }
    pub fn start() u8 {
        return call(10, 3) + call(22, 7);
    }
}.start, 42 };

pub const case_2096 = .{ struct {
    const Section = struct {
        const Id = enum(u8) { a = 2, longer = 4 };
    };
    pub fn start() u8 {
        var n: u8 = 0;
        inline for (@as([]const []const u8, &.{ "longer", "a" })) |name| {
            const id = @field(Section.Id, name);
            n = n * 10 + @backingInt(id);
        }
        return n;
    }
}.start, 42 };

pub const case_2097 = .{ struct {
    fn previous(comptime T: type, x: T) T {
        const Bits = @Int(.unsigned, @bitSizeOf(T));
        var bits: Bits = @bitCast(x);
        bits -= 1;
        return @bitCast(bits);
    }
    pub fn start() u8 {
        const x = comptime previous(f128, 128);
        if (@as(i8, @intFromFloat(x)) != 127) return 1;
        return 42;
    }
}.start, 42 };

pub const case_2098 = .{ struct {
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
    const width = 2;
}.start, 42 };

pub const case_2099 = .{ struct {
    fn parse(x: u8) error{Bad}!u8 {
        if (x == 0) return error.Bad;
        return x;
    }
    inline fn check(x: u8) u8 {
        success: switch (x) {
            9 => return 2,
            else => if (x < 8) {
                if (parse(x)) |n| {
                    if (n == 1) return 11;
                    if (n == 2) break :success;
                } else |_| {}
                return 7;
            } else return 3,
        }
        return 42;
    }
    fn read(n: u8) u8 {
        return check(n);
    }
    pub fn start() u8 {
        if (read(0) != 7 or read(1) != 11 or read(3) != 7 or read(8) != 3 or read(9) != 2) return 1;
        return read(2);
    }
}.start, 42 };

pub const case_2100 = .{ struct {
    const Stack = struct {
        guard: u64 = 99,
        ctx: union(enum) { empty, value: u32 } = .empty,
        fn peek(self: *Stack) *Stack {
            return self;
        }
    };
    pub fn start() u32 {
        var stack: Stack = .{};
        var i: u32 = 0;
        while (i < 4) : (i += 1) {
            const curr: *Stack = stack.peek();
            if (i == 2 and curr.ctx == .empty) curr.ctx = .{ .value = i + 40 };
        }
        if (stack.guard != 99) return 1;
        return stack.ctx.value;
    }
}.start, 42 };

pub const case_2101 = .{ struct {
    const Char = struct { text: []const u8 = "!" };
    const Cell = struct { ch: Char = .{}, n: u8 };
    const Screen = struct { buf: []Cell, width: u16 };
    fn fill(screen: *Screen, cell: anytype) void {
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

pub const case_2102 = .{ struct {
    noinline fn relay(n: u8) anyerror!void {
        try run(n);
    }
    noinline fn run(n: u8) anyerror!void {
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

pub const case_2103 = .{ struct {
    fn copy(comptime T: type, dst: []T, src: []T) void {
        dst[0] = src[0];
        @memcpy(dst[1..], src[1..]);
    }
    fn edit(rows: [][]const u8) void {
        var tmp: [2][]const u8 = undefined;
        copy([]const u8, &tmp, rows[0..2]);
        copy([]const u8, rows[1..], &tmp);
    }
    pub fn main() usize {
        var rows = [_][]const u8{ "a", "xyz", "b" };
        edit(&rows);
        return rows[1][0] + rows[2].len;
    }
}.main, 100 };

pub const case_2104 = .{ struct {
    pub fn start() u8 {
        comptime {
            var a = [_:5]i16{ 3, 11, 13 };
            var p: [*]i16 = &a;
            p[1] = -8;
            _ = p[0..1 :-8];
        }
        return 42;
    }
}.start, 42 };

pub const case_2105 = .{ struct {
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
        return Reader(u64).run();
    }
}.start, 42 };

pub const case_2106 = .{ struct {
    const Fix = struct { at: u32, len: u16 };
    var store: [64]u8 align(8) = undefined;
    fn mk(comptime T: type, n: usize) []T {
        const p: [*]align(@alignOf(T)) T = @ptrCast(@alignCast(raw()));
        return p[0..n];
    }
    fn raw() [*]u8 {
        return &store;
    }
    fn size(memory: anytype) usize {
        const Child = @typeInfo(@TypeOf(memory)).pointer.child;
        const bytes: []u8 = @ptrCast(memory);
        return bytes.len / memory.len + @sizeOf(Child);
    }
    pub fn start() u8 {
        var st = [_]Fix{ .{ .at = 1, .len = 2 }, .{ .at = 2, .len = 3 } };
        const fx = mk([]Fix, 2);
        fx[0] = st[0..1];
        fx[1] = st[0..];
        fx[1][0].at += 1;
        return @intCast(fx[0][0].at + fx[1][1].len + fx[1].len + fx[0].len * 3 + size(fx));
    }
}.start, 42 };

pub const case_2107 = .{ struct {
    const Error = error{EndOfStream};
    fn pair(n: usize) Error!struct { usize, usize } {
        if (n == 0) return error.EndOfStream;
        if (n == 40) return .{ n, 2 };
        return .{ n, 3 };
    }
    fn mixed(n: usize) Error!struct { u8, usize, u16 } {
        return .{ 7, n, 513 };
    }
    fn read(n: usize) Error!u8 {
        const a, const b = try pair(n);
        const x, const y, const z = try mixed(a);
        if (x != 7 or y != 40 or z != 513) return 3;
        return @intCast(y + b);
    }
    pub fn start() u8 {
        _ = read(0) catch |err| {
            if (err != error.EndOfStream) return 1;
            return read(40) catch return 2;
        };
        return 4;
    }
}.start, 42 };

pub const case_2108 = .{ struct {
    pub fn start() u8 {
        const Item = struct { x: u8 = 3, comptime tag: u64 = 7 };
        const R = struct { items: [2]Item, bytes: [2]u8, z: [2]void };
        var p = "ab";
        var r: R = undefined;
        r = .{ .items = .{ .{}, .{ .x = 9 } }, .bytes = p.*, .z = .{ {}, {} } };
        const saved = r.bytes;
        r.bytes[0] = 0;
        p = "xy";
        const P = packed struct { lo: u3, hi: u5 };
        var bits: P = undefined;
        const alias = &bits.hi;
        alias.* = @intCast(r.items[1].x);
        bits.lo = @intCast(r.items[0].x);
        return @as(u8, @bitCast(bits)) + saved[0] + p[2] + @as(u8, @intCast(r.z.len));
    }
}.start, 174 };

pub const case_2109 = .{ struct {
    const Outer = enum { first, second };
    const Root = Outer;
    pub fn start() u8 {
        const v = Item{ .kind = .first };
        return @backingInt(v.kind);
    }
    const Item = struct {
        kind: Kind,
        const Inner = enum { second, first };
        const Kind = Root;
    };
}.start, 0 };

pub const case_2110 = .{ struct {
    const Precision = enum(u16) { low = 1, high = 300 };
    const Options = struct { precision: Precision };
    fn pick(flags: [2]u8, options: Options) u8 {
        const p = blk: {
            for (flags) |f| {
                if (f != 0) break :blk .high;
            }
            break :blk options.precision;
        };
        return if (p == .high) 40 else 2;
    }
    pub fn start() u8 {
        return pick(.{ 0, 1 }, .{ .precision = .low }) + pick(.{ 0, 0 }, .{ .precision = .low });
    }
}.start, 42 };

pub const case_2111 = .{ struct {
    fn recursive(T: type, seen: []const type) bool {
        for (seen) |V| if (V == T) return true;
        const next = seen ++ .{T};
        return switch (@typeInfo(T)) {
            .pointer => |p| recursive(p.child, next),
            .optional => |o| recursive(o.child, next),
            .array => |a| recursive(a.child, next),
            .@"union" => |u| inline for (u.field_types) |F| {
                if (recursive(F, next)) break true;
            } else false,
            .@"struct" => |s| for (s.field_types) |F| {
                if (recursive(F, next)) break true;
            } else false,
            else => false,
        };
    }
    pub fn start() u8 {
        if (comptime recursive(struct { a: *struct { x: ?u8 } }, &.{})) return 1;
        if (!comptime recursive(struct { a: [3]*@This() }, &.{})) return 2;
        if (!comptime recursive(struct { a: union { a: i32, b: *@This() } }, &.{})) return 3;
        return if (comptime recursive(struct { a: struct {
            const A = @This();
            b: struct { c: *struct { a: ?A } },
        } }, &.{})) 42 else 0;
    }
}.start, 42 };

pub const case_2112 = .{ struct {
    const b = other;
    const a = "hi";
    const other = "ok";
    fn same(x: *const u8, y: *const u8) bool {
        return x == y;
    }
    fn read() u8 {
        return b[1];
    }
    pub fn start() u8 {
        const equal = comptime &a[0] == &b[0];
        if (same(&a[0], &b[0]) != equal) return 0;
        if (equal != (read() == 'i')) return 0;
        return read();
    }
}.start, 107 };

pub const case_2113 = .{ struct {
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
            out.n += b[i];
        }
    }
}.start, 84 };

pub const case_2114 = .{ struct {
    const unrelated = 1;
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

pub const case_2115 = .{ struct {
    pub fn probe() u8 {
        var x: u5 = 17;
        _ = &x;
        const a = packed struct {
            lo: u3,
            hi: u5,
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
}.probe, 25 };

pub const case_2116 = .{ struct {
    const Point = extern struct { x: u8 };
    fn Box(comptime T: type) type {
        return struct {
            items: []T,
            fn get(self: @This()) error{Bad}![]T {
                return self.items;
            }
        };
    }
    fn get(b: Box(Point)) error{Bad}![]Point {
        return b.get();
    }
    pub fn start() u8 {
        var pts = [_]Point{.{ .x = 42 }};
        const s = get(.{ .items = &pts }) catch return 1;
        return s[0].x;
    }
}.start, 42 };

pub const case_2117 = .{ struct {
    const Filter = struct { enabled: ?bool };
    const Config = struct {
        enabled: bool,
        fn filter(self: Config) Filter {
            return .{ .enabled = self.enabled };
        }
    };
    fn use(f: Filter) u8 {
        return if (f.enabled orelse false) 42 else 0;
    }
    fn Wrap(comptime config: Config) type {
        return struct {
            fn read() u8 {
                return use(config.filter());
            }
        };
    }
    pub fn start() u8 {
        return Wrap(.{ .enabled = true }).read();
    }
}.start, 42 };

pub const case_2118 = .{ struct {
    const bias = 2;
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
}.start, 13 };

pub const case_2119 = .{ struct {
    fn Table(comptime Key: type) type {
        return struct {
            const Self = @This();
            const Item = struct { key: Key };
            fn find(_: *Self, root: ?*Item, out: *?*Item) ?*Item {
                out.* = null;
                if (root) |item| out.* = item;
                return root;
            }
            fn run(self: *Self, root: *Item) u8 {
                var out: ?*Item = undefined;
                const found = self.find(root, &out);
                if (found != out) return 1;
                const key = out.?.key;
                _ = self.find(null, &out);
                if (out != null) return 2;
                return key;
            }
        };
    }
    const T = Table(u8);
    const ItemType = T.Item;
    pub fn start() u8 {
        var items: [1]ItemType = undefined;
        items[0].key = 42;
        var table = T{};
        return table.run(&items[0]);
    }
}.start, 42 };

pub const case_2120 = .{ struct {
    const expected = 4;
    const C = struct {
        pub const Flags = packed struct {
            const Bits = u30;
            a: bool,
            used: bool,
            _: Bits = 0,
            comptime {
                if (@sizeOf(Flags) != expected) @compileError("bad flags");
            }
        };
    };
    fn set(items: []u32, i: usize) void {
        const flags: *C.Flags = @ptrCast(&items[i]);
        flags.used = true;
    }
    pub fn start() u8 {
        var a = [_]u32{ 3, 37 };
        set(&a, 1);
        return @intCast(a[0] + a[1]);
    }
}.start, 42 };

pub const case_2121 = .{ struct {
    fn target(_: u8, _: u8, _: u16) void {}
    fn count(comptime impl: anytype) u8 {
        const info = @typeInfo(@TypeOf(impl)).@"fn";
        const Storage = struct {
            const n: usize = blk: {
                var i: usize = 0;
                for (info.param_types[1..]) |param| {
                    if (param.? == u8) i += 1;
                }
                break :blk i;
            };
        };
        return @intCast(42 + Storage.n);
    }
    pub fn start() u8 {
        return count(target);
    }
}.start, 43 };

pub const case_2122 = .{ struct {
    const H = struct {
        ptr: *anyopaque,
        n: u8,
        pub const noop_ptr: *anyopaque = @ptrFromInt(~@as(usize, 0));
        fn init(n: u8) H {
            return .{ .ptr = noop_ptr, .n = n };
        }
        fn idle(h: *const H) bool {
            return h.ptr == noop_ptr;
        }
        fn set(h: *H, p: *anyopaque) void {
            if (h.ptr != noop_ptr) h.n = 0;
            h.ptr = p;
        }
    };
    pub fn start() u8 {
        var h: H = .init(41);
        if (!h.idle()) return 1;
        var x: u8 = 0;
        h.set(&x);
        if (h.idle()) return 2;
        return h.n + 1;
    }
}.start, 42 };

pub const case_2123 = .{ struct {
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
        return "AB";
    }
}.start, 73 };

pub const case_2124 = .{ struct {
    const Input = error{Empty};
    const Output = error{Full};
    const Count = usize;
    fn Cell(comptime T: type) type {
        return struct { n: T };
    }
    fn Packet(comptime T: type) type {
        return struct {
            const Item = Cell(T);
            item: Item,
        };
    }
    fn Box(comptime T: type) type {
        return struct {
            const Self = @This();
            const P = Packet(T);
            const Item = P.Item;
            packet: P,
            value: Item,
            count: Count,
            fn make(comptime U: type, x: U) (Input || Output)!Self {
                if (x == 0) return error.Empty;
                if (x == 1) return error.Full;
                return .{ .packet = .{ .item = .{ .n = 3 } }, .value = .{ .n = x }, .count = 7 };
            }
        };
    }
    fn score(x: u8) usize {
        const b = Box(u8).make(u8, x) catch |e| switch (e) {
            error.Empty => return 20,
            error.Full => return 5,
        };
        return b.value.n + b.packet.item.n + b.count;
    }
    pub fn start() usize {
        return score(0) + 2 * score(1) + score(2);
    }
}.start, 42 };

pub const case_2125 = .{ struct {
    const p = @extern(*fn (u8) u8, .{ .name = "bad" });
    pub fn main() u8 {
        if (false) _ = p;
        return 0;
    }
}.main, 0 };

pub const case_2126 = .{ struct {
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
}.optionalFalse, 5005 };

pub const case_2127 = .{ struct {
    const Node = struct { next: ?*Node = null, value: u8 };
    var a = Node{ .value = 5 };
    var b = Node{ .value = 17 };
    fn link(head: *Node, tail: ?*Node) void {
        const first: *Node, const next: ?*Node = pair: {
            break :pair .{ head, tail };
        };
        first.next = next;
    }
    fn move(head: ?*Node, other: *Node) void {
        const saved = other.next;
        other.next = null;
        if (head) |p| p.next = saved;
    }
    pub fn start() u8 {
        link(&a, &b);
        move(&a, &a);
        return a.next.?.value;
    }
}.start, 17 };

pub const case_2128 = .{ struct {
    fn probe(x: i32) u8 {
        var a: @Vector(3, i32) = .{ x, 0, 2147483647 };
        var before: [3]i32 = a;
        before[1] = 9;
        const mags = @as([3]u32, @abs(a));
        a[0] = -42;
        if (a[0] != -42 or before[0] != -2147483648) return 1;
        if (a[1] != 0 or before[1] != 9) return 4;
        if (mags[0] != 2147483648 or mags[1] != 0 or mags[2] != 2147483647) return 2;
        var b: @Vector(17, u64) = @splat(18446744073709551615);
        const saved = @as([17]u64, @abs(b));
        b = @splat(42);
        if (saved[16] != 18446744073709551615) return 3;
        return @intCast(b[16]);
    }
    pub fn main() u8 {
        return probe(-2147483648);
    }
}.main, 42 };

pub const case_2129 = .{ struct {
    const U = union(enum) {
        a: u8,
        b: u8,
        fn read(self: U) u8 {
            return switch (self) {
                inline else => |x| x,
            };
        }
    };
    fn read(ptr: *U) u8 {
        return ptr.read();
    }
    pub fn start() u8 {
        var u: U = .{ .a = 42 };
        return read(&u);
    }
}.start, 42 };

pub const case_2130 = .{ struct {
    const R = struct { ptr: ?*u8 };
    fn get(input: ?*u8, trace: *u8) error{Empty}!R {
        defer trace.* += 1;
        errdefer trace.* += 100;
        const ptr = input orelse return .{ .ptr = null };
        defer trace.* += 10;
        if (ptr.* == 0) return error.Empty;
        return .{ .ptr = ptr };
    }
    pub fn start() u8 {
        var trace: u8 = 0;
        var x: u8 = 42;
        const a = get(null, &trace) catch return 1;
        if (a.ptr != null or trace != 1) return 2;
        const b = get(&x, &trace) catch return 3;
        if (b.ptr != &x or trace != 12) return 4;
        x = 0;
        _ = get(&x, &trace) catch return trace;
        return 5;
    }
}.start, 123 };

pub const case_2131 = .{ struct {
    fn check(comptime name: anytype) void {
        if (name.len != 2) @compileError("wrong name");
    }
    pub fn start() u8 {
        const Entry = struct {
            id: u8,
            text: []const u8 = "a\n",
        };
        comptime check(@typeInfo(Entry).@"struct".field_names[0]);
        return 42;
    }
}.start, 42 };

pub const case_2132 = .{ struct {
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

pub const case_2133 = .{ struct {
    fn inc(n: u8) u8 {
        return n + 1;
    }
    fn twice(n: u8) u8 {
        return n * 2;
    }
    fn Variant(comptime T: type, comptime map: fn (u8) u8) type {
        return struct {
            x: T,
            pub fn run(n: u8) u8 {
                return map(n);
            }
        };
    }
    fn Wrapper(comptime V: type, comptime op: fn (u8) u8) type {
        return struct {
            pub fn score() u8 {
                return op(V.run(@sizeOf(V)));
            }
        };
    }
    const A = Variant(u32, inc);
    const X = Wrapper(A, inc);
    const Y = Wrapper(A, twice);
    const Z = Wrapper(B, inc);
    pub fn start() u8 {
        return X.score() + Y.score() + Z.score();
    }
    const B = Variant(u32, twice);
}.start, 25 };

pub const case_2134 = .{ struct {
    fn Box(comptime n: u16) type {
        return packed struct(Word) {
            const Self = @This();
            const Word = @Int(.unsigned, n);
            word: Word,
            pub const initial: Self = .{ .word = ~@as(Word, 0) };
        };
    }
    fn count(comptime T: type) u8 {
        const a = T.initial;
        return @popCount(a.word);
    }
    pub fn start() u8 {
        return count(Box(0)) + count(Box(5)) + count(Box(127));
    }
}.start, 132 };

pub const case_2135 = .{ struct {
    const R = struct { n: u8 };
    inline fn pick(x: ?u8, a: *const R, b: *const R) u8 {
        var n: u8 = 1;
        const ptr: *const R = blk: {
            if (x) |v| {
                const k = v + 1;
                if (k < 3) {
                    if (v == 0) return 5;
                    break :blk a;
                }
                n = k;
                break :blk b;
            } else {
                break :blk a;
            }
        };
        return ptr.n + n;
    }
    fn run(x: ?u8) u8 {
        const a = R{ .n = 3 };
        const b = R{ .n = 10 };
        return pick(x, &a, &b);
    }
    pub fn start() u8 {
        return run(null) + run(0) + run(1) + run(18);
    }
}.start, 42 };

pub const case_2136 = .{ struct {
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
    fn Map(comptime V: type) type {
        return struct {
            items: []const V,
            pub fn stringify(m: @This(), w: *W) error{Full}!void {
                for (m.items) |i| try w.write(i);
            }
        };
    }
    const Edit = struct { a: u32, b: u32 };
    const Work = struct { changes: ?Map([]const Edit) = null, n: ?u32 = null };
    fn run() error{Full}!u32 {
        var es = [_]Edit{.{ .a = 1, .b = 2 }};
        var ms = [_][]const Edit{&es};
        var w: W = .{};
        try w.write(Work{ .changes = .{ .items = &ms }, .n = 7 });
        return @intCast(w.n + 20);
    }
    pub fn start() u8 {
        return @intCast(run() catch 1);
    }
}.start, 42 };

pub const case_2137 = .{ struct {
    const Lib = struct {
        pub const Point = struct { x: u32 };
    };
    const Point = Lib.Point;
    const Command = union(enum) {
        polygon: Poly,
        pub const Poly = struct { vertices: []Point };
    };
    fn Header(comptime T: type) type {
        return struct { data: T, count: usize };
    }
    fn make(comptime T: type, points: []Point) error{Bad}!Header(T) {
        return .{ .data = .{ .vertices = points }, .count = 1 };
    }
    fn draw(points: []Point) error{Bad}!void {
        var h = try make(Command.Poly, points[0..0]);
        h.data.vertices = points;
        for (h.data.vertices) |*p| p.x += 2;
    }
    pub fn start() u32 {
        var points = [_]Point{.{ .x = 40 }};
        draw(&points) catch return 1;
        return points[0].x;
    }
}.start, 42 };

pub const case_2138 = .{ struct {
    pub fn main() u8 {
        const xs: [:7]const u8 = &[_:7]u8{ 8, 9 };
        var p: *const [2]u8 = &.{ 1, 2 };
        p = xs;
        return p[1];
    }
}.main, 9 };

pub const case_2139 = .{ struct {
    fn pack(x: u32) u8 {
        var bits: u128 = 0;
        inline for (0..4) |i| {
            var part: u128 = x;
            part |= i;
            if ((part & 0xff000000) != 0) return 2;
            bits |= part << (24 * i);
        }
        if (bits != 0xabcdefabcdeeabcdedabcdec) return 3;
        return 0;
    }
    pub fn start() u8 {
        if (pack(0xff000000) != 2) return 1;
        return pack(0xabcdec);
    }
}.start, 0 };

pub const case_2140 = .{
    struct {
        // The inner loop's capture is not in the argument; the outer one's is.
        fn sq(comptime k: u16) u16 {
            return k * k;
        }
        const list = [_]u16{ 1, 3 };
        fn total() u16 {
            var n: u16 = 0;
            for (list) |k| {
                for ([_]u8{ 0, 1 }) |on| {
                    if (on == 1) n += sq(k);
                }
            }
            for (list) |k| {
                for (list) |k2| n += sq(k * 2 + k2); // 9, 25, 49, 81
            }
            return n;
        }
        const got = total();
        pub fn start() u8 {
            return @intCast(got - 132);
        }
    }.start,
    42,
};

pub const case_2141 = .{ struct {
    const T = f16;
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
}.start, 64 };

pub const case_2142 = .{ struct {
    fn table(rows: [:null]const ?[*:0]const u8) ![:null]const ?[*:0]const u8 {
        return rows;
    }
    pub fn start() u8 {
        var rows = [_:null]?[*:0]const u8{"*"};
        const view = table(&rows) catch return 1;
        if (view[view.len] != null) return 2;
        return view[0].?[0];
    }
}.start, 42 };

pub const case_2143 = .{ struct {
    var events: u8 = 0;
    fn close(fd: u8) void {
        events = 4 * events + fd;
    }
    inline fn work(early: bool, left: bool) u8 {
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

pub const case_2144 = .{ struct {
    const Footer = struct {
        const Modify = enum(u16) {
            none = 5,
            _,
            fn encode(m: Modify, ptr: *Modify) Modify {
                const low: u16 = @truncate(@intFromPtr(ptr));
                return @fromBackingInt(@backingInt(m) ^ low);
            }
            fn reset(m: *Modify) void {
                _ = @atomicRmw(Modify, m, .Xchg, .encode(.none, m), .monotonic);
            }
        };
        fn read() u16 {
            var m: Modify = .none;
            m.reset();
            return @backingInt(m.encode(&m));
        }
    };
    pub fn start() u16 {
        return Footer.read();
    }
}.start, 5 };

pub const case_2145 = .{ struct {
    const State = struct { saved: []const u8 };
    const Sink = struct { ctx: *anyopaque };
    fn save(state: *State, data: []const u8) void {
        state.saved.ptr = data.ptr;
    }
    fn put(sink: Sink, bytes: []u8) void {
        const state: *State = @ptrCast(@alignCast(sink.ctx));
        bytes[0] = 17;
        save(state, "*");
        save(state, bytes);
        save(state, "A");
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
}.start, 65 };

pub const case_2146 = .{ struct {
    const Small = struct { n: u8 };
    const Large = struct { n: u8, extra: u32 };
    const Choice = union(enum) { small: Small, large: Large };
    fn expand(v: Small) Large {
        return .{ .n = v.n, .extra = 9 };
    }
    fn pick(u: Choice) Large {
        return switch (u) {
            .large => |v| v,
            .small => |v| expand(v),
        };
    }
    pub fn start() u32 {
        var values: [2]Choice = undefined;
        values[0] = .{ .small = .{ .n = 7 } };
        values[1] = .{ .large = .{ .n = 8, .extra = 18 } };
        const a = pick(values[0]);
        const b = pick(values[1]);
        return a.n + a.extra + b.n + b.extra;
    }
}.start, 42 };

pub const case_2147 = .{ struct {
    fn callback() !void {}
    fn size(comptime F: type) u8 {
        switch (@typeInfo(@typeInfo(F).@"fn".return_type.?)) {
            .error_union => |info| return @sizeOf(info.payload),
            else => return 9,
        }
    }
    pub fn start() u8 {
        return size(@TypeOf(callback)) + size(fn () error{Oops}!u32) + size(fn () u16);
    }
}.start, 13 };

pub const case_2148 = .{ struct {
    var view: []const u8 = "xB";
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
}.start, 167 };

pub const case_2149 = .{ struct {
    const Item = struct { n: u32 };
    const Other = struct { n: u32 };
    fn make(n: u32) ?Item {
        if (n == 0) return null;
        return .{ .n = n + 3 };
    }
    fn forward(n: u32) error{Bad}!?Item {
        if (n == 1) return error.Bad;
        return make(n);
    }
    pub fn start() u32 {
        if ((forward(0) catch unreachable) != null) return 1;
        if (forward(1) != error.Bad) return 2;
        return (forward(39) catch unreachable).?.n;
    }
}.start, 42 };

pub const case_2150 = .{ struct {
    fn width() ?comptime_int {
        return 4;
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
}.start, 39 };

pub const case_2151 = .{ struct {
    fn walk(n: u8) !void {
        if (n >= 2) return try walk(n - 2);
        if (n == 1) return error.Odd;
    }
    pub fn start() u8 {
        walk(0) catch |e| return if (e == error.Odd) 1 else 2;
        return 0;
    }
}.start, 0 };

pub const case_2152 = .{ struct {
    const names: []const []const u8 = &.{ "a", "x*" };
    fn read(xs: []const []const u8) u8 {
        if (xs.len != 2 or xs[0].len != 1 or xs[1].len != 2) return 0;
        return xs[1][1];
    }
    pub fn start() u8 {
        return read(names);
    }
}.start, 42 };

pub const case_2153 = .{ struct {
    const Flag = packed struct(u8) { x: bool, n: u7 };
    const Row = struct { flag: Flag };
    fn FieldType(comptime field: []const u8) type {
        return @FieldType(Row, field);
    }
    fn items(comptime field: []const u8, buf: []u8) []FieldType(field) {
        const F = FieldType(field);
        if (buf.len == 0) return &[_]F{};
        const p: [*]F = @ptrCast(buf.ptr);
        return p[0..buf.len];
    }
    pub fn start() u8 {
        var buf = [_]u8{ 2, 84 };
        const flags = items("flag", &buf);
        return flags[1].n + @as(u8, @intCast(items("flag", buf[0..0]).len));
    }
}.start, 42 };

pub const case_2154 = .{ struct {
    fn make(comptime T: type) fn (T) T {
        return struct {
            fn copy(x: T) T {
                return x;
            }
        }.copy;
    }
    pub fn start() u8 {
        const copy = make(u8);
        return copy(77);
    }
}.start, 77 };

pub const case_2155 = .{ struct {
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
    const Meta = struct { T: ?type };
    const t: Table(Meta) = .make(.{ .{Meta{ .T = null }}, .{Meta{ .T = u16 }} });
    fn Param(comptime name: []const u8) type {
        if (t.get(name.len)) |row| return row.T orelse void;
        return u32;
    }
    fn Selected() type {
        var names: []const [:0]const u8 = &.{};
        names = names ++ [1][:0]const u8{""};
        names = names ++ [1][:0]const u8{"x"};
        names = names ++ [1][:0]const u8{"xy"};
        var types: [names.len + 2]type = undefined;
        types[0] = u8;
        for (types[1 .. types.len - 1], names) |*ty, name| ty.* = Param(name);
        types[names.len + 1] = u64;
        return [@sizeOf(types[0]) + 2 * @sizeOf(types[1]) + @sizeOf(types[2]) + 3 * @sizeOf(types[3]) + @sizeOf(types[4])]u8;
    }
    pub fn start() u8 {
        return @sizeOf(Selected()) + 17;
    }
}.start, 42 };

pub const case_2156 = .{ struct {
    fn openDataFile(mode: enum { read, write }) u8 {
        return switch (mode) {
            .read => 2,
            .write => 40,
        };
    }
    pub fn start() u8 {
        return openDataFile(.read) + openDataFile(.write);
    }
}.start, 42 };

pub const case_2157 = .{ struct {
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
        const p = get(*const ?*const [3]u8, false) catch return 1;
        if (@intFromPtr(p) != @intFromPtr(&saved)) return 2;
        if (p.* != null) return 5;
        _ = get(*const ?*const [3]u8, true) catch |err| {
            if (err == error.Missing) return 42;
            return 3;
        };
        return 4;
    }
}.start, 42 };

pub const case_2158 = .{ struct {
    pub fn start() u8 {
        if (read()) |n| return n else |err| switch (err) {
            error.Missing => return 17,
            else => return 1,
        }
    }
    fn read() error{ Missing, Other }!u8 {
        return error.Missing;
    }
}.start, 17 };

pub const case_2159 = .{ struct {
    const Token = u32;
    const Key = enum { a, b };
    fn run(n: Token, key: Key) Token {
        const first: Token, const label: ?Token = switch (key) {
            .a => .{ n + 2, n },
            .b => .{ n, null },
        };
        return first + (label orelse 0);
    }
    pub fn start() u32 {
        return run(12, .a) + run(16, .b);
    }
}.start, 42 };

pub const case_2160 = .{ struct {
    const E = enum(u32) { a = 2, b = 10 };
    fn pick(x: ?u8) error{Bad}!u8 {
        const value = outer: {
            if (x) |v| inner: {
                if (v == 1) break :inner;
                const opt: ?u8 = if (v == 2) null else v + 1;
                const n = opt orelse break :inner;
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

pub const case_2161 = .{ struct {
    fn Table(comptime K: type) type {
        return struct {
            const Entry = struct { slot: *K };
            fn get(slots: []K) error{Missing}!Entry {
                return .{ .slot = &slots[1] };
            }
        };
    }
    fn put(slots: [][]const u8, data: []const u8) void {
        const entry = Table([]const u8).get(slots) catch return;
        entry.slot.* = data[1..];
    }
    pub fn start() u8 {
        var slots = [_][]const u8{ "abc", "q" };
        put(&slots, "x*!");
        if (slots[0].len != 3 or slots[1].len != 2) return 3;
        return slots[1][0];
    }
}.start, 42 };

pub const case_2162 = .{ struct {
    const P = extern struct { x: u8, y: u8 };
    fn Elem(comptime T: type) type {
        return @typeInfo(T).pointer.child;
    }
    inline fn none(comptime T: type) ?Elem(T) {
        return null;
    }
    pub fn start() u8 {
        return if (none([]P) == null) 42 else 1;
    }
}.start, 42 };

pub const case_2163 = .{ struct {
    fn one(x: u8) u8 {
        return x + 2;
    }
    const R = struct { ops: *const T };
    const T = struct { call: *const fn (u8) u8 = one };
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
        return x * 4;
    }
}.start, 28 };

pub const case_2164 = .{ struct {
    const E = error{ Z, A };
    fn score(result: anytype) u8 {
        if (@TypeOf(result) != E!void) return 0;
        result catch |err| return if (err == error.Z) 10 else 30;
        return 2;
    }
    fn read(err: ?E) u8 {
        return score(err orelse {});
    }
    pub fn start() u8 {
        if (read(null) != 2) return 1;
        if (read(error.Z) != 10) return 2;
        if (read(error.A) != 30) return 3;
        return 42;
    }
}.start, 42 };

pub const case_2165 = .{ struct {
    const width = 16;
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
}.start, 234 };

pub const case_2166 = .{ struct {
    fn get(p: *[2]u32) error{Bad}!*[2]u32 {
        return p;
    }
    fn write(args: anytype) void {
        args[1][1] = args[0];
    }
    fn check(result: anytype, n: u32) void {
        if (result) |ptr| write(.{ n, ptr }) else |_| {}
    }
    pub fn start() u32 {
        var a = [_]u32{ 7, 11 };
        check(get(&a), 35);
        return a[0] + a[1];
    }
}.start, 42 };

pub const case_2167 = .{ struct {
    var count: u8 = 0;
    inline fn bump(comptime T: type) T {
        count += 1;
        return 7;
    }
    pub fn start() u8 {
        const a = bump(f32);
        const b = bump(f32);
        return @as(u8, @intFromFloat(a + b)) + count;
    }
}.start, 16 };

pub const case_2168 = .{ struct {
    const Kind = enum { a, b };
    const Value = union(enum) { b, a, n: u32 };
    fn fill(items: []Value, kinds: []const Kind) void {
        for (kinds, 0..) |k, i| items[i] = switch (k) {
            .a => .a,
            .b => .b,
        };
    }
    pub fn start() u8 {
        var items: [2]Value = undefined;
        fill(&items, &.{ .b, .a });
        if (items[0] != .b) return 1;
        if (items[1] != .a) return 2;
        return 42;
    }
}.start, 42 };

pub const case_2169 = .{ struct {
    const T = struct { a: u32, b: u8 };
    const R = struct { comptime first: [2]u32 = [2]u32{ 1, 2 }, comptime second: T = T{ .a = 3, .b = 4 }, data: u8 };
    pub fn start() u8 {
        var r: R = .{ .data = 36, .first = .{ 1, 2 }, .second = .{ .a = 3, .b = 4 } };
        r.first = [2]u32{ 1, 2 };
        r.second = T{ .b = 4, .a = 3 };
        r.first[1] = 2;
        r.second.b = 4;
        return r.data + @as(u8, @intCast(r.first[1])) + r.second.b;
    }
}.start, 42 };

pub const case_2170 = .{ struct {
    const E = enum(u16) { a = 0, b = 500, c = 65535 };
    fn run() u8 {
        var x: E align(4) = .b;
        if (@atomicRmw(E, &x, .Xchg, .c, .seq_cst) != .b or x != .c) return 1;
        x = .a;
        if (@cmpxchgStrong(E, &x, .b, .c, .acq_rel, .acquire).? != .a) return 2;
        if (@cmpxchgStrong(E, &x, .a, .b, .seq_cst, .seq_cst) != null or x != .b) return 3;
        @atomicStore(E, &x, .c, .release);
        if (@atomicLoad(E, &x, .acquire) != .c) return 4;
        return 21;
    }
    pub fn start() u8 {
        return run() + (comptime run());
    }
}.start, 42 };

pub const case_2171 = .{ struct {
    fn change(a: []u8) u9 {
        a[0] += 1;
        return 271;
    }
    fn probe(a: []u8) u8 {
        const b = @as(@Vector(8, u8), a[0..8].*) & @as(@Vector(8, u9), @splat(change(a)));
        if (b[0] != 13 or b[7] != 7 or a[0] != 30) return 1;
        return 0;
    }
    pub fn main() u8 {
        var a = [_]u8{ 29, 1, 2, 3, 4, 5, 6, 7 };
        return probe(&a);
    }
}.main, 0 };

pub const case_2172 = .{ struct {
    const Ids = struct {
        const User = u32;
        const Group = User;
    };
    const Table = struct { call: *const fn (?Ids.User, ?Ids.Group) u8 };
    fn read(a: ?Ids.Group, b: ?Ids.User) u8 {
        if (a == null) return if (b.? == 0) 17 else 1;
        return if (a.? == 4294967295 and b == null) 42 else 2;
    }
    pub fn start() u8 {
        const table = Table{ .call = read };
        return table.call(null, 0) + table.call(4294967295, null);
    }
}.start, 59 };

pub const case_2173 = .{ struct {
    const Inner = extern struct { ids: [4]u32, data: *const anyopaque };
    const Row = struct { name: []const u8, value: Inner };
    fn cast(bytes: []u8) []Row {
        return @ptrCast(@alignCast(bytes));
    }
    pub fn start() u8 {
        var bytes: [80]u8 align(8) = undefined;
        return @intCast(cast(&bytes).len);
    }
}.start, 2 };

pub const case_2174 = .{ struct {
    pub fn start() u16 {
        var a = [_]u16{ 300, 2, 3 };
        const view: []const u16 = &a;
        for (view) |*x| {
            if (x.* > 2) return x.*;
        }
        return 0;
    }
}.start, 300 };

pub const case_2175 = .{ struct {
    noinline fn inspect(v: anytype, f: anytype) u8 {
        const T = @TypeOf(v, f);
        switch (@typeInfo(T)) {
            .vector => |info| {
                if (info.child != @TypeOf(f[1], v[1])) return 1;
                var values: [2]T = undefined;
                @memset(&values, v);
                const lanes: [info.len]info.child = values[1];
                values[1] = f;
                if (values[1][1] != 0.5 or lanes[0] != 13 or lanes[2] != 16777215) return 2;
                return @intFromFloat(lanes[1]);
            },
            else => unreachable,
        }
    }
    fn run(x: u24) u8 {
        var a = [_]@Vector(3, u24){ .{ 13, x, 16777215 }, .{ 4, 5, 6 }, .{ 7, 8, 9 } };
        @memmove(a[1..], a[0..2]);
        return inspect(a[1], @Vector(3, f32){ 1, 0.5, 3 });
    }
    pub fn main() u8 {
        return run(42);
    }
}.main, 42 };

pub const case_2176 = .{ struct {
    const Row = struct { label: []const u8 };
    const List = struct {
        completions: []const Row,
        inline fn size(list: *const List) usize {
            return comptime list.completions.len;
        }
    };
    fn callback(n: u32) u32 {
        return n + 1;
    }
    const Item = struct { rule: union(enum) { cb: *const fn (u32) u32, list: List } };
    const Box = struct {
        items: []const Item,
        fn init(items: []const Item) Box {
            return .{ .items = items };
        }
    };
    const a: Box = .init(&.{ .{ .rule = .{ .cb = callback } }, .{ .rule = .{ .list = .{
        .completions = &.{ .{ .label = "hi" }, .{ .label = "bye" } },
    } } } });
    fn read(i: usize) usize {
        const list = a.items[1].rule.list;
        var flags: [list.completions.len]bool = @splat(false);
        if (list.size() != flags.len) return 9;
        flags[i] = true;
        return if (flags[1]) flags.len else 0;
    }
    pub fn start() usize {
        return read(0) + read(1);
    }
}.start, 2 };

pub const case_2177 = .{ struct {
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
    fn read(bytes: []const u8, dest: *usize) void {
        dest.* += bytes.len + bytes[0];
    }
    fn terminated(bytes: [:0]const u8, dest: *usize) void {
        dest.* += bytes.len + bytes[1];
    }
    pub fn start() usize {
        var n: usize = 1;
        run(read, .{ "A", &n });
        if (n != 67) return 0;
        run(terminated, .{ "xyz", &n });
        return n;
    }
}.start, 191 };

pub const case_2178 = .{ struct {
    const Z = struct {};
    fn bump(p: []u8) void {
        p[0] += 1;
    }
    fn pick(before: [2]u8, _: void, _: Z, n: u128, after: []const u8) u8 {
        return before[0] * 10 + after[0] + @as(u8, @truncate(n >> 64));
    }
    fn run() u8 {
        var a = [_]u8{ 3, 8 };
        return pick(a, bump(&a), .{}, 0x80000000000000009, &a);
    }
    pub fn start() u8 {
        return run();
    }
}.start, 42 };

pub const case_2179 = .{ struct {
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
        if (!same(sum, 6) or !same(diff, 231584178474632390847141970017375815706539969331281128078915168015826259279865)) return 1;
        if ((comptime add(T, 231584178474632390847141970017375815706539969331190984036232271704003750566006, 90144042682896311822508713872)) != 6) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u257, 231584178474632390847141970017375815706539969331190984036232271704003750566006, 90144042682896311822508713865, 90144042682896311822508713872);
    }
}.start, 42 };

pub const case_2180 = .{ struct {
    const E = enum { a, b, c };
    var gate: u32 = 0;
    fn e(n: u32) ?E {
        const v = blk: {
            if (n == 0) {
                gate += 1;
                break :blk null;
            }
            if (n == 1) {
                gate += 1;
                break :blk E.b;
            }
            break :blk @as(?E, if (n == 2) null else .c);
        };
        return v;
    }
    pub fn start() u8 {
        var bad: u32 = 0;
        if (e(0) != null or e(2) != null) bad += 1;
        if (e(1).? != .b or e(3).? != .c) bad += 1;
        if (gate != 2) return @intCast(100 + gate);
        return @intCast(42 + bad);
    }
}.start, 42 };

pub const case_2181 = .{ struct {
    const Opt = struct { n: u8 = 42 };
    const Choice = union(enum) { a: bool, b: Opt };
    const Result = struct { value: ?Choice };
    pub fn start() u8 {
        var r = Result{ .value = null };
        r.value = @unionInit(Choice, "b", .{});
        if (r.value) |*v| {
            const target = &@field(v.*, "b");
            target.n += 1;
        }
        return r.value.?.b.n;
    }
}.start, 43 };

pub const case_2182 = .{ struct {
    const R = struct { n: u8 };
    fn pick(x: ?u8, a: *const R, b: *const R) u8 {
        var n: u8 = 1;
        const ptr: *const R = blk: {
            if (x) |v| {
                const k = v + 1;
                if (k < 3) {
                    if (v == 0) return 5;
                    break :blk a;
                }
                n = k;
                break :blk b;
            } else {
                break :blk a;
            }
        };
        return ptr.n + n;
    }
    fn run(x: ?u8) u8 {
        const a = R{ .n = 3 };
        const b = R{ .n = 10 };
        return pick(x, &a, &b);
    }
    pub fn start() u8 {
        return run(null) + run(0) + run(1) + run(18);
    }
}.start, 42 };

pub const case_2183 = .{ struct {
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
            const Item = extern struct { x: u16 };
        };
    };
    pub fn start() u8 {
        return Outer.run();
    }
}.start, 2 };

pub const case_2184 = .{ struct {
    pub fn answer() u8 {
        const Tag = enum(u8) { a = 90, b = 3 };
        const U = union(Tag) { a: u16, b: u8 };
        const x = U{ .b = 39 };
        const One = union(enum) { n: u8 };
        var y: One = undefined;
        switch (y) {
            inline else => |*p, tag| {
                if (tag != .n) return 1;
                p.* = 3;
            },
        }
        switch (x) {
            inline .a, .b => |v, tag| {
                if (@TypeOf(v) != u8 or @backingInt(tag) != y.n) return 2;
                return v + y.n;
            },
        }
    }
}.answer, 42 };

pub const case_2185 = .{ struct {
    fn Table(comptime n: usize) type {
        const Item = @Int(.unsigned, 8);
        return struct {
            const size = n + 1;
            const items = make: {
                const values = [_]u16{ 11, 22, 33, 38 };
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
}.start, 42 };

pub const case_2186 = .{ struct {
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
                n.* += 8;
                return undefined;
            }
            const Pair = struct { a: u64, b: u64 };
        };
        const folded = comptime S.entry();
        return S.entry() + folded;
    }
}.start, 22 };

pub const case_2187 = .{ struct {
    const Store = struct { data: [2]u8 };
    const Dispatch = struct { call: *const fn (*Store) ?[*]u8 = op };
    fn op(s: *Store) ?[*]u8 {
        const v: []u8 = &s.data;
        return v.ptr;
    }
    fn run(d: Dispatch, x: *Store) ?[*]u8 {
        return d.call(x);
    }
    pub fn start() u8 {
        var a = Store{ .data = .{ 4, 9 } };
        const p = run(Dispatch{}, &a) orelse return 1;
        p[1] += 7;
        return a.data[1] + p[1];
    }
}.start, 32 };

pub const case_2188 = .{ struct {
    var storage = [_]u8{ 12, 42, 7, 9 };
    var slot: ?[*]u8 = null;
    fn view(ptr: [*]u8) ?[*]u8 {
        return ptr;
    }
    fn acquire() ?[*]u8 {
        var local = [_]u8{ 5, 6, 7, 8 };
        const bytes = provide(&local) catch return null;
        const ptr = view(bytes.ptr).?;
        _ = @cmpxchgStrong(@TypeOf(slot), &slot, null, ptr, .monotonic, .monotonic);
        return ptr;
    }
    pub fn start() u8 {
        const ptr = acquire().?;
        if (ptr != slot.?) return 1;
        return ptr[1];
    }
    fn provide(arg: [*]u8) error{Failed}![]u8 {
        _ = arg;
        return storage[0..];
    }
}.start, 42 };

pub const case_2189 = .{ struct {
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
        const x = read(5) catch |err| return if (err == error.Other) 17 else 9;
        return @intCast(x);
    }
}.start, 45 };

pub const case_2190 = .{ struct {
    fn value() comptime_int {
        return 21;
    }
    const E = enum(u8) { a = value(), b };
    pub fn start() u16 {
        return @backingInt(E.a) + again();
    }
    fn count(n: u16) u16 {
        var i: u16 = 0;
        while (i < n) : (i += 1) {}
        return i;
    }
    fn again() u16 {
        const a = @backingInt(E.a);
        const b = comptime count(998);
        return a + b;
    }
}.start, 1040 };

pub const case_2191 = .{ struct {
    fn run(n: u8) u8 {
        var i = n;
        outer: while (true) {
            switch (i) {
                0 => return 7,
                else => {
                    i -= 1;
                    continue :outer;
                },
            }
            unreachable;
        }
    }
    pub fn start() u8 {
        return run(3);
    }
}.start, 7 };

pub const case_2192 = .{ struct {
    fn count(args: anytype, other: anytype) usize {
        const ArgsType = @TypeOf(args);
        const info = @typeInfo(ArgsType);
        if (info != .@"struct") @compileError("expected struct");
        const field_names = info.@"struct".field_names;
        if (!info.@"struct".is_tuple) return 99;
        return field_names.len * 10 + @typeInfo(@TypeOf(other)).@"struct".field_names.len;
    }
    pub fn start() usize {
        return count(.{}, .{4});
    }
}.start, 1 };

pub const case_2193 = .{ struct {
    const U = union(enum) { a: u8, b: u8 };
    fn wrap(u: U) u8 {
        return u.a;
    }
    fn read(x: ?u8) u8 {
        return wrap(switch (@as(u8, 1)) {
            1 => .{ .a = x.? },
            else => .{ .b = 0 },
        });
    }
    pub fn start() u8 {
        return read(42);
    }
    pub fn bad() u8 {
        return read(null);
    }
}.start, 42 };

pub const case_2194 = .{ struct {
    fn get(x: usize) ?usize {
        if (x == 1) return null;
        return x;
    }
    pub fn start() u8 {
        if (get(1) == 0) return 1;
        if (0 != get(0)) return 2;
        if (get(1) != get(1)) return 3;
        if (get(0) == get(1)) return 4;
        if (get(0) == get(0x8000000000000000)) return 5;
        if ((get(1) orelse 42) != 42) return 6;
        return 42;
    }
}.start, 42 };

pub const case_2195 = .{ struct {
    fn classify(comptime T: type, comptime x: ?T) u32 {
        if (x) |v| return v orelse 7;
        return 2;
    }
    pub fn start() u32 {
        if (classify(?u32, null) != 2) return 1;
        if (classify(?u32, @as(?u32, null)) != 7) return 3;
        return classify(?u32, 42);
    }
}.start, 42 };

pub const case_2196 = .{ struct {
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
    const other = .tan;
}.start, 42 };

pub const case_2197 = .{ struct {
    pub fn start() u8 {
        var a = [3]u16{ 4, 9, 11 };
        const p = @as(*volatile [3]u16, @ptrFromInt(@intFromPtr(&a)));
        p[1] = 37;
        return @intCast(p[0] + p[1] + a[2]);
    }
}.start, 52 };

pub const case_2198 = .{ struct {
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
        const n = work(4) catch 8;
        if (events != 45) return 0;
        return n;
    }
}.start, 8 };

pub const case_2199 = .{ struct {
    const Sub = struct { n: u32 };
    const Item = struct { sub: Sub, buf: []u8 = &.{} };
    const Holder = struct { item: ?Item = null };
    const Root = struct { handle: *Holder };
    fn read(root: *Root) u32 {
        const maybe: ?*const Item = if (root.handle.item) |*t| t else null;
        const v = maybe orelse return 2;
        return v.sub.n;
    }
    pub fn start() u8 {
        var holder: Holder = .{};
        var root: Root = .{ .handle = &holder };
        if (read(&root) != 2) return 1;
        holder.item = .{ .sub = .{ .n = 42 } };
        return @intCast(read(&root));
    }
}.start, 42 };

pub const case_2200 = .{ struct {
    fn List(comptime T: type) type {
        return struct {
            const Self = @This();
            items: []T,
            fn put(self: *Self, value: T) error{Full}!void {
                const slot = try self.add();
                slot.* = value;
            }
            fn add(self: *Self) error{Full}!*T {
                if (self.items.len == 0) return error.Full;
                return self.last();
            }
            fn last(self: *Self) *T {
                return &self.items[self.items.len - 1];
            }
        };
    }
    pub fn start() u8 {
        var x: u64 = 11;
        var y: u64 = 31;
        var slots = [_]*u64{ &x, &x };
        var list = List(*u64){ .items = &slots };
        list.put(&y) catch return 1;
        if (slots[0] != &x) return 2;
        return @intCast(slots[0].* + slots[1].*);
    }
}.start, 42 };

pub const case_2201 = .{ struct {
    fn a(n: u32) anyerror!void {
        if (n == 0) return error.A;
        b(n - 1) catch |e| return if (e == error.B) error.X else e;
    }
    fn b(n: u32) anyerror!void {
        if (n == 0) return error.B;
        c(n - 1) catch |e| {
            if (e == error.X) return;
            return e;
        };
    }
    fn c(n: u32) anyerror!void {
        if (n == 0) return error.C;
        a(n - 1) catch |e| return e;
    }
    fn code(n: u32) u32 {
        a(n) catch |e| return switch (e) {
            error.A => 1,
            error.B => 2,
            error.C => 3,
            error.X => 4,
            else => 5,
        };
        return 6;
    }
    pub fn both() u32 {
        return code(1) * 10 + code(2);
    }
    pub fn start() u32 {
        return code(3) * 10 + code(4);
    }
}.start, 16 };

pub const case_2202 = .{ struct {
    const Entry = struct { n: usize };
    var target: Entry = .{ .n = 47 };
    const Item = struct {
        id: usize,
        container: Container,
        const Container = union { prev: ?*Item, entry: *Entry };
        fn get() *Item {
            return @ptrCast(&words[0]);
        }
        fn put(value: Container) void {
            Item.get().* = .{ .id = 13, .container = value };
        }
    };
    var words: [3]usize = .{ 9, 0, 0 };
    pub fn start() usize {
        Item.put(.{ .entry = &target });
        const p: *const Item = .get();
        const e = p.container.entry;
        Item.put(.{ .entry = e });
        return e.n + words[0];
    }
}.start, 60 };

pub const case_2203 = .{ struct {
    fn read(n: u8) error{Failed}!usize {
        if (n == 1) return error.Failed;
        return n;
    }
    fn close(n: u8) bool {
        return blk: {
            if (n == 0) break :blk true;
            _ = read(n) catch |err| switch (err) {
                error.Failed => break :blk true,
            };
            break :blk n == 3;
        };
    }
    pub fn start() u8 {
        if (!close(0) or !close(1) or close(2) or !close(3)) return 0;
        return 42;
    }
}.start, 42 };

pub const case_2204 = .{ struct {
    const Child = struct { n: usize, m: usize };
    const R = struct { child: Child, tail: usize };
    fn build(xs: []usize) R {
        return .{ .child = if (xs.len != 0) label: {
            const n = xs[0];
            const rest = xs[1..];
            break :label .{ .n = n, .m = rest.len };
        } else .{ .n = 7, .m = 3 }, .tail = 11 };
    }
    pub fn start() usize {
        var a = [_]usize{ 13, 8 };
        const x = build(&a);
        const y = build(a[0..0]);
        return x.child.n + x.child.m + y.child.n + y.child.m + y.tail;
    }
}.start, 35 };

pub const case_2205 = .{ struct {
    fn Cell(comptime T: type) type {
        return extern struct {
            raw: T,
            fn get(self: *const @This()) T {
                return self.raw;
            }
        };
    }
    const Holder = struct {
        cell: ?*Cell(u32) = null,
        fn read(self: *Holder) u32 {
            if (self.cell) |cell| return cell.get();
            return 1;
        }
    };
    pub fn start() u8 {
        var cell: Cell(u32) = .{ .raw = 41 };
        var full = Holder{ .cell = &cell };
        var empty = Holder{};
        return @intCast(full.read() + empty.read());
    }
}.start, 42 };

pub const case_2206 = .{ struct {
    fn check(a: anyerror) u8 {
        if (a == error.A) return 42;
        return 1;
    }
    inline fn same(a: anyerror) bool {
        return check(a) == 42;
    }
    pub fn main() u8 {
        if (comptime !same(error.A)) return 1;
        if (comptime check(error.B) == check(error.A)) return 2;
        return 42;
    }
}.main, 42 };

pub const case_2207 = .{ struct {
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
        const n = work(3) catch 8;
        if (events != 136) return 0;
        return n;
    }
}.start, 23 };

pub const case_2208 = .{ struct {
    const stride = @sizeOf(Packet);
    const Packet = extern struct {
        data: [2:0]u8 = Codes.empty,
        kind: Kind = .one,
        const Codes = struct {
            const empty = [_:0]u8{ 0, 0 };
        };
        const Kind = enum(u16) { one, two };
    };
    pub fn start() usize {
        return stride;
    }
}.start, 6 };

pub const case_2209 = .{ struct {
    const Kind = enum(u8) { low = 3, high = 45 };
    const Choice = union(enum) { kind: Kind, other: void, T: type };
    const Row = struct { choice: Choice };
    fn make(comptime choice: Choice) Row {
        return Row{ .choice = choice };
    }
    fn read() u8 {
        const row = make(.{ .kind = .high });
        return @backingInt(row.choice.kind);
    }
    pub fn start() u8 {
        return comptime read();
    }
}.start, 45 };

pub const case_2210 = .{ struct {
    fn read(n: u8) error{ Large, Bad }!u8 {
        if (n == 0) return error.Bad;
        if (n == 1) return error.Large;
        return n;
    }
    fn parse(n: u8) error{ Invalid, Large }!u8 {
        return read(n) catch |err| switch (err) {
            error.Bad => return error.Invalid,
            error.Large => |e| return e,
        };
    }
    fn probe(n: u8) u8 {
        const x = parse(n) catch |e| switch (e) {
            error.Large => return 2,
            error.Invalid => return 1,
        };
        return x;
    }
    pub fn start() u8 {
        return probe(0) * 100 + probe(1) * 10 + probe(5);
    }
}.start, 125 };

pub const case_2211 = .{ struct {
    fn Row(comptime bits: u16) type {
        const Item = @Int(.unsigned, bits);
        const Cells = [3]Item;
        return struct { cells: Cells = @splat(10) };
    }
    pub fn start() usize {
        const R = Row(16);
        const a: R = .{};
        const b: R = .{ .cells = @splat(7) };
        return @as(usize, a.cells[2]) + b.cells[0] + @sizeOf(R);
    }
}.start, 23 };

pub const case_2212 = .{ struct {
    pub fn start() u8 {
        const U = @Union(.@"extern", null, &.{ "int", "float" }, &.{ i32, f32 }, &.{ .{}, .{} });
        var u = U{ .int = 1 };
        u.float = 2.0;
        u.int = 3;
        if (u.int != 3 or @sizeOf(U) != 4) return 1;
        const P = @Union(.@"packed", null, &.{ "signed", "unsigned" }, &.{ i8, u8 }, &.{ .{}, .{} });
        var p: P = .{ .signed = -2 };
        _ = &p;
        return p.unsigned;
    }
}.start, 254 };

pub const case_2213 = .{ struct {
    const amount: usize = 123;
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
}.start, 123 };

pub const case_2214 = .{ struct {
    const K = enum { a, b };
    const U = union(K) { a: u8, b: usize };
    fn view(comptime T: type, bytes: [*]u8) error{Bad}!*align(@alignOf(T)) T {
        const ptr: *align(@alignOf(T)) T = @ptrCast(@alignCast(bytes));
        return ptr;
    }
    pub fn start() u8 {
        var storage: [32]u8 align(8) = undefined;
        const ptr = view(U, &storage) catch return 0;
        ptr.* = .{ .a = 42 };
        return ptr.a;
    }
}.start, 42 };

pub const case_2215 = .{ struct {
    const Header = extern struct {
        mode: [2:9]u8 = defaults.file,
        tail: u8 = 3,
        const defaults = struct {
            const file = [_:9]u8{ 10, 20 };
        };
    };
    pub fn start() u8 {
        const h: Header = .{};
        return h.mode[0] + h.mode[1] + h.mode[2] + h.tail;
    }
}.start, 42 };

pub const case_2216 = .{ struct {
    const Index = enum(u32) { a, b, c, d, none, _ };
    const Simple = enum(u32) { x, y, z, only };
    const Tag = enum { simple, ty, int, func };
    fn typeOf(tag: Tag, data: u32) Index {
        return switch (tag) {
            .simple => switch (@as(Simple, @fromBackingInt(data))) {
                .x => .a,
                .y => .b,
                .z => .c,
                .only => unreachable,
            },
            .ty => .d,
            .int => @fromBackingInt(data),
            .func => .none,
        };
    }
    pub fn start() u8 {
        var n: u32 = 0;
        n += @backingInt(typeOf(.simple, 2)) * 10;
        n += @backingInt(typeOf(.simple, 1));
        n += @backingInt(typeOf(.ty, 1));
        n += @backingInt(typeOf(.int, 14));
        n += @backingInt(typeOf(.func, 1));
        return @intCast(n);
    }
}.start, 42 };

pub const case_2217 = .{ struct {
    const Entry = struct { _: void align(32) = {}, counts: [2]usize = @splat(1) };
    const Table = struct { entries: [3]Entry, tag: u8 };
    var table: Table = .{ .entries = @splat(.{}), .tag = 9 };
    fn first() *Entry {
        return &table.entries[0];
    }
    fn add(p: *Entry, n: usize) usize {
        p.counts[1] += n;
        return p.counts[1];
    }
    fn pick(i: u32) u8 {
        var p = first();
        _ = add(p, 7);
        p = &table.entries[i];
        return @intCast(add(first(), 0) + add(p, 24) + table.tag);
    }
    pub fn start() u8 {
        return pick(2);
    }
}.start, 42 };

pub const case_2218 = .{ struct {
    const Item = struct {
        n: u8,
        fn read(x: ?@This()) u8 {
            var y: ?@This() = null;
            y = .{ .n = 7 };
            if (x) |v| return v.n;
            return y.?.n;
        }
    };
    fn identity(x: ?Item) ?Item {
        return x;
    }
    pub fn start() u8 {
        var item = Item{ .n = 3 };
        var x: ?Item = item;
        const saved = x;
        const payload = x.?;
        item.n = 9;
        x.?.n = 5;
        if (payload.n != 3 or x.?.n != 5 or item.n != 9) unreachable;
        x = null;
        return Item.read(identity(saved)) * 10 + Item.read(identity(x));
    }
}.start, 37 };

pub const case_2219 = .{ struct {
    const Node = struct {
        const Index = enum(u32) { first = 4 };
    };
    const Pair = struct { left: Node.Index, right: u32 };
    fn read(extra: anytype) u32 {
        const info = @typeInfo(@TypeOf(extra)).@"struct";
        var sum: u32 = 0;
        inline for (info.field_names, info.field_types) |name, T| {
            const data: u32 = switch (T) {
                Node.Index => @backingInt(@field(extra, name)),
                u32 => @field(extra, name),
                else => @compileError("unexpected field"),
            };
            sum = sum * 10 + data;
        }
        return sum;
    }
    pub fn start() u32 {
        return read(Pair{ .left = .first, .right = 2 });
    }
}.start, 42 };

pub const case_2220 = .{ struct {
    pub fn start() u8 {
        const Node = struct {
            const Self = @This();
            next: *const fn (u8) Self,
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

pub const case_2221 = .{ struct {
    const Kind = enum { a, b };
    const Child = struct { x: u8 = 42 };
    fn Table(comptime kind: Kind) type {
        return struct { child: Child = if (kind == .a) .{} else .{ .x = 1 } };
    }
    fn init() Table(.a) {
        return .{};
    }
    pub fn start() u8 {
        return init().child.x;
    }
}.start, 42 };

pub const case_2222 = .{ struct {
    fn check(x: u64, n: u7) u8 {
        var a = @as(u128, x);
        a <<= n;
        const saved = a;
        a ^= x;
        a = x | a;
        if (n == 64) a >>= 64;
        if (a != x) return 1;
        if (saved >> 64 != x) return 2;
        return 0;
    }
    pub fn start() u8 {
        return check(0x8123456789abcdef, 64);
    }
}.start, 0 };

pub const case_2223 = .{ struct {
    fn leaf(x: usize) error{Bad}!usize {
        if (x == 0) return error.Bad;
        return x;
    }
    inline fn inner(ok: bool, x: usize) error{Bad}!usize {
        const value = if (ok) (try leaf(x)) + 2 else 0;
        return value + 3;
    }
    fn run(ok: bool, x: usize) usize {
        return inner(ok, x) catch 19;
    }
    pub fn start() usize {
        return run(true, 7) + run(true, 0) + run(false, 0);
    }
}.start, 34 };

pub const case_2224 = .{ struct {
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

pub const case_2225 = .{ struct {
    fn get(comptime T: type, noalias p: *T) T {
        p.* += 1;
        return p.*;
    }
    pub fn start() u8 {
        var x: u8 = 17;
        const n = get(u8, &x);
        return n + x;
    }
}.start, 36 };

pub const case_2226 = .{ struct {
    fn first(comptime o: struct { text: ?[]const u8 = null }, fallback: u8) u8 {
        if (o.text) |text| return text[0];
        return fallback;
    }
    pub fn start() u8 {
        return first(.{}, 2) + first(.{ .text = "A" }, 0) + first(.{ .text = "A" }, 0);
    }
}.start, 132 };

pub const case_2227 = .{ struct {
    const Form = union(enum) {
        num: u64,
        str: [:0]const u8,
        ptr: *const [16]u8,
        fn text(v: Form) ![:0]const u8 {
            switch (v) {
                .str => |s| return s,
                else => return error.Bad,
            }
        }
    };
    const Reader = struct { data: []const u8 };
    fn make(r: *Reader) !Form {
        return .{ .str = r.data[0..2 :0] };
    }
    fn read() ![:0]const u8 {
        var r = Reader{ .data = "aZ\x00" };
        const v = try make(&r);
        return try v.text();
    }
    pub fn start() u8 {
        const s = read() catch return 202;
        return s[1];
    }
}.start, 90 };

pub const case_2228 = .{ struct {
    const A = enum(u8) { first = 7, last = 35 };
    const B = enum(u8) { first = 7, last = 35 };
    const Alias = A;
    pub fn start() u8 {
        var item: Alias = @fromBackingInt(35);
        item = undefined;
        item = @fromBackingInt(7);
        return @backingInt(item);
    }
}.start, 7 };

pub const case_2229 = .{ struct {
    const E = enum(u8) { skip, blue = 4, red = 13 };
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
}.start, 138 };

pub const case_2230 = .{ struct {
    pub fn main() u16 {
        const a = [_:2]u8{1};
        return @bitCast(a);
    }
}.main, 513 };

pub const case_2231 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 191, b, c = 32, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 126 };

pub const case_2232 = .{ struct {
    const Row = struct { words: [2]u16 };
    fn leak() []const u16 {
        const row = Row{ .words = .{ 1, 2 } };
        return row.words[0..];
    }
    pub fn start() usize {
        return leak().len;
    }
}.start, 2 };

pub const case_2233 = .{ struct {
    var n: u8 = 0;
    fn next() u8 {
        n += 1;
        return n;
    }
    fn pack(a: u16, _: void, b: u8) u16 {
        return a * 10 + b;
    }
    pub fn start() u16 {
        const T = @Tuple(&.{ u8, void, u8 });
        var args: T = .{ next(), {}, next() };
        const saved = args;
        args[0] = next();
        const a = @call(.always_inline, pack, saved);
        const b = @call(.never_inline, pack, args);
        const c = @call(.no_suspend, pack, .{ next(), {}, next() });
        if (a != 12 or b != 32 or c != 45) return 0;
        return n;
    }
}.start, 5 };

pub const case_2234 = .{ struct {
    const Options = struct { context: *anyopaque, source: []const u8 };
    const Color = enum { red, green };
    var saved: []const u8 = undefined;
    fn publish(data: []const u8) void {
        saved = data;
    }
    fn read(T: type, options: Options) error{Empty}!T {
        publish(options.source);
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

pub const case_2235 = .{ struct {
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
}.valuedError, 21 };

pub const case_2236 = .{ struct {
    fn read(p: *const volatile u32) u32 {
        return p.*;
    }
    pub fn answer() u8 {
        var n: u32 = 5;
        const p: *volatile u32 = &n;
        const c: *const volatile u32 = p;
        const q = @volatileCast(c);
        if (@TypeOf(q) != *const u32 or @TypeOf(c) == *const u32) return 1;
        if (!@typeInfo(@TypeOf(c)).pointer.attrs.@"volatile") return 2;
        const before = read(c);
        p.* += 7;
        return @intCast(before + q.*);
    }
}.answer, 17 };

pub const case_2237 = .{ struct {
    fn narrow(x: error{ A, B, Z }!u32) error{ Z, B }!u32 {
        return @errorCast(x);
    }
    fn observe(x: anytype) u32 {
        if (x) |payload| return payload else |err| return if (err == error.B) 41 else 42;
    }
    pub fn start() u32 {
        return observe(narrow(0xfedcba98));
    }
}.start, 4275878552 };

pub const case_2238 = .{ struct {
    const U = union(enum) { x: u32 };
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

pub const case_2239 = .{ struct {
    const Result = struct { items: []u8, count: u8 };
    const Writer = struct {
        scratch: [2]u8 = undefined,
        items: []u8,
        count: u8,
        fn take(w: *Writer) Result {
            return .{ .items = w.items, .count = w.count };
        }
    };
    fn write(out: *Result) void {
        var w: Writer = .{ .items = out.items[1..], .count = 0 };
        defer out.count += 1;
        defer out.* = w.take();
        w.count = 40;
    }
    pub fn start() u8 {
        var bytes = [_]u8{ 9, 1 };
        var out: Result = .{ .items = &bytes, .count = 0 };
        write(&out);
        return out.count + out.items[0];
    }
}.start, 42 };

pub const case_2240 = .{ struct {
    const n: usize = size: {
        const x = 2;
        break :size x;
    };
    fn pair(x: u8) [n]u8 {
        return .{ x, x };
    }
    inline fn first(x: u8) u8 {
        return pair(x)[0];
    }
    pub fn start() u8 {
        return first(40) + first(2);
    }
}.start, 42 };

pub const case_2241 = .{ struct {
    fn add(x: u32) align(32) callconv(.c) u32 {
        return x + 3;
    }
    fn sub(x: u32) callconv(.c) u32 {
        return x - 3;
    }
    fn same(comptime T: type, a: T, b: T) bool {
        return a == b;
    }
    fn equal(a: anytype, b: anytype) bool {
        return same(@TypeOf(a, b), a, b);
    }
    pub fn probe() u32 {
        if (@typeInfo(@TypeOf(&add)).pointer.attrs.@"align".? != 32) return 1;
        if (@typeInfo(@TypeOf(&sub)).pointer.attrs.@"align" != null) return 2;
        if (@TypeOf(&sub) == *const fn (u32) u32) return 3;
        const bytes: *align(32) const u8 = @ptrCast(&add);
        const f: *const fn (u32) callconv(.c) u32 = @ptrCast(bytes);
        const g: *const fn (u32) callconv(.c) u32 = @ptrFromInt(@intFromPtr(f));
        const h: *const fn (u32) callconv(.c) u32 = &sub;
        if (!equal(f, g) or equal(g, h)) return 4;
        return g(39);
    }
}.probe, 42 };

pub const case_2242 = .{ struct {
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
            classify(?[*:1]const u8, null);
    }
}.start, 42 };

pub const case_2243 = .{ struct {
    const marker: usize = 0x28;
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
}.start, 429 };

pub const case_2244 = .{ struct {
    pub fn main() usize {
        const a = [_]u32{1};
        const words: []const u32 = &a;
        const bytes: []align(4) const u8 = @ptrCast(words);
        const view = @constCast(bytes);
        if (@TypeOf(view) != []align(4) u8) return 99;
        return view.len;
    }
}.main, 4 };

pub const case_2245 = .{ struct {
    const Item = struct { n: u32 };
    const Other = struct { n: u32 };
    const count = 3;
    var slots: [count]?Item = @as([count]?Item, @splat(null));
    fn get(i: usize) ?*const Item {
        if (slots[i]) |*p| return p;
        return null;
    }
    pub fn start() u8 {
        if (get(1) != null) return 1;
        slots[1] = .{ .n = 17 };
        const p = get(1).?;
        slots[1] = .{ .n = 42 };
        if (p.n != 42 or get(0) != null or get(2) != null) return 2;
        slots[1] = null;
        if (get(1) != null) return 3;
        return 42;
    }
}.start, 42 };

pub const case_2246 = .{ struct {
    const a = &[_]u8{42};
    pub fn start() u8 {
        const x: []const u8 = a;
        return x[0];
    }
}.start, 42 };

pub const case_2247 = .{ struct {
    fn flags(a: bool, b: bool) @Vector(4, bool) {
        return .{ a, b, b, a };
    }
    fn all(v: @Vector(4, bool)) bool {
        return @reduce(.And, v);
    }
    pub fn start() u8 {
        const v = flags(false, true);
        return if (all(flags(true, true)) and !all(v) and !v[0] and v[2]) 42 else 0;
    }
}.start, 42 };

pub const case_2248 = .{ struct {
    const Id = struct {
        val: []const u8,
        pub fn value(id: Id) []const u8 {
            return id.val;
        }
    };
    fn Box(comptime T: type) type {
        return struct { id: T };
    }
    fn Payload(comptime T: type, comptime box: Box(T)) type {
        const options = .{ .a = @as(u8, 7), .bc = @as(u8, 13) };
        const item = @field(options, box.id.value());
        return if (item == 13) u32 else u8;
    }
    fn Select(comptime T: type) type {
        const boxes = [_]Box(T){ .{ .id = .{ .val = "a" } }, .{ .id = .{ .val = "bc" } } };
        var count: usize = 0;
        for (boxes) |_| count += 1;
        var types: [count]type = undefined;
        var n: usize = 0;
        for (boxes) |box| {
            const V = Payload(Id, box);
            types[n] = V;
            if (V == u32) return [n + 3]u8;
            n += 1;
        }
        return [n]u8;
    }
    pub fn start() u8 {
        return @sizeOf(Select(Id));
    }
}.start, 4 };

pub const case_2249 = .{ struct {
    fn plus(n: u8) u8 {
        return n + 1;
    }
    fn twice(n: u8) u8 {
        return n * 2;
    }
    const Item = struct { n: u8, cb: *const fn (u8) u8 };
    const List = struct {
        const Extra = union(enum) { none, cb: *const fn (u8) u8 };
        extra: Extra,
        data: []const Item,
        inline fn init(extra: Extra, data: []const Item) List {
            if (data.len == 0) unreachable;
            for (data) |v| {
                if (v.n == 0) unreachable;
            }
            return .{ .extra = extra, .data = data };
        }
    };
    const Rule = union(enum) { list: List, none };
    const Row = struct { rule: Rule };
    const Set = struct {
        rows: []const Row,
        fn init(rows: []const Row) Set {
            return .{ .rows = rows };
        }
    };
    const common = struct {
        pub const target: Row = .{ .rule = .{ .list = .init(.{ .cb = twice }, &.{
            .{ .n = 20, .cb = plus }, .{ .n = 9, .cb = twice },
        }) } };
    };
    const a: Set = .init(&.{.{ .rule = .{ .list = blk: {
        const target = common.target.rule.list;
        break :blk .init(target.extra, target.data[0 .. target.data.len - 1]);
    } } }});
    pub fn start() u8 {
        return a.rows[0].rule.list.extra.cb(a.rows[0].rule.list.data[0].cb(a.rows[0].rule.list.data[0].n));
    }
}.start, 42 };

pub const case_2250 = .{ struct {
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
}.start, 27 };

pub const case_2251 = .{ struct {
    const Row = struct { []const u8, u8 };
    fn read(rows: anytype) u8 {
        return rows[0].@"1" + rows[1].@"0"[1];
    }
    pub fn start() u8 {
        const rows = [_]Row{ .{ "x", 7 }, .{ "ab", 3 } };
        return read(rows);
    }
}.start, 105 };

pub const case_2252 = .{ struct {
    const platform = @import("builtin");
    const direction = platform.target.stackGrowth();
    pub fn start() u8 {
        if (direction == .up) return 1;
        if (switch (comptime platform.target.stackGrowth()) {
            .up => true,
            .down => false,
        }) return 3;
        return switch (direction) {
            .up => 2,
            .down => 42,
        };
    }
}.start, 42 };

pub const case_2253 = .{ struct {
    pub fn start() u8 {
        const U = union(enum) {
            T: type,
            N: void,
            fn Key(comptime q: @This()) type {
                return struct {
                    fn get() type {
                        return q.T;
                    }
                };
            }
        };
        const A = U.Key(U{ .T = u32 });
        const B = U.Key(U{ .T = u64 });
        if (A == B or A != U.Key(.{ .T = u32 })) return 1;
        if (B.get() != u64 or A.get() != u32) return 2;
        return 42;
    }
}.start, 42 };

pub const case_2254 = .{ struct {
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
        return check(3);
    }
}.run, 74 };

pub const case_2255 = .{ struct {
    const Entry = struct { n: usize };
    const enabled = true;
    items: if (enabled) ?[]Entry else ?noreturn,
    view: ?[]const Entry,
    pub fn start() usize {
        if (state.view == null) return 1;
        if (state.items == null) return 17;
        return 42;
    }
    var state: @This() = .{ .view = &.{}, .items = &.{} };
}.start, 42 };

pub const case_2256 = .{ struct {
    fn f(x: i33) i64 {
        return x *% 2;
    }
    pub fn start() i64 {
        return f(-4294967296);
    }
}.start, 0 };

pub const case_2257 = .{ struct {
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
        return x * 3;
    }
}.start, 9 };

pub const case_2258 = .{ struct {
    var log: u32 = 0;
    fn trace(n: u32) error{ Bad, Worse }!void {
        if (n == 1) return error.Bad;
        if (n == 2) return error.Worse;
        log = log * 10 + 7;
    }
    fn run(n: u32, v: u32) u32 {
        log = 0;
        blk: {
            if (v != 15) {
                trace(n) catch |err| {
                    log += if (err == error.Bad) 3 else 4;
                    break :blk;
                };
            }
            log = log * 10 + 5;
        }
        return log * 10 + 6;
    }
    pub fn start() u8 {
        if (run(0, 16) != 756 or run(1, 16) != 36 or run(2, 16) != 46) return 1;
        return if (run(1, 15) == 56) 42 else 2;
    }
}.start, 42 };

pub const case_2259 = .{ struct {
    const Node = struct {
        const Index = enum(u32) {
            root = 0,
            other = 315,
            _,
            fn number(v: @This()) u32 {
                return @backingInt(v);
            }
        };
        const Data = union { pair: struct { Index, Index }, token: u32 };
    };
    pub fn start() u32 {
        var buf: [1]Node.Data = undefined;
        buf[0] = .{ .pair = .{ .root, .other } };
        return buf[0].pair[1].number();
    }
}.start, 315 };

pub const case_2260 = .{ struct {
    const Item = struct { n: u8 };
    fn get(n: u8) anyerror!?Item {
        if (n == 1) return null;
        if (n == 2) return error.Bad;
        return Item{ .n = n };
    }
    fn read(n: u8) !u8 {
        const x: Item = (try get(n)) orelse return error.Absent;
        return x.n;
    }
    fn check(result: anytype) u8 {
        if (result) |n| return n else |e| return if (e == error.Bad) 2 else 1;
    }
    pub fn start() u8 {
        if (?(anyerror!i32) != ?(anyerror!i32)) return 99;
        if (?(anyerror!i32) == anyerror!?i32) return 98;
        return check(read(0)) * 100 + check(read(1)) * 10 + check(read(2));
    }
}.start, 12 };

pub const case_2261 = .{ struct {
    const List = struct { first: ?*const Node = null };
    var head = Node{ .value = 42 };
    pub fn start() u8 {
        const empty = List{};
        if (empty.first != null) return 1;
        const list = List{ .first = &head };
        if (list.first.?.next != null) return 2;
        return list.first.?.value;
    }
    const Node = struct { next: ?*Node = null, pad: u64 = 9, value: u8 };
}.start, 42 };

pub const case_2262 = .{ struct {
    fn mut(buf: []u8, n: usize) ?[]u8 {
        var used: usize = 0;
        const r: ?[]u8 = blk: {
            if (n > 2) {
                used += 1;
                if (n > 4) {
                    used += 2;
                    break :blk buf[1..n];
                }
            } else if (n == 1) break :blk null;
            used += 4;
            break :blk buf;
        };
        if (r) |x| x[0] = @intCast(used);
        return r;
    }
    pub fn start() u8 {
        var h: usize = 0;
        var buf: [6]u8 = @splat(9);
        for (0..7) |n| {
            const r = mut(&buf, n);
            h = h *% 5 +% (if (r) |x| x.len * 10 + x[0] else 3);
        }
        return @intCast(h % 251);
    }
}.start, 173 };

pub const case_2263 = .{ struct {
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
        dest.n = sl.file[0];
    }
}.start, 3 };

pub const case_2264 = .{ struct {
    const T = struct { d: union(enum) { ip: u32, any: u32 }, v: bool };
    fn res(n: u32) error{M}!?T {
        if (n == 0) return null;
        if (n == 99) return error.M;
        return .{ .d = .{ .ip = n }, .v = false };
    }
    fn go(a: ?u32, b: ?u32) error{M}!?T {
        const te = a orelse {
            const at = b orelse return null;
            if (at == 6) return null;
            return .{ .d = .{ .any = at }, .v = true };
        };
        const pt = try res(te) orelse return null;
        return pt;
    }
    pub fn start() u8 {
        var n: u32 = 6;
        _ = &n;
        if ((go(null, n) catch return 1) != null) return 2;
        const x = (go(null, n + 1) catch return 1).?;
        const y = (go(n + 29, n + 1) catch return 1).?;
        return @intCast(x.d.any + y.d.ip);
    }
}.start, 42 };

pub const case_2265 = .{ struct {
    fn run(p: *anyopaque) u8 {
        const q: *void = @ptrCast(p);
        q.* = {};
        return 42;
    }
    fn send(comptime T: type) u8 {
        var v: T = {};
        return run(@ptrCast(&v));
    }
    pub fn start() u8 {
        return send(void);
    }
}.start, 42 };

pub const case_2266 = .{ struct {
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
        return size(Words(u64, 129));
    }
}.start, 24 };

pub const case_2267 = .{ struct {
    fn choose(flag: bool, p: [*c]const u8) u8 {
        const absent = null;
        if (@TypeOf(p, absent) != [*c]const u8 or @TypeOf(absent, p) != [*c]const u8) return 1;
        const a = if (flag) p else absent;
        const b = if (flag) absent else p;
        if (@TypeOf(a) != [*c]const u8 or @TypeOf(b) != [*c]const u8) return 2;
        if (a == null) return b[0];
        if (b != null) return 3;
        return a[0] + 2;
    }
    pub fn start() u8 {
        var x: u8 = 10;
        return choose(true, &x) + 3 * choose(false, &x);
    }
}.start, 42 };

pub const case_2268 = .{ struct {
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
        const n = fold(i8, "\x00\xff", true) catch |e| {
            if (e == error.Bad) return 1;
            return 2;
        };
        return @bitCast(n);
    }
}.start, 1 };

pub const case_2269 = .{ struct {
    const Packet = extern struct {
        code: [2:0]u8 = Codes.b,
        pad: [1:4]u8 = @splat(6),
        kind: Kind,
        const Kind = enum(u8) { red, blue, green };
        const Codes = struct {
            const a = [_:0]u8{ 3, 7 };
            const b = [_:0]u8{ 5, 9 };
        };
        fn make(k: Kind) Packet {
            return .{ .kind = k, .code = switch (k) {
                .blue => Codes.a,
                else => Codes.b,
            } };
        }
    };
    pub fn start() usize {
        const x = Packet.make(.blue);
        const y = Packet.make(.green);
        return x.code[0] + y.code[1] + x.code[2] + x.pad[0] + y.pad[1];
    }
}.start, 22 };

pub const case_2270 = .{ struct {
    const Unit = struct {
        cache: ?Cache,
        version: u16,
        const Cache = struct { line: u32, col: u8 };
    };
    fn offset(bytes: []u8) usize {
        const p: *Unit = @ptrCast(@alignCast(bytes));
        return @intFromPtr(&p.version) - @intFromPtr(p);
    }
    pub fn start() usize {
        var buf: [64]u8 align(8) = undefined;
        return offset(&buf);
    }
}.start, 12 };

pub const case_2271 = .{ struct {
    const Item = struct { n: u8 };
    fn List(comptime T: type) type {
        return struct {
            rows: [][*]T,
            fn read(self: *@This()) u8 {
                return count(self.rows);
            }
        };
    }
    fn count(rows: anytype) u8 {
        const Child = @typeInfo(@TypeOf(rows)).pointer.child;
        if (@typeInfo(Child).pointer.size != .many) return 3;
        if (@typeInfo(Child).pointer.attrs.@"const") return 5;
        return @sizeOf(Child) + 34;
    }
    pub fn start() u8 {
        var l: List(Item) = .{ .rows = &.{} };
        return l.read();
    }
}.start, 42 };

pub const case_2272 = .{ struct {
    const E = enum(i16) { first = 501, @"two words" = -9 };
    pub fn start() u8 {
        const a = @tagName(.@"a b");
        const b = @tagName(E.@"two words");
        if (@TypeOf(a) != *const [3:0]u8) return 1;
        if (@TypeOf(b) != *const [9:0]u8) return 2;
        return a[1] + b[3] + a[3] + b[9];
    }
}.start, 64 };

pub const case_2273 = .{ struct {
    fn Cursor(comptime T: type) type {
        return struct {
            items: [*]T,
            fn next(self: *@This()) ?*T {
                const item = &self.items[0];
                self.items += 1;
                return item;
            }
        };
    }
    pub fn start() u32 {
        var items = [_]u32{ 13, 29 };
        var it: Cursor(u32) = .{ .items = &items };
        const a = it.next().?;
        const b = it.next().?;
        return a.* + b.*;
    }
}.start, 42 };

pub const case_2274 = .{ struct {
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
    fn step(i: usize, stop: usize) error{ Closed, Full }!void {
        if (i == stop) return error.Full;
        if (i == 1) return error.Closed;
    }
    fn pick(n: usize, stop: usize) usize {
        const r: Input.Out = .{ .pair = for (0..n) |i| {
            step(i, stop) catch |err| switch (err) {
                error.Closed => return 77,
                else => |e| break .{ e, i },
            };
        } else .{ null, n } };
        if (r.pair.@"0" == null) return r.pair.@"1";
        if (r.pair.@"0".? != error.Full) return 0;
        return r.pair.@"1" + 100;
    }
    pub fn start() u8 {
        if (pick(3, 1) != 101 or pick(1, 5) != 1) return 1;
        if (pick(3, 2) != 77 or pick(0, 0) != 0) return 2;
        return 42;
    }
}.start, 42 };

pub const case_2275 = .{ struct {
    const T = struct { n: i96 };
    fn now(n: u8) T {
        return .{ .n = n };
    }
    pub fn start() u8 {
        var t: ?T = now(1);
        var i: u8 = 40;
        while (i < 43) : (i += 1) {
            t = now(i);
        }
        return @intCast(t.?.n);
    }
}.start, 42 };

pub const case_2276 = .{ struct {
    const Owner = struct {
        pub const Item = struct {
            code: u8,
            handle: union { word: u64, number: u32 },
        };
        pub fn set(item: *Item, code: u8) void {
            item.code = code;
        }
    };
    pub fn start() u8 {
        var item: Owner.Item = undefined;
        Owner.set(&item, 42);
        return item.code;
    }
}.start, 42 };

pub const case_2277 = .{ struct {
    const Options = struct { limit: comptime_int };
    fn Box(comptime opts: Options) type {
        return struct {
            pub const limit = opts.limit;
            fn read() comptime_int {
                return limit;
            }
        };
    }
    const A = Box(.{ .limit = 0x1_00000000_00000000_00000000_00000007 });
    const B = Box(.{ .limit = 0x2_00000000_00000000_00000000_00000007 });
    pub fn start() u8 {
        if (A.read() != 0x1_00000000_00000000_00000000_00000007) return 1;
        if (B.read() != 0x2_00000000_00000000_00000000_00000007) return 2;
        return 42;
    }
}.start, 42 };

pub const case_2278 = .{ struct {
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
        return value.small;
    }
}.start, 42 };

pub const case_2279 = .{ struct {
    const R = struct { a: [2][3]u16, b: [2][3]u16 };
    pub fn main() u16 {
        var r = R{ .a = @splat(@splat(7)), .b = @splat(@splat(1)) };
        const before = r.a[0];
        r.a = r.b;
        return before[0] + r.a[0][0];
    }
}.main, 8 };

pub const case_2280 = .{ struct {
    pub fn answer() u32 {
        return scan("ax{{b}}c");
    }
    fn scan(comptime bytes: []const u8) u32 {
        comptime var i = 0;
        var trace: u32 = 0;
        inline while (true) {
            const start = i;
            inline while (i < bytes.len) : (i += 1) {
                switch (bytes[i]) {
                    '{', '}' => break,
                    'x' => continue,
                    else => {},
                }
                trace += 1;
            }
            comptime var end = i;
            comptime var escaped = false;
            if (i + 1 < bytes.len and bytes[i + 1] == bytes[i]) {
                end += 1;
                i += 2;
                escaped = true;
            }
            trace = trace * 100 + (end - start) * 10 + i;
            if (escaped) continue;
            break;
        }
        return trace;
    }
}.answer, 1352818 };

pub const case_2281 = .{ struct {
    const D = union(enum) {
        node: u32,
        par: struct { i: u16, f: u32 },
        tok: u32,
        lab: struct { t: u32, b: u32 },
        fn name(d: D, k: *const u32) u32 {
            return switch (d) {
                .node => |n| n + k.*,
                .par => |p| p.f,
                .tok => |t| t,
                .lab => |l| l.t,
            };
        }
    };
    const L = struct {
        items: []D,
        fn add(l: *L, buf: []D, d: D) error{Oom}!void {
            if (l.items.len == buf.len) return error.Oom;
            l.items = buf[0 .. l.items.len + 1];
            l.items[l.items.len - 1] = d;
        }
    };
    fn push(l: *L, buf: []D, k: *const u32, want: u32, d: D, lab: bool) error{Oom}!void {
        if ((d == .lab) != lab) return;
        if (d.name(k) != want) return;
        try l.add(buf, d);
    }
    pub fn start() u8 {
        var buf: [4]D = undefined;
        var l: L = .{ .items = buf[0..0] };
        const k: u32 = 5;
        push(&l, &buf, &k, 9, .{ .node = 4 }, false) catch return 1;
        push(&l, &buf, &k, 9, .{ .tok = 9 }, false) catch return 1;
        push(&l, &buf, &k, 8, .{ .tok = 9 }, false) catch return 1;
        push(&l, &buf, &k, 7, .{ .lab = .{ .t = 7, .b = 8 } }, true) catch return 1;
        if (l.items.len != 3 or l.items[0].node != 4 or l.items[1].tok != 9) return 2;
        return @intCast(l.items[2].lab.b + 34);
    }
}.start, 42 };

pub const case_2282 = .{ struct {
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
                return &self.items[0];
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

pub const case_2283 = .{ struct {
    const E = enum(i32) {
        a = -3,
        b = 7,
        pub fn noop() void {}
    };
    const Other = enum(i32) { a = -3, b = 7 };
    const R = struct { field: ?E = null };
    fn read(v: anytype) u8 {
        const T = @typeInfo(@TypeOf(v)).@"struct".field_types[0];
        if (T == void) return 1;
        if (T == R or R == T) return 4;
        if (T != ?E or T == ?Other) return 3;
        return if (@typeInfo(T).optional.child == E) 42 else 2;
    }
    pub fn start() u8 {
        return read(R{});
    }
}.start, 42 };

pub const case_2284 = .{ struct {
    const Meta = struct { T: type, n: u8 };
    fn Map(comptime V: type) type {
        return struct {
            const Context = struct { keys: [][]const u8, vals: []V };
            fn put(keys: [][]const u8, vals: []V, item: anytype) void {
                keys[0] = "ab";
                vals[0] = item;
                update(Context{ .keys = keys, .vals = vals });
            }
            fn update(ctx: anytype) void {
                if (ctx.vals[0].n != 40) @compileError("bad row");
                var n = ctx.keys[0].len;
                if (n > 1) {
                    while (n > 1) {
                        n -= 1;
                        for (0..n) |_| ctx.keys[1] = ctx.keys[0];
                    }
                }
            }
            inline fn run(comptime item: anytype) u8 {
                comptime {
                    var keys: [2][]const u8 = undefined;
                    var vals: [2]V = undefined;
                    put(&keys, &vals, item);
                    return @intCast(vals[0].n + keys[1].len);
                }
            }
        };
    }
    pub fn start() u8 {
        return Map(Meta).run(Meta{ .T = u16, .n = 40 });
    }
}.start, 42 };

pub const case_2285 = .{ struct {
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
    const P = Page(.{ .lines = 4, .columns = 6 });
}.start, 36 };

pub const case_2286 = .{ struct {
    fn read(bad: bool) ![]const u8 {
        if (bad) return error.Bad;
        return "abc";
    }
    inline fn pick(first: bool, bad: bool) !usize {
        const bytes = if (first) "a" else try read(bad);
        return bytes.len;
    }
    fn call(first: bool, bad: bool) usize {
        return pick(first, bad) catch 7;
    }
    pub fn start() usize {
        return call(true, true) * 100 + call(false, false) * 10 + call(false, true);
    }
}.start, 137 };

pub const case_2287 = .{ struct {
    const A = struct { T: type, n: u8 };
    fn bump(n: u8) u8 {
        return n + 1;
    }
    fn run(comptime a: A, x: u8) u8 {
        var y = x;
        inline for (0..3) |_| y += comptime bump(a.n);
        return y;
    }
    pub fn start() u8 {
        var y: u8 = 33;
        inline for (0..2) |i| y = run(.{ .n = i, .T = u8 }, y);
        return y;
    }
}.start, 42 };

pub const case_2288 = .{ struct {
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
            rank(@Vector(2, i1), .{ -1, 0 }, .{ -1, -1 });
    }
}.start, 13 };

pub const case_2289 = .{ struct {
    const Mode = enum { a, b, c };
    const R = union(enum) { a: u8, b: u8, c: u8 };
    fn make(m: Mode, x: u8) !R {
        return switch (m) {
            .a => .{ .a = x },
            .b, .c => blk: {
                const y = x + 1;
                break :blk switch (m) {
                    .b => .{ .b = y },
                    .c => .{ .c = y + 1 },
                    else => unreachable,
                };
            },
        };
    }
    pub fn start() u8 {
        const b = make(.b, 19) catch return 0;
        const c = make(.c, 20) catch return 0;
        return b.b + c.c;
    }
}.start, 42 };

pub const case_2290 = .{ struct {
    fn a() u8 {
        return 7;
    }
    fn b() u8 {
        return 13;
    }
    pub fn answer() u8 {
        const items = [_]*const @TypeOf(a){ &a, &b };
        var sum: u8 = 0;
        for (items) |f| sum += f();
        return sum;
    }
}.answer, 20 };

pub const case_2291 = .{ struct {
    pub fn start() usize {
        const T = struct { key: []void };
        const slice: []const T = &[_]T{};
        return slice.len + @sizeOf(T);
    }
}.start, 16 };

pub const case_2292 = .{ struct {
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
        const ptr = &read(struct { key: Value }).ptr[1];
        return ptr.n;
    }
}.start, 42 };

pub const case_2293 = .{ struct {
    fn id(xs: []u8) ?[*]u8 {
        return xs.ptr;
    }
    pub fn start() u8 {
        var a = [_]u8{ 1, 2 };
        return forward(id, &a).?[0];
    }
    fn forward(cb: *const fn ([]u8) ?[*]u8, xs: []u8) ?[*]u8 {
        if (cb(xs)) |p| return p + 1;
        return null;
    }
}.start, 2 };

pub const case_2294 = .{ struct {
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
        &.{ .num = 4 } };
}.start, 14 };

pub const case_2295 = .{ struct {
    const A = struct { n: u8 };
    const B = struct { n: u8 };
    fn left() [1]A {
        return .{.{ .n = 42 }};
    }
    fn pick(flag: bool) u8 {
        const a = if (flag) left() else right();
        return a[0].n;
    }
    pub fn start() u8 {
        return pick(true);
    }
    fn right() [1]A {
        return .{.{ .n = 3 }};
    }
}.start, 42 };

pub const case_2296 = .{ struct {
    const Handle = struct { ctx: *anyopaque };
    fn Box(comptime T: type) type {
        return Storage(T, u8);
    }
    fn Storage(comptime T: type, comptime N: type) type {
        return struct {
            pub const Element = T;
            pub const Number = N;
            bytes: [2]u8,
            inline fn put(self: *@This(), h: Handle, key: []const u8) void {
                const saved: *usize = @ptrCast(@alignCast(h.ctx));
                self.bytes[1] = key[0];
                saved.* = self.bytes[1];
            }
        };
    }
    const Byte = Box(Value);
    const Value = union(enum) { item: Byte, empty };
    fn run(h: Handle) void {
        var v = Value{ .item = .{ .bytes = .{ 1, 2 } } };
        v.item.put(h, "*");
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

pub const case_2297 = .{ struct {
    fn take(a: []const *u8) void {
        if (a.len != 0) a[1].* = 42;
    }
    fn read(a: []const *const u8) u8 {
        return a[1].*;
    }
    pub fn start() u32 {
        var x: u8 = 1;
        var y: u8 = 2;
        take(&.{});
        const a = [_]*u8{ &x, &y };
        take(&a);
        return x + read(&a);
    }
}.start, 43 };

pub const case_2298 = .{ struct {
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
        return run(0);
    }
}.start, 2313 };

pub const case_2299 = .{ struct {
    inline fn stop() noreturn {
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

pub const case_2300 = .{ struct {
    fn read(x: ?u8) bool {
        const found = found: {
            var i: u8 = 0;
            while (i < 2) : (i += 1) {
                const any = if (x) |v| blk: {
                    switch (v) {
                        1 => break :blk true,
                        2 => break :found true,
                        else => unreachable,
                    }
                } else false;
                if (any) return false;
            }
            break :found false;
        };
        return found;
    }
    pub fn start() u8 {
        return if (!read(null) and !read(1) and read(2)) 42 else 0;
    }
}.start, 42 };

pub const case_2301 = .{ struct {
    const Kind = enum(u8) {
        a,
        b,
        fn number(k: Kind) u8 {
            return 41 + @backingInt(k);
        }
    };
    const Info = struct { kind: ?Kind = null };
    pub fn start() u8 {
        var info: Info = .{};
        info.kind = .b;
        return info.kind.?.number();
    }
}.start, 42 };

pub const case_2302 = .{ struct {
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
}.optionalOk, 401 };

pub const case_2303 = .{ struct {
    pub fn main() u8 {
        var x: u8 = 4;
        var y: u8 = 9;
        const a = [_]*u8{ &x, &y };
        const b = [_]*const u8{ &y, &x };
        if (@TypeOf(a, b) != [2]*const u8 or @TypeOf(b, a) != [2]*const u8) return 1;
        if (@TypeOf(a[0], b[0]) != *const u8 or @sizeOf(@TypeOf(a)) != 16) return 2;
        var c: @TypeOf(b, a) = a;
        c[0] = c[1];
        a[1].* += 3;
        return a[0].* + c[0].* + b[0].*;
    }
}.main, 28 };

pub const case_2304 = .{ struct {
    var events: u8 = 0;
    fn close(fd: u8) void {
        events = 4 * events + fd;
    }
    inline fn work(early: bool, left: bool) u8 {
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

pub const case_2305 = .{ struct {
    fn read(comptime T: type) i32 {
        var v: T = undefined;
        inline for (@typeInfo(T).@"struct".field_types) |F| {
            const data: F = &[_:99]i32{ 1, 2 };
            v.data = data;
        }
        return v.data[v.data.len];
    }
    pub fn start() i32 {
        const R = struct { data: [:99]const i32 };
        return read(R);
    }
}.start, 99 };

pub const case_2306 = .{ struct {
    pub fn main() u8 {
        const x = .{ .foo = [2]u16{ @intCast(10), @intCast(20) } };
        if (x.foo.len != 2 or x.foo[0] != 10) return 1;
        return @intCast(x.foo[1]);
    }
}.main, 20 };

pub const case_2307 = .{ struct {
    const Rec = struct { a: u32, b: u8 = 4 };
    const presets = struct {
        const wide: Rec = .{ .a = 30 };
        const narrow: Rec = .{ .a = 7, .b = 1 };
    };
    const Holder = struct {
        r: Rec = if (@sizeOf(usize) == 8) presets.wide else presets.narrow,
        n: u32,
    };
    var g: Holder = .{ .n = 8 };
    pub fn start() u8 {
        const h: Holder = .{ .n = 0 };
        if (h.r.a != 30 or h.r.b != 4) return 1;
        return @intCast(g.r.a + g.r.b + g.n);
    }
}.start, 42 };

pub const case_2308 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            var pair: [2]u8 = .{ 3, 19 };
            fn put(x: u8) void {
                pair = [2]u8{ x, 7 };
            }
        };
        const old = S.pair;
        S.put(11);
        return old[1] + S.pair[0];
    }
}.start, 30 };

pub const case_2309 = .{ struct {
    fn write(p: []align(4) u8) void {
        if (p.len != 0) p[0] += 10;
    }
    fn writePtr(p: [*]align(4) u8) void {
        p[0] += 20;
    }
    fn weak(p: []u8, i: usize) void {
        write(@alignCast(p[i * 4 ..]));
    }
    pub fn main() u8 {
        var a = [_]u32{ 7, 13 };
        const bytes: []align(4) u8 = @ptrCast(&a);
        weak(bytes, 1);
        return bytes[4];
    }
}.main, 23 };

pub const case_2310 = .{ struct {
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
        return p.get(q.set(x));
    }
}.start, 8 };

pub const case_2311 = .{ struct {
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
            return x.n;
        }
    };
}.start, 40 };

pub const case_2312 = .{ struct {
    const Link = struct { n: usize };
    const Holder = struct { ptr: *Link };
    const Group = struct {
        const Item = struct {
            link: *Link,
            fn write(bytes: []u8, h: Holder) u32 {
                const p: *Item = @ptrCast(@alignCast(bytes));
                p.* = .{ .link = h.ptr };
                return @intCast(p.link.n);
            }
        };
    };
    var link: Link = .{ .n = 63 };
    var buf: [1]usize = .{0};
    pub fn start() u32 {
        return Group.Item.write(@ptrCast(&buf), .{ .ptr = &link });
    }
}.start, 63 };

pub const case_2313 = .{ struct {
    const E = error{ Empty, Invalid };
    fn count(n: u8, ok: bool) E!u8 {
        if (n == 0) {
            if (!ok) return error.Invalid;
            return 0;
        }
        return 1 + try count(n - 1, ok);
    }
    fn check() u8 {
        const n = count(20, true) catch unreachable;
        return count(18, false) catch |err| switch (err) {
            error.Invalid => n + 22,
            error.Empty => 0,
        };
    }
    pub fn start() u8 {
        return comptime check();
    }
}.start, 42 };

pub const case_2314 = .{ struct {
    pub fn start() u8 {
        return bits();
    }
    fn bits() u8 {
        const A = struct {
            pub const Chunk = @Vector(size, u8);
            const size = 8;
        };
        const B = struct {
            pub const Chunk = Word;
            const Word = u16;
        };
        return @bitSizeOf(A.Chunk) + @bitSizeOf(B.Chunk);
    }
}.start, 80 };

pub const case_2315 = .{ struct {
    const text = "xCZ";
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
}.probe, 136 };

pub const case_2316 = .{ struct {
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
        pub const Row = Item;
    };
    const Item = struct {
        pub const size: usize = 27;
    };
}.start, 27 };

pub const case_2317 = .{ struct {
    const State = struct { max: u32 };
    inline fn size() usize {
        comptime {
            var state: State = undefined;
            state.max = 1;
            state.max = 4;
            state.max = if (state.max == 3) 5 else 8;
            return @sizeOf([state.max + 1]u32);
        }
    }
    pub fn start() usize {
        return size();
    }
}.start, 36 };

pub const case_2318 = .{ struct {
    const Val = union(enum) { zero, num: u32 };
    const Export = union(enum) { other, global: struct { val: Val, mutable: bool } };
    fn run(items: []const Export) u8 {
        var result: Val = .zero;
        for (items) |et| {
            result = et.global.val;
        }
        return switch (result) {
            .zero => 2,
            .num => |n| @intCast(n),
        };
    }
    pub fn start() u8 {
        const items = [_]Export{
            .{ .global = .{ .val = .{ .num = 3 }, .mutable = false } },
            .{ .global = .{ .val = .{ .num = 42 }, .mutable = false } },
        };
        if (run(items[0..0]) != 2) return 1;
        return run(&items);
    }
}.start, 42 };

pub const case_2319 = .{ struct {
    fn diff(comptime T: type, a: T, b: T) u8 {
        return a.* - b.*;
    }
    inline fn forward(a: anytype, b: anytype) u8 {
        return diff(@TypeOf(a, b), a, b);
    }
    pub fn start() u8 {
        return comptime forward(&49, &7);
    }
}.start, 42 };

pub const case_2320 = .{ struct {
    fn shift() u8 {
        return 63;
    }
    noinline fn rank(comptime T: type, comptime a: T, comptime b: T) u8 {
        if (a < b) return 1;
        return if (a == b) 2 else 3;
    }
    pub fn start() u8 {
        return rank(i65, -1 << 64, 0) * 10 + rank(u65, 0, 0) +
            rank(u65, 1 << shift(), 1 << 64) + rank(u65, 18446744073709551616, 1 << 64);
    }
}.start, 15 };

pub const case_2321 = .{ struct {
    const builtin = @import("builtin");
    fn check(bytes: []const u8) u8 {
        const expected = "0.17.1";
        if (bytes.len != expected.len) return 0;
        for (bytes, 0..) |byte, i| if (byte != expected[i]) return 1;
        return 42;
    }
    pub fn start() u8 {
        return check(builtin.zig_version_string);
    }
}.start, 42 };

pub const case_2322 = .{ struct {
    fn sum(items: []const u8) u8 {
        var i: usize = 0;
        var total: u8 = 0;
        while (i + 2 <= items.len) : (i += 2) {
            comptime var j = 0;
            inline while (j < 2) : (j += 1) {
                total += items[i + j];
            }
        }
        return total;
    }
    pub fn answer() u8 {
        return sum(&.{ 1, 3, 5, 9, 21 });
    }
}.answer, 18 };

pub const case_2323 = .{ struct {
    fn V(comptime T: type) type {
        return @Struct(.auto, null, &.{"x"}, &.{@Vector(4, T)}, &.{.{}});
    }
    const Family = struct {
        const T = V(u8);
        fn read(v: T) u8 {
            return v.x[2];
        }
        fn make(n: u8) u8 {
            return read(T{ .x = @splat(n) });
        }
    };
    pub fn start() u8 {
        return Family.make(42);
    }
}.start, 42 };

pub const case_2324 = .{ struct {
    var saved: usize = 0;
    fn publish(pair: struct { []const u8, []const u8 }) u8 {
        const second = pair[1];
        saved = @intFromPtr(second.ptr);
        return second[0];
    }
    pub fn start() u8 {
        var unrelated = [_]u8{10};
        saved = @intFromPtr(&unrelated);
        var bytes = [_]u8{17};
        return publish(.{ "abc", &bytes });
    }
}.start, 17 };

pub const case_2325 = .{ struct {
    const Item = struct { n: u32 };
    fn write(bytes: []u8, offset: usize) u32 {
        const item: *Item = @ptrCast(@alignCast(&bytes[offset]));
        item.n = 42;
        const view: *const Item = @ptrCast(@alignCast(&bytes[offset]));
        return view.n;
    }
    pub fn start() u32 {
        var bytes: [8]u8 align(4) = undefined;
        return write(&bytes, 4);
    }
}.start, 42 };

pub const case_2326 = .{ struct {
    const Row = struct {
        bytes: [3]u8,
        fn make(opt: ?[3]u8) Row {
            return Row{ .bytes = opt orelse @splat(5) };
        }
    };
    pub fn start() u8 {
        const a = Row.make(null);
        const b = Row.make(.{ 1, 2, 39 });
        if (a.bytes[0] != 5 or a.bytes[1] != 5 or a.bytes[2] != 5) return 0;
        return b.bytes[0] + b.bytes[1] + b.bytes[2];
    }
}.start, 42 };

pub const case_2327 = .{ struct {
    fn Palette(comptime T: type) type {
        return struct {
            value: u8,
            pub fn init(v: T) @This() {
                return .{ .value = @backingInt(v) };
            }
            pub fn read(self: @This()) T {
                return if (self.value == 2) .green else .red;
            }
        };
    }
    const Color = enum {
        red,
        blue,
        green,
        pub const palette = Palette(Color).init(.green);
    };
    fn selected(comptime E: type) E {
        return E.palette.read();
    }
    pub fn start() u8 {
        return @backingInt(selected(Color)) + @as(u8, @backingInt(Color.palette.read()));
    }
}.start, 4 };

pub const case_2328 = .{ struct {
    fn Bytes(comptime S: type) type {
        return @Pointer(.slice, @typeInfo(S).pointer.attrs, u8, null);
    }
    fn bytes(x: anytype) Bytes(@TypeOf(x)) {
        return @ptrCast(x);
    }
    pub fn start() u8 {
        const a = [_]u16{0x2a01};
        const x: []const u16 = &a;
        return bytes(x)[1];
    }
}.start, 42 };

pub const case_2329 = .{ struct {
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
        return find(3);
    }
}.start, 2 };

pub const case_2330 = .{ struct {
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
        return bytes[0];
    }
}.start, 7 };

pub const case_2331 = .{ struct {
    const Edit = struct { changes: ?[]const union(enum) { a: u8, b: u16 } = null, x: u8 };
    pub fn run() u8 {
        const e: Edit = .{ .x = 42 };
        return if (e.changes == null) e.x else 1;
    }
}.run, 42 };

pub const case_2332 = .{ struct {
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
        var v = Value{ .item = .{ .n = 22 } };
        v.item.add(20);
        return v.item.read();
    }
}.start, 42 };

pub const case_2333 = .{ struct {
    var trace: u8 = 0;
    fn mark(n: u8) void {
        trace = trace * 10 + n;
    }
    pub fn start() u8 {
        defer mark(3);
        done: {
            defer mark(2);
            defer mark(1);
            break :done;
        }
        return trace;
    }
}.start, 12 };

pub const case_2334 = .{ struct {
    const Child = struct {
        n: u32,
        const empty: Child = .{ .n = 42 };
    };
    const Holder = struct { value: *const Child };
    pub fn start() u32 {
        const h: Holder = .{ .value = &.empty };
        return h.value.n;
    }
}.start, 42 };

pub const case_2335 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            n: T,
            pub fn get(self: *const @This()) T {
                return self.n;
            }
        };
    }
    const Keys = struct {
        const Index = enum(u32) { a = 42 };
    };
    const Item = Box(Keys.Index);
    const Holder = struct { value: *const Item, data: [4]?u64 };
    fn read(h: *const Holder) u32 {
        return @backingInt(h.value.get());
    }
    pub fn start() u32 {
        const item: Item = .{ .n = .a };
        var h: Holder = undefined;
        h.value = &item;
        return read(&h);
    }
}.start, 42 };

pub const case_2336 = .{ struct {
    fn write(n: *u8, fail: bool) error{WriteFailed}!void {
        n.* += 1;
        defer n.* += 2;
        if (fail) return error.WriteFailed;
    }
    fn caught(n: *u8, fail: bool) u8 {
        defer n.* += 4;
        write(n, fail) catch {
            n.* += 8;
            return 0;
        };
        return n.*;
    }
    fn captured(n: *u8, fail: bool) u8 {
        defer n.* += 16;
        if (write(n, fail)) |_| {
            n.* += 5;
            return 1;
        } else |_| {
            n.* += 9;
            return 0;
        }
    }
    pub fn main() u8 {
        var n: u8 = 0;
        if (caught(&n, false) != 3 or n != 7) return 1;
        if (caught(&n, true) != 0 or n != 22) return 2;
        if (captured(&n, false) != 1 or n != 46) return 3;
        if (captured(&n, true) != 0 or n != 74) return 4;
        return n;
    }
}.main, 74 };

pub const case_2337 = .{ struct {
    const Empty = struct { foo: void };
    fn make(count: *u8, fail: bool) error{Bad}!Empty {
        count.* += 1;
        if (fail) return error.Bad;
        return .{ .foo = {} };
    }
    fn run(count: *u8, fail: bool) !void {
        var value: Empty = undefined;
        (&value).* = try make(count, fail);
        count.* += 40;
    }
    pub fn start() u8 {
        var count: u8 = 0;
        run(&count, false) catch return 1;
        run(&count, true) catch return count;
        return 2;
    }
}.start, 42 };

pub const case_2338 = .{ struct {
    const Flags = packed struct(u16) { low: u9, absolute: bool, high: u6 };
    fn bits(flags: Flags) u16 {
        return @bitCast(flags);
    }
    fn encode(mode: u8) u16 {
        return bits(.{ .low = 0x155, .absolute = switch (mode) {
            0, 3 => false,
            else => true,
        }, .high = 0x29 });
    }
    pub fn start() u16 {
        if (encode(0) != 0xa555 or encode(3) != 0xa555) return 0;
        return encode(1);
    }
}.start, 42837 };

pub const case_2339 = .{ struct {
    fn tail(xs: []u16, n: *u8) error{Short}![]u16 {
        n.* += 1;
        if (xs.len < 2) return error.Short;
        return xs[1..];
    }
    fn forward(xs: []u16, n: *u8) error{ Short, Other }![]u16 {
        return tail(xs, n);
    }
    inline fn view(xs: []u16, n: *u8) ![]u16 {
        const part = try forward(xs, n);
        return part;
    }
    fn probe(xs: []u16) usize {
        var n: u8 = 0;
        const part = view(xs, &n) catch return n;
        part[0] = 500;
        return xs[1] + part.len * 100 + n;
    }
    pub fn main() usize {
        var xs = [_]u16{ 1, 2, 3 };
        return probe(&xs) + probe(xs[2..]);
    }
}.main, 702 };

pub const case_2340 = .{ struct {
    fn inspect(comptime f: anytype) u8 {
        switch (@typeInfo(@typeInfo(@TypeOf(f)).@"fn".return_type.?)) {
            .error_union => |info| return if (info.payload == void) 42 else 1,
            else => return 2,
        }
    }
    pub fn start() u8 {
        const Runner = struct {
            const Runner = @This();
            count: usize,
            fn reader(run: *Runner, thread_idx: usize) !void {
                if (thread_idx >= run.count) return error.Invalid;
            }
        };
        return inspect(Runner.reader);
    }
}.start, 42 };

pub const case_2341 = .{ struct {
    fn make(comptime T: type, tag: u128) T {
        return @fromBackingInt(tag);
    }
    fn same(a: anytype, b: anytype) bool {
        return compare(@TypeOf(a, b), a, b);
    }
    fn compare(comptime T: type, a: T, b: T) bool {
        if (@typeInfo(T) != .@"enum") return false;
        return pairEqual(.{ a, b });
    }
    fn pairEqual(pair: anytype) bool {
        return pair[0] == pair[1];
    }
    pub fn start() u8 {
        const E = enum(u128) { a, b, _ };
        var x = make(E, 0x80000000000000000000000000000001);
        if (same(x, E.b)) return 1;
        const y = x;
        if (!same(x, y)) return 2;
        x = @fromBackingInt(0x80000000000000000000000000000000);
        return if (same(x, y)) 3 else 42;
    }
}.start, 42 };

pub const case_2342 = .{ struct {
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
        f(args[0], args[1]);
    }
    pub fn start() usize {
        var a = [_]usize{ 7, 11 };
        run(add, .{ 24, &a[1] });
        return 2 * a[0] + a[1];
    }
}.start, 49 };

pub const case_2343 = .{ struct {
    fn check(b: anytype) u8 {
        const T = @TypeOf(b);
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
        const b: Box = undefined;
        return check(b);
    }
}.start, 42 };

pub const case_2344 = .{ struct {
    const E = error{ Lost, Busy };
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

pub const case_2345 = .{ struct {
    noinline fn check(v: anytype) u8 {
        switch (@typeInfo(@TypeOf(v))) {
            .vector => |info| {
                const a: [info.len]info.child = v;
                if (a.len != 3 or a[0] != -15 or a[2] != 402) return 1;
                return @intCast(a[1]);
            },
            else => unreachable,
        }
    }
    pub fn main() u8 {
        return check(@Vector(3, i16){ -15, 42, 402 });
    }
}.main, 42 };

pub const case_2346 = .{ struct {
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
        const n = fold(i8, "\x01\x02\x08", true) catch |e| {
            if (e == error.Bad) return 1;
            return 2;
        };
        return @bitCast(n);
    }
}.start, 128 };

pub const case_2347 = .{ struct {
    fn Cell(comptime T: type) type {
        return struct {
            delta: u64,
            fn add(self: *@This(), item: T) void {
                item.* += self.delta;
            }
        };
    }
    pub fn start() u64 {
        var cell: Cell(*u64) = .{ .delta = 17 };
        var n: u64 = 25;
        cell.add(&n);
        return n;
    }
}.start, 42 };

pub const case_2348 = .{ struct {
    const Inner = struct {
        bytes: []const u8,
        fn view(self: *Inner) error{Empty}![]const u8 {
            if (self.bytes.len == 0) return error.Empty;
            return "outside";
        }
    };
    const Outer = struct { inner: Inner };
    fn read() ![]const u8 {
        var a = [_]u8{ 1, 2 };
        var o: Outer = .{ .inner = .{ .bytes = &a } };
        return o.inner.view();
    }
    pub fn start() u8 {
        const v = read() catch return 1;
        return v[1];
    }
}.start, 117 };

pub const case_2349 = .{ struct {
    const E = error{ Bad, Worse };
    fn read(comptime T: type, ok: bool) E!T {
        if (!ok) return error.Worse;
        return 1.25;
    }
    fn check(arg: anytype) u8 {
        if (arg) |value| {
            return if (value == 1.25) 40 else 0;
        } else |err| {
            return if (err == error.Worse) 2 else 0;
        }
    }
    pub fn run() u8 {
        return check(read(f80, true)) + check(read(f128, false));
    }
}.run, 42 };

pub const case_2350 = .{ struct {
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
    fn work() error{ Z, A }!void {}
}.start, 42 };

pub const case_2351 = .{ struct {
    const E = enum(u33) { _ };
    fn check(x: u33) u8 {
        const v: E = @fromBackingInt(x);
        return if (@backingInt(v) == x) 42 else 1;
    }
    pub fn start() u8 {
        return check(8589934591);
    }
}.start, 42 };

pub const case_2352 = .{ struct {
    fn left(n: u8) anyerror!void {
        if (n == 0) return error.Zebra;
        try right(n - 1);
    }
    fn right(n: u8) !void {
        if (n == 0) return error.Alpha;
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

pub const case_2353 = .{ struct {
    const Fill = struct {
        fn row(comptime T: type) T {
            return @splat(@sizeOf(T));
        }
    };
    fn Box(comptime Row: type) type {
        return struct {
            const Self = @This();
            data: Row,
            pub const defaults: Self = Self{ .data = Fill.row(Row) };
        };
    }
    const A = Box([2]u8);
    const B = Box([3]u8);
    pub fn start() u8 {
        const a = A.defaults;
        const b = B.defaults;
        return a.data[1] * 10 + b.data[2];
    }
}.start, 23 };

pub const case_2354 = .{ struct {
    const List = struct {
        bytes: [*]u8,
        len: usize,
        const empty: List = .{ .bytes = undefined, .len = 0 };
    };
    const State = struct { list: List, n: usize };
    fn init(n: usize) State {
        return .{ .list = .empty, .n = n };
    }
    pub fn start() u8 {
        const state = init(42);
        if (state.list.len != 0 or state.n != 42) return 1;
        return 42;
    }
}.start, 42 };

pub const case_2355 = .{ struct {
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
        const p = get(*const ?*const []const u8, false) catch return 1;
        if (@intFromPtr(p) != @intFromPtr(&saved)) return 2;
        if (p.* != null) return 5;
        _ = get(*const ?*const []const u8, true) catch |err| {
            if (err == error.Missing) return 42;
            return 3;
        };
        return 4;
    }
}.start, 42 };

pub const case_2356 = .{ struct {
    var exits: u8 = 0;
    fn tick() u8 {
        exits += 1;
        return 0;
    }
    fn fold(bytes: []const u8) u8 {
        var a: u8 = 1;
        var b: u8 = 2;
        for (bytes) |v| {
            defer _ = tick();
            if (v == 'a') {
                a += b;
                b += 1;
            } else {
                b += a;
                a += 2;
            }
            if (v == 'b') {
                a += 1;
            } else {
                b += 3;
                continue;
            }
            a += b;
        }
        return a + b + exits * 10;
    }
    pub fn start() u8 {
        return fold("aba");
    }
}.start, 67 };

pub const case_2357 = .{ struct {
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
        return check(10);
    }
}.start, 42 };

pub const case_2358 = .{ struct {
    const R = extern struct { a: u64, fns: [2]*const fn (r: *R, x: u64) callconv(.c) u64, n: u32 };
    const n_off: u12 = @offsetOf(R, "n");
    pub fn start() u8 {
        return n_off + 18;
    }
}.start, 42 };

pub const case_2359 = .{ struct {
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
                    p.* += 3;
                    sum += p.*;
                },
                .b => unreachable,
            }
            sum += 1;
        }
        return sum + u.a;
    }
}.start, 38 };

pub const case_2360 = .{ struct {
    const Small = Table(2);
    fn Table(comptime bits: u4) type {
        return struct { data: [1 << bits]u8 = undefined };
    }
    pub fn start() u8 {
        var t: Small = .{};
        t.data[3] = 34;
        return @intCast(t.data[3] + t.data.len);
    }
}.start, 38 };

pub const case_2361 = .{ struct {
    const V = struct { v: @Vector(4, u16) };
    fn get(arg: V) u16 {
        return arg.v[2];
    }
    fn read(a: @Vector(4, u8)) u16 {
        return get(.{ .v = @intCast(a) });
    }
    pub fn start() u16 {
        return read(.{ 1, 3, 42, 7 });
    }
}.start, 42 };

pub const case_2362 = .{ struct {
    fn get(n: u8) error{ Stop, Fail }!u8 {
        if (n == 1) return error.Stop;
        if (n == 2) return error.Fail;
        return n;
    }
    fn run(n: u8, p: *u8) !void {
        const status = outer: {
            const x = inner: {
                const a = get(n) catch |err| switch (err) {
                    error.Stop => |e| return e,
                    else => |e| {
                        p.* += 2;
                        break :outer e;
                    },
                };
                p.* += 1;
                break :inner a;
            };
            p.* += x;
        };
        p.* += 3;
        try status;
    }
    pub fn start() u8 {
        var n: u8 = 0;
        run(2, &n) catch |e| {
            if (e != error.Fail) return 0;
        };
        run(33, &n) catch return 0;
        return n;
    }
}.start, 42 };

pub const case_2363 = .{ struct {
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
        var buf = [_]u8{42};
        scan(&buf, &saved) catch {};
    }
}.start, 1 };

pub const case_2364 = .{ struct {
    fn read(p: *align(1) (anyerror!u32)) !u32 {
        comptime {
            if (@TypeOf(&(try p.*)) != *align(1) u32) unreachable;
        }
        const q = &(try p.*);
        q.* += 1;
        return try p.*;
    }
    pub fn start() u8 {
        var x: anyerror!u32 = 17;
        var y: anyerror!u32 = error.Bad;
        const failure = read(&y) catch |err| blk: {
            break :blk if (err == error.Bad) @as(u32, 6) else @as(u32, 7);
        };
        return @intCast((read(&x) catch 1) + (x catch 2) + failure);
    }
}.start, 42 };

pub const case_2365 = .{ struct {
    fn View(comptime T: type) type {
        return struct {
            const Self = @This();
            const Pair = struct { head: []const T, tail: []const T };
            bytes: []const T,
            pos: usize,
            fn init(bytes: []const T) Self {
                return .{ .bytes = bytes, .pos = 0 };
            }
            fn take(self: *Self) ?Pair {
                if (self.pos == self.bytes.len) return null;
                self.pos += 1;
                return .{ .head = self.bytes[0..self.pos], .tail = self.bytes[self.pos..] };
            }
        };
    }
    fn read(bytes: []const u8) u8 {
        var v: View(u8) = .init(bytes);
        _ = v.take() orelse return 3;
        var pair = v.take() orelse return 7;
        pair = v.take() orelse return 11;
        return pair.tail[0] - pair.head[2];
    }
    pub fn start() u8 {
        return read("") + read("a") + read("ab") + read("abcz");
    }
}.start, 44 };

pub const case_2366 = .{ struct {
    const S = struct { x: u0 };
    fn tick(n: *u8) u0 {
        n.* += 1;
        return 0;
    }
    pub fn start() u8 {
        const a: ?S = .{ .x = 0 };
        comptime {
            if (a.?.x != 0) unreachable;
        }
        comptime {
            var c: ?S = .{ .x = 0 };
            _ = &c;
            if (c.?.x != 0) unreachable;
        }
        var n: u8 = 41;
        var b: ?S = .{ .x = tick(&n) };
        if ((b orelse return 1).x != 0) unreachable;
        b = null;
        if (b != null) unreachable;
        return n;
    }
}.start, 42 };

pub const case_2367 = .{ struct {
    pub fn start() u8 {
        const n = comptime b: {
            if (true) break :b 17;
            if (true) @compileError("reached");
            break :b 29;
        };
        return n;
    }
}.start, 17 };

pub const case_2368 = .{ struct {
    var numbers: []u16 = &.{};
    var text: [:0]const u8 = "hi";
    pub fn start() u16 {
        if (numbers.len != 0 or text[2] != 0) return 0;
        var a = [_]u16{ 256, 42 };
        numbers = &a;
        text = "";
        if (text.len != 0 or numbers.len != 2) return 0;
        return numbers[1];
    }
}.start, 42 };

pub const case_2369 = .{ struct {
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
        var p: ?*const Make(u8) = &a;
        var q: ?*const Make(u8) = &b;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 1 };

pub const case_2370 = .{ struct {
    const Row = struct { n: u8 };
    fn width(comptime T: type) usize {
        return @sizeOf(T);
    }
    fn fill(comptime T: type) [width(T)]Row {
        return .{ .{ .n = 13 }, .{ .n = 29 } };
    }
    fn Box(comptime T: type) type {
        return struct { items: [width(T)]Row = fill(T) };
    }
    pub fn start() u8 {
        const b = Box(u16){};
        return b.items[0].n + b.items[1].n;
    }
}.start, 42 };

pub const case_2371 = .{ struct {
    fn Box(comptime V: type) type {
        return struct {
            const Data = struct { keys: [*]const []const u8, values: [*]const V, len: u32 };
            fn read(rows: []const []const u8, vals: []const u8) u8 {
                const t = Data{ .keys = rows.ptr, .values = vals.ptr, .len = 3 };
                if (@intFromPtr(t.keys + 1) - @intFromPtr(t.keys) != 16) return 2;
                const key = t.keys[1];
                if (key.len != 3) return 1;
                return key[2] + t.values[1];
            }
        };
    }
    pub fn start() u8 {
        const rows = [_][]const u8{ "A", "abZ", "qq" };
        const vals = [_]u8{ 3, 11, 22 };
        return Box(u8).read(&rows, &vals);
    }
}.start, 101 };

pub const case_2372 = .{ struct {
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
        return read(void, []const u8, []const u8) * 10 + read(void, []const u8, []u8);
    }
}.start, 12 };

pub const case_2373 = .{ struct {
    const File = struct { data: []const u8, num: union(enum) { single, many: u32 } };
    const C = struct { f: ?struct { file: File, index: u32 } };
    pub fn start() u32 {
        var c = C{ .f = .{ .file = .{ .data = "x", .num = .single }, .index = 42 } };
        _ = &c;
        return c.f.?.index;
    }
}.start, 42 };

pub const case_2374 = .{ struct {
    fn read(comptime T: type, n: T) u8 {
        return if (n == null) 42 else 0;
    }
    const R = struct { n: ?i130 };
    fn run(p: *const R) u8 {
        const r = p.*;
        return read(@TypeOf(r.n, r.n), r.n);
    }
    pub fn start() u8 {
        var r: R = undefined;
        const bytes: *[@sizeOf(R)]u8 = @ptrCast(&r);
        @memset(bytes, 0);
        return run(&r);
    }
}.start, 42 };

pub const case_2375 = .{ struct {
    fn sum(comptime A: type, array: *const A) usize {
        var total: usize = array.len;
        for (array) |elem| total += elem;
        return total + array[array.len];
    }
    fn pass(val: anytype) usize {
        return sum(@TypeOf(val), &val);
    }
    pub fn start() usize {
        return pass([3:9]u8{ 2, 5, 8 });
    }
}.start, 27 };

pub const case_2376 = .{ struct {
    fn table(rows: []?[*:0]const u8) error{Full}![]?[*:0]const u8 {
        _ = rows;
        return error.Full;
    }
    pub fn start() u8 {
        var rows = [_]?[*:0]const u8{ "*", null };
        const view = table(&rows) catch return 37;
        if (view.len != 2 or view[1] != null) return 2;
        return view[0].?[0];
    }
}.start, 37 };

pub const case_2377 = .{
    struct {
        const T = enum { a, b, c };
        fn put(x: u32) !void {
            if (x == 99) return error.Full;
        }
        fn go(flag: bool, ts: []const T) !u32 {
            const n: u32 = @intCast(ts.len);
            var total: u32 = 0;
            marshal: {
                var i: u32 = 0;
                if (flag) {
                    while (i < n) : (i += 1) {
                        const t = ts[i];
                        if (t == .c) return error.Bad;
                        try put(i);
                        switch (t) {
                            .a => try put(1),
                            .b => try put(2),
                            .c => unreachable,
                        }
                        total += 1;
                    }
                    break :marshal;
                }
                var k: usize = if (n > 2) 2 else 1;
                while (i < n) : (i += 1) {
                    if (ts[i] == .c) try put(99);
                    total += @intCast(10 * k);
                    k += 1;
                }
            }
            return total;
        }
        pub fn start() u8 {
            const ts = [_]T{ .a, .b };
            const x = go(true, &ts) catch return 1; // 2
            const y = go(false, &ts) catch return 2; // 10+20 = 30
            if (go(true, &.{.c})) |_| return 3 else |e| if (e != error.Bad) return 4;
            if (go(false, &.{.c})) |_| return 3 else |e| if (e != error.Full) return 4;
            return @intCast(x + y + 10);
        }
    }.start,
    42,
};

pub const case_2378 = .{ struct {
    var x: i32 = 9;
    pub fn start() i32 {
        return x;
    }
}.start, 9 };

pub const case_2379 = .{ struct {
    fn input(x: i32) i32 {
        return x;
    }
    fn number(x: i32) f64 {
        return @floatFromInt(input(x));
    }
    fn narrow(x: i32) f32 {
        return @floatCast(number(x) + 0.875);
    }
    fn calc(x: i32) u8 {
        return @intFromFloat(narrow(x));
    }
    pub fn main() u8 {
        return calc(73);
    }
}.main, 73 };

pub const case_2380 = .{ struct {
    pub fn start() u8 {
        var a = undefined == 23;
        var b = 17 < undefined;
        a = true;
        b = false;
        return if (a and !b) 42 else 0;
    }
}.start, 42 };

pub const case_2381 = .{ struct {
    fn pick(n: u32) u32 {
        return 10 + switch (n) {
            0 => return 1,
            2 => @as(u32, 3),
            4 => |v| v,
            else => |v| return v,
        };
    }
    pub fn start() u32 {
        return pick(0) * 1000000 + pick(2) * 10000 + pick(4) * 100 + pick(5);
    }
}.start, 1131405 };

pub const case_2382 = .{ struct {
    const data = [_]u8{ 91, 13, 37, 82, 99 };
    const Reader = struct {
        buffer: []u8,
        end: usize,
        fn fixed(input: []const u8) Reader {
            return .{ .buffer = @constCast(input), .end = input.len };
        }
    };
    var reader: Reader = .fixed(data[1..4]);
    pub fn start() usize {
        const bytes = reader.buffer;
        if (bytes.len != reader.end) return 0;
        if (bytes.len == 0) return @intFromBool(@intFromPtr(bytes.ptr) == 0xaaaa_aaaa_aaaa_aaaa);
        if (@intFromPtr(bytes.ptr) != @intFromPtr(&data[1])) return 2;
        return bytes.len * 100 + bytes[0] + bytes[bytes.len - 1];
    }
}.start, 395 };

pub const case_2383 = .{ struct {
    fn Box(T: type) type {
        return extern struct { v: T };
    }
    const R = extern struct { n: u32, one: *const Box(u32), two: ?*Box(u8) = null, tail: u32 };
    const O = struct { r: R, count: u32, name: []const u8 };
    fn get(p: *anyopaque) ?*O {
        return @ptrCast(@alignCast(p));
    }
    pub fn start() u8 {
        if (@offsetOf(R, "tail") != 24 or @sizeOf(R) != 32) return 3;
        var o: O = undefined;
        o.count = 42;
        return @intCast(get(&o).?.count);
    }
}.start, 42 };

pub const case_2384 = .{ struct {
    const Options = struct { first: ?usize, context: ?*const u8 };
    fn read(o: Options) usize {
        return o.first orelse 11;
    }
    fn select(o: Options, fallback: usize) usize {
        return read(.{
            .first = a: {
                if (o.first) |a| break :a a;
                if (o.context != null) break :a null;
                break :a fallback;
            },
            .context = o.context,
        });
    }
    pub fn start() u8 {
        const b: u8 = 9;
        if (select(.{ .first = 0, .context = &b }, 17) != 0) return 1;
        if (select(.{ .first = null, .context = &b }, 17) != 11) return 2;
        if (select(.{ .first = null, .context = null }, 17) != 17) return 3;
        if (select(.{ .first = 0x100000001, .context = null }, 17) != 0x100000001) return 4;
        return 42;
    }
}.start, 42 };

pub const case_2385 = .{ struct {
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
        h.saved = b;
        b[0] = h.n;
        b[1] = 5;
    }
}.start, 42 };

pub const case_2386 = .{ struct {
    const U = extern union { x: u32 };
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

pub const case_2387 = .{ struct {
    fn read(comptime T: type, p: *align(@alignOf(u32)) const T) T {
        return p.*;
    }
    pub fn start() u8 {
        var b: u8 align(8) = 42;
        return read(u8, &b);
    }
}.start, 42 };

pub const case_2388 = .{ struct {
    fn Row(comptime n: comptime_int, comptime T: type) type {
        return struct { data: [n]T };
    }
    fn Table(comptime T: type) type {
        const Entry = Row(3, T);
        return struct {
            fn read(row: Entry) T {
                return row.data[2];
            }
        };
    }
    pub fn start() u8 {
        const x = Table(f32).read(.{ .data = .{ 1, 2, 21.5 } });
        return @intFromFloat(x * 2 - 1);
    }
}.start, 42 };

pub const case_2389 = .{ struct {
    fn Row(comptime n: usize) type {
        return struct { cells: [n]u8 };
    }
    const Table = struct {
        const Entry = struct { row: Row(3) = undefined };
        fn read(n: u8) error{Empty}!Entry {
            if (n == 0) return error.Empty;
            return .{ .row = .{ .cells = .{ 7, 9, n } } };
        }
    };
    pub fn start() u8 {
        const entry = Table.read(35) catch return 1;
        _ = Table.read(0) catch return entry.row.cells[0] + entry.row.cells[2];
        return 2;
    }
}.start, 42 };

pub const case_2390 = .{ struct {
    const Selected = A;
    const A = struct { x: u8 };
    const B = struct { x: u8 };
    fn Box(comptime T: type) type {
        return struct { value: T };
    }
    fn Other(comptime T: type) type {
        return struct { value: T };
    }
    fn Width(comptime T: type) type {
        const bits = @typeInfo(T).int.bits;
        return struct { x: @Int(.unsigned, bits) };
    }
    fn isBox(comptime T: type) bool {
        return T == Box(u8);
    }
    pub fn start() u8 {
        const X = Box(A);
        const Alias = X;
        if (Alias != Box(A) or X == Other(A)) return 1;
        if (Box(u64) == Box(c_ulong)) return 2;
        if (Width(i8) != Width(u8) or Width(i8) == Width(i16)) return 3;
        if (!isBox(Box(u8)) or isBox(Other(u8))) return 4;
        return if (Box(Selected) == X) 42 else 17;
    }
}.start, 42 };

pub const case_2391 = .{ struct {
    inline fn calc(x: u8) u8 {
        var n: u8 = undefined;
        if (x > 1) {
            if (x == 2) return 7;
            n = 10;
        } else {
            n = 22;
        }
        return n + x;
    }
    fn go(x: u8) u8 {
        return calc(x);
    }
    pub fn start() u8 {
        return go(2) + go(3) + go(0);
    }
}.start, 42 };

pub const case_2392 = .{ struct {
    fn choose(flag: bool, out: *u8) u8 {
        const v: ?u8 = if (flag) null else blk: {
            out.* = 4;
            const n = out.* + 2;
            out.* = 34;
            break :blk n;
        };
        return v orelse 1;
    }
    pub fn start() u8 {
        var n: u8 = 1;
        const x = choose(true, &n) + n;
        const y = choose(false, &n);
        return x + y + n;
    }
}.start, 42 };

pub const case_2393 = .{ struct {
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
    var slot: ?Callback = null;
}.start, 41 };

pub const case_2394 = .{ struct {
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
    const Key = enum(u8) { a = 1, b = 3 };
    const Row = struct { code: u32, flag: u8 };
    const rows = build(Key, Row, null, 2, .{
        .a = .{ .code = 40, .flag = 7 },
        .b = .{ .code = 13, .flag = 2 },
    });
    pub fn start() u32 {
        return rows[1].code + rows[3].flag;
    }
}.start, 42 };

pub const case_2395 = .{ struct {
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
    const Alias = Other;
}.start, 42 };

pub const case_2396 = .{ struct {
    fn Gen(comptime T: type) type {
        return @Struct(.auto, null, &.{"x"}, &.{T}, &.{.{}});
    }
    const R = Gen(u8);
    fn Width(comptime T: type) type {
        return switch (T) {
            R => u8,
            else => u16,
        };
    }
    fn run(a: anytype) Width(@TypeOf(a)) {
        return a.x;
    }
    pub fn start() u8 {
        return run(R{ .x = 42 });
    }
}.start, 42 };

pub const case_2397 = .{ struct {
    fn make() u8 {
        comptime var x: u8 = 0;
        comptime for (0..7) |i| {
            x += @intCast(i);
        };
        return x;
    }
    pub fn run() u8 {
        return comptime make();
    }
}.run, 21 };

pub const case_2398 = .{ struct {
    const Box = struct {
        const Flags = packed struct(u8) {
            low: bool,
            rest: u7 = 0,
            fn bits(f: Flags) u8 {
                return @bitCast(f);
            }
            comptime {
                if (Flags{ .low = true } != @as(Flags, @bitCast(expected))) @compileError("wrong bits");
            }
        };
        fn read() u8 {
            const f = Flags{ .low = false, .rest = 21 };
            return f.bits();
        }
    };
    pub fn start() u8 {
        return Box.read();
    }
    const expected: u8 = 1;
}.start, 42 };

pub const case_2399 = .{ struct {
    const Cpu = struct {
        const Model = struct { n: u8 };
    };
    const Other = struct { n: u8 };
    fn items() []const *const Cpu.Model {
        return &.{};
    }
    fn forward() []const *const Cpu.Model {
        return items();
    }
    pub fn answer() usize {
        return forward().len + 42;
    }
}.answer, 42 };
