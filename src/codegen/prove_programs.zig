//! Small programs for testing `prove`, each with an answer that does not
//! come from it: `run` evaluates a program with integers of any size and
//! notes which of its checks fail for some input, and `render` writes it as
//! Zig, one check to a line, for `prove` to decide. A check `prove` removes
//! must be one that never fails.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

// ast-grep-ignore: public-struct-field-default -- record: unsigned unless it says
pub const Int = struct {
    signed: bool = false,
    bits: u7,

    pub const u2_: Int = .{ .bits = 2 };
    pub const u3_: Int = .{ .bits = 3 };
    pub const u4_: Int = .{ .bits = 4 };
    pub const i3_: Int = .{ .bits = 3, .signed = true };
    pub const i4_: Int = .{ .bits = 4, .signed = true };
    /// What a slice's length and a `for` loop's index have.
    pub const word: Int = .{ .bits = 64 };
    pub const i64_: Int = .{ .bits = 64, .signed = true };

    fn min(t: Int) i128 {
        return if (t.signed) -(@as(i128, 1) << @intCast(t.bits - 1)) else 0;
    }

    fn max(t: Int) i128 {
        return (@as(i128, 1) << @intCast(t.bits - @intFromBool(t.signed))) - 1;
    }

    fn holds(t: Int, o: Int) bool {
        return t.min() <= o.min() and t.max() >= o.max();
    }

    fn wrap(t: Int, v: i128) i128 {
        const m = @mod(v, @as(i128, 1) << @intCast(t.bits));
        return if (m > t.max()) m - (@as(i128, 1) << @intCast(t.bits)) else m;
    }
};

pub const Expr = union(enum) {
    /// A constant, a variable, the slice's length, or the index of the
    /// innermost `for` loop.
    k: i128,
    v: u8,
    len,
    index,
    /// Of a variable (by a constant): `v +% k`, `v & k`, `v / k`, `v % k`.
    plus: struct { u8, i128 },
    mask: struct { u8, i128 },
    div: struct { u8, i128 },
    rem: struct { u8, i128 },
    min: struct { u8, u8 },
    /// A variable's bits in the type of the other signedness.
    cast: u8,
    /// `@clz(v)` and the like.
    bits: struct { enum { clz, ctz, popCount }, u8 },
};

// ast-grep-ignore: public-struct-field-default -- record: a coin has no operands
pub const Cond = struct {
    /// Whether the last `Stmt.over` overflowed, or did not (`fits`).
    op: enum { lt, le, eq, ne, coin, over, fits },
    a: Expr = .{ .k = 0 },
    b: Expr = .{ .k = 0 },
    /// `eq` and `ne` of variable `a` and constant `b` as an enum's tags.
    tags: bool = false,
};

/// What `prove` should do with a check: `any` for a random program's.
pub const Want = enum { any, gone, kept };

pub const Stmt = union(enum) {
    set: struct { u8, Expr },
    /// `v += e`, `v -= e`, `v *= e`: one check each.
    add: struct { u8, Expr, Want },
    sub: struct { u8, Expr, Want },
    mul: struct { u8, Expr, Want },
    /// `v +%= e`, `v -%= e` and `v *%= e`.
    add_wrap: struct { u8, Expr },
    sub_wrap: struct { u8, Expr },
    mul_wrap: struct { u8, Expr },
    /// `v, over = @subWithOverflow(v, e)`, or another: no check, though a later
    /// one may be of `over`.
    over: struct { enum { add, sub, mul }, u8, Expr },
    /// `v = switch (x) { case.lo...case.hi => case.k, else => return 1 }`,
    /// or `case.lo, case.hi =>` for a `pair`.
    pick: struct { v: u8, x: u8, cases: []const Case },
    /// `s[e]`: one check.
    at: struct { Expr, Want },
    /// `if (!cond) unreachable`: one check, the program's own.
    assert: struct { Cond, Want },
    /// `if`, with the statements of each side.
    when: struct { Cond, []const Stmt, []const Stmt },
    /// `while (cond) : (v += k)`, a check on its own line, or `v +%= k`
    /// when `wrap`; without a step when `k` is 0.
    loop: struct { cond: Cond, v: u8, k: i128, wrap: bool = false, want: Want = .any, body: []const Stmt },
    /// `for (s, 0..) |_, i|`.
    each: []const Stmt,
    /// Stores to a field, not through its own pointer: through another one
    /// to the same struct (`q.a = e`), in a call that has the field's
    /// address, of the whole struct, or the one in it, with the field
    /// changed (`t.* = n`), or through its address as an integer's of the
    /// other signedness.
    poke: struct { enum { alias, call, whole, cast }, u8, Expr },
    /// `t.s.len = @min(t.s.len, k)`.
    cut: i128,
    /// With `Place.node`: the struct to use from the next `via` on is the
    /// other one.
    turn,
    /// Uses the struct picked by the `turn`s so far.
    via: []const Stmt,
    @"continue",
    @"break",
    @"return",
};

/// Where a variable is: a local, a field of a struct (`t.a`), of a struct
/// in it (`t.in.a`), or of an optional one's payload (`t.opt.?.a`), or of
/// either of two structs (`Stmt.via`).
pub const Place = enum { local, field, inner, payload, node };

// ast-grep-ignore: public-struct-field-default -- record: a range unless it says
pub const Case = struct { lo: i128, hi: i128, k: i128, pair: bool = false };

// ast-grep-ignore: public-struct-field-default -- record: each case says what it is about
pub const Program = struct {
    name: []const u8 = "",
    /// The variables' types. The first `inputs` start as the inputs, the
    /// others as 0.
    types: [4]Int,
    places: [4]Place = @splat(.local),
    /// Whether the slice is a field too.
    slice: bool = false,
    /// What `prove` can see of the struct's pointer: a call's result, a
    /// parameter, or the address of a local that other pointers have too.
    root: enum { any, param, own } = .any,
    inputs: u8 = 2,
    body: []const Stmt,

    fn fields(p: *const Program) bool {
        for (p.places) |x| if (x != .local) return true;
        return p.slice;
    }
};

/// A check: its line, counted from the function's, and what it should be.
pub const Site = struct { line: u32, want: Want };

pub const max_sites = 48;

/// Writes `p` as function `name`; returns its checks' sites in order.
pub fn render(p: *const Program, name: []const u8, w: *Io.Writer, sites: *[max_sites]Site) Io.Writer.Error![]const Site {
    var r: Render = .{ .p = p, .w = w, .sites = sites };
    if (p.fields()) {
        // `t` and `q` point to one struct, `u` to another, which only
        // `cur` ever is instead of `t`.
        var each: [64]u8 = undefined;
        const all = std.mem.print(&each, "a: {f}, b: {f}, c: {f}, d: {f}", .{ fmt(p.types[0]), fmt(p.types[1]), fmt(p.types[2]), fmt(p.types[3]) }) catch unreachable;
        try w.print("const T{s} = struct {{ {s}, over: u1, s: []const u8, in: struct {{ {s} }}, opt: ?struct {{ {s} }} }};\n", .{ name, all, all, all });
        try w.print("export fn drive{s}(in: [*]const u8, ptr: [*]const u8, n: u8, coins: u8) u64 {{ var x: T{s} = undefined; var y: T{s} = undefined; return {s}(in, ptr, n, coins, &x, &x, &y); }}\n", .{ name, name, name, name });
        try w.print("noinline fn {s}(in: [*]const u8, ptr: [*]const u8, n: u8, coins: u8, t0: *T{s}, q0: *T{s}, u: *T{s}) u64 {{\n", .{ name, name, name, name });
        switch (p.root) {
            .any => try r.line("const t = same(t0); const q = q0;", .{}),
            .param => try r.line("const t = t0; const q = q0;", .{}),
            .own => try r.line("var t: T{s} = undefined; const q = same(&t); _ = .{{ t0, q0 }};", .{name}),
        }
        try r.line("const tp = {s}; t.over = 0; t.opt = .{{ .a = 0, .b = 0, .c = 0, .d = 0 }}; const pp = &t.opt.?;", .{if (p.root == .own) "&t" else "t"});
        try r.line("var cur = tp; _ = &cur; _ = .{{ q, u, pp }};", .{});
    } else try w.print("export fn {s}(in: [*]const u8, ptr: [*]const u8, n: u8, coins: u8) u64 {{\n", .{name});
    if (!p.fields()) try r.line("var over: u1 = 0; _ = &over;", .{});
    if (p.slice) try r.line("t.s = ptr[0..n];", .{}) else try r.line("const s = ptr[0..n]; _ = &s;", .{});
    try r.line("var coin = coins; _ = &coin; var sink: u8 = 0; _ = &sink;", .{});
    for (p.types, p.places, 0..) |t, place, i| {
        const v: u8 = @intCast(i);
        // The other struct starts with 1s, which every type holds.
        if (place == .node) try r.line("u.{c} = 1;", .{"abcd"[i]});
        const to = switch (place) {
            .local => ([4][]const u8{ "var a", "var b", "var c", "var d" })[i],
            .node => ([4][]const u8{ "t.a", "t.b", "t.c", "t.d" })[i],
            .field, .inner, .payload => r.name(v),
        };
        // The input's low bits, in the variable's type.
        if (i >= p.inputs) try r.line("{s} = @as({f}, 0);", .{ to, fmt(t) }) else if (t.bits == 64) try r.line("{s} = @as({f}, @bitCast(wide(in[{d}])));", .{ to, fmt(t), i }) else try r.line("{s} = @as({f}, @bitCast(@as(u{d}, @truncate(in[{d}]))));", .{ to, fmt(t), t.bits, i });
        if (place == .local) try r.line("_ = &{s};", .{r.name(v)});
    }
    try r.body(p.body);
    try r.line("return 0;", .{});
    try w.writeAll("}\n");
    return sites[0..r.n];
}

fn fmt(t: Int) std.fmt.Alt(Int, writeInt) {
    return .{ .data = t };
}

fn writeInt(t: Int, w: *Io.Writer) Io.Writer.Error!void {
    try w.print("{c}{d}", .{ @as(u8, if (t.signed) 'i' else 'u'), t.bits });
}

