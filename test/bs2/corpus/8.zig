pub const case_4800 = .{ struct {
    const Limits = struct {
        fn top() u8 {
            return 255;
        }
    };
    const Item = struct { n: u8 };
    const items = [2]Item{ .{ .n = Limits.top() }, .{ .n = Limits.top() / 3 + 128 } };
    fn read(i: usize) u8 {
        return items[i].n;
    }
    pub fn start() u8 {
        return read(0) - read(1);
    }
}.start, 42 };

pub const case_4801 = .{ struct {
    var v = @Vector(2, f32){ 31.0, 7.5 };
    fn swap() void {
        v = @Vector(2, f32){ v[1], v[0] };
    }
    pub fn start() u8 {
        const old = v;
        swap();
        if (v[0] != 7.5 or old[1] != 7.5 or v[1] != old[0]) return 0;
        return @intFromFloat(v[1]);
    }
}.start, 31 };

pub const case_4802 = .{ struct {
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
        return field(u5, &bytes, 7, false);
    }
}.start, 19 };

pub const case_4803 = .{ struct {
    const Value = struct { n: u32 };
    fn Map(comptime V: type) type {
        return struct {
            const Header = struct { values: []V, cap: u32 };
            pub fn size() u8 {
                return @sizeOf(Header);
            }
        };
    }
    pub fn start() u8 {
        return Map(?Value).size();
    }
}.start, 24 };

pub const case_4804 = .{ struct {
    fn pick(comptime x: comptime_int) comptime_int {
        return switch (x) {
            0 => 1,
            0x1_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000 => 7,
            else => |n| n >> 175,
        };
    }
    pub fn start() u8 {
        if (pick(1 << 176) != 7) return 1;
        if (pick(3 << 175) != 3) return 2;
        if (pick(-(1 << 176)) != -2) return 3;
        return 0;
    }
}.start, 0 };

pub const case_4805 = .{ struct {
    const R = struct { n: u8 };
    fn get(v: u8) R {
        return .{ .n = v };
    }
    pub fn answer(v: u8) u8 {
        return get(v).n;
    }
    pub fn main() u8 {
        return answer(37);
    }
}.main, 37 };

pub const case_4806 = .{ struct {
    const C = struct {
        pub const low: i8 = -128;
    };
    pub fn start() u8 {
        const n: i64 = C.low + 1;
        return if (n < -126) 42 else 0;
    }
}.start, 42 };

pub const case_4807 = .{ struct {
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
        _ = other;
        saved = ~@intFromPtr(h.ptr);
    }
}.start, 42 };

pub const case_4808 = .{ struct {
    inline fn cast(comptime R: type, comptime T: type, x: T) R {
        return @floatCast(x);
    }
    fn check(comptime T: type, comptime x: T) u8 {
        const y = comptime cast(@Vector(1, f32), T, x);
        return @intFromFloat(y[0]);
    }
    pub fn start() u8 {
        return check(@Vector(1, f16), .{42.5});
    }
}.start, 42 };

pub const case_4809 = .{ struct {
    const U = union(enum) { leaf: u8, link: *const U, fail };
    const Counter = struct {
        value: u8,
        fn visit(c: *Counter, u: U) error{Failed}!void {
            switch (u) {
                .leaf => |v| c.value += v,
                .link => |child| try c.visit(child.*),
                .fail => return error.Failed,
            }
        }
    };
    pub fn start() u8 {
        var c = Counter{ .value = 2 };
        const a = U{ .leaf = 40 };
        const b: U = .fail;
        c.visit(.{ .link = &a }) catch return 1;
        c.visit(.{ .link = &b }) catch return c.value;
        return 3;
    }
}.start, 42 };

pub const case_4810 = .{ struct {
    fn f(x: u24) u24 {
        return x << 1;
    }
    pub fn start() u32 {
        return f(1);
    }
}.start, 2 };

pub const case_4811 = .{ struct {
    const Word = i31;
    const P = packed union { a: enum(u128) { x, y }, b: u128 };
    pub fn start() usize {
        return @bitSizeOf(P);
    }
}.start, 128 };

pub const case_4812 = .{ struct {
    const State = enum { off, next, last, bad };
    const Task = struct { id: ?*const u8, extra: u8 };
    var slot: u8 = 5;
    fn begin(kind: u8) error{ Busy, Limit }!Task {
        if (kind == 1) return error.Limit;
        return .{ .id = &slot, .extra = kind };
    }
    fn retry(kind: u8) error{ Gone, Busy }!Task {
        if (kind == 1) return error.Gone;
        return .{ .id = null, .extra = kind };
    }
    fn choose(state: State, kind: u8) u8 {
        if (task: switch (state) {
            .off => return 3,
            .next => {
                slot += 1;
                break :task begin(kind);
            },
            .last => retry(kind),
            .bad => retry(1),
        }) |t| {
            return t.extra + if (t.id) |id| id.* else 9;
        } else |e| return switch (e) {
            error.Limit => 4,
            error.Gone => 6,
            error.Busy => 90,
        };
    }
    pub fn start() u8 {
        return choose(.off, 0) + choose(.next, 1) + choose(.next, 2) + choose(.last, 1) + choose(.last, 2) - choose(.bad, 0) + 15;
    }
}.start, 42 };

pub const case_4813 = .{ struct {
    fn read(comptime Outer: type, comptime Q: type, comptime n: Q, comptime R: type, comptime next: R) u8 {
        const U = struct {
            a: u8,
            b: bool,
            const k = n;
        };
        if (Outer == void) return read(U, R, next, R, next);
        return if (Outer == U) 1 else 0;
    }
    const E = enum { x, y };
    const F = enum { x, y };
    const Alias = E;
    pub fn start() u8 {
        if (read(void, E, .x, F, .x) + read(void, E, .x, E, .y) + read(void, comptime_int, 3, u8, 3) + read(void, type, u8, type, u16) != 0) return 9;
        return read(void, E, .x, Alias, .x) + read(void, comptime_int, 3, comptime_int, 3) + read(void, type, u8, type, u8);
    }
}.start, 3 };

pub const case_4814 = .{ struct {
    const Other = union(enum) { raw: []const u8, decoded: []const u8 };
    const Piece = union(enum) {
        raw: []const u8,
        decoded: []const u8,
        pub const fallback: Piece = .{ .decoded = "xyz" };
    };
    const Item = struct { part: Piece = Piece.fallback };
    pub fn start() u8 {
        const it: Item = .{};
        return it.part.decoded[1];
    }
}.start, 121 };

pub const case_4815 = .{ struct {
    inline fn fromBits(comptime T: type, comptime bits: comptime_int) T {
        const U = @Int(.unsigned, @bitSizeOf(T));
        if (@TypeOf(bits) != comptime_int) unreachable;
        return @bitCast(@as(U, bits));
    }
    fn check(x: f32, y: f32) void {
        if (x == x or y != 6) unreachable;
    }
    pub fn start() u8 {
        const a: @Vector(2, f32) = .{ 0, 3 };
        const b: @Vector(2, f32) = .{ fromBits(f32, 0x7fc00001), 2 };
        comptime check(@divFloor(a, b)[0], (a * b)[1]);
        return 42;
    }
}.start, 42 };

pub const case_4816 = .{ struct {
    const KV = struct { key: u32, value: u32 };
    const Other = struct { key: u32, value: u32 };
    fn fetch(n: u8) error{Bad}!?KV {
        if (n == 2) return error.Bad;
        var result: ?KV = null;
        if (n == 1) result = KV{ .key = 19, .value = 23 };
        return result;
    }
    fn check(n: u8) u32 {
        const entry = fetch(n) catch return 7;
        return if (entry) |e| e.key + e.value else 3;
    }
    pub fn start() u32 {
        return check(0) * 1000 + check(1) * 10 + check(2);
    }
}.start, 3427 };

pub const case_4817 = .{ struct {
    fn inner(p: anytype) u8 {
        return p.*.* orelse 3;
    }
    pub fn start() u8 {
        return inner(@as(*const *const ?u8, &&43)) + inner(@as(*const *const ?u8, &&null));
    }
}.start, 46 };

pub const case_4818 = .{ struct {
    fn read(p: [*:0]const u8) u8 {
        return p[0] + p[1];
    }
    pub fn path(p: ?[*:0]const u8) u8 {
        const bytes = p orelse return if (@intFromPtr(p) == 0) 3 else 9;
        return read(bytes);
    }
    fn forward(p: ?[*:0]const u8) u8 {
        return path(p);
    }
    fn fromSlice(p: [:0]u8) u8 {
        return forward(p);
    }
    pub fn start() u8 {
        var buf = [1:0]u8{6};
        return fromSlice(&buf) + forward("!") + forward(null);
    }
}.start, 42 };

pub const case_4819 = .{ struct {
    const U = union(enum) { n: u64, bytes: [9]u8 };
    const V = union(enum) { n: u64, bytes: [9]u8 };
    const Pair = struct { first: U, second: U };
    const x = U{ .n = 73 };
    const y = U{ .bytes = @splat(5) };
    const z = V{ .n = 44 };
    const data = [_]U{ x, y };
    const result = @as(anyerror!Pair, Pair{ .second = x, .first = y });
    noinline fn read(i: usize) u64 {
        switch (data[i]) {
            U.n => |n| return n,
            U.bytes => |a| return a[8],
        }
    }
    pub fn start() u64 {
        var amount: u64 = 0;
        switch (data[1]) {
            U.bytes => |bytes| amount += bytes[8],
            else => unreachable,
        }
        switch ((result catch unreachable).second) {
            U.n => |n| amount += n,
            else => unreachable,
        }
        return amount + read(0) + read(1);
    }
}.start, 156 };

pub const case_4820 = .{ struct {
    fn tail(comptime T: type, x: []const T) ?[]const T {
        return if (x.len > 0) x[1..] else null;
    }
    pub fn start() u16 {
        if (tail(u8, "") != null) return 1;
        if (tail(u8, "x").?.len != 0) return 2;
        return tail(u16, &.{ 9, 513 }).?[0];
    }
}.start, 513 };

pub const case_4821 = .{ struct {
    const Store = struct { n: u32 = 0, host: ?*anyopaque = null, ro: ?*const anyopaque = null };
    const Host = struct { n: u32 };
    var calls: u32 = 0;
    var g: ?*Host = null;
    noinline fn next(h: ?*Host) ?*Host {
        calls += 1;
        return h;
    }
    fn set(st: *Store, h: ?*Host) void {
        st.host = if (next(h)) |hp| @ptrCast(hp) else null;
    }
    fn global(st: *Store) void {
        st.host = if (g) |hp| @as(*anyopaque, @ptrCast(hp)) else null;
    }
    fn keep(st: *Store, h: ?*Host) void {
        st.host = if (h) |hp| hp else st.host;
    }
    fn both(st: *Store, h: ?*Host, d: *Host) void {
        st.ro = if (h) |hp| @as(*const anyopaque, @ptrCast(hp)) else @ptrCast(d);
    }
    fn read(p: ?*const anyopaque) u32 {
        const h: *const Host = @ptrCast(@alignCast(p orelse return 0));
        return h.n;
    }
    pub fn start() u8 {
        var s: Store = .{};
        var a: Host = .{ .n = 10 };
        var b: Host = .{ .n = 21 };
        set(&s, &a);
        if (calls != 1 or read(s.host) != 10) return 1;
        keep(&s, null);
        if (read(s.host) != 10) return 2;
        keep(&s, &b);
        if (read(s.host) != 21) return 3;
        global(&s);
        if (s.host != null) return 4;
        g = &b;
        global(&s);
        both(&s, null, &a);
        const x = read(s.ro);
        both(&s, &b, &a);
        set(&s, null);
        if (s.host != null or calls != 2) return 5;
        return @intCast(x + read(s.ro) + 11);
    }
}.start, 42 };

pub const case_4822 = .{ struct {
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
        _ = h;
        return .{ null, msgs[0].bytes[0] + n };
    }
}.start, 32 };

pub const case_4823 = .{ struct {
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
        return run("\x07\x09");
    }
}.main, 10 };

pub const case_4824 = .{ struct {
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
            out[1] = 31;
        }
    };
}.start, 42 };

pub const case_4825 = .{ struct {
    const Index = enum(u32) { one = 41, _ };
    fn read(args: anytype) u32 {
        return @backingInt(args[0] orelse return 1);
    }
    fn call(index: ?Index) u32 {
        return read(.{index});
    }
    pub fn start() u32 {
        return call(.one) + call(null);
    }
}.start, 42 };

pub const case_4826 = .{ struct {
    fn spawn(arg: anytype) u8 {
        const Args = @TypeOf(arg);
        const Instance = struct {
            args: Args,
            extra: u8,
            fn entry(raw: usize) callconv(.c) u8 {
                const self = @as(*@This(), @ptrFromInt(raw));
                return @intCast(self.args + self.extra);
            }
        };
        const instance = Instance{ .args = arg, .extra = 3 };
        return Instance.entry(@intFromPtr(&instance));
    }
    pub fn start() u8 {
        return spawn(@as(u16, 17)) + spawn(@as(u32, 31));
    }
}.start, 54 };

pub const case_4827 = .{ struct {
    const Item = struct { n: u8 };
    fn walk(p: *const Item, n: u8) !*const Item {
        if (n >= 3) return try walk(p, n - 3);
        if (n == 1) return error.Z;
        if (n == 2) return error.A;
        return p;
    }
    fn read(p: *const Item, n: u8) u8 {
        const found = walk(p, n) catch |e| return if (e == error.Z) 1 else 2;
        return found.n;
    }
    pub fn start() u8 {
        const item: Item = .{ .n = 21 };
        return read(&item, 6) + read(&item, 7) + 10 * read(&item, 8);
    }
}.start, 42 };

pub const case_4828 = .{ struct {
    const Ns = struct {
        pub const Entry = extern struct { tag: u8, pad: usize };
    };
    const Info = extern struct { entries: [*c]const Ns.Entry };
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

pub const case_4829 = .{ struct {
    pub fn start() u32 {
        return try f();
    }
    fn f() !u32 {
        return 456;
    }
}.start, 456 };

pub const case_4830 = .{ struct {
    const Choice = union(enum) { none, name: []const u8 };
    const Item = struct { choice: Choice, n: usize };
    const State = struct {
        pos: usize = 0,
        fn next(s: *@This(), comptime text: []const u8) Item {
            s.pos += 1;
            return .{ .choice = .{ .name = text[1..3] }, .n = s.pos };
        }
    };
    pub fn start() usize {
        comptime var x: State = .{ .pos = 5 };
        const a = comptime x.next("abcd");
        const b = comptime x.next("wxyz");
        if (a.n != 6 or b.n != 7 or x.pos != 7) return 1;
        return a.choice.name[0] + b.choice.name[1];
    }
}.start, 219 };

pub const case_4831 = .{ struct {
    fn relay() !void {
        errdefer @compileError("reachable");
        return try leaf();
    }
    pub fn start() u8 {
        relay() catch return 1;
        return 42;
    }
    fn leaf() !void {}
}.start, 42 };

pub const case_4832 = .{ struct {
    const View = struct {
        path: ?[]u8 = null,
        fn set(v: *@This(), x: []u8) void {
            v.path = x[1..];
        }
    };
    fn get(v: View) ?[]u8 {
        return v.path;
    }
    pub fn start() u8 {
        var buf = [_]u8{ 5, 8, 9 };
        var v = View{};
        v.set(&buf);
        var copy = v;
        v.path = null;
        const saved = View{ .path = copy.path };
        copy.path = null;
        const path = get(saved) orelse return 7;
        path[0] = 42;
        return buf[1];
    }
}.start, 42 };

pub const case_4833 = .{ struct {
    fn width() ?comptime_int {
        return 8;
    }
    pub fn main() u8 {
        const Block = if (width()) |n| struct {
            pub const size = n;
            pub const Bytes = @Vector(size, u8);
            pub inline fn differences(a: Bytes, b: Bytes) u8 {
                return @bitCast(a != b);
            }
        } else struct {};
        const data = "aabaaaabaz";
        const left: Block.Bytes = @bitCast(data[0..8].*);
        const right: Block.Bytes = @bitCast(data[1..9].*);
        const fill: Block.Bytes = @splat('a');
        if (Block.differences(left, right) != 0b11000110) return 1;
        if (Block.differences(fill, left) != 0b10000100) return 2;
        return Block.differences(right, right);
    }
}.main, 0 };

pub const case_4834 = .{ struct {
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
        dest.n = sl.file[1];
    }
}.start, 42 };

pub const case_4835 = .{ struct {
    const Impl = struct {
        pub fn f() u8 {
            return 37;
        }
    };
    const handler = foo;
    fn foo() void {}
    const Selected: type = b: {
        if (@TypeOf(handler) != type) break :b Impl;
        break :b handler;
    };
    pub fn start() u8 {
        return Selected.f();
    }
}.start, 37 };

pub const case_4836 = .{ struct {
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
        const result = work(false, true);
        return events * 4 + result;
    }
}.start, 46 };

pub const case_4837 = .{ struct {
    const Payload = union(enum) { a: u32, b: u8 };
    fn Message(comptime T: type) type {
        return struct {
            const Request = struct {
                const Params = T;
            };
            const State = union(enum) { req: Request.Params, unknown };
            fn testState() u8 {
                var state: State = .unknown;
                state = .{ .req = .{ .b = 42 } };
                return state.req.b;
            }
        };
    }
    pub fn start() u8 {
        return Message(Payload).testState();
    }
}.start, 42 };

pub const case_4838 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            const Owner = @This();
            bytes: [*]u8 = undefined,
            n: u8,
            const View = struct {
                value: u8,
                fn restore(self: View) Owner {
                    return .{ .n = self.value };
                }
            };
            fn view(n: u8) View {
                return .{ .value = n };
            }
            fn read(self: Owner) u8 {
                return self.n + @sizeOf(T);
            }
        };
    }
    const A = Box(u16);
    const B = Box(u32);
    pub fn start() u8 {
        const a = A.view(12).restore();
        const b = B.view(20).restore();
        return a.read() + b.read();
    }
}.start, 38 };

pub const case_4839 = .{ struct {
    const Level = enum { low, high };
    fn invoke(f: *const fn (*const anyopaque) u8, p: *const anyopaque) u8 {
        return f(p);
    }
    inline fn read(args: anytype) u8 {
        return invoke(struct {
            fn entry(raw: *const anyopaque) u8 {
                const tuple = @as(*const @TypeOf(args), @ptrCast(@alignCast(raw))).*;
                return if (tuple[1] == .high) tuple[0][1] else 0;
            }
        }.entry, &args);
    }
    fn run(text: []const u8, level: Level) u8 {
        return read(.{ text, level });
    }
    pub fn start() u8 {
        return run("x*", .high);
    }
}.start, 42 };

pub const case_4840 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { value: T };
    }
    fn wrap(v: anytype) Box(@TypeOf(v)) {
        return .{ .value = v };
    }
    noinline fn get(v: ?bool) u8 {
        const b = wrap(v);
        const flag = b.value orelse return 3;
        return if (flag) 37 else 2;
    }
    pub fn start() u8 {
        return get(null) + get(false) + get(true);
    }
}.start, 42 };

pub const case_4841 = .{ struct {
    const Item = struct { n: usize };
    const Other = struct { n: usize };
    const Ctx = struct { count: usize };
    fn walk(ctx: anytype, comptime E: type, comptime cb: fn (*Item, @TypeOf(ctx)) E!void) E!void {
        var item: Item = .{ .n = 13 };
        try cb(&item, ctx);
    }
    fn add(item: *Item, ctx: *Ctx) error{Stop}!void {
        if (item.n == 0) return error.Stop;
        ctx.count += item.n;
    }
    pub fn start() usize {
        var ctx: Ctx = .{ .count = 29 };
        walk(&ctx, error{Stop}, add) catch return 1;
        return ctx.count;
    }
}.start, 42 };

pub const case_4842 = .{ struct {
    fn read(x: u8) u24 {
        return @bitCast([_]u8{ x, 0x56, 0x34 });
    }
    fn signed(x: u8) i24 {
        return @bitCast([_]u8{ 1, 0, x });
    }
    fn wide(x: u8) u56 {
        return @bitCast([_]u8{ 1, 2, 3, 4, 5, 6, x });
    }
    pub fn start() u8 {
        const small = comptime read(0x12);
        const big = comptime wide(0xf7);
        if (small != 0x345612 or read(0x12) != small) return 1;
        if (big != 0xf7060504030201 or wide(0xf7) != big) return 2;
        if (signed(128) != -8388607 or signed(127) != 8323073) return 3;
        return 42;
    }
}.start, 42 };

pub const case_4843 = .{ struct {
    fn Bytes(comptime P: type) type {
        return *const [@sizeOf(@typeInfo(P).pointer.child)]u8;
    }
    fn view(p: anytype) Bytes(@TypeOf(p)) {
        return @ptrCast(p);
    }
    const Sink = struct {
        n: usize,
        fn update(self: *Sink, bytes: []const u8) void {
            self.n += bytes.len + bytes[0] + 2 * bytes[1];
        }
    };
    fn feed(sink: anytype, key: anytype) void {
        const Owner = @typeInfo(@TypeOf(sink)).pointer.child;
        @call(.always_inline, Owner.update, .{ sink, view(&key) });
    }
    pub fn start() usize {
        var sink = Sink{ .n = 7 };
        const p: *const u8 = @ptrFromInt(0x060f);
        feed(&sink, p);
        const n: u24 = 0x100a0c;
        @call(.always_inline, Sink.update, .{ &sink, view(&n)[0..3] });
        return sink.n;
    }
}.start, 77 };

pub const case_4844 = .{ struct {
    fn check(fail: bool) u8 {
        const B = struct {
            fn read(_: *@This()) u8 {
                return 7;
            }
        };
        const A = struct { n: u32 = 1234, b: anyerror!B = .{}, other: ?B = .{} };
        var a: A = .{};
        const ptr = &a;
        if (fail) ptr.b = error.Bad;
        if (ptr.n != 1234 or ptr.other == null) unreachable;
        if (ptr.b) |*p| return p.read() else |_| return 3;
    }
    pub fn start() u8 {
        return check(true) * 10 + check(false);
    }
}.start, 37 };

pub const case_4845 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const Handler = ?fn ([*c]const u8) callconv(.c) void;
            fn take(comptime h: Handler) u8 {
                return if (h != null) 42 else 0;
            }
            fn cb(_: ?[*]const u8) callconv(.c) void {}
        };
        return S.take(S.cb);
    }
}.start, 42 };

pub const case_4846 = .{ struct {
    pub fn start() u8 {
        const x: []u8 = undefined;
        const y: f32 = undefined;
        _ = x;
        _ = y;
        return 7;
    }
}.start, 7 };

pub const case_4847 = .{ struct {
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
}.start, 42 };

pub const case_4848 = .{ struct {
    pub fn main() u8 {
        const a = [_]u32{42};
        const xs: []const u32 = &a;
        const p: [*:0]const u8 = @ptrCast(xs);
        return p[0];
    }
}.main, 42 };

pub const case_4849 = .{ struct {
    fn Msg(comptime RP: type) type {
        return struct {
            const Request = struct {
                const Params = RP;
            };
            const State = union(enum) { request: Request.Params, note: u32, unknown };
            fn get(x: u8) error{Nine}!State {
                if (x == 0) return .{ .note = 3 };
                return .{ .request = try parse(x) };
            }
        };
    }
    const P = @Union(.auto, enum(u8) { inc, dec, other }, &.{ "inc", "dec", "other" }, &.{ u8, u32, void }, &@splat(.{}));
    fn parse(x: u8) error{Nine}!P {
        if (x == 9) return error.Nine;
        if (x < 5) return .{ .inc = x };
        if (x == 7) return .other;
        return .{ .dec = x };
    }
    fn value(x: u8) u32 {
        const M = Msg(P);
        const s = M.get(x) catch return 100;
        return switch (s) {
            .request => |p| switch (p) {
                .inc => |i| @as(u32, i) + 2,
                .dec => |d| d * 10 + 1,
                .other => 77,
            },
            .note => |n| n,
            .unknown => 0,
        };
    }
    pub fn start() u32 {
        if (value(0) != 3 or value(3) != 5 or value(6) != 61 or value(7) != 77 or value(9) != 100) return 0;
        return 42;
    }
}.start, 42 };

pub const case_4850 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            blank: [*]const u32 = &empty,
            indexes: [*]const u32 = &ids,
            const ids = [2]u32{ 513, 79 };
            const empty = [0]u32{};
            fn make() @This() {
                return .{};
            }
            inline fn frozen() @This() {
                comptime {
                    const x = @This(){};
                    return x;
                }
            }
            fn read() T {
                const a = make();
                const b: @This() = .{};
                const c = frozen();
                const source: [*]const u32 = &ids;
                if (a.indexes != b.indexes or a.indexes != source) return 1;
                if (a.indexes[0] != 513) return 2;
                return @intCast(c.indexes[1]);
            }
        };
    }
    pub fn start() u8 {
        return Box(u8).read();
    }
}.start, 79 };

pub const case_4851 = .{ struct {
    const Thread = struct {
        next: ?*Thread,
        var current: ?*Thread = null;
    };
    const Other = struct { next: ?*Other };
    pub fn start() u8 {
        return if (Thread.current == null) 17 else 0;
    }
}.start, 17 };

pub const case_4852 = .{ struct {
    const U = union(enum) { number: u8, other };
    fn Result(comptime T: type) type {
        return error{Bad}!?T;
    }
    fn get(comptime T: type, n: u8) Result(T) {
        if (n == 0) return null;
        if (n == 1) return error.Bad;
        return .{ .number = n };
    }
    pub fn start() u8 {
        if ((get(U, 0) catch return 1) != null) return 2;
        if (get(U, 1)) |_| return 3 else |err| if (err != error.Bad) return 4;
        const item = get(U, 42) catch return 5;
        return item.?.number;
    }
}.start, 42 };

pub const case_4853 = .{ struct {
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
    pub const initial: Self = .{ .n = 42, .process_spawn_mutex = undefined };
}.start, 42 };

pub const case_4854 = .{ struct {
    const cases = blk: {
        const left: *const [3]u8 = &@splat('a');
        const rows: [3][2]u8 = @splat("bc".*);
        const flat: []const u8 = @ptrCast(&rows);
        break :blk .{ .{ null, left ++ "d" }, .{ error.No, flat ++ left[0..2] } };
    };
    pub fn start() u8 {
        var n: u8 = 0;
        inline for (cases) |pair| {
            const str = pair[1];
            n += str.len;
            if (str.len == 8) n += str[1];
        }
        return n;
    }
}.start, 111 };

pub const case_4855 = .{ struct {
    const Value = union(enum) { null, number: u32 };
    fn read(force: bool, value: Value) u8 {
        const result: ?Value = if (force) .null else if (value != .null) value else null;
        const present = result orelse return 1;
        if (present == .null) return 2;
        return @intCast(present.number);
    }
    pub fn start() u8 {
        if (read(false, .null) != 1) return 3;
        if (read(true, .{ .number = 7 }) != 2) return 4;
        return read(false, .{ .number = 42 });
    }
}.start, 42 };

pub const case_4856 = .{ struct {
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
        return r.value(r.change());
    }
}.main, 9 };

pub const case_4857 = .{ struct {
    const S = struct { guard: u8, n: u8 };
    fn put(p: *u8) void {
        p.* = 7;
    }
    fn read(p: *const u8) u8 {
        return p.*;
    }
    pub fn start() u8 {
        var s = S{ .guard = 11, .n = 3 };
        const old = s;
        put(&s.n);
        const p = &s.n;
        return s.guard + 2 * read(p) + read(&old.n);
    }
}.start, 28 };

pub const case_4858 = .{ struct {
    pub fn start() u8 {
        var buf = [_]u8{ 3, 4 };
        const opt: ?[]u8 = tail(&buf);
        if (opt == null) return 7;
        const bytes = opt.?;
        bytes[0] = 42;
        return buf[1];
    }
    fn tail(xs: []u8) ?[]u8 {
        return if (xs.len == 0) null else xs[1..];
    }
}.start, 42 };

pub const case_4859 = .{ struct {
    fn Box(comptime T: type) type {
        return extern struct { n: T };
    }
    const Holder = struct { result: u32, ptr: *Box(u32) };
    const Handle = opaque {};
    fn run(raw: *Handle) void {
        const h: *Holder = @ptrCast(@alignCast(raw));
        var cell: Box(u32) = .{ .n = 11 };
        h.ptr = &cell;
        const saved = h.ptr;
        saved.n += 3;
        h.result = cell.n;
    }
    pub fn start() u32 {
        var h: Holder = undefined;
        run(@ptrCast(&h));
        return h.result;
    }
}.start, 14 };

pub const case_4860 = .{ struct {
    fn ok() !void {}
    fn read(n: u8) u8 {
        _ = switch (n) {
            0 => ok(),
            else => {},
        } catch |err| {
            _ = @errorName(err);
            return 1;
        };
        return 42;
    }
    pub fn start() u8 {
        return read(0);
    }
}.start, 42 };

pub const case_4861 = .{ struct {
    const E = enum { ab };
    const text = @tagName(E.ab);
    const ptr: [*:0]const u8 = text;
    pub fn main() u8 {
        if (@TypeOf(text) != *const [2:0]u8) return 1;
        if (@TypeOf(ptr) != [*:0]const u8) return 2;
        return ptr[0..text.len][1] + ptr[text.len];
    }
}.main, 98 };

pub const case_4862 = .{ struct {
    const P = @Union(.auto, enum(u8) { inc, dec }, &.{ "inc", "dec" }, &.{ u8, u16 }, &@splat(.{}));
    const Q = @Union(.auto, enum(u8) { inc, dec }, &.{ "inc", "dec" }, &.{ u8, u32 }, &@splat(.{}));
    inline fn table(comptime T: type) usize {
        comptime {
            const info = @typeInfo(T).@"union";
            var n: usize = 0;
            for (info.field_names, info.field_types) |name, F| {
                const f = struct {
                    fn parse(x: u8) T {
                        return @unionInit(T, name, @as(F, x) + 1);
                    }
                }.parse;
                const v = f(20);
                n += if (v == .inc) v.inc else v.dec;
            }
            return n;
        }
    }
    inline fn sum(comptime T: type, x: u8) !u32 {
        var out: u32 = 0;
        const info = @typeInfo(T).@"union";
        inline for (info.field_names, info.field_types) |name, F| {
            const f = struct {
                fn parse(v: u8) !T {
                    if (v == 9) return error.Nine;
                    return @unionInit(T, name, @as(F, v) + 1);
                }
            }.parse;
            switch (try f(x)) {
                .inc => |n| out += n,
                .dec => |n| out += n * 2,
            }
        }
        return out;
    }
    pub fn start() u32 {
        if (sum(P, 9)) |_| return 0 else |e| if (e != error.Nine) return 1;
        return @intCast(table(P) * 1000 + (sum(P, 20) catch return 2) + (sum(Q, 30) catch return 3));
    }
}.start, 42156 };

pub const case_4863 = .{ struct {
    const Shelf = struct {
        const capacity = 11;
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
}.start, 11 };

pub const case_4864 = .{ struct {
    const State = enum { enter, done };
    const Token = enum { eof, eod, field, other };
    fn run(t: Token, initial: State) u8 {
        var n: u8 = 0;
        parse: switch (initial) {
            .enter => {
                const field = switch (t) {
                    .eof, .eod => {
                        n += 9;
                        continue :parse .done;
                    },
                    .field => true,
                    else => false,
                };
                return if (field) 12 else 21;
            },
            .done => return n,
        }
    }
    pub fn start() u8 {
        return run(.eof, .enter) + run(.field, .enter) + run(.other, .enter);
    }
}.start, 42 };

pub const case_4865 = .{ struct {
    pub fn start() u8 {
        const info = @typeInfo(@TypeOf(.{ .x = -500, .y = 513 })).@"struct";
        var sum: i16 = 0;
        inline for (info.field_types, info.field_attrs) |T, attr| {
            if (attr.default_value_ptr) |ptr| {
                const default: *const T = @ptrCast(@alignCast(ptr));
                sum += default.*;
            }
        }
        return @intCast(sum);
    }
}.start, 13 };

pub const case_4866 = .{ struct {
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
        const F = f128;
        var data: [3]F = undefined;
        fill(F, &data);
        return if (data[2] == 2 and data[1] == 1) 42 else 0;
    }
}.start, 42 };

pub const case_4867 = .{ struct {
    inline fn outer(a: anytype, b: anytype) u32 {
        const T = @TypeOf(a, b);
        return inner(T, a, b);
    }
    fn inner(comptime T: type, a: T, b: T) u32 {
        if (T != error{Z}!u32) return 0;
        const x = a catch return 0;
        const y = b catch |err| return inspect(.{ x, err });
        return x + y;
    }
    fn inspect(pair: anytype) u32 {
        return pair[0] + code(@TypeOf(pair[1]), pair[1]);
    }
    fn code(comptime T: type, err: T) u32 {
        return if (err == error.Z) 30 else 0;
    }
    pub fn start() u32 {
        const a: error{Z}!u32 = 12;
        const b: error{Z}!u32 = error.Z;
        if (outer(a, a) != 24 or outer(b, b) != 0) return 1;
        return outer(a, b);
    }
}.start, 42 };

pub const case_4868 = .{ struct {
    pub fn start() u16 {
        const A = struct { x: [2]u16, flag: bool };
        const a: A = .{ .x = [2]u16{ 11, 13 }, .flag = false };
        const b: A = comptime .{ .x = .{ 5, 7 }, .flag = true };
        const S = struct { words: []const u16, flag: bool };
        const s: S = .{ .words = &@as([3]u16, @splat(257)), .flag = false };
        if (a.flag) @compileError("typed array");
        if (!b.flag) @compileError("comptime array");
        if (s.flag) @compileError("splat slice");
        return a.x[0] + b.x[1] + s.words[2];
    }
}.start, 275 };

pub const case_4869 = .{ struct {
    const Table = struct { unused: *const fn () void, apply: *const fn (u8) u8 };
    fn inc(x: u8) u8 {
        return x + 1;
    }
    const table = Table{ .unused = undefined, .apply = inc };
    const Handle = struct { v: *const Table };
    fn get() Handle {
        return .{ .v = &table };
    }
    pub fn start() u8 {
        const h = get();
        return h.v.apply(41);
    }
}.start, 42 };

pub const case_4870 = .{ struct {
    pub fn start() u8 {
        if (null) |_| {}
        if (false) {
            try false;
        }
        return null orelse 42;
    }
}.start, 42 };

pub const case_4871 = .{ struct {
    const Payload = struct { n: u64 };
    const State = struct { item: error{ Other, Missing }!Payload = error.Other };
    pub fn start() u8 {
        const state: State = .{};
        if (state.item) |_| return 1 else |err| return if (err == error.Missing) 42 else 2;
    }
}.start, 2 };

pub const case_4872 = .{ struct {
    const Ns = struct {
        pub const Entry = extern struct { tag: u8, pad: usize };
    };
    fn view(items: []Ns.Entry) []Ns.Entry {
        return items;
    }
    pub fn start() u8 {
        var a: [2]Ns.Entry = undefined;
        a[0].tag = 7;
        view(&a)[1].tag = 35;
        return a[0].tag + a[1].tag;
    }
}.start, 42 };

pub const case_4873 = .{ struct {
    const Item = struct { x: u8 };
    fn Box(comptime T: type) type {
        return struct {
            fn get(v: T, yes: bool) ?T {
                if (!yes) return null;
                return v;
            }
        };
    }
    pub fn start() u8 {
        const B = Box(?*Item);
        var n = Item{ .x = 43 };
        if (B.get(&n, false) != null) return 1;
        const empty = B.get(null, true) orelse return 2;
        if (empty != null) return 3;
        const some = B.get(&n, true) orelse return 4;
        return some.?.x;
    }
}.start, 43 };

