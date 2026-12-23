pub const case_3600 = .{ struct {
    fn check(n: u8) void {
        if (n != 7) unreachable;
    }
    const a: u8 = switch (b: {
        var n = 4;
        defer check(n);
        defer n = 7;
        break :b n;
    }) {
        else => |v| v,
    };
    comptime {
        if (a != 4) @compileError("wrong result");
    }
    pub fn start() u8 {
        return a;
    }
}.start, 4 };

pub const case_3601 = .{ struct {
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
        return src;
    }
}.start, 42 };

pub const case_3602 = .{ struct {
    const Index = enum(u8) { none = 255, _ };
    fn Args(comptime F: type) type {
        const params = @typeInfo(F).@"fn".param_types;
        var fields: [params.len]type = undefined;
        inline for (params, 0..) |arg, i| fields[i] = arg.?;
        return @Tuple(&fields);
    }
    fn take(index: Index) u8 {
        return @backingInt(index);
    }
    fn apply(f: anytype, args: Args(@TypeOf(f))) u8 {
        return @call(.auto, f, args);
    }
    pub fn start() u8 {
        return run(42);
    }
    fn run(i: usize) u8 {
        return apply(take, .{@fromBackingInt(@intCast(i))});
    }
}.start, 42 };

pub const case_3603 = .{ struct {
    const Tag = enum(u32) { old = 1, unused = 5 };
    const S = struct { tags: ?[]const Tag = null, n: u32 };
    const Sum = struct {
        total: u32 = 0,
        fn write(self: *Sum, v: anytype) error{Bad}!void {
            const T = @TypeOf(v);
            switch (@typeInfo(T)) {
                .int => {
                    if (v == 99) return error.Bad;
                    self.total += v;
                },
                .@"enum" => try self.write(@backingInt(v)),
                .optional => if (v) |p| try self.write(p),
                .pointer => for (v) |x| try self.write(x),
                .@"struct" => |info| inline for (info.field_names) |name| try self.write(@field(v, name)),
                else => comptime unreachable,
            }
        }
    };
    pub fn start() u32 {
        var s: Sum = .{};
        s.write(S{ .tags = &.{ .old, .unused }, .n = 36 }) catch return 1;
        return s.total;
    }
}.start, 42 };

pub const case_3604 = .{ struct {
    fn wrap(p: [*c]u8) ?[*c]u8 {
        return p;
    }
    fn pass(p: ?[*c]u8) ?[*c]const u8 {
        return p;
    }
    fn optional(p: [*c]u8) ?*u8 {
        return p;
    }
    fn raw(p: ?*u8) [*c]u8 {
        return p;
    }
    pub fn start() u8 {
        var outer: ?[*c]u8 = null;
        if (pass(outer) != null) return 1;
        outer = wrap(null);
        if (pass(outer) == null or outer.? != null) return 2;
        var p: ?*u8 = optional(null);
        if (p != null or raw(p) != null) return 3;
        var n: u8 = 42;
        p = &n;
        const c = raw(p);
        if (p != c or c != p or optional(c).?.* != 42) return 4;
        outer = c;
        const copy = pass(outer);
        outer = null;
        if (outer != null) return 5;
        return copy.?.*;
    }
}.start, 42 };

pub const case_3605 = .{ struct {
    pub fn start() u8 {
        const Signed = enum(i2) { a = -1, b, c };
        const E = enum { a, b, c };
        const One = enum(u2) { a = 2 };
        const Zero = enum { x };
        const n: Signed = Signed.a;
        if (@backingInt(n) != -1) return 1;
        if (@backingInt(Signed.b) != 0) return 5;
        if (@clz(@backingInt(E.a)) != 2) return 3;
        if (@clz(@backingInt(Zero.x)) != 0) return 4;
        return @backingInt(One.a);
    }
}.start, 2 };

pub const case_3606 = .{ struct {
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
    const t: Table(u8) = .make(.{ .{hi}, .{lo}, .{lo} });
    const lo: u8 = 9;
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

pub const case_3607 = .{ struct {
    pub fn start() u8 {
        const T = extern union { a: u32, b: i32 };
        const Holder = extern struct { rw: *volatile T, ro: *const volatile T, plain: *T };
        var h: *const Holder = undefined;
        if (@TypeOf(&h.rw.a) != *volatile u32 or @TypeOf(&h.rw.b) != *volatile i32) return 1;
        if (@TypeOf(&h.ro.b) != *const volatile i32 or @TypeOf(&h.ro.b) == *volatile i32) return 2;
        if (@TypeOf(&h.plain.a) != *u32 or @TypeOf(&h.rw.a) == *u32) return 3;
        return 0;
    }
}.start, 0 };

pub const case_3608 = .{ struct {
    var bytes = [_]u8{ 17, 42 };
    fn base() usize {
        return @intFromPtr(&bytes);
    }
    fn find() ?[*]u8 {
        var result: ?[*]u8 = null;
        var i: usize = 0;
        var addr = base();
        while (i < 2) : (i += 1) {
            result = @ptrFromInt(addr);
            addr +%= 1;
        }
        return result;
    }
    pub fn start() u8 {
        return find().?[0];
    }
}.start, 42 };

pub const case_3609 = .{ struct {
    const View = struct {
        slices: [2][]const u8,
        fn at(self: *const View, i: usize, j: usize) u8 {
            return self.slices[i][j];
        }
    };
    pub fn start() u8 {
        const v: View = .{ .slices = .{ "a", "bc" } };
        return v.at(1, 1);
    }
}.start, 99 };

pub const case_3610 = .{ struct {
    fn from() *u16 {
        return @ptrFromInt(42);
    }
    fn addr(p: *const u16) usize {
        return @intFromPtr(p);
    }
    pub fn start() u8 {
        if (addr(@ptrFromInt(20)) != 20) return 1;
        var p: *u16 = from();
        if (@intFromPtr(p) != 42) return 2;
        p = @ptrFromInt(38);
        return @intCast(@intFromPtr(p));
    }
}.start, 38 };

pub const case_3611 = .{ struct {
    const Result = struct { handle: u16, file: struct { handle: u8 } };
    fn open(n: u32) error{Bad}!Result {
        if (n == 0) return error.Bad;
        return .{ .handle = @intCast(n + 1), .file = .{ .handle = @intCast(n) } };
    }
    pub fn start() u16 {
        const r = open(255) catch return 0;
        return r.handle + r.file.handle;
    }
}.start, 511 };

pub const case_3612 = .{ struct {
    const Item = struct { content: union(enum) { simple, custom: *const fn (u8) u8 } };
    fn get(n: u8) u8 {
        return n + 1;
    }
    fn pick(i: Item) u8 {
        return switch (i.content) {
            .simple => 0,
            .custom => |f| f(41),
        };
    }
    pub fn start() u8 {
        return pick(.{ .content = .{ .custom = get } });
    }
}.start, 42 };

pub const case_3613 = .{ struct {
    const E = enum { one, six };
    const data = blk: {
        var result: [2]u8 = undefined;
        const ti = @typeInfo(E);
        for (&result, 0..) |*elem, i| {
            elem.* = ti.@"enum".field_names[i][0];
        }
        break :blk result[1];
    };
    pub fn start() u8 {
        return data;
    }
}.start, 115 };

pub const case_3614 = .{ struct {
    const Info = struct { value: u8 };
    var info: Info = .{ .value = 40 };
    inline fn get() !*Info {
        if (Info == void) return error.UnsupportedTarget;
        info.value += 1;
        return &info;
    }
    pub fn start() u8 {
        const di = get() catch |err| switch (err) {
            error.UnsupportedTarget => return 0,
        };
        di.value += 1;
        return info.value;
    }
}.start, 42 };

pub const case_3615 = .{ struct {
    const Pair = struct { x: u8, y: u8 };
    fn get(n: u8) !u8 {
        if (n < 3) return error.Bad;
        return n;
    }
    fn read(n: u8) !u8 {
        const pair: ?Pair = blk: {
            if (n == 0) break :blk null;
            if (n == 1) break :blk null;
            const x = try get(n);
            break :blk .{ .x = x, .y = n + 3 };
        };
        const p = pair orelse return 7;
        return p.x + p.y;
    }
    fn checked(n: u8) u8 {
        return read(n) catch |err| {
            if (err != error.Bad) return 100;
            return 11;
        };
    }
    pub fn start() u8 {
        return checked(0) + checked(1) + checked(2) + checked(4);
    }
}.start, 36 };

pub const case_3616 = .{ struct {
    const Item = struct { n: u8 };
    pub fn start() u8 {
        const A = struct {
            const Item = struct { n: u8 };
        };
        const x: A.Item = .{ .n = 42 };
        return x.n;
    }
}.start, 42 };

pub const case_3617 = .{ struct {
    const Row = struct {
        x: u8,
        fn make(n: u8) [2]Row {
            return .{ .{ .x = 11 }, .{ .x = n } };
        }
    };
    const rows = blk: {
        var n: u8 = 30;
        n += 1;
        break :blk Row.make(n);
    };
    fn read(p: *const [2]Row) u8 {
        return p[0].x + p[1].x;
    }
    pub fn start() u8 {
        return read(&rows);
    }
}.start, 42 };

pub const case_3618 = .{ struct {
    pub fn start() usize {
        const S = struct {
            const A = struct {
                c: B = B{},
                pub fn d() void {
                    var f: A = .{};
                    f.e();
                }
                pub fn e(g: A) void {
                    if (g.c.buffer.len != 255) unreachable;
                }
            };
            const C = struct { buffer: [255]u8 = undefined };
            const B = struct { buffer: [255]u8 = undefined };
        };
        comptime {
            S.A.d();
            S.A.d();
        }
        return 1;
    }
}.start, 1 };

pub const case_3619 = .{ struct {
    const S = struct { a: u8, b: u16 };
    fn Child(comptime name: []const u8) type {
        return @FieldType(S, name);
    }
    fn get(comptime name: []const u8) Child(name) {
        return 1;
    }
    pub fn start() u8 {
        return 10 * @sizeOf(@TypeOf(get("a"))) + @sizeOf(@TypeOf(get("b")));
    }
}.start, 12 };

pub const case_3620 = .{ struct {
    fn Words(comptime T: type, comptime n: usize) type {
        return extern struct {
            const Self = @This();
            items: [n]T,
            pub const filled: Self = .{ .items = @splat(0x2a_00000000_00000007) };
        };
    }
    fn read(comptime W: type) u8 {
        var w = W.filled;
        _ = &w;
        return @intCast(w.items[1] >> 64);
    }
    pub fn start() u8 {
        return read(Words(u128, 2));
    }
}.start, 42 };

pub const case_3621 = .{ struct {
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
    const base: Kind = .{ .num = 3 };
}.start, 11 };

pub const case_3622 = .{ struct {
    const Words = [2]u32;
    fn read(input: []const u8) bool {
        const words: Words = @bitCast([_][4]u8{ input[0..4].*, input[input.len - 4 ..][0..4].* });
        return words[0] == 0x67452301 and words[1] == 0xefcdab89;
    }
    pub fn start() u8 {
        return @intFromBool(read(&.{ 1, 35, 69, 103, 0, 137, 171, 205, 239 }));
    }
}.start, 1 };

pub const case_3623 = .{ struct {
    const Node = struct { next: ?*Node, id: u8 };
    const Other = struct { next: ?*Other, id: u8 };
    pub fn start() u8 {
        var n: Node = .{ .next = undefined, .id = 51 };
        var head: ?*Node = null;
        n.next = head;
        if (n.next != null) unreachable;
        var prev: Node = .{ .next = null, .id = 12 };
        head = &prev;
        n.next = head;
        head = null;
        return n.id + n.next.?.id;
    }
}.start, 63 };

pub const case_3624 = .{ struct {
    const Config = struct {
        const Mode = enum(u8) { cold, warm, hot };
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
}.start, 1 };

pub const case_3625 = .{ struct {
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
        const n = work(3) catch 9;
        if (events != 53621) return 0;
        return n;
    }
}.start, 9 };

pub const case_3626 = .{ struct {
    fn Index(comptime T: type) type {
        return @Enum(u1, .exhaustive, @typeInfo(T).error_set.error_names.?, &.{ 0, 1 });
    }
    fn get(comptime T: type, comptime key: Index(T)) switch (@typeInfo(T)) {
        .error_set => struct { name: [:0]const u8 },
        else => void,
    } {
        return switch (@typeInfo(T)) {
            .error_set => |info| .{ .name = info.error_names.?[@backingInt(key)] },
            else => unreachable,
        };
    }
    pub fn start() u8 {
        return get(error{ A, Beta }, .Beta).name[1];
    }
}.start, 101 };

pub const case_3627 = .{ struct {
    const xs = [_]u16{ 1, 502 };
    fn get() ![]const u16 {
        return &xs;
    }
    pub fn main() usize {
        const v = get() catch return 0;
        return v[1];
    }
}.main, 502 };

pub const case_3628 = .{ struct {
    const Entry = struct {
        index: usize,
        weight: u32,
        fn make(i: usize, w: u32) Entry {
            return .{ .index = i, .weight = w };
        }
    };
    pub fn start() u32 {
        const rows = comptime [_]Entry{ .make(1, 3), .make(0, 2) };
        const values = [_]u32{ 6, 10 };
        var sum: u32 = 0;
        inline for (rows) |row| sum += values[row.index] * row.weight;
        return sum;
    }
}.start, 42 };

pub const case_3629 = .{ struct {
    const Data = struct {
        values: []const Format,
        const Format = union(enum) { relative, unknown_value: []const u8 };
    };
    fn make(comptime T: type) error{Bad}!T {
        return &.{};
    }
    fn read(comptime T: type) !u8 {
        var v: T = undefined;
        inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, F| {
            @field(v, name) = try make(F);
        }
        return if (v.values.len == 0) 42 else 1;
    }
    pub fn start() u8 {
        return read(Data) catch 2;
    }
}.start, 42 };

pub const case_3630 = .{ struct {
    const E = enum { first, second };
    fn run(x: E, skip: bool) u8 {
        done: {
            if (skip) break :done;
            switch (x) {
                .first => return 12,
                .second => break :done,
            }
        }
        return 15;
    }
    pub fn start() u8 {
        return run(.first, false) + run(.second, false) + run(.first, true);
    }
}.start, 42 };

pub const case_3631 = .{ struct {
    const Rules = struct { enabled: bool };
    const Config = struct { paths: ?[]const []const u8 = null, rules: ?Rules = null, count: u8 = 42 };
    fn fill(out: anytype, found: [3]bool) bool {
        const info = @typeInfo(@TypeOf(out.*)).@"struct";
        inline for (found, 0..) |seen, i| {
            if (!seen) {
                const attrs = info.field_attrs[i];
                if (attrs.defaultValue(info.field_types[i])) |default| {
                    @field(out, info.field_names[i]) = default;
                } else return false;
            }
        }
        return true;
    }
    pub fn probe() u8 {
        var out: Config = undefined;
        if (!fill(&out, .{ false, false, false })) return 1;
        if (out.paths != null or out.rules != null) return 2;
        return out.count;
    }
}.probe, 42 };

pub const case_3632 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            blank: [*]const u32 = &empty,
            indexes: [*]const u32 = &ids,
            const ids = [2]u32{ 513, 42 };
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
}.start, 42 };

pub const case_3633 = .{ struct {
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

pub const case_3634 = .{ struct {
    fn Shelf(comptime enabled: bool) type {
        const Mode = enum { idle, busy };
        const State = if (enabled) struct { mode: Mode = .busy, count: u8 = 7 } else struct { count: u32 = 32 };
        return struct { state: State = .{} };
    }
    pub fn start() usize {
        const S = Shelf(true);
        const shelf: S = .{};
        return @as(usize, shelf.state.count) + @sizeOf(S);
    }
}.start, 9 };

pub const case_3635 = .{ struct {
    fn read(mode: enum(u8) {
        a = @bitCast(packed struct(u8) { a: u8 }{ .a = @alignOf(struct {}) }),
    }) u8 {
        return @backingInt(mode);
    }
    pub fn start() u8 {
        return read(.a);
    }
}.start, 1 };

pub const case_3636 = .{ struct {
    fn Cell(comptime T: type) type {
        return struct { n: T };
    }
    fn Box(comptime T: type) type {
        return struct {
            const Self = @This();
            value: Cell(T),
            pub const first: Self = .{ .value = .{ .n = 42 } };
        };
    }
    pub fn start() u8 {
        const box = Box(u8).first;
        return box.value.n;
    }
}.start, 42 };

pub const case_3637 = .{ struct {
    fn Future(T: type) type {
        return struct { handle: ?*anyopaque, result: T };
    }
    const S = struct {
        thread: ?Future(E!void) = null,
        fn set(self: *S) !void {
            self.thread = try create();
        }
        fn check(self: *S) u8 {
            if (self.thread) |_| return 12;
            return 4;
        }
    };
    fn task() !void {
        return error.Bad;
    }
    const E = @typeInfo(@typeInfo(@TypeOf(task)).@"fn".return_type.?).error_union.error_set;
    fn create() !Future(@typeInfo(@TypeOf(task)).@"fn".return_type.?) {
        return .{ .handle = null, .result = error.Bad };
    }
    pub fn start() usize {
        var s: S = .{};
        s.set() catch return 90;
        return s.check();
    }
}.start, 12 };

pub const case_3638 = .{ struct {
    fn read(comptime Outer: type, comptime n: u8, comptime next: u8) u8 {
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
        return read(void, 3, 3) * 10 + read(void, 3, 4);
    }
}.start, 12 };

pub const case_3639 = .{ struct {
    pub fn start() u8 {
        const U = union(enum) {
            a: u8,
            b: u8,
            fn get(self: @This()) u8 {
                return if (self == .b) self.b else 7;
            }
        };
        var x: u8 = 32;
        _ = &x;
        return (U{ .a = x }).get() + (U{ .b = x }).get();
    }
}.start, 39 };

pub const case_3640 = .{ struct {
    const Row = struct { a: u8, bb: u8 };
    comptime {
        const names = @typeInfo(Row).@"struct".field_names;
        var hits: usize = 0;
        outer: for (names) |a| {
            hits += 1;
            for (names) |b| {
                if (a.len == b.len) continue :outer;
            }
            hits += 100;
        }
        if (hits != 2) @compileError("wrong target");
    }
    pub fn start() u8 {
        return 42;
    }
}.start, 42 };

pub const case_3641 = .{ struct {
    noinline fn read(comptime T: type, bytes: []const u8, a: T, b: @Vector(4, f32), c: @Vector(2, i64)) u8 {
        if (b[3] != 2.5 or c[1] != -5) return 1;
        return @intCast(a[7] + bytes.len);
    }
    fn run(x: u16) u8 {
        const a: @Vector(8, u16) = @splat(x);
        return read(@Vector(8, u16), "ok", a, @splat(2.5), .{ 6, -5 });
    }
    pub fn main() u8 {
        return run(40);
    }
}.main, 42 };

pub const case_3642 = .{ struct {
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
        return storage[0..3];
    }
}.start, 42 };

pub const case_3643 = .{ struct {
    const List = struct { items: []u8, capacity: usize };
    const Pen = struct { list: List };
    const Options = struct { pen: ?Pen };
    fn read(p: Pen, yes: bool) u8 {
        var opts = Options{ .pen = if (yes) p else null };
        if (opts.pen) |*pen| pen.list.capacity += 40;
        const result = opts.pen orelse return 0;
        return @intCast(result.list.capacity);
    }
    pub fn start() u8 {
        var data = [_]u8{ 3, 35 };
        const p = Pen{ .list = .{ .items = &data, .capacity = 2 } };
        return read(p, true) + read(p, false);
    }
}.start, 42 };

pub const case_3644 = .{ struct {
    const State = struct { keep: bool, value: u8, saved: bool };
    fn close(s: *State) void {
        s.value += 3;
    }
    fn run(s: *State, active: bool, fail: bool) error{Stop}!void {
        if (active) {
            defer if (!s.keep) close(s) else {
                s.value += 7;
                s.saved = true;
            };
            if (fail) return error.Stop;
        }
        s.value *= 2;
    }
    pub fn start() u8 {
        var s = State{ .keep = false, .value = 1, .saved = false };
        run(&s, true, false) catch return 1;
        if (s.value != 8 or s.saved) return 2;
        if (run(&s, true, true)) |_| return 3 else |_| {}
        if (s.value != 11 or s.saved) return 4;
        s.keep = true;
        run(&s, true, false) catch return 5;
        if (s.value != 36 or !s.saved) return 6;
        s.saved = false;
        if (run(&s, true, true)) |_| return 7 else |_| {}
        if (!s.saved) return 8;
        return s.value;
    }
}.start, 43 };

pub const case_3645 = .{ struct {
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
        return v.bytes[1];
    }
}.start, 42 };

pub const case_3646 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            const Self = @This();
            n: T,
            pub fn make(n: T) error{Empty}!Self {
                if (n == 0) return error.Empty;
                return .{ .n = n };
            }
        };
    }
    const Store = struct {
        const Item = Box(u8);
        const default = Item.make(42) catch unreachable;
        fn read() u8 {
            return get(default);
        }
        fn get(item: Item) u8 {
            return item.n;
        }
    };
    pub fn start() u8 {
        return Store.read();
    }
}.start, 42 };

pub const case_3647 = .{ struct {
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
        return probe(4, 4);
    }
}.start, 54519 };

pub const case_3648 = .{ struct {
    const Loc = union(enum) { ref, ref_const, none, ty: u32 };
    const Info = struct { rl: Loc };
    fn choose(n: u8) u8 {
        const info: Info = .{ .rl = loc: {
            if (n == 1) break :loc .ref;
            if (n == 3) break :loc .ref_const;
            break :loc .none;
        } };
        return switch (info.rl) {
            .ref => 1,
            .ref_const => 42,
            else => 0,
        };
    }
    pub fn start() u8 {
        return choose(3) + choose(1) + choose(0);
    }
}.start, 43 };

pub const case_3649 = .{ struct {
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
        const n = work(0) catch 9;
        if (events != 56381) return 0;
        return n;
    }
}.start, 1 };

pub const case_3650 = .{ struct {
    const U = union(enum) { off, on: u8 };
    const R = struct { state: U };
    fn read(u: U) u8 {
        return u.on;
    }
    pub fn start() u8 {
        var r: R = .{ .state = .{ .on = 73 } };
        const saved = r.state;
        r = .{ .state = .off };
        if (r.state != .off) return 0;
        return read(saved);
    }
}.start, 73 };

pub const case_3651 = .{ struct {
    fn read(n: u16) error{Bad}!u16 {
        if (n == 0) return error.Bad;
        return n;
    }
    fn decode(n: u16, kind: u8) error{Bad}!u32 {
        return switch (kind) {
            0 => 9,
            1 => @as(u32, @bitReverse(try read(n))) + 3,
            else => @as(u32, @byteSwap(try read(n))) + 7,
        };
    }
    pub fn start() u32 {
        if ((decode(0, 0) catch 0) != 9) return 0;
        if ((decode(0, 1) catch 5) != 5) return 1;
        if ((decode(0x4000, 1) catch 0) != 5) return 2;
        return decode(0x2300, 1) catch 0;
    }
}.start, 199 };

pub const case_3652 = .{ struct {
    const State = enum(u32) { ready = 42 };
    fn read(p: *align(1) const u32) u32 {
        return p.*;
    }
    pub fn start() u32 {
        var b: State = .ready;
        return read(@ptrCast(&b));
    }
}.start, 42 };

pub const case_3653 = .{ struct {
    fn view(comptime T: type, bytes: [*]align(8) u8, n: usize) []T {
        const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        return ptr[0..n];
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

pub const case_3654 = .{ struct {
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
}.inner, 32 };

pub const case_3655 = .{ struct {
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
        const n = work(2) catch 9;
        if (events != 54321) return 0;
        return n;
    }
}.start, 9 };

pub const case_3656 = .{ struct {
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
        ctx.state.n = ctx.buf[0] + opt.n;
    }
}.start, 42 };

pub const case_3657 = .{ struct {
    const Leaf = struct { n: u8 };
    const Wrap = struct { ptr: *Leaf, child: Leaf };
    var saved: usize = 0;
    fn use(x: *Leaf) u8 {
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

pub const case_3658 = .{ struct {
    fn down(n: u8, depth: u8) anyerror!u8 {
        if (depth == 0) {
            if (n == 1) return error.Leaf;
            return 30;
        }
        const result = down(n, depth - 1);
        if (n == 2) return error.Parent;
        return result catch 9;
    }
    fn run(n: u8) u8 {
        const result = down(n, 3);
        return result catch 7;
    }
    pub fn start() u8 {
        return run(0) + run(1) + run(2);
    }
}.start, 46 };

pub const case_3659 = .{ struct {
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
        var p: ?*const Make(u8) = null;
        var q: ?*const Make(u8) = null;
        _ = .{ &a, &b, &p, &q };
        return same(p, q);
    }
}.start, 1 };

pub const case_3660 = .{ struct {
    const B = struct { x: [64]u8 align(32) };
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
}.start, 32 };

pub const case_3661 = .{ struct {
    const word = "D";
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
}.main, 149 };

pub const case_3662 = .{ struct {
    const Handle = struct { ptr: *anyopaque };
    const Options = struct { count: usize };
    const Input = union(enum) { data: []const u8, done };
    pub fn start() usize {
        var x: u8 = 3;
        return run(.{ .ptr = &x });
    }
    fn run(h: Handle) usize {
        var buf = [_]u8{3};
        var n: usize = 0;
        while (n < 4) {
            const bytes = read(h, .{ .data = &buf }, .{ .count = 2 }) catch return 0;
            n += bytes.len;
        }
        return n;
    }
    var saved: []const u8 = undefined;
    fn read(h: Handle, input: Input, opts: Options) ![]const u8 {
        const p: *u8 = @ptrCast(h.ptr);
        if (p.* != input.data[0] or opts.count != 2) return error.Bad;
        saved = input.data;
        return "ok";
    }
}.start, 4 };

pub const case_3663 = .{ struct {
    pub fn start() u32 {
        const T = extern struct { tag: u8, data: u32 };
        comptime var x: T = undefined;
        const bytes: *[8]u8 = @ptrCast(&x);
        @memset(bytes, 53);
        return x.data;
    }
}.start, 892679477 };

pub const case_3664 = .{ struct {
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
        saved.* = 3;
        return .{ .value = n.bytes[0] + options.bias, .pad = 0 };
    }
}.start, 42 };

pub const case_3665 = .{ struct {
    fn first(n: u8) error{Empty}!u16 {
        if (n == 0) return error.Empty;
        return @as(u16, n) + 300;
    }
    fn second(n: u8) error{ Small, Large }!u8 {
        if (n == 2) return error.Small;
        if (n == 3) return error.Large;
        return n;
    }
    fn read(n: u8) u8 {
        const value, const flag = blk: {
            const x = first(n) catch break :blk .{ 310, true };
            if (n == 1) return 7;
            const y = second(n) catch |err| switch (err) {
                error.Small => break :blk .{ x, false },
                else => break :blk .{ 320, false },
            };
            switch (y) {
                4, 6 => break :blk .{ x, true },
                else => break :blk .{ x, false },
            }
        };
        return @intCast(value - 300 + @as(u16, @intFromBool(flag)) * 30);
    }
    pub fn start() u8 {
        if (read(0) != 40 or read(1) != 7) return 1;
        if (read(2) != 2 or read(3) != 20) return 2;
        if (read(4) != 34 or read(5) != 5) return 3;
        return read(6);
    }
}.start, 36 };

pub const case_3666 = .{ struct {
    const Event = union(enum) { key: u32, begin, end };
    const Result = struct { event: ?Event, n: u8 };
    fn parse(x: u8) Result {
        const key: u32 = switch (x) {
            1 => return .{ .event = .begin, .n = x },
            2 => return .{ .event = .end, .n = x },
            else => x,
        };
        return .{ .event = .{ .key = key }, .n = x };
    }
    pub fn start() u8 {
        if (parse(1).event.? != .begin) return 1;
        if (parse(2).event.? != .end) return 2;
        return parse(39).n + parse(1).n + parse(2).n;
    }
}.start, 42 };

pub const case_3667 = .{ struct {
    fn Box(comptime T: type) type {
        return struct { x: T };
    }
    fn Pair(comptime T: type) type {
        var types: [2]type = undefined;
        types[0] = Box(T);
        types[1] = Box(T);
        return @Tuple(&types);
    }
    fn Result(comptime T: type) type {
        return struct { pair: Pair(T) };
    }
    fn fill(p: anytype) void {
        inline for (p, 0..) |*v, i| v.x = 20 + i;
    }
    pub fn start() u8 {
        var p: Pair(u8) = undefined;
        fill(&p);
        const r = Result(u8){ .pair = p };
        const copy = Result(u8){ .pair = r.pair };
        return p[0].x + copy.pair[p.len - 1].x;
    }
}.start, 41 };

pub const case_3668 = .{ struct {
    const Row = struct { n: u8, m: u16 };
    fn Box(comptime T: type) type {
        return struct { value: union(enum) { result: T, bad: u8 } };
    }
    fn wrap(comptime T: type, v: T) u8 {
        const b: Box(T) = .{ .value = .{ .result = v } };
        return @intCast(b.value.result.n + b.value.result.m);
    }
    pub fn start() u8 {
        return wrap(Row, .{ .n = 2, .m = 40 });
    }
}.start, 42 };

pub const case_3669 = .{ struct {
    const IO = struct {
        pub const Buffer = struct { bytes: []u8 };
    };
    fn Machine(comptime T: type) type {
        return struct {
            const State = union(enum) { idle, value: T, buffer: IO.Buffer };
            pub fn run(n: u8) u8 {
                var state: State = .idle;
                var i: u8 = 0;
                while (i < n) : (i += 1) {
                    if (state == .idle) {
                        state = .{ .value = 40 };
                    } else {
                        state = .{ .value = state.value + 1 };
                    }
                }
                if (state == .idle) return 0;
                const old = state;
                state = .idle;
                if (state != .idle) return 1;
                return old.value;
            }
        };
    }
    pub fn start() u8 {
        if (Machine(u8).run(0) != 0) return 2;
        return Machine(u8).run(3);
    }
}.start, 42 };

pub const case_3670 = .{ struct {
    pub fn start() u8 {
        var x: u8 = 42;
        const y: [*c]u8 = &x;
        return y[0];
    }
}.start, 42 };

pub const case_3671 = .{ struct {
    const Kind = union(enum) {
        c,
        num: u32,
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

pub const case_3672 = .{ struct {
    const Header = extern struct { len: u32, code: u32 };
    const Other = extern struct { code: u32, len: u32 };
    pub fn start() u32 {
        var bytes: [12]u8 align(4) = @splat(3);
        const h: *align(4) Header = @ptrCast(&bytes);
        h.* = .{ .code = 19, .len = 513 };
        return bytes[1] + h.code + bytes[8];
    }
}.start, 24 };

pub const case_3673 = .{ struct {
    fn Payload(comptime T: type, comptime end: ?T) type {
        if (end) |z| {
            return [:z]align(@alignOf(T)) const T;
        } else {
            return []align(@alignOf(T)) const T;
        }
    }
    fn make(comptime T: type, comptime end: ?T) error{Bad}!Payload(T, end) {
        return &.{"abc"};
    }
    fn forward(comptime T: type, comptime end: T) error{Bad}![:end]const T {
        return make(T, end);
    }
    pub fn start() u8 {
        const a = forward(?[*:0]const u8, null) catch return 1;
        if (a[a.len] != null) return 2;
        const b = make(?[*:0]const u8, null) catch return 3;
        if (b.len != 1 or b[0].?[1] != 'b') return 4;
        const c = forward(?[*:0]const u8, @ptrFromInt(4096)) catch return 5;
        if (@intFromPtr(c[c.len].?) != 4096) return 6;
        return 42;
    }
}.start, 42 };

pub const case_3674 = .{ struct {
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
}.zero, 106 };

pub const case_3675 = .{ struct {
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
        return if (either(5)) trace else 0;
    }
}.answer, 1 };

pub const case_3676 = .{ struct {
    const E = error{Bad};
    fn read(ok: bool) E![]const u8 {
        if (!ok) return error.Bad;
        return "ab";
    }
    fn forward(ok: bool) error{Bad}![]const u8 {
        return read(ok);
    }
    fn get(ok: bool) ![]const u8 {
        return try forward(ok);
    }
    fn text(ok: bool) []const u8 {
        return get(ok) catch return "?";
    }
    pub fn main() usize {
        return text(true)[1] + text(false).len;
    }
}.main, 99 };

pub const case_3677 = .{ struct {
    const n = 2;
    fn fill(scale: i32, value: i32) [n * scale]i32 {
        return @splat(value);
    }
    pub fn start() u8 {
        const a = comptime fill(2, 40);
        const b = comptime fill(1, 2);
        return @intCast(a[3] + b[1]);
    }
}.start, 42 };

pub const case_3678 = .{ struct {
    fn f(x: u32) u32 {
        return x;
    }
    pub fn start() u32 {
        const p: ?*const fn (u32) u32 = &f;
        return p.?(42);
    }
}.start, 42 };

pub const case_3679 = .{ struct {
    const Options = struct { data: ?[3]u8 = null };
    fn pair(data: [3]u8) [2]u32 {
        return .{ data[2], data[0] };
    }
    fn read(options: Options) u32 {
        const words = if (options.data) |data| pair(data) else fallback;
        return words[0] * 10 + words[1];
    }
    pub fn start() u32 {
        if (read(.{ .data = .{ 1, 2, 3 } }) != 31) return 0;
        return read(.{});
    }
    const fallback = [2]u32{ 4, 2 };
}.start, 42 };

pub const case_3680 = .{ struct {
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
        return @intCast(choose(.fail, 7) catch 3);
    }
}.start, 3 };

pub const case_3681 = .{ struct {
    const len = 4;
    fn Mask(comptime T: type) type {
        return if (@typeInfo(T) == .vector) @Vector(len, bool) else bool;
    }
    fn lt(a: anytype, b: anytype) Mask(@TypeOf(a, b)) {
        return a < b;
    }
    pub fn start() u8 {
        const a: @Vector(4, u8) = .{ 1, 2, 3, 4 };
        const b: @Vector(4, u8) = @splat(3);
        return @select(u8, lt(a, b), @as(@Vector(4, u8), @splat(42)), a)[1];
    }
}.start, 42 };

pub const case_3682 = .{ struct {
    const Parser = struct {
        const Node = union(enum) {
            end,
            const Slice = struct { len: u8 };
        };
        fn add(n: u8) !Node.Slice {
            return .{ .len = n };
        }
    };
    pub fn start() u8 {
        const s = Parser.add(23) catch return 0;
        return s.len;
    }
}.start, 23 };

pub const case_3683 = .{ struct {
    const Entry = struct { n: u8 };
    fn read(n: u8) error{ Retry, Bad }!Entry {
        if (n == 0) return error.Retry;
        if (n == 2) return error.Bad;
        return .{ .n = n + 41 };
    }
    fn choose(which: bool, n: u8) !Entry {
        return switch (which) {
            true => blk: {
                var i = n;
                while (true) {
                    break :blk read(i) catch |e| {
                        if (e == error.Retry) {
                            @branchHint(.unlikely);
                            i += 1;
                            continue;
                        } else return e;
                    };
                }
            },
            false => error.Bad,
        };
    }
    pub fn start() u8 {
        if (choose(true, 2)) |_| return 1 else |e| if (e != error.Bad) return 2;
        const v = choose(true, 0) catch return 3;
        return v.n;
    }
}.start, 42 };

pub const case_3684 = .{ struct {
    noinline fn rank(comptime T: type, comptime a: T, comptime b: T) u8 {
        return if (b < a) 5 else 1;
    }
    noinline fn forward(comptime n: comptime_int) u8 {
        return rank(i257, n, 1 << 192);
    }
    pub fn start() u8 {
        return forward(1 << 192) * 10 + forward(0x1000000000000000000000000000000000000000000000000) +
            forward(-1 << 192) + forward(1 << 193) + rank(i257, -1 << 256, 0);
    }
}.start, 18 };

pub const case_3685 = .{ struct {
    fn read(xs: []u8, n: *u8, ok: bool) error{Bad}![]u8 {
        n.* += 1;
        if (!ok) return error.Bad;
        return xs;
    }
    fn size(xs: []u8, n: *u8, ok: bool) usize {
        return (read(xs, n, ok) catch return 7).len;
    }
    fn choose(xs: []u8, n: *u8, ok: bool, fallback: []u8) usize {
        return (read(xs, n, ok) catch fallback).len;
    }
    pub fn main() usize {
        var xs = [_]u8{ 1, 2, 3 };
        var n: u8 = 0;
        const ptr = (read(&xs, &n, true) catch unreachable).ptr;
        ptr[1] = 42;
        if (size(&xs, &n, true) != 3) return 1;
        if (size(&xs, &n, false) != 7) return 2;
        if (choose(&xs, &n, false, xs[2..]) != 1) return 3;
        if (choose(&xs, &n, true, xs[2..]) != 3) return 4;
        if (n != 5) return 5;
        return xs[1];
    }
}.main, 42 };

pub const case_3686 = .{ struct {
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
            const curr = stack.peek();
            if (i == 2 and curr.ctx == .empty) curr.ctx = .{ .value = i + 40 };
        }
        if (stack.guard != 99) return 1;
        return stack.ctx.value;
    }
}.start, 42 };

pub const case_3687 = .{ struct {
    fn Make(comptime T: type) type {
        const E = @Enum(u1, .exhaustive, &.{ "a", "b" }, &.{ 0, 1 });
        const U = @Union(.auto, E, &.{ "a", "b" }, &.{ T, u8 }, &.{ .{}, .{} });
        return struct { x: ?U };
    }
    noinline fn pick(flag: bool) u8 {
        var x: @FieldType(Make(u8), "x") = null;
        if (flag) x = .{ .a = 19 } else x = .{ .b = 20 };
        if (x) |v| {
            switch (v) {
                inline else => |value, tag| {
                    return value + (if (tag == .a) @as(u8, 1) else 2);
                },
            }
        } else return 0;
    }
    pub fn start() u8 {
        return if (pick(true) == 20 and pick(false) == 22) 42 else 0;
    }
}.start, 42 };

pub const case_3688 = .{ struct {
    const T = struct { n: u8 };
    fn step(raw: *anyopaque, buf: *anyopaque) void {
        const t: *T = @ptrCast(@alignCast(raw));
        const b: *[2]u8 = @ptrCast(buf);
        b[1] += t.n;
    }
    fn run(ctx: *anyopaque, cb: *const fn (*anyopaque, *anyopaque) void) u8 {
        var buf = [_]u8{ 1, 28 };
        var n: usize = 0;
        while (n < 2) : (n += 1) cb(ctx, &buf);
        return buf[1];
    }
    pub fn start() u8 {
        var t = T{ .n = 7 };
        return run(&t, step);
    }
}.start, 42 };

pub const case_3689 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 226, b, c = 17, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 191 };

