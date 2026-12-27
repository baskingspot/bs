//! exit: 0
//! stdout: "476\n6\n6765\n55\n258\n55\n18\n28739\n1228\n606\n179668\n88\n582\n708\n710\n11200\n3027\n0\n0\n0\n1478\n70\n6150817\n"
// Comptime calls repeated often enough for bs's comptime evaluator to run
// them from lowered IR instead of the ZIR walker; the results must be the
// walker's (and upstream's).
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

const Class = enum(u8) { other, digit, lower, upper, space };

fn classify(c: u8) Class {
    return switch (c) {
        '0'...'9' => .digit,
        'a'...'z' => .lower,
        'A'...'Z' => .upper,
        ' ', '\t', '\n' => .space,
        else => .other,
    };
}

fn weight(c: u8) ?u16 {
    const class = classify(c);
    if (class == .other) return null;
    var w: u16 = @intFromEnum(class);
    var i: u8 = 0;
    while (i < c % 7) : (i += 1) w += i;
    return w;
}

const table = blk: {
    @setEvalBranchQuota(100000);
    var t: [256]u16 = undefined;
    for (&t, 0..) |*e, c| e.* = weight(@intCast(c)) orelse 0;
    break :blk t;
};

const Acc = struct { sum: u32, count: u8 };

/// Mutates its caller's memory through a pointer.
fn accumulate(acc: *Acc, v: u32) void {
    acc.sum += v;
    acc.count +%= 1;
}

const counted = blk: {
    var acc: Acc = .{ .sum = 0, .count = 0 };
    for (0..6) |k| accumulate(&acc, @intCast(k * k));
    break :blk acc;
};

// A captured reference to a copy outlives the call, even after the
// evaluator takes over. Coercing a pointer to a var to *const would not.
fn freeze(value: u32) *const u32 {
    const frozen = value;
    return &frozen;
}

fn snapshots() type {
    var refs: [12]*const u32 = undefined;
    for (&refs, 0..) |*p, i| p.* = freeze(@intCast(i));
    const saved = refs;
    return struct {
        const values = saved;
    };
}

comptime {
    for (snapshots().values, 0..) |ptr, i| {
        if (ptr.* != i) @compileError("wrong snapshot");
    }
}

fn fibIter(n: u32) u32 {
    var a: u32 = 0;
    var b: u32 = 1;
    var i: u32 = 0;
    outer: while (true) : (i += 1) {
        if (i == n) break :outer;
        const next = b;
        b +%= a;
        a = next;
    }
    return a;
}

fn checkedDiv(a: u32, b: u32) error{DivByZero}!u32 {
    if (b == 0) return error.DivByZero;
    return a / b;
}

fn sumQuotients(n: u32) u32 {
    var s: u32 = 0;
    for (0..n) |d| s += checkedDiv(100, @intCast(d)) catch 0;
    return s;
}

fn addTen(count: *u32) void {
    count.* += 10;
}

/// Bumps a counter in caller memory, then calls through a function
/// pointer: an evaluator that gives up after the first write must undo it
/// before the walker runs the call again.
fn bump(count: *u32, k: u8, f: *const fn (*u32) void) void {
    count.* += 1;
    if (k == 6) f(count);
}

const bumped = blk: {
    var count: u32 = 0;
    for (0..8) |k| bump(&count, @intCast(k), &addTen);
    break :blk count;
};

fn sumOf(comptime T: type, xs: []const T) T {
    var s: T = 0;
    for (xs) |x| s +%= x;
    return s;
}

fn eqlOf(comptime T: type, a: []const T, b: []const T) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (x != y) return false;
    return true;
}

fn addOf(comptime T: type, a: T, b: T) T {
    return a +% b;
}

fn twice(x: anytype) @TypeOf(x) {
    return x *% 2;
}

fn bitsOf(T: type, n: u16) u16 {
    return @bitSizeOf(T) * n;
}

