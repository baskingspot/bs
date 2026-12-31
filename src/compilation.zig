//! One compilation as its command line asks for it (`Job`), from the
//! cache's answer to the linked output (`compile`).

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;
const build_options = @import("build_options");

const Builtin = @import("builtin.zig");
const cache = @import("cache.zig");
const inline_ir = @import("codegen/inline.zig");
const cpu_mod = @import("cpu.zig");
const CSource = @import("CSource.zig");
const diag = @import("diag.zig");
const Docs = @import("docs.zig");
const Emit = @import("Emit.zig");
const Frontend = @import("Frontend.zig");
const Incremental = @import("Incremental.zig");
const InternPool = @import("InternPool.zig");
const Ir = @import("Ir.zig");
const IrPrint = @import("Ir/print.zig");
const Archive = @import("link/archive.zig");
const ElfMerge = @import("link/elf_merge.zig");
const ElfInput = @import("link/ElfInput.zig");
const ElfShared = @import("link/ElfShared.zig");
const Glibc = @import("link/Glibc.zig");
const MachOMerge = @import("link/macho_merge.zig");
const MachODylib = @import("link/MachODylib.zig");
const MachOInput = @import("link/MachOInput.zig");
const Tbd = @import("link/tbd.zig");
const VersionScript = @import("link/VersionScript.zig");
const LintConfig = @import("lint/Config.zig");
const Linter = @import("lint/Linter.zig");
const minimum_zig = @import("minimum_zig.zig");
const options = @import("options.zig");
const RtCode = @import("RtCode.zig");
const Sema = @import("Sema.zig");
const ToolRecord = @import("tool_record.zig");
const toolchain = @import("toolchain.zig");
const Zcu = @import("Zcu.zig");

/// The target as the cache keys it, salting the store seed and so the
/// compilation and donor keys. Instrumented atoms (`-ffuzz`) differ from
/// plain ones, and no node key holds a module's flag, so each set of
/// modules that fuzz gets store entries of its own: `+fuzz`, then each
/// module whose flag differs from the root module's, as `+name` or
/// `-name` (`-root` if the root module does not fuzz).
/// Error tracing off in the root module (`-fno-error-tracing`,
/// ReleaseSafe's default) likewise, as `=notrace`; and each module whose
/// `-O`, `-ferror-tracing`, `-fvalgrind` or `-fstrip` differs from the root
/// module's, and so has a builtin of its own that no node key names, as
/// `=<name>:<mode>` with `t` or `n` for tracing, `v` or `n` for Valgrind
/// and `s` or `n` for strip. ('=' is in no module's name.)
/// Atoms inlined other than by default (`inlining`) get entries of their
/// own too, as `+inline<budget>` and `s` for the safe variant, and
/// atoms with every check kept (`BS_PROVE=off`) as `+noprove`, those of
/// builds that accept checks that always fail (`BS_FAILS=off`), which a
/// build that rejects them must not reuse, as `+nofails`, and
/// without memory forwarding (`BS_FORWARD=off`) as `+noforward`. A CPU
/// other than the target's default (`-mcpu`), which changes builtin and the code
/// generated for every function, follows the target as `@<model>` and its
/// feature words (`cpu.cacheName`), and the host's CPU, whose features inline
/// assembly may use, as `~` and its feature words. A backend other than upstream's Debug
/// default for the target (`Options.zigBackend`: `-fno-llvm` on aarch64),
/// which changes what Sema accepts (tail calls) and how
/// memory builtins are lowered, follows as `=<backend>`, and modules with
/// `-fno-builtin` as `=nobuiltin` (the root) and `=<name>:[no]builtin`.
fn cacheTarget(arena: Allocator, opts: *const options.Options, env: *const std.process.Environ.Map) ![]const u8 {
    const inl = inlining(env);
    const cpu_name = try cpu_mod.cacheName(arena, opts.cpu, cpu_mod.targetDefault(opts.bs_target.arch(), opts.bs_target == .aarch64_macos));
    const backend = opts.zigBackend();
    var s: std.ArrayList(u8) = .empty;
    try s.appendSlice(arena, opts.bs_target.name());
    try s.appendSlice(arena, cpu_name);
    if (opts.host_cpu) |host| {
        try s.append(arena, '~');
        for (host.features.ints) |w| try s.print(arena, ":{x}", .{w});
    }
    if (opts.fuzz) {
        try s.appendSlice(arena, "+fuzz");
        if (!opts.root_fuzz) try s.appendSlice(arena, "-root");
        for (opts.modules) |m| {
            if (m.fuzz.? != opts.root_fuzz) try s.print(arena, "{c}{s}", .{ @as(u8, if (m.fuzz.?) '+' else '-'), m.name });
        }
    }
    if (!opts.error_tracing) try s.appendSlice(arena, "=notrace");
    if (backend != opts.bs_target.backend(false)) try s.print(arena, "={t}", .{backend});
    for (opts.modules) |m| {
        if (sharesBuiltin(opts, m)) continue;
        try s.print(arena, "={s}:{t}{c}{c}{c}", .{ m.name, m.optimize.?, "nt"[@intFromBool(m.error_tracing.?)], "nv"[@intFromBool(m.valgrind.?)], "ns"[@intFromBool(m.strip.?)] });
    }
    if (opts.no_builtin) try s.appendSlice(arena, "=nobuiltin");
    for (opts.modules) |m| if (m.no_builtin.? != opts.no_builtin) try s.print(arena, "={s}:{s}", .{ m.name, if (m.no_builtin.?) "nobuiltin" else "builtin" });
    if (inl.budget != inline_ir.budget or inl.safe) try s.print(arena, "+inline{d}{s}", .{ inl.budget, if (inl.safe) "s" else "" });
    if (!proving(env, "BS_PROVE")) try s.appendSlice(arena, "+noprove");
    if (!proving(env, "BS_FAILS")) try s.appendSlice(arena, "+nofails");
    if (!forwarding(env)) try s.appendSlice(arena, "+noforward");
    return s.items;
}

/// Hashes the options that decide what analysis and CodeGen make while
/// nothing records that they did, which a donor must share
/// (`Incremental.donorKey`). An option not placed here does not compile.
/// `main_is_std` is whether std itself is the main module. In a build,
/// `@import("root")` then names std. In a test, only the module under test
/// has tests among its roots, so that decides which of std's containers
/// have effects (`Sema.noteEffects`), and a donor's unit that
/// evaluated one without them has no `effects` reference to its namespace,
/// through which the recorded graph reaches the container's tests.
fn donorOptions(opts: *const options.Options, main_is_std: bool) u64 {
    @setEvalBranchQuota(10_000);
    const Field = std.meta.FieldEnum(options.Options);
    var h: std.hash.Wyhash = .init(@intFromBool(main_is_std));
    inline for (@typeInfo(options.Options).@"struct".field_names) |name| {
        const value = @field(opts, name);
        switch (@field(Field, name)) {
            // Whether declarations are threadlocal, which tests there are,
            // the entry point, which Emit resolves once, and which
            // libraries an `extern` may name. `@src()` and messages show
            // the root module's name.
            .single_threaded,
            .test_filters,
            .entry,
            .link_libc,
            .link_libcpp,
            .link_libunwind,
            .musl,
            .root_name,
            => std.hash.autoHashStrat(&h, value, .DeepRecursive),
            // CodeGen imports what glibc defines (`Emit.exportTarget`).
            .glibc_version => if (opts.link_libc) std.hash.autoHashStrat(&h, value, .DeepRecursive),
            // An object imports what it does not define, compiler_rt's
            // functions too.
            .command => h.update(&.{@intFromBool(value.isObj() or value == .build_lib)}),
            // Whether Sema adds safety checks.
            .optimize => h.update(&.{@intFromBool(Frontend.safeMode(value))}),
            // Another std for the whole compilation (`Frontend.init`).
            .modules => for (value) |m| if (std.mem.eql(u8, m.name, "std")) h.update(m.path),
            // The store seed has them (`cacheTarget`).
            .bs_target, .cpu, .host_cpu, .fuzz, .root_fuzz, .error_tracing, .no_builtin, .use_llvm => {},
            // `donorKey` has the directory they name.
            .zig_lib_dir => {},
            // Only builtin, or which files there are and what they are
            // named: a donor's inputs.
            .root_src_path,
            .root_dir,
            .root_deps,
            .test_runner,
            .target,
            .linux,
            .native_os,
            .macos_version,
            .strip,
            .valgrind,
            .unwind_tables,
            .c_root,
            .sanitize_c_full,
            => {},
            // Such builds do not use the cache (`Job.cacheable`).
            .dump_ir, .pic, .pie, .dynamic, .c_only => {},
            // Upstream zig compiles it (`Options.handOff`).
            .sanitize_thread => {},
            // Only the link, C, or what is done with the output.
            .codegen,
            .args,
            .name,
            .emit_bin,
            .emit_docs,
            .show_builtin,
            .cache_dir,
            .global_cache_dir,
            .build_root,
            .run_args,
            .test_no_exec,
            .error_format,
            .stack_size,
            .max_page_size,
            .header_pad,
            .macos_sdk,
            .exe_dynamic,
            .rdynamic,
            .allow_shlib_undefined,
            .link_inputs,
            .shared_libs,
            .shared_names,
            .runpath,
            .lib_dirs,
            .framework_dirs,
            .version_script,
            .allow_undefined_version,
            .force_undefined,
            .c_sources,
            .objects_only,
            .c_global_cc_argv,
            .c_native_includes,
            .c_pie,
            .function_sections,
            .data_sections,
            .verbose_cc,
            .soname,
            .install_name,
            .version,
            .listen,
            .reference_trace,
            .unsupported,
            .link_error,
            => {},
        }
    }
    return h.final();
}

/// Whether module `m` has the root module's builtin: its `-O`,
/// `-ferror-tracing`, `-fvalgrind` and `-fstrip` are the root module's.
fn sharesBuiltin(opts: *const options.Options, m: Frontend.ModuleArg) bool {
    return m.optimize.? == opts.optimize and m.error_tracing.? == opts.error_tracing and m.valgrind.? == opts.valgrind and m.strip.? == opts.strip;
}

/// Whether environment variable `name` leaves a part of "Proving checks"
/// (docs/slop/architecture.md) on: `BS_PROVE=off` keeps every check, and
/// `BS_FAILS=off` lets code compile whose checks always fail.
fn proving(env: *const std.process.Environ.Map, name: []const u8) bool {
    const v = env.get(name) orelse return true;
    if (std.mem.eql(u8, v, "off")) return false;
    if (std.mem.eql(u8, v, "on")) return true;
    diag.fatal("invalid {s} '{s}': expected 'on' or 'off'", .{ name, v });
}

/// Whether copies and loads are forwarded through memory
/// (docs/slop/architecture.md, "Forwarding"): `BS_FORWARD=off` keeps them.
fn forwarding(env: *const std.process.Environ.Map) bool {
    const v = env.get("BS_FORWARD") orelse return true;
    if (std.mem.eql(u8, v, "off")) return false;
    if (std.mem.eql(u8, v, "on")) return true;
    diag.fatal("invalid BS_FORWARD '{s}': expected 'on' or 'off'", .{v});
}

/// How calls are inlined (docs/slop/architecture.md, "Inlining within a
/// budget"): `BS_INLINE=<budget>` sets the budget, 0 turns inlining off,
/// and `BS_INLINE_SAFE=1` inlines only callees that cannot panic.
fn inlining(env: *const std.process.Environ.Map) struct { budget: u32, safe: bool } {
    const budget = if (env.get("BS_INLINE")) |v| std.fmt.parseInt(u32, v, 10) catch diag.fatal("invalid BS_INLINE '{s}': expected a number", .{v}) else inline_ir.budget;
    return .{ .budget = budget, .safe = env.get("BS_INLINE_SAFE") != null };
}

