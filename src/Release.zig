//! The release modes for x86_64-linux: a compilation's Zig code as LLVM IR
//! (`llvm_ir/Module.zig`), and as the object that LLVM's tools make of it
//! (`LlvmTools.zig`). `compilation.compileRelease` links it.
//!
//! Every build analyzes the whole program. LLVM's work is kept under the
//! hash of its input, so that an edit that changes no code costs none.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const Builtin = @import("Builtin.zig");
const compilation = @import("compilation.zig");
const Core = @import("Core.zig");
const diag = @import("diag.zig");
const Frontend = @import("Frontend.zig");
const Incremental = @import("Incremental.zig");
const Archive = @import("link/Archive.zig");
const LlvmTools = @import("LlvmTools.zig");

/// A file the build read, and the hash of its contents then.
pub const Source = struct { path: []const u8, hash: Frontend.Hash };

// ast-grep-ignore: public-struct-field-default -- result: an object or errors
pub const Built = struct {
    /// The object's path in the local cache, unless there are errors.
    object: []const u8 = "",
    errors: []const diag.Diagnostic = &.{},
    sources: []const Source,
};

/// The object of `job`'s Zig code. Without `generate`, only its errors.
pub fn compile(init: std.process.Init, job: *const compilation.Job, frontend: Frontend.Options, generate: bool) !Built {
    const arena = init.arena.allocator();
    const io = init.io;
    const opts = &job.opts;
    const exe = !opts.command.isObj() and opts.command != .build_lib;
    const static = exe and !opts.link_libc;
    var host: Host = .init(arena);
    const ir = try emit(init, job, &host, .{
        .zig_lib_dir = job.zig_lib_dir,
        .frontend = frontend,
        .zir_cache = job.cache_dirs,
        .target = undefined,
        .backend = opts.zigBackend(),
        .output = if (exe) .Exe else if (opts.command == .build_lib) .Lib else .Obj,
        .object = true,
        .link_libc = opts.link_libc,
        .link_libcpp = opts.link_libcpp,
        .single_threaded = opts.single_threaded,
        .is_test = opts.command.isTest(),
        .test_filters = opts.test_filters,
        .entry = null,
        .inputs = &.{},
        .release = without(.{
            .safe = opts.optimize == .safe,
            .facts = .{},
            .comp_dir = try std.process.currentPathAlloc(io, arena),
            .executable = static,
            .debug_info = !opts.strip,
            .unwind_tables = opts.unwind_tables != .none,
            .merge = true,
            .thread = true,
            .prune = true,
            .forward = true,
            .in_result = true,
        }, init.environ_map.get("BS_LLVM_WITHOUT") orelse ""),
        .rt_root = null,
    }) orelse return .{ .errors = host.errors, .sources = host.sources.items };
    defer init.gpa.free(ir);
    if (opts.emit_llvm_ir) |path| Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = ir }) catch |err|
        diag.fatal("unable to write '{s}': {t}", .{ path, err });
    if (!generate) return .{ .sources = host.sources.items };
    const small = opts.optimize == .small;
    const path = try objectPath(arena, job.cache_dirs.local, &.{ ir, if (static) "static" else "pic", if (small) "small" else "" });
    return switch (try toObject(init, ir, path, .{ .static = static, .sections = false, .small = small })) {
        .path => |p| .{ .object = p, .sources = host.sources.items },
        .errors => |e| .{ .errors = e, .sources = host.sources.items },
    };
}

/// `options` without what `names` lists, separated by commas: `Facts` fields,
/// `all` of them, or steps. For measuring and testing.
fn without(options: Core.llvm.Options, names: []const u8) Core.llvm.Options {
    var o = options;
    var it = std.mem.tokenizeScalar(u8, names, ',');
    while (it.next()) |name| {
        if (std.mem.eql(u8, name, "all")) o.facts = .none;
        inline for (@typeInfo(Core.llvm.Facts).@"struct".field_names) |field| {
            if (std.mem.eql(u8, name, field)) @field(o.facts, field) = false;
        }
        inline for (.{ "merge", "forward", "prune", "thread", "in_result" }) |step| {
            if (std.mem.eql(u8, name, step)) @field(o, step) = false;
        }
    }
    return o;
}

