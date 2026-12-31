//! The commands of `bs`: reads the command line and runs what it
//! asks for.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const build_options = @import("build_options");

const ziglint = @import("ziglint");

const ast_check = @import("ast_check.zig");
const BuildRunner = @import("build_runner.zig");
const BuildWeb = @import("build_web.zig");
const compilation = @import("compilation.zig");
const CSource = @import("CSource.zig");
const diag = @import("diag.zig");
const Doc = @import("Doc.zig");
const zig_fmt = @import("fmt.zig");
const Frontend = @import("Frontend.zig");
const Gpa = @import("Gpa.zig");
const new = @import("new.zig");
const options = @import("options.zig");
const protocol = @import("protocol.zig");
const toolchain = @import("toolchain.zig");
const TranslateC = @import("translate_c.zig");

/// Upstream's (src/main.zig).
const thread_stack_size = 60 << 20;

const usage =
    \\Usage: bs [command] [options]
    \\
    \\bs is a fast compiler for Zig 0.17.1. It needs upstream
    \\zig 0.17.1 on PATH (or in BS_ZIG): it compiles that zig's std and
    \\runs its `zig cc` for C. --zig-lib-dir or ZIG_LIB_DIR name another lib directory.
    \\
    \\Commands:
    \\  new              Create a small project with tests set up
    \\  build            Build project from build.zig
    \\  build-exe        Create executable from source
    \\  build-obj        Create object from source
    \\  build-lib        Create static library from source
    \\  run              Create executable and run immediately
    \\  test             Perform unit testing
    \\  translate-c      Convert C code to Zig code
    \\  fmt              Reformat Zig source into canonical form
    \\  lint             Check style and common mistakes with ziglint, as .ziglint.zon says
    \\  ast-check        Look for simple compile errors in any set of files
    \\  doc              Print the documentation of a declaration, such as std.ArrayList
    \\  env              Print lib path, std path, cache directory, and version
    \\  version          Print the Zig version it compiles
    \\  --version        Print its own version
    \\  help             Print this help and exit
    \\
    \\The commands take the options that zig's take (see `zig build-exe --help`), and
    \\  --error-format=[text|json]   How compile errors print to stderr
    \\
;

/// Upstream's commands that `zig build` runs itself (`objcopy`, for
/// `b.addObjCopy`) or build scripts run as `b.graph.zig_exe` (bs under
/// `bs build`), such as ghostty's `zig ar -M`, winbin's `zig dlltool` and
/// temporal-sdk-zig's `zig fetch` (owner, 2026-12-28):
/// bs execs upstream zig with the same arguments (`CSource.forward`).
const forwarded_commands: std.StaticStringMap(void) = .initComptime(.{ .{"cc"}, .{"c++"}, .{"ar"}, .{"ranlib"}, .{"objcopy"}, .{"objdump"}, .{"dlltool"}, .{"lib"}, .{"rc"}, .{"libc"}, .{"targets"}, .{"fetch"}, .{"ld.lld"}, .{"lld-link"}, .{"wasm-ld"} });