/// What one compilation needs besides its output path, resolved from the
/// options.
pub const Job = struct {
    opts: options.Options,
    zig_lib_dir: []const u8,
    cache_dirs: Frontend.CacheDirs,
    builtin_dir: []const u8,
    /// The fuzzer's `builtin` (`-ffuzz` on an executable), else null.
    fuzzer_builtin_dir: ?[]const u8,
    /// The target as the cache keys it (`cacheTarget`).
    cache_target: []const u8,
    /// The command line that keys the compilation in the cache.
    compile_args: []const []const u8,
    /// `opts.link_inputs`, absolute (`Incremental.link_objects`).
    link_objects: []const []const u8,
    /// `opts.shared_libs`, absolute (`Incremental.link_shared`).
    link_shared: []const []const u8,
    stem: []const u8,
    run_test: bool,
    /// A `check` step (`-fno-emit-bin` under `--listen=-`) of a program:
    /// only its errors matter. The cache keeps it as an object, which may
    /// leave symbols undefined, and nothing links it.
    check: bool,
    environ_map: *std.process.Environ.Map,
    full_args: []const []const u8,
    io: Io,
    gpa: Allocator,

    pub fn init(init_: std.process.Init, args: []const []const u8, opts: options.Options) !Job {
        const arena = init_.arena.allocator();
        const command = opts.command;
        const cache_dirs = Frontend.resolveCacheDirs(arena, init_.io, init_.environ_map, .{
            .local = opts.cache_dir,
            .global = opts.global_cache_dir,
            .local_is_global = command == .run,
        });
        const zig_lib_dir = try toolchain.libDir(arena, init_.io, init_.environ_map, cache_dirs.global, opts.zig_lib_dir);
        const is_test = command.isTest();
        const builtin_opts: Builtin.Options = .{
            .output_mode = switch (command) {
                .build_obj, .test_obj => .Obj,
                .build_lib => .Lib,
                // Without a libc, std's code for an executable exports
                // `__tls_get_addr`, which the objects this one is linked
                // from may too. Upstream's runtimes are objects as well.
                else => if (opts.c_root and !opts.link_libc) .Obj else .Exe,
            },
            .is_test = is_test,
            .single_threaded = opts.single_threaded,
            .unwind_tables = opts.unwind_tables,
            .fuzz = opts.root_fuzz,
            .optimize = opts.optimize,
            .zig_backend = opts.zigBackend(),
            .error_tracing = opts.error_tracing,
            .valgrind = opts.valgrind,
            .strip = opts.strip,
            .start_code = !opts.show_builtin,
            .pic = opts.pic,
            .pie = opts.pie,
            .dynamic = opts.dynamic,
            .glibc = if (opts.link_libc) opts.glibc_version else null,
            .musl = opts.musl,
            .linux = opts.linux,
            .macos = opts.macos_version,
            .link_libcpp = opts.link_libcpp,
            .cpu = opts.cpu,
            .target = opts.bs_target,
        };
        const builtin_dir = try Builtin.writeToCache(arena, init_.io, try Io.Dir.path.join(arena, &.{ cache_dirs.global, "bs" }), builtin_opts);
        // A module whose `-O`, `-ferror-tracing`, `-fvalgrind` or `-fstrip`
        // differs from the root module's gets a builtin of its own, as upstream's.
        const modules = try arena.dupe(Frontend.ModuleArg, opts.modules);
        for (modules) |*m| {
            if (sharesBuiltin(&opts, m.*)) continue;
            var o = builtin_opts;
            o.optimize, o.error_tracing, o.valgrind, o.strip = .{ m.optimize.?, m.error_tracing.?, m.valgrind.?, m.strip.? };
            o.start_code = false;
            m.builtin_dir = try Builtin.writeToCache(arena, init_.io, try Io.Dir.path.join(arena, &.{ cache_dirs.global, "bs" }), o);
        }
        var job_opts = opts;
        job_opts.modules = modules;
        if (opts.bs_target == .aarch64_macos) job_opts.macos_sdk = try CSource.darwinSdkVersion(arena, init_.io, init_.environ_map, cache_dirs.global, zig_lib_dir, opts.native_os);
        // An executable or test that fuzzes links the fuzzer, whose
        // module family has a builtin of its own, as upstream's separate
        // compilation of it (a static library) does. A program other
        // than the test runner provides the `runner_*` functions the
        // fuzzer calls back itself (upstream's test/standalone/libfuzzer).
        const fuzzer_builtin_dir: ?[]const u8 = if (opts.fuzz and (is_test or command == .build_exe or command == .run))
            try Builtin.writeToCache(arena, init_.io, try Io.Dir.path.join(arena, &.{ cache_dirs.global, "bs" }), .{
                .output_mode = .Lib,
                .is_test = false,
                .single_threaded = opts.single_threaded,
                .unwind_tables = opts.unwind_tables,
                // Upstream builds it in ReleaseFast (`compilerRtOptMode`).
                .optimize = .fast,
                .error_tracing = false,
                .valgrind = false,
                .cpu = opts.cpu,
                .linux = opts.linux,
                .target = opts.bs_target,
            })
        else
            null;
        // `--listen=-` does not change what is built, so it is not part
        // of the compilation's key (nor of its output's digest).
        var compile_args: std.ArrayList([]const u8) = .empty;
        try compile_args.append(arena, args[1]);
        for (opts.args) |a| {
            if (!std.mem.eql(u8, a, "--listen=-")) try compile_args.append(arena, a);
        }
        // The glibc version a -lc build links, which the arguments do not
        // spell for the native target. Keys only: `full_args` stay as given.
        if (opts.link_libc and !opts.musl) try compile_args.append(arena, try arena.print("--bs-glibc={f}", .{opts.glibc_version.?}));
        // What this system decides of a native OS, which builtin states.
        if (opts.native_os) if (opts.linux) |t| {
            const v = t.os.version_range.linux;
            try compile_args.append(arena, try arena.print("--bs-native={t},{f},{f},{f},{s}", .{ t.abi, v.range.min, v.range.max, v.glibc, t.dynamic_linker.get() orelse "" }));
        } else if (opts.bs_target == .aarch64_macos) {
            try compile_args.append(arena, try arena.print("--bs-native=macos,{f},{f},{?f}", .{ opts.macos_version.min, opts.macos_version.max, job_opts.macos_sdk }));
        };
        // The SDK version an aarch64-macos link writes (LC_BUILD_VERSION),
        // which a target named on the command line leaves to the SDK found.
        if (!opts.native_os and opts.bs_target == .aarch64_macos) try compile_args.append(arena, try arena.print("--bs-macos-sdk={?f}", .{job_opts.macos_sdk}));
        // The files the object and library arguments name, which `-l`
        // finds in the `-L` directories: the cache's link-only inputs,
        // objects and archives, then shared libraries.
        const link_objects = try arena.alloc([]const u8, opts.link_inputs.len);
        const link_shared = try arena.alloc([]const u8, opts.shared_libs.len);
        if (link_objects.len + link_shared.len != 0) {
            const cwd = try std.process.currentPathAlloc(init_.io, arena);
            for ([_][]const []const u8{ opts.link_inputs, opts.shared_libs }, [_][][]const u8{ link_objects, link_shared }) |paths, absolute| {
                for (absolute, paths) |*abs, path| {
                    abs.* = try Io.Dir.path.resolveAlloc(arena, &.{ cwd, path });
                    try compile_args.append(arena, try arena.print("--bs-link-input={s}", .{abs.*}));
                }
            }
        }
        return .{
            .opts = job_opts,
            .zig_lib_dir = zig_lib_dir,
            .cache_dirs = cache_dirs,
            .builtin_dir = builtin_dir,
            .fuzzer_builtin_dir = fuzzer_builtin_dir,
            .cache_target = try cacheTarget(arena, &opts, init_.environ_map),
            .compile_args = compile_args.items,
            .link_objects = link_objects,
            .link_shared = link_shared,
            .stem = opts.name orelse opts.root_name,
            .check = opts.listen and opts.emit_bin == .none and !command.isObj() and command != .build_lib,
            .run_test = command == .@"test" and !opts.test_no_exec and !opts.listen and opts.emit_bin != .none,
            .environ_map = init_.environ_map,
            .full_args = args,
            .io = init_.io,
            .gpa = init_.gpa,
        };
    }

    pub fn bsLocal(job: *const Job, arena: Allocator) []const u8 {
        return Io.Dir.path.join(arena, &.{ job.cache_dirs.local, "bs" }) catch diag.fatal("out of memory", .{});
    }

    /// Whether a build with an output can use the on-disk cache.
    pub fn cacheable(job: *const Job) bool {
        // The manifest records no position-independent output, and no such
        // atom reaches the store (docs/slop/architecture.md,
        // "Position-independent code and shared libraries"); -fPIE and
        // -dynamic imply -fPIC (and -lc on objects and libraries). A library of C only has no Zig to cache; its
        // objects have their records.
        // On aarch64-macos only executables (`Incremental.macos`): its
        // objects and static libraries keep the inputs record.
        const os_ok = switch (job.opts.bs_target.os()) {
            .linux => true,
            .macos => !job.opts.command.isObj() and job.opts.command != .build_lib,
            else => false,
        };
        return !job.opts.dump_ir and !job.opts.pic and !job.opts.c_only and os_ok and
            !std.mem.eql(u8, job.environ_map.get("BS_CACHE") orelse "", "off");
    }

    /// Opens the on-disk cache for a build into `out_path`: a build whose
    /// inputs did not change relinks the last build's Atoms and skips
    /// everything else.
    pub fn openCache(job: *const Job, out_path: ?[]const u8) ?Incremental {
        const env = job.environ_map;
        if (out_path == null or !job.cacheable()) return null;
        const main_is_std = Frontend.mainIsStd(job.gpa, job.zig_lib_dir, job.opts.root_src_path) catch diag.fatal("out of memory", .{});
        // A cache that cannot be opened (a full disk, say) costs reuse, not the build.
        var i = Incremental.open(job.gpa, job.io, job.cache_dirs, job.compile_args, job.zig_lib_dir, donorOptions(&job.opts, main_is_std), job.cache_target, env.get("BS_CACHE_TIMING") != null) catch |err| {
            std.log.warn("unable to use the cache: {t}", .{err});
            return null;
        };
        i.check = env.get("BS_CACHE_CHECK") != null;
        i.donors = !std.mem.eql(u8, env.get("BS_CACHE_DONOR") orelse "", "off");
        i.stack_size = job.opts.stack_size;
        i.max_page_size = job.opts.max_page_size;
        i.header_pad = job.opts.header_pad;
        i.strip = job.opts.strip;
        i.entry_name = job.opts.entry;
        if (job.check) {
            i.output = .obj;
            return i;
        }
        i.link_objects = job.link_objects;
        i.link_shared = job.link_shared;
        i.link_shared_names = job.opts.shared_names;
        i.lld = job.opts.c_root;
        i.rdynamic = job.opts.rdynamic;
        i.force_undefined = job.opts.force_undefined;
        i.libc_first = job.opts.c_root;
        if (job.opts.link_libc and !job.opts.pic) {
            i.glibc_version = job.opts.glibc_version;
            i.glibc_lib_dir = job.zig_lib_dir;
            i.runpath = job.opts.runpath;
        }
        if (job.opts.bs_target == .aarch64_macos) {
            i.macos = .{ .min = job.opts.macos_version.min, .sdk = job.opts.macos_sdk, .allow_undefined = job.opts.allow_shlib_undefined };
            i.runpath = job.opts.runpath;
            i.macho_libs_loader = .{ .ctx = job, .load = loadJobMachoLibs };
        }
        i.output = switch (job.opts.command) {
            .build_obj, .test_obj => .obj,
            .build_lib => .lib,
            else => .exe,
        };
        i.archive_stem = Io.Dir.path.stem(job.opts.root_src_path);
        // `bs run`'s program counts as used when it runs, as does the test
        // binary `bs test --test-no-exec` leaves in the cache
        // (`renew_output`); other outputs keep the stat the last link left,
        // so that the next build can skip the link.
        i.renew_output = job.opts.command == .run or (job.opts.command == .@"test" and job.opts.emit_bin == .default and !job.opts.listen);
        if (env.get("BS_CACHE_VERIFY")) |v| {
            i.verify = if (std.mem.eql(u8, v, "full")) .full else .replay;
            i.verify_argv = job.full_args;
            i.verify_environ = env;
        }
        if (env.get("BS_CACHE_MAX_SIZE")) |v| {
            i.max_bytes = cache.parseSize(v) orelse diag.fatal("invalid BS_CACHE_MAX_SIZE '{s}': expected bytes, or a number and K, M, G, or T", .{v});
        }
        return i;
    }
};

pub const Outcome = union(enum) {
    /// `cache_hit`: the inputs had not changed and the output was relinked
    /// from the cache. `at_alt`: the build wrote `alt_path`, not `out_path`.
    ok: struct { cache_hit: bool, at_alt: bool = false },
    errors: []const diag.Diagnostic,
};

/// Compiles `job` into `out_path` (nothing for null), with `inc` as the
/// cache. `inputs`, if given, gets every source file the build read, as
/// absolute paths separated by zero bytes. With `alt_path`, a build that
/// cannot leave `out_path` as it is writes its output there instead
/// (`serve`).
pub fn compile(init: std.process.Init, job: *const Job, inc_opt: ?*Incremental, out_path: ?[]const u8, alt_path: ?[]const u8, prog: std.Progress.Node, inputs: ?*std.ArrayList(u8)) !Outcome {
    const outcome = try compileJob(init, job, inc_opt, out_path, alt_path, prog, inputs);
    if (outcome == .errors and outcome.errors.len != 0) return .{ .errors = try noteMinimum(init.arena.allocator(), init.io, job, outcome.errors) };
    return outcome;
}

/// `diags` with `minimum_zig.note` on the first error that is not a lint
/// finding.
fn noteMinimum(arena: Allocator, io: Io, job: *const Job, diags: []const diag.Diagnostic) ![]const diag.Diagnostic {
    const i = for (diags, 0..) |d, i| switch (d.code) {
        .style, .deprecated, .@"lint-config" => {},
        else => break i,
    } else return diags;
    if (job.opts.root_src_path.len == 0) return diags;
    const note = try minimum_zig.note(arena, io, try .init(arena, io, job.zig_lib_dir), job.opts.root_src_path) orelse return diags;
    const out = try arena.dupe(diag.Diagnostic, diags);
    out[i].notes = try std.mem.concat(arena, diag.Note, &.{ out[i].notes, &.{note} });
    return out;
}

