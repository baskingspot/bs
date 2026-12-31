//! `bs translate-c`: translates a C header (or source) to Zig with
//! upstream's translate-c (`lib/compiler/translate-c`, on Aro), which bs
//! builds itself, as `bs build` does the build runner. `b.addTranslateC`
//! runs it as `bs translate-c <flags> <file> --listen=-` and imports the
//! output, `<local cache>/o/<digest>/<stem>.zig`, as a module.
//!
//! The arguments that reach Aro are upstream's (`Compilation.translateC`
//! with `addCommonCCArgs(.aro)`) for bs's target: Debug, the baseline
//! CPU, and with `-lc` (always on macOS) libc's headers: the system's
//! for the native ABI (on macOS the SDK's), as upstream's, else those of
//! the zig lib directory (`CSource.libcIncludeDirs`;
//! docs/slop/architecture.md, "C interop").
//!
//! A translation record, `<local cache>/bs/tc/<key>`, lists every file
//! Aro read (from its `-MD` depfile) with its stat and content hash, and
//! the output's hash. The key covers the translate-c binary, the
//! working directory, the source path and the arguments, not the files'
//! contents, so the output stays at one path across header edits, and a
//! build whose files all stat as recorded runs nothing.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;
const builtin = @import("builtin");
const build_options = @import("build_options");

const BuildRunner = @import("build_runner.zig");
const CInclude = @import("c_include.zig");
const cache = @import("cache.zig");
const CSource = @import("CSource.zig");
const diag = @import("diag.zig");
const Frontend = @import("Frontend.zig");
const Incremental = @import("Incremental.zig");
const InternPool = @import("InternPool.zig");
const options = @import("options.zig");
const protocol = @import("protocol.zig");
const ToolRecord = @import("tool_record.zig");
const toolchain = @import("toolchain.zig");

const Request = struct {
    source: []const u8,
    target: InternPool.Target,
    link_libc: bool,
    /// The target's glibc, which the target triple names: the native
    /// system's without `-target`, as upstream's native target, with or
    /// without `-lc`; null for musl and none ABIs.
    glibc_version: ?std.SemanticVersion,
    /// aarch64-macos: the macOS versions (`options.Options.macos_version`):
    /// the native system's without `-target`, as upstream's.
    macos_version: std.SemanticVersion.Range,
    /// A musl target (`x86_64-linux` is one), with or without `-lc`: the
    /// triple's ABI, and with `-lc` musl's headers, not
    /// position-independent, as upstream's.
    musl: bool,
    /// `-mcpu`, as for a compilation (`cpu.resolve`): it sets the macros
    /// the headers see (`__SSE4_1__`).
    cpu: std.Target.Cpu,
    /// The user's C flags (include directories, macros), in order.
    cc_args: []const []const u8,
    /// `std.zig.system.NativePaths`' include directories, after libc's:
    /// upstream's `native_system_include_paths`, which a native target
    /// gets when the command names system libraries.
    native_includes: []const []const u8 = &.{},
    /// The native ABI (no `-target`): libc's headers are the system's
    /// (`CSource.libcIncludeDirs`), as upstream's.
    native_abi: bool = false,
    listen: bool,
    zig_lib: []const u8,
    cache_dirs: Frontend.CacheDirs,
    build_root: ?[]const u8,
    unsupported: ?[]const u8,
};

/// C flags that take a parameter, passed to Aro as given.
const cc_flags_with_arg: std.StaticStringMap(void) = .initComptime(.{
    .{"-I"}, .{"-isystem"}, .{"-iquote"}, .{"-idirafter"}, .{"-iframework"}, .{"-F"}, .{"-D"}, .{"-include"}, .{"--embed-dir"},
});

