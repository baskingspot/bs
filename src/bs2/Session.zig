//! Compiles a program from memory with bs's compiler (src/Core.zig), for
//! tests. The session touches no disk: the compiler runs on its own thread
//! with an `Io` whose file reads wait until the caller supplies the file,
//! and the image stays in memory. `bs2`'s commands compile through
//! `compilation.zig` instead, which has the cache.

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const File = Io.File;
const Allocator = std.mem.Allocator;

const core = @import("core");

pub const Session = @This();

gpa: Allocator,
/// What the build is for, with its CPU.
target: std.Target = undefined,
single_threaded: bool = false,
link_libc: bool = false,
/// With a mode other than Debug, `finish` returns LLVM IR, not an image.
optimize: std.lang.Optimize = .debug,
/// No debug info in a release mode.
strip: bool = false,
/// What LLVM is told about the program.
facts: core.llvm.Facts = .{},
run: ?*Run = null,
/// The failed build's diagnostics, until the next `start` or `deinit`.
arena: std.heap.ArenaAllocator,
diagnostics: []const core.diag.Diagnostic = &.{},
/// The Zig sources and embedded files the build read, absolute or relative
/// to the working directory, for the same time.
inputs: std.array_hash_map.String(void) = .empty,

/// Where the generated `builtin` module is. Not a path the caller is asked
/// for.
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
    root_deps: []const []const u8 = &.{},
    modules: []const core.Frontend.ModuleArg = &.{},
    /// An executable's objects and archives, in link order.
    inputs: []const core.Input = &.{},
};

pub fn init(gpa: Allocator) Session {
    return .{ .gpa = gpa, .arena = .init(gpa) };
}

pub fn deinit(s: *Session) void {
    s.cancel();
    s.arena.deinit();
    s.* = undefined;
}

/// As upstream's defaults, which take LLVM for a release mode.
fn backend(s: *const Session) std.lang.CompilerBackend {
    if (s.optimize != .debug) return .stage2_llvm;
    return core.Target.of(&s.target).?.backend(false);
}