pub const case_3690 = .{ struct {
    inline fn view(rows: [][]const u8) [][]const u8 {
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

pub const case_3691 = .{ struct {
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
    const scale = 3;
}.start, 39 };

pub const case_3692 = .{ struct {
    const enabled = true;
    fn dead() bool {
        @compileError("unreachable operand");
    }
    pub fn start() u8 {
        if (comptime !enabled and dead()) return 1;
        if (comptime (enabled and !enabled) or !enabled) return 2;
        if (comptime enabled and (enabled or dead())) return 42;
        return 3;
    }
}.start, 42 };

pub const case_3693 = .{ struct {
    const R = extern struct {
        tag: u8,
        data: u8 align(@max(@alignOf(?*anyopaque), @min(64, 2 * @sizeOf(usize), 32))),
    };
    pub fn start() usize {
        return @offsetOf(R, "data") + @sizeOf(R);
    }
}.start, 48 };

pub const case_3694 = .{ struct {
    fn choose(b: bool) u8 {
        const n = if (b) 17 else unreachable;
        return n;
    }
    pub fn start() u8 {
        return choose(true);
    }
}.start, 17 };

pub const case_3695 = .{ struct {
    const Flags = packed struct { a: bool = false, b: bool = false };
    const Entry = struct { meta: struct { flags: Flags } };
    const entry: Entry = .{ .meta = .{ .flags = .{ .a = true } } };
    fn read(n: u8) u8 {
        var i: u8 = 0;
        var count: u8 = 0;
        while (i < n) : (i += 1) {
            var e = entry;
            if (!e.meta.flags.a) return 0;
            e.meta.flags = .{ .b = true };
            if (e.meta.flags.b) count += 1;
        }
        return count;
    }
    pub fn start() u8 {
        return read(3);
    }
}.start, 3 };

pub const case_3696 = .{ struct {
    const end = 9;
    const a: [2:end]u16 = .{ 3, 11 };
    pub fn main() usize {
        var n: usize = a.len;
        for (a) |x| n += x;
        return n + a[1..][1] + a[2..3][0] + @sizeOf([2:7]u16) + @bitSizeOf([2:7]u16);
    }
}.main, 88 };

pub const case_3697 = .{ struct {
    fn inspect(T: type) u8 {
        if (T != *const ?*@Vector(7, u16)) return 3;
        if (T == *const ?*const @Vector(7, u16)) return 4;
        const outer = @typeInfo(T).pointer;
        const inner = @typeInfo(@typeInfo(outer.child).optional.child).pointer;
        if (!outer.attrs.@"const" or inner.attrs.@"const") return 1;
        if (inner.child != @Vector(7, u16)) return 2;
        return @typeInfo(inner.child).vector.len;
    }
    pub fn start() u8 {
        return inspect(*const ?*@Vector(7, u16));
    }
}.start, 7 };

pub const case_3698 = .{ struct {
    const E = enum(u16) { a = 500, b = 77, _ };
    pub fn start() u8 {
        var x: E = .a;
        const old = @atomicRmw(E, &x, .Xchg, undefined, .monotonic);
        return if (old == .a) 42 else 0;
    }
}.start, 42 };

pub const case_3699 = .{ struct {
    fn unused(_: anytype) u16 {
        unreachable;
    }
    fn add(x: anytype) u16 {
        return x + 7;
    }
    const table = [_]fn (anytype) u16{ unused, add };
    pub fn start() u32 {
        const info = @typeInfo(@TypeOf(table[1])).@"fn";
        if (!info.is_generic or info.param_types[0] != null) return 0;
        const x = table[1](@as(u8, 10));
        if (info.return_type == u8) return x + 8;
        return x + 16;
    }
}.start, 33 };

pub const case_3700 = .{ struct {
    const R = struct { n: u8 };
    threadlocal var last: ?R = null;
    fn take() ?R {
        defer last = null;
        return last;
    }
    pub fn start() u8 {
        last = .{ .n = 42 };
        const r = take() orelse return 1;
        if (take() != null) return 2;
        last = .{ .n = 9 };
        return r.n;
    }
}.start, 42 };

pub const case_3701 = .{ struct {
    const V = union(enum) { n: u8, other: u16 };
    const U = union(enum) {
        n: u8,
        other: u16,
        inline fn init(x: u8) U {
            return .{ .n = x };
        }
    };
    pub fn start() u8 {
        const x: U = .init(42);
        return x.n;
    }
}.start, 42 };

pub const case_3702 = .{ struct {
    const Row = struct { T: type, n: u8 };
    const Config = struct { T: type, a: []const Row, b: []const Row };
    fn read(comptime c: Config) u8 {
        const rows = c.a ++ c.b;
        return rows[0].n * 10 + rows[1].n;
    }
    pub fn start() u8 {
        return read(.{ .T = u8, .a = &.{.{ .T = u8, .n = 4 }}, .b = &.{.{ .T = u16, .n = 2 }} });
    }
}.start, 42 };

pub const case_3703 = .{ struct {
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
        const value = run(0) catch 6;
        return log * 10 + value;
    }
}.start, 96 };

pub const case_3704 = .{ struct {
    const pad = 42;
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

pub const case_3705 = .{ struct {
    const Clock = enum {
        tick,
        const alias: Clock = .tick;
        fn now(_: Clock, x: u32) u32 {
            return x + 3;
        }
        const Stamp = struct {
            n: u32,
            fn now(x: u32) Clock.Stamp {
                return .{ .n = x + 17 };
            }
        };
    };
    pub fn start() u32 {
        const stamp = Clock.Stamp.now(11);
        return stamp.n + Clock.alias.now(11);
    }
}.start, 42 };

pub const case_3706 = .{ struct {
    const R = struct { value: u32 };
    fn Table(comptime V: type) type {
        return struct {
            fn size() u8 {
                return @sizeOf(V) * 5 + @alignOf(V) / 2;
            }
        };
    }
    pub fn start() u8 {
        return Table(?R).size();
    }
}.start, 42 };

pub const case_3707 = .{ struct {
    const Pair = struct { a: u8, b: u8 };
    inline fn make() Pair {
        comptime {
            var result: Pair = undefined;
            result.a = 3;
            result.b = 7;
            return result;
        }
    }
    pub fn start() u8 {
        const x = make();
        return x.a * 10 + x.b;
    }
}.start, 37 };

pub const case_3708 = .{ struct {
    inline fn pick(x: u8, log: *u32) ?u8 {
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

pub const case_3709 = .{ struct {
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
        a[2] = 7;
    }
}.start, 7 };

pub const case_3710 = .{ struct {
    const R = struct { data: []u8, extra: ?[]const u8 };
    fn invoke(f: *const fn (*const anyopaque) u8, p: *const anyopaque) u8 {
        return f(p);
    }
    fn read(args: anytype) u8 {
        return invoke(struct {
            fn entry(raw: *const anyopaque) u8 {
                const tuple = @as(*const @TypeOf(args), @ptrCast(@alignCast(raw))).*;
                const r = tuple[0];
                r.data[1] += 2;
                return (r.extra orelse return 1)[0];
            }
        }.entry, &args);
    }
    pub fn start() u8 {
        var a = [_]u8{ 5, 3 };
        const r = R{ .data = &a, .extra = "%" };
        const n = read(.{r});
        return n + a[1];
    }
}.start, 42 };

pub const case_3711 = .{ struct {
    fn stop(_: anyerror) noreturn {
        unreachable;
    }
    fn get(n: u8) error{Bad}!u8 {
        if (n == 0) return error.Bad;
        return n;
    }
    fn read(n: u8) u8 {
        const v = get(n) catch |err| stop(err);
        return v;
    }
    pub fn start() u8 {
        return read(42);
    }
}.start, 42 };

pub const case_3712 = .{ struct {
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
    }
}.start, 0 };

pub const case_3713 = .{ struct {
    fn read(flag: bool) usize {
        var consumed: usize = 2;
        const len: ?usize = if (flag) b: {
            consumed += 3;
            if (consumed > 9) return 0;
            break :b @as(usize, 7);
        } else null;
        return consumed + (len orelse 1);
    }
    pub fn start() usize {
        return read(true) * 10 + read(false);
    }
}.start, 123 };

pub const case_3714 = .{ struct {
    const Item = struct { err: ?error{ Skip, First, Last } };
    fn check(item: *const Item) error{ Last, First }!void {
        var other: error{ Last, First }!void = {};
        if (item.err) |err| switch (err) {
            error.Skip => {},
            else => |e| other = e,
        };
        return other;
    }
    pub fn start() u8 {
        var item = Item{ .err = error.Skip };
        check(&item) catch return 1;
        item.err = error.Last;
        check(&item) catch |err| return if (err == error.Last) 42 else 2;
        return 3;
    }
}.start, 42 };

pub const case_3715 = .{ struct {
    pub fn start() u8 {
        const Pair = packed struct { lo: u7, hi: u8 };
        const Host = packed struct { pad: u9, pair: Pair };
        const host: Host = undefined;
        return @intFromBool(@TypeOf(&host.pair.hi) == *align(4:16:4) const u8);
    }
}.start, 1 };

pub const case_3716 = .{ struct {
    const Pair = struct { x: u8, y: u8 };
    const Out = struct { pair: Pair, after: u8 };
    var calls: u8 = 0;
    fn mark(n: u8) u8 {
        calls += n;
        return calls;
    }
    fn make(n: ?u8) Out {
        return .{ .pair = pair: {
            if (n) |v| break :pair .{ .x = v, .y = mark(3) };
            break :pair .{ .x = 9, .y = mark(5) };
        }, .after = mark(1) };
    }
    pub fn start() u8 {
        const a = make(7);
        if (a.pair.x != 7 or a.pair.y != 3 or a.after != 4) return 1;
        const b = make(null);
        if (b.pair.x != 9 or b.pair.y != 9 or b.after != 10) return 2;
        return calls;
    }
}.start, 10 };

pub const case_3717 = .{ struct {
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
        return probe(0, 0);
    }
}.start, 108 };

pub const case_3718 = .{ struct {
    const Unused = struct { x: u8 = false };
    const Node = struct { next: ?*Node = null, flag: bool = false };
    pub fn start() u8 {
        return @typeInfo(Node).@"struct".field_names.len;
    }
}.start, 2 };

pub const case_3719 = .{ struct {
    const Hooks = struct { check: ?*const fn ([]const bool) bool = null };
    fn second(bits: []const bool) bool {
        return bits[1];
    }
    fn read(h: Hooks) u8 {
        if (h.check) |f| return if (f(&.{ false, true })) 25 else 1;
        return 17;
    }
    pub fn start() u8 {
        return read(.{}) + read(.{ .check = second });
    }
}.start, 42 };

pub const case_3720 = .{ struct {
    const Item = struct { x: u8 };
    const Other = struct { x: u8 };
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

pub const case_3721 = .{ struct {
    const Stamp = struct { n: i96 };
    const R = struct { item: ?Stamp, other: Stamp };
    fn make(skip: bool, n: i128) R {
        return .{ .item = if (skip) null else .{ .n = @intCast(n) }, .other = .{ .n = @intCast(n - 1) } };
    }
    pub fn start() u8 {
        const r = make(false, -0x10000000000000001);
        if (r.item.?.n != -0x10000000000000001) return 1;
        if (r.other.n != -0x10000000000000002) return 2;
        return 42;
    }
}.start, 42 };

pub const case_3722 = .{ struct {
    inline fn flip(comptime N: usize, comptime T: type, xs: []T) [N]T {
        var out: [N]T = undefined;
        inline for (1..N + 1) |i| {
            out[i - 1] = xs[N - i];
        }
        return out;
    }
    fn pairs(comptime T: type, xs: []T) void {
        var i: usize = 0;
        while (i + 3 <= xs.len) : (i += 3) {
            const chunk = xs[i .. i + 3];
            const result: [3]T = flip(3, T, chunk);
            @memcpy(chunk, &result);
        }
    }
    pub fn start() usize {
        var xs = [_]u16{ 1, 4, 2, 7, 8, 5, 9 };
        pairs(u16, &xs);
        var digits: usize = 0;
        for (xs) |x| digits = digits * 10 + x;
        return digits;
    }
}.start, 2415879 };

pub const case_3723 = .{ struct {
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
    const n = 42;
}.run, 42 };

pub const case_3724 = .{ struct {
    const E = enum(u8) { ok = 5, _ };
    pub fn start() u8 {
        const x: E = @fromBackingInt(@intCast(5));
        return @tagName(x).len;
    }
}.start, 2 };

pub const case_3725 = .{ struct {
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
    }
    pub fn start() usize {
        const data = [_]u8{ 7, 38, 5 };
        var n: usize = 1;
        run(read, .{ &data, &n });
        return n;
    }
}.start, 42 };

pub const case_3726 = .{ struct {
    const Failure = error{ NoData, Bad };
    const Cursor = struct {
        const Result = union(enum) { frame: usize, end, failure: struct { address: usize, err: Failure } };
        fn next(x: usize) Result {
            if (x == 0) return .end;
            return .{ .failure = .{ .address = x, .err = error.NoData } };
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
}.start, 1 };

pub const case_3727 = .{ struct {
    const Table = struct { n: u64 };
    const Target = struct { table: *const Table };
    const Source = extern struct { table: ?*const anyopaque };
    inline fn unwrap(s: *const Source) Target {
        return .{ .table = @ptrCast(@alignCast(s.table.?)) };
    }
    pub fn start() u8 {
        const table = Table{ .n = 42 };
        const src = Source{ .table = &table };
        const t = unwrap(&src);
        return @intCast(t.table.n);
    }
}.start, 42 };

pub const case_3728 = .{ struct {
    const b = a;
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
}.start, 105 };

pub const case_3729 = .{ struct {
    fn Bits(comptime T: type) type {
        return if (T == usize) u6 else u5;
    }
    fn List(comptime T: type) type {
        return struct {
            n: T,
            const Index = Bits(T);
            fn index(n: usize) Index {
                return @intCast(n);
            }
            fn read(self: @This()) u8 {
                return index(self.n);
            }
        };
    }
    pub fn start() u8 {
        const v: List(usize) = .{ .n = 42 };
        return v.read();
    }
}.start, 42 };

pub const case_3730 = .{ struct {
    var calls: u8 = 0;
    fn read() error{Empty}!u8 {
        calls += 1;
        if (calls == 1) return error.Empty;
        return 40;
    }
    fn load(out: *u8) error{Empty}!void {
        const saved = read();
        out.* = saved catch |err| return err;
    }
    pub fn start() u8 {
        var n: u8 = 7;
        if (load(&n)) return 1 else |e| if (e != error.Empty or n != 7) return 2;
        load(&n) catch return 3;
        return n + calls;
    }
}.start, 42 };

pub const case_3731 = .{ struct {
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
        var c = Cell(bool).init(false);
        if (c.change(true) or !c.read()) return 3;
        return 42;
    }
}.start, 42 };

pub const case_3732 = .{ struct {
    fn combine(a: u8, b: u32, c: u16) u32 {
        return a + b * 10 + c;
    }
    fn invoke(args: struct { u32, u16 }) u32 {
        return @call(.auto, combine, .{@as(u8, 5)} ++ args);
    }
    pub fn start() u32 {
        return invoke(.{ 3, 7 });
    }
}.start, 42 };

pub const case_3733 = .{ struct {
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
        saved = @intFromPtr(out);
    }
}.start, 42 };

pub const case_3734 = .{ struct {
    pub fn start() u8 {
        const S = struct { n: u128 = (1 << 80) | 23 };
        const s: S = .{};
        return if (s.n == 0x100000000000000000017) 42 else 0;
    }
}.start, 42 };

pub const case_3735 = .{ struct {
    const VM = struct { rows: []const []const u32, total: u32 = 0 };
    fn item(vm: *VM, data: u32) anyerror!void {
        if (data < 10) {
            vm.total += data;
            return;
        }
        if (data < 20) return row(vm, data - 10);
        return error.SkipZigTest;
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
}.inner, 33 };

pub const case_3736 = .{ struct {
    const Child = struct { n: u32 };
    const Owner = struct { pad: u64, child: Child };
    const Handle = struct { owner: *Owner };
    const View = struct { ptr: *Child };
    fn view(h: Handle) View {
        return .{ .ptr = &h.owner.child };
    }
    fn edit(p: *Owner) void {
        const h = Handle{ .owner = p };
        const v = view(h);
        v.ptr.n = 42;
    }
    pub fn start() u32 {
        var owner = Owner{ .pad = 7, .child = .{ .n = 11 } };
        edit(&owner);
        return owner.child.n;
    }
}.start, 42 };

pub const case_3737 = .{ struct {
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
        var buf = [_]u8{0};
        buf[0] = bytes[1];
        const rest: []const u8 = &buf;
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

pub const case_3738 = .{ struct {
    pub fn start() u8 {
        const U = union(enum) { a: u8, b: f64, c: []const u8 };
        const T = @Tuple(&.{ ?bool, struct { n: i32, str: []const u8 }, @Tuple(&.{ u8, []const u8 }), U });
        return @sizeOf(T);
    }
}.start, 80 };

pub const case_3739 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            val: T,
            const View = struct { n: T };
            fn read(self: @This(), ctx: anytype) u8 {
                const pair: struct {
                    sub_ctx: @TypeOf(ctx),
                    view: View,
                    fn sum(p: @This()) u8 {
                        return p.sub_ctx.x + p.view.n;
                    }
                } = .{ .sub_ctx = ctx, .view = View{ .n = self.val } };
                return pair.sum();
            }
        };
    }
    const C = struct { x: u8 };
    pub fn start() u8 {
        const a: Box(u8) = .{ .val = 5 };
        return a.read(C{ .x = 36 }) + a.read(struct { pad: u64, x: u8 }{ .pad = 1, .x = 17 });
    }
}.start, 63 };

pub const case_3740 = .{ struct {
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
}.optionalNull, 93 };

pub const case_3741 = .{ struct {
    fn mark(p: *u32, n: u32) void {
        p.* = p.* * 10 + n;
    }
    pub fn start() u32 {
        var log: u32 = 0;
        for (0..2) |i| {
            defer mark(&log, 3);
            defer {
                defer mark(&log, 2);
                mark(&log, 1);
            }
            if (i == 0) continue;
            mark(&log, 4);
        }
        return log;
    }
}.start, 1234123 };

pub const case_3742 = .{ struct {
    const Pair = struct { x: f64, y: f64 };
    pub fn start() u8 {
        var pair = Pair{ .x = 3, .y = 2.25 };
        pair.y *= 2;
        return if (pair.x == 3 and pair.y == 4.5) 42 else 1;
    }
}.start, 42 };

pub const case_3743 = .{ struct {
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
        work(.{ .recover = 2 }) catch return 1;
        if (events != 1235679) return 2;
        return 42;
    }
}.start, 42 };

pub const case_3744 = .{ struct {
    fn Box(comptime T: type) type {
        return struct {
            pad: usize,
            result: T,
            fn wait(b: *@This()) T {
                return b.result;
            }
        };
    }
    fn work() !void {
        return error.Z;
    }
    fn clear(bytes: []u8) void {
        if (bytes.len == 2) @memset(bytes, 0);
    }
    pub fn start() u8 {
        const T = @typeInfo(@TypeOf(work)).@"fn".return_type.?;
        var b = Box(T){ .pad = 42, .result = error.Z };
        clear(@ptrCast(&b.result));
        b.wait() catch return 2;
        return @intCast(b.pad);
    }
}.start, 42 };

pub const case_3745 = .{ struct {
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
        partial(b);
        if (n == 0) {
            full(b);
        } else {
            empty(b);
        }
        return x;
    }
    pub fn start() u16 {
        return run(0);
    }
}.start, 2313 };

pub const case_3746 = .{ struct {
    const FileEntry = struct { path: []const u8, md5: [16]u8 = @splat(0) };
    fn take(entry: FileEntry) u8 {
        return entry.path[0] + entry.md5[0] + entry.md5[7] + entry.md5[15];
    }
    pub fn start() u8 {
        return take(.{ .path = "A" }) + take(.{ .path = "B", .md5 = @splat(7) });
    }
}.start, 152 };

pub const case_3747 = .{ struct {
    fn get(ok: bool) anyerror!struct { x: i96 } {
        if (!ok) return error.Bad;
        return .{ .x = 18446744073709551657 };
    }
    fn read(ok: bool) u8 {
        const a = get(ok) catch return 1;
        return @intCast(a.x - 18446744073709551616);
    }
    pub fn start() u8 {
        return read(true) + read(false);
    }
}.start, 42 };

pub const case_3748 = .{ struct {
    fn copy(src: []const [3]u16, dst: [][3]u16) void {
        dst[1][0] = src[2][1];
    }
    pub fn start() u8 {
        const src = [3][3]u16{ .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 7, 42, 9 } };
        var dst = [2][3]u16{ .{ 10, 11, 12 }, .{ 13, 14, 15 } };
        copy(&src, &dst);
        return @intCast(dst[1][0]);
    }
}.start, 42 };

pub const case_3749 = .{ struct {
    const Cell = packed struct(u16) {
        x: u8,
        y: u8,
        fn read(self: @This()) u8 {
            return self.y;
        }
    };
    const Tag = enum { cells, empty };
    const View = union(Tag) { cells: []Cell, empty: []Cell };
    fn read(v: View, i: usize) u8 {
        switch (v) {
            .cells => |items| return items[i].read(),
            .empty => return 0,
        }
    }
    pub fn start() u8 {
        var cells = [_]Cell{ .{ .x = 1, .y = 2 }, .{ .x = 3, .y = 42 } };
        const v: View = if (cells[0].x == 1) .{ .cells = &cells } else .{ .empty = &cells };
        return read(v, 1);
    }
}.start, 42 };

pub const case_3750 = .{ struct {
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
            fn next(self: *Self) *T {
                self.items.len += 1;
                return &self.items[self.items.len - 1];
            }
            fn push(self: *Self, x: T) void {
                self.next().* = x;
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

pub const case_3751 = .{ struct {
    fn widen(n: u16) u16 {
        return n + 2;
    }
    fn width(v: anytype) u8 {
        const info = @typeInfo(@TypeOf(v)).int;
        const x = @as(@Int(info.signedness, @max(8, widen(info.bits))), v);
        return @bitSizeOf(@TypeOf(x));
    }
    pub fn probe() u8 {
        return width(@as(u3, 4)) + width(@as(i31, -1));
    }
}.probe, 41 };

pub const case_3752 = .{ struct {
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
                return @as(u8, @intCast(n)) * 3;
            }
        };
    };
}.start, 17 };

pub const case_3753 = .{ struct {
    const Item = union(enum) { a: *u32, b: []const u32 };
    const Table = struct { slots: []?Item };
    fn alignment(memory: anytype) usize {
        return @alignOf(@typeInfo(@TypeOf(memory)).pointer.child);
    }
    fn view(comptime T: type, bytes: [*]align(8) u8, n: usize) error{Bad}![]align(@alignOf(T)) T {
        if (n == 0) return error.Bad;
        const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        return ptr[0..n];
    }
    pub fn start() u8 {
        var data: [96]u8 align(8) = undefined;
        data[24] = 1;
        data[88] = 1;
        const slots = view(?Item, &data, 3) catch return 1;
        const t: Table = .{ .slots = slots };
        if (alignment(t.slots) != 8) return 3;
        @memset(t.slots, null);
        if (t.slots[0] != null or t.slots[2] != null) return 2;
        return @intCast(t.slots.len + 39);
    }
}.start, 42 };

pub const case_3754 = .{ struct {
    var sizes = [_]u16{ 2, 1 };
    fn displacement(n: usize) usize {
        return n * 8;
    }
    const Header = struct { n: usize };
    fn skip(n: usize) usize {
        return displacement(n);
    }
    fn at(base: usize, n: usize) *Header {
        const addr = base +% 24 -% skip(n);
        return @ptrFromInt(addr & ~@as(usize, 7));
    }
    fn read(bytes: []usize, index: usize) usize {
        return at(@intFromPtr(bytes.ptr), sizes[index]).n;
    }
    pub fn start() usize {
        var buf = [_]usize{ 11, 30, 12 };
        return read(&buf, 0) + read(&buf, 1);
    }
}.start, 42 };

pub const case_3755 = .{ struct {
    fn inspect(args: anytype) usize {
        if (args[0][1] != .b) return 0;
        return args[0].len;
    }
    pub fn start() usize {
        const Tag = enum { a, b };
        const R = struct { items: []const Tag };
        const r: R = .{ .items = &.{ .a, .b } };
        return inspect(.{r.items});
    }
}.start, 2 };

pub const case_3756 = .{ struct {
    const Pool = struct {
        const Header = struct { value: u32 };
        inline fn spawn(args: anytype, bytes: []u8) u8 {
            const Args = @TypeOf(args);
            const Instance = struct {
                args: Args,
                header: Header,
                fn entry(raw: usize) callconv(.c) u8 {
                    const self = @as(*@This(), @ptrFromInt(raw));
                    return read(&self.header.value);
                }
            };
            const p: *Instance = @ptrCast(@alignCast(&bytes[0]));
            return Instance.entry(@intFromPtr(p));
        }
    };
    fn read(p: *u32) u8 {
        return @intCast(p.*);
    }
    fn run(a: u64, b: u16) u8 {
        var bytes: [16]u8 align(8) = @splat(0);
        bytes[0] = 13;
        bytes[8] = 29;
        return Pool.spawn(.{a}, &bytes) + Pool.spawn(.{b}, &bytes);
    }
    pub fn start() u8 {
        return run(5, 7);
    }
}.start, 42 };

pub const case_3757 = .{ struct {
    const T = usize;
    pub fn start() u8 {
        comptime {
            const original = @typeInfo([]const u32);
            var copy = original;
            copy.pointer.size = .many;
            if (copy.pointer.size != .many) @compileError("lost write");
            if (original.pointer.size != .slice) @compileError("aliased copy");
        }
        if (@typeInfo(?void).optional.child != void) return 1;
        if (@typeInfo(*anyopaque).pointer.sentinel_ptr != null) return 2;
        const p = @typeInfo([*]volatile T).pointer;
        if (!p.attrs.@"volatile" or p.attrs.@"const") return 3;
        if (p.child != @typeInfo(?T).optional.child) return 4;
        if (p.child != @typeInfo([2]T).array.child) return 5;
        return if (p.child == usize) 42 else 17;
    }
}.start, 42 };

pub const case_3758 = .{ struct {
    const Table = struct { n: u8 };
    const Handle = struct { ptr: *anyopaque, table: *const Table };
    const Options = struct { handle: ?Handle = null };
    fn read(opts: Options) u8 {
        const h = opts.handle orelse return 5;
        const p: *u8 = @ptrCast(h.ptr);
        return p.* + h.table.n;
    }
    fn replace(opts: *Options, h: Handle) void {
        opts.handle = h;
    }
    pub fn start() u8 {
        var opts = Options{};
        var n: u8 = 30;
        replace(&opts, .{ .ptr = &n, .table = &.{ .n = 7 } });
        return read(opts);
    }
}.start, 37 };

pub const case_3759 = .{ struct {
    const Child = packed struct(u9) { a: u3, b: u6 };
    const P = packed struct { lo: u5, child: Child, hi: u2 };
    pub fn probe() u16 {
        var p: P = @bitCast(@as(u16, 65535));
        p.child = @fromBackingInt(17);
        return @bitCast(p);
    }
}.probe, 49727 };

pub const case_3760 = .{ struct {
    const State = packed struct(u3) { flag: bool, base: u2 };
    const Other = packed struct(u3) { flag: bool, base: u2 };
    fn Factory(comptime f: fn (*State) bool) type {
        return struct {
            pub fn run() u8 {
                _ = f;
                return 41;
            }
        };
    }
    pub fn start() u8 {
        return Factory(check).run();
    }
    fn check(_: *State) bool {
        return true;
    }
}.start, 41 };

pub const case_3761 = .{ struct {
    const Kind = enum(u8) { low = 3, high = 45 };
    const Choice = union(enum) { kind: Kind, other: void };
    fn read(comptime choice: Choice) u8 {
        return @backingInt(choice.kind);
    }
    pub fn start() u8 {
        return read(.{ .kind = .high }) - read(.{ .kind = .low });
    }
}.start, 42 };

pub const case_3762 = .{ struct {
    pub fn main() u8 {
        const S = struct {
            const Pair = [2]u8;
            fn replace(dst: *Pair, saved: Pair, src: *Pair) void {
                src.* = undefined;
                dst.* = saved;
            }
        };
        var src: S.Pair = .{ 7, 35 };
        var dst: S.Pair = .{ 8, 9 };
        const ptr = &src;
        const saved = ptr.*;
        src[0] = 12;
        S.replace(&dst, saved, ptr);
        return dst[0] + dst[1];
    }
}.main, 42 };

pub const case_3763 = .{ struct {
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
        dst.bytes = buf;
    }
}.start, 40 };

