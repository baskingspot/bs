//! Parse argv without the executable name. Target resolution and file
//! access belong to the host, not the argument parser.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const cc = @import("cc");
const import_path = @import("import_path");
const translate_c = @import("translate_c");

pub const usage =
    \\Usage: bs2 build-exe <root.zig> [options] [-fno-emit-bin | -femit-bin[=<path>]]
    \\       bs2 build [steps] [options] [-- args...]
    \\       bs2 build-obj <root.zig> [-O Debug] [-target <triple>] [-fno-emit-bin | -femit-bin[=<path>]]
    \\       bs2 build-lib [root.zig] [file.c | file.cpp | file.o]... [-static] [-O Debug] [-target <triple>] [-fno-emit-bin | -femit-bin[=<path>]]
    \\       bs2 (build-exe | build-obj | build-lib) <root.zig> [options] [--name <name>] [--cache-dir <dir>] [--global-cache-dir <dir>] [--listen=-]
    \\       bs2 run <root.zig> [options] [--name <name>] [-fno-emit-bin | -femit-bin[=<path>]] [-- args...]
    \\       bs2 translate-c <header.h> [-lc] [-I dir] [-isystem dir] [-idirafter dir] [-D name[=value]] [-target <triple>] [-O Debug]
    \\                [--cache-dir <dir>] [--global-cache-dir <dir>] [--listen=-]
    \\       bs2 test <root.zig> [-O Debug] [-target <triple>] [--test-filter <text>]...
    \\                [-fno-emit-bin | -femit-bin[=<path>]] [--test-no-exec]
    \\                [--name <name>] [--listen=-]
    \\       bs2 help | version
    \\Tests run by default. -fno-emit-bin checks only. --test-no-exec and --listen=- build without running.
    \\--name sets the default output name (name, name.o or libname.a). -femit-bin=<path> overrides it.
    \\run and test keep their binaries in the cache directory unless given an explicit path.
    \\--cache-dir (default: the project's .zig-cache) and --global-cache-dir hold what a rebuild after an edit reuses.
    \\--unproven lists the safety checks in the program's own files that the compiler could not prove away.
    \\Objects and static libraries contain all exports. No entry point is required.
    \\Zig sources: --zig-lib-dir <dir> overrides ZIG_LIB_DIR and zig env for std imports.
    \\Replace <root.zig> with ([--dep [alias=]name]... -Mname=file)...; the first module is main.
    \\Main requires a .zig file. A dependency can name a binary file for @embedFile.
    \\Executable options: -fentry=<export>, -target <triple> (default native), -mcpu baseline|native|<cpu> (native uses baseline), -O Debug
    \\Zig module options: -fsingle-threaded or -fno-single-threaded (default)
    \\Additional inputs for build-exe, run and test: [file.c | file.cpp | file.o | lib.a]...
    \\For C and C++ sources: [-I dir]... [-D name[=value]]... (joined forms also accepted)
    \\  -isystem dir and -idirafter dir add system and fallback include directories.
    \\  -cflags [flags] -- replaces flags for following sources; -cflags -- clears them.
    \\  Supported: -I, -D, -U, -isystem, -idirafter, -include, -std=, -W warnings.
    \\Freestanding C++ only: use extern "C" interfaces. No C++ runtime, exceptions or RTTI.
    \\Targets: x86_64-linux, with -mcpu x86_64_v2, and aarch64-linux, with any aarch64 CPU and +feature or -feature, in Debug only.
    \\Programs: export fn main or pub fn main() void, u8, !void or !u8.
    \\-lc selects the target C runtime (dynamic glibc or static musl) and its main entry point.
    \\Errors from main exit with status 1 without a stack trace. Only main with std.process.Init logs the error.
    \\
;

pub const Command = union(enum) {
    help,
    version,
    build: []const []const u8,
    configurer: []const []const u8,
    build_exe: Build,
    build_obj: Build,
    build_lib: Build,
    run: Build,
    translate_c: translate_c.Request,
    @"test": Build,

    pub fn checkOnly(command: Command) bool {
        return switch (command) {
            .build_exe, .build_obj, .build_lib, .run, .@"test" => |b| b.emit == .none,
            else => false,
        };
    }

    pub fn listener(command: Command) ?Listen {
        return switch (command) {
            .build_exe, .build_obj, .build_lib, .@"test" => |b| b.listen,
            else => null,
        };
    }
};

pub const Listen = struct {
    name: []const u8,
    docs: ?Docs = null,

    pub const Docs = struct { root_name: []const u8, dependencies: []const usize };
};

pub const Graph = struct {
    modules: import_path.Modules,
    roots: std.ArrayList([]const u8),

    pub const empty: Graph = .{ .modules = .empty, .roots = .empty };

    fn add(g: *Graph, arena: Allocator, spec: []const u8, deps: import_path.Deps, single_threaded: ?bool) !void {
        const id, const file = std.mem.cutScalar(u8, spec, '=') orelse return error.InvalidRoot;
        if (id.len == 0 or std.mem.findAny(u8, id, "/:") != null) return error.InvalidModule;
        const base = Io.Dir.path.basename(file);
        // Dependencies can name arbitrary files for @embedFile.
        if (g.modules.count() == 0 and !std.mem.endsWith(u8, base, ".zig")) return error.InvalidRoot;
        if (!import_path.isMain(base) or !import_path.canonical(base)) return error.InvalidRoot;
        if (g.modules.contains(id)) return error.DuplicateModule;
        const logical = if (g.modules.count() == 0) base else try arena.print("mod:{s}:{s}", .{ id, base });
        try g.modules.put(arena, id, .{ .root = logical, .deps = deps, .single_threaded = single_threaded });
        // Read the same lexical path we claim, even if a canceled directory doesn't exist.
        try g.roots.append(arena, try Io.Dir.path.resolveAllocPosix(arena, &.{file}));
    }

    /// Return dependency indices in the breadth-first order used by autodocs.
    fn validate(g: *Graph, arena: Allocator) ![]const usize {
        if (g.modules.count() == 0) return &.{};
        var reached: std.array_hash_map.Auto(usize, void) = .empty;
        try reached.put(arena, 0, {});
        var i: usize = 0;
        while (i < reached.count()) : (i += 1) {
            for (g.modules.values()[reached.keys()[i]].deps.values()) |target| {
                const index = g.modules.getIndex(target) orelse return error.UnknownModule;
                try reached.put(arena, index, {});
            }
        }
        if (reached.count() != g.modules.count()) return error.UnusedModule;
        // Zig creates modules depth first. The first importer supplies the
        // inherited mode, even when a shorter path reaches the same module.
        const modules = g.modules.values();
        const Frame = struct { index: usize, inherited: bool };
        var stack: std.ArrayList(Frame) = .empty;
        var seen = try std.bit_set.Dynamic.initEmpty(arena, modules.len);
        try stack.append(arena, .{ .index = 0, .inherited = false });
        while (stack.pop()) |frame| {
            if (seen.isSet(frame.index)) continue;
            seen.set(frame.index);
            const module = &modules[frame.index];
            module.single_threaded = module.single_threaded orelse frame.inherited;
            var deps = std.mem.reverseIterator(module.deps.values());
            while (deps.next()) |name| {
                try stack.append(arena, .{ .index = g.modules.getIndex(name).?, .inherited = module.single_threaded.? });
            }
        }
        return reached.keys()[1..];
    }

    pub fn locate(g: *const Graph, arena: Allocator, cwd: []const u8) !void {
        for (g.modules.values(), g.roots.items) |*module, root| {
            module.directory = try Io.Dir.path.resolveAllocPosix(arena, &.{ cwd, Io.Dir.path.dirname(root) orelse "." });
        }
    }

    pub fn source(g: *const Graph, main: []const u8, name: []const u8) struct { []const u8, []const u8 } {
        const n = import_path.named(name) orelse return .{ main, name };
        return .{ g.roots.items[g.modules.getIndex(n.module).?], n.relative };
    }
};

/// `cache`: a file of this name in the cache directory.
const Emit = union(enum) { none, default, cache: []const u8, path: []const u8 };

const Archive = struct { path: []const u8, objects_before: usize };

pub const Build = struct {
    /// Empty only for an objects-only static library.
    root: []const u8,
    graph: Graph,
    zig_lib_dir: ?[]const u8,
    cache_dir: ?[]const u8,
    global_cache_dir: ?[]const u8,
    c_sources: []const cc.Source,
    c_options: []const cc.Option,
    objects: []const []const u8,
    archives: []const Archive,
    entry: ?[]const u8,
    filters: []const []const u8,
    no_exec: bool,
    emit: Emit,
    target: []const u8,
    /// `-mcpu`'s value, which only the target can tell the meaning of.
    /// Null, `baseline` and `native` are its baseline, which is null here.
    cpu: ?[]const u8,
    /// `-fno-llvm`.
    no_llvm: bool,
    single_threaded: bool,
    /// Debug, or a mode that LLVM compiles bs's IR in.
    optimize: std.lang.Optimize,
    /// No debug info; only in a release mode.
    strip: bool,
    /// Where to write the IR that LLVM gets.
    emit_llvm_ir: ?[]const u8,
    link_libc: bool,
    rdynamic: bool,
    unproven: bool,
    listen: ?Listen,
    run_args: []const []const u8,

    /// The caller owns the vector. Strings borrow the executable path and argv.
    pub fn runArgv(b: *const Build, gpa: Allocator, exe: []const u8) ![]const []const u8 {
        return std.mem.concat(gpa, []const u8, &.{ &.{exe}, b.run_args });
    }
};

/// Zig 0.17's names and the older ones. ReleaseSmall is not supported yet.
const optimize_names: std.StaticStringMap(std.lang.Optimize) = .initComptime(.{
    .{ "debug", .debug }, .{ "Debug", .debug },
    .{ "safe", .safe },   .{ "ReleaseSafe", .safe },
    .{ "fast", .fast },   .{ "ReleaseFast", .fast },
});

/// Maker 0.17.1 uses the same compiler for its configurer and project steps.
/// Match the tool's root and reserved imports, never an artifact name alone.
fn isConfigurer(args: []const []const u8) bool {
    const eql = std.mem.eql;
    if (!eql(u8, args[0], "build-exe") or !eql(u8, args[args.len - 1], "--listen=-")) return false;
    var lib: ?[]const u8 = null;
    var matched = false;
    // Only forward Maker's options. Zig expands standalone @files (which can
    // contain -O), while @build and @dependencies are literal --dep operands.
    var i: usize = 1;
    while (i < args.len - 1) : (i += 1) {
        const arg = args[i];
        if (eql(u8, arg, "--dep") or eql(u8, arg, "--cache-dir") or eql(u8, arg, "--global-cache-dir") or
            eql(u8, arg, "--build-root") or eql(u8, arg, "--zig-lib-dir") or eql(u8, arg, "--name") or
            eql(u8, arg, "-target") or eql(u8, arg, "--libc"))
        {
            i += 1;
            if (i == args.len - 1) return false;
            if (eql(u8, arg, "--zig-lib-dir")) lib = args[i];
            continue;
        }
        if (eql(u8, arg, "-fsingle-threaded") or eql(u8, arg, "--debug-compile-errors") or
            std.mem.startsWith(u8, arg, "-freference-trace=")) continue;
        if (matched and std.mem.startsWith(u8, arg, "-M")) continue;
        const path = std.mem.cutPrefix(u8, arg, "-Mroot=") orelse return false;
        const suffix = std.mem.cutPrefix(u8, path, lib orelse return false) orelse return false;
        if (!eql(u8, suffix, "/compiler/configurer.zig") or i < 4) return false;
        for (args[i - 4 .. i], [_][]const u8{ "--dep", "@build", "--dep", "@dependencies" }) |got, want| {
            if (!eql(u8, got, want)) return false;
        }
        matched = true;
    }
    return matched;
}

test "only Maker's Debug configurer goes to Zig" {
    const tool = [_][]const u8{ "--zig-lib-dir", "/zig/lib", "--dep", "@build", "--dep", "@dependencies", "-Mroot=/zig/lib/compiler/configurer.zig", "--listen=-" };
    try testing.expect(isConfigurer(&(.{"build-exe"} ++ tool)));
    try testing.expect(!isConfigurer(&(.{"test"} ++ tool)));
    try testing.expect(!isConfigurer(&(.{ "build-exe", "-Ofast" } ++ tool)));
    try testing.expect(!isConfigurer(&(.{ "build-exe", "@options" } ++ tool)));
    try testing.expect(!isConfigurer(&.{ "build-exe", "--name", "configurer", "-Mroot=app.zig", "--listen=-" }));
}

/// The result borrows argv and its bytes. The arena owns the input and filter lists,
/// including any storage allocated before a parse error.
pub fn parse(arena: Allocator, args: []const []const u8) !Command {
    var unsupported: ?[]const u8 = null;
    return parseReporting(arena, args, &unsupported);
}

pub fn parseReporting(arena: Allocator, args: []const []const u8, invalid_arg: *?[]const u8) !Command {
    if (args.len == 0) return error.MissingCommand;
    const cmd = args[0];
    if (std.mem.eql(u8, cmd, "build")) return .{ .build = args[1..] };
    if (isConfigurer(args)) return .{ .configurer = args };
    if (std.mem.eql(u8, cmd, "help") or std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h")) {
        if (args.len != 1) return error.UnexpectedArgument;
        return .help;
    }
    if (std.mem.eql(u8, cmd, "version") or std.mem.eql(u8, cmd, "--version")) {
        if (args.len != 1) return error.UnexpectedArgument;
        return .version;
    }
    const run = std.mem.eql(u8, cmd, "run");
    const is_test = std.mem.eql(u8, cmd, "test");
    const object = std.mem.eql(u8, cmd, "build-obj");
    const library = std.mem.eql(u8, cmd, "build-lib");
    const executable = run or is_test or std.mem.eql(u8, cmd, "build-exe");
    const translate = std.mem.eql(u8, cmd, "translate-c");
    if (!executable and !object and !library and !translate) return error.UnknownCommand;

    var options: std.ArrayList([]const u8) = .empty;
    var filters: std.ArrayList([]const u8) = .empty;
    var c_sources: std.ArrayList(cc.Source) = .empty;
    var no_sanitize_c = false;
    var c_flags: []const []const u8 = &.{};
    var objects: std.ArrayList([]const u8) = .empty;
    var archives: std.ArrayList(Archive) = .empty;
    var root: ?[]const u8 = null;
    var entry: ?[]const u8 = null;
    var emit: Emit = .default;
    var link_libc = false;
    var rdynamic = false;
    var unproven = false;
    var docs = false;
    var no_exec = false;
    var run_args: []const []const u8 = &.{};
    const ModuleTarget = struct {
        triple: ?[]const u8 = null,
        cpu: ?[]const u8 = null,
        single_threaded: ?bool = null,
        optimize: ?std.lang.Optimize = null,
    };
    var pending: ModuleTarget = .{};
    var root_target: ?ModuleTarget = null;
    var listen = false;
    var strip = false;
    var no_llvm = false;
    var emit_llvm_ir: ?[]const u8 = null;
    var c_options: std.ArrayList(cc.Option) = .empty;
    var graph: Graph = .empty;
    var deps: import_path.Deps = .empty;
    var provided_name: ?[]const u8 = null;
    const MakerOption = enum { @"--cache-dir", @"--global-cache-dir", @"--build-root", @"--zig-lib-dir" };
    var maker: std.EnumMap(MakerOption, []const u8) = .{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        errdefer invalid_arg.* = arg;
        if (run and std.mem.eql(u8, arg, "--")) {
            run_args = args[i + 1 ..];
            break;
        }
        // Maker can spell out the Debug defaults for each module.
        if (!translate and (std.mem.eql(u8, arg, "-fno-strip") or std.mem.eql(u8, arg, "-fno-lto"))) continue;
        // As with bs, an executable is static and at a fixed address.
        if (executable and (std.mem.eql(u8, arg, "-fPIE") or std.mem.eql(u8, arg, "-fno-PIE"))) continue;
        if (!translate and std.mem.eql(u8, arg, "-fno-llvm")) {
            no_llvm = true;
        } else if (!translate and std.mem.eql(u8, arg, "-fno-sanitize-c")) {
            no_sanitize_c = true;
        } else if (!translate and std.mem.eql(u8, arg, "-fsingle-threaded")) {
            pending.single_threaded = true;
        } else if (!translate and std.mem.eql(u8, arg, "-fno-single-threaded")) {
            pending.single_threaded = false;
        } else if (std.mem.eql(u8, arg, "-target")) {
            i += 1;
            if (i == args.len or args[i].len == 0 or args[i][0] == '-') return error.MissingTarget;
            pending.triple = args[i];
        } else if (!translate and (std.mem.eql(u8, arg, "-mcpu") or std.mem.startsWith(u8, arg, "-mcpu="))) {
            const name = std.mem.cutPrefix(u8, arg, "-mcpu=") orelse blk: {
                i += 1;
                if (i == args.len) return error.MissingArgument;
                break :blk args[i];
            };
            if (name.len == 0 or name[0] == '-') return error.MissingArgument;
            // As in target.resolve, native uses the platform baseline. Keep
            // the explicit query so it cannot inherit a parent's model.
            if (std.mem.startsWith(u8, name, "native") and name.len != "native".len) return error.UnsupportedOption;
            pending.cpu = if (std.mem.eql(u8, name, "native")) "baseline" else name;
        } else if (std.mem.cutPrefix(u8, arg, "-O")) |mode| {
            if (mode.len == 0) {
                i += 1;
                if (i == args.len) return error.MissingArgument;
            }
            const optimize = optimize_names.get(if (mode.len == 0) args[i] else mode) orelse return error.UnsupportedOption;
            if (translate and optimize != .debug) return error.ExpectedDebug;
            pending.optimize = optimize;
        } else if (std.mem.eql(u8, arg, "--listen=-")) {
            if (run) return error.UnsupportedOption;
            if (listen) return error.DuplicateOption;
            listen = true;
            // The upstream translator serves Maker directly on inherited stdio.
            if (translate) try options.append(arena, arg);
        } else if (std.mem.eql(u8, arg, "--name")) {
            if (translate) return error.UnsupportedOption;
            i += 1;
            if (i == args.len) return error.MissingArgument;
            if (!std.mem.eql(u8, args[i], Io.Dir.path.basename(args[i]))) return error.InvalidOutput;
            provided_name = args[i];
        } else if (std.meta.stringToEnum(MakerOption, arg)) |key| {
            if (translate and key != .@"--cache-dir" and key != .@"--global-cache-dir") return error.UnsupportedOption;
            if (maker.contains(key)) return error.DuplicateOption;
            i += 1;
            if (i == args.len or args[i].len == 0 or args[i][0] == '-' or (translate and args[i][0] == '@')) return error.MissingArgument;
            maker.put(key, args[i]);
            if (translate) try options.appendSlice(arena, &.{ arg, args[i] });
        } else if (translate) {
            // Zig expands response files before parsing even option operands.
            if (std.mem.eql(u8, arg, "-I") or std.mem.eql(u8, arg, "-D") or
                std.mem.eql(u8, arg, "-isystem") or std.mem.eql(u8, arg, "-idirafter"))
            {
                i += 1;
                if (i == args.len or args[i].len == 0 or args[i][0] == '-' or args[i][0] == '@') return error.MissingArgument;
                try options.appendSlice(arena, &.{ arg, args[i] });
            } else if (std.mem.startsWith(u8, arg, "-I") or std.mem.startsWith(u8, arg, "-D") or std.mem.eql(u8, arg, "-lc")) {
                try options.append(arena, arg);
            } else {
                if (std.mem.startsWith(u8, arg, "-")) return error.UnsupportedOption;
                if (root != null) return error.UnexpectedArgument;
                if (!std.mem.endsWith(u8, arg, ".h") or arg[0] == '@') return error.InvalidRoot;
                root = arg;
            }
        } else if (std.mem.eql(u8, arg, "-lc")) {
            link_libc = true;
        } else if (executable and std.mem.eql(u8, arg, "-rdynamic")) {
            rdynamic = true;
        } else if (!translate and std.mem.eql(u8, arg, "--unproven")) {
            unproven = true;
        } else if (library and std.mem.eql(u8, arg, "-static")) {
            continue;
        } else if ((executable or library) and std.mem.eql(u8, arg, "-cflags")) {
            i += 1;
            const start = i;
            while (i < args.len and !std.mem.eql(u8, args[i], "--")) : (i += 1) {}
            if (i == args.len) return error.MissingArgument;
            c_flags = args[start..i];
            try cc.validateFlags(c_flags);
        } else if ((executable or library) and (std.mem.eql(u8, arg, "-isystem") or std.mem.eql(u8, arg, "-idirafter"))) {
            i += 1;
            if (i == args.len or args[i].len == 0 or args[i][0] == '-' or args[i][0] == '@') return error.MissingArgument;
            try c_options.append(arena, if (std.mem.eql(u8, arg, "-isystem")) .{ .system = args[i] } else .{ .after = args[i] });
        } else if (std.mem.startsWith(u8, arg, "-I") or std.mem.startsWith(u8, arg, "-D")) {
            if (!executable and !library) return error.UnsupportedOption;
            if (arg.len == 2) i += 1;
            if (i == args.len) return error.MissingArgument;
            const value = if (arg.len == 2) args[i] else arg[2..];
            if (value.len == 0 or value[0] == '-' or value[0] == '@') return error.MissingArgument;
            try c_options.append(arena, if (arg[1] == 'I') .{ .include = value } else .{ .define = value });
        } else if (std.mem.eql(u8, arg, "--dep")) {
            i += 1;
            if (i == args.len or args[i].len == 0 or args[i][0] == '-') return error.MissingArgument;
            const alias, const id = std.mem.cutScalar(u8, args[i], '=') orelse .{ args[i], args[i] };
            if (alias.len == 0 or id.len == 0) return error.InvalidModule;
            for ([_][]const u8{ "root", "std", "builtin" }) |reserved| {
                if (std.mem.eql(u8, alias, reserved)) return error.ReservedImport;
            }
            if (deps.contains(alias)) return error.DuplicateImport;
            try deps.put(arena, alias, id);
        } else if (std.mem.cutPrefix(u8, arg, "-M")) |spec| {
            if (root != null and graph.modules.count() == 0) return error.UnsupportedOption;
            // Maker emits a pathless root for a library of C sources or objects.
            if (library and root == null and std.mem.eql(u8, spec, "root")) {
                root = "";
            } else {
                try graph.add(arena, spec, deps, pending.single_threaded);
                root = graph.roots.items[0];
                deps = .empty;
            }
            // Either flag replaces the whole inherited query. A session can
            // represent only the root's platform, with baseline CPU by default.
            if (root_target) |fixed| {
                if (pending.triple != null or pending.cpu != null) {
                    if (!std.mem.eql(u8, fixed.triple orelse "native", pending.triple orelse "native") or
                        !std.mem.eql(u8, fixed.cpu orelse "baseline", pending.cpu orelse "baseline")) return error.UnsupportedOption;
                }
                // A module inherits the root's mode.
                if (pending.optimize) |o| if (o != fixed.optimize orelse .debug) return error.UnsupportedOption;
            } else root_target = pending;
            pending = .{};
        } else if (std.mem.cutPrefix(u8, arg, "-fentry=")) |name| {
            if (!executable or is_test) return error.UnsupportedOption;
            if (entry != null) return error.DuplicateOption;
            if (!std.zig.isValidId(name)) return error.InvalidEntry;
            entry = name;
        } else if (std.mem.eql(u8, arg, "-femit-docs")) {
            docs = true;
        } else if (std.mem.cutPrefix(u8, arg, "-femit-bin=")) |path| {
            emit = .{ .path = path };
        } else if (std.mem.eql(u8, arg, "-femit-bin")) {
            emit = .default;
        } else if (std.mem.eql(u8, arg, "-fno-emit-bin")) {
            emit = .none;
        } else if (!translate and std.mem.eql(u8, arg, "-fstrip")) {
            strip = true;
        } else if (!translate and std.mem.startsWith(u8, arg, "-femit-llvm-ir=")) {
            emit_llvm_ir = arg["-femit-llvm-ir=".len..];
            if (emit_llvm_ir.?.len == 0) return error.InvalidOutput;
        } else if (is_test and std.mem.eql(u8, arg, "--test-no-exec")) {
            no_exec = true;
        } else if (is_test and std.mem.eql(u8, arg, "--test-filter")) {
            i += 1;
            if (i == args.len) return error.MissingTestFilter;
            try filters.append(arena, args[i]);
        } else {
            if (std.mem.startsWith(u8, arg, "-")) return error.UnsupportedOption;
            if ((executable or library) and std.mem.endsWith(u8, arg, ".o")) {
                try objects.append(arena, arg);
                continue;
            }
            if (executable or library) {
                if (cc.language(arg) != null) {
                    try c_sources.append(arena, .{ .path = arg, .flags = c_flags });
                    continue;
                }
                if (executable and std.mem.endsWith(u8, arg, ".a")) {
                    // Zig links generated C objects after all explicit inputs.
                    try archives.append(arena, .{ .path = arg, .objects_before = objects.items.len });
                    continue;
                }
            }
            if (root != null) return error.UnexpectedArgument;
            if (!std.mem.endsWith(u8, arg, ".zig")) return error.InvalidRoot;
            root = arg;
        }
    }
    const file = root orelse "";
    if (file.len == 0 and (!library or (objects.items.len == 0 and c_sources.items.len == 0))) return error.MissingRoot;
    const platform = root_target orelse pending;
    const triple = platform.triple orelse "native";
    if (translate) return .{ .translate_c = .{ .header = file, .target = triple, .options = options.items } };
    const zig_lib_dir = maker.fetchRemove(.@"--zig-lib-dir");
    if (deps.count() != 0) return error.MissingModule;
    const dependencies = try graph.validate(arena);
    if (docs and (!listen or file.len == 0)) return error.UnsupportedOption;
    // The checks of what a build generates, as text for whoever asked.
    if (unproven and (listen or emit == .none)) {
        invalid_arg.* = "--unproven";
        return error.UnsupportedOption;
    }
    if ((platform.optimize orelse .debug) == .debug and (strip or emit_llvm_ir != null)) {
        invalid_arg.* = if (strip) "-fstrip" else "-femit-llvm-ir";
        return error.UnsupportedOption;
    }
    if (rdynamic and !link_libc) {
        invalid_arg.* = "-rdynamic";
        return error.UnsupportedOption;
    }
    if (link_libc and entry != null) {
        invalid_arg.* = "-fentry";
        return error.UnsupportedOption;
    }
    if (no_sanitize_c and c_sources.items.len != 0) {
        invalid_arg.* = "-fno-sanitize-c";
        return error.UnsupportedOption;
    }
    // Module.addObject and linkLibrary add an include directory even for a Zig-only link.
    if (c_sources.items.len == 0) for (c_options.items) |option| {
        if (option == .include and (link_libc or (listen and (objects.items.len != 0 or archives.items.len != 0)))) continue;
        invalid_arg.* = option.flag();
        return error.UnsupportedOption;
    };
    if (maker.fetchRemove(.@"--build-root")) |dir| {
        if (!listen and !std.mem.eql(u8, dir, ".")) {
            invalid_arg.* = "--build-root";
            return error.UnsupportedOption;
        }
    }
    if (listen and emit == .path) return error.ListenWithExplicitOutput;
    if (emit == .path and emit.path.len == 0) return error.InvalidOutput;
    var listener: ?Listen = null;
    if (listen or emit == .default) {
        const first = if (file.len != 0) file else if (objects.items.len != 0) objects.items[0] else c_sources.items[0].path;
        const implicit = if (is_test) "test" else Io.Dir.path.stem(first);
        const name = provided_name orelse if (graph.modules.count() != 0) graph.modules.keys()[0] else implicit;
        const basename = if (object) try arena.print("{s}.o", .{name}) else if (library) try arena.print("lib{s}.a", .{name}) else name;
        if (basename.len == 0 or std.mem.eql(u8, basename, ".") or std.mem.eql(u8, basename, "..")) return error.InvalidOutput;
        if (listen) {
            listener = .{
                .name = basename,
                .docs = if (docs) .{ .root_name = name, .dependencies = dependencies } else null,
            };
        } else if (run or is_test) {
            emit = .{ .cache = basename };
        } else {
            emit = .{ .path = basename };
        }
    }
    const build: Build = .{
        .root = file,
        .graph = graph,
        .zig_lib_dir = zig_lib_dir,
        .cache_dir = maker.get(.@"--cache-dir"),
        .global_cache_dir = maker.get(.@"--global-cache-dir"),
        .c_sources = c_sources.items,
        .c_options = c_options.items,
        .objects = objects.items,
        .archives = archives.items,
        .emit = emit,
        .entry = entry,
        .filters = filters.items,
        .no_exec = no_exec or listen,
        .run_args = run_args,
        .target = triple,
        .cpu = if (platform.cpu) |cpu| if (std.mem.eql(u8, cpu, "baseline")) null else cpu else null,
        .no_llvm = no_llvm,
        .single_threaded = platform.single_threaded orelse false,
        .optimize = platform.optimize orelse .debug,
        .strip = strip,
        .emit_llvm_ir = emit_llvm_ir,
        .link_libc = link_libc,
        .rdynamic = rdynamic,
        .unproven = unproven,
        .listen = listener,
    };
    if (is_test) return .{ .@"test" = build };
    if (object) return .{ .build_obj = build };
    if (library) return .{ .build_lib = build };
    return if (run) .{ .run = build } else .{ .build_exe = build };
}

test "translate-c plans one header and forwards ordered preprocessor and Maker options" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const request = (try parse(a, &.{ "translate-c", "-Ifirst", "a b.h", "-D", "N=1 + 2", "-I", "next dir", "-DFLAG", "-isystem", "sys" })).translate_c;
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "my zig", "translate-c", "-target", "native", "-O", "Debug", "-Ifirst", "-D", "N=1 + 2", "-I", "next dir", "-DFLAG", "-isystem", "sys", "a b.h" }), try request.plan(a, "my zig"));
    try testing.expectError(error.MissingRoot, parse(a, &.{ "translate-c", "-DFLAG" }));
    try testing.expectError(error.UnexpectedArgument, parse(a, &.{ "translate-c", "a.h", "b.h" }));
    try testing.expectError(error.InvalidRoot, parse(a, &.{ "translate-c", "@args.h" }));
    try testing.expectError(error.InvalidRoot, parse(a, &.{ "translate-c", "a.c" }));
    try testing.expectError(error.MissingArgument, parse(a, &.{ "translate-c", "a.h", "-I", "@args" }));
    try testing.expectError(error.MissingArgument, parse(a, &.{ "translate-c", "a.h", "-D" }));
    const server = (try parse(a, &.{ "translate-c", "-lc", "--cache-dir", "local dir", "--global-cache-dir", "global", "-idirafter", "last dir", "a.h", "--listen=-" })).translate_c;
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "-lc", "--cache-dir", "local dir", "--global-cache-dir", "global", "-idirafter", "last dir", "--listen=-" }), server.options);
    try testing.expectError(error.MissingArgument, parse(a, &.{ "translate-c", "a.h", "-idirafter", "--listen=-" }));
    try testing.expectError(error.MissingArgument, parse(a, &.{ "translate-c", "a.h", "--cache-dir", "@args" }));
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "translate-c", "a.h", "--name", "foo" }));
    try testing.expectError(error.ExpectedDebug, parse(a, &.{ "translate-c", "a.h", "-O", "ReleaseFast" }));
}