pub const case_4874 = .{ struct {
    const R = struct { n: i130, add: u8 };
    fn read(r: *const R) u8 {
        return @as(u8, @intCast(r.n >> 128)) + r.add;
    }
    pub fn start() u8 {
        const r: R = .{ .n = 1 << 128, .add = 41 };
        return read(&r);
    }
}.start, 42 };

pub const case_4875 = .{ struct {
    const Item = struct { index: ?usize, next: usize };
    fn make(n: usize) Item {
        return .{ .index = if (n > 0) 0 else null, .next = n };
    }
    fn advance(item: *Item, limit: usize) void {
        item.index = if (item.next < limit) item.next else null;
    }
    pub fn start() u8 {
        var a = make(5);
        const b = make(0);
        if (a.index != 0 or b.index != null) return 1;
        advance(&a, 6);
        const n = a.index orelse return 2;
        advance(&a, 5);
        if (a.index != null) return 3;
        return @intCast(n);
    }
}.start, 5 };

pub const case_4876 = .{ struct {
    const R = struct { x: u8, y: u8 };
    fn f(k: u8, v: bool) u8 {
        const r: R = switch (k) {
            9 => .{ .x = k, .y = 2 },
            else => switch (v) {
                true => .{ .x = 11, .y = 3 },
                false => .{ .x = 13, .y = 4 },
            },
        };
        return r.x + r.y;
    }
    pub fn start() u8 {
        if (f(1, true) != 14 or f(2, false) != 17) return 1;
        return f(9, false) + 31;
    }
}.start, 42 };

pub const case_4877 = .{ struct {
    const Flag = union(enum) { flag: bool, n: u32 };
    const Row = struct { opt: ?Flag = null };
    fn check(v: bool) bool {
        const row: Row = .{ .opt = .{ .flag = v } };
        return row.opt.?.flag;
    }
    pub fn start() u8 {
        return if (check(true) and !check(false)) 42 else 1;
    }
}.start, 42 };

pub const case_4878 = .{ struct {
    const Entry = extern struct { n: u32, flags: u16 };
    fn view(comptime T: type, items: []T) error{Empty}![]T {
        if (items.len == 0) return error.Empty;
        return items[1..];
    }
    fn update(items: []Entry) u32 {
        const tail = view(Entry, items) catch return 3;
        tail[0].n = 29;
        return items[0].n + items[1].n;
    }
    pub fn start() u32 {
        var items = [_]Entry{ .{ .n = 10, .flags = 1 }, .{ .n = 17, .flags = 2 } };
        return update(&items) + update(items[2..]);
    }
}.start, 42 };

pub const case_4879 = .{ struct {
    const V = union(enum) { n: u8, option: ?*V, other: void };
    fn conv(v: V) u32 {
        return switch (v) {
            .n => |n| n,
            .other => 3,
            .option => |opt| if (opt) |p| 10 + conv(p.*) else 1,
        };
    }
    pub fn start() u8 {
        var n: V = .{ .n = 32 };
        if (conv(.{ .option = null }) != 1) return 1;
        return @intCast(conv(.{ .option = &n }));
    }
}.start, 42 };

pub const case_4880 = .{ struct {
    fn wrap(x: u8) u8 {
        return x;
    }
    fn pick(x: u8) u8 {
        const v: u8 = b: switch (x) {
            0 => {
                const n = wrap(2);
                break :b n;
            },
            else => if (x == 1) {
                break :b wrap(10);
            } else {
                const n = wrap(x + 1);
                break :b n;
            },
        };
        return v;
    }
    pub fn start() u8 {
        return pick(0) + pick(1) + pick(29);
    }
}.start, 42 };

pub const case_4881 = .{ struct {
    const Entry = struct { n: u32 };
    const State = struct {
        items: if (enabled) ?[]Entry else ?noreturn,
        n: usize,
        const enabled = true;
        const init: State = .{ .items = null, .n = 42 };
    };
    pub fn start() usize {
        const state: State = .init;
        if (state.items != null) return 1;
        return state.n;
    }
}.start, 42 };

pub const case_4882 = .{ struct {
    const Point = struct { x: u8 };
    fn List(comptime T: type, comptime n: usize) type {
        return struct {
            items: [n]T = undefined,
            len: usize = 0,
            fn append(self: *@This(), item: T) !void {
                if (self.len == n) return error.Full;
                self.items[self.len] = item;
                self.len += 1;
            }
        };
    }
    fn put(sink: anytype, p: Point) !void {
        try sink.append(p);
    }
    fn once(list: *List(Point, 4)) !void {
        const Sink = struct {
            list: @TypeOf(list),
            last: Point,
            fn append(self: *@This(), p: Point) !void {
                try self.list.append(p);
            }
        };
        var sink = Sink{ .list = list, .last = .{ .x = 0 } };
        try put(&sink, .{ .x = 2 });
    }
    fn twice(list: *List(Point, 4)) !void {
        const Sink = struct {
            last: Point,
            list: @TypeOf(list),
            fn append(self: *@This(), p: Point) !void {
                try self.list.append(p);
                try self.list.append(self.last);
            }
        };
        var sink = Sink{ .last = .{ .x = 30 }, .list = list };
        try put(&sink, .{ .x = 10 });
    }
    pub fn start() u8 {
        var list: List(Point, 4) = .{};
        once(&list) catch return 1;
        twice(&list) catch return 2;
        if (list.len != 3) return 3;
        return list.items[0].x + list.items[1].x + list.items[2].x;
    }
}.start, 42 };

pub const case_4883 = .{ struct {
    const E = enum(u8) { a = 3, b = 17, _ };
    const U = union(E) { a: u8, b: u8 };
    pub fn run() u8 {
        var x = U{ .b = 11 };
        _ = &x;
        const n: u8 = switch (x) {
            .a => 1,
            .b => 5,
        };
        const e: E = x;
        const m: u8 = switch (e) {
            .a => 2,
            .b => 7,
            _ => 9,
        };
        if (x != .b) return 0;
        return n + m + @backingInt(x);
    }
}.run, 29 };

pub const case_4884 = .{ struct {
    fn read(comptime T: type, comptime x: ?T) usize {
        if (x) |v| return v.len;
        return 39;
    }
    pub fn start() usize {
        return read([]const u8, "abc") + read([]const u8, "") + read([]const u8, null);
    }
}.start, 42 };

pub const case_4885 = .{ struct {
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
        return sum(.{ "A", "" }) catch 9;
    }
}.start, 9 };

pub const case_4886 = .{ struct {
    const R = struct { n: u8 };
    fn make(fail: bool) error{Bad}!R {
        if (fail) return error.Bad;
        return .{ .n = 40 };
    }
    inline fn read(cond: bool, fail: bool) error{Bad}!u8 {
        const v: R = if (cond) .{ .n = 2 } else try make(fail);
        return v.n;
    }
    fn check(cond: bool, fail: bool) u8 {
        return read(cond, fail) catch 1;
    }
    pub fn start() u8 {
        if (check(false, true) != 1) return 0;
        return check(true, true) + check(false, false);
    }
}.start, 42 };

pub const case_4887 = .{ struct {
    fn Replace(comptime T: type, comptime U: type) type {
        return switch (@typeInfo(T)) {
            .vector => |v| @Vector(v.len, U),
            else => U,
        };
    }
    fn make(comptime T: type) Replace(T, i9) {
        return @Vector(3, i9){ -256, 1, 255 };
    }
    inline fn widen(comptime T: type, x: T) Replace(T, i9) {
        return x;
    }
    fn check(x: @Vector(3, i8)) i9 {
        return widen(@Vector(3, i8), x)[1];
    }
    fn flags(comptime T: type, a: T, b: T) Replace(T, bool) {
        return a < b;
    }
    fn floats(comptime T: type) Replace(T, f32) {
        return @Vector(2, f32){ 0.5, -3 };
    }
    fn inferred(x: anytype) Replace(@TypeOf(x), u10) {
        return x;
    }
    pub fn main() u8 {
        if (Replace(u8, i9) != i9) return 1;
        if (Replace(@Vector(7, u8), u129) != @Vector(7, u129)) return 2;
        const x = comptime make(@Vector(3, u8));
        if (x[0] != -256 or x[2] != 255) return 3;
        const y = comptime widen(@Vector(2, u8), .{ 255, 0 });
        if (y[0] != 255 or y[1] != 0) return 4;
        if (check(.{ 1, -128, 127 }) != -128) return 5;
        const mask = comptime flags(@Vector(2, i8), .{ -1, 7 }, .{ 0, 2 });
        if (!mask[0] or mask[1]) return 6;
        const f = comptime floats(@Vector(2, u8));
        if (f[0] != 0.5 or f[1] != -3) return 7;
        const z = comptime inferred(@Vector(2, u9){ 1, 511 });
        if (z[1] != 511) return 8;
        return 42;
    }
}.main, 42 };

pub const case_4888 = .{ struct {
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
        saved = dst;
        return dst;
    }
}.main, 42 };

pub const case_4889 = .{ struct {
    const Node = struct { next: ?*Node, id: u8 };
    const State = struct { head: ?*Node };
    const Pool = struct { state: State };
    var pool: Pool = .{ .state = .{ .head = null } };
    var node: Node = .{ .next = null, .id = 39 };
    fn push(p: *Pool, first: *Node, last: *Node) void {
        while (@cmpxchgWeak(?*Node, &p.state.head, last.next, first, .release, .monotonic)) |old| {
            last.next = old;
        }
    }
    var tail: Node = .{ .next = &node, .id = 7 };
    var head: Node = .{ .next = &tail, .id = 3 };
    pub fn start() u8 {
        push(&pool, &head, &tail);
        if (tail.next != null) return 1;
        push(&pool, &node, &node);
        return pool.state.head.?.id + node.next.?.id;
    }
}.start, 42 };

pub const case_4890 = .{ struct {
    fn copy(comptime T: type, dst: []T, src: []T) void {
        dst[0] = src[0];
        @memcpy(dst[1..], src[1..]);
    }
    fn edit(rows: [][]const u8) void {
        var tmp: [2][]const u8 = undefined;
        copy([]const u8, &tmp, rows[0..2]);
        copy([]const u8, rows[1..], &tmp);
        var bytes = [_]u8{1};
        var other = [_][]const u8{ &bytes, "x" };
        copy([]const u8, rows[0..2], &other);
    }
    pub fn main() usize {
        var rows = [_][]const u8{ "a", "xyz", "b" };
        edit(&rows);
        return rows[1][0] + rows[2].len;
    }
}.main, 123 };

pub const case_4891 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            const Entry = packed struct { key: u7, used: u1 };
            const Header = struct { keys: [*]T, capacity: u32 };
            items: ?[*]Entry = null,
            fn header(self: @This()) *Header {
                return @ptrCast(@as([*]Header, @ptrCast(@alignCast(self.items.?))) - 1);
            }
            fn keys(self: @This()) [*]T {
                return self.header().keys;
            }
            fn read(self: @This()) u32 {
                if (self.items == null) return 42;
                const key = &self.keys()[0];
                if (key.* == .empty) return 0;
                return self.header().capacity;
            }
        };
    }
    const Key = enum(u32) { empty, full };
    pub fn start() u8 {
        const t: Table(Key) = .{};
        return @intCast(t.read());
    }
}.start, 42 };

pub const case_4892 = .{ struct {
    const Flags = @Struct(.auto, null, &.{ "x", "y", "z" }, &@splat(bool), &.{
        .{ .default_value_ptr = &false }, .{ .default_value_ptr = &true }, .{ .default_value_ptr = &true },
    });
    pub fn start() u8 {
        const flags: Flags = .{ .y = false };
        return if (!flags.x and !flags.y and flags.z) 42 else 1;
    }
}.start, 42 };

pub const case_4893 = .{ struct {
    const V = union(enum) { n: u8, flag: bool };
    pub fn start() u8 {
        var v: V = .{ .n = 37 };
        switch ((&v).*) {
            .n => |n| return n,
            .flag => return 0,
        }
    }
}.start, 37 };

pub const case_4894 = .{ struct {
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
    const X = 2;
}.start, 15 };

pub const case_4895 = .{ struct {
    const Mode = enum {
        a,
        b,
        const Err = error{Empty} || error{Full};
        const Op = fn ([:0]const u8) Err![:0]const u8;
    };
    fn apply(f: *const Mode.Op, s: [:0]const u8) u8 {
        const bytes = f(s) catch |err| return if (err == error.Empty) 9 else 1;
        return bytes[0];
    }
    pub fn start() u8 {
        return apply(echo, "!") + apply(echo, "");
    }
    fn echo(s: [:0]const u8) Mode.Err![:0]const u8 {
        if (s.len == 0) return error.Empty;
        return s;
    }
}.start, 42 };

pub const case_4896 = .{ struct {
    fn add(x: i65, y: i65) anyerror!i65 {
        return x + y;
    }
    fn sum(x: u97, y: u97) error{Empty}!u97 {
        if (x == 0) return error.Empty;
        return x + y;
    }
    fn check() !u8 {
        if (try add(1000, 234) != 1234) return 1;
        if (try add(-0xffffffffffffffff, 6) != -0xfffffffffffffff9) return 2;
        if (try sum(0xffffffffffffffffffffffff, 8) != 0x1000000000000000000000007) return 3;
        _ = sum(0, 8) catch return 42;
        return 4;
    }
    pub fn start() u8 {
        return check() catch 5;
    }
}.start, 42 };

pub const case_4897 = .{ struct {
    const R = struct { saved: []u8, address: usize, ptr: [*]const u8 };
    fn gather(r: *R, out: [][]u8, parts: []const []u8) void {
        for (parts, 0..) |buf, i| out[i] = buf;
        out[parts.len] = r.saved[1..];
        r.saved = parts[0];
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

pub const case_4898 = .{ struct {
    const disabled = false;
    const T = struct {
        m: if (disabled) u8 else void = if (disabled) 2 else {},
        n: u8,
        pub const initial: T = init: {
            const n: u8 = 42;
            break :init .{ .n = n };
        };
    };
    pub fn start() u8 {
        const t: T = .initial;
        return t.n;
    }
}.start, 42 };

pub const case_4899 = .{ struct {
    const Op = struct {
        pub const Storage = union { n: u8, word: usize };
    };
    fn view(base: usize, len: usize) []Op.Storage {
        const ptr: [*]Op.Storage = @ptrFromInt(base);
        return ptr[0..len];
    }
    pub fn start() u8 {
        var data: [4]usize = undefined;
        const items = view(@intFromPtr(&data), 2);
        items[0] = .{ .n = 2 };
        items[1] = .{ .n = 40 };
        return items[0].n + items[1].n;
    }
}.start, 42 };

pub const case_4900 = .{ struct {
    const U = union(enum(u8)) {
        a: u8,
        b: u16,
        pub const Tag = @typeInfo(U).@"union".tag_type.?;
    };
    const E = enum(u8) { first = 17, second = 25 };
    fn select(t: U.Tag) []const E {
        return switch (t) {
            .a => &.{.first},
            .b => &.{ .second, .first },
        };
    }
    pub fn start() u8 {
        const a = select(.a);
        const b = select(.b);
        if (a.len != 1 or b.len != 2 or b[1] != .first) return 0;
        return @backingInt(a[0]) + @backingInt(b[0]);
    }
}.start, 42 };

pub const case_4901 = .{ struct {
    fn check(comptime T: type, xs: []const T) u8 {
        return if (xs[0] == null and xs[1] != null) 42 else 0;
    }
    fn convert(v: anytype) u8 {
        const info = @typeInfo(@TypeOf(v)).vector;
        const a: [info.len]info.child = v;
        return check(info.child, &a);
    }
    pub fn start() u8 {
        return convert(@Vector(2, ?*u8){ null, @ptrFromInt(8) });
    }
}.start, 42 };

pub const case_4902 = .{ struct {
    fn eql(a: []const u8, b: []const u8) bool {
        return a.len == b.len and (a.len == 0 or a[0] == b[0]);
    }
    fn Map(comptime V: type) type {
        return struct {
            const Self = @This();
            keys: [*]const []const u8,
            values: [*]const V,
            len: usize,
            inline fn init(comptime rows: anytype) Self {
                comptime {
                    var keys: [rows.len][]const u8 = undefined;
                    var vals: [rows.len]V = undefined;
                    for (rows, 0..) |row, i| {
                        keys[i] = row.@"0";
                        vals[i] = row.@"1";
                    }
                    const final_keys = keys;
                    const final_vals = vals;
                    return .{ .keys = &final_keys, .values = &final_vals, .len = rows.len };
                }
            }
            fn get(m: Self, key: []const u8) ?V {
                for (m.keys[0..m.len], 0..) |k, i| if (eql(k, key)) return m.values[i];
                return null;
            }
        };
    }
    const T = union(enum) { foo: u32, bar, custom: []const u8 };
    const kvs = build: {
        const KV = struct { []const u8, T };
        var a: [3]KV = undefined;
        a[0] = .{ "foo", .{ .foo = 7 } };
        a[1] = .{ "ba", .bar };
        a[2] = .{ "c", .{ .custom = "hello" } };
        break :build a;
    };
    const map: Map(T) = .init(kvs);
    noinline fn go(s: []const u8) T {
        return map.get(s) orelse return .{ .custom = s };
    }
    pub fn start() u8 {
        if (go("foo").foo != 7 or go("ba") != .bar) return 1;
        return if (go("c").custom[1] == 'e' and kvs[2][1].custom.len == 5) 42 else 2;
    }
}.start, 42 };

pub const case_4903 = .{ struct {
    pub fn start() u8 {
        const P = packed struct { lo: u3, hi: u5 };
        var p: P = undefined;
        p.hi = 29;
        const ptr = &p.hi;
        p.lo = 6;
        if (ptr.* != 29) return 1;
        ptr.* = 9;
        return @bitCast(p);
    }
}.start, 78 };

pub const case_4904 = .{ struct {
    pub fn start() u8 {
        const a: ?[5]?u8 = [5]?u8{ 91, 32, 13, null, 7 };
        const p = &a.?[2];
        const copy: [3]?u8 = @as(*const [3]?u8, @ptrCast(p)).*;
        if (copy[1] != null) return 0;
        return copy[0].? + copy[2].?;
    }
}.start, 20 };

pub const case_4905 = .{ struct {
    fn check(comptime T: type, p: ?*const anyopaque) u8 {
        if (p == null) return 1;
        return @as(*align(1) const T, @ptrCast(p.?)).*;
    }
    pub fn start() u8 {
        const x: u8 = 41;
        return check(u8, &x) + check(u8, null);
    }
}.start, 42 };

pub const case_4906 = .{ struct {
    fn Tail(comptime T: type) type {
        const fields = @typeInfo(T).@"struct".field_types;
        var types: [fields.len - 1]type = undefined;
        for (&types, fields[1..]) |*arg, field| arg.* = field;
        return @Tuple(&types);
    }
    pub fn start() u8 {
        const fields = @typeInfo(Tail(struct { u8, u32, u16 })).@"struct".field_types;
        if (fields.len != 2 or fields[0] != u32 or fields[1] != u16) return 1;
        if (fields[1..2][0] != u16 or fields[2..].len != 0) return 2;
        return 42;
    }
}.start, 42 };

pub const case_4907 = .{ struct {
    const State = struct { bytes: []const u8, tail: []const u8, count: usize };
    fn install(state: *State, bytes: []const u8) void {
        state.bytes = bytes;
        state.tail = bytes[1..];
    }
    fn run(state: *State) u8 {
        var buf = [_]u8{ 9, 32 };
        install(state, &buf);
        return state.bytes[0] + state.tail[0];
    }
    pub fn start() usize {
        var state = State{ .bytes = "", .tail = "", .count = 1 };
        const n = run(&state);
        return n + state.count;
    }
}.start, 42 };

pub const case_4908 = .{ struct {
    const Item = union(enum) { n: u8, stop };
    const State = struct { count: u8 };
    noinline fn add(delta: u8, t: Item, s: *State) error{Stop}!void {
        switch (t) {
            .n => |v| s.count += delta + v,
            .stop => return error.Stop,
        }
    }
    pub fn start() u8 {
        var s = State{ .count = 1 };
        add(3, .{ .n = 38 }, &s) catch return 1;
        add(5, .stop, &s) catch return s.count;
        return 2;
    }
}.start, 42 };

pub const case_4909 = .{ struct {
    fn unwrap(p: ?*anyopaque) ?[*]u8 {
        const q = p orelse return null;
        return @ptrCast(q);
    }
    fn convert(p: ?*anyopaque) ?[*]u8 {
        return @ptrCast(p);
    }
    pub fn start() u8 {
        var n: u8 = 39;
        const p = unwrap(&n) orelse return 1;
        const q = convert(&n) orelse return 2;
        if (convert(null) != null) return 3;
        p[0] += 2;
        return q[0];
    }
}.start, 41 };

pub const case_4910 = .{ struct {
    const Bits = packed struct(u16) { raw: u16 };
    pub fn start() u16 {
        var bits: Bits = @fromBackingInt(undefined);
        bits.raw = 45;
        return @backingInt(bits);
    }
}.start, 45 };

pub const case_4911 = .{ struct {
    var data: [2]i32 = undefined;
    fn f(_: []i32) void {}
    pub fn start() u8 {
        f(&data);
        return 42;
    }
}.start, 42 };

pub const case_4912 = .{ struct {
    const View = struct { bytes: []const u8 };
    fn read(bytes: []const u8) u8 {
        var current: ?View = null;
        var saved: ?View = null;
        var i: usize = 0;
        while (i < bytes.len) : (i += 1) {
            saved = current;
            current = .{ .bytes = bytes[i..] };
        }
        return saved.?.bytes[0] - current.?.bytes[0];
    }
    pub fn start() u8 {
        return read("aza");
    }
}.start, 25 };

pub const case_4913 = .{ struct {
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
    const delta = 3;
}.start, 56 };

pub const case_4914 = .{ struct {
    fn bump() u16 {
        const S = struct {
            var a: [2]u16 = .{ 7, 300 };
            var b: [2]u16 = .{ 8, 50 };
            const view: []u16 = &b;
        };
        const Alias = S;
        @memmove(Alias.view, &[2]u16{ 4, S.a[1] + 1 });
        return S.a[1] + S.b[1];
    }
    pub fn start() u16 {
        return bump() + bump();
    }
}.start, 1202 };

pub const case_4915 = .{ struct {
    pub fn start() u8 {
        const p = @as(*const u16, @ptrFromInt(0xb8000));
        const q: ?*u16 = @ptrFromInt(0xb8000);
        const absent: ?*u16 = @ptrFromInt(0);
        if (q != p or @intFromPtr(p) != 0xb8000) return 1;
        const zero = comptime @intFromPtr(absent);
        if (zero != 0) return 2;
        if (comptime @intFromPtr(q) != 0xb8000) return 3;
        const z: *allowzero u32 = @ptrFromInt(0);
        const unaligned: *align(1) u32 = @ptrFromInt(3);
        if (@intFromPtr(z) != 0 or @intFromPtr(unaligned) != 3) return 4;
        const n = comptime @intFromPtr(@as(?*u16, @ptrFromInt(42)));
        return @intCast(n);
    }
}.start, 42 };

pub const case_4916 = .{ struct {
    inline fn read(comptime T: type, bytes: *const [4]u8) T {
        var res: T = undefined;
        const dest: []u8 = @ptrCast(&res);
        @memcpy(dest, bytes);
        return res;
    }
    pub fn start() u8 {
        const Packet = extern struct {
            prefix: u8,
            bits: packed struct(u16) { low: u8, flag: bool, high: u7 } align(1),
            suffix: u8,
        };
        const p = read(Packet, "\x0b\x80\x02\x1e");
        return p.prefix + p.suffix + @as(u8, @intFromBool(p.bits.flag));
    }
}.start, 41 };

pub const case_4917 = .{ struct {
    comptime {
        var x: u8 = undefined;
        _ = &x;
        x = 2;
        x += 1;
    }
    pub fn start() u8 {
        return 7;
    }
}.start, 7 };

pub const case_4918 = .{ struct {
    fn View(comptime B: type) type {
        var attrs = @typeInfo(B).pointer.attrs;
        attrs.@"align" = 8;
        return @Pointer(.one, attrs, u32, null);
    }
    fn view(bytes: anytype) View(@TypeOf(bytes)) {
        return @ptrCast(bytes);
    }
    pub fn start() u8 {
        const data align(16) = [4]u8{ 42, 1, 2, 3 };
        const bytes = @as(*align(16) const volatile [4]u8, @ptrCast(&data))[0..];
        return @truncate(view(bytes).*);
    }
}.start, 42 };

pub const case_4919 = .{ struct {
    const Options = struct { name: ?[]const u8 = null, flag: bool = true };
    fn get() []const u8 {
        return "*xyz";
    }
    fn use(comptime name: ?[]const u8) u8 {
        return if (name) |n| n[0] else 7;
    }
    fn parse(comptime options: Options) u8 {
        return use(options.name);
    }
    pub fn start() u8 {
        return parse(.{ .name = get() }) + parse(.{});
    }
}.start, 49 };

pub const case_4920 = .{ struct {
    const Range = struct { start: usize, end: usize };
    const Point = struct { is_break: bool };
    const Iterator = struct {
        i: usize,
        limit: usize,
        stop: usize,
        fn nextCodePoint(self: *Iterator) ?Point {
            if (self.i == self.limit) return null;
            self.i += 1;
            return .{ .is_break = self.i == self.stop };
        }
        fn next(self: *Iterator) ?Range {
            const start = self.i;
            return while (self.nextCodePoint()) |result| {
                if (result.is_break) break .{ .start = start, .end = self.i };
            } else null;
        }
    };
    pub fn run() u8 {
        var it = Iterator{ .i = 2, .limit = 2, .stop = 3 };
        if (it.next() != null or it.i != 2) return 1;
        it.limit = 8;
        const a = it.next() orelse return 2;
        if (a.start != 2 or a.end != 3 or it.i != 3) return 3;
        it.stop = 6;
        const b = it.next() orelse return 4;
        if (b.start != 3 or b.end != 6 or it.i != 6) return 5;
        if (it.next() != null or it.i != 8) return 6;
        return 0;
    }
}.run, 0 };

pub const case_4921 = .{ struct {
    const R = extern struct { a: u8, b: void = {}, c: u0 = 0, pad: [0]u32 = .{}, e: [128]void = @splat({}), f: u16 };
    pub fn start() usize {
        var r: R = .{ .a = 1, .f = 3 };
        if (@sizeOf(R) != 8 or @alignOf(R) != 4) return 1;
        if (@offsetOf(R, "b") != 1 or @offsetOf(R, "c") != 1) return 2;
        if (@offsetOf(R, "pad") != 4 or @offsetOf(R, "f") != 4) return 3;
        if (@intFromPtr(&r.e) - @intFromPtr(&r) != 4) return 4;
        return r.e.len;
    }
}.start, 128 };

pub const case_4922 = .{ struct {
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
        const x: U = .init(&a);
        return x.other.*;
    }
}.start, 12 };

pub const case_4923 = .{ struct {
    fn take(a: *[2]u8) ?usize {
        var i: usize = 0;
        const p = for (a) |*v| {
            if (v.* != 0) break v;
            i += 1;
        } else return null;
        p.* = 0;
        return i;
    }
    pub fn start() usize {
        var a = [_]u8{ 0, 9 };
        const i = take(&a) orelse return 3;
        if (take(&a) != null) return 4;
        return i;
    }
}.start, 1 };

pub const case_4924 = .{ struct {
    const Item = union(enum) { left: u8, right: u8 };
    fn make(b: bool) Item {
        if (b) return .{ .left = 1 };
        return .{ .right = 2 };
    }
    fn size(item: anytype) u8 {
        if (@TypeOf(item) != Item) @compileError("wrong union");
        return @intCast(@tagName(item).len);
    }
    pub fn start() u8 {
        return size(make(true)) * 10 + size(make(false));
    }
}.start, 45 };

pub const case_4925 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const ExternBar = extern struct { handle: i32 };
            fn makeBar(t: i32) callconv(.c) ExternBar {
                return ExternBar{ .handle = t };
            }
        };
        const x = S.makeBar(10);
        if (x.handle != 10) unreachable;
        return 42;
    }
}.start, 42 };

pub const case_4926 = .{ struct {
    const n: u256 = 57896044618658097711785492504343957062677285876189161298189174095132401598506;
    pub fn start() u8 {
        if (@as(u8, @truncate(n)) != 42) return 1;
        if (n >> 255 != 1) return 2;
        return @truncate(n >> 138);
    }
}.start, 9 };

pub const case_4927 = .{ struct {
    var value: u8 = 42;
    fn get(n: u8) error{ Busy, Bad }!*u8 {
        if (n == 1) return error.Busy;
        if (n == 2) return error.Bad;
        return &value;
    }
    fn fail(e: anytype) noreturn {
        switch (e) {
            error.Bad => unreachable,
        }
    }
    fn read(n: u8) u8 {
        const p = get(n) catch |err| switch (err) {
            error.Busy => return 7,
            else => |other| fail(other),
        };
        return p.*;
    }
    pub fn start() u8 {
        return read(0);
    }
}.start, 42 };

pub const case_4928 = .{ struct {
    const Status = enum { disabled, allowed, expected };
    const Provider = union(enum) { bool: bool, delta: struct { delta: ?bool = null } };
    const Tokens = struct { full: ?Provider = null };
    fn tokens(options: Tokens) u8 {
        var full: Status = .disabled;
        var delta: Status = .allowed;
        full, delta = if (options.full) |f| switch (f) {
            .bool => |b| .{ if (b) .expected else .disabled, .disabled },
            .delta => |o| .{ .expected, if (o.delta orelse false) .expected else .disabled },
        } else .{ .disabled, .disabled };
        return @as(u8, @backingInt(full)) * 10 + @backingInt(delta);
    }
    pub fn start() u8 {
        return tokens(.{ .full = .{ .delta = .{ .delta = true } } }) + tokens(.{ .full = .{ .bool = true } });
    }
}.start, 42 };

pub const case_4929 = .{ struct {
    const Scope = struct { n: u8 };
    fn run(items: []const u8) u8 {
        var sum: u8 = 0;
        for (items) |v| {
            var local: Scope = undefined;
            if (v != 0) {
                local = .{ .n = v + 1 };
                sum += local.n;
            }
        }
        return sum;
    }
    pub fn start() u8 {
        return run(&.{ 1, 0, 39 });
    }
}.start, 42 };

pub const case_4930 = .{ struct {
    fn identity(x: f128) f128 {
        return x;
    }
    pub fn start() u8 {
        const n = comptime -identity(0x1.0000000000000000000000000001p0);
        return @intFromBool(n == -0x1.0000000000000000000000000001p0);
    }
}.start, 1 };

pub const case_4931 = .{ struct {
    fn read(x: u8) u8 {
        var obj = struct { n: u8 }{ .n = 3 };
        const p = &obj;
        const a, const b: u32 = switch (x) {
            1, 2 => pair: {
                inner: {
                    if (x == 1) break :inner;
                    p.n = 15;
                    if (x == 2) break :inner;
                }
                const m: usize = 4;
                break :pair .{ p.n, @intCast(m) };
            },
            else => .{ @as(u8, 7), 9 },
        };
        return a + @as(u8, @intCast(b));
    }
    pub fn start() u8 {
        return read(0) + read(1) + read(2);
    }
}.start, 42 };

pub const case_4932 = .{ struct {
    const View = struct { bytes: []u8 };
    const Parent = struct { dest: *anyopaque, interface: View };
    fn save(v: *View) void {
        const p: *Parent = @alignCast(@fieldParentPtr("interface", v));
        const out: *View = @ptrCast(@alignCast(p.dest));
        out.bytes = v.bytes;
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
        dispatch(&p.interface, save);
    }
}.start, 35 };

pub const case_4933 = .{ struct {
    pub fn start() u8 {
        const Node = struct { next: @TypeOf(@as(*const @This(), undefined), null) };
        var n: Node = .{ .next = null };
        _ = &n;
        return @intFromBool(n.next == null);
    }
}.start, 1 };

pub const case_4934 = .{ struct {
    pub fn start() u8 {
        const x: u8 = if (true) 9;
        return x;
    }
}.start, 9 };

pub const case_4935 = .{ struct {
    const R = struct {
        num: u32,
        flag: Flag,
        _: void align(@max(8, @alignOf(usize))) = {},
        const Flag = packed struct(u16) { n: u15, busy: bool };
        comptime {
            if (@alignOf(@This()) != 8) @compileError("alignment");
        }
        fn get() *R {
            return @ptrCast(&word);
        }
    };
    var word: usize = 11;
    pub fn start() u32 {
        const r = R.get();
        return r.num;
    }
}.start, 11 };

pub const case_4936 = .{ struct {
    const View = struct { bytes: []const u8 };
    fn pick(dest: []u8, src: View, copy: bool) usize {
        var used: usize = 1;
        const v = if (copy) blk: {
            const start = used;
            @memcpy(dest[used..][0..src.bytes.len], src.bytes);
            used += src.bytes.len;
            break :blk View{ .bytes = dest[start..used] };
        } else src;
        dest[1] = 10;
        return used + v.bytes[0];
    }
    pub fn entry() usize {
        var buf: [3]u8 = undefined;
        const view = View{ .bytes = "ab" };
        return pick(&buf, view, false) + pick(&buf, view, true);
    }
}.entry, 111 };

pub const case_4937 = .{ struct {
    fn count(v: anytype) usize {
        return @typeInfo(@TypeOf(v)).@"struct".field_names.len;
    }
    pub fn start() usize {
        const T = packed struct { flag: bool = false };
        return count(.{ .p = T{}, .n = 3 });
    }
}.start, 2 };

pub const case_4938 = .{ struct {
    const Entry = union(enum) { n: u32, no };
    const Row = struct { extra: ?[]const Entry = null };
    fn count(row: anytype) u8 {
        if (row.extra) |xs| return @intCast(xs.len);
        return 42;
    }
    fn visit(rows: []const Row) u8 {
        for (rows) |r| return count(r);
        return 2;
    }
    pub fn start() u8 {
        return visit(&.{.{}});
    }
}.start, 42 };

pub const case_4939 = .{ struct {
    const Item = struct { name: []const u8, count: usize, bytes: [16]u8 };
    const Other = struct { name: []const u8, count: usize, bytes: [16]u8 };
    pub fn start() usize {
        var a: [2]Item = undefined;
        a[1].count = 37;
        const p: [*]const u8 = @ptrCast(&a);
        return read(p, 2);
    }
    fn read(bytes: [*]const u8, n: usize) usize {
        const ptr: [*]const Item = @ptrCast(@alignCast(bytes));
        const items = ptr[0..n];
        return items[1].count + items.len;
    }
}.start, 39 };

pub const case_4940 = .{ struct {
    fn Entry(comptime T: type) type {
        return struct { value: T };
    }
    fn items(comptime T: type, bad: bool) error{Bad}![]Entry(T) {
        if (bad) return error.Bad;
        return &.{};
    }
    pub fn start() u8 {
        const xs = items(u8, false) catch return 1;
        if (xs.len != 0) return 2;
        _ = items(u8, true) catch return 42;
        return 3;
    }
}.start, 42 };

