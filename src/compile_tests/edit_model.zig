//! Random edits of small programs against a model of them. `State` is a
//! program of functions, constants, variables, structs and tables of
//! function pointers in three files, each made of `Term`s that read or call
//! others. The model computes from it, with none of the compiler's code,
//! what a build after an edit must do:
//!
//! - the program's exit code, or the errors of the functions it reaches;
//! - which functions and variables the image has: those a fresh traversal
//!   from `main` finds, so that nothing the edit cut off stays;
//! - which functions are analyzed again: all that read something that
//!   changed (`Model.must`), and only those that an edit of theirs or a
//!   changed result can affect (`Model.may`), so that a build that analyzes
//!   everything again fails.
//!
//! The builds are bs's own, through the driver and its cache on disk: one
//! after an edit takes about 5 ms, so there is no model of the disk.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const linux = std.os.linux;
const testing = std.testing;

const Project = @import("Project.zig");

/// Declarations by index: `f0`, which `main` calls, then two or more of
/// each kind.
const Kind = enum { func, constant, variable, record, table };
const kinds = [_]Kind{ .func, .constant, .constant, .constant, .variable, .variable, .record, .record, .table, .func, .func, .func, .func, .func, .func };
const n_decls = kinds.len;
const n_files = 3;
const file_names = "mab";
/// What `main` passes `f0`.
const main_arg = 5;

/// What a declaration adds up. `n` of a call is the comptime argument, if
/// the callee takes one.
const Term = union(enum) {
    /// `k`, or `(k - 1 + 1)` when `long`: another text of the same value.
    lit: struct { k: u8, long: bool },
    constant: u8,
    /// `@sizeOf(S)`, and `(S{}).a`.
    size: u8,
    field: u8,
    /// `@hasDecl` of a declaration by its first name, in its first file.
    has: u8,
    /// `comptime f(k)`.
    folded: struct { f: u8, n: u8, k: u8 },
    // Only in functions, from here on.
    load: u8,
    call: struct { f: u8, n: u8 },
    /// `if (x < 200) f(x + 50) else 0`, so that functions may call
    /// themselves and each other.
    climb: struct { f: u8, n: u8 },
    /// `if (c % 2 == 0) f(x) else g(x)`: only one is analyzed.
    pick: struct { c: u8, f: u8, g: u8, n: u8 },
    /// `t[x % 2](x)`.
    indirect: u8,
    /// `S.get(x)`, a function in the struct.
    method: u8,
    /// `spawn(S.get, x)`, which calls it from a function in a struct of the
    /// generic function's own.
    spawned: u8,
};

const spawn =
    \\pub fn spawn(function: anytype, x: u8) u8 {
    \\    const Erased = struct {
    \\        fn start(y: u8) u8 {
    \\            return function(y);
    \\        }
    \\    };
    \\    return run(&Erased.start, x);
    \\}
    \\noinline fn run(start: *const fn (u8) u8, x: u8) u8 {
    \\    return start(x);
    \\}
    \\
;

// ast-grep-ignore: public-struct-field-default -- record: an edit sets what it is about
const Decl = struct {
    file: u8,
    /// Counts renames.
    name: u8 = 0,
    mode: enum { plain, @"noinline", @"inline" } = .@"noinline",
    /// Takes a comptime argument.
    generic: bool = false,
    /// Has a compile error, before or after what it refers to.
    fails: enum { no, first, last } = .no,
    terms: [4]?Term = @splat(null),
};

const State = struct {
    decls: [n_decls]Decl,
    /// Blank lines at the start of each file.
    blank: [n_files]u8,
};

/// Why a program is not one that compiles but for its `fails`.
const Invalid = error{Invalid};