test "Maker forwards a pathless C library root with its own target and flags" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lib = (try parse(a, &.{
        "build-lib", "-cflags",    "-std=c90",          "-DUNITY", "--",      "src/foo.c", "src/bar.c",
        "-Odebug",   "-target",    "x86_64-linux-musl", "-I",      "Headers", "-Mroot",    "-lc",
        "-static",   "--listen=-",
    })).build_lib;
    try testing.expectEqualStrings("", lib.root);
    try testing.expectEqualStrings("x86_64-linux-musl", lib.target);
    try testing.expect(lib.link_libc);
    try testing.expectEqualStrings("Headers", lib.c_options[0].include);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "-std=c90", "-DUNITY" }), lib.c_sources[1].flags);
    try testing.expectEqualStrings("libfoo.a", (try parse(a, &.{ "build-lib", "src/foo.c" })).build_lib.emit.path);
    try testing.expectError(error.MissingRoot, parse(a, &.{ "build-lib", "-Mroot", "-lc" }));
}

test "executables accept C, object and archive paths, libraries accept objects in input order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const b = (try parse(a, &.{ "build-exe", "a.c", "x.a", "a.o", "root.zig", "b.o", "y.a", "b.c", "--listen=-" })).build_exe;
    try testing.expectEqualDeep(@as([]const cc.Source, &.{ .{ .path = "a.c", .flags = &.{} }, .{ .path = "b.c", .flags = &.{} } }), b.c_sources);
    try testing.expectEqualStrings("a.c", (try parse(a, &.{ "run", "root.zig", "a.c" })).run.c_sources[0].path);
    try testing.expectError(error.UnexpectedArgument, parse(a, &.{ "build-obj", "root.zig", "a.c" }));
    try testing.expectError(error.MissingRoot, parse(a, &.{ "build-exe", "a.c" }));
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "a.o", "b.o" }), b.objects);
    try testing.expectEqualDeep(@as([]const Archive, &.{
        .{ .path = "x.a", .objects_before = 0 }, .{ .path = "y.a", .objects_before = 2 },
    }), b.archives);
    try testing.expectEqualStrings("x.a", (try parse(a, &.{ "run", "root.zig", "x.a" })).run.archives[0].path);
    try testing.expectError(error.UnexpectedArgument, parse(a, &.{ "build-obj", "root.zig", "x.o" }));
    const lib = (try parse(a, &.{ "build-lib", "src/a.o", "b.o", "-static" })).build_lib;
    try testing.expectEqualStrings("", lib.root);
    try testing.expectEqualStrings("liba.a", lib.emit.path);
    const mixed_lib = (try parse(a, &.{ "build-lib", "src/a.o", "-Iheaders", "-Mroot=lib.zig", "b.o", "--listen=-" })).build_lib;
    try testing.expectEqualStrings("lib.zig", mixed_lib.root);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "src/a.o", "b.o" }), mixed_lib.objects);
    try testing.expectError(error.MissingRoot, parse(a, &.{ "build-exe", "a.o" }));
    const linked = (try parse(a, &.{ "build-exe", "lib.o", "-I", "generated headers", "root.zig", "--listen=-" })).build_exe;
    try testing.expectEqualStrings("lib.o", linked.objects[0]);
    const mixed = (try parse(a, &.{ "build-exe", "lib.o", "-I", "generated headers", "root.zig", "a.c", "-DEXTRA=9", "--listen=-" })).build_exe;
    try testing.expectEqualDeep(@as([]const cc.Option, &.{ .{ .include = "generated headers" }, .{ .define = "EXTRA=9" } }), mixed.c_options);
}

