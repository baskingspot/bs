//! Random programs against an evaluator of their own, for the passes that
//! rewrite the IR of a function before and as a backend lowers it: inline,
//! unroll, sroa, rewrite, forward, prove, deadblock and elide
//! (src/codegen/). A case is a few functions over integers, structs,
//! arrays and pointers that may alias, in the shapes the passes look for:
//! calls with constant arguments, loops of few iterations, copies of
//! memory that is written later, aggregates returned and passed, blocks
//! with several values, checks that hold.
//!
//! `Machine` runs a case from its syntax tree, with memory as a list of
//! scalars and copies made where the language has them, so it shares
//! nothing with the compiler. The test compiles all cases into one program
//! in memory, which runs each for `n_inputs` inputs and writes what it
//! observed: the calls of `note` in order, the result or the panic and its
//! operands, and all memory after. A case that differs is reduced and
//! printed.

const std = @import("std");
const Io = std.Io;
const Writer = Io.Writer;
const Allocator = std.mem.Allocator;

const Ty = enum {
    bool,
    u3,
    i5,
    u8,
    i8,
    u16,
    i32,
    u32,
    u64,
    i64,
    usize,
    u100,
    i100,
    f32,
    f64,
    /// Two registers wide, a register wide, packed, and in memory.
    S,
    T,
    B,
    N,
    A,
    W,
    R,
    /// Two parts that are in memory each.
    M,
    /// Memory that a `W` or `P` in it can overlap another in.
    V,
    P,
    /// Optionals of a scalar, a small struct and one in memory.
    Ou,
    Os,
    On,
    /// Tagged unions in memory, one with a payload in it too.
    U,
    J,
    /// Floats, and vectors of them and of integers.
    D,
    X,
    Y,
    Z,
    L,
    C,
    E,
    F,
    H,
    Q,
    /// Numbers two registers wide, and of half the size.
    O,
    /// Those as fields.
    K,
    /// Slices, one that may be missing, and one with a position.
    Qu,
    Qs,
    Oq,
    I,
    /// The global's.
    G,
    /// A function's result only.
    void,
};

const Repeated = struct { len: u8, child: Ty };

const Info = union(enum) {
    int: struct { bits: u8, signed: bool },
    /// Its value is its bits.
    float: u8,
    /// Fields `a`, `b` and so on.
    fields: []const Ty,
    array: Repeated,
    vector: Repeated,
    /// Whether it is set, then the payload.
    optional: []const Ty,
    /// The active one of `a`, `b` and so on, then all of them.
    @"union": []const Ty,
    /// Where its elements are, then how many.
    slice: Ty,
};

fn infoOf(t: Ty) Info {
    return switch (t) {
        .bool => .{ .int = .{ .bits = 1, .signed = false } },
        .u3 => .{ .int = .{ .bits = 3, .signed = false } },
        .i5 => .{ .int = .{ .bits = 5, .signed = true } },
        .u8 => .{ .int = .{ .bits = 8, .signed = false } },
        .i8 => .{ .int = .{ .bits = 8, .signed = true } },
        .u16 => .{ .int = .{ .bits = 16, .signed = false } },
        .i32 => .{ .int = .{ .bits = 32, .signed = true } },
        .u32 => .{ .int = .{ .bits = 32, .signed = false } },
        .u64, .usize => .{ .int = .{ .bits = 64, .signed = false } },
        .i64 => .{ .int = .{ .bits = 64, .signed = true } },
        .u100 => .{ .int = .{ .bits = 100, .signed = false } },
        .i100 => .{ .int = .{ .bits = 100, .signed = true } },
        .S => .{ .fields = &.{ .u8, .u32, .i8 } },
        .T => .{ .fields = &.{ .u16, .u8 } },
        .B => .{ .fields = &.{ .u3, .i5, .u8 } },
        .N => .{ .fields = &.{ .S, .T, .A, .u64 } },
        .A => .{ .array = .{ .len = 4, .child = .u8 } },
        .W => .{ .array = .{ .len = 5, .child = .u32 } },
        .R => .{ .array = .{ .len = 3, .child = .S } },
        .V => .{ .array = .{ .len = 7, .child = .u32 } },
        .P => .{ .array = .{ .len = 2, .child = .u32 } },
        .Ou => .{ .optional = &.{.u32} },
        .Os => .{ .optional = &.{.S} },
        .On => .{ .optional = &.{.N} },
        .U => .{ .@"union" = &.{ .u8, .S, .W } },
        .J => .{ .@"union" = &.{ .u32, .void, .T, .f64 } },
        .K => .{ .fields = &.{ .Ou, .U, .Os, .u16, .Oq } },
        .f32 => .{ .float = 32 },
        .f64 => .{ .float = 64 },
        .D => .{ .fields = &.{ .f64, .f32 } },
        .X => .{ .vector = .{ .len = 4, .child = .u32 } },
        .Y => .{ .vector = .{ .len = 4, .child = .f32 } },
        .Z => .{ .vector = .{ .len = 16, .child = .u8 } },
        .L => .{ .vector = .{ .len = 2, .child = .f64 } },
        .C => .{ .vector = .{ .len = 16, .child = .i8 } },
        .E => .{ .vector = .{ .len = 8, .child = .u16 } },
        .F => .{ .vector = .{ .len = 4, .child = .i32 } },
        .H => .{ .vector = .{ .len = 2, .child = .u64 } },
        .Q => .{ .vector = .{ .len = 8, .child = .u32 } },
        .O => .{ .fields = &.{ .u100, .i64, .i100, .f32 } },
        .Qu => .{ .slice = .u32 },
        .Qs => .{ .slice = .S },
        .Oq => .{ .optional = &.{.Qu} },
        .I => .{ .fields = &.{ .Qu, .usize } },
        .G => .{ .fields = &.{ .N, .N, .R, .V, .B, .M, .K, .On, .J, .I, .Qs, .D, .X, .Y, .Z, .L, .C, .E, .F, .H, .Q, .O } },
        .M => .{ .fields = &.{ .W, .W } },
        .void => .{ .fields = &.{} },
    };
}

fn isScalar(t: Ty) bool {
    return infoOf(t) == .int or infoOf(t) == .float;
}

/// Whether there are atomic operations of a `t`.
fn isAtomic(t: Ty) bool {
    return switch (t) {
        .u8, .i8, .u16, .i32, .u32, .u64, .i64, .usize => true,
        else => false,
    };
}

fn isFloat(t: Ty) bool {
    return infoOf(t) == .float;
}

fn isVector(t: Ty) bool {
    return infoOf(t) == .vector;
}

fn toFloat(comptime F: type, v: i128) F {
    return @bitCast(@as(@Int(.unsigned, @bitSizeOf(F)), @intCast(v)));
}

fn Float(comptime t: Ty) type {
    return switch (t) {
        .f32 => f32,
        .f64 => f64,
        else => unreachable,
    };
}

fn fromFloat(v: anytype) i128 {
    return @as(@Int(.unsigned, @bitSizeOf(@TypeOf(v))), @bitCast(v));
}

fn widened(t: Ty, v: i128) f64 {
    return switch (t) {
        .f32 => toFloat(f32, v),
        else => toFloat(f64, v),
    };
}

/// `v`, a number, as a `t`.
fn rounded(t: Ty, v: anytype) i128 {
    return switch (t) {
        inline .f32, .f64 => |tag| {
            const F = Float(tag);
            return fromFloat(@as(F, if (@typeInfo(@TypeOf(v)) == .float) @floatCast(v) else @floatFromInt(v)));
        },
        else => unreachable,
    };
}

fn isSlice(t: Ty) bool {
    return infoOf(t) == .slice;
}

/// Whether Sema may know that a place in a `t` is not there.
fn mayMiss(t: Ty) bool {
    if (hasTag(t) or isSlice(t)) return true;
    for (0..partCount(t)) |k| if (mayMiss(partType(t, k))) return true;
    return false;
}

/// Whether a part of a `t` may not be there.
fn hasTag(t: Ty) bool {
    return switch (infoOf(t)) {
        .optional, .@"union" => true,
        else => false,
    };
}

/// How many scalars a value of `t` is.
fn leaves(t: Ty) u32 {
    return switch (infoOf(t)) {
        .int, .float => 1,
        .fields => |fields| {
            var n: u32 = 0;
            for (fields) |f| n += leaves(f);
            return n;
        },
        .optional, .@"union" => |parts| {
            var n: u32 = 1;
            for (parts) |p| n += leaves(p);
            return n;
        },
        .array, .vector => |a| a.len * leaves(a.child),
        .slice => 2,
    };
}

/// The most scalars an expression's value has: a `K`'s.
const max_leaves = 20;
const Value = [max_leaves]i128;

fn partType(t: Ty, k: usize) Ty {
    return switch (infoOf(t)) {
        .int, .float => unreachable,
        .fields, .optional, .@"union" => |parts| parts[k],
        .array, .vector => |a| a.child,
        .slice => |child| child,
    };
}

fn partCount(t: Ty) usize {
    return switch (infoOf(t)) {
        .int, .float, .slice => 0,
        .fields, .optional, .@"union" => |parts| parts.len,
        .array, .vector => |a| a.len,
    };
}

/// Whether a `ty` can be some of the elements of a `t`.
fn slices(t: Ty, ty: Ty) bool {
    if (infoOf(ty) == .array and isSlice(t)) return partType(t, 0) == partType(ty, 0);
    if (infoOf(t) != .array or infoOf(ty) != .array) return false;
    const a = infoOf(t).array;
    const b = infoOf(ty).array;
    return a.child == b.child and b.len < a.len;
}

fn partStart(t: Ty, k: usize) u32 {
    var n: u32 = @intFromBool(hasTag(t));
    for (0..k) |i| n += leaves(partType(t, i));
    return n;
}

/// The value of the low bits of `v` that `t` has.
fn wrap(t: Ty, v: anytype) i128 {
    const int = infoOf(t).int;
    const span = @as(i256, 1) << @intCast(int.bits);
    const low = @mod(@as(i256, v), span);
    return @intCast(if (int.signed and low >= span >> 1) low - span else low);
}

fn fits(t: Ty, v: i256) bool {
    return wrap(t, v) == v;
}

const Bin = enum { add_wrap, sub_wrap, mul_wrap, add_sat, sub_sat, mul_sat, add, sub, mul, bit_and, bit_or, xor, div, rem, div_trunc, div_floor, mod, shl, shr };
const Fun = enum { neg, abs, sqrt, floor, ceil, trunc, min, max };
const Atomic = enum { load, Xchg, Add, Sub, And, Nand, Or, Xor, Max, Min, cas };
const Cmp = enum { lt, lte, eq, gte, gt, neq };

const Expr = struct {
    ty: Ty,
    /// Of an `init` or `wrap`: without its type, where the type it goes to
    /// says that. It is then built where it goes, a part at a time.
    bare: bool = false,
    op: union(enum) {
        lit: i128,
        read: Place,
        bin: struct { tag: Bin, l: *Expr, r: *Expr },
        not: *Expr,
        cast: struct { tag: enum { as, truncate, int_cast, bit_cast, from_bool, float_cast, from_int, to_int, clz, ctz, popcount, byte_swap, bit_reverse, abs }, of: *Expr },
        /// Of floats, and `min` and `max` of anything. Those have an `r`.
        fun: struct { tag: Fun, l: *Expr, r: ?*Expr },
        /// What `of` was. A `cas` is `other` where it did write.
        atomic: struct { tag: Atomic, of: Place, by: ?*Expr, new: ?*Expr = null, other: ?*Expr = null },
        /// Inline assembly, see `prelude`, that also writes registers it
        /// says it does. One of `swapped` writes `of`.
        assembly: struct { tag: enum { minus, twice, swapped }, trash: u4, l: *Expr, r: ?*Expr = null, of: ?Place = null },
        /// Of vectors.
        splat: *Expr,
        select: struct { tag: Cmp, l: *Expr, r: *Expr, t: *Expr, e: *Expr },
        /// An element of `b` for a negative number.
        shuffle: struct { a: *Expr, b: *Expr, mask: []const i8 },
        reduce: struct { tag: enum { And, Or, Xor, Add, Mul, Min, Max }, of: *Expr },
        /// `@reduce(.Or, l == r)`, or `.And`.
        some: struct { tag: Cmp, every: bool, l: *Expr, r: *Expr },
        cmp: struct { tag: Cmp, l: *Expr, r: *Expr },
        logic: struct { either: bool, l: *Expr, r: *Expr },
        /// Field 0 of `@addWithOverflow` and the like, or whether field 1
        /// is set.
        overflow: struct { tag: Bin, bit: bool, l: *Expr, r: *Expr },
        cond: struct { c: *Expr, t: *Expr, e: *Expr },
        call: Call,
        /// Every field's or element's.
        init: []*Expr,
        /// An optional or union with part `k`, or null.
        wrap: struct { k: u8, of: *Expr },
        null,
        /// Whether an optional's is set (`k`) or a union's `k` is active.
        is: struct { k: u8, of: *Expr },
        /// `of orelse other`.
        orelse_: struct { of: *Expr, other: *Expr },
        /// Some elements of an array or a slice, to its end without `to`.
        slice: struct { of: Place, from: *Expr, to: ?*Expr },
        /// How many a slice has.
        len: *Expr,
        /// Part `k` of what is not a place.
        part: struct { k: u8, of: *Expr },
        /// `if (of) |local| then else other`, or a `switch` for a union.
        open: struct { k: u8, of: *Expr, local: u16, then: *Expr, other: *Expr },
        /// `b: { stmts; if (c) break :b early; break :b last; }`.
        /// Without the `if` when `c` is a literal.
        block: struct { label: u32, stmts: []Stmt, c: *Expr, early: *Expr, last: *Expr },
    },
};

/// Whether `e` leaves its type out where what it goes to has one.
fn isBare(e: *const Expr) bool {
    return e.bare and switch (e.op) {
        .init => true,
        // An optional's payload says which it is, not the optional.
        .wrap => |x| infoOf(e.ty) != .optional or x.of.op == .init and x.of.bare,
        else => false,
    };
}

const Place = struct {
    ty: Ty,
    base: union(enum) { local: u16, deref: u16, global },
    base_ty: Ty,
    steps: []const Step,

    const Step = union(enum) {
        /// An optional's payload is its field 0.
        field: u8,
        index: *Expr,
        /// `[from..][0..n]`, with the elements a `ty` has.
        slice: struct { from: *Expr, ty: Ty },
    };

    /// Whether it is memory that a slice points to.
    fn throughSlice(p: Place) bool {
        var t = p.base_ty;
        for (p.steps) |s| {
            if (isSlice(t)) return true;
            t = if (s == .slice) s.slice.ty else partType(t, if (s == .field) s.field else 0);
        }
        return false;
    }

    fn isPart(p: Place) bool {
        return p.steps.len != 0 and p.steps[p.steps.len - 1] == .slice;
    }
};

const Call = struct {
    f: u8,
    args: []const Arg,
    /// Of a function that may fail. All but `catch` leave what the call is
    /// in, and stand only where a statement or local is one call.
    handler: enum { none, @"try", @"catch", @"return", @"break" },
    /// What it is instead for `catch`, or returned for `return`.
    other: ?*Expr,

    const Arg = union(enum) { value: *Expr, ptr: Place };
};

const Stmt = union(enum) {
    let: struct { local: u16, value: *Expr },
    let_ptr: struct { local: u16, of: Place },
    /// `var x: T = undefined`, which stores nothing.
    undef: struct { local: u16, ty: Ty },
    /// Of `undefined` where `undef`: `value` is what reads as that.
    assign: struct { to: Place, op: ?Bin, atomic: bool = false, undef: bool = false, value: *Expr },
    /// With `dies`, `then` ends in `@panic`.
    when: struct { c: *Expr, dies: bool = false, then: []Stmt, other: []Stmt },
    pick: struct { on: *Expr, bodies: [3][]Stmt },
    /// `if (of) |local|`, or `|*local|`, with its `else` second, or a
    /// `switch` on a union.
    open: struct { of: *Expr, by_ptr: bool, locals: [4]u16, bodies: [4][]Stmt },
    /// `for (of) |local|`, or `|*local|`.
    each: struct { of: *Expr, by_ptr: bool, local: u16, body: []Stmt },
    /// `@memset(to, value)`, or `@memcpy` or `@memmove` for a slice.
    fill: struct { to: *Expr, value: *Expr, overlaps: bool },
    /// `of.len op= by`, which leaves no more than there were.
    shorten: struct { of: Place, op: Bin, by: *Expr },
    /// `for (start..trips)`, or while the counter is less than `limit`.
    loop: struct { local: u16, start: u8 = 0, trips: u8, limit: ?*Expr, body: []Stmt },
    leave: struct { c: *Expr, how: enum { @"break", @"continue", @"return", fail }, value: ?*Expr },
    note: *Expr,
    call: struct { ty: Ty, call: Call },
    swap: struct { a: Place, b: Place },
    assert: *Expr,
    discard: *Expr,
    @"defer": []Stmt,
};

const Local = struct {
    ty: Ty,
    kind: enum { value, ptr, const_ptr },
    /// Never written after its declaration.
    fixed: bool,
    /// Sema may know its value, and then reports a check on it that fails
    /// as a compile error.
    known: bool,
};

const Func = struct {
    mode: enum { plain, @"noinline", @"inline" },
    n_params: u16,
    /// The parameters first.
    locals: []const Local,
    ret: Ty,
    fails: bool,
    body: []Stmt,
    result: ?*Expr,
    /// The result goes through a local error union, which is `first`
    /// before `result` is computed, or fails if `c`.
    early: ?struct { first: *Expr, c: *Expr } = null,
};

pub const n_inputs = 6;

/// `funcs[0]` runs, and each calls only later ones.
pub const Case = struct {
    funcs: []Func,
    /// What each input's run observes.
    want: [n_inputs]u64,
};

const Input = struct { x: u8, y: u32, z: i8 };
const inputs = [n_inputs]Input{
    .{ .x = 0, .y = 0, .z = 0 },
    .{ .x = 1, .y = 7, .z = -1 },
    .{ .x = 5, .y = 200, .z = 3 },
    .{ .x = 127, .y = 65_536, .z = 127 },
    .{ .x = 200, .y = 3, .z = -128 },
    .{ .x = 255, .y = 0xffff_ffff, .z = 20 },
};

/// The global's scalar `k`, which is a `t`, when input `i`'s run starts.
fn initialScalar(t: Ty, i: usize, k: usize) i128 {
    const v = initial(i, k);
    const f = @as(f64, @floatFromInt(v % 97)) * 0.25 - 6;
    return switch (t) {
        .f32, .f64 => rounded(t, f),
        else => wrap(t, v),
    };
}

fn initial(i: usize, k: usize) u64 {
    const mixed = (k * 0x9e37_79b9 + i * 0x85eb_ca6b) >> 7;
    return if (i < 3) mixed & 3 else mixed;
}

/// The same of an optional's or union's first, the tag.
fn initialTag(t: Ty, i: usize, k: *u32) u8 {
    defer k.* += 1;
    return @intCast(initial(i, k.*) % if (infoOf(t) == .optional) 2 else partCount(t));
}

/// The same of a slice of the global's `V` or `R`: where, and how many.
fn initialSlice(t: Ty, i: usize, k: *u32) struct { u32, u32 } {
    defer k.* += 2;
    const from: u32 = @intCast(initial(i, k.*) % 3);
    const n: u32 = if (t == .Qu) 7 else 3;
    return .{ from, 1 + @as(u32, @intCast(initial(i, k.* + 1) % (n - from))) };
}

/// Of a panic, by the name of its handler.
const Panic = enum(u8) { outOfBounds = 1, integerOverflow, divideByZero, integerOutOfBounds, reachedUnreachable, other, unwrapNull, inactiveUnionField, startGreaterThanEnd, copyLenMismatch, memcpyAlias, integerPartOutOfBounds };

fn fold(trace: u64, v: u64) u64 {
    return (std.math.rotl(u64, trace, 9) ^ v) *% 0x9e37_79b9_7f4a_7c15;
}

/// Not a program to test: it takes too long, or reads what is not there.
const Stop = error{ Invalid, Panicked };

