const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

fn repeat(comptime text: []const u8, comptime n: usize) []const u8 {
    return if (n == 0) "" else text ++ repeat(text, n - 1);
}

test "private argument slots include the final status pointer and recover after overflow" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();

    // Six pointer/length pairs, scalar padding, then two live words.
    // Neither the void argument nor the trailing comptime value travels.
    const slices = 6;
    inline for (.{ false, true }) |generic| {
        inline for (.{ false, true }) |indirect| {
            const fit = if (indirect) 1 else 2;
            inline for (.{ 0, fit, fit + 1, fit + 2, fit }) |padding| {
                const words = slices * 2 + padding + 2 + @as(usize, @intFromBool(indirect));
                const source = comptime "fn pick(" ++ repeat("_: []const u8, ", slices) ++ "_: void, " ++ repeat("_: u8, ", padding) ++
                    (if (generic) "xs: []const u8, comptime n: usize" else "x: ?usize") ++
                    (if (indirect) ") ?usize" else ") usize") ++ " { return " ++
                    (if (generic) "xs.len + n" else "x orelse 9") ++ "; } export fn start() usize { return pick(" ++
                    repeat("\"\", ", slices) ++ "{}, " ++ repeat("7, ", padding) ++ (if (generic) "\"abc\", 39" else "42") ++
                    (if (indirect) ") orelse 8; }" else "); }");
                if (words > 16) {
                    try testing.expectError(error.UnsupportedSignature, s.begin(source, "start"));
                    if (indirect and words == 17) {
                        const span = s.diagnostic.?.span;
                        try testing.expectEqualStrings("?usize", source[span.start..span.end]);
                    }
                } else {
                    const image = try s.compile(source, "start");
                    defer s.gpa.free(image);
                    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", 42, image);
                    if (words == 16 and tests.native) try tests.execute(image, .{ .exited = 42 });
                }
            }
        }
    }
}
