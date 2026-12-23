//! Cases whose result depends on the mode, as a bare union's size does, or on
//! the backend. The release modes leave them out.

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

pub const case_3531 = .{ struct {
    const b = @import("builtin");
    pub fn start() u8 {
        const backend = @tagName(b.zig_backend);
        if (backend.len != 13 or backend[7] != 'x') return 1;
        return @tagName(b.target.os.tag)[0];
    }
}.start, 108 };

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

pub const case_341 = .{ struct {
    fn size(comptime T: type) u8 {
        return @sizeOf(T);
    }
    pub fn start() u8 {
        const U = union {
            fn H(comptime T: type) type {
                return struct { x: T, y: u16 };
            }
            f0: H(*@This()),
            f1: H(***@This()),
        };
        return size(U);
    }
}.start, 24 };

pub const case_517 = .{ struct {
    fn unknown() u16 {
        return undefined;
    }
    pub fn main() u16 {
        return unknown();
    }
}.main, 43690 };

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

pub const case_1579 = .{ struct {
    pub const Node = struct {
        pub const Index = enum(u32) { root, _ };
        pub const Data = union { pair: struct { Index, Index }, byte: u8 };
    };
    pub fn start() usize {
        return @sizeOf(Node.Data) * 100 + @alignOf(Node.Data);
    }
}.start, 1204 };

pub const case_1605 = .{ struct {
    const Node = struct {
        const Index = u64;
        const Data = union { index: Index, byte: u8 };
    };
    pub fn start() usize {
        return @sizeOf(Node.Data);
    }
}.start, 16 };

pub const case_1225 = .{ struct {
    pub fn start() u8 {
        var value: ?[3]u8 = null;
        value = undefined;
        value.? = @splat(42);
        return value.?[2];
    }
}.start, 42 };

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

pub const case_3715 = .{ struct {
    pub fn start() u8 {
        const Pair = packed struct { lo: u7, hi: u8 };
        const Host = packed struct { pad: u9, pair: Pair };
        const host: Host = undefined;
        return @intFromBool(@TypeOf(&host.pair.hi) == *align(4:16:4) const u8);
    }
}.start, 1 };

pub const case_3886 = .{ struct {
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
        return @intFromPtr(&xs[1]) - @intFromPtr(&xs[0]) + items(.b, bytes, 0).len;
    }
}.start, 3 };

pub const case_3944 = .{ struct {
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
        return @intFromPtr(&xs[1]) - @intFromPtr(&xs[0]) + items(.b, bytes, 0).len;
    }
}.start, 12 };

pub const case_3986 = .{ struct {
    pub const Node = struct {
        pub const Index = enum(u8) { root, _ };
        pub const Data = union { pair: struct { Index, Index }, byte: u8 };
    };
    pub fn start() usize {
        return @sizeOf(Node.Data) * 100 + @alignOf(Node.Data);
    }
}.start, 301 };

pub const case_4111 = .{ struct {
    pub const Node = struct {
        pub const Index = enum(u64) { root, _ };
        pub const Data = union { pair: struct { Index, Index }, byte: u8 };
    };
    pub fn start() usize {
        return @sizeOf(Node.Data) * 100 + @alignOf(Node.Data);
    }
}.start, 2408 };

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

pub const case_4420 = .{ struct {
    const Node = struct {
        const Index = u16;
        const Data = union { index: Index, byte: u8 };
    };
    pub fn start() usize {
        return @sizeOf(Node.Data);
    }
}.start, 4 };

pub const case_5607 = .{ struct {
    const Input = A;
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
}.start, 13 };