const Model = struct {
    s: *const State,
    steps: u32 = 0,
    /// Constants and records being evaluated, inline functions being
    /// expanded: meeting one again is a loop.
    active: [n_decls]bool = @splat(false),
    /// Functions with code, by comptime argument, and data, that `main`
    /// reaches.
    funcs: [n_decls][3]bool = @splat(@splat(false)),
    data: [n_decls]bool = @splat(false),
    /// Structs whose `get` it reaches.
    methods: [n_decls]bool = @splat(false),

    fn step(m: *Model) Invalid!void {
        m.steps += 1;
        if (m.steps > 20_000) return error.Invalid;
    }

    fn arg(m: *const Model, f: u8, n: u8) u8 {
        return if (m.s.decls[f].generic) n else 0;
    }

    /// A constant's, a variable's, or a struct's default value `i`.
    fn value(m: *Model, d: u8, i: ?usize) Invalid!u8 {
        try m.step();
        if (m.active[d]) return error.Invalid;
        m.active[d] = true;
        defer m.active[d] = false;
        var r: u8 = 0;
        for (m.s.decls[d].terms, 0..) |t, k| if (t) |of| {
            const v = try m.term(of, null);
            if (i == null) r = r *% 3 +% v else if (i == k) return v;
        };
        return r;
    }

    fn size(m: *const Model, d: u8) u8 {
        var bytes: u8 = 0;
        var alignment: u8 = 1;
        for (m.s.decls[d].terms, field_sizes) |t, n| if (t != null) {
            bytes += n;
            alignment = @max(alignment, n);
        };
        return std.mem.alignForward(u8, bytes, alignment);
    }

    /// `x` of a function's term is its parameter, if that is known.
    fn term(m: *Model, t: Term, x: ?u8) Invalid!u8 {
        return switch (t) {
            .lit => |l| l.k,
            .constant => |d| m.value(d, null),
            .size => |d| m.size(d),
            .field => |d| {
                // The value has every field.
                for (0..4) |i| _ = try m.value(d, i);
                return m.value(d, 0);
            },
            .has => |d| @intFromBool(m.s.decls[d].name == 0 and m.s.decls[d].file == homeOf(d)),
            .folded => |c| m.call(c.f, c.n, c.k, true),
            .load => |d| if (x == null) error.Invalid else m.value(d, null),
            .call => |c| m.call(c.f, c.n, x orelse return error.Invalid, false),
            .climb => |c| if ((x orelse return error.Invalid) < 200) m.call(c.f, c.n, x.? + 50, false) else 0,
            .method, .spawned => |d| (x orelse return error.Invalid) *% 7 +% m.s.decls[d].terms[0].?.lit.k,
            .pick => |c| m.call(if (try m.value(c.c, null) % 2 == 0) c.f else c.g, c.n, x orelse return error.Invalid, false),
            .indirect => |d| m.call(tableOf(m.s, d)[(x orelse return error.Invalid) % 2], 0, x.?, false),
        };
    }

    fn call(m: *Model, f: u8, n: u8, x: u8, folded: bool) Invalid!u8 {
        try m.step();
        const d = &m.s.decls[f];
        if (folded and !m.foldable(f, 0)) return error.Invalid;
        var r = x;
        for (d.terms) |t| if (t) |of| {
            r = r *% 3 +% try m.term(of, x);
        };
        return if (d.generic) r *% 5 +% n else r;
    }

    /// Whether comptime can run `f`: it, and what it calls, loads nothing.
    /// Nor does it take a function's address, which would keep that one.
    fn foldable(m: *const Model, f: u8, depth: u8) bool {
        if (depth == 5) return true;
        if (m.s.decls[f].fails != .no) return false;
        for (m.s.decls[f].terms) |t| if (t) |of| switch (of) {
            .load, .indirect, .spawned => return false,
            .call => |c| if (!m.foldable(c.f, depth + 1)) return false,
            .climb => |c| if (!m.foldable(c.f, depth + 1)) return false,
            .pick => |c| if (!m.foldable(c.f, depth + 1) or !m.foldable(c.g, depth + 1)) return false,
            else => {},
        };
        return true;
    }

    /// Follows what code of `f` refers to, whether it runs or not.
    fn reach(m: *Model, f: u8, n: u8) Invalid!void {
        const d = &m.s.decls[f];
        if (d.mode == .@"inline") {
            if (m.active[f] or d.fails != .no) return error.Invalid;
            m.active[f] = true;
        } else if (m.funcs[f][m.arg(f, n)]) return else m.funcs[f][m.arg(f, n)] = true;
        defer if (d.mode == .@"inline") {
            m.active[f] = false;
        };
        if (d.fails == .first) return;
        // Another function starts anew: an inline one may be in both.
        var other: Model = .{ .s = m.s };
        for (d.terms) |t| if (t) |of| switch (of) {
            .call => |c| try m.reach(c.f, c.n),
            .climb => |c| try m.reach(c.f, c.n),
            .pick => |c| try m.reach(if (try other.value(c.c, null) % 2 == 0) c.f else c.g, c.n),
            .indirect => |t2| {
                m.data[t2] = true;
                for (tableOf(m.s, t2)) |g| {
                    if (m.s.decls[g].generic or m.s.decls[g].mode == .@"inline") return error.Invalid;
                    try m.reach(g, 0);
                }
            },
            .method, .spawned => |d2| m.methods[d2] = true,
            .load => |v| {
                m.data[v] = true;
                _ = try other.value(v, null);
            },
            else => _ = try other.term(of, null),
        };
    }

    /// Whether `now` must analyze `f` again after `then`: its text changed,
    /// or something it reads or expands did.
    fn must(then: *const State, now: *const State, f: u8, depth: u8) Invalid!bool {
        if (textDiffers(then, now, f)) return true;
        if (depth == 5) return false;
        var a: Model = .{ .s = then };
        var b: Model = .{ .s = now };
        for (now.decls[f].terms) |t| if (t) |of| switch (of) {
            .lit, .load, .indirect, .method, .spawned => {},
            .constant, .size, .field, .has, .folded => if (try a.term(of, null) != try b.term(of, null)) return true,
            .pick => |c| {
                const even = try b.value(c.c, null) % 2 == 0;
                if ((try a.value(c.c, null) % 2 == 0) != even) return true;
                const g = if (even) c.f else c.g;
                if (inlined(then, now, g) and try must(then, now, g, depth + 1)) return true;
            },
            .call, .climb => {
                const g = calleeOf(of);
                if (inlined(then, now, g) and try must(then, now, g, depth + 1)) return true;
            },
        };
        return false;
    }

    /// Whether `now` may analyze `f` again after `then`: also when a
    /// constant it reads has another value it does not need, when the body
    /// of a function it may expand, instantiate or run at comptime could
    /// have changed, or when the declaration before it did: AstGen's hash
    /// of a declaration has the column its cursor was left at.
    fn may(then: *const State, now: *const State, f: u8, depth: u8) Invalid!bool {
        if (try must(then, now, f, depth)) return true;
        const before = previous(now, f);
        if (before != previous(then, f) or (before != null and textDiffers(then, now, before.?))) return true;
        if (depth == 5) return false;
        var a: Model = .{ .s = then };
        var b: Model = .{ .s = now };
        for (now.decls[f].terms) |t| if (t) |of| switch (of) {
            .lit, .indirect, .constant, .has => {},
            // Another layout may have the same size.
            .size, .method, .spawned => |d| for (then.decls[d].terms, now.decls[d].terms) |x, y| {
                if ((x == null) != (y == null)) return true;
            },
            // A declaration's result has a variable's initial value.
            .load => |d| if (try a.value(d, null) != try b.value(d, null)) return true,
            .field => |d| for (0..4) |i| {
                if ((then.decls[d].terms[i] == null) != (now.decls[d].terms[i] == null)) return true;
                if (try a.value(d, i) != try b.value(d, i)) return true;
            },
            .folded => |c| if (try mayRun(then, now, c.f, depth + 1)) return true,
            .pick => |c| {
                const v = try b.value(c.c, null);
                if (try a.value(c.c, null) != v) return true;
                if (try mayExpand(then, now, if (v % 2 == 0) c.f else c.g, depth)) return true;
            },
            .call, .climb => if (try mayExpand(then, now, calleeOf(of), depth)) return true,
        };
        return false;
    }

    /// Whether `f` calls itself through another function. Which functions
    /// of such a loop are inlined is decided by the first of them
    /// analyzed, so a build may analyze them all again.
    fn inLoop(now: *const State, f: u8) bool {
        for (kinds, 0..) |kind, g| if (kind == .func and g != f and calls(now, f, @intCast(g), 0) and calls(now, @intCast(g), f, 0)) return true;
        return false;
    }

    /// Whether its callers have the body of `g`, or had it.
    fn inlined(then: *const State, now: *const State, g: u8) bool {
        return then.decls[g].mode == .@"inline" or now.decls[g].mode == .@"inline";
    }

    fn mayExpand(then: *const State, now: *const State, g: u8, depth: u8) Invalid!bool {
        for ([_]*const State{ then, now }) |s| {
            if (s.decls[g].mode != .@"noinline" or s.decls[g].generic) return may(then, now, g, depth + 1);
        }
        return false;
    }

    /// Whether running `f` at comptime may be another run: that has the
    /// bodies of all it calls.
    fn mayRun(then: *const State, now: *const State, f: u8, depth: u8) Invalid!bool {
        if (try may(then, now, f, depth)) return true;
        if (depth == 5) return false;
        for (now.decls[f].terms) |t| if (t) |of| {
            for (calleesOf(now, of)) |g| if (g != null and try mayRun(then, now, g.?, depth + 1)) return true;
        };
        return false;
    }
};