const Machine = struct {
    funcs: []const Func,
    /// What is no longer in scope is `absent`, and not used again.
    mem: []i128,
    top: u32,
    trace: u64 = 0,
    steps: u32 = 0,
    /// Of each block being run, the statement it ended at.
    ends: [128]struct { at: usize, top: u32 } = undefined,
    n_ends: usize = 0,

    const Frame = struct {
        func: *const Func,
        /// Where a value is, or what a pointer points to.
        at: [64]u32,
        result: Value,
    };
    const Flow = enum { next, @"break", @"continue", @"return", fail };
    const undeclared = std.math.maxInt(u32);
    /// No program's value.
    const undefined_leaf = std.math.maxInt(i128);
    /// A part's that is not the active one.
    const absent = undefined_leaf - 1;

    /// Ends the life of all from `top` on.
    fn end(m: *Machine, top: u32) void {
        @memset(m.mem[top..m.top], absent);
    }

    /// Whether a `t` can be read from `v`.
    fn defined(t: Ty, v: []const i128) bool {
        if (hasTag(t)) {
            if (!defined(.u8, v[0..1])) return false;
            for (0..partCount(t)) |k| if (isActive(t, k, v[0])) {
                const part = partType(t, k);
                return defined(part, v[partStart(t, k)..][0..leaves(part)]);
            };
            return true;
        }
        if (isScalar(t)) return v[0] < absent;
        if (isSlice(t)) return v[0] < absent and v[1] < absent;
        for (0..partCount(t)) |k| {
            const part = partType(t, k);
            if (!defined(part, v[partStart(t, k)..][0..leaves(part)])) return false;
        }
        return true;
    }

    fn isActive(t: Ty, k: usize, tag: i128) bool {
        return if (infoOf(t) == .optional) tag == 1 else tag == k;
    }

    fn checkActive(m: *Machine, t: Ty, k: u8, tag: i128) Stop!void {
        if (tag >= absent) return error.Invalid;
        if (!hasTag(t) or isActive(t, k, tag)) return;
        if (infoOf(t) == .optional) return m.panic(.unwrapNull);
        m.note(.u8, tag);
        m.note(.u8, k);
        return m.panic(.inactiveUnionField);
    }

    fn store(m: *Machine, at: u32, v: []const i128) Stop!void {
        // Through a pointer to a part that is gone.
        if (m.mem[at] == absent) return error.Invalid;
        @memcpy(m.mem[at..][0..v.len], v);
    }

    var memory: [1 << 14]i128 = undefined;

    fn run(funcs: []const Func, i: usize, panics: *u32) error{Invalid}!u64 {
        var m: Machine = .{ .funcs = funcs, .mem = &memory, .top = comptime leaves(.G) };
        var k: u32 = 0;
        initLeaves(.G, i, &k, m.mem, true);
        const p = 0;
        const q = if (i % 2 == 1) 0 else comptime leaves(.N);
        var out: Value = undefined;
        const args = [_]u32{ m.push(inputs[i].x), m.push(inputs[i].y), m.push(inputs[i].z), p, q };
        if (m.call(0, &args, &out)) |failed| {
            if (failed) return error.Invalid;
            m.note(.u32, out[0]);
        } else |err| switch (err) {
            error.Panicked => panics.* += 1,
            error.Invalid => return error.Invalid,
        }
        k = 0;
        try m.noteLeaves(.G, &k);
        return m.trace;
    }

    fn push(m: *Machine, v: i128) u32 {
        m.mem[m.top] = v;
        m.top += 1;
        return m.top - 1;
    }

    fn initLeaves(t: Ty, i: usize, k: *u32, mem: []i128, there: bool) void {
        if (isScalar(t)) {
            mem[k.*] = if (there) initialScalar(t, i, k.*) else absent;
            k.* += 1;
            return;
        }
        if (isSlice(t)) {
            const from, const len = initialSlice(t, i, k);
            mem[k.* - 2] = if (there) from * leaves(partType(t, 0)) + partStart(.G, if (t == .Qu) 3 else 2) else absent;
            mem[k.* - 1] = if (there) len else absent;
            return;
        }
        const tag = if (hasTag(t)) initialTag(t, i, k) else 0;
        if (hasTag(t)) mem[k.* - 1] = if (there) tag else absent;
        for (0..partCount(t)) |j| initLeaves(partType(t, j), i, k, mem, there and (!hasTag(t) or isActive(t, j, tag)));
    }

    fn noteLeaves(m: *Machine, t: Ty, k: *u32) error{Invalid}!void {
        const tag = m.mem[k.*];
        if (isScalar(t) or hasTag(t)) {
            if (tag >= absent) return error.Invalid;
            m.note(if (hasTag(t)) .u8 else t, tag);
            k.* += 1;
        }
        if (isSlice(t)) {
            const child = partType(t, 0);
            const len = m.mem[k.* + 1];
            if (tag >= absent or len >= absent) return error.Invalid;
            m.note(.usize, len);
            for (0..@intCast(len)) |j| {
                var at: u32 = @intCast(tag + j * leaves(child));
                try m.noteLeaves(child, &at);
            }
            k.* += 2;
        }
        for (0..partCount(t)) |j| {
            if (!hasTag(t) or isActive(t, j, tag)) try m.noteLeaves(partType(t, j), k) else k.* += leaves(partType(t, j));
        }
    }

    fn note(m: *Machine, t: Ty, v: i128) void {
        // Which NaN it is may differ.
        if (isFloat(t) and std.math.isNan(widened(t, v))) return m.note(.u8, 77);
        const raw: u128 = @bitCast(v);
        m.trace = fold(m.trace, @truncate(raw));
        if (infoOf(t) == .int and infoOf(t).int.bits > 64) m.trace = fold(m.trace, @as(u36, @truncate(raw >> 64)));
    }

    fn panic(m: *Machine, what: Panic) Stop {
        m.note(.u8, @backingInt(what));
        return error.Panicked;
    }

    fn step(m: *Machine) Stop!void {
        m.steps += 1;
        if (m.steps > 20_000) return error.Invalid;
    }

    /// Whether it returned an error.
    fn call(m: *Machine, f: u8, args: []const u32, out: *Value) Stop!bool {
        try m.step();
        const func = &m.funcs[f];
        var frame: Frame = .{ .func = func, .at = @splat(undeclared), .result = undefined };
        @memcpy(frame.at[0..args.len], args);
        var flow = try m.enterBlock(&frame, func.body);
        if (flow == .next) if (func.early) |e| {
            try m.eval(&frame, e.first, out);
            if (try m.scalar(&frame, e.c) != 0) flow = .fail;
        };
        if (flow == .next) if (func.result) |r| try m.eval(&frame, r, out);
        try m.leaveBlock(&frame, func.body);
        switch (flow) {
            .next => {},
            .@"return" => out.* = frame.result,
            .fail => return true,
            // What `Reducer` moved out of its loop.
            .@"break", .@"continue" => return error.Invalid,
        }
        return false;
    }

    /// `x = .{...}`: each part goes where it belongs once it is known, and
    /// those after it see that.
    fn build(m: *Machine, f: *Frame, at: u32, e: *const Expr) Stop!void {
        if (!isBare(e)) {
            var v: Value = undefined;
            try m.eval(f, e, &v);
            return m.store(at, v[0..leaves(e.ty)]);
        }
        if (m.mem[at] == absent) return error.Invalid;
        switch (e.op) {
            .init => |parts| for (parts, 0..) |part, k| try m.build(f, at + partStart(e.ty, k), part),
            .wrap => |x| {
                const old = m.mem[at];
                if (old == undefined_leaf or !isActive(e.ty, x.k, old)) {
                    const all = m.mem[at..][0..leaves(e.ty)];
                    @memset(all, absent);
                    @memset(all[partStart(e.ty, x.k)..][0..leaves(x.of.ty)], undefined_leaf);
                }
                m.mem[at] = if (infoOf(e.ty) == .optional) 1 else x.k;
                try m.build(f, at + partStart(e.ty, x.k), x.of);
            },
            else => unreachable,
        }
    }

    fn block(m: *Machine, f: *Frame, stmts: []const Stmt) Stop!Flow {
        const flow = try m.enterBlock(f, stmts);
        try m.leaveBlock(f, stmts);
        return flow;
    }

    /// Runs `stmts` but for what they defer, which `leaveBlock` runs, once
    /// the value the block gives is known.
    fn enterBlock(m: *Machine, f: *Frame, stmts: []const Stmt) Stop!Flow {
        if (m.n_ends == m.ends.len) return error.Invalid;
        const last = &m.ends[m.n_ends];
        m.n_ends += 1;
        last.* = .{ .at = 0, .top = m.top };
        for (stmts, 0..) |s, i| {
            last.at = i;
            switch (try m.stmt(f, s)) {
                .next => {},
                else => |flow| return flow,
            }
        }
        last.at = stmts.len;
        return .next;
    }

    fn leaveBlock(m: *Machine, f: *Frame, stmts: []const Stmt) Stop!void {
        const last = m.ends[m.n_ends - 1];
        var i = last.at;
        while (i != 0) {
            i -= 1;
            // Nothing leaves a deferred block.
            if (stmts[i] == .@"defer") _ = try m.block(f, stmts[i].@"defer");
        }
        m.end(last.top);
        m.n_ends -= 1;
    }

    fn declare(m: *Machine, f: *Frame, local: u16, v: []const i128) Stop!void {
        if (m.top + v.len > m.mem.len) return error.Invalid;
        f.at[local] = m.top;
        @memcpy(m.mem[m.top..][0..v.len], v);
        m.top += @intCast(v.len);
    }

    fn stmt(m: *Machine, f: *Frame, s: Stmt) Stop!Flow {
        try m.step();
        var v: Value = undefined;
        switch (s) {
            .let => |x| {
                const flow = try m.evalOrLeave(f, x.value, &v);
                if (flow != .next) return flow;
                try m.declare(f, x.local, v[0..leaves(x.value.ty)]);
            },
            .let_ptr => |x| f.at[x.local] = try m.address(f, x.of),
            .undef => |x| {
                @memset(v[0..leaves(x.ty)], undefined_leaf);
                try m.declare(f, x.local, v[0..leaves(x.ty)]);
            },
            .assign => |x| {
                const at = try m.address(f, x.to);
                if (x.op) |op| {
                    const old = m.mem[at];
                    if (old >= absent) return error.Invalid;
                    try m.eval(f, x.value, &v);
                    try m.store(at, &.{try m.binary(op, x.to.ty, old, v[0])});
                } else if (isBare(x.value)) try m.build(f, at, x.value) else {
                    const flow = try m.evalOrLeave(f, x.value, &v);
                    if (flow != .next) return flow;
                    try m.store(at, v[0..leaves(x.to.ty)]);
                }
            },
            .when => |x| {
                const c = try m.scalar(f, x.c) != 0;
                if (!c or !x.dies) return m.block(f, if (c) x.then else x.other);
                const flow = try m.enterBlock(f, x.then);
                if (flow == .next) return m.panic(.other);
                try m.leaveBlock(f, x.then);
                return flow;
            },
            .pick => |x| return m.block(f, x.bodies[@intCast(@min(try m.scalar(f, x.on), 2))]),
            .open => |x| {
                const t = x.of.ty;
                const at = if (x.by_ptr) try m.address(f, x.of.op.read) else at: {
                    try m.eval(f, x.of, &v);
                    try m.declare(f, x.locals[0], v[0..leaves(t)]);
                    break :at f.at[x.locals[0]];
                };
                const tag = m.mem[at];
                if (tag >= absent) return error.Invalid;
                defer if (!x.by_ptr) m.end(at);
                if (infoOf(t) == .optional and tag == 0) return m.block(f, x.bodies[1]);
                const k: usize = if (infoOf(t) == .optional) 0 else @intCast(tag);
                f.at[x.locals[k]] = at + partStart(t, k);
                return m.block(f, x.bodies[k]);
            },
            .each => |x| {
                try m.eval(f, x.of, &v);
                const n = leaves(partType(x.of.ty, 0));
                for (0..@intCast(v[1])) |i| {
                    try m.step();
                    const at: u32 = @intCast(v[0] + i * n);
                    const top = m.top;
                    defer m.end(top);
                    if (x.by_ptr) f.at[x.local] = at else {
                        if (!defined(partType(x.of.ty, 0), m.mem[at..][0..n])) return error.Invalid;
                        try m.declare(f, x.local, m.mem[at..][0..n]);
                    }
                    switch (try m.block(f, x.body)) {
                        .next, .@"continue" => {},
                        .@"break" => break,
                        else => |flow| return flow,
                    }
                }
            },
            .fill => |x| {
                try m.eval(f, x.to, &v);
                const n = leaves(partType(x.to.ty, 0));
                const len: u32 = @intCast(v[1]);
                const to: u32 = @intCast(v[0]);
                try m.eval(f, x.value, &v);
                if (!isSlice(x.value.ty)) {
                    for (0..len) |i| try m.store(@intCast(to + i * n), v[0..n]);
                    return .next;
                }
                const from: u32 = @intCast(v[0]);
                if (v[1] != len) return m.panic(.copyLenMismatch);
                if (len == 0) return .next;
                const size = len * n;
                if (!x.overlaps and to < from + size and from < to + size) return m.panic(.memcpyAlias);
                for (0..len) |i| if (m.mem[to + i * n] == absent) return error.Invalid;
                @memmove(m.mem[to..][0..size], m.mem[from..][0..size]);
            },
            .shorten => |x| {
                const at = try m.address(f, x.of);
                const len = (try m.elements(x.of.ty, at))[1];
                const new = try m.binary(x.op, .usize, len, try m.scalar(f, x.by));
                // `by` moved the start of a slice that keeps its length.
                if (new > m.mem[at + 1]) return error.Invalid;
                m.mem[at + 1] = new;
            },
            .loop => |x| {
                var i: u32 = x.start;
                while (if (x.limit) |l| i < try m.scalar(f, l) else i < x.trips) : (i += 1) {
                    const top = m.top;
                    defer m.end(top);
                    try m.step();
                    try m.declare(f, x.local, &.{i});
                    switch (try m.block(f, x.body)) {
                        .next, .@"continue" => {},
                        .@"break" => break,
                        else => |flow| return flow,
                    }
                }
            },
            .leave => |x| if (try m.scalar(f, x.c) != 0) switch (x.how) {
                .@"break" => return .@"break",
                .@"continue" => return .@"continue",
                .@"return" => {
                    if (x.value) |e| try m.eval(f, e, &f.result);
                    return .@"return";
                },
                .fail => return .fail,
            },
            .note => |e| m.note(e.ty, try m.scalar(f, e)),
            .call => |x| return m.callOf(f, x.call, x.ty, &v),
            .swap => |x| {
                const a = try m.address(f, x.a);
                const b = try m.address(f, x.b);
                if (m.mem[a] == absent or m.mem[b] == absent) return error.Invalid;
                for (0..leaves(x.a.ty)) |k| std.mem.swap(i128, &m.mem[a + k], &m.mem[b + k]);
            },
            .assert => |e| if (try m.scalar(f, e) == 0) return m.panic(.reachedUnreachable),
            .discard => |e| try m.eval(f, e, &v),
            .@"defer" => {},
        }
        return .next;
    }

    fn address(m: *Machine, f: *Frame, p: Place) Stop!u32 {
        var at = switch (p.base) {
            .local, .deref => |l| f.at[l],
            .global => 0,
        };
        if (at == undeclared) return error.Invalid;
        var t = p.base_ty;
        for (p.steps) |s| switch (s) {
            .field => |k| {
                try m.checkActive(t, k, if (hasTag(t)) m.mem[at] else 0);
                at += partStart(t, k);
                t = partType(t, k);
            },
            .index => |e| {
                const i = try m.scalar(f, e);
                const all = try m.elements(t, at);
                if (i >= all[1]) return m.outOfBounds(i, all[1]);
                at = all[0] + @as(u32, @intCast(i)) * leaves(partType(t, 0));
                t = partType(t, 0);
            },
            .slice => |x| {
                const i = try m.scalar(f, x.from);
                const all = try m.elements(t, at);
                const to = i + partCount(x.ty);
                if (to > all[1]) return m.outOfBounds(to, all[1]);
                at = all[0] + @as(u32, @intCast(i)) * leaves(partType(t, 0));
                t = x.ty;
            },
        };
        return at;
    }

    /// Where the elements of the array or slice at `at` are, and how many.
    fn elements(m: *Machine, t: Ty, at: u32) error{Invalid}!struct { u32, u32 } {
        if (!isSlice(t)) return .{ at, @intCast(partCount(t)) };
        if (!defined(t, m.mem[at..][0..2])) return error.Invalid;
        return .{ @intCast(m.mem[at]), @intCast(m.mem[at + 1]) };
    }

    fn outOfBounds(m: *Machine, i: i128, len: i128) Stop {
        m.note(.usize, i);
        m.note(.usize, len);
        return m.panic(.outOfBounds);
    }

    fn startGreaterThanEnd(m: *Machine, from: i128, to: i128) Stop {
        m.note(.usize, from);
        m.note(.usize, to);
        return m.panic(.startGreaterThanEnd);
    }

    fn compare(t: Ty, tag: Cmp, l: i128, r: i128) bool {
        if (isFloat(t)) return compareOf(tag, widened(t, l), widened(t, r));
        return compareOf(tag, l, r);
    }

    fn compareOf(tag: Cmp, l: anytype, r: @TypeOf(l)) bool {
        return switch (tag) {
            .lt => l < r,
            .lte => l <= r,
            .eq => l == r,
            .gte => l >= r,
            .gt => l > r,
            .neq => l != r,
        };
    }

    fn fun(comptime F: type, tag: Fun, a: F, b: F) error{Invalid}!F {
        return switch (tag) {
            .neg => -a,
            .abs => @abs(a),
            .sqrt => @sqrt(a),
            .floor => @floor(a),
            .ceil => @ceil(a),
            .trunc => @trunc(a),
            .min, .max => if (std.math.isNan(a)) b else if (std.math.isNan(b)) a else
            // Which zero it is may differ.
            if (a == 0 and b == 0 and std.math.signbit(a) != std.math.signbit(b)) error.Invalid else if ((a < b) == (tag == .min)) a else b,
        };
    }

    /// Of one element.
    fn cast(m: *Machine, tag: @FieldType(@FieldType(@FieldType(Expr, "op"), "cast"), "tag"), to: Ty, from: Ty, v: i128) Stop!i128 {
        switch (tag) {
            .int_cast => return if (fits(to, v)) v else m.panic(.integerOutOfBounds),
            .as, .float_cast => if (isFloat(from)) return rounded(to, widened(from, v)),
            .from_int => return rounded(to, v),
            .to_int => {
                const f = @trunc(widened(from, v));
                // Upstream does not check for it.
                if (std.math.isNan(f)) return error.Invalid;
                if (!(@abs(f) < 1e38)) return m.panic(.integerPartOutOfBounds);
                const i: i128 = @trunc(f);
                return if (fits(to, i)) i else m.panic(.integerPartOutOfBounds);
            },
            // Its bits are not the same everywhere.
            .bit_cast => if (isFloat(from) and std.math.isNan(widened(from, v))) return error.Invalid,
            .truncate, .from_bool => {},
            .abs => return if (v < 0) -v else v,
            .clz, .ctz, .popcount, .byte_swap, .bit_reverse => {
                const n = infoOf(from).int.bits;
                const raw: u128 = @intCast(wrap(.u100, v) & ((@as(i128, 1) << @intCast(n)) - 1));
                return switch (tag) {
                    .clz => @as(i128, @clz(raw)) - (128 - @as(i128, n)),
                    .ctz => @min(@ctz(raw), n),
                    .popcount => @popCount(raw),
                    .byte_swap => wrap(to, @byteSwap(raw) >> @intCast(128 - @as(u8, n))),
                    else => wrap(to, @bitReverse(raw) >> @intCast(128 - @as(u8, n))),
                };
            },
        }
        if (!isFloat(to)) return wrap(to, v);
        const bits = wrap(switch (to) {
            .f32 => .u32,
            else => .u64,
        }, v);
        return if (std.math.isNan(widened(to, bits))) error.Invalid else bits;
    }

    fn scalar(m: *Machine, f: *Frame, e: *const Expr) Stop!i128 {
        var v: Value = undefined;
        try m.eval(f, e, &v);
        return v[0];
    }

    fn eval(m: *Machine, f: *Frame, e: *const Expr, out: *Value) Stop!void {
        try m.step();
        switch (e.op) {
            .lit => |v| out[0] = v,
            .read => |p| {
                const at = try m.address(f, p);
                const n = leaves(e.ty);
                @memcpy(out[0..n], m.mem[at..][0..n]);
                if (!defined(e.ty, out[0..n])) return error.Invalid;
            },
            .bin => |b| if (isVector(e.ty)) {
                var l: Value = undefined;
                var v: Value = undefined;
                try m.eval(f, b.l, &l);
                try m.eval(f, b.r, &v);
                for (0..leaves(e.ty)) |k| out[k] = try m.binary(b.tag, partType(e.ty, 0), l[k], v[k]);
            } else {
                const l = try m.scalar(f, b.l);
                out[0] = try m.binary(b.tag, e.ty, l, try m.scalar(f, b.r));
            },
            .not => |of| {
                try m.eval(f, of, out);
                for (out[0..leaves(e.ty)]) |*v| v.* = wrap(if (isVector(e.ty)) partType(e.ty, 0) else e.ty, -1 - v.*);
            },
            .cast => |c| {
                var v: Value = undefined;
                try m.eval(f, c.of, &v);
                for (0..leaves(e.ty)) |k| out[k] = if (isVector(e.ty)) try m.cast(c.tag, partType(e.ty, 0), partType(c.of.ty, 0), v[k]) else try m.cast(c.tag, e.ty, c.of.ty, v[k]);
            },
            .fun => |x| {
                var l: Value = undefined;
                var v: Value = undefined;
                try m.eval(f, x.l, &l);
                if (x.r) |b| try m.eval(f, b, &v) else v = l;
                const t = if (isVector(e.ty)) partType(e.ty, 0) else e.ty;
                for (0..leaves(e.ty)) |k| out[k] = switch (t) {
                    inline .f32, .f64 => |of| fromFloat(try fun(Float(of), x.tag, toFloat(Float(of), l[k]), toFloat(Float(of), v[k]))),
                    else => if (x.tag == .min) @min(l[k], v[k]) else @max(l[k], v[k]),
                };
            },
            .atomic => |x| {
                const at = try m.address(f, x.of);
                const by = if (x.by) |by| try m.scalar(f, by) else 0;
                const new = if (x.new) |new| try m.scalar(f, new) else 0;
                const old = m.mem[at];
                if (old >= absent) return error.Invalid;
                out[0] = old;
                try m.store(at, &.{switch (x.tag) {
                    .load => return,
                    .cas => {
                        if (old != by) return;
                        try m.store(at, &.{new});
                        return m.eval(f, x.other.?, out);
                    },
                    .Xchg => by,
                    .Add => try m.binary(.add_wrap, e.ty, old, by),
                    .Sub => try m.binary(.sub_wrap, e.ty, old, by),
                    .And => old & by,
                    .Nand => wrap(e.ty, ~(old & by)),
                    .Or => old | by,
                    .Xor => old ^ by,
                    .Max => @max(old, by),
                    .Min => @min(old, by),
                }});
            },
            .assembly => |x| {
                const at = if (x.of) |of| try m.address(f, of) else 0;
                const l = try m.scalar(f, x.l);
                const b = if (x.r) |b| try m.scalar(f, b) else 0;
                switch (x.tag) {
                    .minus => out[0] = wrap(e.ty, l - b),
                    .twice => out[0] = wrap(e.ty, l + 2 * b),
                    .swapped => {
                        out[0] = m.mem[at];
                        if (out[0] >= absent) return error.Invalid;
                        try m.store(at, &.{l});
                    },
                }
            },
            .splat => |of| out.* = @splat(try m.scalar(f, of)),
            .select => |x| {
                var v: [4]Value = undefined;
                for ([_]*Expr{ x.l, x.r, x.t, x.e }, &v) |part, *to| try m.eval(f, part, to);
                for (0..leaves(e.ty)) |k| out[k] = if (compare(partType(x.l.ty, 0), x.tag, v[0][k], v[1][k])) v[2][k] else v[3][k];
            },
            .shuffle => |x| {
                var a: Value = undefined;
                var b: Value = undefined;
                try m.eval(f, x.a, &a);
                try m.eval(f, x.b, &b);
                for (x.mask, out[0..x.mask.len]) |i, *to| to.* = if (i >= 0) a[@intCast(i)] else b[@intCast(~i)];
            },
            .reduce => |x| {
                var v: Value = undefined;
                try m.eval(f, x.of, &v);
                out[0] = v[0];
                for (v[1..leaves(x.of.ty)]) |b| out[0] = switch (x.tag) {
                    .And => out[0] & b,
                    .Or => out[0] | b,
                    .Xor => out[0] ^ b,
                    .Add => try m.binary(if (isFloat(e.ty)) .add else .add_wrap, e.ty, out[0], b),
                    .Mul => try m.binary(if (isFloat(e.ty)) .mul else .mul_wrap, e.ty, out[0], b),
                    .Min => @min(out[0], b),
                    .Max => @max(out[0], b),
                };
            },
            .some => |x| {
                var l: Value = undefined;
                var v: Value = undefined;
                try m.eval(f, x.l, &l);
                try m.eval(f, x.r, &v);
                out[0] = @intFromBool(x.every);
                for (0..leaves(x.l.ty)) |k| if (compare(partType(x.l.ty, 0), x.tag, l[k], v[k]) != x.every) {
                    out[0] = @intFromBool(!x.every);
                };
            },
            .cmp => |c| {
                const l = try m.scalar(f, c.l);
                const r = try m.scalar(f, c.r);
                out[0] = @intFromBool(compare(c.l.ty, c.tag, l, r));
            },
            .logic => |x| {
                out[0] = try m.scalar(f, x.l);
                if ((out[0] == 0) == x.either) out[0] = try m.scalar(f, x.r);
            },
            .overflow => |x| {
                const l: i256 = try m.scalar(f, x.l);
                const r: i256 = try m.scalar(f, x.r);
                const exact = switch (x.tag) {
                    .add => l + r,
                    .sub => l - r,
                    else => l * r,
                };
                out[0] = if (x.bit) @intFromBool(!fits(x.l.ty, exact)) else wrap(x.l.ty, exact);
            },
            .cond => |x| try m.eval(f, if (try m.scalar(f, x.c) != 0) x.t else x.e, out),
            .call => |c| if (try m.callOf(f, c, e.ty, out) != .next) return error.Invalid,
            .init => |parts| {
                var at: usize = 0;
                for (parts) |part| {
                    var v: Value = undefined;
                    try m.eval(f, part, &v);
                    const n = leaves(part.ty);
                    @memcpy(out[at..][0..n], v[0..n]);
                    at += n;
                }
            },
            .null => {
                out.* = @splat(absent);
                out[0] = 0;
            },
            .wrap => |x| {
                var v: Value = undefined;
                try m.eval(f, x.of, &v);
                const n = leaves(x.of.ty);
                out.* = @splat(absent);
                out[0] = if (infoOf(e.ty) == .optional) 1 else x.k;
                @memcpy(out[partStart(e.ty, x.k)..][0..n], v[0..n]);
            },
            .is => |x| {
                var v: Value = undefined;
                try m.eval(f, x.of, &v);
                out[0] = @intFromBool(v[0] == x.k);
            },
            .orelse_ => |x| {
                var v: Value = undefined;
                try m.eval(f, x.of, &v);
                const n = leaves(e.ty);
                if (v[0] == 0) try m.eval(f, x.other, out) else @memcpy(out[0..n], v[1..][0..n]);
            },
            .slice => |x| {
                const at = try m.address(f, x.of);
                const from = try m.scalar(f, x.from);
                const last = if (x.to) |to| try m.scalar(f, to) else null;
                // The bounds may change which slice it is.
                const all = try m.elements(x.of.ty, at);
                const to = last orelse all[1];
                if (from > to) return m.startGreaterThanEnd(from, to);
                if (to > all[1]) return m.outOfBounds(to, all[1]);
                out[0] = all[0] + from * leaves(partType(e.ty, 0));
                out[1] = to - from;
            },
            .len => |of| {
                var v: Value = undefined;
                try m.eval(f, of, &v);
                out[0] = v[1];
            },
            .part => |x| {
                var v: Value = undefined;
                try m.eval(f, x.of, &v);
                try m.checkActive(x.of.ty, x.k, v[0]);
                const n = leaves(e.ty);
                @memcpy(out[0..n], v[partStart(x.of.ty, x.k)..][0..n]);
            },
            .open => |x| {
                var v: Value = undefined;
                try m.eval(f, x.of, &v);
                if (!isActive(x.of.ty, x.k, v[0])) return m.eval(f, x.other, out);
                const top = m.top;
                defer m.end(top);
                try m.declare(f, x.local, v[partStart(x.of.ty, x.k)..][0..leaves(partType(x.of.ty, x.k))]);
                try m.eval(f, x.then, out);
            },
            .block => |b| {
                if (try m.enterBlock(f, b.stmts) != .next) return error.Invalid;
                try m.eval(f, if (b.c.op != .lit and try m.scalar(f, b.c) != 0) b.early else b.last, out);
                try m.leaveBlock(f, b.stmts);
            },
        }
    }

    fn evalOrLeave(m: *Machine, f: *Frame, e: *const Expr, out: *Value) Stop!Flow {
        if (e.op == .call) return m.callOf(f, e.op.call, e.ty, out);
        try m.eval(f, e, out);
        return .next;
    }

    /// How the caller goes on.
    fn callOf(m: *Machine, f: *Frame, c: Call, ty: Ty, out: *Value) Stop!Flow {
        var args: [4]u32 = undefined;
        for (c.args, args[0..c.args.len]) |a, *at| switch (a) {
            .value => |e| {
                var v: Value = undefined;
                try m.eval(f, e, &v);
                const n = leaves(e.ty);
                if (m.top + n > m.mem.len) return error.Invalid;
                at.* = m.top;
                @memcpy(m.mem[m.top..][0..n], v[0..n]);
                m.top += n;
            },
            .ptr => |p| at.* = try m.address(f, p),
        };
        if (!try m.call(c.f, args[0..c.args.len], out)) return .next;
        switch (c.handler) {
            .none => unreachable,
            .@"try" => return .fail,
            .@"break" => return .@"break",
            .@"return" => {
                try m.eval(f, c.other.?, &f.result);
                return .@"return";
            },
            .@"catch" => if (ty != .void) try m.eval(f, c.other.?, out),
        }
        return .next;
    }

    fn floating(comptime F: type, tag: Bin, l: F, r: F) i128 {
        return fromFloat(switch (tag) {
            .add => l + r,
            .sub => l - r,
            .mul => l * r,
            .div => l / r,
            else => unreachable,
        });
    }

    fn binary(m: *Machine, tag: Bin, t: Ty, l: i128, r: i128) Stop!i128 {
        switch (t) {
            inline .f32, .f64 => |of| return floating(Float(of), tag, toFloat(Float(of), l), toFloat(Float(of), r)),
            else => {},
        }
        const bits = infoOf(t).int.bits;
        const a: i256 = l;
        const b: i256 = r;
        const exact: i256 = switch (tag) {
            .add_wrap, .add, .add_sat => a + b,
            .sub_wrap, .sub, .sub_sat => a - b,
            .mul_wrap, .mul, .mul_sat => a * b,
            .bit_and => a & b,
            .bit_or => a | b,
            .xor => a ^ b,
            .div, .rem, .div_trunc, .div_floor, .mod => if (b == 0) return m.panic(.divideByZero) else switch (tag) {
                .div, .div_trunc => @divTrunc(a, b),
                .div_floor => @divFloor(a, b),
                else => @mod(a, b),
            },
            .shl => a << @intCast(@mod(b, bits)),
            .shr => a >> @intCast(@mod(b, bits)),
        };
        if (!fits(t, exact)) switch (tag) {
            .add, .sub, .mul, .div_trunc, .div_floor => return m.panic(.integerOverflow),
            .add_sat, .sub_sat, .mul_sat => {
                const max = (@as(i128, 1) << @intCast(bits - @intFromBool(infoOf(t).int.signed))) - 1;
                return if (exact > 0) max else if (infoOf(t).int.signed) -max - 1 else 0;
            },
            else => {},
        };
        return wrap(t, exact);
    }
};

