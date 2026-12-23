const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const build_options = @import("build_options");

const ast_check = @import("ast_check.zig");
const BuildRunner = @import("BuildRunner.zig");
const BuildWeb = @import("BuildWeb.zig");
const compilation = @import("compilation.zig");
const CSource = @import("CSource.zig");
const diag = @import("diag.zig");
const Doc = @import("Doc.zig");
const Emit = @import("Emit.zig");
const zig_fmt = @import("fmt.zig");
const Frontend = @import("Frontend.zig");
const Gpa = @import("Gpa.zig");
const Ir = @import("Ir.zig");
const options = @import("options.zig");
const protocol = @import("protocol.zig");
const Sema = @import("Sema.zig");
const toolchain = @import("toolchain.zig");
const TranslateC = @import("TranslateC.zig");
const Zcu = @import("Zcu.zig");
const Archive = @import("link/Archive.zig");
const ElfInput = @import("link/ElfInput.zig");
const Glibc = @import("link/Glibc.zig");
const MachOInput = @import("link/MachOInput.zig");
const MachOMerge = @import("link/MachOMerge.zig");
const Tbd = @import("link/Tbd.zig");
const VersionScript = @import("link/VersionScript.zig");
const Linter = @import("lint/Linter.zig");

/// Upstream's (src/main.zig).
const thread_stack_size = 60 << 20;

const usage =
    \\Usage: bs [command] [options]
    \\
    \\bs is a fast Debug-mode compiler for Zig 0.17.1. It needs upstream
    \\zig 0.17.1 on PATH (or in BS_ZIG): bs compiles that zig's std and
    \\runs its `zig cc` for C. --zig-lib-dir or ZIG_LIB_DIR name another lib directory.
    \\
    \\Commands:
    \\  build            Build project from build.zig
    \\  build-exe        Create executable from source
    \\  build-obj        Create object from source
    \\  build-lib        Create static library from source
    \\  run              Create executable and run immediately
    \\  test             Perform unit testing
    \\  translate-c      Convert C code to Zig code
    \\  fmt              Reformat Zig source into canonical form
    \\  ast-check        Look for simple compile errors in any set of files
    \\  doc              Print the documentation of a declaration, such as std.ArrayList
    \\  env              Print lib path, std path, cache directory, and version
    \\  version          Print the Zig version bs compiles
    \\  --version        Print bs's own version
    \\  help             Print this help and exit
    \\
;

/// Commands of upstream's CLI that `zig build` runs and bs does not
/// implement, so that they fail with a diagnostic, over the compiler
/// protocol when asked to.
const unsupported_commands: std.StaticStringMap([]const u8) = .initComptime(.{
    .{ "objcopy", "bs does not implement 'objcopy'; run this step with upstream zig" },
});

/// Upstream's Clang and LLVM tools, which build scripts run as
/// `b.graph.zig_exe` (bs under `bs build`), such as ghostty's `zig ar -M`:
/// bs execs upstream zig with the same arguments (`CSource.forward`).
const forwarded_commands: std.StaticStringMap(void) = .initComptime(.{ .{"cc"}, .{"c++"}, .{"ar"}, .{"ranlib"} });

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

