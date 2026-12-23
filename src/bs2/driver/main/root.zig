//! The process boundary: arguments, the listener protocol, C sources, libc
//! and archives. The session compiles; with a cache it also reads the Zig
//! sources and writes the output itself (src/bs2/Session.zig).

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");

const c_sources = @import("c_sources");
const cli = @import("cli");
const Diagnostic = @import("diagnostic");
const protocol = @import("protocol");
const Session = @import("session").Session;
const Core = Session.Core;
const target = @import("target");
const toolchain = @import("toolchain");

const libc = @import("libc.zig");
const Llvm = @import("llvm_tools.zig");

const Digest = std.Build.Cache.BinDigest;

pub fn main(init_std: std.process.Init) !u8 {
    var init = init_std;
    var gpa: Core.Gpa = undefined;
    init.gpa = gpa.init(init_std);
    defer gpa.deinit();
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var buf: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(init.io, &buf);
    const w = &stderr.interface;
    var unsupported: ?[]const u8 = null;
    const command = cli.parseReporting(init.arena.allocator(), args[1..], &unsupported) catch |err| {
        try w.print("bs2: {t}", .{err});
        if (unsupported) |arg| try w.print(": {f}", .{std.zig.fmtString(arg)});
        try w.writeAll("\n" ++ cli.usage);
        try w.flush();
        return 1;
    };
    const status = execute(init, command, w) catch |err| failed: {
        try w.print("bs2: {t}\n", .{err});
        break :failed 1;
    };
    try w.flush();
    return status;
}

fn build(init: std.process.Init, command: cli.Command) !u8 {
    if (builtin.os.tag != .linux) return error.UnsupportedBackend;
    const arena = init.arena.allocator();
    const io = init.io;
    var env: toolchain.Env = undefined;
    const zig = try c_sources.discover(arena, io, init.environ_map, if (command == .build) &env else null);
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(arena, zig);
    if (command == .configurer) {
        try argv.appendSlice(arena, command.configurer);
    } else {
        var args = command.build;
        const override = if (args.len != 0) std.mem.cutPrefix(u8, args[0], "--zig-lib=") else null;
        if (override != null) args = args[1..];
        const lib = try Dir.cwd().realPathFileAlloc(io, override orelse env.lib_dir, arena);
        const self = try std.process.executablePathAlloc(io, arena);
        var seed: u32 = undefined;
        io.random(std.mem.asBytes(&seed));
        // Let Zig cache its own Debug Maker. Like jitCmd, supply the private
        // prefix before the untouched build arguments, with bs2 as compiler.
        try argv.appendSlice(arena, &.{ "run", try Dir.path.join(arena, &.{ lib, "compiler/Maker.zig" }), "-O", "Debug", "--zig-lib-dir", lib, "--" });
        try argv.appendSlice(arena, &.{
            "build",
            try arena.print("--zig-lib={s}", .{lib}),
            try arena.print("--zig={s}", .{self}),
            try arena.print("--global-cache={s}", .{env.global_cache_dir}),
            try arena.print("--seed={d}", .{seed}),
        });
        try argv.appendSlice(arena, args);
    }
    // Keep Zig tools launched by the build in Debug even outside the dev shell.
    try init.environ_map.put("ZIG_DEBUG_CMD", "1");
    return std.process.replace(io, .{ .argv = argv.items, .environ_map = init.environ_map });
}

fn execute(init: std.process.Init, command: cli.Command, errors: *Io.Writer) !u8 {
    const io = init.io;
    const root, const triple, const run = switch (command) {
        .build, .configurer => return build(init, command),
        .help, .version => {
            try Io.File.stdout().writeStreamingAll(io, if (command == .help) cli.usage else toolchain.version ++ "\n");
            return 0;
        },
        .build_exe, .build_obj, .build_lib, .run => |b| .{ b.root, b.target, command == .run and !command.checkOnly() },
        .translate_c => |t| .{ t.header, t.target, false },
        .@"test" => |t| .{ t.root, t.target, t.emit != .none and !t.no_exec },
    };
    var platform = try target.resolve(triple, &builtin.target);
    if (platform.os.tag != .linux) return error.UnsupportedBackend;
    if (run and (builtin.cpu.arch != platform.cpu.arch or builtin.os.tag != platform.os.tag)) return error.CannotRunTarget;

    const arena = init.arena.allocator();
    if (command == .translate_c) {
        const zig = try c_sources.discover(arena, io, init.environ_map, null);
        const argv = try command.translate_c.plan(arena, zig);
        // -O Debug alone doesn't select Debug for Zig's JIT-built translator.
        try init.environ_map.put("ZIG_DEBUG_CMD", "1");
        var child = try std.process.spawn(io, .{ .argv = argv, .environ_map = init.environ_map });
        return switch (try child.wait(io)) {
            .exited => |code| code,
            else => error.TranslationTerminated,
        };
    }

    const opts = buildOptions(&command);
    if (opts.graph.modules.count() > 1) try opts.graph.locate(arena, try std.process.currentPathAlloc(io, arena));
    if (opts.cpu) |name| platform.cpu = try resolveCpu(arena, io, &platform, name, errors);
    var session = Session.init(init.gpa);
    defer session.deinit();
    session.target = platform;
    session.no_llvm = opts.no_llvm;
    session.single_threaded = opts.single_threaded;
    if (opts.link_libc and platform.abi == .none) return error.UnsupportedTarget;
    session.link_libc = opts.link_libc;
    session.optimize = opts.optimize;
    session.strip = opts.strip;
    const args = try init.minimal.args.toSlice(arena);
    var host: Host = .{
        .process = init,
        .args = args[1 .. args.len - opts.run_args.len],
        .dirs = Core.Frontend.resolveCacheDirs(arena, io, init.environ_map, .{ .local = opts.cache_dir, .global = opts.global_cache_dir }),
    };
    if (command.listener() != null) {
        try serve(&host, &session, command, root);
        return 0;
    }

    const path = if (opts.emit == .path) opts.emit.path else null;
    if (path) |p| if (std.mem.endsWith(u8, p, ".zig") or (opts.c_sources.len != 0 and c_sources.isSourceOrHeader(p))) return error.InvalidOutput;
    var revision: Revision = .init(arena, &host, root);
    const output = revision.build(&session, command, path) catch |err| {
        try errors.writeAll(revision.cc_errors.written());
        if (session.diagnostics.len != 0) {
            for (session.diagnostics) |d| try d.write(errors);
        } else if (revision.reading) |p| {
            try errors.print("bs2: cannot read {f}: {t}\n", .{ std.zig.fmtString(p), err });
        } else if (revision.writing) |p| {
            try errors.print("bs2: cannot write {f}: {t}\n", .{ std.zig.fmtString(p), err });
        } else return err;
        return 1;
    };
    try errors.writeAll(revision.cc_errors.written());
    if (opts.unproven) try writeUnproven(arena, io, session.checks, errors);
    if (!run) return 0;
    // A bare name would be looked up in PATH.
    const exe = if (std.mem.findScalar(u8, output.path, '/') != null) output.path else try arena.print("./{s}", .{output.path});
    // A test binary is Zig's own test runner, which reports by itself.
    const argv: []const []const u8 = if (command == .@"test") &.{exe} else try opts.runArgv(arena, exe);
    var child = try std.process.spawn(io, .{ .argv = argv });
    return switch (try child.wait(io)) {
        .exited => |code| code,
        else => |term| {
            try errors.print("bs2: program terminated: {any}\n", .{term});
            return 1;
        },
    };
}

