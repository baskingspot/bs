//! Sealed input to function lowering. All operands travel by value. The
//! caller owns the symbolic target, which lowering doesn't need to read.

const std = @import("std");
const testing = std.testing;

const Int = @import("types").Int;

pub const Width = enum(u8) {
    byte = 8,
    word = 16,
    dword = 32,

    pub fn integer(w: Width) Int {
        return Int.init(.unsigned, @backingInt(w)) catch unreachable;
    }
};

pub const Op = enum { add, sub };
pub const Arithmetic = struct { op: Op, rhs: u32 };
pub const Pair = struct {
    args: [2]?u32,
    widths: [2]Width,
    op: Op,

    pub fn peer(pair: Pair) Width {
        return @fromBackingInt(@max(@backingInt(pair.widths[0]), @backingInt(pair.widths[1])));
    }
};

pub const Function = struct {
    result: Width,
    body: union(enum) {
        literal: u32,
        pair: Pair,
        runtime: struct {
            source: union(enum) { parameter, call: ?u32 },
            operand: Width,
            arithmetic: ?Arithmetic,
        },
    },

    /// Arithmetic precedes the implicit widening at the return boundary.
    pub fn validate(f: Function) !void {
        switch (f.body) {
            .literal => |n| if (!f.result.integer().fits(n)) return error.OutOfRange,
            .pair => |pair| if (!pair.peer().integer().canCoerceTo(f.result.integer())) return error.NarrowingReturn,
            .runtime => |c| {
                if (c.arithmetic) |a| if (!c.operand.integer().fits(a.rhs)) return error.OutOfRange;
                if (!c.operand.integer().canCoerceTo(f.result.integer())) return error.NarrowingReturn;
            },
        }
    }
};

test "return width never changes the range of a call operand" {
    const widths = [_]Width{ .byte, .word, .dword };
    const limits = [_]u64{ 255, 65535, 4294967295 };
    for (widths, limits) |operand, max| {
        try testing.expect(!operand.integer().fits(max + 1));
        for (widths, limits) |result, ret_max| {
            var f: Function = .{ .result = result, .body = .{ .runtime = .{
                .source = .{ .call = null },
                .operand = operand,
                .arithmetic = .{ .op = .add, .rhs = @intCast(max) },
            } } };
            if (max > ret_max) {
                try testing.expectError(error.NarrowingReturn, f.validate());
                continue;
            }
            try f.validate();
            if (max < ret_max) {
                f.body.runtime.arithmetic.?.rhs += 1;
                try testing.expectError(error.OutOfRange, f.validate());
            }
        }
    }
}