fn compileJob(init: std.process.Init, job: *const Job, inc_opt: ?*Incremental, out_path: ?[]const u8, alt_path: ?[]const u8, prog: std.Progress.Node, inputs: ?*std.ArrayList(u8)) !Outcome {
    // A build the cache cannot take (position-independent outputs, and
    // every aarch64-macos build) answers a build of the same compilation
    // that changed nothing from its inputs record, unless asked to check
    // itself (`BS_CACHE_VERIFY`), which takes a build.
    var rec: ?InputsRecord = if (inc_opt == null and out_path != null and !job.cacheable() and !job.opts.c_only and !job.opts.dump_ir and
        !std.mem.eql(u8, job.environ_map.get("BS_CACHE") orelse "", "off")) InputsRecord.open(init.arena.allocator(), job) else null;
    defer if (rec) |*r| r.close(init.io);
    // A link replaces what is there, so with `-femit-bin=/dev/null` root would
    // lose the device.
    if (out_path) |path| if (Io.Dir.cwd().statFile(init.io, path, .{})) |st| {
        if (st.kind != .file) return .{ .errors = try dupeDiagnostics(init.arena.allocator(), &.{.{
            .code = .@"link-failed",
            .loc = null,
            .msg = try init.arena.allocator().print("unable to write '{s}': it is not a regular file", .{path}),
            .hint = if (st.kind == .directory) null else "to compile without an output, pass -fno-emit-bin",
        }}) };
    } else |_| {};
    // Under the lock, without which maintenance deletes them.
    if (job.opts.listen and job.opts.emit_bin != .path) for ([_]?[]const u8{ out_path, alt_path }) |path|
        if (path) |p| try Io.Dir.cwd().createDirPath(init.io, Io.Dir.path.dirname(p).?);
    // ziglint's rules are compile errors in the files the project's lint
    // config covers. A build whose config is not the last successful
    // build's builds (`LintState`).
    const lint_cfg: ?*const LintConfig = switch (try findLintConfig(init, job)) {
        .none => null,
        .ok => |c| c,
        .err => |d| return .{ .errors = try dupeDiagnostics(init.arena.allocator(), &.{d}) },
    };
    var lint_state: LintState = .of(lint_cfg);
    if (inputs) |list| {
        if (lint_cfg) |cfg| try appendInput(init.arena.allocator(), list, cfg.path);
        for (try InputsRecord.linkInputs(init.arena.allocator(), job)) |path| try appendInput(init.arena.allocator(), list, path);
    }
    if (inc_opt) |i| {
        try lint_state.load(init.arena.allocator(), init.io, i.dir);
        i.lint_changed = !lint_state.same;
    }
    if (rec) |*r| {
        try lint_state.load(init.arena.allocator(), init.io, r.dir);
        if (!lint_state.same) r.forget(init.io);
    }
    if (rec) |*r| {
        // As `Incremental.renew_output`.
        const renew = job.opts.command == .run or (job.opts.command == .@"test" and job.opts.emit_bin == .default and !job.opts.listen);
        if (job.environ_map.get("BS_CACHE_VERIFY") == null and try r.unchanged(init.arena.allocator(), init.io, job, out_path.?, renew, inputs)) return .{ .ok = .{ .cache_hit = true } };
        r.forget(init.io);
        try r.hashLinkInputs(init.arena.allocator(), init.io, job);
    }
    const n_inputs = if (inputs) |list| list.items.len else 0;
    // A lazy edit build whose changes the cache cannot record builds again
    // eagerly (`Incremental.finishLazy`).
    var replay_mode: Incremental.ReplayMode = .parse(init.environ_map.get("BS_CACHE_REPLAY") orelse "");
    // A build whose analysis read a type name that then changed builds
    // again with the first attempt's final names (`Zcu.finalizeNames`).
    var pins: ?*const Zcu.NamePins = null;
    // A build whose analysis found that the program defines other memory
    // functions than predicted builds again with those (`Emit.own_mem`).
    var own_mem: ?Emit.OwnMem = null;
    // C sources compile while the build analyzes, once for every attempt.
    const c_batch: ?*CSource.Batch = if (job.opts.c_sources.len != 0 or linksRuntime(&job.opts) or libcNonshared(&job.opts) or linksMusl(&job.opts)) try startC(init, job) else null;
    defer if (c_batch) |b| CSource.destroy(b);
    if (job.opts.c_only) return compileCOnly(init, job, c_batch, out_path, alt_path, inputs);
    // The C objects are link-only inputs of the cache, after the object
    // and archive arguments, as `ElfInput` takes them.
    if (c_batch) |b| if (inc_opt) |i| if (!job.check) {
        i.link_objects = try std.mem.concat(init.arena.allocator(), []const u8, &.{ job.link_objects, try CSource.objectPaths(b, init.arena.allocator()) });
        i.link_runtime_from = job.link_objects.len;
        i.link_archives_from = i.link_objects.len - b.archives.len;
    };
    const rt_code: ?RtCode = if (out_path != null and !job.check) try .init(init.arena.allocator(), init.io, job) else null;
    if (inc_opt) |i| i.rt_code = if (rt_code) |*r| r else null;
    defer if (inc_opt) |i| {
        i.rt_code = null;
    };
    var attempt: Io.Timestamp = .now(init.io, .awake);
    while (true) return compileReplaying(init, job, if (rt_code) |*r| r else null, inc_opt, if (rec) |*r| r else null, out_path, alt_path, prog, inputs, replay_mode, &pins, &own_mem, c_batch, lint_cfg, &lint_state) catch |err| {
        if (err == error.LinkFailed) return .{ .errors = try dupeDiagnostics(init.arena.allocator(), &.{.{ .code = .@"link-failed", .loc = null, .msg = inc_opt.?.link_error.? }}) };
        replay_mode = replay_mode.retry(err) orelse return err;
        if (inputs) |list| list.shrinkRetainingCapacity(n_inputs);
        if (err == error.NamesFullBuild) if (inc_opt) |i| i.endReplay();
        // `Stages` times only the attempt that succeeds.
        const now: Io.Timestamp = .now(init.io, .awake);
        if (init.environ_map.get("BS_TIMING") != null) print("bs: {d:.1} ms in a discarded build: {t}\n", .{ @as(f64, @floatFromInt(attempt.durationTo(now).nanoseconds)) / 1e6, err });
        attempt = now;
        continue;
    };
}

test "edit retries preserve the strongest replay restriction so far" {
    const ReplayMode = Incremental.ReplayMode;
    const lazy: ReplayMode = .parse("");
    const eager: ReplayMode = .parse("eager");
    const off: ReplayMode = .parse("off");
    try testing.expectEqual(.lazy, lazy);
    try testing.expectEqual(.eager, lazy.retry(error.LazyFallback).?);
    try testing.expectEqual(.off, lazy.retry(error.NamesFullBuild).?);
    try testing.expectEqual(.off, eager.retry(error.NamesFullBuild).?);
    try testing.expectEqual(null, eager.retry(error.LazyFallback));
    try testing.expectEqual(null, off.retry(error.LazyFallback));
    try testing.expectEqual(.eager, lazy.retry(error.ErrorsRerun).?.retry(error.LazyFallback).?);
    try testing.expectEqual(.off, eager.retry(error.ErrorsRerun).?);
    try testing.expectEqual(null, off.retry(error.NamesFullBuild));
    for ([_]ReplayMode{ lazy, eager, off }) |mode| {
        try testing.expectEqual(mode, mode.retry(error.NamesRerun).?);
        try testing.expectEqual(mode, mode.retry(error.OwnMemRerun).?);
        try testing.expectEqual(null, mode.retry(error.OutOfMemory));
    }
}

/// The no-change skip of a build the cache cannot take (`Job.cacheable`):
/// -fPIC (also implied by -fPIE, -dynamic, and -lc on libraries), which the
/// numbered link cannot lay out, and every aarch64-macos build, whose
/// Mach-O relink the manifest cannot describe yet. After a successful build,
/// `<compilation dir>/inputs` records every file the build read, its link
/// inputs and its output, each with its stat and content hash; a build of
/// the same compilation (`Incremental.compilationKey`) that finds them
/// unchanged answers from it without compiling, as upstream's cache hit.
/// The record keeps no Atoms: nothing of such a build reaches the store,
/// donors or replay.
const InputsRecord = struct {
    dir: Io.Dir,
    lock: Io.File,
    /// Before the build read anything (see `racy`).
    start: Io.Timestamp,
    /// The contents of `linkInputs` before the link read them
    /// (`hashLinkInputs`); null if one could not be read. In `zig build`,
    /// they are often other steps' outputs of moments ago, too new to
    /// hash once the build is done.
    link_hashes: ?[]const Frontend.Hash = null,

    /// A file, and the hash of what the build read of it.
    const Source = struct { path: []const u8, hash: Frontend.Hash };

    const file_name = "inputs";
    const magic = "bsinp4\n";
    /// One input, followed by its path.
    const Entry = extern struct { inode: u64, size: u64, ctime: i64, hash: Frontend.Hash, path_len: u64 };
    /// The output, followed by its path.
    const Output = extern struct { inode: u64, size: u64, ctime: i64, path_len: u64 };
    /// The ctime of an input whose stat proves nothing: it changed so
    /// close to the build's start that an edit in the same timestamp tick
    /// could follow the read. The next check hashes it.
    const racy_ctime = std.math.minInt(i64);
    /// The ctime of a file that must not exist (`ToolRecord.missing_mark`,
    /// which its path keeps).
    const missing_ctime = racy_ctime + 1;

    fn racy(r: *const InputsRecord, stat: Io.File.Stat) bool {
        return stat.ctime.toNanoseconds() >= r.start.toNanoseconds() - 2 * std.time.ns_per_s;
    }

    /// Opens the compilation's directory under its lock, which is held until
    /// `close`, as `Incremental.open`. Null if it cannot: the build then
    /// builds, as without a record.
    fn open(arena: Allocator, job: *const Job) ?InputsRecord {
        const io = job.io;
        const start = Io.Clock.real.now(io);
        _, const key = Incremental.compilationKey(arena, io, job.compile_args, job.zig_lib_dir, job.cache_target) catch return null;
        const local = Io.Dir.cwd().createDirPathOpen(io, job.cache_dirs.local, .{}) catch return null;
        defer local.close(io);
        const dir, const lock = cache.lockCompilation(io, local, key) catch return null;
        return .{ .dir = dir, .lock = lock, .start = start };
    }

    /// The files the build links but does not compile, in record order.
    fn linkInputs(arena: Allocator, job: *const Job) ![]const []const u8 {
        const script: []const []const u8 = if (job.opts.version_script) |p| &.{p} else &.{};
        return std.mem.concat(arena, []const u8, &.{ job.link_objects, job.link_shared, script });
    }

    /// Hashes `linkInputs` for `write`, before the build reads them: a
    /// file that changes after this has other contents than the record's
    /// at the next check, which builds then.
    fn hashLinkInputs(r: *InputsRecord, arena: Allocator, io: Io, job: *const Job) !void {
        const paths = try linkInputs(arena, job);
        const hashes = try arena.alloc(Frontend.Hash, paths.len);
        for (paths, hashes) |path, *h| {
            const src = Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch |err| switch (err) {
                error.OutOfMemory => |e| return e,
                else => return,
            };
            defer arena.free(src);
            h.* = Frontend.hashSource(src);
        }
        r.link_hashes = hashes;
    }

    fn close(r: *InputsRecord, io: Io) void {
        r.lock.close(io);
        r.dir.close(io);
    }

    /// Deletes the record before the build writes its output, so that a
    /// build that fails halfway leaves none that matches.
    fn forget(r: *InputsRecord, io: Io) void {
        r.dir.deleteFile(io, file_name) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
    }

    /// Whether the record matches: every input has its recorded contents
    /// and `out_path` its recorded stat. Then appends the inputs
    /// to `inputs`, and with `renew` (`bs run`'s program and `bs test`'s
    /// binary in the cache, trimmed by mtime) renews the output's mtime.
    fn unchanged(r: *InputsRecord, arena: Allocator, io: Io, job: *const Job, out_path: []const u8, renew: bool, inputs: ?*std.ArrayList(u8)) !bool {
        const cwd = Io.Dir.cwd();
        const bytes = r.dir.readFileAlloc(io, file_name, arena, .unlimited) catch return false;
        if (!std.mem.startsWith(u8, bytes, magic)) return false;
        var pos: usize = magic.len;
        var dirty = false;
        const n_reported = if (inputs) |list| list.items.len else 0;
        errdefer if (inputs) |list| list.shrinkRetainingCapacity(n_reported);
        while (true) {
            if (bytes.len - pos < @sizeOf(Entry)) return false;
            var e = std.mem.bytesToValue(Entry, bytes[pos..][0..@sizeOf(Entry)]);
            // An entry with an empty path ends the inputs.
            if (e.path_len == 0) break;
            if (bytes.len - pos - @sizeOf(Entry) < e.path_len) return false;
            const path = bytes[pos + @sizeOf(Entry) ..][0..e.path_len];
            if (e.ctime == missing_ctime) {
                if (cwd.statFile(io, path[1..], .{})) |_| return false else |_| {}
                if (inputs) |list| try appendInput(arena, list, path);
                pos += @sizeOf(Entry) + e.path_len;
                continue;
            }
            const stat = cwd.statFile(io, path, .{}) catch return false;
            if (e.ctime == racy_ctime or stat.inode != e.inode or stat.size != e.size or stat.ctime.toNanoseconds() != e.ctime) {
                const src = cwd.readFileAlloc(io, path, arena, .unlimited) catch return false;
                if (!std.mem.eql(u8, &Frontend.hashSource(src), &e.hash)) return false;
                // The same contents under a new stat: the next check
                // trusts the new one, unless it is still too new.
                e.inode = @intCast(stat.inode);
                e.size = stat.size;
                e.ctime = if (r.racy(stat)) racy_ctime else @intCast(stat.ctime.toNanoseconds());
                @memcpy(bytes[pos..][0..@sizeOf(Entry)], std.mem.asBytes(&e));
                dirty = true;
            }
            if (inputs) |list| try appendInput(arena, list, path);
            pos += @sizeOf(Entry) + e.path_len;
        }
        pos += @sizeOf(Entry);
        if (bytes.len - pos < @sizeOf(Output)) return false;
        var o = std.mem.bytesToValue(Output, bytes[pos..][0..@sizeOf(Output)]);
        if (bytes.len - pos - @sizeOf(Output) != o.path_len or !std.mem.eql(u8, bytes[pos + @sizeOf(Output) ..], out_path)) return false;
        var lock = if (renew) outputLock(io, job, out_path) else null;
        defer if (lock) |*l| l.deinit(io);
        const stat = cwd.statFile(io, out_path, .{}) catch return false;
        if (stat.inode != o.inode or stat.size != o.size or stat.ctime.toNanoseconds() != o.ctime) return false;
        if (renew) {
            cache.setTimestamps(io, cwd, out_path, .{ .access_timestamp = .now, .modify_timestamp = .now }) catch return false;
            const renewed = cwd.statFile(io, out_path, .{}) catch return false;
            o.ctime = @intCast(renewed.ctime.toNanoseconds());
            @memcpy(bytes[pos..][0..@sizeOf(Output)], std.mem.asBytes(&o));
            dirty = true;
        }
        // Best effort: without it, the next check hashes those inputs again.
        if (dirty) cache.writeReplace(io, r.dir, file_name, &.{bytes}) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
        return true;
    }

    /// Records the build that just wrote `out_path` successfully: the Zig
    /// sources `fe` loaded and the files `zcu` embedded, with the contents
    /// the build read; the files the C sources read (`c_inputs`, separated
    /// by zero bytes); and the link inputs. Best effort.
    fn write(r: *const InputsRecord, arena: Allocator, io: Io, job: *const Job, fe: *const Frontend, zcu: *const Zcu, c_inputs: []const u8, out_path: []const u8, out_stat: Io.File.Stat) !void {
        var sources: std.ArrayList(Source) = .empty;
        var path_buf: std.ArrayList(u8) = .empty;
        for (fe.files.items) |*f| {
            try Incremental.inputPath(arena, &path_buf, fe, f.module, f.sub_path);
            try sources.append(arena, .{ .path = try arena.dupe(u8, path_buf.items), .hash = f.content_hash });
        }
        for (zcu.embed_files.values()) |f| {
            try Incremental.inputPath(arena, &path_buf, fe, f.module, f.sub_path);
            try sources.append(arena, .{ .path = try arena.dupe(u8, path_buf.items), .hash = Frontend.hashSource(f.bytes) });
        }
        return r.writeSources(arena, io, job, sources.items, c_inputs, out_path, out_stat);
    }

    /// `write` with the Zig sources and embedded files as `sources`.
    fn writeSources(r: *const InputsRecord, arena: Allocator, io: Io, job: *const Job, sources: []const Source, c_inputs: []const u8, out_path: []const u8, out_stat: Io.File.Stat) !void {
        var buf: std.ArrayList(u8) = .empty;
        try buf.appendSlice(arena, magic);
        for (sources) |s| if (!try r.add(arena, io, &buf, s.path, s.hash)) return;
        // Files the build did not hash itself are hashed now, as upstream's
        // cache hashes a depfile's files after the compile.
        var it = std.mem.splitScalar(u8, c_inputs, 0);
        while (it.next()) |path| if (path.len != 0) {
            if (path[0] == ToolRecord.missing_mark) {
                const e: Entry = .{ .inode = 0, .size = 0, .ctime = missing_ctime, .hash = @splat(0), .path_len = path.len };
                try buf.appendSlice(arena, std.mem.asBytes(&e));
                try buf.appendSlice(arena, path);
            } else if (!try r.addHashed(arena, io, &buf, path)) return;
        };
        const link_hashes = r.link_hashes orelse return;
        const link_inputs = try linkInputs(arena, job);
        for (link_inputs, link_hashes) |path, hash| if (!try r.add(arena, io, &buf, path, hash)) return;
        try buf.appendSlice(arena, std.mem.asBytes(&std.mem.zeroes(Entry)));
        const o: Output = .{ .inode = @intCast(out_stat.inode), .size = out_stat.size, .ctime = @intCast(out_stat.ctime.toNanoseconds()), .path_len = out_path.len };
        try buf.appendSlice(arena, std.mem.asBytes(&o));
        try buf.appendSlice(arena, out_path);
        cache.writeReplace(io, r.dir, file_name, &.{buf.items}) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
    }

    /// Appends the entry of `path` with `hash`, its contents when the build
    /// read it; false if it cannot be stat'ed.
    fn add(r: *const InputsRecord, arena: Allocator, io: Io, buf: *std.ArrayList(u8), path: []const u8, hash: Frontend.Hash) !bool {
        const stat = Io.Dir.cwd().statFile(io, path, .{}) catch return false;
        const e: Entry = .{
            .inode = @intCast(stat.inode),
            .size = stat.size,
            .ctime = if (r.racy(stat)) racy_ctime else @intCast(stat.ctime.toNanoseconds()),
            .hash = hash,
            .path_len = path.len,
        };
        try buf.appendSlice(arena, std.mem.asBytes(&e));
        try buf.appendSlice(arena, path);
        return true;
    }

    /// `add` with the hash of `path`'s contents now. A file too new to
    /// trust, such as a header another step of `zig build` generated
    /// moments before, is recorded as racy and rehashed by the next check,
    /// as upstream's cache does, rather than costing the whole record. One
    /// that may have changed since the build started does cost it: Clang
    /// may have read other contents.
    fn addHashed(r: *const InputsRecord, arena: Allocator, io: Io, buf: *std.ArrayList(u8), path: []const u8) !bool {
        const stat = Io.Dir.cwd().statFile(io, path, .{}) catch return false;
        if (ToolRecord.changedSince(stat, r.start.toNanoseconds())) return false;
        const src = Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch return false;
        return r.add(arena, io, buf, path, Frontend.hashSource(src));
    }
};