pub const case_3764 = .{ struct {
    fn check(p: [*]align(2) u32, i: usize, comptime P: type) usize {
        if (@TypeOf(&p[3]) != *align(2) u32) return 1;
        if (@TypeOf(&p[i]) != P) return 2;
        return @intFromPtr(&p[i]) - @intFromPtr(p);
    }
    pub fn start() usize {
        var buf: [4]u32 align(2) = undefined;
        return check(&buf, 3, *align(2) u32);
    }
}.start, 12 };

pub const case_3765 = .{ struct {
    fn Table(comptime V: type) type {
        return struct {
            value: V,
            const View = Box(V);
            fn Box(comptime T: type) type {
                return struct { item: T };
            }
            fn view(self: @This()) View {
                return .{ .item = self.value };
            }
        };
    }
    pub fn start() u32 {
        const a: Table(u32) = .{ .value = 317 };
        const b = a.view();
        return b.item;
    }
}.start, 317 };

pub const case_3766 = .{ struct {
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
        return read(void, R, R) * 10 + read(void, R, S);
    }
}.start, 12 };

pub const case_3767 = .{ struct {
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
        saved.* = 1;
        return .{ .value = n.bytes[0] + options.bias, .pad = 0 };
    }
}.start, 42 };

pub const case_3768 = .{ struct {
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

pub const case_3769 = .{ struct {
    const Item = struct { x: u8 };
    const Box = struct { state: struct { current: []Item = &.{}, prev: []const Item = &.{} } = .{} };
    fn save(ptr: *Box) u8 {
        ptr.state.prev = ptr.state.current;
        return ptr.state.prev[0].x;
    }
    pub fn start() u8 {
        var data = [_]Item{.{ .x = 42 }};
        var box: Box = .{ .state = .{ .current = &data } };
        return save(&box);
    }
}.start, 42 };

pub const case_3770 = .{ struct {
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
        return t.call(.empty);
    }
}.start, 7 };

pub const case_3771 = .{ struct {
    const V = struct { n: u8 };
    const U = union(enum) { a: *V, b: *V, c: void };
    fn read(v: U) u8 {
        return switch (v) {
            .a, .b => |p| p.n,
            .c => 0,
        };
    }
    pub fn start() u8 {
        var x = V{ .n = 21 };
        return read(.{ .a = &x }) + read(.{ .b = &x });
    }
}.start, 42 };

pub const case_3772 = .{ struct {
    fn Wrapper(comptime T: type) type {
        return struct { value: T };
    }
    fn Factory(comptime T: type) type {
        const Context = Wrapper(T);
        return struct {
            const Entry = struct {
                value: T,
                fn init(ctx: Context) Entry {
                    return .{ .value = ctx.value };
                }
            };
            fn get(v: T) T {
                const e = Entry.init(Wrapper(T){ .value = v });
                return e.value;
            }
        };
    }
    pub fn start() u32 {
        return Factory(u32).get(300) + Factory(u8).get(7);
    }
}.start, 307 };

pub const case_3773 = .{ struct {
    fn fail(x: u8) error{ Bad, Other }!void {
        if (x == 0) return error.Bad;
        return error.Other;
    }
    fn consume(p: *const anyopaque) u8 {
        return @as([*]const u8, @ptrCast(p))[2];
    }
    fn log(args: anytype) u8 {
        return consume(&args);
    }
    fn run(x: u8) u8 {
        fail(3) catch |err| return log(.{ err, x });
        return 2;
    }
    pub fn start() u8 {
        return run(42);
    }
}.start, 42 };

pub const case_3774 = .{ struct {
    fn take(n: u8) !u8 {
        if (n == 0) return error.Empty;
        return n;
    }
    fn read(version: u8, n: u8) !u8 {
        const a: u8, const b: u8 = if (version >= 5) .{ try take(n), try take(n - 1) } else .{ version, 0 };
        return a * 3 + b;
    }
    pub fn start() u8 {
        const x = read(4, 0) catch return 1;
        const y = read(5, 8) catch return 2;
        _ = read(5, 1) catch return x + y;
        return 3;
    }
}.start, 43 };

pub const case_3775 = .{ struct {
    pub fn start() u8 {
        const x: []const u8 = "abc";
        return x.ptr[x.len - 1];
    }
}.start, 99 };

pub const case_3776 = .{ struct {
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
    }
}.start, 42 };

pub const case_3777 = .{ struct {
    inline fn choose(n: u8, ptr: *u8) u8 {
        if (n != 0) return n + 2;
        ptr.* = 0;
        @panic("bad");
    }
    fn run(n: u8) u8 {
        var x: u8 = 3;
        const result = choose(n, &x);
        return result + x;
    }
    pub fn start() u8 {
        return run(37);
    }
}.start, 42 };

pub const case_3778 = .{ struct {
    const Other = struct { n: u8 };
    const Row = struct {
        n: u8,
        pub const first = Row{ .n = 42 };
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
}.start, 42 };

pub const case_3779 = .{ struct {
    fn f(x: i63) i64 {
        return x *| -1;
    }
    pub fn start() i64 {
        return f(-4611686018427387904);
    }
}.start, 4611686018427387903 };

pub const case_3780 = .{ struct {
    fn List(T: type) type {
        return struct {
            items: []T,
            fn init() @This() {
                return .{ .items = &[_]T{} };
            }
        };
    }
    pub fn start() usize {
        const Tag = enum { only };
        const list = List(Tag).init();
        return list.items.len + @sizeOf(@TypeOf(list.items[0]));
    }
}.start, 0 };

pub const case_3781 = .{ struct {
    const Source = struct { x: u8 };
    const Copy = struct { x: u8 };
    fn Make() type {
        return @Union(.auto, enum { ok, other }, &.{ "ok", "other" }, &.{ u8, void }, &@splat(.{}));
    }
    fn Twin() type {
        return @Union(.auto, enum { ok, other }, &.{ "ok", "other" }, &.{ u8, void }, &@splat(.{}));
    }
    fn Parser(comptime T: type, comptime S: type) type {
        const E = if (S == u8) error{Other} else error{Bad};
        return *const fn (S) E!T;
    }
    inline fn check(comptime T: type, comptime U: type) usize {
        comptime {
            var rows: [1]struct { []const u8, Parser(T, *Source) } = undefined;
            const f = struct {
                fn parse(x: *Input) error{Bad}!U {
                    return .{ .ok = x.x };
                }
            }.parse;
            rows[0] = .{ "test", f };
            return rows[0][0].len;
        }
    }
    const Input = Source;
    pub fn start() u8 {
        return if (check(Make(), Make()) == 4) 42 else 0;
    }
}.start, 42 };

pub const case_3782 = .{ struct {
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
        return @intCast(choose(.pos, 7) catch 3);
    }
}.start, 14 };

pub const case_3783 = .{ struct {
    const E = enum { a, b };
    const Row = struct { []const u8, E };
    fn quota(n: usize) usize {
        return 100 * n;
    }
    inline fn count(comptime rows: anytype) usize {
        comptime {
            @setEvalBranchQuota(quota(rows.len));
            return rows.len;
        }
    }
    pub fn start() u8 {
        const rows = [_]Row{ .{ "hi", .b }, .{ "x", .a } };
        return @intCast(count(rows));
    }
}.start, 2 };

pub const case_3784 = .{ struct {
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
        return 0;
    }
}.start, 0 };

pub const case_3785 = .{ struct {
    pub fn start() u8 {
        comptime {
            var a = [_]i16{ 11, 23, 47 };
            const p = @as(*[1]u16, @ptrCast(&a[1]));
            p[0] = 65534;
            if (a[0] != 11 or a[1] != -2 or a[2] != 47) unreachable;
        }
        return 42;
    }
}.start, 42 };

pub const case_3786 = .{ struct {
    const Entry = struct { handle: u32, flag: bool };
    const Pair = struct {
        var entries: [2]Entry = undefined;
        fn reset(n: u32) void {
            entries = .{ .{ .handle = n, .flag = false }, .{ .handle = n + 1, .flag = true } };
        }
        fn read() u32 {
            if (entries[0].flag or !entries[1].flag) return 1;
            return entries[1].handle;
        }
    };
    pub fn start() u32 {
        Pair.reset(41);
        return Pair.read();
    }
}.start, 42 };

pub const case_3787 = .{ struct {
    const Job = struct { reason: ?anyerror };
    fn work(job: *Job) !void {
        if (job.reason) |err| return err;
    }
    fn fixed() error{Other}!void {
        return error.Other;
    }
    fn Slot(comptime T: type) type {
        return struct {
            result: T,
            fn get(self: *@This()) T {
                return self.result;
            }
        };
    }
    pub fn start() u8 {
        var job = Job{ .reason = null };
        var s = Slot(@typeInfo(@TypeOf(work)).@"fn".return_type.?){ .result = {} };
        s.result = fixed();
        if (s.get()) return 3 else |err| if (err != error.Other) return 4;
        s.result = work(&job);
        s.get() catch return 1;
        job.reason = error.Closed;
        s.result = work(&job);
        s.get() catch |err| return if (err == error.Closed) 42 else 5;
        return 2;
    }
}.start, 42 };

pub const case_3788 = .{ struct {
    fn generate(invert: bool) [3][7]u32 {
        var table: [3][7]u32 = undefined;
        for (0..7) |i| {
            table[0][i] = @intCast(if (invert) 6 - i else i);
            table[1][i] = table[0][i] + 10;
            table[2][i] = table[0][i] + 20;
        }
        return table;
    }
    const data = generate(true);
    pub fn start() u8 {
        return @intCast(data[2][5] + 2 * data[1][3]);
    }
}.start, 47 };

pub const case_3789 = .{ struct {
    fn parity(n: anytype) enum(u1) { even, odd } {
        return @fromBackingInt(@intCast(n & 1));
    }
    fn step(i: i64, h: i64) i64 {
        return switch (parity(i)) {
            .even => i + h,
            .odd => i - h,
        };
    }
    pub fn start() u8 {
        const x: u32 = @intCast(step(4, 41));
        if (parity(x) == parity(@as(i64, 4))) return 1;
        if (parity(x) != .odd) return 2;
        return @intCast(step(45, 3));
    }
}.start, 42 };

pub const case_3790 = .{ struct {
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
        return 13;
    }
}.start, 13 };

pub const case_3791 = .{ struct {
    fn check(comptime T: type, x: T, y: T) u8 {
        if (x != error.X) return 2;
        const ptr = y catch return 3;
        if (ptr != null) return 4;
        return 42;
    }
    pub fn start() u8 {
        const E = error{X};
        var a: E!*u8 = error.X;
        var b: ?*u8 = null;
        var t = true;
        _ = .{ &a, &b, &t };
        if (@TypeOf(a, b) != E!?*u8 or @TypeOf(b, a) != E!?*u8) return 1;
        const x = if (t) a else b;
        const y = if (t) b else a;
        return check(@TypeOf(x, y), x, y);
    }
}.start, 42 };

pub const case_3792 = .{ struct {
    const E = u8;
    fn n(comptime T: type) usize {
        return @sizeOf(T) + 1;
    }
    pub fn start() u32 {
        var r: [2]u16 = .{ 1, 2 };
        _ = &r;
        const v = .{ .b = r, .a = @as(u8, 1) };
        return comptime n(@TypeOf(v));
    }
}.start, 5 };

pub const case_3793 = .{ struct {
    pub fn probe() u64 {
        const P = packed struct { lo: u3 = 5, x: f128 = -3, hi: bool = true };
        const Words = packed struct { lo: u3, lower: u64, upper: u64, hi: bool };
        var p = P{};
        const before: Words = @bitCast(p);
        const bits: u128 = 0x7fff123456789abcdef0123456789abc;
        const payload: f128 = @bitCast(bits);
        p.x = payload;
        const after: Words = @bitCast(p);
        if (before.upper != 0xc000800000000000 or before.lower != 0) return 0;
        if (!after.hi or after.lo != 5 or after.upper != 0x7fff123456789abc) return 1;
        const back: P = @bitCast(after);
        if (@as(u128, @bitCast(back.x)) != bits) return 2;
        return after.lower;
    }
}.probe, 16064359886828903100 };

pub const case_3794 = .{ struct {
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
        const a: A = A.view(12).restore();
        const b = B.view(20).restore();
        return a.read() + b.read();
    }
}.start, 38 };

pub const case_3795 = .{ struct {
    fn scan(x: u8) u32 {
        var n: u32 = 0;
        inline for ([_]u8{ 1, 2 }) |v| {
            defer n += 5;
            switch (x) {
                v => {
                    n += 1;
                    break;
                },
                else => {
                    n += 3;
                    break;
                },
            }
        }
        return n;
    }
    pub fn answer() u32 {
        return scan(1) * 10 + scan(0);
    }
}.answer, 68 };

pub const case_3796 = .{ struct {
    fn pass(comptime T: type) u8 {
        _ = T;
        return 7;
    }
    fn width(comptime T: type) u8 {
        return @sizeOf(T);
    }
    pub fn start() u8 {
        const R = struct {
            x: u16,
            comptime {
                if (false) @compileError("check");
            }
        };
        const Alias = R;
        const Other = struct { x: u16 };
        return pass(R) + pass(Alias) + pass(Other) + width(R) * 10 + width(Other);
    }
}.start, 43 };

pub const case_3797 = .{ struct {
    const View = struct {
        items: []u8,
        fn set(v: *View, x: []u8) void {
            v.items = x;
        }
    };
    fn read(input: []u8) []u8 {
        var buf = [_]u8{ 5, 31, 9 };
        var v = View{ .items = input };
        const alias = &v;
        const saved = v.items;
        v.set(&buf);
        alias.items[1] += 1;
        if (alias.items.len != 3 or buf[1] != 32) input[1] = 0;
        return saved;
    }
    pub fn start() u8 {
        var a = [_]u8{ 7, 42 };
        return read(&a)[1];
    }
}.start, 42 };

pub const case_3798 = .{ struct {
    fn inc(x: u8) u8 {
        return x + 3;
    }
    fn dec(x: u8) u8 {
        return x - 2;
    }
    fn pick(i: usize) u8 {
        const table = [_]*const fn (u8) u8{ inc, dec };
        return table[i](9);
    }
    pub fn start() u8 {
        return pick(0) + pick(1);
    }
}.start, 19 };

pub const case_3799 = .{ struct {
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
        var bytes = @as(u8, 26);
        var p: Parent = .{ .child = .{ .bytes = &bytes }, .x = 16 };
        return snapshot(&p);
    }
    fn snapshot(p: anytype) u8 {
        return consume(p.*);
    }
    fn consume(copy: anytype) u8 {
        return copy.x + copy.child.bytes.*;
    }
}.start, 42 };

pub const case_3800 = .{ struct {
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
        const r = R{ .ops = &.{ .cb = lend } };
        return r.ops.cb(&out);
    }
}.start, 7 };

