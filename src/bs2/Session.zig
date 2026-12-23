//! bs2's compiler: bs's own compiler (src/Core.zig), in one of two ways.
//! Without a cache the session touches no disk: the compiler runs on its
//! own thread with an `Io` whose file reads wait until the driver supplies
//! the file, and the image stays in memory. With a cache the compiler reads
//! the sources, the cache and the last output itself, because an edit build
//! is fast only if it does not wait for anyone.

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const File = Io.File;
const Allocator = std.mem.Allocator;

const core = @import("core");
const Diagnostic = @import("diagnostic");
const import_path = @import("import_path");

pub const Session = @This();

pub const Core = core;

pub const LinkInput = struct {
    name: []const u8,
    bytes: []const u8,
    /// An archive's position among the objects. Null: after all of them.
    objects_before: ?usize = null,
};

gpa: Allocator,
/// What the build is for, with its CPU. Everything that depends on the
/// target derives from it: bs's own target (`Core.Target`), the `builtin`
/// modules, the cache's key (`cacheTarget`).
target: std.Target = undefined,
/// `-fno-llvm`, which changes `builtin.zig_backend` on aarch64.
no_llvm: bool = false,
single_threaded: bool = false,
link_libc: bool = false,
/// With a mode other than Debug, `finish` returns LLVM IR, not an image.
optimize: std.lang.Optimize = .debug,
/// No debug info in a release mode.
strip: bool = false,
/// What LLVM is told about the program.
facts: core.llvm.Facts = .{},
/// The program is compiler_rt itself (`lib/compiler_rt.zig`).
compiler_rt: bool = false,
run: ?*Run = null,
/// The failed build's diagnostics, until the next `start` or `deinit`.
arena: std.heap.ArenaAllocator,
diagnostics: []const Diagnostic = &.{},
/// The Zig sources and embedded files the build read, absolute or relative
/// to the working directory, for the same time.
inputs: std.array_hash_map.String(void) = .empty,
/// The program's own checks, if the request asked, for the same time.
checks: []const core.Check = &.{},

/// Where the generated `builtin` modules are without a cache. Not a path
/// the driver is asked for.
const builtin_dir = "/bs2-builtin/";
/// Handles from here on are indexes into `Run.files`.
const first_handle = 1 << 30;
/// As bs's own threads (src/main.zig).
const stack_size = 60 << 20;

pub const Request = struct {
    zig_lib_dir: []const u8,
    /// The root file, as the driver opens it.
    root: []const u8,
    output: std.lang.OutputMode,
    /// Only the diagnostics matter: undefined symbols are fine.
    check: bool = false,
    entry: ?[]const u8 = null,
    tests: ?[]const []const u8 = null,
    /// The first is the root module; empty for a lone file.
    modules: import_path.Modules = .empty,
    /// `modules`' root files.
    module_roots: []const []const u8 = &.{},
    objects: []const LinkInput = &.{},
    archives: []const LinkInput = &.{},
    /// `checks` after `finish`; no cache.
    unproven: bool = false,
    /// Null: a full build, whose image `finish` returns.
    cache: ?core.Cache = null,
};

pub fn init(gpa: Allocator) Session {
    return .{ .gpa = gpa, .arena = .init(gpa) };
}

pub fn deinit(s: *Session) void {
    s.cancel();
    s.arena.deinit();
    s.* = undefined;
}

pub fn linkMode(s: *const Session, output: std.lang.OutputMode) std.lang.LinkMode {
    if (s.target.os.tag == .macos) return .dynamic;
    return if (s.link_libc and s.target.abi == .gnu and output == .Exe) .dynamic else .static;
}

/// As upstream's defaults, which take LLVM for a release mode.
fn backend(s: *const Session) std.lang.CompilerBackend {
    if (s.optimize != .debug) return .stage2_llvm;
    return core.Target.of(&s.target).?.backend(s.no_llvm);
}

/// `Core.Cache.target`: no two targets, CPUs or backends share a cache entry.
pub fn cacheTarget(s: *const Session, arena: Allocator) ![]const u8 {
    var name: std.ArrayList(u8) = .empty;
    try name.print(arena, "{s}@{s}", .{ core.Target.of(&s.target).?.name(), s.target.cpu.model.name });
    for (s.target.cpu.features.ints) |word| try name.print(arena, ":{x}", .{word});
    try name.print(arena, "={t}", .{s.backend()});
    return name.items;
}