/// The turn on `path` of a build without `Incremental`, which takes its own.
fn outputLock(io: Io, job: *const Job, path: []const u8) ?cache.OutputLock {
    const global = Io.Dir.cwd().createDirPathOpen(io, job.cache_dirs.global, .{}) catch return null;
    defer global.close(io);
    return cache.OutputLock.init(io, global, Io.Dir.cwd(), path) catch null;
}

/// A static library of C sources only: their objects in an archive. The
/// archive stays when no source compiled and neither it nor an object
/// changed since it was written (`CSource.archiveStamp`, kept under the
/// compilation's key), as upstream's cache hit: SDL3's is 70 MB.
fn compileCOnly(init: std.process.Init, job: *const Job, batch: ?*CSource.Batch, out_path: ?[]const u8, alt_path: ?[]const u8, inputs: ?*std.ArrayList(u8)) !Outcome {
    const arena = init.arena.allocator();
    const io = init.io;
    // The stamp covers the C objects and the output, not object inputs.
    const stamp_path: ?[]const u8 = if (out_path != null and job.opts.link_inputs.len == 0) path: {
        _, const key = try Incremental.compilationKey(arena, io, job.compile_args, job.zig_lib_dir, "c archive");
        break :path try Io.Dir.path.join(arena, &.{ job.bsLocal(arena), "car", &std.fmt.bytesToHex(@as([16]u8, @bitCast(key)), .lower) });
    } else null;
    // Object inputs alone (no batch) go into the output every build.
    if (batch) |b| if (b.misses == 0) if (stamp_path) |sp| if (try CSource.archiveStamp(b, arena, out_path.?)) |stamp| {
        var buf: [16]u8 = undefined;
        const old = Io.Dir.cwd().readFile(io, sp, &buf) catch "";
        if (old.len == 16 and std.mem.readInt(u128, buf[0..16], .little) == stamp) {
            if (inputs) |list| try appendCInputs(arena, list, try CSource.readInputs(b, arena));
            b.writeSummary();
            return .{ .ok = .{ .cache_hit = true } };
        }
    };
    const c: *const CSource.Batch.Result = if (batch) |b| try b.wait() else &.{ .objects = &.{}, .errors = &.{}, .inputs = "" };
    if (inputs) |list| try appendCInputs(arena, list, c.inputs);
    if (c.errors.len != 0) return .{ .errors = try dupeDiagnostics(arena, c.errors) };
    const bin_path = alt_path orelse out_path orelse return .{ .ok = .{ .cache_hit = false } };
    var lock = outputLock(io, job, bin_path);
    defer if (lock) |*l| l.deinit(io);
    if (job.opts.command.isObj()) {
        if (try writeMerged(init, bin_path, null, job.opts.link_inputs, c.objects, job.opts.bs_target)) |d| return .{ .errors = try dupeDiagnostics(arena, &.{d}) };
    } else if (try writeArchive(init, bin_path, null, job.opts.link_inputs, c.objects, job.opts.bs_target)) |d| return .{ .errors = try dupeDiagnostics(arena, &.{d}) };
    // Best effort: without the stamp, the next build writes the archive.
    const written = if (lock) |l| l.written(io, Io.Dir.cwd(), bin_path) catch null else null;
    if (written != null) if (stamp_path) |sp| if (CSource.archiveStamp(batch.?, arena, bin_path) catch null) |stamp| {
        var bytes: [16]u8 = undefined;
        std.mem.writeInt(u128, &bytes, stamp, .little);
        Io.Dir.cwd().writeFile(io, .{ .sub_path = sp, .data = &bytes, .flags = .{} }) catch |err| switch (err) {
            error.FileNotFound => if (Io.Dir.cwd().createDirPath(io, Io.Dir.path.dirname(sp).?)) |_| {
                Io.Dir.cwd().writeFile(io, .{ .sub_path = sp, .data = &bytes, .flags = .{} }) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
            } else |_| {},
            else => {},
        };
    };
    return .{ .ok = .{ .cache_hit = false, .at_alt = alt_path != null } };
}

fn readInput(init: std.process.Init, path: []const u8) ![]u8 {
    return Io.Dir.cwd().readFileAlloc(init.io, path, init.arena.allocator(), .unlimited) catch |err| switch (err) {
        error.OutOfMemory => |e| e,
        else => diag.fatal("unable to read '{s}': {t}", .{ path, err }),
    };
}

/// Writes the object merging the Zig object `zig_obj` (if any), the object
/// and archive inputs and the C objects, in that order, as upstream's `build-obj`
/// does (link/elf_merge.zig, link/macho_merge.zig; on aarch64-macos a
/// single input is copied as it is, debug info included, as upstream
/// copies it). Returns why it could not, or null.
fn writeMerged(init: std.process.Init, bin_path: []const u8, zig_obj: ?[]const u8, link_inputs: []const []const u8, c_objects: []const CSource.Object, target: InternPool.Target) !?diag.Diagnostic {
    const arena = init.arena.allocator();
    var inputs: std.ArrayList(ElfMerge.Input) = .empty;
    if (zig_obj) |bytes| try inputs.append(arena, .{ .path = bin_path, .bytes = bytes });
    for (link_inputs) |path| try inputs.append(arena, .{ .path = path, .bytes = try readInput(init, path) });
    for (c_objects) |o| try inputs.append(arena, .{ .path = o.path, .bytes = o.bytes });
    if (target == .aarch64_macos and inputs.items.len == 1) {
        Io.Dir.cwd().writeFile(init.io, .{ .sub_path = bin_path, .data = inputs.items[0].bytes }) catch |err| return unwritable(arena, bin_path, err);
        return null;
    }
    var why: []const u8 = "";
    const merged = (if (target == .aarch64_macos)
        MachOMerge.merge(init.gpa, arena, inputs.items, &why)
    else
        ElfMerge.merge(init.gpa, arena, inputs.items, if (target.arch() == .aarch64) .aarch64 else .x86_64, &why)) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        else => return .{ .code = .@"link-failed", .loc = null, .msg = why },
    };
    defer init.gpa.free(merged);
    Io.Dir.cwd().writeFile(init.io, .{ .sub_path = bin_path, .data = merged }) catch |err| return unwritable(arena, bin_path, err);
    return null;
}

/// Writes the static library of the same three, as `writeMerged`; the Zig
/// object's member has the name in `zig_obj`.
fn writeArchive(init: std.process.Init, bin_path: []const u8, zig_obj: ?Archive.Input, link_inputs: []const []const u8, c_objects: []const CSource.Object, target: InternPool.Target) !?diag.Diagnostic {
    const arena = init.arena.allocator();
    var members: std.ArrayList(Archive.Input) = .empty;
    if (zig_obj) |o| try members.append(arena, o);
    for (link_inputs) |path| try members.append(arena, .{ .name = Io.Dir.path.basename(path), .bytes = try readInput(init, path) });
    for (c_objects) |o| try members.append(arena, .{ .name = o.member, .bytes = o.bytes });
    (if (target == .aarch64_macos) Archive.writeDarwin(init.gpa, init.io, Io.Dir.cwd(), bin_path, members.items) else Archive.write(init.gpa, init.io, Io.Dir.cwd(), bin_path, members.items)) catch |err| return unwritable(arena, bin_path, err);
    return null;
}

fn unwritable(arena: Allocator, path: []const u8, err: anyerror) !?diag.Diagnostic {
    return .{ .code = .@"link-failed", .loc = null, .msg = try arena.print("unable to write '{s}': {t}", .{ path, err }) };
}

/// Appends the files the C sources read, each once: sources share most of
/// their headers.
fn appendCInputs(arena: Allocator, list: *std.ArrayList(u8), c_inputs: []const u8) !void {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var it = std.mem.splitScalar(u8, c_inputs, 0);
    while (it.next()) |p| if (p.len != 0 and !(try seen.getOrPut(arena, p)).found_existing) try appendInput(arena, list, p);
}

/// Whether the build links runtime libraries: libc++ and libc++abi with
/// `-lc++`, and libunwind, as upstream builds them for executables and
/// shared libraries.
fn linksRuntime(opts: *const options.Options) bool {
    return opts.link_libunwind and !opts.command.isObj() and (opts.command != .build_lib or opts.dynamic);
}

/// Whether the build is C only (`Options.c_root`) and nothing in it calls
/// ubsan_rt: no C source's object references a `__ubsan_*` handler, which
/// only `-fsanitize-c=full` emits, and no object or archive input names
/// one. Upstream links ubsan_rt, an archive member, only
/// when something references it, and its compiler_rt (an archive after
/// libc, of one member) only for names libc lacks. Waits for the C
/// objects of a build with `-fsanitize-c=full` sources.
fn plainC(arena: Allocator, io: Io, opts: *const options.Options, c_batch: ?*CSource.Batch) !bool {
    if (!opts.c_root or try inputsCallUbsan(arena, io, opts.link_inputs)) return false;
    for (opts.c_sources) |s| {
        if (s.flags.sanitizeC() == .full) break;
    } else return true;
    const b = c_batch orelse return false;
    for ((try b.wait()).objects) |o| if (switch (opts.bs_target) {
        .aarch64_macos => try MachOInput.referencesUndefined(arena, o.bytes, "__ubsan_"),
        .x86_64_linux => try ElfInput.referencesUndefined(arena, o.bytes, .x86_64, "__ubsan_"),
        .aarch64_linux => try ElfInput.referencesUndefined(arena, o.bytes, .aarch64, "__ubsan_"),
    }) return false;
    return true;
}

/// Whether an object or archive of `paths` names a `__ubsan_*` function.
fn inputsCallUbsan(arena: Allocator, io: Io, paths: []const []const u8) !bool {
    for (paths) |path| {
        // One that cannot be read is the link's error.
        const bytes = Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch continue;
        defer arena.free(bytes);
        if (std.mem.find(u8, bytes, "__ubsan_") != null) return true;
    }
    return false;
}

