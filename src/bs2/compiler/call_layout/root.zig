//! Append arguments in source order, before the result is necessarily known.
//! The cursor counts emitted words, not source positions. A failed placement
//! leaves it at the start of the rejected argument.

const std = @import("std");

const ir = @import("ir");
const Passing = @import("pointer_type").Passing;

pub const CallLayout = struct {
    count: u8,
    vectors: std.bit_set.Static(ir.max_arguments),
    x87: std.bit_set.Static(ir.max_arguments),

    pub const max_parameters = ir.max_arguments;
    pub const Span = struct { start: u8, len: u8 };
    pub const Field = enum { void_value, literal, runtime, captured_error, indirect, slice, array_ptr, constant };
    pub const Shape = union(enum) {
        erased,
        callback,
        vector,
        x87,
        wide,
        tagged_slice,
        passing: Passing,
    };

    pub const empty: CallLayout = .{ .count = 0, .vectors = .empty, .x87 = .empty };

    pub fn place(layout: *CallLayout, shape: Shape) !Span {
        const span = try layout.append(switch (shape) {
            .erased => 0,
            .callback, .vector, .x87 => 1,
            .wide => 2,
            .tagged_slice => 3,
            .passing => |mode| mode.words(),
        });
        if (shape == .vector) layout.vectors.set(span.start);
        if (shape == .x87) layout.x87.set(span.start);
        return span;
    }

    pub fn field(layout: *CallLayout, tag: Field) !Span {
        return layout.append(switch (tag) {
            .void_value, .literal, .constant => 0,
            .runtime, .captured_error, .indirect, .array_ptr => 1,
            .slice => 2,
        });
    }

    pub fn hiddenReturn(layout: *CallLayout) !u8 {
        return (try layout.append(1)).start;
    }

    fn append(layout: *CallLayout, words: usize) !Span {
        if (words > ir.max_arguments - layout.count) return error.UnsupportedSignature;
        const span: Span = .{ .start = layout.count, .len = @intCast(words) };
        layout.count += span.len;
        return span;
    }
};

test "every placement from every reachable prefix matches a flat word list" {
    const testing = std.testing;
    const Case = struct { shape: CallLayout.Shape, words: []const u8 };
    const cases = [_]Case{
        .{ .shape = .erased, .words = "" },
        .{ .shape = .callback, .words = "f" },
        .{ .shape = .vector, .words = "x" },
        .{ .shape = .x87, .words = "t" },
        .{ .shape = .wide, .words = "lh" },
        .{ .shape = .tagged_slice, .words = "pnt" },
        .{ .shape = .{ .passing = .value }, .words = "v" },
        .{ .shape = .{ .passing = .read_only }, .words = "p" },
        .{ .shape = .{ .passing = .const_array }, .words = "p" },
        .{ .shape = .{ .passing = .mutable_slice }, .words = "pn" },
        .{ .shape = .{ .passing = .minimal }, .words = "pnen" },
    };
    for (0..ir.max_arguments + 1) |prefix| {
        var base: CallLayout = .empty;
        for (0..prefix) |_| _ = try base.place(.{ .passing = .value });
        for (cases) |case| {
            var layout = base;
            const actual = layout.place(case.shape);
            try check(&layout, prefix, case.words, actual);
            try testing.expectEqual(if (case.shape == .vector and prefix < ir.max_arguments) @as(?usize, prefix) else null, layout.vectors.findFirstSet());
            try testing.expectEqual(if (case.shape == .x87 and prefix < ir.max_arguments) @as(?usize, prefix) else null, layout.x87.findFirstSet());
        }
        for ([_]CallLayout.Field{ .void_value, .literal, .constant, .runtime, .captured_error, .indirect, .slice, .array_ptr }, [_][]const u8{ "", "", "", "v", "e", "p", "pn", "p" }) |tag, words| {
            var layout = base;
            const actual = layout.field(tag);
            try check(&layout, prefix, words, actual);
        }
        if (prefix == ir.max_arguments) {
            try testing.expectError(error.UnsupportedSignature, base.hiddenReturn());
            try testing.expectEqual(prefix, base.count);
        } else {
            try testing.expectEqual(prefix, try base.hiddenReturn());
            try testing.expectEqual(prefix + 1, base.count);
        }
    }
}

fn check(layout: *const CallLayout, prefix: usize, words: []const u8, actual: error{UnsupportedSignature}!CallLayout.Span) !void {
    const testing = std.testing;
    if (prefix + words.len > ir.max_arguments) {
        try testing.expectError(error.UnsupportedSignature, actual);
        try testing.expectEqual(prefix, layout.count);
    } else {
        try testing.expectEqual(prefix, (try actual).start);
        try testing.expectEqual(words.len, (try actual).len);
        try testing.expectEqual(prefix + words.len, layout.count);
    }
}