pub const case_4941 = .{ struct {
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
        saved = @intFromPtr(h.ctx);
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

pub const case_4942 = .{ struct {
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
        const alias = out;
        var local = [_]u8{42};
        alias[0].name = &local;
        return out[1].offset + bytes.len;
    }
}.start, 234 };

pub const case_4943 = .{ struct {
    fn member(x: u8) bool {
        return switch (x) {
            3...7 => true,
            else => false,
        };
    }
    fn bit(x: u8) u8 {
        return @intFromBool(member(x));
    }
    pub fn start() u8 {
        return bit(2) | bit(3) << 1 | bit(7) << 2 | bit(8) << 3;
    }
}.start, 6 };

pub const case_4944 = .{ struct {
    fn choose(comptime key: []const u8, x: u8) u8 {
        switch (key.len) {
            1 => switch (key[0]) {
                's' => return x,
                'd' => @compileError("bad key"),
                else => {},
            },
            else => {},
        }
        return 3;
    }
    pub fn answer() u8 {
        return choose("s", 36) + choose("", 1) + choose("x", 2);
    }
}.answer, 42 };

pub const case_4945 = .{ struct {
    fn take(n: u8) error{ ReadFailed, EndOfStream }!u8 {
        if (n == 0) return error.ReadFailed;
        return n;
    }
    fn read(n: u8) error{ ReadFailed, EndOfStream, Overflow }!u8 {
        const Byte = packed struct { bits: u7, more: bool };
        var byte: Byte = undefined;
        byte = @bitCast(try take(n));
        const extended: u8 = byte.bits;
        return extended;
    }
    pub fn probe() u8 {
        return read(0xab) catch 255;
    }
}.probe, 43 };

pub const case_4946 = .{ struct {
    var x: i32 = 7;
    pub fn start() i32 {
        return x;
    }
}.start, 7 };

pub const case_4947 = .{ struct {
    const Id = enum(u32) { first, second };
    const Out = extern struct { n: usize };
    const Callback = *align(1) const fn (Id, *Out) callconv(.c) usize;
    fn read(id: Id, out: *Out) callconv(.c) usize {
        return if (id == .second) out.n else 0;
    }
    pub fn start() usize {
        var out: Out = .{ .n = 37 };
        const ptr = @atomicLoad(?Callback, &slot, .unordered);
        if (ptr) |f| return f(.second, &out);
        return 19;
    }
    var slot: ?Callback = &read;
}.start, 37 };

pub const case_4948 = .{ struct {
    fn Box(T: type) type {
        return struct { result: T, tag: u8 };
    }
    fn work() error{ Stopped, Busy }!void {
        return error.Stopped;
    }
    fn make(tag: u8) Box(error{Stopped}!void) {
        var b: Box(error{Stopped}!void) = undefined;
        b.tag = tag;
        return b;
    }
    pub fn start() usize {
        const A = Box(@typeInfo(@TypeOf(work)).@"fn".return_type.?);
        if (A != Box(error{ Busy, Stopped }!void)) return 1;
        if (A == Box(error{Stopped}!void)) return 2;
        const b = make(38);
        return @sizeOf(A) + b.tag;
    }
}.start, 42 };

pub const case_4949 = .{ struct {
    pub fn start() u8 {
        return switch (@as(i129, 0)) {
            0 => 42,
            @intCast(-0x100000000000000000000000000000000)...-1, 1...0xffffffffffffffffffffffffffffffff - 1 => 1,
            else => 2,
        };
    }
}.start, 42 };

pub const case_4950 = .{ struct {
    fn f(x: u8) u8 {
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

pub const case_4951 = .{ struct {
    var v = @Vector(2, f32){ 13.0, 7.5 };
    fn swap() void {
        v = @Vector(2, f32){ v[1], v[0] };
    }
    pub fn start() u8 {
        const old = v;
        swap();
        if (v[0] != 7.5 or old[1] != 7.5 or v[1] != old[0]) return 0;
        return @intFromFloat(v[1]);
    }
}.start, 13 };

pub const case_4952 = .{ struct {
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    pub fn probe() u8 {
        const P = packed struct { empty: u0 };
        var p = P{ .empty = 0 };
        _ = &p;
        comptime check(p.empty == 0);
        return 42;
    }
}.probe, 42 };

pub const case_4953 = .{ struct {
    const h: f16 = 0x1.006p0;
    const cap = @max(@as(f32, 256.125), h);
    fn id(x: f32) f32 {
        return x;
    }
    fn check(x: i16, y: u8, raw: u16, z: f32) u8 {
        var stored: f16 = @bitCast(raw);
        stored = -stored;
        if (@as(u16, @bitCast(stored)) != 0xfd23 or @as(u16, @bitCast(@abs(stored))) != raw) return 1;
        const floor = comptime @min(id(2), h);
        const bounded = @min(@max(x, y), 300);
        if (@TypeOf(cap) != f32 or @TypeOf(floor) != f32 or @TypeOf(bounded) != u9) return 2;
        if (@max(z, floor, h) != 1.001953125) return 3;
        if (@min(@max(z, bounded, floor, h), cap) != 256.125) return 4;
        if (@max(@as(f32, 2), stored) != 2) return 5;
        return 42;
    }
    pub fn start() u8 {
        return check(32000, 255, 0x7d23, -1);
    }
}.start, 42 };

pub const case_4954 = .{ struct {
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
        pub const b: R = .{ .n = 4, .name = "abc" };
    };
}.start, 137 };

pub const case_4955 = .{ struct {
    const Current = Record("B");
    const Empty = Inner(7, "");
    fn Record(comptime name: ?[]const u8) type {
        return Inner(7, name);
    }
    fn Inner(comptime fallback: u8, comptime name: ?[]const u8) type {
        return struct {
            fn read() u8 {
                if (name) |bytes| return if (bytes.len == 0) 3 else bytes[0];
                return fallback;
            }
        };
    }
    pub fn start() u8 {
        if (Record(null).read() != 7 or Empty.read() != 3) return 1;
        return Current.read();
    }
}.start, 66 };

pub const case_4956 = .{ struct {
    fn two(x: u8) u8 {
        return x * 3;
    }
    fn one(x: u8) u8 {
        return x + 2;
    }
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
    const R = struct { ops: *const T };
    const T = struct { call: *const fn (u8) u8 = one };
}.start, 21 };

pub const case_4957 = .{ struct {
    inline fn divide(comptime T: type, a: T, b: T) T {
        return @divFloor(a, b);
    }
    fn check(comptime T: type, comptime a: T, comptime b: T) bool {
        const q = comptime divide(T, a, b);
        const r = divide(T, a, b);
        return q[0] == -3 and q[1] == 2 and r[0] == -3 and r[1] == 2;
    }
    pub fn start() u8 {
        if (!check(@Vector(2, i32), .{ -7, 7 }, .{ 3, 3 })) return 1;
        if (!check(@Vector(2, i160), .{ -7 << 140, 7 }, .{ 3 << 140, 3 })) return 2;
        return 42;
    }
}.start, 42 };

pub const case_4958 = .{ struct {
    const E = error{Invalid};
    fn Box(comptime T: type) type {
        return struct {
            x: T,
            pub fn make(value: T) E!Box(T) {
                if (value == 0) return error.Invalid;
                return .{ .x = value };
            }
        };
    }
    pub fn start() u8 {
        const a = Box(u8).make(42) catch return 0;
        return a.x;
    }
}.start, 42 };

pub const case_4959 = .{ struct {
    const Counter = struct {
        value: u32,
        fn bump(self: *Counter) void {
            self.value += 2;
        }
    };
    fn edit(ctx: *anyopaque) void {
        @as(*Counter, @ptrCast(@alignCast(ctx))).bump();
    }
    pub fn start() u8 {
        var counter = Counter{ .value = 40 };
        edit(&counter);
        return @intCast(counter.value);
    }
}.start, 42 };

pub const case_4960 = .{ struct {
    const State = struct { n: u32 };
    inline fn size() usize {
        comptime {
            var state: State = undefined;
            state.n = 2;
            const a = @sizeOf([state.n]u16);
            state.n = 7;
            const b = @sizeOf([state.n]u32);
            state.n = 10;
            return a + b + @sizeOf([state.n]u8);
        }
    }
    pub fn start() usize {
        return size();
    }
}.start, 42 };

pub const case_4961 = .{ struct {
    const Context = struct { vec: [1][]u8 };
    fn write(c: *Context, bytes: []u8) void {
        c.vec[0] = bytes[1..];
        c.vec[0][0] = 42;
    }
    pub fn start() u8 {
        var c: Context = undefined;
        var bytes = [_]u8{ 1, 2 };
        write(&c, &bytes);
        return bytes[1];
    }
}.start, 42 };

pub const case_4962 = .{ struct {
    const R = struct { buf: [4]u8 = undefined, n: u8 = 3, required: u8 };
    fn read(comptime T: type, x: u8) u8 {
        const info = @typeInfo(T).@"struct";
        if (info.field_attrs[2].default_value_ptr != null) return 1;
        if (info.field_attrs[0].default_value_ptr) |ptr| {
            const A = info.field_types[0];
            var buf = @as(*align(1) const A, @ptrCast(ptr)).*;
            buf[2] = x;
            if (info.field_attrs[1].default_value_ptr) |scalar| {
                const N = info.field_types[1];
                return buf[2] + @as(*align(1) const N, @ptrCast(scalar)).*;
            }
        }
        return 2;
    }
    pub fn start() u8 {
        return read(R, 39);
    }
}.start, 42 };

pub const case_4963 = .{ struct {
    pub fn start() u8 {
        const A = struct { x: u8 = 7 };
        const B = struct { x: u8 = 7 };
        const R = struct { values: [2]A, comptime tag: A = A{}, other: B };
        const r = R{ .values = .{ .{}, .{ .x = 21 } }, .other = .{}, .tag = A{ .x = 7 } };
        if (@sizeOf(R) != 3) return 0;
        return r.values[0].x + r.values[1].x + r.tag.x + r.other.x;
    }
}.start, 42 };

pub const case_4964 = .{ struct {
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
    fn one(x: u8) u8 {
        return x + 2;
    }
    fn two(x: u8) u8 {
        return x * 3;
    }
}.start, 21 };

pub const case_4965 = .{ struct {
    const E = enum(u8) { short = 9, x = 3, _ };
    fn lookup(n: u8) ?[:0]const u8 {
        const info = @typeInfo(E).@"enum";
        return inline for (info.field_names, info.field_values) |name, value| {
            if (n == value) break name;
        } else null;
    }
    pub fn start() u8 {
        const name = lookup(9) orelse return 42;
        return name[0] + @as(u8, @intCast(name.len));
    }
}.start, 120 };

pub const case_4966 = .{ struct {
    const Options = struct { reverse: bool = false };
    fn Box(comptime n: u16) type {
        return packed struct(Word) {
            const Word = @Int(.unsigned, n);
            mask: Word,
            fn bit(i: u7) Word {
                return @as(Word, 1) << i;
            }
            fn set(self: *@This(), i: u7) void {
                self.mask = bit(i);
            }
            fn iterator(self: *const @This(), comptime options: Options) Iterator(options) {
                return .{ .bits = self.mask };
            }
            fn Iterator(comptime options: Options) type {
                return Inner(options.reverse);
            }
            fn Inner(comptime reverse: bool) type {
                return struct {
                    bits: Word,
                    fn read(self: *const @This()) u8 {
                        return if (reverse) @bitSizeOf(Word) - @clz(self.bits) else @ctz(self.bits);
                    }
                };
            }
        };
    }
    pub fn start() u8 {
        var a: Box(127) = .{ .mask = 3 };
        a.set(119);
        var it = a.iterator(.{ .reverse = true });
        return it.read();
    }
}.start, 120 };

pub const case_4967 = .{ struct {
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
                return u16;
            }
        };
        return width(A{}, 300) + width(B{}, 300);
    }
}.start, 25 };

pub const case_4968 = .{ struct {
    pub fn start() u8 {
        const A = struct {
            x: u8,
            const item: @This() = .{ .x = 7 };
        };
        const B = struct {
            x: u8,
            const item: ?@This() = .{ .x = 5 };
            fn make() *const @This() {
                return &.{ .x = 31 };
            }
        };
        const a: A = .item;
        const b: ?B = .item;
        const c: *const B = .make();
        return a.x + b.?.x + c.x;
    }
}.start, 43 };

pub const case_4969 = .{ struct {
    fn f(x: u24) u24 {
        return @addWithOverflow(x, 0xffffff)[0];
    }
    pub fn start() u32 {
        return f(1);
    }
}.start, 0 };

pub const case_4970 = .{ struct {
    fn bump(p: *u32) void {
        p.* += 1;
    }
    fn count() u32 {
        var a: [4]u32 = @splat(0);
        for (&a) |*p| bump(p);
        return a[0] + a[3];
    }
    pub fn start() u32 {
        return comptime count();
    }
}.start, 2 };

pub const case_4971 = .{ struct {
    var item = Item{ .name = "za" };
    const Item = struct { name: []const u8 };
    const alias = &item;
    pub fn start() u8 {
        const old = alias.name[1];
        alias.name = "B";
        return old + alias.name[0];
    }
}.start, 163 };

pub const case_4972 = .{ struct {
    const Ns = struct {
        const Elem = struct { a: u32, b: u8 align(8), c: u8 };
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
}.start, 20 };

pub const case_4973 = .{ struct {
    fn swap(comptime T: type, a: *T, b: *T) void {
        const tmp = a.*;
        a.* = b.*;
        b.* = tmp;
    }
    fn run(a: []u8, b: []u8) u8 {
        var x = a;
        var y = b;
        swap([]u8, &x, &y);
        if (x.len != 1 or y[0] != 1) return 0;
        return x[0] + @as(u8, @intCast(y.len));
    }
    pub fn start() u8 {
        var a = [_]u8{ 1, 2 };
        var b = [_]u8{40};
        return run(&a, &b);
    }
}.start, 42 };

pub const case_4974 = .{ struct {
    const Options = struct { x: u8, y: u16, z: usize };
    const Flags = @Struct(.@"packed", null, @typeInfo(Options).@"struct".field_names, &@splat(bool), &@splat(.{ .default_value_ptr = &false }));
    const Result = struct { flags: Flags, value: u8 };
    noinline fn make(b: bool) Result {
        if (!b) return .{ .flags = .{}, .value = 2 };
        var flags: Flags = .{};
        flags.y = b;
        return .{ .flags = flags, .value = 40 };
    }
    pub fn start() u8 {
        const a = make(false);
        const b = make(true);
        if (a.flags.y or !b.flags.y or b.flags.x or b.flags.z) return 1;
        return a.value + b.value;
    }
}.start, 42 };

pub const case_4975 = .{ struct {
    fn write(comptime T: type, out: *T, n: T) void {
        out.* = n;
    }
    fn read(comptime T: type, ptr: *const T) T {
        return ptr.*;
    }
    pub fn start() u8 {
        var a: i14 = 0;
        var b: u9 = 0;
        write(i14, &a, -8192);
        write(u9, &b, 511);
        if (read(i14, &a) != -8192) return 1;
        if (read(u9, &b) != 511) return 2;
        return 42;
    }
}.start, 42 };

pub const case_4976 = .{ struct {
    fn check(e: error{A}, comptime code: u32) void {
        if (@intFromError(e) != code) @compileError("wrong");
    }
    pub fn start() u8 {
        check(error.A, @intFromError(error.A));
        return 42;
    }
}.start, 42 };

pub const case_4977 = .{ struct {
    const P = union(enum) { inc: u8, dec: u16, small: u12, other };
    fn op(comptime T: type) type {
        const Error = error{ Bad, Worse };
        return *const fn (u8) Error!T;
    }
    fn Map(comptime V: type) type {
        return struct {
            kvs: *const KVs = &empty,
            const Self = @This();
            const KVs = struct { values: [*]const V, len: u32 };
            const vals = [0]V{};
            const empty = KVs{ .values = &vals, .len = 0 };
            inline fn init(comptime list: anytype) Self {
                comptime {
                    var s: Self = .{};
                    var v: [list.len]V = undefined;
                    for (list, 0..) |x, i| v[i] = x[1];
                    const f = v;
                    s.kvs = &.{ .values = &f, .len = @intCast(list.len) };
                    return s;
                }
            }
            fn get(s: Self, i: u32) ?V {
                if (i >= s.kvs.len) return null;
                return s.kvs.values[i];
            }
        };
    }
    inline fn map(comptime T: type) Map(op(T)) {
        comptime {
            const info = @typeInfo(T).@"union";
            var rows: [info.field_names.len - 1]struct { []const u8, op(T) } = undefined;
            var i: usize = 0;
            for (info.field_names, info.field_types) |name, F| {
                if (F == void) continue;
                rows[i] = .{ name, struct {
                    fn parse(x: u8) !T {
                        if (x == 0) return error.Bad;
                        if (x == 1) return error.Worse;
                        return @unionInit(T, name, @as(F, x) * 2);
                    }
                }.parse };
                i += 1;
            }
            return .init(rows);
        }
    }
    pub fn start() u8 {
        const f = map(P).get(0) orelse return 0;
        const g = map(P).get(1) orelse return 1;
        const h = map(P).get(2) orelse return 2;
        if (map(P).get(3) != null) return 2;
        if ((h(20) catch return 9).small != 40) return 9;
        if (f(1)) |_| return 3 else |e| if (e != error.Worse) return 4;
        if (g(0)) |_| return 5 else |e| if (e != error.Bad) return 6;
        const a = f(10) catch return 7;
        const b = g(11) catch return 8;
        return a.inc + @as(u8, @intCast(b.dec));
    }
}.start, 42 };

pub const case_4978 = .{ struct {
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
        items[0].bytes = bytes;
        return items[0].bytes.len;
    }
}.start, 2 };

pub const case_4979 = .{ struct {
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
        if (!same(sum, 180288085365792623645017427730) or !same(diff, 85070591640090573182947340035433338998)) return 1;
        if ((comptime add(T, 90144042682896311822508713865, 90144042682896311822508713865)) != 180288085365792623645017427730) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(i127, 90144042682896311822508713865, 85070591730234615865843651857942052863, 90144042682896311822508713865);
    }
}.start, 42 };

pub const case_4980 = .{ struct {
    fn clear(p: *void) void {
        p.* = {};
    }
    pub fn start() u8 {
        var desc: if (@sizeOf(usize) == 4) u32 else void = undefined;
        clear(&desc);
        desc = {};
        if (desc != {}) return 1;
        return 42;
    }
}.start, 42 };

pub const case_4981 = .{ struct {
    fn width(comptime x: anytype) u8 {
        return @bitSizeOf(@TypeOf(x));
    }
    fn pass(comptime x: u8) u8 {
        return width(x);
    }
    pub fn start() u8 {
        return width(@as(i1, undefined)) + width(@as(u1, undefined)) + pass(undefined);
    }
}.start, 10 };

pub const case_4982 = .{ struct {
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
        link(&a, &b);
        const n = a.next.?.value;
        link(&a, null);
        return if (a.next == null) n else 0;
    }
}.start, 17 };

pub const case_4983 = .{ struct {
    const Ops = struct { read: *const fn (?*anyopaque, *const Name) Error!Result };
    const Handle = struct { ctx: ?*anyopaque, ops: *const Ops };
    const Error = error{ Bad, Other };
    const Result = struct { value: u32 };
    const Reader = struct { bytes: []u8 };
    const Name = struct {
        bytes: [2]u8,
        fn read(n: *const Name, h: Handle) Error!Result {
            return h.ops.read(h.ctx, n);
        }
    };
    fn make(p: *anyopaque) Handle {
        return .{ .ctx = p, .ops = &.{ .read = read } };
    }
    pub fn start() u32 {
        var saved: usize = 0;
        return invoke(&saved);
    }
    fn invoke(p: *anyopaque) u32 {
        return run(make(p));
    }
    fn run(h: Handle) u32 {
        var bytes = [_]u8{ 7, 42 };
        var reader = Reader{ .bytes = &bytes };
        return parse(h, &reader);
    }
    inline fn parse(h: Handle, r: *Reader) u32 {
        return relay(h, r.bytes);
    }
    var leaked: usize = 0;
    fn relay(h: Handle, bytes: []const u8) u32 {
        const n = Name{ .bytes = .{ bytes[0], bytes[1] } };
        const result = n.read(h) catch return 0;
        return result.value;
    }
    fn read(ctx: ?*anyopaque, n: *const Name) Error!Result {
        _ = ctx;
        return .{ .value = n.bytes[1] };
    }
}.start, 42 };

pub const case_4984 = .{ struct {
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
        const value = run(3) catch 6;
        return log * 10 + value;
    }
}.start, 591 };

pub const case_4985 = .{ struct {
    fn pick(p: ?[]const u8, n: usize) ?[]const u8 {
        const path: ?[]const u8 = blk: {
            if (p) |q| if (q.len > 3) break :blk q;
            if (p) |q| if (q.len == 1) break :blk q;
            break :blk null;
        };
        return if (n < 90) path else null;
    }
    pub fn start() u8 {
        const a = pick("0123", 7) orelse return 1;
        if (pick(null, 1) != null) return 2;
        return @intCast(a.len + 38);
    }
}.start, 42 };

pub const case_4986 = .{ struct {
    const builtin = @import("builtin");
    const T = struct { call: *const fn (u8) u8 };
    const R = struct { ops: *const T };
    fn make() R {
        return .{ .ops = &.{ .call = switch (os) {
            .windows => wrong,
            else => selected,
        } } };
    }
    fn wrong(_: i8) u8 {
        return 0;
    }
    fn add(x: u8) u8 {
        return x + 2;
    }
    fn mul(x: u8) u8 {
        return x * 3;
    }
    pub fn start() u8 {
        return make().ops.call(5);
    }
    const os = builtin.os.tag;
    const selected = add;
}.start, 7 };

pub const case_4987 = .{ struct {
    const U = union(enum) { a: u32, b: u8 };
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
        s.write(S{ .sel = &.{ .{ .a = 20 }, .{ .b = 10 } }, .n = 5 }) catch return 1;
        s.write(S{ .n = 7 }) catch return 2;
        return s.total;
    }
}.start, 42 };

pub const case_4988 = .{ struct {
    pub fn start() u8 {
        const v: error{Bad} = undefined;
        _ = &v;
        return 42;
    }
}.start, 42 };

pub const case_4989 = .{ struct {
    pub fn start() u8 {
        return write(1);
    }
    fn write(i: usize) u8 {
        var v = @Vector(3, u8){ 3, 5, 7 };
        var a = [3]u8{ 1, 2, 3 };
        a[i] = 9;
        v[1] = a[1];
        return v[1] + @as(u8, @intCast(i));
    }
}.start, 10 };

pub const case_4990 = .{ struct {
    const Node = struct { id: u8 };
    const global = Node{ .id = 42 };
    const Result = struct { node: *const Node };
    fn choose(node: *const Node) ?Result {
        if (node.id == 0) return null;
        return .{ .node = &global };
    }
    fn run(n: u8) !?Result {
        const node = Node{ .id = n };
        return choose(&node);
    }
    pub fn start() u8 {
        return (run(7) catch unreachable).?.node.id;
    }
}.start, 42 };

pub const case_4991 = .{ struct {
    fn walk(n: u8) !void {
        if (n >= 2) return try walk(n - 2);
        if (n == 1) return error.Odd;
    }
    pub fn start() u8 {
        walk(5) catch |e| return if (e == error.Odd) 1 else 2;
        return 0;
    }
}.start, 1 };

pub const case_4992 = .{ struct {
    const Handler = struct {
        n: u8,
        pub fn stop(h: *Handler, give: bool) ?void {
            if (give) h.n += 1 else return null;
        }
        pub fn count(h: *Handler, give: bool) ?u8 {
            return if (give) h.n else null;
        }
    };
    fn Returned(comptime name: []const u8) type {
        const R = @typeInfo(@TypeOf(@field(Handler, name))).@"fn".return_type.?;
        return switch (@typeInfo(R)) {
            .error_union => R,
            else => error{}!R,
        };
    }
    fn call(h: *Handler, comptime name: []const u8, give: bool) Returned(name) {
        return @call(.auto, @field(Handler, name), .{ h, give });
    }
    pub fn start() u8 {
        var h: Handler = .{ .n = 19 };
        const a = call(&h, "stop", true) catch |e| switch (e) {};
        const b = call(&h, "stop", false) catch |e| switch (e) {};
        const c = call(&h, "count", true) catch |e| switch (e) {};
        const d = call(&h, "count", false) catch |e| switch (e) {};
        return @as(u8, if (a != null) 20 else 0) + @as(u8, if (b == null) 2 else 0) + (c orelse 0) + (d orelse 0);
    }
}.start, 42 };

pub const case_4993 = .{ struct {
    fn top(x: u32) !void {
        if (x == 0) return error.A;
        if (x == 2) return error.B;
        if (x == 9) return error.C;
        const result = top(x - 1);
        result catch |err| return err;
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
}.start, 1122 };

pub const case_4994 = .{ struct {
    const E = enum { x, y };
    fn n(comptime T: type) usize {
        return @sizeOf(T);
    }
    pub fn start() u32 {
        var r: ?u32 = 1;
        _ = &r;
        const v = .{ .b = r, .a = @as(u8, 1) };
        return comptime n(@TypeOf(v));
    }
}.start, 8 };

pub const case_4995 = .{ struct {
    const Child = struct {
        bytes: []u8,
        pub const init: Child = .{ .bytes = &.{} };
    };
    const disabled = false;
    const Parent = struct {
        child: if (disabled) void else Child = if (disabled) {} else .init,
        x: u8,
    };
    pub fn start() u8 {
        var bytes = [_]u8{26};
        var p: Parent = .{ .child = .{ .bytes = &bytes }, .x = 16 };
        return snapshot(&p);
    }
    fn snapshot(p: anytype) u8 {
        return consume(p.*);
    }
    fn consume(copy: anytype) u8 {
        return copy.x + copy.child.bytes[0];
    }
}.start, 42 };

pub const case_4996 = .{ struct {
    pub fn start() u8 {
        return 1;
    }
    comptime {
        var x: extern struct { h: u8, a: [3:7]u16 = @splat(513), t: u8 } = .{ .h = 9, .t = 27 };
        x.a[1] = 33;
        if (x.h != 9 or x.a[0] != 513 or x.a[1] != 33 or x.a[2] != 513 or x.a[3] != 7 or x.t != 27) unreachable;
    }
}.start, 1 };

pub const case_4997 = .{ struct {
    const Flags = packed struct {
        a: u3,
        b: u4,
        const Tag = @typeInfo(Flags).@"struct".backing_integer.?;
        fn bits(f: Flags) u8 {
            const int: Tag = @bitCast(f);
            return int;
        }
    };
    pub fn start() u8 {
        const f = Flags{ .a = 2, .b = 5 };
        return f.bits();
    }
}.start, 42 };

pub const case_4998 = .{ struct {
    const Item = union(enum) { empty, number: u8 };
    pub fn start() u8 {
        var values = [_]Item{ .{ .number = 19 }, .empty, .{ .number = 23 } };
        const items: []Item = &values;
        return read(items);
    }
    var saved: usize = 0;
    fn read(items: anytype) u8 {
        saved = @intFromPtr(items.ptr);
        return @intFromBool(saved == @intFromPtr(&items[0]));
    }
}.start, 1 };

pub const case_4999 = .{ struct {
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
        return comptime check();
    }
}.start, 42 };

pub const case_5000 = .{ struct {
    const Item = struct { n: u8 };
    fn set(p: *Item) void {
        p.n = 42;
    }
    fn pass(args: anytype) void {
        set(@field(args, "0"));
    }
    pub fn start() u8 {
        var item = Item{ .n = 7 };
        const p: ?*Item = &item;
        pass(.{p.?});
        return item.n;
    }
}.start, 42 };

pub const case_5001 = .{ struct {
    const Cell = struct { n: u8 };
    var cell = Cell{ .n = 5 };
    const View = struct { ptr: *Cell };
    fn view() View {
        return .{ .ptr = &cell };
    }
    pub fn start() u8 {
        const v = comptime view();
        const p = v.ptr;
        p.n += 4;
        return cell.n;
    }
}.start, 9 };

pub const case_5002 = .{ struct {
    fn set(out: anytype) void {
        out.* = "A";
    }
    fn make(T: type) error{Bad}!T {
        var r: T = undefined;
        set(&@field(r, "text"));
        return r;
    }
    pub fn start() u8 {
        inline for (.{ []const u8, [:0]const u8 }, 0..) |String, i| {
            const R = struct { text: String };
            const r = make(R) catch return 1;
            if (@TypeOf(r.text) != String) return 2 + i;
            if (r.text[0] != 'A') return 4;
        }
        return 42;
    }
}.start, 42 };

pub const case_5003 = .{ struct {
    const P = packed struct { x: u7 };
    pub fn start() u8 {
        const p: P = @bitCast(@as(u7, 71));
        return @as(u7, @bitCast(p));
    }
}.start, 71 };

pub const case_5004 = .{ struct {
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
        return Table(true).width();
    }
}.start, 4 };

pub const case_5005 = .{ struct {
    pub fn start() u8 {
        const Item = struct { x: u8 };
        const Batch = struct { items: [3]Item, view: []const Item };
        const b = Batch{ .items = undefined, .view = &.{Item{ .x = 7 }} };
        return @sizeOf(Batch) + @as(u8, @intCast(b.view[0].x));
    }
}.start, 31 };

pub const case_5006 = .{ struct {
    fn fill(comptime T: type) T {
        var value: T = undefined;
        const info = @typeInfo(T).@"struct";
        inline for (info.field_names, info.field_types, info.field_attrs) |name, F, attr| {
            if (!attr.@"comptime") @field(value, name) = @as(F, @sizeOf(F));
        }
        return value;
    }
    pub fn start() u8 {
        const Input = struct { R: type };
        const inputs = [_]Input{
            .{ .R = struct { a: u8, b: u16 } },
            .{ .R = struct { a: u32, b: u8 } },
        };
        var sum: u8 = 0;
        inline for (inputs) |input| {
            const r = fill(input.R);
            sum += @intCast(r.a * 10 + r.b);
        }
        return sum;
    }
}.start, 53 };

pub const case_5007 = .{ struct {
    pub fn main() u8 {
        return check(42);
    }
    fn check(a: usize) u8 {
        return @truncate(a);
    }
}.main, 42 };

pub const case_5008 = .{ struct {
    fn Fields(comptime T: type) type {
        var fields: [3]type = undefined;
        fields[0] = ?u8;
        fields[1] = ?u8;
        fields[2] = ?T;
        return @Tuple(&fields);
    }
    pub fn start() u8 {
        var row: Fields([]const u8) = undefined;
        row[0] = 2;
        row[1] = null;
        row[2] = null;
        const slot = &row[2];
        if (slot.* != null) return 1;
        slot.* = "(";
        if (row[1] != null) return 3;
        return row[0].? + row[2].?[0];
    }
}.start, 42 };

pub const case_5009 = .{ struct {
    const Types = struct {
        const E = enum { a, b };
    };
    const U = union(enum) { one: Types.E, two: Types.E, none };
    fn read(u: U) ?Types.E {
        return switch (u) {
            .one, .two => |e| e,
            .none => null,
        };
    }
    pub fn start() u8 {
        if (read(.{ .one = .a }).? != .a or read(.{ .two = .b }).? != .b) return 1;
        return 42;
    }
}.start, 42 };

pub const case_5010 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            const Value = T;
            fn length(x: Value) usize {
                return x.len;
            }
        };
    }
    pub fn run() u8 {
        return @intCast(Box([]const u8).length("hello"));
    }
}.run, 5 };

pub const case_5011 = .{ struct {
    const P = packed struct {
        low: u60,
        part: packed union { raw: u8, signed: i8 },
        hi: u4,
    };
    fn pick(p: P) u32 {
        return switch (p) {
            .{ .low = 3, .part = .{ .signed = -1 }, .hi = 1 } => |x| x.hi,
            P{ .low = 3, .part = .{ .raw = 255 }, .hi = 9 } => |x| x.hi,
            else => 4,
        };
    }
    pub fn answer() u32 {
        const a = pick(.{ .low = 3, .part = .{ .raw = 255 }, .hi = 1 });
        const b = pick(.{ .low = 3, .part = .{ .signed = -1 }, .hi = 9 });
        const c = pick(.{ .low = 3, .part = .{ .raw = 15 }, .hi = 9 });
        const d = pick(.{ .low = 4, .part = .{ .raw = 255 }, .hi = 9 });
        return 1000 * a + 100 * b + 10 * c + d;
    }
}.answer, 1944 };

pub const case_5012 = .{ struct {
    const Src = error{ C, B };
    fn narrow(x: Src!u8) error{B}!u8 {
        return @errorCast(x);
    }
    pub fn start() u8 {
        return narrow(error.B) catch 42;
    }
}.start, 42 };

pub const case_5013 = .{ struct {
    const S = struct { x: u8 = @sizeOf(T) };
    const T = struct { y: u8 = @sizeOf(S) };
    pub fn main() u8 {
        const v: S = undefined;
        _ = v;
        return 0;
    }
}.main, 0 };

pub const case_5014 = .{ struct {
    pub fn main() u8 {
        var a = [3]u24{ 0x010203, 0x040506, 0xff0000 };
        const v: @Vector(3, u24) = a;
        a[2] = 0;
        const b: [3]i32 = v;
        if (b[0] != 0x010203 or b[1] != 0x040506 or b[2] != 0xff0000) return 1;
        const small: @Vector(3, i4) = [3]u3{ 7, 0, 5 };
        if (small[0] != 7 or small[2] != 5) return 2;
        return 42;
    }
}.main, 42 };

pub const case_5015 = .{ struct {
    const P = union(enum) { inc: u8, other };
    fn op(comptime T: type) type {
        const Error = error{Bad};
        return *const fn (u8) Error!T;
    }
    fn get(comptime T: type) u8 {
        const r: struct { u8, op(T) } = .{ 1, parse };
        return (r[1](41) catch return 0).inc + r[0];
    }
    pub fn start() u8 {
        return get(P);
    }
    fn parse(x: u8) !P {
        if (x == 0) return error.Bad;
        return .{ .inc = x };
    }
}.start, 42 };

pub const case_5016 = .{ struct {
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
        saved = @intFromPtr(p.ptr);
        return null;
    }
}.start, 42 };

pub const case_5017 = .{ struct {
    fn run(x: u8) u8 {
        var n: u8 = 3;
        again: switch (x) {
            0 => {
                n += 4;
                continue :again 1;
            },
            1 => return n * 5,
            else => {
                n += 2;
            },
        }
        return n + 2;
    }
    pub fn start() u8 {
        return run(0) + run(9);
    }
}.start, 42 };

pub const case_5018 = .{ struct {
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
    fn change(v: Value) u8 {
        var copy = v;
        copy = Value{ .object = 12 };
        return @intFromBool(v == .array and copy == .object);
    }
    pub fn start() u8 {
        var a = A.init();
        a.put(Value{ .array = A.init() });
        return change(a.pop().?);
    }
}.start, 1 };

pub const case_5019 = .{ struct {
    const Tag = enum(i16) { low = -7, high = 97 };
    const Bits = packed struct(i16) { raw: u16 };
    fn read(n: i8) u16 {
        const tag: Tag = @fromBackingInt(n);
        const bits: Bits = @fromBackingInt(@backingInt(tag));
        return bits.raw;
    }
    pub fn start() u16 {
        return read(-7);
    }
}.start, 65529 };

pub const case_5020 = .{ struct {
    const Pair = struct { x: u8, y: u8 };
    fn pick(left: bool) u8 {
        var pair = Pair{ .x = 1, .y = 2 };
        const value = if (left) blk: {
            pair.x = 7;
            break :blk pair.x;
        } else blk: {
            pair.y = 13;
            break :blk pair.y;
        };
        return value + pair.x + pair.y;
    }
    pub fn start() u8 {
        return pick(true) + pick(false);
    }
}.start, 43 };

pub const case_5021 = .{ struct {
    fn View(comptime T: type) type {
        return struct {
            const width = @max(2, @sizeOf(T));
            fn size() usize {
                return width;
            }
        };
    }
    pub fn start() usize {
        const Item = struct { n: u32 align(4) };
        return View(Item).size();
    }
}.start, 4 };

