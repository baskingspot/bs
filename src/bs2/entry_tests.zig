const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const gpa = testing.allocator;

const objects = @import("objects");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

fn executable(s: *Session, source: [:0]const u8) ![]u8 {
    _ = try s.requestMain("root.zig");
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    return s.finish();
}

test "main edits change startup without changing the status of other entries" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const other = "export fn other() u8 { return 2; }";
    const edits = [_]struct { [:0]const u8, u8 }{
        .{ other ++ "pub fn main() void {}", 0 },
        .{ other ++ "pub fn main() u8 { return 253; }", 253 },
        .{ other ++ "pub fn main() !void {}", 0 },
        .{ other ++ "pub fn main() !void { return error.Oops; }", 1 },
        .{ other ++ "pub fn main() !void { try fail(); } fn fail() !void { return error.SkipZigTest; }", 1 },
        .{ other ++ "pub fn main() !u8 { return 255; }", 255 },
        .{ other ++ "pub fn main() !u8 { return try get(); } fn get() !u8 { return error.SkipZigTest; }", 1 },
        .{ other ++ "pub fn main() anyerror!void {}", 0 },
        .{ other ++ "pub fn main() anyerror!u8 { return 37; }", 37 },
        .{ other ++ "pub fn main() anyerror!u8 { return error.Bad; }", 1 },
        .{ other ++ "export fn main() u32 { return 258; }", 2 },
        .{ other ++ "pub fn main() u8 { return other(); }", 2 },
    };
    for (edits, 0..) |edit, i| {
        const image = try executable(&s, edit[0]);
        defer s.gpa.free(image);
        if (i != 0) try testing.expectEqual(1, s.committed.?.reused);
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        const clean = try executable(&fresh, edit[0]);
        defer fresh.gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
        if (tests.native) try tests.execute(image, .{ .exited = edit[1] });
    }
    const source = edits[4][0];
    const explicit = try s.compile(source, "other");
    defer s.gpa.free(explicit);
    if (tests.native) try tests.execute(explicit, .{ .exited = 2 });
    const implicit = try executable(&s, source);
    defer s.gpa.free(implicit);
    try testing.expectError(error.MissingEntry, s.compile(source, "main"));
    try testing.expectError(error.MissingEntry, s.compile(source, "root.zig:main"));
    const again = try executable(&s, source);
    defer s.gpa.free(again);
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
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() !i8 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() !bool { return true; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() anyerror!u16 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() i8 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() bool { return true; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main(x: u8) u8 { return x; }"));
    _ = try s.requestMain("root.zig");
    try testing.expectEqualStrings("lib.zig", (try s.supply("const lib = @import(\"lib.zig\");")).?);
    try testing.expectError(error.MissingEntry, s.supply("pub fn main() u8 { return 42; }"));
}

test "objects demand public main and relocate startup without exporting the Zig function" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedEntry, s.supply("pub fn main() u16 { return 42; }"));
    _ = try s.request("root.zig", null);
    try testing.expectError(error.OutOfRange, s.supply("pub fn main() u8 { return 300; }"));
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply("fn main() u8 { return 300; }"));
    s.cancel();

    const source = "pub fn main() u8 { return 42; }";
    const exe = try executable(&s, source);
    defer gpa.free(exe);
    for (0..2) |_| {
        _ = try s.request("root.zig", null);
        try testing.expectEqual(null, try s.supply(source));
        try s.generate();
        const obj = try s.finish();
        defer gpa.free(obj);
        try testing.expectEqual(1, s.committed.?.reused);
        const inputs = [_]Session.LinkInput{.{ .name = "root.o", .bytes = obj }};
        var linked = try objects.resolve(gpa, &.{}, &inputs, &.{}, "_start");
        defer linked.deinit();
        try testing.expectError(error.MissingSymbol, objects.resolve(gpa, &.{}, &inputs, &.{}, "main"));
    }
}
