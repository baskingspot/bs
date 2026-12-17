//! Sealed input to function lowering. All operands travel by value. The
//! caller owns the symbolic target, which lowering doesn't need to read.

const std = @import("std");
const testing = std.testing;

pub const Width = enum(u8) {
    byte = 8,
    word = 16,
    dword = 32,

    pub fn fits(w: Width, n: u64) bool {
        return n < @as(u64, 1) << @intCast(@backingInt(w));
    }
};

pub const Arithmetic = struct { op: enum { add, sub }, rhs: u32 };

pub const Function = struct {
    result: Width,
    body: union(enum) {
        literal: u32,
        call: struct { operand: Width, arithmetic: ?Arithmetic },
    },

    /// Arithmetic precedes the implicit widening at the return boundary.
    pub fn validate(f: Function) !void {
        switch (f.body) {
            .literal => |n| if (!f.result.fits(n)) return error.OutOfRange,
            .call => |c| {
                if (c.arithmetic) |a| if (!c.operand.fits(a.rhs)) return error.OutOfRange;
                if (@backingInt(c.operand) > @backingInt(f.result)) return error.NarrowingReturn;
            },
        }
    }
};

test "return width never changes the range of a call operand" {
    const widths = [_]Width{ .byte, .word, .dword };
    const limits = [_]u64{ 255, 65535, 4294967295 };
    for (widths, limits) |operand, max| {
        try testing.expect(!operand.fits(max + 1));
        for (widths, limits) |result, ret_max| {
            var f: Function = .{ .result = result, .body = .{ .call = .{
                .operand = operand,
                .arithmetic = .{ .op = .add, .rhs = @intCast(max) },
            } } };
            if (max > ret_max) {
                try testing.expectError(error.NarrowingReturn, f.validate());
                continue;
            }
            try f.validate();
            if (max < ret_max) {
                f.body.call.arithmetic.?.rhs += 1;
                try testing.expectError(error.OutOfRange, f.validate());
            }
        }
    }
}
