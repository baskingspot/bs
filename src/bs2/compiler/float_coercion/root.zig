//! Coercion of known floats. Typed bit patterns must round-trip on implicit
//! narrowing, including NaN payloads. Extended values compare numerically.

const std = @import("std");
const testing = std.testing;

const ir = @import("ir");

pub const Cast = enum {
    float_cast,
    float_from_int,
    int_from_float,

    pub const Kind = enum { integer, float, comptime_int, comptime_float, other };
    pub const Issue = union(enum) { result: []const u8, operand: []const u8, runtime_cast, needs_int, needs_float };

    pub fn check(op: Cast, to: Kind, from: Kind, known: bool) ?Issue {
        if (op == .int_from_float) {
            if (to != .integer and to != .comptime_int) return .{ .result = "integer result" };
        } else if (to != .float and to != .comptime_float) {
            return .{ .result = if (op == .float_cast) "float or vector" else "float result" };
        }
        // An untyped integer literal can be used directly as a float.
        if (op == .float_from_int) {
            if (from != .integer and from != .comptime_int) return .{ .operand = "integer" };
        } else if (from != .float and from != .comptime_float and from != .comptime_int) {
            return .{ .operand = if (op == .float_cast) "float or vector" else "float" };
        }
        if (known) return null;
        if (to == .comptime_int) return .needs_int;
        if (to == .comptime_float) return if (op == .float_cast) .runtime_cast else .needs_float;
        return null;
    }
};

test "cast checks the result before the operand and only needs known values for comptime destinations" {
    try testing.expectEqualStrings("integer result", Cast.check(.int_from_float, .float, .integer, false).?.result);
    try testing.expectEqualStrings("float or vector", Cast.check(.float_cast, .comptime_float, .integer, true).?.operand);
    try testing.expect(Cast.check(.float_cast, .float, .comptime_int, true) == null);
    try testing.expect(Cast.check(.float_cast, .comptime_float, .float, false).? == .runtime_cast);
    try testing.expect(Cast.check(.int_from_float, .comptime_int, .float, false).? == .needs_int);
    try testing.expect(Cast.check(.float_from_int, .comptime_float, .integer, false).? == .needs_float);
    try testing.expect(Cast.check(.float_from_int, .comptime_float, .integer, true) == null);
    try testing.expect(Cast.check(.int_from_float, .integer, .float, false) == null);
}

pub fn wider(a: ir.Width, b: ir.Width) ir.Width {
    return if (@backingInt(a) > @backingInt(b)) a else b;
}

pub fn convert(from: ir.Width, bits: u64, to: ir.Width, explicit: bool) !u64 {
    const result = ir.floatCastBits(from, to, bits, true);
    if (explicit or wider(from, to) == to) return result;
    if (ir.floatCastBits(to, from, result, true) != bits) return error.TypeMismatch;
    return result;
}

pub fn narrow(comptime F: type, x: f128, explicit: bool) !F {
    const result: F = @floatCast(x);
    if (!explicit and result != x and !std.math.isNan(x)) return error.TypeMismatch;
    return result;
}

test "exact constants coerce in both directions at every width" {
    const widths = [_]ir.Width{ .word, .dword, .qword };
    for (widths, 0..) |from, i| {
        for (widths, 0..) |to, j| {
            try testing.expectEqual(widths[@max(i, j)], wider(from, to));
            for ([_][3]u64{
                .{ 0x8000, 0x80000000, 0x8000000000000000 }, // -0
                .{ 0x0001, 0x33800000, 0x3e70000000000000 }, // 2^-24
                .{ 0xbe00, 0xbfc00000, 0xbff8000000000000 }, // -1.5
                .{ 0x7c00, 0x7f800000, 0x7ff0000000000000 }, // infinity
                .{ 0x7e01, 0x7fc02000, 0x7ff8040000000000 }, // quiet NaN
            }) |bits| try testing.expectEqual(bits[j], try convert(from, bits[i], to, false));
        }
    }
}

test "only explicit casts may lose precision or NaN payload bits" {
    const Case = struct { from: ir.Width, bits: u64, to: ir.Width, rounded: u64 };
    for ([_]Case{
        .{ .from = .dword, .bits = 0x33000000, .to = .word, .rounded = 0 },
        .{ .from = .qword, .bits = 0x3ff0020000000001, .to = .word, .rounded = 0x3c01 },
        .{ .from = .qword, .bits = 0x3ff0000010000000, .to = .dword, .rounded = 0x3f800000 },
        .{ .from = .dword, .bits = 0x7fc02001, .to = .word, .rounded = 0x7e01 },
    }) |c| {
        try testing.expectError(error.TypeMismatch, convert(c.from, c.bits, c.to, false));
        try testing.expectEqual(c.rounded, try convert(c.from, c.bits, c.to, true));
    }
}

test "extended values allow NaNs but require exact finite coercion" {
    try testing.expect(std.math.isNan(try narrow(f32, std.math.nan(f128), false)));
    try testing.expectEqual(-1.5, try narrow(f80, -1.5, false));
    const midpoint = 0x1.00000000000008p0;
    try testing.expectError(error.TypeMismatch, narrow(f64, midpoint, false));
    try testing.expectEqual(1.0, try narrow(f64, midpoint, true));
}