/// Options of `zig translate-c` that change nothing bs translates.
const ignored_flags: std.StaticStringMap(void) = .initComptime(.{
    .{"-fno-PIC"},          .{"-fPIC"},                .{"-fno-PIE"},      .{"-fPIE"},            .{"-fsingle-threaded"}, .{"-fno-single-threaded"},
    .{"-freference-trace"}, .{"-fno-reference-trace"}, .{"-fstack-check"}, .{"-fno-stack-check"},
});
const ignored_flags_with_arg: std.StaticStringMap(void) = .initComptime(.{
    .{"--name"}, .{"--color"}, .{"--error-limit"}, .{"--debug-log"},
});

fn parse(init: std.process.Init, args: []const []const u8) !Request {
    const arena = init.arena.allocator();
    const io = init.io;
    var source: ?[]const u8 = null;
    var cc_args: std.ArrayList([]const u8) = .empty;
    var named_libs = false;
    var opts: options.Options = .{ .command = .build_exe, .root_src_path = "" };
    var mcpu: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--listen=-")) {
            opts.listen = true;
        } else if (std.mem.eql(u8, arg, "-target")) {
            opts.target = options.nativeTarget(next(args, &i));
        } else if (std.mem.eql(u8, arg, "-mcpu") or std.mem.startsWith(u8, arg, "-mcpu=")) {
            mcpu = if (arg.len > "-mcpu".len) arg["-mcpu=".len..] else next(args, &i);
        } else if (std.mem.eql(u8, arg, "--zig-lib-dir")) {
            opts.zig_lib_dir = next(args, &i);
        } else if (std.mem.eql(u8, arg, "--cache-dir")) {
            opts.cache_dir = next(args, &i);
        } else if (std.mem.eql(u8, arg, "--global-cache-dir")) {
            opts.global_cache_dir = next(args, &i);
        } else if (std.mem.eql(u8, arg, "--build-root")) {
            opts.build_root = next(args, &i);
        } else if (std.mem.eql(u8, arg, "-cflags")) {
            // Flags for C source files, of which translate-c has none
            // (upstream ignores them too).
            while (i + 1 < args.len and !std.mem.eql(u8, args[i + 1], "--")) i += 1;
            i += 1;
        } else if (std.mem.startsWith(u8, arg, "-O")) {
            // bs builds only Debug, so headers see Debug's macros (no
            // NDEBUG), as the code they are compiled into.
            if (arg.len == 2) i += 1;
        } else if (std.mem.startsWith(u8, arg, "-l")) {
            // glibc's libraries link libc; other libraries (the build
            // runner passes pkg-config's) add the native include
            // directories, as upstream's `want_native_include_dirs`.
            if (options.isGlibcLib(arg[2..])) opts.link_libc = true else if (!options.isLibcppLib(arg[2..])) named_libs = true;
        } else if (std.mem.startsWith(u8, arg, "-needed-l") or std.mem.startsWith(u8, arg, "-weak-l") or
            std.mem.startsWith(u8, arg, "-search_") or std.mem.eql(u8, arg, "-pthread"))
        {
            // Link options, which translate-c ignores, as upstream.
        } else if (std.mem.eql(u8, arg, "-L") or std.mem.eql(u8, arg, "-rpath")) {
            _ = next(args, &i);
        } else if (std.mem.startsWith(u8, arg, "-L")) {
            // A library directory, as above.
        } else if (cc_flags_with_arg.has(arg)) {
            try cc_args.appendSlice(arena, &.{ arg, next(args, &i) });
        } else if (std.mem.startsWith(u8, arg, "-I") or std.mem.startsWith(u8, arg, "-D") or std.mem.startsWith(u8, arg, "-U")) {
            try cc_args.append(arena, arg);
        } else if (ignored_flags.has(arg)) {
            // Changes nothing bs translates.
        } else if (ignored_flags_with_arg.has(arg)) {
            _ = next(args, &i);
        } else if (std.mem.startsWith(u8, arg, "-")) {
            options.setUnsupported(&opts, "bs does not support the option '{s}' for translate-c", arena, .{arg});
        } else if (source == null) {
            source = arg;
        } else {
            diag.fatal("unexpected extra parameter: {s}", .{arg});
        }
    }
    const target = opts.target orelse "native";
    var native_includes: []const []const u8 = &.{};
    options.checkTarget(&opts, arena, io, target);
    if (named_libs and opts.unsupported == null and std.mem.eql(u8, target, "native") and builtin.os.tag == .linux) {
        if (std.zig.system.resolveTargetQuery(io, .{})) |native| {
            if (std.zig.system.NativePaths.detect(arena, io, &native, init.environ_map)) |paths| {
                native_includes = paths.include_dirs.items;
            } else |_| {}
        } else |_| {}
    }
    if (opts.link_libc and opts.unsupported == null and opts.bs_target != .aarch64_macos) options.resolveGlibc(&opts, arena);
    // The CPU of the code bs compiles the headers into.
    options.resolveCpu(&opts, arena, io, mcpu);
    // Darwin always links libc (libSystem), as upstream's
    // `requiresLibC`, so its headers are always on the include path.
    if (opts.bs_target == .aarch64_macos) opts.link_libc = true;
    const cache_dirs = Frontend.resolveCacheDirs(arena, io, init.environ_map, .{ .local = opts.cache_dir, .global = opts.global_cache_dir });
    const zig_lib = try toolchain.libDir(arena, io, init.environ_map, cache_dirs.global, opts.zig_lib_dir);
    return .{
        .source = source orelse if (opts.unsupported != null) "" else diag.fatal("expected a C source file to translate", .{}),
        .target = opts.bs_target,
        .link_libc = opts.link_libc,
        .glibc_version = opts.glibc_version,
        .macos_version = opts.macos_version,
        .musl = if (opts.linux) |t| t.abi == .musl else false,
        .cpu = opts.cpu,
        .cc_args = cc_args.items,
        .native_includes = native_includes,
        .native_abi = std.mem.eql(u8, target, "native"),
        .listen = opts.listen,
        .zig_lib = zig_lib,
        .cache_dirs = cache_dirs,
        .build_root = opts.build_root,
        .unsupported = opts.unsupported,
    };
}

