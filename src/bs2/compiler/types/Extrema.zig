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
        const ty = b.exactType();
        if (ty.bits() > 64) return error.UnsupportedExpression;
        return ty;
    }

    pub fn exactType(b: Bounds) Int {
        const signed = b.lo < 0;
        const payload: Literal = @max(if (signed) ~b.lo else 0, b.hi);
        const bits = @bitSizeOf(Literal) - @clz(payload) + @intFromBool(signed);
        return Int.init(if (signed) .signed else .unsigned, bits) catch unreachable;
    }
};

pub fn known(n: Literal, untyped: bool) Extrema {
    const b: Bounds = .{ .lo = n, .hi = n };
    return .{ .inputs = b, .result = b, .untyped = untyped, .all_known = true };
}

pub fn runtime(ty: Int) Extrema {
    assert(ty.bits() <= 128);
    const max = ty.maximum();
    const b: Bounds = .{ .lo = if (ty.signedness() == .signed) ~max else 0, .hi = max };
    return .{ .inputs = b, .result = b, .untyped = false, .all_known = ty.bits() == 0 };
}

/// A vector contributes one interval, not a separate type per lane. A
/// runtime lane already contributes the entire interval of the lane type.
pub fn includeLane(a: Extrema, b: Extrema) Extrema {
    const bounds = a.inputs.hull(b.inputs);
    return .{ .inputs = bounds, .result = bounds, .untyped = false, .all_known = a.all_known and b.all_known };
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

/// Scalar constants may be larger than a machine word. Spills borrow the
/// evaluator's limbs and lie strictly outside Literal, so only their sign
/// matters when comparing against any inline operand.
pub const Scalar = struct {
    minimum: bool,
    bounds: ?Extrema,
    spill: ?std.math.big.int.Const,
    typed_spill: bool,

    pub fn init(minimum: bool) Scalar {
        return .{ .minimum = minimum, .bounds = null, .spill = null, .typed_spill = false };
    }

    pub fn include(s: *Scalar, operand: Extrema) void {
        s.bounds = if (s.bounds) |b| b.combine(operand, s.minimum) else operand;
    }

    pub fn includeSpill(s: *Scalar, n: std.math.big.int.Const, typed: bool) void {
        s.typed_spill = s.typed_spill or typed;
        if (s.spill == null or n.order(s.spill.?).compare(if (s.minimum) .lt else .gt)) s.spill = n;
    }

    pub const Result = union(enum) {
        undef: ?Int,
        constant: struct { ty: ?Int, number: Literal },
        spill: struct { ty: ?Int, number: std.math.big.int.Const },
        select: struct { to: Int, carrier: Int },
    };

    pub fn resolve(s: Scalar, has_undef: bool) !Result {
        const typed = s.typed_spill or (s.bounds != null and !s.bounds.?.untyped);
        if (s.spill) |n| if (s.bounds == null or n.positive != s.minimum) {
            const ty = if (typed) try Int.init(if (n.positive) .unsigned else .signed, @intCast(n.bitCountTwosComp())) else null;
            if (has_undef) return .{ .undef = ty };
            if (s.bounds != null and !s.bounds.?.all_known) return error.UnsupportedExpression;
            return .{ .spill = .{ .ty = ty, .number = n } };
        };
        // Undefined comptime_int contributes no bounds at all.
        const b = s.bounds orelse return .{ .undef = null };
        const to = if (typed) b.result.exactType() else null;
        if (has_undef and (to == null or to.?.bits() != 0)) return .{ .undef = to };
        if (b.all_known or to.?.bits() == 0) return .{ .constant = .{ .ty = to, .number = b.result.lo } };
        return .{ .select = .{ .to = to.?, .carrier = try b.carrier() } };
    }
};

/// Clamping every operand to an interval containing the winner preserves
/// both min and max. For i64 and u64 there is no single lossless word, but
/// the result always fits one: i64 for min, u64 for max.
pub fn carrier(e: Extrema) !Int {
    return e.inputs.comparisonType() catch Int.init((try e.result.fitting()).signedness(), 64) catch unreachable;
}

pub fn project(ty: Int, n: Literal) Literal {
    const bounds = runtime(ty).inputs;
    return std.math.clamp(n, bounds.lo, bounds.hi);
}

pub const Clamp = struct { source: Int, limit: Literal, keep: std.math.CompareOperator };

pub fn clamp(ty: Int, from: Int) ?Clamp {
    if (from.canCoerceTo(ty)) return null;
    assert(ty.bits() == 64);
    assert(ty.signedness() != from.signedness());
    if (from.signedness() == .signed) return .{ .source = .isize, .limit = 0, .keep = .gt };
    return .{ .source = .usize, .limit = ty.maximum(), .keep = .lt };
}

test "undefined inputs contribute types, except comptime_int; u0 has only one winner" {
    var s: Scalar = .init(true);
    try testing.expectEqual(null, (try s.resolve(true)).undef);
    s.include(.known(31, false));
    try testing.expectEqual(try Int.init(.unsigned, 5), (try s.resolve(true)).undef.?);
    s.include(.runtime(try Int.init(.unsigned, 16)));
    s.include(.known(0, true));
    const winner = (try s.resolve(true)).constant;
    try testing.expectEqual(0, winner.number);
    try testing.expectEqual(try Int.init(.unsigned, 0), winner.ty.?);
}

test "a typed spill contributes a type even when an untyped peer wins" {
    var limbs: [4]std.math.big.Limb = undefined;
    const n = std.math.big.int.Mutable.init(&limbs, @as(u201, 1 << 200)).toConst();
    var s: Scalar = .init(true);
    s.includeSpill(n, true);
    s.include(.known(-8, true));
    try testing.expectEqual(try Int.init(.signed, 4), (try s.resolve(false)).constant.ty.?);
    s.includeSpill(n.negate(), false);
    const result = (try s.resolve(false)).spill;
    try testing.expectEqual(try Int.init(.signed, 201), result.ty.?);
    try testing.expectEqual(-(1 << 200), try result.number.toInt(i201));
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

fn checkRange(values: [4]Literal, actual: Bounds, comparison: bool) !void {
    const lo = std.mem.min(Literal, &values);
    const hi = std.mem.max(Literal, &values);
    try testing.expectEqual(lo, actual.lo);
    try testing.expectEqual(hi, actual.hi);
    const inferred = if (comparison) actual.comparisonType() else actual.fitting();
    for (scalars) |candidate| {
        if (comparison) switch (candidate.ty.bits()) {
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
        const ty = try e.carrier();
        for (a.values, 0..) |l, i| for (b.values, 0..) |r, j| {
            const left = project(ty, l);
            const right = project(ty, r);
            try testing.expectEqual(winners[2 * i + j], if (minimum) @min(left, right) else @max(left, right));
            for ([_]Sample{ a, b }, [_]Literal{ l, r }, [_]Literal{ left, right }) |sample, n, projected| {
                if (clamp(ty, sample.ty)) |c| {
                    try testing.expect(sample.ty.canCoerceTo(c.source) and c.source.fits(c.limit));
                    try testing.expectEqual(projected, if (std.math.compare(n, c.keep, c.limit)) n else c.limit);
                } else try testing.expectEqual(n, projected);
            }
        };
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
