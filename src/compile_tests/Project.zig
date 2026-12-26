//! A temporary directory with a stub lib (src/compile_tests/stub_lib), whose programs
//! bs's driver builds in this process, through the cache, again and again.
//! Every build checks its dependencies (`BS_CACHE_CHECK`), and one that
//! replayed the last is compared with a full build (`BS_CACHE_VERIFY`).

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const linux = std.os.linux;
const testing = std.testing;

const core = @import("core");
const stub = @import("stub_lib");

const Project = @This();

/// As bs's own threads (src/cli.zig).
pub const stack_size = 60 << 20;

arena: Allocator,
threaded: Io.Threaded,
tmp: testing.TmpDir,
path: []const u8,
/// What the last build wrote to stderr: the cache's timing lines, and what a
/// check that failed found.
log: []const u8,
/// The last build's compile errors.
errors: []const u8,
/// The functions with code that the last build analyzed again, by the names
/// of their symbols, or null if it did not replay the one before.
redone: ?[]const []const u8,
/// Whether to leave printing the log of a build that failed to the test.
quiet: bool,
/// What builds use in place of the disk, if not it (`Faults`).
io: ?Io,
/// What builds allocate from.
gpa: Allocator,

pub fn init(p: *Project, arena: Allocator) !void {
    p.* = .{ .arena = arena, .threaded = .init(std.heap.smp_allocator, .{ .stack_size = stack_size }), .tmp = testing.tmpDir(.{}), .path = undefined, .log = "", .errors = "", .redone = null, .quiet = false, .io = null, .gpa = std.heap.smp_allocator };
    p.path = try p.tmp.dir.realPathFileAlloc(p.threaded.io(), ".", arena);
    for (stub.files) |f| try p.write(try arena.print("lib/{s}", .{f.path}), f.bytes);
}

pub fn deinit(p: *Project) void {
    p.tmp.cleanup();
    p.threaded.deinit();
    p.* = undefined;
}

/// Runs `check` on a project of its own.
pub fn with(comptime check: fn (*Project) anyerror!void) !void {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    var project: Project = undefined;
    try project.init(pool.allocator());
    defer project.deinit();
    try check(&project);
}

pub fn write(p: *Project, path: []const u8, bytes: []const u8) !void {
    const io = p.threaded.io();
    if (Io.Dir.path.dirname(path)) |dir| try p.tmp.dir.createDirPath(io, dir);
    try p.tmp.dir.writeFile(io, .{ .sub_path = path, .data = bytes });
}

pub fn delete(p: *Project, path: []const u8) !void {
    try p.tmp.dir.deleteTree(p.threaded.io(), path);
}

pub fn at(p: *Project, path: []const u8) ![]const u8 {
    return Io.Dir.path.join(p.arena, &.{ p.path, path });
}

/// What a command starts with, each time its own: the driver keeps what it
/// allocates in `arena`.
pub fn process(p: *Project) !std.process.Init {
    const arena = try p.arena.create(std.heap.ArenaAllocator);
    arena.* = .init(p.arena);
    const environ = try p.arena.create(std.process.Environ.Map);
    environ.* = try testing.environ.createMap(p.arena);
    var start: std.process.Init = undefined;
    start.io = p.io orelse p.threaded.io();
    start.gpa = p.gpa;
    start.arena = arena;
    start.environ_map = environ;
    return start;
}

/// `args` with the project's directories.
pub fn commandLine(p: *Project, command: core.options.Command, local: []const u8, args: []const []const u8) ![]const []const u8 {
    const name = switch (command) {
        .build_exe => "build-exe",
        .build_obj => "build-obj",
        .build_lib => "build-lib",
        .@"test" => "test",
        else => unreachable,
    };
    return std.mem.concat(p.arena, []const u8, &.{ &.{ "bs", name, "--zig-lib-dir", try p.at("lib"), "--cache-dir", try p.at(local), "--global-cache-dir", try p.at("global") }, args });
}

pub fn parse(start: *const std.process.Init, command: core.options.Command, args: []const []const u8) !core.options.Options {
    const opts = try core.options.parseOptions(start.arena.allocator(), start.io, start.environ_map, .modes, command, args[2..]);
    try testing.expectEqual(null, opts.unsupported);
    try testing.expectEqual(null, opts.link_error);
    return opts;
}

// ast-grep-ignore: public-struct-field-default -- options bag: each test sets what it is about
pub const Options = struct {
    verify: bool = true,
    eager: bool = false,
    /// Whether a first build may replay another program's.
    donors: bool = true,
    /// Files are taken to be older than what the cache trusts a stat of.
    settled: bool = false,
    command: core.options.Command = .build_exe,
    target: []const u8 = "x86_64-linux",
    modules: []const core.Frontend.ModuleArg = &.{},
    deps: []const []const u8 = &.{},
    /// The root module's `-M` name.
    name: []const u8 = "root",
    /// Compilations with other local caches share the global one.
    local: []const u8 = "local",
    output: []const u8 = "out",
    /// Built from this directory, by a path relative to it.
    cwd: ?[]const u8 = null,
    cpu: []const u8 = "baseline",
    /// The root module's flags, and the others'.
    flags: []const []const u8 = &.{},
    module_flags: []const []const u8 = &.{},
    /// `BS_THREADS`, or one per core.
    threads: ?[]const u8 = null,
    /// `BS_SCHED_FUZZ`.
    schedule: ?[]const u8 = null,
    /// Linked as the file of the same name.
    object: ?[]const u8 = null,
    library: ?[]const u8 = null,
    /// C and assembly.
    sources: []const []const u8 = &.{},
};

