//! bs's compiler as a library. `compile` runs the Frontend and Sema with
//! every file read through the caller's `Io`, and returns an image in memory,
//! without lint, a cache or a libc: for the tests that compile programs from
//! memory (`compile_tests.zig`).
//! What the commands do is in `cli.zig`.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const inline_ir = @import("codegen/inline.zig");
const Emit = @import("Emit.zig");
const InternPool = @import("InternPool.zig");
const ElfInput = @import("link/ElfInput.zig");
const MachOInput = @import("link/MachOInput.zig");
const Zcu = @import("Zcu.zig");

pub const Builtin = @import("Builtin.zig");
pub const cache = @import("cache.zig");
pub const cli = @import("cli.zig");
pub const compilation = @import("compilation.zig");
pub const diag = @import("diag.zig");
pub const Frontend = @import("Frontend.zig");
pub const Incremental = @import("Incremental.zig");
pub const Target = InternPool.Target;
pub const options = @import("options.zig");
pub const protocol = @import("protocol.zig");

pub const Input = struct { name: []const u8, bytes: []const u8, archive: bool };

pub const Options = struct {
    zig_lib_dir: []const u8,
    /// Its paths are the caller's `Io`'s.
    frontend: Frontend.Options,
    /// One of `Target.of`, with its CPU.
    target: std.Target,
    /// Accepts checks that always fail (`Emit.fails_on`).
    accept_fails: bool = false,
    output: Builtin.OutputMode,
    /// An executable's objects and archives, in link order.
    inputs: []const Input,
};

pub const Result = union(enum) {
    /// Owned by `gpa`.
    image: []u8,
    /// A failed build's diagnostics, in `arena`.
    failed: []const diag.Diagnostic,
};

pub fn compile(gpa: Allocator, arena: Allocator, io: Io, opts: *const Options) !Result {
    var pins: ?*const Zcu.NamePins = null;
    var own_mem: ?Emit.OwnMem = null;
    // As `compilation.compileJob`: a build learns what it needed to know before
    // it began at most once per fact.
    while (true) return attempt(gpa, arena, io, opts, &pins, &own_mem) catch |err| switch (err) {
        error.NamesRerun, error.OwnMemRerun => continue,
        else => return err,
    };
}

fn attempt(gpa: Allocator, arena: Allocator, io: Io, opts: *const Options, pins: *?*const Zcu.NamePins, own_mem: *?Emit.OwnMem) !Result {
    const target = Target.of(&opts.target) orelse return error.UnsupportedTarget;
    const object = opts.output != .Exe;

    const paths: diag.Paths = try .init(arena, io, opts.zig_lib_dir);
    var fe: Frontend = try .init(gpa, io, opts.zig_lib_dir, opts.frontend);
    defer fe.deinit();
    var errors: std.zig.ErrorBundle.Wip = try .init(gpa);
    defer errors.deinit();
    const loaded = try fe.loadAll(&errors);
    var bundle = try errors.toOwnedBundle("");
    defer bundle.deinit(gpa);
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    if (bundle.errorMessageCount() != 0) try diag.fromBundle(arena, paths, bundle, &diags);
    if (!loaded) return failure(arena, diags.items);

    var zcu: Zcu = try .init(gpa, io, &fe, std.Thread.getCpuCount() catch 1);
    defer zcu.deinit();
    zcu.ip.target = target;
    zcu.name_pins = pins.*;
    zcu.cpu = opts.target.cpu;
    zcu.backend = target.backend(false);
    // libSystem, macOS's libc, is linked into every executable.
    zcu.link_libc = target == .aarch64_macos;
    const own_mem_now = own_mem.* orelse Emit.predictOwnMem(&fe, object);

    var emit: Emit = .init(gpa, &zcu);
    defer emit.deinit();
    var image: []u8 = &.{};
    emit.image = &image;
    emit.obj = object;
    emit.own_mem = own_mem_now;
    emit.fails_on = !opts.accept_fails;
    if (target == .aarch64_macos) emit.macos_min = opts.target.os.version_range.semver.min;
    emit.enableInlining(inline_ir.budget, false);
    var link_inputs: ElfInput = .init(arena);
    link_inputs.arch = if (target.arch() == .aarch64) .aarch64 else .x86_64;
    var macho_inputs: MachOInput = .init(arena);
    const target_inputs: Emit.Inputs = if (target == .aarch64_macos) .{ .macho = &macho_inputs } else .{ .elf = &link_inputs };
    emit.has_inputs = opts.inputs.len != 0;
    try emit.startPool(null, false);
    if (opts.inputs.len != 0) {
        for (opts.inputs) |in| if (in.archive) try target_inputs.addArchive(in.name, in.bytes, false) else try target_inputs.addObject(in.name, in.bytes);
        emit.inputs = target_inputs;
    }
    try zcu.lint_covered.resize(gpa, fe.files.items.len, false);
    try zcu.analyzeAll(&emit);
    try zcu.checkExportCollisions();
    if (try zcu.finalizeNames(arena)) |p| {
        pins.* = p;
        return error.NamesRerun;
    }
    // Once: the second build fixes the set to what the first one found.
    if (own_mem.* == null and !zcu.failed()) {
        const defined = Emit.ownMemDefined(&zcu, object);
        if (defined != own_mem_now) {
            own_mem.* = defined;
            return error.OwnMemRerun;
        }
    }
    if (zcu.failed()) try diags.appendSlice(arena, try zcu.diagnostics(arena, paths));
    if (diags.items.len != 0) return failure(arena, diags.items);

    const ready = try emit.finish();
    if (zcu.failed()) return failure(arena, try zcu.diagnostics(arena, paths));
    if (!ready) return .{ .failed = &.{} };
    if (try emit.link(io, Io.Dir.cwd(), "a.out")) return .{ .image = image };
    return failure(arena, if (emit.link_diagnostic) |d| &.{d} else &.{});
}

fn failure(arena: Allocator, diags: []const diag.Diagnostic) !Result {
    return .{ .failed = try compilation.dupeDiagnostics(arena, diags) };
}