/// An x86_64 build takes few CPUs, an aarch64 one those bs does.
fn resolveCpu(arena: Allocator, io: Io, platform: *const std.Target, name: []const u8, errors: *Io.Writer) !std.Target.Cpu {
    if (platform.cpu.arch == .x86_64) {
        const v2 = &std.Target.x86.cpu.x86_64_v2;
        if (std.mem.eql(u8, name, v2.name)) return v2.toCpu(.x86_64);
        try errors.print("error: -mcpu {s}: bs2 compiles for x86_64 CPUs 'baseline' and 'x86_64_v2'\n", .{name});
        return error.UnsupportedCpu;
    }
    const resolved = Core.cpu.resolveAarch64(arena, io, name, platform.os.tag == .macos);
    const refused = resolved.refused orelse return resolved.cpu;
    try errors.print("error: {s}\n", .{refused});
    return error.UnsupportedCpu;
}

/// Each check that remains, with its line, then how many do.
fn writeUnproven(arena: Allocator, io: Io, checks: []const Core.Check, w: *Io.Writer) !void {
    var copies: usize = 0;
    var left: usize = 0;
    var places: usize = 0;
    var path: []const u8 = "";
    var lines: std.mem.SplitIterator(u8, .scalar) = undefined;
    var line: u32 = 0;
    var text: ?[]const u8 = null;
    for (checks) |c| {
        copies += c.copies;
        left += c.left;
        if (c.left == 0) continue;
        places += 1;
        if (!std.mem.eql(u8, path, c.path)) {
            path = c.path;
            // A file gone since is still named.
            lines = std.mem.splitScalar(u8, Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 28)) catch "", '\n');
            line = 0;
        }
        while (line < c.line) : (line += 1) text = lines.next();
        const at: Diagnostic.Site = .{ .file = c.path, .line = c.line, .column = c.column };
        try w.print("{f}: unproven: {s}", .{ at, c.message });
        if (c.index) |index| try w.print(", index {c}{d}", .{ @as(u8, if (index.signedness == .signed) 'i' else 'u'), index.bits });
        if (c.len) |len| try w.print(", length {d}", .{len});
        if (c.left != c.copies) try w.print(", in {d} of {d} copies", .{ c.left, c.copies });
        try w.writeByte('\n');
        if (text) |t| try w.print("    {s}\n", .{std.mem.trim(u8, t, " \t\r")});
    }
    try w.print("{d} of {d} checks proven. {d} remain, at {d} places.\n", .{ copies - left, copies, left, places });
}

fn buildOptions(command: *const cli.Command) *const cli.Build {
    return switch (command.*) {
        .build_exe, .build_obj, .build_lib, .run, .@"test" => |*b| b,
        else => unreachable,
    };
}

fn outputMode(command: cli.Command) std.builtin.OutputMode {
    return switch (command) {
        .build_obj => .Obj,
        .build_lib => .Lib,
        else => .Exe,
    };
}

fn publish(io: Io, path: []const u8, bytes: []const u8, mode: enum { explicit, cache }, output: std.builtin.OutputMode) !void {
    var file = try Dir.cwd().createFileAtomic(io, path, .{
        .permissions = if (output == .Exe) .executable_file else .default_file,
        .replace = true,
        .make_path = mode == .cache,
    });
    defer file.deinit(io);
    // On ext4, replacing a file can force delayed allocation of the entire
    // new image. Reserve its blocks on the private inode first.
    // Unsupported filesystems still take the ordinary checked write path.
    if (builtin.os.tag == .linux) {
        if (bytes.len >= 1 << 20) _ = std.os.linux.fallocate(file.file.handle, 0, 0, @intCast(bytes.len));
    }
    try file.file.writeStreamingAll(io, bytes);
    try file.replace(io);
}

/// What outlives one update.
const Host = struct {
    process: std.process.Init,
    /// The command line that names the compilation: without what `run` passes on.
    args: []const []const u8,
    dirs: Core.Frontend.CacheDirs,
    history: ?*c_sources.History = null,
};