/// For programs that link libc, whose C and headers the stub lib lacks.
pub fn addLibc(p: *Project) !void {
    for ([_][]const u8{ "libc", "include" }) |dir| try p.tmp.dir.symLink(p.threaded.io(), try p.arena.print("{s}/{s}", .{ stub.real_dir, dir }), try p.arena.print("lib/{s}", .{dir}), .{ .is_directory = true });
}

/// Builds without the cache.
pub fn full(p: *Project, program: []const u8, options: Options) !void {
    try p.wholly(program, options, .off);
}

/// Builds in full and compares with the last build, whose error codes it
/// keeps.
pub fn verify(p: *Project, program: []const u8, options: Options) !void {
    try p.wholly(program, options, .full);
}

fn wholly(p: *Project, program: []const u8, options: Options, mode: Mode) !void {
    _ = p.compile(program, options, mode, options.output) catch |err| {
        if (!p.quiet or err != error.CompileErrors) print("{s}{s}\n", .{ p.log, p.errors });
        return err;
    };
}

/// How a build uses the cache. `full` compares its nodes with the last
/// build's, which replayed the one before.
const Mode = enum { cached, full, off };

/// Returns the errors, or null for a build that succeeded. Its output is
/// the edit build's, also after a build in full checked it.
pub fn build(p: *Project, program: []const u8, options: Options) !?[]const u8 {
    const replayed = p.compile(program, options, .cached, options.output) catch |err| {
        const found = try p.failure(err);
        return found;
    };
    if (replayed and options.verify) {
        const said = p.log;
        const edited = try p.read(options.output);
        _ = p.compile(program, options, .full, options.output) catch |err| {
            const found = try p.failure(err);
            if (!p.quiet) print("the edit build accepted what a full build refuses:\n{s}\n", .{found});
            return error.EditBuildAccepted;
        };
        p.log = said;
        if (!std.mem.eql(u8, edited, try p.read(options.output))) try p.write(options.output, edited);
    }
    return null;
}

fn failure(p: *Project, err: anyerror) ![]const u8 {
    if (err == error.CompileErrors) return p.errors;
    if (!p.quiet) print("{s}\n", .{p.log});
    return err;
}

/// Returns whether the build replayed the last one.
fn compile(p: *Project, program: []const u8, options: Options, mode: Mode, output: []const u8) !bool {
    const start = try p.process();
    const io = start.io;
    const cwd = try std.process.currentPathAlloc(io, p.arena);
    if (options.cwd) |dir| try std.process.setCurrentPath(io, try p.at(dir));
    defer std.process.setCurrentPath(io, cwd) catch @panic("unable to restore the working directory");

    var args: std.ArrayList([]const u8) = .empty;
    try args.appendSlice(p.arena, &.{ "-target", options.target, "-mcpu", options.cpu, "-fno-sanitize-c", try p.arena.print("-femit-bin={s}", .{try p.at(output)}) });
    if (options.command == .@"test") try args.append(p.arena, "--test-no-exec");
    try args.appendSlice(p.arena, options.flags);
    for (options.sources) |path| try args.append(p.arena, try p.at(path));
    for (options.deps) |dep| try args.appendSlice(p.arena, &.{ "--dep", dep });
    try args.append(p.arena, try p.arena.print("-M{s}={s}", .{ options.name, if (options.cwd == null) try p.at(program) else program }));
    for (options.modules) |m| {
        try args.appendSlice(p.arena, options.module_flags);
        for (m.deps) |dep| try args.appendSlice(p.arena, &.{ "--dep", dep });
        try args.append(p.arena, try p.arena.print("-M{s}={s}", .{ m.name, try p.at(m.path) }));
    }
    for ([_]?[]const u8{ options.object, options.library }, [_][]const u8{ "object.o", "libshared.so" }) |input, name| if (input) |bytes| {
        try p.write(name, bytes);
        try args.append(p.arena, try p.at(name));
    };

    const env = start.environ_map;
    try env.put("BS_CACHE_TIMING", "1");
    try env.put("BS_CACHE_CHECK", "1");
    if (options.eager) try env.put("BS_CACHE_REPLAY", "eager");
    if (mode == .off) try env.put("BS_CACHE", "off");
    if (!options.donors) try env.put("BS_CACHE_DONOR", "off");
    if (options.threads) |n| try env.put("BS_THREADS", n);
    if (options.schedule) |s| try env.put("BS_SCHED_FUZZ", s);

    const line = try p.commandLine(options.command, options.local, args.items);
    const captured: Captured = .begin();
    defer p.log = captured.end(p.arena) catch @panic("unable to read the log");
    const job: core.compilation.Job = try .init(start, line, try parse(&start, options.command, line));
    const out_path = job.opts.emit_bin.path;
    var cache = job.openCache(out_path);
    defer if (cache) |*c| c.close();
    if (cache) |*c| {
        c.exits = false;
        if (options.settled) c.build_start.nanoseconds += 10 * std.time.ns_per_s;
        if (mode == .full) c.verify = .full;
    }
    switch (try core.compilation.compile(start, &job, if (cache) |*c| c else null, out_path, null, .none, null)) {
        .ok => {},
        .errors => |errors| {
            var text: Io.Writer.Allocating = .init(p.arena);
            try core.diag.render(&text.writer, errors, .text);
            p.errors = text.written();
            return error.CompileErrors;
        },
    }
    const c = if (cache) |*c| c else return false;
    if (c.check_failed.load(.monotonic)) return error.CacheGaps;
    p.redone = try p.functionsRedone(c);
    return c.replay != null;
}

