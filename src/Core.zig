//! bs's compiler as a library: Frontend, Zcu and Emit run as `main` runs
//! them, but every file comes through the caller's `Io` and the image goes
//! to memory. There is no cache, no lint and no C import. bs2's
//! CoreSession is the only caller.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Builtin = @import("Builtin.zig");
const inline_ir = @import("codegen/inline.zig");
pub const diag = @import("diag.zig");
const Emit = @import("Emit.zig");
pub const Frontend = @import("Frontend.zig");
const ElfInput = @import("link/ElfInput.zig");
const Sema = @import("Sema.zig");
const Zcu = @import("Zcu.zig");

pub const Input = struct { name: []const u8, bytes: []const u8, archive: bool };

/// The paths in `frontend` are the caller's `Io`'s.
pub const Options = struct {
    zig_lib_dir: []const u8,
    frontend: Frontend.Options,
    cpu: std.Target.Cpu,
    output: Builtin.OutputMode,
    /// Leave libc and the inputs to a later link: an executable's image is
    /// then an object that exports `main`.
    link_libc: bool,
    single_threaded: bool,
    pie: bool,
    is_test: bool,
    test_filters: []const []const u8,
    entry: ?[]const u8,
    /// An executable's objects and archives, in link order.
    inputs: []const Input,
};

/// Compiles for x86_64-linux in Debug. `host.analyzed(diagnostics)` is
/// called once analysis is done and returns whether to link; diagnostics
/// live in `arena`. Returns the image, owned by `gpa`, or null if the build
/// failed or the host stopped it.
pub fn compile(gpa: Allocator, arena: Allocator, io: Io, opts: *const Options, host: anytype) !?[]u8 {
    var pins: ?*const Zcu.NamePins = null;
    var own_mem: ?Emit.OwnMem = null;
    // As `main.compile`: a build learns what it needed to know before it
    // began at most once per fact.
    while (true) return attempt(gpa, arena, io, opts, host, &pins, &own_mem) catch |err| switch (err) {
        error.NamesRerun, error.OwnMemRerun => continue,
        else => return err,
    };
}

fn attempt(gpa: Allocator, arena: Allocator, io: Io, opts: *const Options, host: anytype, pins: *?*const Zcu.NamePins, own_mem: *?Emit.OwnMem) !?[]u8 {
    // Locations keep the caller's paths, those in the lib directory
    // relative to it (`diag.Paths.display`).
    const paths: diag.Paths = .{ .lib_dir = opts.zig_lib_dir, .cwd = "/", .io = io };
    var fe: Frontend = try .init(gpa, io, opts.zig_lib_dir, opts.frontend);
    defer fe.deinit();
    var errors: std.zig.ErrorBundle.Wip = try .init(gpa);
    defer errors.deinit();
    const loaded = try fe.loadAll(&errors);
    var bundle = try errors.toOwnedBundle("");
    defer bundle.deinit(gpa);
    var diags: std.ArrayList(diag.Diagnostic) = .empty;
    if (bundle.errorMessageCount() != 0) try diag.fromBundle(arena, paths, bundle, &diags);
    if (!loaded) return stop(host, diags.items);

    var zcu: Zcu = try .init(gpa, io, &fe);
    defer zcu.deinit();
    zcu.ip.target = .x86_64_linux;
    zcu.is_test = opts.is_test;
    zcu.name_pins = pins.*;
    zcu.single_threaded = opts.single_threaded;
    zcu.cpu = opts.cpu;
    zcu.backend = .stage2_x86_64;
    zcu.link_libc = opts.link_libc;
    zcu.test_filters = opts.test_filters;
    const own_mem_now = own_mem.* orelse Emit.predictOwnMem(&fe);

    var emit: Emit = .init(gpa, &zcu);
    defer emit.deinit();
    var image: []u8 = &.{};
    emit.image = &image;
    emit.obj = opts.output != .Exe or opts.link_libc;
    emit.own_mem = own_mem_now;
    emit.pic = if (opts.pie) .pie else if (opts.link_libc) .pic else .none;
    emit.entry_name = opts.entry;
    emit.enableInlining(inline_ir.budget, false);
    var link_inputs: ElfInput = .{ .arena = arena, .objects = .empty, .archives = .empty, .defs = .empty, .visibility = .empty, .commons = .empty, .groups = .empty, .undefs = .empty, .errors = .empty, .shared = false, .dynamic = false, .shared_libs = &.{}, .lld = false, .arch = .x86_64 };
    emit.has_inputs = opts.inputs.len != 0;
    try emit.startPool((std.Thread.getCpuCount() catch 1) - 1, null, false);
    if (opts.inputs.len != 0) {
        for (opts.inputs) |in| if (in.archive) try link_inputs.addArchive(in.name, in.bytes, false) else try link_inputs.addObject(in.name, in.bytes);
        emit.inputs = .{ .elf = &link_inputs };
    }
    try zcu.lint_covered.resize(gpa, fe.files.items.len, false);
    try zcu.analyzeAll(&emit);
    try zcu.checkExportCollisions(false);
    if (try zcu.finalizeNames(arena)) |p| {
        pins.* = p;
        return error.NamesRerun;
    }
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
    if (diags.items.len != 0) return stop(host, diags.items);
    if (!try host.analyzed(&.{})) return null;

    const ready = try emit.finish();
    if (zcu.failed()) return stop(host, try zcu.diagnostics(arena, paths));
    if (!ready or !try emit.link(io, .cwd(), "a.out")) return stop(host, if (emit.link_diagnostic) |d| try arena.dupe(diag.Diagnostic, &.{d}) else &.{});
    return image;
}

/// Reports a failed build. The host copies what it keeps.
fn stop(host: anytype, diags: []const diag.Diagnostic) !?[]u8 {
    try host.failed(diags);
    return null;
}