/// Generic functions run per specialization: the comptime arguments'
/// values and the other arguments' types.
const generic = blk: {
    @setEvalBranchQuota(10000);
    var t: u64 = 0;
    const words = [_][]const u8{ "alpha", "beta", "gamma", "beta", "delta", "epsilon", "zeta", "eta", "theta", "beta", "iota", "kappa" };
    for (words, 0..) |w, i| {
        t += sumOf(u8, w);
        if (eqlOf(u8, w, "beta")) t += 1000;
        t += addOf(u16, 7, @intCast(w.len * i));
        t += addOf(u8, 250, @intCast(i));
        t += twice(@as(u32, @intCast(w.len + i)));
        t += twice(@as(u8, 120 + @as(u8, @intCast(i))));
        t += bitsOf(u32, @intCast(i)) + bitsOf([3]u8, 1);
    }
    for (0..6) |k| t += sumOf(u16, &.{ @intCast(k), 1000, 2000 });
    break :blk t;
};

/// The walker types an `if` by the branch it takes; runtime analysis
/// would give it the peer type of both.
fn branchSize(c: bool, k: u32) u32 {
    const x = if (c) @as(u8, 255) else @as(u16, 300);
    return @sizeOf(@TypeOf(x)) * 100 + k;
}

const peer = blk: {
    var t: u32 = 0;
    for (0..8) |k| t += branchSize(k % 2 == 0, @intCast(k));
    break :blk t;
};

/// Loops long enough for the evaluator to take them over from the walker
/// midway (on-stack replacement): reading the walker's variables, the
/// elements of a comptime_int slice, a narrowing that only a known value
/// allows, and leaving the loop by a break with a value.
const osr_table = blk: {
    @setEvalBranchQuota(100000);
    const vals: []const comptime_int = &.{ 3, 1, 4, 1, 5, 9, 2, 6, 5, 3, 5, 8, 9, 7, 9 };
    var t: [600]u16 = undefined;
    var acc: Acc = .{ .sum = 0, .count = 0 };
    for (&t, 0..) |*e, i| {
        var x: u16 = i;
        const v: u8 = @intCast(vals[i % vals.len]);
        x ^= v;
        accumulate(&acc, x);
        e.* = x;
    }
    var k: usize = 0;
    const found = while (k < t.len) : (k += 1) {
        if (t[k] > 590) break k;
    } else 0;
    break :blk .{ t[599], acc.sum, acc.count, found };
};

/// A return from inside a long loop of a function called once.
fn firstAbove(limit: u32) u32 {
    var i: u32 = 0;
    while (true) : (i += 1) {
        if (i *% i > limit) return i;
    }
}

/// The evaluator gives up on comparing floats after the loop has written
/// the walker's memory many times; the walker must run the loop on from
/// where the evaluator took it over.
const osr_abort = blk: {
    @setEvalBranchQuota(100000);
    var count: u32 = 0;
    var f: f32 = 0.5;
    for (0..700) |k| {
        count += 1;
        if (k == 500 and f < 1.0) {
            count += 10;
            f = 2.0;
        }
    }
    break :blk count;
};

/// A long loop whose body makes types late, once the evaluator would run
/// it: a declared one, and an anonymous struct literal's.
const osr_types = blk: {
    @setEvalBranchQuota(100000);
    var sum: usize = 0;
    for (0..600) |i| {
        if (i % 300 == 299) {
            const T = struct { a: [4]u8, b: u16 };
            sum += @sizeOf(T);
            const lit = .{ .a = i, .b = sum };
            sum += lit.a + lit.b;
        } else sum += 1;
    }
    break :blk sum;
};

/// @min of comptime-known integers has the type that fits its value, so
/// `+% 1` wraps there: 0 for every argument of the form 2^k - 1, also
/// once the evaluator would run the calls.
fn minWrap(x: u64) u64 {
    var v = x;
    _ = &v;
    return @min(v, v) +% 1;
}
const min_wrap = blk: {
    var s: u64 = 0;
    for ([_]u64{ 15, 7, 3, 255, 1, 31, 63, 127 }) |a| s += minWrap(a);
    break :blk s;
};