test "tests accept link inputs when checking, linking without running and serving Maker" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const check = try parse(a, &.{ "test", "suite.zig", "leaf.c", "-DOFFSET=37", "-fno-emit-bin" });
    try testing.expect(check.checkOnly());
    try testing.expectEqualStrings("leaf.c", check.@"test".c_sources[0].path);
    try testing.expectEqualStrings("OFFSET=37", check.@"test".c_options[0].define);
    const emit = try parse(a, &.{ "test", "leaf.o", "suite.zig", "--test-no-exec", "-femit-bin=suite" });
    try testing.expect(!emit.checkOnly() and emit.@"test".no_exec);
    try testing.expectEqualStrings("leaf.o", emit.@"test".objects[0]);
    try testing.expectEqualStrings("suite", emit.@"test".emit.path);
    const maker = try parse(a, &.{ "test", "lib.a", "-Igenerated", "-Mroot=suite.zig", "--listen=-" });
    try testing.expect(maker.listener() != null and maker.@"test".no_exec);
    try testing.expectEqualStrings("lib.a", maker.@"test".archives[0].path);
}

test "only run ends compiler options at a standalone --" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const b = (try parse(a, &.{ "run", "a.zig", "-cflags", "-Wall", "--", "b.c", "--", "", "two words", "--", "--listen=-", "c.c" })).run;
    try testing.expectEqual(1, b.c_sources.len);
    try testing.expectEqualStrings("b.c", b.c_sources[0].path);
    const expected: []const []const u8 = &.{ "./app", "", "two words", "--", "--listen=-", "c.c" };
    try testing.expectEqualDeep(expected, try b.runArgv(a, "./app"));
    for ([_][]const []const u8{ &.{ "run", "a.zig" }, &.{ "run", "a.zig", "--" } }) |args| {
        const plain = (try parse(a, args)).run;
        try testing.expectEqualDeep(expected[0..1], try plain.runArgv(a, "./app"));
    }
    try testing.expectError(error.MissingRoot, parse(a, &.{ "run", "--", "a.zig" }));
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "test", "a.zig", "--" }));
}