fn next(args: []const []const u8, i: *usize) []const u8 {
    i.* += 1;
    if (i.* >= args.len) diag.fatal("expected parameter after {s}", .{args[i.* - 1]});
    return args[i.*];
}

pub fn run(init: std.process.Init, args: []const []const u8) !void {
    const req = try parse(init, args);
    if (req.listen) return serve(init, &req);
    if (req.unsupported) |msg| diag.fatal("{s}", .{msg});
    const r = try translate(init, &req);
    const io = init.io;
    if (r.errors) |body| {
        var bundle = try std.zig.Server.allocErrorBundle(init.gpa, body);
        defer bundle.deinit(init.gpa);
        bundle.renderToStderr(io, .{}, std.zig.Color.settingFromEnvironment(init.environ_map)) catch {}; // ziglint-ignore: Z026 -- stderr is where it would be reported
        std.process.exit(1);
    }
    const contents = try Io.Dir.cwd().readFileAlloc(io, r.out_path, init.arena.allocator(), .unlimited);
    try Io.File.stdout().writeStreamingAll(io, contents);
}

fn serve(init: std.process.Init, req: *const Request) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    var in_buf: [256]u8 = undefined;
    var out_buf: [4096]u8 = undefined;
    var in = Io.File.stdin().readerStreaming(io, &in_buf);
    var out = Io.File.stdout().writerStreaming(io, &out_buf);
    var server: std.zig.Server = .{ .in = &in.interface, .out = &out.interface };
    try server.serveStringMessage(.zig_version, toolchain.version);
    try server.serveConfig(.{ .flags = .{
        .output_mode = .Obj,
        .link_mode = if (req.link_libc and !req.musl) .dynamic else .static,
        .link_libc = req.link_libc,
        .link_libcpp = false,
        .link_libunwind = false,
        .pie = false,
    } });
    while (try protocol.nextUpdate(&server)) {
        if (req.unsupported) |msg| {
            try protocol.serveUnsupported(&server, init.gpa, msg);
            continue;
        }
        const r = try translate(init, req);
        const prefixed = try protocol.prefixInputs(arena, io, r.inputs, .{
            .zig_lib_dir = req.zig_lib,
            .cache_dirs = req.cache_dirs,
            .build_root = req.build_root,
        });
        if (prefixed.len != 0) try server.serveStringMessage(.file_system_inputs, prefixed);
        if (r.errors) |body| {
            try server.serveStringMessage(.error_bundle, body);
        } else {
            try server.serveEmitDigest(&r.digest, .{ .flags = .{ .cache_hit = r.cache_hit } });
        }
    }
    std.process.exit(0);
}