pub const case_5022 = .{ struct {
    const Outer = struct {
        const Version = enum(u32) {
            first = 17,
            last = 42,
            _,
            const latest = Version.last;
        };
        const Item = union {
            version: Version,
            empty: void,
            fn get() u8 {
                return @intCast(@backingInt(Version.latest));
            }
        };
    };
    pub fn start() u8 {
        return Outer.Item.get();
    }
}.start, 42 };

pub const case_5023 = .{ struct {
    const Table = struct {
        keys: [*]const []const u8,
        fn read(self: Table, i: usize) u8 {
            return self.keys[i][0];
        }
    };
    const table: Table = blk: {
        var tmp: [2][]const u8 = undefined;
        tmp[0] = "!";
        tmp[1] = "\t";
        const keys = tmp;
        break :blk .{ .keys = &keys };
    };
    fn read(i: usize) u8 {
        return table.read(i);
    }
    pub fn start() u8 {
        return comptime read(0) + read(1);
    }
}.start, 42 };

pub const case_5024 = .{ struct {
    const T = struct { data: [4294967295]u8 };
    pub fn start() usize {
        return @sizeOf(T);
    }
}.start, 4294967295 };

pub const case_5025 = .{ struct {
    const Index = enum(u32) { _ };
    const State = struct {
        index: Index = undefined,
        target: union(enum) { none, jump: Index } = undefined,
        n: u32,
    };
    pub fn start() u32 {
        const a: State = .{ .n = 2 };
        const b: State = .{ .n = 1, .index = @fromBackingInt(10), .target = .{ .jump = @fromBackingInt(29) } };
        return a.n + b.n + @backingInt(b.index) + @backingInt(b.target.jump);
    }
}.start, 42 };

pub const case_5026 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            pub const Row = struct { n: T };
        };
    }
    const Options = struct { Schema: type };
    fn Page(comptime opts: Options) type {
        return struct {
            pub fn read() !struct { row: opts.Schema.Row } {
                return .{ .row = .{ .n = 6 } };
            }
        };
    }
    const Rows = Table(u8);
    const A = Page(.{ .Schema = Rows });
    pub fn start() u8 {
        const a = A.read() catch unreachable;
        return a.row.n;
    }
}.start, 6 };

pub const case_5027 = .{ struct {
    const R = enum(u4) { rax, rsi, rdi, r8, r9 };
    fn count(comptime regs: []const R) usize {
        comptime {
            var n: usize = 0;
            for (regs) |r| {
                if (r == .r8 or r == .rdi) n += 1;
            }
            return n;
        }
    }
    const Row = struct { a: []const R = &.{}, b: []const R = &.{} };
    const rows = [_]Row{ .{ .a = &.{ .r8, .rdi, .rax } }, .{ .b = &.{.rdi} }, .{} };
    fn table(comptime field: []const u8) [3]usize {
        var t: [3]usize = undefined;
        for (rows, 0..) |e, i| t[i] = count(@field(e, field));
        return t;
    }
    const as = table("a");
    pub fn start() u8 {
        return @intCast(as[0] * 20 + as[1] + as[2] + 2);
    }
}.start, 42 };

pub const case_5028 = .{ struct {
    pub fn start() u8 {
        var x: u8 = 12;
        var p: [*c]u8 = null;
        if (p != null) return 1;
        p = &x;
        p[0] = 42;
        p = @ptrFromInt(0);
        if (null != p) return 2;
        return x;
    }
}.start, 42 };

pub const case_5029 = .{ struct {
    fn narrow(x: error{ A, B, Z }!u32) error{ Z, B }!u32 {
        return @errorCast(x);
    }
    fn observe(x: anytype) u32 {
        if (x) |payload| return payload else |err| return if (err == error.B) 41 else 42;
    }
    pub fn start() u32 {
        return observe(narrow(0));
    }
}.start, 0 };

pub const case_5030 = .{ struct {
    pub fn start() u8 {
        const A = struct { x: u8 = 7 };
        const B = struct { x: u8 = 7 };
        const R = struct { values: [2]A, comptime tag: A = A{}, other: B };
        const r = R{ .values = .{ .{}, .{ .x = 21 } }, .other = .{}, .tag = A{} };
        if (@sizeOf(R) != 3) return 0;
        return r.values[0].x + r.values[1].x + r.tag.x + r.other.x;
    }
}.start, 42 };

pub const case_5031 = .{ struct {
    fn width(x: anytype) u8 {
        return @bitSizeOf(@TypeOf(x));
    }
    fn forward(x: anytype) u8 {
        return width(switch (@typeInfo(@TypeOf(x))) {
            .int => |info| switch (info.signedness) {
                .unsigned => @as(@Int(.signed, info.bits + 1), x),
                .signed => @as(@Int(.unsigned, info.bits -| 1), @intCast(x)),
            },
            else => @compileError("not an integer"),
        });
    }
    pub fn start() u8 {
        return 2 * forward(@as(u16, 11)) + forward(@as(i8, 7));
    }
}.start, 41 };

pub const case_5032 = .{ struct {
    fn assert(ok: bool) void {
        if (!ok) unreachable;
    }
    fn Sheet(comptime size: u16) type {
        return struct {
            pub const width = size / 2;
        };
    }
    fn Paper(comptime size: u16, comptime margin: u16) type {
        return struct {
            pub const width = Sheet(size).width - margin;
        };
    }
    fn Page(comptime size: u16, comptime margin: u16) type {
        const T = Paper(size, margin * 2);
        return struct {
            pub const width = T.width;
        };
    }
    fn Book(comptime size: u16, comptime margin: u16) type {
        return struct {
            const P = Page(size, margin);
            pub fn read() u16 {
                comptime assert(P.width % 8 == 0);
                return P.width;
            }
        };
    }
    pub fn start() u16 {
        return Book(64, 4).read();
    }
}.start, 24 };

pub const case_5033 = .{ struct {
    fn read(args: anytype) u8 {
        return if (args[1] == null) 42 else 0;
    }
    const R = struct { n: ?i130 };
    fn run(p: *const R) u8 {
        const r = p.*;
        return read(.{ "n", r.n, r.n });
    }
    pub fn start() u8 {
        var r: R = undefined;
        const bytes: *[@sizeOf(R)]u8 = @ptrCast(&r);
        @memset(bytes, 0);
        return run(&r);
    }
}.start, 42 };

pub const case_5034 = .{ struct {
    fn View(comptime T: type) type {
        return struct {
            const Ptr = *align(8) T;
            fn put(ptr: Ptr) void {
                ptr.* = 42;
            }
        };
    }
    pub fn start() u32 {
        var n: u32 align(8) = 1;
        View(u32).put(&n);
        return n;
    }
}.start, 42 };

pub const case_5035 = .{ struct {
    fn read(args: anytype) u8 {
        if (args[1] != 0x123456789abcdef0_1122334455667788) return 1;
        return args[0] + args[2];
    }
    fn run(n: u128) u8 {
        return relay(.{ @as(u8, 13), n, @as(u8, 29) });
    }
    pub fn start() u8 {
        return run(0x123456789abcdef0_1122334455667788);
    }
    fn relay(args: anytype) u8 {
        return read(args);
    }
}.start, 42 };

pub const case_5036 = .{ struct {
    const Values = struct { text: ?[]const u8 };
    pub fn start() u8 {
        var values: Values = .{ .text = "!" };
        const field: *?[]const u8 = &values.text;
        const first = field.*.?[0];
        field.* = "\x09";
        return first + values.text.?[0];
    }
}.start, 42 };

pub const case_5037 = .{ struct {
    const Index = enum(u32) { _ };
    const Node = union(enum) { id: []const u8, jump: Index };
    fn List(T: type) type {
        return struct {
            items: []T,
            fn put(self: *@This(), item: T) void {
                const dest = &self.items[0];
                dest.* = item;
            }
        };
    }
    pub fn start() u32 {
        var nodes: [1]Node = undefined;
        var list: List(Node) = .{ .items = &nodes };
        list.put(.{ .jump = @fromBackingInt(42) });
        return @backingInt(list.items[0].jump);
    }
}.start, 42 };

pub const case_5038 = .{ struct {
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    fn E(comptime T: type, comptime n: u8) type {
        return @Enum(T, .exhaustive, &.{ "a", "b" }, &.{ 1, n });
    }
    pub fn start() u8 {
        const A = E(u8, 5);
        const B = E(u8, 42);
        comptime check(A == E(u8, 5));
        if (A == B or A != E(u8, 5) or A == E(u16, 5)) return 1;
        if (@backingInt(A.b) != 5) return 2;
        return @backingInt(B.b);
    }
}.start, 42 };

pub const case_5039 = .{ struct {
    const Alignment = enum(u8) { four = 4 };
    fn Buffer(comptime T: type, comptime alignment: ?Alignment) type {
        return struct {
            fn Slice(comptime end: T) type {
                return if (alignment) |a| ([:end]align(@backingInt(a)) T) else [:end]T;
            }
            fn view(data: []T, comptime end: T) Slice(end) {
                return data[0 .. data.len - 1 :end];
            }
        };
    }
    pub fn start() u16 {
        var buf = [_]u16{ 1, 2, 513 };
        const got = Buffer(u16, null).view(&buf, 513);
        return got[got.len];
    }
}.start, 513 };

pub const case_5040 = .{ struct {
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
        const E = @Enum(u8, .exhaustive, &.{"red"}, &.{9});
        const x = Box(E).make();
        return x.inner.n + @as(u8, @backingInt(x.inner.vals[0]));
    }
}.start, 16 };

pub const case_5041 = .{ struct {
    const R = struct { x: u8, comptime k: u64 = 37 };
    pub fn start() u8 {
        var r: R = .{ .x = 5, .k = 37 };
        r.k = 37;
        if (@sizeOf(R) != 1 or @alignOf(R) != 1) return 1;
        return r.x + @as(u8, @intCast(r.k));
    }
}.start, 42 };

pub const case_5042 = .{ struct {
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
        const n = work(1) catch 9;
        if (events != 531) return 0;
        return n;
    }
}.start, 8 };

pub const case_5043 = .{ struct {
    const Row = struct { x: u32 };
    fn update(p: *Row, fail: bool, comptime name: []const u8) !void {
        if (fail) {
            errdefer if (comptime @hasField(Row, name)) {
                @field(p, name) = 42;
            };
            return error.Bad;
        }
    }
    pub fn start() u32 {
        var r: Row = .{ .x = 1 };
        update(&r, true, "x") catch {};
        return r.x;
    }
}.start, 42 };

pub const case_5044 = .{ struct {
    fn F(comptime T: type) type {
        return struct {
            fn get(x: T) u8 {
                return x[1];
            }
        };
    }
    pub fn start() u8 {
        const b align(4) = [_]u8{ 97, 98 };
        return F([]align(4) const u8).get(&b);
    }
}.start, 98 };

pub const case_5045 = .{ struct {
    const Mode = enum { skip, read, fail };
    const Result = struct { value: u8 };
    fn bump(n: *u8) void {
        n.* += 11;
    }
    fn read(mode: Mode, n: *u8) error{Failed}!Result {
        switch (mode) {
            .skip => return .{ .value = 3 },
            else => {},
        }
        switch (mode) {
            .read => {
                n.* += 5;
                defer bump(n);
                return .{ .value = n.* };
            },
            else => return error.Failed,
        }
    }
    pub fn start() u8 {
        var n: u8 = 7;
        const a = read(.skip, &n) catch return 1;
        const b = read(.read, &n) catch return 2;
        _ = read(.fail, &n) catch return a.value * 2 + b.value + n;
        return 0;
    }
}.start, 41 };

pub const case_5046 = .{ struct {
    fn read(comptime a: anytype, i: usize) u16 {
        const s: []const @typeInfo(@TypeOf(a)).array.child = &a;
        if (&(s.ptr + i)[0] != &a[i]) return 0;
        if (&(s.ptr + 2 - i)[0] != &s.ptr[1..][0]) return 0;
        return s[i];
    }
    pub fn start() u8 {
        if (read([2]u16{ 7, 500 }, 1) != 500) return 1;
        if (read([2]u16{ 7, 501 }, 1) != 501) return 2;
        return 42;
    }
}.start, 42 };

pub const case_5047 = .{ struct {
    inline fn size(T: type) u8 {
        return switch (@typeInfo(T)) {
            .@"struct" => |info| {
                var n: u8 = 0;
                inline for (info.field_types) |F| n += @sizeOf(F);
                return n;
            },
            else => 17,
        };
    }
    pub fn start() u8 {
        return size(struct { a: u8, b: u32 }) + size(bool);
    }
}.start, 22 };

pub const case_5048 = .{ struct {
    pub fn start() u8 {
        const Tag = enum(u1) { signed, unsigned };
        const U = union(Tag) { signed: i32, unsigned: u32 };
        var v = U{ .signed = -1 };
        if (@as(Tag, v) != Tag.signed or v.signed != -1) return 1;
        v = .{ .unsigned = 37 };
        if (@as(Tag, v) != Tag.unsigned or v.unsigned != 37) return 2;
        const old = v;
        v = U{ .signed = -5 };
        if (@as(Tag, v) != Tag.signed or v.signed != -5) return 3;
        v = old;
        if (@as(Tag, v) != Tag.unsigned or v.unsigned != 37) return 4;
        return 42;
    }
}.start, 42 };

pub const case_5049 = .{ struct {
    fn L(comptime V: type) type {
        return struct { vals: []const V, n: u32 };
    }
    fn count(v: anytype) u32 {
        var n: u32 = 0;
        inline for (@typeInfo(@TypeOf(v.*)).@"struct".field_types) |F| {
            if (F == []const []const u8) n += 40;
            if (F == u32) n += 2;
        }
        return n;
    }
    pub fn start() u8 {
        const words = [_][]const u8{ "a", "bc" };
        var l: L([]const u8) = .{ .vals = &words, .n = 1 };
        return @intCast(count(&l));
    }
}.start, 42 };

pub const case_5050 = .{ struct {
    const R = enum(u4) { rax, rsi, rdi, r8, r9 };
    fn count(comptime regs: []const R) usize {
        comptime {
            var n: usize = 0;
            for (regs) |r| {
                if (r == .r8 or r == .rdi) n += 1;
            }
            return n;
        }
    }
    const list = [_]R{ .r8, .rax, .rdi };
    pub fn start() u8 {
        const n = comptime (count(&.{ .r8, .rdi, .rax }) * 10 + count(&list) * 10 + count(&.{}) + count(list[0..1]) + 1);
        return @intCast(n);
    }
}.start, 42 };

pub const case_5051 = .{ struct {
    fn maximum(a: anytype) f128 {
        const N = @typeInfo(@TypeOf(a)).array.len;
        const T = @typeInfo(@TypeOf(a)).array.child;
        return @reduce(.Max, @as(@Vector(N, T), a));
    }
    pub fn main() u8 {
        const bits: u32 = @bitCast(@reduce(.Min, @Vector(2, f32){ 0.0, -0.0 }));
        if (bits != 0x80000000) return 1;
        const nan: f128 = @bitCast(@as(u128, 0x7fff8000000000000000000000000000));
        if (maximum([2]f128{ nan, -3.0 }) != -3.0) return 2;
        return 0;
    }
}.main, 0 };

pub const case_5052 = .{ struct {
    const Settings = struct {
        pub const keys = .{ .apple = .a, .pear = .p };
    };
    fn get(comptime T: type) u8 {
        return @tagName(T.keys.pear)[0];
    }
    pub fn start() u8 {
        return get(Settings);
    }
}.start, 112 };

pub const case_5053 = .{ struct {
    fn get(n: u8) error{ Stop, Fail }!u8 {
        if (n == 1) return error.Stop;
        if (n == 2) return error.Fail;
        return n;
    }
    fn run(n: u8, p: *u8) !void {
        const status = outer: {
            while (true) {
                while (true) {
                    const a = get(n) catch |err| switch (err) {
                        error.Stop => |e| return e,
                        else => |e| {
                            p.* += 2;
                            break :outer e;
                        },
                    };
                    p.* += a;
                    break;
                }
                p.* += 1;
                break;
            }
        };
        p.* += 3;
        try status;
    }
    pub fn start() u8 {
        var n: u8 = 0;
        run(1, &n) catch |e| {
            if (e != error.Stop) return 0;
        };
        run(2, &n) catch |e| {
            if (e != error.Fail) return 0;
        };
        run(33, &n) catch return 0;
        return n;
    }
}.start, 42 };

pub const case_5054 = .{ struct {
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
}.argumentOk, 10 };

pub const case_5055 = .{ struct {
    fn code(comptime names: []const []const u8) u8 {
        if (names.len == 0) return 0;
        return @intCast(names[0].len * 10 + names[1].len + names[1][1]);
    }
    fn forward(comptime names: []const []const u8) u8 {
        return code(names);
    }
    pub fn start() u8 {
        return forward(&.{ "x", "azc" });
    }
}.start, 135 };

pub const case_5056 = .{ struct {
    const U = union(enum) { off, on, unknown: []const u8 };
    pub fn start() u8 {
        return comptime blk: {
            const V = U;
            const KV = struct { []const u8, V };
            var rows: [2]KV = undefined;
            rows[0] = .{ "off", .off };
            rows[1] = .{ "on", .on };
            break :blk if (rows[1][1] == .on and rows[0][1] == .off) 42 else 1;
        };
    }
}.start, 42 };

pub const case_5057 = .{ struct {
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
        if (!same(sum, 0) or !same(diff, 6277101735386680763835789423207666416102355444464034512895)) return 1;
        if ((comptime add(T, 6277101735386680763835789423207666416102355444464034512895, 1)) != 0) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(u192, 6277101735386680763835789423207666416102355444464034512895, 0, 1);
    }
}.start, 42 };

pub const case_5058 = .{ struct {
    const Options = struct { start: usize, bytes: []const u8 };
    fn wrap(n: usize, input: []const u8) ![]const u8 {
        var buf = [_]u8{ 1, 2, 3, 4 };
        const bytes = try make(.{ .start = n, .bytes = input }, &buf);
        return bytes;
    }
    pub fn start() usize {
        const bytes = wrap(1, "a(bc") catch return 0;
        return bytes.len + bytes[1];
    }
    fn make(options: Options, src: []const u8) error{Bad}![]const u8 {
        if (options.start >= src.len) return error.Bad;
        const len = src[3..].ptr - src[options.start..].ptr;
        return options.bytes[0..len];
    }
}.start, 42 };

pub const case_5059 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { value: T };
    }
    fn Identity(comptime T: type) type {
        return T;
    }
    const Pair = struct { small: u8, large: u32 };
    fn first(p: anytype) Identity(@TypeOf(p.small)) {
        return p.small;
    }
    fn combine(p: anytype) Box(@TypeOf(p.small, p.large)) {
        return .{ .value = first(p) + p.large };
    }
    pub fn start() u32 {
        return combine(Pair{ .small = 7, .large = 300 }).value;
    }
}.start, 307 };

pub const case_5060 = .{ struct {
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
}.done, 504 };

pub const case_5061 = .{ struct {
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
        return comptime check();
    }
}.main, 42 };

pub const case_5062 = .{ struct {
    noinline fn pick(comptime T: type, comptime a: T, bytes: anytype, comptime b: T) u8 {
        return if (a < b) bytes[0] else bytes[1];
    }
    fn sum(bytes: []const u8) u8 {
        var result: u8 = 0;
        inline for (.{ u129, u255, u512, u800 }) |T| {
            result += pick(T, 0x100000000000000000000000000000001, bytes, 0x100000000000000000000000000000001);
        }
        return result;
    }
    pub fn start() u8 {
        return sum("17");
    }
}.start, 220 };

pub const case_5063 = .{ struct {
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
        const value = run(0, 0) catch 6;
        if (log != 2) return 0;
        return value;
    }
}.start, 6 };

pub const case_5064 = .{ struct {
    fn update(buf: []u16, i: usize) void {
        const p: *align(2) u32 = @ptrCast(buf[i..][0..2]);
        p.* ^= 0x00110022;
    }
    pub fn start() u8 {
        var buf = [_]u16{ 7, 0x1234, 0x5678, 9 };
        update(&buf, 1);
        if (buf[1] != 0x1216 or buf[2] != 0x5669) return 1;
        return @intCast(buf[0] + buf[3]);
    }
}.start, 16 };

pub const case_5065 = .{ struct {
    const Reader = struct {
        flag: bool,
        noinline fn read(r: *Reader, T: type) T {
            return if (r.flag) .yes else .no;
        }
    };
    pub fn start() u8 {
        var r = Reader{ .flag = true };
        const a = r.read(enum { no, yes });
        const b = r.read(enum { yes, no });
        if (a != .yes) return 1;
        return @backingInt(b);
    }
}.start, 0 };

pub const case_5066 = .{ struct {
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
        saved = @intFromPtr(h.ptr);
        return h.call(h.ptr);
    }
}.start, 42 };

pub const case_5067 = .{ struct {
    const Item = struct { n: u8 };
    fn make(n: u8) error{ Bad, Missing }!Item {
        if (n == 0) return error.Bad;
        if (n == 1) return error.Missing;
        return .{ .n = n };
    }
    fn use(n: u8) error{Missing}!u8 {
        var item = make(n) catch |err| {
            switch (err) {
                error.Bad => unreachable,
                else => |e| return e,
            }
        };
        item.n += 2;
        return item.n;
    }
    pub fn start() u8 {
        if (use(1) != error.Missing) return 1;
        return use(40) catch unreachable;
    }
}.start, 42 };

pub const case_5068 = .{ struct {
    const R = struct { n: u32, m: u64 };
    fn set(p: *?[]R, v: []R) void {
        p.* = v;
    }
    pub fn start() u8 {
        var a: [2]R = .{ .{ .n = 20, .m = 1 }, .{ .n = 22, .m = 2 } };
        var o: ?[]R = null;
        set(&o, &a);
        const s = o orelse return 1;
        return @intCast(s[0].n + s[1].n);
    }
}.start, 42 };

pub const case_5069 = .{ struct {
    const Buffer = union(enum) { bytes: []u8, empty };
    const Entry = struct { addr: usize, len: usize };
    const Queue = struct {
        entries: []Entry,
        fn next(q: *Queue, i: usize) !*Entry {
            if (i >= q.entries.len) return error.Full;
            return &q.entries[i];
        }
        fn read(q: *Queue, b: Buffer) !*Entry {
            const e = try q.next(1);
            switch (b) {
                .bytes => |bytes| prepare(e, bytes),
                .empty => return error.Empty,
            }
            return e;
        }
    };
    var saved: Entry = undefined;
    pub fn start() u8 {
        var entries: [2]Entry = undefined;
        var queue = Queue{ .entries = &entries };
        var bytes = [_]u8{ 1, 40, 3 };
        const e = queue.read(.{ .bytes = bytes[1..] }) catch return 1;
        if (e.addr != @intFromPtr(&bytes[1])) return 2;
        return bytes[1] + @as(u8, @intCast(e.len));
    }
    fn prepare(e: *Entry, bytes: []u8) void {
        e.* = .{ .addr = @intFromPtr(bytes.ptr), .len = bytes.len };
        saved = e.*;
    }
}.start, 42 };

pub const case_5070 = .{ struct {
    fn read(p: [*c]const u8) u8 {
        return p[1] + p[3];
    }
    fn pass(bytes: [:0]const u8) u8 {
        return read(bytes);
    }
    pub fn start() u8 {
        return pass("qux");
    }
}.start, 117 };

pub const case_5071 = .{ struct {
    fn read(comptime Outer: type, comptime Q: type, comptime n: Q, comptime R: type, comptime next: R) u8 {
        const U = union(enum) {
            a: u8,
            b: bool,
            const k = n;
        };
        if (Outer == void) return read(U, R, next, R, next);
        return if (Outer == U) 1 else 0;
    }
    const E = enum { x, y };
    const F = enum { x, y };
    const Alias = E;
    pub fn start() u8 {
        if (read(void, E, .x, F, .x) + read(void, E, .x, E, .y) + read(void, comptime_int, 3, u8, 3) + read(void, type, u8, type, u16) != 0) return 9;
        return read(void, E, .x, Alias, .x) + read(void, comptime_int, 3, comptime_int, 3) + read(void, type, u8, type, u8);
    }
}.start, 3 };

pub const case_5072 = .{ struct {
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
        saved = @intFromPtr(w);
    }
}.start, 42 };

pub const case_5073 = .{ struct {
    const Item = struct { n: u8 };
    fn replace(comptime T: type, a: *T, b: *T) void {
        a.* = b.*;
    }
    fn copy(comptime T: type, a: *Item, b: *Item) u8 {
        var cache: [2]T = undefined;
        cache[0] = a;
        cache[1] = b;
        replace(T, &cache[0], &cache[1]);
        return cache[0].n;
    }
    pub fn start() u8 {
        var a = Item{ .n = 3 };
        var b = Item{ .n = 42 };
        return copy(*Item, &a, &b);
    }
}.start, 42 };

pub const case_5074 = .{ struct {
    pub fn main() usize {
        const xs: []const void = &.{ {}, {}, {} };
        const dst: []const u8 = @ptrCast(xs);
        return dst.len;
    }
}.main, 0 };

pub const case_5075 = .{ struct {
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
        return a.ops.cb(&out);
    }
}.start, 42 };

pub const case_5076 = .{ struct {
    fn Decimal(comptime T: type) type {
        return struct { m: T, e: i32 };
    }
    fn make(comptime T: type, n: T) Decimal(T) {
        return .{ .m = n, .e = -2 };
    }
    fn read(comptime T: type, input: Decimal(T), replace: bool) T {
        var d = input;
        if (replace) d = make(T, 30);
        return input.m + d.m;
    }
    pub fn start() u8 {
        const d = make(u64, 12);
        if (read(u64, d, false) != 24 or read(u64, d, true) != 42) return 1;
        return 42;
    }
}.start, 42 };

pub const case_5077 = .{ struct {
    tokens: struct {
        n: u32,
        pub const empty: @This() = .{ .n = 42 };
    },
    const Box = @This();
    pub fn start() u32 {
        var box: Box = .{ .tokens = .{ .n = 3 } };
        const p = &box.tokens;
        p.* = .empty;
        return box.tokens.n;
    }
}.start, 42 };

pub const case_5078 = .{ struct {
    const Uri = []const u8;
    const R = struct { uri: ?Uri = null };
    pub fn start() u8 {
        inline for (@typeInfo(R).@"struct".field_types) |F| {
            if (@typeInfo(F).optional.child == []const u8) return 42;
        }
        return 1;
    }
}.start, 42 };

