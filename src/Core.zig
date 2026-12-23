//! bs's compiler as a library: Frontend, Zcu, Emit and the on-disk cache
//! run as `main` runs them, but every file outside the cache comes through
//! the caller's `Io`. There is no lint and no C import. bs2's session is
//! the only caller.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Archive = @import("link/Archive.zig");
pub const Builtin = @import("Builtin.zig");
const Manifest = @import("cache.zig").Manifest;
const Checks = @import("codegen/Checks.zig");
const inline_ir = @import("codegen/inline.zig");
pub const diag = @import("diag.zig");
pub const cpu = @import("cpu.zig");
const Emit = @import("Emit.zig");
pub const Frontend = @import("Frontend.zig");
pub const Gpa = @import("Gpa.zig");
pub const Incremental = @import("Incremental.zig");
const InternPool = @import("InternPool.zig");
const ElfInput = @import("link/ElfInput.zig");
const MachOInput = @import("link/MachOInput.zig");
pub const llvm = @import("llvm_ir/Module.zig");
pub const llvm_link = @import("llvm_ir/link.zig");
const Sema = @import("Sema.zig");
pub const toolchain = @import("toolchain.zig");
const Zcu = @import("Zcu.zig");

pub const Target = InternPool.Target;

/// With a cache, `name` is the file's absolute path, which a relink reads.
pub const Input = struct { name: []const u8, bytes: []const u8, archive: bool };

/// The paths in `frontend` are the caller's `Io`'s.
pub const Options = struct {
    zig_lib_dir: []const u8,
    frontend: Frontend.Options,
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
    single_threaded: bool,
    is_test: bool,
    test_filters: []const []const u8,
    entry: ?[]const u8,
    /// An executable's objects and archives, in link order.
    inputs: []const Input,
    /// Report the safety checks the compiler could not prove away. Only
    /// functions a build generates are seen, so this needs a null `cache`.
    unproven: bool = false,
    /// Null: every build is a full one, and its image stays in memory.
    cache: ?Cache,
    /// The result is LLVM IR (`src/llvm_ir/`), not an image; `inputs`, `entry`
    /// and `cache` are for the link, which is another call
    /// (`llvm_link.link`). x86_64-linux only.
    release: ?llvm.Options,
};

/// A safety check outside the Zig library, one-based as a diagnostic.
pub const Check = struct {
    path: []const u8,
    line: u32,
    column: u32,
    /// What may be wrong where it fails.
    message: []const u8,
    /// Its copies in inlined calls and generic instances, and those the
    /// check remains in.
    copies: u32,
    left: u32,
    /// The index's type, if not `usize`, and the length, if constant.
    index: ?std.lang.Type.Int,
    len: ?u64,
};

/// Where a build finds the last one's work and leaves its own.
pub const Cache = struct {
    dirs: Frontend.CacheDirs,
    /// What names the compilation, besides the working directory: the
    /// command line from the subcommand on (`Incremental.open`).
    args: []const []const u8,
    /// What decides generated code that `args` and the inputs do not say.
    target: []const u8,
    /// `zig_lib_dir` is the default one (`toolchain.LibDir`).
    trusted_lib: bool,
    /// The file to link, relinked in place where that is safe.
    output: []const u8,
    /// Written instead of `output` if an input changed: what watches
    /// `output` then does not see a build that failed or changed nothing.
    alt_output: ?[]const u8,
    /// `BS_CACHE_TIMING`, `BS_CACHE_CHECK` and `BS_CACHE_DONOR`.
    timing: bool,
    check: bool,
    donors: bool,

    /// The digests that name the compilation's two output directories.
    pub fn digests(c: *const Cache, gpa: Allocator, io: Io, zig_lib_dir: []const u8) ![2][16]u8 {
        _, const key = try Incremental.compilationKey(gpa, io, c.args, zig_lib_dir, c.target);
        return Incremental.outputDigests(key);
    }

    fn open(c: *const Cache, gpa: Allocator, arena: Allocator, io: Io, opts: *const Options) !Incremental {
        const fe = &opts.frontend;
        const tests_std = if (fe.main_src_path) |path| try Frontend.testsStd(gpa, opts.zig_lib_dir, path) else false;
        var i: Incremental = try .open(gpa, io, c.dirs, c.args, opts.zig_lib_dir, c.trusted_lib, fe.root_name, tests_std, c.target, c.timing);
        i.check = c.check;
        i.donors = c.donors;
        const link_objects = try arena.alloc([]const u8, opts.inputs.len);
        for (link_objects, opts.inputs) |*path, in| path.* = in.name;
        i.link_objects = link_objects;
        i.entry_name = opts.entry;
        i.output = if (opts.object) .obj else .exe;
        return i;
    }
};