/// Whether `f` may call `g`, through others or not.
fn calls(s: *const State, f: u8, g: u8, depth: u8) bool {
    if (depth == 5) return false;
    for (s.decls[f].terms) |t| if (t) |of| {
        for (calleesOf(s, of)) |h| if (h != null and (h == g or calls(s, h.?, g, depth + 1))) return true;
    };
    return false;
}

/// The functions a term calls, or may.
fn calleesOf(s: *const State, t: Term) [2]?u8 {
    return switch (t) {
        .call, .climb => .{ calleeOf(t), null },
        .pick => |c| .{ c.f, c.g },
        .indirect => |d| .{ tableOf(s, d)[0], tableOf(s, d)[1] },
        else => .{ null, null },
    };
}

const field_sizes = [4]u8{ 1, 2, 4, 1 };

fn calleeOf(t: Term) u8 {
    return switch (t) {
        .call => |c| c.f,
        .climb => |c| c.f,
        else => unreachable,
    };
}

/// The file a declaration starts in.
fn homeOf(d: u8) u8 {
    return d % n_files;
}

/// A table's two functions: those its first two terms call.
fn tableOf(s: *const State, d: u8) [2]u8 {
    const terms = s.decls[d].terms;
    return .{ terms[0].?.call.f, terms[1].?.call.f };
}

/// The declaration before `d` in its file.
fn previous(s: *const State, d: u8) ?u8 {
    var i = d;
    while (i != 0) {
        i -= 1;
        if (s.decls[i].file == s.decls[d].file) return i;
    }
    return null;
}

/// Whether declaration `d`'s own text differs, or where it is.
fn textDiffers(then: *const State, now: *const State, d: u8) bool {
    var bufs: [2][2048]u8 = undefined;
    var texts: [2][]const u8 = undefined;
    for ([_]*const State{ then, now }, &bufs, &texts) |s, *buf, *text| {
        var w: Writer = .fixed(buf);
        w.writeByte(s.decls[d].file) catch unreachable;
        renderDecl(s, d, &w) catch unreachable;
        text.* = w.buffered();
    }
    return !std.mem.eql(u8, texts[0], texts[1]);
}