test "-cflags persists across adjacent sources, replaces and resets independently of module options" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const first = [_][]const u8{ "-I", "dir one", "-DN=4", "-UN", "-DN=4" };
    const second = [_][]const u8{ "-std=c11", "-Wall", "-D", "N=3 + 2" };
    const args = .{ "build-exe", "plain.c", "-cflags" } ++ first ++ .{ "--", "a.c", "b.cpp", "-cflags" } ++ second ++
        .{ "--", "c.c", "-cflags", "--", "d.c", "-DGLOBAL", "-Mroot=main.zig", "--listen=-" };
    const b = (try parse(a, &args)).build_exe;
    try testing.expectEqualDeep(@as([]const cc.Source, &.{
        .{ .path = "plain.c", .flags = &.{} },
        .{ .path = "a.c", .flags = &first },
        .{ .path = "b.cpp", .flags = &first },
        .{ .path = "c.c", .flags = &second },
        .{ .path = "d.c", .flags = &.{} },
    }), b.c_sources);
    try testing.expectEqualDeep(@as([]const cc.Option, &.{.{ .define = "GLOBAL" }}), b.c_options);
    try testing.expectError(error.MissingArgument, parse(a, &.{ "run", "root.zig", "-cflags", "-DN" }));
    try testing.expectError(error.MissingArgument, parse(a, &.{ "test", "root.zig", "-cflags", "-I", "--", "a.c" }));
    for ([_][]const u8{ "-O3", "-target", "@args", "-o", "-MF" }) |bad|
        try testing.expectError(error.UnsupportedOption, parse(a, &.{ "run", "root.zig", "-cflags", bad, "--", "a.c" }));
}

