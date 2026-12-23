//! bs2's Session over bs's own compiler (src/Core.zig). The driver still
//! supplies one requested file at a time and the session still touches no
//! disk: the compiler runs on its own thread with an `Io` whose file reads
//! wait for the driver.
//!
//! The compiler sees absolute paths under `root_dir`; the driver sees the
//! logical names of `import_path`.

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const File = Io.File;
const Allocator = std.mem.Allocator;

const core = @import("core");
const Diagnostic = @import("diagnostic").Diagnostic;
const import_path = @import("import_path");
const objects = @import("objects");

pub const Session = @This();

/// The driver takes the core's path through its code.
pub const is_core = true;
pub const library = import_path.library;
pub const LinkInput = objects.Input;
pub const writeArchive = objects.writeArchive;

gpa: Allocator,
target: std.Target = undefined,
cpu: *const std.Target.Cpu.Model = undefined,
single_threaded: bool = false,
link_libc: bool = false,
pie: bool = false,
run: ?*Run = null,
/// The failed build's diagnostics, until the next `start` or `deinit`.
arena: std.heap.ArenaAllocator,
diagnostics: []const Diagnostic = &.{},

const root_dir = "/bs2/";
const lib_dir = root_dir ++ "lib";
const main_dir = root_dir ++ "main/";
const mod_dir = root_dir ++ "mod/";
const builtin_dir = root_dir ++ "builtin/";
/// Handles from here on are indexes into `Run.files`.
const first_handle = 1 << 30;
/// As bs's own threads (src/main.zig).
const stack_size = 60 << 20;

pub const Request = struct {
    /// Logical name of the root file.
    root: []const u8,
    output: std.lang.OutputMode,
    entry: ?[]const u8 = null,
    tests: ?[]const []const u8 = null,
    /// The first is the root module; empty for a lone file.
    modules: import_path.Modules,
    objects: []const LinkInput = &.{},
    archives: []const LinkInput = &.{},
};

pub fn init(gpa: Allocator) Session {
    return .{ .gpa = gpa, .arena = .init(gpa) };
}

pub fn deinit(s: *Session) void {
    s.cancel();
    s.arena.deinit();
    s.* = undefined;
}

pub fn linkMode(abi: std.Target.Abi, link_libc: bool, output: std.lang.OutputMode) std.lang.LinkMode {
    return if (link_libc and abi == .gnu and output == .Exe) .dynamic else .static;
}

/// Starts a build and returns the first file it needs. The request's names
/// and inputs are borrowed until `finish` or `cancel`.
pub fn start(s: *Session, request: Request) !?[]const u8 {
    if (s.run != null) return error.Busy;
    _ = s.arena.reset(.retain_capacity);
    s.diagnostics = &.{};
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

/// Answers the current request. Returns the next, or null once analysis
/// succeeded.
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
        .file => |path| return try logical(r.arena.allocator(), path),
        .analyzed => return null,
        .done => {
            defer s.cancel();
            _ = try r.result;
            return error.AnalysisFailed;
        },
    }
}

/// Links the analyzed program. The caller owns the bytes.
pub fn finish(s: *Session) ![]u8 {
    const r = s.run orelse return error.Idle;
    defer s.cancel();
    r.decide(.link);
    std.debug.assert(r.wait() == .done);
    const image = try r.result orelse return error.LinkFailed;
    r.result = @as(?[]u8, null);
    if (r.request.output != .Lib) return image;
    defer s.gpa.free(image);
    return objects.writeArchive(s.gpa, image, r.request.objects);
}

pub fn cancel(s: *Session) void {
    const r = s.run orelse return;
    r.decide(.stop);
    r.thread.join();
    // `next` or `finish` already returned an error.
    if (r.result catch null) |image| s.gpa.free(image);
    r.destroy();
    s.run = null;
}

/// The driver's name for one of the compiler's paths.
fn logical(arena: Allocator, path: []const u8) ![]const u8 {
    const cut = std.mem.cutPrefix;
    if (cut(u8, path, main_dir)) |p| return arena.dupe(u8, p);
    if (cut(u8, path, lib_dir ++ "/std/")) |p| return arena.print("std:{s}", .{p});
    if (cut(u8, path, lib_dir ++ "/compiler/")) |p| return arena.print("compiler:{s}", .{p});
    if (cut(u8, path, lib_dir ++ "/")) |p| return arena.print("lib:{s}", .{p});
    if (cut(u8, path, mod_dir)) |p| {
        const name, const rest = std.mem.cutScalar(u8, p, '/').?;
        return arena.print("mod:{s}:{s}", .{ name, rest });
    }
    return import_path.builtin;
}

fn physical(arena: Allocator, name: []const u8) ![]const u8 {
    const n = import_path.named(name) orelse return arena.print(main_dir ++ "{s}", .{name});
    return arena.print(mod_dir ++ "{s}/{s}", .{ n.module, n.relative });
}