pub const case_3801 = .{ struct {
    const W = struct {
        x: u8,
        y: u8,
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

pub const case_3802 = .{ struct {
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
}.identity, 12 };

pub const case_3803 = .{ struct {
    const Input = struct { n: u8 };
    const Output = union(enum) { x: u8, y };
    fn Handler(comptime T: type, comptime S: type) type {
        const E = error{Bad};
        return *const fn (S) E!T;
    }
    fn read(x: u16) error{Bad}!u8 {
        return @intCast(x);
    }
    pub fn start() u8 {
        const A = Handler(Output, *Input);
        const B = Handler(u8, u16);
        const f: B = read;
        return f(34 + @sizeOf(A)) catch 1;
    }
}.start, 42 };

pub const case_3804 = .{ struct {
    var saved: usize = 0;
    const Handle = struct {
        ctx: *anyopaque,
        get: *const fn (*anyopaque) u8,
        inline fn select(h: Handle, items: anytype, n: usize) error{Bad}!@TypeOf(items) {
            if (h.get(h.ctx) != n) return error.Bad;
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
        return n.*;
    }
}.start, 42 };

pub const case_3805 = .{ struct {
    pub fn main() u8 {
        const a = "abcdefghijklmnop";
        const v: @Vector(16, i8) = a[0..16].*;
        return @intCast(v[15]);
    }
}.main, 112 };

pub const case_3806 = .{ struct {
    fn pick(n: u8) u8 {
        var x: u8 = 0;
        x = switch (x) {
            0 => switch (n) {
                2 => n,
                1...1 => 11,
                0 => return 7,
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

pub const case_3807 = .{ struct {
    fn List(comptime T: type) type {
        return struct {
            items: []T,
            fn pop(self: *@This()) ?T {
                if (self.items.len == 0) return null;
                const value = self.items[self.items.len - 1];
                self.items.len -= 1;
                return value;
            }
        };
    }
    pub fn start() u8 {
        var x: u8 = 42;
        var slots = [_]*u8{&x};
        var list = List(*u8){ .items = &slots };
        const p = list.pop() orelse return 1;
        if (list.pop() != null) return 2;
        return p.*;
    }
}.start, 42 };

pub const case_3808 = .{ struct {
    pub fn start() u32 {
        _ = @cmpxchgStrong(u32, &x, 1234, 42, .acquire, .monotonic);
        return x;
    }
    var x = @as(u32, 1235);
}.start, 1235 };

pub const case_3809 = .{ struct {
    fn bump(p: *u8) void {
        p.* += 1;
    }
    fn update(bytes: []u8) void {
        done: {
            if (@inComptime()) break :done;
            for (0..bytes.len) |i| {
                bump(&bytes[i]);
            }
            if (!@inComptime()) break :done;
            bump(&bytes[0]);
        }
    }
    pub fn start() u8 {
        var data = [_]u8{ 10, 30 };
        update(&data);
        return data[0] + data[1];
    }
}.start, 42 };

pub const case_3810 = .{ struct {
    pub fn start() u32 {
        _ = @cmpxchgStrong(u32, &x, 1234, 42, .acquire, .monotonic);
        return x;
    }
    var x = @as(u32, 1234);
}.start, 42 };

pub const case_3811 = .{ struct {
    pub fn start() u8 {
        return bits();
    }
    fn bits() u8 {
        const A = struct {
            pub const Chunk = @Vector(size, u8);
            const size = 16;
        };
        const B = struct {
            pub const Chunk = Word;
            const Word = u16;
        };
        return @bitSizeOf(A.Chunk) + @bitSizeOf(B.Chunk);
    }
}.start, 144 };

pub const case_3812 = .{ struct {
    fn probe(x: u32) u8 {
        const mask = [5]i32{ -1, 0, 1, 2, 3 };
        var a = [5]u32{ 3, x, 7, 9, 0 };
        _ = &a;
        const b = @shuffle(u32, a, @as(@Vector(5, u24), @splat(0)), mask);
        if (b[0] != 0 or b[1] != 3 or b[2] != 5 or b[3] != 7 or b[4] != 9) return 1;
        const c = @shuffle(u32, @Vector(2, u32){ 42, undefined }, b, [4]i32{ ~@as(i32, 4), undefined, 0, -2 });
        if (c[0] != 9 or c[2] != 42 or c[3] != 3) return 2;
        const reverse = comptime blk: {
            var m: [2]i32 = undefined;
            for (&m, 0..) |*elem, i| elem.* = @as(i32, @intCast(i)) - 2;
            break :blk m;
        };
        const d = @shuffle(bool, undefined, [2]bool{ false, true }, reverse);
        if (!d[0] or d[1]) return 3;
        const z = @Vector(2, u0){ 0, 0 };
        const e = @shuffle(u0, z, undefined, @Vector(2, i32){ undefined, 1 });
        if (e[0] != 0 or e[1] != 0) return 4;
        return 0;
    }
    pub fn main() u8 {
        return probe(5);
    }
}.main, 0 };

pub const case_3813 = .{ struct {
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
        const opt = view(&xs, 2) catch return 11;
        if (opt) |part| {
            if (part.len == 0) return 17;
            return xs[1] + part.len + part[1];
        }
        return 13;
    }
}.main, 17 };

pub const case_3814 = .{ struct {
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
        return width(i8, i8) catch 42;
    }
}.start, 1 };

pub const case_3815 = .{ struct {
    fn read(n: u32) !u32 {
        return if (n == 2) error.Bad else n;
    }
    fn run(n: u32) u32 {
        var sum: u32 = 1;
        var row: [2]u32 = .{ 0, 5 };
        row[0] = 1;
        const v = read(n) catch |err| switch (err) {
            error.Bad => arm: {
                var x: u32 = 3;
                if (n == 7) sum += 9;
                x += n;
                break :arm x;
            },
        };
        sum += v;
        return sum + row[1];
    }
    pub fn answer() u32 {
        return comptime run(2);
    }
}.answer, 11 };

pub const case_3816 = .{ struct {
    const Value = struct {
        ty: []const u8,
        payload: Payload,
        const Payload = union(enum) { tag: []const u8, integer: i130 };
    };
    pub fn start() u8 {
        const v: Value = .{ .ty = "pkg.Item", .payload = .{ .tag = "green" } };
        return v.payload.tag[0];
    }
}.start, 103 };

pub const case_3817 = .{ struct {
    pub fn start() i32 {
        const T = struct {
            const U = union(enum) { a: i32, b: f64 };
            const S = struct { u: U };
            var s: S = .{ .u = .{ .a = 3 } };
        };
        T.s.u.a += 1;
        return T.s.u.a;
    }
}.start, 4 };

pub const case_3818 = .{ struct {
    fn read(args: anytype) u8 {
        return args[0].code;
    }
    pub fn start() u8 {
        const U = union(enum) { code: u8, f: f32 };
        const u: U = .{ .code = 42 };
        return read(.{u});
    }
}.start, 42 };

pub const case_3819 = .{ struct {
    fn read(p: ?*const anyopaque) usize {
        return @intFromPtr(p);
    }
    pub fn start() u8 {
        const R = extern struct { n: u32 };
        var r = R{ .n = 42 };
        const p: *const anyopaque = @ptrCast(&r);
        if (read(p) != @intFromPtr(&r)) return 0;
        return @intFromBool(read(@as(*const anyopaque, @ptrCast(&r))) == @intFromPtr(&r));
    }
}.start, 1 };

pub const case_3820 = .{ struct {
    const E = enum(i32) {
        _,
        const neg: E = @bitCast(@as(u32, 0xffffffff));
        const pair = .{ .val = @as(E, .neg), .int = @as(@typeInfo(E).@"enum".tag_type, -1) };
    };
    pub fn start() u8 {
        return if (@backingInt(E.pair.val) == E.pair.int) 42 else 1;
    }
}.start, 42 };

pub const case_3821 = .{ struct {
    const Key = enum(u32) { a, b };
    fn Table(comptime T: type) type {
        return struct {
            size: u32 = 2,
            fn get(self: @This(), k: anytype) ?T {
                if (self.size == k) return .a;
                return null;
            }
        };
    }
    pub fn start() u8 {
        const t: Table(Key) = .{};
        if (t.get(@as(u32, 1)) != null) return 1;
        return if (t.get(@as(u32, 2)).? == .a) 42 else 2;
    }
}.start, 42 };

pub const case_3822 = .{ struct {
    fn Table(comptime T: type) type {
        return struct {
            fn get(value: anytype, present: bool) ?T {
                return if (present) value else null;
            }
        };
    }
    pub fn start() u8 {
        return Table(u0).get(@as(u0, 0), false) orelse return 99;
    }
}.start, 99 };

pub const case_3823 = .{ struct {
    const Cache = struct {
        const Entry = struct { line: u32, col: u32 };
        fn find(n: u32) !Entry {
            return .{ .line = 5, .col = n };
        }
    };
    pub fn start() u32 {
        const x: Cache.Entry = .{ .line = 9, .col = 33 };
        const y = Cache.find(x.col) catch return 0;
        return y.col + x.line;
    }
}.start, 42 };

pub const case_3824 = .{ struct {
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

pub const case_3825 = .{ struct {
    const Inner = struct {
        bytes: []const u8,
        fn view(self: *Inner) error{Empty}![]const u8 {
            if (self.bytes.len == 0) return error.Empty;
            return "safe";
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
}.start, 97 };

pub const case_3826 = .{ struct {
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
        return pick(0, 40) catch return 9;
    }
}.main, 9 };

pub const case_3827 = .{ struct {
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
}.forward_ok, 60 };

pub const case_3828 = .{ struct {
    const Inner = struct { data: []u8 };
    const State = struct { inner: Inner, n: ?struct { x: u8 } = null };
    fn get(ok: bool, bytes: []u8) u8 {
        var s: ?State = if (ok) blk: {
            const v: State = .{ .inner = .{ .data = bytes } };
            break :blk v;
        } else null;
        if (s) |*p| {
            p.inner.data[0] += 2;
            return p.inner.data[0];
        }
        return 0;
    }
    pub fn start() u8 {
        var bytes = [_]u8{40};
        return get(false, &bytes) + get(true, &bytes);
    }
}.start, 42 };

pub const case_3829 = .{ struct {
    const Cie = struct { id: usize };
    const Rule = union(enum) { none, offset: i64, expression: []const u8 };
    const Entry = struct { pc: usize, cie: *const Cie, rule: Rule, regs: [3]u16, rules: [3]Rule };
    fn entries(bytes: [*]align(8) u8, n: usize) []Entry {
        const ptr: [*]Entry = @ptrCast(bytes);
        return ptr[0..n];
    }
    pub fn start() usize {
        var buf: [512]u8 align(8) = undefined;
        return entries(&buf, 2).len;
    }
}.start, 2 };

pub const case_3830 = .{ struct {
    const Command = union(enum) {
        data: Data,
        empty,
        const Data = struct { bytes: []u8 };
    };
    const Header = struct { data: Command.Data };
    fn make(bytes: []u8) Command {
        const h = Header{ .data = .{ .bytes = bytes } };
        return Command{ .data = h.data };
    }
    pub fn start() u8 {
        var bytes = [_]u8{42};
        return switch (make(&bytes)) {
            .data => |d| d.bytes[0],
            .empty => 0,
        };
    }
}.start, 42 };

pub const case_3831 = .{ struct {
    pub fn start() u8 {
        comptime {
            var x: u32 = 0x80000001;
            const p = @as(*[1]i32, @ptrCast(&x));
            if (p[0] != -2147483647) unreachable;
            p[0] = -3;
            if (x != 0xfffffffd) unreachable;
            x = 37;
            if (p[0] != 37) unreachable;
        }
        return 42;
    }
}.start, 42 };

pub const case_3832 = .{ struct {
    fn Count(comptime T: type) type {
        const bits = @typeInfo(T).int.bits;
        const width = 16 - @clz(bits - 1);
        return @Int(.unsigned, width);
    }
    fn shift(comptime T: type, x: T, n: u16, left: bool) T {
        const amount = pick: switch (@typeInfo(T)) {
            .vector => |v| {
                const Child = v.child;
                const info = @typeInfo(Child).int;
                if (n < info.bits) break :pick @as(@Vector(v.len, Count(Child)), @splat(@as(Count(Child), @intCast(n))));
                return @splat(0);
            },
            else => unreachable,
        };
        return if (left) x << amount else x >> amount;
    }
    pub fn start() u8 {
        const V = @Vector(2, u7);
        if (!@reduce(.And, shift(V, .{ 99, 22 }, 2, false) == V{ 24, 5 })) return 1;
        if (!@reduce(.And, shift(V, .{ 99, 22 }, 2, true) == V{ 12, 88 })) return 2;
        return shift(V, .{ 99, 22 }, 7, true)[1];
    }
}.start, 0 };

pub const case_3833 = .{ struct {
    fn fill(comptime T: type, comptime end: T, bytes: [*]align(8) u8, n: usize) error{Bad}![:end]T {
        const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        const table = ptr[0 .. n + 1];
        table[n] = end;
        return table[0..n :end];
    }
    pub fn start() u8 {
        var buf: [24]u8 align(8) = undefined;
        const a = fill(?[*:0]const u8, null, &buf, 2) catch return 1;
        if (a[a.len] != null) return 2;
        return 42;
    }
}.start, 42 };

pub const case_3834 = .{ struct {
    fn f(x: i33) i64 {
        return x *| -1;
    }
    pub fn start() i64 {
        return f(-4294967296);
    }
}.start, 4294967295 };

pub const case_3835 = .{ struct {
    fn check(fail: bool) void {
        if (fail) unreachable;
    }
    const Item = struct { name: []const u8 };
    const data = blk: {
        var result: [0]Item = undefined;
        check(false);
        for (&result) |*elem| elem.name = "hello";
        break :blk result;
    };
    pub fn start() usize {
        return data.len;
    }
}.start, 0 };

pub const case_3836 = .{ struct {
    fn write(p: []align(4) u8) void {
        if (p.len != 0) p[0] += 10;
    }
    fn writePtr(p: [*]align(4) u8) void {
        p[0] += 20;
    }
    fn weak(p: []u8, i: usize) void {
        write(@alignCast(p[i..i]));
    }
    pub fn main() u8 {
        var a = [_]u32{ 7, 13 };
        const bytes: []align(4) u8 = @ptrCast(&a);
        weak(bytes, 1);
        return bytes[4];
    }
}.main, 13 };

pub const case_3837 = .{ struct {
    const a = blk: {
        var buf: [1]u8 = undefined;
        var n: usize = 0;
        while (n < 600) : (n += 1) {}
        buf[0] = 40;
        break :blk buf;
    };
    const b = blk: {
        var buf: [1]u8 = undefined;
        var n: usize = 0;
        while (n < 601) : (n += 1) {}
        buf[0] = 2;
        break :blk buf;
    };
    pub fn start() u8 {
        return a[0] + b[0];
    }
}.start, 42 };

pub const case_3838 = .{ struct {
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
        Root.bump(.{ .small = &entry });
        return entry.n;
    }
}.start, 99 };

pub const case_3839 = .{ struct {
    const R = struct { a: u8, b: u32 };
    const Other = struct { a: u8, b: u32 };
    fn make(n: u8) error{No}!?R {
        var r: error{No}!?R = error.No;
        if (n == 0) return r;
        r = null;
        if (n == 1) return r;
        r = .{ .a = n, .b = 19 };
        return r;
    }
    pub fn start() u8 {
        return read(0) + read(1) + read(31);
    }
    fn read(n: u8) u8 {
        var r: error{No}!?R = undefined;
        r = make(n);
        const old = r catch return 4;
        r = .{ .a = 99, .b = 8 };
        if (old == null) return 7;
        return old.?.a;
    }
}.start, 42 };

pub const case_3840 = .{ struct {
    const E = enum(u32) { a = 12, b = 30, _ };
    const R = struct { tag: E = undefined };
    fn run(e: E) u32 {
        var r: R = undefined;
        r = .{};
        r.tag = e;
        return @backingInt(r.tag);
    }
    pub fn start() u8 {
        return @intCast(run(.a) + run(.b));
    }
}.start, 42 };

pub const case_3841 = .{ struct {
    const Thread = struct {
        const Packed = enum(u6) {
            zero = 0,
            _,
            fn pack(n: u6) Packed {
                return @fromBackingInt(n);
            }
        };
    };
    const Status = packed struct(u8) { tag: u2, id: Thread.Packed };
    fn read(s: Status) u8 {
        return @bitCast(s);
    }
    pub fn start() u8 {
        return read(.{ .tag = 2, .id = .pack(13) });
    }
}.start, 54 };

pub const case_3842 = .{ struct {
    fn skip(name: []const u8) bool {
        return name.len == 4;
    }
    const Pair = struct { foo: u8, omit: u8, bar: u8 };
    pub fn start() u8 {
        const p = Pair{ .foo = 40, .omit = 1, .bar = 2 };
        var n: u8 = 0;
        inline for (@typeInfo(Pair).@"struct".field_names) |name| {
            comptime {
                if (skip(name)) continue;
            }
            n += @field(p, name);
        }
        return n;
    }
}.start, 42 };

pub const case_3843 = .{ struct {
    pub fn start() u8 {
        return if (take(-1) < 0) 42 else 0;
    }
    fn take(x: i8) i8 {
        return x;
    }
}.start, 42 };

pub const case_3844 = .{ struct {
    fn read(comptime T: type, value: [:0]const u8) u8 {
        var opts = T{};
        if (opts.output != null) return 1;
        opts.output = value;
        const text = opts.output orelse return 2;
        return @intCast(text.len + text[0]);
    }
    pub fn start() u8 {
        return read(struct { output: ?[:0]const u8 = null }, "(x");
    }
}.start, 42 };

pub const case_3845 = .{ struct {
    pub fn main() u8 {
        var a: [0:0]u8 = undefined;
        a[0] = 5;
        return a[0];
    }
}.main, 5 };

pub const case_3846 = .{ struct {
    const Leaf = struct { n: u32 };
    const Node = struct {
        leaf: Leaf,
        fn get(self: *Node) *Leaf {
            return &self.leaf;
        }
    };
    const View = struct { ptr: *Leaf };
    const Holder = struct { header: u64, view: View, bytes: [@sizeOf(Node)]u8 };
    var saved = Node{ .leaf = .{ .n = 42 } };
    var published: usize = 0;
    fn update(h: *Holder) !void {
        var key = Node{ .leaf = .{ .n = 17 } };
        const next = try lookup(&key);
        h.view = .{ .ptr = next.get() };
    }
    pub fn start() u32 {
        var h: Holder = undefined;
        update(&h) catch return 0;
        return h.view.ptr.n;
    }
    fn lookup(key: *Node) error{Missing}!*Node {
        if (key.leaf.n == 0) return error.Missing;
        return &saved;
    }
}.start, 42 };

pub const case_3847 = .{ struct {
    const arch = @import("builtin").cpu.arch;
    pub fn answer() u8 {
        return if (arch.isThumb()) 19 else 3;
    }
}.answer, 3 };

pub const case_3848 = .{ struct {
    const Storage = struct {
        fn Word(comptime T: type, comptime U: type) type {
            return enum(u32) {
                _,
                fn a() T {
                    unreachable;
                }
                fn b() U {
                    unreachable;
                }
            };
        }
    };
    const Step = extern struct {
        word: Storage.Word(u32, union(Tag) { a: A, b: B }),
        const Tag = enum { a, b };
        const A = struct { x: u32 };
        const B = struct { y: u32 };
    };
    fn read(s: *const Step) u32 {
        return @backingInt(s.word);
    }
    pub fn start() u32 {
        const s = Step{ .word = @fromBackingInt(42) };
        return read(&s);
    }
}.start, 42 };

pub const case_3849 = .{ struct {
    const U = union(enum) { n: u8, empty };
    fn get(p: *const U) u8 {
        return p.n;
    }
    pub fn start() u8 {
        const u = U{ .n = 42 };
        return get(&u);
    }
}.start, 42 };

pub const case_3850 = .{ struct {
    fn f(x: u24) u24 {
        return @intFromFloat(@as(f32, @floatFromInt(x)));
    }
    pub fn start() u32 {
        return f(1);
    }
}.start, 1 };

pub const case_3851 = .{ struct {
    pub fn start() i32 {
        const X = union(enum) { a, b: i32 };
        var x: X = X{ .b = 10 };
        _ = &x;
        const y: i32 = switch (x) {
            .a => unreachable,
            .b => |b| b + 1,
        };
        return y;
    }
}.start, 11 };

pub const case_3852 = .{ struct {
    const Item = struct { n: u32 };
    const Other = struct { n: u32 };
    const count = 3;
    var slots: [count]?Item = @splat(null);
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

pub const case_3853 = .{ struct {
    const S = struct { n: u8 };
    const E = error{ A, B };
    fn make(n: u8) E!S {
        if (n == 0) return error.B;
        return .{ .n = n };
    }
    fn check(n: u8) E!void {
        if (n == 0) return error.A;
    }
    fn go(n: u8, s: *S, out: *?E) void {
        (attempt: {
            if (n < 2) {
                s.* = make(n) catch |e| break :attempt e;
            } else {
                check(n - 2) catch |e| break :attempt e;
            }
        } catch |e| {
            out.* = e;
            return;
        });
        out.* = null;
    }
    pub fn start() u8 {
        var out: ?E = null;
        var s = S{ .n = 40 };
        go(0, &s, &out);
        if (out.? != error.B or s.n != 40) return 0;
        go(2, &s, &out);
        if (out.? != error.A) return 1;
        go(1, &s, &out);
        return if (out == null) 41 + s.n else 2;
    }
}.start, 42 };

pub const case_3854 = .{ struct {
    const P = packed struct { lo: u3, gap: u2 = undefined, hi: u3 };
    fn read(p: *const P) u8 {
        return p.gap;
    }
    pub fn probe() u8 {
        var p: P = undefined;
        p.gap = 3;
        p = P{ .hi = 6, .lo = 2 };
        if (p.hi != 6) return 0;
        return p.lo;
    }
}.probe, 2 };

pub const case_3855 = .{ struct {
    const Pos = struct { n: u32 };
    const Range = struct { a: Pos, b: Pos };
    const Row = struct { range: Range, text: []const u8 };
    fn read(p: [*]align(@alignOf(Row)) u8) u8 {
        const rows: [*]Row = @ptrCast(p);
        return @intCast(rows[1].range.b.n);
    }
    pub fn start() u8 {
        var buf: [@sizeOf(Row) * 2]u8 align(@alignOf(Row)) = @splat(0);
        buf[@sizeOf(Row) + @offsetOf(Row, "range") + @offsetOf(Range, "b")] = 42;
        return read(&buf);
    }
}.start, 42 };

pub const case_3856 = .{ struct {
    fn write(x: u8) error{WriteFailed}!u64 {
        return x;
    }
    fn apply(cb: *const fn (u8) error{WriteFailed}!usize) usize {
        return cb(1) catch 0;
    }
    pub fn start() u8 {
        return @intCast(apply(write));
    }
}.start, 1 };

pub const case_3857 = .{ struct {
    const Item = union(enum) { text: []const u8, other };
    fn make(bytes: []const u8) Item {
        return .{ .text = bytes };
    }
    pub fn start() u8 {
        const item = make("!\x09");
        switch (item) {
            .text => |bytes| return read(.{ item, bytes }),
            .other => return 1,
        }
    }
    fn read(args: anytype) u8 {
        return args[0].text[0] + args[1][1];
    }
}.start, 42 };

pub const case_3858 = .{ struct {
    const R = struct {
        x: [31]Word,
        const Word = 5;
    };
    pub fn start() usize {
        return 17;
    }
}.start, 17 };

pub const case_3859 = .{ struct {
    const A = union(enum) { number: u8, empty };
    const B = union(enum) { number: u8, empty };
    fn Box(comptime T: type) type {
        return struct {
            count: u8,
            fn put(box: *@This(), item: T) void {
                box.count = item.number;
            }
        };
    }
    fn fill(box: *Box(A)) void {
        box.put(.{ .number = 42 });
    }
    pub fn start() u8 {
        var box: Box(A) = .{ .count = 0 };
        fill(&box);
        return box.count;
    }
}.start, 42 };

pub const case_3860 = .{ struct {
    const Point = union(enum) { x: u32, y: u32 };
    const Box = struct { point: Point };
    const State = struct { box: Box };
    fn fill(s: *State, count: u32) void {
        var i: u32 = 0;
        while (i < count) : (i += 1) {
            s.box.point = .{ .y = i * 5 };
        }
    }
    pub fn run() u32 {
        var s = State{ .box = .{ .point = .{ .y = 2 } } };
        fill(&s, 4);
        return s.box.point.y;
    }
}.run, 15 };

pub const case_3861 = .{ struct {
    fn Table(comptime Key: type) type {
        return struct {
            const Self = @This();
            const Item = struct { key: Key };
            const Entry = struct {
                table: *Self,
                item: ?*Item,
                fn replace(self: *Entry, next: ?*Item) void {
                    if (self.item) |old| {
                        if (next) |new| self.table.copy(old, new);
                    }
                }
            };
            fn copy(_: *Self, old: *Item, new: *Item) void {
                new.key = old.key;
            }
            fn entry(self: *Self, item: ?*Item) Entry {
                return .{ .table = self, .item = item };
            }
        };
    }
    const T = Table(u8);
    const ItemType = T.Item;
    pub fn start() u8 {
        var table = T{};
        var items: [2]ItemType = undefined;
        items[0].key = 42;
        items[1].key = 9;
        var empty = table.entry(null);
        empty.replace(&items[1]);
        if (items[1].key != 9) return 1;
        var entry = table.entry(&items[0]);
        entry.replace(&items[1]);
        return items[1].key;
    }
}.start, 42 };

pub const case_3862 = .{ struct {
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
    const B = Variant(u32, inc);
}.start, 22 };

pub const case_3863 = .{ struct {
    const E = enum(u8) { red = 0, blue = 23 };
    inline fn pair(a: anytype, b: anytype) u8 {
        return inner(@TypeOf(a, b), a, b);
    }
    fn inner(comptime T: type, a: T, b: T) u8 {
        switch (@typeInfo(@TypeOf(a))) {
            .optional => {},
            else => return 1,
        }
        const first: u8 = if (a) |e| @backingInt(e) else 7;
        const second: u8 = if (b) |e| @backingInt(e) else 11;
        return first + second;
    }
    pub fn start() u8 {
        return pair(@as(?E, .red), @as(?E, null)) + pair(null, @as(?E, .blue)) + pair(E.blue, null);
    }
}.start, 75 };

pub const case_3864 = .{ struct {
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
}.triedFailsFirst, 2 };

pub const case_3865 = .{ struct {
    const data = [_]u8{ 91, 13, 37, 82, 99 };
    const Reader = struct {
        buffer: []u8,
        end: usize,
        fn fixed(input: []const u8) Reader {
            return .{ .buffer = @constCast(input), .end = input.len };
        }
    };
    var reader: Reader = .fixed(data[1..1]);
    pub fn start() usize {
        return @intFromBool(reader.buffer.len == 0 and @intFromPtr(reader.buffer.ptr) == @intFromPtr(&data[1]));
    }
}.start, 1 };

pub const case_3866 = .{ struct {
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
        saved = @intFromPtr(w);
    }
}.start, 42 };

pub const case_3867 = .{ struct {
    const n = @divExact(@as(i5, -12), -3);
    pub fn start() u8 {
        return comptime @divExact(@as(u7, 100), @as(u7, n));
    }
}.start, 25 };

pub const case_3868 = .{ struct {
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
    const B = Box(17);
    pub fn start() u8 {
        return B.Child.size();
    }
}.start, 19 };

pub const case_3869 = .{ struct {
    const Row = struct { tag: u16, n: ?u8 = null };
    const rows = [_]Row{ .{ .tag = 3 }, .{ .tag = 4, .n = null }, .{ .tag = 5, .n = 0 }, .{ .tag = 6, .n = 42 } };
    pub fn start() u8 {
        if (rows[0].n != null or rows[1].n != null) return 1;
        if (rows[2].n.? != 0 or rows[3].tag != 6) return 2;
        return rows[3].n.?;
    }
}.start, 42 };

pub const case_3870 = .{ struct {
    fn two(x: u8) u8 {
        return x * 3;
    }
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
}.start, 45 };

pub const case_3871 = .{ struct {
    pub fn start() u8 {
        var a = [_]u16{ 4, 17, 30 };
        var p: [*]u16 = &a;
        const first = p;
        p += 2;
        p[0] += first[0];
        p -= 1;
        return @intCast(p[0] + a[2]);
    }
}.start, 51 };

pub const case_3872 = .{ struct {
    const E = error{OutOfMemory};
    fn make(buf: []u8, v: u8, n: usize) E![]u8 {
        if (n > buf.len) return error.OutOfMemory;
        @memset(buf[0..n], v);
        return buf[0..n];
    }
    fn pick(buf: []u8, k: u8) usize {
        const message = if (k > 5)
            make(buf, 10, k)
        else if (k > 1)
            make(buf, 20, 2)
        else
            make(buf, 1, 3);
        const m = message catch return 7;
        return m[0] + m.len;
    }
    pub fn start() u8 {
        var buf: [8]u8 = @splat(0);
        if (pick(&buf, 8) != 18 or pick(&buf, 9) != 7) return 1;
        return @intCast(pick(&buf, 2) + pick(&buf, 0) + 16);
    }
}.start, 42 };

pub const case_3873 = .{ struct {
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
        _ = input;
        var buf = [_]u8{ 7, 42 };
        const bytes = &buf;
        var p = Parent{ .dest = dest, .interface = .{ .bytes = bytes } };
        dispatch(&p.interface, visit);
    }
    fn copy(d: *anyopaque, b: []u8) void {
        const out: *View = @ptrCast(@alignCast(d));
        out.bytes[1] = b[1];
    }
}.start, 42 };

pub const case_3874 = .{ struct {
    const Word = u8;
    fn index(i: usize) struct { word: usize, mask: Word } {
        return .{ .word = i, .mask = 32 };
    }
    fn set(p: *[2]u8, i: usize) void {
        const bit = index(i);
        (p.*)[bit.word] |= bit.mask;
    }
    pub fn start() u8 {
        var words = [2]u8{ 1, 10 };
        set(&words, 1);
        return words[1];
    }
}.start, 42 };

pub const case_3875 = .{ struct {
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
        const e = read(1, 4) catch return 5;
        const f = read(2, 5) catch return 6;
        _ = read(2, 2) catch return e + f;
        return 0;
    }
}.start, 7 };

pub const case_3876 = .{ struct {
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
        const n = work(false);
        if (n != 121436) return 0;
        return @intFromBool(events == 1214369);
    }
}.start, 1 };

pub const case_3877 = .{ struct {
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
}.propagate_ok, 61 };

pub const case_3878 = .{ struct {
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
        saved = @intFromPtr(ctx.ptr);
        ctx.state.n = ctx.buf[0] + opt.n;
    }
}.start, 42 };

pub const case_3879 = .{ struct {
    pub fn start() u8 {
        if (@alignOf(anyerror!noreturn) != @alignOf(anyerror)) return 1;
        if (@alignOf(anyerror!anyerror!noreturn) != @alignOf(anyerror)) return 2;
        if (@sizeOf(anyerror!anyerror!noreturn) != 4) return 3;
        if (@alignOf(anyerror!u64) != 8) return 4;
        return 42;
    }
}.start, 42 };

pub const case_3880 = .{ struct {
    const Row = struct { []const u8, usize };
    inline fn count(comptime rows: anytype) usize {
        comptime {
            var n: usize = 0;
            for (rows) |row| {
                n += row.@"0".len + row.@"1";
            }
            return n;
        }
    }
    fn make() usize {
        @setEvalBranchQuota(30000);
        var rows: [4096]Row = undefined;
        for (&rows, 0..) |*r, i| r.* = .{ "aa", i };
        return count(rows);
    }
    const sum = make();
    pub fn start() usize {
        return sum;
    }
}.start, 8394752 };

pub const case_3881 = .{
    struct {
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
        // replay
    }.start,
    93,
};

pub const case_3882 = .{ struct {
    const unrelated = 1;
    const A = struct { n: u8 };
    const B = struct { n: u8 };
    fn read(comptime T: type, a: T) u8 {
        return a.n;
    }
    pub fn start() u8 {
        return read(A, A{ .n = 40 }) + read(B, B{ .n = 2 });
    }
}.start, 42 };

pub const case_3883 = .{ struct {
    const R = struct { n: u8 };
    fn pick(xs: []const u8, a: *const R, b: *const R) u8 {
        var sum: u8 = 0;
        for (xs) |x| {
            var n: u8 = 1;
            const ptr: *const R = blk: {
                n = x;
                n += 1;
                break :blk if (n == 1) a else b;
            };
            sum += ptr.n + n;
        }
        return sum;
    }
    pub fn start() u8 {
        const a = R{ .n = 3 };
        const b = R{ .n = 10 };
        return pick(&.{ 0, 27 }, &a, &b);
    }
}.start, 42 };

pub const case_3884 = .{ struct {
    pub fn start() u32 {
        var buf align(8) = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8, 9 };
        const p = @as(*u32, @ptrCast(&buf[0]));
        return p.*;
    }
}.start, 67305985 };

pub const case_3885 = .{ struct {
    fn next(i: u8, stop: u8) ?u8 {
        return if (i == stop) null else i;
    }
    fn run(n: u8, stop: u8) u8 {
        var i: u8 = 0;
        finish: {
            if (n == 0) break :finish;
            while (i < n) {
                i += 1;
                const v = next(i, stop) orelse break;
                if (v == 4) break :finish;
            }
            var j: u8 = 9;
            j += 1;
            i += j;
        }
        return i;
    }
    pub fn start() u8 {
        if (run(7, 3) != 13) return 1;
        if (run(7, 6) != 4) return 2;
        if (run(2, 6) != 12) return 3;
        if (run(0, 6) != 0) return 4;
        return 42;
    }
}.start, 42 };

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

pub const case_3887 = .{ struct {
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
    fn widen(failed: bool) struct { ?error{ Full, Timeout, Closed }, usize } {
        const r = make(failed) catch unreachable;
        return r.pair;
    }
    pub fn start() u8 {
        const a = widen(true);
        const b = widen(false);
        if (a.@"0".? != error.Full or b.@"0" != null) return 1;
        return @intCast(a.@"1" + b.@"1");
    }
}.start, 42 };

pub const case_3888 = .{ struct {
    fn read(n: u8) error{ Missing, Fatal }!u8 {
        if (n == 1) return error.Missing;
        if (n == 2) return error.Fatal;
        return 99;
    }
    fn mark(p: *u8) error{Full}!void {
        if (p.* > 20) return error.Full;
        p.* += 10;
    }
    fn check(n: u8, p: *u8) error{ Fatal, Full }!void {
        _ = read(n) catch |err| switch (err) {
            error.Missing => try mark(p),
            else => |e| return e,
        };
        p.* += 1;
    }
    pub fn start() u8 {
        var n: u8 = 0;
        check(0, &n) catch return 1;
        check(1, &n) catch return 2;
        check(2, &n) catch return n;
        return 3;
    }
}.start, 12 };

pub const case_3889 = .{ struct {
    pub fn start() usize {
        const U = extern union {};
        return @sizeOf(*U);
    }
}.start, 8 };

pub const case_3890 = .{ struct {
    fn view(p: anytype) *const [@sizeOf(usize)]u8 {
        return @ptrCast(@alignCast(p));
    }
    fn read(bytes: []const u8) u8 {
        return bytes[0] + bytes[1];
    }
    fn size(bytes: []const u8) u8 {
        return read(view(&bytes.len));
    }
    pub fn start() u8 {
        return size("hello") + size("ab");
    }
}.start, 7 };

pub const case_3891 = .{ struct {
    pub fn start() u8 {
        var n: u8 = 0;
        var i: u8 = 0;
        while (i < 6) : (i += 1) {
            const x = if (i == 1) continue else i;
            const y = if (x < 4) x else break;
            const z = if (true) y else @compileError("dead peer");
            n += if (z == 0) @as(u8, 7) else z;
        }
        return n;
    }
}.start, 12 };

pub const case_3892 = .{ struct {
    const Header = extern struct { control: ?*const anyopaque, len: usize };
    fn read(control: []const u8) u8 {
        const msg: Header = .{
            .control = if (control.len == 0) null else @constCast(control.ptr),
            .len = control.len,
        };
        if (msg.control == null) return 7;
        const p: *const u8 = @ptrCast(msg.control.?);
        return p.*;
    }
    pub fn start() u8 {
        return read("") + read("#");
    }
}.start, 42 };

pub const case_3893 = .{ struct {
    const Mode = enum(u2) { write = 1, both = 2 };
    const Flags = packed struct(u16) { low: u3 = 5, mode: Mode, create: bool, rest: u10 = 0 };
    fn choose(read: bool) u16 {
        var flags: Flags = .{ .mode = if (read) .both else .write, .create = true };
        flags.rest = 257;
        return @bitCast(flags);
    }
    pub fn start() u8 {
        if (choose(true) != 0x4075 or choose(false) != 0x406d) return 0;
        return 1;
    }
}.start, 1 };

pub const case_3894 = .{ struct {
    const P = packed union { a: u0, b: void };
    fn check(ok: bool) void {
        if (!ok) unreachable;
    }
    fn count(p: P) u8 {
        var n: u8 = 0;
        again: switch (p) {
            .{ .b = {} } => |x| {
                comptime check(x.a == 0);
                if (n == 2) break :again;
                n += 1;
                continue :again .{ .a = x.a };
            },
        }
        return n;
    }
    pub fn start() u8 {
        return count(.{ .a = 0 });
    }
}.start, 2 };

pub const case_3895 = .{ struct {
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
    pub fn start() usize {
        return count();
    }
}.start, 20 };

pub const case_3896 = .{ struct {
    fn row(ptr: [*]u8) *[2]usize {
        return @ptrCast(@alignCast(ptr + 8));
    }
    pub fn start() usize {
        var data = [_]usize{ 4, 13, 29 };
        const r = row(@ptrCast(&data));
        return r[0] + r[1];
    }
}.start, 42 };

pub const case_3897 = .{ struct {
    const Pair = struct { x: usize, y: usize };
    fn read(comptime T: type, n: T) usize {
        if (n > 0) {
            var pair: Pair = undefined;
            pair.x = n;
            pair.y = 1;
            return pair.x + pair.y;
        }
        return 0;
    }
    pub fn start() usize {
        return read(usize, 8);
    }
}.start, 9 };

pub const case_3898 = .{ struct {
    const File = struct { handle: u8 };
    const windows = false;
    fn open(n: u8) error{ Missing, Denied, Canceled, Other }!File {
        if (n == 0) return error.Missing;
        if (n == 1) return error.Denied;
        if (n == 2) return error.Canceled;
        if (n == 3) return error.Other;
        return .{ .handle = n };
    }
    fn lookup(n: u8) error{ Unknown, Canceled, Failed }!u8 {
        const file = (if (windows) @compileError("wrong arm") else open(n)) catch |err| switch (err) {
            error.Missing, error.Denied => return error.Unknown,
            error.Canceled => |e| return e,
            else => {
                return error.Failed;
            },
        };
        return file.handle;
    }
    fn read(n: u8) u8 {
        return lookup(n) catch |err| switch (err) {
            error.Unknown => 1,
            error.Canceled => 4,
            error.Failed => 8,
        };
    }
    pub fn start() u8 {
        return read(0) + read(1) + read(2) + read(3) + read(28);
    }
}.start, 42 };

pub const case_3899 = .{ struct {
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
        return sizes(&select(rows, &.{ "bb", "a" }));
    }
}.start, 41 };

pub const case_3900 = .{ struct {
    const E = enum { one, two };
    const data = blk: {
        var result: [2]u8 = undefined;
        const ti = @typeInfo(E);
        for (&result, 0..) |*elem, i| {
            elem.* = ti.@"enum".field_names[i][0];
        }
        break :blk result[1];
    };
    pub fn start() u8 {
        return data;
    }
}.start, 116 };

pub const case_3901 = .{ struct {
    fn unpack(raw: u16) i16 {
        const P = packed struct { low: u6, delta: i6, high: u4 };
        const p: P = @bitCast(raw);
        var copy: P = undefined;
        copy = p;
        return @as(i16, copy.high) + copy.delta;
    }
    pub fn start() u8 {
        return @intCast(50 + unpack(0xec35));
    }
}.start, 48 };

pub const case_3902 = .{ struct {
    const E = enum(u5) { a = 2, b = 17 };
    fn check(i: usize) u8 {
        const e: E = @fromBackingInt(@intCast(i));
        return if (e == .a) 42 else 1;
    }
    pub fn start() u8 {
        return check(2);
    }
}.start, 42 };

pub const case_3903 = .{ struct {
    fn pick(comptime T: type, a: []const T, b: []const T) T {
        if (a.len != b.len) return a[1];
        return b[0];
    }
    pub fn start() u16 {
        const xs = [_]u16{ 9, 530, 33 };
        return pick(u16, xs[0..], xs[1..]) - 500 + pick(u8, "xy", "\x05z") + pick(u8, "x\x07", "");
    }
}.start, 42 };

pub const case_3904 = .{ struct {
    fn nearest(xs: []const i16, target: i16) ?usize {
        if (xs.len == 0) return null;
        var best = xs[0];
        var index: usize = 0;
        for (xs[1..], 0..) |x, i| {
            if (@abs(x - target) < @abs(best - target)) {
                best = x;
                index = i + 1;
            }
        }
        return index;
    }
    pub fn start() u8 {
        var xs = [_]i16{ 9, -5, -3, 2 };
        const n = nearest(&xs, -4) orelse unreachable;
        if (n != 1) return 1;
        if (nearest(&xs, 1) != 3) return 2;
        return 42;
    }
}.start, 42 };

pub const case_3905 = .{ struct {
    pub fn start() u8 {
        const a: @Vector(2, usize) = .{ 4, 0 };
        const p: @Vector(2, ?*u32) = @ptrFromInt(a);
        const b = @intFromPtr(p);
        return @intFromBool(b[0] != 4 or b[1] != 0);
    }
}.start, 0 };

pub const case_3906 = .{ struct {
    fn check(fail: bool) error{Failed}!void {
        if (fail) return error.Failed;
    }
    fn run(n: u8) u8 {
        var x: u8 = 1;
        done: {
            defer x += 1;
            if (true) {
                check(n == 1) catch break :done;
            }
            x += 10;
            check(n == 2) catch break :done;
            x += 20;
        }
        return x;
    }
    pub fn start() u8 {
        return run(1) * 4 + run(2) * 2 + run(3);
    }
}.start, 64 };

pub const case_3907 = .{ struct {
    fn sum(a: ?u8, b: ?u8) u8 {
        var total: u8 = 0;
        var i: u8 = 0;
        while (i < 2) : (i += 1) {
            add: {
                const x = a orelse break :add;
                total += x;
                const y = b orelse break :add;
                total += y;
            }
            total += 1;
        }
        return total;
    }
    pub fn start() u8 {
        return sum(null, 20) + sum(3, null) + sum(5, 11);
    }
}.start, 44 };

pub const case_3908 = .{ struct {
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
        const alias = b;
        const addr = comptime &a == &alias;
        const same = flag(comptime x: {
            break :x a == alias;
        });
        if (addr != (same == 10)) return 0;
        return check(alias) + same;
    }
}.answer, 22 };

pub const case_3909 = .{ struct {
    const Payload = struct { n: u64 };
    const State = struct { item: error{ Other, Missing }!Payload = error.Missing };
    pub fn start() u8 {
        const state: State = .{};
        if (state.item) |_| return 1 else |err| return if (err == error.Missing) 42 else 2;
    }
}.start, 42 };

pub const case_3910 = .{ struct {
    const V = U;
    const U = union(enum) { n: u8, empty };
    const Row = struct { item: ?V };
    fn get(n: u8) error{Failed}!?U {
        if (n == 0) return null;
        return U{ .n = n };
    }
    fn read(n: u8) error{Failed}!u8 {
        var row: Row = undefined;
        row.item = try get(n);
        const item = row.item orelse return 5;
        return item.n;
    }
    pub fn start() u8 {
        const a = read(37) catch return 1;
        const b = read(0) catch return 2;
        return a + b;
    }
}.start, 42 };

pub const case_3911 = .{ struct {
    const Outer = struct {
        const Item = union(enum) {
            one: []const u8,
            pair: [2][]const u8,
            fn make(bytes: []const u8) !Item {
                if (bytes.len < 2) return error.Short;
                return .{ .pair = .{ bytes[0..1], bytes[1..] } };
            }
        };
    };
    pub fn start() u8 {
        const item = Outer.Item.make("a*b") catch return 1;
        _ = Outer.Item.make("") catch return item.pair[1][0];
        return 2;
    }
}.start, 42 };

pub const case_3912 = .{ struct {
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
        return width(i64, i64) catch 42;
    }
}.start, 1 };

pub const case_3913 = .{ struct {
    fn pick(n: u32, nested: bool) u32 {
        var a: u32 = 9;
        var b: u32 = 9;
        a, b = if (nested) (if (n == 0) .{ 1, 2 } else .{ 3, 4 }) else if (n == 0) .{ 5, 6 } else if (n == 1) .{ 7, 8 } else .{ 0, 1 };
        return a * 10 + b;
    }
    pub fn start() u32 {
        if (pick(0, true) != 12 or pick(1, true) != 34) return 1;
        if (pick(0, false) != 56 or pick(1, false) != 78) return 2;
        return pick(2, false) + 41;
    }
}.start, 42 };

pub const case_3914 = .{ struct {
    const E = enum { x, y };
    fn n(comptime T: type) usize {
        return @sizeOf(T);
    }
    pub fn start() u32 {
        var r: [2]u16 = .{ 1, 2 };
        _ = &r;
        const v = .{ .b = r, .a = @as(u8, 1) };
        return comptime n(@TypeOf(v));
    }
}.start, 4 };

pub const case_3915 = .{ struct {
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
        const tail = encode([_]u8{}, true);
        return tail.len;
    }
}.start, 0 };

pub const case_3916 = .{ struct {
    fn read(args: anytype) u8 {
        return args[1][0] + args[0];
    }
    pub fn start() u8 {
        var a = [2][2]u8{ .{ 1, 2 }, .{ 35, 4 } };
        const args = .{ @as(u8, 7), a[1] };
        a[1][0] = 0;
        return read(args);
    }
}.start, 42 };

pub const case_3917 = .{ struct {
    const Row = struct { len: usize, label: [:0]const u8 };
    pub fn start() usize {
        const rows = [_]Row{
            .{ .len = 3, .label = "a" },
            .{ .len = 0, .label = "bc" },
            .{ .len = 7, .label = "d" },
        };
        var result: usize = 0;
        inline for (rows) |row| {
            var buffer: [row.len]u8 = undefined;
            _ = &buffer;
            result = result * 10 + buffer.len;
        }
        return result;
    }
}.start, 307 };

pub const case_3918 = .{ struct {
    fn get(i: u8) ?[]const u8 {
        if (i == 0) return null;
        return "a*";
    }
    fn read(i: u8) ?u8 {
        const cls = blk: {
            while (get(i)) |a| {
                if (a.len > 0) {
                    while (get(i - 1)) |b| {
                        if (i == 3) return null;
                        if (i == 2) break :blk b;
                    } else return null;
                }
            } else return null;
        };
        return cls[1];
    }
    pub fn start() u32 {
        if (read(0) != null or read(1) != null or read(3) != null) return 1;
        return read(2).?;
    }
}.start, 42 };

pub const case_3919 = .{ struct {
    const A = enum(u6) {
        one,
        two,
        four,
        fn bytes(a: A) usize {
            return @as(usize, 1) << @backingInt(a);
        }
    };
    const ns = struct {
        fn Pick(comptime a: A) type {
            if (a.bytes() == 4) return u32;
            return u8;
        }
    };
    fn amount(comptime a: A) ns.Pick(a) {
        if (a == .four) return 300;
        return 7;
    }
    pub fn start() u8 {
        return @intCast(amount(.four) - 270 + amount(.one));
    }
}.start, 37 };

pub const case_3920 = .{ struct {
    const Pair = struct { x: u16, y: u16 };
    fn set(p: *usize, n: anytype) void {
        p.* = n;
    }
    pub fn main() u16 {
        var a: [2]Pair = undefined;
        a[0] = .{ .x = 12, .y = 7 };
        const before = a[0];
        var i: usize = 0;
        while (i < 2) : (i += 1) {
            var j: usize = 2;
            set(&j, i);
            a[j] = .{ .x = a[0].y, .y = a[0].x };
        }
        return before.x + a[1].x + a[1].y * 2;
    }
}.main, 33 };

pub const case_3921 = .{ struct {
    const A = struct { re: f32, im: f64 };
    const B = struct { re: f64, im: f32 };
    fn first(z: anytype) @TypeOf(z.re, z.im) {
        return z.re;
    }
    pub fn start() u8 {
        const a = first(A{ .re = 3, .im = 4 });
        const b = first(B{ .re = 39, .im = 6 });
        if (@TypeOf(a) != f64 or @TypeOf(b) != f64) return 1;
        return @intFromFloat(a + b);
    }
}.start, 42 };

pub const case_3922 = .{ struct {
    fn first(n: u8) error{Bad}!u21 {
        if (n == 0) return error.Bad;
        return 300 + @as(u21, n);
    }
    fn second(n: u8) error{Invalid}!u21 {
        if (n == 0) return error.Invalid;
        return 700 + @as(u21, n);
    }
    fn read(mode: u8, n: u8, count: *u32) u32 {
        defer count.* += 1;
        const value = switch (mode) {
            0 => n,
            1 => first(n),
            2 => second(n),
            else => unreachable,
        } catch return 10 + @as(u32, mode);
        return value + 1;
    }
    pub fn start() u32 {
        var count: u32 = 0;
        const sum = read(0, 5, &count) + read(1, 4, &count) + read(2, 7, &count) + read(1, 0, &count) + read(2, 0, &count);
        return sum + count;
    }
}.start, 1047 };

pub const case_3923 = .{ struct {
    const E = enum(u32) { a = 2, b = 3 };
    fn read(x: u64) u8 {
        const prefix = @as(u64, @backingInt(E.a)) << 32;
        return switch (x) {
            prefix | @backingInt(E.b) => 40,
            prefix | @backingInt(E.a) => 2,
            else => 0,
        };
    }
    pub fn start() u8 {
        return read(0x200000003) + read(0x200000002) + read(3);
    }
}.start, 42 };

pub const case_3924 = .{ struct {
    const Item = struct { value: u32 };
    const Other = struct { value: u32 };
    fn List(comptime T: type) type {
        return struct {
            const Slice = []T;
            items: Slice,
            fn init(buffer: Slice) @This() {
                return .{ .items = buffer };
            }
        };
    }
    pub fn start() u8 {
        var buf: [2]Item = undefined;
        const list = List(Item).init(&buf);
        list.items[1].value = 73;
        return @intCast(buf[1].value);
    }
}.start, 73 };

pub const case_3925 = .{ struct {
    const State = struct { bytes: []const u8, n: u8 };
    const Other = struct { bytes: []const u8, n: u8 };
    fn read(args: anytype) u8 {
        if (@TypeOf(args[0]) != *State or @TypeOf(args[0]) == *Other) return 0;
        return args[0].bytes[1] + args[0].n;
    }
    fn forward(args: anytype) u8 {
        return read(args);
    }
    fn run(userdata: ?*anyopaque) u8 {
        const t: *State = @ptrCast(@alignCast(userdata));
        const args = .{t};
        t.n = 9;
        return forward(args);
    }
    pub fn start() u8 {
        var state: State = .{ .bytes = "a!", .n = 1 };
        return run(&state);
    }
}.start, 42 };

pub const case_3926 = .{ struct {
    const fallback = "ay";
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
}.main, 220 };

pub const case_3927 = .{ struct {
    const A = enum { a, b };
    const B = enum { a, b };
    const R = struct { n: u8 };
    const S = struct { n: u8 };
    fn Make(comptime T: type, comptime P: type, comptime n: usize) type {
        return @Union(.auto, T, &.{ "a", "b" }, &.{ u32, P }, &.{ .{ .@"align" = n }, .{} });
    }
    fn same(comptime L: type, comptime Other: type) u8 {
        return if (L == Other) 1 else 0;
    }
    pub fn start() u8 {
        if (same(Make(A, u8, 8), Make(A, u8, 8)) != 1) return 1;
        if (same(Make(A, u8, 8), Make(A, i8, 8)) != 0) return 2;
        if (same(Make(A, u8, 8), Make(B, u8, 8)) != 0) return 3;
        if (same(Make(A, u8, 8), Make(A, u8, 16)) != 0) return 4;
        if (same(Make(A, R, 8), Make(A, R, 8)) != 1) return 5;
        if (same(Make(A, R, 8), Make(A, S, 8)) != 0) return 6;
        if (same(Make(A, R, 8), Make(A, u8, 8)) != 0) return 7;
        return 42;
    }
}.start, 42 };

pub const case_3928 = .{ struct {
    const Root = union(enum(u8)) { a = 1 };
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

pub const case_3929 = .{ struct {
    const Current = Record("A");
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
}.start, 65 };

pub const case_3930 = .{ struct {
    fn item() @TypeOf(@as(*[]u8, @ptrFromInt(0x10)).*[0]) {
        return 8;
    }
    pub fn start() u8 {
        return item();
    }
}.start, 8 };

pub const case_3931 = .{ struct {
    const Item = struct { data: []const u8, flag: bool };
    const Items = [3]?Item;
    const Data = struct { items: Items };
    fn make(i: usize, bytes: []const u8) Data {
        var items: Items = @splat(null);
        const source = bytes;
        if (i != 0) items[i] = .{ .data = source, .flag = true };
        return .{ .items = items };
    }
    pub fn start() u8 {
        const d = make(1, "a*");
        const item = d.items[1] orelse return 0;
        return item.data[1];
    }
}.start, 42 };

pub const case_3932 = .{ struct {
    const Part = union(enum) { a: []const u8, b: []const u8 };
    const Item = struct { part: ?Part };
    fn inner(comptime T: type, a: T, b: T) u8 {
        switch (@typeInfo(@TypeOf(b))) {
            .optional => {
                if (a) |x| return x.a[0];
                if (b) |y| return y.b[1];
                return 3;
            },
            else => return 1,
        }
    }
    inline fn pair(a: anytype, b: anytype) u8 {
        const T = @TypeOf(a, b);
        return inner(T, a, b);
    }
    fn read(item: Item) u8 {
        return pair(@as(?Part, null), item.part);
    }
    pub fn start() u8 {
        if (read(.{ .part = null }) != 3) return 2;
        var r: Item = .{ .part = null };
        r.part = .{ .b = "ab" };
        return read(r);
    }
}.start, 98 };

pub const case_3933 = .{ struct {
    fn List(comptime T: type) type {
        return struct {
            items: []T,
            fn init(items: []T) @This() {
                return .{ .items = items };
            }
            fn at(self: @This(), i: usize) error{Bad}!*T {
                if (i >= self.items.len) return error.Bad;
                return &self.items[i];
            }
        };
    }
    pub fn start() u32 {
        var a = [_]?u32{ 9, null };
        const list = List(?u32).init(&a);
        const ptr = list.at(1) catch return 1;
        ptr.* = 33;
        return a[0].? + a[1].?;
    }
}.start, 42 };

pub const case_3934 = .{ struct {
    fn read(comptime Outer: type, comptime T: type) u8 {
        const U = union(enum) { a: T, b: bool };
        var u: U = .{ .a = 1 };
        if (Outer == void) return read(@TypeOf(&u), T) * 10 + read(@TypeOf(&u), u16);
        return switch (Outer) {
            *const U => 1,
            *U => 2,
            else => 3,
        };
    }
    pub fn start() u8 {
        return read(void, u8);
    }
}.start, 23 };

pub const case_3935 = .{ struct {
    const U = union(enum) {
        n: u8,
        other: *const u8,
        inline fn init(x: ?*const u8) U {
            if (x) |ptr| return .{ .other = ptr };
            return .{ .n = 42 };
        }
    };
    pub fn start() u8 {
        const a: u8 = 37;
        var x: U = .init(&a);
        const old = x;
        x = .{ .n = 5 };
        return old.other.* + x.n;
    }
}.start, 42 };

pub const case_3936 = .{ struct {
    pub fn start() u8 {
        const E = error{ ZuluWolf, AlphaTree } || error{ ZuluWolf, BetaRock };
        const info = @typeInfo(E);
        const names = info.error_set.error_names.?;
        if (names.len != 3 or names[0][0] != 'Z' or names[1][0] != 'A' or names[2][0] != 'B') return 1;
        const u = @typeInfo(E!usize);
        if (u != .error_union or u.error_union.error_set != E or u.error_union.payload != usize) return 2;
        if (@typeInfo(error{}).error_set.error_names.?.len != 0) return 3;
        if (@typeInfo(anyerror).error_set.error_names != null) return 4;
        if (@typeInfo(@TypeOf(error.One)).error_set.error_names.?[0][0] != 'O') return 5;
        const a: error{ ZuluWolf, AlphaTree } = undefined;
        const b: error{BetaRock} = undefined;
        const peers = @typeInfo(@TypeOf(b, a)).error_set.error_names.?;
        if (peers[0][0] != 'Z' or peers[2][0] != 'B') return 6;
        return 42;
    }
}.start, 42 };

pub const case_3937 = .{ struct {
    const Packet = struct {
        const Tag = enum(u16) { a = 7, b = 513 };
    };
    fn view(bytes: []const u8) []const Packet.Tag {
        return @ptrCast(@alignCast(bytes));
    }
    pub fn start() u16 {
        const bytes: [4]u8 align(2) = .{ 7, 0, 1, 2 };
        const items = view(&bytes);
        return @backingInt(items[items.len - 1]);
    }
}.start, 513 };

pub const case_3938 = .{ struct {
    pub fn start() usize {
        const A = extern struct { x: u64, y: u8 };
        const E = extern struct { a: u32, b: [2][@sizeOf(A)]u8 align(@alignOf(A)), c: u32, d: [3]u8 align(8) };
        var e: E = undefined;
        e.a = 2;
        if (@intFromPtr(&e.b) - @intFromPtr(&e.a) != 8) return 1;
        if (@intFromPtr(&e.c) - @intFromPtr(&e.a) != 40) return 3;
        if (@intFromPtr(&e.d) - @intFromPtr(&e.a) != 48) return 4;
        return @sizeOf(E) + e.a;
    }
}.start, 58 };

pub const case_3939 = .{ struct {
    fn assert(ok: bool) void {
        if (!ok) unreachable;
    }
    fn check(p: *align(2) const []u32) usize {
        comptime assert(@TypeOf(&p.ptr) == *align(2) const [*]u32);
        comptime assert(@TypeOf(&p.len) == *align(2) const usize);
        return p.len;
    }
    pub fn start() usize {
        var items: [7]u32 = @splat(11);
        return check(&&items);
    }
}.start, 7 };

pub const case_3940 = .{ struct {
    fn mark(out: *u8) void {
        out.* += 10;
    }
    fn scan(out: *u8, needle: u8) error{Found}!void {
        defer mark(out);
        var a = [_]u8{ 1, 2 };
        a[1] = 3;
        for (a) |n| {
            if (n == needle) return error.Found;
        }
    }
    pub fn start() u8 {
        var out: u8 = 1;
        scan(&out, 2) catch return 0;
        scan(&out, 3) catch return out;
        return 2;
    }
}.start, 21 };

pub const case_3941 = .{ struct {
    const Action = struct {
        pub const Handler = *align(1) const fn (u8) callconv(.c) void;
        pub const Other = *const fn (u32, ?*anyopaque) callconv(.c) void;
        callback: extern union { one: ?Handler, two: ?Other, bits: usize },
        flags: u32,
    };
    const Codes = struct {
        pub const choice: ?Action.Handler = @ptrFromInt(0);
    };
    fn read(a: Action) usize {
        return a.callback.bits + a.flags;
    }
    pub fn start() u8 {
        const a = read(.{ .callback = .{ .one = Codes.choice }, .flags = 4 });
        const b = read(.{ .callback = .{ .two = null }, .flags = 5 });
        return @intCast(a * 7 + b);
    }
}.start, 33 };

pub const case_3942 = .{ struct {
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
        _ = read(false) catch return n;
        return 0;
    }
}.main, 2 };

pub const case_3943 = .{ struct {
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
        return Plan(u16).cost(2);
    }
}.start, 82 };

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

pub const case_3945 = .{ struct {
    const R = struct { n: u32 };
    fn inc(r: R) R {
        return .{ .n = r.n + 131 };
    }
    const U = union(enum) {
        none,
        a: R,
        b: R,
        fn read(self: U) ?R {
            return switch (self) {
                .none => null,
                .a => |v| v,
                .b => |v| inc(v),
            };
        }
    };
    pub fn start() u32 {
        var u: U = undefined;
        u = U{ .a = .{ .n = 13 } };
        const a = u.read() orelse return 1;
        u = U{ .b = .{ .n = 7 } };
        const b = u.read() orelse return 2;
        u = U{ .none = {} };
        const c = u.read() orelse return a.n * 1000 + b.n;
        return c.n;
    }
}.start, 13138 };

pub const case_3946 = .{ struct {
    const n = twice(127);
    fn twice(x: u8) u8 {
        return x + x;
    }
    pub fn start() usize {
        return @sizeOf(@TypeOf(&n));
    }
}.start, 8 };

pub const case_3947 = .{ struct {
    fn lane(comptime V: type) type {
        return @typeInfo(V).vector.child;
    }
    fn pick(mask: anytype, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
        return switch (@typeInfo(@TypeOf(mask))) {
            .vector => @select(lane(@TypeOf(a)), mask, a, b),
            else => unreachable,
        };
    }
    pub fn start() u8 {
        const a: @Vector(3, f32) = .{ 0, -3, 7 };
        const b: @Vector(3, f32) = .{ 2, 4, 6 };
        const folded = comptime pick(a != @as(@Vector(3, f32), @splat(0)), a, b);
        const actual = pick(a != @as(@Vector(3, f32), @splat(0)), a, b);
        if (folded[0] != 2 or folded[1] != -3 or folded[2] != 7) return 1;
        if (@reduce(.Or, actual != folded)) return 2;
        return 42;
    }
}.start, 42 };

pub const case_3948 = .{ struct {
    fn Sized(comptime n: usize) type {
        return struct { data: [n]u8 };
    }
    const Small = Sized(3);
    const Lib = struct {
        const Large = struct { value: u64 };
    };
    fn Select(comptime flag: bool) type {
        return switch (flag) {
            true => Small,
            false => Lib.Large,
        };
    }
    pub fn start() u8 {
        return @sizeOf(Select(true)) * 10 + @sizeOf(Select(false));
    }
}.start, 38 };

pub const case_3949 = .{ struct {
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
        const sink: *Sink = @ptrCast(@alignCast(b.ctx));
        sink.saved = &b.bytes;
    }
}.start, 37 };