const Writer = Io.Writer;

fn renderFile(s: *const State, file: u8, w: *Writer) Writer.Error!void {
    try w.splatByteAll('\n', s.blank[file]);
    for (file_names) |c| try w.print("const {c} = @import(\"{c}.zig\");\n", .{ c, c });
    if (file == 0) try w.print("pub fn main() u8 {{\n    var x: u8 = {d};\n    _ = &x;\n    return f0(x);\n}}\n", .{main_arg});
    for (s.decls, 0..) |d, i| if (d.file == file) try renderDecl(s, @intCast(i), w);
}

fn renderDecl(s: *const State, i: u8, w: *Writer) Writer.Error!void {
    const d = &s.decls[i];
    switch (kinds[i]) {
        .constant, .variable => {
            try w.print("pub {s} ", .{if (kinds[i] == .constant) "const" else "var"});
            try writeName(s, i, w);
            try w.writeAll(": u8 = ");
            const n = for (0..5) |k| {
                if (k == 4 or d.terms[k] == null) break k;
            } else unreachable;
            for (0..n) |_| try w.writeAll("(");
            try w.writeAll("@as(u8, 0)");
            for (d.terms[0..n]) |t| {
                try w.writeAll(" *% 3 +% ");
                try renderTerm(s, i, t.?, w);
                try w.writeAll(")");
            }
            try w.writeAll(";\n");
        },
        .record => {
            try w.writeAll("pub const ");
            try writeName(s, i, w);
            try w.writeAll(" = struct {\n");
            for (d.terms, field_sizes, "abcd") |t, size, c| if (t) |of| {
                try w.print("    {c}: u{d} = ", .{ c, 8 * @as(u32, size) });
                try renderTerm(s, i, of, w);
                try w.writeAll(",\n");
            };
            try w.print("    pub noinline fn get(x: u8) u8 {{\n        return x *% 7 +% {d};\n    }}\n}};\n", .{d.terms[0].?.lit.k});
        },
        .table => {
            try w.writeAll("pub var ");
            try writeName(s, i, w);
            try w.writeAll(": [2]*const fn (u8) u8 = .{ ");
            for (tableOf(s, i), 0..) |f, k| {
                try w.writeAll(if (k == 0) "&" else ", &");
                try writeRef(s, i, f, w);
            }
            try w.writeAll(" };\n");
        },
        .func => {
            try w.print("pub {s}fn ", .{switch (d.mode) {
                .plain => "",
                .@"noinline" => "noinline ",
                .@"inline" => "inline ",
            }});
            try writeName(s, i, w);
            try w.print("({s}x: u8) u8 {{\n    var r: u8 = x;\n", .{if (d.generic) "comptime n: u8, " else ""});
            if (d.fails == .first) try w.print("    if (true) @compileError(\"f{d} fails\");\n", .{i});
            for (d.terms) |t| if (t) |of| {
                try w.writeAll("    r = r *% 3 +% ");
                try renderTerm(s, i, of, w);
                try w.writeAll(";\n");
            };
            if (d.fails == .last) try w.print("    if (true) @compileError(\"f{d} fails\");\n", .{i});
            if (d.generic) try w.writeAll("    r = r *% 5 +% n;\n");
            try w.writeAll("    return r;\n}\n");
        },
    }
}

fn writeName(s: *const State, i: u8, w: *Writer) Writer.Error!void {
    try w.print("{c}{d}", .{ @as(u8, switch (kinds[i]) {
        .func => 'f',
        .constant => 'c',
        .variable => 'v',
        .record => 'S',
        .table => 't',
    }), i });
    if (s.decls[i].name != 0) try w.print("x{d}", .{s.decls[i].name});
}

/// Names `to` in `from`: within a file, sometimes without the file.
fn writeRef(s: *const State, from: u8, to: u8, w: *Writer) Writer.Error!void {
    if (s.decls[from].file != s.decls[to].file or to % 2 == 0) try w.print("{c}.", .{file_names[s.decls[to].file]});
    try writeName(s, to, w);
}

fn renderCall(s: *const State, from: u8, f: u8, n: u8, x: []const u8, w: *Writer) Writer.Error!void {
    try writeRef(s, from, f, w);
    if (s.decls[f].generic) try w.print("({d}, {s})", .{ n, x }) else try w.print("({s})", .{x});
}