/// Integers past 64 bits, which the evaluator computes on without interning
/// them: `wide_table`'s comptime results are those of the same calls at run
/// time.
fn wide(comptime T: type, comptime U: type, a: T, b: T) u128 {
    const bits = @bitSizeOf(T);
    var h: u128 = 0;
    const add, const add_o = @addWithOverflow(a, b);
    const sub, const sub_o = @subWithOverflow(a, b);
    const mul, const mul_o = @mulWithOverflow(a, b);
    const sh: u7 = @truncate(@as(U, @bitCast(b)));
    const amount: u7 = if (sh < bits) sh else 1;
    const d: T = if (b <= 0) 1 else b;
    const parts = [_]T{ add, sub, mul, a & b, a | b, a ^ b, ~a, a << amount, a >> amount, @divTrunc(if (a < 0) ~a else a, d), @rem(if (a < 0) ~a else a, d) };
    for (parts) |p| h = h *% 0x10000000000000000000000000000159 +% @as(U, @bitCast(p));
    const flags: u32 = @as(u32, add_o) | @as(u32, sub_o) << 1 | @as(u32, mul_o) << 2 |
        @as(u32, @intFromBool(a < b)) << 3 | @as(u32, @intFromBool(a == b)) << 4 | @as(u32, @intFromBool(a >= b)) << 5;
    h = h *% 31 +% flags;
    const low: i65 = @truncate(@as(i130, a));
    if (low >= 0) h +%= @intCast(low) else h -%= @intCast(-%(low +% 1));
    return h;
}
const edges = [_]u128{ 0, 1, 5, 0xffffffffffffffff, 1 << 64, (1 << 100) + 12345, (1 << 127) - 1, 1 << 127, (1 << 128) - 2, (1 << 128) - 1 };
fn wideTable() [edges.len * edges.len * 4]u128 {
    @setEvalBranchQuota(100000);
    var t: [edges.len * edges.len * 4]u128 = undefined;
    var n: usize = 0;
    for (edges) |a| for (edges) |b| {
        t[n] = wide(u128, u128, a, b);
        t[n + 1] = wide(i128, u128, @bitCast(a), @bitCast(b));
        t[n + 2] = wide(u101, u101, @truncate(a), @truncate(b));
        t[n + 3] = wide(i77, u77, @bitCast(@as(u77, @truncate(a))), @bitCast(@as(u77, @truncate(b))));
        n += 4;
    };
    return t;
}
const wide_table = wideTable();

/// Locals passed by address to a callee that only loads and stores them stay
/// in the caller's frame, through another call too.
fn addCarry(lo: *u64, hi: *u8, by: u64) void {
    const sum, const carry = @addWithOverflow(lo.*, by);
    lo.* = sum;
    hi.* += carry;
}
fn bumpTwice(lo: *u64, hi: *u8, by: u64) void {
    addCarry(lo, hi, by);
    addCarry(lo, hi, by);
}
/// This one keeps the address, so the local needs one.
fn keep(slot: *[2]*u64, p: *u64) void {
    p.* += 1;
    slot[p.* % 2] = p;
}
fn passLocals(n: u64) u64 {
    var lo: u64 = n *% 0x5555555555555555;
    var hi: u8 = 0;
    bumpTwice(&lo, &hi, 0x6000000000000000 + n);
    var slot: [2]*u64 = .{ &lo, &lo };
    keep(&slot, &lo);
    slot[0].* +%= 7;
    addCarry(&lo, &hi, 0xf000000000000000);
    return lo *% 31 +% hi;
}
fn passTable() [40]u64 {
    var t: [40]u64 = undefined;
    for (&t, 0..) |*e, i| e.* = passLocals(i);
    return t;
}
const pass_table = passTable();

/// Taking the address of a union's field aborts the evaluator's run after the
/// callee stored to its caller's local, which the walker's run of the call
/// must then find as it was.
const marks = [2]u32{ 5, 1 };
const Mark = extern union { four: u32, half: u16 };
const last: Mark = .{ .four = 4 };
fn addMark(total: *u32, k: u32, end: *const Mark) void {
    total.* += k;
    const mark = &marks[@intFromBool(k % 32 != 31)];
    total.* += if (k % 32 != 31) mark.* else (&end.four).*;
}
fn addTwice(k: u32) u32 {
    var total: u32 = 0;
    addMark(&total, k, &last);
    addMark(&total, 3, &last);
    return total;
}
const undone = blk: {
    var all: u32 = 0;
    for (0..50) |k| all += addTwice(@intCast(k));
    break :blk all;
};