/// One update. Everything it returns lives in `arena`.
const Revision = struct {
    arena: Allocator,
    host: *const Host,
    root: []const u8,
    graph: cli.Graph = .empty,
    compiler: ?[]const u8 = null,
    lib: ?Core.toolchain.LibDir = null,
    /// The file an error is about.
    reading: ?[]const u8 = null,
    writing: ?[]const u8 = null,
    inputs: std.ArrayList(u8) = .empty,
    cc_errors: Io.Writer.Allocating,
    objects: []Session.LinkInput = &.{},
    archives: []const Session.LinkInput = &.{},

    /// `hit`: an earlier update left the file as it is.
    const Output = struct { path: []const u8, digest: Digest, hit: bool };

    fn init(arena: Allocator, host: *const Host, root: []const u8) Revision {
        return .{ .arena = arena, .host = host, .root = root, .cc_errors = .init(arena) };
    }

    fn watch(r: *Revision, input: []const u8) !void {
        if (r.inputs.items.len != 0) try r.inputs.append(r.arena, 0);
        try r.inputs.append(r.arena, @backingInt(std.zig.Server.Message.PathPrefix.cwd) + 1);
        try r.inputs.appendSlice(r.arena, input);
    }

    fn cacheOutput(r: *const Revision, digest: Digest, name: []const u8) ![]const u8 {
        return r.arena.print("{s}/o/{x}/{s}", .{ r.host.dirs.local, &digest, name });
    }

    /// Names link inputs by absolute path, as the cache records them.
    fn readInput(r: *Revision, name: []const u8) !Session.LinkInput {
        const io = r.host.process.io;
        try r.watch(name);
        r.reading = name;
        const bytes = try Dir.cwd().readFileAlloc(io, name, r.arena, .limited(1 << 28));
        r.reading = null;
        return .{ .name = try Dir.path.resolveAlloc(r.arena, &.{ try std.process.currentPathAlloc(io, r.arena), name }), .bytes = bytes };
    }

    fn zig(r: *Revision) ![]const u8 {
        if (r.compiler == null) r.compiler = try c_sources.discover(r.arena, r.host.process.io, r.host.process.environ_map, null);
        return r.compiler.?;
    }

    fn linkInputs(r: *Revision, b: *const cli.Build, mode: std.builtin.OutputMode) !void {
        const objects = try r.arena.alloc(Session.LinkInput, b.objects.len + b.c_sources.len);
        const archives = try r.arena.alloc(Session.LinkInput, b.archives.len);
        var next: usize = 0;
        for (archives, b.archives) |*input, ar| {
            while (next < ar.objects_before) : (next += 1) objects[next] = try r.readInput(b.objects[next]);
            input.* = try r.readInput(ar.path);
            input.objects_before = next;
        }
        while (next < b.objects.len) : (next += 1) objects[next] = try r.readInput(b.objects[next]);
        if (b.c_sources.len != 0) {
            var headers: std.ArrayList([]const u8) = .empty;
            const batch = c_sources.compile(r.arena, r.host.process.io, try r.zig(), .{ .triple = nativeTriple(b), .mcpu = if (b.cpu) |cpu| try r.arena.print("-mcpu={s}", .{cpu}) else "-mcpu=baseline", .host = &builtin.target }, b.c_sources, b.c_options, try r.workDir(), &r.cc_errors.writer, &headers, r.host.history);
            for (headers.items) |header| try r.watch(header);
            for (objects[b.objects.len..], b.c_sources, try batch) |*input, source, bytes| {
                const name = if (mode == .Lib) try r.arena.print("{s}.o", .{Dir.path.stem(source.path)}) else source.path;
                input.* = .{ .name = name, .bytes = bytes };
            }
        }
        r.objects = objects;
        r.archives = archives;
    }

    fn nativeTriple(b: *const cli.Build) []const u8 {
        return if (std.mem.eql(u8, b.target, "native")) @tagName(builtin.cpu.arch) ++ "-" ++ @tagName(builtin.os.tag) ++ "-" ++ @tagName(builtin.abi) else b.target;
    }

    /// Where Zig works for this driver.
    fn workDir(r: *const Revision) ![]const u8 {
        return Dir.path.join(r.arena, &.{ r.host.dirs.local, "bs2" });
    }

    /// Leaves the output at `dest`, or in the cache, in `o/<digest>/`.
    fn build(r: *Revision, session: *Session, command: cli.Command, dest: ?[]const u8) !Output {
        const io = r.host.process.io;
        const cwd = Dir.cwd();
        const opts = buildOptions(&command);
        const mode = outputMode(command);
        const check = command.checkOnly();
        if (opts.optimize != .debug and session.target.cpu.arch != .x86_64) {
            try r.cc_errors.writer.print("error: bs2 compiles for {t}-{t} only in Debug; its release modes are for x86_64-linux\n", .{ session.target.cpu.arch, session.target.os.tag });
            return error.UnsupportedReleaseTarget;
        }
        const name = if (opts.listen) |l| l.name else switch (opts.emit) {
            .cache => |name| name,
            .path => |path| Dir.path.basename(path),
            else => "check",
        };
        for (opts.c_sources) |source| try r.watch(source.path);
        try r.linkInputs(opts, mode);
        if (r.root.len == 0) {
            if (check) return .{ .path = "", .digest = @splat(0), .hit = false };
            return r.store(try r.library(null), name, dest, mode);
        }

        r.graph = opts.graph;
        const environ = r.host.process.environ_map;
        _ = try toolchain.libraryOverride(opts.zig_lib_dir, environ.get("ZIG_LIB_DIR"));
        r.lib = try Core.toolchain.libDir(r.arena, io, environ, r.host.dirs.global, opts.zig_lib_dir);
        // Zig links libc, and an archive needs its other members.
        const linked = !check and mode != .Lib and !(mode == .Exe and opts.link_libc);
        if (opts.optimize != .debug) return r.release(session, command, name, dest);
        var cache = try r.cacheRequest(session);
        const digests = try cache.digests(r.arena, io, r.lib.?.path);
        const paths: [2][]const u8 = .{ try r.cacheOutput(digests[0], name), try r.cacheOutput(digests[1], name) };
        // `zig build --watch` watches the output that its run steps execute,
        // also while it builds. So a build that changes the last output
        // writes to the other of the compilation's two directories.
        var last: u1 = 0;
        cache.output = if (linked) dest orelse paths[0] else try r.cacheOutput(digests[0], "program.o");
        if (linked and opts.listen != null) {
            const times: [2]?Io.Timestamp = .{ modified(io, paths[0]), modified(io, paths[1]) };
            if (times[1]) |b| last = @intFromBool(times[0] == null or b.nanoseconds > times[0].?.nanoseconds);
            cache.output = paths[last];
            if (times[0] != null or times[1] != null) cache.alt_output = paths[1 - last];
        }
        const cached = !opts.unproven and !std.mem.eql(u8, environ.get("BS_CACHE") orelse "", "off");
        if (cached) {
            for ([_]?[]const u8{ cache.output, cache.alt_output }) |path| if (path) |p| {
                if (dest == null or p.ptr != dest.?.ptr) try cwd.createDirPath(io, Dir.path.dirname(p).?);
            };
            if (linked) try r.keepObjects(digests[0], opts.objects.len);
        }
        try r.analyze(session, command, if (cached) cache else null);
        if (check) {
            defer session.cancel();
            return r.withDocs(opts, .{ .path = "", .digest = digests[0], .hit = cached and session.unchanged() });
        }
        const hit = cached and session.unchanged();
        const image = try session.finish();
        defer if (image) |bytes| session.gpa.free(bytes);
        if (linked) {
            if (image) |bytes| return r.withDocs(opts, try r.store(bytes, name, dest, mode));
            const at = if (cache.alt_output != null and !hit) 1 - last else last;
            return r.withDocs(opts, .{ .path = dest orelse paths[at], .digest = digests[at], .hit = hit });
        }
        const program = image orelse try cwd.readFileAlloc(io, cache.output, r.arena, .limited(1 << 30));
        if (mode == .Lib) return r.withDocs(opts, try r.store(try r.library(program), name, dest, mode));
        return r.withDocs(opts, try r.linkLibc(opts, program, name, dest));
    }

    /// Through LLVM. Every update analyzes the whole program; LLVM's work
    /// is reused while its input is the same.
    fn release(r: *Revision, session: *Session, command: cli.Command, name: []const u8, dest: ?[]const u8) !Output {
        const io = r.host.process.io;
        const opts = buildOptions(&command);
        const mode = outputMode(command);
        try r.analyze(session, command, null);
        const ir = (try session.finish()).?;
        defer session.gpa.free(ir);
        if (opts.emit_llvm_ir) |path| try Dir.cwd().writeFile(io, .{ .sub_path = path, .data = ir });
        if (command.checkOnly()) return r.withDocs(opts, .{ .path = "", .digest = @splat(0), .hit = false });
        const errors = &r.cc_errors.writer;
        const tools: Llvm = try .find(r.arena, io, r.host.process.environ_map, errors);
        const static = mode == .Exe and !opts.link_libc;
        const object = try tools.compile(r.arena, io, ir, try r.objectPath(r.host.dirs.local, &.{ ir, if (static) "static" else "pic" }), .{ .static = static, .sections = false }, errors);
        switch (mode) {
            .Obj => return r.withDocs(opts, try r.store(object, name, dest, mode)),
            .Lib => return r.withDocs(opts, try r.store(try r.library(object), name, dest, mode)),
            .Exe => if (opts.link_libc) return r.withDocs(opts, try r.linkLibc(opts, object, name, dest)),
        }
        var inputs: std.ArrayList(Core.llvm_link.Input) = .empty;
        try inputs.append(r.arena, .{ .name = "bs2.o", .bytes = object, .archive = false });
        var next: usize = 0;
        for (r.archives) |a| {
            while (next < a.objects_before orelse r.objects.len) : (next += 1) try inputs.append(r.arena, .{ .name = r.objects[next].name, .bytes = r.objects[next].bytes, .archive = false });
            try inputs.append(r.arena, .{ .name = a.name, .bytes = a.bytes, .archive = true });
        }
        for (r.objects[next..]) |o| try inputs.append(r.arena, .{ .name = o.name, .bytes = o.bytes, .archive = false });
        const result = try Core.llvm_link.link(session.gpa, r.arena, io, .{
            .inputs = inputs.items,
            .compiler_rt = .{ .name = "compiler_rt.o", .bytes = try r.compilerRt(session, tools), .archive = false },
            .entry = opts.entry orelse "_start",
            .comp_dir = try std.process.currentPathAlloc(io, r.arena),
        });
        switch (result) {
            .image => |image| {
                defer session.gpa.free(image);
                return r.withDocs(opts, try r.store(image, name, dest, mode));
            },
            .errors => |messages| {
                for (messages) |m| try errors.print("error: {s}\n", .{m});
                return error.LinkFailed;
            },
        }
    }

    /// Where LLVM's object for `key` is kept.
    fn objectPath(r: *Revision, cache_dir: []const u8, key: []const []const u8) ![]const u8 {
        var hash: std.crypto.hash.Blake3 = .init(.{});
        hashPart(&hash, Llvm.version);
        for (key) |part| hashPart(&hash, part);
        var digest: Digest = undefined;
        hash.final(&digest);
        return r.arena.print("{s}/bs2/llvm/{x}.o", .{ cache_dir, &digest });
    }

    /// The object of `lib/compiler_rt.zig`, which `bs2` compiles in
    /// ReleaseFast as upstream does. It is made again when compiler_rt's
    /// own files change, or bs2 does.
    fn compilerRt(r: *Revision, session: *const Session, tools: Llvm) ![]const u8 {
        const io = r.host.process.io;
        const lib = r.lib.?.path;
        const root = try Dir.path.join(r.arena, &.{ lib, "compiler_rt.zig" });
        var key: std.ArrayList([]const u8) = .empty;
        const self = try Dir.cwd().statFile(io, "/proc/self/exe", .{});
        try key.append(r.arena, try r.arena.print("compiler_rt {d} {d} {d} {s}", .{ self.inode, self.size, self.mtime.nanoseconds, session.target.cpu.model.name }));
        try key.append(r.arena, try Dir.cwd().readFileAlloc(io, root, r.arena, .limited(1 << 24)));
        var names: std.ArrayList([]const u8) = .empty;
        var dir = try Dir.cwd().openDir(io, try Dir.path.join(r.arena, &.{ lib, "compiler_rt" }), .{ .iterate = true });
        defer dir.close(io);
        var walker = try dir.walk(r.arena);
        defer walker.deinit();
        while (try walker.next(io)) |entry| if (entry.kind == .file) try names.append(r.arena, try r.arena.dupe(u8, entry.path));
        std.mem.sortUnstable([]const u8, names.items, {}, struct {
            fn lessThan(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.lessThan);
        for (names.items) |path| try key.appendSlice(r.arena, &.{ path, try dir.readFileAlloc(io, path, r.arena, .limited(1 << 24)) });
        const path = try r.objectPath(r.host.dirs.global, key.items);
        if (Dir.cwd().readFileAlloc(io, path, r.arena, .limited(1 << 28))) |bytes| return bytes else |_| {}

        var own = Session.init(session.gpa);
        defer own.deinit();
        own.target = try target.resolve("x86_64-linux", &builtin.target);
        own.target.cpu = session.target.cpu;
        own.optimize = .fast;
        own.compiler_rt = true;
        r.supply(&own, .{ .zig_lib_dir = lib, .root = root, .output = .Obj }) catch |err| {
            for (own.diagnostics) |d| try d.write(&r.cc_errors.writer);
            return err;
        };
        const ir = (try own.finish()).?;
        defer session.gpa.free(ir);
        return tools.compile(r.arena, io, ir, path, .{ .static = true, .sections = true }, &r.cc_errors.writer);
    }

    /// A library's members stay whole: whatever links it resolves them.
    fn library(r: *Revision, program: ?[]const u8) ![]u8 {
        var members: std.ArrayList(Core.Archive.Input) = .empty;
        if (program) |bytes| try members.append(r.arena, .{ .name = "bs2.o", .bytes = bytes });
        for (r.objects) |o| try members.append(r.arena, .{ .name = Dir.path.basename(o.name), .bytes = o.bytes });
        return Core.Archive.build(r.arena, members.items);
    }

    fn modified(io: Io, path: []const u8) ?Io.Timestamp {
        const stat = Dir.cwd().statFile(io, path, .{}) catch return null;
        return stat.mtime;
    }

    /// `output` is still to be set.
    fn cacheRequest(r: *Revision, session: *const Session) !Core.Cache {
        const environ = r.host.process.environ_map;
        var key: std.ArrayList([]const u8) = .empty;
        for (r.host.args) |arg| {
            if (!std.mem.eql(u8, arg, "--listen=-")) try key.append(r.arena, arg);
        }
        // What this system decides of a native target, which `builtin` states.
        const versions = &session.target.os.version_range;
        try key.append(r.arena, if (session.target.os.tag == .macos)
            try r.arena.print("--bs-native={f},{f}", .{ versions.semver.min, versions.semver.max })
        else
            try r.arena.print("--bs-native={t},{f},{f},{f}", .{ session.target.abi, versions.linux.range.min, versions.linux.range.max, versions.linux.glibc }));
        return .{
            .dirs = r.host.dirs,
            .args = key.items,
            .target = try session.cacheTarget(r.arena),
            // People edit std too, so its files are checked like any other.
            .trusted_lib = false,
            .output = "",
            .alt_output = null,
            .timing = environ.get("BS_CACHE_TIMING") != null,
            .check = environ.get("BS_CACHE_CHECK") != null,
            .donors = !std.mem.eql(u8, environ.get("BS_CACHE_DONOR") orelse "", "off"),
        };
    }

    /// An edit build links Clang's objects, those from `first` on, from
    /// files, which keep their stats while their contents are the same.
    fn keepObjects(r: *Revision, digest: Digest, first: usize) !void {
        const io = r.host.process.io;
        const base = try std.process.currentPathAlloc(io, r.arena);
        for (r.objects[first..], 0..) |*object, i| {
            const path = try Dir.path.resolveAlloc(r.arena, &.{ base, try r.cacheOutput(digest, try r.arena.print("c{d}.o", .{i})) });
            const old = Dir.cwd().readFileAlloc(io, path, r.arena, .limited(1 << 28)) catch null;
            if (old == null or !std.mem.eql(u8, old.?, object.bytes)) try publish(io, path, object.bytes, .cache, .Obj);
            object.name = path;
        }
    }

    fn analyze(r: *Revision, session: *Session, command: cli.Command, cache: ?Core.Cache) !void {
        const opts = buildOptions(&command);
        defer for (session.inputs.keys()) |input| {
            r.watch(input) catch {}; // ziglint-ignore: Z026 -- out of memory loses a watch
        };
        try r.supply(session, .{
            .zig_lib_dir = r.lib.?.path,
            .root = r.root,
            .output = outputMode(command),
            .check = command.checkOnly(),
            .entry = opts.entry,
            .tests = if (command == .@"test") opts.filters else null,
            .modules = r.graph.modules,
            .module_roots = r.graph.roots.items,
            .objects = r.objects,
            .archives = r.archives,
            .unproven = opts.unproven,
            .cache = cache,
        });
    }

    /// Analyzes with the files the session asks for.
    fn supply(r: *Revision, session: *Session, request: Session.Request) !void {
        errdefer session.cancel();
        var requested = try session.start(request);
        var scratch = std.heap.ArenaAllocator.init(session.gpa);
        defer scratch.deinit();
        while (requested) |path| {
            // The compiler reports a file it cannot have at its import.
            requested = if (Dir.cwd().readFileAlloc(r.host.process.io, path, scratch.allocator(), .limited(1 << 28))) |bytes| try session.supply(bytes) else |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => try session.fail(err),
            };
            _ = scratch.reset(.{ .retain_with_limit = 1 << 20 });
        }
    }

    /// Zig's link depends on nothing but what the digest covers, so an
    /// update that changes none of it takes the last link's output.
    fn linkLibc(r: *Revision, opts: *const cli.Build, program: []const u8, name: []const u8, dest: ?[]const u8) !Output {
        const io = r.host.process.io;
        var hash: std.crypto.hash.Blake3 = .init(.{});
        for ([_][]const u8{ try r.zig(), opts.target, nativeTriple(opts), opts.cpu orelse "", if (opts.rdynamic) "-rdynamic" else "", r.lib.?.path, program }) |part| hashPart(&hash, part);
        for ([_][]const Session.LinkInput{ r.objects, r.archives }) |inputs| for (inputs) |input| {
            const position: usize = input.objects_before orelse 0;
            hashPart(&hash, std.mem.asBytes(&position));
            hashPart(&hash, input.bytes);
        };
        var digest: Digest = undefined;
        hash.final(&digest);
        const path = try r.cacheOutput(digest, name);
        const hit = modified(io, path) != null;
        if (!hit) {
            const inputs: libc.Inputs = .{ .program = program, .objects = r.objects, .archives = r.archives };
            const image = try inputs.link(r.arena, r.arena, io, try r.zig(), try r.workDir(), opts, &r.cc_errors.writer);
            try publish(io, path, image, .cache, .Exe);
        }
        const to = dest orelse return .{ .path = path, .digest = digest, .hit = hit };
        var output = try r.store(try Dir.cwd().readFileAlloc(io, path, r.arena, .limited(1 << 30)), name, to, .Exe);
        output.hit = hit;
        return output;
    }

    fn hashPart(hash: *std.crypto.hash.Blake3, bytes: []const u8) void {
        hash.update(std.mem.asBytes(&bytes.len));
        hash.update(bytes);
    }

    fn store(r: *Revision, image: []const u8, name: []const u8, dest: ?[]const u8, mode: std.builtin.OutputMode) !Output {
        var digest: Digest = undefined;
        std.crypto.hash.Blake3.hash(image, &digest, .{});
        const path = dest orelse try r.cacheOutput(digest, name);
        r.writing = path;
        try publish(r.host.process.io, path, image, if (dest != null) .explicit else .cache, mode);
        r.writing = null;
        return .{ .path = path, .digest = digest, .hit = false };
    }

    /// Maker finds the binary and its docs under one digest.
    fn withDocs(r: *Revision, opts: *const cli.Build, output: Output) !Output {
        const listen = opts.listen orelse return output;
        if (listen.docs == null) return output;
        const digest = try r.publishDocs(listen, output.digest);
        if (output.path.len == 0) return .{ .path = "", .digest = digest, .hit = false };
        const io = r.host.process.io;
        const path = try r.cacheOutput(digest, listen.name);
        const image = try Dir.cwd().readFileAlloc(io, output.path, r.arena, .limited(1 << 30));
        try publish(io, path, image, .cache, .Exe);
        return .{ .path = path, .digest = digest, .hit = false };
    }

    /// A comment or an unimported file can change the docs without changing
    /// the image. Hash the archive as we write it, before naming either output.
    fn publishDocs(r: *Revision, opts: cli.Listen, image: std.Build.Cache.BinDigest) !std.Build.Cache.BinDigest {
        const io = r.host.process.io;
        const arena = r.arena;
        const docs = opts.docs.?;
        const lib = r.lib.?.path;
        const viewer = @embedFile("docs_wasm");
        var hash: std.Build.Cache.HashHelper = .{};
        hash.addBytes(&image);
        hash.addBytes(viewer);
        const names = [_][]const u8{ "index.html", "main.js" };
        var assets: [names.len][]const u8 = undefined;
        for (names, &assets) |name, *asset| {
            const path = try Dir.path.join(arena, &.{ lib, "docs", name });
            try r.watch(path);
            asset.* = try Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 24));
            hash.addBytes(asset.*);
        }

        var cache = try Dir.cwd().createDirPathOpen(io, r.host.dirs.local, .{});
        defer cache.close(io);
        var nonce: [16]u8 = undefined;
        io.random(&nonce);
        const temp = try arena.print("docs-{x}.tmp", .{&nonce});
        const tar = try cache.createFile(io, temp, .{ .exclusive = true });
        errdefer cache.deleteFile(io, temp) catch {};
        defer tar.close(io);
        var buffer: [16384]u8 = undefined;
        var file = tar.writer(io, &.{});
        var stream = file.interface.hashed(hash.hasher, &buffer);
        const standard = try Dir.path.resolveAlloc(arena, &.{ lib, "std", "std.zig" });
        const root = try Dir.path.resolveAlloc(arena, &.{r.root});
        if (!std.mem.eql(u8, root, standard)) try archiveModule(io, r, &stream.writer, docs.root_name, root);
        try archiveModule(io, r, &stream.writer, "std", standard);
        for (docs.dependencies) |i| try archiveModule(io, r, &stream.writer, r.graph.modules.keys()[i], r.graph.roots.items[i]);
        try stream.writer.flush();
        try file.end();
        var digest: std.Build.Cache.BinDigest = undefined;
        stream.hasher.final(&digest);
        const out = try arena.print("o/{x}/{s}-docs", .{ &digest, docs.root_name });
        const path = try Dir.path.join(arena, &.{ r.host.dirs.local, out });
        for (names, assets) |name, asset| try publish(io, try Dir.path.join(arena, &.{ path, name }), asset, .cache, .Obj);
        try publish(io, try Dir.path.join(arena, &.{ path, "main.wasm" }), viewer, .cache, .Exe);
        try cache.rename(temp, cache, try Dir.path.join(arena, &.{ out, "sources.tar" }), io);
        return digest;
    }

    // Zig 0.17.1 Compilation.docsCopyModule (MIT, see LICENSE-ZIG).
    fn archiveModule(io: Io, r: *Revision, writer: *Io.Writer, name: []const u8, root: []const u8) !void {
        const path = Dir.path.dirname(root) orelse ".";
        try r.watch(path);
        var dir = try Dir.cwd().openDir(io, path, .{ .iterate = true });
        defer dir.close(io);
        var walker = try dir.walk(r.arena);
        defer walker.deinit();
        var archive: std.tar.Writer = .{ .underlying_writer = writer, .prefix = name };
        var buffer: [4096]u8 = undefined;
        while (try walker.next(io)) |entry| {
            if (entry.kind == .directory) try r.watch(try Dir.path.join(r.arena, &.{ path, entry.path }));
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".zig")) continue;
            if (std.mem.eql(u8, entry.basename, "test.zig") or std.mem.endsWith(u8, entry.basename, "_test.zig")) continue;
            try r.watch(try Dir.path.join(r.arena, &.{ path, entry.path }));
            const file = try dir.openFile(io, entry.path, .{});
            defer file.close(io);
            const stat = try file.stat(io);
            var reader: Io.File.Reader = .initSize(file, io, &buffer, stat.size);
            try archive.writeFileTimestamp(entry.path, &reader, stat.mtime);
        }
    }

    fn update(r: *Revision, session: *Session, command: cli.Command) !protocol.Result {
        var result: protocol.Result = .empty;
        if (r.build(session, command, null)) |output| {
            result.artifact = .{ .digest = output.digest, .cache_hit = output.hit };
        } else |err| {
            result.errors = try r.failure(session, err);
        }
        result.file_system_inputs = r.inputs.items;
        return result;
    }

    fn sourceLocation(wip: *std.zig.ErrorBundle.Wip, at: Diagnostic.Site) !std.zig.ErrorBundle.SourceLocationIndex {
        return wip.addSourceLocation(.{
            .src_path = try wip.addString(at.file),
            .line = at.line - 1,
            .column = at.column - 1,
            .span_start = at.span.start,
            .span_main = at.span.main,
            .span_end = at.span.end,
        });
    }

    fn failure(r: *Revision, session: *const Session, err: anyerror) !std.zig.ErrorBundle {
        var wip = try std.zig.ErrorBundle.Wip.init(r.arena);
        defer wip.deinit();
        var log: []const u8 = "";
        if (session.diagnostics.len != 0) {
            for (session.diagnostics) |d| {
                log = d.compile_log;
                const notes = try r.arena.alloc(std.zig.ErrorBundle.ErrorMessage, d.notes.len);
                for (notes, d.notes) |*dest, note| dest.* = .{
                    .msg = try wip.addString(note.message),
                    .src_loc = try sourceLocation(&wip, note.at),
                };
                try wip.addRootErrorMessageWithNotes(.{
                    .msg = try wip.addString(d.message),
                    .notes_len = @intCast(notes.len),
                    .src_loc = try sourceLocation(&wip, d.at),
                }, notes);
            }
        } else if ((err == error.CCompilationFailed or err == error.LibcLinkFailed or err == error.UnsupportedReleaseTarget) and r.cc_errors.written().len != 0) {
            try wip.addRootErrorMessage(.{ .msg = try wip.addString(std.mem.trimEnd(u8, r.cc_errors.written(), "\n")) });
        } else {
            const message = if (r.reading) |input| try r.arena.print("cannot read {f}: {t}", .{ std.zig.fmtString(input), err }) else @errorName(err);
            try wip.addRootErrorMessage(.{ .msg = try wip.addString(message) });
        }
        return wip.toOwnedBundle(log);
    }
};

