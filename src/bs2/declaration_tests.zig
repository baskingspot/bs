const testing = @import("std").testing;

pub const aggregate = @import("compiler/aggregate/root.zig");
pub const cleanups = @import("compiler/cleanups/root.zig");
pub const names = @import("compiler/names/root.zig");

comptime {
    testing.refAllDecls(@This());
}
