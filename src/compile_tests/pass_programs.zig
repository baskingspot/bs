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
    usize,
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
    /// The global's.
    G,
    /// A function's result only.
    void,
};

const Info = union(enum) {
    int: struct { bits: u8, signed: bool },
    /// Fields `a`, `b` and so on.
    fields: []const Ty,
    array: struct { len: u8, child: Ty },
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
        .S => .{ .fields = &.{ .u8, .u32, .i8 } },
        .T => .{ .fields = &.{ .u16, .u8 } },
        .B => .{ .fields = &.{ .u3, .i5, .u8 } },
        .N => .{ .fields = &.{ .S, .T, .A, .u64 } },
        .A => .{ .array = .{ .len = 4, .child = .u8 } },
        .W => .{ .array = .{ .len = 5, .child = .u32 } },
        .R => .{ .array = .{ .len = 3, .child = .S } },
        .V => .{ .array = .{ .len = 7, .child = .u32 } },
        .P => .{ .array = .{ .len = 2, .child = .u32 } },
        .G => .{ .fields = &.{ .N, .N, .R, .V, .B, .M } },
        .M => .{ .fields = &.{ .W, .W } },
        .void => .{ .fields = &.{} },
    };
}

fn isInt(t: Ty) bool {
    return infoOf(t) == .int;
}

/// How many scalars a value of `t` is.
fn leaves(t: Ty) u32 {
    return switch (infoOf(t)) {
        .int => 1,
        .fields => |fields| {
            var n: u32 = 0;
            for (fields) |f| n += leaves(f);
            return n;
        },
        .array => |a| a.len * leaves(a.child),
    };
}

/// The most scalars an expression's value has: an `N`'s or `M`'s.
const max_leaves = 10;
const Value = [max_leaves]i128;

fn partType(t: Ty, k: usize) Ty {
    return switch (infoOf(t)) {
        .int => unreachable,
        .fields => |fields| fields[k],
        .array => |a| a.child,
    };
}

fn partCount(t: Ty) usize {
    return switch (infoOf(t)) {
        .int => 0,
        .fields => |fields| fields.len,
        .array => |a| a.len,
    };
}

/// Whether a `ty` can be some of the elements of a `t`.
fn slices(t: Ty, ty: Ty) bool {
    if (infoOf(t) != .array or infoOf(ty) != .array) return false;
    const a = infoOf(t).array;
    const b = infoOf(ty).array;
    return a.child == b.child and b.len < a.len;
}

