//! bs's compiler as a library. `compile` runs the Frontend and Sema with
//! every file read through the caller's `Io`, and returns an image in memory
//! or a release mode's LLVM IR, without lint, a cache or a libc: for
//! `Release.zig`, and for programs compiled from memory (`Session.zig`).
//! What the commands do is in `cli.zig`.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const inline_ir = @import("codegen/inline.zig");
const Emit = @import("Emit.zig");
const InternPool = @import("InternPool.zig");
const ElfInput = @import("link/ElfInput.zig");
const MachOInput = @import("link/MachOInput.zig");
const Sema = @import("Sema.zig");
const Zcu = @import("Zcu.zig");

pub const Builtin = @import("Builtin.zig");
pub const cli = @import("cli.zig");
pub const compilation = @import("compilation.zig");
pub const diag = @import("diag.zig");
pub const Frontend = @import("Frontend.zig");
pub const Incremental = @import("Incremental.zig");
pub const Target = InternPool.Target;
pub const llvm = @import("llvm_ir/Module.zig");
pub const options = @import("options.zig");
pub const protocol = @import("protocol.zig");

pub const Input = struct { name: []const u8, bytes: []const u8, archive: bool };

/// The paths in `frontend` are the caller's `Io`'s.
pub const Options = struct {
    zig_lib_dir: []const u8,
    frontend: Frontend.Options,
    /// Keep ZIR on disk, as `compilation.compile` does.
    zir_cache: ?Frontend.CacheDirs,
    /// One of `Target.of`, with its CPU.
    target: std.Target,
    /// `builtin.zig_backend`.
    backend: std.lang.CompilerBackend,
    output: Builtin.OutputMode,
    /// The image is an object, also for an executable: `inputs` and
    /// undefined symbols are for a later link, or for none.
    object: bool,
    /// An executable exports `main` for the C runtime of that later link.
    link_libc: bool,
    link_libcpp: bool,
    single_threaded: bool,
    is_test: bool,
    test_filters: []const []const u8,
    entry: ?[]const u8,
    /// An executable's objects and archives, in link order.
    inputs: []const Input,
    /// The result is LLVM IR (`src/llvm_ir/`), not an image; `inputs` and
    /// `entry` are for the link, which is the caller's. x86_64-linux only.
    release: ?llvm.Options,
    /// With `release`: a compiler_rt function (`Zcu.compilerRtKey`) to compile
    /// too, exported under its key. The host then gets only the files that
    /// analysis used, since nothing else can change its code.
    rt_root: ?[]const u8,
};

pub const Result = union(enum) {
    /// Owned by `gpa`.
    image: []u8,
    /// Owned by `gpa`.
    llvm_ir: []u8,
};

/// Compiles for `Options.target`. The host gets a failed build's
/// diagnostics (`failed`), which live in `arena`, any build's inputs, some
/// more than once, each with the hash of what the build read (`input`), and
/// before an image in memory is linked the say in whether to (`analyzed`).
/// Returns null if the build failed or the host stopped it.
pub fn compile(gpa: Allocator, arena: Allocator, io: Io, opts: *const Options, host: anytype) !?Result {
    var pins: ?*const Zcu.NamePins = null;
    var own_mem: ?Emit.OwnMem = null;
    // As `compilation.compileJob`: a build learns what it needed to know before
    // it began at most once per fact.
    while (true) return attempt(gpa, arena, io, opts, host, &pins, &own_mem) catch |err| switch (err) {
        error.NamesRerun, error.OwnMemRerun => continue,
        else => return err,
    };
}