/// Whether the build links glibc's libc_nonshared.a: an executable or
/// shared library linking glibc, as upstream links it into both. C and
/// Zig externs call its functions (`atexit`, `__stack_chk_fail_local`,
/// and before glibc 2.33 `stat` and `fstatat`, which std's I/O calls).
fn libcNonshared(opts: *const options.Options) bool {
    return opts.link_libc and opts.glibc_version != null and !opts.command.isObj() and (opts.command != .build_lib or opts.dynamic);
}

/// Whether the build links musl's libc.a and crt1.o: an executable or
/// test of a musl target with `-lc` (`Options.musl`), as upstream's.
fn linksMusl(opts: *const options.Options) bool {
    return opts.musl and !opts.command.isObj() and opts.command != .build_lib;
}

/// Starts compiling the job's C sources (CSource.zig).
fn startC(init: std.process.Init, job: *const Job) !*CSource.Batch {
    const opts = &job.opts;
    // A gnu target's glibc names the C sources' ABI, without -lc too,
    // as upstream's. On aarch64-macos every compile links libc
    // (libSystem) and is position-independent, and upstream's Zig code
    // goes through LLVM, so its C gets the stack protector, as upstream's
    // `Module.create`.
    const macos = opts.bs_target == .aarch64_macos;
    // Clang has no need of the clamp on bs's own code: its CPU for the
    // native target is the host's, as upstream's (pipewire's AVX2 files).
    return CSource.start(init.gpa, init.io, init.environ_map, opts.c_sources, .{
        .zig_lib_dir = job.zig_lib_dir,
        .local_cache = job.cache_dirs.local,
        .glibc_version = if (macos) null else opts.glibc_version,
        .cpu = opts.host_cpu orelse opts.cpu,
        .macos = macos,
        .macos_version = opts.macos_version,
        .link_libc = opts.link_libc or macos,
        .link_libcpp = opts.link_libcpp,
        .cxx_runtime = opts.link_libcpp and linksRuntime(opts),
        .link_libunwind = opts.link_libunwind and !macos,
        .unwind_runtime = linksRuntime(opts) and !macos,
        .libc_nonshared = libcNonshared(opts),
        .musl = if (opts.linux) |t| t.abi == .musl else false,
        .musl_libc = linksMusl(opts),
        .global_cache = job.cache_dirs.global,
        .single_threaded = opts.single_threaded,
        .stack_protector = opts.c_only or opts.c_root or opts.llvmBackend(),
        .pic = opts.dynamic,
        .pie = opts.c_pie or macos,
        .function_sections = opts.function_sections,
        .data_sections = opts.data_sections,
        .unwind_tables = opts.unwind_tables,
        .global_cc_argv = opts.c_global_cc_argv,
        .native_includes = opts.c_native_includes,
        .native_abi = opts.target == null or std.mem.eql(u8, opts.target.?, "native"),
        .verbose = opts.verbose_cc,
    });
}

/// What the Frontend loads for `job`. `plain` is `plainC`'s answer.
fn frontendOptions(arena: Allocator, io: Io, job: *const Job, plain: bool) !Frontend.Options {
    const opts = &job.opts;
    const is_test = opts.command.isTest();
    const test_runner = opts.test_runner orelse try Io.Dir.path.join(arena, &.{ job.zig_lib_dir, "compiler", "test_runner.zig" });
    return .{
        .root_src_path = if (is_test) test_runner else if (opts.c_root) try Builtin.writeCMain(arena, io, try Io.Dir.path.join(arena, &.{ job.cache_dirs.global, "bs" }), plain) else opts.root_src_path,
        .root_dir = opts.root_dir,
        .builtin_dir = job.builtin_dir,
        .main_src_path = if (is_test) opts.root_src_path else null,
        .custom_test_runner = is_test and opts.test_runner != null,
        .root_name = opts.root_name,
        .root_deps = opts.root_deps,
        .modules = opts.modules,
        .fuzz = opts.root_fuzz,
        .error_tracing = opts.error_tracing,
        .optimize = opts.optimize,
        .no_builtin = opts.no_builtin,
        .fuzzer_builtin_dir = job.fuzzer_builtin_dir,
        // Only executables link the C runtimes; a library's C objects
        // reach them when an executable links the library, as upstream's.
        // Plain C (`plainC`) against glibc or libSystem links neither, as
        // upstream's, and calls the libc's `__stack_chk_fail`; glibc
        // before 2.4 lacks it, and upstream's then comes from compiler_rt.
        // Objects alone need them only for what UBSan calls.
        .c_runtimes = !(opts.objects_only and plain) and ((!opts.command.isObj() and opts.command != .build_lib) or opts.dynamic) and (opts.link_inputs.len != 0 or opts.c_sources.len != 0 or opts.link_libunwind) and
            !(plain and (opts.bs_target == .aarch64_macos or opts.glibc_version != null and opts.glibc_version.?.order(.{ .major = 2, .minor = 4, .patch = 0 }) != .lt)),
        .ubsan_rt = opts.sanitize_c_full and !plain,
        .zigc = linksMusl(opts),
    };
}