test "C options keep order and duplicates across source arguments" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const b = (try parse(a, &.{ "run", "-Ifirst", "a.c", "-D", "N=1 + 2", "root.zig", "-I", "next dir", "b.c", "-DFLAG", "-Ifirst" })).run;
    try testing.expectEqualDeep(@as([]const cc.Option, &.{ .{ .include = "first" }, .{ .define = "N=1 + 2" }, .{ .include = "next dir" }, .{ .define = "FLAG" }, .{ .include = "first" } }), b.c_options);
    const mixed = (try parse(a, &.{ "build-exe", "a.c", "-idirafter", "late dir", "-DNAME=one", "-isystem", "sys dir", "--dep", "api", "-Mroot=app.zig", "-Mapi=generated/api.zig", "--listen=-" })).build_exe;
    try testing.expectEqualDeep(@as([]const cc.Option, &.{ .{ .after = "late dir" }, .{ .define = "NAME=one" }, .{ .system = "sys dir" } }), mixed.c_options);
    for ([_][]const u8{ "-I", "-D", "-isystem", "-idirafter" }) |flag| {
        try testing.expectError(error.MissingArgument, parse(a, &.{ "run", "root.zig", "a.c", flag }));
        for ([_][]const u8{ "", "-Odebug", "@args" }) |bad| try testing.expectError(error.MissingArgument, parse(a, &.{ "run", "root.zig", "a.c", flag, bad }));
        for ([_][]const u8{ "run", "build-exe", "test", "build-obj" }) |cmd| try testing.expectError(error.UnsupportedOption, parse(a, &.{ cmd, "root.zig", flag, "value" }));
    }
    try testing.expectError(error.MissingArgument, parse(a, &.{ "run", "root.zig", "a.c", "-I@args" }));
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "build-exe", "lib.o", "-Iheaders", "root.zig", "-DX", "--listen=-" }));
}

test "build-obj accepts a direct destination or a Maker listener but no entry" {
    const a = testing.allocator;
    const b = (try parse(a, &.{ "build-obj", "-O", "Debug", "src/math.zig", "-femit-bin=lib.o" })).build_obj;
    try testing.expectEqualStrings("lib.o", b.emit.path);
    try testing.expect(b.listen == null);
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "build-obj", "math.zig", "-fentry=start" }));
    try testing.expectError(error.ListenWithExplicitOutput, parse(a, &.{ "build-obj", "math.zig", "--listen=-", "-femit-bin=lib.o" }));

    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const cmd = try parse(arena.allocator(), &.{ "build-obj", "-Odebug", "-Mroot=src/math.zig", "--name", "lib", "--cache-dir", "cache", "--listen=-" });
    try testing.expect(cmd == .build_obj);
    try testing.expectEqualDeep(Listen{ .name = "lib.o" }, cmd.listener().?);
}

test "thread mode defaults to multi, last flag wins and modules inherit" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expect(!(try parse(a, &.{ "run", "app.zig" })).run.single_threaded);
    try testing.expect(!(try parse(a, &.{ "test", "-fsingle-threaded", "-fno-single-threaded", "app.zig" })).@"test".single_threaded);
    const b = (try parse(a, &.{
        "build-exe",  "-fno-single-threaded", "-fsingle-threaded", "--dep",                "lib",   "--dep",  "shared",            "-Mroot=app.zig",
        "--dep",      "child",                "-Mlib=lib.zig",     "-fno-single-threaded", "--dep", "shared", "-Mchild=child.zig", "-Mshared=shared.zig",
        "--listen=-",
    })).build_exe;
    try testing.expect(b.single_threaded);
    try testing.expect(b.graph.modules.get("lib").?.single_threaded.?);
    try testing.expect(!b.graph.modules.get("child").?.single_threaded.?);
    try testing.expect(!b.graph.modules.get("shared").?.single_threaded.?);
}

test "Maker baseline and mixed-source CPU selection" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "build-lib", "build-exe", "test" }) |cmd| {
        const command = try parse(a, &.{ cmd, "-Odebug", "-target", "x86_64-linux", "-mcpu", "baseline", "-Mroot=app.zig", "--listen=-" });
        const build = switch (command) {
            .build_lib, .build_exe, .@"test" => |b| b,
            else => return error.UnexpectedCommand,
        };
        try testing.expectEqualStrings("x86_64-linux", build.target);
        try testing.expectEqualStrings("app.zig", build.root);
        try testing.expect(command.listener() != null);
    }
    for ([_][]const []const u8{ &.{ "-mcpu", "x86_64_v2" }, &.{"-mcpu=x86_64_v2"} }) |flags| {
        const command = try parse(a, try std.mem.concat(a, []const u8, &.{ &.{ "run", "app.zig", "file.c", "other.cpp" }, flags }));
        try testing.expectEqualStrings("x86_64_v2", command.run.cpu.?);
        try testing.expectEqual(2, command.run.c_sources.len);
    }
    const repeated = try parse(a, &.{ "run", "app.zig", "-mcpu=baseline", "-mcpu=x86_64_v2" });
    try testing.expectEqualStrings("x86_64_v2", repeated.run.cpu.?);
    try testing.expectError(error.MissingArgument, parse(a, &.{ "build-lib", "lib.zig", "-mcpu" }));
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "test", "app.zig", "-mcpu", "native+avx" }));
}

test "Maker can disable LTO for a Debug executable" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    _ = try parse(arena.allocator(), &.{ "build-exe", "app.zig", "-fno-lto" });
    try testing.expectError(error.UnsupportedOption, parse(arena.allocator(), &.{ "build-exe", "app.zig", "-flto" }));
}

