//! The options of the compile commands, spelled like `zig build-exe`'s.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;
const builtin = @import("builtin");

const Builtin = @import("Builtin.zig");
const cpu_mod = @import("cpu.zig");
const CSource = @import("CSource.zig");
const diag = @import("diag.zig");
const Frontend = @import("Frontend.zig");
const InternPool = @import("InternPool.zig");
const Glibc = @import("link/Glibc.zig");

pub const Command = enum {
    build_exe,
    build_obj,
    build_lib,
    run,
    @"test",
    /// `zig test-obj`: the tests and their runner, as an object.
    test_obj,

    /// Builds tests with a test runner (`test`, `test-obj`).
    pub fn isTest(c: Command) bool {
        return c == .@"test" or c == .test_obj;
    }

    /// Outputs an object (`build-obj`, `test-obj`).
    pub fn isObj(c: Command) bool {
        return c == .build_obj or c == .test_obj;
    }
};

/// What compiles the Zig code: `modes` is bs's backend for a Debug root
/// module and LLVM for a release mode; `own` is bs's backend in every mode,
/// for upstream's programs that bs compiles and runs itself.
pub const Codegen = enum { modes, own };

/// Options shared by the compile commands. Spelled like `zig build-exe`.
// ast-grep-ignore: public-struct-field-default -- options bag: the CLI sets its knobs
pub const Options = struct {
    /// The release modes go through bs's LLVM step (`Release.zig`). Off for
    /// what bs compiles for itself, which its own backend compiles
    /// (`Codegen`).
    codegen: Codegen = .modes,
    command: Command,
    root_src_path: []const u8,
    /// The root module's directory if not `root_src_path`'s (only for
    /// tools bs builds, `Frontend.Options.root_dir`): `--bs-root-dir`, for
    /// translate-c built in a child bs (`TranslateC.ensureBinary`).
    root_dir: ?[]const u8 = null,
    name: ?[]const u8 = null,
    emit_bin: union(enum) { default, path: []const u8, none } = .default,
    /// `-femit-docs[=path]`: the autodocs directory (Docs.zig).
    emit_docs: union(enum) { default, path: []const u8, none } = .none,
    target: ?[]const u8 = null,
    /// `target` is native but for its architecture, which was named, and so
    /// has that architecture's default CPU, as upstream's.
    names_arch: bool = false,
    /// `-mcpu`, resolved (`cpu.resolve`), as `builtin.cpu` reports it;
    /// without it the host's for the native target (`resolveCpu`), else
    /// the baseline.
    cpu: std.Target.Cpu = cpu_mod.baseline,
    /// The target `target` names (`checkTarget`).
    bs_target: InternPool.Target = .x86_64_linux,
    zig_lib_dir: ?[]const u8 = null,
    /// `--cache-dir` and `--global-cache-dir`.
    cache_dir: ?[]const u8 = null,
    global_cache_dir: ?[]const u8 = null,
    /// `--build-root`: the project's directory, for the paths of the
    /// inputs a `--listen=-` build reports.
    build_root: ?[]const u8 = null,
    /// Arguments after `--` for `bs run`.
    run_args: []const []const u8 = &.{},
    /// `bs test` only: the test runner's root source file (`--test-runner`).
    test_runner: ?[]const u8 = null,
    /// `bs test` only: include only tests whose names contain one of these.
    test_filters: []const []const u8 = &.{},
    /// `bs test` only: build the test binary without running it.
    test_no_exec: bool = false,
    /// `--error-format`: how compile errors print to stderr.
    error_format: diag.Format = .text,
    /// `--unproven`: list the safety checks in the program's own files that
    /// the compiler could not prove away (`Unproven.zig`).
    unproven: bool = false,
    /// `-femit-llvm-ir=<path>`: the text a release mode hands to LLVM
    /// (`Release.zig`).
    emit_llvm_ir: ?[]const u8 = null,
    /// Print the typed IR of every analyzed function to stdout
    /// (`--debug-dump-ir`, for bs's own tests and debugging).
    dump_ir: bool = false,
    /// `--stack`: the main thread's stack size in bytes, which std's start
    /// code sets from PT_GNU_STACK; upstream's default is 16 MiB.
    stack_size: u64 = 16 * 1024 * 1024,
    /// `-fsingle-threaded`.
    single_threaded: bool = false,
    /// `-fstrip` on the root module: no debug info in the output, as
    /// upstream's (`builtin.strip_debug_info`).
    strip: bool = false,
    /// `-fentry=<symbol>`: the executable's entry point, in place of
    /// `_start` (C's `main` on aarch64-macos).
    entry: ?[]const u8 = null,
    /// `-ffuzz` on any module: instrument those modules for upstream's
    /// fuzzer and link it (docs/slop/architecture.md, "Fuzzing").
    fuzz: bool = false,
    /// `-ffuzz` or `-fno-fuzz` on the root module, which std and the test
    /// runner inherit, and `builtin.fuzz` reports; other modules have
    /// theirs in `modules`.
    root_fuzz: bool = false,
    /// The root module's `-O` (Debug or ReleaseSafe), `-ferror-tracing`
    /// and `-fvalgrind`, resolved as upstream's: std and the test runner
    /// inherit them, other modules have theirs in `modules`.
    optimize: std.lang.Optimize = .debug,
    error_tracing: bool = true,
    valgrind: bool = true,
    /// The root module's, resolved and inherited as `optimize`.
    code: Frontend.CodeFlags = .{},
    /// `-funwind-tables`, `-fasync-unwind-tables`, `-fno-unwind-tables`:
    /// only what `builtin.unwind_tables` says (Builtin.Options).
    unwind_tables: std.lang.UnwindTables = .async,
    /// `-fPIC` on `build-obj` and `build-lib`, and `-fPIE` on `build-obj`
    /// (which sets both): position-independent code (see
    /// "Position-independent code" in docs/slop/architecture.md). On executables
    /// both are accepted and ignored.
    pic: bool = false,
    pie: bool = false,
    /// `-dynamic` on `build-lib`: a shared object, position-independent.
    dynamic: bool = false,
    /// `-lc` (or another of glibc's libraries, `-lm`, `-lpthread`, ...):
    /// link glibc dynamically, with `glibc_version` resolved from the
    /// target (see "C interop" in docs/slop/architecture.md).
    link_libc: bool = false,
    /// The glibc of a gnu target, linked or not (`checkTarget`).
    glibc_version: ?std.SemanticVersion = null,
    /// `-lc` with a musl target: musl's libc.a and crt1.o, built from the
    /// zig lib directory's sources by upstream's Clang (CSource.zig) and
    /// linked statically, as upstream's.
    musl: bool = false,
    /// A Linux target, resolved as upstream's (`checkTarget`), for
    /// builtin; `native_os` when the target names no OS, whose kernel,
    /// glibc and dynamic linker, or macOS version, this system decides.
    linux: ?std.Target = null,
    native_os: bool = false,
    /// aarch64-macos: the macOS versions, the default, those the target
    /// names (`-target aarch64-macos.13.0`), or this system's for the
    /// native target, as upstream resolves them.
    macos_version: std.SemanticVersion.Range = Builtin.macos_default,
    /// aarch64-macos: the version of the SDK it links against, as
    /// upstream's: the system SDK's for the native target when one is
    /// installed, else the zig lib directory's (`CSource.darwinSdkVersion`).
    macos_sdk: ?std.SemanticVersion = null,
    /// `-lc++` (or `-lstdc++`, `-lc++abi`, `-lsupc++`, as upstream): libc++'s
    /// headers for the C and C++ sources, and in an executable libc++,
    /// libc++abi and libunwind, built from the lib directory (CSource.zig).
    /// Implies `link_libc`.
    link_libcpp: bool = false,
    /// `-dynamic` on an executable, which only `-lc` makes one.
    exe_dynamic: bool = false,
    /// `-rdynamic`: a dynamic executable exports all its global
    /// definitions, Zig's and the objects', for the shared objects it
    /// loads (a Lua interpreter's C modules), as upstream's.
    rdynamic: bool = false,
    /// `-fallow-shlib-undefined`, which only aarch64-macos links read
    /// (`Emit.allow_undefined`).
    allow_shlib_undefined: bool = false,
    /// ELF objects (`.o`) and archives (`.a`) to link into the executable,
    /// in command-line order (docs/slop/architecture.md, "Object, archive and
    /// shared-library inputs").
    link_inputs: []const []const u8 = &.{},
    /// Shared libraries (`.so`) the executable imports from, in
    /// command-line order, given by path or found by `-l`.
    shared_libs: []const []const u8 = &.{},
    /// The DT_NEEDED name of each of `shared_libs` that has no DT_SONAME,
    /// as upstream's linkers write it: the file name of one `-l` found,
    /// else the path as given.
    shared_names: []const []const u8 = &.{},
    /// DT_RUNPATH of a dynamically linked executable, as upstream's: the
    /// `-rpath` arguments, then for the native target the `-L`
    /// directories, without repeats, joined with ':'; null for none.
    runpath: ?[]const u8 = null,
    /// The `-L` and `-F` directories that exist, then the native SDK's,
    /// where an aarch64-macos link looks for the libraries a stub
    /// re-exports by their names (`readTbds`), as `-l` and `-framework`
    /// look.
    lib_dirs: []const []const u8 = &.{},
    framework_dirs: []const []const u8 = &.{},
    /// `--version-script`: the ld version script of a shared object
    /// (`link/VersionScript.zig`), and `--undefined-version`, which lets
    /// it name what nothing defines.
    version_script: ?[]const u8 = null,
    allow_undefined_version: bool = false,
    /// `--force_undefined`: names the link treats as referenced, so that
    /// archive members defining them load (lld's and ld64's `-u`).
    force_undefined: []const []const u8 = &.{},
    /// C source files, each with its module's C arguments and options,
    /// compiled by upstream's Clang (CSource.zig), and the settings they
    /// share.
    c_sources: []const CSource = &.{},
    /// A static library of C sources only (no Zig root module): its
    /// archive holds their objects, and bs analyzes no Zig.
    c_only: bool = false,
    /// An executable of C sources only, linking glibc, or a shared library
    /// of C sources and objects only: its root file is bs's
    /// (`Builtin.c_main`), and in an executable C defines `main`.
    c_root: bool = false,
    /// An executable linked from objects alone (with `c_root`): as
    /// upstream's, without the C runtimes, which C sources would bring.
    objects_only: bool = false,
    c_global_cc_argv: []const []const u8 = &.{},
    /// `std.zig.system.NativePaths`' include directories, which upstream's
    /// C takes after libc's when a native build names system libraries
    /// (`native_system_include_paths`).
    c_native_includes: []const []const u8 = &.{},
    c_pie: bool = false,
    /// `-fllvm` (true) or `-fno-llvm` (false): the backend upstream would
    /// use (`llvmBackend`), which bs does not.
    use_llvm: ?bool = null,
    function_sections: bool = false,
    data_sections: bool = false,
    /// `--verbose-cc`: print each Clang command line, as upstream.
    verbose_cc: bool = false,
    /// `-fsoname=<name>` and `-fno-soname`; by default the shared object's
    /// file name, as upstream's: `lib<name>.so`, with `version`
    /// `lib<name>.so.<major>`.
    soname: union(enum) { default, name: []const u8, none } = .default,
    /// `-install_name <name>`: a Mach-O dylib's install name (its
    /// LC_ID_DYLIB), which `zig build` passes as `@rpath/lib<name>.dylib`.
    install_name: ?[]const u8 = null,
    /// `--version`: a shared library's version, which names its file
    /// (`lib<name>.so.<major>.<minor>.<patch>`) and its soname, as
    /// upstream's; `zig build` makes the symbolic links to it.
    version: ?std.SemanticVersion = null,
    /// `--listen=-`: serve std's compiler protocol on stdin and stdout
    /// (`zig build`'s compile steps) instead of compiling once.
    listen: bool = false,
    /// `-freference-trace[=n]`: the reference trace frames of each error
    /// under `--listen=-` (`diag.toBundle`); 0 for `-fno-reference-trace`.
    reference_trace: ?u32 = null,
    /// Why bs cannot build what the options ask for (a release mode, C
    /// sources, LLVM), as a diagnostic's message: the first such option.
    unsupported: ?[]const u8 = null,
    /// A `-l` or `-framework` that bs could not find, reported after the
    /// hand-off decision: upstream zig finds or skips it in a compilation
    /// handed to it (a static library links no frameworks).
    link_error: ?[]const u8 = null,
    /// The root module's `-fno-builtin` (each other module's is in
    /// `modules`): CodeGen lowers its memory builtins inline, never to
    /// calls of `memcpy`, `memmove` and `memset`.
    no_builtin: bool = false,
    /// Some module's C is compiled with `-fsanitize-c=full`, upstream's
    /// condition for linking ubsan_rt (`Frontend.Options.ubsan_rt`).
    sanitize_c_full: bool = false,
    /// The name of the first `-M` module (the root module, or under `bs
    /// test` the module under test), which other modules' `--dep`s name.
    root_name: []const u8 = "root",
    root_deps: []const []const u8 = &.{},
    modules: []const Frontend.ModuleArg = &.{},

    /// Takes `-target`'s argument, with the native target under the names
    /// `zig build` gives it when a CPU was asked for (`-target
    /// x86_64-native` for `-Dcpu=x86_64_v2`, with `-mcpu x86_64_v2` but
    /// for translate-c) as `native`.
    pub fn setTarget(opts: *Options, text: []const u8) void {
        opts.names_arch = std.mem.eql(u8, text, @tagName(builtin.cpu.arch) ++ "-native");
        opts.target = if (opts.names_arch or std.mem.eql(u8, text, "native-native")) "native" else text;
    }

    /// Whether upstream would compile this with LLVM, as its
    /// `Compilation.Config` decides: `-fllvm` or `-fno-llvm`, else LLVM for
    /// a release mode of the root module and on aarch64, and its own
    /// backend for a Debug x86_64-linux build. It decides upstream's C
    /// flags (the stack protector); `-fllvm` itself hands the compilation
    /// to zig (`handOff`).
    pub fn llvmBackend(opts: *const Options) bool {
        return opts.use_llvm orelse (opts.optimize != .debug or opts.bs_target != .x86_64_linux);
    }

    /// `builtin.zig_backend` of a compilation bs compiles.
    pub fn zigBackend(opts: *const Options) std.lang.CompilerBackend {
        if (opts.use_llvm == true or opts.throughLlvm()) return .stage2_llvm;
        return opts.bs_target.backend(opts.use_llvm == false);
    }

    /// Whether the Zig code goes through bs's own LLVM step (`Release.zig`):
    /// the root module has a release mode. Other compilations use bs's
    /// backends, which give each module its mode's safety. A program of C
    /// only has none of its own code.
    pub fn throughLlvm(opts: *const Options) bool {
        return opts.codegen == .modes and opts.optimize != .debug and !opts.c_only and !opts.c_root;
    }

    /// Why upstream zig of the same release compiles this rather than bs,
    /// as the flag that asks for it, or null: a Debug build with `-fllvm`
    /// (owner, 2026-11-14: "any step with -fllvm or use_llvm goes to zig";
    /// a release mode uses LLVM here too), or what bs's release modes and
    /// its coverage points do not do yet.
    /// `llvm` is whether LLVM's tools are there (`LlvmTools.installed`).
    pub fn handOff(opts: *const Options, llvm: bool) ?[]const u8 {
        // Only bs has these two.
        if (opts.codegen != .modes or opts.unproven or opts.emit_llvm_ir != null) return null;
        if (releaseFlag(opts.optimize)) |flag| return if (opts.unsupported != null or (opts.throughLlvm() and !llvm)) flag else null;
        if (opts.use_llvm == true) return "-fllvm";
        // Only bs's x86_64-linux code has coverage points; upstream fuzzes
        // on aarch64 in Debug, with LLVM.
        return if (opts.fuzz and opts.bs_target != .x86_64_linux) "-ffuzz" else null;
    }

    fn releaseFlag(o: std.lang.Optimize) ?[]const u8 {
        return switch (o) {
            .debug => null,
            .safe => "-OReleaseSafe",
            .fast => "-OReleaseFast",
            .small => "-OReleaseSmall",
        };
    }
};