fn serve(host: *Host, session: *Session, command: cli.Command, root: []const u8) !void {
    const io = host.process.io;
    var history: c_sources.History = .init(session.gpa);
    defer history.deinit();
    host.history = &history;
    var wire: protocol.Session = .empty;
    var buf: [4096]u8 = undefined;
    const stdout = Io.File.stdout();
    try stdout.writeStreamingAll(io, try wire.handshake(.{ .flags = .{
        .output_mode = outputMode(command),
        .link_mode = session.linkMode(outputMode(command)),
        .link_libc = session.link_libc,
        .link_libcpp = false,
        .link_libunwind = false,
        .pie = false,
    } }, &buf));
    var in: [256]u8 = undefined;
    while (true) {
        const n = Io.File.stdin().readStreaming(io, &.{&in}) catch |err| switch (err) {
            error.EndOfStream => return wire.finish(),
            else => return err,
        };
        var input: []const u8 = in[0..n];
        while (try wire.next(&input)) |request| {
            if (request == .exit) return;
            var scratch = std.heap.ArenaAllocator.init(session.gpa);
            defer scratch.deinit();
            var revision: Revision = .init(scratch.allocator(), host, root);
            const result = try revision.update(session, command);
            var storage: []u8 = &buf;
            while (true) {
                const response = wire.respond(result, storage) catch |err| switch (err) {
                    error.WriteFailed => {
                        storage = try scratch.allocator().alloc(u8, storage.len * 2);
                        continue;
                    },
                    else => return err,
                };
                try stdout.writeStreamingAll(io, response);
                break;
            }
        }
    }
}