fn renderTerm(s: *const State, from: u8, t: Term, w: *Writer) Writer.Error!void {
    switch (t) {
        .lit => |l| if (l.long and l.k != 0) try w.print("({d} + 1)", .{l.k - 1}) else try w.print("{d}", .{l.k}),
        .constant, .load => |d| try writeRef(s, from, d, w),
        .size => |d| {
            try w.writeAll("@as(u8, @sizeOf(");
            try writeRef(s, from, d, w);
            try w.writeAll("))");
        },
        .field => |d| {
            try w.writeAll("(");
            try writeRef(s, from, d, w);
            try w.writeAll("{}).a");
        },
        .has => |d| {
            var fresh = s.*;
            fresh.decls[d].name = 0;
            try w.print("@as(u8, @intFromBool(@hasDecl({c}, \"", .{file_names[homeOf(d)]});
            try writeName(&fresh, d, w);
            try w.writeAll("\")))");
        },
        .folded => |c| {
            var buf: [3]u8 = undefined;
            if (kinds[from] == .func) try w.writeAll("comptime ");
            try renderCall(s, from, c.f, c.n, std.mem.print(&buf, "{d}", .{c.k}) catch unreachable, w);
        },
        .call => |c| try renderCall(s, from, c.f, c.n, "x", w),
        .climb => |c| {
            try w.writeAll("(if (x < 200) ");
            try renderCall(s, from, c.f, c.n, "x + 50", w);
            try w.writeAll(" else 0)");
        },
        .pick => |c| {
            try w.writeAll("(if (");
            try writeRef(s, from, c.c, w);
            try w.writeAll(" % 2 == 0) ");
            try renderCall(s, from, c.f, c.n, "x", w);
            try w.writeAll(" else ");
            try renderCall(s, from, c.g, c.n, "x", w);
            try w.writeAll(")");
        },
        .indirect => |d| {
            try writeRef(s, from, d, w);
            try w.writeAll("[x % 2](x)");
        },
        .method => |d| {
            try writeRef(s, from, d, w);
            try w.writeAll(".get(x)");
        },
        .spawned => |d| {
            try w.writeAll("@import(\"spawn.zig\").spawn(");
            try writeRef(s, from, d, w);
            try w.writeAll(".get, x)");
        },
    }
}

/// What a state's build must do, or `error.Invalid`.
const Expected = struct {
    /// Of the program, when no function it reaches `fails`.
    exit: u8,
    fails: bool,
    model: Model,

    fn of(s: *const State) Invalid!Expected {
        var m: Model = .{ .s = s };
        try m.reach(0, 0);
        var fails = false;
        for (m.funcs, s.decls) |by_arg, d| if (d.fails != .no) for (by_arg) |yes| {
            if (yes) fails = true;
        };
        // The defaults of a struct whose layout is needed are analyzed too.
        for (kinds, 0..) |kind, i| if (kind == .record) for (0..4) |k| {
            var each: Model = .{ .s = s };
            _ = try each.value(@intCast(i), k);
        };
        var run: Model = .{ .s = s };
        return .{ .exit = if (fails) 0 else try run.call(0, 0, main_arg, false), .fails = fails, .model = m };
    }
};

const Generator = struct {
    r: std.Random,

    fn pickOf(g: *Generator, comptime kind: Kind) u8 {
        const all = comptime all: {
            var ids: []const u8 = &.{};
            for (kinds, 0..) |k, i| if (k == kind and i != 0) {
                ids = ids ++ .{@as(u8, i)};
            };
            break :all ids[0..ids.len].*;
        };
        return all[g.r.uintLessThan(usize, all.len)];
    }

    fn lit(g: *Generator) Term {
        return .{ .lit = .{ .k = g.r.uintLessThan(u8, 8), .long = false } };
    }

    /// A table's.
    fn target(g: *Generator) Term {
        return .{ .call = .{ .f = g.pickOf(.func), .n = 0 } };
    }

    fn term(g: *Generator, in: Kind) Term {
        const n = g.r.uintLessThan(u8, 3);
        return switch (g.r.uintLessThan(u8, if (in == .func) 18 else 7)) {
            0 => g.lit(),
            1, 2 => .{ .constant = g.pickOf(.constant) },
            3 => .{ .size = g.pickOf(.record) },
            4 => .{ .field = g.pickOf(.record) },
            5 => .{ .has = 1 + g.r.uintLessThan(u8, n_decls - 1) },
            6 => .{ .folded = .{ .f = g.pickOf(.func), .n = n, .k = g.r.int(u8) } },
            7 => .{ .load = g.pickOf(.variable) },
            8, 9, 10 => .{ .call = .{ .f = g.pickOf(.func), .n = n } },
            11, 12 => .{ .climb = .{ .f = g.pickOf(.func), .n = n } },
            13, 14 => .{ .pick = .{ .c = g.pickOf(.constant), .f = g.pickOf(.func), .g = g.pickOf(.func), .n = n } },
            15 => .{ .indirect = g.pickOf(.table) },
            16 => .{ .method = g.pickOf(.record) },
            else => .{ .spawned = g.pickOf(.record) },
        };
    }

    fn state(g: *Generator) State {
        while (true) {
            var s: State = .{ .decls = undefined, .blank = @splat(0) };
            for (&s.decls, kinds, 0..) |*d, kind, i| {
                d.* = .{ .file = homeOf(@intCast(i)) };
                d.terms[0] = g.lit();
                for (d.terms[1..], 1..) |*t, k| {
                    // `f0` refers to enough that most is reached.
                    if (i != 0 and g.r.uintLessThan(usize, 4) < k) break;
                    t.* = g.term(kind);
                }
                if (kind == .table) d.terms = .{ g.target(), g.target(), null, null };
                if (kind == .func and i != 0) {
                    if (g.r.uintLessThan(u8, 3) == 0) d.mode = if (g.r.boolean()) .plain else .@"inline";
                    d.generic = g.r.uintLessThan(u8, 5) == 0;
                }
            }
            const e = Expected.of(&s) catch continue;
            // A program that reaches little tests little.
            var n: usize = 0;
            for (e.model.funcs) |by_arg| n += @intFromBool(by_arg[0]);
            if (n >= 4) return s;
        }
    }

    /// One edit of `s`, or a return of some of it to an earlier state.
    fn edit(g: *Generator, s: *State, earlier: []const State) void {
        const i = g.r.uintLessThan(u8, n_decls);
        const d = &s.decls[i];
        const k = g.r.uintLessThan(usize, 4);
        // A `fails` does not stay for long.
        for (&s.decls) |*x| if (x.fails != .no and g.r.boolean()) {
            x.fails = .no;
            return;
        };
        switch (g.r.uintLessThan(u8, 20)) {
            0, 1, 2, 3 => if (d.terms[0]) |*t| if (t.* == .lit) {
                t.lit.k = g.r.uintLessThan(u8, 8);
            },
            4, 5 => if (d.terms[0]) |*t| if (t.* == .lit) {
                t.lit.long = !t.lit.long;
            },
            6, 7, 8, 9 => if (kinds[i] == .table) {
                d.terms[k % 2] = g.target();
            } else if (k != 0 and d.terms[k - 1] != null) {
                d.terms[k] = g.term(kinds[i]);
            },
            // Terms have no gaps.
            10, 11, 12 => if (kinds[i] != .table) for (0..3) |j| {
                if (d.terms[3 - j] == null or j == 2) {
                    if (j != 2) continue;
                }
                d.terms[3 - j] = null;
                break;
            },
            13 => if (kinds[i] == .func and i != 0) {
                d.mode = g.r.enumValue(@FieldType(Decl, "mode"));
            },
            14 => s.blank[i % n_files] = g.r.uintLessThan(u8, 3),
            15 => if (i != 0) {
                d.name = g.r.uintLessThan(u8, 3);
            },
            16 => if (i != 0) {
                d.file = g.r.uintLessThan(u8, n_files);
            },
            17 => if (kinds[i] == .func and i != 0) {
                d.generic = !d.generic;
            },
            18 => if (kinds[i] == .func) {
                d.fails = if (g.r.boolean()) .first else .last;
                // What it no longer reaches must not report its own, whether
                // it named that itself or not.
                for (d.terms) |t| if (t) |of| for (calleesOf(s, of)) |f| if (f != null and g.r.boolean()) {
                    const deeper = if (s.decls[f.?].terms[1]) |x| calleesOf(s, x)[0] else null;
                    s.decls[deeper orelse f.?].fails = .last;
                };
            },
            else => {
                const from = &earlier[g.r.uintLessThan(usize, earlier.len)];
                if (g.r.boolean()) s.* = from.* else d.* = from.decls[i];
            },
        }
    }
};

