const testing = @import("std").testing;

pub const executable_cache = @import("build/executable_cache/root.zig");
pub const protocol = @import("build/protocol/root.zig");
pub const import_path = @import("common/import_path/root.zig");
pub const source = @import("common/source/root.zig");
pub const target = @import("common/target/root.zig");
pub const bit_cast = @import("compiler/bit_cast/root.zig");
pub const comptime_budget = @import("compiler/comptime_budget/root.zig");
pub const error_sets = @import("compiler/error_sets/root.zig");
pub const extern_type = @import("compiler/extern_type/root.zig");
pub const field_parent = @import("compiler/field_parent/root.zig");
pub const half = @import("compiler/half/root.zig");
pub const memory = @import("compiler/memory/root.zig");
pub const module_asm = @import("compiler/module_asm/root.zig");
pub const types = @import("compiler/types/root.zig");
pub const value_flow = @import("compiler/value_flow/root.zig");
pub const toolchain = @import("driver/toolchain/root.zig");
pub const depfile = @import("interop/depfile/root.zig");
pub const translate_c = @import("interop/translate_c/root.zig");
pub const archive = @import("link/archive/root.zig");
pub const atom = @import("link/atom/root.zig");
pub const elf_object = @import("link/elf_object/root.zig");
pub const dependency_graph = @import("session/dependency_graph/root.zig");
pub const scheduler = @import("session/scheduler/root.zig");
pub const test_protocol = @import("tooling/test_protocol/root.zig");

comptime {
    testing.refAllDecls(@This());
}
