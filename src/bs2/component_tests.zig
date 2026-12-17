const testing = @import("std").testing;

pub const diagnostic = @import("common/diagnostic/root.zig");
pub const ir = @import("compiler/ir/root.zig");
pub const cli = @import("driver/cli/root.zig");
pub const cc = @import("interop/cc/root.zig");
pub const elf = @import("link/elf/root.zig");
pub const elf_relocatable = @import("link/elf_relocatable/root.zig");
pub const objects = @import("link/objects/root.zig");

comptime {
    testing.refAllDecls(@This());
}