test "Maker links a Debug static Zig library with its generated include directory" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const common = .{ "--cache-dir", ".zig-cache", "--global-cache-dir", "/global", "--build-root", ".", "--name" };
    const tail = .{ "--zig-lib-dir", "/zig/lib/", "--listen=-" };
    const lib = try parse(a, &(.{ "build-lib", "-Odebug", "-Mroot=offset.zig" } ++ common ++ .{ "delta", "-static" } ++ tail));
    try testing.expect(lib == .build_lib);
    try testing.expectEqualStrings("offset.zig", lib.build_lib.root);
    try testing.expectEqualDeep(Listen{ .name = "libdelta.a" }, lib.listener().?);
    const check = try parse(a, &.{ "build-lib", "src/math.zig", "-fno-emit-bin", "--listen=-" });
    try testing.expect(check.checkOnly());
    try testing.expectEqualStrings("libmath.a", check.listener().?.name);
    const archive = ".zig-cache/o/digest/libdelta.a";
    const exe = (try parse(a, &(.{ "build-exe", archive, "-Odebug", "-I", ".zig-cache/o/headers", "-Mroot=caller.zig" } ++ common ++ .{"caller"} ++ tail))).build_exe;
    try testing.expectEqualStrings(archive, exe.archives[0].path);
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "build-exe", archive, "-Iheaders", "caller.zig" }));
    for ([_][]const u8{ "-dynamic", "-fentry=start", "-Iheaders", "-DX" }) |flag| {
        try testing.expectError(error.UnsupportedOption, parse(a, &.{ "build-lib", "offset.zig", flag }));
    }
    const mixed = (try parse(a, &.{ "build-lib", "offset.zig", "a.c" })).build_lib;
    try testing.expectEqualStrings("a.c", mixed.c_sources[0].path);
    try testing.expectError(error.UnexpectedArgument, parse(a, &.{ "build-lib", "offset.zig", "a.a" }));
    try testing.expectError(error.ListenWithExplicitOutput, parse(a, &.{ "build-lib", "offset.zig", "--listen=-", "-femit-bin=x.a" }));
}

test "Zig source commands take --zig-lib-dir and the cache directories" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "build-exe", "build-obj", "run", "test" }) |cmd| {
        const parsed = try parse(a, &.{ cmd, "--zig-lib-dir", "my lib", "app.zig" });
        switch (parsed) {
            inline .build_exe, .build_obj, .run, .@"test" => |b| try testing.expectEqualStrings("my lib", b.zig_lib_dir.?),
            else => unreachable,
        }
    }
    try testing.expectError(error.DuplicateOption, parse(a, &.{ "run", "a.zig", "--zig-lib-dir", "a", "--zig-lib-dir", "b" }));
    try testing.expectError(error.MissingArgument, parse(a, &.{ "test", "a.zig", "--zig-lib-dir" }));
    const run = (try parse(a, &.{ "run", "a.zig", "--zig-lib-dir", "lib", "--cache-dir", "cache" })).run;
    try testing.expectEqualStrings("cache", run.cache_dir.?);
    try testing.expect((try parse(a, &.{ "build-exe", "a.zig" })).build_exe.cache_dir == null);
    const both = (try parse(a, &.{ "test", "a.zig", "--cache-dir", "near", "--global-cache-dir", "far" })).@"test";
    try testing.expectEqualStrings("near", both.cache_dir.?);
    try testing.expectEqualStrings("far", both.global_cache_dir.?);
}

test "Maker repeats the root target across a diamond with private options modules" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const platform = [_][]const u8{ "-Odebug", "-target", "x86_64-linux", "-mcpu", "baseline" };
    const args = [_][]const u8{"test"} ++ platform ++
        .{ "--dep", "left", "--dep", "right", "-Mroot=root.zig" } ++ platform ++
        .{ "--dep", "common", "--dep", "settings", "-Mleft=left/root.zig" } ++ platform ++
        .{ "--dep", "common", "--dep", "settings=settings0", "-Mright=right/root.zig" } ++ platform ++
        .{ "-Mcommon=base/root.zig", "-Msettings=a/options.zig", "-Msettings0=b/options.zig", "--listen=-" };
    const b = (try parse(a, &args)).@"test";
    try testing.expectEqualStrings("x86_64-linux", b.target);
    const graph = &b.graph.modules;
    for ([_][]const u8{ "left", "right" }, [_][]const u8{ "a/options.zig", "b/options.zig" }) |side, expected| {
        const parent = import_path.lookup(graph, "root.zig", side).?;
        try testing.expectEqualStrings("mod:common:root.zig", import_path.lookup(graph, parent, "common").?);
        const settings = import_path.lookup(graph, parent, "settings").?;
        const host, _ = b.graph.source(b.root, settings);
        try testing.expectEqualStrings(expected, host);
    }
    const root = [_][]const u8{ "test", "-target", "x86_64-linux", "--dep", "lib", "-Mroot=root.zig" };
    _ = try parse(a, &(root ++ .{ "-target", "native", "-target", "x86_64-linux", "-Mlib=lib.zig" }));
    try testing.expectError(error.UnsupportedOption, parse(a, &(root ++ .{ "-target", "aarch64-linux", "-Mlib=lib.zig" })));
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "test", "--dep", "lib", "-Mroot=root.zig", "-target", "aarch64-linux", "-Mlib=lib.zig" }));
}

test "only a module without a target query inherits the root platform" {
    const Platform = enum { native, native_v2, linux, linux_v2 };
    const cases = [_]struct { args: []const []const u8, platform: ?Platform }{
        .{ .args = &.{"-Odebug"}, .platform = null },
        .{ .args = &.{ "-target", "native" }, .platform = .native },
        .{ .args = &.{"-mcpu=baseline"}, .platform = .native },
        .{ .args = &.{"-mcpu=native"}, .platform = .native },
        .{ .args = &.{ "-mcpu", "x86_64_v2" }, .platform = .native_v2 },
        .{ .args = &.{ "-target", "x86_64-linux" }, .platform = .linux },
        .{ .args = &.{ "-target", "x86_64-linux", "-mcpu", "native" }, .platform = .linux },
        .{ .args = &.{ "-mcpu=x86_64_v2", "-target", "x86_64-linux", "-mcpu", "baseline" }, .platform = .linux },
        .{ .args = &.{ "-Odebug", "-target", "x86_64-linux", "-mcpu", "x86_64_v2" }, .platform = .linux_v2 },
        .{ .args = &.{ "-target", "native", "-mcpu=baseline", "-Odebug", "-mcpu=x86_64_v2", "-target", "x86_64-linux", "-O", "debug" }, .platform = .linux_v2 },
    };
    for (cases) |root| for (cases) |lib| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const args = try std.mem.concat(a, []const u8, &.{ &.{"test"}, root.args, &.{ "--dep", "lib", "-Mroot=root.zig" }, lib.args, &.{ "-Mlib=lib.zig", "-mcpu=x86_64_v2" } });
        const expected = root.platform orelse .native;
        const result = parse(a, args);
        if (lib.platform != null and lib.platform != expected) {
            try testing.expectError(error.UnsupportedOption, result);
            continue;
        }
        const b = (try result).@"test";
        try testing.expectEqualStrings(if (expected == .native or expected == .native_v2) "native" else "x86_64-linux", b.target);
        try testing.expectEqualStrings(if (expected == .native_v2 or expected == .linux_v2) "x86_64_v2" else "baseline", b.cpu orelse "baseline");
    };
}

test "module options bind to the next -M, including forward references and cycles" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const b = (try parse(a, &.{
        "run",        "-Odebug",                            "--dep",                "item=second", "-Mapp=src/main.zig",
        "--dep",      "app",                                "-Mfirst=one/main.zig", "-Odebug",     "--dep",
        "item=first", "-Msecond=/work/sub/../two/main.zig",
    })).run;
    try b.graph.locate(a, "/work");
    const graph = &b.graph.modules;
    try testing.expectEqualStrings("/work/one", graph.get("first").?.directory.?);
    try testing.expectEqualStrings("/work/two", graph.get("second").?.directory.?);
    try testing.expectEqualStrings("src/main.zig", b.root);
    try testing.expectEqualStrings("mod:second:main.zig", import_path.lookup(graph, "main.zig", "item").?);
    try testing.expectEqualStrings("mod:first:main.zig", import_path.lookup(graph, "mod:second:sub/x.zig", "item").?);
    try testing.expectEqualStrings("main.zig", import_path.lookup(graph, "mod:first:main.zig", "app").?);
    try testing.expectEqual(null, import_path.lookup(graph, "mod:first:main.zig", "item"));
    const host, const relative = b.graph.source(b.root, "mod:first:sub/x.zig");
    try testing.expectEqualStrings("one/main.zig", host);
    try testing.expectEqualStrings("sub/x.zig", relative);
    const second, _ = b.graph.source(b.root, "mod:second:sub/x.zig");
    try testing.expectEqualStrings("/work/two/main.zig", second);
    try testing.expectError(error.UnknownModule, parse(a, &.{ "run", "--dep", "x", "-Ma=a.zig" }));
    try testing.expectError(error.UnusedModule, parse(a, &.{ "run", "-Ma=a.zig", "-Mx=x.zig" }));
    try testing.expectError(error.MissingModule, parse(a, &.{ "run", "-Ma=a.zig", "--dep", "x" }));
    try testing.expectError(error.DuplicateModule, parse(a, &.{ "run", "-Ma=a.zig", "-Ma=b.zig" }));
    try testing.expectError(error.DuplicateImport, parse(a, &.{ "run", "--dep", "x", "--dep", "x=y", "-Ma=a.zig" }));
    try testing.expectError(error.ReservedImport, parse(a, &.{ "run", "--dep", "std=x", "-Ma=a.zig" }));
}