pub const Result = union(enum) {
    /// Owned by `gpa`.
    image: []u8,
    /// Owned by `gpa`.
    llvm_ir: []u8,
    /// `Cache.output` holds the image. `unchanged`: no input changed since
    /// the last build.
    written: struct { unchanged: bool },
};

/// Compiles for `Options.target`. The host gets a failed build's
/// diagnostics (`failed`), which live in `arena`, any build's inputs
/// (`input`), some more than once, before an image in memory is linked the
/// say in whether to (`analyzed`), and then the checks (`checked`, if
/// `Options.unproven`). Returns null if the build
/// failed or the host stopped it.
pub fn compile(gpa: Allocator, arena: Allocator, io: Io, opts: *const Options, host: anytype) !?Result {
    // A cache that cannot be opened costs reuse, not the build.
    var inc: ?Incremental = if (opts.cache) |*c| c.open(gpa, arena, io, opts) catch |err| none: {
        std.log.warn("unable to use the cache: {t}", .{err});
        break :none null;
    } else null;
    defer if (inc) |*i| i.close();
    var pins: ?*const Zcu.NamePins = null;
    var own_mem: ?Emit.OwnMem = null;
    var mode: Incremental.ReplayMode = .lazy;
    // As `compilation.compileJob`: a build learns what it needed to know before
    // it began at most once per fact.
    while (true) return attempt(gpa, arena, io, opts, host, if (inc) |*i| i else null, mode, &pins, &own_mem) catch |err| {
        mode = mode.retry(err) orelse return err;
        if (err == error.NamesFullBuild) if (inc) |*i| i.endReplay();
        continue;
    };
}

