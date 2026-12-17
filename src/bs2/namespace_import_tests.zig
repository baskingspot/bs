const std = @import("std");
const testing = std.testing;

const Session = @import("Session.zig");

const root =
    \\const chosen = @import("router.zig").target;
    \\const alias = chosen;
    \\test { const local = alias; _ = local; _ = @import("cycle.zig"); _ = @import("cycle.zig"); }
    \\test "gate" { _ = @import("extra.zig"); }
    \\const unused = @import("dead.zig");
;

fn build(s: *Session, router: [:0]const u8, filters: []const []const u8) ![]u8 {
    var next: ?[]const u8 = try s.requestTests("root.zig", filters);
    while (next) |path| {
        const source: [:0]const u8 = if (std.mem.eql(u8, path, "root.zig"))
            root
        else if (std.mem.eql(u8, path, "router.zig"))
            router
        else if (std.mem.eql(u8, path, "cycle.zig"))
            "test { _ = @import(\"root.zig\"); }"
        else
            "test \"keep\" {}";
        next = try s.supply(source);
    }
    try s.generate();
    return s.finish();
}

test "namespace discards follow only selected tests and rebind aliases on replay" {
    const a = "pub const target = @import(\"a.zig\"); test \"keep\" {}";
    const b = "pub const target = @import(\"b.zig\"); test \"keep\" {}";
    const scalar = "pub const target: u8 = 7; test \"keep\" {}";
    const Edit = struct { router: [:0]const u8, filters: []const []const u8, reused: usize };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]Edit{
        .{ .router = a, .filters = &.{}, .reused = 0 },
        .{ .router = a, .filters = &.{"keep"}, .reused = 4 },
        .{ .router = b, .filters = &.{"keep"}, .reused = 3 },
        .{ .router = b, .filters = &.{"keep"}, .reused = 4 },
        .{ .router = scalar, .filters = &.{"keep"}, .reused = 2 },
        .{ .router = b, .filters = &.{"keep"}, .reused = 2 },
        .{ .router = b, .filters = &.{"none"}, .reused = 2 },
        .{ .router = a, .filters = &.{}, .reused = 2 },
    }) |edit| {
        const image = try build(&s, edit.router, edit.filters);
        defer s.gpa.free(image);
        var clean = Session.init(s.gpa);
        defer clean.deinit();
        const expected_image = try build(&clean, edit.router, edit.filters);
        defer s.gpa.free(expected_image);
        try testing.expectEqualSlices(u8, expected_image, image);

        // Zig 0.17.1 analyzes gate first if selected. Only the two unnamed
        // tests survive a nonmatching filter. The unused file never joins.
        var expected: std.ArrayList([]const u8) = .empty;
        defer expected.deinit(s.gpa);
        try expected.append(s.gpa, "root.test_0");
        if (edit.filters.len == 0) try expected.appendSlice(s.gpa, &.{ "root.test.gate", "extra.test.keep" });
        if (edit.filters.len == 0 or std.mem.eql(u8, edit.filters[0], "keep")) {
            try expected.append(s.gpa, "router.test.keep");
            if (!std.mem.eql(u8, edit.router, scalar)) {
                try expected.append(s.gpa, if (std.mem.eql(u8, edit.router, a)) "a.test.keep" else "b.test.keep");
            }
        }
        try expected.append(s.gpa, "cycle.test_0");
        const actual = s.committed.?.tests.?;
        try testing.expectEqual(expected.items.len, actual.len);
        for (expected.items, actual) |name, t| try testing.expectEqualStrings(name, t.name);
        try testing.expectEqual(edit.reused, s.committed.?.reused);
    }
    try testing.expectError(error.PrivateFunction, build(&s, "const target = @import(\"a.zig\");", &.{}));
    try testing.expectError(error.UnsupportedExpression, build(&s, "pub const target: u8 = @import(\"a.zig\");", &.{}));
    const restored = try build(&s, a, &.{});
    defer s.gpa.free(restored);
    try testing.expectEqual(6, s.committed.?.reused);
}
