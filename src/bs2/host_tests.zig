const testing = @import("std").testing;

pub const driver = @import("driver/main/root.zig");
pub const coverage = @import("tooling/coverage/root.zig");

comptime {
    testing.refAllDecls(@This());
}