pub const case_5079 = .{ struct {
    noinline fn addSize(comptime T: type, x: usize) usize {
        return x + @sizeOf(T);
    }
    pub fn start() usize {
        var sum: usize = 0;
        inline for (.{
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
}.start, 24 };

pub const case_5080 = .{ struct {
    const Buffer = union(enum) { bytes: []u8, empty };
    const Entry = struct { addr: usize, len: usize };
    const Queue = struct {
        entries: []Entry,
        fn next(q: *Queue, i: usize) !*Entry {
            if (i >= q.entries.len) return error.Full;
            return &saved;
        }
        fn read(q: *Queue, b: Buffer) !*Entry {
            const e = try q.next(1);
            switch (b) {
                .bytes => |bytes| prepare(e, bytes),
                .empty => return error.Empty,
            }
            return e;
        }
    };
    var saved: Entry = undefined;
    pub fn start() u8 {
        var entries: [2]Entry = undefined;
        var queue = Queue{ .entries = &entries };
        var bytes = [_]u8{ 1, 40, 3 };
        const e = queue.read(.{ .bytes = bytes[1..] }) catch return 1;
        if (e.addr != @intFromPtr(&bytes[1])) return 2;
        return bytes[1] + @as(u8, @intCast(e.len));
    }
    fn prepare(e: *Entry, bytes: []u8) void {
        e.* = .{ .addr = @intFromPtr(bytes.ptr), .len = bytes.len };
    }
}.start, 42 };

pub const case_5081 = .{ struct {
    const E = enum(u8) { a = 90, b = 3, c = 47, d = 1 };
    fn pick(x: E) u8 {
        switch (x) {
            .a => |v| comptime if (v != .a) @compileError("wrong tag"),
            else => {},
        }
        return switch (x) {
            .b, .d => |v| @backingInt(v) + 10,
            else => |v| @backingInt(v),
        };
    }
    pub fn answer() u8 {
        if (pick(.a) != 90 or pick(.b) != 13 or pick(.c) != 47 or pick(.d) != 11) return 1;
        return 42;
    }
}.answer, 42 };

pub const case_5082 = .{ struct {
    const R = struct { data: []const u16, id: usize };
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

pub const case_5083 = .{ struct {
    fn bits(comptime T: type, a: []const T) u8 {
        var result: u8 = 0;
        for (a) |b| result = result * 2 + @as(u8, @intFromBool(b));
        return result;
    }
    fn Mask(comptime T: type) type {
        return @Vector(@typeInfo(T).vector.len, bool);
    }
    inline fn cmp(comptime T: type, a: T, b: T) Mask(T) {
        return a > b;
    }
    pub fn main() u8 {
        const nan: f32 = @bitCast(@as(u32, 0x7fc00000));
        const mask = comptime cmp(@Vector(4, f32), .{ -2, -0.0, 1, nan }, .{ 1, 0.0, -2, 0 });
        const result = [4]bool{ mask[0], mask[1], mask[2], mask[3] };
        return bits(bool, &result);
    }
}.main, 2 };

pub const case_5084 = .{ struct {
    fn get(T: type, mode: u8) !?T {
        if (mode == 0) return error.Bad;
        if (mode == 1) return null;
        return @splat(7);
    }
    fn read(mode: u8) u32 {
        const opt = get([4]u32, mode) catch return 11;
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

pub const case_5085 = .{ struct {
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
}.bodyFailsLater, 211 };

pub const case_5086 = .{ struct {
    fn visit(noalias _: *i32) void {}
    pub fn start() u8 {
        comptime var f: fn (noalias *i32) void = undefined;
        f = visit;
        if (f != visit) @compileError("wrong function");
        return 42;
    }
}.start, 42 };

pub const case_5087 = .{ struct {
    const View = struct { data: *u8 };
    fn get(p: *u8, ok: bool) error{Empty}!*u8 {
        if (!ok) return error.Empty;
        return p;
    }
    fn read(p: *u8, ok: bool) error{Empty}!u8 {
        const fields = @typeInfo(View).@"struct";
        const T = fields.field_types[0];
        if (fields.field_attrs[0].defaultValue(T) != null) return error.Empty;
        const info = @typeInfo(T).pointer;
        var view: View = undefined;
        view.data = try get(p, ok);
        const src: *info.child = view.data;
        return src.*;
    }
    pub fn start() u8 {
        var b: u8 = 42;
        const n = read(&b, true) catch return 1;
        _ = read(&b, false) catch return n;
        return 2;
    }
}.start, 42 };

pub const case_5088 = .{ struct {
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
        const n = work(1) catch 9;
        if (events != 57381) return 0;
        return n;
    }
}.start, 2 };

pub const case_5089 = .{ struct {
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
        return width(i128, i128) catch 42;
    }
}.start, 1 };

pub const case_5090 = .{ struct {
    pub fn start() u8 {
        comptime {
            var a = [_]i16{ 11, 23, 47 };
            const p = @as([*]u16, @ptrCast(&a[1]));
            p[0] = 65534;
            if (a[0] != 11 or a[1] != -2 or a[2] != 47) unreachable;
        }
        return 42;
    }
}.start, 42 };

pub const case_5091 = .{ struct {
    fn same(a: anytype, b: @TypeOf(a)) bool {
        return a == b;
    }
    pub fn start() u8 {
        if (same(.hot, .cold)) return 1;
        return if (same(.@"hot tea", .@"hot tea")) 42 else 2;
    }
}.start, 42 };

pub const case_5092 = .{ struct {
    fn f(n: u32) u32 {
        var j: u32 = 0;
        var s: u32 = 0;
        while (b: {
            j += 3;
            break :b j < n;
        }) {
            s += j;
        }
        return s * 100 + j;
    }
    pub fn start() u8 {
        if (f(0) != 3) return 1;
        if (f(4) != 306) return 2;
        return 42;
    }
}.start, 42 };

pub const case_5093 = .{ struct {
    var slot: ?[*]align(boundary) u8 = null;
    pub fn start() usize {
        const old = @atomicLoad(@TypeOf(slot), &slot, .unordered);
        const next: [*]align(16) u8 = @ptrFromInt(48);
        _ = @cmpxchgStrong(@TypeOf(slot), &slot, old, next, .monotonic, .monotonic);
        return @intFromPtr(@atomicLoad(@TypeOf(slot), &slot, .unordered));
    }
    const boundary = 8;
}.start, 48 };

pub const case_5094 = .{ struct {
    fn make() !u8 {
        return 42;
    }
    pub fn start() u8 {
        _ = &make();
        return 42;
    }
}.start, 42 };

pub const case_5095 = .{ struct {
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
        var p: ?*Make(u8) = null;
        var q: ?*Make(u8) = null;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 1 };

pub const case_5096 = .{ struct {
    const Item = struct { b: u8 };
    fn List(comptime T: type) type {
        return struct {
            const Slice = []T;
            items: Slice,
            capacity: usize,
        };
    }
    fn first(items: anytype) u8 {
        return items[0].b;
    }
    fn read(list: anytype) u8 {
        return first(@field(list, "items"));
    }
    const Box = struct { list: List(Item) };
    fn via(box: Box) u8 {
        return read(box.list);
    }
    pub fn start() u8 {
        var buf = [1]Item{.{ .b = 42 }};
        return via(.{ .list = .{ .items = &buf, .capacity = 1 } });
    }
}.start, 42 };

pub const case_5097 = .{ struct {
    const R = struct { n: u32, opt: ?*bool = null };
    fn distance(bytes: [*]align(8) u8, n: usize) usize {
        const ptr: [*]R = @ptrCast(bytes);
        return @intFromPtr(&ptr[n]) - @intFromPtr(bytes);
    }
    pub fn start() usize {
        var bytes: [48]u8 align(8) = undefined;
        return distance(&bytes, 2);
    }
}.start, 32 };

pub const case_5098 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            fn read(base: anytype, key: T, extra: u8) u8 {
                return base + key + extra;
            }
        };
    }
    pub fn start() u8 {
        return Table(u3).read(@as(u8, 30), 7, 5);
    }
}.start, 42 };

pub const case_5099 = .{ struct {
    fn get() error{Bad}!?[]const u8 {
        return &.{};
    }
    pub fn main() usize {
        const opt = get() catch return 11;
        if (opt) |v| return v.len;
        return 13;
    }
}.main, 0 };

pub const case_5100 = .{ struct {
    fn invoke(f: *const fn () anyerror!u8) u8 {
        return f() catch 1;
    }
    pub fn start() u8 {
        return invoke(read);
    }
    fn read() error{}!u8 {
        return 42;
    }
}.start, 42 };

pub const case_5101 = .{ struct {
    fn read(comptime T: type, input: T) u8 {
        var x: union(enum) { data: T, none } = .none;
        x = .{ .data = input };
        return switch (x) {
            .data => |v| v[1],
            .none => 0,
        };
    }
    pub fn start() u8 {
        return read([]const u8, "a*");
    }
}.start, 42 };

pub const case_5102 = .{ struct {
    const Handle = struct { ops: *const Ops, ptr: *anyopaque, other: *const anyopaque };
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

pub const case_5103 = .{ struct {
    const a = &[_]u8{43};
    pub fn start() u8 {
        const x: []const u8 = a;
        return x[0];
    }
}.start, 43 };

pub const case_5104 = .{ struct {
    const Item = struct { n: u8 };
    const Value = union(enum) { ptr: *Item, empty };
    fn touch(v: *Value) void {
        if (v.* == .empty) unreachable;
    }
    fn make(input: *Item) Value {
        var v = Value{ .ptr = input };
        touch(&v);
        return v;
    }
    pub fn start() u8 {
        var item = Item{ .n = 42 };
        return make(&item).ptr.n;
    }
}.start, 42 };

pub const case_5105 = .{ struct {
    const A = union(enum) { n: usize, children: []const A };
    const B = union(enum) { n: usize, children: []const C };
    const C = union(enum) { n: usize, children: []const B };
    fn walk(comptime T: type, depth: usize) error{Bad}!T {
        const base: usize = if (T == C) 33 else 1;
        if (depth == 0) return @unionInit(T, "n", base);
        inline for (@typeInfo(T).@"union".field_types, 0..) |F, i| {
            if (i == 1) {
                const child = try walk(@typeInfo(F).pointer.child, depth - 1);
                return @unionInit(T, "n", child.n + 1);
            }
        }
        return error.Bad;
    }
    pub fn start() usize {
        const a = walk(A, 3) catch return 1;
        const b = walk(B, 5) catch return 2;
        return a.n + b.n;
    }
}.start, 42 };

pub const case_5106 = .{ struct {
    fn read(comptime Outer: type, comptime n: f32, comptime next: f32) u8 {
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
        return read(void, 0.0, 0.0) * 10 + read(void, 0.0, -0.0);
    }
}.start, 12 };

pub const case_5107 = .{ struct {
    const Cell = struct {
        state: State,
        const State = enum(u16) {
            a = 33,
            b = 89,
            _,
            fn identity(m: State, _: *State) State {
                return m;
            }
        };
        fn change(c: *Cell) State {
            return @atomicRmw(State, &c.state, .Xchg, .b, .monotonic).identity(&c.state);
        }
    };
    var cell: Cell = .{ .state = .a };
    fn read(initial: ?*Cell) Cell.State {
        var c = initial.?;
        _ = &c;
        return @atomicLoad(Cell.State, &c.state, .unordered).identity(&c.state);
    }
    pub fn start() u8 {
        if (cell.change() != .a) return 1;
        if (read(&cell) != .b) return 2;
        return 3;
    }
}.start, 3 };

pub const case_5108 = .{ struct {
    pub fn start() u8 {
        const Row = struct { text: []const u8, a: *const [1:0]u8, b: *const [2:0]u8, expected: ?anyerror };
        const entries = [_]Row{
            Row{ .text = "ok", .a = "a", .b = "bc", .expected = null },
            Row{ .text = "x", .a = "d", .b = "ef", .expected = error.Bad },
        };
        var sum: u8 = 0;
        for (entries) |row| {
            if (row.a[1] != 0 or row.b[2] != 0) return 3;
            if (row.expected) |err| {
                if (err != error.Bad or row.a[0] != 'd') return 1;
                sum += 40;
            } else {
                if (row.b[1] != 'c') return 2;
                sum += @intCast(row.text.len);
            }
        }
        return sum;
    }
}.start, 42 };

pub const case_5109 = .{ struct {
    fn read(x: u8) !u3 {
        return switch (x) {
            2...4 => 7,
            9 => 1,
            else => error.Bad,
        };
    }
    fn widen(n: u3) error{Bad}!u5 {
        return n;
    }
    fn decode(x: u8) u8 {
        const n = read(x) catch return 0;
        return widen(n) catch return 99;
    }
    pub fn start() u8 {
        return decode(4) * 10 + decode(5) + decode(9);
    }
}.start, 71 };

pub const case_5110 = .{ struct {
    const V = @Vector(4, u32);
    fn pick(n: u32) u32 {
        const v: V = .{ 1, 2, 12, 4 };
        const result = if (n == 0) v else @as(V, @splat(60 / n));
        return result[2];
    }
    pub fn start() u32 {
        return pick(0) + pick(2);
    }
}.start, 42 };

pub const case_5111 = .{ struct {
    const count = 4;
    pub fn start() usize {
        const S = struct {
            const Item = u16;
            const Row = [count + 1]Item;
        };
        return @sizeOf(S.Row);
    }
}.start, 10 };

pub const case_5112 = .{ struct {
    const U = union(enum) { a: anyerror, other };
    fn read(u: *const U) u8 {
        switch (u.*) {
            .a => |err| return if (err == error.Bad) 1 else 2,
            .other => return 0,
        }
    }
    pub fn start() u8 {
        const u: U = .{ .a = error.Bad };
        return read(&u);
    }
}.start, 1 };

pub const case_5113 = .{ struct {
    pub fn start() u8 {
        return (comptime 21 <<| 1) + (1 >> 18446744073709551615);
    }
}.start, 42 };

pub const case_5114 = .{ struct {
    pub fn start() usize {
        const S = struct {
            const U = union(enum) { s: []const u8 };
            fn read(comptime u: U) usize {
                return u.s.len;
            }
        };
        return S.read(.{ .s = "a" }) + S.read(.{ .s = "ab" }) + S.read(.{ .s = "z" });
    }
}.start, 4 };

pub const case_5115 = .{ struct {
    fn read(comptime Outer: type, comptime n: E, comptime next: E) u8 {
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
        return read(void, .x, .x) * 10 + read(void, .x, .y);
    }
}.start, 12 };

pub const case_5116 = .{ struct {
    const Message = struct {
        const Header = extern struct { tag: Tag, len: u32 };
        const Tag = enum(u32) { exit, update };
    };
    fn read(h: Message.Header) u8 {
        return @intCast(@backingInt(h.tag) + h.len);
    }
    pub fn start() u8 {
        return read(.{ .tag = .update, .len = 41 });
    }
}.start, 42 };

pub const case_5117 = .{ struct {
    fn make(comptime T: type, lo: u64, hi: u64) T {
        return switch (@typeInfo(T)) {
            .int, .float => full: {
                var bits: @Int(.unsigned, @bitSizeOf(T)) = lo;
                bits |= @as(@TypeOf(bits), hi) << 64;
                break :full @bitCast(bits);
            },
            else => @compileError("unexpected type"),
        };
    }
    pub fn start() u8 {
        if (make(u128, 17, 5) != (5 << 64) + 17) return 1;
        return 42;
    }
}.start, 42 };

pub const case_5118 = .{ struct {
    fn bits(comptime T: type, a: []const T) u8 {
        var result: u8 = 0;
        for (a) |b| result = result * 2 + @as(u8, @intFromBool(b));
        return result;
    }
    fn Mask(comptime T: type) type {
        return @Vector(@typeInfo(T).vector.len, bool);
    }
    inline fn cmp(comptime T: type, a: T, b: T) Mask(T) {
        return a != b;
    }
    pub fn main() u8 {
        const nan: f32 = @bitCast(@as(u32, 0x7fc00000));
        const mask = comptime cmp(@Vector(4, f32), .{ -2, -0.0, 1, nan }, .{ 1, 0.0, -2, 0 });
        const result = [4]bool{ mask[0], mask[1], mask[2], mask[3] };
        return bits(bool, &result);
    }
}.main, 11 };

pub const case_5119 = .{ struct {
    fn path(comptime prev: []const [:0]const u8, v: u8) []const [:0]const u8 {
        const result = prev ++ [_][:0]const u8{"bc"};
        if (v == 0) return prev;
        return result;
    }
    noinline fn read(x: u8) u8 {
        const p = path(&.{"a"}, x);
        if (p[0][0] != 'a') return 1;
        return if (p.len == 1) 20 else if (p[1][1] == 'c' and p[1][2] == 0) 22 else 0;
    }
    pub fn start() u8 {
        return read(0) + read(1);
    }
}.start, 42 };

pub const case_5120 = .{ struct {
    const Failure = error{Other};
    const Pair = struct { a: ?Failure, b: u32 };
    const Output = struct { pair: Pair };
    fn read(n: u8) error{ Canceled, Impossible, Other }!void {
        if (n == 1) return error.Canceled;
        if (n == 2) return error.Other;
    }
    fn probe(n: u8) error{Canceled}!Output {
        return .{ .pair = o: {
            read(n) catch |err| switch (err) {
                error.Canceled => |e| return e,
                error.Impossible => unreachable,
                else => |e| break :o .{ .a = e, .b = 0 },
            };
            break :o .{ .a = null, .b = 1 };
        } };
    }
    pub fn start() u8 {
        const ok = probe(0) catch return 1;
        if (ok.pair.a != null or ok.pair.b != 1) return 2;
        const recovered = probe(2) catch return 3;
        if (recovered.pair.a.? != error.Other or recovered.pair.b != 0) return 4;
        if (probe(1)) |_| return 5 else |err| if (err != error.Canceled) return 6;
        return 42;
    }
}.start, 42 };

pub const case_5121 = .{ struct {
    const Field = enum { x, y };
    fn get(a: [2]u8, comptime name: []const u8) u8 {
        return switch (name[0]) {
            '0' => 0,
            else => a[@backingInt(@field(Field, &.{name[0]}))],
        };
    }
    pub fn start() u8 {
        return get(.{ 1, 42 }, "y");
    }
}.start, 42 };

pub const case_5122 = .{ struct {
    const Packet = struct {
        const Tag = enum(u16) { first = 513, last = 7 };
    };
    fn sum(tags: []const Packet.Tag) u16 {
        var result: u16 = 0;
        for (tags) |tag| result += @backingInt(tag);
        return result;
    }
    pub fn start() u8 {
        return @intFromBool(sum(&.{ .first, .last }) != 520);
    }
}.start, 0 };

pub const case_5123 = .{ struct {
    pub fn start() usize {
        const absent: ?[*c]u8 = null;
        const zero: [*c]u8 = null;
        const present: ?[*c]u8 = zero;
        comptime if (absent != null or present == null) @compileError("wrong tag");
        const opt: ?*u8 = @ptrFromInt(0x1234);
        const outer: [*c]const ?*u8 = &opt;
        const inner = &outer.*.?;
        comptime if (@TypeOf(inner) != *const *u8 or @intFromPtr(inner.*) != 0x1234) @compileError("bad payload");
        return @intFromPtr(inner.*);
    }
}.start, 4660 };

pub const case_5124 = .{ struct {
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
        return n;
    }
}.start, 42 };

pub const case_5125 = .{ struct {
    fn read(T: type) u8 {
        const info = @typeInfo(T).@"struct";
        if (info.field_attrs[0].defaultValue(info.field_types[0])) |_| return 1;
        if (info.field_attrs[1].defaultValue(info.field_types[1])) |v| {
            return if (v == .b) 42 else 2;
        }
        return 3;
    }
    pub fn start() u8 {
        const Config = struct { mode: enum { a, b }, other: enum(u8) { a, b = 17 } = .b };
        return read(Config);
    }
}.start, 42 };

pub const case_5126 = .{ struct {
    pub fn start() u8 {
        var a = [5]?u8{ 91, 32, 13, null, 7 };
        const p = &a[2];
        const copy: [3]?u8 = @as(*[3]?u8, @ptrCast(p)).*;
        p.* = 21;
        return copy[0].? + a[2].?;
    }
}.start, 34 };

pub const case_5127 = .{ struct {
    const Item = struct { n: u8 };
    noinline fn get(n: u8, count: *u8) error{ Bad, Other }!Item {
        count.* += 1;
        if (n == 0) return error.Bad;
        if (n == 1) return error.Other;
        return .{ .n = n };
    }
    noinline fn read(it: *const Item) u8 {
        return it.n;
    }
    fn run(n: u8, count: *u8) u8 {
        if (get(n, count)) |*ptr| {
            if (get(13, count)) |*second| return read(ptr) + read(second) else |_| return 0;
        } else |err| return if (err == error.Bad) 2 else 3;
    }
    pub fn start() u8 {
        var count: u8 = 0;
        const result = run(20, &count) + run(0, &count) + run(1, &count);
        return result + count;
    }
}.start, 42 };

pub const case_5128 = .{ struct {
    const T = u8;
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

pub const case_5129 = .{ struct {
    const Sink = struct { saved: ?[]u8 };
    const Buffer = struct {
        ctx: *anyopaque,
        bytes: [2]u8,
        fn bump(self: *Buffer) void {
            change(self);
        }
    };
    fn forward(ctx: *anyopaque) u8 {
        var b = Buffer{ .ctx = ctx, .bytes = .{ 37, 5 } };
        b.bump();
        return b.bytes[0];
    }
    pub fn start() u8 {
        var sink = Sink{ .saved = null };
        return forward(&sink);
    }
    fn change(b: *Buffer) void {
        b.bytes[0] += b.bytes[1];
    }
}.start, 42 };

pub const case_5130 = .{ struct {
    pub fn start() usize {
        const S = struct {
            const U = union(enum) { s: []const u8 };
            fn read(comptime u: U) usize {
                return u.s[0];
            }
        };
        return S.read(.{ .s = "a" }) + S.read(.{ .s = "ab" }) + S.read(.{ .s = "z" });
    }
}.start, 316 };

pub const case_5131 = .{ struct {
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
}.copiedErrors, 10203 };

pub const case_5132 = .{ struct {
    const Box = struct { out: *?[]const u8 };
    fn fill(b: *Box) void {
        b.out.* = "a*";
    }
    fn pass(out: *?[]const u8) void {
        var b = Box{ .out = out };
        fill(&b);
    }
    pub fn start() u8 {
        var out: ?[]const u8 = null;
        pass(&out);
        return out.?[1];
    }
}.start, 42 };

pub const case_5133 = .{ struct {
    fn check(comptime S: type, n: S, comptime D: type, expected: D) u8 {
        const x: D = @intCast(n);
        return @intFromBool(x == expected);
    }
    pub fn start() u8 {
        return check(i257, (1 << 139) - 1, i140, (1 << 139) - 1);
    }
}.start, 1 };

pub const case_5134 = .{ struct {
    const E = error{ Other, Longer, X };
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

pub const case_5135 = .{ struct {
    fn down(comptime T: type, x: T) T {
        var res: T = undefined;
        res[1] = x[0];
        res[0] = x[1];
        return @floor(res);
    }
    pub fn start() u8 {
        const V = @Vector(2, f128);
        const v = down(V, V{ -1.5, 3.75 });
        if (v[0] != 3 or v[1] != -2) return 1;
        return 0;
    }
}.start, 0 };

pub const case_5136 = .{ struct {
    fn read(xs: []align(2) const u8) u16 {
        const p: *const u16 = @ptrCast(xs);
        return p.*;
    }
    pub fn start() u16 {
        var a align(2) = [_]u8{ 0x34, 0x12, 0xfe };
        return read(&a);
    }
}.start, 4660 };

pub const case_5137 = .{ struct {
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
            saved = bytes;
        }
    };
}.start, 42 };

pub const case_5138 = .{ struct {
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
        return pair(&a, p) + b.n;
    }
    pub fn start() u8 {
        return check(struct { n: u8, marker: void = {} });
    }
}.start, 45 };

pub const case_5139 = .{ struct {
    fn pair(b: [2]u8) error{Short}!u21 {
        if (b[1] == 0) return error.Short;
        return 65536 + @as(u21, b[1]);
    }
    fn triple(b: [3]u8) error{Invalid}!u21 {
        if (b[2] == 0) return error.Invalid;
        return b[2];
    }
    fn decode(n: u3, b: []const u8) u21 {
        const v = switch (n) {
            1 => b[0],
            2 => pair(b[0..2].*),
            3 => triple(b[0..3].*),
            else => unreachable,
        } catch return 17;
        return v;
    }
    pub fn start() u8 {
        if (decode(1, "a") != 97 or decode(2, "ab") != 65634) return 1;
        if (decode(3, "abc") != 99 or decode(2, "a\x00") != 17) return 2;
        return @intCast(decode(3, "ab\x00"));
    }
}.start, 17 };

pub const case_5140 = .{ struct {
    const R = struct { nested: struct { text: []const u8 }, nums: [2]u8, flag: ?bool };
    fn make(text: []const u8) !R {
        var r: R = .{ .nested = .{ .text = text }, .nums = .{ 3, 7 }, .flag = null };
        var local = [_]u8{9};
        set(&r, &local);
        return r;
    }
    pub fn start() u8 {
        const r = make("X") catch return 0;
        if (r.flag != null) return 1;
        return r.nested.text[0] + r.nums[0];
    }
    fn set(r: *R, local: *const [1]u8) void {
        r.nums[0] = local[0];
    }
}.start, 97 };

pub const case_5141 = .{ struct {
    const Dest = error{B};
    fn narrow(x: error{ A, B }!u8) Dest!u8 {
        return @errorCast(x);
    }
    fn check() u8 {
        return narrow(error.B) catch 42;
    }
    pub fn start() u8 {
        return check();
    }
}.start, 42 };

pub const case_5142 = .{ struct {
    noinline fn cast(comptime T: type, x: anytype) T {
        return @floatCast(x);
    }
    pub fn start() u8 {
        const y: f128 = 0x1.0000000000000001000000000001p0;
        const x = cast(f80, cast(f128, y));
        if (cast(f128, cast(f80, x)) != 0x1.0000000000000002p0) return 1;
        if (@as(u80, @bitCast(cast(f80, @as(f16, -0.0)))) != 1 << 79) return 2;
        return 42;
    }
}.start, 42 };

pub const case_5143 = .{ struct {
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
        const item = make("xyz");
        if (item.part) |*piece| return last(piece.decoded);
        return 0;
    }
}.start, 122 };

pub const case_5144 = .{ struct {
    fn get(n: u32) anyerror!u32 {
        if (n == 1) return error.Mid;
        if (n == 2) return error.Zed;
        if (n == 3) return error.Low;
        return 20;
    }
    fn code(e: anyerror) u32 {
        return if (e == error.Zed) 2 else if (e == error.Mid) 3 else 4;
    }
    fn pick(n: u32) u32 {
        const v = get(n) catch |e| switch (e) {
            error.Mid => |x| {
                return code(x);
            },
            error.Low => 5,
            else => |x| {
                return code(x) + 10;
            },
        };
        return v;
    }
    pub fn run() u32 {
        return pick(0) * 1000000 + pick(1) * 10000 + pick(2) * 100 + pick(3);
    }
}.run, 20031205 };

pub const case_5145 = .{ struct {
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
        return run(1);
    }
}.main, 0 };

pub const case_5146 = .{ struct {
    const Footer = struct { n: usize };
    fn down(mask: usize, addr: usize) usize {
        return addr & ~mask;
    }
    fn up(len: usize) usize {
        return (len + 7) & ~@as(usize, 7);
    }
    fn footer(user: []u8) *Footer {
        const base = down(7, @intFromPtr(user.ptr));
        return @ptrFromInt(base + up(user.len));
    }
    pub fn start() usize {
        var bytes: [32]u8 align(8) = undefined;
        return @intFromPtr(footer(bytes[1..10])) - @intFromPtr(&bytes);
    }
}.start, 16 };

pub const case_5147 = .{ struct {
    pub fn start() u8 {
        var x: ?[]const u8 = null;
        put(&x);
        return 0;
    }
    fn put(p: *?[]const u8) void {
        var buf = [_]u8{ 1, 2 };
        set(p, &buf);
    }
    fn set(p: *?[]const u8, _: []const u8) void {
        p.* = null;
    }
}.start, 0 };

pub const case_5148 = .{ struct {
    inline fn hasFn(comptime T: type, comptime name: []const u8) bool {
        if (!@hasDecl(T, name)) return false;
        return @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
    }
    fn Parser(comptime T: type) type {
        return struct {
            pub fn parse(n: u32) error{Bad}!T {
                if (n == 9) return error.Bad;
                return if (n > 4) .{ .str = "abc"[0 .. n - 4] } else .{ .int = n };
            }
        };
    }
    const Tok = union(enum) {
        int: u32,
        str: []const u8,
        pub const parse = Parser(@This()).parse;
    };
    fn go(comptime T: type, n: u32) error{Bad}!T {
        if (hasFn(T, "parse")) return T.parse(n);
        comptime unreachable;
    }
    pub fn start() u32 {
        if (go(Tok, 9)) |_| return 0 else |_| {}
        const a = go(Tok, 3) catch return 1;
        const b = go(Tok, 6) catch return 1;
        return a.int + @as(u32, @intCast(b.str.len)) + 37;
    }
}.start, 42 };

pub const case_5149 = .{ struct {
    fn flip(a: [2]u8) [2]u8 {
        return .{ a[1], a[0] };
    }
    fn pick(direct: bool) u32 {
        var src: [2]u8 = .{ 2, 7 };
        const saved = if (direct) src else flip(src);
        src[0] = 9;
        return saved[0] * 10 + saved[1];
    }
    pub fn start() u32 {
        if (pick(true) != 27) return 1;
        if (pick(false) != 72) return 2;
        return 0;
    }
}.start, 0 };

pub const case_5150 = .{ struct {
    const a = [_][]const []const u8{ &.{"a"}, &.{ "bc", "12", "extra" } };
    fn read() usize {
        return a[1].len + a[1][1].len + a[1][1][1];
    }
    pub fn main() usize {
        const folded = comptime read();
        return if (read() == folded) folded else 0;
    }
}.main, 55 };

pub const case_5151 = .{ struct {
    const Token = struct { loc: struct { start: u32, end: u32 } };
    pub fn start() u32 {
        var n: u32 = 0;
        var i: u32 = 0;
        while (i < 4) : (i += 1) {
            var tok = Token{ .loc = .{ .start = i, .end = 1 } };
            if (i == 2) tok.loc = .{ .start = tok.loc.start, .end = 39 };
            n += tok.loc.end;
        }
        return n;
    }
}.start, 42 };

pub const case_5152 = .{ struct {
    pub fn start() u8 {
        const S = struct { a: [2]u32 = .{ 1 << 29, 6 * 7 } };
        const s: S = .{};
        return if (s.a[0] == 0x20000000) @intCast(s.a[1]) else 0;
    }
}.start, 42 };

pub const case_5153 = .{ struct {
    const Options = struct {
        indent: usize = 4,
        trailing: ?struct { name: ?[]const u8 = null } = .{},
    };
    fn render(opts: Options) u8 {
        const trailing = opts.trailing orelse return 0;
        const name = trailing.name orelse return 1;
        return name[0];
    }
    fn run(path: []const u8) u8 {
        return render(.{ .trailing = .{ .name = path } });
    }
    pub fn start() u8 {
        if (render(.{}) != 1) return 2;
        return run("*");
    }
}.start, 42 };

pub const case_5154 = .{ struct {
    pub fn start() u8 {
        const a: f32 = 55.0 / 5;
        const b: f32 = 55 / 5.0;
        if (a != 11 or b != 11) return 1;
        if (5.0 / 2.0 != 2.5 or @as(f32, 5) / 2 != 2.5) return 2;
        return 42;
    }
}.start, 42 };

pub const case_5155 = .{ struct {
    const Symbol = enum {
        tee,
        line,
        fn seq(s: Symbol) *const [3:0]u8 {
            return switch (s) {
                .tee => "ab ",
                .line => "\x1bc ",
            };
        }
        fn bytes(s: Symbol, raw: bool) []const u8 {
            return switch (raw) {
                true => seq(s),
                false => switch (s) {
                    .tee => "|-",
                    .line => "|",
                },
            };
        }
    };
    fn append(s: Symbol, buf: []u8, at: usize) usize {
        const b = s.seq();
        buf[at..][0..b.len].* = b.*;
        return at + b.len;
    }
    pub fn start() u8 {
        var buf: [8]u8 = @splat(1);
        var s: Symbol = .tee;
        var n = append(s, &buf, 1);
        s = .line;
        n = append(s, &buf, n);
        if (buf[1] != 'a' or buf[4] != 0x1b or buf[7] != 1) return 1;
        if (s.seq()[3] != 0) return 2;
        if (s.bytes(true).len != 3 or s.bytes(false).len != 1) return 3;
        return @intCast(n + 35);
    }
}.start, 42 };

pub const case_5156 = .{ struct {
    const Item = struct { n: u8 };
    fn Table(comptime cols: usize) type {
        return struct {
            const Row = [cols]u8;
            fn fill(items: anytype) [items.len]Row {
                var rows: [items.len]Row = undefined;
                inline for (items, 0..) |item, i| rows[i] = @splat(item.n);
                return rows;
            }
        };
    }
    pub fn start() u8 {
        const items = [_]Item{ .{ .n = 7 }, .{ .n = 19 } };
        const rows = Table(3).fill(items);
        return rows[1][2];
    }
}.start, 19 };

pub const case_5157 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const a = blk: {
                if (true) {
                    break :blk @as(u8, 35);
                }
                break :blk @as(u8, 1);
            };
            const b = blk: {
                if (false) break :blk @as(u8, 2);
                break :blk @as(u8, 7);
            };
        };
        return S.a + S.b;
    }
}.start, 42 };

pub const case_5158 = .{ struct {
    const Op = union(enum) {
        none,
        write: Write,
        const Write = struct { data: []const []const u8 };
    };
    fn take(op: Op) u64 {
        return op.write.data[1][0] + op.write.data.len;
    }
    fn send(data: []const []const u8) u64 {
        return take(.{ .write = .{ .data = data } });
    }
    pub fn start() u64 {
        return send(&.{ "", "(" });
    }
}.start, 42 };

pub const case_5159 = .{ struct {
    fn pass(p: [*c]u8) [*c]u8 {
        return p;
    }
    pub fn start() u8 {
        var n: u8 = 11;
        const p = pass(&n);
        const q: *u8 = p;
        q.* += 1;
        const m: u8 = 30;
        const r: [*c]const u8 = &m;
        return n + r.?.*;
    }
}.start, 42 };

pub const case_5160 = .{ struct {
    fn skip(i: usize) bool {
        return i == 1;
    }
    fn count() u8 {
        var n: u8 = 0;
        inline for (0..4) |i| {
            if (skip(i)) {
                continue;
            }
            n += @intCast(i + 1);
        }
        return n;
    }
    pub fn start() u8 {
        return comptime count();
    }
}.start, 8 };

pub const case_5161 = .{ struct {
    fn read() u16 {
        const prefix = .{ undefined, 3 };
        var a = prefix ++ [1]u16{7} ++ .{ @as(u8, undefined), 5 };
        a[0] = 2;
        a[3] = 4;
        return a[0] + a[1] * 2 + a[2] * 3 + a[3] * 4 + a[4] * 5;
    }
    pub fn main() u16 {
        return read() + comptime read();
    }
}.main, 140 };

pub const case_5162 = .{ struct {
    fn first(a: []const u8, b: []const u8) u8 {
        for (a, b, 7..) |x, y, i| {
            if (x != y) return @intCast(i);
        }
        return 0;
    }
    pub fn main() u8 {
        return first("abc", "axy");
    }
}.main, 8 };

pub const case_5163 = .{ struct {
    fn head(s: []const u8) usize {
        return s[0] + s.len;
    }
    fn forward(xs: anytype) usize {
        return head(xs[0]);
    }
    inline fn bridge(xs: anytype) usize {
        return forward(xs);
    }
    fn mix(s: []u8, t: []const u8) usize {
        return bridge(.{s}) + bridge(.{t});
    }
    pub fn start() usize {
        var a = [_]u8{ 9, 23 };
        return mix(&a, "ok");
    }
}.start, 124 };

pub const case_5164 = .{ struct {
    fn Family(comptime n: usize) type {
        return struct {
            pub const Part = struct {
                data: [n]u8,
                pub fn make(data: [n]u8) error{Bad}!Part {
                    if (data[0] == 0) return error.Bad;
                    return .{ .data = data };
                }
            };
        };
    }
    const Pair = Family(2);
    const Whole = struct {
        part: Pair.Part,
        fn make(data: *const [4]u8) error{Bad}!Whole {
            return .{ .part = try .make(data[1..3].*) };
        }
    };
    pub fn start() u8 {
        const p = Whole.make(&.{ 1, 2, 42, 4 }) catch return 0;
        return p.part.data[1];
    }
}.start, 42 };

pub const case_5165 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { value: T, tag: u8 };
    }
    fn make(comptime T: type, x: T) Box(T) {
        return .{ .value = x, .tag = 2 };
    }
    fn read(comptime T: type, extra: u8, box: Box(T), tail: u8) u8 {
        return @as(u8, @intCast(box.value)) + box.tag + extra + tail;
    }
    pub fn start() u8 {
        const a = make(u64, 5);
        const b = Box(u32){ .value = 13, .tag = 2 };
        return read(Input, 1, a, 3) + read(u32, 7, b, 9);
    }
    const Input = u64;
}.start, 42 };

pub const case_5166 = .{ struct {
    const same = *const [2]u8 == *const [2]u8;
    fn matches(comptime P: type) bool {
        return P == *const i32;
    }
    pub fn answer() u8 {
        const T = i32;
        if (*const u8 == *u8) return 1;
        if (?*T != ?*i32) return 2;
        if (*T == ?*T or *T == *c_int) return 3;
        const A = [3:0]u8;
        if (*const A != @TypeOf("abc")) return 4;
        if (@TypeOf("abc") == *const [3]u8) return 5;
        if (*[3:0]u8 == *const [3:0]u8 or *[2]u8 == *[3]u8) return 6;
        if (!same or !matches(*const i32) or matches(*i32)) return 7;
        if (*u32 == *align(4) u32 or *align(1) [2]u8 == *[2]u8) return 8;
        return 42;
    }
}.answer, 42 };

pub const case_5167 = .{ struct {
    const Pair = extern struct { c: [*c]const u8, many: [*]const u8 };
    pub fn start() u8 {
        const p = Pair{ .c = null, .many = "az" };
        if (p.c != null or @intFromPtr(p.many) == 0) return 0;
        return p.many[1] - p.many[0];
    }
}.start, 25 };

pub const case_5168 = .{ struct {
    fn swap(comptime T: type, a: *T, b: *T) void {
        const old = a.*;
        a.* = b.*;
        b.* = old;
    }
    fn run(comptime T: type, xs: []T, ys: []T, i: usize) void {
        const View = struct {
            left: []T,
            right: []T,
            fn exchange(v: @This(), j: usize) void {
                swap(T, &v.left[0], &v.left[j]);
            }
        };
        const view = View{ .left = xs, .right = ys };
        view.exchange(i);
    }
    pub fn start() usize {
        var a = [_][]const u8{ "a", "xyz" };
        var b = [_][]const u8{ "b", "cd" };
        run([]const u8, &a, &b, 0);
        return a[0].len * 10 + a[1].len + a[0][0];
    }
}.start, 110 };

pub const case_5169 = .{ struct {
    const E = enum(i8) { a = 9, b = -2, c = 3 };
    fn exchange(comptime T: type, a: *T, b: *T) void {
        const tmp = a.*;
        a.* = b.*;
        b.* = tmp;
    }
    fn pass(ctx: anytype) void {
        var i: usize = 1;
        while (i < 3) : (i += 1) ctx.step(i);
    }
    fn run(comptime T: type, items: []T) void {
        const C = struct {
            data: []T,
            pub fn step(self: @This(), i: usize) void {
                if (self.data[i] < self.data[i - 1]) exchange(T, &self.data[i], &self.data[i - 1]);
            }
        };
        pass(C{ .data = items });
    }
    fn Select(comptime T: type) type {
        var values = @typeInfo(T).@"enum".field_values[0..3].*;
        run(comptime_int, &values);
        if (values[0] != -2 or values[1] != 3 or values[2] != 9) @compileError("wrong order");
        return u32;
    }
    pub fn start() usize {
        return @sizeOf(Select(E));
    }
}.start, 4 };

pub const case_5170 = .{ struct {
    const Item = struct { x: u32 };
    const Outer = struct {
        x: Box(Item, Context),
        y: Box(u16, Context),
        const Context = struct {};
        fn Box(comptime T: type, comptime C: type) type {
            return struct {
                v: ?T,
                const ContextType = C;
            };
        }
    };
    pub fn start() u8 {
        return @sizeOf(Outer) + 30;
    }
}.start, 42 };

pub const case_5171 = .{ struct {
    fn run(i: usize) u8 {
        var v = [_]@Vector(3, u8){ .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 7, 8, 9 }, .{ 10, 11, 12 } };
        @memmove(v[i..].ptr, v[0..2]);
        @memcpy(v[3..].ptr, v[2..3]);
        if (v[1][2] != 3 or v[3][0] != 4) return 3;
        @memset(v[0..2], v[3]);
        return v[0][0] * 10 + v[1][2];
    }
    pub fn main() u8 {
        return comptime run(1);
    }
}.main, 46 };

pub const case_5172 = .{ struct {
    var sink: ?*anyopaque = null;
    const Handle = struct { ctx: ?*anyopaque };
    fn use(args: anytype) u8 {
        sink = args[0].ctx;
        return if (args[0].ctx != null) 42 else 0;
    }
    pub fn start() u8 {
        var n: u8 = 3;
        const handle = Handle{ .ctx = &n };
        return use(.{handle});
    }
}.start, 42 };

pub const case_5173 = .{ struct {
    const V = union(enum) {
        n: u8,
        s: []const u8,
        e,
        pub const ten: V = .{ .n = 10 };
        pub const hi: V = .{ .s = "hi" };
        pub const none: V = .e;
        fn get(v: V) u8 {
            return switch (v) {
                .n => |n| n,
                .s => |s| @intCast(s.len),
                .e => 30,
            };
        }
    };
    fn two(a: V, b: V) u8 {
        return a.get() + b.get();
    }
    fn same(v: V) V {
        return v;
    }
    pub fn start() u8 {
        if (same(.ten).get() != 10) return 1;
        return two(.ten, .hi) + V.get(.none);
    }
}.start, 42 };

pub const case_5174 = .{ struct {
    fn widths(expected: anytype, actual: @TypeOf(expected)) u32 {
        return 10 * @bitSizeOf(expected) + @bitSizeOf(actual);
    }
    pub fn start() u32 {
        return widths(enum(u3) { a }, enum(u5) { b }) + widths(u4, u7);
    }
}.start, 82 };

pub const case_5175 = .{ struct {
    pub fn start() u8 {
        var buf = [_]u8{ 2, 3 };
        if (get(&buf)) |p| {
            if (p[0] != 2) return 1;
            p[1] = 42;
        } else return 7;
        return buf[1];
    }
    fn get(_: []u8) ?[*]u8 {
        return null;
    }
}.start, 7 };

pub const case_5176 = .{ struct {
    fn score(n: u16) usize {
        const rows: [3][2]u16 = @splat(.{ 17, n });
        return rows.len * 100 + rows[1].len * 10 + rows[2][1];
    }
    pub fn start() usize {
        return score(513);
    }
}.start, 833 };

pub const case_5177 = .{ struct {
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
        const x = read(2) catch |err| return if (err == error.Other) 17 else 9;
        return @intCast(x);
    }
}.start, 42 };

pub const case_5178 = .{ struct {
    const E = enum(u33) { x };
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
}.start, 2 };

pub const case_5179 = .{ struct {
    var bytes = [3]u8{ 1, 2, 42 };
    fn write(T: type, out: *T) void {
        out.* = &bytes;
    }
    fn get(T: type, U: type) error{Bad}!T {
        var p: T = undefined;
        write(U, &p);
        return p;
    }
    pub fn start() u8 {
        const p = get(*const [3]u8, *const [3]u8) catch return 1;
        return p[2];
    }
}.start, 42 };

pub const case_5180 = .{ struct {
    const Pair = struct { n: u8, b: [2]u8 };
    fn sum(count: u8) u8 {
        var n: u8 = 0;
        var result: u8 = 0;
        while (n < count) : (n += 1) {
            var p: Pair = .{ .n = n, .b = .{ 2, 7 } };
            p.n += 1;
            p.b[0] += n;
            result += p.n + p.b[0] + p.b[1];
        }
        return result;
    }
    pub fn start() u8 {
        return sum(3);
    }
}.start, 36 };

pub const case_5181 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const Handler = ?fn ([*c]const u8) callconv(.c) void;
            fn take(comptime h: Handler) u8 {
                return if (h != null) 42 else 0;
            }
            fn cb(_: ?[*:0]const u8) callconv(.c) void {}
        };
        return S.take(S.cb);
    }
}.start, 42 };

