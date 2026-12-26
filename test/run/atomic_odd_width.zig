//! exit: 0
//! `@atomicRmw` on integers that do not fill their memory wraps at their own
//! width, as at comptime. Upstream returns the right value but leaves a
//! carry in the memory, so its `@cmpxchgStrong` here finds another value.
const std = @import("std");
const arm = @import("builtin").cpu.arch == .aarch64;

noinline fn check(comptime T: type, comptime a: T, comptime b: T) !void {
    inline for (.{ .Add, .Sub, .Nand, .And, .Or, .Xor, .Max, .Min }) |op| {
        const want = comptime want: {
            var x = a;
            _ = @atomicRmw(T, &x, op, b, .seq_cst);
            break :want x;
        };
        var x = a;
        var operand = b;
        _ = &operand;
        if (@atomicRmw(T, &x, op, operand, .seq_cst) != a) return error.WrongOld;
        if (@atomicLoad(T, &x, .seq_cst) != want) return error.WrongNew;
        if (@cmpxchgStrong(T, &x, want, a, .seq_cst, .seq_cst) != null) return error.CarryLeft;
    }
}

const P = packed struct(u5) { a: u2, b: u3 };

pub fn main() !void {
    inline for (.{ u1, u5, i5, u8, i8, u12, i24, u33, i63 } ++ if (arm) .{ u65, i100, u128 } else .{}) |T| {
        const min = std.math.minInt(T);
        const max = std.math.maxInt(T);
        inline for (.{ min, max, max - 1 }) |a| inline for (.{ min, max, 1 & max }) |b| try check(T, a, b);
    }
    var p: P = .{ .a = 3, .b = 7 };
    _ = @atomicRmw(P, &p, .Add, .{ .a = 1, .b = 1 }, .seq_cst);
    if (@cmpxchgStrong(P, &p, .{ .a = 0, .b = 1 }, .{ .a = 0, .b = 0 }, .seq_cst, .seq_cst) != null) return error.CarryLeft;
}