const Render = struct {
    p: *const Program,
    w: *Io.Writer,
    sites: *[max_sites]Site,
    n: usize = 0,
    /// The lines written after the function's first.
    lines: u32 = 0,
    depth: u32 = 0,
    vias: u32 = 0,

    fn line(r: *Render, comptime f: []const u8, args: anytype) Io.Writer.Error!void {
        r.lines += 1;
        try r.w.print(f ++ "\n", args);
    }

    fn site(r: *Render, want: Want) void {
        r.sites[r.n] = .{ .line = r.lines, .want = want };
        r.n += 1;
    }

    fn body(r: *Render, stmts: []const Stmt) Io.Writer.Error!void {
        for (stmts) |st| switch (st) {
            .set => |x| try r.line("{s} = {f};", .{ r.name(x[0]), r.expr(x[1]) }),
            .add_wrap => |x| try r.line("{s} +%= {f};", .{ r.name(x[0]), r.expr(x[1]) }),
            .sub_wrap => |x| try r.line("{s} -%= {f};", .{ r.name(x[0]), r.expr(x[1]) }),
            .mul_wrap => |x| try r.line("{s} *%= {f};", .{ r.name(x[0]), r.expr(x[1]) }),
            .over => |x| try r.line("{s}, {s} = @{t}WithOverflow({s}, @as({f}, {f}));", .{ r.name(x[1]), if (r.p.fields()) "t.over" else "over", x[0], r.name(x[1]), fmt(r.p.types[x[1]]), r.expr(x[2]) }),
            .pick => |x| {
                try r.line("{s} = switch ({s}) {{", .{ r.name(x.v), r.name(x.x) });
                for (x.cases) |c| if (c.pair) try r.line("{d}, {d} => {d},", .{ c.lo, c.hi, c.k }) else try r.line("{d}...{d} => {d},", .{ c.lo, c.hi, c.k });
                try r.line("else => return 1,", .{});
                try r.line("}};", .{});
            },
            inline .add, .sub, .mul => |x, tag| {
                try r.line("{s} {c}= {f};", .{ r.name(x[0]), @as(u8, switch (tag) {
                    .add => '+',
                    .sub => '-',
                    else => '*',
                }), r.expr(x[1]) });
                r.site(x[2]);
            },
            .at => |x| {
                try r.line("sink = {s}[{f}];", .{ r.slice(), r.expr(x[0]) });
                r.site(x[1]);
            },
            .assert => |x| {
                // The compare that `rewrite` makes of a `!` of one.
                switch (x[0].op) {
                    .over => try r.line("if ({f}) unreachable;", .{r.cond(.{ .op = .fits })}),
                    .fits => try r.line("if ({f}) unreachable;", .{r.cond(.{ .op = .over })}),
                    else => try r.line("if (!({f})) unreachable;", .{r.cond(x[0])}),
                }
                r.site(x[1]);
            },
            .when => |x| {
                try r.line("if ({f}) {{", .{r.cond(x[0])});
                try r.body(x[1]);
                try r.line("}} else {{", .{});
                try r.body(x[2]);
                try r.line("}}", .{});
            },
            .loop => |x| {
                // The step's check is on its own line: the statement
                // after the loop's.
                if (x.k == 0) try r.line("while ({f}) {{", .{r.cond(x.cond)}) else {
                    try r.line("while ({f}) : ({{", .{r.cond(x.cond)});
                    try r.line("{s} {s}= {d};", .{ r.name(x.v), if (x.wrap) "+%" else "+", x.k });
                    if (!x.wrap) r.site(x.want);
                    try r.line("}}) {{", .{});
                }
                try r.body(x.body);
                try r.line("}}", .{});
            },
            .each => |b| {
                r.depth += 1;
                try r.line("for ({s}, 0..) |_, x{d}| {{ _ = &x{d};", .{ r.slice(), r.depth, r.depth });
                try r.body(b);
                try r.line("}}", .{});
                r.depth -= 1;
            },
            .poke => |x| {
                const at = r.name(x[1]);
                const of = switch (r.p.places[x[1]]) {
                    .inner => "(&t.in)",
                    .payload => "pp",
                    else => "tp",
                };
                switch (x[0]) {
                    .alias => try r.line("q{s}{s} = {f};", .{ if (r.p.places[x[1]] == .payload) ".opt.?" else "", at[std.mem.findScalar(u8, at, '.').?..], r.expr(x[2]) }),
                    .call => try r.line("put({f}, &{s}, {f});", .{ fmt(r.p.types[x[1]]), at, r.expr(x[2]) }),
                    .cast => {
                        const t = r.p.types[x[1]];
                        const o = fmt(.{ .bits = t.bits, .signed = !t.signed });
                        try r.line("@as(*{f}, @ptrCast(&{s})).* = @bitCast(@as({f}, {f}));", .{ o, at, fmt(t), r.expr(x[2]) });
                    },
                    .whole => try r.line("{{ var x = {s}.*; x.{c} = {f}; {s}.* = x; }}", .{ of, at[at.len - 1], r.expr(x[2]), of }),
                }
            },
            .cut => |k| try r.line("t.s.len = @min(t.s.len, {d});", .{k}),
            .turn => try r.line("cur = if (cur == tp) u else tp;", .{}),
            .via => |b| {
                r.vias += 1;
                try r.line("{{ const n{d} = cur; _ = &n{d};", .{ r.vias, r.vias });
                try r.body(b);
                try r.line("}}", .{});
                r.vias -= 1;
            },
            .@"continue" => try r.line("continue;", .{}),
            .@"break" => try r.line("break;", .{}),
            .@"return" => try r.line("return 1;", .{}),
        };
    }

    fn name(r: *const Render, v: u8) []const u8 {
        const names = comptime blk: {
            var all: [7][4][]const u8 = undefined;
            for (&all, [_][]const u8{ "", "t.", "t.in.", "pp.", "n1.", "n2.", "n3." }) |*of, prefix| for (of, "abcd") |*x, c| {
                x.* = prefix ++ .{c};
            };
            break :blk all;
        };
        return names[
            switch (r.p.places[v]) {
                .local => 0,
                .field => 1,
                .inner => 2,
                .payload => 3,
                .node => 3 + r.vias,
            }
        ][v];
    }

    fn slice(r: *const Render) []const u8 {
        return if (r.p.slice) "t.s" else "s";
    }

    const Of = struct { r: *const Render, e: Expr };

    fn expr(r: *const Render, e: Expr) std.fmt.Alt(Of, writeExpr) {
        return .{ .data = .{ .r = r, .e = e } };
    }

    fn writeExpr(o: Of, w: *Io.Writer) Io.Writer.Error!void {
        switch (o.e) {
            .k => |k| try w.print("{d}", .{k}),
            .v => |v| try w.print("{s}", .{o.r.name(v)}),
            .len => try w.writeAll(if (o.r.p.slice) "t.s.len" else "s.len"),
            .index => try w.print("x{d}", .{o.r.depth}),
            .plus => |x| try w.print("({s} +% {d})", .{ o.r.name(x[0]), x[1] }),
            .mask => |x| try w.print("({s} & {d})", .{ o.r.name(x[0]), x[1] }),
            .div => |x| try w.print("@divTrunc({s}, {d})", .{ o.r.name(x[0]), x[1] }),
            .rem => |x| try w.print("@rem({s}, {d})", .{ o.r.name(x[0]), x[1] }),
            .min => |x| try w.print("@min({s}, {s})", .{ o.r.name(x[0]), o.r.name(x[1]) }),
            .cast => |v| {
                const t = o.r.p.types[v];
                try w.print("@as({f}, @bitCast({s}))", .{ fmt(.{ .bits = t.bits, .signed = !t.signed }), o.r.name(v) });
            },
            .bits => |x| try w.print("@{t}({s})", .{ x[0], o.r.name(x[1]) }),
        }
    }

    const OfCond = struct { r: *const Render, c: Cond };

    fn cond(r: *const Render, c: Cond) std.fmt.Alt(OfCond, writeCond) {
        return .{ .data = .{ .r = r, .c = c } };
    }

    fn writeCond(o: OfCond, w: *Io.Writer) Io.Writer.Error!void {
        // A call may write any field, so where there are fields, not one.
        if (o.c.op == .coin) return w.writeAll(if (o.r.p.fields()) "x: { coin = (coin >> 1) | (coin << 7); break :x coin & 1 == 1; }" else "flip(&coin)");
        if (o.c.op == .over or o.c.op == .fits) return w.print("{s}over {s} 0", .{ if (o.r.p.fields()) "t." else "", if (o.c.op == .over) "!=" else "==" });
        if (o.c.tags) {
            const t = o.r.p.types[o.c.a.v];
            return w.print("@as(Tag({f}), @fromBackingInt({s})) {s} @as(Tag({f}), @fromBackingInt({d}))", .{ fmt(t), o.r.name(o.c.a.v), if (o.c.op == .eq) "==" else "!=", fmt(t), o.c.b.k });
        }
        try writeExpr(.{ .r = o.r, .e = o.c.a }, w);
        try w.writeAll(switch (o.c.op) {
            .lt => " < ",
            .le => " <= ",
            .eq => " == ",
            else => " != ",
        });
        try writeExpr(.{ .r = o.r, .e = o.c.b }, w);
    }
};

/// Rendered before the programs. A call, so that a condition is unknown.
pub const prelude =
    \\noinline fn wide(x: u8) u64 {
    \\    return x;
    \\}
    \\fn Tag(comptime T: type) type {
    \\    return enum(T) { _ };
    \\}
    \\noinline fn same(p: anytype) @TypeOf(p) {
    \\    return p;
    \\}
    \\noinline fn put(comptime V: type, p: *V, x: V) void {
    \\    p.* = x;
    \\}
    \\noinline fn flip(coin: *u8) bool {
    \\    coin.* = (coin.* >> 1) | (coin.* << 7);
    \\    return coin.* & 1 == 1;
    \\}
    \\
;

/// What `wide` stands for, whose result `prove` knows nothing of: a word
/// near 0, or near where its sign or itself wraps.
const wide_inputs = [16]i128{ 0, 1, 2, 3, 4, 5, 6, 7, 1 << 63, (1 << 63) - 1, (1 << 63) - 2, (1 << 63) + 1, (1 << 64) - 1, (1 << 64) - 2, (1 << 64) - 3, 1 << 32 };

/// Runs `p` on every input of a wide enough sample, and sets in `failed`
/// the checks that fail for one, and in `passed` those that pass for one,
/// by site.
pub fn run(p: *const Program, failed: *[max_sites]bool, passed: *[max_sites]bool) void {
    failed.* = @splat(false);
    passed.* = @splat(false);
    var n: [4]usize = @splat(1);
    for (n[0..p.inputs], p.types[0..p.inputs]) |*x, t| x.* = @as(usize, 1) << @min(t.bits, 4);
    // Programs of more inputs do without most lengths and coins.
    const lens: []const i128 = if (p.inputs > 2) &.{3} else &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 18 };
    const all_coins: []const u8 = if (p.inputs > 2) &.{0x55} else &.{ 0, 0xff, 0x55, 0xfe, 0x01, 0x9b, 0x24, 0xe0 };
    for (0..n[0] * n[1] * n[2] * n[3]) |k| for (lens) |len| {
        var read_len = false;
        for (all_coins) |coins| {
            var r: Run = .{ .p = p, .failed = failed, .passed = passed, .vars = undefined, .len = len, .coins = coins };
            var rest = k;
            for (&r.vars, n, p.types) |*v, of, t| {
                v.* = t.wrap(if (t.bits == 64) wide_inputs[rest % of] else @intCast(rest % of));
                rest /= of;
            }
            r.other = @splat(1);
            var at: usize = 0;
            _ = r.body(p.body, &at);
            read_len = read_len or r.read_len;
            // Others would run the same.
            if (!r.flipped) break;
        }
        if (!read_len) break;
    };
}

const Run = struct {
    p: *const Program,
    failed: *[max_sites]bool,
    passed: *[max_sites]bool,
    vars: [4]i128,
    len: i128,
    coins: u8,
    over: bool = false,
    index: i128 = 0,
    /// The variables of `Place.node` in the struct not used: `vars` holds
    /// the one the innermost `via` uses, struct `at`. `cur` is the one the
    /// next uses.
    other: [4]i128 = undefined,
    at: u1 = 0,
    cur: u1 = 0,
    /// Whether the run read the length, or a coin.
    read_len: bool = false,
    flipped: bool = false,
    /// Statements left to run; a program that runs longer is cut off.
    fuel: u32 = 500,

    const Exit = enum { next, @"continue", @"break", stop };

    /// Runs `stmts`, whose first check is site `at`, and moves `at` past
    /// their checks.
    fn body(r: *Run, stmts: []const Stmt, at: *usize) Exit {
        for (stmts, 0..) |st, i| {
            const e = r.stmt(st, at);
            if (e != .next) {
                for (stmts[i + 1 ..]) |rest| at.* += count(rest);
                return e;
            }
        }
        return .next;
    }

    fn stmt(r: *Run, st: Stmt, at: *usize) Exit {
        const site = at.*;
        at.* += count(st);
        if (r.fuel == 0) return .stop;
        r.fuel -= 1;
        switch (st) {
            .set => |x| r.vars[x[0]] = r.eval(x[1]),
            .add_wrap => |x| r.vars[x[0]] = r.p.types[x[0]].wrap(r.vars[x[0]] + r.eval(x[1])),
            .sub_wrap => |x| r.vars[x[0]] = r.p.types[x[0]].wrap(r.vars[x[0]] - r.eval(x[1])),
            .mul_wrap => |x| r.vars[x[0]] = r.p.types[x[0]].wrap(r.vars[x[0]] *% r.eval(x[1])),
            .over => |x| {
                const with = r.eval(x[2]);
                const v = switch (x[0]) {
                    .add => r.vars[x[1]] + with,
                    .sub => r.vars[x[1]] - with,
                    .mul => r.vars[x[1]] *| with,
                };
                const t = r.p.types[x[1]];
                r.over = v < t.min() or v > t.max();
                // The largest product is more than an i128 holds, but its low bits are right.
                r.vars[x[1]] = t.wrap(if (x[0] == .mul) r.vars[x[1]] *% with else v);
            },
            .pick => |x| r.vars[x.v] = for (x.cases) |c| {
                const at_end = r.vars[x.x] == c.lo or r.vars[x.x] == c.hi;
                if (if (c.pair) at_end else r.vars[x.x] >= c.lo and r.vars[x.x] <= c.hi) break c.k;
            } else return .stop,
            .add => |x| return r.arith(x[0], r.vars[x[0]] + r.eval(x[1]), site),
            .sub => |x| return r.arith(x[0], r.vars[x[0]] - r.eval(x[1]), site),
            .mul => |x| return r.arith(x[0], r.vars[x[0]] *| r.eval(x[1]), site),
            .at => |x| return r.check(r.eval(x[0]) < r.length() and r.eval(x[0]) >= 0, site),
            .assert => |x| return r.check(r.decide(x[0]), site),
            .when => |x| {
                const then = r.decide(x[0]);
                var first = site;
                if (then) return r.body(x[1], &first);
                for (x[1]) |s| first += count(s);
                return r.body(x[2], &first);
            },
            .loop => |x| while (r.decide(x.cond)) {
                var first = site + @intFromBool(!x.wrap and x.k != 0);
                switch (r.body(x.body, &first)) {
                    .next, .@"continue" => {},
                    .@"break" => break,
                    .stop => return .stop,
                }
                if (r.fuel == 0) return .stop;
                r.fuel -= 1;
                const v = r.vars[x.v] + x.k;
                if (x.wrap or x.k == 0) r.vars[x.v] = r.p.types[x.v].wrap(v) else if (r.arith(x.v, v, site) == .stop) return .stop;
            },
            .each => |b| {
                const outer = r.index;
                defer r.index = outer;
                r.index = 0;
                const len = r.length();
                while (r.index < len) : (r.index += 1) {
                    var first = site;
                    switch (r.body(b, &first)) {
                        .next, .@"continue" => {},
                        .@"break" => break,
                        .stop => return .stop,
                    }
                }
            },
            .poke => |x| r.vars[x[1]] = r.eval(x[2]),
            .cut => |k| r.len = @min(r.length(), k),
            .turn => r.cur ^= 1,
            .via => |b| {
                const outer = r.at;
                r.use(r.cur);
                defer r.use(outer);
                var first = site;
                return r.body(b, &first);
            },
            .@"continue" => return .@"continue",
            .@"break" => return .@"break",
            .@"return" => return .stop,
        }
        return .next;
    }

    fn use(r: *Run, at: u1) void {
        if (r.at == at) return;
        r.at = at;
        for (r.p.places, &r.vars, &r.other) |place, *v, *o| if (place == .node) std.mem.swap(i128, v, o);
    }

    fn arith(r: *Run, v: u8, to: i128, site: usize) Exit {
        const t = r.p.types[v];
        r.vars[v] = to;
        return r.check(to >= t.min() and to <= t.max(), site);
    }

    fn check(r: *Run, ok: bool, site: usize) Exit {
        if (ok) {
            r.passed[site] = true;
            return .next;
        }
        r.failed[site] = true;
        return .stop;
    }

    fn decide(r: *Run, c: Cond) bool {
        if (c.op == .coin) {
            r.flipped = true;
            r.coins = std.math.rotr(u8, r.coins, 1);
            return r.coins & 1 == 1;
        }
        if (c.op == .over or c.op == .fits) return r.over == (c.op == .over);
        const a = r.eval(c.a);
        const b = r.eval(c.b);
        return switch (c.op) {
            .lt => a < b,
            .le => a <= b,
            .eq => a == b,
            else => a != b,
        };
    }

    fn length(r: *Run) i128 {
        r.read_len = true;
        return r.len;
    }

    fn eval(r: *Run, e: Expr) i128 {
        return switch (e) {
            .k => |k| k,
            .v => |v| r.vars[v],
            .len => r.length(),
            .index => r.index,
            .plus => |x| r.p.types[x[0]].wrap(r.vars[x[0]] + x[1]),
            .mask => |x| r.p.types[x[0]].wrap(r.vars[x[0]] & x[1]),
            .div => |x| @divTrunc(r.vars[x[0]], x[1]),
            .rem => |x| @rem(r.vars[x[0]], x[1]),
            .min => |x| @min(r.vars[x[0]], r.vars[x[1]]),
            .cast => |v| wrap: {
                const t = r.p.types[v];
                break :wrap Int.wrap(.{ .bits = t.bits, .signed = !t.signed }, r.vars[v]);
            },
            .bits => |x| count: {
                const n = r.p.types[x[1]].bits;
                var ones: i128 = 0;
                var low: i128 = n;
                var high: i128 = n;
                for (0..n) |i| if (r.vars[x[1]] >> @intCast(i) & 1 == 1) {
                    ones += 1;
                    low = @min(low, @as(i128, @intCast(i)));
                    high = n - 1 - @as(i128, @intCast(i));
                };
                break :count switch (x[0]) {
                    .popCount => ones,
                    .ctz => low,
                    .clz => high,
                };
            },
        };
    }
};