/// The arguments a response file lists (`@file`, as upstream reads the
/// ones `zig build` writes for long command lines): whitespace-separated,
/// double-quoted with `\` escapes.
fn readResponseFile(arena: Allocator, io: Io, path: []const u8) ![]const []const u8 {
    const text = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 30)) catch |err| diag.fatal("unable to read response file '{s}': {t}", .{ path, err });
    var out: std.ArrayList([]const u8) = .empty;
    var k: usize = 0;
    while (true) {
        while (k < text.len and std.ascii.isWhitespace(text[k])) k += 1;
        if (k == text.len) break;
        var arg: std.ArrayList(u8) = .empty;
        var quoted = false;
        while (k < text.len and (quoted or !std.ascii.isWhitespace(text[k]))) : (k += 1) {
            switch (text[k]) {
                '"' => quoted = !quoted,
                '\\' => if (k + 1 < text.len) {
                    k += 1;
                    try arg.append(arena, text[k]);
                },
                else => |c| try arg.append(arena, c),
            }
        }
        try out.append(arena, arg.items);
    }
    return out.items;
}

/// Options that upstream accepts and that change nothing bs does: link
/// layout, C-only settings, and settings bs already has.
const ignored_flags: std.StaticStringMap(void) = .initComptime(.{
    // The linker is a preference that changes nothing a program means:
    // bs uses its own (`-fllvm` and `-fno-llvm` are parsed: the first
    // hands the compilation to zig, the second chooses
    // `builtin.zig_backend` on aarch64).
    .{"-flld"},                          .{"-fno-lld"},
    .{"-fnew-linker"},                   .{"-fno-new-linker"},
    .{"-fallow-so-scripts"},             .{"-fno-allow-so-scripts"},
    .{"-fentry"},                        .{"-fno-emit-asm"},
    .{"-fcompiler-rt"},                  .{"-fno-compiler-rt"},
    .{"-fno-PIC"},                       .{"-fno-PIE"},
    .{"-fbuiltin"},                      .{"-fno-builtin"},
    .{"-fno-sanitize-c"},                .{"-fsanitize-c=trap"},
    .{"-fsanitize-c=full"},              .{"-fsanitize-c"},
    .{"-gdwarf32"},                      .{"-gdwarf64"},
    .{"--no-dynamic-linker"},            .{"--debug-compile-errors"},
    .{"--debug-incremental"},            .{"--verbose-air"},
    .{"--verbose-llvm-ir"},              .{"--verbose-link"},
    .{"--verbose-llvm-cpu-features"},    .{"--time-report"},
    .{"-fformatted-panics"},             .{"-fno-formatted-panics"},
    .{"--eh-frame-hdr"},                 .{"--emit-relocs"},
    .{"--gc-sections"},                  .{"--no-gc-sections"},
    .{"--no-dynamicbase"},               .{"-headerpad_max_install_names"},
    .{"-dead_strip_dylibs"},             .{"-ObjC"},
    .{"--discard-all"},                  .{"-fubsan-rt"},
    .{"-fno-ubsan-rt"},                  .{"-fdll-export-fns"},
    .{"--enable-new-dtags"},             .{"--disable-new-dtags"},
    .{"-feach-lib-rpath"},               .{"-fno-each-lib-rpath"},
    .{"-fno-lto"},                       .{"-fno-sanitize-coverage-trace-pc-guard"},
    .{"-fincremental"},                  .{"-fno-incremental"},
    .{"--debug-rt"},                     .{"-femit-bin"},
    .{"--compress-debug-sections=none"}, .{"-fno-dll-export-fns"},
    .{"-fno-sanitize-thread"},           .{"--verbose-cimport"},
});

/// Ignored options that take a parameter.
const ignored_flags_with_arg: std.StaticStringMap(void) = .initComptime(.{
    .{"--error-limit"},    .{"--debug-log"},
    .{"-current_version"}, .{"-compatibility_version"},
});

/// An option with a parameter that bs has no code for. It is accepted where
/// it asks for what bs does anyway, or changes nothing upstream does.
const LinkSetting = struct {
    name: Name,
    value: []const u8,

    const Name = enum { @"-iquote", @"--libc", @"--dynamic-linker", @"--image-base", @"-z" };

    fn holds(s: LinkSetting, opts: *const Options) bool {
        const macos = opts.bs_target == .aarch64_macos;
        const executable = !opts.command.isObj() and opts.command != .build_lib;
        return switch (s.name) {
            // Not one of upstream's either.
            .@"-iquote" => false,
            .@"--libc" => !opts.link_libc and !macos,
            .@"--dynamic-linker" => !executable or if (macos)
                std.mem.eql(u8, s.value, "/usr/lib/dyld")
            else
                !opts.link_libc or opts.musl or std.mem.eql(u8, s.value, Glibc.interp(if (opts.bs_target.arch() == .aarch64) .aarch64 else .x86_64)),
            .@"--image-base" => !executable and !opts.dynamic,
            // ELF only, and how bs links.
            .@"-z" => macos or (!executable and !opts.dynamic) or std.mem.eql(u8, s.value, "relro") or std.mem.eql(u8, s.value, "now"),
        };
    }
};

/// Include directory options of C, with their group's bit (upstream's
/// `ClangSearchSanitizer`, which drops a directory given twice in a group).
const cc_include_flags: std.StaticStringMap(u8) = .initComptime(.{
    .{ "-I", 1 },               .{ "-isystem", 1 << 1 },               .{ "-iwithsysroot", 1 << 2 }, .{ "-idirafter", 1 << 3 },
    // `--embed-dir=` is `1 << 5`.
    .{ "-iframework", 1 << 4 }, .{ "-iframeworkwithsysroot", 1 << 6 },
});

fn addInclude(arena: Allocator, argv: *std.ArrayList([]const u8), seen: *std.StringHashMapUnmanaged(u8), group: u8, arg: []const u8, dir: []const u8, joined: bool) !void {
    const gop = try seen.getOrPut(arena, dir);
    if (!gop.found_existing) gop.value_ptr.* = 0;
    if (gop.value_ptr.* & group != 0) return;
    gop.value_ptr.* |= group;
    try argv.append(arena, arg);
    if (!joined) try argv.append(arena, dir);
}

/// Options that ask for something bs does not do, as the diagnostic's
/// message.
const unsupported_flags: std.StaticStringMap([]const u8) = .initComptime(.{
    .{ "-fno-entry", "bs does not build executables without an entry point yet ('-fno-entry')" },
    .{ "-fsanitize-thread", "bs has no ThreadSanitizer ('-fsanitize-thread'); build this step with upstream zig" },
    .{ "-femit-implib", "bs does not emit import libraries ('-femit-implib')" },
    .{ "-femit-llvm-bc", "bs has no LLVM backend ('-femit-llvm-bc')" },
    .{ "-femit-llvm-ir", "bs has no LLVM backend ('-femit-llvm-ir')" },
    .{ "-femit-h", "bs does not emit C headers ('-femit-h')" },
    .{ "-fsanitize-coverage-trace-pc-guard", "bs does not instrument coverage ('-fsanitize-coverage-trace-pc-guard')" },
    .{ "-rcflags", "bs does not compile Windows resources ('-rcflags')" },
    .{ "-x", "bs does not compile C sources ('-x'); build this step with upstream zig" },
    .{ "-mcmodel", "bs only supports the default code model ('-mcmodel')" },
    .{ "--script", "bs does not support linker scripts ('--script'); build this step with upstream zig" },
    .{ "--subsystem", "bs does not target Windows ('--subsystem')" },
    .{ "-municode", "bs does not target Windows ('-municode')" },
});