fn attempt(gpa: Allocator, arena: Allocator, io: Io, opts: *const Options, host: anytype, pins: *?*const Zcu.NamePins, own_mem: *?Emit.OwnMem) !?Result {
    const target = Target.of(&opts.target) orelse return error.UnsupportedTarget;
    if (opts.release != null and target != .x86_64_linux) return error.UnsupportedTarget;
    const cwd = Io.Dir.cwd();

    const paths: diag.Paths = try .init(arena, io, opts.zig_lib_dir);
    var fe: Frontend = try .init(gpa, io, opts.zig_lib_dir, opts.frontend);
    defer fe.deinit();
    if (opts.zir_cache) |dirs| try fe.enableCache(dirs);
    var errors: std.zig.ErrorBundle.Wip = try .init(gpa);
    defer errors.deinit();
    const loaded = try fe.loadAll(&errors);
    var bundle = try errors.toOwnedBundle("");
    defer bundle.deinit(gpa);
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    if (bundle.errorMessageCount() != 0) try diag.fromBundle(arena, paths, bundle, &diags);
    if (!loaded) {
        try loadedInputs(arena, &fe, null, host);
        return stop(host, diags.items);
    }

    const threads = std.Thread.getCpuCount() catch 1;
    var zcu: Zcu = try .init(gpa, io, &fe, threads);
    defer zcu.deinit();
    zcu.ip.target = target;
    zcu.ip.llvm = opts.release != null;
    zcu.is_test = opts.is_test;
    zcu.name_pins = pins.*;
    zcu.single_threaded = opts.single_threaded;
    zcu.cpu = opts.target.cpu;
    zcu.backend = opts.backend;
    // libSystem, macOS's libc, is linked into every executable.
    zcu.link_libc = opts.link_libc or target == .aarch64_macos;
    zcu.link_libcpp = opts.link_libcpp;
    zcu.test_filters = opts.test_filters;
    if (opts.release) |release| {
        var module: llvm = .init(gpa, &zcu, release);
        defer module.deinit();
        try zcu.lint_covered.resize(gpa, fe.files.items.len, false);
        if (opts.rt_root) |key| _ = try zcu.requestCompilerRtKey(key);
        try zcu.analyzeAll(&module);
        if (opts.rt_root) |key| {
            const nav_index = zcu.rt_helpers.get(key).?;
            if (nav_index != .none) {
                const nav = zcu.ip.getNav(nav_index);
                if (nav.status == .resolved and zcu.ip.keyTag(nav.val) == .func)
                    try zcu.exports.append(gpa, .{ .target = .{ .nav = nav_index }, .name = try zcu.ip.getString(.main, key), .unit = null, .file = nav.file, .node = .root });
            }
        }
        try zcu.checkExportCollisions();
        if (try zcu.finalizeNames(arena)) |p| {
            pins.* = p;
            return error.NamesRerun;
        }
        if (opts.is_test) Sema.populateTestFunctions(&zcu) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
        const text = if (zcu.failed() or diags.items.len != 0) null else try module.finish();
        if (opts.rt_root == null) try loadedInputs(arena, &fe, &zcu, host) else for (fe.files.items, 0..) |*f, i| {
            if (i < zcu.file_root_types.items.len and zcu.file_root_types.items[i] == .none) continue;
            var path: std.ArrayList(u8) = .empty;
            try Incremental.inputPath(arena, &path, &fe, f.module, f.sub_path);
            try host.input(path.items, f.content_hash);
        }
        if (text) |t| {
            errdefer gpa.free(t);
            if (!try host.analyzed()) {
                gpa.free(t);
                return null;
            }
            return .{ .llvm_ir = t };
        }
        if (zcu.failed()) try diags.appendSlice(arena, try zcu.diagnostics(arena, paths));
        return stop(host, diags.items);
    }
    const own_mem_now = own_mem.* orelse Emit.predictOwnMem(&fe);

    var emit: Emit = .init(gpa, &zcu);
    defer emit.deinit();
    var image: []u8 = &.{};
    emit.image = &image;
    emit.obj = opts.object;
    emit.own_mem = own_mem_now;
    emit.entry_name = opts.entry;
    if (target == .aarch64_macos) emit.macos_min = opts.target.os.version_range.semver.min;
    emit.enableInlining(inline_ir.budget, false);
    var link_inputs: ElfInput = .{ .arena = arena, .objects = .empty, .archives = .empty, .defs = .empty, .visibility = .empty, .commons = .empty, .groups = .empty, .undefs = .empty, .errors = .empty, .shared = false, .dynamic = false, .shared_libs = &.{}, .lld = false, .arch = if (target.arch() == .aarch64) .aarch64 else .x86_64 };
    var macho_inputs: MachOInput = .{ .arena = arena, .objects = .empty, .archives = .empty, .defs = .empty, .commons = .empty, .undefs = .empty, .errors = .empty };
    const target_inputs: Emit.Inputs = if (target == .aarch64_macos) .{ .macho = &macho_inputs } else .{ .elf = &link_inputs };
    emit.has_inputs = opts.inputs.len != 0;
    try emit.startPool(threads - 1, null, false);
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
        const defined = Emit.ownMemDefined(&zcu);
        if (defined != own_mem_now) {
            own_mem.* = defined;
            return error.OwnMemRerun;
        }
    }
    if (opts.is_test) Sema.populateTestFunctions(&zcu) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {},
    };
    if (zcu.failed()) try diags.appendSlice(arena, try zcu.diagnostics(arena, paths));
    try loadedInputs(arena, &fe, &zcu, host);
    if (diags.items.len != 0) return stop(host, diags.items);
    if (!try host.analyzed()) return null;

    const ready = try emit.finish();
    if (zcu.failed()) return stop(host, try zcu.diagnostics(arena, paths));
    if (!ready) return stop(host, &.{});
    if (try emit.link(io, cwd, "a.out")) return .{ .image = image };
    return stop(host, if (emit.link_diagnostic) |d| try arena.dupe(diag.Diagnostic, &.{d}) else &.{});
}

fn loadedInputs(arena: Allocator, fe: *const Frontend, zcu: ?*const Zcu, host: anytype) !void {
    var path: std.ArrayList(u8) = .empty;
    for (fe.files.items) |*f| {
        try Incremental.inputPath(arena, &path, fe, f.module, f.sub_path);
        try host.input(path.items, f.content_hash);
    }
    // A build with these fails, and records no hashes.
    for (fe.unloaded.items) |f| {
        try Incremental.inputPath(arena, &path, fe, f.module, f.sub_path);
        try host.input(path.items, @splat(0));
    }
    if (zcu) |z| for (z.embed_files.values()) |f| {
        try Incremental.inputPath(arena, &path, fe, f.module, f.sub_path);
        try host.input(path.items, Frontend.hashSource(f.bytes));
    };
}

/// Reports a failed build. The host copies what it keeps.
fn stop(host: anytype, diags: []const diag.Diagnostic) !?Result {
    try host.failed(diags);
    return null;
}