const Result = struct {
    digest: [16]u8,
    cache_hit: bool,
    out_path: []const u8,
    /// The files Aro read, zero-separated, for `file_system_inputs`.
    inputs: []const u8,
    /// An ErrorBundle message body, when Aro reported errors.
    errors: ?[]const u8 = null,
};

fn translate(init: std.process.Init, req: *const Request) !Result {
    const arena = init.arena.allocator();
    const io = init.io;
    const cwd_path = try std.process.currentPathAlloc(io, arena);
    const cwd = Io.Dir.cwd();
    const start_ns = Io.Clock.real.now(io).toNanoseconds();
    const lib = try Io.Dir.path.resolveAlloc(arena, &.{ cwd_path, req.zig_lib });
    const global = try Io.Dir.path.resolveAlloc(arena, &.{ cwd_path, req.cache_dirs.global });
    const local = req.cache_dirs.local;

    const exe, const exe_hash, const use = try ensureBinary(init, lib, global);
    defer if (use) |f| f.close(io);

    // Upstream's arguments, with the depfile and output paths left for
    // last so that the key does not depend on them.
    var argv = try arguments(init, req, exe, lib, global);

    // The key: the binary's contents, which bs's code generation makes
    // (a new bs that builds the same bytes keeps the records), the working
    // directory and the arguments, and the source's path.
    var key_args: std.ArrayList([]const u8) = .empty;
    try key_args.appendSlice(arena, argv.items[1..]);
    try key_args.append(arena, try Io.Dir.path.resolveAlloc(arena, &.{ cwd_path, req.source }));
    const key = try ToolRecord.key(arena, io, "translate-c", &std.fmt.bytesToHex(@as([16]u8, @bitCast(exe_hash)), .lower), lib, key_args.items);
    const digest: [16]u8 = @bitCast(key);
    const hex = std.fmt.bytesToHex(digest, .lower);
    const record_path = try Io.Dir.path.join(arena, &.{ local, "bs", "tc", &hex });
    const out_dir = try Io.Dir.path.join(arena, &.{ local, "o", &hex });
    const source = try Io.Dir.path.resolveAlloc(arena, &.{ cwd_path, req.source });
    const out_path = try Io.Dir.path.join(arena, &.{ out_dir, try arena.print("{s}.zig", .{Io.Dir.path.stem(source)}) });

    var old: ?ToolRecord.Miss = null;
    if (try ToolRecord.check(arena, arena, io, record_path, out_path, start_ns, null)) |c| switch (c) {
        .hit => |inputs| return .{ .digest = digest, .cache_hit = true, .out_path = out_path, .inputs = try listed(arena, inputs) },
        .miss => |m| old = m,
    };

    // Translate into the local cache's `bs/tmp`, then move the output
    // into place.
    const tmp_dir = try Io.Dir.path.join(arena, &.{ local, "bs", "tmp" });
    try cwd.createDirPath(io, tmp_dir);
    var rand: [8]u8 = undefined;
    io.random(&rand);
    const tmp_base = try Io.Dir.path.join(arena, &.{ tmp_dir, &std.fmt.bytesToHex(rand, .lower) });
    const dep_path = try arena.print("{s}-tc.d", .{tmp_base});
    const tmp_out = try arena.print("{s}-tc.zig", .{tmp_base});
    defer cwd.deleteFile(io, dep_path) catch {};
    defer cwd.deleteFile(io, tmp_out) catch {};
    // The source as given, as upstream, so that diagnostics name it so.
    try argv.appendSlice(arena, &.{ "-MD", "-MV", "-MF", dep_path, req.source, "-o", tmp_out });
    if (init.environ_map.get("ZIG_VERBOSE_CC") != null) std.log.info("{f}", .{std.zig.SubprocessCommand{ .argv = argv.items }});
    const res = std.process.run(arena, io, .{
        .argv = argv.items,
        .environ_map = init.environ_map,
        .stdout_limit = .unlimited,
        .stderr_limit = .unlimited,
    }) catch |err| diag.fatal("unable to run translate-c ({s}): {t}", .{ exe, err });
    if (res.stderr.len != 0) try Io.File.stderr().writeStreamingAll(io, res.stderr);
    if (!res.term.success()) diag.fatal("translate-c failed ({f}) translating '{s}'", .{ res.term, source });
    if (res.stdout.len != 0) {
        // `--zig-integration` reports Aro's errors as one ErrorBundle
        // message on stdout.
        var reader: Io.Reader = .fixed(res.stdout);
        const hdr = reader.takeStruct(std.zig.Server.Message.Header, .little) catch diag.fatal("translate-c wrote an unreadable message", .{});
        const body = reader.take(hdr.bytes_len) catch diag.fatal("translate-c wrote a truncated message", .{});
        if (hdr.tag != .error_bundle) diag.fatal("unexpected message from translate-c: {t}", .{hdr.tag});
        return .{ .digest = digest, .cache_hit = false, .out_path = out_path, .inputs = if (old) |m| m.files else source, .errors = body };
    }

    var known: CInclude.Known = .init(arena);
    const inputs = ToolRecord.commit(arena, arena, io, &known, .{
        .record_path = record_path,
        .out_path = out_path,
        .tmp_out = tmp_out,
        .dep_path = dep_path,
        .argv = argv.items,
        .source = source,
        .old_output = if (old) |m| m.output_hash else null,
        .start_ns = start_ns,
    }) catch |err| diag.fatal("unable to record the translation of '{s}': {t}", .{ source, err });
    return .{ .digest = digest, .cache_hit = false, .out_path = out_path, .inputs = try listed(arena, inputs) };
}

