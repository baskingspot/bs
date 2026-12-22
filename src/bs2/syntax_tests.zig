const testing = @import("std").testing;

pub const asm_operand = @import("compiler/asm_operand/root.zig");
pub const backend = @import("compiler/backend/root.zig");
pub const cleanups = @import("compiler/cleanups/root.zig");
pub const comptime_call = @import("compiler/comptime_call/root.zig");
pub const enum_decl = @import("compiler/enum_decl/root.zig");
pub const error_flow = @import("compiler/error_flow/root.zig");
pub const expression_site = @import("compiler/expression_site/root.zig");
pub const function_coercion = @import("compiler/function_coercion/root.zig");
pub const generic = @import("compiler/generic/root.zig");
pub const integer_facts = @import("compiler/integer_facts/root.zig");
pub const local_namespace = @import("compiler/local_namespace/root.zig");
pub const subscript = @import("compiler/subscript/root.zig");
pub const switch_cases = @import("compiler/switch_cases/root.zig");
pub const syscall_asm = @import("compiler/syscall_asm/root.zig");
pub const union_decl = @import("compiler/union_decl/root.zig");
pub const zon_values = @import("compiler/zon_values/root.zig");
pub const test_runner = @import("tooling/test_runner/root.zig");

comptime {
    testing.refAllDecls(@This());
}