/// Three edits in turn: a function loses its last term, a constant or
/// variable that the function or constant in that term reads changes, and
/// the term is back, so that the change must be found although the build
/// that had it did not need what it changes.
const Detour = struct {
    decl: u8,
    term: Term,
    read: u8,
    stage: enum { cut, change, restore },

    fn start(g: *Generator, s: *const State) ?Detour {
        const i = g.pickOf(.func);
        const t = s.decls[i].terms[lastTerm(s, i)].?;
        const d = calleesOf(s, t)[0] orelse switch (t) {
            .constant, .load => |c| c,
            else => return null,
        };
        if (lastTerm(s, i) == 0) return null;
        for (s.decls[d].terms) |x| if (x) |of| switch (of) {
            .constant, .load => |c| return .{ .decl = i, .term = t, .read = c, .stage = .cut },
            else => {},
        };
        return null;
    }

    /// Returns what is left of it.
    fn step(d: Detour, s: *State) ?Detour {
        var next = d;
        const terms = &s.decls[d.decl].terms;
        switch (d.stage) {
            .cut => {
                terms[lastTerm(s, d.decl)] = null;
                next.stage = .change;
            },
            .change => {
                const lit = &s.decls[d.read].terms[0].?.lit;
                lit.k = (lit.k + 1) % 8;
                next.stage = .restore;
            },
            .restore => {
                terms[lastTerm(s, d.decl) + 1] = d.term;
                return null;
            },
        }
        return next;
    }

    fn lastTerm(s: *const State, i: u8) usize {
        for (1..4) |k| if (s.decls[i].terms[k] == null) return k - 1;
        return 3;
    }
};

/// What the builds of a sequence did, so that a test can tell that it
/// tested something.
// ast-grep-ignore: public-struct-field-default -- record: counts from 0
const Counts = extern struct {
    builds: u32 = 0,
    replayed: u32 = 0,
    failing: u32 = 0,
    kept: u32 = 0,
    redone: u32 = 0,
    /// Of a mismatch about a declaration: which.
    decl: u32 = 0,
};