test "a listener rebuilds after edits, reports what it read and leaves the last output alone" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const root = try Dir.path.join(arena, &.{ dir, "app.zig" });
    const lib = try Dir.path.join(arena, &.{ dir, "lib.zig" });
    var process: std.process.Init = undefined;
    process.io = io;
    process.gpa = std.heap.smp_allocator;
    process.environ_map = try arena.create(std.process.Environ.Map);
    process.environ_map.* = try testing.environ.createMap(arena);
    // Compiling std's panic handler takes a Debug bs2 seven seconds.
    try tmp.dir.writeFile(io, .{ .sub_path = "app.zig", .data = "pub const panic = @import(\"std\").debug.no_panic; pub fn main() u8 { return @import(\"lib.zig\").value(); }" });
    const divide = "pub fn value() u8 { var n: u128 = 84; _ = &n; var d: u128 = 2; _ = &d; return @intCast(n / d); }";
    const Step = struct { lib: ?[]const u8, exit: u8 = 0, hit: bool = false, undefined: bool = false, message: ?[]const u8 = null };
    for ([_][]const []const u8{ &.{"-fno-emit-bin"}, &.{}, &.{"-lc"} }) |flags| {
        const args = try std.mem.concat(arena, []const u8, &.{ &.{ "build-exe", root, "--listen=-", "--cache-dir", dir }, flags });
        const command = try cli.parse(arena, args);
        const host: Host = .{ .process = process, .args = args, .dirs = .{ .local = dir, .global = dir } };
        var session = Session.init(std.heap.smp_allocator);
        defer session.deinit();
        session.target = try target.resolve("x86_64-linux-gnu", &builtin.target);
        session.link_libc = command.build_exe.link_libc;
        var last: ?Digest = null;
        for ([_]Step{
            // Only a check may leave a symbol undefined, and the build after
            // it must not take the check's word for it.
            .{ .lib = "extern fn missing() u8; pub fn value() u8 { return missing(); }", .undefined = true },
            // The next edit removes the only use of compiler_rt's __udivti3.
            .{ .lib = divide, .exit = 42 },
            .{ .lib = divide, .exit = 42, .hit = true },
            .{ .lib = "pub fn value() u8 { return 7; }", .exit = 7 },
            .{ .lib = "pub fn value() u8 { return 256; }", .message = "type 'u8' cannot represent integer value '256'" },
            .{ .lib = "pub fn value() u8 { return (; }", .message = "expected expression, found ';'" },
            .{ .lib = null, .message = "unable to load \"lib.zig\": FileNotFound" },
            .{ .lib = "pub fn value() u8 { return 9; }", .exit = 9 },
        }) |step| {
            if (step.lib) |text| try tmp.dir.writeFile(io, .{ .sub_path = "lib.zig", .data = text }) else try tmp.dir.deleteFile(io, "lib.zig");
            var revision: Revision = .init(arena, &host, root);
            const result = try revision.update(&session, command);
            for ([_][]const u8{ root, lib }) |path| {
                var watched = std.mem.splitScalar(u8, result.file_system_inputs, 0);
                while (watched.next()) |input| {
                    if (std.mem.eql(u8, input[1..], path)) break;
                } else return error.TestMissingWatch;
            }
            if (step.undefined and !command.checkOnly()) {
                try testing.expect(result.artifact == null);
                continue;
            }
            if (step.message) |message| {
                try testing.expect(result.artifact == null);
                const errors = result.errors;
                const err = errors.getErrorMessage(errors.getMessages()[0]);
                try testing.expectEqualStrings(message, errors.nullTerminatedString(err.msg));
                try testing.expectEqualStrings(lib, try Dir.path.resolveAlloc(arena, &.{ try std.process.currentPathAlloc(io, arena), errors.nullTerminatedString(errors.getSourceLocation(err.src_loc).src_path) }));
                continue;
            }
            const artifact = result.artifact orelse return error.TestMissingArtifact;
            try testing.expectEqual(step.hit, artifact.cache_hit);
            if (command.checkOnly()) continue;
            if (step.hit) try testing.expectEqual(last.?, artifact.digest);
            if (last != null and !step.hit and !session.link_libc) try testing.expect(!std.mem.eql(u8, &last.?, &artifact.digest));
            last = artifact.digest;
            var child = try std.process.spawn(io, .{ .argv = &.{try revision.cacheOutput(artifact.digest, "app")} });
            try testing.expectEqual(step.exit, (try child.wait(io)).exited);
        }
    }

    // Without a cache every file comes through the session's requests.
    try process.environ_map.put("BS_CACHE", "off");
    const args = &[_][]const u8{ "build-exe", root, "--listen=-", "--cache-dir", dir };
    const host: Host = .{ .process = process, .args = args, .dirs = .{ .local = dir, .global = dir } };
    var session = Session.init(std.heap.smp_allocator);
    defer session.deinit();
    session.target = try target.resolve("x86_64-linux", &builtin.target);
    for ([_]struct { lib: []const u8, ok: bool }{
        .{ .lib = "pub fn value() u8 { return @embedFile(\"app.zig\")[0]; }", .ok = true },
        .{ .lib = "pub fn value() u8 { return @embedFile(\"none\")[0]; }", .ok = false },
        .{ .lib = "pub fn value() u8 { return @embedFile(\"../none\")[0]; }", .ok = false },
    }) |step| {
        try tmp.dir.writeFile(io, .{ .sub_path = "lib.zig", .data = step.lib });
        var revision: Revision = .init(arena, &host, root);
        const result = try revision.update(&session, try cli.parse(arena, args));
        try testing.expectEqual(step.ok, result.artifact != null);
        const artifact = result.artifact orelse continue;
        var child = try std.process.spawn(io, .{ .argv = &.{try revision.cacheOutput(artifact.digest, "app")} });
        try testing.expectEqual('p', (try child.wait(io)).exited);
    }
}