fn partStart(t: Ty, k: usize) u32 {
    var n: u32 = 0;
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

const Bin = enum { add_wrap, sub_wrap, mul_wrap, add, sub, mul, bit_and, bit_or, xor, div, rem, div_trunc, div_floor, mod, shl, shr };
const Cmp = enum { lt, lte, eq, gte, gt, neq };

const Expr = struct {
    ty: Ty,
    op: union(enum) {
        lit: i128,
        read: Place,
        bin: struct { tag: Bin, l: *Expr, r: *Expr },
        not: *Expr,
        cast: struct { tag: enum { as, truncate, int_cast, bit_cast, from_bool }, of: *Expr },
        cmp: struct { tag: Cmp, l: *Expr, r: *Expr },
        logic: struct { either: bool, l: *Expr, r: *Expr },
        /// Field 0 of `@addWithOverflow` and the like, or whether field 1
        /// is set.
        overflow: struct { tag: Bin, bit: bool, l: *Expr, r: *Expr },
        cond: struct { c: *Expr, t: *Expr, e: *Expr },
        call: Call,
        /// Every field's or element's.
        init: []*Expr,
        /// `b: { stmts; if (c) break :b early; break :b last; }`.
        /// Without the `if` when `c` is a literal.
        block: struct { label: u32, stmts: []Stmt, c: *Expr, early: *Expr, last: *Expr },
    },
};

const Place = struct {
    ty: Ty,
    base: union(enum) { local: u16, deref: u16, global },
    base_ty: Ty,
    steps: []const Step,

    const Step = union(enum) {
        field: u8,
        index: *Expr,
        /// `[from..][0..n]`, with the elements a `ty` has.
        slice: struct { from: *Expr, ty: Ty },
    };

    fn isSlice(p: Place) bool {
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
    assign: struct { to: Place, op: ?Bin, value: *Expr },
    when: struct { c: *Expr, then: []Stmt, other: []Stmt },
    pick: struct { on: *Expr, bodies: [3][]Stmt },
    /// `for (0..trips)`, or while the counter is less than `limit`.
    loop: struct { local: u16, trips: u8, limit: ?*Expr, body: []Stmt },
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

/// The global's scalar `k` when input `i`'s run starts.
fn initial(i: usize, k: usize) u64 {
    const mixed = (k * 0x9e37_79b9 + i * 0x85eb_ca6b) >> 7;
    return if (i < 3) mixed & 3 else mixed;
}

/// Of a panic, by the name of its handler.
const Panic = enum(u8) { outOfBounds = 1, integerOverflow, divideByZero, integerOutOfBounds, reachedUnreachable, other };

fn fold(trace: u64, v: u64) u64 {
    return (std.math.rotl(u64, trace, 9) ^ v) *% 0x9e37_79b9_7f4a_7c15;
}

/// Not a program to test: it takes too long, or reads what is not there.
const Stop = error{ Invalid, Panicked };

const Machine = struct {
    funcs: []const Func,
    mem: [4096]i128 = undefined,
    top: u32,
    trace: u64 = 0,
    steps: u32 = 0,
    /// Of each block being run, the statement it ended at.
    ends: [128]usize = undefined,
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

    fn run(funcs: []const Func, i: usize, panics: *u32) error{Invalid}!u64 {
        var m: Machine = .{ .funcs = funcs, .top = comptime leaves(.G) };
        var k: u32 = 0;
        initLeaves(.G, i, &k, &m.mem);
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
        m.noteLeaves(.G, &k);
        return m.trace;
    }

    fn push(m: *Machine, v: i128) u32 {
        m.mem[m.top] = v;
        m.top += 1;
        return m.top - 1;
    }

    fn initLeaves(t: Ty, i: usize, k: *u32, mem: []i128) void {
        if (isInt(t)) {
            mem[k.*] = wrap(t, initial(i, k.*));
            k.* += 1;
        } else for (0..partCount(t)) |j| initLeaves(partType(t, j), i, k, mem);
    }

    fn noteLeaves(m: *Machine, t: Ty, k: *u32) void {
        if (isInt(t)) {
            m.note(t, m.mem[k.*]);
            k.* += 1;
        } else for (0..partCount(t)) |j| m.noteLeaves(partType(t, j), k);
    }

    fn note(m: *Machine, _: Ty, v: i128) void {
        m.trace = fold(m.trace, @truncate(@as(u128, @bitCast(v))));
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
        const top = m.top;
        defer m.top = top;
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

    fn block(m: *Machine, f: *Frame, stmts: []const Stmt) Stop!Flow {
        const flow = try m.enterBlock(f, stmts);
        try m.leaveBlock(f, stmts);
        return flow;
    }

    /// Runs `stmts` but for what they defer, which `leaveBlock` runs, once
    /// the value the block gives is known.
    fn enterBlock(m: *Machine, f: *Frame, stmts: []const Stmt) Stop!Flow {
        if (m.n_ends == m.ends.len) return error.Invalid;
        const end = &m.ends[m.n_ends];
        m.n_ends += 1;
        for (stmts, 0..) |s, i| {
            end.* = i;
            switch (try m.stmt(f, s)) {
                .next => {},
                else => |flow| return flow,
            }
        }
        end.* = stmts.len;
        return .next;
    }

    fn leaveBlock(m: *Machine, f: *Frame, stmts: []const Stmt) Stop!void {
        var i = m.ends[m.n_ends - 1];
        while (i != 0) {
            i -= 1;
            // Nothing leaves a deferred block.
            if (stmts[i] == .@"defer") _ = try m.block(f, stmts[i].@"defer");
        }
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
                    try m.eval(f, x.value, &v);
                    m.mem[at] = try m.binary(op, x.to.ty, old, v[0]);
                } else {
                    const flow = try m.evalOrLeave(f, x.value, &v);
                    if (flow != .next) return flow;
                    const n = leaves(x.to.ty);
                    @memcpy(m.mem[at..][0..n], v[0..n]);
                }
            },
            .when => |x| return m.block(f, if (try m.scalar(f, x.c) != 0) x.then else x.other),
            .pick => |x| return m.block(f, x.bodies[@intCast(@min(try m.scalar(f, x.on), 2))]),
            .loop => |x| {
                const top = m.top;
                defer m.top = top;
                var i: u32 = 0;
                while (if (x.limit) |l| i < try m.scalar(f, l) else i < x.trips) : (i += 1) {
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
                at += partStart(t, k);
                t = partType(t, k);
            },
            .index => |e| {
                const i = try m.scalar(f, e);
                const n = partCount(t);
                if (i >= n) {
                    m.note(.usize, i);
                    m.note(.usize, n);
                    return m.panic(.outOfBounds);
                }
                at += partStart(t, @intCast(i));
                t = partType(t, 0);
            },
            // The generator keeps it in bounds.
            .slice => |x| {
                const i = try m.scalar(f, x.from);
                if (i > partCount(t) - partCount(x.ty)) return error.Invalid;
                at += @intCast(i);
                t = x.ty;
            },
        };
        return at;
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
                if (std.mem.findScalar(i128, out[0..n], undefined_leaf) != null) return error.Invalid;
            },
            .bin => |b| {
                const l = try m.scalar(f, b.l);
                out[0] = try m.binary(b.tag, e.ty, l, try m.scalar(f, b.r));
            },
            .not => |of| out[0] = wrap(e.ty, -1 - try m.scalar(f, of)),
            .cast => |c| {
                const v = try m.scalar(f, c.of);
                if (c.tag == .int_cast and !fits(e.ty, v)) return m.panic(.integerOutOfBounds);
                out[0] = wrap(e.ty, v);
            },
            .cmp => |c| {
                const l = try m.scalar(f, c.l);
                const r = try m.scalar(f, c.r);
                out[0] = @intFromBool(switch (c.tag) {
                    .lt => l < r,
                    .lte => l <= r,
                    .eq => l == r,
                    .gte => l >= r,
                    .gt => l > r,
                    .neq => l != r,
                });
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

    fn binary(m: *Machine, tag: Bin, t: Ty, l: i128, r: i128) Stop!i128 {
        const a: i256 = l;
        const b: i256 = r;
        const exact: i256 = switch (tag) {
            .add_wrap, .add => a + b,
            .sub_wrap, .sub => a - b,
            .mul_wrap, .mul => a * b,
            .bit_and => a & b,
            .bit_or => a | b,
            .xor => a ^ b,
            .div, .rem, .div_trunc, .div_floor, .mod => if (b == 0) return m.panic(.divideByZero) else switch (tag) {
                .div, .div_trunc => @divTrunc(a, b),
                .div_floor => @divFloor(a, b),
                else => @mod(a, b),
            },
            .shl => a << @intCast(b),
            .shr => a >> @intCast(b),
        };
        if ((tag == .add or tag == .sub or tag == .mul) and !fits(t, exact)) return m.panic(.integerOverflow);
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
    \\const G = struct { a: N, b: N, c: R, d: V, e: B, f: M };
    \\const M = struct { a: W, b: W };
    \\const Input = struct { x: u8, y: u32, z: i8 };
    \\var g: G = undefined;
    \\var trace: u64 = 0;
    \\noinline fn note(v: u64) void {
    \\    trace = ((trace << 9 | trace >> 55) ^ v) *% 0x9e3779b97f4a7c15;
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
    \\    pub fn startGreaterThanEnd(_: usize, _: usize) noreturn { stop(6); }
    \\    pub fn inactiveUnionField(_: anytype, _: anytype) noreturn { stop(6); }
    \\    pub fn sliceCastLenRemainder(_: usize) noreturn { stop(6); }
    \\    pub fn reachedUnreachable() noreturn { stop(5); }
    \\    pub fn unwrapNull() noreturn { stop(6); }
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
    \\    pub fn integerPartOutOfBounds() noreturn { stop(6); }
    \\    pub fn corruptSwitch() noreturn { stop(6); }
    \\    pub fn shiftRhsTooBig() noreturn { stop(6); }
    \\    pub fn invalidEnumValue() noreturn { stop(6); }
    \\    pub fn forLenMismatch() noreturn { stop(6); }
    \\    pub fn copyLenMismatch() noreturn { stop(6); }
    \\    pub fn memcpyAlias() noreturn { stop(6); }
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
        var k: usize = 0;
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

fn renderInitial(t: Ty, i: usize, k: *usize, w: *Writer) Writer.Error!void {
    if (isInt(t)) {
        try w.print("{d}", .{wrap(t, initial(i, k.*))});
        k.* += 1;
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
    if (isInt(t)) {
        const e: []const []const u8 = if (infoOf(t).int.signed) &.{ "@bitCast(@as(i64, g", "))" } else &.{ "g", "" };
        return w.print("    note({s}{s}{s});\n", .{ e[0], path[0..len], e[1] });
    }
    for (0..partCount(t)) |j| {
        const part = if (infoOf(t) == .fields)
            std.mem.print(path[len..], ".{c}", .{fieldName(j)}) catch unreachable
        else
            std.mem.print(path[len..], "[{d}]", .{j}) catch unreachable;
        try renderDump(partType(t, j), path, len + part.len, w);
    }
}

fn fieldName(k: usize) u8 {
    return "abcdef"[k];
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
            try r.expr(e);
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
                try r.expr(x.value);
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
                try r.place(x.to, true);
                if (x.to.isSlice()) try w.writeAll(".*");
                try w.print(" {s}= ", .{if (x.op) |op| symbol(op) else ""});
                try r.expr(x.value);
                try w.writeAll(";\n");
            },
            .when => |x| {
                try w.writeAll("if (");
                try r.expr(x.c);
                try w.writeAll(") ");
                try r.braced(x.then);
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
            .loop => |x| if (x.limit) |limit| {
                try w.print("{{\nvar v{0d}: usize = 0;\nwhile (v{0d} < ", .{x.local});
                try r.expr(limit);
                try w.print(") : (v{d} += 1) ", .{x.local});
                try r.braced(x.body);
                try w.writeAll("\n}\n");
            } else {
                try w.print("for (0..{d}) |", .{x.trips});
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
                            try r.expr(e);
                        }
                    },
                    .fail => try w.writeAll(") return error.Bad"),
                }
                try w.writeAll(";\n");
            },
            .note => |e| {
                try w.writeAll("note(");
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

    fn place(r: *Render, p: Place, written: bool) Error!void {
        const w = r.w;
        switch (p.base) {
            .local => |l| {
                r.used.set(l);
                if (written) r.written.set(l);
                try w.print("v{d}", .{l});
            },
            .deref => |l| {
                r.used.set(l);
                try w.print("v{d}{s}", .{ l, if (p.steps.len == 0) ".*" else "" });
            },
            .global => try w.writeAll("g"),
        }
        for (p.steps) |s| switch (s) {
            .field => |k| try w.print(".{c}", .{fieldName(k)}),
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
        };
    }

    fn pointer(r: *Render, p: Place, written: bool) Error!void {
        if (p.base == .deref and p.steps.len == 0) {
            r.used.set(p.base.deref);
            return r.w.print("v{d}", .{p.base.deref});
        }
        if (!p.isSlice()) try r.w.writeAll("&");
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

    fn expr(r: *Render, e: *const Expr) Error!void {
        const w = r.w;
        switch (e.op) {
            .lit => |v| if (e.ty == .bool) try w.writeAll(if (v != 0) "true" else "false") else try w.print("@as({t}, {d})", .{ e.ty, v }),
            .read => |p| {
                try r.place(p, false);
                if (p.isSlice()) try w.writeAll(".*");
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
                if (b.tag == .shl or b.tag == .shr) try w.print("{d}", .{b.r.op.lit}) else try r.expr(b.r);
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
                } });
                try r.expr(c.of);
                try w.writeAll("))");
            },
            .cmp => |c| {
                try w.writeAll("(");
                try r.expr(c.l);
                try w.print(" {s} ", .{switch (c.tag) {
                    .lt => "<",
                    .lte => "<=",
                    .eq => "==",
                    .gte => ">=",
                    .gt => ">",
                    .neq => "!=",
                }});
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
                try w.print("{t}{{", .{e.ty});
                for (parts, 0..) |part, k| {
                    try w.writeAll(if (k == 0) " " else ", ");
                    if (infoOf(e.ty) == .fields) try w.print(".{c} = ", .{fieldName(k)});
                    try r.expr(part);
                }
                try w.writeAll(" }");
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

    fn symbol(b: Bin) []const u8 {
        return switch (b) {
            .add_wrap => "+%",
            .sub_wrap => "-%",
            .mul_wrap => "*%",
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
    /// Whether the function being made calls nothing, so that a backend may
    /// inline it.
    leaf: bool = false,

    const Error = Allocator.Error;
    const scalars = [_]Ty{ .u8, .u8, .i8, .u16, .i32, .u32, .u32, .u64, .usize, .u3, .i5 };
    const aggregates = [_]Ty{ .S, .S, .T, .B, .N, .N, .A, .W, .P, .M };

    fn chance(g: *Generator, percent: u8) bool {
        return g.r.uintLessThan(u8, 100) < percent;
    }

    fn any(g: *Generator, comptime T: type, of: []const T) T {
        return of[g.r.uintLessThan(usize, of.len)];
    }

    fn case(g: *Generator) Error!Case {
        // The first function called returns in memory what the second does.
        const pair: ?Ty = if (g.chance(30)) g.any(Ty, &.{ .N, .N, .M, .W, .R }) else null;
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
            const updates: ?Ty = if (same != null) (if (i == 2 and g.r.boolean()) same else null) else if (i != 0 and !chooses and g.chance(30)) g.any(Ty, &.{ .N, .N, .N, .N, .M, .W }) else null;
            const mode: @FieldType(Func, "mode") = if (i == 0 or updates != null or same != null) .@"noinline" else if (chooses) .@"inline" else if (g.chance(60)) .plain else if (g.chance(40)) .@"inline" else .@"noinline";
            if (updates) |ty| try params.append(g.arena, .{ .ty = ty, .kind = if (g.r.boolean()) .ptr else .const_ptr, .fixed = true, .known = false });
            // Or fails, for some of the numbers it is given.
            const refuses = updates != null and same == null and g.chance(35);
            if (refuses) try params.append(g.arena, .{ .ty = .u8, .kind = .value, .fixed = true, .known = false });
            if (i != 0) for (0..g.r.uintAtMost(usize, 4)) |_| {
                const how = g.r.uintLessThan(u8, 10);
                // One in memory, then one whose computing may write that.
                if (params.items.len == 0 and g.chance(20)) {
                    for ([_]Ty{ g.any(Ty, &.{ .N, .M, .W, .R }), g.any(Ty, &scalars) }) |ty| try params.append(g.arena, .{ .ty = ty, .kind = .value, .fixed = true, .known = mode == .@"inline" });
                    continue;
                }
                if (params.items.len == 4) break;
                try params.append(g.arena, .{
                    .ty = if (how < 3) g.any(Ty, &scalars) else if (how < 6) g.any(Ty, &aggregates) else g.any(Ty, &.{ .S, .S, .S, .T, .N, .N, .R, .W, .P, .M, .u32, .u64 }),
                    .kind = if (how < 6) .value else if (how < 9) .ptr else .const_ptr,
                    .fixed = true,
                    .known = mode == .@"inline",
                });
            };
            f.* = .{
                .mode = mode,
                .n_params = @intCast(params.items.len),
                .locals = params.items,
                .ret = if (i == 0) .u32 else if (same orelse updates) |ty| ty else if (chooses) g.any(Ty, &.{ .S, .T }) else if (g.chance(10)) .void else if (g.chance(45)) g.any(Ty, &scalars) else g.any(Ty, &aggregates),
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
        const relays = f.ret != .void and !isInt(f.ret) and !f.fails and i + 1 < g.n_funcs and g.funcs[i + 1].ret == f.ret and !g.funcs[i + 1].fails;
        g.leaf = f.mode == .plain and !relays and g.chance(70);
        g.left = if (i == 0) 14 else if (g.leaf) g.any(i32, &.{ 0, 0, 1, 2 }) else g.any(i32, &.{ 0, 1, 1, 2, 3, 6 });
        var first: std.ArrayList(Stmt) = .empty;
        // A local that becomes the result, in the caller's memory.
        const chooses = f.mode == .@"inline" and (f.ret == .S or f.ret == .T) and !f.fails;
        const updates = isUpdate(f);
        const refuses = isRefusal(f);
        const kept: ?u16 = if (refuses) null else if (chooses or updates or !isInt(f.ret) and f.ret != .void and g.chance(if (relays) 90 else 35)) try g.result(&first) else null;
        for (g.visible.items[0..f.n_params]) |l| {
            const of = f.locals[l];
            if (i != 0 and of.kind == .value and !isInt(of.ty) and g.r.boolean()) try g.observe(&first, l);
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
        if (kept != null and !chooses and !g.locals.items[kept.?].fixed and g.chance(35)) {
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
        f.result = if (f.ret == .void) null else if (kept) |l| try g.make(f.ret, .{ .read = g.whole(l) }) else try g.expr(f.ret, 2);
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
            if (g.chance(if (g.loops != 0) 40 else 20)) try g.reread(&list) else switch (g.r.uintLessThan(u8, 40)) {
                0, 1, 2 => try g.total(&list),
                3, 4 => try g.choice(&list),
                5, 15 => try g.unused(&list),
                16 => try g.restore(&list),
                17, 18 => try g.peek(&list),
                7, 8, 9 => try g.lend(&list),
                12, 13, 14 => try g.update(&list),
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
        const parts = try g.arena.alloc(*Expr, partCount(ty));
        for (parts, 0..) |*part, k| {
            const from = if (infoOf(ty) == .array) g.r.uintLessThan(usize, parts.len) else k;
            const step: Place.Step = if (infoOf(ty) == .array) .{ .index = try g.lit(.usize, from) } else .{ .field = @intCast(from) };
            var q = p;
            q.ty = partType(ty, k);
            q.steps = try std.mem.concat(g.arena, Place.Step, &.{ p.steps, &.{step} });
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
        const p = try g.within(g.whole(l));
        try g.note(out, try g.make(p.ty, .{ .read = p }));
    }

    /// A scalar in `p`.
    fn within(g: *Generator, p: Place) Error!Place {
        var q = p;
        while (!isInt(q.ty)) {
            const k = g.r.uintLessThan(u8, @intCast(partCount(q.ty)));
            const steps = try g.arena.alloc(Place.Step, q.steps.len + 1);
            @memcpy(steps[0..q.steps.len], q.steps);
            steps[q.steps.len] = if (infoOf(q.ty) == .fields) .{ .field = k } else .{ .index = try g.lit(.usize, k) };
            q.steps = steps;
            q.ty = partType(q.ty, k);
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

    /// Writes a local, then its old value back: `old` is computed while
    /// the local's register still holds what is written between.
    fn restore(g: *Generator, out: *std.ArrayList(Stmt)) Error!void {
        if (g.locals.items.len >= 38) return;
        const ty = g.any(Ty, &scalars);
        const first = try g.expr(ty, 1);
        const l = try g.local(.{ .ty = ty, .kind = .value, .fixed = false, .known = known(g, first) });
        g.seen.set(l);
        try out.append(g.arena, .{ .let = .{ .local = l, .value = first } });
        const part = g.whole(l);
        const now = try g.make(part.ty, .{ .read = part });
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
        const body = try g.arena.dupe(Stmt, &.{.{ .assign = .{ .to = to, .op = null, .value = try g.expr(to.ty, 0) } }});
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
            for (&ends) |*e| e.* = try g.partOf(.W);
            const value = try g.make(.W, .{ .read = ends[1] });
            return out.append(g.arena, .{ .assign = .{ .to = ends[0], .op = null, .value = value } });
        }
        const callee = if (g.chance(60)) g.calleeOf(.S) orelse g.calleeOf(.T) orelse g.calleeOf(null) else null;
        const ty = if (callee) |f| g.funcs[f].ret else g.any(Ty, &.{ .S, .S, .T, .N, .W });
        if (isInt(ty) or ty == .void) return;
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

    fn scope(g: *Generator, n: i32) Error![]Stmt {
        const outer = g.visible.items.len;
        defer g.visible.shrinkRetainingCapacity(outer);
        return g.stmts(n);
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
                const ty = if (g.chance(40)) g.any(Ty, &scalars) else g.any(Ty, &aggregates);
                // A copy of memory, often.
                const value = if (!isInt(ty) and g.chance(40)) try g.read(ty, 1) orelse try g.expr(ty, 2) else try g.expr(ty, 2);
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
                const ty = if (g.chance(65)) g.any(Ty, &scalars) else g.any(Ty, &aggregates);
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
                if (!isInt(ty) and g.chance(30)) if (g.calleeOf(ty)) |f| {
                    if (!packedPart(to, .pointer)) g.target = to;
                    defer g.target = null;
                    break :s .{ .assign = .{ .to = to, .op = null, .value = try g.make(ty, .{ .call = try g.call(f, false, 1) }) } };
                };
                const op: ?Bin = if (isInt(ty) and g.chance(40)) g.any(Bin, &.{ .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor }) else null;
                break :s .{ .assign = .{ .to = to, .op = op, .value = try g.expr(ty, 2) } };
            },
            17, 18 => .{ .when = .{ .c = try g.expr(.bool, 1), .then = try g.scope(3), .other = if (g.chance(50)) try g.scope(3) else &.{} } },
            19, 34, 35 => .{ .pick = .{ .on = try g.expr(.u8, 1), .bodies = .{ try g.scope(2), try g.scope(2), try g.scope(2) } } },
            20, 21, 22 => s: {
                if (full or g.loops == 2) return;
                const outer = g.visible.items.len;
                defer g.visible.shrinkRetainingCapacity(outer);
                const limit: ?*Expr = if (g.chance(50)) try g.few() else null;
                const counter = try g.local(.{ .ty = .usize, .kind = .value, .fixed = true, .known = false });
                g.loops += 1;
                defer g.loops -= 1;
                break :s .{ .loop = .{ .local = counter, .trips = g.r.intRangeAtMost(u8, 1, 9), .limit = limit, .body = try g.stmts(4) } };
            },
            23, 24 => s: {
                const f = &g.funcs[g.f];
                const c = try g.expr(.bool, 1);
                const how = g.r.uintLessThan(u8, 3);
                if (g.loops != 0 and how != 0) break :s .{ .leave = .{ .c = c, .how = if (how == 1) .@"break" else .@"continue", .value = null } };
                if (f.fails and g.chance(50)) break :s .{ .leave = .{ .c = c, .how = .fail, .value = null } };
                if (f.ret != .void and g.chance(40)) if (g.calleeOf(f.ret)) |callee|
                    break :s .{ .leave = .{ .c = c, .how = .@"return", .value = try g.make(f.ret, .{ .call = try g.call(callee, false, 1) }) } };
                break :s .{ .leave = .{ .c = c, .how = .@"return", .value = if (f.ret == .void) null else try g.expr(f.ret, 1) } };
            },
            25, 26 => return g.note(out, try g.expr(g.any(Ty, &scalars), 2)),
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
        const ty = g.any(Ty, &.{ .u8, .u32, .i8, .u16 });
        const a = try g.read(ty, 0) orelse return g.lit(.bool, 1);
        const b = try g.read(ty, 0) orelse return g.lit(.bool, 1);
        const lt = try g.make(.bool, .{ .cmp = .{ .tag = .lt, .l = a, .r = b } });
        const gt = try g.make(.bool, .{ .cmp = .{ .tag = .gt, .l = try g.make(ty, a.op), .r = try g.make(ty, b.op) } });
        return g.make(.bool, .{ .not = try g.make(.bool, .{ .logic = .{ .either = false, .l = lt, .r = gt } }) });
    }

    fn make(g: *Generator, ty: Ty, op: @FieldType(Expr, "op")) Error!*Expr {
        const e = try g.arena.create(Expr);
        e.* = .{ .ty = ty, .op = op };
        return e;
    }

    fn lit(g: *Generator, ty: Ty, v: i128) Error!*Expr {
        return g.make(ty, .{ .lit = v });
    }

    fn literal(g: *Generator, ty: Ty) Error!*Expr {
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
    fn contains(t: Ty, ty: Ty, use: Use) bool {
        if (t == ty) return true;
        // A packed field has no ordinary address.
        if (t == .B and (use == .pointer or use == .const_pointer)) return false;
        if (slices(t, ty)) return true;
        for (0..switch (infoOf(t)) {
            .int => 0,
            .fields => |f| f.len,
            .array => 1,
        }) |k| if (contains(partType(t, k), ty, use)) return true;
        return false;
    }

    fn place(g: *Generator, ty: Ty, use: Use, depth: u8) Error!?Place {
        var p: Place = .{ .ty = ty, .base = .global, .base_ty = .G, .steps = &.{} };
        var found = false;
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
            if (!contains(of.ty, ty, use) or !g.writable(l, use)) continue;
            // A whole local's address, rather than a part's.
            if (use == .pointer and round < 8 and (of.kind != .value or of.ty != ty)) continue;
            g.seen.set(l);
            p.base = if (of.kind == .value) .{ .local = l } else .{ .deref = l };
            p.base_ty = of.ty;
            found = true;
            break;
        };
        if (!found and !contains(.G, ty, use)) return null;
        var steps: std.ArrayList(Place.Step) = .empty;
        var t = p.base_ty;
        while (t != ty) switch (infoOf(t)) {
            .int => unreachable,
            .fields => |fields| {
                const k = g.r.uintLessThan(u8, @intCast(fields.len));
                if (!contains(fields[k], ty, use)) continue;
                try steps.append(g.arena, .{ .field = k });
                t = fields[k];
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
            .global => return contains(.G, p.ty, use) and !packedPart(p, use),
            .local, .deref => |l| l,
        };
        return std.mem.findScalar(u16, g.visible.items, l) != null and g.writable(l, use) and !packedPart(p, use);
    }

    fn packedPart(p: Place, use: Use) bool {
        if (use == .read or use == .write) return false;
        var t = p.base_ty;
        for (p.steps) |x| {
            if (t == .B) return true;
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
            if (!isInt(p.ty) and (g.eager or g.chance(50))) if (try g.place(p.ty, .write, 0)) |from| {
                a.* = .{ .value = try g.make(p.ty, .{ .read = from }) };
                continue;
            };
            // Perhaps one that writes what one before copied.
            const copied: ?Place = for (args[0..i]) |x| {
                if (x == .value and x.value.op == .read and !isInt(x.value.ty)) break x.value.op.read;
            } else null;
            if (isInt(p.ty) and copied != null and (g.eager or g.chance(40))) if (try g.clobber(p.ty, copied.?)) |e| {
                a.* = .{ .value = e };
                continue;
            };
            a.* = .{ .value = if (isInt(p.ty) and g.chance(35)) try g.literal(p.ty) else try g.expr(p.ty, depth -| 1) };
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
            if (isInt(ty)) return g.literal(ty);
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
                return g.make(ty, .{ .block = .{ .label = label, .stmts = body.items, .c = try g.expr(.bool, d), .early = try g.expr(ty, d), .last = try g.expr(ty, d) } });
            },
            else => {},
        }
        if (!isInt(ty)) {
            const parts = try g.arena.alloc(*Expr, partCount(ty));
            for (parts, 0..) |*part, k| {
                const of = partType(ty, k);
                if (k != 0 and isInt(of) and parts[k - 1].op == .read and g.chance(20)) if (try g.clobber(of, parts[k - 1].op.read)) |e| {
                    part.* = e;
                    continue;
                };
                part.* = try g.expr(of, d);
            }
            return g.make(ty, .{ .init = parts });
        }
        if (ty == .bool) return switch (g.r.uintLessThan(u8, 8)) {
            0 => g.make(ty, .{ .not = try g.expr(ty, d) }),
            1, 2 => g.make(ty, .{ .logic = .{ .either = g.r.boolean(), .l = try g.expr(ty, d), .r = try g.expr(ty, d) } }),
            else => g.compare(d),
        };
        const int = infoOf(ty).int;
        switch (g.r.uintLessThan(u8, 13)) {
            0 => return g.literal(ty),
            1 => return g.make(ty, .{ .not = try g.expr(ty, d) }),
            2, 3, 4 => {
                const from = g.any(Ty, &.{ .bool, .u8, .i8, .u16, .i32, .u32, .u64, .usize, .u3, .i5 });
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
                return g.make(ty, .{ .bin = .{ .tag = if (g.r.boolean()) .shl else .shr, .l = of, .r = try g.lit(.u8, g.r.uintLessThan(u8, int.bits)) } });
            },
            6 => {
                const l = try g.expr(ty, d);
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
                return g.make(ty, .{ .bin = .{ .tag = if (checked) g.any(Bin, &.{ .add, .sub, .mul }) else g.any(Bin, &.{ .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor }), .l = l, .r = r } });
            },
        }
    }

    fn compare(g: *Generator, depth: u8) Error!*Expr {
        const of = g.any(Ty, &scalars);
        const l = try g.expr(of, depth);
        if (g.chance(12)) return g.make(.bool, .{ .overflow = .{ .tag = g.any(Bin, &.{ .add, .sub, .mul }), .bit = true, .l = l, .r = try g.expr(of, depth) } });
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
            .loop => |x| &.{x.body},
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
                .bit_or => known(g, b.l) or known(g, b.r),
                else => known(g, b.l) and known(g, b.r),
            },
            .not => |x| known(g, x),
            .cast => |c| known(g, c.of),
            .cmp => |c| known(g, c.l) or known(g, c.r),
            .logic => |x| known(g, x.l) or known(g, x.r),
            .overflow => |x| known(g, x.l) or known(g, x.r),
            .cond => |x| known(g, x.t) or known(g, x.e),
            .call => |c| g.funcs[c.f].mode == .@"inline",
            .init => |parts| for (parts) |part| {
                if (known(g, part)) break true;
            } else false,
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
                .loop => |x| &.{x.body},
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
        if (e.op == .lit) return;
        if (isInt(e.ty)) for ([_]i128{ 0, 1 }) |v| if (r.now()) return r.become(e, .{ .ty = e.ty, .op = .{ .lit = v } });
        var parts: [4]*Expr = undefined;
        const all: []const *Expr = switch (e.op) {
            .lit => unreachable,
            .read => |p| return r.place(p),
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
            inline .cmp, .logic, .overflow => |x| all: {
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
