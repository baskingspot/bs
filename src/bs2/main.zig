//! `bs2`, with `bs`'s driver (`cli.zig`) and what `Front.bs2` changes.
//! compile_tests/ builds through that driver in its own process.

const std = @import("std");

const core = @import("core");

/// As `bs`'s (src/main.zig).
pub const std_options: std.Options = .{
    .signal_stack_size = if (std.debug.default_enable_segfault_handler) 1 << 18 else null,
};

pub fn main(init: std.process.Init) !void {
    return core.cli.run(init, .bs2);
}