/// A function that calls generic ones, whose results' types their arguments
/// give.
fn firstOr(items: anytype, comptime n: usize, default: @TypeOf(items[0])) @TypeOf(items[0]) {
    return if (n < items.len) items[n] else default;
}
fn callsGeneric(x: u8) u32 {
    const three = [_]u8{ x, x + 1, x + 2 };
    const one = [_]u16{x};
    return firstOr(three, 1, 0) + @as(u32, firstOr(one, 1, 3)) - firstOr(&three, 0, 9);
}
const called_generic = blk: {
    var sum: u32 = 3;
    for (0..16) |x| sum += callsGeneric(@intCast(x));
    break :blk sum + 3;
};

fn main() callconv(.c) noreturn {
    var s: u32 = 0;
    for (table) |w| s += w;
    rt.printInt(s);
    rt.printInt(counted.count);
    rt.printInt(comptime fibIter(20));
    rt.printInt(comptime blk: {
        var t: u32 = 0;
        for (0..11) |n| t = fibIter(@intCast(n));
        break :blk t;
    });
    rt.printInt(comptime sumQuotients(8));
    rt.printInt(counted.sum);
    rt.printInt(bumped);
    rt.printInt(generic);
    rt.printInt(peer);
    rt.printInt(osr_table[0]);
    rt.printInt(osr_table[1]);
    rt.printInt(osr_table[2]);
    rt.printInt(osr_table[3]);
    rt.printInt(comptime firstAbove(500000));
    rt.printInt(osr_abort);
    rt.printInt(osr_untaken);
    rt.printInt(osr_types);
    rt.printInt(min_wrap);
    var differ: u32 = 0;
    for (wide_table, wideTable()) |a, b| differ += @intFromBool(a != b);
    rt.printInt(differ);
    differ = 0;
    for (pass_table, passTable()) |a, b| differ += @intFromBool(a != b);
    rt.printInt(differ);
    rt.printInt(undone);
    rt.printInt(called_generic);
    rt.printInt(comptime freshMemory({}));
    rt.exit(0);
}

/// A loop of a function called from a declaration whose untaken paths
/// would be compile errors: `try` in a function that returns no error, and
/// `orelse @compileError`. Upstream analyzes only the paths taken.
fn nextByte(it: *[]const u8) error{Short}!u8 {
    if (it.len == 0) return error.Short;
    const b = it.*[0];
    it.* = it.*[1..];
    return b;
}
fn byteWeight(k: u8) ?u32 {
    return if (k < 8) k + 1 else null;
}
fn sumWeights() u32 {
    @setEvalBranchQuota(100000);
    var data: [700]u8 = undefined;
    for (&data, 0..) |*d, i| d.* = @intCast(i % 7);
    var it: []const u8 = &data;
    var total: u32 = 0;
    var n = it.len;
    while (n > 0) : (n -= 1) {
        const v = try nextByte(&it);
        total += v * (byteWeight(v) orelse @compileError("no weight"));
    }
    return total;
}
const osr_untaken = sumWeights();

/// Two calls with the same arguments whose results point to comptime memory
/// through an error union or a union: each call has its own memory.
const Either = union(enum) { p: *u32, n: u32 };
fn orError(comptime n: u32) error{A}!*u32 {
    comptime var x = n;
    return &x;
}
fn orInt(comptime n: u32) Either {
    comptime var x = n;
    return .{ .p = &x };
}
fn freshMemory(comptime _: void) u32 {
    const a = orError(5) catch unreachable;
    a.* += 1;
    const b = orError(5) catch unreachable;
    b.* += 10;
    const c = orInt(7);
    c.p.* += 1;
    const d = orInt(7);
    d.p.* += 10;
    return a.* * 1_000_000 + b.* * 10_000 + c.p.* * 100 + d.p.*;
}