/// The program's own part: what it observes, and a way back from a panic.
const prelude =
    \\const std = @import("std");
    \\const S = struct { a: u8, b: u32, c: i8 };
    \\const T = struct { a: u16, b: u8 };
    \\const B = packed struct(u16) { a: u3, b: i5, c: u8 };
    \\const N = struct { a: S, b: T, c: A, d: u64 };
    \\const A = [4]u8;
    \\const W = [5]u32;
    \\const V = [7]u32;
    \\const P = [2]u32;
    \\const R = [3]S;
    \\const Ou = ?u32;
    \\const Os = ?S;
    \\const On = ?N;
    \\const U = union(enum) { a: u8, b: S, c: W };
    \\const J = union(enum) { a: u32, b: void, c: T, d: f64 };
    \\const D = struct { a: f64, b: f32 };
    \\const X = @Vector(4, u32);
    \\const Y = @Vector(4, f32);
    \\const Z = @Vector(16, u8);
    \\const L = @Vector(2, f64);
    \\const C = @Vector(16, i8);
    \\const E = @Vector(8, u16);
    \\const F = @Vector(4, i32);
    \\const H = @Vector(2, u64);
    \\const Q = @Vector(8, u32);
    \\const O = struct { a: u100, b: i64, c: i100, d: f32 };
    \\const K = struct { a: Ou, b: U, c: Os, d: u16, e: Oq };
    \\const Qu = []u32;
    \\const Qs = []S;
    \\const Oq = ?Qu;
    \\const I = struct { a: Qu, b: usize };
    \\const G = struct { a: N, b: N, c: R, d: V, e: B, f: M, g: K, h: On, i: J, j: I, k: Qs, l: D, m: X, n: Y, o: Z, p: L, q: C, r: E, s: F, t: H, u: Q, v: O };
    \\const M = struct { a: W, b: W };
    \\const Input = struct { x: u8, y: u32, z: i8 };
    \\var g: G = undefined;
    \\var trace: u64 = 0;
    \\fn bits(v: anytype) u64 {
    \\    if (v != v) return 77;
    \\    return @as(@Int(.unsigned, @bitSizeOf(@TypeOf(v))), @bitCast(v));
    \\}
    \\noinline fn note(v: u64) void {
    \\    trace = ((trace << 9 | trace >> 55) ^ v) *% 0x9e3779b97f4a7c15;
    \\}
    \\fn noteWide(v: anytype) void {
    \\    const raw: u100 = @bitCast(v);
    \\    note(@truncate(raw));
    \\    note(@intCast(raw >> 64));
    \\}
    \\// Registers a function's caller expects to keep, and some it does not.
    \\fn clobbered(comptime trash: u4) std.lang.assembly.Clobbers {
    \\    return if (arm) .{
    \\        .x19 = trash & 1 != 0,
    \\        .x20 = trash & 1 != 0,
    \\        .x3 = trash & 2 != 0,
    \\        .x9 = trash & 2 != 0,
    \\        .v0 = trash & 4 != 0,
    \\        .v16 = trash & 4 != 0,
    \\        .v8 = trash & 8 != 0,
    \\        .memory = true,
    \\    } else .{
    \\        .rbx = trash & 1 != 0,
    \\        .r12 = trash & 1 != 0,
    \\        .rsi = trash & 2 != 0,
    \\        .r8 = trash & 2 != 0,
    \\        .xmm0 = trash & 4 != 0,
    \\        .xmm2 = trash & 4 != 0,
    \\        .xmm8 = trash & 8 != 0,
    \\        .cc = true,
    \\        .memory = true,
    \\    };
    \\}
    \\fn wreck(comptime trash: u4) []const u8 {
    \\    return (if (trash & 1 == 0) "" else if (arm) "mov x19, #77\nmov x20, #78\n" else "movl $77, %%ebx\nmovl $78, %%r12d\n") ++
    \\        (if (trash & 2 == 0) "" else if (arm) "mov x3, #79\nmov x9, #80\n" else "movl $79, %%esi\nmovl $80, %%r8d\n") ++
    \\        (if (trash & 4 == 0) "" else if (arm) "eor v0.16b, v0.16b, v0.16b\neor v16.16b, v16.16b, v16.16b\n" else "xorps %%xmm0, %%xmm0\nxorps %%xmm2, %%xmm2\n") ++
    \\        (if (trash & 8 == 0) "" else if (arm) "eor v8.16b, v8.16b, v8.16b\n" else "xorps %%xmm8, %%xmm8\n");
    \\}
    \\inline fn minus(a: u64, b: u64, comptime trash: u4) u64 {
    \\    return asm volatile ((if (arm) "sub %[r], %[a], %[b]\n" else "movq %[a], %[r]\nsubq %[b], %[r]\n") ++ wreck(trash)
    \\        : [r] "=&r" (-> u64),
    \\        : [a] "r" (a),
    \\          [b] "r" (b),
    \\        : clobbered(trash));
    \\}
    \\inline fn twice(a: u64, b: u64, comptime trash: u4) u64 {
    \\    return if (arm) asm volatile ("add x0, x1, x2, lsl #1\n" ++ wreck(trash)
    \\        : [r] "={x0}" (-> u64),
    \\        : [a] "{x1}" (a),
    \\          [b] "{x2}" (b),
    \\        : clobbered(trash)) else asm volatile ("leaq (%%rcx,%%rdx,2), %%rax\n" ++ wreck(trash)
    \\        : [r] "={rax}" (-> u64),
    \\        : [a] "{rcx}" (a),
    \\          [b] "{rdx}" (b),
    \\        : clobbered(trash));
    \\}
    \\inline fn swapped(p: *u64, a: u64, comptime trash: u4) u64 {
    \\    return if (arm) asm volatile ("ldr x4, [%[p]]\nstr x0, [%[p]]\nmov x0, x4\n" ++ wreck(trash)
    \\        : [r] "={x0}" (-> u64),
    \\        : [a] "{x0}" (a),
    \\          [p] "{x1}" (p),
    \\        : c: {
    \\            var c = clobbered(trash);
    \\            c.x4 = true;
    \\            break :c c;
    \\        }) else asm volatile ("xchgq %%rax, (%[p])\n" ++ wreck(trash)
    \\        : [r] "={rax}" (-> u64),
    \\        : [a] "{rax}" (a),
    \\          [p] "{rdi}" (p),
    \\        : clobbered(trash));
    \\}
    \\// As `std.mem.swap`, but for `noalias`.
    \\fn swap(comptime Of: type, a: *Of, b: *Of) void {
    \\    const a_bytes: []align(@alignOf(Of)) u8 = @ptrCast(a);
    \\    const b_bytes: []align(@alignOf(Of)) u8 = @ptrCast(b);
    \\    for (a_bytes, b_bytes) |*ab, *bb| {
    \\        const tmp = ab.*;
    \\        ab.* = bb.*;
    \\        bb.* = tmp;
    \\    }
    \\}
    \\// `enter` calls `f(i)`; `leave` returns from it instead.
    \\var entered: usize = 0;
    \\const enter: *const fn (f: *const fn (usize) callconv(.c) void, i: usize, sp: *usize) callconv(.c) void = @ptrCast(&enterCode);
    \\const leave: *const fn (sp: usize) callconv(.c) noreturn = @ptrCast(&leaveCode);
    \\const arm = @import("builtin").cpu.arch == .aarch64;
    \\fn enterCode() callconv(.naked) void {
    \\    asm volatile ((if (arm)
    \\            \\stp x19, x20, [sp, #-160]!
    \\            \\stp x21, x22, [sp, #16]
    \\            \\stp x23, x24, [sp, #32]
    \\            \\stp x25, x26, [sp, #48]
    \\            \\stp x27, x28, [sp, #64]
    \\            \\stp x29, x30, [sp, #80]
    \\            \\stp d8, d9, [sp, #96]
    \\            \\stp d10, d11, [sp, #112]
    \\            \\stp d12, d13, [sp, #128]
    \\            \\stp d14, d15, [sp, #144]
    \\            \\mov x9, sp
    \\            \\str x9, [x2]
    \\            \\mov x9, x0
    \\            \\mov x0, x1
    \\            \\blr x9
    \\            \\
    \\        else
    \\            \\push %%rbx
    \\            \\push %%rbp
    \\            \\push %%r12
    \\            \\push %%r13
    \\            \\push %%r14
    \\            \\push %%r15
    \\            \\subq $8, %%rsp
    \\            \\movq %%rsp, (%%rdx)
    \\            \\movq %%rdi, %%rax
    \\            \\movq %%rsi, %%rdi
    \\            \\callq *%%rax
    \\            \\
    \\        ) ++ restore);
    \\}
    \\fn leaveCode() callconv(.naked) void {
    \\    asm volatile ((if (arm) "mov sp, x0\n" else "movq %%rdi, %%rsp\n") ++ restore);
    \\}
    \\const restore = if (arm)
    \\    \\ldp x21, x22, [sp, #16]
    \\    \\ldp x23, x24, [sp, #32]
    \\    \\ldp x25, x26, [sp, #48]
    \\    \\ldp x27, x28, [sp, #64]
    \\    \\ldp x29, x30, [sp, #80]
    \\    \\ldp d8, d9, [sp, #96]
    \\    \\ldp d10, d11, [sp, #112]
    \\    \\ldp d12, d13, [sp, #128]
    \\    \\ldp d14, d15, [sp, #144]
    \\    \\ldp x19, x20, [sp], #160
    \\    \\ret
    \\else
    \\    \\addq $8, %%rsp
    \\    \\pop %%r15
    \\    \\pop %%r14
    \\    \\pop %%r13
    \\    \\pop %%r12
    \\    \\pop %%rbp
    \\    \\pop %%rbx
    \\    \\retq
    \\;
    \\pub const panic = struct {
    \\    fn stop(code: u64) noreturn {
    \\        note(code);
    \\        leave(entered);
    \\    }
    \\    pub fn call(_: []const u8, _: ?usize) noreturn { stop(6); }
    \\    pub fn sentinelMismatch(_: anytype, _: anytype) noreturn { stop(6); }
    \\    pub fn unwrapError(_: anyerror) noreturn { stop(6); }
    \\    pub fn outOfBounds(i: usize, n: usize) noreturn { note(i); note(n); stop(1); }
    \\    pub fn startGreaterThanEnd(from: usize, to: usize) noreturn { note(from); note(to); stop(9); }
    \\    pub fn inactiveUnionField(active: anytype, accessed: anytype) noreturn { note(@backingInt(active)); note(@backingInt(accessed)); stop(8); }
    \\    pub fn sliceCastLenRemainder(_: usize) noreturn { stop(6); }
    \\    pub fn reachedUnreachable() noreturn { stop(5); }
    \\    pub fn unwrapNull() noreturn { stop(7); }
    \\    pub fn castToNull() noreturn { stop(6); }
    \\    pub fn incorrectAlignment() noreturn { stop(6); }
    \\    pub fn invalidErrorCode() noreturn { stop(6); }
    \\    pub fn unexpectedErrorCode(_: anyerror) noreturn { stop(6); }
    \\    pub fn integerOutOfBounds() noreturn { stop(4); }
    \\    pub fn integerOverflow() noreturn { stop(2); }
    \\    pub fn shlOverflow() noreturn { stop(6); }
    \\    pub fn shrOverflow() noreturn { stop(6); }
    \\    pub fn divideByZero() noreturn { stop(3); }
    \\    pub fn exactDivisionRemainder() noreturn { stop(6); }
    \\    pub fn integerPartOutOfBounds() noreturn { stop(12); }
    \\    pub fn corruptSwitch() noreturn { stop(6); }
    \\    pub fn shiftRhsTooBig() noreturn { stop(6); }
    \\    pub fn invalidEnumValue() noreturn { stop(6); }
    \\    pub fn forLenMismatch() noreturn { stop(6); }
    \\    pub fn copyLenMismatch() noreturn { stop(10); }
    \\    pub fn memcpyAlias() noreturn { stop(11); }
    \\    pub fn noreturnReturned() noreturn { stop(6); }
    \\    pub fn loadUninstantiableType() noreturn { stop(6); }
    \\};
    \\fn syscall(n: usize, a: usize, b: usize, c: usize) void {
    \\    if (arm) {
    \\        _ = asm volatile ("svc #0"
    \\            : [ret] "={x0}" (-> usize),
    \\            : [n] "{x8}" (n),
    \\              [a] "{x0}" (a),
    \\              [b] "{x1}" (b),
    \\              [c] "{x2}" (c),
    \\            : .{ .memory = true });
    \\    } else _ = asm volatile ("syscall"
    \\        : [ret] "={rax}" (-> usize),
    \\        : [n] "{rax}" (n),
    \\          [a] "{rdi}" (a),
    \\          [b] "{rsi}" (b),
    \\          [c] "{rdx}" (c),
    \\        : .{ .rcx = true, .r11 = true, .memory = true });
    \\}
    \\pub fn main() u8 {
    \\    // A wrong program may not end.
    \\    const time_limit = [4]usize{ 0, 0, 10, 0 };
    \\    syscall(if (arm) 103 else 38, 0, @intFromPtr(&time_limit), 0);
    \\    for (cases) |case| {
    \\        var seen: [inputs.len]u64 = undefined;
    \\        for (0..inputs.len) |i| {
    \\            g = initials[i];
    \\            trace = 0;
    \\            enter(case, i, &entered);
    \\            dump();
    \\            seen[i] = trace;
    \\        }
    \\        syscall(if (arm) 64 else 1, 1, @intFromPtr(&seen), @sizeOf(@TypeOf(seen)));
    \\    }
    \\    return 0;
    \\}
    \\
;

/// The program that runs `cases`.
pub fn render(cases: []const Case, w: *Writer) Writer.Error!void {
    try w.writeAll(prelude);
    try w.writeAll("const inputs = [_]Input{");
    for (inputs) |i| try w.print(" .{{ .x = {d}, .y = {d}, .z = {d} }},", .{ i.x, i.y, i.z });
    try w.writeAll(" };\nconst initials = [_]G{");
    for (0..n_inputs) |i| {
        var k: u32 = 0;
        try renderInitial(.G, i, &k, w);
        try w.writeAll(",");
    }
    try w.writeAll(" };\nnoinline fn dump() void {\n");
    var path: [32]u8 = undefined;
    try renderDump(.G, &path, 0, w);
    try w.writeAll("}\nconst cases = [_]*const fn (usize) callconv(.c) void{");
    for (0..cases.len) |n| try w.print(" case{d},", .{n});
    try w.writeAll(" };\n");
    for (cases, 0..) |*c, n| try renderCase(c, n, w);
}

pub fn renderCase(c: *const Case, n: usize, w: *Writer) Writer.Error!void {
    try w.print(
        \\fn case{0d}(i: usize) callconv(.c) void {{
        \\    note(f{0d}_0(inputs[i].x, inputs[i].y, inputs[i].z, &g.a, if (i % 2 == 1) &g.a else &g.b));
        \\}}
        \\
    , .{n});
    for (0..c.funcs.len) |f| try renderFunc(c, n, f, w);
}

fn renderScalar(t: Ty, v: i128, w: *Writer) Writer.Error!void {
    if (!isFloat(t)) return w.print("{d}", .{v});
    const f = widened(t, v);
    // The tests' std has no `std.math.nan`.
    if (!std.math.isFinite(f)) return w.print("@bitCast(@as(u{d}, 0x{x}))", .{ infoOf(t).float, @as(u64, @intCast(v)) });
    switch (t) {
        .f32 => try w.print("{d}", .{toFloat(f32, v)}),
        else => try w.print("{d}", .{f}),
    }
}

fn renderInitial(t: Ty, i: usize, k: *u32, w: *Writer) Writer.Error!void {
    if (isScalar(t)) {
        try renderScalar(t, initialScalar(t, i, k.*), w);
        k.* += 1;
        return;
    }
    if (isSlice(t)) {
        const from, const len = initialSlice(t, i, k);
        return w.print("g.{c}[{d}..{d}]", .{ @as(u8, if (t == .Qu) 'd' else 'c'), from, from + len });
    }
    if (t == .void) return w.writeAll("{}");
    if (hasTag(t)) {
        const tag = initialTag(t, i, k);
        for (0..partCount(t)) |j| {
            if (!Machine.isActive(t, j, tag)) {
                k.* += leaves(partType(t, j));
                continue;
            }
            if (infoOf(t) == .@"union") try w.print(".{{ .{c} = ", .{fieldName(j)});
            try renderInitial(partType(t, j), i, k, w);
            if (infoOf(t) == .@"union") try w.writeAll(" }");
        }
        if (infoOf(t) == .optional and tag == 0) try w.writeAll("null");
        return;
    }
    try w.writeAll(".{");
    for (0..partCount(t)) |j| {
        if (infoOf(t) == .fields) try w.print(" .{c} = ", .{fieldName(j)}) else try w.writeAll(" ");
        try renderInitial(partType(t, j), i, k, w);
        try w.writeAll(",");
    }
    try w.writeAll(" }");
}

fn renderDump(t: Ty, path: *[32]u8, len: usize, w: *Writer) Writer.Error!void {
    if (infoOf(t) == .optional) {
        try w.print("    note(@intFromBool(g{0s} != null));\n    if (g{0s} != null) {{\n", .{path[0..len]});
        @memcpy(path[len..][0..2], ".?");
        try renderDump(partType(t, 0), path, len + 2, w);
        return w.writeAll("    }\n");
    }
    if (isSlice(t)) {
        try w.print("    note(g{0s}.len);\n    for (0..g{0s}.len) |i| {{\n", .{path[0..len]});
        @memcpy(path[len..][0..3], "[i]");
        try renderDump(partType(t, 0), path, len + 3, w);
        return w.writeAll("    }\n");
    }
    if (infoOf(t) == .@"union") try w.print("    note(@backingInt(g{0s}));\n    switch (g{0s}) {{\n", .{path[0..len]});
    if (isScalar(t)) {
        if (!isFloat(t) and infoOf(t).int.bits > 64) return w.print("    noteWide(g{s});\n", .{path[0..len]});
        const e: []const []const u8 = if (isFloat(t)) &.{ "bits(g", ")" } else if (infoOf(t).int.signed) &.{ "@bitCast(@as(i64, g", "))" } else &.{ "g", "" };
        return w.print("    note({s}{s}{s});\n", .{ e[0], path[0..len], e[1] });
    }
    for (0..partCount(t)) |j| {
        const part = if (infoOf(t) != .array and !isVector(t))
            std.mem.print(path[len..], ".{c}", .{fieldName(j)}) catch unreachable
        else
            std.mem.print(path[len..], "[{d}]", .{j}) catch unreachable;
        if (hasTag(t)) try w.print("    .{c} => {{\n", .{fieldName(j)});
        try renderDump(partType(t, j), path, len + part.len, w);
        if (hasTag(t)) try w.writeAll("    },\n");
    }
    if (hasTag(t)) try w.writeAll("    }\n");
}

fn fieldName(k: usize) u8 {
    return "abcdefghijklmnopqrstuv"[k];
}

/// Renders a function twice: first for how it uses its locals, since a
/// local never read must be discarded, and one never written be `const`.
const Render = struct {
    w: *Writer,
    case: *const Case,
    n: usize,
    func: *const Func,
    used: std.bit_set.Static(64) = .empty,
    written: std.bit_set.Static(64) = .empty,

    const Error = Writer.Error;

    fn all(r: *Render, f: usize) Error!void {
        const w = r.w;
        const func = r.func;
        try w.print("{s}fn f{d}_{d}(", .{ switch (func.mode) {
            .plain => "",
            .@"noinline" => "noinline ",
            .@"inline" => "inline ",
        }, r.n, f });
        for (func.locals[0..func.n_params], 0..) |l, i| {
            if (i != 0) try w.writeAll(", ");
            try w.print("v{d}: ", .{i});
            try r.localType(l);
        }
        try w.print(") {s}{t} {{\n", .{ if (func.fails) "error{Bad}!" else "", func.ret });
        for (0..func.n_params) |i| if (!r.used.isSet(i)) try w.print("_ = v{d};\n", .{i});
        try r.stmts(func.body);
        if (func.early) |e| {
            try w.print("var result: error{{Bad}}!{t} = ", .{func.ret});
            try r.expr(e.first);
            try w.writeAll(";\nif (");
            try r.expr(e.c);
            try w.writeAll(") result = error.Bad else result = ");
            try r.expr(func.result.?);
            try w.writeAll(";\nreturn result;\n");
        } else if (func.result) |e| {
            try w.writeAll("return ");
            try r.typed(e);
            try w.writeAll(";\n");
        }
        try w.writeAll("}\n");
    }

    fn localType(r: *Render, l: Local) Error!void {
        try r.w.print("{s}{t}", .{ switch (l.kind) {
            .value => "",
            .ptr => "*",
            .const_ptr => "*const ",
        }, l.ty });
    }

    fn stmts(r: *Render, list: []const Stmt) Error!void {
        for (list) |s| try r.stmt(s);
    }

    fn braced(r: *Render, list: []const Stmt) Error!void {
        try r.w.writeAll("{\n");
        try r.stmts(list);
        try r.w.writeAll("}");
    }

    fn stmt(r: *Render, s: Stmt) Error!void {
        const w = r.w;
        switch (s) {
            .let => |x| {
                try w.print("{s} v{d}: {t} = ", .{ if (r.written.isSet(x.local)) "var" else "const", x.local, x.value.ty });
                try r.typed(x.value);
                try w.writeAll(";\n");
                if (!r.used.isSet(x.local)) try w.print("_ = v{d};\n", .{x.local});
            },
            .let_ptr => |x| {
                try w.print("const v{d}: ", .{x.local});
                try r.localType(r.func.locals[x.local]);
                try w.writeAll(" = ");
                try r.pointer(x.of, r.func.locals[x.local].kind == .ptr);
                try w.writeAll(";\n");
                if (!r.used.isSet(x.local)) try w.print("_ = v{d};\n", .{x.local});
            },
            .undef => |x| {
                try w.print("@setRuntimeSafety(false);\n{s} v{d}: {t} = undefined;\n@setRuntimeSafety(true);\n", .{ if (r.written.isSet(x.local)) "var" else "const", x.local, x.ty });
                if (!r.used.isSet(x.local)) try w.print("_ = v{d};\n", .{x.local});
            },
            .assign => |x| {
                if (x.atomic) {
                    try w.print("@atomicStore({t}, ", .{x.to.ty});
                    try r.pointer(x.to, true);
                    try w.writeAll(", ");
                    try r.expr(x.value);
                    return w.writeAll(", .release);\n");
                }
                try r.place(x.to, true);
                if (x.to.isPart()) try w.writeAll(".*");
                try w.print(" {s}= ", .{if (x.op) |op| symbol(op) else ""});
                if (x.undef) try w.writeAll("undefined") else try r.typed(x.value);
                try w.writeAll(";\n");
            },
            .when => |x| {
                try w.writeAll("if (");
                try r.expr(x.c);
                try w.writeAll(") ");
                if (x.dies) {
                    try w.writeAll("{\n");
                    try r.stmts(x.then);
                    try w.writeAll("@panic(\"\");\n}");
                } else try r.braced(x.then);
                if (x.other.len != 0) {
                    try w.writeAll(" else ");
                    try r.braced(x.other);
                }
                try w.writeAll("\n");
            },
            .pick => |x| {
                try w.writeAll("switch (");
                try r.expr(x.on);
                try w.writeAll(") {\n0 => ");
                try r.braced(x.bodies[0]);
                try w.writeAll(",\n1 => ");
                try r.braced(x.bodies[1]);
                try w.writeAll(",\nelse => ");
                try r.braced(x.bodies[2]);
                try w.writeAll(",\n}\n");
            },
            .open => |x| {
                const optional = infoOf(x.of.ty) == .optional;
                try w.print("{s} (", .{if (optional) "if" else "switch"});
                try r.expr(x.of);
                try w.writeAll(if (optional) ") " else ") {\n");
                for (0..partCount(x.of.ty)) |k| {
                    if (!optional) try w.print(".{c} => ", .{fieldName(k)});
                    try r.capture(x.locals[k], x.by_ptr, optional);
                    try r.braced(x.bodies[k]);
                    if (x.by_ptr and x.of.op.read.base == .local and r.used.isSet(x.locals[k])) r.written.set(x.of.op.read.base.local);
                    if (!optional) try w.writeAll(",\n");
                }
                if (optional) {
                    try w.writeAll(" else ");
                    try r.braced(x.bodies[1]);
                }
                try w.writeAll(if (optional) "\n" else "}\n");
            },
            .each => |x| {
                try w.writeAll("for (");
                try r.expr(x.of);
                if (r.used.isSet(x.local)) try w.print(") |{s}v{d}| ", .{ if (x.by_ptr) "*" else "", x.local }) else try w.writeAll(") |_| ");
                try r.braced(x.body);
                try w.writeAll("\n");
            },
            .fill => |x| {
                try w.writeAll(if (!isSlice(x.value.ty)) "@memset(" else if (x.overlaps) "@memmove(" else "@memcpy(");
                try r.expr(x.to);
                try w.writeAll(", ");
                try r.expr(x.value);
                try w.writeAll(");\n");
            },
            .shorten => |x| {
                try r.place(x.of, true);
                try w.print(".len {s}= ", .{symbol(x.op)});
                try r.expr(x.by);
                try w.writeAll(";\n");
            },
            .loop => |x| if (x.limit) |limit| {
                try w.print("{{\nvar v{0d}: usize = {1d};\nwhile (v{0d} < ", .{ x.local, x.start });
                try r.expr(limit);
                try w.print(") : (v{d} += 1) ", .{x.local});
                try r.braced(x.body);
                try w.writeAll("\n}\n");
            } else {
                try w.print("for ({d}..{d}) |", .{ x.start, x.trips });
                if (r.used.isSet(x.local)) try w.print("v{d}", .{x.local}) else try w.writeAll("_");
                try w.writeAll("| ");
                try r.braced(x.body);
                try w.writeAll("\n");
            },
            .leave => |x| {
                try w.writeAll("if (");
                try r.expr(x.c);
                switch (x.how) {
                    .@"break", .@"continue" => try w.print(") {t}", .{x.how}),
                    .@"return" => {
                        try w.writeAll(") return");
                        if (x.value) |e| {
                            try w.writeAll(" ");
                            try r.typed(e);
                        }
                    },
                    .fail => try w.writeAll(") return error.Bad"),
                }
                try w.writeAll(";\n");
            },
            .note => |e| {
                if (!isFloat(e.ty) and infoOf(e.ty).int.bits > 64) {
                    try w.writeAll("noteWide(");
                    try r.expr(e);
                    return w.writeAll(");\n");
                }
                try w.writeAll("note(");
                if (isFloat(e.ty)) {
                    try w.writeAll("bits(");
                    try r.expr(e);
                    return w.writeAll("));\n");
                }
                const int = infoOf(e.ty).int;
                try w.writeAll(if (e.ty == .bool) "@intFromBool(" else if (int.signed) "@bitCast(@as(i64, " else "(");
                try r.expr(e);
                try w.writeAll(if (int.signed) ")));\n" else "));\n");
            },
            .call => |x| {
                if (x.ty != .void) try w.writeAll("_ = ");
                try r.call(x.call);
                try w.writeAll(";\n");
            },
            .swap => |x| {
                try w.print("swap({t}, ", .{x.a.ty});
                try r.pointer(x.a, true);
                try w.writeAll(", ");
                try r.pointer(x.b, true);
                try w.writeAll(");\n");
            },
            .assert => |e| {
                try w.writeAll("std.debug.assert(");
                try r.expr(e);
                try w.writeAll(");\n");
            },
            .discard => |e| {
                try w.writeAll("_ = ");
                try r.expr(e);
                try w.writeAll(";\n");
            },
            .@"defer" => |list| {
                try w.writeAll("defer ");
                try r.braced(list);
                try w.writeAll("\n");
            },
        }
    }

    fn capture(r: *Render, local: u16, by_ptr: bool, optional: bool) Error!void {
        if (r.used.isSet(local)) try r.w.print("|{s}v{d}| ", .{ if (by_ptr) "*" else "", local }) else if (optional) try r.w.writeAll("|_| ");
    }

    fn place(r: *Render, p: Place, written: bool) Error!void {
        const w = r.w;
        switch (p.base) {
            .local => |l| {
                r.used.set(l);
                if (written and !p.throughSlice()) r.written.set(l);
                try w.print("v{d}", .{l});
            },
            .deref => |l| {
                r.used.set(l);
                try w.print("v{d}{s}", .{ l, if (p.steps.len == 0 or infoOf(p.base_ty) == .optional or isSlice(p.base_ty)) ".*" else "" });
            },
            .global => try w.writeAll("g"),
        }
        var t = p.base_ty;
        for (p.steps) |s| {
            defer t = if (s == .slice) s.slice.ty else partType(t, if (s == .field) s.field else 0);
            switch (s) {
                .field => |k| if (infoOf(t) == .optional) try w.writeAll(".?") else try w.print(".{c}", .{fieldName(k)}),
                .index => |e| {
                    try w.writeAll("[");
                    try r.expr(e);
                    try w.writeAll("]");
                },
                .slice => |x| {
                    try w.writeAll("[");
                    try r.expr(x.from);
                    try w.print("..][0..{d}]", .{partCount(x.ty)});
                },
            }
        }
    }

    fn pointer(r: *Render, p: Place, written: bool) Error!void {
        if (p.base == .deref and p.steps.len == 0) {
            r.used.set(p.base.deref);
            return r.w.print("v{d}", .{p.base.deref});
        }
        if (!p.isPart()) try r.w.writeAll("&");
        try r.place(p, written);
    }

    fn call(r: *Render, c: Call) Error!void {
        const w = r.w;
        try w.writeAll(switch (c.handler) {
            .none => "",
            .@"try" => "try ",
            .@"catch", .@"return", .@"break" => "(",
        });
        try w.print("f{d}_{d}(", .{ r.n, c.f });
        for (c.args, 0..) |a, i| {
            if (i != 0) try w.writeAll(", ");
            switch (a) {
                .value => |e| try r.expr(e),
                .ptr => |p| try r.pointer(p, r.case.funcs[c.f].locals[i].kind == .ptr),
            }
        }
        try w.writeAll(")");
        if (c.handler == .none or c.handler == .@"try") return;
        try w.writeAll(" catch ");
        if (c.handler != .@"catch") try w.print("{t} ", .{c.handler});
        if (c.other) |e| try r.expr(e) else if (c.handler == .@"catch") try w.writeAll("{}");
        try w.writeAll(")");
    }

    /// `e` where a type says what it is.
    fn typed(r: *Render, e: *const Expr) Error!void {
        const w = r.w;
        if (!isBare(e)) return r.expr(e);
        switch (e.op) {
            .init => |parts| {
                if (e.ty == .void) return w.writeAll("{}");
                try w.writeAll(".{");
                for (parts, 0..) |part, k| {
                    try w.writeAll(if (k == 0) " " else ", ");
                    if (infoOf(e.ty) == .fields) try w.print(".{c} = ", .{fieldName(k)});
                    try r.typed(part);
                }
                try w.writeAll(" }");
            },
            .wrap => |x| {
                if (infoOf(e.ty) == .optional) return r.typed(x.of);
                try w.print(".{{ .{c} = ", .{fieldName(x.k)});
                try r.typed(x.of);
                try w.writeAll(" }");
            },
            else => unreachable,
        }
    }

    fn expr(r: *Render, e: *const Expr) Error!void {
        const w = r.w;
        switch (e.op) {
            .lit => |v| if (e.ty == .bool) try w.writeAll(if (v != 0) "true" else "false") else {
                try w.print("@as({t}, ", .{e.ty});
                try renderScalar(e.ty, v, w);
                try w.writeAll(")");
            },
            .read => |p| {
                try r.place(p, false);
                if (p.isPart()) try w.writeAll(".*");
            },
            .bin => |b| {
                switch (b.tag) {
                    .div_trunc, .div_floor, .mod => try w.writeAll(switch (b.tag) {
                        .div_trunc => "@divTrunc(",
                        .div_floor => "@divFloor(",
                        else => "@mod(",
                    }),
                    else => try w.writeAll("("),
                }
                try r.expr(b.l);
                switch (b.tag) {
                    .div_trunc, .div_floor, .mod => try w.writeAll(", "),
                    else => try w.print(" {s} ", .{symbol(b.tag)}),
                }
                if (b.tag != .shl and b.tag != .shr) try r.expr(b.r) else if (b.r.op == .lit) try w.print("{d}", .{@mod(b.r.op.lit, infoOf(e.ty).int.bits)}) else {
                    const n = std.math.log2_int(u8, infoOf(if (isVector(e.ty)) partType(e.ty, 0) else e.ty).int.bits);
                    if (isVector(e.ty)) try w.print("@as(@Vector({d}, u{d}), @truncate(", .{ partCount(e.ty), n }) else try w.print("@as(u{d}, @truncate(", .{n});
                    try r.expr(b.r);
                    try w.writeAll("))");
                }
                try w.writeAll(")");
            },
            .not => |of| {
                try w.writeAll(if (e.ty == .bool) "!" else "~");
                try r.expr(of);
            },
            .cast => |c| {
                try w.print("@as({t}, {s}", .{ e.ty, switch (c.tag) {
                    .as => "(",
                    .truncate => "@truncate(",
                    .int_cast => "@intCast(",
                    .bit_cast => "@bitCast(",
                    .from_bool => "@intFromBool(",
                    .float_cast => "@floatCast(",
                    .from_int => "@floatFromInt(",
                    .to_int => "@trunc(",
                    .clz => "@clz(",
                    .ctz => "@ctz(",
                    .popcount => "@popCount(",
                    .byte_swap => "@byteSwap(",
                    .bit_reverse => "@bitReverse(",
                    .abs => "@abs(",
                } });
                try r.expr(c.of);
                try w.writeAll("))");
            },
            .fun => |x| {
                // The type it goes to would be its operand's too.
                try w.print("@as({t}, ", .{e.ty});
                if (x.tag == .neg) try w.writeAll("-(") else try w.print("@{t}(", .{x.tag});
                try r.expr(x.l);
                if (x.r) |b| {
                    try w.writeAll(", ");
                    try r.expr(b);
                }
                try w.writeAll("))");
            },
            .atomic => |x| {
                try w.writeAll(switch (x.tag) {
                    .load => "@atomicLoad(",
                    .cas => "(@cmpxchgStrong(",
                    else => "@atomicRmw(",
                });
                try w.print("{t}, ", .{e.ty});
                try r.pointer(x.of, true);
                switch (x.tag) {
                    .load, .cas => {},
                    else => try w.print(", .{t}", .{x.tag}),
                }
                for ([_]?*Expr{ x.by, x.new }) |part| if (part) |b| {
                    try w.writeAll(", ");
                    try r.expr(b);
                };
                if (x.other) |other| {
                    try w.writeAll(", .acq_rel, .monotonic) orelse ");
                    try r.expr(other);
                    return w.writeAll(")");
                }
                try w.writeAll(if (x.tag == .load) ", .acquire)" else ", .monotonic)");
            },
            .assembly => |x| {
                try w.print("{t}(", .{x.tag});
                if (x.of) |of| {
                    try r.pointer(of, true);
                    try w.writeAll(", ");
                }
                try r.expr(x.l);
                if (x.r) |b| {
                    try w.writeAll(", ");
                    try r.expr(b);
                }
                try w.print(", {d})", .{x.trash});
            },
            .splat => |of| {
                try w.print("@as({t}, @splat(", .{e.ty});
                try r.expr(of);
                try w.writeAll("))");
            },
            .select => |x| {
                try w.print("@select({t}, ", .{partType(e.ty, 0)});
                try r.expr(x.l);
                try w.print(" {s} ", .{compared(x.tag)});
                for ([_]*Expr{ x.r, x.t, x.e }, 0..) |part, k| {
                    if (k != 0) try w.writeAll(", ");
                    try r.expr(part);
                }
                try w.writeAll(")");
            },
            .shuffle => |x| {
                try w.print("@shuffle({t}, ", .{partType(e.ty, 0)});
                try r.expr(x.a);
                try w.writeAll(", ");
                try r.expr(x.b);
                try w.print(", [_]i32{any})", .{x.mask});
            },
            .reduce => |x| {
                try w.print("@reduce(.{t}, ", .{x.tag});
                try r.expr(x.of);
                try w.writeAll(")");
            },
            .some => |x| {
                try w.print("@reduce(.{s}, ", .{if (x.every) "And" else "Or"});
                try r.expr(x.l);
                try w.print(" {s} ", .{compared(x.tag)});
                try r.expr(x.r);
                try w.writeAll(")");
            },
            .cmp => |c| {
                try w.writeAll("(");
                try r.expr(c.l);
                try w.print(" {s} ", .{compared(c.tag)});
                try r.expr(c.r);
                try w.writeAll(")");
            },
            .logic => |x| {
                try w.writeAll("(");
                try r.expr(x.l);
                try w.writeAll(if (x.either) " or " else " and ");
                try r.expr(x.r);
                try w.writeAll(")");
            },
            .overflow => |x| {
                if (x.bit) try w.writeAll("(");
                try w.writeAll(switch (x.tag) {
                    .add => "@addWithOverflow(",
                    .sub => "@subWithOverflow(",
                    else => "@mulWithOverflow(",
                });
                try r.expr(x.l);
                try w.writeAll(", ");
                try r.expr(x.r);
                try w.writeAll(if (x.bit) ")[1] != 0)" else ")[0]");
            },
            .cond => |x| {
                try w.writeAll("(if (");
                try r.expr(x.c);
                try w.writeAll(") ");
                try r.expr(x.t);
                try w.writeAll(" else ");
                try r.expr(x.e);
                try w.writeAll(")");
            },
            .call => |c| try r.call(c),
            .init => |parts| {
                if (e.ty == .void) return w.writeAll("{}");
                try w.print("{t}{{", .{e.ty});
                for (parts, 0..) |part, k| {
                    try w.writeAll(if (k == 0) " " else ", ");
                    if (infoOf(e.ty) == .fields) try w.print(".{c} = ", .{fieldName(k)});
                    try r.expr(part);
                }
                try w.writeAll(" }");
            },
            .null => try w.print("@as({t}, null)", .{e.ty}),
            .wrap => |x| {
                if (infoOf(e.ty) == .optional) try w.print("@as({t}, ", .{e.ty}) else try w.print("{t}{{ .{c} = ", .{ e.ty, fieldName(x.k) });
                try r.expr(x.of);
                try w.writeAll(if (infoOf(e.ty) == .optional) ")" else " }");
            },
            .is => |x| {
                try w.writeAll("(");
                try r.expr(x.of);
                if (infoOf(x.of.ty) == .optional) try w.print(" {s} null)", .{if (x.k == 1) "!=" else "=="}) else try w.print(" == .{c})", .{fieldName(x.k)});
            },
            .orelse_ => |x| {
                try w.writeAll("(");
                try r.expr(x.of);
                try w.writeAll(" orelse ");
                try r.expr(x.other);
                try w.writeAll(")");
            },
            .slice => |x| {
                try w.print("@as({t}, ", .{e.ty});
                try r.place(x.of, true);
                if (x.of.isPart()) try w.writeAll(".*");
                try w.writeAll("[");
                try r.expr(x.from);
                try w.writeAll("..");
                if (x.to) |to| try r.expr(to);
                try w.writeAll("])");
            },
            .len => |of| {
                try r.expr(of);
                try w.writeAll(".len");
            },
            .part => |x| {
                try w.writeAll("(");
                try r.expr(x.of);
                switch (infoOf(x.of.ty)) {
                    .optional => try w.writeAll(").?"),
                    .array, .vector => try w.print(")[{d}]", .{x.k}),
                    else => try w.print(").{c}", .{fieldName(x.k)}),
                }
            },
            .open => |x| {
                const optional = infoOf(x.of.ty) == .optional;
                try w.print("({s} (", .{if (optional) "if" else "switch"});
                try r.expr(x.of);
                if (optional) try w.writeAll(") ") else try w.print(") {{ .{c} => ", .{fieldName(x.k)});
                try r.capture(x.local, false, optional);
                try r.expr(x.then);
                try w.writeAll(if (optional) " else " else ", else => ");
                try r.expr(x.other);
                try w.writeAll(if (optional) ")" else " })");
            },
            .block => |b| {
                try w.print("b{d}: {{\n", .{b.label});
                try r.stmts(b.stmts);
                if (b.c.op != .lit) {
                    try w.writeAll("if (");
                    try r.expr(b.c);
                    try w.print(") break :b{d} ", .{b.label});
                    try r.expr(b.early);
                    try w.writeAll(";\n");
                }
                try w.print("break :b{d} ", .{b.label});
                try r.expr(b.last);
                try w.writeAll(";\n}");
            },
        }
    }

    fn compared(c: Cmp) []const u8 {
        return switch (c) {
            .lt => "<",
            .lte => "<=",
            .eq => "==",
            .gte => ">=",
            .gt => ">",
            .neq => "!=",
        };
    }

    fn symbol(b: Bin) []const u8 {
        return switch (b) {
            .add_wrap => "+%",
            .sub_wrap => "-%",
            .mul_wrap => "*%",
            .add_sat => "+|",
            .sub_sat => "-|",
            .mul_sat => "*|",
            .add => "+",
            .sub => "-",
            .mul => "*",
            .bit_and => "&",
            .bit_or => "|",
            .xor => "^",
            .div => "/",
            .rem => "%",
            .shl => "<<",
            .shr => ">>",
            .div_trunc, .div_floor, .mod => unreachable,
        };
    }
};

fn renderFunc(c: *const Case, n: usize, f: usize, w: *Writer) Writer.Error!void {
    var buf: [256]u8 = undefined;
    var nowhere: Writer.Discarding = .init(&buf);
    var first: Render = .{ .w = &nowhere.writer, .case = c, .n = n, .func = &c.funcs[f] };
    try first.all(f);
    var r: Render = .{ .w = w, .case = c, .n = n, .func = &c.funcs[f], .used = first.used, .written = first.written };
    try r.all(f);
}

const Generator = struct {
    r: std.Random,
    arena: Allocator,
    funcs: [4]Func = undefined,
    n_funcs: u8,
    /// Of the function being made:
    f: u8 = 0,
    locals: std.ArrayList(Local) = .empty,
    /// The locals in scope.
    visible: std.ArrayList(u16) = .empty,
    loops: u8 = 0,
    label: u32 = 0,
    /// Statements still to make.
    left: i32 = 0,
    /// The locals read so far.
    seen: std.bit_set.Static(64) = .empty,
    /// Places used of late, which are used again more often than others.
    recent: [6]?Place = @splat(null),
    n_recent: usize = 0,
    /// What the call being made is assigned to.
    target: ?Place = null,
    /// Whether a call copies memory and writes it for its next argument.
    eager: bool = false,
    /// Whether a place may be a part that is not there.
    risky: bool = false,
    /// Whether a place may be what a slice points to.
    deep: bool = false,
    /// Whether the function being made calls nothing, so that a backend may
    /// inline it.
    leaf: bool = false,

    const Error = Allocator.Error;
    const scalars = [_]Ty{ .u8, .u8, .i8, .u16, .i32, .u32, .u32, .u64, .i64, .usize, .u3, .i5, .u100, .i100 };
    const numbers = scalars ++ [_]Ty{ .f32, .f64, .f64 };
    const vectors = [_]Ty{ .X, .X, .Y, .Z, .L, .C, .E, .F, .H, .Q };
    const aggregates = vectors ++ [_]Ty{ .D, .D, .O, .O } ++ [_]Ty{ .S, .S, .T, .B, .N, .N, .A, .W, .P, .M } ++ tagged ++ [_]Ty{ .K, .Qu, .Qu, .Qs, .I };
    const tagged = [_]Ty{ .Ou, .Os, .Os, .On, .U, .U, .J, .J, .Oq };

    fn chance(g: *Generator, percent: u8) bool {
        return g.r.uintLessThan(u8, 100) < percent;
    }

    fn any(g: *Generator, comptime T: type, of: []const T) T {
        return of[g.r.uintLessThan(usize, of.len)];
    }

    fn case(g: *Generator) Error!Case {
        // The first function called returns in memory what the second does.
        const pair: ?Ty = if (g.chance(30)) g.any(Ty, &.{ .N, .N, .M, .W, .R, .On, .U }) else null;
        g.n_funcs = if (pair != null) 3 + g.r.uintLessThan(u8, 2) else if (g.chance(10)) 1 else 2 + g.r.uintLessThan(u8, 3);
        for (g.funcs[0..g.n_funcs], 0..) |*f, i| {
            var params: std.ArrayList(Local) = .empty;
            if (i == 0) {
                for ([_]Ty{ .u8, .u32, .i8 }) |t| try params.append(g.arena, .{ .ty = t, .kind = .value, .fixed = true, .known = false });
                for (0..2) |_| try params.append(g.arena, .{ .ty = .N, .kind = .ptr, .fixed = true, .known = false });
            }
            // One that returns one of two small structs.
            const same: ?Ty = if (i == 1 or i == 2) pair else null;
            const chooses = i != 0 and same == null and g.chance(15);
            // One that returns in memory what may be another version of what
            // its first parameter points to.
            const updates: ?Ty = if (same != null) (if (i == 2 and g.r.boolean()) same else null) else if (i != 0 and !chooses and g.chance(30)) g.any(Ty, &.{ .N, .N, .N, .N, .M, .W, .On, .U }) else null;
            const makes = i != 0 and same == null and !chooses and updates == null and g.chance(12);
            if (makes) for (0..2) |_| try params.append(g.arena, .{ .ty = .usize, .kind = .value, .fixed = true, .known = true });
            const mode: @FieldType(Func, "mode") = if (i == 0 or updates != null or same != null) .@"noinline" else if (chooses) .@"inline" else if (g.chance(60)) .plain else if (g.chance(40)) .@"inline" else .@"noinline";
            if (updates) |ty| try params.append(g.arena, .{ .ty = ty, .kind = if (g.r.boolean()) .ptr else .const_ptr, .fixed = true, .known = false });
            // Or fails, for some of the numbers it is given.
            const refuses = updates != null and same == null and g.chance(35);
            if (refuses) try params.append(g.arena, .{ .ty = .u8, .kind = .value, .fixed = true, .known = false });
            if (i != 0) for (0..g.r.uintAtMost(usize, 4)) |_| {
                const how = g.r.uintLessThan(u8, 10);
                // One in memory, then one whose computing may write that.
                if (params.items.len == 0 and g.chance(20)) {
                    for ([_]Ty{ g.any(Ty, &.{ .N, .M, .W, .R }), g.any(Ty, &numbers) }) |ty| try params.append(g.arena, .{ .ty = ty, .kind = .value, .fixed = true, .known = mode == .@"inline" });
                    continue;
                }
                if (params.items.len == 4) break;
                try params.append(g.arena, .{
                    .ty = if (how < 3) g.any(Ty, &numbers) else if (how < 6) g.any(Ty, &aggregates) else g.any(Ty, &.{ .S, .S, .S, .T, .N, .N, .R, .W, .P, .M, .u32, .u64, .Os, .Ou, .On, .U, .U, .J, .K, .Qu, .Qu, .Qs, .Qs, .Oq, .I, .I, .D, .X, .Y, .Z }),
                    .kind = if (how < 6) .value else if (how < 9) .ptr else .const_ptr,
                    .fixed = true,
                    .known = mode == .@"inline",
                });
            };
            f.* = .{
                .mode = mode,
                .n_params = @intCast(params.items.len),
                .locals = params.items,
                .ret = if (i == 0) .u32 else if (makes) .Qu else if (same orelse updates) |ty| ty else if (chooses) g.any(Ty, &.{ .S, .T }) else if (g.chance(10)) .void else if (g.chance(45)) g.any(Ty, &numbers) else g.any(Ty, &aggregates),
                .fails = refuses or i != 0 and !chooses and updates == null and same == null and g.chance(35),
                .body = &.{},
                .result = null,
            };
        }
        for (0..g.n_funcs) |i| try g.function(@intCast(i));
        return .{ .funcs = try g.arena.dupe(Func, g.funcs[0..g.n_funcs]), .want = undefined };
    }

    fn function(g: *Generator, i: u8) Error!void {
        const f = &g.funcs[i];
        g.f = i;
        g.locals = .empty;
        try g.locals.appendSlice(g.arena, f.locals);
        g.visible = .empty;
        for (0..f.n_params) |p| try g.visible.append(g.arena, @intCast(p));
        g.loops = 0;
        g.seen = .empty;
        g.recent = @splat(null);
        // Small ones fit the inliner's budget.
        const relays = f.ret != .void and !isScalar(f.ret) and !f.fails and i + 1 < g.n_funcs and g.funcs[i + 1].ret == f.ret and !g.funcs[i + 1].fails;
        g.leaf = f.mode == .plain and !relays and g.chance(70);
        g.left = if (i == 0) 14 else if (g.leaf) g.any(i32, &.{ 0, 0, 1, 2 }) else g.any(i32, &.{ 0, 1, 1, 2, 3, 6 });
        var first: std.ArrayList(Stmt) = .empty;
        // A local that becomes the result, in the caller's memory.
        const chooses = f.mode == .@"inline" and (f.ret == .S or f.ret == .T) and !f.fails;
        const updates = isUpdate(f);
        const refuses = isRefusal(f);
        const kept: ?u16 = if (refuses or isMaker(f)) null else if (chooses or updates or !isScalar(f.ret) and f.ret != .void and g.chance(if (relays) 90 else 35)) try g.result(&first) else null;
        for (g.visible.items[0..f.n_params]) |l| {
            const of = f.locals[l];
            if (i != 0 and of.kind == .value and !isScalar(of.ty) and g.r.boolean()) try g.observe(&first, l);
        }
        try first.appendSlice(g.arena, try g.stmts(g.left));
        if (refuses) {
            const c = try g.make(.bool, .{ .cmp = .{ .tag = .eq, .l = try g.make(.u8, .{ .read = g.whole(1) }), .r = try g.lit(.u8, g.r.intRangeAtMost(u8, 1, 3)) } });
            f.early = .{ .first = try g.expr(f.ret, 1), .c = c };
            f.body = first.items;
            f.result = try g.shuffled(f.ret, g.whole(0));
            f.locals = g.locals.items;
            return;
        }
        if (updates) {
            // The old version is still what it was.
            try g.observe(&first, 0);
        }
        if (updates or relays and kept != null and g.r.boolean()) {
            const callee = for (g.funcs[i + 1 .. g.n_funcs], i + 1..) |*other, k| {
                if (isUpdate(other) and !other.fails and other.ret == f.ret) break k;
            } else null;
            if (callee) |k| {
                g.target = g.whole(kept.?);
                const value = try g.make(f.ret, .{ .call = try g.call(@intCast(k), false, 0) });
                try first.append(g.arena, .{ .leave = .{ .c = try g.compare(0), .how = .@"return", .value = value } });
            }
        }
        if (i == 0 and g.n_funcs > 2 and partCount(g.funcs[1].ret) != 0 and g.funcs[1].ret == g.funcs[2].ret) {
            const value = try g.make(g.funcs[1].ret, .{ .call = try g.call(1, false, 1) });
            const l = try g.local(.{ .ty = value.ty, .kind = .value, .fixed = true, .known = false });
            try first.append(g.arena, .{ .let = .{ .local = l, .value = value } });
            for (0..3) |_| try g.observe(&first, l);
        }
        if (kept != null and !chooses and !g.locals.items[kept.?].fixed and !(mayMiss(f.ret) and g.locals.items[kept.?].known) and g.chance(35)) {
            const to = try g.within(g.whole(kept.?));
            const late = try g.arena.dupe(Stmt, &.{.{ .assign = .{ .to = to, .op = null, .value = try g.expr(to.ty, 1) } }});
            try first.append(g.arena, .{ .@"defer" = late });
        }
        // Or one of two.
        if (kept != null and (chooses or g.chance(if (relays) 70 else 40))) {
            const value = try g.make(f.ret, .{ .read = g.whole(try g.result(&first)) });
            const c = if (relays) try g.odd() else try g.expr(.bool, 1);
            if (relays or !known(g, c)) try first.append(g.arena, .{ .leave = .{ .c = c, .how = .@"return", .value = value } });
        }
        f.body = first.items;
        f.result = if (f.ret == .void) null else if (isMaker(f)) try g.made() else if (kept) |l| try g.make(f.ret, .{ .read = g.whole(l) }) else try g.expr(f.ret, 2);
        f.locals = g.locals.items;
    }

    /// Whether a number in memory is odd: it is for some inputs.
    fn odd(g: *Generator) Error!*Expr {
        const low = try g.make(.u32, .{ .bin = .{ .tag = .bit_and, .l = (try g.read(.u32, 0)).?, .r = try g.lit(.u32, 1) } });
        return g.make(.bool, .{ .cmp = .{ .tag = .neq, .l = low, .r = try g.lit(.u32, 0) } });
    }

    /// Up to `n` statements, in a scope of their own unless it is a
    /// function's.
    fn stmts(g: *Generator, n: i32) Error![]Stmt {
        var list: std.ArrayList(Stmt) = .empty;
        const outer = g.visible.items.len;
        for (0..@intCast(n)) |_| {
            if (g.left <= 0) break;
            g.left -= 1;
            if (g.chance(if (g.loops != 0) 40 else 20)) try g.reread(&list) else switch (g.r.uintLessThan(u8, 64)) {
                0, 1, 2 => try g.total(&list),
                3, 4 => try g.choice(&list),
                5, 15 => try g.unused(&list),
                14 => try g.once(&list),
                16 => try g.restore(&list),
                17, 18 => try g.peek(&list),
                7, 8, 9 => try g.lend(&list),
                12, 13 => try g.update(&list),
                40, 41 => try g.guard(&list),
                61, 62, 63 => try g.bounded(&list),
                42, 43, 44 => try g.open(&list),
                45, 46, 47 => try g.recopy(&list),
                48, 49, 50 => try g.iterate(&list),
                51, 52 => try g.consume(&list),
                53, 54, 55 => try g.fill(&list),
                56, 57 => try g.shorten(&list),
                58, 59, 60 => try g.useMaker(&list),
                10, 11 => if (g.calleeOf(null)) |callee| {
                    g.eager = true;
                    defer g.eager = false;
                    try list.append(g.arena, .{ .call = .{ .ty = g.funcs[callee].ret, .call = try g.call(callee, true, 1) } });
                },
                6 => {
                    const loops = g.loops;
                    g.loops = 2;
                    defer g.loops = loops;
                    const body = try g.scope(2);
                    for (body) |s| {
                        if (mayLeave(s)) break;
                    } else try list.append(g.arena, .{ .@"defer" = body });
                },
                else => try g.stmt(&list),
            }
        }
        // What nothing reads tests nothing.
        for (g.visible.items[outer..]) |l| if (!g.seen.isSet(l) and g.chance(85)) try g.observe(&list, l);
        return list.items;
    }

    /// One that returns as many elements as one of its first two parameters
    /// says.
    fn isMaker(f: *const Func) bool {
        if (f.ret != .Qu or f.n_params < 2) return false;
        return for (f.locals[0..2]) |p| {
            if (p.ty != .usize or p.kind != .value) break false;
        } else true;
    }

    fn made(g: *Generator) Error!*Expr {
        const n = try g.make(.usize, .{ .read = g.whole(g.f % 2) });
        return g.make(.Qu, .{ .slice = .{ .of = (try g.place(.V, .pointer, 0)).?, .from = try g.lit(.usize, 0), .to = n } });
    }

    /// Calls one of those, and uses what it returns by those numbers.
    fn useMaker(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        if (g.locals.items.len >= 36) return;
        const f = for (g.funcs[g.f + 1 .. g.n_funcs], g.f + 1..) |*f, k| {
            if (isMaker(f)) break k;
        } else return;
        var by: [2]*Expr = undefined;
        for (&by) |*n| {
            const value = try g.few();
            if (known(g, value)) return;
            const l = try g.local(.{ .ty = .usize, .kind = .value, .fixed = true, .known = false });
            try out.append(g.arena, .{ .let = .{ .local = l, .value = value } });
            n.* = try g.make(.usize, .{ .read = g.whole(l) });
        }
        const value = try g.make(.Qu, .{ .call = try g.call(@intCast(f), false, 0) });
        const args = try g.arena.dupe(Call.Arg, value.op.call.args);
        for (args[0..2], by) |*a, n| a.* = .{ .value = n };
        value.op.call.args = args;
        const l = try g.local(.{ .ty = .Qu, .kind = .value, .fixed = true, .known = false });
        try out.append(g.arena, .{ .let = .{ .local = l, .value = value } });
        const k = try g.make(.usize, .{ .bin = .{ .tag = .bit_and, .l = try g.expr(.usize, 0), .r = try g.lit(.usize, 7) } });
        if (known(g, k)) return;
        var at = try g.partAt(g.whole(l), 0);
        at.steps = try g.arena.dupe(Place.Step, &.{.{ .index = k }});
        g.seen.set(l);
        const then = try g.arena.dupe(Stmt, &.{.{ .note = try g.make(.u32, .{ .read = at }) }});
        try out.append(g.arena, .{ .when = .{ .c = try g.make(.bool, .{ .cmp = .{ .tag = .lt, .l = k, .r = by[g.r.uintLessThan(usize, 2)] } }), .then = then, .other = &.{} } });
    }

    /// See `case`.
    fn isUpdate(f: *const Func) bool {
        return f.mode == .@"noinline" and f.n_params != 0 and f.locals[0].kind != .value and f.locals[0].ty == f.ret;
    }

    /// An update that fails for some of the numbers it is given.
    fn isRefusal(f: *const Func) bool {
        return isUpdate(f) and f.fails and f.n_params > 1 and f.locals[1].kind == .value and f.locals[1].ty == .u8;
    }

    fn update(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        if (g.locals.items.len >= 40) return;
        const f = for (g.funcs[g.f + 1 .. g.n_funcs], g.f + 1..) |*f, k| {
            if (isUpdate(f)) break k;
        } else return;
        const ty = g.funcs[f].ret;
        const fails = g.funcs[f].fails;
        if (isRefusal(&g.funcs[f]) and g.loops != 2 and g.r.boolean()) return g.repeat(@intCast(f), out);
        const value = try g.expr(ty, 1);
        const l = try g.local(.{ .ty = ty, .kind = .value, .fixed = false, .known = known(g, value) });
        try out.append(g.arena, .{ .let = .{ .local = l, .value = value } });
        const by = if (!fails and g.r.boolean()) by: {
            const p = try g.local(.{ .ty = ty, .kind = .ptr, .fixed = true, .known = false });
            try out.append(g.arena, .{ .let_ptr = .{ .local = p, .of = g.whole(l) } });
            break :by p;
        } else l;
        g.target = g.whole(by);
        const after = try g.make(ty, .{ .call = try g.call(@intCast(f), false, 0) });
        const ret = g.funcs[g.f].ret;
        if (fails and ret != .void) {
            after.op.call.handler = .@"return";
            after.op.call.other = try g.expr(ret, 0);
        }
        try out.append(g.arena, .{ .assign = .{ .to = g.whole(l), .op = null, .value = after } });
        try g.observe(out, l);
        try g.observe(out, l);
    }

    /// Calls `f`, which fails for some iteration, in a loop that then ends:
    /// the result is still the last call's that did not.
    fn repeat(g: *Generator, f: u8, out: *std.ArrayList(Stmt)) Error!void {
        const ty = g.funcs[f].ret;
        const outer = g.visible.items.len;
        const counter = try g.local(.{ .ty = .usize, .kind = .value, .fixed = true, .known = false });
        g.seen.set(counter);
        g.target = (try g.place(ty, if (g.funcs[f].locals[0].kind == .ptr) .pointer else .const_pointer, 0)).?;
        const value = try g.make(ty, .{ .call = try g.call(f, false, 0) });
        g.visible.shrinkRetainingCapacity(outer);
        const args = try g.arena.dupe(Call.Arg, value.op.call.args);
        args[1] = .{ .value = try g.make(.u8, .{ .cast = .{ .tag = .truncate, .of = try g.make(.usize, .{ .read = g.whole(counter) }) } }) };
        value.op.call = .{ .f = f, .args = args, .handler = .@"break", .other = null };
        const l = try g.local(.{ .ty = ty, .kind = .value, .fixed = false, .known = false });
        const body = try g.arena.dupe(Stmt, &.{.{ .assign = .{ .to = g.whole(l), .op = null, .value = value } }});
        try out.append(g.arena, .{ .undef = .{ .local = l, .ty = ty } });
        try out.append(g.arena, .{ .loop = .{ .local = counter, .trips = g.r.intRangeAtMost(u8, 1, 5), .limit = null, .body = body } });
        try g.observe(out, l);
        try g.observe(out, l);
    }

    /// A `ty` of parts of `p`, which is one, elements in any order.
    fn shuffled(g: *Generator, ty: Ty, p: Place) Error!*Expr {
        if (hasTag(ty)) {
            const k = g.r.uintLessThan(u8, @intCast(partCount(ty)));
            return g.make(ty, .{ .wrap = .{ .k = k, .of = try g.unwrap(partType(ty, k), 0) orelse try g.expr(partType(ty, k), 0) } });
        }
        if (partCount(ty) == 0) return g.expr(ty, 1);
        const parts = try g.arena.alloc(*Expr, partCount(ty));
        for (parts, 0..) |*part, k| {
            const from = if (infoOf(ty) == .array) g.r.uintLessThan(usize, parts.len) else k;
            const q = try g.partAt(p, @intCast(from));
            part.* = if (g.chance(80)) try g.make(q.ty, .{ .read = q }) else try g.expr(q.ty, 0);
        }
        return g.make(ty, .{ .init = parts });
    }

    fn result(g: *Generator, out: *std.ArrayList(Stmt)) Error!u16 {
        const ty = g.funcs[g.f].ret;
        // From a call, and then a second one too.
        const before = out.items.len != 0 and out.items[0] == .let and out.items[0].let.value.op == .call;
        const callee = if (before or g.chance(60)) callee: {
            // A failing one's result is a block's, not the call's.
            const f = g.calleeOf(ty) orelse break :callee null;
            break :callee if (g.funcs[f].fails) g.calleeOf(ty) else f;
        } else null;
        const value = if (callee) |f| try g.make(ty, .{ .call = try g.call(f, false, 1) }) else try g.expr(ty, 1);
        const l = try g.local(.{ .ty = ty, .kind = .value, .fixed = callee != null and g.chance(70), .known = known(g, value) });
        g.seen.set(l);
        try out.append(g.arena, .{ .let = .{ .local = l, .value = value } });
        return l;
    }

    fn whole(g: *const Generator, l: u16) Place {
        const of = g.locals.items[l];
        return .{ .ty = of.ty, .base = if (of.kind == .value) .{ .local = l } else .{ .deref = l }, .base_ty = of.ty, .steps = &.{} };
    }

    fn note(g: *Generator, out: *std.ArrayList(Stmt), e: *Expr) Error!void {
        if (!g.leaf) try out.append(g.arena, .{ .note = e });
    }

    /// Notes some of what `l` is or points to.
    fn observe(g: *Generator, out: *std.ArrayList(Stmt), l: u16) Error!void {
        const p = g.whole(l);
        if (p.ty != .void) try g.note(out, try g.look(try g.make(p.ty, .{ .read = p })));
    }

    /// A scalar that says something of `e`, and never panics.
    fn look(g: *Generator, e: *Expr) Error!*Expr {
        if (isScalar(e.ty)) return e;
        if (isSlice(e.ty)) {
            const len = try g.make(.usize, .{ .len = e });
            if (e.op != .read or known(g, e) or g.chance(30)) return len;
            const first = try g.look(try g.make(partType(e.ty, 0), .{ .read = try g.partAt(e.op.read, 0) }));
            const any_ = try g.make(.bool, .{ .cmp = .{ .tag = .neq, .l = len, .r = try g.lit(.usize, 0) } });
            return g.make(first.ty, .{ .cond = .{ .c = any_, .t = first, .e = try g.literal(first.ty) } });
        }
        const k = g.r.uintLessThan(u8, @intCast(partCount(e.ty)));
        const of = partType(e.ty, k);
        if (!hasTag(e.ty)) {
            if (e.op != .read) return g.look(try g.make(of, .{ .part = .{ .k = k, .of = e } }));
            return g.look(try g.make(of, .{ .read = try g.partAt(e.op.read, k) }));
        }
        if (g.locals.items.len >= 50 or of == .void or g.chance(20)) return g.make(.bool, .{ .is = .{ .k = if (infoOf(e.ty) == .optional) g.r.uintLessThan(u8, 2) else k, .of = e } });
        if (infoOf(e.ty) == .optional and g.chance(40)) return g.look(try g.make(of, .{ .orelse_ = .{ .of = e, .other = try g.expr(of, 0) } }));
        const l = try g.local(.{ .ty = of, .kind = .value, .fixed = true, .known = known(g, e) });
        _ = g.visible.pop();
        g.seen.set(l);
        const then = try g.look(try g.make(of, .{ .read = g.whole(l) }));
        return g.make(then.ty, .{ .open = .{ .k = k, .of = e, .local = l, .then = then, .other = if (then.ty == .bool) try g.compare(0) else try g.literal(then.ty) } });
    }

    fn partAt(g: *Generator, p: Place, k: u8) Error!Place {
        var q = p;
        const step: Place.Step = if (infoOf(p.ty) == .array or isVector(p.ty) or isSlice(p.ty)) .{ .index = try g.lit(.usize, k) } else .{ .field = k };
        q.steps = try std.mem.concat(g.arena, Place.Step, &.{ p.steps, &.{step} });
        q.ty = partType(p.ty, k);
        return q;
    }

    /// Uses a part of an optional or union where it is known to be there,
    /// perhaps after a write that changes that.
    fn guard(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        const p = (try g.place(g.any(Ty, &tagged), .write, 0)).?;
        if (g.locals.items.len >= 38 or p.base == .local and g.locals.items[p.base.local].known) return;
        const k = g.r.uintLessThan(u8, @intCast(partCount(p.ty)));
        const e = try g.make(p.ty, .{ .read = p });
        var body: std.ArrayList(Stmt) = .empty;
        const part = try g.partAt(p, k);
        const outer = g.visible.items.len;
        defer g.visible.shrinkRetainingCapacity(outer);
        if (g.r.boolean()) try body.append(g.arena, .{ .assign = .{ .to = part, .op = null, .value = try g.expr(part.ty, 1) } });
        if (g.chance(50)) try g.stmt(&body);
        if (g.chance(35)) {
            const other = g.r.uintLessThan(u8, @intCast(partCount(p.ty)));
            const value = if (g.r.boolean()) try g.expr(p.ty, 1) else try g.make(p.ty, .{ .wrap = .{ .k = other, .of = try g.expr(partType(p.ty, other), 0) } });
            try body.append(g.arena, .{ .assign = .{ .to = g.alias(p), .op = null, .value = value } });
        }
        if (part.ty != .void) for (0..g.r.intRangeAtMost(usize, 1, 2)) |_| {
            try g.note(&body, try g.look(try g.make(part.ty, .{ .read = part })));
        };
        const is = try g.make(.bool, .{ .is = .{ .k = if (infoOf(p.ty) == .optional) 1 else k, .of = e } });
        try out.append(g.arena, .{ .when = .{ .c = is, .then = body.items, .other = &.{} } });
    }

    /// Writes `p`, with `value` or of it, in one of the ways there are.
    fn change(g: *Generator, p: Place, value: *Expr) Error!Stmt {
        const how = g.r.uintLessThan(u8, 7);
        if (how == 6 and (isAtomic(p.ty) or isFloat(p.ty)) and !packedPart(p, .pointer)) {
            // Debug fills it with 0xaa.
            const raw: i128 = if (p.ty == .f32) 0xaaaa_aaaa else if (isFloat(p.ty)) 0xaaaa_aaaa_aaaa_aaaa else wrap(p.ty, 0xaaaa_aaaa_aaaa_aaaa);
            return .{ .assign = .{ .to = p, .op = null, .undef = true, .value = try g.lit(p.ty, raw) } };
        }
        if (how < 2 or !isAtomic(p.ty) or packedPart(p, .pointer)) return .{ .assign = .{ .to = p, .op = null, .value = value } };
        if (how == 2) return .{ .assign = .{ .to = p, .op = null, .atomic = true, .value = value } };
        if (how == 3 and p.ty == .u64) return .{ .discard = try g.make(.u64, .{ .assembly = .{ .tag = .swapped, .trash = g.r.int(u4), .of = p, .l = value } }) };
        return .{ .discard = try g.make(p.ty, .{ .atomic = .{ .tag = g.any(Atomic, &.{ .Add, .Or, .Xchg, .Max }), .of = p, .by = value } }) };
    }

    /// Reads an element where its index is known to be one, perhaps after
    /// a write that changes that.
    fn bounded(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        const ty = g.any(Ty, &.{ .u8, .u32, .u64, .u64, .usize });
        const p = (try g.place(ty, .write, 0)).?;
        const all = (try g.place(g.any(Ty, &.{ .A, .W, .R, .V }), .read, 0)).?;
        const i = try g.make(ty, .{ .read = p });
        if (known(g, i)) return;
        var body: std.ArrayList(Stmt) = .empty;
        const outer = g.visible.items.len;
        switch (g.r.uintLessThan(u8, 6)) {
            0 => {},
            1 => try g.stmt(&body),
            else => try body.append(g.arena, try g.change(g.alias(p), try g.lit(ty, g.r.uintLessThan(u8, 4)))),
        }
        var element = all;
        const at = try g.make(.usize, .{ .cast = .{ .tag = .as, .of = i } });
        element.steps = try std.mem.concat(g.arena, Place.Step, &.{ all.steps, &.{.{ .index = if (ty == .usize) i else at }} });
        element.ty = partType(all.ty, 0);
        try g.note(&body, try g.look(try g.make(element.ty, .{ .read = element })));
        g.visible.shrinkRetainingCapacity(outer);
        const less = try g.make(.bool, .{ .cmp = .{ .tag = .lt, .l = i, .r = try g.lit(ty, @intCast(partCount(all.ty))) } });
        try out.append(g.arena, .{ .when = .{ .c = less, .then = body.items, .other = &.{} } });
    }

    /// Opens an optional or union, and writes it before the part is used.
    fn open(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        if (g.locals.items.len >= 36) return;
        const ty = g.any(Ty, &tagged);
        const by_ptr = g.chance(40);
        const of = if (by_ptr or g.chance(70)) try g.make(ty, .{ .read = (try g.place(ty, .pointer, 0)).? }) else try g.expr(ty, 1);
        var locals: [4]u16 = undefined;
        var bodies: [4][]Stmt = @splat(&.{});
        const outer = g.visible.items.len;
        for (0..partCount(ty)) |k| {
            defer g.visible.shrinkRetainingCapacity(outer);
            const l = try g.local(.{ .ty = partType(ty, k), .kind = if (by_ptr) .ptr else .value, .fixed = true, .known = !by_ptr and known(g, of) });
            locals[k] = l;
            var body: std.ArrayList(Stmt) = .empty;
            if (g.chance(50)) {
                const p = if (by_ptr) g.whole(l) else if (of.op == .read and g.usable(of.op.read, .write)) g.alias(of.op.read) else (try g.place(ty, .write, 0)).?;
                const to = if (hasTag(p.ty) or partCount(p.ty) == 0 or g.r.boolean()) p else try g.within(p);
                try body.append(g.arena, .{ .assign = .{ .to = to, .op = null, .value = try g.expr(to.ty, 1) } });
            } else try body.appendSlice(g.arena, try g.stmts(1));
            if (g.chance(85)) try g.observe(&body, l);
            bodies[k] = body.items;
        }
        if (infoOf(ty) == .optional and g.r.boolean()) bodies[1] = try g.scope(1);
        try out.append(g.arena, .{ .open = .{ .of = of, .by_ptr = by_ptr, .locals = locals, .bodies = bodies } });
        if (of.op == .read) try g.note(out, try g.look(of));
    }

    /// The elements of a slice, or the numbers of them.
    fn iterate(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        if (g.locals.items.len >= 38 or g.loops == 2) return;
        const ty: Ty = if (g.chance(70)) .Qu else .Qs;
        const of = try g.expr(ty, 1);
        const outer = g.visible.items.len;
        defer g.visible.shrinkRetainingCapacity(outer);
        g.loops += 1;
        defer g.loops -= 1;
        if (of.op == .read and !known(g, of) and g.r.boolean()) {
            const counter = try g.local(.{ .ty = .usize, .kind = .value, .fixed = true, .known = false });
            const len = try g.make(.usize, .{ .len = of });
            // Of something else that may be as long.
            const limit = if (g.chance(70)) len else try g.make(.usize, .{ .len = try g.expr(ty, 0) });
            var at = try g.partAt(of.op.read, 0);
            at.steps = try std.mem.concat(g.arena, Place.Step, &.{ of.op.read.steps, &.{.{ .index = try g.make(.usize, .{ .read = g.whole(counter) }) }} });
            g.seen.set(counter);
            var body: std.ArrayList(Stmt) = .empty;
            const first = try g.look(try g.make(at.ty, .{ .read = at }));
            if (g.r.boolean()) try g.note(&body, first);
            if (g.r.boolean()) try body.append(g.arena, .{ .assign = .{ .to = at, .op = null, .value = try g.expr(at.ty, 1) } });
            try body.appendSlice(g.arena, try g.stmts(2));
            try g.note(&body, first);
            return out.append(g.arena, .{ .loop = .{ .local = counter, .trips = 0, .limit = limit, .body = body.items } });
        }
        const by_ptr = g.r.boolean();
        const l = try g.local(.{ .ty = partType(ty, 0), .kind = if (by_ptr) .ptr else .value, .fixed = true, .known = false });
        const body = try g.stmts(3);
        try out.append(g.arena, .{ .each = .{ .of = of, .by_ptr = by_ptr, .local = l, .body = body } });
    }

    /// Takes a slice's elements off its front.
    fn consume(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        if (g.locals.items.len >= 38 or g.loops == 2) return;
        const ty: Ty = if (g.chance(70)) .Qu else .Qs;
        const s = (try g.place(ty, .write, 0)).?;
        if (s.base == .local and g.locals.items[s.base.local].known) return;
        const outer = g.visible.items.len;
        defer g.visible.shrinkRetainingCapacity(outer);
        const counter = try g.local(.{ .ty = .usize, .kind = .value, .fixed = true, .known = false });
        g.loops += 1;
        defer g.loops -= 1;
        const e = try g.make(ty, .{ .read = s });
        const none = try g.make(.bool, .{ .cmp = .{ .tag = .eq, .l = try g.make(.usize, .{ .len = e }), .r = try g.lit(.usize, 0) } });
        var body: std.ArrayList(Stmt) = .empty;
        try body.append(g.arena, .{ .leave = .{ .c = none, .how = .@"break", .value = null } });
        const first = try g.partAt(s, 0);
        try g.note(&body, try g.look(try g.make(first.ty, .{ .read = first })));
        try body.appendSlice(g.arena, try g.stmts(1));
        const rest = try g.make(ty, .{ .slice = .{ .of = s, .from = try g.lit(.usize, 1), .to = null } });
        try body.append(g.arena, .{ .assign = .{ .to = s, .op = null, .value = rest } });
        try body.appendSlice(g.arena, try g.stmts(1));
        try out.append(g.arena, .{ .loop = .{ .local = counter, .trips = g.r.intRangeAtMost(u8, 1, 8), .limit = null, .body = body.items } });
    }

    fn shorten(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        const of = (try g.place(if (g.chance(70)) .Qu else .Qs, .write, 0)).?;
        const op = g.any(Bin, &.{ .sub, .bit_and, .div });
        const by = if (op == .bit_and and g.r.boolean()) try g.expr(.usize, 1) else try g.lit(.usize, if (op == .sub) 1 else 2);
        const e = try g.make(of.ty, .{ .read = of });
        if (known(g, e)) return;
        if (g.r.boolean()) try g.note(out, try g.look(e));
        try out.append(g.arena, .{ .shorten = .{ .of = of, .op = op, .by = by } });
        for (0..2) |_| try g.note(out, try g.look(e));
    }

    fn fill(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        const ty: Ty = if (g.chance(70)) .Qu else .Qs;
        const how = g.r.uintLessThan(u8, 3);
        const n = g.r.uintLessThan(u8, 4);
        const to = if (how == 0) try g.expr(ty, 1) else try g.front(ty, n);
        const value = if (how == 0) try g.expr(partType(ty, 0), 1) else if (g.chance(95)) try g.front(ty, n) else try g.expr(ty, 1);
        if (known(g, to) and known(g, value)) return;
        try out.append(g.arena, .{ .fill = .{ .to = to, .value = value, .overlaps = how == 1 } });
        if (to.op == .slice and !known(g, to)) try g.note(out, try g.look(try g.make(to.op.slice.of.ty, .{ .read = to.op.slice.of })));
    }

    /// `n` elements of a slice or an array.
    fn front(g: *Generator, ty: Ty, n: u8) Error!*Expr {
        const of = if (g.chance(60)) (try g.place(ty, .read, 0)).? else (try g.place(if (ty == .Qs) .R else g.any(Ty, &.{ .V, .W }), .pointer, 0)).?;
        const from = if (isSlice(of.ty) and g.chance(80)) 0 else g.r.uintLessThan(u8, 2);
        if (known(g, try g.make(of.ty, .{ .read = of }))) return g.cut(ty, 0);
        const k = @min(n, 3 - from);
        return g.make(ty, .{ .slice = .{ .of = of, .from = try g.lit(.usize, from), .to = try g.lit(.usize, from + k) } });
    }

    /// Some of the elements of a slice or an array.
    fn cut(g: *Generator, ty: Ty, depth: u8) Error!*Expr {
        const array: Ty = if (ty == .Qs) .R else g.any(Ty, &.{ .V, .V, .W, .P });
        const of = if (g.chance(40)) (try g.place(ty, .read, depth)).? else (try g.place(array, .pointer, depth)).?;
        const whole_ = known(g, try g.make(of.ty, .{ .read = of }));
        // Sema may know that one has no elements.
        const n: u8 = if (!isSlice(of.ty)) @intCast(partCount(of.ty)) else if (whole_) 0 else 2;
        const a = g.r.uintAtMost(u8, if (isSlice(of.ty)) n / 2 else n);
        const b = g.r.intRangeAtMost(u8, a, n);
        var from = try g.lit(.usize, a);
        var to: ?*Expr = if (g.chance(40)) null else try g.lit(.usize, b);
        if (depth != 0 and !whole_) {
            // Now and then one that is out of bounds.
            const i = try g.expr(.usize, depth - 1);
            if (g.chance(30) and !known(g, i)) from = try g.make(.usize, .{ .bin = .{ .tag = .bit_and, .l = i, .r = try g.lit(.usize, 1) } });
            const j = try g.expr(.usize, depth - 1);
            if (g.chance(30) and !known(g, j)) to = try g.make(.usize, .{ .bin = .{ .tag = .bit_and, .l = j, .r = try g.lit(.usize, 3) } });
        }
        return g.make(ty, .{ .slice = .{ .of = of, .from = from, .to = to } });
    }

    /// Copies an optional or union, writes it, and looks at both.
    fn recopy(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        if (g.locals.items.len >= 38) return;
        const ty = g.any(Ty, &tagged);
        const all = (try g.place(ty, .write, 0)).?;
        const copy = try g.local(.{ .ty = ty, .kind = .value, .fixed = g.chance(80), .known = false });
        try out.append(g.arena, .{ .let = .{ .local = copy, .value = try g.make(ty, .{ .read = all }) } });
        if (g.chance(50)) {
            const k = g.r.uintLessThan(u8, @intCast(partCount(ty)));
            // Of what it is now, sometimes.
            const from = if (g.r.boolean()) copy else null;
            const value = if (from) |l| try g.lookFor(partType(ty, k), l) else try g.expr(partType(ty, k), 1);
            try out.append(g.arena, .{ .assign = .{ .to = g.alias(all), .op = null, .value = try g.make(ty, .{ .wrap = .{ .k = k, .of = value } }) } });
        } else if (g.r.boolean()) {
            try out.append(g.arena, .{ .assign = .{ .to = g.alias(all), .op = null, .value = try g.expr(ty, 1) } });
        } else try g.stmt(out);
        try g.observe(out, copy);
        if (g.r.boolean()) try g.note(out, try g.look(try g.make(ty, .{ .read = all })));
    }

    /// A `ty` made of parts of `l` where it is an aggregate.
    fn lookFor(g: *Generator, ty: Ty, l: u16) Error!*Expr {
        if (isScalar(ty) or hasTag(ty) or isSlice(ty)) {
            const e = try g.look(try g.make(g.locals.items[l].ty, .{ .read = g.whole(l) }));
            return if (e.ty == ty) e else g.expr(ty, 0);
        }
        const parts = try g.arena.alloc(*Expr, partCount(ty));
        for (parts, 0..) |*part, k| part.* = try g.lookFor(partType(ty, k), l);
        return g.make(ty, .{ .init = parts });
    }

    /// A scalar in `p`.
    fn within(g: *Generator, p: Place) Error!Place {
        var q = p;
        while (!isScalar(q.ty)) {
            if (isSlice(q.ty)) {
                q = try g.partAt(q, g.r.uintLessThan(u8, 2));
                continue;
            }
            var k = g.r.uintLessThan(u8, @intCast(partCount(q.ty)));
            if (partType(q.ty, k) == .void) k = 0;
            // Rather one that is there.
            if (hasTag(partType(q.ty, k)) or partType(q.ty, k) == .void) k = g.r.uintLessThan(u8, @intCast(partCount(q.ty)));
            q = try g.partAt(q, k);
        }
        return q;
    }

    /// Copies a place or reads a scalar of it, does something that may
    /// write it, and looks at both.
    fn reread(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        if (g.locals.items.len >= 40) return;
        if (g.chance(20)) {
            // A field, around a write of the whole.
            const of = try g.pointed(&.{ .S, .T, .N });
            var field = of;
            const k = if (of.ty == .N) 3 else g.r.uintLessThan(u8, @intCast(partCount(of.ty)));
            field.ty = partType(of.ty, k);
            field.steps = try std.mem.concat(g.arena, Place.Step, &.{ of.steps, &.{.{ .field = k }} });
            try g.note(out, try g.make(field.ty, .{ .read = field }));
            const parts = try g.arena.alloc(*Expr, partCount(of.ty));
            for (parts, 0..) |*part, j| part.* = try g.expr(partType(of.ty, j), 1);
            try out.append(g.arena, .{ .assign = .{ .to = g.alias(of), .op = null, .value = try g.make(of.ty, .{ .init = parts }) } });
            return g.note(out, try g.make(field.ty, .{ .read = field }));
        }
        const all = (try g.place(g.any(Ty, &.{ .S, .N, .T, .B, .A, .W, .u32, .u8 }), .write, 0)).?;
        const part = try g.within(all);
        const value = try g.make(all.ty, .{ .read = all });
        const copy = try g.local(.{ .ty = all.ty, .kind = .value, .fixed = g.chance(80), .known = false });
        try out.append(g.arena, .{ .let = .{ .local = copy, .value = value } });
        if (g.chance(65)) {
            try out.append(g.arena, .{ .assign = .{ .to = g.alias(part), .op = null, .value = try g.expr(part.ty, 1) } });
        } else try g.stmt(out);
        var of_copy = part;
        of_copy.base = .{ .local = copy };
        of_copy.base_ty = all.ty;
        of_copy.steps = part.steps[all.steps.len..];
        g.seen.set(copy);
        try g.note(out, try g.make(part.ty, .{ .read = of_copy }));
        if (g.chance(50)) try g.note(out, try g.make(part.ty, .{ .read = part }));
    }

    /// Reads some of a copy in a loop that does nothing else, and then
    /// after it, for something or for nothing.
    fn peek(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        if (g.locals.items.len >= 39) return;
        const from = (try g.place(.S, .read, 0)).?;
        const copy = try g.local(.{ .ty = .S, .kind = .value, .fixed = true, .known = false });
        g.seen.set(copy);
        try out.append(g.arena, .{ .let = .{ .local = copy, .value = try g.make(.S, .{ .read = from }) } });
        const part = try g.within(g.whole(copy));
        const counter = try g.local(.{ .ty = .usize, .kind = .value, .fixed = true, .known = false });
        _ = g.visible.pop();
        const less = try g.make(.bool, .{ .cmp = .{ .tag = .lt, .l = try g.make(part.ty, .{ .read = part }), .r = try g.literal(part.ty) } });
        const body = try g.arena.dupe(Stmt, &.{.{ .discard = less }});
        try out.append(g.arena, .{ .loop = .{ .local = counter, .trips = g.r.intRangeAtMost(u8, 1, 2), .limit = null, .body = body } });
        if (g.r.boolean()) try g.note(out, try g.make(part.ty, .{ .read = part })) else {
            const parts = try g.arena.alloc(*Expr, partCount(.S));
            for (parts, 0..) |*e, k| e.* = if (part.ty == partType(.S, k)) try g.make(part.ty, .{ .read = part }) else try g.literal(partType(.S, k));
            try out.append(g.arena, .{ .discard = try g.make(.S, .{ .init = parts }) });
        }
        try out.append(g.arena, .{ .assert = try g.fact() });
    }

    /// How many times a loop runs, which no pass can tell.
    fn few(g: *Generator) Error!*Expr {
        return g.make(.usize, .{ .bin = .{ .tag = .bit_and, .l = try g.expr(.usize, 1), .r = try g.lit(.usize, 7) } });
    }

    /// What a pointer to one of `tys` points to, if there is one.
    fn pointed(g: *Generator, tys: []const Ty) Error!Place {
        for (g.visible.items) |l| {
            const of = g.locals.items[l];
            if (of.kind != .ptr or std.mem.findScalar(Ty, tys, of.ty) == null or g.chance(30)) continue;
            g.seen.set(l);
            return g.whole(l);
        }
        return (try g.place(g.any(Ty, tys), .write, 0)).?;
    }

    /// A variable that only the first trip of a loop sets and every trip
    /// reads: no other computes its value.
    fn once(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        if (g.locals.items.len >= 36 or g.loops == 2) return;
        const ty = g.any(Ty, &.{ .u8, .i32, .u32, .u64, .f64, .T, .S });
        const value = try g.expr(ty, 2);
        const l = try g.local(.{ .ty = ty, .kind = .value, .fixed = true, .known = false });
        g.seen.set(l);
        try out.append(g.arena, .{ .undef = .{ .local = l, .ty = ty } });
        const outer = g.visible.items.len;
        defer g.visible.shrinkRetainingCapacity(outer);
        const i = try g.local(.{ .ty = .usize, .kind = .value, .fixed = true, .known = false });
        g.seen.set(i);
        g.loops += 1;
        defer g.loops -= 1;
        const first = try g.make(.bool, .{ .cmp = .{ .tag = .eq, .l = try g.make(.usize, .{ .read = g.whole(i) }), .r = try g.lit(.usize, 0) } });
        const set = try g.arena.dupe(Stmt, &.{.{ .assign = .{ .to = g.whole(l), .op = null, .value = value } }});
        var body: std.ArrayList(Stmt) = .empty;
        try body.append(g.arena, .{ .when = .{ .c = first, .then = set, .other = &.{} } });
        try g.observe(&body, l);
        try body.appendSlice(g.arena, try g.stmts(2));
        try out.append(g.arena, .{ .loop = .{ .local = i, .trips = g.r.intRangeAtMost(u8, 2, 9), .limit = null, .body = body.items } });
    }

    /// Writes a local, then its old value back: `old` is computed while
    /// the local's register still holds what is written between.
    fn restore(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        if (g.locals.items.len >= 36) return;
        const checks = g.loops != 2 and g.chance(40);
        const ty = if (checks and g.r.boolean()) .bool else g.any(Ty, &scalars);
        const first = try g.expr(ty, 1);
        const l = try g.local(.{ .ty = ty, .kind = .value, .fixed = false, .known = known(g, first) });
        g.seen.set(l);
        try out.append(g.arena, .{ .let = .{ .local = l, .value = first } });
        const part = g.whole(l);
        const now = try g.make(part.ty, .{ .read = part });
        // Its next value is known before a check of this one, in a loop, so
        // that both are run-time values.
        if (checks) {
            const outer = g.visible.items.len;
            const counter = try g.local(.{ .ty = .usize, .kind = .value, .fixed = true, .known = false });
            const old = try g.local(.{ .ty = ty, .kind = .value, .fixed = true, .known = false });
            g.seen.set(old);
            const next = try g.expr(ty, 1);
            const new = try g.local(.{ .ty = ty, .kind = .value, .fixed = true, .known = known(g, next) });
            g.seen.set(new);
            const last = try g.make(ty, .{ .read = g.whole(old) });
            const check = if (ty == .bool) last else try g.compare(1);
            const body = try g.arena.dupe(Stmt, &.{
                .{ .let = .{ .local = old, .value = now } },
                .{ .let = .{ .local = new, .value = next } },
                if (!g.leaf and g.r.boolean()) .{ .note = last } else .{ .when = .{ .c = check, .dies = true, .then = try g.dying(), .other = &.{} } },
                .{ .assign = .{ .to = part, .op = null, .value = try g.make(ty, .{ .read = g.whole(new) }) } },
            });
            g.visible.shrinkRetainingCapacity(outer);
            try out.append(g.arena, .{ .loop = .{ .local = counter, .trips = g.r.intRangeAtMost(u8, 1, 5), .limit = null, .body = body } });
            return g.note(out, try g.make(ty, .{ .read = part }));
        }
        const value = if (g.r.boolean()) now else try g.make(part.ty, .{ .bin = .{ .tag = .add_wrap, .l = now, .r = try g.literal(part.ty) } });
        const old = try g.local(.{ .ty = part.ty, .kind = .value, .fixed = true, .known = known(g, value) });
        g.seen.set(old);
        try out.appendSlice(g.arena, &.{
            .{ .let = .{ .local = old, .value = value } },
            .{ .assign = .{ .to = part, .op = null, .value = try g.expr(part.ty, 0) } },
            .{ .assign = .{ .to = part, .op = null, .value = try g.make(part.ty, .{ .read = g.whole(old) }) } },
        });
        try g.note(out, try g.make(part.ty, .{ .read = part }));
    }

    /// `p`, or the same through another pointer, which points to the same
    /// memory for some inputs.
    fn alias(g: *Generator, p: Place) Place {
        var to = p;
        if (p.base == .deref and g.chance(40)) for (g.visible.items) |l| {
            const of = g.locals.items[l];
            if (l != p.base.deref and of.kind == .ptr and of.ty == p.base_ty) to.base = .{ .deref = l };
        };
        return to;
    }

    /// Adds up a scalar in memory in a loop, which may write it: before or
    /// after the read, for each iteration or on the way out.
    fn total(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        if (g.locals.items.len >= 38 or g.loops == 2) return;
        // Two fields of one struct, or one twice, and no writes.
        const how = g.r.uintLessThan(u8, 9);
        const reads = how < 3;
        const all = if (reads) try g.pointed(&.{ .S, .T }) else (try g.place(g.any(Ty, &.{ .S, .N, .W, .u32, .u8 }), .write, 0)).?;
        const part = try g.within(all);
        const sum = try g.local(.{ .ty = part.ty, .kind = .value, .fixed = false, .known = false });
        g.seen.set(sum);
        try out.append(g.arena, .{ .let = .{ .local = sum, .value = try g.make(part.ty, .{ .read = part }) } });
        const outer = g.visible.items.len;
        defer g.visible.shrinkRetainingCapacity(outer);
        const limit: ?*Expr = if (reads) try g.make(.usize, .{ .bin = .{ .tag = .add_wrap, .l = try g.few(), .r = try g.lit(.usize, 1) } }) else null;
        const counter = try g.local(.{ .ty = .usize, .kind = .value, .fixed = true, .known = false });
        g.loops += 1;
        defer g.loops -= 1;
        var body: std.ArrayList(Stmt) = .empty;
        // The value before, which a panic reads after a call.
        if (g.chance(25)) {
            const old = try g.local(.{ .ty = part.ty, .kind = .value, .fixed = true, .known = false });
            g.seen.set(old);
            try body.append(g.arena, .{ .let = .{ .local = old, .value = try g.make(part.ty, .{ .read = g.whole(sum) }) } });
            var then: std.ArrayList(Stmt) = .empty;
            try g.note(&then, try g.lit(.u8, 3));
            try g.note(&then, try g.make(part.ty, .{ .read = g.whole(old) }));
            try body.append(g.arena, .{ .when = .{ .c = try g.compare(1), .dies = true, .then = then.items, .other = &.{} } });
        }
        const add: Stmt = .{ .assign = .{ .to = g.whole(sum), .op = .add_wrap, .value = try g.make(part.ty, .{ .read = part }) } };
        const write: Stmt = .{ .assign = .{ .to = g.alias(part), .op = if (g.chance(60)) .add_wrap else null, .value = try g.expr(part.ty, 1) } };
        switch (how) {
            0, 1, 2 => try body.append(g.arena, add),
            3 => try body.appendSlice(g.arena, &.{ add, write }),
            4 => try body.appendSlice(g.arena, &.{ write, add }),
            5, 6 => {
                const on = try g.make(.u8, .{ .cast = .{ .tag = .truncate, .of = try g.make(.usize, .{ .read = g.whole(counter) }) } });
                g.seen.set(counter);
                var bodies: [3][]Stmt = undefined;
                for (&bodies) |*b| b.* = try g.arena.dupe(Stmt, if (g.r.boolean()) &.{ add, write } else &.{ write, add });
                try body.append(g.arena, .{ .pick = .{ .on = on, .bodies = bodies } });
            },
            else => {
                try body.append(g.arena, add);
                const then = try g.arena.dupe(Stmt, &.{ write, .{ .leave = .{ .c = try g.expr(.bool, 1), .how = if (g.r.boolean()) .@"break" else .@"continue", .value = null } } });
                try body.append(g.arena, .{ .when = .{ .c = try g.compare(1), .then = then, .other = &.{} } });
            },
        }
        if (reads or g.chance(20)) {
            const other = try g.within(all);
            const more = try g.make(.bool, .{ .cmp = .{ .tag = .gt, .l = try g.make(other.ty, .{ .read = other }), .r = try g.lit(other.ty, 1) } });
            const value = try g.make(part.ty, .{ .cond = .{ .c = more, .t = try g.lit(part.ty, 1), .e = try g.lit(part.ty, 0) } });
            try body.append(g.arena, .{ .assign = .{ .to = g.whole(sum), .op = .add_wrap, .value = value } });
        }
        try out.append(g.arena, .{ .loop = .{ .local = counter, .trips = g.r.intRangeAtMost(u8, 1, 9), .limit = limit, .body = body.items } });
        try g.note(out, try g.make(part.ty, .{ .read = g.whole(sum) }));
    }

    /// A `ty` whose computing writes some of `p`, if it can be.
    fn clobber(g: *Generator, ty: Ty, p: Place) Error!?*Expr {
        if (!g.usable(p, .write)) return null;
        const to = g.alias(if (g.r.boolean()) p else try g.within(p));
        const body = try g.arena.dupe(Stmt, &.{try g.change(to, try g.expr(to.ty, 0))});
        g.label += 1;
        const last = try g.expr(ty, 0);
        const e = try g.make(ty, .{ .block = .{ .label = g.label, .stmts = body, .c = if (g.r.boolean()) try g.lit(.bool, 0) else try g.compare(0), .early = try g.expr(ty, 0), .last = last } });
        return e;
    }

    /// One of the first `ty`s in the global's `V`.
    fn partOf(g: *Generator, ty: Ty) Error!Place {
        const from = try g.lit(.usize, g.r.uintLessThan(u8, 3));
        const steps = try g.arena.dupe(Place.Step, &.{ .{ .field = 3 }, .{ .slice = .{ .from = from, .ty = ty } } });
        return .{ .ty = ty, .base = .global, .base_ty = .G, .steps = steps };
    }

    /// The value of a block with several, or of a call, copied to memory.
    fn choice(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        if (g.chance(20)) {
            // One part of an array to another, which may overlap it.
            var ends: [2]Place = undefined;
            for (&ends) |*e| e.* = if (g.r.boolean()) try g.partOf(.W) else e: {
                var p = (try g.place(.Qu, .read, 0)).?;
                if (known(g, try g.make(.Qu, .{ .read = p }))) p = .{ .ty = .Qu, .base = .global, .base_ty = .G, .steps = &.{ .{ .field = 9 }, .{ .field = 0 } } };
                p.ty = .W;
                p.steps = try std.mem.concat(g.arena, Place.Step, &.{ p.steps, &.{.{ .slice = .{ .from = try g.lit(.usize, g.r.uintLessThan(u8, 2)), .ty = .W } }} });
                break :e p;
            };
            const value = try g.make(.W, .{ .read = ends[1] });
            return out.append(g.arena, .{ .assign = .{ .to = ends[0], .op = null, .value = value } });
        }
        const callee = if (g.chance(60)) g.calleeOf(.S) orelse g.calleeOf(.T) orelse g.calleeOf(null) else null;
        const ty = if (callee) |f| g.funcs[f].ret else g.any(Ty, &.{ .S, .S, .T, .N, .W });
        if (isScalar(ty) or ty == .void) return;
        var to = (try g.place(ty, .write, 1)).?;
        // Rather to memory that is no local's.
        if (to.base == .local) to = if (callee == null and (ty == .S or ty == .T)) try g.pointed(&.{ty}) else (try g.place(ty, .write, 1)).?;
        if (callee) |f| {
            const value = try g.make(ty, .{ .call = try g.call(f, false, 1) });
            return out.append(g.arena, .{ .assign = .{ .to = to, .op = null, .value = value } });
        }
        const c = try g.expr(.bool, 1);
        if (c.op == .lit) return;
        g.label += 1;
        const label = g.label;
        const early = try g.expr(ty, 0);
        const last = if ((ty == .S or ty == .T) and g.locals.items.len < 40 and g.chance(75)) last: {
            // A struct whose fields a pass may hold apart.
            const parts = try g.arena.alloc(*Expr, partCount(ty));
            for (parts, 0..) |*part, k| part.* = try g.expr(partType(ty, k), 0);
            const first = try g.make(ty, .{ .init = parts });
            const l = try g.local(.{ .ty = ty, .kind = .value, .fixed = false, .known = known(g, first) });
            g.seen.set(l);
            try out.append(g.arena, .{ .let = .{ .local = l, .value = first } });
            break :last try g.make(ty, .{ .read = g.whole(l) });
        } else try g.expr(ty, 0);
        const value = try g.make(ty, .{ .block = .{ .label = label, .stmts = &.{}, .c = c, .early = early, .last = last } });
        try out.append(g.arena, .{ .assign = .{ .to = to, .op = null, .value = value } });
        const p = try g.within(to);
        try g.note(out, try g.make(p.ty, .{ .read = p }));
    }

    /// A local whose address a call takes.
    fn lend(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        if (g.locals.items.len >= 40) return;
        const callee = g.calleeOf(null) orelse return;
        const func = &g.funcs[callee];
        const ty = for (func.locals[0..func.n_params]) |p| {
            if (p.kind == .ptr) break p.ty;
        } else return;
        const value = try g.expr(ty, 1);
        const l = try g.local(.{ .ty = ty, .kind = .value, .fixed = false, .known = known(g, value) });
        try out.append(g.arena, .{ .let = .{ .local = l, .value = value } });
        g.target = g.whole(l);
        try out.append(g.arena, .{ .call = .{ .ty = func.ret, .call = try g.call(callee, true, 1) } });
        try g.observe(out, l);
        try g.observe(out, l);
    }

    /// A value nothing reads, of memory that is read after.
    fn unused(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        const p = try g.within((try g.place(g.any(Ty, &.{ .S, .N, .u32 }), .read, 0)).?);
        g.label += 1;
        const e = try g.make(.bool, .{ .cmp = .{ .tag = g.r.enumValue(Cmp), .l = try g.make(p.ty, .{ .read = p }), .r = try g.expr(p.ty, 0) } });
        const label = g.label;
        try out.append(g.arena, .{ .discard = try g.make(.bool, .{ .block = .{ .label = label, .stmts = &.{}, .c = if (g.chance(70)) try g.lit(.bool, 0) else try g.compare(0), .early = try g.compare(0), .last = e } }) });
        try g.note(out, try g.make(p.ty, .{ .read = p }));
    }

    /// A value computed before a call and used after it.
    fn held(g: *Generator, ty: Ty, d: u8) Error!*Expr {
        const value = try g.expr(ty, d);
        const l = try g.local(.{ .ty = ty, .kind = .value, .fixed = true, .known = known(g, value) });
        g.seen.set(l);
        g.label += 1;
        const label = g.label;
        const body = try g.arena.dupe(Stmt, &.{ .{ .let = .{ .local = l, .value = value } }, .{ .note = try g.lit(.u8, 4) } });
        return g.make(ty, .{ .block = .{ .label = label, .stmts = body, .c = try g.lit(.bool, 0), .early = try g.lit(ty, 0), .last = try g.make(ty, .{ .read = g.whole(l) }) } });
    }

    fn scope(g: *Generator, n: i32) Error![]Stmt {
        const outer = g.visible.items.len;
        defer g.visible.shrinkRetainingCapacity(outer);
        return g.stmts(n);
    }

    /// What a function does before it panics: it reads values after calls
    /// that no path which continues makes.
    fn dying(g: *Generator) Error![]Stmt {
        const outer = g.visible.items.len;
        defer g.visible.shrinkRetainingCapacity(outer);
        var list: std.ArrayList(Stmt) = .empty;
        if (g.chance(30)) try list.appendSlice(g.arena, try g.stmts(1));
        for (0..g.r.intRangeAtMost(u8, 1, 3)) |_| {
            const ty = g.any(Ty, &numbers);
            try g.note(&list, try g.read(ty, 0) orelse try g.expr(ty, 1));
        }
        return list.items;
    }

    fn local(g: *Generator, l: Local) Error!u16 {
        const n: u16 = @intCast(g.locals.items.len);
        try g.locals.append(g.arena, l);
        try g.visible.append(g.arena, n);
        return n;
    }

    fn stmt(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        const full = g.locals.items.len >= 40;
        const s: Stmt = switch (g.r.uintLessThan(u8, 36)) {
            0...8 => s: {
                if (full) return;
                const ty = if (g.chance(40)) g.any(Ty, &numbers) else g.any(Ty, &aggregates);
                // A copy of memory, often.
                const value = if (!isScalar(ty) and g.chance(40)) try g.read(ty, 1) orelse try g.expr(ty, 2) else try g.expr(ty, 2);
                const fixed = g.chance(50);
                break :s .{ .let = .{ .value = value, .local = try g.local(.{ .ty = ty, .kind = .value, .fixed = fixed, .known = known(g, value) }) } };
            },
            9, 10 => s: {
                if (full) return;
                const ty = g.any(Ty, &.{ .S, .N, .T, .W, .A, .u32, .u8 });
                const writes = g.chance(70);
                const of = try g.place(ty, if (writes) .pointer else .const_pointer, 1);
                break :s .{ .let_ptr = .{ .of = of.?, .local = try g.local(.{ .ty = ty, .kind = if (writes) .ptr else .const_ptr, .fixed = true, .known = false }) } };
            },
            11...16 => s: {
                const ty = if (g.chance(65)) g.any(Ty, &numbers) else g.any(Ty, &aggregates);
                const to = try g.place(ty, .write, 1) orelse return;
                // Its two halves, exchanged.
                if (ty == .M and g.chance(60)) {
                    const parts = try g.arena.alloc(*Expr, 2);
                    const from = g.alias(to);
                    for (parts, 0..) |*part, k| {
                        const step: [1]Place.Step = .{.{ .field = @intCast(1 - k) }};
                        var half = from;
                        half.ty = .W;
                        half.steps = try std.mem.concat(g.arena, Place.Step, &.{ from.steps, &step });
                        part.* = try g.make(.W, .{ .read = half });
                    }
                    break :s .{ .assign = .{ .to = to, .op = null, .value = try g.make(.M, .{ .init = parts }) } };
                }
                // From a call that may read it.
                if (!isScalar(ty) and g.chance(30)) if (g.calleeOf(ty)) |f| {
                    if (!packedPart(to, .pointer)) g.target = to;
                    defer g.target = null;
                    break :s .{ .assign = .{ .to = to, .op = null, .value = try g.make(ty, .{ .call = try g.call(f, false, 1) }) } };
                };
                const op: ?Bin = if (isScalar(ty) and g.chance(40)) (if (isFloat(ty)) g.any(Bin, &.{ .add, .sub, .mul }) else g.any(Bin, &.{ .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor })) else null;
                const atomic_ = op == null and isAtomic(ty) and !packedPart(to, .pointer) and g.chance(15);
                break :s .{ .assign = .{ .to = to, .op = op, .atomic = atomic_, .value = try g.expr(ty, 2) } };
            },
            17 => .{ .when = .{ .c = try g.expr(.bool, 1), .then = try g.scope(3), .other = if (g.chance(50)) try g.scope(3) else &.{} } },
            18 => .{ .when = .{ .c = try g.expr(.bool, 1), .dies = true, .then = try g.dying(), .other = &.{} } },
            19, 34, 35 => .{ .pick = .{ .on = try g.expr(.u8, 1), .bodies = .{ try g.scope(2), try g.scope(2), try g.scope(2) } } },
            20, 21, 22 => s: {
                if (full or g.loops == 2) return;
                const outer = g.visible.items.len;
                defer g.visible.shrinkRetainingCapacity(outer);
                const limit: ?*Expr = if (g.chance(50)) try g.few() else null;
                const counter = try g.local(.{ .ty = .usize, .kind = .value, .fixed = true, .known = false });
                g.loops += 1;
                defer g.loops -= 1;
                break :s .{ .loop = .{ .local = counter, .start = if (g.chance(30)) 1 else 0, .trips = g.r.intRangeAtMost(u8, 1, 9), .limit = limit, .body = try g.stmts(4) } };
            },
            23, 24 => s: {
                const f = &g.funcs[g.f];
                const c = try g.expr(.bool, 1);
                const how = g.r.uintLessThan(u8, 3);
                if (g.loops != 0 and how != 0) break :s .{ .leave = .{ .c = c, .how = if (how == 1) .@"break" else .@"continue", .value = null } };
                if (f.fails and g.chance(50)) break :s .{ .leave = .{ .c = c, .how = .fail, .value = null } };
                if (f.ret != .void and !isMaker(f) and g.chance(40)) if (g.calleeOf(f.ret)) |callee|
                    break :s .{ .leave = .{ .c = c, .how = .@"return", .value = try g.make(f.ret, .{ .call = try g.call(callee, false, 1) }) } };
                break :s .{ .leave = .{ .c = c, .how = .@"return", .value = if (f.ret == .void) null else if (isMaker(f)) try g.made() else try g.expr(f.ret, 1) } };
            },
            25, 26 => return g.note(out, try g.expr(g.any(Ty, &numbers), 2)),
            27, 28 => s: {
                const callee = g.calleeOf(null) orelse return;
                const ty = g.funcs[callee].ret;
                break :s .{ .call = .{ .ty = ty, .call = try g.call(callee, true, 2) } };
            },
            29, 30 => s: {
                const ty = g.any(Ty, &.{ .S, .S, .T, .u32, .u64, .N, .W, .P, .u8 });
                // Two that overlap in part, sometimes.
                if (ty == .P) {
                    var ends: [2]Place = undefined;
                    for (&ends) |*e| e.* = try g.partOf(.P);
                    break :s .{ .swap = .{ .a = ends[0], .b = ends[1] } };
                }
                break :s .{ .swap = .{ .a = (try g.place(ty, .pointer, 1)).?, .b = (try g.place(ty, .pointer, 1)).? } };
            },
            31, 32 => .{ .assert = if (g.chance(60)) try g.fact() else try g.expr(.bool, 2) },
            else => s: {
                // A result or error in memory straight from a call.
                if (full) return;
                const callee = g.calleeOf(null) orelse return;
                const ty = g.funcs[callee].ret;
                if (ty == .void) return;
                const value = try g.make(ty, .{ .call = try g.call(callee, g.loops == 0 or g.chance(50), 2) });
                break :s .{ .let = .{ .value = value, .local = try g.local(.{ .ty = ty, .kind = .value, .fixed = g.chance(70), .known = known(g, value) }) } };
            },
        };
        try out.append(g.arena, s);
    }

    /// A condition that always holds: `!(a < b and a > b)`.
    fn fact(g: *Generator) Error!*Expr {
        const ty = g.any(Ty, &.{ .u8, .u32, .i8, .u16, .f64 });
        const a = try g.read(ty, 0) orelse return g.lit(.bool, 1);
        const b = try g.read(ty, 0) orelse return g.lit(.bool, 1);
        const lt = try g.make(.bool, .{ .cmp = .{ .tag = .lt, .l = a, .r = b } });
        const gt = try g.make(.bool, .{ .cmp = .{ .tag = .gt, .l = try g.make(ty, a.op), .r = try g.make(ty, b.op) } });
        return g.make(.bool, .{ .not = try g.make(.bool, .{ .logic = .{ .either = false, .l = lt, .r = gt } }) });
    }

    fn make(g: *Generator, ty: Ty, op: @FieldType(Expr, "op")) Error!*Expr {
        const e = try g.arena.create(Expr);
        e.* = .{ .ty = ty, .op = op, .bare = (op == .init or op == .wrap) and g.r.boolean() };
        return e;
    }

    fn lit(g: *Generator, ty: Ty, v: i128) Error!*Expr {
        return g.make(ty, .{ .lit = v });
    }

    fn literal(g: *Generator, ty: Ty) Error!*Expr {
        if (isFloat(ty)) {
            const v = g.any(f64, &.{ 0, 0, 1, 1, 0.5, -1.5, 2, 3, 1e10, 0.1, 16_777_217, -2.5, 300, std.math.inf(f64), std.math.nan(f64) });
            return g.lit(ty, rounded(ty, v));
        }
        const int = infoOf(ty).int;
        const max = (@as(i128, 1) << @intCast(int.bits - @intFromBool(int.signed))) - 1;
        return g.lit(ty, switch (g.r.uintLessThan(u8, 10)) {
            0, 1, 2 => 0,
            3, 4 => 1,
            5 => max,
            6 => if (int.signed) -1 else max,
            7 => if (int.signed) -max - 1 else @min(2, max),
            else => wrap(ty, g.r.int(u16)),
        });
    }

    fn read(g: *Generator, ty: Ty, depth: u8) Error!?*Expr {
        const p = try g.place(ty, .read, depth) orelse return null;
        const e = try g.make(ty, .{ .read = p });
        return e;
    }

    const Use = enum { read, write, pointer, const_pointer };

    /// Whether a place in a `t` can be a `ty`.
    fn contains(g: *const Generator, t: Ty, ty: Ty, use: Use) bool {
        if (t == ty) return true;
        if (hasTag(t) and !g.risky) return false;
        if (isSlice(t) and !g.deep) return false;
        // A packed field has no ordinary address.
        if ((t == .B or isVector(t)) and (use == .pointer or use == .const_pointer)) return false;
        if (slices(t, ty)) return true;
        for (0..switch (infoOf(t)) {
            .int, .float => 0,
            .fields, .optional, .@"union" => |f| f.len,
            .array, .vector, .slice => 1,
        }) |k| if (g.contains(partType(t, k), ty, use)) return true;
        return false;
    }

    fn place(g: *Generator, ty: Ty, use: Use, depth: u8) Error!?Place {
        var p: Place = .{ .ty = ty, .base = .global, .base_ty = .G, .steps = &.{} };
        var found = false;
        g.risky = g.chance(5);
        defer g.risky = false;
        g.deep = g.chance(25);
        defer g.deep = false;
        if (g.chance(40)) for (0..4) |_| {
            const old = g.any(?Place, &g.recent) orelse continue;
            if (old.ty != ty or !g.usable(old, use)) continue;
            if (old.base == .local) g.seen.set(old.base.local);
            return old;
        };
        if (g.visible.items.len != 0 and g.chance(85)) for (0..16) |round| {
            // The later ones more often.
            const a = g.r.uintLessThan(usize, g.visible.items.len);
            const l = g.visible.items[@max(a, g.r.uintLessThan(usize, g.visible.items.len))];
            const of = g.locals.items[l];
            if (!g.contains(of.ty, ty, use) or !g.writable(l, use) and !(isSlice(of.ty) and of.ty != ty)) continue;
            if ((g.risky or g.deep) and of.known and of.ty != ty) continue;
            // A whole local's address, rather than a part's.
            if (use == .pointer and round < 8 and (of.kind != .value or of.ty != ty)) continue;
            g.seen.set(l);
            p.base = if (of.kind == .value) .{ .local = l } else .{ .deref = l };
            p.base_ty = of.ty;
            found = true;
            break;
        };
        if (!found and !g.contains(.G, ty, use)) return null;
        var steps: std.ArrayList(Place.Step) = .empty;
        var t = p.base_ty;
        while (t != ty) switch (infoOf(t)) {
            .int, .float => unreachable,
            // Which one has to be known.
            .vector => |a| {
                try steps.append(g.arena, .{ .index = try g.lit(.usize, g.r.uintLessThan(u8, a.len)) });
                t = a.child;
            },
            .fields, .optional, .@"union" => |fields| {
                const k = g.r.uintLessThan(u8, @intCast(fields.len));
                if (!g.contains(fields[k], ty, use)) continue;
                try steps.append(g.arena, .{ .field = k });
                t = fields[k];
            },
            .slice => |child| {
                const constant = try g.lit(.usize, @min(g.r.uintLessThan(u8, 4), g.r.uintLessThan(u8, 4)) / 2);
                if (slices(t, ty)) {
                    try steps.append(g.arena, .{ .slice = .{ .from = constant, .ty = ty } });
                    t = ty;
                    continue;
                }
                const i = if (depth == 0 or g.r.boolean()) constant else try g.expr(.usize, depth - 1);
                try steps.append(g.arena, .{ .index = if (known(g, i)) constant else try g.make(.usize, .{ .bin = .{ .tag = .bit_and, .l = i, .r = try g.lit(.usize, 1) } }) });
                t = child;
            },
            .array => |a| if (slices(t, ty)) {
                const n: u8 = @intCast(a.len - partCount(ty) + 1);
                const constant = try g.lit(.usize, g.r.uintLessThan(u8, n));
                const i = if (depth == 0) constant else try g.expr(.usize, depth - 1);
                try steps.append(g.arena, .{ .slice = .{ .from = if (known(g, i)) constant else try g.make(.usize, .{ .bin = .{ .tag = .rem, .l = i, .r = try g.lit(.usize, n) } }), .ty = ty } });
                t = ty;
            } else {
                try steps.append(g.arena, .{ .index = try g.index(a.len, depth) });
                t = a.child;
            },
        };
        p.steps = steps.items;
        const plain = for (p.steps) |x| {
            if (x == .index and x.index.op != .lit or x == .slice and x.slice.from.op != .lit) break false;
        } else true;
        if (plain) {
            g.recent[g.n_recent % g.recent.len] = p;
            g.n_recent += 1;
        }
        return p;
    }

    fn writable(g: *const Generator, l: u16, use: Use) bool {
        if (use == .read or use == .const_pointer) return true;
        const of = g.locals.items[l];
        return if (of.kind == .value) !of.fixed else of.kind == .ptr;
    }

    /// Whether `p`, used before, can be used so here.
    fn usable(g: *const Generator, p: Place, use: Use) bool {
        const l = switch (p.base) {
            .global => return !packedPart(p, use),
            .local, .deref => |l| l,
        };
        return std.mem.findScalar(u16, g.visible.items, l) != null and (g.writable(l, use) or isSlice(p.base_ty) and p.steps.len != 0) and !packedPart(p, use);
    }

    fn packedPart(p: Place, use: Use) bool {
        if (use == .read or use == .write) return false;
        var t = p.base_ty;
        for (p.steps) |x| {
            if (t == .B or isVector(t)) return true;
            t = if (x == .slice) x.slice.ty else partType(t, if (x == .field) x.field else 0);
        }
        return false;
    }

    fn index(g: *Generator, len: u8, depth: u8) Error!*Expr {
        const constant = try g.lit(.usize, g.r.uintLessThan(u8, len));
        if (depth == 0 or g.chance(35)) return constant;
        const i = try g.expr(.usize, depth - 1);
        if (known(g, i)) return constant;
        // Sometimes out of bounds.
        const mask = try g.make(.usize, .{ .bin = if (g.chance(75))
            .{ .tag = .rem, .l = i, .r = try g.lit(.usize, len) }
        else
            .{ .tag = .bit_and, .l = i, .r = try g.lit(.usize, 7) } });
        return if (known(g, mask)) constant else mask;
    }

    /// A function after this one, returning `ty` if set.
    fn calleeOf(g: *Generator, ty: ?Ty) ?u8 {
        const n = g.n_funcs - g.f - 1;
        if (n == 0 or g.leaf) return null;
        for (0..4) |_| {
            const f = g.f + 1 + g.r.uintLessThan(u8, n);
            if (ty == null or g.funcs[f].ret == ty.?) return f;
        }
        return null;
    }

    fn call(g: *Generator, f: u8, statement: bool, depth: u8) Error!Call {
        const func = &g.funcs[f];
        const args = try g.arena.alloc(Call.Arg, func.n_params);
        const target = g.target;
        g.target = null;
        for (args, func.locals[0..func.n_params], 0..) |*a, p, i| {
            if (p.kind != .value) {
                const use: Use = if (p.kind == .ptr) .pointer else .const_pointer;
                if (target) |t| if (t.ty == p.ty and g.usable(t, use) and g.chance(80)) {
                    a.* = .{ .ptr = t };
                    continue;
                };
                a.* = .{ .ptr = (try g.place(p.ty, use, depth -| 1)).? };
                continue;
            }
            if (!isScalar(p.ty) and (g.eager or g.chance(50))) if (try g.place(p.ty, .write, 0)) |from| {
                a.* = .{ .value = try g.make(p.ty, .{ .read = from }) };
                continue;
            };
            // Perhaps one that writes what one before copied.
            const copied: ?Place = for (args[0..i]) |x| {
                if (x == .value and x.value.op == .read and !isScalar(x.value.ty)) break x.value.op.read;
            } else null;
            if (isScalar(p.ty) and copied != null and (g.eager or g.chance(40))) if (try g.clobber(p.ty, copied.?)) |e| {
                a.* = .{ .value = e };
                continue;
            };
            if (i < 2 and isMaker(func)) {
                const n = try g.expr(.usize, 0);
                a.* = .{ .value = if (known(g, n)) try g.lit(.usize, g.r.uintLessThan(u8, 5)) else try g.make(.usize, .{ .bin = .{ .tag = .bit_and, .l = n, .r = try g.lit(.usize, 3) } }) };
                continue;
            }
            a.* = .{ .value = if (isScalar(p.ty) and g.chance(35)) try g.literal(p.ty) else try g.expr(p.ty, depth -| 1) };
        }
        const tries = func.fails and statement and g.funcs[g.f].fails and g.chance(60);
        return .{
            .f = f,
            .args = args,
            .handler = if (!func.fails) .none else if (tries) .@"try" else .@"catch",
            .other = if (func.fails and !tries and func.ret != .void) try g.expr(func.ret, depth -| 1) else null,
        };
    }

    fn expr(g: *Generator, ty: Ty, depth: u8) Error!*Expr {
        if (depth == 0) {
            if (g.chance(88)) if (try g.read(ty, 0)) |e| return e;
            if (ty == .bool) return g.compare(0);
            if (isScalar(ty)) return g.literal(ty);
        }
        const d = depth -| 1;
        switch (g.r.uintLessThan(u8, 12)) {
            0, 1, 2, 3 => if (try g.read(ty, depth)) |e| return e,
            4 => if (g.calleeOf(ty)) |f| return g.make(ty, .{ .call = try g.call(f, false, depth) }),
            5 => if (depth != 0) return g.make(ty, .{ .cond = .{ .c = try g.expr(.bool, d), .t = try g.expr(ty, d), .e = try g.expr(ty, d) } }),
            6 => if (depth != 0 and g.left > 0) {
                const outer = g.visible.items.len;
                defer g.visible.shrinkRetainingCapacity(outer);
                g.label += 1;
                const label = g.label;
                // Nothing in it may leave it but its own `break`s.
                const loops = g.loops;
                g.loops = 2;
                defer g.loops = loops;
                var body: std.ArrayList(Stmt) = .empty;
                g.left -= 1;
                try g.stmt(&body);
                for (body.items) |s| if (mayLeave(s)) {
                    body.clearRetainingCapacity();
                    g.visible.shrinkRetainingCapacity(outer);
                };
                return g.make(ty, .{ .block = .{ .label = label, .stmts = body.items, .c = try g.expr(.bool, d), .early = try g.expr(ty, d), .last = if (isScalar(ty) and !g.leaf and g.chance(40)) try g.held(ty, d) else try g.expr(ty, d) } });
            },
            else => {},
        }
        if (depth != 0 and !hasTag(ty) and g.chance(15)) if (try g.unwrap(ty, d)) |e| return e;
        if (isSlice(ty)) return g.cut(ty, depth);
        if (isVector(ty)) if (try g.vector(ty, d)) |e| return e;
        if (hasTag(ty)) {
            if (infoOf(ty) == .optional and g.chance(30)) return g.make(ty, .null);
            const k = g.r.uintLessThan(u8, @intCast(partCount(ty)));
            return g.make(ty, .{ .wrap = .{ .k = k, .of = try g.expr(partType(ty, k), d) } });
        }
        if (!isScalar(ty)) {
            const parts = try g.arena.alloc(*Expr, partCount(ty));
            for (parts, 0..) |*part, k| {
                const of = partType(ty, k);
                if (k != 0 and isScalar(of) and parts[k - 1].op == .read and g.chance(20)) if (try g.clobber(of, parts[k - 1].op.read)) |e| {
                    part.* = e;
                    continue;
                };
                part.* = try g.expr(of, d);
            }
            return g.make(ty, .{ .init = parts });
        }
        if (ty == .bool) return switch (g.r.uintLessThan(u8, 10)) {
            8, 9 => {
                const of = g.any(Ty, &tagged);
                return g.make(ty, .{ .is = .{ .k = g.r.uintLessThan(u8, if (infoOf(of) == .optional) 2 else @intCast(partCount(of))), .of = try g.expr(of, d) } });
            },
            0 => g.make(ty, .{ .not = try g.expr(ty, d) }),
            1, 2 => g.make(ty, .{ .logic = .{ .either = g.r.boolean(), .l = try g.expr(ty, d), .r = try g.expr(ty, d) } }),
            else => g.compare(d),
        };
        if (g.chance(5)) for (0..4) |_| {
            const of = g.any(Ty, &vectors);
            if (partType(of, 0) != ty) continue;
            const e = try g.expr(of, d);
            return g.make(ty, .{ .reduce = .{ .tag = if (isFloat(ty)) (if (g.r.boolean()) .Add else .Mul) else g.r.enumValue(@FieldType(@FieldType(@FieldType(Expr, "op"), "reduce"), "tag")), .of = e } });
        };
        if (isFloat(ty)) return g.float(ty, d);
        if (infoOf(ty).int.bits <= 64 and g.chance(5)) {
            const of = try g.expr(g.any(Ty, &.{ .f32, .f64 }), d);
            if (!known(g, of)) {
                const low = try g.make(of.ty, .{ .fun = .{ .tag = .max, .l = of, .r = try g.lit(of.ty, 0) } });
                const small = if (g.chance(20)) of else try g.make(of.ty, .{ .fun = .{ .tag = .min, .l = low, .r = try g.lit(of.ty, rounded(of.ty, 7)) } });
                return g.make(ty, .{ .cast = .{ .tag = .to_int, .of = small } });
            }
        }
        if (isAtomic(ty) and g.chance(5)) if (try g.atomic(ty, d)) |e| return e;
        if (ty == .u64 and g.chance(20)) return g.assembly(d);
        if (g.chance(5)) return g.make(ty, .{ .fun = .{ .tag = if (g.r.boolean()) .min else .max, .l = try g.expr(ty, d), .r = try g.expr(ty, d) } });
        if (g.chance(5)) return g.bits(ty, d);
        if ((ty == .u32 or ty == .u64) and g.chance(3)) return g.make(ty, .{ .cast = .{ .tag = .bit_cast, .of = try g.expr(if (ty == .u32) .f32 else .f64, d) } });
        const int = infoOf(ty).int;
        if (ty == .usize and g.chance(20)) return g.make(ty, .{ .len = try g.expr(if (g.chance(70)) .Qu else .Qs, d) });
        switch (g.r.uintLessThan(u8, 13)) {
            0 => return g.literal(ty),
            1 => return g.make(ty, .{ .not = try g.expr(ty, d) }),
            2, 3, 4 => {
                const from = g.any(Ty, &.{ .bool, .u8, .i8, .u16, .i32, .u32, .u64, .i64, .usize, .u3, .i5, .u100, .i100 });
                const has = infoOf(from).int;
                const of = try g.expr(from, d);
                if (from == .bool) return g.make(ty, .{ .cast = .{ .tag = .from_bool, .of = of } });
                const wider = if (has.signed) int.signed and int.bits >= has.bits else int.bits >= has.bits + @intFromBool(int.signed);
                if (wider) return g.make(ty, .{ .cast = .{ .tag = .as, .of = of } });
                if (int.bits == has.bits) return g.make(ty, .{ .cast = .{ .tag = .bit_cast, .of = of } });
                if (int.signed == has.signed and int.bits < has.bits and g.chance(85)) return g.make(ty, .{ .cast = .{ .tag = .truncate, .of = of } });
                if (known(g, of)) return g.literal(ty);
                // One that fits more often than not.
                const small = if (has.signed) of else try g.make(from, .{ .bin = .{ .tag = .bit_and, .l = of, .r = try g.lit(from, wrap(from, 7)) } });
                return if (known(g, small)) g.literal(ty) else g.make(ty, .{ .cast = .{ .tag = .int_cast, .of = small } });
            },
            5 => {
                const of = try g.expr(ty, d);
                const by = if (std.math.isPowerOfTwo(int.bits) and g.chance(40)) try g.expr(g.any(Ty, &.{ .u8, .u32, .usize }), d) else try g.lit(.u8, g.r.uintLessThan(u8, int.bits));
                return g.make(ty, .{ .bin = .{ .tag = if (g.r.boolean()) .shl else .shr, .l = of, .r = by } });
            },
            6 => {
                const l = try g.expr(ty, d);
                // The tests' std has none of 100 bits.
                if (int.bits > 64) return l;
                if (int.signed and g.chance(30)) {
                    const r = try g.expr(ty, d);
                    if (known(g, l) or known(g, r)) return l;
                    return g.make(ty, .{ .bin = .{ .tag = if (g.r.boolean()) .div_trunc else .div_floor, .l = l, .r = r } });
                }
                if (int.signed) return g.make(ty, .{ .bin = .{ .tag = g.any(Bin, &.{ .div_trunc, .div_floor, .mod }), .l = l, .r = try g.lit(ty, g.any(u8, &.{ 1, 2, 3, 7 })) } });
                const r = if (g.chance(60)) try g.lit(ty, g.any(u8, &.{ 1, 2, 3, 7 })) else try g.expr(ty, d);
                if (r.op != .lit and known(g, r)) return l;
                if (r.op == .lit and r.op.lit == 0) return l;
                return g.make(ty, .{ .bin = .{ .tag = if (g.r.boolean()) .div else .rem, .l = l, .r = r } });
            },
            7 => {
                const l = try g.expr(ty, d);
                return g.make(ty, .{ .overflow = .{ .tag = g.any(Bin, &.{ .add, .sub, .mul }), .bit = false, .l = l, .r = if (g.chance(40)) try g.literal(ty) else try g.expr(ty, d) } });
            },
            else => |n| {
                const l = if (g.chance(15)) try g.literal(ty) else try g.expr(ty, d);
                const r = if (l.op != .lit and g.chance(30)) try g.literal(ty) else if (l.op == .read and g.chance(15)) try g.make(ty, l.op) else try g.expr(ty, d);
                const checked = n == 8 and !(known(g, l) or known(g, r));
                return g.make(ty, .{ .bin = .{ .tag = if (checked) g.any(Bin, &.{ .add, .sub, .mul }) else g.any(Bin, &.{ .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor, .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor, .add_sat, .sub_sat, .mul_sat }), .l = l, .r = r } });
            },
        }
    }

    /// Of a scalar in memory, null if there is none.
    fn atomic(g: *Generator, ty: Ty, d: u8) Error!?*Expr {
        const of = try g.place(ty, .pointer, d) orelse return null;
        const tag = g.r.enumValue(Atomic);
        return switch (tag) {
            .load => try g.make(ty, .{ .atomic = .{ .tag = tag, .of = of, .by = null } }),
            .cas => cas: {
                // Sometimes what it is.
                const by = if (g.chance(60)) try g.make(ty, .{ .read = of }) else try g.expr(ty, d);
                break :cas try g.make(ty, .{ .atomic = .{ .tag = tag, .of = of, .by = by, .new = try g.expr(ty, d), .other = try g.expr(ty, d) } });
            },
            else => try g.make(ty, .{ .atomic = .{ .tag = tag, .of = of, .by = try g.expr(ty, d) } }),
        };
    }

    fn assembly(g: *Generator, d: u8) Error!*Expr {
        const trash = g.r.int(u4);
        if (g.chance(40)) if (try g.place(.u64, .pointer, d)) |of|
            return g.make(.u64, .{ .assembly = .{ .tag = .swapped, .trash = trash, .of = of, .l = try g.expr(.u64, d) } });
        return g.make(.u64, .{ .assembly = .{ .tag = if (g.r.boolean()) .minus else .twice, .trash = trash, .l = try g.expr(.u64, d), .r = try g.expr(.u64, d) } });
    }

    /// Of an integer's bits, or a vector's of them.
    fn bits(g: *Generator, ty: Ty, d: u8) Error!*Expr {
        const signed: ?Ty = switch (ty) {
            .u8 => .i8,
            .u32 => .i32,
            .u64 => .i64,
            .u100 => .i100,
            .Z => .C,
            .X => .F,
            else => null,
        };
        if (signed) |from| if (g.chance(30)) return g.make(ty, .{ .cast = .{ .tag = .abs, .of = try g.expr(from, d) } });
        const n = infoOf(if (isVector(ty)) partType(ty, 0) else ty).int.bits;
        if (n % 16 == 0 and g.chance(30)) return g.make(ty, .{ .cast = .{ .tag = .byte_swap, .of = try g.expr(ty, d) } });
        if (n < 8 or g.chance(20)) return g.make(ty, .{ .cast = .{ .tag = .bit_reverse, .of = try g.expr(ty, d) } });
        const from = if (isVector(ty)) ty else g.any(Ty, &scalars);
        return g.make(ty, .{ .cast = .{ .tag = g.any(@FieldType(@FieldType(@FieldType(Expr, "op"), "cast"), "tag"), &.{ .clz, .ctz, .popcount }), .of = try g.expr(from, d) } });
    }

    fn float(g: *Generator, ty: Ty, d: u8) Error!*Expr {
        switch (g.r.uintLessThan(u8, 14)) {
            0 => return g.literal(ty),
            1, 2, 3 => {
                const of = try g.expr(g.any(Ty, &.{ .u8, .u16, .i32, .u32, .u64, .i64, .usize, .i5, .i8 }), d);
                return g.make(ty, .{ .cast = .{ .tag = .from_int, .of = of } });
            },
            4, 5 => {
                const from = g.any(Ty, &.{ .f32, .f64 });
                const of = try g.expr(from, d);
                return g.make(ty, .{ .cast = .{ .tag = if (infoOf(ty).float < infoOf(from).float) .float_cast else .as, .of = of } });
            },
            6, 7, 8 => return g.applied(ty, d),
            else => {
                const l = try g.expr(ty, d);
                const r = if (g.chance(30)) try g.literal(ty) else if (l.op == .read and g.chance(15)) try g.make(ty, l.op) else try g.expr(ty, d);
                // Sema may know that it divides by zero.
                const tag = g.any(Bin, if (known(g, r)) &.{ .add, .sub, .mul } else &.{ .add, .sub, .mul, .div });
                return g.make(ty, .{ .bin = .{ .tag = tag, .l = l, .r = r } });
            },
        }
    }

    fn applied(g: *Generator, ty: Ty, d: u8) Error!*Expr {
        const tag = g.r.enumValue(Fun);
        const l = try g.expr(ty, d);
        return g.make(ty, .{ .fun = .{ .tag = tag, .l = l, .r = if (tag == .min or tag == .max) try g.expr(ty, d) else null } });
    }

    /// Null for its elements.
    fn vector(g: *Generator, ty: Ty, d: u8) Error!?*Expr {
        const child = partType(ty, 0);
        switch (g.r.uintLessThan(u8, 16)) {
            0, 1, 2 => return g.make(ty, .{ .splat = try g.expr(child, d) }),
            3, 4 => {
                const of = if (g.r.boolean()) ty else g.likeWide(ty);
                return g.make(ty, .{ .select = .{ .tag = g.r.enumValue(Cmp), .l = try g.expr(of, d), .r = try g.expr(of, d), .t = try g.expr(ty, d), .e = try g.expr(ty, d) } });
            },
            5, 6 => {
                const mask = try g.arena.alloc(i8, partCount(ty));
                for (mask) |*i| {
                    i.* = g.r.uintLessThan(u7, @intCast(mask.len));
                    if (g.chance(40)) i.* = ~i.*;
                }
                return g.make(ty, .{ .shuffle = .{ .a = try g.expr(ty, d), .b = try g.expr(ty, d), .mask = mask } });
            },
            7 => {
                const from = g.likeWide(ty);
                if (from == ty) return null;
                const has = infoOf(partType(from, 0));
                const of = try g.expr(from, d);
                if (isFloat(child) and has == .int and g.chance(70)) return g.make(ty, .{ .cast = .{ .tag = .from_int, .of = of } });
                if (ty == .E) return g.make(ty, .{ .cast = .{ .tag = if (g.chance(85) or known(g, of)) .truncate else .int_cast, .of = of } });
                return g.make(ty, .{ .cast = .{ .tag = if (ty == .Q) .as else .bit_cast, .of = of } });
            },
            8, 9 => if (isFloat(child)) return g.applied(ty, d) else switch (g.r.uintLessThan(u8, 3)) {
                0 => return g.make(ty, .{ .not = try g.expr(ty, d) }),
                1 => return g.bits(ty, d),
                else => {
                    const counts: Ty = if (ty == .C) .Z else if (ty == .F) .X else ty;
                    const by = if (g.r.boolean()) try g.make(counts, .{ .splat = try g.lit(partType(counts, 0), g.r.uintLessThan(u8, infoOf(child).int.bits)) }) else try g.expr(counts, d);
                    return g.make(ty, .{ .bin = .{ .tag = if (g.r.boolean()) .shl else .shr, .l = try g.expr(ty, d), .r = by } });
                },
            },
            10, 11, 12, 13 => {
                const l = try g.expr(ty, d);
                const r = try g.expr(ty, d);
                const both = known(g, l) or known(g, r);
                const ops: []const Bin = if (isFloat(child)) (if (both) &.{ .add, .sub, .mul } else &.{ .add, .sub, .mul, .div }) else if (!both and g.chance(15)) &.{ .add, .sub, .mul } else &.{ .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor, .add_sat, .sub_sat, .mul_sat };
                return g.make(ty, .{ .bin = .{ .tag = g.any(Bin, ops), .l = l, .r = r } });
            },
            14 => return g.make(ty, .{ .fun = .{ .tag = if (g.r.boolean()) .min else .max, .l = try g.expr(ty, d), .r = try g.expr(ty, d) } }),
            else => return null,
        }
    }

    /// A vector type of as many elements as `ty`, which may be `ty`.
    fn likeWide(g: *Generator, ty: Ty) Ty {
        while (true) {
            const of = g.any(Ty, &vectors);
            if (partCount(of) == partCount(ty)) return of;
        }
    }

    /// A `ty` out of a value that has one, if some do.
    fn unwrap(g: *Generator, ty: Ty, depth: u8) Error!?*Expr {
        const from = g.any(Ty, switch (ty) {
            .u32 => &.{ .Ou, .J, .S },
            .S => &.{ .Os, .U, .N },
            .N => &.{.On},
            .W => &.{ .U, .M },
            .f32 => &.{ .D, .Y },
            .f64 => &.{ .J, .D, .L },
            .T => &.{ .J, .N },
            .u8 => &.{ .U, .S, .T, .A },
            .i8 => &.{.S},
            .Qu => &.{ .Oq, .I },
            else => return null,
        });
        const k: u8 = for (0..partCount(from)) |k| {
            if (partType(from, k) == ty) break @intCast(k);
        } else unreachable;
        const of = try g.expr(from, depth);
        if (!hasTag(from) or !known(g, of) and g.chance(8)) return g.make(ty, .{ .part = .{ .k = k, .of = of } });
        if (infoOf(from) == .optional and g.r.boolean()) return g.make(ty, .{ .orelse_ = .{ .of = of, .other = try g.expr(ty, depth) } });
        if (g.locals.items.len >= 45) return null;
        const outer = g.visible.items.len;
        defer g.visible.shrinkRetainingCapacity(outer);
        const l = try g.local(.{ .ty = ty, .kind = .value, .fixed = true, .known = known(g, of) });
        const then = if (g.r.boolean()) try g.make(ty, .{ .read = g.whole(l) }) else try g.expr(ty, depth);
        g.visible.shrinkRetainingCapacity(outer);
        return g.make(ty, .{ .open = .{ .k = k, .of = of, .local = l, .then = then, .other = try g.expr(ty, depth) } });
    }

    fn compare(g: *Generator, depth: u8) Error!*Expr {
        const of = g.any(Ty, &numbers);
        if (g.chance(6)) {
            const v = g.any(Ty, &vectors);
            return g.make(.bool, .{ .some = .{ .tag = g.r.enumValue(Cmp), .every = g.r.boolean(), .l = try g.expr(v, depth), .r = try g.expr(v, depth) } });
        }
        const l = try g.expr(of, depth);
        if (!isFloat(of) and g.chance(12)) return g.make(.bool, .{ .overflow = .{ .tag = g.any(Bin, &.{ .add, .sub, .mul }), .bit = true, .l = l, .r = try g.expr(of, depth) } });
        // One that a pass can decide.
        if (l.op == .read and g.chance(8)) return g.make(.bool, .{ .cmp = .{ .tag = g.r.enumValue(Cmp), .l = l, .r = try g.make(of, l.op) } });
        return g.make(.bool, .{ .cmp = .{ .tag = g.r.enumValue(Cmp), .l = l, .r = if (g.chance(40) and l.op != .lit) try g.literal(of) else try g.expr(of, depth) } });
    }

    /// Whether `s` may leave the function or a loop around it.
    fn mayLeave(s: Stmt) bool {
        const list: []const []Stmt = switch (s) {
            .leave => return true,
            .call => |x| return callLeaves(x.call),
            .let => |x| return x.value.op == .call and callLeaves(x.value.op.call),
            .assign => |x| return x.value.op == .call and callLeaves(x.value.op.call),
            .when => |x| &.{ x.then, x.other },
            .pick => |x| &x.bodies,
            .open => |x| &x.bodies,
            .loop => |x| &.{x.body},
            .each => |x| &.{x.body},
            .@"defer" => |x| &.{x},
            else => return false,
        };
        for (list) |l| for (l) |x| if (mayLeave(x)) return true;
        return false;
    }

    fn callLeaves(c: Call) bool {
        return c.handler != .none and c.handler != .@"catch";
    }

    /// Whether Sema may know `e`: more often than it does.
    fn known(g: *const Generator, e: *const Expr) bool {
        return switch (e.op) {
            .lit => true,
            .read => |p| p.base == .local and g.locals.items[p.base.local].known,
            .bin => |b| switch (b.tag) {
                .mul_wrap, .mul, .bit_and, .rem, .mod, .div, .div_trunc, .div_floor => known(g, b.l) or b.r.op == .lit and b.r.op.lit <= 1 or b.r.op != .lit and known(g, b.r),
                .bit_or, .add_sat, .sub_sat, .mul_sat => known(g, b.l) or known(g, b.r),
                .shl, .shr => known(g, b.l),
                else => known(g, b.l) and known(g, b.r),
            },
            .not => |x| known(g, x),
            .fun => |x| known(g, x.l) or x.r != null and known(g, x.r.?),
            .atomic => |x| x.other != null and known(g, x.other.?),
            .assembly => false,
            .splat => |x| known(g, x),
            .select => |x| known(g, x.l) or known(g, x.r) or known(g, x.t) or known(g, x.e),
            .shuffle => |x| known(g, x.a) or known(g, x.b),
            .reduce => |x| known(g, x.of),
            .some => |x| known(g, x.l) or known(g, x.r),
            .cast => |c| known(g, c.of),
            .cmp => |c| known(g, c.l) or known(g, c.r),
            .logic => |x| known(g, x.l) or known(g, x.r),
            .overflow => |x| known(g, x.l) or known(g, x.r),
            .cond => |x| known(g, x.t) or known(g, x.e),
            .call => |c| g.funcs[c.f].mode == .@"inline",
            .init => |parts| for (parts) |part| {
                if (known(g, part)) break true;
            } else false,
            .null, .wrap => true,
            .slice => |x| known(g, x.from) and (x.to == null or known(g, x.to.?)) and (!isSlice(x.of.ty) or x.of.base == .local and g.locals.items[x.of.base.local].known),
            .len => |x| known(g, x),
            .is => |x| known(g, x.of),
            .orelse_ => |x| known(g, x.of) or known(g, x.other),
            .part => |x| known(g, x.of),
            .open => |x| known(g, x.of) or known(g, x.then) or known(g, x.other),
            .block => |b| known(g, b.early) or known(g, b.last),
        };
    }
};

/// A random case that ends, and for half of the inputs without a panic.
pub fn generate(arena: Allocator, seed: u64) Allocator.Error!Case {
    var rng: std.Random.DefaultPrng = .init(seed);
    while (true) {
        var g: Generator = .{ .r = rng.random(), .arena = arena, .n_funcs = undefined };
        var c = try g.case();
        if (evaluate(&c)) |panics| if (panics <= n_inputs / 2) return c;
    }
}

/// Sets what `c`'s runs observe, and returns how many panic, or null if it
/// is no program to test.
pub fn evaluate(c: *Case) ?u32 {
    var panics: u32 = 0;
    for (&c.want, 0..) |*want, i| want.* = Machine.run(c.funcs, i, &panics) catch return null;
    return panics;
}

/// Makes `c` smaller, a change at a time, while `context.fails(c)`.
pub fn reduce(arena: Allocator, c: *Case, context: anytype) !void {
    var changed = true;
    while (changed) {
        changed = false;
        var k: usize = 0;
        while (true) {
            var r: Reducer = .{ .arena = arena, .left = k };
            try r.case(c);
            const undo = r.undo orelse break;
            if (evaluate(c) != null and try context.fails(c)) {
                changed = true;
            } else {
                switch (undo) {
                    .expr => |u| u.at.* = u.old,
                    .list => |u| u.at.* = u.old,
                    .mode => |u| u.at.* = u.old,
                }
                k += 1;
            }
        }
    }
    _ = evaluate(c);
}

/// Makes the change that comes after `left` others in the walk.
const Reducer = struct {
    arena: Allocator,
    left: usize,
    undo: ?union(enum) {
        expr: struct { at: *Expr, old: Expr },
        list: struct { at: *[]Stmt, old: []Stmt },
        mode: struct { at: *@FieldType(Func, "mode"), old: @FieldType(Func, "mode") },
    } = null,

    const Error = Allocator.Error;

    fn now(r: *Reducer) bool {
        if (r.undo != null) return false;
        if (r.left == 0) return true;
        r.left -= 1;
        return false;
    }

    fn case(r: *Reducer, c: *Case) Error!void {
        for (c.funcs) |*f| {
            try r.stmts(&f.body);
            if (f.early) |e| {
                try r.expr(e.first);
                try r.expr(e.c);
            }
            if (f.result) |e| try r.expr(e);
            if (f.mode != .@"noinline" and r.now()) {
                r.undo = .{ .mode = .{ .at = &f.mode, .old = f.mode } };
                f.mode = .@"noinline";
            }
        }
    }

    /// Replaces statement `i` of `list` with `with`.
    fn splice(r: *Reducer, list: *[]Stmt, i: usize, with: []const Stmt) Error!void {
        const old = list.*;
        r.undo = .{ .list = .{ .at = list, .old = old } };
        list.* = try std.mem.concat(r.arena, Stmt, &.{ old[0..i], with, old[i + 1 ..] });
    }

    fn stmts(r: *Reducer, list: *[]Stmt) Error!void {
        // Big ones first, and from the end, where nothing depends on them.
        if (list.len > 3) {
            if (r.now()) {
                r.undo = .{ .list = .{ .at = list, .old = list.* } };
                list.* = list.*[0 .. list.len / 2];
                return;
            }
        }
        var i = list.len;
        while (i != 0) {
            i -= 1;
            if (r.now()) return r.splice(list, i, &.{});
            const s = &list.*[i];
            const inner: []const []Stmt = switch (s.*) {
                .when => |x| &.{ x.then, x.other },
                .pick => |x| &x.bodies,
                .open => |x| &x.bodies,
                .loop => |x| &.{x.body},
                .each => |x| &.{x.body},
                .@"defer" => |x| &.{x},
                else => &.{},
            };
            for (inner) |body| if (body.len != 0 and r.now()) return r.splice(list, i, body);
            switch (s.*) {
                .let => |x| try r.expr(x.value),
                .let_ptr => |x| try r.place(x.of),
                .undef => {},
                .assign => |x| {
                    try r.place(x.to);
                    try r.expr(x.value);
                },
                .when => |*x| {
                    try r.expr(x.c);
                    try r.stmts(&x.then);
                    try r.stmts(&x.other);
                },
                .pick => |*x| {
                    try r.expr(x.on);
                    for (&x.bodies) |*b| try r.stmts(b);
                },
                .open => |*x| {
                    if (!x.by_ptr) try r.expr(x.of);
                    for (&x.bodies) |*b| try r.stmts(b);
                },
                .each => |*x| {
                    try r.expr(x.of);
                    try r.stmts(&x.body);
                },
                .shorten => |x| {
                    try r.place(x.of);
                    try r.expr(x.by);
                },
                .fill => |x| {
                    try r.expr(x.to);
                    try r.expr(x.value);
                },
                .loop => |*x| {
                    if (x.limit) |l| try r.expr(l);
                    try r.stmts(&x.body);
                },
                .@"defer" => |*x| try r.stmts(x),
                .leave => |x| {
                    try r.expr(x.c);
                    if (x.value) |v| try r.expr(v);
                },
                .note, .assert, .discard => |e| try r.expr(e),
                .call => |x| try r.call(x.call),
                .swap => |x| {
                    try r.place(x.a);
                    try r.place(x.b);
                },
            }
        }
    }

    fn place(r: *Reducer, p: Place) Error!void {
        for (p.steps) |s| switch (s) {
            .field => {},
            .index => |e| try r.expr(e),
            .slice => |x| try r.expr(x.from),
        };
    }

    fn call(r: *Reducer, c: Call) Error!void {
        for (c.args) |a| switch (a) {
            .value => |e| try r.expr(e),
            .ptr => |p| try r.place(p),
        };
        if (c.other) |e| try r.expr(e);
    }

    fn become(r: *Reducer, e: *Expr, new: Expr) void {
        r.undo = .{ .expr = .{ .at = e, .old = e.* } };
        e.* = new;
    }

    fn expr(r: *Reducer, e: *Expr) Error!void {
        if (e.op == .lit or e.op == .null) return;
        if (infoOf(e.ty) == .optional and r.now()) return r.become(e, .{ .ty = e.ty, .op = .null });
        if (e.bare and r.now()) return r.become(e, .{ .ty = e.ty, .op = e.op });
        if (isFloat(e.ty) and r.now()) return r.become(e, .{ .ty = e.ty, .op = .{ .lit = rounded(e.ty, 1) } });
        if (infoOf(e.ty) == .int) for ([_]i128{ 0, 1 }) |v| if (r.now()) return r.become(e, .{ .ty = e.ty, .op = .{ .lit = v } });
        if (isFloat(e.ty) and e.op == .lit) return;
        var parts: [4]*Expr = undefined;
        const all: []const *Expr = switch (e.op) {
            .lit, .null => unreachable,
            .read => |p| return r.place(p),
            inline .wrap, .is, .part => |x| all: {
                parts[0] = x.of;
                break :all parts[0..1];
            },
            .slice => |x| {
                try r.place(x.of);
                try r.expr(x.from);
                if (x.to) |to| try r.expr(to);
                return;
            },
            .len => |x| all: {
                parts[0] = x;
                break :all parts[0..1];
            },
            .orelse_ => |x| all: {
                parts[0..2].* = .{ x.other, x.of };
                break :all parts[0..2];
            },
            .open => |x| all: {
                parts[0..3].* = .{ x.other, x.then, x.of };
                break :all parts[0..3];
            },
            .bin => |b| all: {
                parts[0..2].* = .{ b.l, b.r };
                // A shift's or a signed division's is a literal.
                break :all parts[0..if (b.r.op == .lit) 1 else 2];
            },
            .not => |x| all: {
                parts[0] = x;
                break :all parts[0..1];
            },
            .cast => |c| all: {
                parts[0] = c.of;
                break :all parts[0..1];
            },
            .splat, .fun, .reduce => all: {
                parts[0] = switch (e.op) {
                    .splat => |x| x,
                    .fun => |x| x.l,
                    .reduce => |x| x.of,
                    else => unreachable,
                };
                if (e.op != .fun or e.op.fun.r == null) break :all parts[0..1];
                parts[1] = e.op.fun.r.?;
                break :all parts[0..2];
            },
            .atomic => |x| all: {
                try r.place(x.of);
                var n: usize = 0;
                for ([_]?*Expr{ x.by, x.new, x.other }) |part| if (part) |p| {
                    parts[n] = p;
                    n += 1;
                };
                break :all parts[0..n];
            },
            .assembly => |x| all: {
                if (x.of) |of| try r.place(of);
                parts[0] = x.l;
                parts[1] = x.r orelse break :all parts[0..1];
                break :all parts[0..2];
            },
            .select => |x| all: {
                parts = .{ x.t, x.e, x.l, x.r };
                break :all &parts;
            },
            .shuffle => |x| all: {
                parts[0..2].* = .{ x.a, x.b };
                break :all parts[0..2];
            },
            inline .cmp, .logic, .overflow, .some => |x| all: {
                parts[0..2].* = .{ x.l, x.r };
                break :all parts[0..2];
            },
            .cond => |x| all: {
                parts[0..3].* = .{ x.t, x.e, x.c };
                break :all parts[0..3];
            },
            .call => |c| {
                if (c.handler == .@"catch") if (r.now()) return r.become(e, c.other.?.*);
                return r.call(c);
            },
            .init => |x| x,
            .block => |*b| all: {
                parts[0..3].* = .{ b.last, b.early, b.c };
                break :all parts[0..3];
            },
        };
        for (all) |x| if (x.ty == e.ty and r.now()) return r.become(e, x.*);
        if (e.op == .block) try r.stmts(&e.op.block.stmts);
        for (all) |x| try r.expr(x);
    }
};
