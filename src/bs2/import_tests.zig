const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const Session = @import("Session.zig");

test "canonical requests collapse aliases and cycles without admitting package escapes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnsupportedImport, s.request("sub/app.zig", "answer"));
    const root =
        \\const a = @import("./sub//lib.zig");
        \\const b = @import("sub/x/../lib.zig");
        \\export fn answer() u8 { return a.leaf() + b.leaf(); }
    ;
    for ([_][:0]const u8{ "../../outside.zig", "/abs.zig", "std", "unknown" }) |bad| {
        _ = try s.request("app.zig", "answer");
        try testing.expectEqualStrings("sub/lib.zig", (try s.supply(root)).?);
        const src = try gpa.printSentinel("const bad = @import(\"{s}\");", .{bad}, 0);
        defer gpa.free(src);
        try testing.expectError(error.UnsupportedImport, s.supply(src));
    }
    _ = try s.request("app.zig", "answer");
    try testing.expectEqualStrings("sub/lib.zig", (try s.supply(root)).?);
    try testing.expectEqual(null, try s.supply(
        \\const app = @import("../app.zig");
        \\const builtin = @import("builtin");
        \\pub fn leaf() u8 { return 7; }
    ));
}

test "rebinding an imported call to builtin cannot reuse the old implementation" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body = "export fn answer() u8 { return lib.leaf(); }";
    const image = try s.compileFiles(&.{
        .{ .path = "root.zig", .bytes = "const lib = @import(\"builtin.zig\");" ++ body },
        .{ .path = "builtin.zig", .bytes = "pub fn leaf() u8 { return 7; }" },
    }, "answer");
    defer gpa.free(image);
    try testing.expectError(error.UnsupportedImport, s.compile("const lib = @import(\"builtin\");" ++ body, "answer"));
}

test "reused nested calls track a sibling, a redirect and edits after the old files are released" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body = "pub fn pick() u8 { return lib.leaf(); }";
    const sibling = "const lib = @import(\"leaf.zig\");" ++ body;
    const parent = "const lib = @import(\".././leaf.zig\");" ++ body;
    const one = "pub fn leaf() u8 { return 1; }";
    const two = "pub fn leaf() u8 { return 2; }";
    const edits = [_]struct { [:0]const u8, []const u8, [:0]const u8 }{
        .{ sibling, "sub/leaf.zig", one },
        .{ sibling, "sub/leaf.zig", two },
        .{ parent, "leaf.zig", one },
        .{ parent, "leaf.zig", two },
        .{ sibling, "sub/leaf.zig", one },
    };
    for (edits, 0..) |edit, i| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes =
            \\const sub = @import("./sub/lib.zig");
            \\export fn answer() u8 { return sub.pick(); }
            },
            .{ .path = "sub/lib.zig", .bytes = edit[0] },
            .{ .path = edit[1], .bytes = edit[2] },
        };
        const image = try s.compileFiles(&files, "answer");
        defer gpa.free(image);
        if (i != 0) try testing.expectEqual(2, s.committed.?.reused);
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        const clean = try fresh.compileFiles(&files, "answer");
        defer gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
    }
}

test "test discovery follows selected callers and replays nested calls in namespace order" {
    const sources = std.StaticStringMap([:0]const u8).initComptime(.{
        .{
            "root.zig",
            \\const inner = @import("inner.zig");
            \\const outer = @import("sub/outer.zig");
            \\const other = @import("other.zig");
            \\const dead = @import("dead.zig");
            \\pub fn base() u8 { return 1; }
            \\test "keep" { if (outer.id(inner.one()) != 1) return error.Bad; }
            \\test "other" { if (other.one() != 1) return error.Bad; }
        },
        .{
            "sub/outer.zig",
            \\const app = @import("../root.zig");
            \\pub fn id(x: u8) u8 { return x; }
            \\test "keep" { if (app.base() != 1) return error.Bad; }
        },
        .{
            "inner.zig",
            \\const leaf = @import("sub/leaf.zig");
            \\pub fn one() u8 { return leaf.one(); }
            \\test "keep" {}
        },
        .{ "sub/leaf.zig", "pub fn one() u8 { return 1; } test \"keep\" {}" },
        .{
            "other.zig",
            \\const inner = @import("inner.zig");
            \\pub fn one() u8 { return 1; }
            \\test "keep" { if (inner.one() != 1) return error.Bad; }
        },
        .{ "dead.zig", "export fn bad() u8 { @compileError(\"unused\"); } test \"keep\" { @compileError(\"unused\"); }" },
    });
    const all = &.{ "root.test.keep", "root.test.other", "other.test.keep", "sub.outer.test.keep", "inner.test.keep", "sub.leaf.test.keep" };
    const keep = &.{ "root.test.keep", "sub.outer.test.keep", "inner.test.keep", "sub.leaf.test.keep" };
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { []const []const u8, []const []const u8, usize }{
        .{ &.{}, all, 0 },
        .{ &.{}, all, 11 },
        .{ &.{"keep"}, keep, 5 },
        .{ &.{"keep"}, keep, 8 },
        .{ &.{"sub.leaf"}, &.{}, 0 },
    }) |case| {
        var path: ?[]const u8 = try s.requestTests("root.zig", case[0]);
        while (path) |name| path = try s.supply(sources.get(name).?);
        try s.generate();
        gpa.free(try s.finish());
        const tests = s.committed.?.tests.?;
        try testing.expectEqual(case[1].len, tests.len);
        for (case[1], tests) |expected, actual| try testing.expectEqualStrings(expected, actual.name);
        try testing.expectEqual(case[2], s.committed.?.reused);
    }
}