pub fn setUnsupported(opts: *Options, comptime fmt: []const u8, arena: Allocator, args: anytype) void {
    if (opts.unsupported == null) opts.unsupported = arena.print(fmt, args) catch diag.fatal("out of memory", .{});
}

pub fn parseOptions(arena: Allocator, io: Io, environ_map: *const std.process.Environ.Map, codegen: Codegen, command: Command, args_in: []const []const u8) !Options {
    var args = args_in;
    var root: ?[]const u8 = null;
    var positional_root = false;
    var opts: Options = .{ .codegen = codegen, .command = command, .root_src_path = undefined };
    var test_filters: std.ArrayList([]const u8) = .empty;
    var link_inputs: std.ArrayList([]const u8) = .empty;
    var link_settings: std.ArrayList(LinkSetting) = .empty;
    // `-l` names, resolved against `lib_dirs` once all arguments are read.
    var libs: std.ArrayList(LibQuery) = .empty;
    var lib_dirs: std.ArrayList([]const u8) = .empty;
    // `-F` directories and `-framework` names, each at its place in
    // `link_inputs`, as `libs`.
    var framework_dirs: std.ArrayList([]const u8) = .empty;
    var frameworks: std.ArrayList(LibQuery) = .empty;
    // `-static` and `-dynamic`, the last one given (upstream's `link_mode`).
    var link_mode: ?std.lang.LinkMode = null;
    // `-mcpu`, resolved for the target (`cpu.resolve` on x86_64).
    var mcpu: ?[]const u8 = null;
    var lib_search: LibQuery.Search = .{};
    var rpaths: std.ArrayList([]const u8) = .empty;
    var force_undefined: std.ArrayList([]const u8) = .empty;
    var sysroot = false;
    var deps: std.ArrayList([]const u8) = .empty;
    var modules: std.ArrayList(Frontend.ModuleArg) = .empty;
    // `-ffuzz` and `-fno-fuzz` are per module, as upstream's: each `-M`
    // takes the last one before it; a root file given by position takes
    // the last one left.
    var fuzz: ?bool = null;
    var root_fuzz: ?bool = null;
    // So are `-O`, `-ferror-tracing` and `-fvalgrind`.
    var mode: Mode = .{};
    var root_mode: Mode = .{};
    // C, as upstream's: `-I`, `-D` and the like collect in `cc_argv`, which
    // the next `-M` takes, with the C files given since the last one and
    // the module's C options; what is left after the last `-M` applies to
    // every module (`global_cc_argv`). `-cflags ... --` applies to the C
    // files after it.
    var cc_argv: std.ArrayList([]const u8) = .empty;
    var cc_seen: std.StringHashMapUnmanaged(u8) = .empty;
    var extra_cflags: []const []const u8 = &.{};
    var c_files: std.ArrayList(CSource) = .empty;
    var c_owned: usize = 0;
    var c_flags: CSource.Flags = .{};
    var root_c_flags: ?CSource.Flags = null;
    // The root module, or other modules, given without a root source file
    // (`-M<name>`): C sources only.
    var rootless_root = false;
    var rootless: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i +%= 1) {
        const arg = args[i];
        if (c_flags.parse(arg)) {
            // A module's C option; -fPIC and -fno-PIC mean more below.
            if (!std.mem.endsWith(u8, arg, "PIC")) continue;
        }
        if (arg.len > 1 and arg[0] == '@') {
            // Its arguments take its place.
            args = try std.mem.concat(arena, []const u8, &.{ try readResponseFile(arena, io, arg[1..]), args[i + 1 ..] });
            i = std.math.maxInt(usize);
            continue;
        } else if (std.mem.eql(u8, arg, "--")) {
            if (command != .run) diag.fatal("unexpected '--' outside of 'bs run'", .{});
            opts.run_args = args[i + 1 ..];
            break;
        } else if (std.mem.startsWith(u8, arg, "-femit-bin=")) {
            opts.emit_bin = .{ .path = arg["-femit-bin=".len..] };
        } else if (std.mem.eql(u8, arg, "-fno-emit-bin")) {
            opts.emit_bin = .none;
        } else if (std.mem.eql(u8, arg, "-femit-docs")) {
            opts.emit_docs = .default;
        } else if (std.mem.eql(u8, arg, "-femit-asm") or std.mem.startsWith(u8, arg, "-femit-asm=")) {
            // As upstream's own backends (x86_64's, its Debug default here),
            // which accept it and emit no assembly.
        } else if (std.mem.startsWith(u8, arg, "-femit-docs=")) {
            opts.emit_docs = .{ .path = arg["-femit-docs=".len..] };
        } else if (std.mem.eql(u8, arg, "-fno-emit-docs")) {
            opts.emit_docs = .none;
        } else if (std.mem.eql(u8, arg, "-fPIC") or std.mem.eql(u8, arg, "-fPIE")) {
            if (std.mem.eql(u8, arg, "-fPIE")) opts.c_pie = true;
            // On an executable, a preference that changes nothing a program
            // means, as with -fllvm: bs links it static and non-PIE, and
            // `builtin.position_independent_*` stay false. Objects and
            // libraries get position-independent code, as upstream's.
            if (command.isObj() or command == .build_lib) {
                opts.pic = true;
                if (std.mem.eql(u8, arg, "-fPIE") and command.isObj()) opts.pie = true;
            }
        } else if (std.mem.eql(u8, arg, "-rdynamic")) {
            opts.rdynamic = true;
        } else if (std.mem.eql(u8, arg, "-fallow-shlib-undefined") or std.mem.eql(u8, arg, "-fno-allow-shlib-undefined")) {
            opts.allow_shlib_undefined = !std.mem.startsWith(u8, arg, "-fno-");
        } else if (std.mem.eql(u8, arg, "-dynamic")) {
            lib_search = .{ .strategy = .mode_first, .static = false };
            link_mode = .dynamic;
        } else if (std.mem.startsWith(u8, arg, "-fsoname=")) {
            opts.soname = .{ .name = arg["-fsoname=".len..] };
        } else if (std.mem.eql(u8, arg, "-fsoname")) {
            opts.soname = .default;
        } else if (std.mem.eql(u8, arg, "-fno-soname")) {
            opts.soname = .none;
        } else if (std.mem.eql(u8, arg, "--version")) {
            const v = nextArg(args, &i, arg);
            opts.version = std.SemanticVersion.parse(v) catch diag.fatal("unable to parse --version '{s}'", .{v});
        } else if (std.mem.eql(u8, arg, "-fno-PIC") or std.mem.eql(u8, arg, "-fno-PIE")) {
            // As upstream: -fno-PIE leaves -fPIC alone.
            if (std.mem.eql(u8, arg, "-fno-PIC")) opts.pic = false;
            opts.pie = false;
            if (std.mem.eql(u8, arg, "-fno-PIE")) opts.c_pie = false;
        } else if (std.mem.eql(u8, arg, "--name")) {
            opts.name = nextArg(args, &i, arg);
        } else if (std.mem.eql(u8, arg, "-target")) {
            opts.setTarget(nextArg(args, &i, arg));
        } else if (std.mem.eql(u8, arg, "-mcpu") or std.mem.startsWith(u8, arg, "-mcpu=")) {
            // Resolved once the target is known.
            mcpu = if (arg.len > "-mcpu".len) arg["-mcpu=".len..] else nextArg(args, &i, arg);
        } else if (std.mem.eql(u8, arg, "--zig-lib-dir")) {
            opts.zig_lib_dir = nextArg(args, &i, arg);
        } else if (std.mem.eql(u8, arg, "--cache-dir")) {
            opts.cache_dir = nextArg(args, &i, arg);
        } else if (std.mem.eql(u8, arg, "--global-cache-dir")) {
            opts.global_cache_dir = nextArg(args, &i, arg);
        } else if (std.mem.eql(u8, arg, "--build-root")) {
            opts.build_root = nextArg(args, &i, arg);
        } else if (std.mem.eql(u8, arg, "--listen=-")) {
            opts.listen = true;
        } else if (std.mem.startsWith(u8, arg, "--listen")) {
            diag.fatal("bs only listens on stdin and stdout ('--listen=-'), found '{s}'", .{arg});
        } else if (std.mem.eql(u8, arg, "-fsingle-threaded")) {
            opts.single_threaded = true;
        } else if (std.mem.eql(u8, arg, "-fno-single-threaded")) {
            opts.single_threaded = false;
        } else if (std.mem.eql(u8, arg, "-ffuzz")) {
            // Objects would need the coverage sections and their symbols.
            if (command.isObj() or command == .build_lib)
                setUnsupported(&opts, "bs does not instrument objects or libraries for fuzzing yet ('-ffuzz'); fuzz an executable or a test", arena, .{});
            fuzz = true;
        } else if (std.mem.eql(u8, arg, "-fno-fuzz")) {
            fuzz = false;
        } else if (std.mem.eql(u8, arg, "-ferror-tracing") or std.mem.eql(u8, arg, "-fno-error-tracing")) {
            mode.error_tracing = arg[2] == 'e';
        } else if (std.mem.eql(u8, arg, "-fvalgrind") or std.mem.eql(u8, arg, "-fno-valgrind")) {
            mode.valgrind = arg[2] == 'v';
        } else if (std.mem.eql(u8, arg, "-fstrip") or std.mem.eql(u8, arg, "-fno-strip")) {
            mode.strip = arg[2] == 's';
        } else if (std.mem.eql(u8, arg, "-O") or (std.mem.startsWith(u8, arg, "-O") and !std.mem.eql(u8, arg, "-ObjC"))) {
            const v = if (arg.len == 2) nextArg(args, &i, arg) else arg[2..];
            const o = optimizeMode(v);
            // bs compiles every mode with its one code generation, with
            // upstream's builtin and defaults for the mode.
            mode.optimize = o;
        } else if (std.mem.eql(u8, arg, "-funwind-tables")) {
            opts.unwind_tables = .sync;
        } else if (std.mem.eql(u8, arg, "-fasync-unwind-tables")) {
            opts.unwind_tables = .async;
        } else if (std.mem.eql(u8, arg, "-fno-unwind-tables")) {
            opts.unwind_tables = .none;
        } else if (std.mem.eql(u8, arg, "-freference-trace")) {
            opts.reference_trace = 256;
        } else if (std.mem.startsWith(u8, arg, "-freference-trace=")) {
            const v = arg["-freference-trace=".len..];
            opts.reference_trace = std.fmt.parseUnsigned(u32, v, 10) catch diag.fatal("unable to parse reference_trace count '{s}'", .{v});
        } else if (std.mem.eql(u8, arg, "-fno-reference-trace")) {
            opts.reference_trace = 0;
        } else if (std.mem.eql(u8, arg, "--test-runner")) {
            opts.test_runner = nextTestArg(command, args, &i, arg);
        } else if (std.mem.eql(u8, arg, "--test-filter")) {
            try test_filters.append(arena, nextTestArg(command, args, &i, arg));
        } else if (std.mem.eql(u8, arg, "--test-no-exec")) {
            if (!command.isTest()) diag.fatal("{s} is only valid for 'bs test' and 'bs test-obj'", .{arg});
            opts.test_no_exec = true;
        } else if (std.mem.eql(u8, arg, "--dep")) {
            try deps.append(arena, nextArg(args, &i, arg));
        } else if (std.mem.startsWith(u8, arg, "-M")) {
            const spec = arg[2..];
            c_flags.optimize = mode.optimize;
            // A module without a root source file holds C sources: no Zig
            // module, and `--dep`s on it name nothing.
            const eq = std.mem.findScalar(u8, spec, '=');
            const takes: enum { rootless, root, module } = if (eq == null) .rootless else if (root == null and !rootless_root) .root else .module;
            // The module's C files, arguments and options.
            const module_cc = try cc_argv.toOwnedSlice(arena);
            switch (takes) {
                .rootless => {
                    if (root == null and !rootless_root) {
                        rootless_root = true;
                        opts.root_name = spec;
                        root_c_flags = c_flags;
                    } else try rootless.append(arena, spec);
                    deps.clearRetainingCapacity();
                },
                .root => {
                    root = spec[eq.? + 1 ..];
                    opts.root_name = spec[0..eq.?];
                    opts.root_deps = try deps.toOwnedSlice(arena);
                    root_fuzz = fuzz;
                    root_mode = mode;
                    root_c_flags = c_flags;
                },
                .module => try modules.append(arena, .{
                    .name = spec[0..eq.?],
                    .path = spec[eq.? + 1 ..],
                    .deps = try deps.toOwnedSlice(arena),
                    .no_builtin = c_flags.no_builtin,
                    .code = c_flags.code,
                    .sanitize_c = c_flags.sanitize_c,
                    .fuzz = fuzz,
                    .optimize = mode.optimize,
                    .error_tracing = mode.error_tracing,
                    .valgrind = mode.valgrind,
                }),
            }
            fuzz = null;
            mode = .{};
            for (c_files.items[c_owned..]) |*f| {
                f.cc_argv = module_cc;
                f.flags = c_flags;
            }
            c_owned = c_files.items.len;
            cc_seen.clearRetainingCapacity();
            c_flags = .{};
        } else if (std.mem.startsWith(u8, arg, "--error-format=")) {
            const v = arg["--error-format=".len..];
            opts.error_format = std.meta.stringToEnum(diag.Format, v) orelse diag.fatal("invalid --error-format '{s}': expected 'text' or 'json'", .{v});
        } else if (std.mem.eql(u8, arg, "--bs-root-dir")) {
            opts.root_dir = nextArg(args, &i, arg);
        } else if (std.mem.eql(u8, arg, "--unproven")) {
            opts.unproven = true;
        } else if (std.mem.startsWith(u8, arg, "-femit-llvm-ir=")) {
            opts.emit_llvm_ir = arg["-femit-llvm-ir=".len..];
        } else if (std.mem.eql(u8, arg, "--debug-dump-ir")) {
            opts.dump_ir = true;
        } else if (std.mem.eql(u8, arg, "--stack")) {
            const v = nextArg(args, &i, arg);
            opts.stack_size = std.fmt.parseUnsigned(u64, v, 0) catch diag.fatal("invalid stack size: '{s}'", .{v});
        } else if (LibQuery.searches.get(arg)) |search| {
            lib_search = search;
            if (std.mem.eql(u8, arg, "-static")) link_mode = .static;
        } else if (std.mem.eql(u8, arg, "-F")) {
            try framework_dirs.append(arena, nextArg(args, &i, arg));
        } else if (std.mem.startsWith(u8, arg, "-F")) {
            try framework_dirs.append(arena, arg[2..]);
        } else if (std.mem.eql(u8, arg, "-framework") or std.mem.eql(u8, arg, "-needed_framework")) {
            try frameworks.append(arena, .{ .name = nextArg(args, &i, arg), .at = link_inputs.items.len, .search = .{} });
            try link_inputs.append(arena, "");
        } else if (std.mem.eql(u8, arg, "-weak_framework")) {
            setUnsupported(&opts, "bs does not link weak frameworks yet ('-weak_framework {s}')", arena, .{nextArg(args, &i, arg)});
        } else if (std.mem.eql(u8, arg, "-L")) {
            try lib_dirs.append(arena, nextArg(args, &i, arg));
        } else if (std.mem.startsWith(u8, arg, "-L")) {
            try lib_dirs.append(arena, arg[2..]);
        } else if (std.mem.eql(u8, arg, "--force_undefined")) {
            try force_undefined.append(arena, nextArg(args, &i, arg));
        } else if (std.mem.eql(u8, arg, "--version-script")) {
            opts.version_script = nextArg(args, &i, arg);
        } else if (std.mem.eql(u8, arg, "--undefined-version") or std.mem.eql(u8, arg, "--no-undefined-version")) {
            opts.allow_undefined_version = arg[2] == 'u';
        } else if (std.mem.eql(u8, arg, "-rpath")) {
            try rpaths.append(arena, nextArg(args, &i, arg));
        } else if (std.mem.eql(u8, arg, "-install_name")) {
            // A parameter, not a response file, though it starts with `@`.
            opts.install_name = nextArg(args, &i, arg);
        } else if (std.mem.eql(u8, arg, "--sysroot")) {
            // Only its effect on library search: upstream searches no
            // native directories with one.
            _ = nextArg(args, &i, arg);
            sysroot = true;
        } else if (std.mem.eql(u8, arg, "-fllvm") or std.mem.eql(u8, arg, "-fno-llvm")) {
            // bs uses its own backend either way; the flag chooses the one
            // `builtin.zig_backend` names (`llvmBackend`).
            opts.use_llvm = arg[2] == 'l';
        } else if (std.meta.stringToEnum(LinkSetting.Name, arg)) |name| {
            try link_settings.append(arena, .{ .name = name, .value = nextArg(args, &i, arg) });
        } else if (ignored_flags.has(arg)) {
            // Changes nothing bs does.
        } else if (ignored_flags_with_arg.has(arg)) {
            _ = nextArg(args, &i, arg);
        } else if (std.mem.startsWith(u8, arg, "--build-id")) {
            // The build ID of a linked binary.
        } else if (std.mem.eql(u8, arg, "-D")) {
            try cc_argv.appendSlice(arena, &.{ arg, nextArg(args, &i, arg) });
        } else if (std.mem.startsWith(u8, arg, "-D")) {
            try cc_argv.append(arena, arg);
        } else if (cc_include_flags.get(arg)) |group| {
            const dir = nextArg(args, &i, arg);
            try addInclude(arena, &cc_argv, &cc_seen, group, arg, dir, false);
            // As upstream, a framework include directory is a `-F` too.
            if (std.mem.startsWith(u8, arg, "-iframework")) try framework_dirs.append(arena, dir);
        } else if (std.mem.startsWith(u8, arg, "-I")) {
            try addInclude(arena, &cc_argv, &cc_seen, 1, arg, arg[2..], true);
        } else if (std.mem.startsWith(u8, arg, "--embed-dir=")) {
            try addInclude(arena, &cc_argv, &cc_seen, 1 << 5, arg, arg["--embed-dir=".len..], true);
        } else if (std.mem.eql(u8, arg, "-cflags")) {
            var flags: std.ArrayList([]const u8) = .empty;
            while (true) {
                i += 1;
                if (i >= args.len) diag.fatal("expected -- after -cflags", .{});
                if (std.mem.eql(u8, args[i], "--")) break;
                try flags.append(arena, args[i]);
            }
            extra_cflags = flags.items;
        } else if (std.mem.eql(u8, arg, "--verbose-cc")) {
            opts.verbose_cc = true;
        } else if (std.mem.eql(u8, arg, "-ffunction-sections")) {
            opts.function_sections = true;
        } else if (std.mem.eql(u8, arg, "-fdata-sections")) {
            opts.data_sections = true;
        } else if (std.mem.startsWith(u8, arg, "-ofmt=")) {
            if (!std.mem.eql(u8, arg, "-ofmt=elf")) setUnsupported(&opts, "bs emits ELF on Linux only ('{s}')", arena, .{arg});
        } else if (std.mem.startsWith(u8, arg, "-l") and glibc_libs.has(arg[2..])) {
            opts.link_libc = true;
        } else if (std.mem.startsWith(u8, arg, "-l") and libcpp_names.has(arg[2..])) {
            opts.link_libcpp = true;
            opts.link_libc = true;
        } else if (std.mem.startsWith(u8, arg, "-l") or std.mem.eql(u8, arg, "--library")) {
            const name = if (std.mem.eql(u8, arg, "-l") or std.mem.eql(u8, arg, "--library")) nextArg(args, &i, arg) else arg[2..];
            if (glibc_libs.has(name)) {
                opts.link_libc = true;
            } else if (libcpp_names.has(name)) {
                opts.link_libcpp = true;
                opts.link_libc = true;
            } else {
                try libs.append(arena, .{ .name = name, .at = link_inputs.items.len, .search = lib_search });
                try link_inputs.append(arena, "");
            }
        } else if (std.mem.startsWith(u8, arg, "-needed-l") or std.mem.startsWith(u8, arg, "-weak-l")) {
            setUnsupported(&opts, "bs does not link libc or system libraries ('{s}'); build this step with upstream zig", arena, .{arg});
        } else if (unsupported_flags.get(arg)) |msg| {
            setUnsupported(&opts, "{s}", arena, .{msg});
            // Their parameters: the C flags up to `--`, the language.
            if (std.mem.eql(u8, arg, "-rcflags")) {
                while (i + 1 < args.len and !std.mem.eql(u8, args[i + 1], "--")) i += 1;
                i += 1;
            } else if (std.mem.eql(u8, arg, "-x")) _ = nextArg(args, &i, arg);
        } else if (std.mem.startsWith(u8, arg, "--export=")) {
            // As upstream's: only a WebAssembly link exports the symbol;
            // an ELF or Mach-O output exports what the code exports.
        } else if (std.mem.startsWith(u8, arg, "-fentry=")) {
            opts.entry = arg["-fentry=".len..];
        } else if (std.mem.startsWith(u8, arg, "-flto") or
            std.mem.startsWith(u8, arg, "-fpatchable-function-entry=") or
            std.mem.startsWith(u8, arg, "--compress-debug-sections="))
        {
            setUnsupported(&opts, "bs does not support '{s}' yet", arena, .{arg});
        } else if (std.mem.startsWith(u8, arg, "-")) {
            setUnsupported(&opts, "bs does not support the option '{s}'", arena, .{arg});
        } else if (!std.mem.endsWith(u8, arg, ".zig")) {
            const ext = Io.Dir.path.extension(arg);
            if (CSource.Lang.ofPath(arg)) |lang| {
                try c_files.append(arena, .{ .path = arg, .extra_flags = extra_cflags, .cc_argv = &.{}, .flags = .{}, .lang = lang });
            } else if (std.mem.eql(u8, ext, ".o") or std.mem.eql(u8, ext, ".a") or (isSharedLib(arg) and !command.isObj())) {
                try link_inputs.append(arena, arg);
            } else if (std.mem.eql(u8, ext, ".o") or std.mem.eql(u8, ext, ".a") or std.mem.eql(u8, ext, ".so") or std.mem.find(u8, arg, ".so.") != null or std.mem.eql(u8, ext, ".obj") or std.mem.eql(u8, ext, ".lib") or std.mem.eql(u8, ext, ".dylib") or std.mem.eql(u8, ext, ".tbd"))
                setUnsupported(&opts, "bs does not link object files or libraries ('{s}'); build this step with upstream zig", arena, .{arg})
            else
                setUnsupported(&opts, "bs does not compile C, C++, or assembly sources ('{s}'); build this step with upstream zig", arena, .{arg});
        } else if (root == null) {
            root = arg;
            positional_root = true;
            opts.root_deps = try deps.toOwnedSlice(arena);
        } else {
            diag.fatal("unexpected extra parameter: {s}", .{arg});
        }
    }
    checkTarget(&opts, arena, io, opts.target orelse "native");
    // The aarch64-macos backend builds executables and tests, linked
    // against libSystem, which is macOS's libc (`-lc` asks for nothing
    // more), with C sources, Mach-O objects and archives.
    if (opts.bs_target == .aarch64_macos) opts.link_libc = false;
    // The last of `-static` and `-dynamic` (upstream's `link_mode`). Shared
    // objects are position-independent; executables stay static unless
    // they link libc.
    if (link_mode == .dynamic) {
        if (command == .build_lib) {
            opts.dynamic = true;
            opts.pic = true;
        } else opts.exe_dynamic = true;
    }
    if (opts.exe_dynamic and !opts.link_libc and command != .build_lib)
        setUnsupported(&opts, "bs links executables statically unless they link libc ('-dynamic'); add -lc or build this step with upstream zig", arena, .{});
    // ld64, which upstream's Mach-O links follow, has no version scripts.
    if (opts.version_script != null and opts.dynamic and opts.bs_target == .aarch64_macos)
        setUnsupported(&opts, "bs does not support version scripts ('--version-script') on aarch64-macos, whose linkers have none; use symbol visibility instead", arena, .{});
    if (opts.link_libc and opts.unsupported == null) resolveGlibc(&opts, arena);
    // As upstream (`requiresPIC`): glibc makes objects and libraries
    // position-independent, as their builtin says; musl does not. bs
    // links executables itself, non-PIE.
    if (opts.link_libc and !opts.musl and (command.isObj() or command == .build_lib)) opts.pic = true;
    // C sources without any module: a library or executable of C only, as
    // upstream's; so are object inputs alone.
    if (root == null and !rootless_root and !command.isTest() and (c_files.items.len != 0 or link_inputs.items.len != 0)) rootless_root = true;
    if (root == null and rootless_root) {
        // An executable whose main is C's, as upstream's; on x86_64-linux
        // bs needs glibc for its start code (`Builtin.glibc_start`), and
        // on aarch64-macos dyld calls C's `main`. A shared library of
        // C is linked from bs's root too, for compiler_rt and ubsan_rt.
        // So is an executable linked from objects alone, one of which
        // defines the entry point (`bs test-obj`'s), as upstream's.
        if ((command == .build_exe or command == .run) and (opts.link_libc or opts.bs_target == .aarch64_macos) and c_files.items.len != 0) {
            opts.c_root = true;
        } else if ((command == .build_exe or command == .run) and c_files.items.len == 0) {
            opts.c_root = true;
            opts.objects_only = true;
        } else if (command != .build_lib and !command.isObj())
            setUnsupported(&opts, "bs builds modules without a Zig root source file only into libraries and objects of C and executables of C that link glibc ('-M{s}'); build this step with upstream zig", arena, .{opts.root_name})
        else if (c_files.items.len == 0 and link_inputs.items.len == 0)
            setUnsupported(&opts, "bs builds a library or object without a Zig root source file only from C sources and objects ('-M{s}')", arena, .{opts.root_name})
        else if (opts.dynamic)
            opts.c_root = true
        else
            opts.c_only = true;
    }
    opts.root_src_path = root orelse if (opts.unsupported != null or opts.c_only or opts.c_root) "" else diag.fatal("expected a root source file", .{});
    opts.test_filters = test_filters.items;
    opts.force_undefined = force_undefined.items;
    // As upstream: `-L` directories that do not exist are left out, and
    // `-l` names also search the native library directories, after them.
    var search_dirs: std.ArrayList([]const u8) = .empty;
    for (lib_dirs.items) |dir| if (Io.Dir.cwd().access(io, dir, .{})) |_| try search_dirs.append(arena, dir) else |_| {};
    const native = opts.target == null or std.mem.eql(u8, opts.target.?, "native");
    const n_explicit_dirs = search_dirs.items.len;
    var search_frameworks: std.ArrayList([]const u8) = .empty;
    for (framework_dirs.items) |dir| if (Io.Dir.cwd().access(io, dir, .{})) |_| try search_frameworks.append(arena, dir) else |_| {};
    if ((libs.items.len != 0 or frameworks.items.len != 0) and native and !sysroot and builtin.os.tag == .macos) {
        // As upstream's `NativePaths.detect` on macOS: the SDK's libraries,
        // frameworks and headers, then Homebrew's; the SDK as the C
        // sources find it (`CSource.darwinSdk`, kept in the global cache).
        const global_cache = Frontend.resolveCacheDirs(arena, io, environ_map, .{ .global = opts.global_cache_dir }).global;
        var includes: std.ArrayList([]const u8) = .empty;
        if (try CSource.darwinSdk(arena, io, environ_map, global_cache)) |sdk| {
            try search_dirs.append(arena, try Io.Dir.path.join(arena, &.{ sdk, "usr", "lib" }));
            try search_frameworks.append(arena, try Io.Dir.path.join(arena, &.{ sdk, "System", "Library", "Frameworks" }));
            try includes.append(arena, try Io.Dir.path.join(arena, &.{ sdk, "usr", "include" }));
        }
        if (environ_map.get("HOMEBREW_PREFIX")) |prefix| {
            const dir = try Io.Dir.path.join(arena, &.{ prefix, "lib" });
            if (Io.Dir.cwd().access(io, dir, .{})) |_| try search_dirs.append(arena, dir) else |_| {}
            try includes.append(arena, try Io.Dir.path.join(arena, &.{ prefix, "include" }));
        }
        opts.c_native_includes = includes.items;
    } else if (libs.items.len != 0 and native and !sysroot) {
        if (std.zig.system.resolveTargetQuery(io, .{})) |target| {
            if (std.zig.system.NativePaths.detect(arena, io, &target, environ_map)) |paths| {
                for (paths.lib_dirs.items) |dir| if (Io.Dir.cwd().access(io, dir, .{})) |_| try search_dirs.append(arena, dir) else |_| {};
                opts.c_native_includes = paths.include_dirs.items;
            } else |_| {}
        } else |_| {}
    }
    opts.lib_dirs = search_dirs.items;
    opts.framework_dirs = search_frameworks.items;
    var found: std.StringHashMapUnmanaged(void) = .empty;
    const macos = opts.bs_target == .aarch64_macos;
    for (libs.items) |q| {
        link_inputs.items[q.at] = try q.find(arena, io, search_dirs.items, macos) orelse {
            opts.link_error = opts.link_error orelse try arena.print("unable to find library '-l{s}'; searched paths: {s}", .{ q.name, try std.mem.join(arena, " ", search_dirs.items) });
            continue;
        };
        try found.put(arena, link_inputs.items[q.at], {});
    }
    // As upstream, an object or a static library links no frameworks, so
    // one that is not found is no error there: upstream finds them only to
    // link.
    const links_frameworks = !(command.isObj() or (command == .build_lib and link_mode != .dynamic));
    for (frameworks.items) |q| {
        link_inputs.items[q.at] = (if (macos) try findFramework(arena, io, search_frameworks.items, q.name) else null) orelse {
            if (!links_frameworks) continue;
            opts.link_error = opts.link_error orelse if (!macos)
                try arena.print("frameworks are for macOS targets ('-framework {s}')", .{q.name})
            else
                try arena.print("unable to find framework '-framework {s}'; searched paths: {s}", .{ q.name, try std.mem.join(arena, " ", search_frameworks.items) });
            continue;
        };
    }
    // As upstream, an object or a static library links nothing: it leaves
    // archive and shared library inputs out (`-l` names are still found).
    // A static library holds object inputs as members after its own
    // object, an object merges them (`ElfMerge`, `MachOMerge`), and a shared library
    // links both, as an executable does.
    if (command.isObj() or command == .build_lib) {
        // As upstream's `Config.resolve`, a library that links a shared
        // one without `-static` or `-dynamic` is shared.
        if (command == .build_lib and link_mode == null) for (link_inputs.items) |path| if (isSharedLib(path)) {
            opts.dynamic = true;
            opts.pic = true;
        };
        var kept: usize = 0;
        for (link_inputs.items) |path| {
            if (path.len == 0) continue; // a framework not found
            if (!opts.dynamic and (std.mem.eql(u8, Io.Dir.path.extension(path), ".a") or isSharedLib(path))) {
                Io.Dir.cwd().access(io, path, .{}) catch diag.fatal("{s}: file not found", .{path});
                continue;
            }
            link_inputs.items[kept] = path;
            kept += 1;
        }
        link_inputs.shrinkRetainingCapacity(kept);
    }
    // Shared libraries are imported from, not linked in.
    var objects: std.ArrayList([]const u8) = .empty;
    var shared: std.ArrayList([]const u8) = .empty;
    var shared_names: std.ArrayList([]const u8) = .empty;
    for (link_inputs.items) |path| if (isSharedLib(path)) {
        try shared.append(arena, path);
        try shared_names.append(arena, if (found.contains(path)) Io.Dir.path.basename(path) else path);
    } else try objects.append(arena, path);
    opts.link_inputs = objects.items;
    opts.shared_libs = shared.items;
    opts.shared_names = shared_names.items;
    if (shared.items.len != 0 and !opts.link_libc and opts.bs_target != .aarch64_macos)
        setUnsupported(&opts, "bs links shared libraries only into executables and shared libraries that link libc ('{s}'); add -lc or build this step with upstream zig", arena, .{shared.items[0]});
    if (shared.items.len != 0 and opts.musl)
        setUnsupported(&opts, "bs links musl only statically, without shared libraries ('{s}'); build this step with upstream zig", arena, .{shared.items[0]});
    // DT_RUNPATH: as upstream's `rpath_list`, deduplicated.
    if (native) try rpaths.appendSlice(arena, search_dirs.items[0..n_explicit_dirs]);
    var unique_rpaths: std.array_hash_map.String(void) = .empty;
    for (rpaths.items) |r| try unique_rpaths.put(arena, r, {});
    if (unique_rpaths.count() != 0) opts.runpath = try std.mem.join(arena, ":", unique_rpaths.keys());
    opts.modules = modules.items;
    // A root file given by position owns what no -M took, as upstream's;
    // so does a library or executable of C only.
    if (positional_root or ((opts.c_only or opts.c_root) and c_owned == 0)) {
        c_flags.optimize = mode.optimize;
        root_c_flags = c_flags;
        const module_cc = try cc_argv.toOwnedSlice(arena);
        for (c_files.items[c_owned..]) |*f| {
            f.cc_argv = module_cc;
            f.flags = c_flags;
        }
        c_owned = c_files.items.len;
    }
    if (c_owned != c_files.items.len and opts.unsupported == null) diag.fatal("C source file '{s}' has no parent module", .{c_files.items[c_owned].path});
    for (c_files.items) |*f| f.flags = f.flags.inherit(root_c_flags orelse .{});
    // `-fno-builtin` for Zig code too, as upstream's `Module.create`
    // resolves it: unset takes the root module's.
    opts.no_builtin = (root_c_flags orelse CSource.Flags{}).no_builtin orelse false;
    for (modules.items) |*m| m.no_builtin = m.no_builtin orelse opts.no_builtin;
    opts.c_sources = c_files.items;
    opts.c_global_cc_argv = cc_argv.items;
    // As upstream, a root file given without `-M` names its module "test"
    // under `bs test`, else after the file (not `--name`).
    if (positional_root) opts.root_name = if (command.isTest()) "test" else Io.Dir.path.stem(opts.root_src_path);
    // As upstream: a `--dep` names one module.
    for (modules.items, 0..) |m, k| {
        const prev = if (std.mem.eql(u8, m.name, opts.root_name)) opts.root_src_path else for (modules.items[0..k]) |p| {
            if (std.mem.eql(u8, p.name, m.name)) break p.path;
        } else continue;
        diag.fatal("unable to add module \"{s}\": already exists as '{s}'", .{ m.name, prev });
    }
    // `--dep`s on modules of C only name nothing.
    if (rootless.items.len != 0) {
        opts.root_deps = try dropDeps(arena, opts.root_deps, rootless.items);
        for (modules.items) |*m| m.deps = try dropDeps(arena, m.deps, rootless.items);
    }
    // Per-module flags after the last `-M` belong to no module, unless the
    // root file is given by position.
    if (positional_root) {
        root_fuzz = fuzz;
        root_mode = mode;
    }
    opts.root_fuzz = root_fuzz orelse false;
    if (command == .test_obj and !opts.test_no_exec and !opts.listen) diag.fatal("test-obj requires --test-no-exec", .{});
    // As upstream's `Config.resolve` and `Module.create`: error tracing and
    // Valgrind client requests are on in Debug and off in ReleaseSafe
    // unless asked for.
    opts.optimize = root_mode.optimize orelse .debug;
    // C files given by position have a mode, but no root module does.
    resolveCpu(&opts, arena, io, mcpu, root_mode.optimize orelse (root_c_flags orelse CSource.Flags{}).optimize orelse .debug);
    opts.error_tracing = root_mode.error_tracing orelse (opts.optimize == .debug);
    opts.valgrind = root_mode.valgrind orelse (opts.optimize == .debug);
    opts.strip = root_mode.strip orelse false;
    const checked = opts.optimize == .debug or opts.optimize == .safe;
    // Without libc, start code runs before the stack protector's canary is
    // there.
    const root_code = (root_c_flags orelse CSource.Flags{}).code;
    opts.code = root_code.inherit(.{ .stack_check = checked, .stack_protector = checked and opts.link_libc, .red_zone = true, .omit_frame_pointer = false });
    const seen = try arena.alloc(bool, modules.items.len);
    @memset(seen, false);
    const root_flags: Inherited = .{ .fuzz = opts.root_fuzz, .optimize = opts.optimize, .error_tracing = opts.error_tracing, .valgrind = opts.valgrind, .code = opts.code };
    inheritFlags(modules.items, seen, opts.root_deps, root_flags);
    for (modules.items) |*m| inherit(m, root_flags); // no module depends on it
    opts.fuzz = opts.root_fuzz or for (modules.items) |m| {
        if (m.fuzz.?) break true;
    } else false;
    for (link_settings.items) |setting| if (!setting.holds(&opts))
        setUnsupported(&opts, "bs does not support the option '{t} {s}'", arena, .{ setting.name, setting.value });
    if (opts.throughLlvm()) {
        if (opts.bs_target != .x86_64_linux)
            setUnsupported(&opts, "bs compiles for {s} only in Debug ('{s}'); its release modes are for x86_64-linux", arena, .{ opts.bs_target.name(), Options.releaseFlag(opts.optimize).? });
        if (opts.fuzz)
            setUnsupported(&opts, "bs instruments only Debug code for fuzzing ('-ffuzz' with '{s}')", arena, .{Options.releaseFlag(opts.optimize).?});
        const protects = opts.code.stack_protector.? or for (modules.items) |m| {
            if (m.code.stack_protector.?) break true;
        } else false;
        if (protects and !opts.link_libc)
            setUnsupported(&opts, "the stack protector needs libc ('-fstack-protector' without '-lc')", arena, .{});
        if (opts.unproven)
            setUnsupported(&opts, "--unproven lists the checks of a Debug build ('{s}')", arena, .{Options.releaseFlag(opts.optimize).?});
    } else if (opts.emit_llvm_ir != null)
        setUnsupported(&opts, "'-femit-llvm-ir' needs a release mode: only those go through LLVM", arena, .{});
    if (opts.unproven and (opts.listen or opts.emit_bin == .none))
        setUnsupported(&opts, "--unproven needs a build that generates code, from the command line", arena, .{});
    // Only the x86_64 backend places coverage points, and only the ELF
    // linker bounds their sections: without this an aarch64 build had
    // none, and the fuzzer found no points (Linux) or did not load (a
    // Mac, whose linker defines the bounds it imports). Such a step goes
    // to upstream zig (`handOff`); this is what `BS_FALLBACK=off` gives.
    if (opts.fuzz and opts.bs_target != .x86_64_linux)
        setUnsupported(&opts, "bs does not instrument code for fuzzing on {s} yet ('-ffuzz'); build this step with upstream zig", arena, .{opts.bs_target.name()});
    // As upstream's `Compilation.create` resolves `any_sanitize_c`: each
    // module's `-fsanitize-c`, else the root's, else its mode's default.
    const root_sanitize = (root_c_flags orelse CSource.Flags{}).sanitize_c;
    const root_flags_c: CSource.Flags = .{ .sanitize_c = root_sanitize, .optimize = opts.optimize };
    opts.sanitize_c_full = root_flags_c.sanitizeC() == .full or for (modules.items) |m| {
        const f: CSource.Flags = .{ .sanitize_c = m.sanitize_c orelse root_sanitize, .optimize = m.optimize.? };
        if (f.sanitizeC() == .full) break true;
    } else false;
    return opts;
}

