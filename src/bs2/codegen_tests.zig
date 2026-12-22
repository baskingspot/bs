const testing = @import("std").testing;

pub const aarch64 = @import("codegen/aarch64/root.zig");
pub const parallel_copies = @import("codegen/parallel_copies/root.zig");
pub const sysv_amd64 = @import("codegen/sysv_amd64/root.zig");
pub const x86_64 = @import("codegen/x86_64/root.zig");
pub const assignment_join = @import("compiler/assignment_join/root.zig");
pub const atomic_rules = @import("compiler/atomic_rules/root.zig");
pub const call_layout = @import("compiler/call_layout/root.zig");
pub const call_outputs = @import("compiler/call_outputs/root.zig");
pub const constant_joins = @import("compiler/constant_joins/root.zig");
pub const cursor_window = @import("compiler/cursor_window/root.zig");
pub const float_coercion = @import("compiler/float_coercion/root.zig");
pub const integer_ir = @import("compiler/integer_ir/root.zig");
pub const reduction = @import("compiler/reduction/root.zig");
pub const scalar_peers = @import("compiler/scalar_peers/root.zig");
pub const cc = @import("interop/cc/root.zig");
pub const dwarf = @import("link/dwarf/root.zig");

comptime {
    testing.refAllDecls(@This());
}