fn compileReplaying(init: std.process.Init, job: *const Job, rt_code: ?*const RtCode, inc_opt: ?*Incremental, rec: ?*InputsRecord, out_path: ?[]const u8, alt_path: ?[]const u8, prog: std.Progress.Node, inputs: ?*std.ArrayList(u8), replay_mode_in: Incremental.ReplayMode, pins: *?*const Zcu.NamePins, own_mem: *?Emit.OwnMem, c_batch: ?*CSource.Batch, lint_cfg: ?*const LintConfig, lint_state: *LintState) !Outcome {
    var replay_mode = replay_mode_in;
    const arena = init.arena.allocator();
    const opts = job.opts;
    const env = init.environ_map;
    var stages: Stages = .{ .io = init.io, .last = .now(init.io, .awake) };
    stages.on = env.get("BS_TIMING") != null;
    // While Clang compiles a C source, its object is not yet what the
    // build links, so the build cannot be the last one.
    var c_compiling = if (c_batch) |b| b.misses != 0 else false;
    // When nothing but C sources changed, Clang's objects relink with the
    // last build's atoms once they are done; else Clang runs while Sema
    // does.
    if (c_compiling) if (inc_opt) |i| if (try i.onlyLinkInputsMayChange()) {
        if ((try c_batch.?.wait()).errors.len == 0) c_compiling = false;
    };
    if (inc_opt) |i| i.link_objects_pending = c_compiling;
    if (inc_opt) |i| if (try i.relinkIfUnchanged(Io.Dir.cwd(), out_path.?)) {
        // Not the link inputs: `compileJob` reported those of the
        // arguments, and for the C objects the build reports their sources
        // and headers.
        if (inputs) |list| if (i.prev) |*m| for (0..m.inputCount()) |n| {
            if (Incremental.isLinkInput(m.inputKey(@intCast(n)))) continue;
            const in, const path = m.input(@intCast(n));
            if (!in.unread()) try appendInput(arena, list, path);
        };
        // The records' inputs, without reading the objects.
        if (c_batch) |b| {
            if (inputs) |list| try appendCInputs(arena, list, try CSource.readInputs(b, arena));
            b.writeSummary();
        }
        return .{ .ok = .{ .cache_hit = true } };
    };

    const is_test = opts.command.isTest();
    const plain = try plainC(arena, init.io, &opts, c_batch);
    const fe_node = prog.start("Load Sources", 0);
    var fe: Frontend = try .init(init.gpa, init.io, job.zig_lib_dir, try frontendOptions(arena, init.io, job, plain));
    defer fe.deinit();
    fe.lint = lint_cfg;
    try fe.enableCache(job.cache_dirs);
    var errors: std.zig.ErrorBundle.Wip = try .init(init.gpa);
    defer errors.deinit();
    stages.mark("setup and cache check");
    const ok = try fe.loadAll(&errors);
    stages.mark("frontend");
    fe_node.end();
    if (env.get("BS_FRONTEND_TIMING") != null) fe.printStats();
    var path_buf: std.ArrayList(u8) = .empty;
    if (inputs) |list| {
        for (fe.files.items) |*f| {
            try Incremental.inputPath(arena, &path_buf, &fe, f.module, f.sub_path);
            try appendInput(arena, list, path_buf.items);
        }
        for (fe.unloaded.items) |f| {
            try Incremental.inputPath(arena, &path_buf, &fe, f.module, f.sub_path);
            try appendInput(arena, list, path_buf.items);
        }
    }
    var bundle = try errors.toOwnedBundle("");
    defer bundle.deinit(init.gpa);
    const paths: diag.Paths = try .init(arena, init.io, job.zig_lib_dir);
    // As upstream, analysis goes on after AstGen's errors unless a file
    // could not be lowered, so one build reports AstGen's errors and
    // Sema's. Such a build emits nothing and records nothing.
    var astgen_errors: []const diag.Diagnostic = &.{};
    if (bundle.errorMessageCount() > 0) {
        var diags: std.ArrayList(diag.Diagnostic) = .empty;
        try diag.fromBundle(arena, paths, bundle, &diags);
        if (!ok) return .{ .errors = try dupeDiagnostics(arena, diags.items) };
        astgen_errors = diags.items;
    }
    // The lint findings fail the build with AstGen's errors, and are
    // reported after them.
    if (lint_cfg) |cfg| {
        const findings = try lintDiagnostics(arena, &fe, cfg, paths, lint_state);
        stages.mark("lint");
        if (findings.len != 0) astgen_errors = try std.mem.concat(arena, diag.Diagnostic, &.{ astgen_errors, findings });
    }

    // `BS_THREADS=n`: analysis and CodeGen on n threads, Sema on one and
    // CodeGen on the others; 1 generates on the Sema thread. The output
    // is the same for every n.
    const threads: usize = if (env.get("BS_THREADS")) |v| std.fmt.parseInt(usize, v, 10) catch 1 else std.Thread.getCpuCount() catch 1;
    var zcu: Zcu = try .init(init.gpa, init.io, &fe, threads);
    defer zcu.deinit();
    zcu.ip.target = opts.bs_target;
    defer if (inputs) |list| {
        for (zcu.embed_files.values()) |f| {
            Incremental.inputPath(arena, &path_buf, &fe, f.module, f.sub_path) catch {};
            appendInput(arena, list, path_buf.items) catch {};
        }
        if (inc_opt) |i| if (i.replay) |r| for (r.keptEmbeds(arena) catch &.{}) |input| {
            if (Incremental.inputKeyPath(arena, &path_buf, r.m, input, &fe) catch false) appendInput(arena, list, path_buf.items) catch {};
        };
    };
    zcu.is_test = is_test;
    zcu.name_pins = pins.*;
    zcu.single_threaded = opts.single_threaded;
    zcu.cpu = opts.cpu;
    zcu.host_cpu = opts.host_cpu;
    zcu.backend = opts.zigBackend();
    // libSystem, macOS's libc, is linked into every executable.
    zcu.link_libc = opts.link_libc or opts.bs_target == .aarch64_macos;
    zcu.link_libcpp = opts.link_libcpp;
    zcu.link_libunwind = opts.link_libunwind;
    zcu.test_filters = opts.test_filters;
    // `BS_COMPTIME_EVAL=n`: lower a function for the comptime evaluator
    // after n walker runs (0: never), for testing it.
    if (env.get("BS_COMPTIME_EVAL")) |v| zcu.comptime_eval_threshold = std.fmt.parseInt(u32, v, 10) catch 0;
    // `BS_UNIT_TIMING=n`: print the n units whose analysis took longest,
    // not counting the units each analyzed in turn.
    if (env.get("BS_UNIT_TIMING")) |v| zcu.unit_timing = .{ .top = std.fmt.parseInt(u32, v, 10) catch 20 };
    // A first build replays another compilation's graph, if one was published.
    // A unit the cache keeps had no Sema lint findings only if the build
    // that recorded it checked the same files with the same Sema rules
    // (`LintState.sema_sig`): else the build analyzes everything, or
    // takes a donor recorded so.
    if (inc_opt) |i| if (lint_state.sema_sig) |sig| {
        i.lint_sig = sig;
        if (i.prev != null and !std.meta.eql(lint_state.prev_sema_sig, sig)) replay_mode = .off;
    };
    // Fixed before the cache picks what to replay, which depends on it.
    const object = opts.command.isObj() or (opts.command == .build_lib and !opts.dynamic);
    const own_mem_now = own_mem.* orelse (if (inc_opt) |i| i.prevOwnMem() else null) orelse Emit.predictOwnMem(&fe, object);
    if (inc_opt) |i| i.setOwnMem(own_mem_now, object);
    if (inc_opt) |i| if (replay_mode != .off) try i.useDonor(&fe);
    if (inc_opt) |i| try i.seedErrors(&zcu);
    if (opts.dump_ir) {
        var stdout_buf: [4096]u8 = undefined;
        var stdout = Io.File.stdout().writerStreaming(init.io, &stdout_buf);
        var sink: DumpSink = .{ .w = &stdout.interface };
        try zcu.analyzeAll(&sink);
        try stdout.interface.flush();
        if (zcu.failed() or astgen_errors.len != 0) {
            const sema_errors = if (zcu.failed()) try zcu.diagnostics(arena, paths) else &.{};
            return .{ .errors = try dupeDiagnostics(arena, try std.mem.concat(arena, diag.Diagnostic, &.{ astgen_errors, sema_errors })) };
        }
        return .{ .ok = .{ .cache_hit = false } };
    }
    var emit: Emit = .init(init.gpa, &zcu);
    defer emit.deinit();
    emit.obj = opts.command.isObj() or opts.command == .build_lib or job.check;
    emit.check = job.check;
    emit.own_mem = own_mem_now;
    emit.rt_code = rt_code;
    emit.pic = if (opts.pie) .pie else if (opts.pic) .pic else .none;
    emit.shared = opts.dynamic;
    if (opts.dynamic) emit.soname = switch (opts.soname) {
        .default => if (opts.version) |v| try arena.print("lib{s}.so.{d}", .{ job.stem, v.major }) else try outputName(arena, .build_lib, true, null, job.stem, false),
        .name => |n| n,
        .none => null,
    };
    emit.install_name = opts.install_name;
    if (opts.version) |v| emit.dylib_version = @as(u32, @intCast(@min(v.major, 0xffff))) << 16 | @as(u32, @intCast(@min(v.minor, 0xff))) << 8 | @as(u32, @intCast(@min(v.patch, 0xff)));
    emit.stack_size = opts.stack_size;
    emit.max_page_size = opts.max_page_size;
    emit.header_pad = opts.header_pad;
    emit.macos_min = opts.macos_version.min;
    emit.macos_sdk = opts.macos_sdk;
    emit.strip = opts.strip;
    emit.entry_name = opts.entry;
    emit.fuzz = opts.fuzz;
    emit.prove_on = proving(job.environ_map, "BS_PROVE");
    emit.fails_on = proving(job.environ_map, "BS_FAILS");
    emit.forward_on = forwarding(job.environ_map);
    // Executables and shared libraries link glibc: an object or a static
    // library with -lc is an ordinary one, as upstream's.
    const links_glibc = opts.link_libc and !opts.musl and (!emit.obj or emit.shared);
    var glibc: ?Glibc = if (links_glibc) try loadGlibc(init, job) else null;
    defer if (glibc) |*g| g.deinit();
    if (glibc) |*g| emit.glibc = g;
    if (glibc) |*g| if (inc_opt) |i| {
        i.glibc = g;
    };
    // `glibc` goes with this attempt (`compile` may try again).
    defer if (inc_opt) |i| {
        i.glibc = null;
    };
    if (glibc != null) emit.runpath = opts.runpath;
    // A shared object's exports, versions and visibility; other outputs
    // export nothing for a script to change.
    var version_script: VersionScript = undefined;
    if (opts.version_script) |path| if (opts.dynamic) {
        const source = Io.Dir.cwd().readFileAlloc(init.io, path, arena, .unlimited) catch |err|
            diag.fatal("unable to read version script '{s}': {t}", .{ path, err });
        switch (try VersionScript.parse(arena, path, source)) {
            .ok => |vs| version_script = vs,
            .err => |e| return .{ .errors = try dupeDiagnostics(arena, &.{.{
                .code = .@"version-script",
                .loc = Emit.versionScriptLoc(path, source, e.offset),
                .msg = e.msg,
            }}) },
        }
        emit.version_script = &version_script;
        emit.allow_undefined_version = opts.allow_undefined_version;
    };
    emit.lld = opts.c_root;
    emit.rdynamic = opts.rdynamic;
    emit.force_undefined = opts.force_undefined;
    // aarch64-macos links against Mach-O dylibs, with LC_RPATHs.
    const macos = opts.bs_target == .aarch64_macos;
    emit.libc_first = plain and (glibc != null or macos);
    // The names libSystem exports, from the stub upstream links against: an
    // image that names another is an error.
    var libsystem: std.StringHashMapUnmanaged(void) = .empty;
    if (macos and (!emit.obj or emit.shared)) {
        const tbd_path = try Io.Dir.path.join(arena, &.{ job.zig_lib_dir, "libc", "darwin", "libSystem.tbd" });
        const text = Io.Dir.cwd().readFileAlloc(init.io, tbd_path, arena, .unlimited) catch |err|
            diag.fatal("unable to read '{s}': {t}", .{ tbd_path, err });
        try Tbd.exports(arena, text, &libsystem);
        emit.libsystem = &libsystem;
        emit.allow_undefined = opts.allow_shlib_undefined;
    }
    if (macos) {
        emit.runpath = opts.runpath;
        emit.macho_libs = try machoLibs(arena, init.io, &opts);
        if (inc_opt) |i| i.macho_libs = emit.macho_libs;
    }
    const shared_libs = try arena.alloc(ElfShared, if (macos) 0 else opts.shared_libs.len);
    for (shared_libs, opts.shared_libs[0..shared_libs.len], opts.shared_names[0..shared_libs.len]) |*lib, path, name| {
        // Mapped, not read, for the rest of the process: the parse touches
        // only the headers and the dynamic tables, a few pages of a large
        // library, and the symbols' names point into the mapping.
        const bytes: []const u8 = map: {
            const f = Io.Dir.cwd().openFile(init.io, path, .{}) catch |err| break :map err;
            defer f.close(init.io);
            const len = f.length(init.io) catch |err| break :map err;
            if (len == 0) break :map "";
            break :map (cache.mapOpenFile(init.io, f, len, false) catch |err| break :map err).memory;
        } catch |err| diag.fatal("unable to read '{s}': {t}", .{ path, err });
        lib.* = ElfShared.parse(arena, path, name, bytes, if (opts.bs_target.arch() == .aarch64) .aarch64 else .x86_64) catch |err| switch (err) {
            error.OutOfMemory => |e| return e,
            error.InvalidShared => if (!std.mem.startsWith(u8, bytes, std.elf.MAGIC))
                diag.fatal("bs does not read linker scripts ('{s}') yet", .{path})
            else
                diag.fatal("'{s}' is not an {t} ELF shared library", .{ path, opts.bs_target.arch() }),
        };
    }
    emit.shared_libs = shared_libs;
    if (inc_opt) |i| i.shared = shared_libs;
    var link_inputs: ElfInput = .init(arena);
    // An executable or shared library links the C objects and the C++
    // runtime libraries; a static library holds the objects as members.
    link_inputs.shared = emit.shared;
    link_inputs.dynamic = glibc != null or emit.shared;
    link_inputs.shared_libs = shared_libs;
    link_inputs.lld = opts.c_root;
    link_inputs.arch = if (opts.bs_target.arch() == .aarch64) .aarch64 else .x86_64;
    var macho_inputs: MachOInput = .init(arena);
    const target_inputs: Emit.Inputs = if (opts.bs_target == .aarch64_macos) .{ .macho = &macho_inputs } else .{ .elf = &link_inputs };
    if (c_batch) |b| if (!emit.obj or emit.shared) {
        emit.inputs = target_inputs;
        emit.c_batch = b;
    };
    // `BS_BENCH_CODEGEN=n`: time the backend over this build's functions
    // n more times (`zig build bench-codegen`).
    const bench_runs: u32 = if (env.get("BS_BENCH_CODEGEN")) |v| std.fmt.parseInt(u32, v, 10) catch 0 else 0;
    if (bench_runs != 0) emit.bench_irs = .empty;
    const inl = inlining(job.environ_map);
    if (inl.budget != 0) emit.enableInlining(inl.budget, inl.safe);
    // `BS_SCHED_FUZZ=<seed>`: perturb the workers' timing (`Emit.Pool.fuzz`);
    // `BS_SCHED_FUZZ=late`: generate code only when analysis waits for it
    // (`Emit.Pool.late`); `BS_SCHED_FUZZ=sema:<seed>`: analyze in a random
    // order (`Zcu.sched_rng`).
    const fuzz_env = env.get("BS_SCHED_FUZZ");
    const late = if (fuzz_env) |v| std.mem.eql(u8, v, "late") else false;
    const sema_fuzz = if (fuzz_env) |v| std.mem.startsWith(u8, v, "sema:") else false;
    if (sema_fuzz) zcu.sched_rng = .init(std.fmt.parseInt(u64, fuzz_env.?["sema:".len..], 10) catch 1);
    const fuzz: ?u64 = if (late or sema_fuzz) null else if (fuzz_env) |v| std.fmt.parseInt(u64, v, 10) catch 1 else null;
    emit.has_inputs = !emit.obj and !emit.shared and (opts.link_inputs.len != 0 or c_batch != null);
    try emit.startPool(fuzz, late);
    const sema_node = prog.start("Analyze and Generate Code", 0);
    if (inc_opt) |i| try i.beginReplay(&fe, &zcu, &emit, replay_mode);
    // A lazy edit build relinks from the manifest, which reads the
    // objects itself (`Incremental.linkFrom`).
    if (opts.link_inputs.len != 0 and (!emit.obj or emit.shared) and !(if (zcu.replay) |r| r.lazy else false)) {
        for (opts.link_inputs) |path| {
            const bytes = Io.Dir.cwd().readFileAlloc(init.io, path, arena, .unlimited) catch |err|
                diag.fatal("unable to read '{s}': {t}", .{ path, err });
            (if (Archive.isArchive(bytes)) target_inputs.addArchive(path, bytes, false) else target_inputs.addObject(path, bytes)) catch |err| switch (err) {
                error.OutOfMemory => |e| return e,
                error.InvalidObject => diag.fatal("'{s}' is not a valid {t} {s} relocatable object", .{ path, opts.bs_target.arch(), if (target_inputs == .macho) "Mach-O" else "ELF" }),
                error.InvalidArchive => diag.fatal("'{s}' is not a valid archive", .{path}),
                error.ThinArchive => diag.fatal("bs does not link thin archives ('{s}') yet", .{path}),
            };
        }
        emit.inputs = target_inputs;
    }
    try zcu.lint_covered.resize(init.gpa, fe.files.items.len, false);
    for (lint_state.covered_files.items) |i| zcu.lint_covered.set(i);
    try zcu.analyzeAll(&emit);
    try zcu.checkExportCollisions();
    if (inc_opt) |i| try i.checkErrors(&emit, zcu.failed() or astgen_errors.len != 0);
    if (bench_runs != 0) try emit.benchCodegen(bench_runs);
    stages.markSplit("sema", "codegen", emit.codegen_ns);
    sema_node.end();
    zcu.printUnitTiming();
    if (try zcu.finalizeNames(arena)) |p| {
        pins.* = p;
        if (inc_opt) |i| i.endReplay();
        return error.NamesRerun;
    }
    // Once: the second build fixes the set to what the first one found.
    if (own_mem.* == null and !zcu.failed()) {
        const defined = Emit.ownMemDefined(&zcu, object);
        if (defined != own_mem_now) {
            own_mem.* = defined;
            if (inc_opt) |i| i.endReplay();
            return error.OwnMemRerun;
        }
    }
    // Sema's lint findings fail the build with AstGen's errors and the
    // syntax pass's findings.
    if (lint_cfg) |cfg| if (zcu.lint_findings.items.len != 0) {
        astgen_errors = try std.mem.concat(arena, diag.Diagnostic, &.{ astgen_errors, try semaLintDiagnostics(arena, &fe, &zcu, cfg, paths) });
    };
    // A lazy edit build leaves the test list as the last build linked it.
    if (is_test and !(if (zcu.replay) |r| r.lazy else false)) Sema.populateTestFunctions(&zcu) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {},
    };
    if (c_batch) |b| {
        const c = try b.wait();
        if (inputs) |list| try appendCInputs(arena, list, c.inputs);
        if (c.errors.len != 0) {
            const zig_errors = if (zcu.failed()) try zcu.diagnostics(arena, paths) else &.{};
            return .{ .errors = try dupeDiagnostics(arena, try std.mem.concat(arena, diag.Diagnostic, &.{ astgen_errors, zig_errors, c.errors })) };
        }
    }
    if (astgen_errors.len != 0) {
        const sema_errors = if (zcu.failed()) try zcu.diagnostics(arena, paths) else &.{};
        return .{ .errors = try dupeDiagnostics(arena, try std.mem.concat(arena, diag.Diagnostic, &.{ astgen_errors, sema_errors })) };
    }
    if (zcu.failed()) return .{ .errors = try dupeDiagnostics(arena, try zcu.diagnostics(arena, paths)) };
    // A build that links writes `alt_path` if given: the inputs changed.
    const bin_path = alt_path orelse out_path orelse return .{ .ok = .{ .cache_hit = false } };
    const link_node = prog.start("Link", 0);
    defer link_node.end();
    const ready = try emit.finish();
    stages.mark("emit");
    if (!ready or zcu.failed()) return .{ .errors = try dupeDiagnostics(arena, try zcu.diagnostics(arena, paths)) };
    // The cache records the build while it links, and keeps the record
    // only if the link succeeds.
    // A lazy edit build links from the manifest it appends to.
    const lazy_linked = if (inc_opt) |i| try i.finishLazy(&fe, &zcu, &emit, Io.Dir.cwd(), bin_path) else null;
    var lock = if (inc_opt == null) outputLock(init.io, job, bin_path) else null;
    defer if (lock) |*l| l.deinit(init.io);
    if (lazy_linked == null) if (inc_opt) |i| i.startRecord(&fe, &zcu, &emit, Io.Dir.cwd(), bin_path);
    // A static library is its object in an archive (link/archive.zig); an
    // object with object inputs or C sources merges them (`writeMerged`).
    // A lazy edit build writes either itself.
    const archive = opts.command == .build_lib and !opts.dynamic;
    const merged = opts.command.isObj() and (opts.link_inputs.len != 0 or c_batch != null);
    const link_path = if (archive or merged) try arena.print("{s}.o.tmp", .{bin_path}) else bin_path;
    var link_error: ?diag.Diagnostic = if (lazy_linked orelse try emit.link(init.io, Io.Dir.cwd(), link_path)) null else emit.link_diagnostic.?;
    if (link_error == null and lazy_linked == null and (merged or archive)) {
        defer Io.Dir.cwd().deleteFile(init.io, link_path) catch {};
        const obj = try Io.Dir.cwd().readFileAlloc(init.io, link_path, arena, .unlimited);
        const c_objects = if (c_batch) |b| (try b.wait()).objects else &.{};
        link_error = if (merged)
            try writeMerged(init, bin_path, obj, opts.link_inputs, c_objects, opts.bs_target)
        else
            try writeArchive(init, bin_path, .{ .name = try arena.print("{s}.o", .{Io.Dir.path.stem(opts.root_src_path)}), .bytes = obj }, opts.link_inputs, c_objects, opts.bs_target);
    }
    stages.mark("link");
    // What is noted of a build is read beside its manifest: beside an
    // older one, it would pass this output for that build's.
    if (inc_opt) |i| if (lazy_linked orelse i.finishRecord(link_error == null)) {
        if (lazy_linked == null) i.noteOutput(Io.Dir.cwd(), bin_path);
        lint_state.record(init.io, i.dir);
    };
    const written = if (lock) |l| l.written(init.io, Io.Dir.cwd(), bin_path) catch null else null;
    if (rec) |r| if (link_error == null) if (written) |stat| {
        var c_inputs: std.ArrayList(u8) = .empty;
        if (c_batch) |b| try c_inputs.appendSlice(arena, (try b.wait()).inputs);
        try r.write(arena, init.io, job, &fe, &zcu, c_inputs.items, bin_path, stat);
        lint_state.record(init.io, r.dir);
    };
    stages.mark("cache record (after the link)");
    stages.report();
    if (stages.on) emit.codegen_stats.report("bs: codegen");
    if (link_error) |d| return .{ .errors = try dupeDiagnostics(arena, &.{d}) };
    return .{ .ok = .{
        .cache_hit = false,
        .at_alt = alt_path != null,
    } };
}

