const std = @import("std");

/// The operations supported by both the scalar and two-word float ABIs.
pub const Op = enum {
    add,
    sub,
    mul,
    div,
    rem,
    mod,

    pub fn apply(op: Op, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
        return switch (op) {
            .add => a + b,
            .sub => a - b,
            .mul => a * b,
            .div => a / b,
            .rem => @rem(a, b),
            .mod => blk: {
                // Zig's x86 backend adjusts a nonzero remainder once, preserving -0.
                const r = @rem(a, b);
                break :blk if (r != 0 and std.math.signbit(r) != std.math.signbit(b)) r + b else r;
            },
        };
    }

    pub fn bits(op: Op, comptime F: type, a: u128, b: u128) u128 {
        const U = @Int(.unsigned, @bitSizeOf(F));
        const x: F = @bitCast(@as(U, @truncate(a)));
        const y: F = @bitCast(@as(U, @truncate(b)));
        return @as(U, @bitCast(op.apply(x, y)));
    }

    pub fn symbol(op: Op, quad: bool) []const u8 {
        return entry("__bs2_", op, quad);
    }
};

fn entry(comptime prefix: []const u8, op: anytype, quad: bool) []const u8 {
    return switch (op) {
        inline else => |tag| if (quad) prefix ++ @tagName(tag) ++ "128" else prefix ++ @tagName(tag) ++ "80",
    };
}

pub const Unary = enum {
    sqrt,
    floor,
    ceil,
    trunc,
    round,
    sin,
    cos,
    tan,
    exp,
    exp2,
    log,
    log2,
    log10,

    pub const prefix = "__bs2_unary_";

    pub fn symbol(op: Unary, quad: bool) []const u8 {
        return entry(prefix, op, quad);
    }

    /// Half-precision transcendentals widen to single before the call.
    pub fn libcall(op: Unary, width: anytype) ?[]const u8 {
        return switch (op) {
            .sqrt, .floor, .ceil, .trunc, .round => null,
            inline else => |tag| if (width == .qword) @tagName(tag) else @tagName(tag) ++ "f",
        };
    }

    pub fn apply(op: Unary, x: anytype) @TypeOf(x) {
        return switch (op) {
            .sqrt => @sqrt(x),
            .floor => @floor(x),
            .ceil => @ceil(x),
            .trunc => @trunc(x),
            .round => @round(x),
            .sin => @sin(x),
            .cos => @cos(x),
            .tan => @tan(x),
            .exp => @exp(x),
            .exp2 => @exp2(x),
            .log => @log(x),
            .log2 => @log2(x),
            .log10 => @log10(x),
        };
    }

    pub inline fn bits(op: Unary, comptime F: type, a: u128) u128 {
        const U = @Int(.unsigned, @bitSizeOf(F));
        const x: F = @bitCast(@as(U, @truncate(a)));
        return @as(U, @bitCast(@call(.always_inline, apply, .{ op, x })));
    }
};