test "the session's target decides the code, and a cache keeps each target's apart" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const root = try Dir.path.join(arena, &.{ dir, "a.zig" });
    var process: std.process.Init = undefined;
    process.io = io;
    process.gpa = std.heap.smp_allocator;
    process.environ_map = try arena.create(std.process.Environ.Map);
    process.environ_map.* = try testing.environ.createMap(arena);
    // An exported string says what the program saw of its target.
    try tmp.dir.writeFile(io, .{ .sub_path = "a.zig", .data =
        \\const b = @import("builtin");
        \\pub const panic = @import("std").debug.no_panic;
        \\export const seen = "<" ++ @tagName(b.cpu.arch) ++ "-" ++ @tagName(b.os.tag) ++ " " ++ b.cpu.model.name ++ " " ++ @tagName(b.zig_backend) ++ ">";
        \\
    });
    // One command line, as `native` is on hosts that share a cache.
    const args = &[_][]const u8{ "build-obj", root, "--listen=-", "--cache-dir", dir };
    const command = try cli.parse(arena, args);
    const host: Host = .{ .process = process, .args = args, .dirs = .{ .local = dir, .global = dir } };
    const Case = struct { triple: []const u8, cpu: ?[]const u8 = null, no_llvm: bool = false, magic: []const u8, machine: ?std.elf.EM = null, seen: []const u8 };
    const cases = [_]Case{
        .{ .triple = "x86_64-linux", .magic = "\x7fELF", .machine = .X86_64, .seen = "<x86_64-linux x86_64 stage2_x86_64>" },
        .{ .triple = "x86_64-linux", .cpu = "x86_64_v2", .magic = "\x7fELF", .machine = .X86_64, .seen = "<x86_64-linux x86_64_v2 stage2_x86_64>" },
        .{ .triple = "aarch64-linux", .magic = "\x7fELF", .machine = .AARCH64, .seen = "<aarch64-linux generic stage2_llvm>" },
        .{ .triple = "aarch64-linux", .cpu = "neoverse_n1", .magic = "\x7fELF", .machine = .AARCH64, .seen = "<aarch64-linux neoverse_n1 stage2_llvm>" },
        .{ .triple = "aarch64-linux", .no_llvm = true, .magic = "\x7fELF", .machine = .AARCH64, .seen = "<aarch64-linux generic stage2_aarch64>" },
        .{ .triple = "aarch64-macos", .magic = "\xcf\xfa\xed\xfe", .seen = "<aarch64-macos apple_m1 stage2_llvm>" },
    };
    // An image in memory costs a full compile: only Mach-O's, which no other
    // test asks for.
    for ([_][]const u8{ "off", "on", "on" }, [_]bool{ false, false, true }, [_][]const Case{ cases[cases.len - 1 ..], &cases, &cases }) |mode, again, some| {
        try process.environ_map.put("BS_CACHE", mode);
        for (some) |case| {
            var session = Session.init(std.heap.smp_allocator);
            defer session.deinit();
            session.target = try target.resolve(case.triple, &builtin.target);
            session.no_llvm = case.no_llvm;
            var errors: Io.Writer.Allocating = .init(arena);
            if (case.cpu) |name| session.target.cpu = try resolveCpu(arena, io, &session.target, name, &errors.writer);
            var revision: Revision = .init(arena, &host, root);
            const artifact = (try revision.update(&session, command)).artifact orelse return error.TestMissingArtifact;
            try testing.expectEqual(again, artifact.cache_hit);
            const image = try Dir.cwd().readFileAlloc(io, try revision.cacheOutput(artifact.digest, "a.o"), arena, .limited(1 << 24));
            try testing.expectStringStartsWith(image, case.magic);
            if (case.machine) |machine| try testing.expectEqual(@backingInt(machine), std.mem.readInt(u16, image[18..20], .little));
            try testing.expect(std.mem.find(u8, image, case.seen) != null);
        }
    }

    // No release code for a target whose IR bs does not write.
    var session = Session.init(std.heap.smp_allocator);
    defer session.deinit();
    session.target = try target.resolve("aarch64-linux", &builtin.target);
    session.optimize = .fast;
    var revision: Revision = .init(arena, &host, root);
    const errors = (try revision.update(&session, try cli.parse(arena, args ++ .{"-Ofast"}))).errors;
    try testing.expectEqualStrings("error: bs2 compiles for aarch64-linux only in Debug; its release modes are for x86_64-linux", errors.nullTerminatedString(errors.getErrorMessage(errors.getMessages()[0]).msg));
}