/// `deps` without those that name one of `names` (`[alias=]name`).
fn dropDeps(arena: Allocator, deps: []const []const u8, names: []const []const u8) ![]const []const u8 {
    var kept: std.ArrayList([]const u8) = .empty;
    for (deps) |spec| {
        const name = if (std.mem.findScalar(u8, spec, '=')) |e| spec[e + 1 ..] else spec;
        for (names) |n| {
            if (std.mem.eql(u8, n, name)) break;
        } else try kept.append(arena, spec);
    }
    return kept.items;
}

/// A module's `-O`, `-ferror-tracing` and `-fvalgrind`, as given.
const Mode = struct {
    optimize: ?std.lang.Optimize = null,
    error_tracing: ?bool = null,
    valgrind: ?bool = null,
    strip: ?bool = null,
};

/// The per-module flags a module passes to those that depend on it.
const Inherited = struct { fuzz: bool, optimize: std.lang.Optimize, error_tracing: bool, valgrind: bool, code: Frontend.CodeFlags };

fn inherit(m: *Frontend.ModuleArg, parent: Inherited) void {
    m.fuzz = m.fuzz orelse parent.fuzz;
    m.optimize = m.optimize orelse parent.optimize;
    m.error_tracing = m.error_tracing orelse parent.error_tracing;
    m.valgrind = m.valgrind orelse parent.valgrind;
    m.code = m.code.inherit(parent.code);
}