/// Builds each state after the last in a project of its own.
fn check(states: []const State, eager: bool, counts: *Counts) !void {
    var pool: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    var project: Project = undefined;
    try project.init(arena);
    defer project.deinit();
    project.quiet = true;
    try project.write("spawn.zig", spawn);
    // The state of the last build that succeeded, which is what the cache
    // has.
    var last: ?*const State = null;
    var images: [2]std.StringHashMapUnmanaged(void) = .{ .empty, .empty };
    for (states) |*s| {
        const e: Expected = try .of(s);
        for (file_names, 0..) |c, file| {
            var text: Writer.Allocating = .init(arena);
            try renderFile(s, @intCast(file), &text.writer);
            try project.write(&.{ c, '.', 'z', 'i', 'g' }, text.written());
        }
        // At the end also against a build without the last, which finds what
        // the program does not show, such as lines.
        const errors = try project.build("m.zig", .{ .verify = @intFromPtr(s) >= @intFromPtr(&states[states.len -| 2]), .eager = eager });
        counts.builds += 1;
        if (e.fails != (errors != null)) return error.WrongErrors;
        if (errors) |text| {
            counts.failing += 1;
            for (s.decls, e.model.funcs, 0..) |d, by_arg, i| {
                const reached = d.fails != .no and std.mem.findScalar(bool, &by_arg, true) != null;
                const said = std.mem.find(u8, text, try arena.print("f{d} fails", .{i})) != null;
                if (reached != said) return error.WrongErrors;
            }
            continue;
        }
        const image = &images[0];
        image.clearRetainingCapacity();
        try symbols(arena, try project.read("out"), image);
        for (s.decls, kinds, e.model.funcs, e.model.data, 0..) |d, kind, by_arg, data, i| {
            counts.decl = @intCast(i);
            var name: Writer.Allocating = .init(arena);
            try name.writer.print("{c}.", .{file_names[d.file]});
            try writeName(s, @intCast(i), &name.writer);
            switch (kind) {
                .constant => {},
                .record => {
                    try name.writer.writeAll(".get");
                    if (e.model.methods[i] != image.contains(name.written())) return error.WrongFunctions;
                },
                .variable, .table => if (data != image.contains(name.written())) return error.WrongFunctions,
                .func => if (d.generic) {
                    try name.writer.writeAll("__func_");
                    var n: usize = 0;
                    var it = image.keyIterator();
                    while (it.next()) |sym| n += @intFromBool(std.mem.startsWith(u8, sym.*, name.written()));
                    if (n != std.mem.count(bool, &by_arg, &.{true})) return error.WrongFunctions;
                } else if (by_arg[0] != image.contains(name.written())) return error.WrongFunctions,
            }
        }
        const got = try std.process.run(arena, project.threaded.io(), .{ .argv = &.{try project.at("out")} });
        if (!std.meta.eql(got.term, .{ .exited = e.exit })) return error.WrongExit;

        if (project.redone) |redone| {
            counts.replayed += 1;
            const before = &images[1];
            for (kinds, 0..) |kind, k| {
                const i: u8 = @intCast(k);
                if (kind != .func or s.decls[i].generic) continue;
                var name: Writer.Allocating = .init(arena);
                try name.writer.print("{c}.", .{file_names[s.decls[i].file]});
                try writeName(s, i, &name.writer);
                if (!before.contains(name.written()) or !image.contains(name.written())) continue;
                const again = for (redone) |r| {
                    if (std.mem.eql(u8, r, name.written())) break true;
                } else false;
                counts.decl = i;
                if (again) counts.redone += 1 else counts.kept += 1;
                if (!again and try Model.must(last.?, s, i, 0)) return error.KeptOutdated;
                if (again and !try Model.may(last.?, s, i, 0) and !Model.inLoop(s, i)) return error.RedoneForNothing;
            }
        }
        std.mem.swap(std.StringHashMapUnmanaged(void), &images[0], &images[1]);
        last = s;
    }
}

/// The names in an image's symbol table.
pub fn symbols(arena: Allocator, image: []const u8, out: *std.StringHashMapUnmanaged(void)) !void {
    const elf = std.elf;
    const header = std.mem.bytesToValue(elf.Elf64_Ehdr, image[0..@sizeOf(elf.Elf64_Ehdr)]);
    const sections = std.mem.bytesAsSlice(elf.Elf64_Shdr, image[@intCast(header.e_shoff)..][0 .. @as(usize, header.e_shnum) * @sizeOf(elf.Elf64_Shdr)]);
    for (sections) |sh| {
        if (sh.sh_type != elf.SHT_SYMTAB) continue;
        const names = image[@intCast(sections[sh.sh_link].sh_offset)..][0..@intCast(sections[sh.sh_link].sh_size)];
        for (std.mem.bytesAsSlice(elf.Elf64_Sym, image[@intCast(sh.sh_offset)..][0..@intCast(sh.sh_size)])) |sym| {
            try out.put(arena, std.mem.sliceTo(names[sym.st_name..], 0), {});
        }
    }
}

/// Whether `states` still fail as `want`.
fn failsAs(states: []const State, eager: bool, want: anyerror) bool {
    for (states) |*s| _ = Expected.of(s) catch return false;
    var counts: Counts = .{};
    check(states, eager, &counts) catch |err| return err == want;
    return false;
}