/// Writes the docs directory (`-femit-docs`) at `path`; after a build that
/// compiled nothing, only if it is missing.
pub fn emitDocs(init: std.process.Init, job: *const Job, path: []const u8, cache_hit: bool) !void {
    const io = init.io;
    if (cache_hit) {
        const tar = try Io.Dir.path.join(init.arena.allocator(), &.{ path, "sources.tar" });
        if (Io.Dir.cwd().access(io, tar, .{})) |_| return else |_| {}
    }
    Docs.emit(init.gpa, io, job.zig_lib_dir, path, job.stem, &job.opts) catch |err|
        diag.fatal("unable to emit docs to '{s}': {t}", .{ path, err });
}

/// The output's file name in its directory, as upstream names it; a
/// dylib's on macOS.
pub fn outputName(arena: Allocator, command: options.Command, dynamic: bool, version: ?std.SemanticVersion, stem: []const u8, macos: bool) ![]const u8 {
    return switch (command) {
        .build_obj, .test_obj => arena.print("{s}.o", .{stem}),
        .build_lib => if (!dynamic)
            arena.print("lib{s}.a", .{stem})
        else if (macos) if (version) |v|
            arena.print("lib{s}.{d}.{d}.{d}.dylib", .{ stem, v.major, v.minor, v.patch })
        else
            arena.print("lib{s}.dylib", .{stem}) else if (version) |v|
            arena.print("lib{s}.so.{d}.{d}.{d}", .{ stem, v.major, v.minor, v.patch })
        else
            arena.print("lib{s}.so", .{stem}),
        else => stem,
    };
}

/// `diags` with their strings copied to `arena`: they point into the Zcu
/// and the Frontend's sources, which `compile` frees before it returns.
pub fn dupeDiagnostics(arena: Allocator, diags: []const diag.Diagnostic) ![]const diag.Diagnostic {
    const S = struct {
        fn loc(a: Allocator, l: ?diag.Loc) !?diag.Loc {
            var c = l orelse return null;
            c.path = try a.dupe(u8, c.path);
            c.source_line = try a.dupe(u8, c.source_line);
            return c;
        }
    };
    const out = try arena.dupe(diag.Diagnostic, diags);
    for (out) |*d| {
        d.msg = try arena.dupe(u8, d.msg);
        d.loc = try S.loc(arena, d.loc);
        const notes = try arena.dupe(diag.Note, d.notes);
        for (notes) |*n| {
            n.msg = try arena.dupe(u8, n.msg);
            n.loc = try S.loc(arena, n.loc);
        }
        d.notes = notes;
        const refs = try arena.dupe(diag.Ref, d.refs);
        for (refs) |*r| {
            r.name = try arena.dupe(u8, r.name);
            r.loc = try S.loc(arena, r.loc);
        }
        d.refs = refs;
        const candidates = try arena.dupe([]const u8, d.candidates);
        for (candidates) |*c| c.* = try arena.dupe(u8, c.*);
        d.candidates = candidates;
        if (d.hint) |h| d.hint = try arena.dupe(u8, h);
        const fixes = try arena.dupe(diag.Fix, d.fixes);
        for (fixes) |*f| {
            const edits = try arena.dupe(diag.Edit, f.edits);
            for (edits) |*e| {
                e.path = try arena.dupe(u8, e.path);
                e.text = try arena.dupe(u8, e.text);
            }
            f.edits = edits;
        }
        d.fixes = fixes;
        const log = try arena.dupe([]const u8, d.log);
        for (log) |*l| l.* = try arena.dupe(u8, l.*);
        d.log = log;
    }
    return out;
}

/// The lint config of a compilation (`LintConfig.discover`) from its
/// root source file (under `bs test`, the module under test's; for
/// `bs build`'s configure script, whose root is in the zig lib directory,
/// the `@build` module's, the project's `build.zig`), read: its `.bs.zon`'s
/// `lint` section. None without one (lint is opt-in; a `.ziglint.zon` is
/// ziglint's and turns nothing on), for a C root, and for a root in std or
/// a dependency.
fn findLintConfig(init: std.process.Init, job: *const Job) !union(enum) { none, ok: *const LintConfig, err: diag.Diagnostic } {
    const arena = init.arena.allocator();
    const io = init.io;
    const opts = &job.opts;
    if (!build_options.lint or opts.c_root or opts.c_only) return .none;
    const cwd = Io.Dir.cwd();
    const lib = cwd.realPathFileAlloc(io, job.zig_lib_dir, arena) catch try Io.Dir.path.resolveAlloc(arena, &.{job.zig_lib_dir});
    const global = cwd.realPathFileAlloc(io, job.cache_dirs.global, arena) catch try Io.Dir.path.resolveAlloc(arena, &.{job.cache_dirs.global});
    const excluded = try arena.dupe([]const u8, &.{ lib, try Io.Dir.path.join(arena, &.{ global, "p" }) });
    var root = opts.root_src_path;
    for (opts.modules) |m| if (std.mem.eql(u8, m.name, "@build")) {
        root = m.path;
    };
    const found = try LintConfig.discover(arena, io, root, excluded) orelse return .none;
    switch (try LintConfig.read(arena, io, found, excluded, try .init(arena, io, job.zig_lib_dir))) {
        .ok => |c| {
            const cfg = try arena.create(LintConfig);
            cfg.* = c;
            return .{ .ok = cfg };
        },
        .off => return .none,
        .err => |d| return .{ .err = d },
    }
}

/// The lint config a successful build had, as `<compilation dir>/lint`:
/// a hash of the config's path, its contents and the `.gitignore`s its
/// paths read, which decide what it reports, then its `sema_sig` (zero
/// for none), then the lint keys
/// (`Frontend.lintKey`) of the files it covered, sorted; no file without a
/// config. The no-change skips (`Incremental.relinkIfUnchanged`,
/// `InputsRecord`) do not skip a build whose config is not the last one's:
/// adding, editing or removing a `lint` section builds, and reports. With
/// the same config, a covered file with a key of the last build has no
/// findings, as that build had none: an edit build reads the findings of
/// the edited files alone.
const LintState = struct {
    hash: ?Frontend.Hash,
    /// After `load`: the record is of this config.
    same: bool = false,
    /// After `load`, with `same`: the last build's covered files' keys.
    clean: []const Frontend.Hash = &.{},
    /// The keys of the files this build covers (`lintDiagnostics`).
    covered: std.ArrayList(Frontend.Hash) = .empty,
    /// Those files' indices, for Sema's rules (`Zcu.lint_covered`).
    covered_files: std.ArrayList(u32) = .empty,
    /// What decides Sema's lint findings in a unit, with the Sema rules
    /// on and some file covered: the covered files' paths in their
    /// modules. Null otherwise: no unit can have any.
    sema_sig: ?Frontend.Hash = null,
    /// After `load`: the last successful build's.
    prev_sema_sig: ?Frontend.Hash = null,

    const file_name = "lint";

    fn of(cfg_opt: ?*const LintConfig) LintState {
        const cfg = cfg_opt orelse return .{ .hash = null };
        var h: std.crypto.hash.Blake3 = .init(.{});
        for ([_][]const u8{ cfg.path, cfg.source }) |part| {
            h.update(part);
            h.update(&.{0});
        }
        for (cfg.paths) |p| {
            h.update(p.abs);
            h.update(if (p.dir) "/\x00" else "\x00");
            h.update(p.gitignore orelse "");
            h.update(&.{0});
        }
        var out: Frontend.Hash = undefined;
        h.final(&out);
        return .{ .hash = out };
    }

    fn load(s: *LintState, arena: Allocator, io: Io, dir: Io.Dir) !void {
        const bytes = dir.readFileAllocOptions(io, file_name, arena, .limited(1 << 26), .of(Frontend.Hash), null) catch |err| switch (err) {
            error.OutOfMemory => |e| return e,
            else => {
                s.same = s.hash == null;
                return;
            },
        };
        const want = s.hash orelse return;
        if (bytes.len < 2 * want.len or bytes.len % want.len != 0) return;
        if (!std.mem.allEqual(u8, bytes[want.len..][0..want.len], 0)) s.prev_sema_sig = bytes[want.len..][0..want.len].*;
        if (!std.mem.eql(u8, bytes[0..want.len], &want)) return;
        s.same = true;
        s.clean = @ptrCast(bytes[2 * want.len ..]);
    }

    /// Whether a file with lint key `key` had no findings in the last build.
    fn isClean(s: *const LintState, key: Frontend.Hash) bool {
        return std.sort.binarySearch(Frontend.Hash, s.clean, key, order) != null;
    }

    fn order(a: Frontend.Hash, b: Frontend.Hash) std.math.Order {
        return std.mem.order(u8, &a, &b);
    }

    fn lessThan(_: void, a: Frontend.Hash, b: Frontend.Hash) bool {
        return order(a, b) == .lt;
    }

    /// After a successful build. Best effort: a state it fails to write
    /// costs the next build its skip.
    fn record(s: *LintState, io: Io, dir: Io.Dir) void {
        const h = s.hash orelse {
            dir.deleteFile(io, file_name) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
            return;
        };
        std.mem.sortUnstable(Frontend.Hash, s.covered.items, {}, lessThan);
        const sig: Frontend.Hash = s.sema_sig orelse @splat(0);
        cache.writeReplace(io, dir, file_name, &.{ &h, &sig, @ptrCast(s.covered.items) }) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
    }
};

/// The lint config's findings in the files it covers that this build
/// loaded, by file and offset. Notes the files' keys in `state`.
fn lintDiagnostics(arena: Allocator, fe: *const Frontend, cfg: *const LintConfig, paths: diag.Paths, state: *LintState) ![]const diag.Diagnostic {
    var out: std.ArrayList(diag.Diagnostic) = .empty;
    state.covered_files.clearRetainingCapacity();
    defer state.sema_sig = semaSig(fe, cfg, state.covered_files.items);
    for (fe.files.items, 0..) |*f, i| {
        const index: Frontend.File.Index = @fromBackingInt(@intCast(i));
        if (!try fe.lintCovers(arena, index)) continue;
        const key = Frontend.lintKey(f);
        try state.covered.append(arena, key);
        if (cfg.semaRules()) try state.covered_files.append(arena, @intCast(i));
        if (state.isClean(key)) continue;
        const findings = try arena.dupe(Linter.Diagnostic, try fe.lintFindings(arena, index));
        if (!cfg.reportsAny(findings)) continue;
        std.mem.sortUnstable(Linter.Diagnostic, findings, {}, struct {
            fn lessThan(_: void, a: Linter.Diagnostic, b: Linter.Diagnostic) bool {
                return a.offset < b.offset or (a.offset == b.offset and @backingInt(a.rule) < @backingInt(b.rule));
            }
        }.lessThan);
        try cfg.report(arena, paths, f.display_path, try fe.source(index), findings, &out);
    }
    return out.items;
}

/// `LintState.sema_sig` of covered files `files` (indices, ascending):
/// the Sema rules' version, which of them `cfg` reports, and the files'
/// module names and paths.
fn semaSig(fe: *const Frontend, cfg: *const LintConfig, files: []const u32) ?Frontend.Hash {
    if (files.len == 0) return null;
    var h: std.crypto.hash.Blake3 = .init(.{});
    h.update(&std.mem.toBytes(Linter.version));
    for (LintConfig.sema_rules) |r| h.update(&.{@intFromBool(cfg.enabled(r))});
    for (files) |i| {
        const f = &fe.files.items[i];
        h.update(fe.module(f.module).name);
        h.update(":");
        h.update(f.sub_path);
        h.update(&.{0});
    }
    var out: Frontend.Hash = undefined;
    h.final(&out);
    return out;
}

/// Sema's lint findings (`Zcu.lint_findings`) that the config reports, by
/// file and offset, each once, without those an ignore comment covers.
fn semaLintDiagnostics(arena: Allocator, fe: *Frontend, zcu: *const Zcu, cfg: *const LintConfig, paths: diag.Paths) ![]const diag.Diagnostic {
    const all = try arena.dupe(Zcu.LintFinding, zcu.lint_findings.items);
    std.mem.sortUnstable(Zcu.LintFinding, all, {}, struct {
        fn lessThan(_: void, a: Zcu.LintFinding, b: Zcu.LintFinding) bool {
            if (a.file != b.file) return a.file < b.file;
            if (a.offset != b.offset) return a.offset < b.offset;
            return @backingInt(a.rule) < @backingInt(b.rule);
        }
    }.lessThan);
    var out: std.ArrayList(diag.Diagnostic) = .empty;
    var start: usize = 0;
    while (start < all.len) {
        const file = all[start].file;
        var end = start;
        while (end < all.len and all[end].file == file) end += 1;
        defer start = end;
        const index: Frontend.File.Index = @fromBackingInt(file);
        const source = try fe.source(index);
        var line_starts: std.ArrayList(u32) = .empty;
        if (std.mem.find(u8, source, "// ziglint-ignore:") != null) {
            try line_starts.append(arena, 0);
            for (source, 0..) |c, i| if (c == '\n') try line_starts.append(arena, @intCast(i + 1));
        }
        var findings: std.ArrayList(Linter.Diagnostic) = .empty;
        for (all[start..end], start..) |f, i| {
            if (i > start and all[i - 1].offset == f.offset and all[i - 1].rule == f.rule) continue;
            const line = std.mem.count(u8, source[0..f.offset], "\n");
            if (line_starts.items.len != 0 and Linter.ignoredAt(source, line_starts.items, line, f.rule)) continue;
            const line_start = if (std.mem.findScalarLast(u8, source[0..f.offset], '\n')) |nl| nl + 1 else 0;
            try findings.append(arena, .{ .line = @intCast(line + 1), .column = @intCast(f.offset - line_start + 1), .offset = f.offset, .rule = f.rule, .context = f.context });
        }
        try cfg.report(arena, paths, fe.files.items[file].display_path, source, findings.items, &out);
    }
    return out.items;
}