/// Upstream's arguments, but for the depfile, the source and the output.
fn arguments(init: std.process.Init, req: *const Request, exe: []const u8, lib: []const u8, global: []const u8) !std.ArrayList([]const u8) {
    const arena = init.arena.allocator();
    const io = init.io;
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{
        exe,                                      "--zig-integration",
        try arena.print("--zig-lib={s}", .{lib}), "--",
        "-x",                                     "c",
        "-isystem",                               try Io.Dir.path.join(arena, &.{ lib, "compiler", "aro", "include" }),
    });
    // Darwin code is always position-independent.
    const macos = req.target == .aarch64_macos;
    try argv.appendSlice(arena, &.{
        if (macos) "-fPIE" else "-fno-PIE", if (req.link_libc and !req.musl) "-fPIC" else "-fno-PIC",
        "-gdwarf-4",                        "-gdwarf32",
        "-fno-lto",                         "-fhosted",
        "-nostdinc",
    });
    var target = if (macos) try CSource.macosTarget(io, req.macos_version) else target: {
        const query_text = if (req.glibc_version) |v| try arena.print("{t}-linux-gnu.{f}", .{ req.cpu.arch, v }) else try arena.print("{t}-linux-{s}", .{ req.cpu.arch, if (req.musl) "musl" else "none" });
        break :target try std.zig.system.resolveTargetQuery(io, try std.Target.Query.parse(.{ .arch_os_abi = query_text, .cpu_features = "baseline" }));
    };
    target.cpu = req.cpu;
    if (req.link_libc and !macos and !req.musl) try argv.append(arena, try arena.print("-D__GLIBC_MINOR__={d}", .{req.glibc_version.?.minor}));
    try argv.appendSlice(arena, &.{ "-isystem", try Io.Dir.path.join(arena, &.{ lib, "include" }) });
    const libc_dirs: CSource.LibcDirs = if (req.link_libc) try CSource.libcIncludeDirs(arena, io, init.environ_map, global, lib, &target, req.native_abi) else .{ .includes = &.{} };
    for (libc_dirs.includes) |d| try argv.appendSlice(arena, &.{ "-isystem", d });
    for (req.native_includes) |d| try argv.appendSlice(arena, &.{ "-isystem", d });
    for (libc_dirs.frameworks) |d| try argv.appendSlice(arena, &.{ "-iframework", d });
    const mcpu = try mcpuArg(arena, &target);
    try argv.appendSlice(arena, &.{ "-O0", "-target", try target.zigTriple(arena), mcpu });
    try argv.appendSlice(arena, req.cc_args);
    return argv;
}