/// How many checks `st` has, those of the statements in it included.
fn count(st: Stmt) usize {
    var n: usize = 0;
    switch (st) {
        .add, .sub, .mul, .at, .assert => n = 1,
        .when => |x| {
            for (x[1]) |s| n += count(s);
            for (x[2]) |s| n += count(s);
        },
        .loop => |x| {
            n = @intFromBool(!x.wrap and x.k != 0);
            for (x.body) |s| n += count(s);
        },
        .each, .via => |b| for (b) |s| {
            n += count(s);
        },
        else => {},
    }
    return n;
}

fn val(i: u8) Expr {
    return .{ .v = i };
}

fn num(n: i128) Expr {
    return .{ .k = n };
}

fn lt(x: Expr, y: Expr) Cond {
    return .{ .op = .lt, .a = x, .b = y };
}

/// Variable `x`, as an enum, is the one of tag `k`.
fn isTag(x: u8, k: i128) Cond {
    return .{ .op = .eq, .a = val(x), .b = num(k), .tags = true };
}

fn notTag(x: u8, k: i128) Cond {
    return .{ .op = .ne, .a = val(x), .b = num(k), .tags = true };
}

fn le(x: Expr, y: Expr) Cond {
    return .{ .op = .le, .a = x, .b = y };
}

/// The variables.
const va = 0;
const vb = 1;
const vc = 2;
const vd = 3;
const coin: Cond = .{ .op = .coin };
const u3s: [4]Int = @splat(.u3_);
const u4s: [4]Int = @splat(.u4_);
const i3s: [4]Int = @splat(.i3_);

fn add(x: u8, e: Expr, want: Want) Stmt {
    return .{ .add = .{ x, e, want } };
}

fn sub(x: u8, e: Expr, want: Want) Stmt {
    return .{ .sub = .{ x, e, want } };
}

fn set(x: u8, e: Expr) Stmt {
    return .{ .set = .{ x, e } };
}

fn holds(c: Cond, want: Want) Stmt {
    return .{ .assert = .{ c, want } };
}

/// `if (c) body`.
fn when(c: Cond, comptime body: []const Stmt) Stmt {
    return .{ .when = .{ c, body, &.{} } };
}

/// `if (all of cs) body`, one `if` in another.
fn whenAll(comptime cs: []const Cond, comptime body: []const Stmt) Stmt {
    return if (cs.len == 1) when(cs[0], body) else when(cs[0], &.{whenAll(cs[1..], body)});
}

/// `while (d < b) : (d += 1) body`.
fn upTo(comptime body: []const Stmt) Stmt {
    return .{ .loop = .{ .cond = lt(val(vd), val(vb)), .v = vd, .k = 1, .want = .gone, .body = body } };
}

fn count1(want: Want) Stmt {
    return when(coin, &.{add(vc, num(1), want)});
}

/// `for (s) |_| d += a & 3` where `s.len <= most`, `d` from `from`.
fn sum(comptime name: []const u8, comptime most: i128, comptime from: i128, comptime want: Want) Program {
    return .{ .name = name, .types = u4s, .body = &.{
        holds(le(.len, num(most)), .kept),
        set(vd, num(from)),
        .{ .each = &.{add(vd, .{ .mask = .{ va, 3 } }, want)} },
    } };
}

/// `d` counts by 2 to below `most`, and `c` adds up to 3 each time.
fn sumBy2(comptime name: []const u8, comptime most: i128, comptime want: Want) Program {
    return .{ .name = name, .types = u4s, .body = &.{
        .{ .loop = .{ .cond = lt(val(vd), num(most)), .v = vd, .k = 2, .want = .gone, .body = &.{add(vc, .{ .mask = .{ va, 3 } }, want)} } },
    } };
}

