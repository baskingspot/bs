const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

fn executable(s: *Session, source: [:0]const u8) ![]u8 {
    _ = try s.requestMain("root.zig");
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    return s.finish();
}

test "main edits change startup without changing the status of other entries" {
    var s = Session.init(gpa);
    defer s.deinit();
    const other = "export fn other() u8 { return 2; }";
    const edits = [_]struct { [:0]const u8, u8 }{
        .{ other ++ "pub fn main() void {}", 0 },
        .{ other ++ "pub fn main() u8 { return 253; }", 253 },
        .{ other ++ "pub fn main() !void {}", 0 },
        .{ other ++ "pub fn main() !void { return error.Oops; }", 1 },
        .{ other ++ "pub fn main() !void { try fail(); } fn fail() !void { return error.SkipZigTest; }", 1 },
        .{ other ++ "export fn main() u32 { return 258; }", 2 },
        .{ other ++ "pub fn main() u8 { return other(); }", 2 },
    };
    for (edits, 0..) |edit, i| {
        const image = try executable(&s, edit[0]);
        defer gpa.free(image);
        if (i != 0) try testing.expectEqual(1, s.committed.?.reused);
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        const clean = try executable(&fresh, edit[0]);
        defer gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
        if (tests.native) try tests.execute(image, .{ .exited = edit[1] });
    }
    const source = edits[4][0];
    const explicit = try s.compile(source, "other");
    defer gpa.free(explicit);
    if (tests.native) try tests.execute(explicit, .{ .exited = 2 });
    const implicit = try executable(&s, source);
    defer gpa.free(implicit);
    try testing.expectError(error.MissingEntry, s.compile(source, "main"));
    try testing.expectError(error.MissingEntry, s.compile(source, "root.zig:main"));
    const again = try executable(&s, source);
    defer gpa.free(again);
    try testing.expectEqual(0, s.committed.?.files.parsed);
    try testing.expectEqual(3, s.committed.?.reused);
    try testing.expectEqualSlices(u8, implicit, again);
    if (tests.native) try tests.execute(again, .{ .exited = 1 });
}

test "only a public root main with a supported signature is an implicit Zig entry" {
    var s = Session.init(gpa);
    defer s.deinit();
    const good = try executable(&s, "pub fn main() u8 { return 4; }");
    defer gpa.free(good);
    try testing.expectError(error.MissingEntry, executable(&s, "fn main() u8 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() u32 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() i8 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() bool { return true; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main(x: u8) u8 { return x; }"));
    _ = try s.requestMain("root.zig");
    try testing.expectEqualStrings("lib.zig", (try s.supply("const lib = @import(\"lib.zig\");")).?);
    try testing.expectError(error.MissingEntry, s.supply("pub fn main() u8 { return 42; }"));
}
