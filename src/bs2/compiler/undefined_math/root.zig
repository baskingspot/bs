const std = @import("std");
const Tag = @import("frontend").Zir.Inst.Tag;

pub fn float(tag: Tag, strict: bool) bool {
    return switch (tag) {
        .add, .sub, .mul, .negate => true,
        .div, .div_ceil, .div_floor, .div_trunc, .mod_rem, .mod, .rem => strict,
        else => false,
    };
}

pub fn integerBinary(tag: Tag) bool {
    return switch (tag) {
        .addwrap, .subwrap, .mulwrap, .add_sat, .sub_sat, .mul_sat, .xor, .shl_sat, .bit_and, .bit_or => true,
        else => false,
    };
}

pub const State = enum { known, runtime, undef };

// Only a wholly undefined operand can determine a result without looking
// inside the runtime vector. Bitwise operations still need the runtime bits.
pub fn result(tag: Tag, lhs: State, rhs: State) State {
    if (lhs != .runtime and rhs != .runtime) return if (lhs == .undef or rhs == .undef) .undef else .known;
    if (lhs != .undef and rhs != .undef) return .runtime;
    return switch (tag) {
        .xor, .bit_and, .bit_or => .runtime,
        else => .undef,
    };
}

test "runtime and undefined operands combine symmetrically" {
    for ([_]Tag{ .addwrap, .sub_sat, .shl_sat, .mul, .xor }, [_]State{ .undef, .undef, .undef, .undef, .runtime }) |tag, expected| {
        try std.testing.expectEqual(expected, result(tag, .runtime, .undef));
        try std.testing.expectEqual(expected, result(tag, .undef, .runtime));
        try std.testing.expectEqual(State.known, result(tag, .known, .known));
        try std.testing.expectEqual(State.runtime, result(tag, .known, .runtime));
        try std.testing.expectEqual(State.undef, result(tag, .undef, .known));
    }
}

test "undefined arithmetic depends on the domain and float mode" {
    const Row = struct { tags: []const Tag, int: bool, strict: bool, optimized: bool };
    for ([_]Row{
        .{ .tags = &.{ .add, .sub, .mul }, .int = false, .strict = true, .optimized = true },
        .{ .tags = &.{ .div, .mod_rem, .div_floor, .div_ceil, .div_trunc, .rem, .mod }, .int = false, .strict = true, .optimized = false },
        .{ .tags = &.{ .div_exact, .shl, .shr, .shl_exact, .shr_exact }, .int = false, .strict = false, .optimized = false },
        .{ .tags = &.{ .addwrap, .subwrap, .mulwrap, .add_sat, .sub_sat, .mul_sat, .shl_sat, .xor, .bit_and, .bit_or }, .int = true, .strict = false, .optimized = false },
    }) |row| for (row.tags) |tag| {
        try std.testing.expectEqual(row.int, integerBinary(tag));
        try std.testing.expectEqual(row.strict, float(tag, true));
        try std.testing.expectEqual(row.optimized, float(tag, false));
    };
}