/// The program of each rule, and those it nearly applies to, whose check
/// must stay (`Want.kept` is also tested to be a check that can fail).
pub const named = cases_ends_and_tags ++ [_]Program{
    // Counters: `c <= d` at the loop's start.
    .{ .name = "a count below the index", .types = u3s, .body = &.{upTo(&.{count1(.gone)})} },
    .{ .name = "a count on either side of an if", .types = u3s, .body = &.{upTo(&.{
        .{ .when = .{ coin, &.{add(vc, num(1), .gone)}, &.{count1(.gone)} } },
    })} },
    .{ .name = "a count past a continue", .types = u3s, .body = &.{upTo(&.{
        when(coin, &.{.@"continue"}),
        add(vc, num(1), .gone),
    })} },
    .{ .name = "a count indexes what it counts", .types = @splat(.word), .body = &.{
        .{ .each = &.{when(coin, &.{ .{ .at = .{ val(vc), .gone } }, add(vc, num(1), .gone) })} },
    } },
    .{ .name = "a count set to the index", .types = u3s, .body = &.{upTo(&.{
        .{ .when = .{ coin, &.{set(vc, val(vd))}, &.{add(vc, num(1), .gone)} } },
    })} },
    .{ .name = "a count from the index's start", .types = u3s, .body = &.{ set(vc, val(va)), set(vd, val(va)), upTo(&.{count1(.gone)}) } },
    .{ .name = "a count in a wider type", .types = .{ .u3_, .u3_, .u4_, .u3_ }, .body = &.{upTo(&.{count1(.gone)})} },
    .{ .name = "a count after the loop", .types = u3s, .body = &.{ upTo(&.{count1(.gone)}), add(vc, num(1), .kept) } },
    .{ .name = "a count and index at most the end", .types = u3s, .body = &.{ upTo(&.{count1(.gone)}), holds(le(val(vd), val(vb)), .gone), holds(le(val(vc), val(vb)), .gone), holds(lt(val(vc), val(vb)), .kept) } },
    .{ .name = "an index by 2 past the end", .types = u3s, .body = &.{
        .{ .loop = .{ .cond = lt(val(vd), val(vb)), .v = vd, .k = 2, .want = .kept, .body = &.{} } },
        holds(le(val(vd), val(vb)), .kept),
    } },
    .{ .name = "an end the loop moves", .types = u3s, .body = &.{
        .{ .loop = .{ .cond = lt(val(vd), val(vb)), .v = vd, .k = 1, .want = .gone, .body = &.{when(coin, &.{set(vb, .{ .div = .{ vb, 2 } })})} } },
        holds(le(val(vd), val(vb)), .kept),
    } },
    .{ .name = "an index from past the end", .types = u3s, .body = &.{ set(vd, num(3)), upTo(&.{}), holds(le(val(vd), val(vb)), .kept) } },
    .{ .name = "an end computed in the loop", .types = u3s, .inputs = 3, .body = &.{
        .{ .loop = .{ .cond = lt(val(vd), .{ .div = .{ vb, 2 } }), .v = vd, .k = 1, .want = .gone, .body = &.{set(vb, val(vc))} } },
        holds(le(val(vd), .{ .div = .{ vb, 2 } }), .kept),
    } },
    .{ .name = "two steps an iteration", .types = u3s, .body = &.{upTo(&.{ count1(.kept), count1(.kept) })} },
    .{ .name = "a step of 2", .types = u3s, .body = &.{upTo(&.{when(coin, &.{add(vc, num(2), .kept)})})} },
    .{ .name = "a count past a break of the index's step", .types = u3s, .body = &.{
        .{ .loop = .{ .cond = lt(val(vd), val(vb)), .v = vd, .k = 0, .body = &.{
            when(coin, &.{ add(vc, num(1), .kept), .@"continue" }),
            add(vd, num(1), .gone),
        } } },
    } },
    .{ .name = "a step in an inner loop", .types = u3s, .body = &.{upTo(&.{
        set(va, num(0)),
        .{ .loop = .{ .cond = lt(val(va), num(2)), .v = va, .k = 1, .want = .gone, .body = &.{count1(.kept)} } },
    })} },
    .{ .name = "an index that wraps", .types = u3s, .body = &.{
        .{ .loop = .{ .cond = le(val(vd), val(vb)), .v = vd, .k = 1, .wrap = true, .body = &.{count1(.kept)} } },
    } },
    .{ .name = "an index that wraps past its end", .types = u3s, .body = &.{
        .{ .loop = .{ .cond = .{ .op = .ne, .a = val(vd), .b = num(7) }, .v = vd, .k = 2, .wrap = true, .body = &.{count1(.kept)} } },
    } },
    .{ .name = "a count in a loop in a loop", .types = u3s, .body = &.{upTo(&.{
        set(va, num(0)),
        set(vc, num(0)),
        .{ .loop = .{ .cond = lt(val(va), val(vb)), .v = va, .k = 1, .want = .gone, .body = &.{count1(.gone)} } },
    })} },
    .{ .name = "a count kept from a loop in a loop", .types = u3s, .body = &.{upTo(&.{
        set(va, num(0)),
        .{ .loop = .{ .cond = lt(val(va), val(vb)), .v = va, .k = 1, .want = .gone, .body = &.{count1(.kept)} } },
    })} },
    .{ .name = "a count from above the index", .types = u3s, .body = &.{ set(vc, num(1)), upTo(&.{count1(.kept)}) } },
    .{ .name = "an index set back", .types = u3s, .body = &.{upTo(&.{ count1(.kept), when(coin, &.{set(vd, num(0))}) })} },
    .{ .name = "a count in a narrower type", .types = .{ .u3_, .u3_, .u2_, .u3_ }, .body = &.{upTo(&.{count1(.kept)})} },
    .{ .name = "a signed count from above the index", .types = i3s, .body = &.{ set(vc, num(1)), .{ .loop = .{ .cond = lt(val(vd), val(vb)), .v = vd, .k = 1, .want = .gone, .body = &.{count1(.kept)} } } } },

    // Bounded sums: at most start + iterations * most added.
    sum("a sum that just fits", 5, 0, .gone),
    sum("a sum one iteration too long", 6, 0, .kept),
    sum("a sum from 1", 5, 1, .kept),
    sum("a sum from 3 over less", 4, 3, .gone),
    sumBy2("a sum by an index of step 2", 10, .gone),
    sumBy2("a sum by an index of step 2, one too long", 11, .kept),
    .{ .name = "two sums an iteration", .types = u4s, .body = &.{
        .{ .loop = .{ .cond = lt(val(vd), num(3)), .v = vd, .k = 1, .want = .gone, .body = &.{
            add(vc, .{ .mask = .{ va, 3 } }, .gone),
            add(vc, .{ .mask = .{ vb, 3 } }, .kept),
        } } },
    } },
    // The index is of a wider type than the count, whose limits say nothing
    // of it (provehunt's `facts` seed 10015).
    .{ .name = "a count near a wider index", .types = .{ .u3_, .u3_, .u2_, .u4_ }, .body = &.{
        set(vd, num(1)),
        .{ .loop = .{ .cond = lt(val(vd), num(13)), .v = vd, .k = 3, .want = .gone, .body = &.{
            when(coin, &.{add(vc, num(1), .kept)}),
            add(vc, num(1), .kept),
        } } },
    } },
    .{ .name = "a sum in an inner loop", .types = u4s, .body = &.{
        .{ .loop = .{ .cond = lt(val(vd), num(3)), .v = vd, .k = 1, .want = .gone, .body = &.{
            set(vb, num(0)),
            .{ .loop = .{ .cond = lt(val(vb), num(3)), .v = vb, .k = 1, .want = .gone, .body = &.{add(vc, .{ .mask = .{ va, 3 } }, .kept)} } },
        } } },
    } },

    // Chains of `<` and `<=`: `a < b <= c < d`, so `a + 2 <= d`.
    .{ .name = "a chain", .types = u3s, .inputs = 4, .body = &.{whenAll(&.{ lt(val(va), val(vb)), le(val(vb), val(vc)), lt(val(vc), val(vd)) }, &.{ holds(lt(val(va), val(vd)), .gone), add(va, num(2), .gone), holds(le(val(va), val(vd)), .gone), holds(lt(val(va), val(vd)), .kept) })} },
    .{ .name = "a chain, one too many", .types = u3s, .inputs = 4, .body = &.{whenAll(&.{ lt(val(va), val(vb)), le(val(vb), val(vc)), lt(val(vc), val(vd)) }, &.{add(va, num(3), .kept)})} },
    .{ .name = "a chain through ==", .types = u3s, .inputs = 4, .body = &.{whenAll(&.{ lt(val(va), val(vb)), .{ .op = .eq, .a = val(vc), .b = val(vb) }, le(val(vc), val(vd)) }, &.{ holds(lt(val(va), val(vd)), .gone), add(va, num(1), .gone) })} },
    .{ .name = "a chain of <= is no <", .types = u3s, .inputs = 4, .body = &.{whenAll(&.{ le(val(va), val(vb)), le(val(vb), val(vc)), le(val(vc), val(vd)) }, &.{ holds(le(val(va), val(vd)), .gone), holds(lt(val(va), val(vd)), .kept) })} },
    .{ .name = "a chain with a gap", .types = u3s, .inputs = 4, .body = &.{whenAll(&.{ lt(val(va), val(vb)), lt(val(vc), val(vd)) }, &.{ holds(lt(val(va), val(vd)), .kept), add(va, num(2), .kept) })} },
    .{ .name = "a chain through !=", .types = u3s, .inputs = 3, .body = &.{whenAll(&.{ lt(val(va), val(vb)), .{ .op = .ne, .a = val(vb), .b = val(vc) } }, &.{holds(lt(val(va), val(vc)), .kept)})} },
    .{ .name = "a chain backwards", .types = u3s, .inputs = 3, .body = &.{whenAll(&.{ lt(val(va), val(vb)), lt(val(vc), val(vb)) }, &.{holds(lt(val(va), val(vc)), .kept)})} },
    .{ .name = "a chain from x + 1 that wrapped", .types = u3s, .inputs = 3, .body = &.{whenAll(&.{ le(.{ .plus = .{ va, 1 } }, val(vb)), le(val(vb), val(vc)) }, &.{holds(lt(val(va), val(vc)), .kept)})} },
    .{ .name = "a chain to x + 1 that wrapped", .types = u3s, .inputs = 3, .body = &.{whenAll(&.{ le(val(va), val(vb)), lt(val(vb), .{ .plus = .{ vc, 1 } }) }, &.{holds(le(val(va), val(vc)), .gone)})} },
    .{ .name = "a signed chain", .types = i3s, .inputs = 4, .body = &.{whenAll(&.{ lt(val(va), val(vb)), le(val(vb), val(vc)), lt(val(vc), val(vd)) }, &.{ holds(lt(val(va), val(vd)), .gone), holds(lt(.{ .cast = va }, .{ .cast = vd }), .kept) })} },
    .{ .name = "a chain of two signednesses", .types = .{ .i3_, .i3_, .u3_, .u3_ }, .inputs = 4, .body = &.{whenAll(&.{ lt(val(va), val(vb)), le(.{ .cast = vb }, val(vc)), lt(val(vc), val(vd)) }, &.{holds(lt(.{ .cast = va }, val(vd)), .kept)})} },
    // Of a wider type than the sum's.
    .{ .name = "a chain to a wider value", .types = .{ .u2_, .u3_, .u3_, .u2_ }, .inputs = 3, .body = &.{whenAll(&.{ lt(val(va), val(vb)), lt(val(vb), val(vc)) }, &.{add(va, num(1), .kept)})} },

    // `x + d <= y` for `d <= y - x`.
    .{ .name = "x + d for d < y - x", .types = u3s, .inputs = 2, .body = &.{ set(vc, val(vb)), sub(vc, val(va), .kept), set(vd, .{ .mask = .{ vb, 3 } }), when(lt(val(vd), val(vc)), &.{ add(va, val(vd), .gone), holds(lt(val(va), val(vb)), .gone) }) } },
    .{ .name = "x + d for d <= y - x", .types = u3s, .inputs = 2, .body = &.{ set(vc, val(vb)), sub(vc, val(va), .kept), set(vd, .{ .mask = .{ vb, 3 } }), when(le(val(vd), val(vc)), &.{ add(va, val(vd), .gone), holds(le(val(va), val(vb)), .gone), holds(lt(val(va), val(vb)), .kept) }) } },
    .{ .name = "x < y for y - x != 0", .types = u3s, .body = &.{ set(vc, val(vb)), sub(vc, val(va), .kept), when(.{ .op = .ne, .a = val(vc), .b = num(0) }, &.{ holds(lt(val(va), val(vb)), .gone), add(va, num(1), .gone), holds(lt(val(va), val(vb)), .kept) }) } },
    .{ .name = "x + 2 <= y for y - x >= 2", .types = u3s, .body = &.{ set(vc, val(vb)), sub(vc, val(va), .kept), when(le(num(2), val(vc)), &.{ add(va, num(2), .gone), holds(le(val(va), val(vb)), .gone), holds(lt(val(va), val(vb)), .kept) }) } },
    .{ .name = "x < y for y - x != 0, in a wider type", .types = .{ .u2_, .u3_, .u3_, .u2_ }, .body = &.{ set(vc, val(vb)), sub(vc, val(va), .kept), when(.{ .op = .ne, .a = val(vc), .b = num(0) }, &.{add(va, num(1), .kept)}) } },
    .{ .name = "x <= y for y - x", .types = u3s, .body = &.{ set(vc, val(vb)), sub(vc, val(va), .kept), when(lt(val(vc), num(7)), &.{ holds(le(val(va), val(vb)), .gone), holds(lt(val(va), val(vb)), .kept) }) } },
    .{ .name = "x < y for y -% x != 0", .types = u3s, .body = &.{ set(vc, val(vb)), .{ .sub_wrap = .{ vc, val(va) } }, when(.{ .op = .ne, .a = val(vc), .b = num(0) }, &.{holds(lt(val(va), val(vb)), .kept)}) } },
    .{ .name = "x < y for y - x != 0, signed", .types = i3s, .body = &.{ set(vc, val(vb)), sub(vc, val(va), .kept), when(.{ .op = .ne, .a = val(vc), .b = num(0) }, &.{holds(lt(val(va), val(vb)), .kept)}) } },
    .{ .name = "x + d for d < y -% x", .types = u3s, .inputs = 4, .body = &.{ set(vc, val(vb)), .{ .sub_wrap = .{ vc, val(va) } }, when(lt(val(vd), val(vc)), &.{add(va, val(vd), .kept)}) } },
    .{ .name = "x + d for d < y -% x, x <= y", .types = u3s, .inputs = 4, .body = &.{when(le(val(va), val(vb)), &.{ set(vc, val(vb)), .{ .sub_wrap = .{ vc, val(va) } }, when(lt(val(vd), val(vc)), &.{add(va, val(vd), .gone)}) })} },
    .{ .name = "x + d for another x", .types = u3s, .inputs = 4, .body = &.{ sub(vb, val(va), .kept), when(lt(val(vd), val(vb)), &.{add(vc, val(vd), .kept)}) } },
    .{ .name = "x + (y - x) / 2", .types = u3s, .body = &.{when(lt(val(va), val(vb)), &.{ set(vc, val(vb)), sub(vc, val(va), .gone), set(vc, .{ .div = .{ vc, 2 } }), add(vc, val(va), .gone), holds(lt(val(vc), val(vb)), .gone) })} },
    .{ .name = "x + (y - x) / 1", .types = u3s, .body = &.{when(lt(val(va), val(vb)), &.{ set(vc, val(vb)), sub(vc, val(va), .gone), set(vc, .{ .div = .{ vc, 1 } }), add(vc, val(va), .gone), holds(lt(val(vc), val(vb)), .kept) })} },

    // `x < z <= y`, and `x / k < y` for `1 <= x <= y` and `2 <= k`.
    .{ .name = "x < z <= y", .types = u3s, .inputs = 3, .body = &.{whenAll(&.{ lt(val(va), val(vc)), le(val(vc), val(vb)) }, &.{ holds(lt(val(va), val(vb)), .gone), add(va, num(1), .gone) })} },
    .{ .name = "x <= z <= y", .types = u3s, .inputs = 3, .body = &.{whenAll(&.{ le(val(va), val(vc)), le(val(vc), val(vb)) }, &.{holds(lt(val(va), val(vb)), .kept)})} },
    .{ .name = "x / 2 < y", .types = u3s, .body = &.{whenAll(&.{ lt(num(0), val(va)), le(val(va), val(vb)) }, &.{ set(vc, .{ .div = .{ va, 2 } }), holds(lt(val(vc), val(vb)), .gone) })} },
    .{ .name = "x / 1 < y", .types = u3s, .body = &.{whenAll(&.{ lt(num(0), val(va)), le(val(va), val(vb)) }, &.{ set(vc, .{ .div = .{ va, 1 } }), holds(lt(val(vc), val(vb)), .kept) })} },
    .{ .name = "0 / 2 < y", .types = u3s, .body = &.{when(le(val(va), val(vb)), &.{ set(vc, .{ .div = .{ va, 2 } }), holds(le(val(vc), val(vb)), .gone), holds(lt(val(vc), val(vb)), .kept) })} },
    .{ .name = "x % 4 < y", .types = u3s, .body = &.{whenAll(&.{ lt(num(0), val(va)), le(val(va), val(vb)) }, &.{ set(vc, .{ .rem = .{ va, 4 } }), holds(le(val(vc), val(vb)), .gone), holds(lt(val(vc), val(vb)), .kept) })} },
    .{ .name = "x / 2 < y, signed", .types = i3s, .body = &.{when(le(val(va), val(vb)), &.{ set(vc, .{ .div = .{ va, 2 } }), holds(le(val(vc), val(vb)), .kept) })} },

    // Bounds of what is computed.
    .{ .name = "x / 2 + 4", .types = u3s, .body = &.{ set(vc, .{ .div = .{ va, 2 } }), add(vc, num(4), .gone) } },
    .{ .name = "x / 2 + 5", .types = u3s, .body = &.{ set(vc, .{ .div = .{ va, 2 } }), add(vc, num(5), .kept) } },
    .{ .name = "7 - @clz(x) of a nonzero x", .types = .{ .u3_, .u3_, .u2_, .u2_ }, .body = &.{when(lt(num(0), val(va)), &.{ set(vc, .{ .bits = .{ .clz, va } }), add(vc, num(1), .gone) })} },
    .{ .name = "@clz(x)", .types = .{ .u3_, .u3_, .u2_, .u2_ }, .body = &.{ set(vc, .{ .bits = .{ .clz, va } }), add(vc, num(1), .kept) } },
    .{ .name = "@ctz(x) of a nonzero x", .types = .{ .u3_, .u3_, .u2_, .u2_ }, .body = &.{when(lt(num(0), val(va)), &.{ set(vc, .{ .bits = .{ .ctz, va } }), add(vc, num(1), .gone) })} },
    .{ .name = "@ctz(x)", .types = .{ .u3_, .u3_, .u2_, .u2_ }, .body = &.{ set(vc, .{ .bits = .{ .ctz, va } }), add(vc, num(1), .kept) } },
    .{ .name = "@popCount(x) below 7", .types = .{ .u3_, .u3_, .u2_, .u2_ }, .body = &.{when(lt(val(va), num(4)), &.{ set(vc, .{ .bits = .{ .popCount, va } }), add(vc, num(1), .gone) })} },
    .{ .name = "@popCount(x)", .types = .{ .u3_, .u3_, .u2_, .u2_ }, .body = &.{ set(vc, .{ .bits = .{ .popCount, va } }), add(vc, num(1), .kept) } },
    .{ .name = "1 + 1 + 5", .types = u3s, .body = &.{ set(vc, num(1)), add(vc, num(1), .gone), add(vc, num(5), .gone), add(vc, num(1), .kept) } },
    .{ .name = "7 +% 1", .types = u3s, .body = &.{ set(vc, num(7)), .{ .add_wrap = .{ vc, num(1) } }, holds(lt(num(6), val(vc)), .kept) } },

    // Values merged from several paths.
    .{ .name = "either value plus 4", .types = u3s, .body = &.{ .{ .when = .{ coin, &.{set(vc, .{ .div = .{ va, 2 } })}, &.{set(vc, num(3))} } }, add(vc, num(4), .gone) } },
    .{ .name = "either value plus 5", .types = u3s, .body = &.{ .{ .when = .{ coin, &.{set(vc, .{ .div = .{ va, 2 } })}, &.{set(vc, num(1))} } }, add(vc, num(5), .kept) } },
    .{ .name = "the same bound on either path", .types = u3s, .body = &.{when(lt(val(va), val(vb)), &.{ .{ .when = .{ coin, &.{set(vc, val(va))}, &.{set(vc, .{ .div = .{ va, 2 } })} } }, holds(lt(val(vc), val(vb)), .gone), add(vc, num(1), .gone) })} },
    .{ .name = "a bound on one path", .types = u3s, .inputs = 4, .body = &.{when(lt(val(va), val(vb)), &.{ .{ .when = .{ coin, &.{set(vc, val(va))}, &.{set(vc, val(vd))} } }, holds(lt(val(vc), val(vb)), .kept), add(vc, num(1), .any) })} },
    .{ .name = "a bound on one path of a value from before", .types = u3s, .body = &.{
        set(vc, val(va)),
        .{ .when = .{ coin, &.{}, &.{ when(le(val(vb), val(va)), &.{.@"return"}), set(vc, .{ .div = .{ va, 2 } }) } } },
        holds(lt(val(vc), val(vb)), .kept),
    } },
    .{ .name = "a value a loop left behind", .types = u3s, .body = &.{
        .{ .loop = .{ .cond = lt(num(0), num(1)), .v = vd, .k = 0, .body = &.{ when(coin, &.{.@"break"}), set(vc, num(1)), when(coin, &.{.@"break"}), set(vc, num(7)) } } },
        add(vc, num(3), .kept),
    } },
    .{ .name = "a value stored long before the path ends", .types = u3s, .body = &.{
        .{ .when = .{ coin, &([1]Stmt{set(vc, num(7))} ++ @as([33]Stmt, @splat(set(vd, num(0))))), &.{set(vc, num(1))} } },
        add(vc, num(1), .kept),
    } },
    .{ .name = "x or x + 1, for x < y", .types = u3s, .inputs = 4, .body = &.{when(lt(val(va), val(vd)), &.{
        .{ .when = .{ coin, &.{set(vc, val(va))}, &.{ set(vc, .{ .mask = .{ vb, 1 } }), add(vc, val(va), .gone) } } },
        holds(le(val(vc), val(vd)), .gone),
        holds(lt(val(vc), val(vd)), .kept),
    })} },
    .{ .name = "x less the base of its case", .types = u3s, .body = &.{
        .{ .pick = .{ .v = vc, .x = va, .cases = &.{ .{ .lo = 1, .hi = 3, .k = 1 }, .{ .lo = 4, .hi = 7, .k = 4 } } } },
        sub(va, val(vc), .gone),
        holds(le(val(va), num(3)), .gone),
        holds(le(val(va), num(2)), .kept),
    } },
    .{ .name = "x less a base above its case", .types = u3s, .body = &.{
        .{ .pick = .{ .v = vc, .x = va, .cases = &.{ .{ .lo = 1, .hi = 3, .k = 1 }, .{ .lo = 4, .hi = 7, .k = 5 } } } },
        sub(va, val(vc), .kept),
    } },
    .{ .name = "x less a base after x changed", .types = u3s, .body = &.{
        .{ .pick = .{ .v = vc, .x = va, .cases = &.{ .{ .lo = 1, .hi = 3, .k = 1 }, .{ .lo = 4, .hi = 7, .k = 4 } } } },
        set(va, val(vb)),
        sub(va, val(vc), .kept),
    } },
    .{ .name = "y - x - 1 for x < y", .types = u3s, .body = &.{when(lt(val(va), val(vb)), &.{ sub(vb, val(va), .gone), sub(vb, num(1), .gone), sub(vb, num(1), .kept) })} },
    .{ .name = "y - x - 1 for x <= y", .types = u3s, .body = &.{when(le(val(va), val(vb)), &.{ sub(vb, val(va), .gone), sub(vb, num(1), .kept) })} },

    // A binary search of `s`.
    .{ .name = "a binary search", .types = @splat(.word), .inputs = 1, .body = &.{
        set(vb, .len),
        set(va, num(0)),
        .{ .loop = .{ .cond = lt(val(va), val(vb)), .v = vd, .k = 0, .body = &.{
            set(vc, val(vb)),
            sub(vc, val(va), .gone),
            set(vc, .{ .div = .{ vc, 2 } }),
            add(vc, val(va), .gone),
            .{ .at = .{ val(vc), .gone } },
            .{ .when = .{ coin, &.{ add(vc, num(1), .gone), set(va, val(vc)) }, &.{set(vb, val(vc))} } },
        } } },
    } },
    .{ .name = "a binary search with <=", .types = @splat(.word), .inputs = 1, .body = &.{
        set(vb, .len),
        set(va, num(0)),
        .{ .loop = .{ .cond = le(val(va), val(vb)), .v = vd, .k = 0, .body = &.{
            set(vc, val(vb)),
            sub(vc, val(va), .gone),
            set(vc, .{ .div = .{ vc, 2 } }),
            add(vc, val(va), .gone),
            .{ .at = .{ val(vc), .kept } },
            .{ .when = .{ coin, &.{ add(vc, num(1), .any), set(va, val(vc)) }, &.{set(vb, val(vc))} } },
        } } },
    } },
};

