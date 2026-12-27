//! exit: 0
//! stderr: "42 7 9 11 1.5 13\n"
const std = @import("std");

// The first field or element of a global is exported at the global's own
// address, as `@export(&counter.raw, ...)` of a `std.atomic.Value`.
const Inner = extern struct { q: [2]u16 };
const Outer = extern struct { a: Inner, b: u32 };
const Num = extern union { int: u32, float: f32 };

var counter: std.atomic.Value(u64) = .init(41);
var outer: Outer = .{ .a = .{ .q = .{ 6, 8 } }, .b = 2 };
var list = [_]u32{ 8, 10 };
const fixed: Outer = .{ .a = .{ .q = .{ 11, 12 } }, .b = 2 };
var num: Num = .{ .int = @bitCast(@as(f32, 1.5)) };

comptime {
    @export(&counter.raw, .{ .name = "x_counter" });
    @export(&outer.a.q[0], .{ .name = "x_nested" });
    @export(&list[0], .{ .name = "x_elem" });
    @export(&fixed.a.q, .{ .name = "x_const" });
    @export(&num.float, .{ .name = "x_union" });
    @export(&(&Outer{ .a = .{ .q = .{ 13, 14 } }, .b = 2 }).a, .{ .name = "x_unnamed" });
}

extern var x_counter: u64;
extern var x_nested: u16;
extern var x_elem: u32;
extern const x_const: [2]u16;
extern var x_union: f32;
extern const x_unnamed: Inner;

pub fn main() void {
    // The symbol is the global, not a copy of it.
    x_counter += 1;
    x_nested += 1;
    x_elem += 1;
    std.debug.print("{d} {d} {d} {d} {d} {d}\n", .{
        counter.load(.monotonic), outer.a.q[0], list[0], x_const[0], x_union, x_unnamed.q[0],
    });
}