test "an edit reuses nothing that earlier edits made out of date while no code reached it" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const root = try Dir.path.join(arena, &.{ dir, "a.zig" });
    var process: std.process.Init = undefined;
    process.io = io;
    process.gpa = std.heap.smp_allocator;
    process.environ_map = try arena.create(std.process.Environ.Map);
    process.environ_map.* = try testing.environ.createMap(arena);
    const args = &[_][]const u8{ "build-exe", root, "--cache-dir", dir };
    const command = try cli.parse(arena, args);
    const host: Host = .{ .process = process, .args = args, .dirs = .{ .local = dir, .global = dir } };
    const plain = "";
    const assembly = "comptime { asm (\"\"); }\n";
    // `mid.f` calls `leaf.f`. Each edit has its own way to leave the old
    // `mid.f` in the cache: made inline, or no longer called.
    for ([_]struct { head: []const u8, call: bool, mid: []const u8, leaf: []const u8, k: u8, exit: u8 }{
        .{ .head = plain, .call = true, .mid = "", .leaf = "", .k = 1, .exit = 28 },
        .{ .head = plain, .call = true, .mid = "inline", .leaf = "inline", .k = 2, .exit = 29 },
        .{ .head = plain, .call = true, .mid = "", .leaf = "inline", .k = 2, .exit = 29 },
        .{ .head = plain, .call = false, .mid = "", .leaf = "inline", .k = 3, .exit = 5 },
        // The new assembly makes this build give up on the quick replay.
        .{ .head = assembly, .call = true, .mid = "", .leaf = "inline", .k = 3, .exit = 30 },
    }) |step| {
        try tmp.dir.writeFile(io, .{ .sub_path = "a.zig", .data = try arena.print(
            \\pub const panic = @import("std").debug.no_panic;
            \\{s}pub fn main() u8 {{
            \\    var x: u8 = 5;
            \\    _ = &x;
            \\    return if ({}) @import("top.zig").f(x) +% @import("leaf.zig").f(x) else x;
            \\}}
        , .{ step.head, step.call }) });
        try tmp.dir.writeFile(io, .{ .sub_path = "top.zig", .data = "const mid = @import(\"mid.zig\"); pub fn f(x: u8) u8 { return mid.f(x +% mid.k); }" });
        try tmp.dir.writeFile(io, .{ .sub_path = "mid.zig", .data = try arena.print("const leaf = @import(\"leaf.zig\"); pub const k: u8 = 7; const n: u8 = leaf.k; pub {s} fn f(x: u8) u8 {{ return leaf.f(x +% n); }}", .{step.mid}) });
        try tmp.dir.writeFile(io, .{ .sub_path = "leaf.zig", .data = try arena.print("pub const k: u8 = {d}; pub {s} fn f(x: u8) u8 {{ return x +% 5; }}", .{ step.k, step.leaf }) });
        var session = Session.init(std.heap.smp_allocator);
        defer session.deinit();
        session.target = try target.resolve("x86_64-linux", &builtin.target);
        var revision: Revision = .init(arena, &host, root);
        const artifact = (try revision.update(&session, command)).artifact orelse return error.TestMissingArtifact;
        var child = try std.process.spawn(io, .{ .argv = &.{try revision.cacheOutput(artifact.digest, "a")} });
        try testing.expectEqual(step.exit, (try child.wait(io)).exited);
    }
}