pub const case_3950 = .{ struct {
    const F = struct {
        pub const Fp = enum(u8) { none = 255, _ };
        pub const Bucket = [4]Fp;
        fn go(b: []Bucket, i: usize) Fp {
            comptime if (@typeInfo(Bucket).array.len != 4 or @typeInfo(Bucket).array.child != Fp or @typeInfo(Bucket) != .array) unreachable;
            return b[i][@typeInfo(Bucket).array.len - 1];
        }
    };
    pub fn start() u8 {
        var b: [2]F.Bucket = undefined;
        @memset(&b, @splat(.none));
        b[1][3] = @fromBackingInt(42);
        if (F.go(&b, 0) != .none) return 1;
        return @backingInt(F.go(&b, 1));
    }
}.start, 42 };

pub const case_3951 = .{ struct {
    const Value = union(enum) { number: u64, other: u8 };
    fn get(v: *const Value) ?*const Value {
        return v;
    }
    fn read(v: *const Value) usize {
        const u = Unit{ .base = get(v) };
        return if (u.base != null) 38 else 1;
    }
    pub fn start() usize {
        var x: Value = undefined;
        x = .{ .number = 91 };
        return read(&x);
    }
    const Unit = struct { base: ?*const Value };
}.start, 38 };

pub const case_3952 = .{ struct {
    fn List(comptime T: type) type {
        return struct {
            items: []T,
            pub const empty: @This() = .{ .items = &.{} };
        };
    }
    const R = struct { n: u8 };
    const Other = struct { n: u8 };
    const Table = struct { slots: List(?R) };
    fn init() !Table {
        const slots: List(?R) = .empty;
        return .{ .slots = slots };
    }
    pub fn start() u8 {
        const t = init() catch return 1;
        return if (t.slots.items.len == 0) 42 else 2;
    }
}.start, 42 };

pub const case_3953 = .{ struct {
    pub fn start() u32 {
        const S = struct {
            arr: [2]u32 = .{ 3, 4 },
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
}.start, 52 };

pub const case_3954 = .{ struct {
    const Size = union(enum) { full, limit: usize };
    const Options = struct { size: Size };
    const View = struct { bytes: []u8, count: usize };
    fn view(opts: *Options, bytes: []u8) error{Empty}!View {
        return switch (opts.size) {
            .full => .{ .bytes = bytes, .count = bytes.len },
            .limit => |n| .{ .bytes = bytes, .count = n },
        };
    }
    pub fn start() u8 {
        var data = [3]u8{ 9, 17, 25 };
        var opts: Options = .{ .size = .{ .limit = 2 } };
        const a = view(&opts, &data) catch return 1;
        opts.size = .full;
        const b = view(&opts, &data) catch return 2;
        return a.bytes[a.count - 1] + b.bytes[b.count - 1];
    }
}.start, 42 };

pub const case_3955 = .{ struct {
    const D = struct {
        ns: i96,
        pub fn from(x: i64) D {
            return .{ .ns = @as(i96, x) * 0x10000000000000003 };
        }
    };
    const Options = struct { duration: D = .from(21) };
    fn get(opts: Options) u8 {
        return if (opts.duration.ns == 0x15000000000000003f) 42 else 1;
    }
    pub fn start() u8 {
        return get(.{});
    }
}.start, 42 };

pub const case_3956 = .{ struct {
    const E = error{Bad};
    var n: u32 = 0;
    fn put() void {
        n += 1;
    }
    fn f(b: []u32, ids: []const u32) E![]const u32 {
        const c: []const u32 = blk: {
            if (ids.len == 0) break :blk &.{};
            errdefer put();
            for (ids, 0..) |id, i| {
                if (id >= 30) return E.Bad;
                b[i] = id;
            }
            break :blk b[0..ids.len];
        };
        return c;
    }
    pub fn start() u8 {
        var b: [4]u32 = undefined;
        if (f(&b, &.{31})) |_| return 1 else |_| {}
        if ((f(&b, &.{}) catch return 2).len != 0) return 3;
        const c = f(&b, &.{ 20, 21 }) catch return 4;
        return @intCast(c[0] + c[1] + n);
    }
}.start, 42 };

pub const case_3957 = .{ struct {
    const Ns = struct {
        pub const Entry = extern struct { tag: u8, pad: usize };
    };
    const Info = extern struct { entries: [*]Ns.Entry };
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

pub const case_3958 = .{ struct {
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
        return size(Bucket(u8, 4)) + size(Bucket(u8, 21));
    }
}.start, 25 };

pub const case_3959 = .{ struct {
    const View = struct { x: u8 };
    const Owner = struct { count: usize, view: View };
    const Other = struct { count: usize, view: View };
    fn recover(v: *View) u8 {
        const o: *Owner = @alignCast(@fieldParentPtr("view", v));
        return @intCast(o.count + v.x);
    }
    fn forward(v: *View, f: *const fn (*View) u8) u8 {
        return f(v);
    }
    fn run() u8 {
        var o: Owner = .{ .count = 38, .view = .{ .x = 4 } };
        return forward(&o.view, recover);
    }
    pub fn start() u8 {
        return comptime run();
    }
}.start, 42 };

pub const case_3960 = .{ struct {
    fn fill(out: anytype, x: u8) void {
        const info = @typeInfo(@TypeOf(out.*)).@"struct";
        out[0] = x;
        if (info.field_attrs[1].defaultValue(info.field_types[1])) |default| {
            @field(out.*, info.field_names[1]) = default;
        }
    }
    fn make(T: type, x: u8) error{Bad}!T {
        var value: T = undefined;
        fill(&value, x);
        return value;
    }
    pub fn start() u8 {
        const a = make(struct { u8, comptime u8 = 7 }, 20) catch return 1;
        const b = make(struct { u8, comptime u8 = 15 }, a[0]) catch return 2;
        if (!@typeInfo(@TypeOf(b)).@"struct".field_attrs[1].@"comptime") return 3;
        return a[1] + b[0] + b[1];
    }
}.start, 42 };

pub const case_3961 = .{ struct {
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
        if (x == 2) return error.Bad;
        return 9;
    }
}.main, 60 };

pub const case_3962 = .{ struct {
    fn unpack(T: anytype, bits: u8) T {
        return @bitCast(bits);
    }
    noinline fn decode(T: type, bits: u8) T {
        return unpack(T, bits);
    }
    pub fn start() u8 {
        const Op = packed struct {
            flag: bool,
            n: u7,
        };
        const op = decode(Op, 42);
        return op.n;
    }
}.start, 21 };

pub const case_3963 = .{ struct {
    const Rows = [4]V;
    const V = @Vector(3, u16);
    fn rows() Rows {
        return @splat(@splat(5));
    }
    pub fn start() u8 {
        const r = rows();
        return @intCast(r[1][1] + r.len);
    }
}.start, 9 };

pub const case_3964 = .{ struct {
    const Item = struct { name: []const u8 };
    fn seen(comptime T: type, comptime visited: []const type) bool {
        for (visited) |V| if (V == T) return true;
        return false;
    }
    fn check(items: anytype) u8 {
        const S = @TypeOf(items);
        const T = @typeInfo(S).pointer.child;
        if (comptime S == T) return 1;
        if (comptime seen(T, &.{S})) return 2;
        return if (comptime seen(S, &.{ T, S })) 42 else 3;
    }
    fn call(items: []const Item) u8 {
        return check(items);
    }
    pub fn start() u8 {
        return call(&.{});
    }
}.start, 42 };

pub const case_3965 = .{ struct {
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
        const n = work(2) catch 8;
        if (events != 1356) return 0;
        return n;
    }
}.start, 8 };

pub const case_3966 = .{ struct {
    fn other() u32 {
        const r = (struct { a: u32 = 12 }){};
        return r.a;
    }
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

pub const case_3967 = .{ struct {
    const F = enum { a, b };
    fn Opt(comptime flag_arg: @EnumLiteral(), comptime V: type) type {
        return struct {
            value: ?V,
            pub const flag = flag_arg;
        };
    }
    fn Pl(comptime n: u32, comptime V: type) type {
        return struct {
            value: ?V,
            pub const k = n;
        };
    }
    const Info = struct { b: Opt(.b, u32), n: u32 };
    fn make(comptime T: type) T {
        return .{ .b = .{ .value = 2 }, .n = 40 };
    }
    pub fn start() u8 {
        const x = make(Info);
        return @intCast(x.n + x.b.value.?);
    }
}.start, 42 };

pub const case_3968 = .{ struct {
    const Selected = B;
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
}.start, 17 };

pub const case_3969 = .{ struct {
    var context: u8 = 1;
    const Attr = struct { id: u8 };
    var data = [_]Attr{.{ .id = 21 }};
    var initial = [_]Attr{.{ .id = 7 }};
    const Alloc = struct { ctx: *anyopaque };
    const Unit = struct { die: Die };
    const Out = struct {
        n: usize,
        saved: []Attr,
        fn append(out: *Out, a: Alloc, unit: Unit) void {
            _ = a;
            out.saved = unit.die.attrs;
            out.n += unit.die.attrs[0].id;
        }
    };
    pub fn start() usize {
        var out: Out = .{ .n = 0, .saved = &initial };
        scan(&out, .{ .ctx = &context }, &data);
        return out.n + out.saved[0].id;
    }
    fn scan(out: *Out, a: Alloc, input: []Attr) void {
        var buf = [_]Attr{.{ .id = 3 }};
        for (0..2) |_| {
            var die: Die = .{ .tag = 5, .attrs = &buf };
            die.attrs = input;
            const unit: Unit = .{ .die = die };
            out.append(a, unit);
        }
    }
    const Die = struct { tag: u64, attrs: []Attr };
}.start, 63 };

pub const case_3970 = .{ struct {
    const text = "xCZ";
    const end = 3;
    pub fn probe() usize {
        const part = comptime blk: {
            const b = text;
            break :blk b[1..end];
        };
        const a = "!" ++ part;
        const b = part ++ "?";
        return a.len + a[1] + b[b.len - 2];
    }
}.probe, 160 };

pub const case_3971 = .{ struct {
    fn check() u8 {
        const V = @Vector(3, i32);
        var v: V = .{ 1, 0, 0 };
        for ([_]V{ .{ 0, 2, 0 }, .{ 0, 0, 3 } }) |it| v += it;
        const tuple = .{ 4, 5, 6 };
        v += tuple;
        return @intCast(v[0] + 2 * v[1] + 3 * v[2]);
    }
    pub fn start() u8 {
        return check() + comptime check();
    }
}.start, 92 };

pub const case_3972 = .{ struct {
    const Item = struct {
        data: []const u8,
        n: u8,
        fn bump(self: *Item) u8 {
            self.n += 2;
            return self.n;
        }
    };
    const Box = struct { item: ?Item };
    fn Iter(comptime T: type) type {
        return struct {
            ptr: *T,
            fn next(self: *@This()) ?*T {
                return self.ptr;
            }
        };
    }
    fn check(box: *Box) u8 {
        var it: Iter(Box) = .{ .ptr = box };
        while (it.next()) |b| {
            if (b.item) |*item| return item.bump();
            return 1;
        }
        return 0;
    }
    pub fn start() u8 {
        var empty: Box = .{ .item = null };
        if (check(&empty) != 1) return 4;
        var box: Box = .{ .item = .{ .data = "abc", .n = 38 } };
        if (check(&box) != 40) return 3;
        return check(&box);
    }
}.start, 42 };

pub const case_3973 = .{ struct {
    fn first(comptime T: type, rows: []const []const T) T {
        return rows[0][1];
    }
    pub fn start() u32 {
        return first(u32, &[_][]const u32{&[_]u32{ 1, 65537 }});
    }
}.start, 65537 };

pub const case_3974 = .{ struct {
    const Selected = u16;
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
}.start, 17 };

pub const case_3975 = .{ struct {
    const Entry = struct { name: []const u8 };
    inline fn read(comptime rows: anytype) u32 {
        comptime {
            if (rows.len == 0) return 0;
            return rows[1][0][1] + rows[1][1];
        }
    }
    const Set = struct {
        n: u32,
        fn init(list: []const Entry) Set {
            var rows: [list.len]struct { []const u8, u32 } = undefined;
            for (list, &rows, 0..) |entry, *row, i| row.* = .{ entry.name, @intCast(i) };
            return .{ .n = read(rows) };
        }
    };
    const set: Set = .init(&.{ .{ .name = "ab" }, .{ .name = "cd" } });
    pub fn start() u32 {
        return set.n;
    }
}.start, 101 };

pub const case_3976 = .{ struct {
    fn matches(comptime T: type, expected: []const u8) bool {
        const name = @typeName(?T);
        if (name.len != expected.len) return false;
        for (name, expected) |a, b| if (a != b) return false;
        return true;
    }
    pub fn start() u8 {
        if (!matches(u65, "?u65")) return 1;
        if (!matches(i66, "?i66")) return 2;
        if (!matches(u128, "?u128")) return 3;
        return 42;
    }
}.start, 42 };

pub const case_3977 = .{ struct {
    fn same(rows: [][]const u8) [][]const u8 {
        return rows;
    }
    fn publish(dst: [][]const u8, src: [][]const u8) void {
        const out = same(dst);
        const in = same(src);
        out[0] = in[0];
    }
    pub fn main() usize {
        var a = [_][]const u8{"x"};
        var b = [_][]const u8{"yz"};
        publish(&a, &b);
        return a[0].len;
    }
}.main, 2 };

pub const case_3978 = .{ struct {
    fn pick(comptime T: type, n: T, take: bool) u8 {
        var x: ?T = null;
        if (take) x = n;
        if (@TypeOf(x, 2) != ?T or @TypeOf(2, x) != ?T) unreachable;
        if (@TypeOf(null, n) != ?T) unreachable;
        const y = if (take) 2 else x;
        return y orelse 7;
    }
    pub fn start() u8 {
        var state: u8 = 0;
        _ = left: {
            state += 1;
            break :left @as(u8, 0);
        } != right: {
            if (state != 1) unreachable;
            state += 2;
            break :right @as(?u8, 0);
        };
        return state + pick(u8, 9, true) * 10 + pick(u8, 9, false);
    }
}.start, 30 };

pub const case_3979 = .{ struct {
    fn read(p: *u8, ok: bool) error{ Empty, Invalid }!*u8 {
        if (!ok) return error.Invalid;
        return p;
    }
    fn check(result: anytype) u8 {
        if (result) |p| return p.* else |err| return if (err == error.Invalid) 2 else 0;
    }
    pub fn start() u8 {
        var n: u8 = 40;
        const bad = read(&n, false);
        return check(bad) + check(read(&n, true));
    }
}.start, 42 };

pub const case_3980 = .{ struct {
    const A = enum(u8) { ok = 42 };
    const B = enum(u8) { ok = 42 };
    fn pick() ?A {
        return .ok;
    }
    pub fn start() u8 {
        return @backingInt(forward().?);
    }
    fn forward() ?A {
        return pick();
    }
}.start, 42 };

pub const case_3981 = .{ struct {
    const Flavor = enum { first, second };
    const flavor: Flavor = switch (@import("builtin").cpu.arch) {
        .x86_64 => .second,
        else => .first,
    };
    const Header = switch (flavor) {
        .first => extern struct { n: u8 },
        .second => extern struct { a: usize, b: usize },
    };
    inline fn view(comptime T: type, ptr: [*]u8) *T {
        return @ptrCast(@alignCast(ptr));
    }
    fn prepare(area: []u8) void {
        const p = view(Header, area.ptr + 8);
        p.b = 29;
    }
    pub fn start() u8 {
        var bytes: [24]u8 align(8) = @splat(0);
        prepare(&bytes);
        return bytes[16];
    }
}.start, 29 };

pub const case_3982 = .{ struct {
    fn apply(comptime T: type, f: *const fn (T) T, x: T) T {
        return f(x);
    }
    fn inc(x: u8) u8 {
        return x + 1;
    }
    pub fn start() u8 {
        if (apply(u16, wide, 512) != 515) return 1;
        return apply(u8, inc, 41);
    }
    fn wide(x: u16) u16 {
        return x + 3;
    }
}.start, 42 };

pub const case_3983 = .{ struct {
    pub fn start() u32 {
        const e: error{ Z, A } = error.Z;
        const result: u32 = again: switch (e) {
            error.Z => continue :again error.A,
            error.A => 513,
        };
        return result;
    }
}.start, 513 };

pub const case_3984 = .{ struct {
    const E = enum(u8) { a = 1, b = 7 };
    const U = union(enum(u8)) { a, b: u32 = 5 };
    fn ok() void {}
    pub fn start() u8 {
        ok();
        const tag: @EnumLiteral() = .abc;
        _ = @sizeOf(U);
        const len: u8 = @tagName(tag).len;
        return @backingInt(E.b) + len;
    }
}.start, 10 };

pub const case_3985 = .{ struct {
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
        return 17;
    }
}.start, 51 };

pub const case_3986 = .{ struct {
    pub const Node = struct {
        pub const Index = enum(u8) { root, _ };
        pub const Data = union { pair: struct { Index, Index }, byte: u8 };
    };
    pub fn start() usize {
        return @sizeOf(Node.Data) * 100 + @alignOf(Node.Data);
    }
}.start, 301 };

pub const case_3987 = .{ struct {
    pub fn start() u8 {
        const S = struct {
            const n: u8 align(32) linksection(section) = 9;
        };
        return S.n;
    }
    const section = ".rodata";
}.start, 9 };

pub const case_3988 = .{ struct {
    const State = enum(u32) { ready = 42 };
    fn read(p: *const u32) u32 {
        return p.*;
    }
    fn run(comptime T: type, f: *const fn (*const u32) u32, ptr: *align(4) const T) u32 {
        return f(@ptrCast(ptr));
    }
    pub fn start() u32 {
        var b: State = .ready;
        return run(State, read, &b);
    }
}.start, 42 };

pub const case_3989 = .{ struct {
    fn read(n: u16) error{Bad}!u16 {
        if (n == 0) return error.Bad;
        return n;
    }
    fn decode(n: u16, kind: u8) error{Bad}!u32 {
        return switch (kind) {
            0 => 9,
            1 => @as(u32, @bitReverse(try read(n))) + 3,
            else => @as(u32, @byteSwap(try read(n))) + 7,
        };
    }
    pub fn start() u32 {
        if ((decode(0, 0) catch 0) != 9) return 0;
        if ((decode(0, 1) catch 5) != 5) return 1;
        if ((decode(0x4000, 1) catch 0) != 5) return 2;
        return decode(0x2300, 2) catch 0;
    }
}.start, 42 };

pub const case_3990 = .{ struct {
    const Items = struct {
        n: u8,
        const Token = union(enum) { number: u8, other: u16 };
        fn next(self: *Items) ?Token {
            if (self.n == 0) return null;
            return .{ .number = self.n };
        }
    };
    pub fn start() u8 {
        var items: Items = .{ .n = 42 };
        const token = items.next() orelse return 0;
        return token.number;
    }
}.start, 42 };

pub const case_3991 = .{ struct {
    pub fn start() u8 {
        var result: u8 = 0;
        inline for (2..6) |bits| {
            const T = @Int(.unsigned, @intCast(bits));
            result += @bitSizeOf(T);
        }
        return result;
    }
}.start, 14 };

pub const case_3992 = .{ struct {
    const Header = extern struct { skip: usize, tag: u8 };
    fn read(addr: usize) u8 {
        const ptr = @as(?*Header, @ptrFromInt(addr));
        if (ptr) |header| return header.tag;
        return 7;
    }
    pub fn start() u8 {
        var item: Header = .{ .skip = 82, .tag = 35 };
        return read(@intFromPtr(&item)) + read(0);
    }
}.start, 42 };

pub const case_3993 = .{ struct {
    const Row = [2]u64;
    const initial = Row{ 7, 26 };
    fn total() u8 {
        comptime var row = initial;
        row[1] += 9;
        if (initial[1] != 26) return 0;
        return @intCast(row[1] + initial[0]);
    }
    pub fn start() u8 {
        return total();
    }
}.start, 42 };

pub const case_3994 = .{ struct {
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
}.closed_error, 12 };

pub const case_3995 = .{ struct {
    pub fn start() u8 {
        if (read()) |n| return n else |err| switch (err) {
            error.Missing => return 17,
            else => return 1,
        }
    }
    fn read() !u8 {
        return 42;
    }
}.start, 42 };

pub const case_3996 = .{ struct {
    const E = enum(u8) { red = 9, green = 41 };
    var state: E = .green;
    const U = union(enum) { n: u8, stop: noreturn };
    pub fn start() u8 {
        const old = @backingInt(state);
        state = .red;
        const e: E = @fromBackingInt(@intCast(9));
        const v = U{ .n = old };
        const tag = @typeInfo(U).@"union".tag_type.?.n;
        if (tag != .n or e != state) return 0;
        return switch (state) {
            .red => v.n + 1,
            .green => 0,
        };
    }
}.start, 42 };

pub const case_3997 = .{ struct {
    fn empty(comptime R: type, _: anytype) R {
        return .{ .a = @splat(0), .b = @splat(2) };
    }
    fn Box(comptime T: type) type {
        return struct {
            const Pair = struct {
                a: T,
                b: T,
                fn make() error{Bad}!Pair {
                    var p: Pair = empty(Pair, .{});
                    p.a[1] = 40;
                    return p;
                }
            };
        };
    }
    pub fn start() u8 {
        const p = Box([3]u8).Pair.make() catch return 0;
        return p.a[1] + p.b[2];
    }
}.start, 42 };

pub const case_3998 = .{ struct {
    fn f(x: u24) u24 {
        return x -% 1;
    }
    pub fn start() u32 {
        return f(1);
    }
}.start, 0 };

pub const case_3999 = .{ struct {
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
        v.n = bytes[1];
    }
}.start, 42 };

pub const case_4000 = .{ struct {
    fn Item(comptime T: type) type {
        return struct { id: T };
    }
    fn parse(n: u8) !Item(u8) {
        if (n == 0) return error.Empty;
        return .{ .id = n };
    }
    pub fn start() u8 {
        const it = parse(42) catch return 1;
        _ = parse(0) catch return it.id;
        return 2;
    }
}.start, 42 };

pub const case_4001 = .{ struct {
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
        const rows = comptime [_][]const [:0]const u8{ S.names(A), S.names(B) };
        return rows[0][0][1] + rows[1][0][0];
    }
}.start, 218 };