fn attempt(gpa: Allocator, arena: Allocator, io: Io, opts: *const Options, host: anytype, inc_opt: ?*Incremental, mode: Incremental.ReplayMode, pins: *?*const Zcu.NamePins, own_mem: *?Emit.OwnMem) !?Result {
    const target = Target.of(&opts.target) orelse return error.UnsupportedTarget;
    if (opts.release != null and target != .x86_64_linux) return error.UnsupportedTarget;
    const cwd = Io.Dir.cwd();
    if (inc_opt) |i| if (try i.relinkIfUnchanged(cwd, opts.cache.?.output, true)) {
        try recordedInputs(&i.prev.?, host);
        return .{ .written = .{ .unchanged = true } };
    };

    const paths: diag.Paths = try .init(arena, io, opts.zig_lib_dir);
    var fe: Frontend = try .init(gpa, io, opts.zig_lib_dir, opts.frontend);
    defer fe.deinit();
    if (opts.cache) |c| try fe.enableCache(c.dirs);
    var errors: std.zig.ErrorBundle.Wip = try .init(gpa);
    defer errors.deinit();
    const loaded = try fe.loadAll(&errors);
    var bundle = try errors.toOwnedBundle("");
    defer bundle.deinit(gpa);
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    if (bundle.errorMessageCount() != 0) try diag.fromBundle(arena, paths, bundle, &diags);
    if (!loaded) {
        try loadedInputs(arena, &fe, null, inc_opt, host);
        return stop(host, diags.items);
    }

    var zcu: Zcu = try .init(gpa, io, &fe);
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
    zcu.test_filters = opts.test_filters;
    if (opts.release) |release| {
        var module: llvm = .init(gpa, &zcu, release);
        defer module.deinit();
        try zcu.lint_covered.resize(gpa, fe.files.items.len, false);
        try zcu.analyzeAll(&module);
        try zcu.checkExportCollisions();
        if (try zcu.finalizeNames(arena)) |p| {
            pins.* = p;
            return error.NamesRerun;
        }
        if (opts.is_test) Sema.populateTestFunctions(&zcu) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
        const text = if (zcu.failed()) null else try module.finish();
        try loadedInputs(arena, &fe, &zcu, null, host);
        if (text) |t| {
            errdefer gpa.free(t);
            if (!try host.analyzed()) {
                gpa.free(t);
                return null;
            }
            return .{ .llvm_ir = t };
        }
        try diags.appendSlice(arena, try zcu.diagnostics(arena, paths));
        return stop(host, diags.items);
    }
    const own_mem_now = own_mem.* orelse (if (inc_opt) |i| i.prevOwnMem() else null) orelse Emit.predictOwnMem(&fe);
    if (inc_opt) |i| {
        i.setOwnMem(own_mem_now);
        if (mode != .off) try i.useDonor(&fe);
        try i.seedErrors(&zcu);
    }

    var emit: Emit = .init(gpa, &zcu);
    defer emit.deinit();
    var image: []u8 = &.{};
    if (opts.cache == null) emit.image = &image;
    emit.obj = opts.object;
    emit.own_mem = own_mem_now;
    emit.entry_name = opts.entry;
    if (target == .aarch64_macos) emit.macos_min = opts.target.os.version_range.semver.min;
    emit.enableInlining(inline_ir.budget, false);
    var link_inputs: ElfInput = .{ .arena = arena, .objects = .empty, .archives = .empty, .defs = .empty, .visibility = .empty, .commons = .empty, .groups = .empty, .undefs = .empty, .errors = .empty, .shared = false, .dynamic = false, .shared_libs = &.{}, .lld = false, .arch = if (target.arch() == .aarch64) .aarch64 else .x86_64 };
    var macho_inputs: MachOInput = .{ .arena = arena, .objects = .empty, .archives = .empty, .defs = .empty, .commons = .empty, .undefs = .empty, .errors = .empty };
    const target_inputs: Emit.Inputs = if (target == .aarch64_macos) .{ .macho = &macho_inputs } else .{ .elf = &link_inputs };
    emit.has_inputs = opts.inputs.len != 0;
    var checks: Checks = .{ .gpa = gpa, .io = io };
    defer checks.deinit();
    if (opts.unproven) emit.checks = &checks;
    try emit.startPool((std.Thread.getCpuCount() catch 1) - 1, null, false);
    if (inc_opt) |i| try i.beginReplay(&fe, &zcu, &emit, mode);
    const lazy = if (zcu.replay) |r| r.lazy else false;
    // A lazy edit build relinks from the manifest, which reads the inputs
    // itself (`Incremental.linkFrom`).
    if (opts.inputs.len != 0 and !lazy) {
        for (opts.inputs) |in| if (in.archive) try target_inputs.addArchive(in.name, in.bytes, false) else try target_inputs.addObject(in.name, in.bytes);
        emit.inputs = target_inputs;
    }
    try zcu.lint_covered.resize(gpa, fe.files.items.len, false);
    try zcu.analyzeAll(&emit);
    try zcu.checkExportCollisions();
    if (try zcu.finalizeNames(arena)) |p| {
        pins.* = p;
        if (inc_opt) |i| i.endReplay();
        return error.NamesRerun;
    }
    // Once: the second build fixes the set to what the first one found.
    if (own_mem.* == null and !zcu.failed()) {
        const defined = Emit.ownMemDefined(&zcu);
        if (defined != own_mem_now) {
            own_mem.* = defined;
            if (inc_opt) |i| i.endReplay();
            return error.OwnMemRerun;
        }
    }
    if (zcu.failed()) if (inc_opt) |i| try i.checkLazyErrors();
    // A lazy edit build leaves the test list as the last build linked it.
    if (opts.is_test and !lazy) Sema.populateTestFunctions(&zcu) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {},
    };
    if (zcu.failed()) try diags.appendSlice(arena, try zcu.diagnostics(arena, paths));
    try loadedInputs(arena, &fe, &zcu, inc_opt, host);
    if (diags.items.len != 0) return stop(host, diags.items);
    if (opts.cache == null and !try host.analyzed()) return null;

    const ready = try emit.finish();
    if (zcu.failed()) return stop(host, try zcu.diagnostics(arena, paths));
    if (!ready) return stop(host, &.{});
    if (opts.unproven) try host.checked(try ownChecks(arena, paths, &fe, &zcu, &checks));
    if (opts.cache) |c| {
        const path = c.alt_output orelse c.output;
        const linked = if (inc_opt) |i| linked: {
            if (try i.finishLazy(&fe, &zcu, &emit, cwd, path)) |ok| break :linked ok;
            // Recorded while it links, and kept only if the link succeeds.
            i.startRecord(&fe, &zcu, &emit);
            const ok = try emit.link(io, cwd, path);
            i.finishRecord(ok);
            if (ok) i.noteOutput(cwd, path);
            break :linked ok;
        } else try emit.link(io, cwd, path);
        if (linked) return .{ .written = .{ .unchanged = false } };
    } else if (try emit.link(io, cwd, "a.out")) return .{ .image = image };
    return stop(host, if (emit.link_diagnostic) |d| try arena.dupe(diag.Diagnostic, &.{d}) else &.{});
}