test "--unproven names each check that remains, and what a program says removes its check" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const path = try Dir.path.join(arena, &.{ root, "a.zig" });
    var process: std.process.Init = undefined;
    process.io = io;
    process.gpa = std.heap.smp_allocator;
    process.environ_map = try arena.create(std.process.Environ.Map);
    process.environ_map.* = try testing.environ.createMap(arena);
    // `get` is inlined twice, once where its index is known.
    try tmp.dir.writeFile(io, .{ .sub_path = "a.zig", .data =
        \\const std = @import("std");
        \\pub const panic = std.debug.no_panic;
        \\var table: [8]u8 = @splat(0);
        \\inline fn get(i: u8) u8 {
        \\    return table[i];
        \\}
        \\export fn plain(s: [*]const u8, n: usize, i: usize) u8 {
        \\    return s[0..n][i];
        \\}
        \\export fn asserted(s: [*]const u8, n: usize, i: usize) u8 {
        \\    std.debug.assert(i < n);
        \\    return s[0..n][i];
        \\}
        \\export fn guarded(s: [*]const u8, n: usize, i: usize) u8 {
        \\    return if (i < n) s[0..n][i] else get(@truncate(i & 7));
        \\}
        \\export fn unknown(i: u8) u8 {
        \\    return get(i);
        \\}
        \\pub fn main() void {}
        \\
    });
    const args = &[_][]const u8{ "build-exe", path, "--unproven", "-femit-bin=a" };
    var session = Session.init(std.heap.smp_allocator);
    defer session.deinit();
    session.target = try target.resolve("x86_64-linux", &builtin.target);
    const host: Host = .{ .process = process, .args = args, .dirs = .{ .local = root, .global = root } };
    var revision: Revision = .init(arena, &host, path);
    _ = try revision.build(&session, try cli.parse(arena, args), try Dir.path.join(arena, &.{ root, "a" }));
    var out: Io.Writer.Allocating = .init(arena);
    try writeUnproven(arena, io, session.checks, &out.writer);
    const cwd = try std.process.currentPathAlloc(io, arena);
    const shown = std.mem.cutPrefix(u8, path, try arena.print("{s}/", .{cwd})) orelse path;
    try testing.expectEqualStrings(try arena.print(
        \\{s}:5:17: unproven: the index may be out of bounds, index u8, length 8, in 1 of 2 copies
        \\    return table[i];
        \\{s}:8:19: unproven: the index may be out of bounds
        \\    return s[0..n][i];
        \\3 of 5 checks proven. 2 remain, at 2 places.
        \\
    , .{ shown, shown }), out.written());
}