/// Starts a build and returns the first file it needs, absolute or relative
/// to the working directory as the request's paths are, or null once
/// analysis succeeded. A cached build is complete by then. The request is
/// borrowed until `finish` or `cancel`.
pub fn start(s: *Session, request: Request) !?[]const u8 {
    if (s.run != null) return error.Busy;
    const target = core.Target.of(&s.target) orelse return error.UnsupportedTarget;
    if (s.optimize != .debug and target != .x86_64_linux) return error.UnsupportedTarget;
    _ = s.arena.reset(.retain_capacity);
    s.diagnostics = &.{};
    s.inputs = .empty;
    s.checks = &.{};
    const r = try s.gpa.create(Run);
    r.* = .{ .session = s, .request = request, .arena = .init(s.gpa), .threaded = undefined, .thread = undefined };
    r.threaded = .init(s.gpa, .{ .stack_size = stack_size });
    r.options = r.resolve() catch |err| {
        r.destroy();
        return err;
    };
    r.thread = std.Thread.spawn(.{ .stack_size = stack_size }, Run.main, .{r}) catch |err| {
        r.destroy();
        return err;
    };
    s.run = r;
    return s.next();
}

/// Answers the current request, copying `bytes`. Returns the next, or null
/// once analysis succeeded.
pub fn supply(s: *Session, bytes: []const u8) !?[]const u8 {
    const r = s.run.?;
    try r.answer(.{ .ready = try r.arena.allocator().dupe(u8, bytes) });
    return s.next();
}

/// Answers the current request with the driver's error. The compiler says
/// where the file was wanted.
pub fn fail(s: *Session, err: anyerror) !?[]const u8 {
    try s.run.?.answer(.{ .failed = switch (err) {
        error.IsDir => error.IsDir,
        error.AccessDenied => error.AccessDenied,
        else => error.FileNotFound,
    } });
    return s.next();
}

fn next(s: *Session) !?[]const u8 {
    const r = s.run.?;
    switch (r.wait()) {
        .file => |path| return path,
        .analyzed => return null,
        .done => {
            if (r.result catch null) |_| return null;
            defer s.cancel();
            _ = try r.result;
            return error.AnalysisFailed;
        },
    }
}

/// Links the analyzed program in memory, or returns its LLVM IR in a
/// release mode. The caller owns the bytes. Null
/// if the build had a cache: its image is in the cache's `output`.
pub fn finish(s: *Session) !?[]u8 {
    const r = s.run orelse return error.Idle;
    defer s.cancel();
    r.decide(.link);
    std.debug.assert(r.wait() == .done);
    const result = try r.result orelse return error.LinkFailed;
    r.result = @as(?core.Result, null);
    return switch (result) {
        .image, .llvm_ir => |bytes| bytes,
        .written => null,
    };
}

/// Whether the cached build that just succeeded found nothing changed.
pub fn unchanged(s: *const Session) bool {
    const result = (s.run.?.result catch return false) orelse return false;
    return result == .written and result.written.unchanged;
}

pub fn cancel(s: *Session) void {
    const r = s.run orelse return;
    r.decide(.stop);
    r.thread.join();
    // `next` or `finish` already returned an error.
    if (r.result catch null) |result| switch (result) {
        .image, .llvm_ir => |bytes| s.gpa.free(bytes),
        .written => {},
    };
    r.destroy();
    s.run = null;
}