test "listen accepts one Maker root and confines output to its digest directory" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const b = (try parse(a, &.{ "build-exe", "-Odebug", "-Mroot=src/app.zig", "--name", "tool", "--cache-dir", "cache", "--listen=-" })).build_exe;
    try testing.expectEqualStrings("src/app.zig", b.root);
    try testing.expectEqualStrings("tool", b.listen.?.name);
    try testing.expectEqualStrings("cache", b.cache_dir.?);
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "run", "a.zig", "--listen=-" }));
    try testing.expectError(error.InvalidOutput, parse(a, &.{ "build-exe", "a.zig", "--listen=-", "--name", "../bad" }));
    try testing.expectError(error.ListenWithExplicitOutput, parse(a, &.{ "build-exe", "a.zig", "-femit-bin=foo", "--listen=-" }));
    try testing.expectError(error.DuplicateOption, parse(a, &.{ "build-exe", "a.zig", "--listen=-", "--listen=-" }));
    var unsupported: ?[]const u8 = null;
    try testing.expectError(error.UnsupportedOption, parseReporting(a, &.{ "build-exe", "a.zig", "-Mdep=b.zig", "--listen=-" }, &unsupported));
    try testing.expectEqualStrings("-Mdep=b.zig", unsupported.?);
}

test "standalone commands take no operands" {
    for ([_][]const u8{ "help", "-h", "--help" }) |cmd| try testing.expect(try parse(testing.allocator, &.{cmd}) == .help);
    for ([_][]const u8{ "version", "--version" }) |cmd| try testing.expect(try parse(testing.allocator, &.{cmd}) == .version);
    try testing.expectError(error.MissingCommand, parse(testing.allocator, &.{}));
    try testing.expectError(error.UnknownCommand, parse(testing.allocator, &.{"unknown"}));
    try testing.expectError(error.UnexpectedArgument, parse(testing.allocator, &.{ "help", "run" }));
    try testing.expectError(error.UnexpectedArgument, parse(testing.allocator, &.{ "version", "-h" }));
}

test "test listener builds without running and keeps filters for check-only updates" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cmd = try parse(a, &.{ "test", "app.zig", "--listen=-" });
    try testing.expect(cmd.@"test".no_exec and cmd.@"test".emit != .none);
    try testing.expectEqualStrings("test", cmd.listener().?.name);
    const module = (try parse(a, &.{ "test", "-Mroot=app.zig", "--listen=-" })).@"test";
    try testing.expectEqualStrings("root", module.listen.?.name);
    const check = (try parse(a, &.{
        "test",   "--test-filter", "alpha",       "-Mroot=app.zig", "--listen=-",    "--test-filter", "beta",
        "--name", "suite",         "--cache-dir", "cache",          "-fno-emit-bin",
    })).@"test";
    try testing.expect(check.no_exec and check.emit == .none);
    try testing.expectEqualStrings("suite", check.listen.?.name);
    try testing.expectEqualStrings("cache", check.cache_dir.?);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "alpha", "beta" }), check.filters);
    try testing.expectError(error.ListenWithExplicitOutput, parse(a, &.{ "test", "app.zig", "--listen=-", "-femit-bin=foo" }));
}

test "standalone replay accepts Maker's current build root" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cmd = try parse(a, &.{ "build-exe", "-Mroot=app.zig", "--build-root", ".", "-femit-bin=out" });
    try testing.expectEqualStrings("app.zig", cmd.build_exe.root);
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "build-exe", "app.zig", "--build-root", "other" }));
}

test "disabling C sanitization has no effect on Zig-only modules" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cmd = try parse(a, &.{ "build-exe", "--dep", "util", "-Mroot=app.zig", "-fno-sanitize-c", "-Mutil=util.zig", "--listen=-" });
    try testing.expect(cmd.build_exe.graph.modules.contains("util"));
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "build-exe", "-fno-sanitize-c", "stub.c", "app.zig" }));
}

test "Maker can explicitly select threaded and unstripped modules" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "-fno-single-threaded", "-fsingle-threaded" }, [_]bool{ false, true }) |flag, single| {
        const cmd = try parse(a, &.{ "build-exe", flag, "-fno-strip", "-Mroot=app.zig" });
        try testing.expectEqualStrings("app.zig", cmd.build_exe.root);
        try testing.expectEqual(single, cmd.build_exe.single_threaded);
    }
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "build-exe", "-fstrip", "app.zig" }));
    const release = (try parse(a, &.{ "build-exe", "-fstrip", "-Ofast", "app.zig", "-fno-emit-bin", "-femit-llvm-ir=app.ll" })).build_exe;
    try testing.expect(release.strip);
    try testing.expectEqualStrings("app.ll", release.emit_llvm_ir.?);
}

test "executables ignore -fPIE and objects reject it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expect(try parse(a, &.{ "build-exe", "-Mroot=app.zig", "-fno-PIE", "--listen=-" }) == .build_exe);
    try testing.expect(try parse(a, &.{ "run", "-lc", "-fPIE", "app.zig" }) == .run);
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "build-obj", "-fPIE", "app.zig" }));
}

test "Maker can explicitly select the non-LLVM backend" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cmd = try parse(a, &.{ "test", "-fno-llvm", "-Odebug", "-Mroot=app.zig", "--listen=-" });
    try testing.expectEqualStrings("app.zig", cmd.@"test".root);
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "test", "-fllvm", "app.zig" }));
}

test "test keeps filters in argument order on either side of the root" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const defaults = (try parse(a, &.{ "test", "a.zig" })).@"test";
    try testing.expectEqualStrings("native", defaults.target);
    try testing.expectEqual(0, defaults.filters.len);

    const result = (try parse(a, &.{
        "test",          "--test-filter", "a b",     "-O",           "Debug",         "a.zig",
        "--test-filter", "a b",           "-target", "x86_64-linux", "--test-filter", "-prefix",
    })).@"test";
    try testing.expectEqualStrings("a.zig", result.root);
    try testing.expectEqualStrings("x86_64-linux", result.target);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "a b", "a b", "-prefix" }), result.filters);

    const joined = try parse(a, &.{ "test", "-ODebug", "a.zig", "--test-filter", "-Odebug" });
    const split = try parse(a, &.{ "test", "-O", "debug", "a.zig", "--test-filter", "-Odebug" });
    try testing.expectEqualDeep(@as([]const []const u8, &.{"-Odebug"}), joined.@"test".filters);
    try testing.expectEqualDeep(joined, split);
}

test "test shares build validation but has its own options" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectError(error.MissingRoot, parse(a, &.{ "test", "--test-filter", "a.zig" }));
    try testing.expectError(error.MissingTestFilter, parse(a, &.{ "test", "a.zig", "--test-filter" }));
    try testing.expectEqual(.fast, (try parse(a, &.{ "test", "a.zig", "-O", "ReleaseFast" })).@"test".optimize);
    try testing.expectEqual(.safe, (try parse(a, &.{ "test", "a.zig", "-Osafe" })).@"test".optimize);
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "test", "-OReleaseFast", "--dep", "b", "-Mroot=a.zig", "-ODebug", "-Mb=b.zig" }));
    const repeated = try parse(a, &.{ "test", "-target", "native", "a.zig", "-target", "x86_64-linux" });
    try testing.expectEqualStrings("x86_64-linux", repeated.@"test".target);
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "test", "a.zig", "-fentry=start" }));
    try testing.expectError(error.InvalidOutput, parse(a, &.{ "test", "a.zig", "-femit-bin=" }));
    for ([_][]const u8{ "run", "build-exe" }) |cmd| {
        try testing.expectError(error.UnsupportedOption, parse(a, &.{ cmd, "a.zig", "--test-filter", "x" }));
        try testing.expectError(error.UnsupportedOption, parse(a, &.{ cmd, "a.zig", "--test-no-exec" }));
    }
    try testing.expect((try parse(a, &.{ "run", "a.zig", "-femit-bin=x", "-fno-emit-bin" })).checkOnly());
}

test "standalone builds and Maker derive the same artifact basename unless emission overrides it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    inline for (.{
        .{ "build-exe", "build_exe", "unit", "a b.v1" },
        .{ "build-obj", "build_obj", "unit.o", "a b.v1.o" },
        .{ "build-lib", "build_lib", "libunit.a", "liba b.v1.a" },
    }) |case| {
        const cmd, const tag, const unnamed, const named = case;
        const root = "-Munit=src/file.zig";
        const base = .{ cmd, "--name", "ignored", root, "--name", "a b.v1" };
        try testing.expectEqualStrings(unnamed, @field(try parse(a, &.{ cmd, root }), tag).emit.path);
        try testing.expectEqualStrings(named, @field(try parse(a, &base), tag).emit.path);
        try testing.expectEqualStrings(named, (try parse(a, &(base ++ .{"--listen=-"}))).listener().?.name);
        try testing.expectEqualStrings("out/raw", @field(try parse(a, &(base ++ .{"-femit-bin=out/raw"})), tag).emit.path);
        try testing.expectEqualStrings(named, @field(try parse(a, &(base ++ .{ "-femit-bin=raw", "-femit-bin" })), tag).emit.path);
        try testing.expect((try parse(a, &(base ++ .{"-fno-emit-bin"}))).checkOnly());
    }
}

