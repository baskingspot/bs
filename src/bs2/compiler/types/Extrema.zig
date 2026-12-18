//! Integer @min/@max need two ranges: every value compared, and only
//! values that can win. Delay carrier limits until all operands are known.

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const Int = @import("root.zig").Int;
const Literal = Int.Literal;

const Extrema = @This();

inputs: Bounds,
result: Bounds,
untyped: bool,
// A singleton winner (e.g. @min(runtime_u8, -1)) can still be runtime.
all_known: bool,

const Bounds = struct {
    lo: Literal,
    hi: Literal,

    pub fn hull(a: Bounds, b: Bounds) Bounds {
        return .{ .lo = @min(a.lo, b.lo), .hi = @max(a.hi, b.hi) };
    }

    pub fn comparisonType(b: Bounds) !Int {
        const ty = try b.fitting();
        const bits = std.math.ceilPowerOfTwoAssert(u16, @max(8, ty.bits()));
        return Int.init(ty.signedness(), bits) catch unreachable;
    }

    fn fitting(b: Bounds) !Int {
        const signed = b.lo < 0;
        const payload: Literal = @max(if (signed) ~b.lo else 0, b.hi);
        const bits = @bitSizeOf(Literal) - @clz(payload) + @intFromBool(signed);
        if (bits > 64) return error.UnsupportedExpression;
        return Int.init(if (signed) .signed else .unsigned, bits) catch unreachable;
    }
};

pub fn known(n: Literal, untyped: bool) Extrema {
    const b: Bounds = .{ .lo = n, .hi = n };
    return .{ .inputs = b, .result = b, .untyped = untyped, .all_known = true };
}

pub fn runtime(ty: Int) Extrema {
    assert(ty.bits() <= 64);
    const signed = ty.signedness() == .signed;
    const limit = @as(Literal, 1) << @intCast(ty.bits() - @intFromBool(signed));
    const b: Bounds = .{ .lo = if (signed) -limit else 0, .hi = limit - 1 };
    return .{ .inputs = b, .result = b, .untyped = false, .all_known = ty.bits() == 0 };
}

pub fn combine(a: Extrema, b: Extrema, minimum: bool) Extrema {
    return .{
        .inputs = a.inputs.hull(b.inputs),
        .result = if (minimum)
            .{ .lo = @min(a.result.lo, b.result.lo), .hi = @min(a.result.hi, b.result.hi) }
        else
            .{ .lo = @max(a.result.lo, b.result.lo), .hi = @max(a.result.hi, b.result.hi) },
        .untyped = a.untyped and b.untyped,
        .all_known = a.all_known and b.all_known,
    };
}

pub fn resultType(e: Extrema) !?Int {
    return if (e.untyped) null else try e.result.fitting();
}

// The model samples concrete values from native Zig types. For monotone
// operations the four corners include both extreme outcomes. Search the
// native types in size order instead of counting payload bits.
const Sample = struct {
    ty: Int,
    values: [2]Literal,
};

const scalars = blk: {
    @setEvalBranchQuota(10000);
    var table: [129]Sample = undefined;
    for (0..65) |bits| for ([_]std.lang.Signedness{ .unsigned, .signed }) |sign| {
        if (bits == 0 and sign == .signed) continue;
        const T = @Int(sign, bits);
        table[2 * bits - @intFromBool(sign == .signed)] = .{
            .ty = Int.init(sign, bits) catch unreachable,
            .values = .{ std.math.minInt(T), std.math.maxInt(T) },
        };
    };
    break :blk table;
};

fn checkRange(values: [4]Literal, actual: Bounds, carrier: bool) !void {
    const lo = std.mem.min(Literal, &values);
    const hi = std.mem.max(Literal, &values);
    try testing.expectEqual(lo, actual.lo);
    try testing.expectEqual(hi, actual.hi);
    const inferred = if (carrier) actual.comparisonType() else actual.fitting();
    for (scalars) |candidate| {
        if (carrier) switch (candidate.ty.bits()) {
            8, 16, 32, 64 => {},
            else => continue,
        };
        if ((lo < 0) != (candidate.ty.signedness() == .signed)) continue;
        if (candidate.values[0] <= lo and hi <= candidate.values[1])
            return testing.expectEqual(candidate.ty, try inferred);
    }
    try testing.expectError(error.UnsupportedExpression, inferred);
}

test "every scalar pair agrees with concrete winners and native representability" {
    for (scalars) |a| for (scalars) |b| for ([_]bool{ true, false }) |minimum| {
        const x = runtime(a.ty);
        const e = x.combine(runtime(b.ty), minimum).combine(x, minimum);
        var winners: [4]Literal = undefined;
        for (a.values, 0..) |l, i| for (b.values, 0..) |r, j| {
            winners[2 * i + j] = if ((l < r) == minimum) l else r;
        };
        try checkRange(a.values ++ b.values, e.inputs, true);
        try checkRange(winners, e.result, false);
    };
}

fn checkNative(x: anytype, comptime limit: comptime_int) !void {
    const ty = @typeInfo(@TypeOf(x)).int;
    const a = runtime(try Int.init(ty.signedness, ty.bits));
    const b = known(limit, false);
    inline for (.{ true, false }) |minimum| {
        const T = if (minimum) @TypeOf(@min(x, @as(i64, limit), x)) else @TypeOf(@max(x, @as(i64, limit), x));
        const expected = try Int.init(@typeInfo(T).int.signedness, @bitSizeOf(T));
        try testing.expectEqual(expected, (try a.combine(b, minimum).combine(a, minimum).resultType()).?);
    }
}

test "typed constants refine native Zig result types across signed and unsigned widths" {
    inline for (1..65) |bits| {
        try checkNative(@as(@Int(.signed, bits), 0), 0);
        try checkNative(@as(@Int(.unsigned, bits), 0), -1);
    }
    for ([_]Literal{ std.math.minInt(i64) - 1, std.math.maxInt(u64) + 1, std.math.minInt(Literal), std.math.maxInt(Literal) }) |n| {
        const e = known(n, true).combine(known(0, true), n < 0);
        try testing.expectEqual(null, try e.resultType());
        try testing.expectEqual(n, e.result.lo);
        const typed = e.combine(known(0, false), n < 0);
        try testing.expectError(error.UnsupportedExpression, typed.resultType());
        try testing.expectError(error.UnsupportedExpression, typed.inputs.comparisonType());
    }
}
