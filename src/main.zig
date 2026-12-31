const std = @import("std");

const cli = @import("cli.zig");

/// A segfault handler runs on the signal stack, which every thread keeps
/// in its thread-local storage, zeroed when the thread starts (std's
/// default size, 256 KiB). Only a build with runtime safety installs the
/// handler, so a ReleaseFast bs keeps no signal stack: each process saves
/// mapping, zeroing and unmapping it, which was 0.3 ms and 68 of the 282
/// page faults of a `zig build` compile step that the cache answers.
///
pub const std_options: std.Options = .{
    .signal_stack_size = if (std.debug.default_enable_segfault_handler) 1 << 18 else null,
};

pub fn main(init: std.process.Init) !void {
    return cli.run(init);
}

test {
    _ = @import("core.zig");
    _ = @import("compilation.zig");
    _ = @import("options.zig");
    _ = @import("protocol.zig");
    _ = @import("Frontend.zig");
    _ = @import("BlockCache.zig");
    _ = @import("tool_record.zig");
    _ = @import("translate_c.zig");
    _ = @import("CSource.zig");
    _ = @import("RtCode.zig");
    _ = @import("build_runner.zig");
    _ = @import("c_include.zig");
    _ = @import("cache.zig");
    _ = @import("minimum_zig.zig");
    _ = @import("cpu.zig");
    _ = @import("link/Atom.zig");
    _ = @import("link/elf.zig");
    _ = @import("link/sections.zig");
    _ = @import("link/VersionScript.zig");
    _ = @import("link/elf_object.zig");
    _ = @import("link/Glibc.zig");
    _ = @import("link/ElfInput.zig");
    _ = @import("link/archive.zig");
    _ = @import("codegen/x86_64/Encoder.zig");
    _ = @import("codegen/x86_64/CodeGen.zig");
    _ = @import("link/macho.zig");
    _ = @import("link/MachOInput.zig");
    _ = @import("link/macho_merge.zig");
    _ = @import("link/macho_object.zig");
    _ = @import("link/tbd.zig");
    _ = @import("Zcu.zig");
    _ = @import("codegen/aarch64/Encoder.zig");
    _ = @import("codegen/aarch64/asm_sve.zig");
    _ = @import("codegen/Ssa.zig");
    _ = @import("codegen/rewrite.zig");
    _ = @import("codegen/prove.zig");
    _ = @import("InternPool.zig");
    _ = @import("Sema.zig");
    _ = @import("diag.zig");
    _ = @import("Ir.zig");
    _ = @import("Emit.zig");
    _ = @import("lint/Linter.zig");
    _ = @import("lint/rules.zig");
    _ = @import("new.zig");
}