pub const case_5182 = .{ struct {
    const U = union(enum) { a: u8, b: u8 };
    const R = struct { a: *const U, extra: []const u8 = &.{} };
    fn sum(rs: []R) u8 {
        var result: u8 = 0;
        for (rs) |*r| {
            var buf = [_]u8{ result + 3, result + 10 };
            r.extra.ptr = &buf;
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
}.main, 33 };

pub const case_5183 = .{ struct {
    const builtin = @import("builtin");
    const T = struct { call: *const fn (u8) u8 };
    const R = struct { ops: *const T };
    fn make() R {
        return .{ .ops = &.{ .call = switch (os) {
            .windows => wrong,
            else => selected,
        } } };
    }
    fn wrong(_: i8) u8 {
        return 0;
    }
    fn add(x: u8) u8 {
        return x + 2;
    }
    fn mul(x: u8) u8 {
        return x * 3;
    }
    pub fn start() u8 {
        return make().ops.call(5);
    }
    const os = builtin.os.tag;
    const selected = mul;
}.start, 15 };

pub const case_5184 = .{ struct {
    const Name = enum(u8) { empty, item };
    const Value = enum(u8) { first = 13, second = 29 };
    fn sum(items: []const u8, force: bool) u8 {
        var total: u8 = 0;
        for (items) |n| {
            var name: Name = .empty;
            var value: Value = undefined;
            if (n != 0) {
                name = .item;
                value = if (n == 1) .first else .second;
            }
            if (name != .empty or force) total += @backingInt(value);
        }
        return total;
    }
    pub fn start() u8 {
        return sum(&.{ 1, 0, 2 }, false);
    }
}.start, 42 };

pub const case_5185 = .{ struct {
    const Limits = struct {
        fn limit(comptime T: type) comptime_int {
            return (1 << @bitSizeOf(T)) - 1;
        }
    };
    fn Box(comptime T: type) type {
        return struct {
            n: T = Limits.limit(u8),
            fn read() T {
                const x: @This() = .{};
                return x.n;
            }
        };
    }
    pub fn start() u16 {
        return Box(u16).read();
    }
}.start, 255 };

pub const case_5186 = .{ struct {
    const U = union(enum) { number: u8, other };
    fn get(n: u8) error{Bad}!?U {
        if (n == 0) return null;
        return .{ .number = n };
    }
    fn Reply(comptime T: type) type {
        return struct { body: union(enum) { result: T, failed } };
    }
    fn send(comptime T: type, value: T) u8 {
        const msg: Reply(T) = .{ .body = .{ .result = value } };
        return if (msg.body.result) |r| r.number else 2;
    }
    fn run(n: u8) u8 {
        if (get(n)) |item| return send(?U, item) else |_| return 5;
    }
    pub fn start() u8 {
        return run(0) + run(40);
    }
}.start, 42 };

pub const case_5187 = .{ struct {
    fn check(T: type, visited: []const type) bool {
        for (visited) |V| if (T == V) return false;
        const more = visited ++ .{T};
        return verify(more);
    }
    fn verify(xs: []const type) bool {
        return xs.len == 2 and xs[0] == u16 and xs[1] == u8;
    }
    pub fn start() u8 {
        if (comptime check(u8, &.{})) return 1;
        if (comptime check(u16, &.{u8})) return 2;
        if (!comptime check(u8, &.{u16})) return 3;
        return 42;
    }
}.start, 42 };

pub const case_5188 = .{ struct {
    const F = *const fn (usize) usize;
    const G = *const fn (u32) usize;
    const C = *const fn (usize) callconv(.c) usize;
    var slot: ?F align(8) = null;
    pub fn start() u8 {
        _ = @atomicLoad(?F, &slot, .seq_cst);
        return 0;
    }
}.start, 0 };

pub const case_5189 = .{ struct {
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
        saved = @intFromPtr(args[0]);
        return args[0].n + p.n;
    }
}.start, 42 };

pub const case_5190 = .{ struct {
    fn both(a: ?u8, b: ?u8) bool {
        const ok = blk: {
            _ = a orelse break :blk false;
            _ = b orelse break :blk false;
            break :blk true;
        };
        return ok;
    }
    pub fn start() u8 {
        if (both(null, 1) or both(1, null)) return 1;
        return if (both(1, 2)) 42 else 2;
    }
}.start, 42 };

pub const case_5191 = .{ struct {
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
        return run(struct { b: struct { z: void = {} } = .{}, n: u8 });
    }
}.start, 17 };

pub const case_5192 = .{ struct {
    fn next(n: *u8) u8 {
        n.* += 1;
        return n.*;
    }
    pub fn main() u8 {
        var n: u8 = 199;
        const t = .{ next(&n), 513, next(&n) };
        const a: [3:0x1234]u16 = t;
        if (n != 201 or a.len != 3) return 1;
        if (a[0] != 200 or a[1] != 513 or a[2] != 201) return 2;
        if (a[3] != 0x1234) return 3;
        return 0;
    }
}.main, 0 };

pub const case_5193 = .{ struct {
    const Ns = struct {
        pub const core = struct {
            pub const implementation = struct {
                pub const Item = struct {
                    pub const width = 42;
                };
                pub const Empty = struct {
                    pub const width = 0;
                };
            };
        };
    };
    fn Box(comptime T: anytype) type {
        comptime if (T.width == 0) @compileError("empty");
        return struct {
            pub const size = T.width;
        };
    }
    pub fn start() u8 {
        const T = Result;
        return T.size;
    }
    const Result = Box(Ns.core.implementation.Item);
}.start, 42 };

pub const case_5194 = .{ struct {
    fn pair(x: u8, y: u8) @Tuple(&.{ u8, u8 }) {
        return .{ x, y };
    }
    fn read(a: u8, rows: anytype, b: u8) u8 {
        return a + rows[0][0] - rows[0][1] - b;
    }
    pub fn start() u8 {
        const row = comptime pair(81, 9);
        return read(4, .{row}, 3);
    }
}.start, 73 };

pub const case_5195 = .{ struct {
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
        const all = [_]Feature{ .{ .n = 7 }, .{ .n = 2 } };
    };
}.start, 42 };

pub const case_5196 = .{ struct {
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
        return n * h.ops.read(h.ptr);
    }
}.start, 42 };

pub const case_5197 = .{ struct {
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
        const n = decode(1);
        return events + n;
    }
}.main, 234 };

pub const case_5198 = .{ struct {
    fn add(p: *u8, n: u8) void {
        p.* += n;
    }
    fn f(x: u8, p: *u8) u8 {
        var y: u8 = 1;
        defer p.* += 10;
        switch (x) {
            0 => {
                y += 2;
            },
            1 => {
                defer add(p, 3);
                p.* += 1;
                return 7;
            },
            2 => {
                defer add(p, 2);
                y += 4;
            },
            3 => return 8,
            else => {
                p.* += 5;
                return 9;
            },
        }
        p.* += y;
        return y;
    }
    fn run(x: u8) u8 {
        var n: u8 = 0;
        const v = f(x, &n);
        return v + n;
    }
    pub fn start() u8 {
        if (run(0) != 16) return 1;
        if (run(1) != 21) return 2;
        if (run(2) != 22) return 3;
        if (run(3) != 18) return 4;
        if (run(4) != 24) return 5;
        return 0;
    }
}.start, 0 };

pub const case_5199 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            val: T,
            fn init(n: T) @This() {
                return .{ .val = n };
            }
            fn get(self: @This()) T {
                return self.val;
            }
        };
    }
    fn Impl(comptime T: type) type {
        return struct {
            const box: Box(T) = .init(21);
            fn get() T {
                return box.get();
            }
        };
    }
    pub fn start() u8 {
        return @intCast(Impl(u8).get() + Impl(u16).get());
    }
}.start, 42 };

pub const case_5200 = .{ struct {
    const Handle = struct { ctx: *anyopaque };
    const Item = struct { n: u8 };
    const Options = struct { item: ?*Item = null };
    var saved: usize = 0;
    pub fn start() u8 {
        var owner = Item{ .n = 2 };
        return run(.{ .ctx = &owner });
    }
    fn run(h: Handle) u8 {
        var x = Item{ .n = 40 };
        take(h, .{ .item = &x }) catch |err| {
            if (err == error.Done) return x.n;
            return 1;
        };
        return 0;
    }
    fn take(h: Handle, opt: Options) !void {
        add(h, opt);
        return error.Done;
    }
    fn add(h: Handle, opt: Options) void {
        const p: *Item = @ptrCast(@alignCast(h.ctx));
        const item = opt.item.?;
        item.n += p.n;
    }
}.start, 42 };

pub const case_5201 = .{ struct {
    pub fn start() u8 {
        var tmp: ?u8 = 42;
        var sum: u8 = 0;
        while (tmp) |v| {
            tmp = null;
            sum += v;
        }
        return sum;
    }
}.start, 42 };

pub const case_5202 = .{ struct {
    const Ref = enum(u32) {
        a,
        b,
        c,
        none = 99,
        _,
        const count = @typeInfo(@This()).@"enum".field_names.len - 1;
        fn index(r: Ref) usize {
            return @backingInt(r) - count;
        }
    };
    pub fn start() usize {
        const r: Ref = @fromBackingInt(45);
        return r.index();
    }
}.start, 42 };

pub const case_5203 = .{ struct {
    const Current = Record(null);
    const Empty = Inner(7, "");
    fn Record(comptime name: ?[]const u8) type {
        return Inner(7, name);
    }
    fn Inner(comptime fallback: u8, comptime name: ?[]const u8) type {
        return struct {
            fn read() u8 {
                if (name) |bytes| return if (bytes.len == 0) 3 else bytes[0];
                return fallback;
            }
        };
    }
    pub fn start() u8 {
        if (Record(null).read() != 7 or Empty.read() != 3) return 1;
        return Current.read();
    }
}.start, 7 };

pub const case_5204 = .{ struct {
    fn read(items: anytype) usize {
        const p = @typeInfo(@TypeOf(items)).pointer;
        const item: ?type = if (p.size == .slice) p.child else null;
        if (item == u8) return 1;
        return items.len + 41;
    }
    pub fn start() usize {
        const Node = struct { children: []const @This() };
        var nodes = [_]Node{.{ .children = &.{} }};
        const view: []const Node = &nodes;
        return read(view);
    }
}.start, 42 };

pub const case_5205 = .{ struct {
    fn V(comptime T: type) type {
        return @Struct(.auto, null, &.{"x"}, &.{@Vector(4, T)}, &.{.{}});
    }
    fn Family(comptime T: type) type {
        return struct {
            const Vec = V(T);
        };
    }
    const A = Family(u8);
    const Box = struct { u: union(enum) { a: u8, b: u8 } };
    fn read(p: *const Box) u8 {
        const out: A.Vec = switch (p.u) {
            .a => |v| blk: {
                const n = v + 1;
                break :blk .{ .x = @splat(n) };
            },
            .b => |v| .{ .x = @splat(v) },
        };
        return out.x[2];
    }
    pub fn start() u8 {
        return read(&.{ .u = .{ .a = 20 } }) + read(&.{ .u = .{ .b = 21 } });
    }
}.start, 42 };

pub const case_5206 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            n: u8,
            inline fn make() @This() {
                comptime {
                    return .{ .n = 3 };
                }
            }
            fn get(self: @This()) ?T {
                return if (self.n == 3) .yes else null;
            }
        };
    }
    const E = enum(u8) { yes = 42 };
    const box = Box(E).make();
    pub fn start() u8 {
        return @backingInt(box.get().?);
    }
}.start, 42 };

pub const case_5207 = .{ struct {
    const Row = struct { n: u32 };
    fn read(n: u32) u32 {
        var sum: u32 = 0;
        var i: u32 = 0;
        while (i < n) : (i += 1) {
            const row = blk: {
                const idx: ?u32 = if (i < 3) i else null;
                if (idx) |x| {
                    switch (x) {
                        0, 1 => {
                            sum += 2;
                            continue;
                        },
                        else => break :blk Row{ .n = 3 },
                    }
                }
                const other: ?Row = if (i == 3) .{ .n = 35 } else null;
                break :blk other orelse continue;
            };
            sum += row.n;
        }
        return sum;
    }
    pub fn start() u32 {
        return read(5);
    }
}.start, 42 };

pub const case_5208 = .{ struct {
    const E = enum(u32) { a = 3, b = 4, c = 30 };
    fn pick(x: u8) error{Bad}!u8 {
        const value: E = switch (x) {
            0 => .a,
            else => name: {
                const y = x + 1;
                if (y == 2) {
                    return error.Bad;
                } else if (y == 3) {
                    return 4;
                }
                break :name E.c;
            },
        };
        return @intCast(@backingInt(value));
    }
    pub fn start() u8 {
        return (pick(0) catch 0) + (pick(1) catch 5) + (pick(2) catch 0) + (pick(3) catch 0);
    }
}.start, 42 };

pub const case_5209 = .{ struct {
    const table = blk: {
        @setEvalBranchQuota(18001);
        break :blk build();
    };
    fn put(low: *u64, high: *u64, n: u64) void {
        const total = @as(u128, n) * 0x1_0000_0000_0000_0003 +% 7;
        low.* = @truncate(total);
        high.* = @truncate(total >> 64);
    }
    fn build() [16]u64 {
        var bins: [16]u64 = undefined;
        for (0..9000) |i| put(&bins[i % 8], &bins[8 + i % 8], i);
        return bins;
    }
    pub fn start() u8 {
        return if (table[7] == 27004 and table[8] == 8992) 42 else 1;
    }
}.start, 42 };

pub const case_5210 = .{ struct {
    const P = packed struct(u32) { data: u32 };
    fn Box(comptime T: type) type {
        return struct {
            const Entry = struct { ptr: *T };
            fn get(ptr: *P) error{Bad}!Entry {
                return .{ .ptr = ptr };
            }
        };
    }
    pub fn start() u32 {
        var p = P{ .data = 42 };
        const e = Box(P).get(&p) catch unreachable;
        return e.ptr.data;
    }
}.start, 42 };

pub const case_5211 = .{ struct {
    const R = struct { saved: []u8, address: usize, ptr: [*]const u8 };
    fn gather(r: *R, out: [][]u8, parts: []const []u8) void {
        for (parts, 0..) |buf, i| out[i] = buf;
        out[parts.len] = r.saved[1..];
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

pub const case_5212 = .{ struct {
    const A = struct { n: u8, pad: u8 };
    fn read(a: anytype) u8 {
        return a.n;
    }
    pub fn start() u8 {
        const a = A{ .n = 3, .pad = 9 };
        const b = B{ .n = 5, .pad = 1 };
        return read(a) * 10 + read(b);
    }
    const B = struct { pad: u8, n: u8 };
}.start, 35 };

pub const case_5213 = .{ struct {
    const Item = union(enum) { empty, number: u8 };
    pub fn start() u8 {
        var values = [_]Item{ .{ .number = 19 }, .empty, .{ .number = 23 } };
        const items: []Item = &values;
        return read(items);
    }
    fn read(items: anytype) u8 {
        var sum: u8 = 0;
        for (items) |item| switch (item) {
            .empty => {},
            .number => |n| sum += n,
        };
        return sum;
    }
}.start, 42 };

pub const case_5214 = .{ struct {
    fn middle(p: anytype) u8 {
        return if (p.*) |q| q.* else 2;
    }
    pub fn start() u8 {
        return middle(@as(*const ?*const u8, &&31)) + middle(@as(*const ?*const u8, &null));
    }
}.start, 33 };

pub const case_5215 = .{ struct {
    fn check(comptime S: type, n: S, comptime D: type, expected: D) u8 {
        const x: D = @intCast(n);
        return @intFromBool(x == expected);
    }
    pub fn start() u8 {
        return check(i140, (1 << 64) - 1, u64, (1 << 64) - 1);
    }
}.start, 1 };

pub const case_5216 = .{ struct {
    const Node = struct { waiter: ?noreturn, n: u8, other: ?u32 };
    fn run() u8 {
        var v: Node = .{ .n = 42, .waiter = undefined, .other = undefined };
        v.other = null;
        if (v.other != null) return 1;
        return v.n;
    }
    pub fn start() u8 {
        return run();
    }
}.start, 42 };

pub const case_5217 = .{ struct {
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
        return probe(0, 0);
    }
}.start, 119 };

pub const case_5218 = .{ struct {
    fn pick(n: u8, a: []const u8, b: []u8, hits: *u32) u32 {
        const bytes = out: {
            const enabled = n != 0;
            if (enabled) {
                const first = n == 1;
                if (first) break :out a;
                if (n == 2) break :out b[1..];
            }
            hits.* += 1;
            break :out b;
        };
        return bytes[0] + @as(u32, @intCast(bytes.len));
    }
    pub fn start() u32 {
        var hits: u32 = 0;
        var b = [_]u8{ 10, 20, 30 };
        const x = pick(0, "a", &b, &hits);
        const y = pick(1, "a", &b, &hits);
        const z = pick(2, "a", &b, &hits);
        const w = pick(3, "a", &b, &hits);
        return x + y + z + w + hits * 100;
    }
}.start, 346 };

pub const case_5219 = .{ struct {
    noinline fn check(comptime T: type, x: T, y: T) u8 {
        if ((x & y) != 112091630394352483958813044210103493120) return 1;
        if ((x | y) != -176540829243833727255509396017464646) return 2;
        if ((-3138550867693340381804467255963520386890570605063524668758 ^ x) != -112268171223596317686068553606120957766) return 3;
        if (~x != -3138550867693340381916382345528629037122128139877610697233) return 4;
        if (~y != 3138550867693340381804467255963520386890570605063524668757) return 5;
        return 42;
    }
    fn known(comptime T: type, comptime x: T, comptime y: T) u8 {
        if (~y != 3138550867693340381804467255963520386890570605063524668757) return 6;
        if ((x & y) != 112091630394352483958813044210103493120) return 7;
        if ((x | y) != -176540829243833727255509396017464646) return 8;
        if ((x ^ y) != -112268171223596317686068553606120957766) return 9;
        if (~x != -3138550867693340381916382345528629037122128139877610697233) return 10;
        return check(T, x, y);
    }
    pub fn start() u8 {
        return known(i192, 3138550867693340381916382345528629037122128139877610697232, -3138550867693340381804467255963520386890570605063524668758);
    }
}.start, 42 };

pub const case_5220 = .{ struct {
    const A = extern struct { len: usize, ptr: [*]u32 };
    const B = extern struct { ptr: [*]A, len: usize };
    const U = union(enum(u8)) { a: A, b: B, c: []const u8, d: []U };
    fn size(u: U) usize {
        return switch (u) {
            inline else => |v| v.len,
        };
    }
    fn length(u: U) usize {
        const Tag = @typeInfo(U).@"union".tag_type.?;
        const info = @typeInfo(Tag).@"enum";
        inline for (info.field_names, info.field_values) |name, value| {
            if (value == @backingInt(u)) return @field(u, name).len;
        }
        unreachable;
    }
    pub fn run() u8 {
        const u = U{ .c = "abc" };
        return @intCast(length(u) + size(u));
    }
}.run, 6 };

pub const case_5221 = .{ struct {
    const R = struct {
        g: ?Other,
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
}.start, 0 };

pub const case_5222 = .{ struct {
    fn pick(n: u8) u8 {
        const E = error{ Z, A, Q };
        var x = E.A;
        if (n == 1) x = error.Z;
        if (n == 2) x = error.Q;
        switch (x) {
            error.A => {},
            inline else => |v| comptime if (v == error.A) @compileError("excluded"),
        }
        switch (x) {
            error.A => {},
            inline else => |v| return if (v == error.Z) 73 else 19,
        }
        return 42;
    }
    pub fn answer() u8 {
        if (pick(1) != 73 or pick(2) != 19) return 0;
        return pick(0);
    }
}.answer, 42 };

pub const case_5223 = .{ struct {
    pub fn main() u8 {
        var p = "ab";
        const first = p[0 .. p.len + 1].*;
        p = "cd";
        const second = p.*;
        const tail = "xyz"[1..4].*;
        return first[0] + first[2] + second[1] + second[2] + tail[2];
    }
}.main, 197 };

pub const case_5224 = .{ struct {
    const Other = struct { n: u32 };
    const Outer = struct {
        const State = struct { n: u32 };
        const Child = struct { ptr: *State };
    };
    const Input = Outer.State;
    fn read(p: *Input) u32 {
        const child = Outer.Child{ .ptr = p };
        return child.ptr.n;
    }
    pub fn start() u32 {
        var state = Input{ .n = 42 };
        return read(&state);
    }
}.start, 42 };

pub const case_5225 = .{ struct {
    const Payload = struct { value: u8 };
    const Symbol = union(enum) { empty, item: Payload };
    const Node = struct { symbol: Symbol };
    fn read(node: *Node) u8 {
        switch (node.symbol) {
            .empty => return 0,
            .item => |*payload| {
                payload.value = 4;
                return payload.value;
            },
        }
    }
    pub fn start() u8 {
        var n = Node{ .symbol = .{ .item = .{ .value = 42 } } };
        return read(&n);
    }
}.start, 4 };

pub const case_5226 = .{ struct {
    const Kind = enum { a, b };
    fn make(comptime name: []const u8) fn (u8) u8 {
        return struct {
            fn f(n: u8) u8 {
                return n + name[0];
            }
        }.f;
    }
    const rows = .{
        .{ Kind.a, fn (u8) u8, make("!") },
        .{ Kind.b, fn (u8) u8, make("(") },
    };
    fn apply(comptime Sig: type, cb: *const Sig) u8 {
        return cb(2);
    }
    fn choose(k: Kind) u8 {
        inline for (rows) |row| {
            if (k == row[0]) return apply(row[1], row[2]);
        }
        return 1;
    }
    pub fn start() u8 {
        if (choose(.a) != 35) return 3;
        return choose(.b);
    }
}.start, 42 };

pub const case_5227 = .{ struct {
    const E = enum(u8) { a = 5, b = 37 };
    pub fn start() u8 {
        const a = [_]E{.a};
        const c = a ++ [_]E{.b};
        return @backingInt(c[0]) + @backingInt(c[1]);
    }
}.start, 42 };

pub const case_5228 = .{ struct {
    const E = error{Wrong};
    fn run(cases: anytype, comptime f: *const fn (case: anytype) E!void) !void {
        for (cases) |tc| try f(tc);
    }
    pub fn start() u8 {
        const cases = [_]struct { value: u8 }{.{ .value = 41 }};
        const F = struct {
            fn check(tc: anytype) E!void {
                if (tc.value != 42) return error.Wrong;
            }
        };
        run(cases, F.check) catch return 42;
        return 0;
    }
}.start, 42 };

pub const case_5229 = .{ struct {
    fn join(lo: u32, hi: u32) u64 {
        const pair = [2]u32{ lo, hi };
        return @bitCast(pair);
    }
    pub fn start() u8 {
        const word = join(0x12345678, 0x9abcdef0);
        return if (word == 0x9abcdef012345678) 42 else 0;
    }
}.start, 42 };

pub const case_5230 = .{ struct {
    const Row = struct { label: []const u8 };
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
    const item: Item = .init(&.{ .{ .label = "a" }, .{ .label = "b" } });
    fn read(i: usize) u8 {
        switch (i) {
            item.index("b") => return 42,
            else => return 0,
        }
    }
    pub fn start() u8 {
        return read(1);
    }
}.start, 42 };

pub const case_5231 = .{ struct {
    fn Box(comptime F: type) type {
        return struct {
            pub const Callback = F;
            pub fn callback() type {
                return F;
            }
        };
    }
    fn payload(comptime F: type) type {
        const R = @typeInfo(@typeInfo(F).pointer.child).@"fn".return_type.?;
        return @typeInfo(R).error_union.payload;
    }
    fn Func(comptime T: type, comptime S: type) type {
        const E = if (S == u8) error{Bad} else error{Other};
        return *const fn (S) E!T;
    }
    fn Payload() type {
        var types: [2]type = undefined;
        types[0] = void;
        types[1] = u8;
        return @Union(.auto, enum { none, x }, &.{ "none", "x" }, &types, &@splat(.{}));
    }
    const Input = struct { n: u8 };
    fn length(rows: anytype) usize {
        var len: usize = 0;
        for (rows) |row| {
            len += row.@"0".len;
        }
        return len;
    }
    inline fn size(comptime U: type, comptime S: type) usize {
        comptime {
            var rows: [1]struct { []const u8, Func(U, S) } = undefined;
            const f = struct {
                fn parse(x: S) error{Other}!U {
                    return .{ .x = x.n };
                }
            }.parse;
            rows[0] = .{ "test", f };
            return rows[0][0].len;
        }
    }
    pub fn start() u8 {
        const U = Payload();
        if (size(U, *Input) != 4) return 6;
        const B = Box(Func(U, u8));
        if (payload(B.Callback) != U) return 2;
        if (payload(B.callback()) != U) return 3;
        const F = Func(U, u8);
        const Row = struct { []const u8, F };
        const Field = @typeInfo(Row).@"struct".field_types[1];
        if (payload(Field) != U) return 4;
        const len = comptime blk: {
            var rows: [1]Row = undefined;
            const f = struct {
                fn parse(x: u8) !U {
                    return .{ .x = x };
                }
            }.parse;
            rows[0] = .{ "hello", f };
            break :blk length(rows);
        };
        if (len != 5) return 5;
        return if (payload(Func(U, u8)) == U) 42 else 1;
    }
}.start, 42 };

pub const case_5232 = .{ struct {
    pub fn start() u8 {
        const Item = struct { x: u16 };
        const Scope = struct {
            fn run() u8 {
                const Batch = struct { items: [@sizeOf(Item)]Item };
                const b = Batch{ .items = undefined };
                return @sizeOf(Batch) + b.items.len;
            }
        };
        return Scope.run();
    }
}.start, 6 };

pub const case_5233 = .{ struct {
    pub fn start() u8 {
        return n;
    }
    const n: u8 align(64) linksection(section) = 9;
    const section = ".rodata";
}.start, 9 };

pub const case_5234 = .{ struct {
    const Buffer = union(enum) { bytes: []u8, empty };
    const Entry = struct { addr: usize, len: usize };
    const Queue = struct {
        entries: []Entry,
        fn next(q: *Queue, i: usize) !*Entry {
            if (i >= q.entries.len) return error.Full;
            return &q.entries[i];
        }
        fn read(q: *Queue, b: Buffer) !*Entry {
            const e = try q.next(1);
            switch (b) {
                .bytes => |bytes| prepare(e, bytes),
                .empty => return error.Empty,
            }
            return e;
        }
    };
    var saved: Entry = undefined;
    pub fn start() u8 {
        var entries: [2]Entry = undefined;
        var queue = Queue{ .entries = &entries };
        var bytes = [_]u8{ 1, 40, 3 };
        const e = queue.read(.{ .bytes = bytes[1..] }) catch return 1;
        if (e.addr != @intFromPtr(&bytes[1])) return 2;
        return bytes[1] + @as(u8, @intCast(e.len));
    }
    fn prepare(e: *Entry, bytes: []u8) void {
        e.* = .{ .addr = @intFromPtr(bytes.ptr), .len = bytes.len };
    }
}.start, 42 };

pub const case_5235 = .{ struct {
    const V = @Vector(2, u129);
    fn same(expected: anytype, actual: @TypeOf(expected)) bool {
        return @reduce(.And, expected[0] == actual[0]) and @reduce(.And, expected[1] == actual[1]);
    }
    fn check(comptime T: type, x: T) bool {
        const expected = @addWithOverflow(T{ 1 << 128, 3 }, T{ 1 << 128, 7 });
        return same(expected, @addWithOverflow(x, T{ 1 << 128, 7 }));
    }
    pub fn start() u8 {
        return if (check(V, V{ 1 << 128, 3 }) and !check(V, V{ 0, 3 })) 7 else 0;
    }
}.start, 7 };

pub const case_5236 = .{ struct {
    pub fn start() u8 {
        const x: f64 = undefined;
        const half: f16 = @floatCast(x);
        if (@TypeOf(half) != f16) return 1;
        if (@TypeOf(@min(half, 1.0)) != f16) return 2;
        if (@TypeOf(@max(half, @as(f32, 1), x)) != f64) return 3;
        if (@TypeOf(half, @as(f32, 1)) != f32) return 4;
        if (@TypeOf(@min(@as(u16, undefined), @as(f32, 2))) != f32) return 5;
        return 42;
    }
}.start, 42 };

pub const case_5237 = .{ struct {
    const Store = struct { data: [2]u8 };
    const Dispatch = struct { call: *const fn (*Store) ?[*]u8 = op };
    fn op(s: *Store) ?[*]u8 {
        const v: []u8 = &s.data;
        return v.ptr;
    }
    fn run(cb: *const fn (*Store) ?[*]u8, x: *Store) ?[*]u8 {
        return cb(x);
    }
    pub fn start() u8 {
        var a = Store{ .data = .{ 4, 9 } };
        const p = run(op, &a) orelse return 1;
        p[1] += 7;
        return a.data[1] + p[1];
    }
}.start, 32 };

pub const case_5238 = .{ struct {
    const Value = union(enum) { bad: u8, generic: usize };
    const State = struct { value: Value };
    const Rule = union(enum) { skip, evaluate: usize };
    fn sum(state: State) error{Invalid}!usize {
        var rules: [2]Rule = undefined;
        rules[0] = .{ .skip = {} };
        rules[1] = .{ .evaluate = 3 };
        var total: usize = 0;
        for (rules) |rule| {
            const result: union(enum) { same, val: usize } = switch (rule) {
                .skip => .same,
                .evaluate => |offset| done: {
                    const value = state.value;
                    switch (value) {
                        .generic => |v| break :done .{ .val = v + offset },
                        else => return error.Invalid,
                    }
                },
            };
            switch (result) {
                .same => total += 2,
                .val => |v| total += v,
            }
        }
        return total;
    }
    pub fn entry() usize {
        const good = sum(.{ .value = .{ .generic = 29 } }) catch return 1;
        const bad = sum(.{ .value = .{ .bad = 0 } }) catch 7;
        return good + bad;
    }
}.entry, 41 };

pub const case_5239 = .{ struct {
    const Buf = struct { codes: [4]u16, bits: [4]u4 };
    fn view(buf: *Buf, n: u8) error{Bad}!?struct { codes: *const [3]u16, bits: *const [3]u4 } {
        if (n == 0) return null;
        if (n == 1) return error.Bad;
        return .{ .codes = buf.codes[0..3], .bits = buf.bits[0..3] };
    }
    fn run() !u16 {
        var buf = Buf{ .codes = .{ 513, 33, 14, 22 }, .bits = .{ 1, 2, 9, 4 } };
        if (try view(&buf, 0)) |_| return 1;
        if (view(&buf, 1) != error.Bad) return 2;
        if (try view(&buf, 2)) |a| return a.codes[0] + a.bits[2];
        return 3;
    }
    pub fn start() u16 {
        return run() catch 4;
    }
}.start, 522 };

pub const case_5240 = .{ struct {
    const Handle = struct { ctx: *anyopaque };
    const Item = struct { n: u8 };
    const Options = struct { item: ?*Item = null };
    var saved: usize = 0;
    pub fn start() u8 {
        var owner = Item{ .n = 2 };
        return run(.{ .ctx = &owner });
    }
    fn run(h: Handle) u8 {
        var x = Item{ .n = 40 };
        take(h, .{ .item = &x }) catch |err| {
            if (err == error.Done) return x.n;
            return 1;
        };
        return 0;
    }
    fn take(h: Handle, opt: Options) !void {
        add(h, opt);
        return error.Done;
    }
    fn add(h: Handle, opt: Options) void {
        const p: *Item = @ptrCast(@alignCast(h.ctx));
        const item = opt.item.?;
        item.n += p.n;
        saved = @intFromPtr(item);
    }
}.start, 42 };

pub const case_5241 = .{ struct {
    const R = struct { n: u8, b: u8 };
    fn read(cond: bool, r: R) u8 {
        const v: R = if (cond) r else .{ .n = 2, .b = 1 };
        return v.n;
    }
    pub fn start() u8 {
        const r = R{ .n = 40, .b = 3 };
        return read(true, r) + read(false, r);
    }
}.start, 42 };

pub const case_5242 = .{ struct {
    const Item = struct { n: u8 };
    const Box = struct { ptr: *Item, m: u8 };
    var item: Item = .{ .n = 3 };
    fn create(comptime T: type) error{Failed}!*T {
        return &item;
    }
    fn make() !Box {
        const ptr = try create(Item);
        ptr.* = .{ .n = 41 };
        var box = Box{ .ptr = ptr, .m = 0 };
        box.m += 1;
        return box;
    }
    pub fn start() u8 {
        const box = make() catch return 0;
        return box.ptr.n + box.m;
    }
}.start, 42 };

pub const case_5243 = .{ struct {
    fn pick(a: anytype, b: @TypeOf(a)) u8 {
        return a[0][1] + b[1][0];
    }
    pub fn start() u8 {
        const a = [2][2]u8{ .{ 1, 10 }, .{ 3, 4 } };
        const b = [2][2]u8{ .{ 5, 6 }, .{ 32, 8 } };
        return pick(a, b);
    }
}.start, 42 };

pub const case_5244 = .{ struct {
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
        return args[0].data.encoded[1];
    }
}.start, 42 };

pub const case_5245 = .{ struct {
    inline fn peer(a: anytype, b: anytype) u8 {
        const T = @TypeOf(a, b);
        return readTag(T, a, b);
    }
    fn readTag(comptime T: type, a: T, b: T) u8 {
        const E = @typeInfo(T).@"union".tag_type.?;
        return if (@as(E, a) == @as(E, b)) @backingInt(@as(E, b)) else 0;
    }
    pub fn start() u8 {
        const S = struct {
            const Tag = enum(u8) { idle = 105 };
            const Data = union(Tag) {
                idle: void,
                fn make(bytes: []const u8) Data {
                    _ = bytes;
                    return @unionInit(Data, "idle", {});
                }
            };
            fn read() u8 {
                var d = Data.make(&[_]u8{});
                _ = &d;
                return peer(Tag.idle, d);
            }
        };
        return S.read();
    }
}.start, 105 };

pub const case_5246 = .{ struct {
    const n: u8 = 73;
    const R = struct { empty: ?*const u8 = null, p: ?*const u8 };
    fn pack(p: *const u8) R {
        return R{ .p = p };
    }
    pub fn start() u8 {
        const r = comptime pack(&n);
        if (r.empty != null or r.p != &n) unreachable;
        return r.p.?.*;
    }
}.start, 73 };

pub const case_5247 = .{ struct {
    fn choose(right: bool) u8 {
        return if (right) 10 else 1;
    }
    fn pick(a: ?u8, b: ?u8) u8 {
        return choose(side: {
            const left = a orelse break :side true;
            const right = b orelse break :side false;
            break :side left < right;
        });
    }
    pub fn start() u8 {
        return pick(null, null) * 3 + pick(4, null) + pick(2, 4) + pick(4, 2);
    }
}.start, 42 };

pub const case_5248 = .{ struct {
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
        if (!same(sum, -115792089237316195423570985008687907853269984665640564039457584007913129639930) or !same(diff, 115792089237316195423570985008687907853269984665640564039457584007913129639929)) return 1;
        if ((comptime add(T, 115792089237316195423570985008687907853269984665550419996774687696090620926070, 90144042682896311822508713872)) != -115792089237316195423570985008687907853269984665640564039457584007913129639930) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(i257, 115792089237316195423570985008687907853269984665550419996774687696090620926070, -115792089237316195423570985008687907853269984665550419996774687696090620926071, 90144042682896311822508713872);
    }
}.start, 42 };

pub const case_5249 = .{ struct {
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
        pub const marker = 1;
    };
    pub fn answer() u8 {
        return Box.read();
    }
}.answer, 2 };