pub const case_4002 = .{ struct {
    const E = enum(u8) {
        low = 5,
        high = 42,
        fn choose(n: usize) E {
            return if (n > 4) .high else .low;
        }
    };
    const Other = enum(u8) { low = 5, high = 42 };
    const selected: E = .choose(9);
    pub fn start() u8 {
        return @backingInt(selected);
    }
}.start, 42 };

pub const case_4003 = .{ struct {
    const R = struct { x: u32 };
    const Link = struct { parent: *R };
    fn pick(a: *R, link: *Link) u32 {
        var r = a;
        r = link.parent;
        r.x += 2;
        return r.x;
    }
    pub fn start() u8 {
        var a: R = .{ .x = 2 };
        var b: R = .{ .x = 18 };
        var link: Link = .{ .parent = &b };
        const n = pick(&a, &link);
        return @intCast(n + a.x + b.x);
    }
}.start, 42 };

pub const case_4004 = .{ struct {
    const U = union(enum) { first, second, bytes: []const u8 };
    fn pick(n: u8) !U {
        const table = .{ .{ 3, U.first }, .{ 7, U.second } };
        inline for (table) |entry| {
            if (n == entry[0]) return entry[1];
        }
        return error.Missing;
    }
    pub fn start() u8 {
        const value = pick(7) catch return 1;
        return if (value == .second) 42 else 2;
    }
}.start, 42 };

pub const case_4005 = .{ struct {
    pub fn start() u32 {
        const U = union(enum) { r: struct { x: u8, y: u32 }, a: [3]u32 };
        var v = U{ .r = .{ .x = 3, .y = 19 } };
        const old = v.r;
        v.r.y = 7;
        var w = U{ .a = undefined };
        w.a[1] = 11;
        const a = w.a;
        w.a[1] = 5;
        if (v.r.y != 7 or w.a[1] != 5 or old.x != 3) return 0;
        return old.y + a[1];
    }
}.start, 30 };

pub const case_4006 = .{ struct {
    pub fn start() u8 {
        return add(&count, step);
    }
    fn add(n: *u8, by: u8) addrspace(.generic) u8 {
        n.* += by;
        return n.*;
    }
    const step: u8 addrspace(.generic) = 7;
    var count: u8 = 3;
}.start, 10 };

pub const case_4007 = .{ struct {
    fn visits(x: i193) u8 {
        var n: u8 = 0;
        again: switch (x) {
            -0x10000000000000000000000000000000000000001...-0xffffffffffffffffffffffffffffffffffffffff, -1...0 => |v| {
                n += 1;
                continue :again v + 1;
            },
            else => {},
        }
        return n;
    }
    pub fn start() u8 {
        return visits(-0x10000000000000000000000000000000000000001) * 10 + visits(-1);
    }
}.start, 32 };

pub const case_4008 = .{ struct {
    const Elem = struct { a: u8, b: u32, c: u16 align(4), d: u64 };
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
}.start, 42 };

pub const case_4009 = .{ struct {
    fn shift(x: u5, n: usize, left: bool) u5 {
        const count = valid: switch (@typeInfo(u5)) {
            .int => |info| {
                if (n < info.bits) break :valid @as(u3, @intCast(n));
                if (info.signedness == .unsigned) return 0;
                return x >> (info.bits - 1);
            },
            else => unreachable,
        };
        return if (left) x << count else x >> count;
    }
    fn rotate(x: u5, n: usize) u5 {
        const r = @mod(n, 5);
        return shift(x, r, true) | shift(x, 5 - r, false);
    }
    pub fn start() u8 {
        if (rotate(19, 4294967297) != 14 or rotate(19, 0) != 19) return 1;
        if (shift(19, 256, true) != 0) return 2;
        if (comptime rotate(19, 5) != 19) return 3;
        return 42;
    }
}.start, 42 };

pub const case_4010 = .{ struct {
    fn next(p: *u8) u32 {
        p.* += 1;
        return 0xf1ab2300 | @as(u32, p.*);
    }
    pub fn start() u8 {
        var n: u8 = 6;
        const a: [4]u8 = @bitCast(next(&n));
        var b: [4]u8 = a;
        var c: [4]u8 = @bitCast(next(&n));
        if (n != 8 or b[0] != 7 or c[0] != 8) return 1;
        b[1] = 0;
        c[0] = 0;
        if (a[0] != 7 or a[1] != 0x23 or a[2] != 0xab or a[3] != 0xf1) return 2;
        const odd: [3]u8 = @bitCast(@as(i24, -4660));
        if (odd[0] != 0xcc or odd[1] != 0xed or odd[2] != 0xff) return 3;
        const f: [4]u8 = @bitCast(@as(f32, -1.5));
        if (f[2] != 0xc0 or f[3] != 0xbf) return 4;
        return 42;
    }
}.start, 42 };

pub const case_4011 = .{ struct {
    const U = union(enum) { n: u32, bytes: []const u8 };
    const R = struct { u: U };
    const answer: R = .{ .u = .{ .n = 42 } };
    fn use(r: R) u8 {
        return @intCast(r.u.n);
    }
    pub fn start() u8 {
        return use(answer);
    }
}.start, 42 };

pub const case_4012 = .{ struct {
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
        const base = Item.make(12) catch unreachable;
        fn read(item: Input) u8 {
            return base.add(item);
        }
    };
    pub fn start() u8 {
        return Store.read(.{ .n = 5 });
    }
    const Input = Item;
}.start, 17 };

pub const case_4013 = .{ struct {
    const Column = struct { x: u32 };
    fn row(cols: []Column, first: usize, n: usize) []Column {
        if (n == 0) return &.{};
        return cols[first..][0..n];
    }
    pub fn start() u32 {
        var items = [_]Column{ .{ .x = 4 }, .{ .x = 11 }, .{ .x = 9 } };
        const tail = row(&items, 1, 2);
        tail[0].x += 7;
        return items[1].x + @as(u32, @intCast(tail.len + row(&items, 9, 0).len));
    }
}.start, 20 };

pub const case_4014 = .{ struct {
    const R = struct {
        a: u8,
        fn read(n: *u8) !u8 {
            var r: anyerror!@This() = error.No;
            r = .{ .a = next(n) };
            const first = try r;
            r = @This(){ .a = next(n) };
            return first.a * 10 + (try r).a;
        }
    };
    fn next(n: *u8) u8 {
        n.* += 1;
        return n.*;
    }
    pub fn start() u8 {
        var n: u8 = 0;
        const v = R.read(&n) catch return 99;
        return v + n;
    }
}.start, 14 };

pub const case_4015 = .{ struct {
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
        var h = box.b.*;
        bind(&box.b, &h);
        const out: *Box = @ptrFromInt(addr);
        copy(&out.a, &box.b);
        return 42;
    }
    pub fn start() u32 {
        var words: [2]usize = undefined;
        return save(@intFromPtr(&words));
    }
}.start, 42 };

pub const case_4016 = .{ struct {
    fn List(T: type) type {
        return struct {
            items: []T,
            pub const empty: @This() = .{ .items = &.{} };
        };
    }
    const Fiber = struct { id: u32 };
    const Pool = struct { fibers: List(*Fiber), tag: u8 };
    pub fn start() u8 {
        const pool: Pool = .{ .fibers = .empty, .tag = 43 };
        return pool.tag;
    }
}.start, 43 };

pub const case_4017 = .{ struct {
    const Item = struct { choice: Choice };
    fn read(item: Item) u8 {
        if (item.choice != .small) return 0;
        return item.choice.small;
    }
    pub fn start() u8 {
        return read(Item{ .choice = .{ .small = 41 } });
    }
    const Choice = union(enum) { small: u8, other: u8 };
}.start, 41 };

pub const case_4018 = .{ struct {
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
}.wideLater, 52 };

pub const case_4019 = .{ struct {
    const Loc = struct { file: []const u8, line: u32 };
    const Frame = struct { file: []const u8, line: u32 };
    fn dup(f: []const u8, ok: bool) error{Bad}![]const u8 {
        if (!ok) return error.Bad;
        return f[1..];
    }
    fn first(frames: []const Frame, ok: bool) ?Loc {
        for (frames) |f| {
            if (f.line == 0) continue;
            const file = dup(f.file, ok) catch return null;
            return .{ .file = file, .line = f.line };
        }
        return null;
    }
    pub fn start() u8 {
        const frames = [_]Frame{ .{ .file = "x", .line = 0 }, .{ .file = "abc", .line = 40 }, .{ .file = "z", .line = 9 } };
        if (first(&frames, false) != null or first(frames[0..1], true) != null) return 1;
        const loc = first(&frames, true) orelse return 2;
        return @intCast(loc.line + loc.file.len);
    }
}.start, 42 };

pub const case_4020 = .{ struct {
    const Entry = struct { n: u8 };
    const Other = struct { n: u8 };
    fn List(comptime T: type) type {
        return struct {
            items: []T,
            const empty: @This() = .{ .items = &.{} };
            fn read(self: *@This(), item: T) u8 {
                return item.n + @as(u8, @intCast(self.items.len));
            }
        };
    }
    pub fn start() u8 {
        var list: List(*const Entry) = .empty;
        const e: Entry = .{ .n = 42 };
        return list.read(&e);
    }
}.start, 42 };

pub const case_4021 = .{ struct {
    const Token = union(enum) { text: []const u8, owned: []u8, end };
    fn read(t: Token) u8 {
        return switch (t) {
            .owned, .text => |bytes| bytes[0],
            .end => 0,
        };
    }
    fn reverse(t: Token) u8 {
        return switch (t) {
            .text, .owned => |bytes| bytes[1],
            .end => 0,
        };
    }
    pub fn start() u8 {
        var buf = [_]u8{ 3, 5 };
        const a: Token = .{ .owned = &buf };
        const b: Token = .{ .text = &.{ 13, 21 } };
        return read(a) + read(b) + reverse(a) + reverse(b);
    }
}.start, 42 };

pub const case_4022 = .{ struct {
    const R = struct { n: u8 };
    const S = struct { n: u8 };
    fn get() R {
        return R{ .n = 9 };
    }
    fn wrap() R {
        return get();
    }
    pub fn main() u8 {
        return wrap().n;
    }
}.main, 9 };

pub const case_4023 = .{ struct {
    const R = struct {
        x: usize,
        fn get() *R {
            calls += 1;
            return @ptrCast(&word);
        }
    };
    var word: usize = 13;
    var calls: usize = 0;
    fn add(p: *R) void {
        p.x += 5;
    }
    pub fn start() usize {
        R.get().x = 21;
        R.get().x += 6;
        const p = R.get();
        add(p);
        add(R.get());
        return calls * 100 + word;
    }
}.start, 437 };

pub const case_4024 = .{ struct {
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
    pub fn probe() u8 {
        return conv(A{ .x = 42 }).x;
    }
}.probe, 42 };

pub const case_4025 = .{ struct {
    const P = packed struct(u16) {
        value: u15,
        flag: bool,
        fn int(p: P) u16 {
            return @bitCast(p);
        }
    };
    const Table = struct { entries: [2]P };
    fn set(t: *Table, i: usize, mask: u16) void {
        t.entries[i] = @bitCast(t.entries[i].int() | mask);
    }
    pub fn probe() u16 {
        var t: Table = undefined;
        const first: P = .{ .value = 5, .flag = false };
        const second: P = .{ .value = 37, .flag = false };
        t.entries[0] = first;
        t.entries[1] = second;
        set(&t, 1, 0x8000);
        return t.entries[1].int() + t.entries[0].value;
    }
}.probe, 32810 };

pub const case_4026 = .{ struct {
    const Sink = struct {
        const Failure = error{Closed};
    };
    const Writer = struct {
        comptime {
            if (@sizeOf(u32) != 4) @compileError("size");
        }
        const Failure = Sink.Failure;
        fn write(ok: bool) Failure!u8 {
            return if (ok) 39 else error.Closed;
        }
    };
    pub fn start() u8 {
        return (Writer.write(true) catch 0) + (Writer.write(false) catch 2);
    }
}.start, 41 };

pub const case_4027 = .{ struct {
    const T = union(enum) { x: u8, y: void };
    const State = struct {
        item: ?T = null,
        fn pop(self: *State) ?T {
            if (self.item) |t| {
                self.item = null;
                return t;
            }
            return null;
        }
        fn put(self: *State, t: T) void {
            self.item = t;
        }
    };
    pub fn start() u8 {
        var s = State{};
        s.put(.{ .x = 42 });
        const item = s.pop() orelse return 1;
        if (s.pop() != null) return 2;
        return item.x;
    }
}.start, 42 };

pub const case_4028 = .{ struct {
    const State = union(enum) { empty, value: u32, other: u32 };
    pub fn start() u32 {
        var cur: State = .{ .value = 5 };
        var total: u32 = 0;
        var i: u32 = 0;
        while (i < 5) : (i += 1) {
            const next: State = switch (i) {
                0, 1, 2 => if (i == 1)
                    continue
                else switch (cur) {
                    .value => |v| .{ .other = v + 10 },
                    .other => |v| .{ .value = v + 7 },
                    else => .empty,
                },
                3 => .{ .other = 5 },
                else => .empty,
            };
            cur = next;
            total += switch (cur) {
                .value, .other => |v| v,
                .empty => 0,
            };
        }
        return total;
    }
}.start, 42 };

pub const case_4029 = .{ struct {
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
        const S = union(enum(i16)) { a, b };
        return if (storage(S) == i16) 42 else if (storage(S) == u16) 7 else 0;
    }
}.start, 42 };

pub const case_4030 = .{ struct {
    fn narrow(x: error{ A, B, Z }!u32) error{ Z, B }!u32 {
        return @errorCast(x);
    }
    fn observe(x: anytype) u32 {
        if (x) |payload| return payload else |err| return if (err == error.B) 41 else 42;
    }
    pub fn start() u32 {
        return observe(comptime narrow(0));
    }
}.start, 0 };

pub const case_4031 = .{ struct {
    const k = 17;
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
}.main, 139 };

pub const case_4032 = .{ struct {
    var trace: u32 = 0;
    fn read(n: u8) error{ Canceled, WouldBlock, Other }!void {
        trace = trace * 10 + 1;
        if (n == 1) return error.Canceled;
        if (n == 2) return error.WouldBlock;
        if (n == 3) return error.Other;
    }
    const Output = struct { value: u8 };
    fn probe(n: u8) error{Canceled}!Output {
        const value = o: {
            defer trace = trace * 10 + 2;
            read(n) catch |err| switch (err) {
                error.Canceled => |e| return e,
                error.WouldBlock => unreachable,
                else => |e| {
                    trace = trace * 10 + @intFromBool(e == error.Other);
                    break :o @as(u8, 37);
                },
            };
            trace = trace * 10 + 4;
            break :o @as(u8, 11);
        };
        return .{ .value = value };
    }
    pub fn start() u8 {
        trace = 0;
        const ok = probe(0) catch return 1;
        if (ok.value != 11 or trace != 142) return 2;
        trace = 0;
        if (probe(1)) |_| return 3 else |e| {
            if (e != error.Canceled or trace != 12) return 4;
        }
        trace = 0;
        const other = probe(3) catch return 5;
        if (other.value != 37 or trace != 112) return 6;
        return 42;
    }
}.start, 42 };

pub const case_4033 = .{ struct {
    const E = enum(u32) { a, b, _ };
    inline fn rows(comptime T: type, bytes: [*]align(8) u8, n: usize) error{Empty}![]align(@alignOf(T)) T {
        if (n == 0) return error.Empty;
        const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        return ptr[0..n];
    }
    pub fn start() u8 {
        var data: [32]u8 align(8) = undefined;
        const r = rows([]E, &data, 2) catch return 2;
        var items: [2]E = .{ .a, .a };
        r[1] = &items;
        r[1][0] = .b;
        return if (items[0] == .b) 42 else 4;
    }
}.start, 42 };

pub const case_4034 = .{ struct {
    fn Cell(comptime bits: usize) type {
        return packed struct {
            x: @Int(.unsigned, bits),
            const Self = @This();
            pub fn init() Self {
                return .{ .x = 2 };
            }
            pub fn read(self: Self) u8 {
                return self.x;
            }
            pub fn box(self: Self) Box {
                return @unionInit(Box, "b", self);
            }
        };
    }
    const A = Cell(4);
    const B = Cell(2);
    const Box = union(enum) { b: B, a: A };
    const Kind = enum { many, small };
    const Span = union(Kind) { many: []A, small: u8 };
    fn make(n: u8) Span {
        return .{ .small = n };
    }
    fn zero(comptime T: type) T {
        var v: T = undefined;
        v.x = 0;
        return v;
    }
    fn Buffer(comptime T: type) type {
        comptime if (@bitSizeOf(T) >= 8) @compileError("too wide");
        return struct {
            pub fn width() u8 {
                const U = @typeInfo(T).@"struct".backing_integer.?;
                return @bitSizeOf(U);
            }
            pub fn bits(x: T) u8 {
                const U = @typeInfo(T).@"struct".backing_integer.?;
                return @as(U, @bitCast(x));
            }
            pub fn read(x: ?T) u8 {
                if (x) |v| return v.x;
                return 1;
            }
            pub fn elementBits(buf: []T) u8 {
                @memset(buf, T.init());
                if (buf.len != 0) {
                    var cells: [2]T = @splat(T.init());
                    cells[0] = buf[0];
                    return cells[0].x;
                }
                const U = @typeInfo(@TypeOf(buf)).pointer.child;
                return @bitSizeOf(U);
            }
            fn get() T {
                const U = @typeInfo(T).@"struct".backing_integer.?;
                return @as(T, @bitCast(@as(U, 2)));
            }
            pub fn initial() u8 {
                if (T.init().read() != 2) return 0;
                if (T.read(T.init()) != 2) return 0;
                if (T.init().box().b.x != 2) return 0;
                var cells: [2]T = @splat(zero(T));
                cells[1] = get();
                return bits(cells[0]) + bits(cells[1]);
            }
        };
    }
    pub fn start() u8 {
        if (Buffer(A).read(.{ .x = 13 }) + Buffer(B).read(null) != 14) return 0;
        if (Buffer(A).bits(.{ .x = 10 }) + Buffer(B).bits(.{ .x = 3 }) != 13) return 0;
        const v: B = .{ .x = 1 };
        if (v.box().b.x != 1) return 0;
        if (Buffer(B).initial() != 2) return 0;
        if (Buffer(B).elementBits(&.{}) != 2) return 0;
        return make(Buffer(A).width() * 10 + Buffer(B).width()).small;
    }
}.start, 42 };

pub const case_4035 = .{ struct {
    fn score(x: anytype) u8 {
        return x - 1;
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
}.start, 14 };

pub const case_4036 = .{ struct {
    fn total() usize {
        @setEvalBranchQuota(50000);
        var i: usize = 0;
        var n: usize = 0;
        while (i < 40000) : (i += 1) {
            if (i % 2 == 0) n += 2;
        }
        return n;
    }
    const sum = total();
    pub fn start() usize {
        return sum;
    }
}.start, 40000 };

pub const case_4037 = .{ struct {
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
        return struct { items: []const T, index: usize = 0 };
    }
}.start, 97 };

pub const case_4038 = .{ struct {
    var saved: usize = 0;
    const Pool = extern struct {
        next: ?*Pool,
        comptime {
            if (@sizeOf(Pool) != 8) @compileError("bad size");
        }
        fn addr(p: *Pool) usize {
            p.next = p;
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
}.start, 2 };

pub const case_4039 = .{ struct {
    const Item = struct { n: u8 };
    const Pair = struct { second: *Item, first: *Item };
    fn pair(a: ?*Item, b: ?*Item) error{ First, Second }!Pair {
        return .{
            .first = a orelse return error.First,
            .second = b orelse return error.Second,
        };
    }
    pub fn start() u8 {
        var a = Item{ .n = 6 };
        var b = Item{ .n = 30 };
        if (pair(null, null)) |_| return 1 else |err| if (err != error.First) return 2;
        if (pair(null, &b)) |_| return 3 else |err| if (err != error.First) return 4;
        if (pair(&a, null)) |_| return 5 else |err| if (err != error.Second) return 6;
        const p = pair(&a, &b) catch return 7;
        return p.first.n * 2 + p.second.n;
    }
}.start, 42 };

pub const case_4040 = .{ struct {
    fn read() u8 {
        var row = [2]u8{ 5, 7 };
        var rows: [3][2]u8 = @splat(row);
        row[0] = 1;
        rows[0][1] = 2;
        return rows[1][0] * 10 + rows[2][1];
    }
    pub fn main() u8 {
        return read() + comptime read();
    }
}.main, 114 };

pub const case_4041 = .{ struct {
    fn copy(start: usize, end: usize, src: []const u8, dst: []u8) void {
        for (start..end, src, 7.., dst) |i, x, j, *y| {
            if (x == 'b') continue;
            if (x == 'd') break;
            y.* = @intCast(i + 2 * j + x);
        }
    }
    pub fn main() u8 {
        var buf = [_]u8{ 1, 2, 3, 4 };
        copy(3, 7, "abcd", &buf);
        return buf[0] + buf[1] + buf[2] + buf[3];
    }
}.main, 242 };

pub const case_4042 = .{ struct {
    fn Access(comptime Fields: type) type {
        return struct {
            const Key = enum { flag, number };
            fn Field(comptime key: Key) type {
                return @typeInfo(Fields).@"struct".field_types[@backingInt(key)];
            }
            pub fn ptr(p: [*]align(@alignOf(Fields)) u8, comptime key: Key) *Field(key) {
                return @ptrCast(@alignCast(p));
            }
            pub fn read(p: [*]align(@alignOf(Fields)) const u8, comptime key: Key) *const Field(key) {
                return @ptrCast(@alignCast(p));
            }
        };
    }
    pub fn probe() u8 {
        const A = Access(struct { flag: bool, number: u32 });
        var bytes: [8]u8 align(4) = undefined;
        A.ptr(&bytes, .flag).* = true;
        const number: *u32 = A.ptr(bytes[4..], .number);
        number.* = 0x12345629;
        const flag: *const bool = A.read(&bytes, .flag);
        return @as(u8, @truncate(number.*)) + @intFromBool(flag.*);
    }
}.probe, 42 };

pub const case_4043 = .{ struct {
    fn fail() noreturn {
        unreachable;
    }
    fn work(n: u8) !void {
        const name = switch (n) {
            1 => "native",
            2 => "other!",
            else => return fail(),
        };
        if (name[0] != 'n') return error.Other;
    }
    pub fn start() u8 {
        work(1) catch return 0;
        work(2) catch return 42;
        return 1;
    }
}.start, 42 };

pub const case_4044 = .{ struct {
    const S = struct { n: usize };
    const R = struct { p: *const usize = undefined };
    pub fn start() u8 {
        var r = R{};
        var x = S{ .n = 41 };
        link(&x, &r);
        x.n += 1;
        return @intCast(r.p.*);
    }
    fn link(x: *S, r: *R) void {
        r.p = &x.n;
    }
}.start, 42 };

pub const case_4045 = .{ struct {
    var count: u32 = 0;
    fn tick() void {
        count += 1;
    }
    fn fail() error{End}!void {
        count += 10;
        return error.End;
    }
    pub fn start() u32 {
        _ = @as(error{End}!void, tick()) catch {
            count += 100;
        };
        _ = @as(error{ Other, End }!void, fail()) catch {
            count += 1000;
        };
        return count;
    }
}.start, 1011 };

pub const case_4046 = .{ struct {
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
}.conditionFalse, 3 };

pub const case_4047 = .{ struct {
    fn get(n: u8) error{ Stop, Fail }!u8 {
        if (n == 1) return error.Stop;
        if (n == 2) return error.Fail;
        return n;
    }
    fn run(n: u8, p: *u8) !void {
        const status = outer: {
            p.* += get(n) catch |err| switch (err) {
                error.Stop => |e| return e,
                else => |e| {
                    break :outer e;
                },
            };
            if (n == 3) return error.Stop;
            p.* += get(n - 2) catch |err| switch (err) {
                error.Stop => |e| return e,
                else => |e| {
                    break :outer e;
                },
            };
            p.* += n;
        };
        p.* += 2;
        try status;
    }
    pub fn start() u8 {
        var n: u8 = 0;
        run(2, &n) catch |e| {
            if (e != error.Fail) return 0;
        };
        run(3, &n) catch |e| {
            if (e != error.Stop) return 0;
        };
        run(4, &n) catch |e| {
            if (e != error.Fail) return 0;
        };
        run(10, &n) catch return 0;
        return n;
    }
}.start, 41 };

pub const case_4048 = .{ struct {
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
        return check(0);
    }
}.run, 23 };

pub const case_4049 = .{ struct {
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
        return port(@alignCast(@fieldParentPtr("addr", p)));
    }
    fn port(u: *const U) u16 {
        return u.addr.port;
    }
}.main, 43 };

pub const case_4050 = .{ struct {
    fn Cell(comptime bias: u8) type {
        return struct {
            n: u8,
            fn init(a: [2]u8, b: [3]u8) @This() {
                return .{ .n = a[1] + b[2] + bias };
            }
        };
    }
    fn Model(comptime bias: u8) type {
        return struct {
            const State = Cell(bias);
            const width = 2;
            const height = 3;
        };
    }
    fn Table(comptime T: type) type {
        return struct {
            const Self = @This();
            const cols = T.width;
            const rows = T.height;
            state: T.State,
            fn both(a: *const [cols]u8, b: *const [rows]u8) Self {
                return .{ .state = T.State.init(a.*, b.*) };
            }
            fn one(a: *const [cols]u8) Self {
                return .{ .state = .init(a.*, @splat(0)) };
            }
        };
    }
    const A = Model(1);
    const B = Model(4);
    const First = Table(A);
    const Second = Table(B);
    pub fn start() u8 {
        const a = [2]u8{ 9, 5 };
        const b = [3]u8{ 0, 1, 7 };
        return First.both(&a, &b).state.n + Second.one(&a).state.n;
    }
}.start, 22 };