/// Those of `named` about switch cases, what holds after a loop, bounds
/// that are sums or differences, and enums.
const cases_ends_and_tags = [_]Program{
    // The least `b + 1` is no `u64` where `c` is above the largest one.
    .{ .name = "a sum that never runs", .types = @splat(.word), .inputs = 3, .body = &.{
        set(vd, val(va)), when(le(num((1 << 64) - 1), val(vb)), &.{when(lt(val(vb), val(vc)), &.{add(vd, val(vc), .any)})}), holds(le(val(va), val(vd)), .any),
    } },
    // A case of two values: at least the one, at most the other.
    .{ .name = "a case of two values", .types = u3s, .body = &.{
        .{ .pick = .{ .v = vc, .x = va, .cases = &.{.{ .lo = 2, .hi = 5, .k = 1, .pair = true }} } },
        holds(le(num(2), val(va)), .gone),
        add(va, num(2), .gone),
        sub(va, num(4), .gone),
        sub(va, num(1), .kept),
    } },
    .{ .name = "a case of two values, the larger first", .types = u3s, .body = &.{
        .{ .pick = .{ .v = vc, .x = va, .cases = &.{.{ .lo = 5, .hi = 2, .k = 1, .pair = true }} } },
        add(va, num(2), .gone),
        sub(va, num(5), .kept),
    } },
    .{ .name = "a case of two signed values", .types = i3s, .body = &.{
        .{ .pick = .{ .v = vc, .x = va, .cases = &.{.{ .lo = 1, .hi = -2, .k = 1, .pair = true }} } },
        add(va, num(2), .gone),
        sub(va, num(3), .gone),
        sub(va, num(2), .kept),
    } },

    // Loops left by a `break`, and what their variables are at least.
    .{ .name = "an index below the end after a break", .types = u3s, .body = &.{
        .{ .loop = .{ .cond = lt(val(vd), val(vb)), .v = vd, .k = 1, .want = .gone, .body = &.{when(coin, &.{.@"break"})} } },
        holds(le(val(vd), val(vb)), .gone),
        holds(lt(val(vd), val(vb)), .kept),
    } },
    .{ .name = "an index after a break past a store", .types = u3s, .body = &.{
        .{ .loop = .{ .cond = lt(val(vd), val(vb)), .v = vd, .k = 1, .body = &.{ when(coin, &.{.@"break"}), when(coin, &.{ set(vd, num(7)), .@"break" }) } } },
        holds(le(val(vd), val(vb)), .kept),
    } },
    .{ .name = "an end that starts at the start", .types = u3s, .body = &.{
        set(vd, val(va)),
        .{ .loop = .{ .cond = lt(val(vd), val(vb)), .v = vd, .k = 1, .want = .gone, .body = &.{when(coin, &.{.@"break"})} } },
        holds(le(val(va), val(vd)), .gone),
        holds(lt(val(va), val(vd)), .kept),
    } },
    .{ .name = "an end that wraps past the start", .types = u3s, .body = &.{
        set(vd, val(va)),
        .{ .loop = .{ .cond = coin, .v = vd, .k = 1, .wrap = true, .body = &.{when(coin, &.{.@"break"})} } },
        holds(le(val(va), val(vd)), .kept),
    } },
    .{ .name = "an end set back before the start", .types = u3s, .body = &.{
        set(vd, val(va)),
        .{ .loop = .{ .cond = lt(val(vd), val(vb)), .v = vd, .k = 1, .want = .gone, .body = &.{when(coin, &.{ set(vd, num(1)), .@"break" })} } },
        holds(le(val(va), val(vd)), .kept),
    } },
    .{ .name = "an end set back in the loop", .types = u3s, .body = &.{
        set(vd, val(va)),
        .{ .loop = .{ .cond = lt(val(vd), val(vb)), .v = vd, .k = 1, .want = .gone, .body = &.{ when(coin, &.{set(vd, num(1))}), when(coin, &.{.@"break"}) } } },
        holds(le(val(va), val(vd)), .kept),
    } },
    .{ .name = "an index from 2", .types = u3s, .body = &.{
        set(vd, num(2)),
        .{ .loop = .{ .cond = lt(val(vd), val(vb)), .v = vd, .k = 1, .want = .gone, .body = &.{ set(vc, val(vd)), sub(vc, num(2), .gone), sub(vc, num(1), .kept) } } },
    } },
    .{ .name = "trimming both ends", .types = u3s, .body = &.{when(lt(num(0), val(vb)), &.{
        set(vc, val(vb)),
        sub(vc, num(1), .gone),
        .{ .loop = .{ .cond = le(val(vd), val(vc)), .v = vd, .k = 1, .want = .gone, .body = &.{when(coin, &.{.@"break"})} } },
        holds(le(val(vd), val(vb)), .gone),
        .{ .loop = .{ .cond = le(val(vd), val(vc)), .v = va, .k = 0, .body = &.{ when(coin, &.{.@"break"}), sub(vc, num(1), .kept) } } },
        when(le(val(vd), val(vc)), &.{ add(vc, num(1), .gone), holds(lt(val(vd), val(vc)), .gone), holds(le(val(vc), val(vb)), .gone), holds(lt(val(vc), val(vb)), .kept) }),
    })} },
    .{ .name = "an index at most the end, past it by one", .types = u3s, .body = &.{
        .{ .loop = .{ .cond = le(val(vd), val(vb)), .v = vd, .k = 1, .want = .kept, .body = &.{} } },
        holds(le(val(vd), val(vb)), .kept),
    } },
    // `x <= y - c` from `x + c <= y`.
    .{ .name = "x <= y - 1 for x < y", .types = u3s, .body = &.{when(lt(val(va), val(vb)), &.{ set(vc, val(vb)), sub(vc, num(1), .gone), holds(le(val(va), val(vc)), .gone), holds(lt(val(va), val(vc)), .kept) })} },
    .{ .name = "x <= y - 2 for x < y", .types = u3s, .body = &.{when(lt(val(va), val(vb)), &.{ set(vc, val(vb)), sub(vc, num(2), .kept), holds(le(val(va), val(vc)), .kept) })} },
    .{ .name = "x <= y -% 1 for x <= y", .types = u3s, .body = &.{when(le(val(va), val(vb)), &.{ set(vc, val(vb)), .{ .sub_wrap = .{ vc, num(1) } }, holds(le(val(va), val(vc)), .kept) })} },
    .{ .name = "x < y + 1 for x <= y", .types = u3s, .body = &.{when(le(val(va), val(vb)), &.{ set(vc, val(vb)), add(vc, num(1), .kept), holds(lt(val(va), val(vc)), .gone) })} },
    .{ .name = "x + 1 <= y + 2 for x <= y", .types = u4s, .body = &.{when(le(val(va), val(vb)), &.{ set(vc, val(vb)), add(vc, num(2), .kept), add(va, num(1), .any), holds(lt(val(va), val(vc)), .gone), add(va, num(1), .any), holds(lt(val(va), val(vc)), .kept) })} },
    .{ .name = "x + 3 <= y + 1 for x + 2 <= y", .types = u4s, .body = &.{ set(vd, val(va)), add(vd, num(2), .kept), when(le(val(vd), val(vb)), &.{ set(vc, val(vb)), add(vc, num(1), .kept), add(vd, num(1), .any), holds(le(val(vd), val(vc)), .gone) }) } },
    .{ .name = "x + 3 <= y + 1 for x + 1 <= y", .types = u4s, .body = &.{ set(vd, val(va)), add(vd, num(1), .kept), when(le(val(vd), val(vb)), &.{ set(vc, val(vb)), add(vc, num(1), .kept), add(vd, num(2), .kept), holds(le(val(vd), val(vc)), .kept) }) } },
    .{ .name = "x < y +% 1 for x <= y", .types = u3s, .body = &.{when(le(val(va), val(vb)), &.{ set(vc, val(vb)), .{ .add_wrap = .{ vc, num(1) } }, holds(lt(val(va), val(vc)), .kept) })} },
    .{ .name = "the index before, or the last", .types = u3s, .body = &.{when(lt(num(1), val(vb)), &.{
        set(vc, val(vb)),
        sub(vc, num(1), .gone),
        upTo(&.{ holds(lt(val(vc), val(vb)), .gone), set(vc, val(vd)) }),
    })} },
    .{ .name = "the index after, or the last", .types = u3s, .body = &.{when(lt(num(1), val(vb)), &.{
        set(vc, val(vb)),
        sub(vc, num(1), .gone),
        upTo(&.{ set(vc, val(vd)), add(vc, num(1), .gone) }),
        holds(lt(val(vc), val(vb)), .kept),
    })} },
    // Signed `x + d` for `x <= y - d`.
    .{ .name = "signed x + d for x <= 3 - d", .types = i3s, .body = &.{whenAll(&.{ le(num(0), val(va)), le(num(0), val(vb)) }, &.{ set(vc, num(3)), sub(vc, val(vb), .gone), when(le(val(va), val(vc)), &.{ add(va, val(vb), .gone), add(va, num(1), .kept) }) })} },
    .{ .name = "signed x + d for x <= y - d, any sign", .types = i3s, .body = &.{ set(vc, num(3)), sub(vc, val(vb), .kept), when(le(val(va), val(vc)), &.{add(va, val(vb), .any)}) } },
    .{ .name = "signed x + d for x >= y - d", .types = i3s, .body = &.{ set(vc, num(3)), sub(vc, val(vb), .kept), when(le(val(vc), val(va)), &.{add(va, val(vb), .kept)}) } },
    .{ .name = "signed x + d for x >= -4 - d", .types = i3s, .body = &.{ set(vc, num(-4)), sub(vc, val(vb), .kept), whenAll(&.{ le(val(vc), val(va)), lt(val(va), num(1)) }, &.{add(va, val(vb), .gone)}) } },
    .{ .name = "signed x + d for x <= y - d, too low", .types = i3s, .body = &.{ set(vc, num(-1)), sub(vc, val(vb), .any), when(le(val(va), val(vc)), &.{add(va, val(vb), .kept)}) } },
    .{ .name = "signed x + d for x != y - d", .types = i3s, .body = &.{whenAll(&.{ le(num(0), val(va)), le(num(0), val(vb)) }, &.{ set(vc, num(3)), sub(vc, val(vb), .gone), when(.{ .op = .ne, .a = val(va), .b = val(vc) }, &.{add(va, val(vb), .kept)}) })} },
    .{ .name = "signed x + e for x <= y - d", .types = i3s, .inputs = 4, .body = &.{ set(vc, num(3)), sub(vc, val(vb), .kept), whenAll(&.{ le(val(va), val(vc)), le(num(0), val(vd)), le(num(0), val(va)) }, &.{add(va, val(vd), .kept)}) } },

    // Enums, by their tags.
    .{ .name = "an enum compared twice", .types = u3s, .body = &.{when(isTag(va, 5), &.{ holds(isTag(va, 5), .gone), add(va, num(2), .gone), add(va, num(1), .kept) })} },
    .{ .name = "an enum that is another", .types = u3s, .body = &.{when(isTag(va, 5), &.{holds(notTag(va, 4), .gone)})} },
    .{ .name = "an enum that is not one", .types = u3s, .body = &.{when(notTag(va, 5), &.{ holds(notTag(va, 5), .gone), holds(notTag(va, 4), .kept) })} },
    .{ .name = "an enum that is no other of its tag type", .types = .{ .u2_, .u2_, .u2_, .u2_ }, .body = &.{whenAll(&.{ notTag(va, 0), notTag(va, 1), notTag(va, 3) }, &.{holds(isTag(va, 2), .gone)})} },
    .{ .name = "an enum that is not all others of its tag type", .types = .{ .u2_, .u2_, .u2_, .u2_ }, .body = &.{whenAll(&.{ notTag(va, 0), notTag(va, 3) }, &.{holds(isTag(va, 2), .kept)})} },
    .{ .name = "an enum compared before it changes", .types = u3s, .body = &.{when(isTag(va, 5), &.{ set(va, val(vb)), holds(isTag(va, 5), .kept) })} },
    .{ .name = "another enum", .types = u3s, .body = &.{when(isTag(va, 5), &.{holds(isTag(vb, 5), .kept)})} },
    .{ .name = "a signed enum", .types = i3s, .body = &.{when(isTag(va, -4), &.{ holds(isTag(va, -4), .gone), add(va, num(3), .gone), sub(va, num(3), .gone), sub(va, num(1), .kept) })} },
};

