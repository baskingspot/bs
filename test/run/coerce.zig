//! exit: 0
//! stdout: "4\nabcd\n7\n9\n0\nB\n3\n10\n3\n6\n8\n14\n44\n5\n"
//! targets: x86_64-linux
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

const E = enum { A, B };
const S = struct { data: [4]u8, f: *const fn () u32 };

fn seven() u32 {
    return 7;
}

fn first(p: *align(1) const u32) u32 {
    return p.*;
}

fn name(comptime e: E) [*:0]const u8 {
    return @tagName(e);
}

fn main() callconv(.c) noreturn {
    var byte: u8 = 4;
    // `*T` to `*[1]T`, arrays too (`*[1]u8` to `*[1][1]u8`), and `[N:0]T`
    // to `[N]T`.
    const one: *[1]u8 = &byte;
    const nested: *[1][1]u8 = one;
    rt.printInt(nested[0][0]);
    var s: S = .{ .data = "abcd".*, .f = seven };
    _ = &s;
    rt.print(&s.data);
    rt.print("\n");
    // A function body to a function pointer, optional too.
    const opt: ?*const fn () u32 = seven;
    rt.printInt(s.f() + opt.?() - 7);
    // A pointer whose alignment decreases.
    var x: u32 = 9;
    rt.printInt(first(&x));
    // `&.{}` to a mutable slice and a sentinel many-pointer.
    const empty: []u8 = &.{};
    const z: [*:0]const u8 = &.{};
    rt.printInt(empty.len + z[0]);
    rt.print(name(.B)[0..1]);
    rt.print("\n");
    var c: [*c]const u8 = null;
    c = "abc";
    rt.printInt(@as(u64, @intFromBool(c != null)) + 2);
    // A comptime block's return ends a runtime inline call; arrays coerce
    // between element types of the same representation; tuples coerce
    // field by field, widening optional error sets.
    var unit: u8 = 1;
    _ = &unit;
    const t = table(4);
    rt.printInt(t[3] + unit);
    const names: [2][:0]const u8 = .{ "ab", "cde" };
    var plain: [2][]const u8 = names;
    _ = &plain;
    rt.printInt(plain[1].len);
    const p = widen(true);
    rt.printInt(@intFromBool(p[0] != null) + p[1]);
    // Assembler comments.
    const r = asm volatile (
        \\ movl $7, %%eax # a comment
        \\ addl $1, %%eax // another
        : [ret] "={eax}" (-> u32),
    );
    rt.printInt(r);
    // Integers of the same representation (`u64`, `usize`) coerce in
    // memory inside optionals, pointers, and error unions; so do
    // sentinel slices inside error unions.
    var none: ?usize = null;
    _ = &none;
    const some: ?usize = none orelse maybe(3);
    var words: [2]u64 = .{ 1, 2 };
    const ws: []usize = &words;
    const eu: anyerror!?usize = @as(anyerror!?u64, maybe(5));
    const nm: anyerror![]const u8 = nameOrFail(false);
    rt.printInt(some.? + ws[1] + (eu catch unreachable).? + (nm catch unreachable).len);
    // Initializers whose result type is optional or an error union.
    var lo: u8 = 2;
    _ = &lo;
    var opt_arr: ?[2]u8 = .{ lo, 5 };
    _ = &opt_arr;
    const empty_opt: ?Range = .{ .lo = 1 };
    rt.printInt(span(.{ .lo = lo, .hi = 9 }) + span(empty_opt) + (pairOrFail(false) catch unreachable).hi - opt_arr.?[1] + opt_arr.?[0] + 1);
    // `&.{}`, a pointer to an empty array, to a mutable or overaligned
    // `[*]T`, optional or in an error union, and to `[*c]T`: there is no
    // memory to write, as upstream (std.c.kevent's empty changelist).
    const many: [*]align(64) u32 = &.{};
    const maybe_many: ?[*]u32 = &.{};
    const many_or_err: error{Bad}![*]u32 = &.{};
    const empty_c: [*c]u32 = @as(*const [0]u32, &.{});
    rt.printInt(firstOr(&.{}, 0) + firstOr(many, 0) + @intFromBool(maybe_many != null) + @intFromBool(empty_c != null) +
        firstOr(many_or_err catch unreachable, 0) + firstOr(emptyMany(&.{}), 0) + 3);
    rt.exit(0);
}

inline fn table(comptime n: usize) [n]u8 {
    comptime {
        var out: [n]u8 = undefined;
        for (&out, 0..) |*o, i| o.* = @intCast(i * 3);
        return out;
    }
}
const Range = struct { lo: u8, hi: u8 = 20 };
fn span(r: ?Range) u8 {
    return if (r) |v| v.hi - v.lo else 0;
}
fn pairOrFail(fail: bool) error{Bad}!Range {
    if (fail) return error.Bad;
    return .{ .lo = 3 };
}
fn firstOr(p: [*]u32, n: usize) u32 {
    return if (n == 0) 0 else p[0];
}
noinline fn emptyMany(p: *const [0]u32) [*]u32 {
    return p;
}
fn maybe(x: u64) ?u64 {
    return if (x == 0) null else x;
}
fn nameOrFail(fail: bool) error{Bad}![:0]const u8 {
    return if (fail) error.Bad else "abcd";
}
fn widen(fail: bool) struct { ?error{ A, B }, u64 } {
    const narrow: struct { ?error{A}, usize } = .{ if (fail) error.A else null, 5 };
    return narrow;
}
