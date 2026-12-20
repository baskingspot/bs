const std = @import("std");
pub const Session = @import("session_tests.zig").Session;

// Zig always includes unnamed import tests, even when every filter misses.
test {
    _ = @import("session_tests.zig");
    for (@import("selection").filters) |filter| {
        for (@import("builtin").test_functions) |t| {
            if (std.mem.find(u8, t.name, ".test.") == null) continue;
            if (filter.len != 0 and std.mem.find(u8, t.name, filter) != null) break;
        } else {
            std.debug.print("No named session test matched '{s}'\n", .{filter});
            return error.NoMatchingTest;
        }
    }
}