pub fn run(init_std: std.process.Init) !void {
    var init = init_std;
    // Worker threads get upstream's stack size (its src/main.zig,
    // `thread_stack_size`), not std's 16 MiB default: AstGen and Sema
    // recurse once per operand of a long `++` chain. std's start code
    // passes its `Io.Threaded` as the io's userdata, and no thread is
    // spawned yet.
    @as(*Io.Threaded, @ptrCast(@alignCast(init.io.userdata.?))).stack_size = thread_stack_size;
    var gpa: Gpa = undefined;
    init.gpa = gpa.init(init_std);
    defer gpa.deinit();
    const arena = init.arena.allocator();
    const raw_args = try init.minimal.args.toSlice(arena);
    if (raw_args.len < 2) fatalUsage();
    const cmd = raw_args[1];
    if (std.mem.eql(u8, cmd, "--version")) {
        try Io.File.stdout().writeStreamingAll(init.io, "bs " ++ build_options.version ++ "\n");
        return;
    }
    if (std.mem.eql(u8, cmd, "build")) return BuildRunner.run(init, raw_args[2..]);
    if (std.mem.eql(u8, cmd, "translate-c")) return TranslateC.run(init, raw_args[2..]);
    if (std.mem.eql(u8, cmd, "doc")) return Doc.run(init, raw_args[2..]);
    if (std.mem.eql(u8, cmd, "new")) return new.run(init, raw_args[2..]);
    if (std.mem.eql(u8, cmd, "lint")) return runLint(init, raw_args[2..]);
    if (forwarded_commands.has(cmd)) return CSource.forward(arena, init.io, init.environ_map, raw_args[1..]);
    const args = raw_args;
    const command: options.Command = if (std.mem.eql(u8, cmd, "build-exe"))
        .build_exe
    else if (std.mem.eql(u8, cmd, "build-obj"))
        .build_obj
    else if (std.mem.eql(u8, cmd, "build-lib"))
        .build_lib
    else if (std.mem.eql(u8, cmd, "run"))
        .run
    else if (std.mem.eql(u8, cmd, "test"))
        .@"test"
    else if (std.mem.eql(u8, cmd, "test-obj"))
        .test_obj
    else if (std.mem.eql(u8, cmd, "version")) {
        try Io.File.stdout().writeStreamingAll(init.io, toolchain.version ++ "\n");
        return;
    } else if (std.mem.eql(u8, cmd, "fmt")) {
        return zig_fmt.run(init.gpa, arena, init.io, raw_args[2..]);
    } else if (std.mem.eql(u8, cmd, "ast-check")) {
        return ast_check.run(arena, init.io, raw_args[2..]);
    } else if (std.mem.eql(u8, cmd, "env")) {
        return printEnv(init);
    } else if (std.mem.eql(u8, cmd, "help") or std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h")) {
        try Io.File.stdout().writeStreamingAll(init.io, usage);
        return;
    } else diag.fatal("unknown command: {s} (`bs help` lists bs's commands; for zig's others, such as init, run upstream zig)", .{cmd});

    for (args[2..]) |a| {
        if (std.mem.eql(u8, a, "--")) break;
        if (std.mem.eql(u8, a, "-h") or std.mem.eql(u8, a, "--help")) return Io.File.stdout().writeStreamingAll(init.io, usage);
    }
    const opts = try options.parseOptions(arena, init.io, init.environ_map, .modes, command, args[2..]);
    // Answer the build runner's request with the embedded web client.
    if (opts.listen and BuildWeb.matches(&opts)) return BuildWeb.serve(init, &opts);
    if (opts.handOff()) |why| {
        if (!std.mem.eql(u8, init.environ_map.get("BS_FALLBACK") orelse "", "off")) try handToZig(init, args[1..], &opts, why);
        if (opts.optimize != .debug) try refuse(init, &opts, try arena.print("bs builds only Debug, and '{s}' asks for a release build", .{why}));
    }
    if (opts.link_error) |msg| diag.fatal("{s}", .{msg});
    if (opts.listen and !opts.show_builtin) return protocol.serve(init, args, opts);
    if (opts.unsupported) |msg| {
        diag.printDiagnostics(init.io, &.{.{ .code = .unsupported, .loc = null, .msg = msg }}, opts.error_format) catch {}; // ziglint-ignore: Z026 -- stderr is where it would be reported
        std.process.exit(1);
    }

    const job: compilation.Job = try .init(init, args, opts);
    if (opts.show_builtin) {
        const path = try Io.Dir.path.join(arena, &.{ job.builtin_dir, "builtin.zig" });
        const source = try Io.Dir.cwd().readFileAlloc(init.io, path, arena, .unlimited);
        return Io.File.stdout().writeStreamingAll(init.io, source);
    }
    // The command line that describes the compilation: `bs run`'s
    // arguments after `--` are the program's.
    // As upstream's, `bs run` and `bs test` put a binary without a path in
    // the cache, and with -fno-emit-bin only compile: there is nothing to
    // run.
    const run_test = job.run_test;
    const out_path: ?[]const u8 = switch (opts.emit_bin) {
        .none => null,
        .path => |p| p,
        .default => if (run_test)
            try testBinPath(arena, init.io, job.bsLocal(arena), job.stem)
        else if (command == .run or command == .@"test")
            try runBinPath(arena, init.io, job.bsLocal(arena), job.compile_args, job.zig_lib_dir, job.stem)
        else
            try compilation.outputName(arena, command, opts.dynamic, opts.version, job.stem, opts.bs_target == .aarch64_macos),
    };
    if (opts.emit_bin == .default and (command == .run or command == .@"test")) try Io.Dir.cwd().createDirPath(init.io, Io.Dir.path.dirname(out_path.?).?);
    if (opts.emit_bin == .path) if (Io.Dir.path.dirname(out_path.?)) |dir| {
        Io.Dir.cwd().access(init.io, dir, .{}) catch |err| diag.fatal("unable to open output directory \"{s}\": {t}", .{ dir, err });
    };
    var inc = job.openCache(out_path);
    defer if (inc) |*i| i.close();
    switch (try compilation.compile(init, &job, if (inc) |*i| i else null, out_path, null, .none, null)) {
        .ok => {},
        .errors => |diags| {
            diag.printDiagnostics(init.io, diags, opts.error_format) catch {}; // ziglint-ignore: Z026 -- stderr is where it would be reported
            std.process.exit(1);
        },
    }
    const docs_path: ?[]const u8 = switch (opts.emit_docs) {
        .none => null,
        .default => "docs",
        .path => |p| p,
    };
    if (docs_path) |p| try compilation.emitDocs(init, &job, p, false);
    if (run_test) try runTest(init, out_path.?, opts.emit_bin != .path);
    if (command == .run) if (out_path) |p| {
        // Releases the cache's lock: the program inherits nothing of bs.
        if (inc) |*i| i.close();
        inc = null;
        runExe(init, p, opts.run_args);
    };
}

