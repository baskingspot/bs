const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

fn compile(s: *Session, source: [:0]const u8) ![]u8 {
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    return s.finish();
}

test "nested try propagates the first error and reuses callers after a body edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const callers =
        \\fn check(ok: bool) !void { try expect(ok); try empty(); }
        \\fn empty() !void {}
        \\fn early(ok: bool) !void { if (ok) return; return error.SkipZigTest; }
        \\test "success" { try check(true); try early(true); }
        \\test "guard" { try check(false); return error.SkipZigTest; }
        \\test "skip" { try early(false); try check(false); }
    ;
    const edits = [_]struct { [:0]const u8, []const u8, u8 }{
        .{ "fn expect(ok: bool) !void { if (!ok) return error.TestUnexpectedResult; }", "\x00\x01\x02", 1 },
        .{ "fn expect(ok: bool) !void { if (!ok) return error.SkipZigTest; }", "\x00\x02\x02", 0 },
    };
    for (edits, 0..) |edit, i| {
        const source = try gpa.printSentinel("{s}\n{s}", .{ edit[0], callers }, 0);
        defer gpa.free(source);
        const image = try compile(&s, source);
        defer gpa.free(image);
        if (i != 0) {
            try testing.expectEqual(6, s.committed.?.reused);
            var fresh = Session.init(gpa);
            defer fresh.deinit();
            const clean = try compile(&fresh, source);
            defer gpa.free(clean);
            try testing.expectEqualSlices(u8, clean, image);
        }
        if (tests.native) try tests.executeOutput(image, .{ .exited = edit[2] }, edit[1]);
    }
    try testing.expectError(error.TypeMismatch, compile(&s, "fn expect(ok: bool) u8 { return if (ok) 0 else 1; }" ++ callers));
}