pub fn main(init_std: std.process.Init) !void {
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
    } else if (unsupported_commands.get(cmd)) |msg| {
        const listen = for (args[2..]) |a| {
            if (std.mem.eql(u8, a, "--listen=-")) break true;
        } else false;
        const d: []const diag.Diagnostic = &.{.{ .code = .unsupported, .loc = null, .msg = msg }};
        if (listen) return protocol.serveFailure(init, d, .Exe);
        diag.printDiagnostics(init.io, d, .text) catch {}; // ziglint-ignore: Z026 -- stderr is where it would be reported
        std.process.exit(1);
    } else diag.fatal("unknown command: {s}", .{cmd});

    const opts = try options.parseOptions(arena, init.io, init.environ_map, command, args[2..]);
    // Answer the build runner's request with the embedded web client.
    if (opts.listen and BuildWeb.matches(&opts)) return BuildWeb.serve(init, &opts);
    if (opts.handOff()) |why| if (!std.mem.eql(u8, init.environ_map.get("BS_FALLBACK") orelse "", "off")) try handToZig(init, args[1..], &opts, why);
    if (opts.link_error) |msg| diag.fatal("{s}", .{msg});
    if (opts.listen) return protocol.serve(init, args, opts);
    if (opts.unsupported) |msg| {
        diag.printDiagnostics(init.io, &.{.{ .code = .unsupported, .loc = null, .msg = msg }}, opts.error_format) catch {}; // ziglint-ignore: Z026 -- stderr is where it would be reported
        std.process.exit(1);
    }

    const job: compilation.Job = try .init(init, args, opts);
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
    var inc = job.openCache(out_path);
    defer if (inc) |*i| i.close();
    switch (try compilation.compile(init, &job, if (inc) |*i| i else null, out_path, null, .none, null)) {
        .ok => {},
        .errors => |diags| {
            diag.printDiagnostics(init.io, diags, opts.error_format) catch {}; // ziglint-ignore: Z026 -- stderr is where it would be reported
            std.process.exit(1);
        },
        .failed => std.process.exit(1),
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
    const lib_dir = try Io.Dir.path.resolveAlloc(arena, &.{ cwd, (try toolchain.libDir(arena, io, env, dirs.global, null)).path });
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
/// compilation with `-fllvm` or a release mode (`Options.handOff`; `why`
/// is that flag), with the same command line (`args`, the command first)
/// but bs's own flags (`--error-format`). Under
/// `--listen=-` zig answers the build runner itself, and the step's name
/// and `why` go to `BuildRunner.handoff_env`'s directory for `bs build` to
/// report (a compiler's stderr would fail the step); on the command line
/// a note on stderr says so. With `BS_FALLBACK=off` bs compiles it itself
/// instead (its own code generation, with the mode's `builtin.mode` and
/// safety), which bs's tests and measurements use.
fn handToZig(init: std.process.Init, args: []const []const u8, opts: *const options.Options, why: []const u8) !noreturn {
    const arena = init.arena.allocator();
    const io = init.io;
    const refuse = struct {
        fn f(i: std.process.Init, o: *const options.Options, msg: []const u8) !noreturn {
            const d: []const diag.Diagnostic = &.{.{ .code = .unsupported, .loc = null, .msg = msg }};
            if (o.listen) {
                try protocol.serveFailure(i, d, .Exe);
                std.process.exit(0);
            }
            diag.printDiagnostics(i.io, d, o.error_format) catch {}; // ziglint-ignore: Z026 -- stderr is where it would be reported
            std.process.exit(1);
        }
    }.f;
    const need = try arena.print("{s}, which bs hands to upstream zig {s} (BS_FALLBACK=off builds it with bs),", .{ why, toolchain.version });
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
    const name = opts.name orelse Io.Dir.path.stem(if (opts.root_src_path.len != 0) opts.root_src_path else if (opts.c_sources.len != 0) opts.c_sources[0].path else opts.root_name);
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

fn fatalUsage() noreturn {
    print("{s}", .{usage});
    std.process.exit(1);
}

test {
    _ = compilation;
    _ = options;
    _ = protocol;
    _ = Frontend;
    _ = @import("BlockCache.zig");
    _ = @import("ToolRecord.zig");
    _ = @import("cache.zig");
    _ = @import("minimum_zig.zig");
    _ = @import("cpu.zig");
    _ = @import("link/Atom.zig");
    _ = @import("link/Elf.zig");
    _ = @import("link/VersionScript.zig");
    _ = @import("link/ElfObject.zig");
    _ = @import("link/Glibc.zig");
    _ = @import("link/ElfInput.zig");
    _ = @import("link/Archive.zig");
    _ = @import("codegen/x86_64/Encoder.zig");
    _ = @import("codegen/x86_64/CodeGen.zig");
    _ = @import("link/MachO.zig");
    _ = @import("link/MachOInput.zig");
    _ = @import("link/MachOMerge.zig");
    _ = @import("link/MachOObject.zig");
    _ = @import("link/Tbd.zig");
    _ = @import("Zcu.zig");
    _ = @import("codegen/aarch64/Encoder.zig");
    _ = @import("codegen/aarch64/asm_sve.zig");
    _ = @import("codegen/Ssa.zig");
    _ = @import("codegen/rewrite.zig");
    _ = @import("codegen/prove.zig");
    _ = @import("InternPool.zig");
    _ = Zcu;
    _ = Sema;
    _ = @import("diag.zig");
    _ = Ir;
    _ = Emit;
    _ = Linter;
    _ = @import("lint/rules.zig");
}
