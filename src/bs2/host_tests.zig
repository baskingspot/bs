const testing = @import("std").testing;

pub const coverage = @import("tooling/coverage/root.zig");

comptime {
    testing.refAllDecls(@This());
}