/// `named`, with every variable, and the slice, a field of one struct or of
/// a struct in it: each is proven, or kept, as it is of locals.
pub fn inFields(buf: *[2 * named.len]Program) []const Program {
    for (named, 0..) |p, i| for ([2]Place{ .field, .inner }, 0..) |place, k| {
        buf[2 * i + k] = p;
        buf[2 * i + k].places = @splat(place);
        buf[2 * i + k].slice = true;
        buf[2 * i + k].root = if (i % 2 == k) .param else .own;
    };
    return buf;
}

/// `fields`, through each kind of pointer.
pub fn fieldsOf(comptime root: @FieldType(Program, "root")) [fields.len]Program {
    var all = fields;
    for (&all) |*p| p.root = root;
    return all;
}

const in_t: [4]Place = @splat(.field);
const in_in: [4]Place = @splat(.inner);
const in_opt: [4]Place = @splat(.payload);

fn poke(how: @FieldType(@FieldType(Stmt, "poke"), "0"), v: u8, e: Expr) Stmt {
    return .{ .poke = .{ how, v, e } };
}

/// What ends what is known of a field, and what does not.
pub const fields = [_]Program{
    .{ .name = "another field stored", .types = u3s, .places = in_t, .inputs = 3, .body = &.{when(lt(val(va), val(vb)), &.{ set(vc, num(0)), add(va, num(1), .gone), holds(le(val(va), val(vb)), .gone) })} },
    .{ .name = "the field stored", .types = u3s, .places = in_t, .inputs = 3, .body = &.{when(lt(val(va), val(vb)), &.{ set(vb, val(vc)), holds(lt(val(va), val(vb)), .kept) })} },
    .{ .name = "stored through another pointer", .types = u3s, .places = in_t, .inputs = 3, .body = &.{when(lt(val(va), val(vb)), &.{ poke(.alias, va, val(vc)), add(va, num(1), .kept) })} },
    .{ .name = "stored by a call", .types = u3s, .places = in_t, .inputs = 3, .body = &.{when(lt(val(va), val(vb)), &.{ poke(.call, va, val(vc)), add(va, num(1), .kept) })} },
    .{ .name = "stored with the struct", .types = u3s, .places = in_t, .inputs = 3, .body = &.{when(lt(val(va), val(vb)), &.{ poke(.whole, va, val(vc)), add(va, num(1), .kept) })} },
    .{ .name = "stored with the struct it is in", .types = u3s, .places = in_in, .inputs = 3, .body = &.{when(lt(val(va), val(vb)), &.{ poke(.whole, va, val(vc)), add(va, num(1), .kept) })} },
    .{ .name = "stored with the struct around it", .types = u3s, .places = .{ .inner, .inner, .inner, .field }, .inputs = 3, .body = &.{.{ .when = .{ lt(val(va), val(vb)), &.{ poke(.whole, vd, num(1)), poke(.whole, va, val(vc)), add(va, num(1), .kept) }, &.{} } }} },
    .{ .name = "a field of a payload next to it stored", .types = u3s, .places = in_opt, .inputs = 3, .body = &.{ set(va, num(1)), set(vb, num(2)), holds(lt(val(va), num(2)), .any), set(vc, num(1)), holds(lt(val(vb), num(2)), .kept) } },
    .{ .name = "another field of the payload checked", .types = u3s, .places = in_opt, .inputs = 3, .body = &.{when(lt(val(va), num(2)), &.{holds(lt(val(vb), num(2)), .kept)})} },
    .{ .name = "stored with the payload it is in", .types = u3s, .places = in_opt, .inputs = 3, .body = &.{when(lt(val(va), val(vb)), &.{ poke(.whole, va, val(vc)), add(va, num(1), .kept) })} },
    .{ .name = "a struct next to it stored", .types = u3s, .places = .{ .field, .field, .inner, .inner }, .inputs = 3, .body = &.{when(lt(val(va), val(vb)), &.{ poke(.whole, vc, num(0)), add(va, num(1), .gone) })} },
    .{ .name = "stored back by the other pointer", .types = u3s, .places = in_t, .inputs = 3, .body = &.{ set(va, num(0)), poke(.alias, va, val(vc)), set(vb, num(0)), add(va, num(1), .kept) } },
    .{ .name = "stored through another pointer on one path", .types = u3s, .places = in_t, .body = &.{when(lt(val(va), val(vb)), &.{ when(coin, &.{poke(.alias, va, num(7))}), add(va, num(1), .kept) })} },
    .{ .name = "stored through another pointer on a path that returns", .types = u3s, .places = in_t, .body = &.{when(lt(val(va), val(vb)), &.{ when(coin, &.{ poke(.alias, va, num(7)), .@"return" }), add(va, num(1), .gone) })} },
    .{ .name = "a value stored through another pointer on a path that returns", .types = u3s, .places = in_t, .body = &.{ set(va, num(2)), when(coin, &.{ poke(.alias, va, num(7)), .@"return" }), add(va, num(1), .gone) } },
    .{ .name = "a value changed before another field stored on one path", .types = u3s, .places = in_t, .inputs = 3, .body = &.{ set(va, num(0)), poke(.alias, va, val(vc)), when(coin, &.{set(vb, num(0))}), add(va, num(1), .kept) } },
    .{ .name = "an end a loop moves through another pointer", .types = u3s, .places = in_t, .body = &.{
        .{ .loop = .{ .cond = lt(val(vd), val(vb)), .v = vd, .k = 1, .body = &.{when(coin, &.{poke(.alias, vb, .{ .div = .{ vb, 2 } })})} } },
        holds(le(val(vd), val(vb)), .kept),
    } },
    .{ .name = "a local's end a loop moves through another pointer", .types = u3s, .places = .{ .field, .field, .field, .local }, .body = &.{
        .{ .loop = .{ .cond = lt(val(vd), val(vb)), .v = vd, .k = 1, .body = &.{when(coin, &.{poke(.alias, vb, .{ .div = .{ vb, 2 } })})} } },
        holds(le(val(vd), val(vb)), .kept),
    } },
    .{ .name = "a bound left behind by a loop that then stores another field", .types = u3s, .places = .{ .field, .field, .field, .local }, .body = &.{when(lt(val(va), val(vb)), &.{
        .{ .loop = .{ .cond = lt(num(0), num(1)), .v = vd, .k = 0, .body = &.{ when(coin, &.{.@"break"}), poke(.alias, va, num(7)), set(vc, num(0)) } } },
        add(va, num(1), .kept),
    })} },
    .{ .name = "a bound changed on the way out of a loop past a failure", .types = u3s, .places = .{ .field, .field, .field, .local }, .body = &.{when(lt(val(va), val(vb)), &.{
        .{ .loop = .{ .cond = lt(num(0), num(1)), .v = vd, .k = 0, .body = &.{ when(coin, &.{ poke(.alias, va, num(7)), when(coin, &.{.@"break"}), holds(lt(num(1), num(0)), .any) }), when(coin, &.{.@"break"}) } } },
        add(va, num(1), .kept),
    })} },
    .{ .name = "a field in a wider type", .types = .{ .u3_, .u3_, .u4_, .u3_ }, .places = in_t, .body = &.{ poke(.alias, va, val(vb)), set(vc, val(va)), add(vc, num(8), .gone), add(vc, num(1), .kept) } },
    .{ .name = "stored as another type", .types = u3s, .places = in_t, .inputs = 3, .body = &.{ poke(.cast, va, val(vc)), holds(lt(val(va), num(4)), .kept) } },
    .{ .name = "a field changed before the block that stores it", .types = u3s, .places = in_t, .body = &.{ set(vc, num(2)), poke(.alias, vc, val(va)), .{ .when = .{ coin, &.{}, &.{set(vc, num(3))} } }, add(vc, num(4), .kept) } },
    .{ .name = "a field changed with the struct before the block that stores it", .types = u3s, .places = in_t, .body = &.{ set(vc, num(2)), poke(.whole, vc, val(va)), .{ .when = .{ coin, &.{}, &.{set(vc, num(3))} } }, add(vc, num(4), .kept) } },
    .{ .name = "a bound a call in a loop changes", .types = u3s, .places = .{ .field, .field, .field, .local }, .body = &.{when(lt(val(va), val(vb)), &.{upTo(&.{ holds(lt(val(va), num(7)), .kept), poke(.call, va, num(7)) })})} },
    .{ .name = "a bound changed on the way past a failure", .types = u3s, .places = .{ .field, .field, .field, .local }, .body = &.{when(lt(val(va), val(vb)), &.{upTo(&.{
        holds(lt(val(va), num(7)), .kept),
        when(coin, &.{ poke(.alias, va, num(7)), when(coin, &.{.@"continue"}), holds(lt(num(1), num(0)), .any) }),
    })})} },
    .{ .name = "either value of a field", .types = u3s, .places = in_t, .body = &.{ .{ .when = .{ coin, &.{set(vc, num(2))}, &.{set(vc, num(3))} } }, add(vc, num(4), .gone), add(vc, num(1), .kept) } },
    .{ .name = "a field stored on both paths, on one through another pointer", .types = u3s, .places = in_t, .body = &.{ .{ .when = .{ coin, &.{ set(vc, num(2)), poke(.alias, vc, val(va)) }, &.{set(vc, num(3))} } }, add(vc, num(4), .kept) } },
    .{ .name = "a field stored after a path that changed it another way", .types = u3s, .places = in_t, .body = &.{ set(vc, num(2)), .{ .when = .{ coin, &.{poke(.alias, vc, val(va))}, &.{set(vc, num(3))} } }, add(vc, num(4), .kept) } },
    .{ .name = "a field stored after a path that stored the struct", .types = u3s, .places = in_t, .body = &.{ set(vc, num(2)), .{ .when = .{ coin, &.{poke(.whole, vc, val(va))}, &.{set(vc, num(3))} } }, add(vc, num(4), .kept) } },
    .{ .name = "a count in a loop that stores the other pointer's", .types = u3s, .places = in_t, .body = &.{.{ .loop = .{ .cond = lt(val(vd), val(vb)), .v = vd, .k = 1, .want = .kept, .body = &.{ add(vc, num(1), .kept), poke(.alias, vd, val(va)) } } }} },
    .{ .name = "a bound a loop changes at its end", .types = u3s, .places = in_t, .body = &.{when(lt(val(va), val(vb)), &.{.{ .loop = .{ .cond = lt(val(vd), num(3)), .v = vd, .k = 1, .body = &.{ holds(lt(val(va), val(vb)), .kept), poke(.alias, va, num(7)), set(vd, num(1)) } } }})} },
    .{ .name = "a bound a loop changes with the struct", .types = u3s, .places = .{ .field, .field, .field, .local }, .body = &.{when(lt(val(va), val(vb)), &.{upTo(&.{ holds(lt(val(va), num(7)), .kept), poke(.whole, va, num(7)) })})} },
    .{ .name = "a bound a loop keeps", .types = u3s, .places = in_t, .body = &.{when(lt(val(va), val(vb)), &.{upTo(&.{ holds(lt(val(va), val(vb)), .gone), set(vc, num(1)) })})} },
    .{ .name = "a bound left behind by a loop", .types = u3s, .places = .{ .field, .field, .field, .local }, .body = &.{when(lt(val(va), val(vb)), &.{
        .{ .loop = .{ .cond = lt(num(0), num(1)), .v = vd, .k = 0, .body = &.{ when(coin, &.{.@"break"}), poke(.alias, va, num(7)) } } },
        add(va, num(1), .kept),
    })} },
    .{ .name = "a slice cut", .types = @splat(.word), .slice = true, .places = in_t, .inputs = 1, .body = &.{when(lt(val(va), .len), &.{ .{ .at = .{ val(va), .gone } }, .{ .cut = 2 }, .{ .at = .{ val(va), .kept } }, .{ .at = .{ val(va), .gone } } })} },
    .{ .name = "an index below the length stored", .types = @splat(.word), .slice = true, .places = in_t, .inputs = 1, .body = &.{ .{ .cut = 2 }, when(lt(val(va), .len), &.{.{ .at = .{ val(va), .gone } }}) } },
    .{ .name = "a tokenizer", .types = @splat(.word), .slice = true, .places = in_t, .inputs = 1, .body = &.{
        .{ .loop = .{ .cond = lt(val(vc), .len), .v = vc, .k = 1, .want = .gone, .body = &.{ .{ .at = .{ val(vc), .gone } }, when(coin, &.{add(vb, num(1), .gone)}), when(coin, &.{ add(vc, num(1), .gone), .@"return" }) } } },
        holds(le(val(vc), .len), .any),
    } },
    .{ .name = "an overflow checked on one path", .types = u3s, .places = in_t, .body = &.{
        set(vc, val(va)),                               .{ .over = .{ .sub, vc, val(vb) } },
        when(coin, &.{holds(.{ .op = .fits }, .kept)}), holds(le(val(vc), val(va)), .kept),
    } },
    .{ .name = "an overflow checked at once", .types = u3s, .places = in_t, .body = &.{
        set(vc, val(va)),                   .{ .over = .{ .sub, vc, val(vb) } }, holds(.{ .op = .fits }, .kept),
        holds(le(val(vc), val(va)), .gone),
    } },
    // Another struct each time: what holds of one says nothing of the next.
    .{ .name = "another struct", .types = u3s, .places = @splat(.node), .body = &.{ .{ .via = &.{ set(va, num(7)), holds(lt(num(6), val(va)), .gone) } }, .turn, .{ .via = &.{holds(lt(num(6), val(va)), .kept)} } } },
    .{ .name = "another struct each iteration", .types = u3s, .places = .{ .node, .node, .node, .local }, .body = &.{
        .{ .loop = .{ .cond = lt(val(vd), num(5)), .v = vd, .k = 1, .want = .gone, .body = &.{ .{ .via = &.{ holds(lt(val(va), num(2)), .kept), set(va, num(0)), add(va, num(1), .gone), holds(lt(val(va), num(2)), .gone) } }, .turn } } },
    } },
};

