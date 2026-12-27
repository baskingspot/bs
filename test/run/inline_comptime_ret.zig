//! exit: 0
//! stderr: "1 2 1 15\n100 7 200 101\n9 8 6 8\nerror.A error.B 5 77\n3 8 5\n"
const std = @import("std");

// A return in a comptime block of an inline function, as in
// `comptime y orelse return 2`, among runtime returns and code. It returns
// when the runtime code around it gets there, as the same call does at
// comptime. zig 0.17.1 always takes it, and drops what precedes it.
inline fn first(x: ?u8, comptime y: ?u8) u8 {
    const v = x orelse return 1;
    const w = comptime y orelse return 2;
    return v + w;
}

inline fn inLoop(x: u8, comptime y: ?u8) u8 {
    var i: u8 = 0;
    while (i < 5) : (i += 1) if (i == x) {
        const w = comptime y orelse return 100;
        return i + w;
    };
    return 200;
}

inline fn afterBreak(c: bool, comptime y: ?u8) u8 {
    blk: {
        if (c) break :blk;
        const w = comptime y orelse return 8;
        return w;
    }
    return 9;
}

inline fn inSwitch(x: u8, comptime y: ?u8) u8 {
    switch (x) {
        1 => return 7,
        2 => _ = comptime y orelse return 8,
        else => {},
    }
    return 9;
}

inline fn errors(x: ?u8, comptime y: ?u8) !u8 {
    const v = x orelse return error.A;
    const w = comptime y orelse return error.B;
    return v + w;
}

inline fn inType(comptime y: ?u8) usize {
    const a: [y orelse return 77]u8 = undefined;
    return a.len;
}

// Alone, it makes the call comptime-known.
inline fn alone(comptime y: ?u8) comptime_int {
    side += 3;
    return comptime (y orelse return 3);
}

inline fn nothing(x: u8, comptime y: ?u8) void {
    if (x == 1) return;
    side += 5;
    _ = comptime y orelse return;
    side += 10;
}

fn call(x: u8) u8 {
    return inLoop(x, null) +% 1;
}

var side: u32 = 0;
var none: ?u8 = null;
var some: ?u8 = 10;
var four: ?u8 = 4;
var two: u8 = 2;

pub fn main() void {
    std.debug.print("{d} {d} {d} {d}\n", .{ first(none, null), first(some, null), first(none, 5), first(some, 5) });
    std.debug.print("{d} {d} {d} {d}\n", .{ inLoop(two, null), inLoop(two, 5), inLoop(9, null), call(two) });
    std.debug.print("{d} {d} {d} {d}\n", .{ afterBreak(two == 2, null), afterBreak(two == 3, null), afterBreak(two == 3, 6), inSwitch(two, null) });
    std.debug.print("{any} {any} {any} {d}\n", .{ errors(none, null), errors(four, null), errors(four, 1), inType(null) });
    const len = alone(null);
    nothing(two, null);
    nothing(1, null);
    std.debug.print("{d} {d} {d}\n", .{ @as([len]u8, @splat(1)).len, side, comptime first(1, 4) });
    // At comptime, the evaluator and zig agree on every answer above.
    comptime {
        std.debug.assert(first(null, null) == 1 and first(1, null) == 2 and first(null, 5) == 1);
        std.debug.assert(inLoop(2, null) == 100 and inLoop(9, null) == 200 and call(2) == 101);
        std.debug.assert(afterBreak(true, null) == 9 and afterBreak(false, null) == 8 and inSwitch(1, null) == 7);
    }
}