/// `bs env`, in upstream's form (src/print_env.zig): tools ask the
/// compiler for its lib directory this way (zls's tests run `<zig> env`
/// with the zig that runs the build). Copyright (c) Zig contributors, MIT
/// licensed (see LICENSE-ZIG).
fn printEnv(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const env = init.environ_map;
    const cwd = try std.process.currentPathAlloc(io, arena);
    const dirs = Frontend.resolveCacheDirs(arena, io, env, .{ .local_is_global = true });
    // As `version`.
    const lib_dir = try Io.Dir.path.resolveAlloc(arena, &.{ cwd, try toolchain.libDir(arena, io, env, dirs.global, null) });
    var buf: [4096]u8 = undefined;
    var out = Io.File.stdout().writerStreaming(io, &buf);
    var serializer: std.zon.Serializer = .{ .writer = &out.interface };
    var root = try serializer.beginStruct(.{});
    try root.field("zig_exe", try std.process.executablePathAlloc(io, arena), .{});
    try root.field("lib_dir", lib_dir, .{});
    try root.field("std_dir", try Io.Dir.path.join(arena, &.{ lib_dir, "std" }), .{});
    try root.field("global_cache_dir", try Io.Dir.path.resolveAlloc(arena, &.{ cwd, dirs.global }), .{});
    try root.field("version", @as([]const u8, toolchain.version), .{});
    try root.field("target", "x86_64-linux-none", .{});
    var env_struct = try root.beginStructField("env", .{});
    inline for (@typeInfo(std.zig.EnvVar).@"enum".field_names) |field_name| {
        try env_struct.field(field_name, @field(std.zig.EnvVar, field_name).get(env), .{});
    }
    try env_struct.end();
    try root.end();
    try out.interface.writeByte('\n');
    try out.interface.flush();
}

/// Runs ziglint with the std library that bs compiles. A later
/// `--zig-lib-path` in `args` wins.
fn runLint(init: std.process.Init, args: []const [:0]const u8) !void {
    const arena = init.arena.allocator();
    const dirs = Frontend.resolveCacheDirs(arena, init.io, init.environ_map, .{ .local_is_global = true });
    const lib = try toolchain.libDir(arena, init.io, init.environ_map, dirs.global, null);
    var argv: std.ArrayList([*:0]const u8) = .empty;
    try argv.appendSlice(arena, &.{ "ziglint", "--zig-lib-path", try arena.dupeSentinel(u8, lib, 0) });
    for (args) |arg| try argv.append(arena, arg);
    var ziglint_init = init;
    ziglint_init.minimal.args = .{ .vector = argv.items };
    std.process.exit(try ziglint.main(ziglint_init));
}

/// Replaces bs with the program at `path`, as upstream's `zig run` does,
/// so that its exit status and signals are the program's own.
fn runExe(init: std.process.Init, path: []const u8, run_args: []const []const u8) noreturn {
    const arena = init.arena.allocator();
    const argv = arena.alloc([]const u8, 1 + run_args.len) catch diag.fatal("out of memory", .{});
    // A path without a slash would be looked up in PATH.
    argv[0] = if (std.mem.findScalar(u8, path, '/') == null) Io.Dir.path.join(arena, &.{ ".", path }) catch diag.fatal("out of memory", .{}) else path;
    @memcpy(argv[1..], run_args);
    // Upstream sets ZIG_EXE for the program.
    if (std.process.executablePathAlloc(init.io, arena)) |self| {
        init.environ_map.put("ZIG_EXE", self) catch {}; // ziglint-ignore: Z026 -- out of memory only leaves ZIG_EXE unset
    } else |_| {}
    const err = std.process.replace(init.io, .{ .argv = argv, .environ_map = init.environ_map });
    diag.fatal("the following command failed to execve with '{t}':\n{s}", .{ err, std.mem.join(arena, " ", argv) catch path });
}