fn listed(arena: Allocator, inputs: ToolRecord.Inputs) ![]const u8 {
    var list: std.ArrayList(u8) = .empty;
    var seen: CInclude.Missing.Seen = .empty;
    try inputs.append(arena, &list, &seen);
    return list.items;
}

/// Upstream's `-mcpu`: the model and every feature, each `+` or `-`.
fn mcpuArg(arena: Allocator, target: *const std.Target) ![]const u8 {
    var buf: std.ArrayList(u8) = .empty;
    try buf.print(arena, "-mcpu={s}", .{target.cpu.model.name});
    for (target.cpu.arch.allFeaturesList(), 0..) |feature, i| {
        const on = target.cpu.features.isEnabled(@intCast(i));
        try buf.print(arena, "{c}{s}", .{ "-+"[@intFromBool(on)], feature.name });
    }
    return buf.items;
}

/// Builds translate-c once per bs binary and zig lib directory, into
/// `<global cache>/bs/o/<hash>/translate-c`, as the build runner, and
/// returns its path and the hash of its contents, kept beside it in
/// `translate-c.hash` while the binary stats as the stamp says. Also
/// returns the directory's use (`cache.useTool`), held while the binary
/// runs.
fn ensureBinary(init: std.process.Init, lib: []const u8, global: []const u8) !struct { []const u8, cache.Hash, ?Io.File } {
    const arena = init.arena.allocator();
    const io = init.io;
    const seed, _ = try Incremental.compilationKey(arena, io, &.{}, lib, "x86_64-linux");
    const dir_hash = cache.hash(3, try std.mem.concat(arena, u8, &.{ std.mem.asBytes(&seed), lib }));
    const dir = try arena.print("{s}/bs/o/{x:0>32}", .{ global, dir_hash });
    const exe = try Io.Dir.path.join(arena, &.{ dir, "translate-c" });
    const stamp = try Io.Dir.path.join(arena, &.{ dir, "translate-c.stat" });
    const hash_path = try Io.Dir.path.join(arena, &.{ dir, "translate-c.hash" });
    const use = try cache.makeTool(io, dir);
    errdefer if (use) |f| f.close(io);
    // Upstream's mode for both modules. translate-c reads the token after a
    // macro's last where one ends in `->`, as ncurses' `CUR`: with safety
    // checks it panics. `-O` applies to the module that follows it.
    const mode = "-OReleaseFast";
    const compile_args: []const []const u8 = &.{
        "bs",
        "build-exe",
        "--name",
        "translate-c",
        "--zig-lib-dir",
        lib,
        "--cache-dir",
        global,
        "--global-cache-dir",
        global,
        mode,
        "--dep",
        "aro",
        try arena.print("-Mroot={s}/compiler/translate-c/main.zig", .{lib}),
        mode,
        try arena.print("-Maro={s}/compiler/aro/aro.zig", .{lib}),
    };
    const root = try arena.print("{s}/compiler/translate-c/main.zig", .{lib});
    const prog = std.Progress.start(io, .{ .root_name = "Compiling translate-c (first time setup)" });
    defer prog.end();
    try BuildRunner.compileTool(init, dir, compile_args, prog, "translate-c", root, try arena.print("{s}/compiler", .{lib}));
    // The binary's contents, hashed again only when it changed.
    if (BuildRunner.toolUnchanged(io, exe, stamp)) if (readHash(io, hash_path)) |h| return .{ exe, h, use };
    const content = cache.hash(0, try Io.Dir.cwd().readFileAlloc(io, exe, arena, .unlimited));
    var bytes: [16]u8 = undefined;
    std.mem.writeInt(cache.Hash, &bytes, content, .little);
    // The stamp vouches for the hash file, so it follows it.
    if (Io.Dir.cwd().writeFile(io, .{ .sub_path = hash_path, .data = &bytes, .flags = .{} })) |_| BuildRunner.noteTool(io, exe, stamp) else |_| {}
    return .{ exe, content, use };
}

