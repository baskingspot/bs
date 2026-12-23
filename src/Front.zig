//! What differs between `bs` and `bs2`, two commands with one driver
//! (`cli.zig`).

const Front = @This();

/// The command, as messages name it.
name: []const u8,
/// ziglint's rules are compile errors where a project asks for them.
lint: bool,
/// The files of the default zig lib directory are not checked for edits
/// (`toolchain.LibDir`).
trust_lib: bool,
/// The release modes go through bs's own LLVM step (`Release.zig`), and
/// `-fllvm` asks for nothing. Otherwise upstream zig compiles both
/// (`Options.handOff`).
llvm: bool,

pub const bs: Front = .{ .name = "bs", .lint = true, .trust_lib = true, .llvm = false };

/// Lint is not wanted yet, and people edit std too (owner, 2026-12-23).
pub const bs2: Front = .{ .name = "bs2", .lint = false, .trust_lib = false, .llvm = true };

/// For the programs of upstream's that a command compiles for itself and
/// runs: bs's own backend compiles them, also in ReleaseSafe.
pub fn forTools(front: Front) Front {
    return .{ .name = front.name, .lint = false, .trust_lib = front.trust_lib, .llvm = false };
}