pub fn appendInput(arena: Allocator, list: *std.ArrayList(u8), path: []const u8) !void {
    if (list.items.len != 0) try list.append(arena, 0);
    try list.appendSlice(arena, path);
}

/// `BS_TIMING`: wall time per stage of a build.
const Stages = struct {
    io: Io,
    on: bool = false,
    last: Io.Timestamp,
    buf: [512]u8 = undefined,
    len: usize = 0,
    total_ns: u64 = 0,

    fn mark(s: *Stages, name: []const u8) void {
        s.markSplit(name, "", 0);
    }

    /// Ends a stage, of which `part_ns` went to `part`.
    fn markSplit(s: *Stages, name: []const u8, part: []const u8, part_ns: u64) void {
        const t = Io.Timestamp.now(s.io, .awake);
        const ns: u64 = @intCast(s.last.durationTo(t).nanoseconds);
        s.last = t;
        s.total_ns += ns;
        if (!s.on) return;
        const ms = struct {
            fn f(x: u64) f64 {
                return @as(f64, @floatFromInt(x)) / 1e6;
            }
        }.f;
        const out = if (part.len == 0)
            std.mem.print(s.buf[s.len..], "{s}{s} {d:.1}", .{ if (s.len == 0) "" else ", ", name, ms(ns) })
        else
            std.mem.print(s.buf[s.len..], "{s}{s} {d:.1}, {s} {d:.1}", .{ if (s.len == 0) "" else ", ", name, ms(ns -| part_ns), part, ms(part_ns) });
        s.len += (out catch return).len;
    }

    fn report(s: *Stages) void {
        if (s.on) print("bs: {d:.1} ms in main: {s}\n", .{ @as(f64, @floatFromInt(s.total_ns)) / 1e6, s.buf[0..s.len] });
    }
};

const DumpSink = struct {
    w: *Io.Writer,

    pub fn function(s: *DumpSink, zcu: *Zcu, ir: *const Ir) !void {
        try IrPrint.dump(ir, &zcu.ip, s.w);
    }
};

/// glibc's symbols at the build's version, from the zig lib directory.
fn loadGlibc(init: std.process.Init, job: *const Job) !Glibc {
    const path = try Io.Dir.path.join(init.gpa, &.{ job.zig_lib_dir, Glibc.abilists_path });
    defer init.gpa.free(path);
    const contents = Io.Dir.cwd().readFileAlloc(init.io, path, init.gpa, .limited(1 << 20)) catch |err|
        diag.fatal("unable to read glibc's symbols from '{s}': {t}", .{ path, err });
    defer init.gpa.free(contents);
    const want = job.opts.glibc_version.?;
    const g = Glibc.load(init.gpa, contents, want, if (job.opts.bs_target.arch() == .aarch64) .aarch64 else .x86_64) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        error.UnsupportedVersion => diag.fatal("bs cannot link glibc {f}: '{s}' does not list it", .{ want, path }),
        error.InvalidAbilists => diag.fatal("unable to read glibc's symbols from '{s}': the file is damaged", .{path}),
    };
    // As upstream's warning.
    if (g.newest().order(want) == .lt) std.log.warn("bs cannot link new glibc version {f}; providing instead {f}", .{ want, g.newest() });
    return g;
}

/// The libraries an aarch64-macos link binds imports to: the shared
/// library arguments, then the public libraries their stubs re-export
/// (`readTbds`).
fn machoLibs(arena: Allocator, io: Io, opts: *const options.Options) ![]const MachODylib {
    var libs: std.ArrayList(MachODylib) = try .initCapacity(arena, opts.shared_libs.len);
    // Each library's re-exports, which only stubs list.
    const pending = try arena.alloc([]const []const u8, opts.shared_libs.len);
    for (opts.shared_libs, pending) |path, *reexports| {
        const bytes = Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch |err|
            diag.fatal("unable to read '{s}': {t}", .{ path, err });
        reexports.* = &.{};
        libs.appendAssumeCapacity(if (std.mem.startsWith(u8, bytes, "--- !tapi-tbd")) lib: {
            const lib, reexports.* = Tbd.dylib(arena, path, bytes) catch |err| switch (err) {
                error.OutOfMemory => |e| return e,
                error.InvalidTbd => diag.fatal("'{s}': a text-based stub without an install name", .{path}),
            };
            break :lib lib;
        } else MachODylib.parse(arena, path, bytes) catch |err| switch (err) {
            error.OutOfMemory => |e| return e,
            error.InvalidDylib => diag.fatal("'{s}' is not an arm64 Mach-O dynamic library", .{path}),
        });
    }
    try readTbds(arena, io, &libs, pending, opts.lib_dirs, opts.framework_dirs);
    return libs.items;
}

/// `Incremental.macho_libs_loader`'s: `machoLibs` of a `Job`.
fn loadJobMachoLibs(ctx: *const anyopaque, arena: Allocator) anyerror![]const MachODylib {
    const job: *const Job = @ptrCast(@alignCast(ctx));
    return machoLibs(arena, job.io, &job.opts);
}

/// A macOS SDK stub (`-lz`'s `libz.tbd`, `-framework Cocoa`'s
/// `Cocoa.tbd`) as the library it describes. The libraries it re-exports
/// in other stubs, as Cocoa does AppKit, export through it, as dyld
/// follows the re-exports. Each is found as upstream's
/// `parseDependentDylibs` finds it: by its name in `framework_dirs`
/// (`CoreFoundation.framework/CoreFoundation.tbd`) or `lib_dirs`
/// (`libobjc.A.tbd`), then at its install name in the SDK the stub is in,
/// the part of `path` before its `/usr/lib/` or `/System/Library/`, as
/// ld64 finds them under `-syslibroot`. A vendored SDK (a package of
/// stubs passed with `-F`) has the first, the system's the second.
/// Reads the text-based stubs of `libs`, linked libraries, and appends
/// the public libraries they re-export to `libs` as implicit ones, as
/// upstream "hoists" them (ld64's implicit linking). A private one's
/// names merge into the stub that re-exports it.
fn readTbds(arena: Allocator, io: Io, libs: *std.ArrayList(MachODylib), pending: []const []const []const u8, lib_dirs: []const []const u8, framework_dirs: []const []const u8) !void {
    var linked: std.StringHashMapUnmanaged(void) = .empty;
    // libSystem is linked always (`MachO`).
    try linked.put(arena, "/usr/lib/libSystem.B.dylib", {});
    for (libs.items) |lib| try linked.put(arena, lib.install_name, {});
    for (0..pending.len) |i| {
        const path = libs.items[i].path;
        // The SDK the stub is in, whose stubs its re-exports' are.
        const root = for ([_][]const u8{ "/usr/lib/", "/System/Library/" }) |dir| {
            if (std.mem.find(u8, path, dir)) |at| break path[0..at];
        } else "";
        // The library private re-exports merge into: the explicit one.
        const umbrella = i;
        var merged: std.StringHashMapUnmanaged(void) = .empty;
        var queue: std.ArrayList([]const u8) = .empty;
        try queue.appendSlice(arena, pending[i]);
        while (queue.pop()) |install_name| {
            const hoisted = isPublicDylib(install_name);
            if (hoisted) {
                if ((try linked.getOrPut(arena, install_name)).found_existing) continue;
            } else if ((try merged.getOrPut(arena, install_name)).found_existing) continue;
            // `/usr/lib/libobjc.A.dylib`'s is `libobjc.A.tbd`; a framework's
            // library has no extension.
            const name = Io.Dir.path.stem(install_name);
            const found = try options.findFramework(arena, io, framework_dirs, name) orelse for (lib_dirs) |dir| {
                const lib = if (std.mem.startsWith(u8, name, "lib")) name[3..] else name;
                if (try options.LibQuery.exists(arena, io, dir, lib, &.{ ".tbd", ".dylib", "" })) |p| break p;
            } else null;
            const stem = if (std.mem.endsWith(u8, install_name, ".dylib")) install_name[0 .. install_name.len - ".dylib".len] else install_name;
            const stub = found orelse try arena.print("{s}{s}.tbd", .{ root, stem });
            const text = Io.Dir.cwd().readFileAlloc(io, stub, arena, .unlimited) catch |err|
                diag.fatal("'{s}' re-exports '{s}', whose stub '{s}' cannot be read: {t}", .{ path, install_name, stub, err });
            // A library found by name may be a Mach-O one, whose
            // re-exports its exports trie already has.
            var reexported, const next = if (!std.mem.startsWith(u8, text, "--- !tapi-tbd"))
                .{ MachODylib.parse(arena, stub, text) catch |err| switch (err) {
                    error.OutOfMemory => |e| return e,
                    error.InvalidDylib => diag.fatal("'{s}' is not an arm64 Mach-O dynamic library", .{stub}),
                }, &[_][]const u8{} }
            else
                Tbd.dylib(arena, stub, text) catch |err| switch (err) {
                    error.OutOfMemory => |e| return e,
                    error.InvalidTbd => diag.fatal("'{s}': a text-based stub without an install name", .{stub}),
                };
            if (hoisted) {
                reexported.implicit = true;
                try libs.append(arena, reexported);
            } else {
                var it = reexported.exports.iterator();
                while (it.next()) |e| {
                    const gop = try libs.items[umbrella].exports.getOrPut(arena, e.key_ptr.*);
                    if (!gop.found_existing) gop.value_ptr.* = e.value_ptr.*;
                }
            }
            try queue.appendSlice(arena, next);
        }
    }
}

/// Whether a re-exported library is public, so a link hoists it instead
/// of merging it into the library that re-exports it: in /usr/lib, or a
/// framework's own library (upstream's `MachO.isHoisted`).
fn isPublicDylib(install_name: []const u8) bool {
    const dir = Io.Dir.path.dirname(install_name) orelse return false;
    if (std.mem.startsWith(u8, dir, "/usr/lib")) return true;
    if (!std.mem.startsWith(u8, dir, "/System/Library/Frameworks/")) return false;
    const rest = dir["/System/Library/Frameworks/".len..];
    const dot = std.mem.findScalar(u8, rest, '.') orelse return false;
    return std.mem.eql(u8, Io.Dir.path.basename(install_name), rest[0..dot]);
}

test "a stub's re-exports are found by name in -F and -L directories first" {
    // A vendored SDK, as zine's: a package of stubs passed with `-F`,
    // whose re-exports name the system's paths, which hold no stubs.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const stub = struct {
        fn text(a: Allocator, install_name: []const u8, reexports: []const u8, symbol: []const u8) ![]const u8 {
            return a.print(
                \\--- !tapi-tbd
                \\tbd-version:     4
                \\targets:         [ arm64-macos ]
                \\install-name:    '{s}'
                \\reexported-libraries:
                \\  - targets:         [ arm64-macos ]
                \\    libraries:       [ {s} ]
                \\exports:
                \\  - targets:         [ arm64-macos ]
                \\    symbols:         [ _{s} ]
                \\...
                \\
            , .{ install_name, reexports, symbol });
        }
    };
    const deps = "'/System/Library/Frameworks/Dep.framework/Versions/A/Dep', '/usr/lib/libdepl.dylib'";
    try tmp.dir.createDirPath(io, "F/Umb.framework");
    try tmp.dir.createDirPath(io, "F/Dep.framework");
    try tmp.dir.createDirPath(io, "L");
    try tmp.dir.writeFile(io, .{ .sub_path = "F/Umb.framework/Umb.tbd", .data = try stub.text(arena, "/System/Library/Frameworks/Umb.framework/Versions/A/Umb", deps, "umb") });
    try tmp.dir.writeFile(io, .{ .sub_path = "F/Dep.framework/Dep.tbd", .data = try stub.text(arena, "/System/Library/Frameworks/Dep.framework/Versions/A/Dep", "", "dep") });
    try tmp.dir.writeFile(io, .{ .sub_path = "L/libdepl.tbd", .data = try stub.text(arena, "/usr/lib/libdepl.dylib", "", "depl") });
    const root = try arena.print(".zig-cache/tmp/{s}", .{tmp.sub_path});
    const umb_path = try arena.print("{s}/F/Umb.framework/Umb.tbd", .{root});
    const umb, const pending = try Tbd.dylib(arena, umb_path, try tmp.dir.readFileAlloc(io, "F/Umb.framework/Umb.tbd", arena, .unlimited));
    var libs: std.ArrayList(MachODylib) = .empty;
    try libs.append(arena, umb);
    try readTbds(arena, io, &libs, &.{pending}, &.{try arena.print("{s}/L", .{root})}, &.{try arena.print("{s}/F", .{root})});
    // Both are public, so the link has them as implicit libraries of
    // their own, read from the directories rather than the system paths.
    try testing.expectEqual(3, libs.items.len);
    for (libs.items[1..]) |lib| try testing.expect(lib.implicit);
    try testing.expectEqualStrings("/usr/lib/libdepl.dylib", libs.items[1].install_name);
    try testing.expect(libs.items[1].exports.contains("depl"));
    try testing.expectEqualStrings("/System/Library/Frameworks/Dep.framework/Versions/A/Dep", libs.items[2].install_name);
    try testing.expect(libs.items[2].exports.contains("dep"));
}