test "validate each --name as a basename independently of emission" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectError(error.MissingArgument, parse(a, &.{ "build-exe", "a.zig", "--name" }));
    try testing.expectError(error.InvalidOutput, parse(a, &.{ "build-lib", "a.zig", "--name", "sub/dir", "--name", "ok", "-fno-emit-bin" }));
    try testing.expectError(error.InvalidOutput, parse(a, &.{ "build-obj", "a.zig", "--name", "dir/", "-femit-bin=x" }));
    for ([_][]const u8{ "run", "test" }) |cmd| {
        try testing.expectError(error.InvalidOutput, parse(a, &.{ cmd, "a.zig", "--name", "sub/tool" }));
        const named = try parse(a, &.{ cmd, "a.zig", "--name", "suite", "-femit-bin=x", "-femit-bin" });
        try testing.expectEqualStrings("suite", if (named == .run) named.run.emit.cache else named.@"test".emit.cache);
    }
    for ([_][]const u8{ "", ".", ".." }, [_][]const u8{ ".o", "..o", "...o" }) |name, expected| {
        try testing.expectEqualStrings(expected, (try parse(a, &.{ "build-obj", "a.zig", "--name", name })).build_obj.emit.path);
        try testing.expectError(error.InvalidOutput, parse(a, &.{ "build-exe", "a.zig", "--name", name }));
        try testing.expectEqualStrings("dest", (try parse(a, &.{ "build-exe", "a.zig", "--name", name, "-femit-bin=dest" })).build_exe.emit.path);
    }
    try testing.expectEqualStrings("-foo", (try parse(a, &.{ "build-exe", "a.zig", "--name", "-foo" })).build_exe.emit.path);
}

test "last emission option selects check, default or named output for builds and Maker" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    inline for (.{ "build-exe", "build-obj" }) |cmd| {
        const check = try parse(a, &.{ cmd, "-femit-bin=x", "a.zig", "-fno-emit-bin", "--listen=-" });
        try testing.expect(check.checkOnly() and check.listener() != null);
        const emit = try parse(a, &.{ cmd, "a.zig", "-fno-emit-bin", "-femit-bin" });
        try testing.expect(!emit.checkOnly());
        const named = try parse(a, &.{ cmd, "a.zig", "-fno-emit-bin", "-femit-bin=y" });
        try testing.expectEqualStrings("y", if (named == .build_exe) named.build_exe.emit.path else named.build_obj.emit.path);
    }
}

test "last test emission option wins independently of --test-no-exec" {
    const a = testing.allocator;
    const check = (try parse(a, &.{ "test", "-femit-bin=x", "a.zig", "-fno-emit-bin" })).@"test";
    try testing.expect(check.emit == .none);
    const run = (try parse(a, &.{ "test", "a.zig", "-femit-bin=x", "-femit-bin" })).@"test";
    try testing.expectEqualStrings("test", run.emit.cache);
    try testing.expect(!run.no_exec);
    const build = (try parse(a, &.{ "test", "--test-no-exec", "-fno-emit-bin", "a.zig", "-femit-bin=x=y" })).@"test";
    try testing.expectEqualStrings("x=y", build.emit.path);
    try testing.expect(build.no_exec);
}

test "generated option subsets and orderings preserve values across overrides" {
    const seed = 0xb52;
    var rng: std.Random.DefaultPrng = .init(seed);
    const groups = [_][]const []const u8{
        &.{"src/a b.zig"},   &.{"-fentry=start_2"},  &.{ "-target", "x86_64-linux" },
        &.{ "-O", "Debug" }, &.{"-femit-bin=out=a"},
    };
    for ([_][]const u8{ "run", "build-exe" }, 0..) |cmd, kind| {
        for (0..16) |mask| {
            var order = [_]usize{ 0, 1, 2, 3, 4 };
            for (0..16) |trial| {
                rng.random().shuffle(usize, &order);
                var args: [10][]const u8 = undefined;
                args[0] = cmd;
                var n: usize = 1;
                for (order) |index| {
                    if (index != 0 and (mask >> @intCast(index - 1)) & 1 == 0) continue;
                    const group = groups[index];
                    @memcpy(args[n..][0..group.len], group);
                    n += group.len;
                }
                errdefer print("seed {x}, {s}, mask {x}, trial {d}\n", .{ seed, cmd, mask, trial });
                const result = try parse(testing.allocator, args[0..n]);
                try testing.expect(if (kind == 0) result == .run else result == .build_exe);
                const build = if (kind == 0) result.run else result.build_exe;
                try testing.expectEqualStrings("src/a b.zig", build.root);
                try testing.expectEqualDeep(@as(?[]const u8, if (mask & 1 != 0) "start_2" else null), build.entry);
                try testing.expectEqualStrings(if (mask & 2 != 0) "x86_64-linux" else "native", build.target);
                const expected: Emit = if (mask & 8 != 0) .{ .path = "out=a" } else if (kind == 0) .{ .cache = "a b" } else .{ .path = "a b" };
                try testing.expectEqualDeep(expected, build.emit);
                for (groups[1..], 0..) |group, bit| {
                    if ((mask >> @intCast(bit)) & 1 == 0) continue;
                    @memcpy(args[n..][0..group.len], group);
                    const repeated = parse(testing.allocator, args[0 .. n + group.len]);
                    if (bit == 0) try testing.expectError(error.DuplicateOption, repeated) else try testing.expectEqualDeep(result, try repeated);
                }
            }
        }
    }
}

test "C++ sources share the C batch and require a Zig root" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const b = (try parse(a, &.{ "build-exe", "a.cpp", "b.c", "root.zig", "c.cc", "-DN=7" })).build_exe;
    try testing.expectEqualDeep(@as([]const cc.Source, &.{
        .{ .path = "a.cpp", .flags = &.{} },
        .{ .path = "b.c", .flags = &.{} },
        .{ .path = "c.cc", .flags = &.{} },
    }), b.c_sources);
    try testing.expectEqualStrings("N=7", b.c_options[0].define);
    try testing.expectEqualStrings("a.cxx", (try parse(a, &.{ "run", "root.zig", "a.cxx" })).run.c_sources[0].path);
    try testing.expectError(error.MissingRoot, parse(a, &.{ "build-exe", "a.cpp" }));
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "run", "root.zig", "a.cpp", "-lc++" }));
}

test "libc is a link-wide dependency, not a module or run option" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cmd = try parse(a, &.{ "build-exe", "-I", "include", "--dep", "util", "-Mroot=app.zig", "-Mutil=util.zig", "-lc" });
    try testing.expect(cmd.build_exe.link_libc);
    try testing.expect(!cmd.build_exe.rdynamic);
    try testing.expect((try parse(a, &.{ "build-exe", "-rdynamic", "app.zig", "-lc", "--listen=-" })).build_exe.rdynamic);
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "build-exe", "app.zig", "-rdynamic" }));
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "build-obj", "api.zig", "-lc", "-rdynamic" }));
    try testing.expect((try parse(a, &.{ "build-obj", "-lc", "api.zig" })).build_obj.link_libc);
    try testing.expect((try parse(a, &.{ "build-lib", "api.zig", "-lc", "-static" })).build_lib.link_libc);
    try testing.expect((try parse(a, &.{ "test", "-lc", "test.zig", "-lc", "--listen=-" })).@"test".link_libc);
    try testing.expect(!(try parse(a, &.{ "run", "app.zig", "--", "-lc" })).run.link_libc);
    try testing.expectError(error.UnsupportedOption, parse(a, &.{ "build-exe", "-lc", "app.zig", "-fentry=custom" }));
}

test "malformed builds fail before reaching the host" {
    try testing.expectError(error.MissingRoot, parse(testing.allocator, &.{ "run", "-O", "Debug" }));
    try testing.expectError(error.InvalidRoot, parse(testing.allocator, &.{ "build-exe", "a.hpp" }));
    try testing.expectError(error.UnexpectedArgument, parse(testing.allocator, &.{ "run", "a.zig", "b.zig" }));
    for ([_][]const u8{ "--", "-OReleaseSmall", "-fentry", "-lfoo" }) |arg| {
        try testing.expectError(error.UnsupportedOption, parse(testing.allocator, &.{ "build-exe", "a.zig", arg }));
    }
    try testing.expectError(error.InvalidEntry, parse(testing.allocator, &.{ "run", "a.zig", "-fentry=" }));
    try testing.expectError(error.InvalidEntry, parse(testing.allocator, &.{ "run", "a.zig", "-fentry=2bad" }));
    try testing.expectError(error.InvalidOutput, parse(testing.allocator, &.{ "build-exe", "a.zig", "-femit-bin=" }));
    try testing.expectError(error.MissingTarget, parse(testing.allocator, &.{ "run", "a.zig", "-target" }));
    try testing.expectError(error.MissingTarget, parse(testing.allocator, &.{ "run", "a.zig", "-target", "-O" }));
    try testing.expectError(error.MissingArgument, parse(testing.allocator, &.{ "run", "a.zig", "-O" }));
    try testing.expectError(error.UnsupportedOption, parse(testing.allocator, &.{ "run", "a.zig", "-O", "ReleaseSmall" }));
}