const Run = struct {
    session: *Session,
    request: Request,
    options: core.Options = undefined,
    arena: std.heap.ArenaAllocator,
    /// The compiler's `Io` is this one with its file reads replaced, which
    /// find the run by this field's address.
    threaded: Io.Threaded,
    thread: std.Thread,
    mutex: Io.Mutex = .init,
    changed: Io.Condition = .init,
    /// By the compiler's path, in the order it first asked.
    files: std.array_hash_map.String(Answer) = .empty,
    /// How many of `files` the driver has been asked for.
    asked: usize = 0,
    analyzed_ok: bool = false,
    decision: enum { none, link, stop } = .none,
    finished: bool = false,
    result: anyerror!?[]u8 = @as(?[]u8, null),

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
        const cpu = s.cpu.toCpu(.x86_64);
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
        // Zig links the C runtime, so the start code comes from its crt1.
        var texts: [2][]const u8 = undefined;
        for (&texts, [_]bool{ false, true }) |*text, single| text.* = try core.Builtin.generate(arena, .{
            .output_mode = output,
            .is_test = is_test,
            .single_threaded = single,
            .pie = s.pie,
            .pic = s.pie,
            .glibc = if (s.link_libc and s.target.abi == .gnu) s.target.os.version_range.linux.glibc else null,
            .musl = s.link_libc and s.target.abi == .musl,
            .start_code = false,
            .linux = s.target,
            .cpu = cpu,
        });
        const dirs: [2][]const u8 = .{ builtin_dir ++ "multi", builtin_dir ++ "single" };
        for (dirs, texts) |dir, text| try r.files.put(arena, try arena.print("{s}/builtin.zig", .{dir}), .{ .ready = text });
        // They are answered: never ask the driver.
        r.asked = r.files.count();

        const root = try physical(arena, r.request.root);
        const args = try arena.alloc(core.Frontend.ModuleArg, modules.count() -| 1);
        for (args, modules.keys()[modules.count() - args.len ..], modules.values()[modules.count() - args.len ..]) |*arg, name, m| arg.* = .{
            .name = name,
            .path = try physical(arena, m.root),
            .deps = try depArgs(arena, m.deps),
            .builtin_dir = if ((m.single_threaded orelse single_threaded) == single_threaded) null else dirs[@intFromBool(!single_threaded)],
        };
        const inputs = try arena.alloc(core.Input, if (exe and !libc) r.request.objects.len + r.request.archives.len else 0);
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
            .zig_lib_dir = lib_dir,
            .frontend = .{
                .root_src_path = if (is_test) lib_dir ++ "/compiler/test_runner.zig" else root,
                .main_src_path = if (is_test) root else null,
                .builtin_dir = dirs[@intFromBool(single_threaded)],
                .root_name = if (modules.count() != 0) modules.keys()[0] else "root",
                .root_deps = if (modules.count() != 0) try depArgs(arena, modules.values()[0].deps) else &.{},
                .modules = args,
                .c_runtimes = inputs.len != 0,
            },
            .cpu = cpu,
            .output = output,
            .link_libc = libc,
            .single_threaded = single_threaded,
            .pie = s.pie,
            .is_test = is_test,
            .test_filters = r.request.tests orelse &.{},
            .entry = r.request.entry,
            .inputs = inputs,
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
        const result = core.compile(r.session.gpa, arena.allocator(), r.io(), &r.options, r);
        const real = r.threaded.io();
        r.mutex.lockUncancelable(real);
        defer r.mutex.unlock(real);
        r.result = result;
        r.finished = true;
        r.changed.broadcast(real);
    }

    /// Called by the compiler: waits for `finish` or `cancel`.
    pub fn analyzed(r: *Run, _: []const core.diag.Diagnostic) !bool {
        const real = r.threaded.io();
        r.mutex.lockUncancelable(real);
        defer r.mutex.unlock(real);
        r.analyzed_ok = true;
        r.changed.broadcast(real);
        while (r.decision == .none) r.changed.waitUncancelable(real, &r.mutex);
        return r.decision == .link;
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
                    .file = try logicalLoc(arena, loc),
                    .location = .{ .line = loc.line, .column = loc.col },
                    .span = .{ .start = loc.start, .main = loc.main, .end = loc.end },
                    .message = try arena.dupe(u8, n.msg),
                });
            }
            const loc = from.loc;
            d.* = .{
                .file = if (loc) |l| try logicalLoc(arena, l) else r.request.root,
                .location = if (loc) |l| .{ .line = l.line, .column = l.col } else .{ .line = 1, .column = 1 },
                .span = if (loc) |l| .{ .start = l.start, .main = l.main, .end = l.end } else .{ .start = 0, .main = 0, .end = 0 },
                .reason = .{ .lowering = try arena.dupe(u8, from.msg) },
                .notes = notes.items,
                .compile_log = if (from.log.len == 0) "" else try arena.print("{s}\n", .{try std.mem.join(arena, "\n", from.log)}),
                .file_only = loc == null,
            };
        }
        r.session.diagnostics = out;
    }

    /// `diag.Paths` shows a file of the lib directory relative to it.
    fn logicalLoc(arena: Allocator, loc: anytype) ![]const u8 {
        return logical(arena, if (Dir.path.isAbsolute(loc.path)) loc.path else try arena.print(lib_dir ++ "/{s}", .{loc.path}));
    }

    // -- The driver's thread ------------------------------------------------

    fn wait(r: *Run) Event {
        const real = r.threaded.io();
        r.mutex.lockUncancelable(real);
        defer r.mutex.unlock(real);
        while (true) {
            if (r.finished) return .done;
            // A file the previous event named is still being waited for
            // only if the driver never answered it.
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

    // -- The compiler's Io --------------------------------------------------

    fn io(r: *Run) Io {
        const real = r.threaded.io();
        const vtable = struct {
            var table: Io.VTable = undefined;
        };
        vtable.table = real.vtable.*;
        vtable.table.dirOpenFile = openFile;
        vtable.table.dirStatFile = statFile;
        vtable.table.dirRealPathFile = realPathFile;
        vtable.table.fileStat = stat;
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
        std.debug.assert(std.mem.startsWith(u8, path, root_dir));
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

    fn realPathFile(_: ?*anyopaque, _: Dir, path: []const u8, buffer: []u8) Dir.RealPathFileError!usize {
        @memcpy(buffer[0..path.len], path);
        return path.len;
    }

    fn stat(userdata: ?*anyopaque, file: File) File.StatError!File.Stat {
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