/// The checks in the program's own files, in source order.
fn ownChecks(arena: Allocator, paths: diag.Paths, fe: *const Frontend, zcu: *const Zcu, checks: *const Checks) ![]const Check {
    var out: std.ArrayList(Check) = .empty;
    var path: std.ArrayList(u8) = .empty;
    for (checks.sites.keys(), checks.sites.values()) |site, n| {
        const f = zcu.file(site.file);
        try Incremental.inputPath(arena, &path, fe, f.module, f.sub_path);
        const shown, const in_lib = try paths.display(arena, path.items);
        if (in_lib) continue;
        try out.append(arena, .{
            .path = try arena.dupe(u8, shown),
            .line = site.line + 1,
            .column = site.column + 1,
            .message = Checks.kinds.get(zcu.ip.stringSlice(site.handler)).?,
            .copies = n.copies,
            .left = n.left,
            .index = if (n.bounds) |b| if (b.index) |i| .{ .signedness = i.signedness, .bits = i.bits } else null else null,
            .len = if (n.bounds) |b| b.len else null,
        });
    }
    std.mem.sort(Check, out.items, {}, struct {
        fn before(_: void, a: Check, b: Check) bool {
            return switch (std.mem.order(u8, a.path, b.path)) {
                .lt => true,
                .gt => false,
                .eq => if (a.line != b.line) a.line < b.line else if (a.column != b.column) a.column < b.column else std.mem.lessThan(u8, a.message, b.message),
            };
        }
    }.before);
    return out.items;
}

/// What this build opened, and what the last one recorded, for a build that
/// opened only what an edit made it analyze.
fn loadedInputs(arena: Allocator, fe: *const Frontend, zcu: ?*const Zcu, inc: ?*const Incremental, host: anytype) !void {
    if (inc) |i| if (i.donor == null) if (i.prev) |*m| try recordedInputs(m, host);
    var path: std.ArrayList(u8) = .empty;
    for (fe.files.items) |*f| {
        try Incremental.inputPath(arena, &path, fe, f.module, f.sub_path);
        try host.input(path.items);
    }
    if (zcu) |z| for (z.embed_files.values()) |f| {
        try Incremental.inputPath(arena, &path, fe, f.module, f.sub_path);
        try host.input(path.items);
    };
}

/// The link inputs are the host's own.
fn recordedInputs(m: *const Manifest, host: anytype) !void {
    for (0..m.inputCount()) |n| {
        if (Incremental.isLinkInput(m.inputKey(@intCast(n)))) continue;
        _, const path = m.input(@intCast(n));
        try host.input(path);
    }
}

/// Reports a failed build. The host copies what it keeps.
fn stop(host: anytype, diags: []const diag.Diagnostic) !?Result {
    try host.failed(diags);
    return null;
}