const Run = struct {
    session: *Session,
    request: Request,
    options: core.Options = undefined,
    cwd: []const u8 = undefined,
    arena: std.heap.ArenaAllocator,
    /// The compiler's `Io` is this one with its file reads replaced, which
    /// find the run by this field's address.
    threaded: Io.Threaded,
    thread: std.Thread,
    mutex: Io.Mutex = .init,
    changed: Io.Condition = .init,
    /// By the compiler's path, in the order it asked. The first `asked` are
    /// answered.
    files: std.array_hash_map.String(Answer) = .empty,
    asked: usize = 0,
    analyzed_ok: bool = false,
    decision: enum { none, link, stop } = .none,
    finished: bool = false,
    result: anyerror!?core.Result = @as(?core.Result, null),

    const Answer = union(enum) { wanted, ready: []const u8, failed: ReadError };
    const ReadError = error{ IsDir, AccessDenied, FileNotFound };
    const Event = union(enum) { file: []const u8, analyzed, done };

    fn destroy(r: *Run) void {
        const gpa = r.session.gpa;
        r.threaded.deinit();
        r.arena.deinit();
        gpa.destroy(r);
    }

    fn resolve(r: *Run) !core.Options {
        const s = r.session;
        const arena = r.arena.allocator();
        const is_test = r.request.tests != null;
        const output: core.Builtin.OutputMode = switch (r.request.output) {
            .Exe => .Exe,
            .Obj => .Obj,
            .Lib => .Lib,
        };
        const exe = output == .Exe;
        const modules = r.request.modules;
        const single_threaded = if (modules.count() != 0) modules.values()[0].single_threaded orelse s.single_threaded else s.single_threaded;
        const libc = exe and s.link_libc;
        const real = r.threaded.io();
        r.cwd = try std.process.currentPathAlloc(real, arena);
        var dirs: [2][]const u8 = .{ builtin_dir ++ "multi", builtin_dir ++ "single" };
        for (&dirs, [_]bool{ false, true }) |*dir, single| {
            // Zig links the C runtime, so the start code comes from its crt1.
            const builtin_options: core.Builtin.Options = .{
                .output_mode = output,
                .is_test = is_test,
                .single_threaded = single,
                .glibc = if (s.link_libc and s.target.abi == .gnu) s.target.os.version_range.linux.glibc else null,
                .musl = s.link_libc and s.target.abi == .musl,
                .start_code = false,
                .linux = if (s.target.os.tag == .linux) s.target else null,
                .macos = if (s.target.os.tag == .macos) s.target.os.version_range.semver else core.Builtin.macos_default,
                .cpu = s.target.cpu,
                .target = core.Target.of(&s.target).?,
                .optimize = s.optimize,
                .zig_backend = s.backend(),
                .error_tracing = s.optimize == .debug,
                .valgrind = s.optimize == .debug,
                .strip = s.strip,
            };
            if (r.request.cache) |c| {
                dir.* = try core.Builtin.writeToCache(arena, real, try Dir.path.join(arena, &.{ c.dirs.global, "bs" }), builtin_options);
            } else {
                try r.files.put(arena, try arena.print("{s}/builtin.zig", .{dir.*}), .{ .ready = try core.Builtin.generate(arena, builtin_options) });
                r.asked += 1;
            }
        }
        const root = r.request.root;
        const args = try arena.alloc(core.Frontend.ModuleArg, modules.count() -| 1);
        const others = modules.count() - args.len;
        for (args, modules.keys()[others..], modules.values()[others..], r.request.module_roots[others..]) |*arg, name, m, path| arg.* = .{
            .name = name,
            .path = path,
            .deps = try depArgs(arena, m.deps),
            .builtin_dir = if ((m.single_threaded orelse single_threaded) == single_threaded) null else dirs[@intFromBool(!single_threaded)],
        };
        const release = s.optimize != .debug;
        const inputs = try arena.alloc(core.Input, if (exe and !libc and !r.request.check and !release) r.request.objects.len + r.request.archives.len else 0);
        if (inputs.len != 0) {
            var i: usize = 0;
            var o: usize = 0;
            for (r.request.archives) |a| {
                while (o < (a.objects_before orelse r.request.objects.len)) : (o += 1) {
                    inputs[i] = .{ .name = r.request.objects[o].name, .bytes = r.request.objects[o].bytes, .archive = false };
                    i += 1;
                }
                inputs[i] = .{ .name = a.name, .bytes = a.bytes, .archive = true };
                i += 1;
            }
            for (r.request.objects[o..]) |obj| {
                inputs[i] = .{ .name = obj.name, .bytes = obj.bytes, .archive = false };
                i += 1;
            }
        }
        return .{
            .zig_lib_dir = r.request.zig_lib_dir,
            .frontend = .{
                .root_src_path = if (is_test) try Dir.path.join(arena, &.{ r.request.zig_lib_dir, "compiler", "test_runner.zig" }) else root,
                .main_src_path = if (is_test) root else null,
                .builtin_dir = dirs[@intFromBool(single_threaded)],
                .root_name = if (modules.count() != 0) modules.keys()[0] else "root",
                .root_deps = if (modules.count() != 0) try depArgs(arena, modules.values()[0].deps) else &.{},
                .modules = args,
                .c_runtimes = inputs.len != 0,
                .optimize = s.optimize,
                .error_tracing = !release,
                .no_builtin = s.compiler_rt,
            },
            .target = s.target,
            .backend = s.backend(),
            .output = output,
            .object = !exe or libc or r.request.check,
            .link_libc = libc,
            .single_threaded = single_threaded,
            .is_test = is_test,
            .test_filters = r.request.tests orelse &.{},
            .entry = r.request.entry,
            .inputs = inputs,
            .unproven = r.request.unproven,
            .cache = r.request.cache,
            .release = if (release) .{
                .safe = s.optimize == .safe,
                .facts = s.facts,
                .comp_dir = r.cwd,
                .no_builtin = s.compiler_rt,
                .executable = exe and !libc,
                .debug_info = !s.compiler_rt and !s.strip,
                .unwind_tables = !s.compiler_rt,
            } else null,
        };
    }

    fn depArgs(arena: Allocator, deps: import_path.Deps) ![]const []const u8 {
        const out = try arena.alloc([]const u8, deps.count());
        for (out, deps.keys(), deps.values()) |*arg, name, module| arg.* = try arena.print("{s}={s}", .{ name, module });
        return out;
    }

    // -- The compiler's thread --------------------------------------------

    fn main(r: *Run) void {
        var arena: std.heap.ArenaAllocator = .init(r.session.gpa);
        defer arena.deinit();
        const result = core.compile(r.session.gpa, arena.allocator(), if (r.request.cache != null) r.threaded.io() else r.io(), &r.options, r);
        const real = r.threaded.io();
        r.mutex.lockUncancelable(real);
        defer r.mutex.unlock(real);
        r.result = result;
        r.finished = true;
        r.changed.broadcast(real);
    }

    /// Called by the compiler: waits for `finish` or `cancel`.
    pub fn analyzed(r: *Run) !bool {
        const real = r.threaded.io();
        r.mutex.lockUncancelable(real);
        defer r.mutex.unlock(real);
        r.analyzed_ok = true;
        r.changed.broadcast(real);
        while (r.decision == .none) r.changed.waitUncancelable(real, &r.mutex);
        return r.decision == .link;
    }

    /// Called by the compiler with each input, some more than once.
    pub fn input(r: *Run, path: []const u8) !void {
        if (std.mem.startsWith(u8, path, builtin_dir)) return;
        const arena = r.session.arena.allocator();
        const entry = try r.session.inputs.getOrPut(arena, path);
        if (!entry.found_existing) entry.key_ptr.* = try arena.dupe(u8, path);
    }

    /// Called by the compiler with the program's checks.
    pub fn checked(r: *Run, checks: []const core.Check) !void {
        const out = try r.session.arena.allocator().dupe(core.Check, checks);
        for (out) |*c| c.path = try r.session.arena.allocator().dupe(u8, c.path);
        r.session.checks = out;
    }

    /// Called by the compiler with the errors of a failed build.
    pub fn failed(r: *Run, diags: []const core.diag.Diagnostic) !void {
        const arena = r.session.arena.allocator();
        const out = try arena.alloc(Diagnostic, diags.len);
        for (out, diags) |*d, from| {
            var notes: std.ArrayList(Diagnostic.Note) = .empty;
            for (from.notes) |n| {
                const loc = n.loc orelse from.loc orelse continue;
                try notes.append(arena, .{
                    .at = try r.site(arena, loc),
                    .message = try arena.dupe(u8, n.msg),
                });
            }
            d.* = .{
                .at = if (from.loc) |loc| try r.site(arena, loc) else .{ .file = r.request.root },
                .message = try arena.dupe(u8, from.msg),
                .notes = notes.items,
                .compile_log = if (from.log.len == 0) "" else try arena.print("{s}\n", .{try std.mem.join(arena, "\n", from.log)}),
            };
        }
        r.session.diagnostics = out;
    }

    fn site(r: *const Run, arena: Allocator, loc: core.diag.Loc) !Diagnostic.Site {
        return .{
            // `diag.Paths` shows a file of the lib directory relative to it.
            .file = if (!loc.in_lib or Dir.path.isAbsolute(loc.path)) try arena.dupe(u8, loc.path) else try Dir.path.join(arena, &.{ r.request.zig_lib_dir, loc.path }),
            .line = loc.line,
            .column = loc.col,
            .span = .{ .start = loc.start, .main = loc.main, .end = loc.end },
        };
    }

    // -- The driver's thread ------------------------------------------------

    fn wait(r: *Run) Event {
        const real = r.threaded.io();
        r.mutex.lockUncancelable(real);
        defer r.mutex.unlock(real);
        while (true) {
            if (r.finished) return .done;
            if (r.asked < r.files.count()) return .{ .file = r.files.keys()[r.asked] };
            if (r.analyzed_ok and r.decision == .none) return .analyzed;
            r.changed.waitUncancelable(real, &r.mutex);
        }
    }

    fn answer(r: *Run, with: Answer) !void {
        const real = r.threaded.io();
        r.mutex.lockUncancelable(real);
        defer r.mutex.unlock(real);
        r.files.values()[r.asked] = with;
        r.asked += 1;
        r.changed.broadcast(real);
    }

    fn decide(r: *Run, decision: @FieldType(Run, "decision")) void {
        const real = r.threaded.io();
        r.mutex.lockUncancelable(real);
        defer r.mutex.unlock(real);
        r.decision = decision;
        r.changed.broadcast(real);
    }

    // -- The compiler's Io, without a cache ------------------------------------

    fn io(r: *Run) Io {
        const real = r.threaded.io();
        const vtable = struct {
            var table: Io.VTable = undefined;
        };
        vtable.table = real.vtable.*;
        vtable.table.dirOpenFile = openFile;
        vtable.table.dirStatFile = statFile;
        vtable.table.dirRealPathFile = realPathFile;
        vtable.table.fileStat = fileStat;
        vtable.table.fileLength = length;
        vtable.table.fileClose = close;
        vtable.table.fileReadPositional = readPositional;
        return .{ .userdata = real.userdata, .vtable = &vtable.table };
    }

    fn of(userdata: ?*anyopaque) *Run {
        const threaded: *Io.Threaded = @ptrCast(@alignCast(userdata.?));
        return @fieldParentPtr("threaded", threaded);
    }

    /// The index of the file at `path`, once the driver answered for it.
    fn fetch(r: *Run, path: []const u8) ReadError!usize {
        const real = r.threaded.io();
        r.mutex.lockUncancelable(real);
        defer r.mutex.unlock(real);
        const index = r.files.getIndex(path) orelse index: {
            const arena = r.arena.allocator();
            const key = arena.dupe(u8, path) catch return error.FileNotFound;
            r.files.put(arena, key, .wanted) catch return error.FileNotFound;
            r.changed.broadcast(real);
            break :index r.files.count() - 1;
        };
        while (true) switch (r.files.values()[index]) {
            .ready => return index,
            .failed => |err| return err,
            .wanted => {
                if (r.decision == .stop) return error.FileNotFound;
                r.changed.waitUncancelable(real, &r.mutex);
            },
        };
    }

    fn contents(r: *Run, index: usize) []const u8 {
        const real = r.threaded.io();
        r.mutex.lockUncancelable(real);
        defer r.mutex.unlock(real);
        return r.files.values()[index].ready;
    }

    fn contentsOf(userdata: ?*anyopaque, file: File) []const u8 {
        return of(userdata).contents(@intCast(file.handle - first_handle));
    }

    fn openFile(userdata: ?*anyopaque, _: Dir, path: []const u8, _: Dir.OpenFileOptions) File.OpenError!File {
        return .{ .handle = first_handle + @as(i32, @intCast(try of(userdata).fetch(path))), .flags = .{ .nonblocking = false } };
    }

    fn statFile(userdata: ?*anyopaque, _: Dir, path: []const u8, _: Dir.StatFileOptions) Dir.StatFileError!File.Stat {
        const r = of(userdata);
        return statOf(r.contents(try r.fetch(path)));
    }

    /// Without looking for symbolic links.
    fn realPathFile(userdata: ?*anyopaque, _: Dir, path: []const u8, buffer: []u8) Dir.RealPathFileError!usize {
        var fixed: std.heap.FixedBufferAllocator = .init(buffer);
        const absolute = Dir.path.resolveAllocPosix(fixed.allocator(), &.{ of(userdata).cwd, path }) catch return error.NameTooLong;
        std.mem.copyForwards(u8, buffer[0..absolute.len], absolute);
        return absolute.len;
    }

    fn fileStat(userdata: ?*anyopaque, file: File) File.StatError!File.Stat {
        return statOf(contentsOf(userdata, file));
    }

    fn statOf(bytes: []const u8) File.Stat {
        return .{ .inode = 0, .nlink = 1, .size = bytes.len, .permissions = .default_file, .kind = .file, .atime = null, .mtime = .zero, .ctime = .zero, .block_size = 1 };
    }

    fn length(userdata: ?*anyopaque, file: File) File.LengthError!u64 {
        return contentsOf(userdata, file).len;
    }

    fn close(_: ?*anyopaque, _: []const File) void {}

    fn readPositional(userdata: ?*anyopaque, file: File, data: []const []u8, offset: u64) File.ReadPositionalError!usize {
        const bytes = contentsOf(userdata, file);
        var at: usize = @intCast(@min(offset, bytes.len));
        const begin = at;
        for (data) |buffer| {
            const n = @min(buffer.len, bytes.len - at);
            @memcpy(buffer[0..n], bytes[at..][0..n]);
            at += n;
        }
        return at - begin;
    }
};