/// Per-module flags (`-ffuzz`, `-O`, ...), as upstream's `Module.create`:
/// a module without its own flag takes that of the module that first
/// depends on it, depth first from the root module, whose `deps` and
/// flags are given. `seen` has a slot per module.
fn inheritFlags(modules: []Frontend.ModuleArg, seen: []bool, deps: []const []const u8, parent: Inherited) void {
    for (deps) |spec| {
        const name = if (std.mem.findScalar(u8, spec, '=')) |e| spec[e + 1 ..] else spec;
        for (modules, seen) |*m, *s| {
            if (!std.mem.eql(u8, m.name, name)) continue;
            if (s.*) break;
            s.* = true;
            inherit(m, parent);
            inheritFlags(modules, seen, m.deps, .{ .fuzz = m.fuzz.?, .optimize = m.optimize.?, .error_tracing = m.error_tracing.?, .valgrind = m.valgrind.?, .code = m.code });
            break;
        }
    }
}

/// The mode `-O` names, as upstream's deprecated `Optimize.fromString`.
pub fn optimizeMode(name: []const u8) std.lang.Optimize {
    return std.StaticStringMap(std.lang.Optimize).initComptime(.{
        .{ "Debug", .debug }, .{ "ReleaseSafe", .safe }, .{ "ReleaseFast", .fast }, .{ "ReleaseSmall", .small },
        .{ "debug", .debug }, .{ "safe", .safe },        .{ "fast", .fast },        .{ "small", .small },
    }).get(name) orelse diag.fatal("unrecognized optimization mode: '{s}'", .{name});
}