pub const case_5250 = .{ struct {
    const State = struct { saved: []const u8 };
    const Sink = struct { ctx: *anyopaque };
    fn save(state: *State, data: []const u8) void {
        state.saved.ptr = data.ptr;
    }
    fn put(sink: Sink, bytes: []u8) void {
        const state: *State = @ptrCast(@alignCast(sink.ctx));
        bytes[0] = 17;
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

pub const case_5251 = .{ struct {
    pub fn probe() u16 {
        const P = packed struct(u16) { lo: u3, mid: packed struct { a: u5, z: u0, b: u4 }, hi: u4 };
        var p: P = .{ .lo = 5, .mid = .{ .a = 17, .z = 0, .b = 11 }, .hi = 13 };
        const f = &p.mid.z;
        var m: @TypeOf(&p.mid) = undefined;
        m = @fieldParentPtr("z", f);
        m.a = 7;
        const r: *P = @fieldParentPtr("mid", m);
        r.hi = 4;
        return @backingInt(p);
    }
}.probe, 19261 };

pub const case_5252 = .{ struct {
    const Opt = enum(u32) { none = 0xffffffff, _ };
    const Kids = union { small: [4]Opt, other: struct { start: u32, end: u32 } };
    const S = struct { a: u32, kids: Kids };
    fn put(ss: []S, at: usize, v: Opt) bool {
        const k = &ss[at].kids;
        for (&k.small) |*scd| {
            if (scd.* == .none) {
                scd.* = v;
                return true;
            }
        }
        const small = k.small;
        k.* = .{ .other = .{ .start = @backingInt(small[0]), .end = @backingInt(small[3]) } };
        return false;
    }
    pub fn start() u8 {
        var ss = [_]S{ .{ .a = 1, .kids = .{ .other = .{ .start = 1, .end = 2 } } }, .{ .a = 1, .kids = .{ .small = @splat(.none) } } };
        for (0..4) |i| if (!put(&ss, 1, @fromBackingInt(@intCast(i + 7)))) return 1;
        if (put(&ss, 1, @fromBackingInt(1))) return 2;
        return @intCast(ss[1].kids.other.start * 4 + ss[1].kids.other.end + 4);
    }
}.start, 42 };

pub const case_5253 = .{ struct {
    const Item = struct { link: ?*const u8, count: usize, bytes: []const u8 };
    fn update(items: []Item, sizes: []const u32) void {
        for (items, sizes) |*item, size| {
            item.count = size;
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
}.start, 68 };

pub const case_5254 = .{ struct {
    fn bits(comptime T: type) u8 {
        return @bitSizeOf(T);
    }
    pub fn start() u8 {
        const Options = struct {
            size: ?fn (comptime type) u8 = measure,
            fn measure(comptime T: type) u8 {
                return @sizeOf(T);
            }
        };
        if ((Options{ .size = null }).size != null) return 0;
        return (Options{}).size.?(u32) + (Options{ .size = bits }).size.?(u16);
    }
}.start, 20 };

pub const case_5255 = .{ struct {
    const S = extern struct {
        const Cell = extern union { a: u64, b: [9]u8 };
        tag: u8,
        payload: [2]Cell,
    };
    pub fn start() u8 {
        if (@sizeOf(S) != 40 or @alignOf(S) != 8) return 1;
        if (@offsetOf(S, "payload") != 8) return 2;
        return 0;
    }
}.start, 0 };

pub const case_5256 = .{ struct {
    fn make(comptime T: type) error{Bad}!T {
        var t: T = undefined;
        t[0].n = 2;
        t[1][0] = 40;
        t[1][1] = 9;
        return t;
    }
    fn Box(comptime T: type) type {
        return struct { value: T };
    }
    fn run(comptime T: type) error{Bad}!u8 {
        var box: Box(T) = undefined;
        box.value = try make(T);
        return box.value[0].n + box.value[1][0];
    }
    pub fn start() u8 {
        const T = @Tuple(&.{ struct { n: u8 }, @Tuple(&.{ u8, u8 }) });
        return run(T) catch 0;
    }
}.start, 42 };

pub const case_5257 = .{ struct {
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
        const p = get(*const ?*const struct { a: u8 }, false) catch return 1;
        if (@intFromPtr(p) != @intFromPtr(&saved)) return 2;
        if (p.* != null) return 5;
        _ = get(*const ?*const struct { a: u8 }, true) catch |err| {
            if (err == error.Missing) return 42;
            return 3;
        };
        return 4;
    }
}.start, 42 };

pub const case_5258 = .{ struct {
    fn Counter(comptime bits: usize) type {
        return struct {
            const Count = @Int(.unsigned, bits);
            fn add(n: *Count, comptime delta: u8) void {
                n.* +%= delta;
            }
            fn update(n: *Count) void {
                add(n, 10);
            }
            const table = blk: {
                var n: Count = 250;
                update(&n);
                var out: [1]u8 = undefined;
                out[0] = if (n > 250) 19 else 7;
                break :blk out;
            };
            fn read() u8 {
                return table[0];
            }
        };
    }
    const Small = Counter(8);
    const Large = Counter(16);
    pub fn start() u8 {
        return Small.read() * 2 + Large.read();
    }
}.start, 33 };

pub const case_5259 = .{ struct {
    const Id = enum(u32) { first, second };
    const Out = extern struct { n: usize };
    const Callback = *align(1) const fn (Id, *Out) callconv(.c) usize;
    fn read(id: Id, out: *Out) callconv(.c) usize {
        return if (id == .second) out.n else 0;
    }
    pub fn start() usize {
        var out: Out = .{ .n = 37 };
        const ptr = @atomicLoad(?Callback, &slot, .unordered);
        if (ptr) |f| return f(.second, &out);
        return 19;
    }
    var slot: ?Callback = null;
}.start, 19 };

pub const case_5260 = .{
    struct {
        const E = error{ A, B };
        const R = struct { bytes: []const u8, n: u32 };
        var log: u32 = 0;
        var undo: u32 = 0;
        noinline fn note(n: usize) void {
            log += @intCast(n);
        }
        noinline fn one(i: u32) E!R {
            if (i == 7) return E.B;
            return .{ .bytes = "abc", .n = i };
        }
        noinline fn all(out: []R, base: u32) E!void {
            errdefer undo += 10;
            for (out, 0..) |*slot, i| {
                _ = slot;
                out[i] = one(base + @as(u32, @intCast(i))) catch |err| {
                    note(i);
                    return err;
                };
            }
        }
        pub fn start() u8 {
            var rs: [3]R = undefined;
            all(&rs, 1) catch return 1;
            var n: u32 = rs[0].n + rs[1].n + rs[2].n + @as(u32, @intCast(rs[2].bytes.len)); // 9
            if (all(&rs, 5)) |_| return 2 else |e| if (e == E.B) {
                n += 20;
            }
            return @intCast(n + undo + log + 1); // 9+20+10+2+1
        }
    }.start,
    42,
};

pub const case_5261 = .{ struct {
    var x: u8 = 0;
    fn read() !u8 {
        if (x == 3) return error.Done;
        x += 1;
        return x;
    }
    fn run() void {
        while (true) {
            _ = read() catch return;
            if (x > 7) return;
        }
    }
    pub fn start() u8 {
        run();
        return x;
    }
}.start, 3 };

pub const case_5262 = .{ struct {
    const Val = union(enum) { n, other: u32 };
    fn count(comptime T: type) usize {
        const results = comptime if (T == void) blk: {
            const empty: [0]Val = .{};
            break :blk empty;
        } else switch (@typeInfo(T)) {
            else => blk: {
                const r: [1]Val = .{.n};
                break :blk r;
            },
        };
        return results.len;
    }
    pub fn start() u8 {
        return @intCast(40 + comptime count(u32) * 2 + count(void));
    }
}.start, 42 };

pub const case_5263 = .{
    struct {
        const E = error{Bad};
        const Sig = struct { params: []const u8, results: []const u8 };
        const K = enum { a, b, c };
        const sigs = [_]Sig{ .{ .params = "abcdefghij", .results = "" }, .{ .params = "xyz", .results = "q" } };
        fn sigOf(i: u32) E!Sig {
            if (i >= sigs.len) return E.Bad;
            return sigs[i];
        }
        noinline fn count(k: K, i: u32) E!usize {
            const params: []const u8 = switch (k) {
                .a, .b => (try sigOf(i)).params,
                .c => &.{},
            };
            return params.len;
        }
        noinline fn next(k: K, i: u32) E!usize {
            const n: usize = switch (k) {
                .a => (try sigOf(i)).params.len + 1,
                else => 0,
            };
            return n;
        }
        noinline fn rest(k: K, i: u32) E![]const u8 {
            return switch (k) {
                .a => (try sigOf(i)).params[2..],
                else => "",
            };
        }
        pub fn start() u8 {
            var n: usize = count(.a, 0) catch return 1; // 10
            n += count(.b, 1) catch return 2; // 13
            n += count(.c, 9) catch return 3;
            n += count(.a, 9) catch 17; // 30
            n += next(.a, 1) catch return 4; // 34
            n += (rest(.a, 0) catch return 5).len; // 42
            if (next(.a, 2)) |_| return 6 else |_| {}
            return @intCast(n);
        }
    }.start,
    42,
};

pub const case_5264 = .{ struct {
    const Child = struct {
        bytes: []u8,
        pub const init: Child = .{ .bytes = &.{} };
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
        var bytes = [_]u8{26};
        var p: Parent = .{ .child = .{ .bytes = &bytes }, .x = 16 };
        out.* = (&p).*;
    }
}.start, 16 };

pub const case_5265 = .{ struct {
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
    const Row = struct { a: u32 };
}.start, 1 };

pub const case_5266 = .{ struct {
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
}.returnedRuns, 316 };

pub const case_5267 = .{ struct {
    fn Cell(comptime width: usize) type {
        return struct { ns: [width]u8 };
    }
    const Options = struct { size: usize };
    fn Page(comptime opts: Options) type {
        return struct {
            const Entry = Cell(opts.size);
            pub const Reader = struct {
                cell: Entry,
                pub fn init() !Reader {
                    return .{ .cell = .{ .ns = @splat(7) } };
                }
            };
        };
    }
    const A = Page(.{ .size = 3 });
    pub fn start() u8 {
        const a = A.Reader.init() catch unreachable;
        return a.cell.ns[2];
    }
}.start, 7 };

pub const case_5268 = .{ struct {
    const pad = 123;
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

pub const case_5269 = .{ struct {
    const Threaded = @This();
    busy_count: usize = 0,
    join_requested: bool = false,
    context: *anyopaque,
    var storage: u32 = 0;
    var other: u32 = 7;
    pub const init_single_threaded: Threaded = .{ .busy_count = 17, .context = &other };
    var global_single_threaded_instance: Threaded = .init_single_threaded;
    pub const global_single_threaded: *Threaded = &global_single_threaded_instance;
    pub fn start() usize {
        const t = global_single_threaded;
        t.busy_count += 25;
        if (@intFromPtr(t.context) != @intFromPtr(&storage)) return 1;
        return global_single_threaded.busy_count;
    }
}.start, 1 };

pub const case_5270 = .{ struct {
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
    pub fn start() u8 {
        return @sizeOf(Node.Storage);
    }
}.start, 128 };

pub const case_5271 = .{ struct {
    fn check(p: [*]align(16) u16, i: usize, comptime P: type) usize {
        if (@TypeOf(&p[2]) != *align(4) u16) return 1;
        if (@TypeOf(&p[i]) != P) return 2;
        return @intFromPtr(&p[i]) - @intFromPtr(p);
    }
    pub fn start() usize {
        var buf: [4]u16 align(16) = undefined;
        return check(&buf, 3, *align(2) u16);
    }
}.start, 6 };

pub const case_5272 = .{ struct {
    fn Hash(comptime K: type, comptime C: type) type {
        return struct {
            keys: []const K,
            n: u32,
            ctx: C,
            const empty: @This() = .{ .keys = &.{}, .n = 0, .ctx = undefined };
        };
    }
    const Map = struct {
        table: Table,
        n: u32,
        const Ctx = struct {};
        const Table = Hash(u8, Ctx);
        fn init(n: u32) Map {
            return .{ .table = .empty, .n = n };
        }
    };
    var m: Map = undefined;
    pub fn start() u8 {
        m = .init(42);
        return @intCast(m.n + m.table.n);
    }
}.start, 42 };

pub const case_5273 = .{ struct {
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
    pub const Item = Make(.{ .id = 17, .bytes = [_]u8{ 1, 3 } });
}.start, 3 };

pub const case_5274 = .{ struct {
    fn call(comptime T: type, comptime f: fn (T) u8) u8 {
        return f(&.{"*"});
    }
    pub fn start() u8 {
        return call([]const []const u8, first);
    }
    fn first(rows: []const []const u8) u8 {
        return rows[0][0];
    }
}.start, 42 };

pub const case_5275 = .{ struct {
    fn find(comptime T: type) ?comptime_int {
        inline for (@typeInfo(T).@"struct".field_names, 0..) |name, i| {
            if (name[0] == 'a') return i;
        }
        return null;
    }
    fn read(xs: anytype) u8 {
        const names = @typeInfo(@TypeOf(xs)).@"struct".field_names;
        const i = comptime find(@TypeOf(xs)) orelse unreachable;
        return @field(xs, names[i]) * 10 + i;
    }
    pub fn start() u8 {
        return run(3, 7);
    }
    fn run(x: u8, y: u8) u8 {
        return read(.{ .a = x, .b = y });
    }
}.start, 30 };

pub const case_5276 = .{ struct {
    const U = union(enum) { a: u32, b: []const u8 };
    fn Box(comptime T: type) type {
        return struct {
            v: u32,
            fn get(s: @This(), k: u32) !?T {
                if (k == 0) return null;
                if (k > 9) return error.Big;
                return .{ .a = s.v + k };
            }
        };
    }
    fn plain(k: u32) error{Big}!?U {
        if (k == 0) return null;
        if (k > 9) return error.Big;
        return .{ .b = "abc" };
    }
    pub fn start() u8 {
        const b: Box(U) = .{ .v = 30 };
        if ((b.get(0) catch return 1) != null) return 2;
        if (b.get(10)) |_| return 3 else |_| {}
        const u = (b.get(5) catch return 4) orelse return 5;
        const p = (plain(5) catch return 6) orelse return 7;
        return @intCast(u.a + p.b.len + 5);
    }
}.start, 43 };

pub const case_5277 = .{ struct {
    const Shape = struct {
        const size = 2;
    };
    fn last(comptime Maker: anytype, text: *const [Maker.size * 2:0]u8) u8 {
        return text[text.len - 1];
    }
    pub fn start() u8 {
        var bytes: [4:0]u8 = .{ 1, 2, 3, 4 };
        bytes[3] = 42;
        return last(Shape, &bytes);
    }
}.start, 42 };

pub const case_5278 = .{ struct {
    const Size = struct { w: u32, h: u32 };
    const Hint = union(enum) { inherit, exact: Size, width: u32 };
    fn scaled(w: u32) Size {
        return .{ .w = w, .h = 2 * w };
    }
    fn area(hint: *const Hint) u32 {
        const size: Size = switch (hint.*) {
            .inherit => Size{ .w = 2, .h = 5 },
            .exact => |s| s,
            .width => |w| scaled(w),
        };
        return size.w * size.h;
    }
    pub fn start() u32 {
        var hint: Hint = .inherit;
        const a = area(&hint);
        hint = .{ .exact = .{ .w = 7, .h = 2 } };
        const b = area(&hint);
        hint = .{ .width = 3 };
        return a + b + area(&hint);
    }
}.start, 42 };

pub const case_5279 = .{ struct {
    fn swap(comptime T: type, a: *T, b: *T) void {
        const old = a.*;
        a.* = b.*;
        b.* = old;
    }
    fn run(comptime T: type, xs: []T, ys: []T, i: usize) void {
        const View = struct {
            left: []T,
            right: []T,
            fn exchange(v: @This(), j: usize) void {
                swap(T, &v.left[0], &v.left[j]);
            }
        };
        const view = View{ .left = xs, .right = ys };
        view.exchange(i);
    }
    pub fn start() usize {
        var a = [_][]const u8{ "a", "xyz" };
        var b = [_][]const u8{ "b", "cd" };
        run([]const u8, &a, &b, 1);
        return a[0].len * 10 + a[1].len + a[0][0];
    }
}.start, 151 };

pub const case_5280 = .{ struct {
    const Item = struct { name: @EnumLiteral(), label: [:0]const u8 = "hi", hidden: bool = false };
    const Config = struct { items: []const Item, T: type };
    const all: []const Item = &.{ .{ .name = .foo }, .{ .name = .bar } };
    const items: []const Item = switch (@import("builtin").os.tag) {
        .wasi => &.{},
        else => all,
    };
    const config: Config = .{ .T = u8, .items = items };
    fn pick(comptime cfg: Config) u8 {
        return if (!cfg.items[1].hidden and cfg.items[1].label.len == 2 and cfg.items[1].name == .bar) 42 else 5;
    }
    pub fn start() u8 {
        return pick(config);
    }
}.start, 42 };

pub const case_5281 = .{ struct {
    fn bump() u16 {
        const S = struct {
            var a: [2]u16 = .{ 7, 300 };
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
}.start, 703 };

pub const case_5282 = .{ struct {
    const Kind = enum { a, b };
    const Info = struct { kind: Kind, msg: []const u8 };
    fn info(err: anyerror) ?Info {
        return switch (err) {
            error.Bad => .{ .kind = .a, .msg = "bad" },
            error.Other => .{ .kind = .b, .msg = "other" },
            else => null,
        };
    }
    pub fn start() u8 {
        if (info(error.Unknown) != null) return 1;
        const i = info(error.Bad) orelse return 2;
        return @intCast(40 + i.msg.len);
    }
}.start, 43 };

pub const case_5283 = .{ struct {
    const Outer = struct {
        const Flags = packed struct {
            a: bool,
            b: bool,
            fn differs(value: Flags) bool {
                return value != initial;
            }
            const initial: Flags = .{ .a = true, .b = false };
        };
    };
    pub fn start() u8 {
        return if (Outer.Flags.differs(.{ .a = true, .b = false })) 7 else 42;
    }
}.start, 42 };

pub const case_5284 = .{ struct {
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
        if (!same(sum, -340282366920938463463374607431768211456) or !same(diff, 340282366920938463463374607431768211455)) return 1;
        if ((comptime add(T, 340282366920938463463374607431768211455, 1)) != -340282366920938463463374607431768211456) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(i129, 340282366920938463463374607431768211455, -340282366920938463463374607431768211456, 1);
    }
}.start, 42 };

pub const case_5285 = .{ struct {
    fn make(T: type) error{Bad}!T {
        return .{ .tag = .only };
    }
    fn copy(T: type) error{Bad}!T {
        var value: T = undefined;
        value.tag = .only;
        return value;
    }
    pub fn start() u32 {
        const R = struct { tag: enum { only } };
        const v = make(R) catch return 1;
        if (v.tag != .only) return 2;
        const w = copy(R) catch return 3;
        if (w.tag != .only) return 4;
        return 42 + @sizeOf(R);
    }
}.start, 42 };

pub const case_5286 = .{ struct {
    const Paths = struct {
        pair: ?[2][]const u8,
        dirs: []const []const u8,
        guard: u8,
        fn init(have: bool, first: []const u8) Paths {
            const dirs: []const []const u8 = &.{ "abcdef", "x" };
            if (have) return .{ .pair = .{ first, "xy" }, .dirs = dirs, .guard = 39 };
            return .{ .pair = null, .dirs = dirs, .guard = 39 };
        }
    };
    fn read(p: *const Paths) u8 {
        if (p.pair) |v| {
            if (v[0].len != 1 or v[1][1] != 'y') return 0;
            return p.guard + @as(u8, @intCast(v[0].len + v[1].len));
        }
        if (p.dirs[0][5] != 'f') return 0;
        return p.guard + @as(u8, @intCast(p.dirs[1].len));
    }
    pub fn start() u8 {
        if (read(&.init(false, "")) != 40) return 0;
        return read(&.init(true, "a"));
    }
}.start, 42 };

pub const case_5287 = .{ struct {
    fn shift() u8 {
        return 126;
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
}.start, 8 };

pub const case_5288 = .{ struct {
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
    const U = struct { x: u8, y: bool };
    const V = struct { x: u8, y: bool };
    const Meta = struct { Params: ?type, T: type };
    pub fn start() u8 {
        const t = Table(Meta).make(.{
            .{Meta{ .Params = U, .T = ?V }},
            .{Meta{ .Params = V, .T = ?U }},
        });
        return if (t.get(0).?.T == ?U and t.get(1).?.T == ?V and t.get(0).?.Params.? == V and t.get(0).?.T != ?V) 42 else 0;
    }
}.start, 42 };

pub const case_5289 = .{ struct {
    const Arena = struct { count: *u8 };
    const Preview = struct { arena: Arena, shell: []const u8, parts: [2][]const u8 };
    const State = struct { preview: ?Preview = null };
    fn init(p: Preview, yes: bool) State {
        const preview = if (yes) p else null;
        return .{ .preview = preview };
    }
    pub fn start() u8 {
        var n: u8 = 3;
        var p = Preview{ .arena = .{ .count = &n }, .shell = "a", .parts = .{ "x", "!" } };
        const state = init(p, true);
        p.shell = "changed";
        if (init(p, false).preview != null) return 1;
        const saved = state.preview orelse return 2;
        saved.arena.count.* += 5;
        return n + saved.parts[1][0] + @as(u8, @intCast(saved.shell.len));
    }
}.start, 42 };

pub const case_5290 = .{ struct {
    fn set(n: *u8, fail: bool) error{Bad}!u8 {
        n.* += 3;
        if (fail) return error.Bad;
        return 1;
    }
    inline fn value() u8 {
        comptime {
            var n: u8 = 11;
            _ = set(&n, false) catch unreachable;
            return n;
        }
    }
    pub fn start() u8 {
        return value();
    }
}.start, 14 };

pub const case_5291 = .{ struct {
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
        return probe(4, 2);
    }
}.start, 2302 };

pub const case_5292 = .{ struct {
    fn pick(a: i32, xs: anytype, b: i32) i32 {
        if (xs.len == 3) return a - b + xs[0] + xs[1] + 3;
        return a - b + xs[0] + xs[1] + 2;
    }
    fn pass(xs: anytype) i32 {
        return pick(20, xs, 3);
    }
    pub fn start() i32 {
        return pass(.{ @as(i32, -2), 9, true });
    }
}.start, 27 };

pub const case_5293 = .{ struct {
    fn Parser(comptime T: type) type {
        return struct {
            pub fn read(v: T, add: anytype) u8 {
                return switch (v) {
                    .n => |n| n + add,
                    .no => 0,
                };
            }
        };
    }
    const R = union(enum) {
        n: u8,
        no,
        pub const read = Parser(@This()).read;
    };
    pub fn start() u8 {
        const v: R = .{ .n = 40 };
        return v.read(@as(u8, 2));
    }
}.start, 42 };

pub const case_5294 = .{ struct {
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
        const rest = bytes[2..];
        table.rows[1] = .{ .bytes = rest, .value = 1 };
        for (table.rows[0..table.len]) |*r| try r.visit(h);
        return table;
    }
    pub fn start() u8 {
        var extra: u8 = 3;
        const result = read(&.{ 11, 25 }, .{ .context = &extra }) catch return 1;
        return result.rows[0].value + result.rows[1].value;
    }
}.start, 1 };

pub const case_5295 = .{ struct {
    const Order = enum(u8) { lt, gt };
    const Other = enum(u8) { lt, gt };
    fn apply(comptime T: type, a: T, comptime f: fn (T) Order) bool {
        return f(a) == .gt;
    }
    pub fn start() u8 {
        return if (apply(u32, 5, compare)) 42 else 0;
    }
    fn compare(x: u32) Order {
        return if (x > 4) .gt else .lt;
    }
}.start, 42 };

pub const case_5296 = .{ struct {
    fn pair(comptime T: type, a: T, b: T) u8 {
        if (@TypeOf(a) != *const [2:0]u8) return 0;
        return a[0] + b[1];
    }
    inline fn forward(a: anytype, b: anytype) u8 {
        return pair(@TypeOf(a, b), a, b);
    }
    pub fn start() u8 {
        return forward("AB", "CD");
    }
}.start, 133 };

pub const case_5297 = .{ struct {
    const Stamp = extern struct { sec: u8, sub: u8 };
    fn read(times: ?*const [2]Stamp) u8 {
        if (@intFromPtr(times) == 0) return 3;
        const pair = times orelse return 8;
        return pair[1].sec + pair[0].sub;
    }
    inline fn forward(times: ?*const [2]Stamp) u8 {
        return read(times);
    }
    fn pick(skip: bool, n: u8) u8 {
        var buf = [2]Stamp{ .{ .sec = 1, .sub = 5 }, .{ .sec = n, .sub = 7 } };
        const times = if (skip) null else &buf;
        return forward(times);
    }
    pub fn start() u8 {
        return pick(false, 31) + pick(true, 9) + read(null);
    }
}.start, 42 };

pub const case_5298 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 149, b, c = 50, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 48 };

pub const case_5299 = .{ struct {
    fn get(ok: bool) error{Missing}!u8 {
        if (!ok) return error.Missing;
        return 255;
    }
    fn read(ok: bool) u32 {
        const value = get(ok) catch |err| switch (err) {
            error.Missing => fallback: {
                break :fallback @as(u32, 700);
            },
        };
        return value;
    }
    pub fn start() u32 {
        return read(false) - read(true);
    }
}.start, 445 };

pub const case_5300 = .{ struct {
    fn compare(xs: []const u8, ys: []const u8, calls: *u8) u8 {
        for (xs, 0..) |x, i| {
            calls.* += 1;
            if (i >= ys.len) {
                return 3;
            } else if (x == ys[i]) {
                continue;
            } else if (x < ys[i]) {
                return 5;
            } else {
                return 7;
            }
            return 99;
        }
        return 11;
    }
    pub fn start() u8 {
        var calls: u8 = 0;
        if (compare("", "x", &calls) != 11 or compare("ab", "ab", &calls) != 11) return 1;
        if (compare("abc", "a", &calls) != 3 or compare("abc", "abd", &calls) != 5) return 2;
        if (compare("ab", "aa", &calls) != 7) return 3;
        return calls;
    }
}.start, 9 };

pub const case_5301 = .{ struct {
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
        return v.item.read();
    }
}.start, 42 };

pub const case_5302 = .{ struct {
    pub fn start() usize {
        return comptime blk: {
            const p: *u16 = @ptrFromInt(12);
            const q: *const u16 = @ptrFromInt(4);
            break :blk p - q;
        };
    }
}.start, 4 };

pub const case_5303 = .{ struct {
    pub fn start() u8 {
        const U = extern union { a: u16, b: i16 };
        _ = @as(U, undefined);
        return 0;
    }
}.start, 0 };

pub const case_5304 = .{ struct {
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
    const N = api.Node(9);
}.start, 80 };

pub const case_5305 = .{ struct {
    const Cell = struct { n: u8 };
    const Result = struct { ptr: *Cell, n: u8 };
    fn forward(input: *Cell) error{Bad}!Result {
        var local = Cell{ .n = 9 };
        return make(input, &local);
    }
    pub fn start() u8 {
        var cell = Cell{ .n = 31 };
        const r = forward(&cell) catch return 1;
        return r.ptr.n + r.n;
    }
    fn make(input: *Cell, temp: anytype) error{Bad}!Result {
        if (input.n == 0) return error.Bad;
        return .{ .ptr = input, .n = temp.n };
    }
}.start, 40 };

pub const case_5306 = .{ struct {
    fn probe(bytes: []const u8) u8 {
        const V = @Vector(8, u8);
        const mask = @as(V, bytes[0..8].*) == @as(V, @splat('x'));
        const lanes = V{ 0, 1, 2, 3, 4, 5, 6, 7 };
        const missing: V = @splat(6);
        return @reduce(.Min, @select(u8, mask, lanes, missing));
    }
    pub fn main() u8 {
        return probe(".......x");
    }
}.main, 6 };

pub const case_5307 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { value: T };
    }
    fn read(comptime T: type, n: T) !Box(T) {
        if (n == 0) return error.Z;
        if (n == 1) return error.A;
        return .{ .value = n };
    }
    fn check(result: anytype) u8 {
        if (result) |v| return v.value else |e| return if (e == error.Z) 5 else 12;
    }
    fn probe(n: u8) u8 {
        const result = read(u8, n);
        return check(result);
    }
    pub fn start() u8 {
        return 2 * probe(0) + probe(1) + probe(20);
    }
}.start, 42 };

pub const case_5308 = .{ struct {
    fn count(bytes: []u8) usize {
        return bytes.len;
    }
    fn Queue(Elem: type) type {
        return struct {
            fn size(buffer: []Elem) usize {
                return count(@ptrCast(buffer));
            }
        };
    }
    pub fn start() u8 {
        const U = union(enum) { other: u32, ready: void };
        var buffer: [3]U = undefined;
        return @intCast(Queue(U).size(&buffer));
    }
}.start, 24 };

pub const case_5309 = .{ struct {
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
}.start, 21 };

pub const case_5310 = .{ struct {
    const U = union(enum) { n: u8, empty };
    fn get(p: *U) u8 {
        return p.n;
    }
    pub fn start() u8 {
        var u = U{ .n = 42 };
        return get(&u);
    }
}.start, 42 };

pub const case_5311 = .{ struct {
    const pad = 99;
    const count = 4;
    pub fn start() usize {
        const S = struct {
            const Item = u16;
            const Row = [count + 1]Item;
        };
        return @sizeOf(S.Row);
    }
}.start, 10 };

pub const case_5312 = .{ struct {
    fn width() ?comptime_int {
        return null;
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
}.start, 79 };

pub const case_5313 = .{ struct {
    const View = struct {
        items: []u8,
        fn set(v: *View, x: []u8) void {
            v.items.ptr = x.ptr;
        }
    };
    fn read(input: []u8) []u8 {
        var buf = [_]u8{ 5, 31, 9 };
        var v = View{ .items = input };
        const alias = &v;
        const saved = v.items;
        v.set(&buf);
        alias.items[1] += 1;
        if (alias.items.len != 2 or buf[1] != 32) input[1] = 0;
        return saved;
    }
    pub fn start() u8 {
        var a = [_]u8{ 7, 42 };
        return read(&a)[1];
    }
}.start, 42 };

pub const case_5314 = .{ struct {
    fn read(comptime T: type, comptime a: T, comptime b: T, xs: [:a]const T) T {
        return xs[xs.len] + a + b;
    }
    pub fn start() u16 {
        return read(u16, 3, 999, &.{8});
    }
}.start, 1005 };

pub const case_5315 = .{ struct {
    const A = struct {
        var n: u16 = 5;
        fn inc() void {
            n += 3;
        }
    };
    const B = struct {
        var n: u16 = 9;
    };
    const Selected = B;
    pub fn start() u16 {
        Selected.n *= 2;
        A.inc();
        return A.n * 10 + B.n;
    }
}.start, 98 };

pub const case_5316 = .{ struct {
    const U = union(enum) { a: u8, b: u8 };
    const R = struct { x: u8 };
    fn carry(u: U) !U {
        return u;
    }
    fn get(u: U, p: *u8) !R {
        errdefer p.* = 0;
        defer p.* = p.* * 10 + 2;
        return switch (try carry(u)) {
            .a => |x| blk: {
                defer p.* = p.* * 10 + 1;
                break :blk .{ .x = x };
            },
            .b => |x| .{ .x = x },
        };
    }
    pub fn start() u8 {
        var n: u8 = 0;
        const x = get(.{ .a = 20 }, &n) catch return 1;
        var m: u8 = 0;
        const y = get(.{ .b = 9 }, &m) catch return 2;
        return x.x + n + y.x + m;
    }
}.start, 43 };

pub const case_5317 = .{ struct {
    const Context = struct { address: ?usize = null, low: ?u8 = null };
    pub fn start() u8 {
        var ctx = Context{};
        ctx.address = @truncate(0xccddccdd_ccddcc2a);
        if (ctx.address.? != 0xccddccdd_ccddcc2a) return 1;
        ctx.low = @truncate(ctx.address.?);
        return ctx.low.?;
    }
}.start, 42 };

pub const case_5318 = .{ struct {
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
        return run("a");
    }
}.start, 104 };

pub const case_5319 = .{ struct {
    const Err = error{ Oops, Lost };
    const E = enum(u8) { red = 0, blue = 23 };
    inline fn pair(a: anytype, b: anytype) u8 {
        return inner(@TypeOf(a, b), a, b);
    }
    fn inner(comptime T: type, a: T, b: T) u8 {
        const first: u8 = if (a) |e| @backingInt(e) else |_| 7;
        const second: u8 = if (b) |e| @backingInt(e) else |_| 11;
        return first + second;
    }
    pub fn start() u8 {
        return pair(@as(Err!E, E.blue), @as(Err!E, error.Oops));
    }
}.start, 34 };

pub const case_5320 = .{ struct {
    const Box = struct { a: u8 = 5, b: u8 };
    fn get(n: u8) !u8 {
        if (n == 0) return error.Empty;
        return n;
    }
    fn read(n: u8) !Box {
        var result: Box = undefined;
        const info = @typeInfo(Box).@"struct";
        inline for (info.field_names, info.field_types, info.field_attrs, 0..) |name, T, attr, i| {
            @field(result, name) = get(if (i == 0) 0 else n) catch |err| blk: {
                if (attr.defaultValue(T)) |d| break :blk d;
                return err;
            };
        }
        return result;
    }
    pub fn run() u8 {
        const r = read(37) catch return 1;
        if (read(0)) |_| return 2 else |e| if (e != error.Empty) return 3;
        return r.a + r.b;
    }
}.run, 42 };

pub const case_5321 = .{ struct {
    const Handle = struct { ptr: *anyopaque };
    fn prefix(bytes: []const u8) error{Bad}!*const [2]u8 {
        var n: u32 = 7;
        const data = try select(.{ .ptr = &n }, bytes);
        return data[0..2];
    }
    pub fn start() u8 {
        return (prefix("a*b") catch return 1)[1];
    }
    fn select(h: Handle, bytes: []const u8) error{Bad}![]const u8 {
        _ = h;
        return bytes;
    }
}.start, 42 };

pub const case_5322 = .{ struct {
    const Errors = struct {
        const E = error{ Bad, Other };
    };
    const Owner = struct {
        const Diagnostic = union(enum) { none, fail: Errors.E };
        const Options = struct { out: ?*Diagnostic = null };
        fn write(opt: ?*Diagnostic) void {
            if (opt) |p| p.* = .{ .fail = error.Other };
        }
        fn forward(opts: Options) void {
            write(opts.out);
        }
    };
    pub fn start() u8 {
        var d: Owner.Diagnostic = undefined;
        Owner.forward(.{});
        Owner.forward(.{ .out = &d });
        return if (d.fail == error.Other) 42 else 1;
    }
}.start, 42 };

pub const case_5323 = .{ struct {
    const E = enum(usize) {
        high = top(usize),
        _,
        fn top(comptime T: type) comptime_int {
            return (1 << @typeInfo(T).int.bits) - 1;
        }
    };
    fn read(e: E) usize {
        return @backingInt(e);
    }
    pub fn start() usize {
        return read(.high);
    }
}.start, 18446744073709551615 };

pub const case_5324 = .{ struct {
    fn width(n: usize, force: bool) f64 {
        var first: ?f64 = null;
        var last: f64 = undefined;
        for (0..n) |i| {
            if (i > 0) {
                if (first == null) first = 1;
                last = 43;
            }
        }
        if (force) return last;
        return if (first) |v| last - v else 0;
    }
    pub fn start() u8 {
        if (width(0, false) != 0) return 1;
        return @intFromFloat(width(2, false));
    }
}.start, 42 };

pub const case_5325 = .{ struct {
    const A = enum(u3) { first = 5, next = 3 };
    const B = enum(u3) { first = 5, next = 3 };
    const Bits = packed struct { a: A, b: B, high: u2 };
    const initial = Bits{ .a = A.first, .b = B.first, .high = 2 };
    pub fn probe() u8 {
        var bits = initial;
        if (bits.b != B.first) return 0;
        bits.b = B.next;
        return @bitCast(bits);
    }
}.probe, 157 };

pub const case_5326 = .{ struct {
    fn fail() !void {
        return error.Bad;
    }
    fn other() !void {
        return error.Other;
    }
    fn ok() !void {}
    fn choose(n: u8) !void {
        try if (n == 1) other() else if (n == 2) ok() else fail();
    }
    fn probe(result: anytype) u8 {
        if (result) return 7 else |e| return if (e == error.Bad) 3 else 1;
    }
    pub fn start() u8 {
        return probe(choose(1)) * 100 + probe(choose(2)) * 10 + probe(choose(3));
    }
}.start, 173 };

pub const case_5327 = .{ struct {
    fn View(comptime T: type) type {
        return struct {
            const width = @max(2, @sizeOf(T));
            fn size() usize {
                return width;
            }
        };
    }
    pub fn start() usize {
        const Item = struct { n: u32 align(16) };
        return View(Item).size();
    }
}.start, 16 };

pub const case_5328 = .{ struct {
    fn change(p: anytype) void {
        p.*[1] += 2;
    }
    fn fill(T: type, out: *const T) void {
        change(&out[1]);
    }
    pub fn start() u8 {
        var buf: [2]u8 align(16) = .{ 7, 40 };
        const T = struct { u8, []align(16) u8 };
        const t: T = .{ 9, &buf };
        fill(T, &t);
        return buf[1];
    }
}.start, 42 };

pub const case_5329 = .{ struct {
    fn choose(p: *i32, keep: bool) ?*i32 {
        return if (keep) p else null;
    }
    fn forward(p: ?*i32) ?*const i32 {
        return p;
    }
    fn bump(p: ?*anyopaque) void {
        @as(*u8, @ptrCast(p.?)).* += 1;
    }
    pub fn start() u8 {
        var x: ?*anyopaque = null;
        _ = &x;
        const aligned: ?*anyopaque = @alignCast(x);
        if (aligned != null) return 1;
        var n: i32 = -9;
        var a: ?*i32 = choose(&n, true);
        const b = a;
        a = choose(&n, false);
        if (a == b or b != &n or forward(a) != null) return 2;
        if (b) |ptr| {
            ptr.* = -42;
        }
        if (forward(b).?.* != -42) return 3;
        var byte: u8 = 41;
        bump(&byte);
        return byte;
    }
}.start, 42 };

pub const case_5330 = .{ struct {
    fn next(n: *u8, kind: u8) error{ A, B, C }!u8 {
        n.* += 1;
        if (n.* == 1) return 3;
        if (kind == 0) return error.A;
        if (kind == 1) return error.B;
        return error.C;
    }
    fn run(n: *u8, kind: u8) error{ C, D, B }!u8 {
        errdefer n.* += 1;
        while (next(n, kind)) |v| {
            n.* += v;
        } else |err| switch (err) {
            error.A => {
                n.* += 4;
                return error.D;
            },
            error.B, error.C => |e| return e,
        }
    }
    fn check(kind: u8) u8 {
        var n: u8 = 0;
        _ = run(&n, kind) catch |e| return if (e == error.D) n else if (e == error.B) n + 7 else n + 13;
        return 0;
    }
    pub fn main() u8 {
        if (check(0) != 10) return 1;
        if (check(1) != 13) return 2;
        if (check(2) != 19) return 3;
        return 42;
    }
}.main, 42 };

pub const case_5331 = .{ struct {
    fn step(mode: u8) error{Stop}!u8 {
        if (mode == 1) return error.Stop;
        return 4;
    }
    fn run(mode: u8, out: *u32) !void {
        var n: u32 = 0;
        defer out.* = n;
        errdefer n = n * 10 + 9;
        outer: while (true) {
            defer n = n * 10 + 6;
            errdefer n = n * 10 + 5;
            const x = blk: {
                defer n = n * 10 + 3;
                errdefer {
                    n = n * 10 + 2;
                }
                defer n = n * 10 + 1;
                if (mode == 2) break :outer;
                const v = try step(mode);
                break :blk v;
            };
            n = n * 10 + x;
            break;
        }
        n = n * 10 + 7;
    }
    pub fn start() u8 {
        var n: u32 = 0;
        run(0, &n) catch return 1;
        if (n != 13467) return 2;
        if (run(1, &n)) |_| return 3 else |_| {}
        if (n != 123569) return 4;
        run(2, &n) catch return 5;
        if (n != 1367) return 6;
        return 42;
    }
}.start, 42 };

pub const case_5332 = .{ struct {
    fn bits(comptime n: usize, x: @Int(.signed, n)) @Int(.unsigned, n) {
        return @bitCast(x);
    }
    fn signed(comptime n: usize, x: @Int(.unsigned, n)) @Int(.signed, n) {
        return @bitCast(x);
    }
    pub fn start() u8 {
        const widths = [_]usize{ 1, 27, 65, 73, 125, 128 };
        inline for (widths) |n| {
            if (bits(n, -1) != (1 << n) - 1) return 1;
            if (signed(n, 1 << (n - 1)) != -(1 << (n - 1))) return 2;
        }
        if (bits(73, -0x123456789abcdef01) != 0x1fedcba9876543210ff) return 3;
        if (signed(73, 0x1fedcba9876543210ff) != -0x123456789abcdef01) return 4;
        return 42;
    }
}.start, 42 };

pub const case_5333 = .{ struct {
    const O = opaque {};
    const U = @Union(.auto, null, &.{"x"}, &.{*O}, &@splat(.{}));
    pub fn start() usize {
        return @sizeOf(U);
    }
}.start, 8 };

pub const case_5334 = .{ struct {
    const S = struct { x: u8 = 255 };
    pub fn main() u8 {
        const v: S = undefined;
        _ = v;
        return 0;
    }
}.main, 0 };

pub const case_5335 = .{ struct {
    fn stop() noreturn {
        unreachable;
    }
    inline fn choose(x: u8) u8 {
        var n: ?u8 = null;
        if (x == 0) {
            n = 10;
        } else if (x == 1) {
            n = 32;
        } else {
            stop();
        }
        return n orelse 1;
    }
    fn run(x: u8) u8 {
        return choose(x);
    }
    pub fn start() u8 {
        return run(0) + run(1);
    }
}.start, 42 };

pub const case_5336 = .{ struct {
    const Span = struct { off: u32, len: u32 };
    const Range = union(enum) { none, some: Span };
    fn range(n: u32) Range {
        return switch (n) {
            0 => .none,
            else => .{ .some = .{ .off = n, .len = 2 } },
        };
    }
    fn get(n: u32, bytes: []const u8) ?[]const u8 {
        return switch (range(n)) {
            .none => null,
            .some => |p| bytes[p.off..][0..p.len],
        };
    }
    pub fn start() u8 {
        if (get(0, "abc") != null) return 1;
        const bytes = get(1, "a*!b") orelse return 2;
        if (bytes.len != 2) return 3;
        return bytes[0];
    }
}.start, 42 };

pub const case_5337 = .{ struct {
    const View = struct { bytes: []u8 };
    const Store = struct { pad: u32, buf: [4]u8 };
    var store: Store = .{ .pad = 11, .buf = undefined };
    const T = struct {
        view: View,
        pub const initial: T = init: {
            const buf: []u8 = &store.buf;
            break :init .{ .view = .{ .bytes = buf[1..] } };
        };
    };
    pub fn start() u8 {
        const t: T = .initial;
        t.view.bytes[1] = 39;
        return store.buf[2] + @as(u8, @intCast(t.view.bytes.len));
    }
}.start, 42 };

pub const case_5338 = .{ struct {
    fn F(comptime T: type) type {
        return struct {
            fn get(x: T) u8 {
                return x[1];
            }
        };
    }
    pub fn start() u8 {
        return F([:0]const u8).get("ab");
    }
}.start, 98 };

pub const case_5339 = .{ struct {
    fn f(x: i21) i64 {
        return x -% 1;
    }
    pub fn start() i64 {
        return f(-1048576);
    }
}.start, 1048575 };

pub const case_5340 = .{ struct {
    pub fn main() u8 {
        const xs: [:7]const u8 = &.{};
        var p: *const [0:7]u8 = &.{};
        p = xs;
        return p[0];
    }
}.main, 7 };

pub const case_5341 = .{ struct {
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
        if (!same(sum, -85070591730234615865843651857942052864) or !same(diff, 85070591730234615865843651857942052863)) return 1;
        if ((comptime add(T, 85070591730234615865843651857942052863, 1)) != -85070591730234615865843651857942052864) return 2;
        return 42;
    }
    pub fn start() u8 {
        return check(i127, 85070591730234615865843651857942052863, -85070591730234615865843651857942052864, 1);
    }
}.start, 42 };