fn functionsRedone(p: *Project, c: *const core.Incremental) !?[]const []const u8 {
    const r = c.replay orelse return null;
    var names: std.ArrayList([]const u8) = .empty;
    for (r.state, 0..) |state, i| {
        const n: u32 = @intCast(i);
        if (state != .red or r.dead.isSet(n) or r.m.node(n).tag != @backingInt(core.Incremental.Tag.func)) continue;
        const atoms = r.m.atomNames(n);
        if (atoms.names.len != 0) try names.append(p.arena, try p.arena.dupe(u8, atoms.name(0)));
    }
    return names.items;
}

/// Builds through the cache, which must say `log`, and expects the bytes of
/// a build without it.
pub fn expectFull(p: *Project, program: []const u8, options: Options, log: []const u8) !void {
    if (try p.build(program, options)) |errors| {
        print("{s}\n", .{errors});
        return error.CompileErrors;
    }
    try p.expectLog(log);
    const said = p.log;
    defer p.log = said;
    var other = options;
    other.output = "full";
    try p.full(program, other);
    if (!std.mem.eql(u8, try p.read("full"), try p.read(options.output))) return error.OutputDiffers;
}

pub fn read(p: *Project, path: []const u8) ![]const u8 {
    return p.tmp.dir.readFileAlloc(p.threaded.io(), path, p.arena, .unlimited);
}

/// Builds a program that must compile and runs it.
pub fn result(p: *Project, program: []const u8, options: Options) !std.process.RunResult {
    if (try p.build(program, options)) |errors| {
        print("{s}\n", .{errors});
        return error.CompileErrors;
    }
    return std.process.run(p.arena, p.threaded.io(), .{ .argv = &.{try p.at(options.output)} });
}

pub fn expectExit(p: *Project, program: []const u8, options: Options, code: u8) !void {
    const got = try p.result(program, options);
    try testing.expectEqualStrings("", got.stderr);
    try testing.expectEqual(std.process.Child.Term{ .exited = code }, got.term);
}

pub fn expectErrors(p: *Project, program: []const u8, options: Options, text: []const u8) !void {
    const errors = try p.build(program, options) orelse return error.Compiled;
    try expectContains(errors, text);
}

pub fn expectLog(p: *const Project, text: []const u8) !void {
    try expectContains(p.log, text);
}

/// An edit build that analyzed what the edit reaches linked the rest from
/// the last build's record.
pub fn expectLazy(p: *const Project, lazy: bool) !void {
    if (lazy == (std.mem.find(u8, p.log, "from the manifest") != null)) return;
    print("expected {s} build:\n{s}\n", .{ if (lazy) "a lazy" else "an eager", p.log });
    return error.TestUnexpectedReplay;
}

pub fn expectContains(text: []const u8, part: []const u8) !void {
    if (std.mem.find(u8, text, part) != null) return;
    print("expected '{s}' in:\n{s}\n", .{ part, text });
    return error.TestExpectedContains;
}

/// The cache prints with `std.debug.print`: its lines go to a file in
/// memory while a build runs.
const Captured = struct {
    stderr: i32,
    file: i32,

    fn begin() Captured {
        const c: Captured = .{ .stderr = @intCast(linux.dup(2)), .file = @intCast(linux.memfd_create("log", linux.MFD.CLOEXEC)) };
        _ = linux.dup2(c.file, 2);
        return c;
    }

    fn end(c: Captured, arena: Allocator) ![]const u8 {
        _ = linux.dup2(c.stderr, 2);
        _ = linux.close(c.stderr);
        defer _ = linux.close(c.file);
        const bytes = try arena.alloc(u8, linux.lseek(c.file, 0, linux.SEEK.END));
        if (bytes.len != 0 and linux.pread(c.file, bytes.ptr, bytes.len, 0) != bytes.len) return error.ShortRead;
        return bytes;
    }
};
