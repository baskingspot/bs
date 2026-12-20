//! Zig 0.17 x86_64 Linux extern legality, independent of storage and ABI lowering.

const std = @import("std");
const testing = std.testing;

pub const Position = enum { field, data, parameter, result };
pub const Type = union(enum) {
    void,
    noreturn,
    integer: u16,
    array,
    vector,
    slice,
    optional: enum { pointer, allow_zero, c_pointer, slice, other },
    function,
    callback: struct { is_const: bool, explicit_convention: bool },
    tuple,
    automatic,
    // null denotes an inferred backing type, not a failed lookup.
    packed_record: ?u16,
    enumeration: ?u16,
    comptime_only,
    error_type,
};

pub const Issue = enum {
    zero_bit,
    return_only,
    non_power_of_two,
    width,
    array_parameter,
    array_result,
    vector,
    slice,
    optional,
    function,
    mutable_callback,
    missing_convention,
    tuple,
    automatic,
    inferred_backing,
    inferred_tag,
    incompatible,
};

/// Check one resolved layer. A field array's elements are fields for these rules.
pub fn check(position: Position, ty: Type) ?Issue {
    return switch (ty) {
        .void => if (position == .parameter or position == .data) .zero_bit else null,
        .noreturn => if (position == .result) null else .return_only,
        .integer => |bits| switch (bits) {
            0, 8, 16, 32, 64, 128 => null,
            else => if (std.math.isPowerOfTwo(bits)) .width else .non_power_of_two,
        },
        .array => switch (position) {
            .field, .data => null,
            .parameter => .array_parameter,
            .result => .array_result,
        },
        .vector => if (position == .field or position == .data) .vector else null,
        .slice => .slice,
        .optional => |child| if (child == .pointer) null else .optional,
        .function => .function,
        .callback => |ptr| if (!ptr.is_const) .mutable_callback else if (!ptr.explicit_convention) .missing_convention else null,
        .tuple => .tuple,
        .automatic => .automatic,
        .packed_record => |bits| check(position, .{ .integer = bits orelse return .inferred_backing }),
        .enumeration => |bits| check(position, .{ .integer = bits orelse return .inferred_tag }),
        .comptime_only, .error_type => .incompatible,
    };
}

test "extern variables and exports need storage but arrays are legal" {
    try testing.expectEqual(Issue.zero_bit, check(.data, .void));
    try testing.expectEqual(null, check(.data, .array));
    try testing.expectEqual(Issue.vector, check(.data, .vector));
    try testing.expectEqual(Issue.incompatible, check(.data, .comptime_only));
}

test "field, parameter and result have different representation requirements" {
    const Case = struct { Type, ?Issue, ?Issue, ?Issue };
    for ([_]Case{
        .{ .void, null, .zero_bit, null },
        .{ .noreturn, .return_only, .return_only, null },
        .{ .array, null, .array_parameter, .array_result },
        .{ .vector, .vector, null, null },
        .{ .slice, .slice, .slice, .slice },
    }) |case| {
        try testing.expectEqual(case[1], check(.field, case[0]));
        try testing.expectEqual(case[2], check(.parameter, case[0]));
        try testing.expectEqual(case[3], check(.result, case[0]));
    }
}

test "integer widths apply equally to explicit tags and packed backing types" {
    for (std.enums.values(Position)) |pos| {
        try testing.expectEqual(Issue.inferred_tag, check(pos, .{ .enumeration = null }));
        try testing.expectEqual(Issue.inferred_backing, check(pos, .{ .packed_record = null }));
        for (0..65536) |n| {
            const bits: u16 = @intCast(n);
            const expected: ?Issue = if (n == 0 or (@popCount(n) == 1 and n >= 8 and n <= 128)) null else if (@popCount(n) == 1) .width else .non_power_of_two;
            try testing.expectEqual(expected, check(pos, .{ .integer = bits }));
            try testing.expectEqual(expected, check(pos, .{ .enumeration = bits }));
            try testing.expectEqual(expected, check(pos, .{ .packed_record = bits }));
        }
    }
}

test "only non-null pointers encode optionals; callback constness takes precedence" {
    for (std.enums.values(Position)) |pos| {
        try testing.expectEqual(null, check(pos, .{ .optional = .pointer }));
        inline for (.{ .allow_zero, .c_pointer, .slice, .other }) |child| try testing.expectEqual(Issue.optional, check(pos, .{ .optional = child }));
        for ([_]bool{ false, true }) |cc| {
            try testing.expectEqual(Issue.mutable_callback, check(pos, .{ .callback = .{ .is_const = false, .explicit_convention = cc } }));
            try testing.expectEqual(@as(?Issue, if (cc) null else .missing_convention), check(pos, .{ .callback = .{ .is_const = true, .explicit_convention = cc } }));
        }
    }
}