fn readHash(io: Io, path: []const u8) ?cache.Hash {
    var buf: [16]u8 = undefined;
    const bytes = Io.Dir.cwd().readFile(io, path, &buf) catch return null;
    if (bytes.len != 16) return null;
    return std.mem.readInt(cache.Hash, &buf, .little);
}

test "libc's headers and position independence follow the target" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    var environ: std.process.Environ.Map = .init(pool.allocator());
    var init: std.process.Init = undefined;
    init.arena = &pool;
    init.io = testing.io;
    init.environ_map = &environ;
    // The include directories in their order, below the lib directory.
    const Case = struct { target: []const u8, flags: []const []const u8 = &.{}, pic: []const u8, dirs: []const u8 };
    for ([_]Case{
        .{ .target = "x86_64-linux-musl", .flags = &.{"-lc"}, .pic = "-fno-PIC", .dirs = "compiler/aro/include include libc/include/x86_64-linux-musl libc/include/generic-musl libc/include/x86-linux-any libc/include/any-linux-any" },
        .{ .target = "aarch64-linux-musl", .flags = &.{"-lc"}, .pic = "-fno-PIC", .dirs = "compiler/aro/include include libc/include/aarch64-linux-musl libc/include/generic-musl libc/include/aarch64-linux-any libc/include/any-linux-any" },
        .{ .target = "x86_64-linux-gnu", .flags = &.{ "-lc", "-DA=1" }, .pic = "-fPIC", .dirs = "compiler/aro/include include libc/include/x86-linux-gnu libc/include/generic-glibc libc/include/x86-linux-any libc/include/any-linux-any" },
        .{ .target = "x86_64-linux-musl", .pic = "-fno-PIC", .dirs = "compiler/aro/include include" },
    }) |case| {
        const args = try std.mem.concat(pool.allocator(), []const u8, &.{ case.flags, &.{ "--zig-lib-dir", build_options.zig_lib_dir, "--global-cache-dir", "/global", "-target", case.target, "s.h" } });
        const req = try parse(init, args);
        try testing.expectEqualStrings("s.h", req.source);
        const argv = (try arguments(init, &req, "translate-c", "/lib", "/global")).items;
        var dirs: std.ArrayList(u8) = .empty;
        for (argv, 0..) |arg, i| if (std.mem.eql(u8, arg, "-isystem")) {
            try dirs.print(pool.allocator(), "{s}{s}", .{ if (dirs.items.len == 0) "" else " ", std.mem.cutPrefix(u8, argv[i + 1], "/lib/").? });
        } else if (std.mem.eql(u8, arg, "-target")) {
            const dash = std.mem.findScalarLast(u8, case.target, '-').?;
            try testing.expectStringStartsWith(argv[i + 1], case.target[0..dash]);
            try testing.expect(std.mem.find(u8, argv[i + 1], case.target[dash..]) != null);
        };
        try testing.expectEqualStrings(case.dirs, dirs.items);
        for ([_][]const u8{ case.pic, "-nostdinc", "-O0" }) |want| {
            for (argv) |arg| {
                if (std.mem.eql(u8, arg, want)) break;
            } else return error.TestMissingArgument;
        }
        // The user's flags are last.
        if (case.flags.len == 2) try testing.expectEqualStrings("-DA=1", argv[argv.len - 1]);
    }
}