/// Resolves `-target` (`opts.bs_target`), or refuses a target bs does
/// not support. A Linux target resolves as upstream's
/// (`std.zig.system.resolveTargetQuery`) into `opts.linux`: no ABI is musl
/// (`-target x86_64-linux`), and a native OS (`native`,
/// `x86_64-native-gnu`) takes the kernel version, and without an ABI the
/// ABI, glibc and dynamic linker, of this system.
/// An unsupported target replaces any other unsupported option's message:
/// it is the reason the build cannot work (dhi's wasm32 step, which also
/// passes `-fno-entry`).
fn unsupportedTarget(opts: *Options, arena: Allocator, target: []const u8) void {
    opts.unsupported = null;
    setUnsupported(opts, "bs does not support the target '{s}'; it supports x86_64-linux, aarch64-linux, and aarch64-macos", arena, .{target});
}

/// Sets `opts.cpu` for the checked target from `-mcpu` value `mcpu` and
/// the root module's mode: as upstream, without one the host's CPU for the
/// native target and the target's default for an explicit one
/// (`cpu.targetDefault`). The host's is clamped to what bs's own backends
/// support where they compile the Zig code. C sources without Zig code take
/// the CPU of their mode too, so that every step of a release build has the
/// same. `zig build` passes `-mcpu baseline` with an explicit target and
/// `-mcpu native` for `-Dcpu=native`.
pub fn resolveCpu(opts: *Options, arena: Allocator, io: Io, mcpu: ?[]const u8, optimize: std.lang.Optimize) void {
    const native = !opts.names_arch and (opts.target == null or std.mem.eql(u8, opts.target.?, "native"));
    const macos = opts.bs_target == .aarch64_macos;
    if (opts.bs_target == .x86_64_linux) {
        if (mcpu == null and !native) {
            opts.cpu = cpu_mod.baseline;
            return;
        }
        const r = cpu_mod.resolve(arena, io, mcpu orelse "native", if (opts.codegen == .modes and optimize != .debug) .full else .clamped);
        opts.cpu = r.cpu;
        if (r.refused) |msg| setUnsupported(opts, "{s}", arena, .{msg});
    } else if (mcpu) |text| {
        const r = cpu_mod.resolveAarch64(arena, io, text, macos);
        opts.cpu = r.cpu;
        if (r.refused) |msg| setUnsupported(opts, "{s}", arena, .{msg});
    } else {
        opts.cpu = (if (native) cpu_mod.nativeAarch64(io) else null) orelse cpu_mod.targetDefault(.aarch64, macos);
    }
}