/// Where `bs run` puts the program: a directory of the cache per
/// compilation, so that running it again relinks in place.
fn runBinPath(arena: Allocator, io: Io, cache_dir: []const u8, compile_args: []const []const u8, zig_lib_dir: []const u8, stem: []const u8) ![]const u8 {
    var h: std.hash.Wyhash = .init(0);
    const cwd = try std.process.currentPathAlloc(io, arena);
    h.update(cwd);
    h.update(&.{0});
    h.update(zig_lib_dir);
    for (compile_args) |a| {
        h.update(&.{0});
        h.update(a);
    }
    return arena.print("{s}/o/{x:0>16}/{s}", .{ cache_dir, h.final(), stem });
}

/// Runs a test binary, then deletes it if it is `temporary`: named by
/// `testBinPath` for this build alone.
fn runTest(init: std.process.Init, path: []const u8, temporary: bool) !void {
    // A path without a slash would be looked up in PATH.
    const exe = if (std.mem.findScalar(u8, path, '/') == null) try Io.Dir.path.join(init.arena.allocator(), &.{ ".", path }) else path;
    var child = try std.process.spawn(init.io, .{ .argv = &.{exe} });
    const term = try child.wait(init.io);
    if (temporary) Io.Dir.cwd().deleteFile(init.io, path) catch {}; // ziglint-ignore: Z026 -- the bs/tmp sweep removes leftovers
    switch (term) {
        .exited => |code| if (code != 0) std.process.exit(code),
        else => diag.fatal("the test binary terminated unexpectedly: {any}", .{term}),
    }
}

fn testBinPath(arena: Allocator, io: Io, cache_dir: []const u8, stem: []const u8) ![]const u8 {
    var r: [8]u8 = undefined;
    io.random(&r);
    return arena.print("{s}/tmp/{s}-{x}", .{ cache_dir, stem, &r });
}

/// Runs upstream zig of the compilation's release in place of bs, for a
/// compilation bs leaves to it (`Options.handOff`; `why` is the flag that
/// asks for it), with the same command line (`args`, the command first)
/// but bs's own flags (`--error-format`). Under
/// `--listen=-` zig answers the build runner itself, and the step's name
/// and `why` go to `BuildRunner.handoff_env`'s directory for `bs build` to
/// report (a compiler's stderr would fail the step); on the command line
/// a note on stderr says so. With `BS_FALLBACK=off` bs compiles it itself
/// if it can, and says why if it cannot, which bs's tests use.
fn handToZig(init: std.process.Init, args: []const []const u8, opts: *const options.Options, why: []const u8) !noreturn {
    const arena = init.arena.allocator();
    const io = init.io;
    const need = try arena.print("{s}, which bs hands to upstream zig {s},", .{ why, toolchain.version });
    const found = toolchain.findZig(arena, io, init.environ_map);
    const zig = found.found orelse
        try refuse(init, opts, try arena.print("{s} needs it in BS_ZIG, on PATH, or at {s}", .{ need, found.looked }));
    if (try CSource.checkZig(arena, io, zig, why)) |msg| try refuse(init, opts, msg);
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(arena, zig);
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--error-format")) {
            i += 1;
            continue;
        }
        if (std.mem.startsWith(u8, a, "--error-format=")) continue;
        try argv.append(arena, a);
    }
    const name = opts.name orelse opts.root_name;
    if (!opts.listen) {
        Io.File.stderr().writeStreamingAll(io, try arena.print("note: upstream zig compiles '{s}' ({s}): {s}\n", .{ name, why, zig })) catch {}; // ziglint-ignore: Z026 -- a note
    } else if (init.environ_map.get(BuildRunner.handoff_env)) |dir| {
        // One file per step name: the report lists each once.
        const file = try Io.Dir.path.join(arena, &.{ dir, if (name.len == 0) "_" else name });
        Io.Dir.cwd().writeFile(io, .{ .sub_path = file, .data = why, .flags = .{} }) catch {}; // ziglint-ignore: Z026 -- only the report misses the step
    }
    const err = std.process.replace(io, .{ .argv = argv.items, .environ_map = init.environ_map });
    diag.fatal("unable to run '{s}': {t}", .{ zig, err });
}

/// Ends a compilation that bs does not do, with `msg` as its error.
fn refuse(init: std.process.Init, opts: *const options.Options, msg: []const u8) !noreturn {
    const d: []const diag.Diagnostic = &.{.{ .code = .unsupported, .loc = null, .msg = msg }};
    if (opts.listen) {
        try protocol.serveFailure(init, d);
        std.process.exit(0);
    }
    diag.printDiagnostics(init.io, d, opts.error_format) catch {}; // ziglint-ignore: Z026 -- stderr is where it would be reported
    std.process.exit(1);
}

fn fatalUsage() noreturn {
    print("{s}", .{usage});
    std.process.exit(1);
}