/// Leaves out states, then terms of all of them, and what else edits set,
/// while they fail the same way; returns how many states are left.
fn reduce(states: []State, eager: bool, want: anyerror) usize {
    var n = states.len;
    var i: usize = 0;
    var buf: [64]State = undefined;
    while (i < n) {
        @memcpy(buf[0..i], states[0..i]);
        @memcpy(buf[i .. n - 1], states[i + 1 .. n]);
        if (n > 1 and failsAs(buf[0 .. n - 1], eager, want)) {
            n -= 1;
            @memcpy(states[0..n], buf[0..n]);
        } else i += 1;
    }
    const plain: Decl = .{ .file = 0 };
    for (0..n_decls) |d| for (0..8) |part| {
        const all = buf[0..n];
        @memcpy(all, states[0..n]);
        for (all) |*s| {
            const x = &s.decls[d];
            switch (part) {
                0...3 => {
                    // From the last term, so that no gap is left.
                    const k = 3 - part;
                    if (kinds[d] == .table or k == 3 or x.terms[k + 1] == null) x.terms[k] = if (k == 0) x.terms[k] else null;
                },
                4 => x.name = plain.name,
                5 => x.file = homeOf(@intCast(d)),
                6 => x.fails = plain.fails,
                else => x.generic = plain.generic,
            }
        }
        if (kinds[d] == .table and part < 4) continue;
        if (failsAs(all, eager, want)) @memcpy(states[0..n], all);
    };
    return n;
}

fn sequence(seed: u64, counts: *Counts) !void {
    var rng: std.Random.DefaultPrng = .init(seed);
    var g: Generator = .{ .r = rng.random() };
    var states: [17]State = undefined;
    states[0] = g.state();
    var detour: ?Detour = null;
    for (states[1..], 1..) |*s, i| while (true) {
        s.* = states[i - 1];
        if (i == states.len - 1) break;
        if (detour == null and g.r.uintLessThan(u8, 6) == 0) detour = .start(&g, s);
        if (detour) |d| {
            detour = d.step(s);
            if (Expected.of(s)) |_| break else |_| {}
            detour = null;
            continue;
        }
        for (0..1 + g.r.uintLessThan(usize, 3) / 2) |_| g.edit(s, states[0..i]);
        if (std.meta.eql(s.*, states[i - 1])) continue;
        _ = Expected.of(s) catch continue;
        break;
    };
    // Last, only the lines of a file move, which functions of others may
    // have inlined ones of.
    for (&states[states.len - 1].decls) |*d| d.fails = .no;
    if (Expected.of(&states[states.len - 1])) |_| {} else |_| states[states.len - 1] = states[states.len - 2];
    states[states.len - 1].blank[g.r.uintLessThan(usize, n_files)] += 1;
    const eager = seed % 4 == 3;
    check(&states, eager, counts) catch |err| {
        const n = reduce(&states, eager, err);
        var last: Counts = .{};
        check(states[0..n], eager, &last) catch {}; // ziglint-ignore: Z026 -- for which declaration it is about
        print("seed {d}{s}: {t}, declaration {d}, after {d} builds:\n", .{ seed, if (eager) " (eager)" else "", err, last.decl, n });
        for (states[0..n], 0..) |*s, i| for (file_names, 0..) |c, file| {
            var text: Writer.Allocating = .init(std.heap.smp_allocator);
            defer text.deinit();
            try renderFile(s, @intCast(file), &text.writer);
            print("// build {d}: {c}.zig\n{s}", .{ i + 1, c, text.written() });
        };
        return err;
    };
}

test "random edits rebuild what they reach and no more" {
    const first_seed = 0;
    const n_seeds = 48;
    // A build takes the process's stderr, so each core has its own.
    var children: [4]struct { pid: i32, pipe: i32 } = undefined;
    for (&children, 0..) |*child, n| {
        var pipe: [2]i32 = undefined;
        if (linux.errno(linux.pipe2(&pipe, .{})) != .SUCCESS) return error.Pipe;
        child.* = .{ .pid = @intCast(linux.fork()), .pipe = pipe[0] };
        if (child.pid == 0) {
            var counts: Counts = .{};
            var seed: u64 = first_seed + n;
            while (seed < first_seed + n_seeds) : (seed += children.len) sequence(seed, &counts) catch |err| {
                print("seed {d}: {t}\n", .{ seed, err });
                linux.exit_group(1);
            };
            _ = linux.write(pipe[1], std.mem.asBytes(&counts), @sizeOf(Counts));
            linux.exit_group(0);
        }
        _ = linux.close(pipe[1]);
    }
    var failed = false;
    var total: Counts = .{};
    for (children) |child| {
        var status: i32 = undefined;
        while (linux.errno(linux.wait4(child.pid, &status, 0, null)) == .INTR) {}
        if (status != 0) failed = true;
        var counts: Counts = .{};
        _ = linux.read(child.pipe, std.mem.asBytes(&counts), @sizeOf(Counts));
        _ = linux.close(child.pipe);
        inline for (@typeInfo(Counts).@"struct".field_names) |name| @field(total, name) += @field(counts, name);
    }
    try testing.expect(!failed);
    // Most builds replayed the one before, some failed, and most functions
    // were kept.
    try testing.expect(total.replayed > total.builds / 4 * 3 and total.failing > 0);
    try testing.expect(total.kept > 3 * total.redone and total.redone > 0);
}