/// Makes programs shaped like what the rules reason about: variables that
/// start at an input or a constant, conditions between them, and loops
/// whose bodies step some of them on some paths.
// ast-grep-ignore: public-struct-field-default -- generator state: `program` sets it
pub const Random = struct {
    r: std.Random,
    arena: Allocator,
    types: [4]Int = undefined,
    sites: usize = 0,
    /// Open `for` loops, and loops.
    fors: u32 = 0,
    loops: u32 = 0,
    overs: u32 = 0,
    places: [4]Place = @splat(.local),
    slice: bool = false,
    root: @FieldType(Program, "root") = .any,

    pub fn program(g: *Random) Allocator.Error!Program {
        const ints = [_]Int{ .u3_, .u3_, .u3_, .u2_, .u4_, .i3_, .i4_, .word, .word, .i64_ };
        const main = ints[g.r.uintLessThan(usize, ints.len)];
        for (&g.types) |*t| t.* = if (g.r.uintLessThan(u8, 3) != 0) main else ints[g.r.uintLessThan(usize, ints.len)];
        g.sites = 0;
        g.fors = 0;
        g.loops = 0;
        g.overs = 0;
        g.places = @splat(.local);
        g.slice = false;
        g.root = g.r.enumValue(@FieldType(Program, "root"));
        switch (g.r.uintLessThan(u8, 4)) {
            0, 1 => {},
            2 => {
                g.slice = g.r.boolean();
                for (&g.places) |*x| x.* = ([_]Place{ .field, .field, .field, .inner, .payload, .local })[g.r.uintLessThan(usize, 6)];
            },
            else => {
                // One of two structs, picked anew here and in a loop.
                g.places = .{ .node, .node, .node, .local };
                const first = try g.via();
                g.loops += 1;
                const each = try g.via();
                g.loops -= 1;
                return .{ .types = g.types, .places = g.places, .root = g.root, .body = try g.list(&.{
                    first, .turn, .{ .loop = .{ .cond = coin, .v = 3, .k = 0, .body = try g.list(&.{ each, .turn }) } }, try g.via(),
                }) };
            },
        }
        // An idiom picks other types.
        const body = if (g.r.boolean()) try g.idiom() else try g.stmts(3 + g.r.uintLessThan(usize, 5), 0);
        return .{ .types = g.types, .places = g.places, .slice = g.slice, .root = g.root, .body = body };
    }

    fn via(g: *Random) Allocator.Error!Stmt {
        const body = try g.stmts(2 + g.r.uintLessThan(usize, 3), 1);
        return .{ .via = if (jumps(body)) body[0 .. body.len - 1] else body };
    }

    /// Whether nothing may follow `body`.
    fn jumps(body: []const Stmt) bool {
        return body.len != 0 and switch (body[body.len - 1]) {
            .@"continue", .@"break", .@"return" => true,
            else => false,
        };
    }

    fn few(g: *Random) i128 {
        return g.r.intRangeAtMost(i128, 0, 2);
    }

    fn list(g: *Random, items: []const Stmt) Allocator.Error![]const Stmt {
        return g.arena.dupe(Stmt, items);
    }

    fn order(g: *Random, a: u8, b: u8) Cond {
        return .{ .op = if (g.r.uintLessThan(u8, 3) == 0) .le else .lt, .a = if (g.r.uintLessThan(u8, 6) == 0) .{ .plus = .{ a, 1 } } else .{ .v = a }, .b = if (g.r.uintLessThan(u8, 4) == 0) .{ .plus = .{ b, 1 } } else .{ .v = b } };
    }

    /// The shapes the rules are for, often slightly wrong: another step,
    /// start, order or operand.
    fn idiom(g: *Random) Allocator.Error![]const Stmt {
        const all = [_]Int{ .u3_, .u3_, .u2_, .u4_, .word };
        const t = all[g.r.uintLessThan(usize, all.len)];
        g.types = @splat(t);
        if (g.r.uintLessThan(u8, 4) == 0) g.types[2] = all[g.r.uintLessThan(usize, all.len)];
        const same = std.meta.eql(g.types[2], t);
        g.sites = 8;
        var more = try g.stmts(g.r.uintLessThan(usize, 3), 2);
        // Statements follow it.
        if (jumps(more)) more = more[0 .. more.len - 1];
        switch (g.r.uintLessThan(u8, 8)) {
            // A count (c) and an index (d), up to b.
            0 => {
                const start = g.few();
                const other: Stmt = switch (g.r.uintLessThan(u8, 5)) {
                    0 => .{ .add = .{ 2, .{ .k = 1 }, .any } },
                    1 => .{ .set = .{ 2, .{ .k = g.few() } } },
                    2 => .@"continue",
                    3 => .{ .add_wrap = .{ 2, .{ .k = 1 } } },
                    else => .{ .set = .{ 3, .{ .v = 3 } } },
                };
                return g.list(&.{
                    .{ .set = .{ 2, .{ .k = start } } },
                    .{ .set = .{ 3, .{ .k = @divTrunc(start + g.few(), 2) } } },
                    .{ .loop = .{
                        .cond = g.order(3, 1),
                        .v = 3,
                        .k = @min(1 + @divTrunc(g.few(), 2), t.max()),
                        .wrap = g.r.boolean(),
                        .body = try std.mem.concat(g.arena, Stmt, &.{ &.{
                            .{ .when = .{ coin, try g.list(&.{ .{ .at = .{ .{ .v = 2 }, .any } }, .{ .add = .{ 2, .{ .k = @min(1 + @divTrunc(g.few(), 2), g.types[2].max()) }, .any } } }), try g.list(&.{other}) } },
                        }, more }),
                    } },
                    .{ .add = .{ 2, .{ .k = 1 }, .any } },
                });
            },
            // A count (c) over a slice, and a sum (d) of terms up to 3.
            1 => return g.list(&.{
                .{ .assert = .{ .{ .op = .le, .a = .len, .b = if (t.bits == 64) .{ .v = 1 } else .{ .k = 1 + g.few() } }, .any } },
                .{ .set = .{ 2, .{ .k = @divTrunc(g.few(), 2) } } },
                .{ .set = .{ 3, .{ .k = 0 } } },
                .{ .each = try std.mem.concat(g.arena, Stmt, &.{ &.{
                    .{ .when = .{ coin, try g.list(&.{ .{ .at = .{ .{ .v = 2 }, .any } }, .{ .add = .{ 2, .{ .k = 1 }, .any } } }), &.{} } },
                    .{ .add = .{ 3, .{ .mask = .{ 0, @min(1 + g.few(), t.max()) } }, .any } },
                }, more }) },
                .{ .add = .{ 2, .{ .k = 1 }, .any } },
            }),
            // a < b, b <= c, c <= d in some order, with offsets.
            2 => {
                const last: u8 = if (g.r.boolean() and same) 2 else 1;
                return g.list(&.{
                    if (same) .{ .set = .{ 2, .{ .plus = .{ 0, 1 } } } } else .{ .set = .{ 3, .{ .v = 1 } } },
                    .{ .set = .{ 3, .{ .rem = .{ 1, 3 } } } },
                    .{ .when = .{ g.order(0, 3), try std.mem.concat(g.arena, Stmt, &.{ more, &.{
                        .{ .when = .{ g.order(3, last), try std.mem.concat(g.arena, Stmt, &.{ more, &.{
                            .{ .assert = .{ g.order(0, last), .any } },
                            .{ .add = .{ 0, .{ .k = @min(1 + g.few(), t.max()) }, .any } },
                            .{ .sub = .{ 1, .{ .v = 0 }, .any } },
                        } }), &.{} } },
                    } }), &.{} } },
                });
            },
            // c = b - a, and a + d where d may be up to c, or c / k.
            3 => {
                const by: Expr = if (same and g.r.boolean()) .{ .div = .{ 2, 1 + g.few() } } else .{ .v = if (same) 2 else 3 };
                if (!same) return more;
                return g.list(&.{
                    .{ .set = .{ 2, .{ .v = 1 } } },
                    .{ .set = .{ 3, .{ .mask = .{ 1, 3 } } } },
                    if (g.r.boolean()) .{ .sub = .{ 2, .{ .v = 0 }, .any } } else .{ .sub_wrap = .{ 2, .{ .v = 0 } } },
                    .{ .when = .{ if (g.r.boolean()) g.order(3, 2) else g.order(0, 1), try g.list(&.{
                        if (g.r.boolean()) .{ .set = .{ 2, by } } else .{ .set = .{ 2, .{ .v = 3 } } },
                        .{ .add = .{ 0, .{ .v = 2 }, .any } },
                        .{ .assert = .{ g.order(0, 1), .any } },
                    }), &.{} } },
                });
            },
            // A binary search of s[a..b].
            4 => {
                if (!same) return more;
                return g.list(&.{
                    if (t.bits == 64) .{ .set = .{ 1, .len } } else .{ .assert = .{ .{ .op = .le, .a = .{ .v = 1 }, .b = .len }, .any } },
                    if (g.r.boolean()) .{ .set = .{ 0, .{ .k = 0 } } } else .{ .set = .{ 3, .{ .k = 0 } } },
                    .{ .loop = .{ .cond = g.order(0, 1), .v = 3, .k = 0, .body = try g.list(&.{
                        .{ .set = .{ 2, .{ .v = 1 } } },
                        .{ .sub = .{ 2, .{ .v = 0 }, .any } },
                        .{ .set = .{ 2, .{ .div = .{ 2, @min(1 + g.few(), t.max()) } } } },
                        .{ .add = .{ 2, .{ .v = 0 }, .any } },
                        .{ .at = .{ .{ .v = 2 }, .any } },
                        .{ .when = .{ coin, try g.list(&.{ .{ .set = .{ 0, .{ .v = 2 } } }, .{ .add = .{ 0, .{ .k = 1 }, .any } } }), try g.list(&.{.{ .set = .{ 1, .{ .v = 2 } } }}) } },
                    }) } },
                    .{ .add = .{ 0, .{ .k = 1 }, .any } },
                });
            },
            // c = a - b or a + b, whether it overflowed checked somewhere,
            // and what holds where it did not.
            5 => {
                if (!same) return more;
                const op = g.r.enumValue(@FieldType(@FieldType(Stmt, "over"), "0"));
                const check: Stmt = .{ .assert = .{ .{ .op = if (g.r.uintLessThan(u8, 4) == 0) .over else .fits }, .any } };
                const then: Stmt = .{ .assert = .{ .{ .op = .le, .a = .{ .v = if (op == .sub) 2 else 0 }, .b = .{ .v = if (op == .sub) 0 else 2 } }, .any } };
                return g.list(&.{
                    .{ .set = .{ 2, .{ .v = 0 } } },
                    .{ .over = .{ op, 2, .{ .v = 1 } } },
                    if (g.r.boolean()) check else .{ .when = .{ coin, try g.list(&.{ if (g.r.boolean()) check else then, check }), &.{} } },
                    then,
                });
            },
            // c = a * k above b, so a, and with it d = a * m, is not 0 (unless
            // that wrapped).
            6 => {
                if (!same) return more;
                const by: Expr = .{ .k = @min(1 + g.few() + g.few(), t.max()) };
                return g.list(&.{
                    .{ .set = .{ 2, .{ .v = 0 } } },
                    if (g.r.uintLessThan(u8, 4) == 0) .{ .mul_wrap = .{ 2, .{ .k = @min(1 + g.few(), t.max()) } } } else .{ .mul = .{ 2, .{ .k = @min(1 + g.few(), t.max()) }, .any } },
                    .{ .set = .{ 3, .{ .v = 0 } } },
                    .{ .when = .{ g.order(1, 2), try g.list(&.{
                        if (g.r.boolean()) .{ .mul_wrap = .{ 3, by } } else .{ .mul = .{ 3, by, .any } },
                        .{ .sub = .{ 3, .{ .k = 1 }, .any } },
                    }), &.{} } },
                });
            },
            // a less a base picked by which case it is in.
            else => {
                if (!same or t.bits < 3) return more;
                const k0 = g.few();
                const k1 = g.few();
                return g.list(&.{
                    .{ .pick = .{ .v = 2, .x = 0, .cases = try g.arena.dupe(Case, &.{ .{ .lo = 1, .hi = 3, .k = k0, .pair = g.r.boolean() }, .{ .lo = 4, .hi = 4 + k1, .k = 3 + g.few() } }) } },
                    .{ .sub = .{ 0, .{ .v = 2 }, .any } },
                    .{ .assert = .{ .{ .op = .le, .a = .{ .v = 0 }, .b = .{ .k = g.few() } }, .any } },
                    .{ .add = .{ 0, .{ .k = 4 }, .any } },
                });
            },
        }
    }

    fn stmts(g: *Random, n: usize, depth: u32) Allocator.Error![]const Stmt {
        var out: std.ArrayList(Stmt) = .empty;
        for (0..n) |_| try out.append(g.arena, try g.stmt(depth));
        // More stores than the pass looks back over.
        if (g.r.uintLessThan(u8, 40) == 0) {
            const x = g.r.uintLessThan(u8, 4);
            try out.appendNTimes(g.arena, set(x, val(x)), 33);
        }
        // Nothing may follow a jump.
        if (depth != 0 and g.r.uintLessThan(u8, 6) == 0) try out.append(g.arena, if (g.loops != 0) (if (g.r.boolean()) .@"continue" else .@"break") else .@"return");
        return out.items;
    }

    fn stmt(g: *Random, depth: u32) Allocator.Error!Stmt {
        const v = g.r.uintLessThan(u8, 4);
        const t = g.types[v];
        const site = g.sites < max_sites - 2;
        while (true) switch (g.r.uintLessThan(u8, if (std.meta.eql(g.places, @splat(.local)) and !g.slice) 17 else 20)) {
            17, 18 => switch (g.places[v]) {
                .field, .inner, .payload => return .{ .poke = .{ g.r.enumValue(@FieldType(@FieldType(Stmt, "poke"), "0")), v, g.expr(t) } },
                .node => return .turn,
                .local => {},
            },
            19 => if (g.slice) return .{ .cut = g.r.intRangeAtMost(i128, 0, 4) },
            0, 1 => return .{ .set = .{ v, g.expr(t) } },
            2, 3, 4 => if (site) {
                g.sites += 1;
                return .{ .add = .{ v, if (g.r.uintLessThan(u8, 3) == 0) g.expr(t) else .{ .k = g.small(t) }, .any } };
            },
            5 => if (site) {
                g.sites += 1;
                return .{ .sub = .{ v, if (g.r.boolean()) g.expr(t) else .{ .k = g.small(t) }, .any } };
            },
            6 => switch (g.r.uintLessThan(u8, 4)) {
                0, 1 => if (site) {
                    g.sites += 1;
                    return .{ .mul = .{ v, .{ .k = g.small(t) }, .any } };
                },
                2 => return .{ .mul_wrap = .{ v, .{ .k = g.small(t) } } },
                else => {},
            },
            7 => {
                if (g.r.boolean()) return .{ .add_wrap = .{ v, .{ .k = g.small(t) } } };
                g.overs += 1;
                return .{ .over = .{ g.r.enumValue(@FieldType(@FieldType(Stmt, "over"), "0")), v, g.expr(t) } };
            },
            8, 9 => if (site) {
                g.sites += 1;
                return .{ .at = .{ if (t.signed) .{ .k = 1 } else g.expr(t), .any } };
            },
            10, 11 => if (site) {
                g.sites += 1;
                return .{ .assert = .{ g.cond(), .any } };
            },
            12, 13 => if (depth < 3) return .{ .when = .{
                if (g.r.boolean()) .{ .op = .coin } else g.cond(),
                try g.stmts(1 + g.r.uintLessThan(usize, 2), depth + 1),
                try g.stmts(g.r.uintLessThan(usize, 3), depth + 1),
            } },
            14, 15 => if (site and depth < 2) {
                g.sites += 1;
                g.loops += 1;
                defer g.loops -= 1;
                const w = g.r.uintLessThan(u8, 5) == 0;
                // `while (true)`, left by a `break` alone.
                if (g.r.uintLessThan(u8, 4) == 0) {
                    const first = try g.stmts(g.r.uintLessThan(usize, 2), 2);
                    const rest = try g.stmts(1 + g.r.uintLessThan(usize, 3), depth + 1);
                    const leave: Stmt = .{ .when = .{ if (g.r.boolean()) coin else g.cond(), try g.list(&.{.@"break"}), &.{} } };
                    return .{ .loop = .{ .cond = lt(num(0), num(1)), .v = v, .k = 0, .body = try std.mem.concat(g.arena, Stmt, &.{ if (jumps(first)) first[0 .. first.len - 1] else first, &.{leave}, rest }) } };
                }
                return .{ .loop = .{
                    .cond = if (g.r.uintLessThan(u8, 3) != 0) .{ .op = .lt, .a = .{ .v = v }, .b = g.expr(t) } else g.cond(),
                    .v = v,
                    .k = g.small(t),
                    .wrap = w,
                    .body = try g.stmts(1 + g.r.uintLessThan(usize, 3), depth + 1),
                } };
            },
            else => if (depth < 2) {
                g.loops += 1;
                g.fors += 1;
                defer g.loops -= 1;
                defer g.fors -= 1;
                return .{ .each = try g.stmts(1 + g.r.uintLessThan(usize, 3), depth + 1) };
            },
        };
    }

    fn small(g: *Random, t: Int) i128 {
        return @min(1 + g.r.uintLessThan(u8, 2), t.max());
    }

    /// A value that type `t` holds. (The lengths and the index are words.)
    fn expr(g: *Random, t: Int) Expr {
        while (true) switch (g.r.uintLessThan(u8, 15)) {
            0, 1 => return if (t.bits == 64 and g.r.uintLessThan(u8, 4) == 0) .{ .k = t.max() - g.few() } else .{ .k = g.r.intRangeAtMost(i128, @max(t.min(), -8), @min(t.max(), 7)) },
            2, 3, 4, 5, 6 => {
                const v = g.r.uintLessThan(u8, 4);
                if (t.holds(g.types[v])) return .{ .v = v };
            },
            7, 8 => if (t.bits == 64 and !t.signed) return if (g.fors != 0 and g.r.boolean()) .index else .len,
            9, 10, 11, 12 => |k| {
                const v = g.r.uintLessThan(u8, 4);
                const o = g.types[v];
                if (!t.holds(o)) continue;
                const by = 1 + g.r.uintLessThan(u8, 3);
                if (by > o.max()) continue;
                return switch (k) {
                    9 => .{ .plus = .{ v, by } },
                    10 => if (o.signed) continue else .{ .mask = .{ v, by } },
                    11 => .{ .div = .{ v, by } },
                    else => .{ .rem = .{ v, by } },
                };
            },
            13 => {
                const v = g.r.uintLessThan(u8, 4);
                const x: Expr = .{ .bits = .{ g.r.enumValue(@FieldType(@FieldType(Expr, "bits"), "0")), v } };
                if (t.max() >= g.types[v].bits and (t.bits == 64 or g.types[v].bits != 64)) return x;
            },
            else => {
                const v = g.r.uintLessThan(u8, 4);
                const w = g.r.uintLessThan(u8, 4);
                if (v != w and std.meta.eql(g.types[v], g.types[w]) and t.holds(g.types[v])) return .{ .min = .{ v, w } };
            },
        };
    }

    fn cond(g: *Random) Cond {
        const v = g.r.uintLessThan(u8, 4);
        const t = g.types[v];
        if (g.overs != 0 and g.r.uintLessThan(u8, 3) == 0) return .{ .op = if (g.r.boolean()) .over else .fits };
        if (t.bits != 64 and g.r.uintLessThan(u8, 6) == 0) return .{ .op = if (g.r.boolean()) .eq else .ne, .a = val(v), .b = num(g.r.intRangeAtMost(i128, t.min(), t.max())), .tags = true };
        const c: Cond = .{ .op = switch (g.r.uintLessThan(u8, 7)) {
            0, 1, 2 => .lt,
            3, 4 => .le,
            5 => .eq,
            else => .ne,
        }, .a = .{ .v = v }, .b = g.expr(g.types[v]) };
        return if (g.r.boolean()) c else .{ .op = c.op, .a = c.b, .b = c.a };
    }
};