pub fn checkTarget(opts: *Options, arena: Allocator, io: Io, target: []const u8) void {
    if (std.mem.eql(u8, target, "native") and builtin.cpu.arch == .aarch64 and builtin.os.tag == .macos) {
        // As upstream's native target: this system's macOS version, as
        // both minimum and maximum.
        const native = std.zig.system.resolveTargetQuery(io, .{}) catch |err| {
            setUnsupported(opts, "unable to detect the native target '{s}': {t}", arena, .{ target, err });
            return;
        };
        opts.macos_version = native.os.version_range.semver;
        opts.bs_target = .aarch64_macos;
        opts.native_os = true;
        return;
    }
    var query = std.Target.Query.parse(.{ .arch_os_abi = target }) catch {
        unsupportedTarget(opts, arena, target);
        return;
    };
    const arch = query.cpu_arch orelse builtin.cpu.arch;
    // aarch64-macos, with the versions the target may name
    // (`aarch64-macos.13.0`, `aarch64-macos.13.0...14.1`): the minimum
    // replaces the default's, as upstream's.
    if (arch == .aarch64 and query.os_tag == .macos and (query.abi orelse .none) == .none) {
        const default = std.Target.Os.VersionRange.default(arch, .macos, .none).semver;
        opts.macos_version = .{
            .min = if (query.os_version_min) |v| v.semver else default.min,
            .max = if (query.os_version_max) |v| v.semver else default.max,
        };
        opts.bs_target = .aarch64_macos;
        return;
    }
    if ((arch != .x86_64 and arch != .aarch64) or (query.os_tag orelse builtin.os.tag) != .linux) {
        if (std.mem.eql(u8, target, "native"))
            setUnsupported(opts, "bs does not support the native target; pass -target x86_64-linux, -target aarch64-linux, or -target aarch64-macos", arena, .{})
        else
            unsupportedTarget(opts, arena, target);
        return;
    }
    // bs's CPU is `-mcpu`'s (`cpu.resolve`), not the detected one.
    query.cpu_model = .baseline;
    const resolved = std.zig.system.resolveTargetQuery(io, query) catch |err| {
        setUnsupported(opts, "unable to detect the native target '{s}': {t}", arena, .{ target, err });
        return;
    };
    switch (resolved.abi) {
        .gnu => opts.glibc_version = resolved.os.version_range.linux.glibc,
        .musl, .none => {},
        else => {
            setUnsupported(opts, "bs does not support the ABI {t} ('-target {s}'); it supports gnu, musl and none", arena, .{ resolved.abi, target });
            return;
        },
    }
    opts.bs_target = if (arch == .aarch64) .aarch64_linux else .x86_64_linux;
    opts.linux = resolved;
    opts.native_os = query.os_tag == null;
}

/// Whether `path` names a shared library: `.so`, a versioned `.so.1`, a
/// Mach-O `.dylib`, a macOS SDK stub (`.tbd`), or a framework's library.
fn isSharedLib(path: []const u8) bool {
    const base = Io.Dir.path.basename(path);
    if (std.mem.endsWith(u8, base, ".so") or std.mem.find(u8, base, ".so.") != null or std.mem.endsWith(u8, base, ".dylib") or std.mem.endsWith(u8, base, ".tbd")) return true;
    // A framework's library, `<name>.framework/<name>`.
    const dir = Io.Dir.path.basename(Io.Dir.path.dirname(path) orelse return false);
    return std.mem.endsWith(u8, dir, ".framework") and std.mem.eql(u8, dir[0 .. dir.len - ".framework".len], base);
}

/// A `-l` library, found as upstream's `link.resolveLibInput` finds one
/// by its search strategy and preferred mode.
pub const LibQuery = struct {
    name: []const u8,
    /// Its place in `Options.link_inputs`.
    at: usize,
    search: Search,

    const Search = struct {
        strategy: enum { paths_first, mode_first, no_fallback } = .paths_first,
        static: bool = false,
    };

    /// The options that set the search for the `-l` after them.
    const searches: std.StaticStringMap(Search) = .initComptime(.{
        .{ "-search_paths_first", Search{} },
        .{ "-search_paths_first_static", Search{ .static = true } },
        .{ "-search_dylibs_first", Search{ .strategy = .mode_first } },
        .{ "-search_static_first", Search{ .strategy = .mode_first, .static = true } },
        .{ "-search_dylibs_only", Search{ .strategy = .no_fallback } },
        .{ "-search_static_only", Search{ .strategy = .no_fallback, .static = true } },
        .{ "-static", Search{ .strategy = .no_fallback, .static = true } },
    });

    /// The library's path, `lib<name>.so` or `lib<name>.a` in one of
    /// `dirs`, or null if there is none. For macOS, a shared library is
    /// an SDK stub, `lib<name>.tbd`, before `lib<name>.dylib` and
    /// `lib<name>.so`, as upstream's.
    fn find(q: LibQuery, arena: Allocator, io: Io, dirs: []const []const u8, macos: bool) !?[]const u8 {
        const shared: []const []const u8 = if (macos) &.{ ".tbd", ".dylib", ".so" } else &.{".so"};
        const static: []const []const u8 = &.{".a"};
        const preferred = if (q.search.static) static else shared;
        const other = if (q.search.static) shared else static;
        switch (q.search.strategy) {
            .paths_first => for (dirs) |dir| {
                if (try exists(arena, io, dir, q.name, preferred)) |p| return p;
                if (try exists(arena, io, dir, q.name, other)) |p| return p;
            },
            .mode_first, .no_fallback => {
                for (dirs) |dir| if (try exists(arena, io, dir, q.name, preferred)) |p| return p;
                if (q.search.strategy == .mode_first) {
                    for (dirs) |dir| if (try exists(arena, io, dir, q.name, other)) |p| return p;
                }
            },
        }
        return null;
    }

    pub fn exists(arena: Allocator, io: Io, dir: []const u8, name: []const u8, exts: []const []const u8) !?[]const u8 {
        for (exts) |ext| {
            const path = try arena.print("{s}{s}lib{s}{s}", .{ dir, if (dir.len == 0 or dir[dir.len - 1] == '/') "" else "/", name, ext });
            if (Io.Dir.cwd().access(io, path, .{})) |_| return path else |_| {}
        }
        return null;
    }
};

/// Framework `name`'s library in one of `dirs`, as upstream's
/// `resolveFrameworkInput`: `<name>.framework/<name>.tbd` (the SDK's
/// stubs), `.dylib`, or the bare `<name>`, which may be either.
pub fn findFramework(arena: Allocator, io: Io, dirs: []const []const u8, name: []const u8) !?[]const u8 {
    for (dirs) |dir| for ([_][]const u8{ ".tbd", ".dylib", "" }) |ext| {
        const path = try arena.print("{s}/{s}.framework/{s}{s}", .{ std.mem.trimEnd(u8, dir, "/"), name, name, ext });
        if (Io.Dir.cwd().access(io, path, .{})) |_| return path else |_| {}
    };
    return null;
}

/// glibc's libraries, which `-l` links as part of libc (upstream's
/// `std.zig.target.isLibCLibName` for glibc).
const glibc_libs: std.StaticStringMap(void) = .initComptime(.{ .{"c"}, .{"m"}, .{"rt"}, .{"pthread"}, .{"util"}, .{"resolv"}, .{"dl"} });
/// The names `-l` takes for libc++ (upstream's `target_util.is_libcpp_lib_name`).
const libcpp_names: std.StaticStringMap(void) = .initComptime(.{ .{"c++"}, .{"stdc++"}, .{"c++abi"}, .{"supc++"} });

pub fn isLibcppLib(name: []const u8) bool {
    return libcpp_names.has(name);
}

pub fn isGlibcLib(name: []const u8) bool {
    return glibc_libs.has(name);
}

/// Resolves a `-lc` build's libc: glibc for a gnu target, whose version
/// the target (`checkTarget`) gives (for the native target the system's,
/// as upstream detects it), or musl for a musl target, linked statically;
/// refuses the others.
pub fn resolveGlibc(opts: *Options, arena: Allocator) void {
    if (opts.glibc_version != null) return;
    const target = opts.target orelse "native";
    if (opts.linux != null and opts.linux.?.abi == .musl) {
        opts.musl = true;
        if (opts.dynamic or opts.exe_dynamic)
            setUnsupported(opts, "bs links musl only statically ('-dynamic' with target '{s}'); build this step with upstream zig", arena, .{target});
        return;
    }
    if (!std.mem.eql(u8, target, "native")) {
        setUnsupported(opts, "bs links only glibc and musl ('-lc' with target '{s}', whose libc is none); pass -target {s}-linux-gnu or -target {s}-linux-musl", arena, .{ target, if (std.mem.startsWith(u8, target, "aarch64")) "aarch64" else "x86_64", if (std.mem.startsWith(u8, target, "aarch64")) "aarch64" else "x86_64" });
    } else {
        const abi: std.Target.Abi = if (opts.linux) |t| t.abi else .none;
        setUnsupported(opts, "bs links only glibc ('-lc'), and this system's libc is not glibc ({t}); pass -target {t}-linux-gnu", arena, .{ abi, builtin.cpu.arch });
    }
}

fn nextTestArg(command: Command, args: []const []const u8, i: *usize, flag: []const u8) []const u8 {
    if (!command.isTest()) diag.fatal("{s} is only valid for 'bs test'", .{flag});
    return nextArg(args, i, flag);
}

fn nextArg(args: []const []const u8, i: *usize, flag: []const u8) []const u8 {
    i.* += 1;
    if (i.* >= args.len) diag.fatal("expected parameter after {s}", .{flag});
    return args[i.*];
}

test "the root module's mode decides what goes through LLVM, and what bs cannot build goes to upstream" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const env: std.process.Environ.Map = .init(a);
    const Case = struct { args: []const []const u8, llvm: bool = false, backend: std.lang.CompilerBackend = .stage2_x86_64, refused: ?[]const u8 = null, handed: ?[]const u8 = null };
    for ([_]Case{
        .{ .args = &.{"main.zig"} },
        .{ .args = &.{ "-fllvm", "main.zig" }, .backend = .stage2_llvm, .handed = "-fllvm" },
        .{ .args = &.{ "-fllvm", "-fno-llvm", "main.zig" } },
        .{ .args = &.{ "-fllvm", "-Ofast", "main.zig" }, .llvm = true, .backend = .stage2_llvm },
        .{ .args = &.{ "-OReleaseSmall", "main.zig" }, .llvm = true, .backend = .stage2_llvm },
        .{ .args = &.{ "-fno-llvm", "-Osafe", "main.zig" }, .llvm = true, .backend = .stage2_llvm },
        .{ .args = &.{ "--dep", "dep", "-Mroot=main.zig", "-Ofast", "-Mdep=dep.zig" } },
        .{ .args = &.{ "--dep", "dep", "-Ofast", "-Mroot=main.zig", "-ODebug", "-Mdep=dep.zig" }, .llvm = true, .backend = .stage2_llvm },
        // A program of C only has no Zig code to optimize.
        .{ .args = &.{ "-Ofast", "-lc", "-target", "x86_64-linux-gnu", "main.c" } },
        .{ .args = &.{ "-Ofast", "-target", "aarch64-linux", "main.zig" }, .llvm = true, .backend = .stage2_llvm, .refused = "bs compiles for aarch64-linux only in Debug ('-OReleaseFast'); its release modes are for x86_64-linux", .handed = "-OReleaseFast" },
        .{ .args = &.{ "-Ofast", "-ffuzz", "main.zig" }, .llvm = true, .backend = .stage2_llvm, .refused = "bs instruments only Debug code for fuzzing ('-ffuzz' with '-OReleaseFast')", .handed = "-OReleaseFast" },
        .{ .args = &.{ "-ffuzz", "-target", "aarch64-linux", "main.zig" }, .backend = .stage2_llvm, .refused = "bs does not instrument code for fuzzing on aarch64-linux yet ('-ffuzz'); build this step with upstream zig", .handed = "-ffuzz" },
        .{ .args = &.{ "-ffuzz", "main.zig" } },
        .{ .args = &.{ "-femit-llvm-ir=a.ll", "main.zig" }, .refused = "'-femit-llvm-ir' needs a release mode: only those go through LLVM" },
        .{ .args = &.{ "--unproven", "-Osafe", "main.zig" }, .llvm = true, .backend = .stage2_llvm, .refused = "--unproven lists the checks of a Debug build ('-OReleaseSafe')" },
    }) |case| {
        // A case's own target comes later, and wins.
        const args = try std.mem.concat(a, []const u8, &.{ &.{ "-target", "x86_64-linux" }, case.args });
        const opts = try parseOptions(a, testing.io, &env, .modes, .build_exe, args);
        try testing.expectEqualDeep(case.handed, opts.handOff(true));
        const only_bs = opts.unproven or opts.emit_llvm_ir != null;
        try testing.expectEqual(case.handed != null or (case.llvm and !only_bs), opts.handOff(false) != null);
        try testing.expectEqual(case.llvm, opts.throughLlvm());
        try testing.expectEqual(case.backend, opts.zigBackend());
        if (case.refused) |msg| try testing.expectEqualStrings(msg, opts.unsupported.?) else try testing.expectEqual(null, opts.unsupported);
    }
}

