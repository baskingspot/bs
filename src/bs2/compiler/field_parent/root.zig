//! Auto layout has no stable byte offset at comptime. A field pointer
//! identifies its parent and declaration index, even for overlapping fields.

const std = @import("std");

pub const Origin = union(enum) {
    runtime,
    unrelated,
    field: struct { same_parent: bool, index: usize },
};

pub const Field = struct { index: usize, fixed: bool };
pub const Decision = union(enum) {
    missing,
    comptime_field,
    not_pointer,
    unrelated,
    wrong_index: struct { expected: usize, actual: usize },
    selected: usize,

    pub fn mismatch(d: Decision, arena: std.mem.Allocator, name: []const u8, parent: []const u8) ![]const u8 {
        const indices = d.wrong_index;
        return arena.print("field '{s}' has index '{d}' but pointer value is index '{d}' of struct '{s}'", .{ name, indices.expected, indices.actual, parent });
    }
};

pub fn recover(auto: bool, field: ?Field, pointer: ?Origin) Decision {
    const f = field orelse return .missing;
    if (f.fixed) return .comptime_field;
    const origin = pointer orelse return .not_pointer;
    if (auto) switch (origin) {
        .runtime => {},
        .unrelated => return .unrelated,
        .field => |source| {
            if (!source.same_parent) return .unrelated;
            if (source.index != f.index) return .{ .wrong_index = .{ .expected = f.index, .actual = source.index } };
        },
    };
    return .{ .selected = f.index };
}

test "only the original auto projection inverts, extern fields have no identity constraint" {
    const expect = std.testing.expectEqualDeep;
    // Model two structurally identical declarations by disjoint field IDs.
    for (0..3) |i| {
        const f: Field = .{ .index = i, .fixed = false };
        try expect(Decision.unrelated, recover(true, f, .unrelated));
        for (0..6) |id| {
            const origin: Origin = .{ .field = .{ .same_parent = id / 3 == 0, .index = id % 3 } };
            const expected: Decision = if (id == i) .{ .selected = i } else if (id >= 3) .unrelated else .{ .wrong_index = .{ .expected = i, .actual = id } };
            try expect(expected, recover(true, f, origin));
            try expect(Decision{ .selected = i }, recover(false, f, origin));
        }
        for ([_]bool{ false, true }) |auto| {
            try expect(Decision{ .selected = i }, recover(auto, f, .runtime));
            try expect(Decision.not_pointer, recover(auto, f, null));
        }
    }
    try expect(Decision.missing, recover(true, null, null));
    try expect(Decision.comptime_field, recover(true, .{ .index = 0, .fixed = true }, null));
}