pub const case_5342 = .{ struct {
    const E = enum(u95) { a = 2, b = 18446744073709551618 };
    fn check(i: u128) u8 {
        const e: E = @fromBackingInt(@intCast(i));
        return if (e == .a) 42 else 1;
    }
    pub fn start() u8 {
        return check(2);
    }
}.start, 42 };

pub const case_5343 = .{ struct {
    const Table = struct {
        n: usize,
        fn len(self: Table) usize {
            return self.n;
        }
    };
    fn make() Table {
        var n: usize = 0;
        while (n < 3) n += 1;
        return .{ .n = n };
    }
    const table = make();
    comptime {
        for (0..999) |_| {}
        if (table.len() != 3) @compileError("bad");
    }
    pub fn start() u8 {
        return 42;
    }
}.start, 42 };

pub const case_5344 = .{ struct {
    fn View(comptime T: type) type {
        return struct {
            const Self = @This();
            words: []const T,
            last: T,
            fn init(x: T) Self {
                return Self{ .words = &[_]T{}, .last = x };
            }
        };
    }
    pub fn start() usize {
        const v = View(u128).init(@as(u128, 19) << 64);
        return v.words.len + @as(usize, @intCast(v.last >> 64));
    }
}.start, 19 };

pub const case_5345 = .{ struct {
    const Set = error{ Mid, Zed };
    fn flag(n: u32) Set!bool {
        if (n == 1) return error.Mid;
        if (n == 2) return error.Zed;
        return n == 0;
    }
    fn number(n: u32) Set!u32 {
        return if (n == 1) error.Mid else n;
    }
    pub fn start() u32 {
        var k: u32 = 1;
        if (flag(k) catch |e| switch (e) {
            error.Mid => blk: {
                k += 1;
                break :blk true;
            },
            error.Zed => true,
        }) return k + 7;
        return k;
    }
}.start, 9 };

pub const case_5346 = .{ struct {
    const Entry = struct { n: usize };
    const enabled = true;
    items: if (enabled) ?[]Entry else ?noreturn,
    view: ?[]const Entry,
    pub fn start() usize {
        if (state.view == null) return 1;
        if (state.items == null) return 17;
        return 42;
    }
    var state: @This() = .{ .view = &.{}, .items = null };
}.start, 17 };

pub const case_5347 = .{ struct {
    const Args = struct { items: []const [*:0]const u8 };
    pub fn start() u8 {
        const empty: Args = .{ .items = &[_][*:0]const u8{} };
        const full: Args = .{ .items = &[_][*:0]const u8{ "a", "*" } };
        if (empty.items.len != 0 or full.items.len != 2) return 0;
        return full.items[1][0];
    }
}.start, 42 };

pub const case_5348 = .{ struct {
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
}.returnedLater, 15 };

pub const case_5349 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            const Owner = @This();
            bytes: [*]u8 = undefined,
            n: u8,
            const View = struct {
                value: u8,
                fn restore(self: View) Owner {
                    return .{ .n = self.value };
                }
            };
            fn view(n: u8) View {
                return .{ .value = n };
            }
            fn read(self: Owner) u8 {
                return self.n + @sizeOf(T);
            }
        };
    }
    const A = Box(u16);
    const B = Box(u64);
    pub fn start() u8 {
        const a = A.view(12).restore();
        const b = B.view(20).restore();
        return a.read() + b.read();
    }
}.start, 42 };

pub const case_5350 = .{ struct {
    const Current = Record("");
    const Empty = Inner(7, "");
    fn Record(comptime name: ?[]const u8) type {
        return Inner(7, name);
    }
    fn Inner(comptime fallback: u8, comptime name: ?[]const u8) type {
        return struct {
            fn read() u8 {
                if (name) |bytes| return if (bytes.len == 0) 3 else bytes[0];
                return fallback;
            }
        };
    }
    pub fn start() u8 {
        if (Record(null).read() != 7 or Empty.read() != 3) return 1;
        return Current.read();
    }
}.start, 3 };

pub const case_5351 = .{ struct {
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
    const input: i8 = 128;
}.start, 42 };

pub const case_5352 = .{ struct {
    const net = struct {
        const Address = union(enum) { ip: [4]u8, path: []const u8 };
        const Socket = struct { fd: u8, address: Address };
    };
    const Stream = struct { socket: net.Socket, pending: []u8 = &.{}, name: []const u8 = "ab" };
    fn clear(pending: *[]u8) void {
        pending.* = &.{};
    }
    fn rename(name: *[]const u8, to: []const u8) void {
        name.* = to;
    }
    fn count(name: *const []const u8) usize {
        return name.len;
    }
    fn take(s: *Stream, max: usize) usize {
        const n = @min(max, s.pending.len);
        if (n < s.pending.len) {
            s.pending = s.pending[n..];
        } else clear(&s.pending);
        rename(&s.name, "abcd");
        return n;
    }
    pub fn start() u8 {
        var bytes = "hello world".*;
        var s: Stream = .{ .socket = .{ .fd = 1, .address = .{ .ip = .{ 1, 2, 3, 4 } } }, .pending = &bytes };
        const x = take(&s, 4);
        if (s.pending.len != 7 or s.pending[0] != 'o') return 1;
        const y = take(&s, 40);
        if (s.pending.len != 0) return 2;
        return @intCast(x + y + 27 + count(&s.name));
    }
}.start, 42 };

pub const case_5353 = .{ struct {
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
        saved = @intFromPtr(pair.input.bytes.ptr);
    }
}.start, 7 };

pub const case_5354 = .{ struct {
    const E = enum(u8) { A = 9, B = 42 };
    fn pick(fail: bool) error{B}!E {
        if (fail) return error.B;
        return .B;
    }
    fn check() !u8 {
        var x: error{B}!E = undefined;
        x = .B;
        if ((try x) != E.B) return 1;
        const y: error{B}!E = .A;
        if ((try y) != E.A) return 2;
        if ((try @as(error{B}!E, .B)) != E.B) return 3;
        x = y;
        var z: error{ A, B }!E = undefined;
        z = x;
        x = error.B;
        if ((try z) != E.A) return 6;
        z = x;
        if (z != error.B) return 7;
        var open: anyerror!E = error.A;
        open = .B;
        if ((try open) != E.B) return 8;
        return @backingInt(try pick(false));
    }
    pub fn start() u8 {
        _ = pick(true) catch return check() catch 4;
        return 5;
    }
}.start, 42 };

pub const case_5355 = .{ struct {
    const Tag = enum { a, b, none };
    const S = struct { tag: Tag = .none };
    fn choose(n: i8) u8 {
        var s = S{};
        s.tag = switch (n) {
            -1 => .a,
            1 => .b,
            else => {
                s.tag = .a;
                return if (s.tag == .a) 2 else 0;
            },
        };
        return if (s.tag == .b) 40 else 0;
    }
    pub fn start() u8 {
        return choose(1) + choose(0);
    }
}.start, 42 };

pub const case_5356 = .{ struct {
    const Rec = struct { a: u32, s: []const u8 = "" };
    const U = union(enum) { rec: Rec, flag: bool };
    const E = enum { a, b };
    fn describe(value: anytype) usize {
        return if (@TypeOf(value) == type) @typeName(value).len else value;
    }
    fn sum(args: anytype) usize {
        return describe(args[0]) * args[1];
    }
    fn show(comptime T: type, n: usize) usize {
        return sum(.{ T, n });
    }
    pub fn start() u8 {
        inline for (.{ Rec, U, E, ?Rec, ?U, ?E, []const Rec, ?[]const Rec, ?[]const U, u32 }) |T| {
            if (show(T, 2) != 2 * @typeName(T).len) return 1;
        }
        return 42;
    }
}.start, 42 };

pub const case_5357 = .{ struct {
    pub fn start() u8 {
        const a: [2]u8 = .{ 4, 5 };
        var i: usize = undefined;
        i = 3;
        comptime {
            _ = a[i];
        }
        return 7;
    }
}.start, 7 };

pub const case_5358 = .{ struct {
    const A = extern struct { x: u8, y: u32 };
    const B = extern struct { y: u16, x: u8 };
    fn Bytes(comptime P: type) type {
        const p = @typeInfo(P).pointer;
        var attrs = p.attrs;
        attrs.@"align" = @alignOf(p.child);
        return @Pointer(.one, attrs, [@sizeOf(p.child)]u8, null);
    }
    fn bytes(p: anytype) Bytes(@TypeOf(p)) {
        return @ptrCast(@alignCast(p));
    }
    fn make(comptime T: type, n: u8) T {
        var item: T = undefined;
        @memset(bytes(&item), n);
        item.x = @sizeOf(T);
        return item;
    }
    pub fn start() u8 {
        const a = make(A, 10);
        const b = make(B, 20);
        if (a.y != 0x0a0a0a0a or b.y != 0x1414) return 1;
        return a.x + b.x;
    }
}.start, 12 };

pub const case_5359 = .{ struct {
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
        const out: *Sink = @ptrCast(@alignCast(h[0].context));
        if (i == 1) out.saved = h[0].bytes;
    }
}.start, 40 };

pub const case_5360 = .{ struct {
    pub fn start() u8 {
        return if (take(-1) < 0) 42 else 0;
    }
    fn take(x: i8) u8 {
        return if (x < 0) 255 else 0;
    }
}.start, 0 };

pub const case_5361 = .{ struct {
    const Inner = union(enum) { ok: u32, err: u8 };
    const Other = union(enum) { ok: u32, err: u8 };
    const Name = struct { bytes: []const u8 };
    const Result = union(enum) { address: Inner, name: Name };
    fn Queue(T: type) type {
        return struct {
            id: u8,
            pub fn putAll(q: *@This(), items: []const T) void {
                q.put(items);
            }
            pub fn put(q: *@This(), items: []const T) void {
                q.id = items[0].address.err + items[1].name.bytes[1];
            }
        };
    }
    const Alias = Result;
    const Table = struct { cb: *const fn (*Queue(Result)) void };
    fn inner() error{Bad}!Inner {
        return .{ .err = 2 };
    }
    fn name() ?Name {
        return .{ .bytes = "ab" };
    }
    fn lookup(q: *Queue(Alias)) void {
        const addr = inner() catch return;
        if (name()) |n| q.putAll(&.{ .{ .address = addr }, .{ .name = n } });
    }
    pub fn start() u8 {
        const table = Table{ .cb = lookup };
        _ = table;
        return 37;
    }
}.start, 37 };

pub const case_5362 = .{ struct {
    const Tags = struct {
        const Op = enum(u8) { a, b };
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

pub const case_5363 = .{ struct {
    fn dead() u8 {
        const n: u8 = if (true) 999 else 0;
        return n;
    }
    pub fn f() u8 {
        const a: u8 = if (false) 257 else 20;
        const b: u8 = switch (true) {
            true => 22,
            false => 300,
        };
        return a + b;
    }
}.f, 42 };

pub const case_5364 = .{ struct {
    const Mode = enum(u8) { a = 3, b = 7 };
    fn pick(comptime m: Mode) u8 {
        return @backingInt(m);
    }
    fn twice(comptime m: Mode) u8 {
        return comptime blk: {
            const first = pick(m);
            break :blk first + pick(m);
        };
    }
    pub fn start() u8 {
        return twice(.a) + twice(.b);
    }
}.start, 20 };

pub const case_5365 = .{ struct {
    fn make(comptime T: type, n: anytype) T {
        return switch (@typeInfo(T)) {
            inline .array, .vector => |a| arr: {
                var values: [a.len]a.child = undefined;
                for (&values) |*v| v.* = n;
                break :arr values;
            },
            else => unreachable,
        };
    }
    pub fn start() u32 {
        if (make([3]u32, @as(u32, 65537))[2] != 65537) return 1;
        if (make([4]u8, @as(u8, 19))[3] != 19) return 2;
        if (make(@Vector(4, u8), @as(u8, 31))[3] != 31) return 3;
        return make(@Vector(3, u32), @as(u32, 42))[2];
    }
}.start, 42 };

pub const case_5366 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            x: T = 40,
            pub const init: @This() = .{};
        };
    }
    const flag = true;
    pub fn start() u8 {
        var b: if (flag) Box(u8) else void = if (flag) .init else {};
        b.x += 2;
        return b.x;
    }
}.start, 42 };

pub const case_5367 = .{ struct {
    const Node = struct { next: ?*Node = null, value: u8 };
    var last = Node{ .value = 7 };
    var first = Node{ .value = 2, .next = &last };
    fn sum(head: ?*Node) u8 {
        var total: u8 = 0;
        for ([_]?*Node{ head, null, head }, 0..) |start_node, i| {
            var it = start_node;
            const end: *End = while (it) |node| {
                it = node.next;
                if (it == null) break node;
            } else {
                continue;
            };
            total += end.value + @as(u8, @intCast(i));
        }
        return total;
    }
    pub fn start() u8 {
        return sum(&first);
    }
    const End = Node;
}.start, 16 };

pub const case_5368 = .{ struct {
    const valid = true;
    const Alias = E;
    const E = enum(@Int(.unsigned, @bitSizeOf(usize) - 3)) {
        comptime {
            if (!valid) @compileError("invalid");
        }
        a = 42,
        _,
    };
    pub fn start() u8 {
        const n: Alias = E.a;
        return @intCast(@backingInt(n));
    }
}.start, 42 };

pub const case_5369 = .{ struct {
    const Outer = struct {
        const factor = @This().base;
        const base = 5;
        const Inner = struct {
            fn scale(x: u8) u8 {
                return x *% factor;
            }
        };
    };
    pub fn start() u8 {
        return Outer.Inner.scale(7);
    }
}.start, 35 };

pub const case_5370 = .{ struct {
    const Owner = struct { ptr: *anyopaque };
    const Entry = struct { data: [2]u8 };
    const Result = struct { n: usize };
    fn outer(o: Owner) error{Bad}!Result {
        var entry = Entry{ .data = .{ 4, 38 } };
        return read(o, &entry);
    }
    pub fn run() usize {
        var out: usize = 0;
        const result = outer(.{ .ptr = &out }) catch return 0;
        return result.n + out;
    }
    inline fn read(o: Owner, entry: *Entry) error{Bad}!Result {
        const dst: *usize = @ptrCast(@alignCast(o.ptr));
        dst.* = entry.data[0];
        return .{ .n = entry.data[1] };
    }
}.run, 42 };

pub const case_5371 = .{ struct {
    const Id = struct { value: u8 };
    fn Item(comptime T: type) type {
        return struct { id: T };
    }
    fn select(items: []Item(Id), fail: bool) ![]Item(Id) {
        if (fail) return error.Missing;
        return items;
    }
    pub fn start() usize {
        var items = [_]Item(Id){ .{ .id = .{ .value = 7 } }, .{ .id = .{ .value = 40 } } };
        const result = select(&items, false) catch return 1;
        _ = select(result, true) catch return result[1].id.value + result.len;
        return 2;
    }
}.start, 42 };

pub const case_5372 = .{ struct {
    const Type = struct {
        data: Data,
        is_type_val: bool,
        const Data = union(enum) {
            pointer: struct { size: u8, is_const: bool, elem_ty: *const Type },
            array: struct { count: ?u64, elem_ty: *const Type },
            other: u32,
        };
    };
    fn swap(ty: Type, new: *const Type) ?Type {
        switch (ty.data) {
            inline .pointer, .array => |info, tag| {
                var new_info = info;
                new_info.elem_ty = new;
                const data = @unionInit(Type.Data, @tagName(tag), new_info);
                return .{ .data = data, .is_type_val = ty.is_type_val };
            },
            .other => return null,
        }
    }
    pub fn start() u8 {
        const a: Type = .{ .data = .{ .other = 40 }, .is_type_val = true };
        const b: Type = .{ .data = .{ .other = 1 }, .is_type_val = true };
        const p = swap(.{ .data = .{ .pointer = .{ .size = 7, .is_const = true, .elem_ty = &a } }, .is_type_val = false }, &b).?;
        const q = swap(.{ .data = .{ .array = .{ .count = 6, .elem_ty = &a } }, .is_type_val = true }, &a).?;
        if (swap(a, &b) != null or p.is_type_val or !q.is_type_val or !p.data.pointer.is_const) return 1;
        return @intCast(p.data.pointer.elem_ty.data.other + q.data.array.elem_ty.data.other + q.data.array.count.? + p.data.pointer.size - 12);
    }
}.start, 42 };

pub const case_5373 = .{ struct {
    const Row = struct { T: type };
    const Other = struct { T: type };
    fn count(comptime rows: []const Row) u8 {
        return @intCast(rows.len);
    }
    pub fn start() u8 {
        return count(&.{.{ .T = u8 }}) + count(&.{});
    }
}.start, 1 };

pub const case_5374 = .{ struct {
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
        const n = work(true, 7) catch |err| recover: {
            if (err != error.Bad) return 0;
            offset = 10;
            break :recover 2;
        };
        return events + n + offset;
    }
}.start, 14 };

pub const case_5375 = .{ struct {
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
    var b: A = A.init;
}.start, 61 };

pub const case_5376 = .{ struct {
    comptime {
        const a: ?comptime_int = 7;
        const b: u16 = a.?;
        if (b != 7) @compileError("bad payload");
    }
    pub fn start() u8 {
        return 0;
    }
}.start, 0 };

pub const case_5377 = .{ struct {
    fn splat(comptime T: type, x: @typeInfo(T).vector.child) T {
        return @splat(x);
    }
    fn signs(x: anytype) @Vector(3, bool) {
        const F = @typeInfo(@TypeOf(x)).vector.child;
        const I = @Vector(3, @Int(.signed, @typeInfo(F).float.bits));
        return @as(I, @bitCast(x)) < splat(I, 0);
    }
    fn check(comptime T: type, comptime a: T) bool {
        const m = signs(a);
        return m[0] and m[1] and !m[2];
    }
    pub fn start() u8 {
        if (!check(@Vector(3, f80), .{ -0.0, -1.5, 0.0 })) return 1;
        if (!check(@Vector(3, f128), .{ -0.0, -1.5, 0.0 })) return 2;
        return 42;
    }
}.start, 42 };

pub const case_5378 = .{ struct {
    fn read(a: []const u8) u8 {
        return if (a.len == 0) 1 else a[0];
    }
    pub fn start() u8 {
        return read(&@as([0]u8, .{})) + read(&@as([1]u8, .{41}));
    }
}.start, 42 };

pub const case_5379 = .{ struct {
    fn foo() callconv(.{ .x86_64_sysv = .{ .incoming_stack_alignment = 24 } }) void {}
    pub fn start() u8 {
        return 42;
    }
}.start, 42 };

pub const case_5380 = .{ struct {
    pub fn start() usize {
        const U = union(enum) {};
        _ = U;
        return 0;
    }
}.start, 0 };

pub const case_5381 = .{ struct {
    fn sq(comptime k: u16) u16 {
        return k * k;
    }
    fn both(comptime a: bool, comptime k: u16) u16 {
        return if (a) k else 0;
    }
    const list = [_]u16{ 4, 1, 3 };
    fn total() u16 {
        var n: u16 = 0;
        for (list) |k| n += sq(k);
        for (list, 0..) |k, i| n += both(i == 1, k + 15);
        return n;
    }
    const t = total();
    pub fn start() u8 {
        return @intCast(t);
    }
}.start, 42 };

pub const case_5382 = .{ struct {
    const Identifier = union(enum) { number: i64, string: []const u8 };
    const Rpc = union(enum) {
        request: ID,
        other,
        pub const ID = Identifier;
    };
    fn Box(comptime T: type) type {
        return struct { id: ?Rpc.ID, value: union(enum) { result: T, bad: u8 } };
    }
    fn check(id: ?Rpc.ID) u8 {
        const b: Box(void) = .{ .id = id, .value = .{ .bad = 2 } };
        const x = b.id orelse return 0;
        return @intCast(x.number + b.value.bad);
    }
    pub fn start() u8 {
        if (check(null) != 0) return 1;
        return check(.{ .number = 40 });
    }
}.start, 42 };

pub const case_5383 = .{ struct {
    const R = struct { n: u8 };
    fn get(n: u8) error{Oops}!R {
        if (n == 0) return error.Oops;
        return .{ .n = n };
    }
    fn fail(e: anyerror) noreturn {
        _ = @errorName(e);
        @panic("failed");
    }
    fn run(n: u8) u8 {
        const x = inner: {
            const a = n + 1;
            break :inner get(a) catch |e| fail(e);
        };
        return x.n;
    }
    pub fn start() u8 {
        return run(41);
    }
}.start, 42 };

pub const case_5384 = .{ struct {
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
        _ = h;
        _ = n;
        return .{ null, msgs[0].bytes[1] };
    }
}.start, 84 };

pub const case_5385 = .{ struct {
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
        return escape(op)[1];
    }
    fn escape(op: Op) []const u8 {
        switch (op) {
            .a => |*p| return p.data,
            .b => |p| return p.data,
        }
    }
}.start, 121 };

pub const case_5386 = .{ struct {
    fn run(x: ?u8) u8 {
        var n: u8 = 1;
        while (n < 10) {
            done: {
                const v = x orelse break :done;
                n += 3;
                switch (v) {
                    0 => return n,
                    else => continue,
                }
            }
            return n + 20;
        }
        return n;
    }
    pub fn start() u8 {
        return run(null) + run(0) + run(1);
    }
}.start, 35 };

pub const case_5387 = .{ struct {
    fn fill(comptime T: type, value: T) @Vector(4, T) {
        return @splat(value);
    }
    const values = fill(u16, 21);
    pub fn start() u8 {
        const doubled = values + values;
        return @intCast(doubled[2]);
    }
}.start, 42 };

pub const case_5388 = .{ struct {
    const Item = struct { n: u8 };
    fn read(ptr: anytype) u8 {
        const T = comptime @typeInfo(@TypeOf(ptr)).pointer.child;
        if (comptime @TypeOf(ptr) == *T) return ptr.n;
        return 1;
    }
    pub fn start() u8 {
        var item = Item{ .n = 42 };
        return read(&item);
    }
}.start, 42 };

pub const case_5389 = .{ struct {
    const P = packed struct(u8) {
        low: enum(u3) { a = 1, b = 5 },
        high: enum(u5) { c = 17, d = 23 },
    };
    fn encode(n: u8) u8 {
        const p = P{ .high = @fromBackingInt(@intCast(17)), .low = @fromBackingInt(@intCast(n)) };
        return @bitCast(p);
    }
    pub fn start() u8 {
        return encode(5);
    }
}.start, 141 };

pub const case_5390 = .{ struct {
    const answer = (@as(u8, 1) <<| (1 << 150)) - 213;
    pub fn start() u8 {
        return answer;
    }
}.start, 42 };

pub const case_5391 = .{ struct {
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
        return make(&[_]Flag{}).n[1];
    }
}.start, 17 };

pub const case_5392 = .{ struct {
    fn check(x: f128, y: f128, z: f128) u8 {
        if (@as(f16, @floatCast(x)) != 0x1.004p0) return 1;
        if (@as(f32, @floatCast(y)) != -0x1.000002p0) return 2;
        if (@as(f64, @floatCast(z)) != 0x1.0000000000001p0) return 3;
        return 42;
    }
    pub fn start() u8 {
        return check(0x1.0020000000000000000000000001p0, -0x1.0000010000000000000000000001p0, 0x1.0000000000000800000000000001p0);
    }
}.start, 42 };

pub const case_5393 = .{ struct {
    const Row = struct { number: u8 };
    const Api = struct {
        pub fn Payload() type {
            return ?Row;
        }
    };
    fn get(n: u8) error{Bad}!Api.Payload() {
        if (n == 0) return null;
        return .{ .number = n };
    }
    fn Result(comptime f: anytype) type {
        return @typeInfo(@TypeOf(f)).@"fn".return_type.?;
    }
    fn invoke(comptime f: anytype, n: u8) Result(f) {
        return f(n);
    }
    pub fn start() u8 {
        if ((invoke(get, 0) catch return 1) != null) return 2;
        if (invoke(get, 42)) |item| {
            if (@TypeOf(item) != Api.Payload()) @compileError("wrong payload");
            return item.?.number;
        } else |_| return 3;
    }
}.start, 42 };

pub const case_5394 = .{ struct {
    fn Box(comptime T: type) type {
        const P = @Pointer(.one, @typeInfo(T).pointer.attrs, u8, null);
        return struct {
            ptr: [*]u8,
            fn at(self: *@This(), n: usize) ?P {
                if (n >= 2) return null;
                return &self.ptr[n];
            }
        };
    }
    pub fn start() u8 {
        var arr = [_]u8{ 7, 41 };
        var box = Box([]u8){ .ptr = &arr };
        if (box.at(2) != null) return 1;
        box.at(1).?.* += 1;
        return arr[1];
    }
}.start, 42 };

pub const case_5395 = .{ struct {
    fn read(t: anytype) u8 {
        if (@TypeOf(t) != struct { u128, i128 }) return 5;
        if (@TypeOf(t[0]) != u128 or @TypeOf(t[1]) != i128) return 1;
        if (t[0] != 0x8123456789abcdef_0123456789abcdef) return 2;
        if (t[1] != -0x123456789abcdef0_fedcba9876543210) return 3;
        return 42;
    }
    fn forward(t: anytype) u8 {
        return read(t);
    }
    fn pack(a: u128, b: i128) u8 {
        const t = .{ a, b };
        if (t[0] != a or t[1] != b) return 4;
        return forward(t);
    }
    pub fn answer() u8 {
        return pack(0x8123456789abcdef_0123456789abcdef, -0x123456789abcdef0_fedcba9876543210);
    }
}.answer, 42 };

pub const case_5396 = .{ struct {
    const E = enum(u32) { zero, other = 9, _ };
    fn get(n: u8) error{Bad}!E {
        if (n == 2) return error.Bad;
        return .zero;
    }
    inline fn read(n: u8) error{Bad}!u8 {
        const e = if (n == 0) null else try get(n);
        return @intCast(@backingInt(e orelse .other));
    }
    fn check(n: u8) u8 {
        return read(n) catch 33;
    }
    pub fn start() u8 {
        return check(0) + check(1) + check(2);
    }
}.start, 42 };

pub const case_5397 = .{ struct {
    const Arg = struct { value: ?[]const u8 = null };
    fn read(arg: Arg, input: ?[]const u8) u8 {
        const none = @as(@TypeOf(arg.value), null);
        if (none != null) return 1;
        const value = @as(@TypeOf(arg.value), input) orelse return 2;
        return value[0];
    }
    pub fn start() u8 {
        return read(.{}, "*");
    }
}.start, 42 };

pub const case_5398 = .{ struct {
    var a: [6]u16 = undefined;
    pub fn start() u8 {
        @memset(&a, 1);
        a[5] = 42;
        @memcpy(a[0..3], a[3..6]);
        @memmove(a[2..5], a[0..3]);
        return @intCast(a[4]);
    }
}.start, 42 };

pub const case_5399 = .{ struct {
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
}.failingFalse, 110 };