pub const File = union(enum) { path: []const u8, errors: []const diag.Diagnostic };

/// An archive of `lib/compiler_rt.zig`'s object, in ReleaseFast as
/// upstream's. It is made again when compiler_rt's own files change, or bs
/// does.
pub fn compilerRt(init: std.process.Init, job: *const compilation.Job) !File {
    const arena = init.arena.allocator();
    const io = init.io;
    const opts = &job.opts;
    const cwd = Io.Dir.cwd();
    const lib = job.zig_lib_dir;
    const root = try Io.Dir.path.join(arena, &.{ lib, "compiler_rt.zig" });
    const static = !opts.link_libc and !opts.dynamic;
    var key: std.ArrayList([]const u8) = .empty;
    const code = opts.code.runtime();
    // The seed names this bs.
    const seed, _ = try Incremental.compilationKey(arena, io, &.{}, lib, opts.bs_target.name());
    try key.appendSlice(arena, &.{ "compiler_rt", std.mem.asBytes(&seed), opts.cpu.model.name, std.mem.sliceAsBytes(&opts.cpu.features.ints), if (static) "static" else "pic", try arena.print("{any}", .{code}) });
    try key.append(arena, try cwd.readFileAlloc(io, root, arena, .limited(1 << 24)));
    var names: std.ArrayList([]const u8) = .empty;
    var dir = try cwd.openDir(io, try Io.Dir.path.join(arena, &.{ lib, "compiler_rt" }), .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walk(arena);
    defer walker.deinit();
    while (try walker.next(io)) |entry| if (entry.kind == .file) try names.append(arena, try arena.dupe(u8, entry.path));
    std.mem.sortUnstable([]const u8, names.items, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lessThan);
    for (names.items) |path| try key.appendSlice(arena, &.{ path, try dir.readFileAlloc(io, path, arena, .limited(1 << 24)) });
    const object = try objectPath(arena, job.cache_dirs.global, key.items);
    const archive = try arena.print("{s}.a", .{object[0 .. object.len - ".o".len]});
    if (cwd.access(io, archive, .{})) |_| return .{ .path = archive } else |_| {}

    var host: Host = .init(arena);
    const ir = try emit(init, job, &host, try runtimeOptions(init, job, root)) orelse return .{ .errors = host.errors };
    defer init.gpa.free(ir);
    switch (try toObject(init, ir, object, .{ .static = static, .sections = true, .small = false })) {
        .errors => |e| return .{ .errors = e },
        .path => {},
    }
    const bytes = try cwd.readFileAlloc(io, object, arena, .limited(1 << 30));
    try Archive.write(init.gpa, io, cwd, archive, &.{.{ .name = "compiler_rt.o", .bytes = bytes }});
    return .{ .path = archive };
}

/// How a program's `job` compiles code of compiler_rt's from
/// `root_src_path`: in ReleaseFast, as upstream, for `job`'s target.
pub fn runtimeOptions(init: std.process.Init, job: *const compilation.Job, root_src_path: []const u8) !Core.Options {
    const arena = init.arena.allocator();
    const opts = &job.opts;
    return .{
        .zig_lib_dir = job.zig_lib_dir,
        .frontend = .{
            .root_src_path = root_src_path,
            .builtin_dir = try Builtin.writeToCache(arena, init.io, try Io.Dir.path.join(arena, &.{ job.cache_dirs.global, "bs" }), .{
                .output_mode = .Obj,
                .is_test = false,
                .single_threaded = false,
                .linux = opts.linux,
                .cpu = opts.cpu,
                .target = opts.bs_target,
                .optimize = .fast,
                .zig_backend = .stage2_llvm,
                .error_tracing = false,
                .valgrind = false,
                .strip = true,
            }),
            .optimize = .fast,
            .error_tracing = false,
            .no_builtin = true,
            .code = opts.code.runtime(),
        },
        .zir_cache = job.cache_dirs,
        .target = undefined,
        .backend = .stage2_llvm,
        .output = .Obj,
        .object = true,
        .link_libc = false,
        .link_libcpp = false,
        .single_threaded = false,
        .is_test = false,
        .test_filters = &.{},
        .entry = null,
        .inputs = &.{},
        .release = .{
            .safe = false,
            .facts = .{},
            .comp_dir = job.zig_lib_dir,
            .executable = false,
            .debug_info = false,
            .unwind_tables = false,
            .merge = true,
            .thread = true,
            .prune = true,
            .forward = true,
            .in_result = true,
        },
        .rt_root = null,
    };
}

/// `Core.compile`'s host.
pub const Host = struct {
    arena: Allocator,
    sources: std.ArrayList(Source),
    errors: []const diag.Diagnostic,

    pub fn init(arena: Allocator) Host {
        return .{ .arena = arena, .sources = .empty, .errors = &.{} };
    }

    pub fn input(h: *Host, path: []const u8, hash: Frontend.Hash) !void {
        try h.sources.append(h.arena, .{ .path = try h.arena.dupe(u8, path), .hash = hash });
    }

    pub fn analyzed(_: *Host) !bool {
        return true;
    }

    pub fn failed(h: *Host, diags: []const diag.Diagnostic) !void {
        h.errors = try compilation.dupeDiagnostics(h.arena, diags);
    }
};

/// The LLVM IR of a compilation for `job`'s target, owned by `init.gpa`, or
/// null: `host` has the errors.
pub fn emit(init: std.process.Init, job: *const compilation.Job, host: *Host, options: Core.Options) !?[]u8 {
    var o = options;
    o.target = job.opts.linux.?;
    o.target.cpu = job.opts.cpu;
    const result = try Core.compile(init.gpa, host.arena, init.io, &o, host) orelse {
        if (host.errors.len == 0) host.errors = &.{.{ .loc = null, .msg = "the compilation failed without an error, a bug in bs" }};
        return null;
    };
    return result.llvm_ir;
}

fn toObject(init: std.process.Init, ir: []const u8, path: []const u8, options: LlvmTools.Options) !File {
    const arena = init.arena.allocator();
    var errors: Io.Writer.Allocating = .init(arena);
    const tools = LlvmTools.find(arena, init.io, init.environ_map, &errors.writer) catch |err| return failure(arena, err, errors.written());
    _ = tools.compile(arena, init.io, ir, path, options, &errors.writer) catch |err| return failure(arena, err, errors.written());
    return .{ .path = path };
}

fn failure(arena: Allocator, err: anyerror, text: []const u8) !File {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    const msg = if (text.len == 0) try arena.print("unable to run LLVM's tools: {t}", .{err}) else std.mem.trimEnd(u8, text, "\n");
    return .{ .errors = try arena.dupe(diag.Diagnostic, &.{.{ .loc = null, .msg = msg }}) };
}

/// Where LLVM's object for `key` is kept.
fn objectPath(arena: Allocator, cache_dir: []const u8, key: []const []const u8) ![]const u8 {
    var hash: std.crypto.hash.Blake3 = .init(.{});
    hashPart(&hash, LlvmTools.version);
    for (key) |part| hashPart(&hash, part);
    var digest: [16]u8 = undefined;
    hash.final(&digest);
    return arena.print("{s}/bs/llvm/{x}.o", .{ cache_dir, &digest });
}

fn hashPart(hash: *std.crypto.hash.Blake3, bytes: []const u8) void {
    hash.update(std.mem.asBytes(&bytes.len));
    hash.update(bytes);
}