pub const case_4051 = .{ struct {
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

pub const case_4052 = .{ struct {
    fn notify(n: u8) !void {
        if (n == 1) return error.First;
        if (n == 2) return error.Second;
    }
    fn Result(comptime f: anytype) type {
        return @typeInfo(@TypeOf(f)).@"fn".return_type.?;
    }
    fn invoke(comptime f: anytype, n: u8) Result(f) {
        return f(n);
    }
    pub fn start() u8 {
        invoke(notify, 0) catch return 1;
        if (invoke(notify, 1)) |_| return 2 else |e| if (e != error.First) return 3;
        if (invoke(notify, 2)) |_| return 4 else |e| if (e != error.Second) return 5;
        return 42;
    }
}.start, 42 };

pub const case_4053 = .{ struct {
    const Limits = struct {
        fn limit(comptime T: type) comptime_int {
            return (1 << @bitSizeOf(T)) - 3;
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
}.start, 253 };

pub const case_4054 = .{ struct {
    fn Table(comptime I: type) type {
        return struct {
            const data = blk: {
                var values: [4]I = undefined;
                for (&values, 0..) |*entry, i| {
                    var x: I = i;
                    x = (x << 73) | (x + 7);
                    entry.* = x;
                }
                break :blk values;
            };
            pub fn get(i: usize) I {
                return data[i];
            }
        };
    }
    const T = Table(u82);
    pub fn start() u8 {
        return @truncate((T.get(3) >> 73) + T.get(1));
    }
}.start, 11 };

pub const case_4055 = .{ struct {
    const Loc = struct { start: u32, end: u32 };
    const Stack = struct {
        count: u32 = 0,
        ctx: union(enum) { empty, value: Loc } = .empty,
        fn peek(self: *Stack) *Stack {
            self.count += 1;
            return self;
        }
    };
    fn append(loc: Loc, n: u32) Loc {
        return .{ .start = loc.start, .end = loc.end + n };
    }
    pub fn start() u32 {
        var stack: Stack = .{};
        var i: u32 = 0;
        while (i < 4) : (i += 1) {
            defer switch (stack.peek().ctx) {
                .value => |*v| v.* = append(v.*, i),
                else => {},
            };
            if (i == 1) stack.ctx = .{ .value = .{ .start = 3, .end = 36 } };
            if (i == 2) continue;
        }
        if (stack.count != 4) return 1;
        return stack.ctx.value.end;
    }
}.start, 42 };

pub const case_4056 = .{ struct {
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
        return check(4);
    }
}.start, 77 };

pub const case_4057 = .{ struct {
    fn read(i: usize) usize {
        const names = [_]*const [3:0]u8{ "one", "t\x77o", "cat" };
        const name = names[i];
        return names.len + name.len + name[1] + name[3] + names[2][2];
    }
    pub fn main() usize {
        return read(1);
    }
}.main, 241 };

pub const case_4058 = .{ struct {
    const Index = extern struct { module: usize, offset: usize };
    var area = Index{ .module = 1, .offset = 29 };
    noinline fn base() usize {
        return 0x1000;
    }
    fn locate(ti: *const Index) callconv(.c) *anyopaque {
        const block = base() -% area.offset;
        return @ptrFromInt(block +% 3 +% ti.offset);
    }
    pub fn start() u8 {
        const ti = Index{ .module = 1, .offset = 68 };
        return @truncate(@intFromPtr(locate(&ti)));
    }
}.start, 42 };

pub const case_4059 = .{ struct {
    const Meta = struct { code: u8 = 38 };
    const Kind = enum { first, second };
    fn Item(comptime T: type) type {
        return struct { id: T, meta: Meta = Meta{}, kind: Kind = .second };
    }
    pub fn start() u8 {
        const it = Item(u8){ .id = 4 };
        if (it.kind != .second) return 1;
        return it.meta.code + it.id;
    }
}.start, 42 };

pub const case_4060 = .{ struct {
    fn probe() u8 {
        const Item = struct { a: u32, b: u8 };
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

pub const case_4061 = .{ struct {
    const View = struct { bytes: []const u8 };
    const Box = struct { view: View };
    inline fn write(out: *Box, input: []const u8) void {
        var scratch = [_]u8{ 7, 9 };
        out.* = .{ .view = choose(&scratch, input) };
    }
    pub fn start() u8 {
        var box: Box = undefined;
        write(&box, "a*");
        return box.view.bytes[1];
    }
    fn choose(_: []const u8, input: []const u8) View {
        return .{ .bytes = input };
    }
}.start, 42 };

pub const case_4062 = .{ struct {
    fn matrix(x: f32) [2][3]f32 {
        return .{ .{ 1, -x, 3 }, .{ 4, 5, x } };
    }
    fn apply(m: [2][3]f32) f32 {
        return m[1][2] - m[0][1] + m[1][0];
    }
    pub fn start() u8 {
        return @intFromFloat(apply(matrix(19)));
    }
}.start, 42 };

pub const case_4063 = .{ struct {
    const Row = struct { n: u8 };
    fn make(n: u8) !Row {
        if (n == 1) return error.Bad;
        return .{ .n = n };
    }
    inline fn read(x: ?u8) !u8 {
        const row = out: {
            const n = x orelse break :out null;
            if (n == 0) return error.Invalid;
            break :out try make(n);
        };
        if (row) |r| return r.n;
        return 2;
    }
    fn run(x: ?u8) u8 {
        return read(x) catch 1;
    }
    pub fn start() u8 {
        return run(38) + run(null) + run(0) + run(1);
    }
}.start, 42 };

pub const case_4064 = .{ struct {
    const E = enum(u6) {
        small = 1,
        large = 4,
        _,
        pub fn bytes(a: E) usize {
            return @as(usize, 1) << @backingInt(a);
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
}.start, 39 };

pub const case_4065 = .{ struct {
    pub fn start() usize {
        comptime var T: type = undefined;
        const p = &T;
        comptime {
            var U: type = i32;
            const alias = &U;
            if (@TypeOf(alias) != *type or @TypeOf(p.*) != type) @compileError("shape");
            alias.* = f32;
            if (U != f32 or *U != *f32) @compileError("store");
            p.* = U;
        }
        return @sizeOf(T);
    }
}.start, 4 };

pub const case_4066 = .{ struct {
    fn f(x: u129) u32 {
        return @truncate(x);
    }
    pub fn start() u32 {
        return f(1);
    }
}.start, 1 };

pub const case_4067 = .{ struct {
    const R = struct { items: []u32, mark: usize };
    pub fn start() usize {
        var x = [_]u32{ 3, 7 };
        var y = [_]u32{11};
        var a = R{ .items = &x, .mark = 13 };
        var b = R{ .items = &y, .mark = 17 };
        swap(R, &a, &b);
        if (a.mark != 17 or b.mark != 13 or a.items.len != 1 or b.items.len != 2) return 1;
        a.items[0] += 1;
        b.items[1] += 2;
        return y[0] * 10 + x[1];
    }
    fn swap(comptime T: type, a: *T, b: *T) void {
        const left: []align(@alignOf(T)) u8 = @ptrCast(a);
        const right: []align(@alignOf(T)) u8 = @ptrCast(b);
        for (left, right) |*l, *r| {
            const tmp = l.*;
            l.* = r.*;
            r.* = tmp;
        }
    }
}.start, 129 };

pub const case_4068 = .{ struct {
    fn check(x: u65) u8 {
        const n, const carry = @addWithOverflow(x, 2);
        if (n != 1 or carry != 1) return 1;
        var p = @shlWithOverflow(x, 1);
        p[0] -%= 1;
        if (p[1] != 1) return 2;
        p[1] ^= 1;
        if (p[0] != 36893488147419103229 or p[1] != 0) return 3;
        p = @addWithOverflow(p[0], 4);
        if (p[0] != 1 or p[1] != 1) return 4;
        return 42;
    }
    pub fn start() u8 {
        return check(36893488147419103231);
    }
}.start, 42 };

pub const case_4069 = .{ struct {
    var data: [2]u8 = undefined;
    fn bytes(p: *u16) *[2]u8 {
        return @ptrCast(p);
    }
    fn full(b: []u8) void {
        @memset(b, 0xaa);
    }
    pub fn start() u16 {
        var x: u16 = undefined;
        full(bytes(&x));
        return x;
    }
}.start, 43690 };

pub const case_4070 = .{ struct {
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

pub const case_4071 = .{ struct {
    fn read(bytes: [*:0]const u8) u8 {
        return bytes[1];
    }
    fn inspect(p: anytype) u8 {
        if (@TypeOf(p) == ?*u8) {
            const x = p orelse return 1;
            x.* += 2;
            return x.*;
        }
        if (@typeInfo(@TypeOf(p)) != .optional) unreachable;
        const bytes = p orelse return 3;
        return read(bytes);
    }
    fn forward(args: anytype) u8 {
        return inspect(@field(args, "0"));
    }
    pub fn start() u8 {
        var n: u8 = 4;
        var a: ?*u8 = &n;
        var b: ?[*:0]const u8 = "a ";
        const x = forward(.{a});
        const y = forward(.{b});
        a = null;
        b = null;
        if (n != 6) return 0;
        return x + y + forward(.{a}) + forward(.{b});
    }
}.start, 42 };

pub const case_4072 = .{ struct {
    const U = union(enum) {
        n: u8,
        other: *const u8,
        inline fn init(x: ?*const u8) U {
            if (x) |ptr| return .{ .other = ptr };
            return .{ .n = 42 };
        }
    };
    pub fn start() u8 {
        var x: U = .init(null);
        x.n += 1;
        return x.n;
    }
}.start, 43 };

pub const case_4073 = .{ struct {
    const Options = struct { context: *anyopaque, source: []const u8 };
    const Value = union { text: []const u8 };
    fn read(T: type, options: Options) error{Empty}!T {
        if (options.source.len == 0) return error.Empty;
        return .{ .text = options.source };
    }
    fn run() !u8 {
        var n: u8 = 1;
        var bytes = [_]u8{ 3, 42 };
        const value = try read(Value, .{ .context = &n, .source = &bytes });
        return value.text[1];
    }
    pub fn start() u8 {
        return run() catch 0;
    }
}.start, 42 };

pub const case_4074 = .{ struct {
    const enabled = true;
    fn Storage(comptime n: usize) type {
        return if (enabled) [n + 1]u16 else void;
    }
    fn Table(comptime n: usize) type {
        return struct { data: Storage(n) };
    }
    pub fn start() u8 {
        return @sizeOf(Table(20));
    }
}.start, 42 };

pub const case_4075 = .{ struct {
    const E = enum(u32) { none = 1, a = 3, b = 5, c = 9 };
    fn read(x: u8) u8 {
        const a: E, const b: E = pair: {
            if (x == 0) break :pair .{ .none, .none };
            inner: {
                if (x == 1) break :inner;
                if (x != 2) {
                    if (x == 3) {
                        break :pair .{ .a, .c };
                    } else {
                        break :pair .{ .b, .c };
                    }
                }
            }
            if (x > 2) unreachable;
            break :pair .{ .a, .b };
        };
        return @intCast(@backingInt(a) + @backingInt(b));
    }
    pub fn start() u8 {
        return read(0) + read(1) + read(2) + read(3) + read(4);
    }
}.start, 44 };

pub const case_4076 = .{ struct {
    const E = enum { a, b };
    fn read(comptime T: type, n: u8) !T {
        switch (@typeInfo(T)) {
            .optional => |o| return try read(o.child, n),
            .@"enum" => return if (n == 0) error.Bad else .b,
            else => unreachable,
        }
    }
    fn score(n: u8) u8 {
        const x = read(?E, n) catch return 2;
        return if (x == .b) 40 else 1;
    }
    pub fn start() u8 {
        return score(1) + score(0);
    }
}.start, 42 };

pub const case_4077 = .{ struct {
    const Loc = struct { line: u8 };
    const Value = union(enum) { one: Loc, many: []const Loc };
    const Handler = struct {
        n: u8,
        pub fn find(h: *Handler, k: u8) ?Value {
            if (k == 0) return null;
            if (k == 1) return .{ .one = .{ .line = h.n } };
            return .{ .many = &.{ .{ .line = 1 }, .{ .line = 2 } } };
        }
    };
    fn call(h: *Handler, k: u8) error{Bad}!?Value {
        if (k == 9) return error.Bad;
        return h.find(k);
    }
    fn score(h: *Handler, k: u8) u8 {
        const v = call(h, k) catch return 10;
        const x = v orelse return 5;
        return switch (x) {
            .one => |l| l.line,
            .many => |m| m[1].line + 3,
        };
    }
    pub fn start() u8 {
        var h: Handler = .{ .n = 22 };
        return score(&h, 0) + score(&h, 1) + score(&h, 2) + score(&h, 9);
    }
}.start, 42 };

pub const case_4078 = .{ struct {
    const R = struct { x: u32 };
    fn get(r: *R, bad: bool) error{Bad}!*R {
        if (bad) return error.Bad;
        return r;
    }
    fn pick(a: *R, b: *R, bad: bool) error{Bad}!u32 {
        var r = a;
        r = try get(b, bad);
        r = try get(r, bad);
        r.x += 2;
        return r.x;
    }
    pub fn start() u8 {
        var a: R = .{ .x = 1 };
        var b: R = .{ .x = 17 };
        const n = pick(&a, &b, false) catch 0;
        const m = pick(&a, &b, true) catch 3;
        return @intCast(n + m + a.x + b.x);
    }
}.start, 42 };

pub const case_4079 = .{ struct {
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
        return read(.{ .b = x, .a = y });
    }
}.start, 71 };

pub const case_4080 = .{ struct {
    const V = union(enum) { n: u8, other: u16 };
    const U = union(enum) {
        n: u8,
        other: u16,
        fn init(x: u8) U {
            return .{ .n = x };
        }
    };
    pub fn start() u8 {
        const old = U.init(42);
        var x: U = old;
        x.n += 1;
        return old.n;
    }
}.start, 42 };

pub const case_4081 = .{ struct {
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
        b.bytes[i] += 1;
    }
}.start, 43 };

pub const case_4082 = .{ struct {
    const R = struct { n: u8 };
    fn pick(flag: bool) u8 {
        var a = R{ .n = 5 };
        var b = R{ .n = 12 };
        const copy = if (flag) a else b;
        const ptr = if (flag) &a else &b;
        a.n = 22;
        b.n = 44;
        ptr.n += copy.n;
        return a.n * 2 + b.n;
    }
    pub fn start() u8 {
        if (pick(true) != 98) return 1;
        return pick(false);
    }
}.start, 100 };

pub const case_4083 = .{ struct {
    fn size(n: u8) !usize {
        if (n == 0) return error.Empty;
        return n + 1;
    }
    fn make(comptime n: u8) [size(n) catch |err| @compileError(@errorName(err))]u8 {
        return @splat(7);
    }
    pub fn start() usize {
        const a = make(2);
        const b = make(4);
        return a[2] + b[4] + a.len + 5 * b.len;
    }
}.start, 42 };

pub const case_4084 = .{ struct {
    const Cell = struct { n: u8, next: *@This(), prev: *const @This() };
    pub const handle: *Cell = &a;
    pub fn start() u8 {
        const p = handle;
        p.next.n = 25;
        return handle.n + p.next.n;
    }
    var a: Cell = .{ .prev = &a, .n = 17, .next = &a };
}.start, 50 };

pub const case_4085 = .{ struct {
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
        return read(1);
    }
}.start, 7 };

pub const case_4086 = .{ struct {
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

pub const case_4087 = .{ struct {
    fn read(T: type, value: T, fail: bool) error{Bad}!T {
        if (fail) return error.Bad;
        return value;
    }
    pub fn start() u8 {
        const none = read(?u32, null, false) catch return 1;
        if (none != null) return 2;
        const some = read(?u32, 0x10002, false) catch return 3;
        if (some.? != 0x10002) return 4;
        _ = read(?u32, 0, true) catch return 42;
        return 5;
    }
}.start, 42 };

pub const case_4088 = .{ struct {
    const U = union(enum(i8)) { a: u8 = 42, b: u8 = -7 };
    fn run() u8 {
        var u: U = .{ .a = 3 };
        const p = &u;
        u = .{ .b = 7 };
        return p.b;
    }
    pub fn entry() u8 {
        return comptime run();
    }
}.entry, 7 };

pub const case_4089 = .{ struct {
    const Part = []const u8;
    fn Stack(comptime T: type) type {
        return struct {
            const Self = @This();
            items: []T,
            src: T,
            fn init(buf: []T, src: T) Self {
                return .{ .items = buf[0..0], .src = src };
            }
            fn next(self: *Self) *T {
                self.items.len += 1;
                return &self.items[self.items.len - 1];
            }
            fn push(self: *Self, x: T) void {
                self.next().* = x;
            }
            fn move(self: *Self) void {
                self.push(self.src);
            }
            fn pop(self: *Self) ?T {
                if (self.items.len == 0) return null;
                const x = self.items[self.items.len - 1];
                self.items[self.items.len - 1] = undefined;
                self.items.len -= 1;
                return x;
            }
            fn fill(self: *Self) void {
                var a = Self.init(self.items, "abc");
                a.move();
            }
        };
    }
    pub fn start() usize {
        var buf: [2][]const u8 = undefined;
        var outer = Stack(Part).init(&buf, "x");
        outer.items.len = 1;
        outer.fill();
        const x = outer.pop() orelse return 1;
        if (outer.pop() != null) return 2;
        return x[1] + x.len;
    }
}.start, 101 };

pub const case_4090 = .{ struct {
    const U = union(enum) { n: u32, other: u64 };
    const x = U{ .n = 13 };
    const y = U{ .n = 29 };
    const data = [_]U{ x, y };
    fn pick(i: usize) u32 {
        var items: [2]U = undefined;
        items[i] = U{ .n = 39 };
        switch (items[i]) {
            .n => |*p| {
                p.* += 3;
            },
            else => unreachable,
        }
        return items[i].n;
    }
    pub fn start() u32 {
        return pick(1);
    }
}.start, 42 };

pub const case_4091 = .{ struct {
    pub fn start() u32 {
        const S = extern struct { x: u32, y: u32 };
        const a = S{ .x = 7, .y = 3 };
        const p: *const S = @fieldParentPtr("y", &a.y);
        return p.x;
    }
}.start, 7 };

pub const case_4092 = .{ struct {
    inline fn put(comptime T: type, p: *[@divExact(@bitSizeOf(T), 8)]u8, v: T, swap: bool) void {
        p.* = switch (swap) {
            true => @bitCast(@byteSwap(v)),
            false => @bitCast(v),
        };
    }
    pub fn probe() u8 {
        var z: [0]u8 = undefined;
        put(u0, &z, 0, true);
        var b: [16]u8 = @splat(3);
        put(u72, b[0..9], 0x110000000000000015, true);
        if (b[0] != 17 or b[8] != 21 or b[9] != 3) return 0;
        put(u24, b[0..3], 0x290102, false);
        if (b[0] != 2 or b[1] != 1 or b[3] != 0) return 0;
        return b[2];
    }
}.probe, 41 };

pub const case_4093 = .{ struct {
    const Inner = struct { views: [2][]const u8 };
    const R = struct {
        inner: Inner,
        table: [*]const []const u8,
        fn get(self: R, i: usize) u8 {
            if (self.inner.views[0].ptr != self.table[0].ptr) return 1;
            return self.inner.views[i][1] + self.table[0][1];
        }
    };
    fn make(comptime input: anytype) R {
        var work: [2]u8 = .{ 7, input.n };
        const first = work;
        var rows: [1][]const u8 = undefined;
        rows[0] = &first;
        const table = rows;
        work[1] = 17;
        const copy = work;
        const second = &copy;
        return R{ .inner = .{ .views = .{ &first, second } }, .table = &table };
    }
    const r = make(.{ .n = 35 });
    pub fn start() u8 {
        return r.get(1);
    }
}.start, 52 };

pub const case_4094 = .{ struct {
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
                swap(T, &v.left[0], &v.right[j]);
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
}.start, 122 };

pub const case_4095 = .{ struct {
    const State = union(enum) { left: u8, right: u8, stop };
    const Box = struct { next: State };
    fn step(input: State, boxes: []const Box, b: State) u8 {
        var state = input;
        state = switch (state) {
            .left => |n| boxes[n].next,
            .right => b,
            .stop => return 1,
        };
        return switch (state) {
            .left => |n| n,
            .right => |n| n + 10,
            .stop => 0,
        };
    }
    pub fn start() u8 {
        const a = State{ .right = 7 };
        const b = State{ .left = 25 };
        const boxes = [_]Box{ .{ .next = .stop }, .{ .next = .{ .right = 7 } } };
        if (step(.stop, &boxes, b) != 1) return 0;
        return step(.{ .left = 1 }, &boxes, b) + step(a, &boxes, b);
    }
}.start, 42 };

pub const case_4096 = .{ struct {
    noinline fn take(comptime T: type, value: T, n: u8) u8 {
        if (@TypeOf(value) != T) unreachable;
        return n;
    }
    fn leaf(comptime T: type, comptime x: T) u8 {
        if (@TypeOf(x) != T) unreachable;
        return take(T, x, 17);
    }
    fn pass(comptime T: type, comptime x: T) u8 {
        return leaf(T, x);
    }
    pub fn start() u8 {
        return pass(i1, undefined) + pass(u65, undefined) + pass(i1025, undefined) +
            pass(f80, undefined) + pass(@Vector(3, f32), undefined);
    }
}.start, 85 };

pub const case_4097 = .{ struct {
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
        _ = @call(.auto, take, .{x.handle()} ++ extra);
        return x.n;
    }
    pub fn start() u8 {
        return run(.{2});
    }
    fn take(h: Handle, n: u8) Handle {
        _ = n;
        return h;
    }
}.start, 40 };

pub const case_4098 = .{ struct {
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
        var i: usize = 0;
        while (i < 600) : (i += 1) {
            p.max = 3;
        }
    }
}.start, 16 };

pub const case_4099 = .{ struct {
    fn size(n: u8) error{ A, B }!u8 {
        if (n == 0) return error.A;
        if (n == 1) return error.B;
        return n;
    }
    fn read(n: u8) u8 {
        const a, const b = if (size(n)) |v| .{ v, true } else |err| return if (err == error.A) 11 else 17;
        return if (b) a else 1;
    }
    pub fn start() u8 {
        return read(0) + read(1) + read(3);
    }
}.start, 31 };

pub const case_4100 = .{ struct {
    const E = enum(i8) { a = 9, b = -2, c = 3 };
    fn swap(items: []comptime_int) void {
        const tmp = items[0];
        items[0] = items[items.len - 1];
        items[items.len - 1] = tmp;
    }
    fn Select(comptime T: type) type {
        var values = @typeInfo(T).@"enum".field_values[0..3].*;
        const before = values;
        swap(values[1..]);
        if (values[0] != 9 or values[1] != 3 or values[2] != -2) @compileError("wrong swap");
        if (before[1] != -2 or before[2] != 3) @compileError("aliased copy");
        return u32;
    }
    pub fn start() usize {
        return @sizeOf(Select(E));
    }
}.start, 4 };

pub const case_4101 = .{ struct {
    const A = enum {
        one,
        fn bytes(_: A) usize {
            return 1;
        }
    };
    fn view(comptime T: type, comptime a: ?A, b: []u8) error{Bad}![]align(if (a) |x| x.bytes() else @alignOf(T)) T {
        const ptr: [*]align(@alignOf(T)) T = @ptrCast(b.ptr);
        return ptr[0..b.len];
    }
    pub fn start() u8 {
        const Flag = packed struct(u8) { x: bool, n: u7 };
        var buf = [_]u8{ 2, 84 };
        const flags = view(Flag, null, &buf) catch return 0;
        return flags[1].n;
    }
}.start, 42 };

pub const case_4102 = .{ struct {
    const A = enum(u6) {
        small = 1,
        _,
        pub fn units(a: A) usize {
            return @as(usize, 1) << @backingInt(a);
        }
    };
    const Error = error{Empty};
    fn get(comptime T: type, comptime opt: ?A) Error!*align(if (opt) |a| a.units() else @alignOf(T)) T {
        return @ptrFromInt(64);
    }
    pub fn start() usize {
        const V = struct { x: f32, y: f32, z: f32 };
        const x = get(@typeInfo(*V).pointer.child, null) catch return 1;
        const y = get(@typeInfo(*V).pointer.child, .small) catch return 2;
        return 10 * @typeInfo(@TypeOf(x)).pointer.attrs.@"align".? + @typeInfo(@TypeOf(y)).pointer.attrs.@"align".?;
    }
}.start, 42 };

pub const case_4103 = .{ struct {
    fn run(n: u8) error{Bad}!u8 {
        var i: u8 = 0;
        while (i < n) : (i += 1) {
            if (i == 50) return error.Bad;
            errdefer @compileError("reachable");
        }
        return i;
    }
    pub fn start() u8 {
        return (run(2) catch 0) + 40;
    }
}.start, 42 };

pub const case_4104 = .{ struct {
    const Item = union(enum) { n: u32, end };
    fn next(n: *u32) error{Bad}!?Item {
        n.* += 1;
        if (n.* == 3) return null;
        if (n.* > 3) return error.Bad;
        return .{ .n = n.* * 10 };
    }
    inline fn sum(start_at: u32) error{Bad}!u32 {
        var n = start_at;
        var total: u32 = 0;
        while (try next(&n)) |item| total += item.n;
        return total;
    }
    pub fn start() u32 {
        return (sum(0) catch 99) + (sum(3) catch 12);
    }
}.start, 42 };

pub const case_4105 = .{ struct {
    const Color = enum(u16) { red = 2, blue = 300 };
    const Other = enum(u16) { blue = 300 };
    fn total(comptime T: type, items: anytype) u16 {
        var sum: u16 = 0;
        for (0.., @as([items.len]T, items)) |index, item| sum += @as(u16, @intCast(index + 1)) * @backingInt(item);
        return sum;
    }
    pub fn start() u8 {
        return if (total(Color, .{ .red, Color.blue, .blue }) == 1502) 42 else 1;
    }
}.start, 42 };

pub const case_4106 = .{ struct {
    const Other = enum(u16) { only = 0x1234 };
    pub fn start() u16 {
        const E = enum(u16) { only = 0x1234 };
        const S = extern struct { e: E, tail: u8 };
        if (@sizeOf(S) != 4 or @offsetOf(S, "tail") != 2) return 0;
        var v: S = undefined;
        v.tail = 1;
        v.e = .only;
        const ptr: *u16 = @ptrCast(&v);
        return ptr.*;
    }
}.start, 4660 };

pub const case_4107 = .{ struct {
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
        return n;
    }
}.start, 42 };

pub const case_4108 = .{ struct {
    const R = struct { n: u8 };
    const U = union { val: R, other: u64 };
    const Q = struct { pad: u64, item: U };
    pub fn start() u8 {
        var q = make();
        q.item.val.n = 42;
        return if (q.pad == 3) q.item.val.n else 0;
    }
    fn make() Q {
        return .{ .pad = 3, .item = U{ .val = .{ .n = 7 } } };
    }
}.start, 42 };

pub const case_4109 = .{ struct {
    fn low(x: u32) u16 {
        const p: *const u16 = @ptrCast(&x);
        const y = p.*;
        return y;
    }
    pub fn start() u8 {
        comptime {
            _ = low(undefined);
        }
        return 42;
    }
}.start, 42 };

pub const case_4110 = .{ struct {
    var n: u8 = 2;
    fn bump() void {
        n += 3;
    }
    fn read(early: bool) u8 {
        defer n *= 2;
        if (early) return n;
        defer n += 7;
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
}.start, 40 };

pub const case_4111 = .{ struct {
    pub const Node = struct {
        pub const Index = enum(u64) { root, _ };
        pub const Data = union { pair: struct { Index, Index }, byte: u8 };
    };
    pub fn start() usize {
        return @sizeOf(Node.Data) * 100 + @alignOf(Node.Data);
    }
}.start, 2408 };

pub const case_4112 = .{ struct {
    const Item = struct { n: u8 };
    const Row = struct { name: []const u8, item: Item };
    fn make(n: u8) Item {
        return .{ .n = n };
    }
    const enabled = false;
    const rows: []const Row = &.{.{ .name = "abc", .item = if (enabled) make(3) else make(40) }};
    pub fn start() u8 {
        var sum: u8 = 0;
        for (rows) |r| sum += r.item.n + @as(u8, @intCast(r.name.len));
        return sum;
    }
}.start, 43 };

pub const case_4113 = .{ struct {
    pub fn start() u8 {
        return 42;
    }
    comptime {
        const Search = struct {
            fn find(comptime T: type, xs: []const T, needle: T) ?usize {
                return from(T, xs, 0, needle);
            }
            fn from(comptime T: type, xs: []const T, start_at: usize, needle: T) ?usize {
                var i: usize = start_at;
                while (i < xs.len) : (i += 1) {
                    if (xs[i] == needle) return i;
                }
                return null;
            }
        };
        const Alias = c_ulong;
        const items = [_]type{ u64, c_ulonglong, Alias, u3, bool, type, u64 };
        const list: []const type = &items;
        if (Search.find(type, list, u64).? != 0) @compileError("wrong result");
        if (Search.from(type, list, 1, u64).? != 6) @compileError("wrong result");
        if (Search.from(type, list, 7, u64) != null) @compileError("wrong result");
        if (Search.find(type, list, c_ulonglong).? != 1) @compileError("wrong result");
        if (Search.from(type, list, 1, c_ulonglong).? != 1) @compileError("wrong result");
        if (Search.from(type, list, 7, c_ulonglong) != null) @compileError("wrong result");
        if (Search.find(type, list, c_ulong).? != 2) @compileError("wrong result");
        if (Search.from(type, list, 1, c_ulong).? != 2) @compileError("wrong result");
        if (Search.from(type, list, 7, c_ulong) != null) @compileError("wrong result");
        if (Search.find(type, list, u3).? != 3) @compileError("wrong result");
        if (Search.from(type, list, 1, u3).? != 3) @compileError("wrong result");
        if (Search.from(type, list, 7, u3) != null) @compileError("wrong result");
        if (Search.find(type, list, bool).? != 4) @compileError("wrong result");
        if (Search.from(type, list, 1, bool).? != 4) @compileError("wrong result");
        if (Search.from(type, list, 7, bool) != null) @compileError("wrong result");
        if (Search.find(type, list, type).? != 5) @compileError("wrong result");
        if (Search.from(type, list, 1, type).? != 5) @compileError("wrong result");
        if (Search.from(type, list, 7, type) != null) @compileError("wrong result");
        if (Search.find(type, list, usize) != null) @compileError("wrong result");
        if (Search.from(type, list, 1, usize) != null) @compileError("wrong result");
        if (Search.from(type, list, 7, usize) != null) @compileError("wrong result");
        if (Search.find(type, list[1..], type).? != 4) @compileError("wrong offset");
        const empty = [_]type{};
        if (Search.find(type, &empty, bool) != null) @compileError("empty");
    }
}.start, 42 };

pub const case_4114 = .{ struct {
    fn Table(comptime bits: u4) type {
        return struct {
            fn reverse(i: usize) u8 {
                return @bitReverse(@as(@Int(.unsigned, bits), @intCast(i)));
            }
        };
    }
    pub fn start() u8 {
        return Table(7).reverse(11);
    }
}.start, 104 };

pub const case_4115 = .{ struct {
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
        if (x.second()) |bytes| return bytes[1];
        return 4;
    }
}.start, 98 };

pub const case_4116 = .{ struct {
    inline fn pair(a: anytype, b: anytype) u8 {
        return inner(@TypeOf(a, b), a, b);
    }
    fn inner(comptime T: type, a: T, b: T) u8 {
        if (@typeInfo(T).array.child != @TypeOf(a[0])) return 0;
        return a[0][1] + b[1][0];
    }
    pub fn start() u8 {
        return pair([_][]const u8{ "AB", "CD" }, [_][]const u8{ "EF", "GH" });
    }
}.start, 137 };

pub const case_4117 = .{ struct {
    const S = struct { x: u8 };
    fn set(ptr: anytype) void {
        ptr.x = 42;
    }
    fn forward(ptr: *S) void {
        const args = .{ptr};
        set(@field(args, "0"));
    }
    pub fn start() u8 {
        var obj: S = .{ .x = 3 };
        forward(&obj);
        return obj.x;
    }
}.start, 42 };

pub const case_4118 = .{ struct {
    const S = struct { a: u32 = 1, b: u32 = 2 };
    const names = [_]struct { name: []const u8, field: []const u8 }{ .{ .name = "x", .field = "a" }, .{ .name = "yy", .field = "b" } };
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
        return @intCast(s.a + s.b + 2);
    }
}.start, 43 };

pub const case_4119 = .{ struct {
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
        const opt = view(&xs, 1) catch return 11;
        if (opt) |part| {
            if (part.len == 0) return 17;
            return xs[1] + part.len + part[1];
        }
        return 13;
    }
}.main, 13 };

pub const case_4120 = .{ struct {
    const builtin = @import("builtin");
    fn maybe(other: [:0]const u8) ![:0]const u8 {
        if (other.len == 0) return error.Empty;
        return other;
    }
    inline fn run(flag: bool, other: [:0]const u8) !u8 {
        var value: ?[:0]const u8 = null;
        const argv = switch (builtin.os.tag) {
            .linux, .macos => blk: {
                if (flag) {
                    break :blk [_][:0]const u8{ "a", "bc" };
                } else {
                    value = try maybe(other);
                    break :blk [_][:0]const u8{ "a", value.? };
                }
            },
            else => return 1,
        };
        return @intCast(argv[1].len);
    }
    fn live(flag: bool, other: [:0]const u8) u8 {
        return run(flag, other) catch 7;
    }
    pub fn start() u8 {
        return live(true, "x") * 15 + live(false, "hello") + live(false, "");
    }
}.start, 42 };

pub const case_4121 = .{ struct {
    pub fn main() u8 {
        const xs: [:7]const u8 = &[_:7]u8{ 8, 9 };
        var p: *const [2:7]u8 = &.{ 1, 2 };
        p = xs;
        return p[1] + p[2];
    }
}.main, 16 };

pub const case_4122 = .{ struct {
    const n: u8 = 42;
    const ref = &n;
    fn get() *const u8 {
        return ref;
    }
    pub fn start() u8 {
        return get().*;
    }
}.start, 42 };

pub const case_4123 = .{ struct {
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
        work(.{ .stop = 2 }) catch |e| {
            if (e != error.Blue or events != 12389) return 3;
            return 42;
        };
        return 4;
    }
}.start, 42 };

pub const case_4124 = .{ struct {
    const R = struct { k: u64, x: u8 align(64), y: u16 };
    pub fn start() u8 {
        var r: R = undefined;
        r.x = 100;
        if (@sizeOf(R) != 64 or @offsetOf(R, "k") != 8 or @offsetOf(R, "y") != 16) return 1;
        if (@TypeOf(&r.x) != *align(64) u8 or @intFromPtr(&r.x) % 64 != 0) return 2;
        if (@TypeOf(&r.y) == *align(2) u16) return 42;
        return r.x;
    }
}.start, 100 };

pub const case_4125 = .{ struct {
    pub fn start() u8 {
        comptime {
            var n: u8 = 0;
            for (0..4) |i| {
                if (i == 2) continue;
                const F = struct {
                    fn inc(x: u8) u8 {
                        return x + 14;
                    }
                };
                _ = F;
                n += 14;
            }
            if (n != 42) @compileError("wrong iteration count");
        }
        return 42;
    }
}.start, 42 };

pub const case_4126 = .{ struct {
    const E = enum { red, blue };
    fn label(comptime T: type) [:0]const u8 {
        comptime var s: [:0]const u8 = "";
        inline for (@typeInfo(T).@"enum".field_names, 0..) |name, i| {
            if (i == 0) {
                s = s ++ name;
                continue;
            }
            s = s ++ "|" ++ name;
        }
        return s;
    }
    pub fn start() u8 {
        const v = label(E);
        return if (v.len == 8 and v[3] == '|' and v[7] == 'e' and v[8] == 0) 42 else 1;
    }
}.start, 42 };

pub const case_4127 = .{ struct {
    fn Pair(comptime T: type) type {
        return extern struct { first: T, second: T };
    }
    const Owner = struct { prefix: u32, pair: Pair(u16) };
    const View = struct {
        pair: *const Pair(u16),
        fn sum(v: @This()) u32 {
            return v.pair.first + v.pair.second;
        }
    };
    fn make(n: u16) Pair(u16) {
        return .{ .first = n, .second = n + 3 };
    }
    fn replace(o: *Owner, n: u16) void {
        defer o.pair = make(n);
        o.prefix = 7;
    }
    var target: Owner = undefined;
    pub fn start() u32 {
        replace(&target, 14);
        const view: View = .{ .pair = &target.pair };
        return target.prefix + view.sum();
    }
}.start, 38 };

pub const case_4128 = .{ struct {
    const n = 40;
    fn pass(comptime x: anytype) u8 {
        return use(x);
    }
    pub fn start() u8 {
        return pass(n);
    }
    fn use(comptime x: anytype) u8 {
        return x + 2;
    }
}.start, 42 };

pub const case_4129 = .{ struct {
    fn pick(x: u8) u8 {
        const E = enum(u8) { a = 219, b, c = 20, d };
        const Alias = E;
        const n: Alias = if (x == 0) .b else .d;
        if (.a == n) return 0;
        if (n != @as(E, .b)) return @backingInt(n);
        return @backingInt(E.b);
    }
    pub fn start() u8 {
        return pick(0) -% (pick(1) *% 2);
    }
}.start, 178 };

pub const case_4130 = .{ struct {
    const Row = struct { x: u32 };
    fn put(comptime T: type, bytes: [*]align(4) u8) void {
        const ptr: *align(@alignOf(T)) T = @ptrCast(bytes);
        ptr.x = 513;
    }
    pub fn start() u32 {
        var bytes: [4]u8 align(4) = @splat(0);
        put(Row, &bytes);
        return bytes[0] + @as(u32, bytes[1]) * 256;
    }
}.start, 513 };

pub const case_4131 = .{ struct {
    const Info = struct {
        values: []const usize,
        flag: bool,
        fn size(self: Info, n: usize) usize {
            return self.values[self.values.len - 1] + n + @intFromBool(self.flag);
        }
    };
    pub fn start() u8 {
        const value = 39;
        const info: Info = .{ .values = &@as([64]usize, @splat(value)), .flag = true };
        const buf: [info.size(2)]u8 = undefined;
        return buf.len;
    }
}.start, 42 };

pub const case_4132 = .{ struct {
    fn pick(p: *allowzero align(8) u32) !?*allowzero align(8) u32 {
        return p;
    }
    fn read(p: *allowzero align(8) u32) usize {
        return @intFromPtr(p);
    }
    pub fn start() usize {
        const p: *allowzero align(8) u32 = @ptrFromInt(0);
        const q = pick(p) catch return 1;
        if (q == null) return 2;
        return read(q.?);
    }
}.start, 0 };

pub const case_4133 = .{ struct {
    const R = struct { n: u8 };
    const U = union(enum) { none, row: R, name: []const u8 };
    fn read(x: ?[]const u8) u8 {
        const v: U = out: {
            const text = x orelse break :out .none;
            if (text.len == 1) {
                const r = R{ .n = text[0] };
                break :out .{ .row = r };
            }
            break :out .{ .name = text };
        };
        return switch (v) {
            .none => 2,
            .row => |r| r.n,
            .name => |n| @intCast(n.len),
        };
    }
    pub fn start() u8 {
        return read(null) + read("&") + read("ab");
    }
}.start, 42 };

pub const case_4134 = .{ struct {
    fn last(comptime n: comptime_int, slots: [n][*]const u8) u8 {
        return slots[n - 1][1];
    }
    pub fn start() u8 {
        const slots = [3][*]const u8{ "ab", "cd", "ef" };
        return last(3, slots);
    }
}.start, 102 };

pub const case_4135 = .{ struct {
    const View = struct { bytes: []const u8 };
    const Box = struct { view: View };
    fn write(out: *Box, input: []const u8) void {
        var scratch = [_]u8{ 7, 9 };
        out.* = .{ .view = choose(&scratch, input) };
    }
    pub fn start() u8 {
        var box: Box = undefined;
        write(&box, "a*");
        return box.view.bytes[1];
    }
    fn choose(_: []const u8, input: []const u8) View {
        return .{ .bytes = input };
    }
}.start, 42 };

pub const case_4136 = .{ struct {
    const S = struct {
        value: u8,
        const answer = 42;
    };
    const U = union(enum) { first: void, second: u8 };
    pub fn start() u8 {
        var s = S{ .value = 9 };
        if (@field(s, "va" ++ "l" ++ "ue") != 9) return 0;
        if (@field(U, "sec" ++ "ond") != U.second) return 1;
        @field(s, "val" ++ "ue") = @field(S, "an" ++ "swer");
        return s.value;
    }
}.start, 42 };

pub const case_4137 = .{ struct {
    const P = packed struct { r: u8, g: u8 };
    const U = union(enum) { a: P, b: u8 };
    pub fn probe() u8 {
        const Pair = struct { x: U, y: U };
        const rows = [_]struct { name: []const u8, pairs: []const Pair }{
            .{ .name = "a", .pairs = &.{.{ .x = .{ .a = .{ .r = 2, .g = 0 } }, .y = .{ .b = 40 } }} },
        };
        return rows[0].pairs[0].x.a.r + rows[0].pairs[0].y.b;
    }
}.probe, 42 };

pub const case_4138 = .{ struct {
    const E = enum(i16) { x = 501, bravo = -9, end = 0 };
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
}.start, 103 };

pub const case_4139 = .{ struct {
    fn digits() comptime_int {
        var n: u8 = 19;
        var count: u8 = 0;
        while (n != 0) : (n >>= 1) count += 1;
        return count;
    }
    pub fn start() u8 {
        return digits();
    }
}.start, 5 };

pub const case_4140 = .{ struct {
    const Outer = struct {
        const U = union(enum) { two: void, one: u8 };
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
}.start, 0 };

pub const case_4141 = .{ struct {
    fn first(a: []const u8, b: []const u8) u8 {
        for (a, b, 7..) |x, y, i| {
            if (x != y) return @intCast(i);
        }
        return 0;
    }
    pub fn main() u8 {
        return first("abc", "abc");
    }
}.main, 0 };

pub const case_4142 = .{ struct {
    fn view(comptime T: type, comptime U: type, x: T) U {
        return @as(*const U, @ptrCast(&x)).*;
    }
    pub fn start() u8 {
        comptime {
            const y = view(u32, u16, undefined);
            _ = y;
        }
        return 42;
    }
}.start, 42 };

pub const case_4143 = .{ struct {
    const B = [32]u8;
    fn make() B {
        return @splat(5);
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
        return a[31];
    }
}.start, 5 };

pub const case_4144 = .{ struct {
    const T = struct { u16, u8 };
    fn take(a: []T) ?T {
        if (a.len == 0) return null;
        const val = a[0];
        a[0] = undefined;
        return val;
    }
    pub fn start() u8 {
        var a = [_]T{.{ 31, 11 }};
        const v = take(&a) orelse return 1;
        return @intCast(v[0] + v[1]);
    }
}.start, 42 };

pub const case_4145 = .{ struct {
    const Color = union(enum) { none, index: u8, other: *u8 };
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

pub const case_4146 = .{ struct {
    fn lengths(comptime names: []const []const u8) [names.len]u8 {
        var out: [names.len]u8 = undefined;
        inline for (names, 0..) |name, i| out[i] = @intCast(name.len);
        return out;
    }
    pub fn start() u8 {
        const lens = lengths(&.{ "one", "", "seven" });
        return lens[0] * 10 + lens[1] + lens[2];
    }
}.start, 35 };

pub const case_4147 = .{ struct {
    var calls: u8 = 0;
    fn tick() u8 {
        calls += 1;
        return calls;
    }
    const Other = enum(u8) { zero = 0, _ };
    const Mode = enum(u8) {
        zero = 0,
        _,
        pub fn fromMode(n: u8) @This() {
            return @fromBackingInt(n * 10 + tick());
        }
    };
    const Result = struct { before: u8, mode: Mode, after: u8 };
    fn make() Result {
        return .{ .before = tick(), .mode = .fromMode(tick()), .after = tick() };
    }
    pub fn start() u8 {
        const r = make();
        if (r.before != 1 or r.after != 4) return 0;
        return @backingInt(r.mode);
    }
}.start, 23 };

pub const case_4148 = .{ struct {
    pub fn main() u8 {
        var a = [_]@Vector(2, i9){ .{ 1, 2 }, .{ -201, 173 }, .{ 7, 8 } };
        const copy = a;
        var saved: [3]@Vector(2, i9) = undefined;
        saved = a;
        @memset(&a, a[1]);
        if (a[0][0] != -201 or a[2][1] != 173) return 1;
        if (copy[0][1] != 2 or copy[2][0] != 7) return 2;
        if (saved[0][1] != 2 or saved[2][0] != 7) return 3;
        return 0;
    }
}.main, 0 };

pub const case_4149 = .{ struct {
    inline fn choose(x: anytype) @TypeOf(x) {
        return if (x == 3) x else @compileError("cold");
    }
    pub fn start() u8 {
        return choose(@as(u8, 3)) + 1;
    }
}.start, 4 };

pub const case_4150 = .{ struct {
    fn sum(x: u16, w: [2]u16) u16 {
        var t: [2][2]u16 = .{ .{ 1, 2 }, .{ 2, 3 } };
        var n: u16 = 1;
        for (t) |row| {
            n = n * 4 + row[0];
            t[1][0] = x;
        }
        return n + t[1][0] * 5 - (w[0] + x) / 2;
    }
    pub fn start() u16 {
        return sum(5, .{ 5, 5 });
    }
}.start, 42 };

pub const case_4151 = .{ struct {
    fn scalar(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .vector => |v| v.child,
            else => T,
        };
    }
    fn shift(comptime T: type) type {
        const bits: u16 = @typeInfo(T).int.bits;
        const w = 16 - @clz(bits - 1);
        return @Int(.unsigned, w);
    }
    fn mask(comptime T: type) type {
        const bits: u16 = @typeInfo(T).int.bits;
        const w = 16 - @clz(bits);
        return @Int(.unsigned, w);
    }
    fn probe(comptime T: type, comptime n: u8) u8 {
        const info = switch (@typeInfo(T)) {
            .vector => |v| @typeInfo(v.child).int,
            .int => |i| i,
            else => unreachable,
        };
        return switch (@as(union(enum) { a: shift(scalar(T)), b: mask(scalar(T)) }, switch (info.signedness) {
            .signed => .{ .a = n },
            .unsigned => .{ .b = n },
        })) {
            .a => |v| @bitSizeOf(@TypeOf(v)) + @as(u8, v),
            .b => |v| @bitSizeOf(@TypeOf(v)) + @as(u8, v),
        };
    }
    pub fn start() u8 {
        return probe(i1, 0) + probe(@Vector(3, i8), 7) + probe(u8, 8);
    }
}.start, 22 };

pub const case_4152 = .{ struct {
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
        const B = Label(.{ .name = "bx", .width = 3, .enabled = true });
        return A.read() + B.read();
    }
}.start, 201 };

pub const case_4153 = .{ struct {
    fn inner(comptime T: type, a: T, b: T) u16 {
        const info = @typeInfo(T).@"union";
        return @field(a, info.field_names[0]) + @field(b, info.field_names[1]);
    }
    inline fn sum(a: anytype, b: anytype) u16 {
        return inner(@TypeOf(a, b), a, b);
    }
    pub fn start() u16 {
        const R = extern struct { pad: u16, u: extern union { x: u16, y: u16 } };
        const a = R{ .pad = 8, .u = .{ .x = 17 } };
        const b = R{ .pad = 9, .u = .{ .y = 25 } };
        return sum(a.u, b.u);
    }
}.start, 42 };

pub const case_4154 = .{ struct {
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
        saved = @intFromPtr(p);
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

pub const case_4155 = .{ struct {
    fn choose(t: bool) u8 {
        var x: u8 = 3;
        var y: u8 = 7;
        const a = [2]*u8{ &x, &y };
        const b = [2]*const u8{ &y, &x };
        var c = if (t) a else b;
        const d = if (t) b else a;
        if (@TypeOf(c) != [2]*const u8 or @TypeOf(d) != @TypeOf(a, b)) return 0;
        c[0] = c[1];
        x += 1;
        return c[0].* * 10 + d[1].* + a[0].*;
    }
    pub fn start() u8 {
        return choose(true) + choose(false) * 2;
    }
}.start, 180 };

pub const case_4156 = .{ struct {
    pub fn start() u8 {
        if (check(@as(u8, 0)) == error.First) return 1;
        if (check(@as(u16, 1)) != error.Second) return 2;
        if (check(@as(u8, 1)) == error.Second) return 3;
        if (error.First != check(@as(u8, 1))) return 4;
        return 0;
    }
    noinline fn check(x: anytype) !void {
        if (@TypeOf(x) == u16) return error.Second;
        if (x != 0) return error.Second;
    }
}.start, 3 };

pub const case_4157 = .{ struct {
    const Child = packed struct { x: i5, y: u6 };
    const P = packed struct { lo: u3, a: Child, b: Child, hi: u7 };
    pub fn probe() u32 {
        var p: P = .{ .lo = 5, .a = .{ .x = 7, .y = 13 }, .b = .{ .x = -9, .y = 60 }, .hi = 91 };
        p.b.x -= p.a.x;
        p.b.y +%= p.a.y;
        return @bitCast(p);
    }
}.probe, 3058437437 };

pub const case_4158 = .{ struct {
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
        return field(u17, &bytes, 2, false);
    }
}.start, 50797 };

pub const case_4159 = .{ struct {
    fn width() usize {
        return 2;
    }
    fn Kind(comptime n: usize) type {
        if (n != 2) @compileError("wrong width");
        return enum(u2) { a, b, c };
    }
    const Box = packed struct {
        item: Item,
        const Item = packed struct {
            tag: Item.Tag,
            bits: u5,
            const Tag = Kind(width());
        };
    };
    pub fn start() usize {
        return @bitSizeOf(Box) + @sizeOf(Box);
    }
}.start, 8 };

pub const case_4160 = .{ struct {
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
        const tail = encode([_]u8{0xcd}, true);
        return tail[1];
    }
}.start, 68 };

pub const case_4161 = .{ struct {
    fn List(comptime T: type) type {
        return struct {
            items: []T,
            cap: usize,
            const empty: @This() = .{ .items = &.{}, .cap = 0 };
            fn add(l: *@This(), buf: []T, x: T) void {
                if (l.cap == 0) {
                    l.* = .{ .items = buf[0..0], .cap = buf.len };
                }
                l.items.len += 1;
                l.items[l.items.len - 1] = x;
            }
            fn lastPtr(l: @This()) ?*T {
                if (l.items.len == 0) return null;
                return &l.items[l.items.len - 1];
            }
        };
    }
    const Opt = enum(u32) { none = 0xffffffff, _ };
    const Node = enum(u32) { root = 0, _ };
    const Symbol = struct { a: u32, children: List(Symbol) };
    fn run(sbuf: []Symbol) usize {
        var symbols: List(Symbol) = .empty;
        const StackEntry = struct { cur: *List(Symbol), last: Opt, parent: Node };
        var buf: [4]StackEntry = undefined;
        var stack: List(StackEntry) = .empty;
        stack.add(&buf, .{ .cur = &symbols, .last = .none, .parent = .root });
        const e = stack.lastPtr().?;
        e.cur.add(sbuf, .{ .a = 40, .children = .empty });
        e.last = @fromBackingInt(3);
        return symbols.items[0].a + symbols.items.len + @backingInt(stack.items[0].last) - 2;
    }
    pub fn start() u8 {
        var sbuf: [2]Symbol = undefined;
        return @intCast(run(&sbuf));
    }
}.start, 42 };

pub const case_4162 = .{ struct {
    fn make(comptime end: usize) type {
        var names: [3][]const u8 = undefined;
        var values: [3]i8 = undefined;
        var n = 1;
        names[n] = "low";
        values[n] = -7;
        n += 1;
        return @Enum(i8, .exhaustive, names[1..n], values[1..end]);
    }
    pub fn start() u8 {
        const E = make(limit);
        return @intFromBool(@backingInt(E.low) == -7);
    }
    const limit = 2;
}.start, 1 };

pub const case_4163 = .{ struct {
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
        work(.{ .recover = 0 }) catch return 1;
        if (events != 1379) return 2;
        return 42;
    }
}.start, 42 };

pub const case_4164 = .{ struct {
    pub fn start() u8 {
        var x: i32 = 0;
        const old = @cmpxchgWeak(i32, &x, 7, 21, .acquire, .monotonic);
        if (old.? != 0 or x != 0) return 1;
        if (@cmpxchgStrong(i32, &x, 0, -1, .acq_rel, .acquire) != null) return 2;
        _ = @cmpxchgStrong(i32, &x, -1, 42, .release, .monotonic);
        return @intCast(x);
    }
}.start, 42 };

pub const case_4165 = .{ struct {
    const Inner = union(enum) { a: u32, b: u32 };
    const U = union(enum) { n: u32, inner: Inner };
    fn read(p: *const U) u8 {
        return @intCast(p.inner.b);
    }
    pub fn start() u8 {
        var data: [1]U = undefined;
        data[0] = .{ .inner = .{ .b = 42 } };
        return read(&data[0]);
    }
}.start, 42 };

pub const case_4166 = .{ struct {
    fn edit(xs: [:0]const u16) usize {
        const same = @constCast(xs);
        if (@TypeOf(same) != [:0]u16) return 99;
        const plain: []u16 = @constCast(xs);
        plain[1] = 40;
        return same.len + same[same.len];
    }
    pub fn main() usize {
        var a = [2:0]u16{ 1, 2 };
        const n = edit(&a);
        return n + a[1];
    }
}.main, 42 };

pub const case_4167 = .{ struct {
    const other = "abc";
    fn pick(comptime s: []const u8) u8 {
        const x = comptime if (s.len > 0 and s[0] == 33) "!" else if (s.len == 0) other else @compileError("invalid");
        return x[0];
    }
    pub fn start() u8 {
        return pick("!") + pick("");
    }
}.start, 130 };

pub const case_4168 = .{ struct {
    fn check(comptime S: type, n: S, comptime D: type, expected: D) u8 {
        const x: D = @intCast(n);
        return @intFromBool(x == expected);
    }
    pub fn start() u8 {
        return check(u257, (1 << 139) - 1, i140, (1 << 139) - 1);
    }
}.start, 1 };

pub const case_4169 = .{ struct {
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
    const file = rows(&.{ .{ .x = 7 }, .{ .x = 8 }, .{ .x = 9 } });
}.start, 42 };

pub const case_4170 = .{ struct {
    pub fn start() u8 {
        var sum: u8 = 0;
        for ("ab") |c| {
            var x: u8 = 0;
            if (c == 'a') {
                x += 2;
            } else {
                x += 3;
            }
            if (x != 0) {
                {
                    sum += x;
                }
            }
        }
        return sum;
    }
}.start, 5 };

pub const case_4171 = .{ struct {
    fn read(flag: bool) u8 {
        var result: u8 = 0;
        while (true) {
            const Op = packed struct {
                n: u8,
                pub const small: @This() = .{ .n = 10 };
                pub const large: @This() = .{ .n = 19 };
            };
            var op: Op = if (flag) .small else .large;
            op.n += 1;
            result = op.n;
            break;
        }
        return result;
    }
    pub fn start() u8 {
        return 2 * read(true) + read(false);
    }
}.start, 42 };

pub const case_4172 = .{ struct {
    pub fn probe() u8 {
        const t = @typeInfo(@TypeOf(.{ true, "abcd" })).@"struct";
        const attrs = t.field_attrs[1];
        const text = attrs.defaultValue(t.field_types[1]).?;
        return comptime text[2];
    }
}.probe, 99 };

pub const case_4173 = .{ struct {
    pub fn start() u32 {
        var buf align(8) = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8, 9 };
        const p = @as(*u32, @ptrCast(&buf[4]));
        return p.*;
    }
}.start, 134678021 };

pub const case_4174 = .{ struct {
    const Stamp = struct { n: u64 };
    fn get(n: u64) ?Stamp {
        if (n == 0) return null;
        return .{ .n = n };
    }
    fn read(n: u64) u64 {
        const x: ?u64 = ns: {
            const d = get(n) orelse break :ns null;
            break :ns d.n - 1;
        };
        return x orelse 7;
    }
    pub fn start() u32 {
        if (read(0) != 7) return 1;
        if (read(1) != 0) return 2;
        if (read(0x800000000000002b) != 0x800000000000002a) return 3;
        return 42;
    }
}.start, 42 };

pub const case_4175 = .{ struct {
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
        const p: [*]const u8 = @ptrCast(h.ptr);
        saved = p[0..1];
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

pub const case_4176 = .{ struct {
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
    fn pick(x: u8) ?u8 {
        return if (x == 0) 0 else null;
    }
    fn read(x: u8) !u8 {
        if (x == 0) unreachable;
        if (x == 2) return error.Bad;
        return 9;
    }
}.main, 49 };

pub const case_4177 = .{ struct {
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
        run(2, 0) catch return 818;
        return count;
    }
}.start, 818 };

pub const case_4178 = .{ struct {
    comptime {
        _ = ?u16;
    }
    pub fn start() u8 {
        return 42;
    }
}.start, 42 };

pub const case_4179 = .{ struct {
    fn Entry(comptime T: type) type {
        return struct { value: T };
    }
    fn Catalog(comptime T: anytype) type {
        const Item = Entry(T);
        return struct {
            fn read(item: Item) u8 {
                return @intCast(item.value);
            }
        };
    }
    pub fn start() u8 {
        const item: Entry(u16) = .{ .value = 42 };
        return Catalog(u16).read(item);
    }
}.start, 42 };

pub const case_4180 = .{ struct {
    const S = struct { v: *align(8) const u8 };
    fn replace(out: anytype, fresh: *align(8) u8) void {
        if (@TypeOf(out.*) != *align(8) const u8) @compileError("wrong child");
        fresh.* += out.*.*;
        out.* = fresh;
    }
    fn update(s: *S, fresh: *align(8) u8, next: *align(8) u8) void {
        inline for (@typeInfo(S).@"struct".field_names) |name| replace(&@field(s, name), fresh);
        replace(&s.v, next);
    }
    pub fn start() u32 {
        const n: u8 align(8) = 34;
        var x: u8 align(8) = 3;
        var y: u8 align(8) = 5;
        var s: S = .{ .v = &n };
        update(&s, &x, &y);
        return s.v.*;
    }
}.start, 42 };

pub const case_4181 = .{ struct {
    fn ignore(comptime T: type, _: T) u8 {
        return 1;
    }
    pub fn start() u8 {
        return ignore(f80, 1.0) + ignore(f80, undefined);
    }
}.start, 2 };

pub const case_4182 = .{ struct {
    const answer = switch (out: {
        var n = -7;
        defer n = 91;
        break :out n;
    }) {
        else => |v| v + 10,
    };
    pub fn start() u8 {
        return answer;
    }
}.start, 3 };

pub const case_4183 = .{ struct {
    fn pair(comptime A: type, a: []A, comptime B: type, b: []B) !struct { first: []A, second: []B } {
        if (a.len == 0) return error.Empty;
        return .{ .first = a, .second = b };
    }
    pub fn start() u32 {
        var a = [_]u8{40};
        var b = [_]u32{2};
        const p = pair(u8, &a, u32, &b) catch return 1;
        _ = pair(u8, a[0..0], u32, &b) catch return p.first[0] + p.second[0];
        return 2;
    }
}.start, 42 };

pub const case_4184 = .{ struct {
    fn half(n: u32) ?u32 {
        return if (n % 2 == 0) n / 2 else null;
    }
    fn f(p: ?u32, dd: bool, r: u32) u32 {
        var did = dd;
        const v = if (p) |c| c else blk: {
            did = true;
            break :blk half(r);
        } orelse return if (did) 90 else 80;
        return v + @as(u32, if (did) 10 else 0);
    }
    fn g(p: ?u32, r: u32) u32 {
        var n: u32 = 0;
        const v = if (p) |c| c else (blk: {
            n += 5;
            break :blk half(r);
        }) orelse 3;
        return v * 100 + n;
    }
    pub fn start() u8 {
        if (f(3, false, 1) != 3) return 1;
        if (f(3, true, 1) != 13) return 2;
        if (f(null, false, 8) != 14) return 3;
        if (f(null, false, 7) != 90) return 4;
        if (g(2, 1) != 200) return 5;
        if (g(null, 8) != 405) return 6;
        if (g(null, 7) != 305) return 7;
        return 42;
    }
}.start, 42 };

pub const case_4185 = .{ struct {
    const Handle = struct { ptr: *anyopaque };
    const Options = struct { count: usize };
    const Input = union(enum) { data: []const u8, done };
    pub fn start() usize {
        var x: u8 = 3;
        return run(.{ .ptr = &x });
    }
    fn run(h: Handle) usize {
        var buf = [_]u8{3};
        var n: usize = 0;
        while (n < 4) {
            const bytes = read(h, .{ .data = &buf }, .{ .count = 2 }) catch return 0;
            n += bytes.len;
        }
        return n;
    }
    var saved: []const u8 = undefined;
    fn read(h: Handle, input: Input, opts: Options) ![]const u8 {
        const p: *u8 = @ptrCast(h.ptr);
        if (p.* != input.data[0] or opts.count != 2) return error.Bad;
        return "ok";
    }
}.start, 4 };

pub const case_4186 = .{ struct {
    fn get(p: *u8, fail: bool) error{Bad}!u64 {
        p.* += 1;
        if (fail) return error.Bad;
        return 33;
    }
    fn read(p: *u8, fail: bool) u8 {
        const size = get(p, fail) catch {
            p.* += 7;
            return 11;
        };
        p.* += 3;
        return @intCast(size + p.*);
    }
    fn choose(p: *u8, n: u8) u8 {
        const a = if (n == 0) {
            p.* += 2;
            return 13;
        } else n;
        const b = if (a == 1) a else {
            p.* += 5;
            return 17;
        };
        p.* += 9;
        return b + 20;
    }
    pub fn start() u8 {
        var x: u8 = 0;
        if (read(&x, true) != 11 or x != 8) return 1;
        if (read(&x, false) != 45 or x != 12) return 2;
        if (choose(&x, 0) != 13 or x != 14) return 3;
        if (choose(&x, 2) != 17 or x != 19) return 4;
        if (choose(&x, 1) != 21 or x != 28) return 5;
        return 42;
    }
}.start, 42 };

pub const case_4187 = .{ struct {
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
    pub fn start() u8 {
        if ((send("a", 0) catch return 1) != null) return 2;
        if (send("aaa", 9)) |_| return 3 else |_| {}
        const h = (send("a", 6) catch return 4) orelse return 5;
        const s = (send("aa", 2) catch return 6) orelse return 7;
        const t = (send("aaa", 2) catch return 8) orelse return 9;
        if (h.a != 6 or h.b.len != 3 or s[1].a != 7) return 10;
        return @intCast(26 + sum(t));
    }
}.start, 42 };

pub const case_4188 = .{ struct {
    const Item = struct { text: []const u8 };
    fn parse(comptime bytes: []const u8) Item {
        return .{ .text = bytes };
    }
    pub fn start() usize {
        const a = comptime parse("a");
        const b = comptime parse("bc");
        const c = comptime parse("a");
        return a.text.len + 10 * b.text.len + 100 * c.text.len;
    }
}.start, 121 };

pub const case_4189 = .{ struct {
    pub fn start() usize {
        const p: *u8 = @ptrFromInt(0x1234_5678_9abc_def1);
        const many: *const [*]u8 = @ptrCast(&p);
        const absent: ?*u8 = null;
        const other: *const ?*i8 = @ptrCast(&absent);
        if (other.* != null) return 0;
        const opaque_ptr: *const *anyopaque = &@ptrFromInt(0x3000);
        const opt: *const ?*anyopaque = opaque_ptr;
        const loaded = opt.*;
        comptime if (@TypeOf(loaded) != ?*anyopaque or @intFromPtr(loaded) != 0x3000) @compileError("bad view");
        return @intFromPtr(many.*);
    }
}.start, 1311768467463790321 };

pub const case_4190 = .{ struct {
    const State = packed struct {
        base: Base,
        const Base = enum(u3) { a, b, c = 7 };
        const count = @typeInfo(Base).@"enum".field_values.len * 2 - 1;
    };
    pub fn start() u8 {
        return State.count;
    }
}.start, 5 };

pub const case_4191 = .{ struct {
    const E = enum(i200) { other = 7, min = -(1 << 199) };
    fn read(e: E) u8 {
        const n = @backingInt(e);
        if (@TypeOf(n) != i200) return 1;
        return if (n == -(1 << 199)) 42 else 2;
    }
    pub fn start() u8 {
        return read(.min);
    }
}.start, 42 };

pub const case_4192 = .{ struct {
    const Cell = extern struct { n: u32, extra: u16 };
    fn View(comptime P: type) type {
        const info = @typeInfo(P).pointer;
        return @Pointer(.slice, info.attrs, info.child, null);
    }
    fn view(items: anytype) View(@TypeOf(items)) {
        if (@typeInfo(@TypeOf(items)).pointer.sentinel_ptr == null) return items;
        return items.ptr[0 .. items.len + 1];
    }
    pub fn start() usize {
        var cells: [3]Cell align(8) = undefined;
        const slice: []align(8) Cell = &cells;
        const ro: []align(8) const Cell = slice;
        const dst = view(slice);
        dst[1].n = 39;
        const src = view(ro);
        const info = @typeInfo(@TypeOf(src)).pointer;
        if (info.attrs.@"align" != 8) return 1;
        return src[1].n + src.len;
    }
}.start, 42 };

pub const case_4193 = .{ struct {
    const Fail = struct { code: u8, why: []const u8 };
    fn ErrOr(comptime T: type) type {
        return union(enum) { value: T, err: Fail };
    }
    fn text(n: u8) !ErrOr([]const u8) {
        if (n > 9) return error.Big;
        return if (n != 0) .{ .value = "hello" } else .{ .err = .{ .code = 7, .why = "zero" } };
    }
    fn bytes(buf: []u8) ErrOr([]u8) {
        return .{ .value = buf[0..2] };
    }
    pub fn start() u8 {
        var raw = [_]u8{ 1, 2, 3 };
        switch (bytes(&raw)) {
            .value => |v| v[1] = 9,
            .err => return 1,
        }
        if (raw[1] != 9) return 2;
        var sum: usize = raw[1];
        switch (text(1) catch return 3) {
            .value => |v| sum += v.len,
            .err => return 4,
        }
        switch (text(0) catch return 5) {
            .value => return 6,
            .err => |e| sum += e.code + e.why.len,
        }
        if (text(10)) |_| return 7 else |err| if (err != error.Big) return 8;
        return @intCast(sum + 17);
    }
}.start, 42 };

pub const case_4194 = .{ struct {
    pub fn start() u8 {
        if (true or b: {
            @branchHint(.hot);
            break :b false;
        }) return 7;
        return 0;
    }
}.start, 7 };

pub const case_4195 = .{ struct {
    const Item = union(enum) { n: u8, char: u21 };
    fn view(comptime T: type, bytes: [*]align(8) u8) error{Failed}![]T {
        const p: [*]T = @ptrCast(bytes);
        return p[0..2];
    }
    pub fn start() u8 {
        var data: [32]u8 align(8) = undefined;
        const items = view(Item, &data) catch return 1;
        items[0] = .{ .char = 0x10001 };
        items[1] = .{ .n = 42 };
        if (items[0].char != 0x10001) return 2;
        return items[1].n;
    }
}.start, 42 };

pub const case_4196 = .{ struct {
    const Menu = struct {
        pub const Drink = packed struct {
            hot: bool = false,
            sweet: bool = true,
            pub const tea: Drink = .{ .hot = true, .sweet = false };
            pub const milk: Drink = .{ .hot = false, .sweet = true };
        };
        pub fn price(comptime d: Drink) u8 {
            return if (d.hot) 2 else if (d.sweet) 4 else 0;
        }
    };
    pub fn start() u8 {
        var total: u8 = 0;
        inline for ([_]Menu.Drink{ .milk, .tea }) |d| {
            total = total * 10 + Menu.price(d);
        }
        return total;
    }
}.start, 42 };

pub const case_4197 = .{ struct {
    fn read(comptime T: type, ptr: T) u8 {
        const p = @typeInfo(T).pointer;
        if (p.size != .one or @typeInfo(p.child).array.len != 2) return 0;
        const a = ptr.*;
        return a[1][2];
    }
    fn pair(a: anytype, b: anytype) u8 {
        const T = @TypeOf(a, b);
        return read(T, a) + read(T, b);
    }
    pub fn start() u8 {
        const a = [2][3]u8{ .{ 1, 2, 3 }, .{ 4, 5, 10 } };
        const b = [2][3]u8{ .{ 6, 7, 8 }, .{ 9, 10, 32 } };
        return pair(&a, &b);
    }
}.start, 42 };

pub const case_4198 = .{ struct {
    pub fn start() usize {
        return @sizeOf([3]*const fn (u8) bool);
    }
}.start, 24 };

pub const case_4199 = .{ struct {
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
}.selectedNew, 3 };