test "the native CPU is all of the host's in a release mode, of C too, and clamped in Debug" {
    if (builtin.cpu.arch != .x86_64 or builtin.os.tag != .linux) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const env: std.process.Environ.Map = .init(a);
    const host = (try std.zig.system.resolveTargetQuery(testing.io, .{})).cpu;
    const clamped = cpu_mod.clamp(host);
    for ([_]struct { []const []const u8, std.Target.Cpu, Codegen }{
        .{ &.{"main.zig"}, clamped, .modes },
        .{ &.{ "-mcpu=native", "main.zig" }, clamped, .modes },
        .{ &.{ "-Ofast", "main.zig" }, host, .modes },
        // `zig build`'s order, and its name for the native target.
        .{ &.{ "-mcpu", "native", "-target", "x86_64-native", "-Osafe", "-Mroot=main.zig" }, host, .modes },
        .{ &.{ "-Ofast", "-target", "x86_64-native", "main.zig" }, cpu_mod.baseline, .modes },
        .{ &.{ "-Ofast", "-target", "native-native", "main.zig" }, host, .modes },
        .{ &.{ "-Ofast", "-target", "x86_64-linux", "main.zig" }, cpu_mod.baseline, .modes },
        .{ &.{ "-Ofast", "-target", "x86_64-linux", "-mcpu=native", "main.zig" }, host, .modes },
        // The root module decides.
        .{ &.{ "--dep", "dep", "-Mroot=main.zig", "-Ofast", "-Mdep=dep.zig" }, clamped, .modes },
        .{ &.{ "-Ofast", "-fno-emit-bin", "main.c" }, host, .modes },
        // Upstream's programs, which bs's own backend compiles.
        .{ &.{ "-Osafe", "main.zig" }, clamped, .own },
    }) |case| {
        const args, const cpu, const codegen = case;
        const opts = try parseOptions(a, testing.io, &env, codegen, .build_obj, args);
        try testing.expectEqualStrings(cpu.model.name, opts.cpu.model.name);
        try testing.expect(cpu.features.eql(opts.cpu.features));
    }
}

test "stack options resolve as upstream's, each module's from the one that depends on it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const env: std.process.Environ.Map = .init(a);
    const Code = struct { check: bool = false, protector: bool = false, red_zone: bool = true, omit: bool = false };
    const Case = struct { root: []const []const u8 = &.{}, dep: []const []const u8 = &.{}, want: [2]Code, refused: bool = false };
    const gnu = [_][]const u8{ "-lc", "-target", "x86_64-linux-gnu" };
    for ([_]Case{
        .{ .want = .{ .{ .check = true }, .{ .check = true } } },
        .{ .root = &.{"-Osafe"}, .want = .{ .{ .check = true }, .{ .check = true } } },
        .{ .root = &.{"-Ofast"}, .dep = &.{"-Osafe"}, .want = .{ .{}, .{} } },
        .{ .root = &(.{"-Osafe"} ++ gnu), .want = .{ .{ .check = true, .protector = true }, .{ .check = true, .protector = true } } },
        .{ .root = &(.{"-Ofast"} ++ gnu), .dep = &.{"-fstack-protector"}, .want = .{ .{}, .{ .protector = true } } },
        .{ .root = &.{ "-Osafe", "-fno-stack-check", "-mno-red-zone", "-fomit-frame-pointer" }, .dep = &.{"-mred-zone"}, .want = .{ .{ .red_zone = false, .omit = true }, .{ .omit = true } } },
        .{ .root = &.{ "-Ofast", "-fomit-frame-pointer", "-fno-omit-frame-pointer" }, .dep = &.{ "-fstack-check", "-mno-red-zone" }, .want = .{ .{}, .{ .check = true, .red_zone = false } } },
        .{ .root = &.{"-Ofast"}, .dep = &.{"-fstack-protector"}, .want = .{ .{}, .{ .protector = true } }, .refused = true },
    }) |case| {
        // A case's own target comes later, and wins.
        const args = try std.mem.concat(a, []const u8, &.{ &.{ "-target", "x86_64-linux", "--dep", "dep" }, case.root, &.{"-Mroot=main.zig"}, case.dep, &.{"-Mdep=dep.zig"} });
        const opts = try parseOptions(a, testing.io, &env, .modes, .build_exe, args);
        try testing.expectEqual(case.refused, opts.unsupported != null);
        for (case.want, [_]Frontend.CodeFlags{ opts.code, opts.modules[0].code }) |want, got|
            try testing.expectEqual(want, Code{ .check = got.stack_check.?, .protector = got.stack_protector.?, .red_zone = got.red_zone.?, .omit = got.omit_frame_pointer.? });
    }
}

test "an option bs has no code for is refused where it would change the output" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const env: std.process.Environ.Map = .init(a);
    const gnu = [_][]const u8{ "-lc", "-target", "x86_64-linux-gnu" };
    const macos = [_][]const u8{ "-target", "aarch64-macos" };
    const Case = struct { command: Command = .build_exe, args: []const []const u8, target: []const []const u8 = &.{ "-target", "x86_64-linux" }, refused: bool = true };
    for ([_]Case{
        .{ .args = &.{ "-iquote", "dir" } },
        .{ .args = &.{ "--libc", "libc.txt" }, .refused = false },
        .{ .args = &.{ "--libc", "libc.txt" }, .target = &gnu },
        .{ .args = &.{ "--libc", "libc.txt" }, .target = &macos },
        .{ .args = &.{ "--dynamic-linker", "/ld.so" }, .refused = false },
        .{ .args = &.{ "--dynamic-linker", "/ld.so" }, .target = &gnu },
        .{ .args = &.{ "--dynamic-linker", "/ld.so" }, .target = &gnu, .command = .build_obj, .refused = false },
        .{ .args = &.{ "--dynamic-linker", "/lib64/ld-linux-x86-64.so.2" }, .target = &gnu, .refused = false },
        .{ .args = &.{ "--dynamic-linker", "/usr/lib/dyld" }, .target = &macos, .refused = false },
        .{ .args = &.{ "--dynamic-linker", "/ld.so" }, .target = &macos },
        .{ .args = &.{ "--image-base", "0x400000" } },
        .{ .args = &.{ "--image-base", "0x400000" }, .command = .build_lib, .refused = false },
        .{ .args = &.{ "--image-base", "0x400000", "-dynamic" }, .command = .build_lib },
        .{ .args = &.{ "-z", "now", "-z", "relro" }, .refused = false },
        .{ .args = &.{ "-z", "now", "-z", "norelro" } },
        .{ .args = &.{ "-z", "lazy", "-dynamic" }, .command = .build_lib },
        .{ .args = &.{ "-z", "defs" }, .command = .build_obj, .refused = false },
        .{ .args = &.{ "-z", "lazy" }, .target = &macos, .refused = false },
    }) |case| {
        const args = try std.mem.concat(a, []const u8, &.{ case.args, case.target, &.{"main.zig"} });
        const opts = try parseOptions(a, testing.io, &env, .modes, case.command, args);
        if (!case.refused) {
            try testing.expectEqual(null, opts.unsupported);
            continue;
        }
        const n = case.args.len - @as(usize, if (std.mem.eql(u8, case.args[case.args.len - 1], "-dynamic")) 1 else 0);
        try testing.expectEqualStrings(try a.print("bs does not support the option '{s} {s}'", .{ case.args[n - 2], case.args[n - 1] }), opts.unsupported.?);
    }
}

test "a shared library is refused where the link is static" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const env: std.process.Environ.Map = .init(a);
    const refused = "bs links musl only statically, without shared libraries ('libf.so'); build this step with upstream zig";
    for ([_]struct { Command, []const u8, ?[]const u8 }{
        .{ .build_exe, "aarch64-linux-musl", refused },
        // Shared, as nothing says `-static`.
        .{ .build_lib, "x86_64-linux-musl", refused },
        .{ .build_exe, "aarch64-linux-gnu", null },
        .{ .build_exe, "aarch64-macos", null },
    }) |case| {
        const command, const target, const want = case;
        const opts = try parseOptions(a, testing.io, &env, .modes, command, &.{ "main.zig", "libf.so", "-lc", "-target", target });
        try testing.expectEqualDeep(want, opts.unsupported);
    }
}

test "checkTarget reads the macOS versions an aarch64-macos target names" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // As upstream 0.17.1's builtin.os.version_range: a version is the
    // minimum, with the default maximum unless `...` names one.
    const cases = [_]struct { []const u8, [2]u32, [2]u32 }{
        .{ "aarch64-macos", .{ 15, 0 }, .{ 27, 0 } },
        .{ "aarch64-macos-none", .{ 15, 0 }, .{ 27, 0 } },
        .{ "aarch64-macos.13.0", .{ 13, 0 }, .{ 27, 0 } },
        .{ "aarch64-macos.13.0...14.1", .{ 13, 0 }, .{ 14, 1 } },
        .{ "aarch64-macos.12.3-none", .{ 12, 3 }, .{ 27, 0 } },
    };
    for (cases) |c| {
        var opts: Options = .{ .command = .build_exe, .root_src_path = "a.zig" };
        checkTarget(&opts, arena.allocator(), testing.io, c[0]);
        try testing.expectEqual(null, opts.unsupported);
        try testing.expectEqual(.aarch64_macos, opts.bs_target);
        const v = opts.macos_version;
        try testing.expectEqual(c[1], [2]u32{ @intCast(v.min.major), @intCast(v.min.minor) });
        try testing.expectEqual(c[2], [2]u32{ @intCast(v.max.major), @intCast(v.max.minor) });
    }
    var opts: Options = .{ .command = .build_exe, .root_src_path = "a.zig" };
    checkTarget(&opts, arena.allocator(), testing.io, "aarch64-macos-gnu");
    try testing.expect(opts.unsupported != null);
    // An unsupported target's message replaces an unsupported option's.
    var wasm: Options = .{ .command = .build_exe, .root_src_path = "a.zig" };
    setUnsupported(&wasm, "{s}", arena.allocator(), .{unsupported_flags.get("-fno-entry").?});
    checkTarget(&wasm, arena.allocator(), testing.io, "wasm32-freestanding");
    try testing.expectStringStartsWith(wasm.unsupported.?, "bs does not support the target 'wasm32-freestanding'");
    // The native target on a Mac: this system's version, both minimum and
    // maximum, as upstream's.
    if (builtin.cpu.arch == .aarch64 and builtin.os.tag == .macos) {
        var native: Options = .{ .command = .build_exe, .root_src_path = "a.zig" };
        checkTarget(&native, arena.allocator(), testing.io, "native");
        const host = (try std.zig.system.resolveTargetQuery(testing.io, .{})).os.version_range.semver.min;
        try testing.expectEqual(.aarch64_macos, native.bs_target);
        try testing.expect(native.macos_version.min.order(host) == .eq and native.macos_version.max.order(host) == .eq);
    }
}