/// Starts a build and returns the first file it needs, absolute or relative
/// to the working directory as the request's paths are, or null once
/// analysis succeeded. The request is
/// borrowed until `finish` or `cancel`.
pub fn start(s: *Session, request: Request) !?[]const u8 {
    if (s.run != null) return error.Busy;
    const target = core.Target.of(&s.target) orelse return error.UnsupportedTarget;
    if (s.optimize != .debug and target != .x86_64_linux) return error.UnsupportedTarget;
    _ = s.arena.reset(.retain_capacity);
    s.diagnostics = &.{};
    s.inputs = .empty;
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
/// release mode. The caller owns the bytes.
pub fn finish(s: *Session) ![]u8 {
    const r = s.run orelse return error.Idle;
    defer s.cancel();
    r.decide(.link);
    std.debug.assert(r.wait() == .done);
    const result = try r.result orelse return error.LinkFailed;
    r.result = @as(?core.Result, null);
    return switch (result) {
        .image, .llvm_ir => |bytes| bytes,
    };
}

pub fn cancel(s: *Session) void {
    const r = s.run orelse return;
    r.decide(.stop);
    r.thread.join();
    // `next` or `finish` already returned an error.
    if (r.result catch null) |result| switch (result) {
        .image, .llvm_ir => |bytes| s.gpa.free(bytes),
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
        const libc = exe and s.link_libc;
        const real = r.threaded.io();
        r.cwd = try std.process.currentPathAlloc(real, arena);
        const release = s.optimize != .debug;
        try r.files.put(arena, builtin_dir ++ "builtin.zig", .{
            .ready = try core.Builtin.generate(arena, .{
                .output_mode = output,
                .is_test = is_test,
                .single_threaded = s.single_threaded,
                .glibc = if (s.link_libc and s.target.abi == .gnu) s.target.os.version_range.linux.glibc else null,
                .musl = s.link_libc and s.target.abi == .musl,
                // The C runtime comes with a later link.
                .start_code = false,
                .linux = if (s.target.os.tag == .linux) s.target else null,
                .macos = if (s.target.os.tag == .macos) s.target.os.version_range.semver else core.Builtin.macos_default,
                .cpu = s.target.cpu,
                .target = core.Target.of(&s.target).?,
                .optimize = s.optimize,
                .zig_backend = s.backend(),
                .error_tracing = !release,
                .valgrind = !release,
                .strip = s.strip,
            }),
        });
        r.asked += 1;
        const root = r.request.root;
        const inputs = if (exe and !libc and !r.request.check and !release) r.request.inputs else &.{};
        return .{
            .zig_lib_dir = r.request.zig_lib_dir,
            .frontend = .{
                .root_src_path = if (is_test) try Dir.path.join(arena, &.{ r.request.zig_lib_dir, "compiler", "test_runner.zig" }) else root,
                .main_src_path = if (is_test) root else null,
                .builtin_dir = std.mem.trimEnd(u8, builtin_dir, "/"),
                .root_deps = r.request.root_deps,
                .modules = r.request.modules,
                .c_runtimes = inputs.len != 0,
                .optimize = s.optimize,
                .error_tracing = !release,
            },
            .zir_cache = null,
            .target = s.target,
            .backend = s.backend(),
            .output = output,
            .object = !exe or libc or r.request.check,
            .link_libc = libc,
            .link_libcpp = false,
            .single_threaded = s.single_threaded,
            .is_test = is_test,
            .test_filters = r.request.tests orelse &.{},
            .entry = r.request.entry,
            .inputs = inputs,
            .release = if (release) .{
                .safe = s.optimize == .safe,
                .facts = s.facts,
                .comp_dir = r.cwd,
                .no_builtin = false,
                .executable = exe and !libc,
                .debug_info = !s.strip,
                .unwind_tables = true,
                .stack_check = false,
                .stack_protector = false,
                .merge = true,
                .thread = true,
                .prune = true,
                .forward = true,
            } else null,
        };
    }

    // -- The compiler's thread --------------------------------------------

    fn main(r: *Run) void {
        var arena: std.heap.ArenaAllocator = .init(r.session.gpa);
        defer arena.deinit();
        const result = core.compile(r.session.gpa, arena.allocator(), r.io(), &r.options, r);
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
    pub fn input(r: *Run, path: []const u8, _: core.Frontend.Hash) !void {
        if (std.mem.startsWith(u8, path, builtin_dir)) return;
        const arena = r.session.arena.allocator();
        const entry = try r.session.inputs.getOrPut(arena, path);
        if (!entry.found_existing) entry.key_ptr.* = try arena.dupe(u8, path);
    }

    /// Called by the compiler with the errors of a failed build.
    pub fn failed(r: *Run, diags: []const core.diag.Diagnostic) !void {
        r.session.diagnostics = try core.compilation.dupeDiagnostics(r.session.arena.allocator(), diags);
    }

    // -- The caller's thread ------------------------------------------------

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

    // -- The compiler's Io ----------------------------------------------------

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

const testing = std.testing;

/// Builds `files`, the first of which is the root, for the default target
/// of x86_64-linux. Everything else comes from the zig lib directory.
fn build(s: *Session, request: Request, files: []const [2][]const u8) ![]u8 {
    var wanted = try s.start(request);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    while (wanted) |path| {
        for (files) |file| {
            if (!std.mem.eql(u8, path, file[0])) continue;
            wanted = try s.supply(file[1]);
            break;
        } else wanted = if (Dir.cwd().readFileAlloc(testing.io, path, arena.allocator(), .unlimited)) |bytes| try s.supply(bytes) else |err| try s.fail(err);
    }
    return s.finish();
}

test "a program compiles from memory, and a file nobody supplies is an error at its import" {
    var s: Session = .init(std.heap.smp_allocator);
    defer s.deinit();
    s.target = try std.zig.system.resolveTargetQuery(testing.io, .{ .cpu_arch = .x86_64, .os_tag = .linux, .cpu_model = .baseline });
    const lib_dir = @import("test_options").zig_lib_dir;
    const request: Request = .{ .zig_lib_dir = lib_dir, .root = "none/app.zig", .output = .Exe };
    const root = "pub const panic = @import(\"std\").debug.no_panic; pub fn main() u8 { return @import(\"lib.zig\").f() + @embedFile(\"data\")[0]; }";
    const image = try build(&s, request, &.{ .{ "none/app.zig", root }, .{ "none/lib.zig", "pub fn f() u8 { return 7; }" }, .{ "none/data", "A" } });
    defer s.gpa.free(image);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
    var buf: [Dir.max_path_bytes]u8 = undefined;
    var child = try std.process.spawn(testing.io, .{ .argv = &.{buf[0..try tmp.dir.realPathFile(testing.io, "app", &buf)]} });
    try testing.expectEqual(7 + 'A', (try child.wait(testing.io)).exited);

    try testing.expectError(error.AnalysisFailed, build(&s, request, &.{ .{ "none/app.zig", root }, .{ "none/lib.zig", "pub fn f() u8 { return 7; }" } }));
    try testing.expectEqual(1, s.diagnostics.len);
    try testing.expectEqualStrings("none/app.zig", s.diagnostics[0].loc.?.path);
    try testing.expectEqualStrings("failed opening \"data\": FileNotFound", s.diagnostics[0].msg);
}
