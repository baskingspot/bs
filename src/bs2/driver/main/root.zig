//! The process boundary. Read requested sources and explicit link inputs; never
//! expose a partially written image to the caller or the child process.

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");

const c_sources = @import("c_sources");
const cli = @import("cli");
const Diagnostic = @import("diagnostic").Diagnostic;
const executable_cache = @import("executable_cache");
const protocol = @import("protocol");
const Session = @import("session").Session;
const target = @import("target");
const runner = @import("test_runner");
const toolchain = @import("toolchain");

/// Whether the session runs bs's own compiler (src/bs2/CoreSession.zig).
const is_core = @hasDecl(Session, "is_core");

const libc = @import("libc.zig");
const stamp = @import("stamp.zig");

pub fn main(init: std.process.Init) !u8 {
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
    if (builtin.cpu.arch != .x86_64 or builtin.os.tag != .linux) return error.UnsupportedBackend;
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

fn spawnInteractive(io: Io, exe: []const u8) !struct { std.process.Child, Io.File } {
    if (builtin.os.tag != .linux) return error.CannotRunTarget;
    const linux = std.os.linux;
    // Io.net.Socket.createPair only accepts IP families. Inherit just the
    // startup endpoint, leaving all three standard streams to the tests.
    var fds: [2]i32 = undefined;
    if (linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &fds) != 0) return error.TestSocketFailed;
    const channel: Io.File = .{ .handle = fds[0], .flags = .{ .nonblocking = false } };
    errdefer channel.close(io);
    defer _ = linux.close(fds[1]);
    const fd = linux.fcntl(fds[1], linux.F.DUPFD, 3);
    if (linux.errno(fd) != .SUCCESS) return error.TestSocketFailed;
    defer _ = linux.close(@intCast(fd));
    var buf: [32]u8 = undefined;
    const arg = try std.mem.print(&buf, "--bs2-fd={d}", .{fd});
    return .{ try std.process.spawn(io, .{ .argv = &.{ exe, arg } }), channel };
}

fn runTests(io: Io, exe: []const u8, tests: []const runner.Test, interactive: bool, errors: *Io.Writer) !u8 {
    var child, const channel = if (interactive) try spawnInteractive(io, exe) else batch: {
        const child = try std.process.spawn(io, .{ .argv = &.{exe}, .stdout = .pipe });
        break :batch .{ child, child.stdout.? };
    };
    defer if (interactive) channel.close(io);
    defer child.kill(io);

    var report = runner.Report.init(tests);
    var buf: [4096]u8 = undefined;
    var reader = channel.readerStreaming(io, &buf);
    while (true) {
        if (try report.next(errors) and interactive) {
            try errors.flush();
            try channel.writeStreamingAll(io, "\x01");
        }
        const status = reader.interface.takeByte() catch |err| switch (err) {
            error.EndOfStream => break,
            error.ReadFailed => return reader.err.?,
        };
        try report.accept(errors, status);
    }
    const term = try child.wait(io);
    if (term != .exited or term.exited > 1) {
        try errors.print("test runner terminated: {any}\n", .{term});
        return 1;
    }
    try report.finish(errors, term.exited);
    return term.exited;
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
    const platform = try target.resolve(triple, &builtin.target);
    if (platform.cpu.arch != .x86_64 or platform.os.tag != .linux) return error.UnsupportedBackend;
    if (run and (builtin.cpu.arch != .x86_64 or builtin.os.tag != .linux)) return error.CannotRunTarget;

    if (command == .translate_c) {
        const arena = init.arena.allocator();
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

    const opts = switch (command) {
        .build_exe, .build_obj, .build_lib, .run, .@"test" => |*b| b,
        else => unreachable,
    };
    const graph = &opts.graph;
    if (graph.modules.count() > 1) {
        const arena = init.arena.allocator();
        try graph.locate(arena, try std.process.currentPathAlloc(io, arena));
    }
    const cwd = Dir.cwd();
    var session = Session.init(init.gpa);
    if (is_core) session.target = platform else {
        session.abi = platform.abi;
        session.linux_range = platform.os.version_range.linux.range;
        session.glibc = platform.os.version_range.linux.glibc;
    }
    session.cpu = opts.cpu orelse platform.cpu.model;
    session.single_threaded = opts.single_threaded;
    if (opts.link_libc and platform.abi == .none) return error.UnsupportedTarget;
    session.link_libc = opts.link_libc;
    session.pie = opts.pie;
    var cache = if (is_core) @as(?Caches, null) else caches(init, &session, command) catch null;
    defer if (cache) |*c| c.syntax.deinit();
    defer session.deinit();
    if (command.listener() != null) {
        try serve(init, &session, command, root, if (cache) |*c| c else null);
        return 0;
    }
    var failure_path: [Dir.max_path_bytes]u8 = undefined;
    if (!is_core) session.failure_path = &failure_path;
    var revision: Revision = .init(init.arena.allocator(), root);
    const host: Host = .{
        .process = init,
        .published = if (command == .build_exe and opts.emit == .path) opts.emit.path else null,
    };
    const manifest = if (cache) |c| c.manifest else null;
    if (cache) |*c| revision.syntax = &c.syntax;
    const cached: ?Host.Hit = if (is_core) null else if (manifest) |path| host.reuse(&revision, opts, path) catch null else null;
    if (cached) |hit| if (hit == .published) return 0;
    if (cached == null and cache != null) revision.input_hash = .{};
    const analysis = if (cached == null) revision.analyze(host, &session, command) else {};
    try errors.writeAll(revision.cc_errors.written());
    analysis catch |err| {
        if (hasDiagnostics(&session)) {
            for (try revision.diagnostics(&session)) |d| try d.write(errors);
            return 1;
        }
        if (revision.reading) |path| {
            try errors.print("bs2: cannot read {f}: {t}\n", .{ std.zig.fmtString(path), err });
            return 1;
        }
        if (is_core) return err;
        const decl = session.failed_decl orelse return err;
        try Diagnostic.writePrefix(errors, try revision.path(decl.file), decl.location);
        try errors.print("{t} while analyzing declaration\n", .{err});
        return 1;
    };
    // The final supply analyzed all selected roots and their dependencies.
    if (command.checkOnly()) return 0;
    const interactive = !is_core and command == .@"test" and run and
        (session.link_libc or revision.objects.len != 0 or revision.archives.len != 0 or session.mayPerformIo());
    const cc_end = revision.cc_errors.written().len;
    const image = if (cached) |hit| hit.image else revision.link(host, &session, command) catch |err| {
        try errors.writeAll(revision.cc_errors.written()[cc_end..]);
        if (is_core and hasDiagnostics(&session)) {
            for (try revision.diagnostics(&session)) |d| try d.write(errors);
            return 1;
        }
        if (revision.linkHint(err)) |hint| try errors.print("bs2: {s}\n", .{hint});
        return err;
    };
    defer init.gpa.free(image);
    try errors.writeAll(revision.cc_errors.written()[cc_end..]);

    const temporary = opts.emit == .temporary;
    const path = if (temporary) blk: {
        if (!run) return 0;
        var nonce: [16]u8 = undefined;
        io.random(&nonce);
        break :blk try init.arena.allocator().print("{s}/bs2/run/{x}/{s}", .{ opts.cache_dir, &nonce, opts.emit.temporary });
    } else opts.emit.path;
    if (!temporary and (std.mem.endsWith(u8, path, ".zig") or
        (opts.c_sources.len != 0 and c_sources.isSourceOrHeader(path)))) return error.InvalidOutput;
    publish(io, path, &.{image}, if (temporary) .temporary else .explicit, outputMode(command)) catch |err| {
        try errors.print("bs2: cannot write {f}: {t}\n", .{ std.zig.fmtString(path), err });
        return 1;
    };
    defer if (temporary) {
        cwd.deleteFile(io, path) catch |err| std.log.warn("cannot remove {s}: {t}", .{ path, err });
        const dir = Dir.path.dirname(path).?;
        cwd.deleteDir(io, dir) catch |err| std.log.warn("cannot remove {s}: {t}", .{ dir, err });
    };
    if (!is_core) if (manifest) |record| {
        if (cached == null) host.storeDirect(&revision, opts, record, image);
    };
    if (!run) return 0;
    const exe = if (temporary or Dir.path.isAbsolute(path)) path else try init.arena.allocator().print("./{s}", .{path});
    // The core links Zig's own test runner, which reports by itself.
    if (!is_core and command == .@"test") {
        const tests = session.committed.?.tests.?;
        return runTests(io, exe, tests, interactive, errors);
    }
    const argv: []const []const u8 = if (command == .@"test") &.{exe} else try opts.runArgv(init.arena.allocator(), exe);
    var child = try std.process.spawn(io, .{ .argv = argv });
    return switch (try child.wait(io)) {
        .exited => |code| code,
        else => |term| {
            try errors.print("bs2: program terminated: {any}\n", .{term});
            return 1;
        },
    };
}

fn hasDiagnostics(session: *const Session) bool {
    return if (is_core) session.diagnostics.len != 0 else session.diagnostic != null;
}

fn outputMode(command: cli.Command) std.builtin.OutputMode {
    return switch (command) {
        .build_obj => .Obj,
        .build_lib => .Lib,
        else => .Exe,
    };
}

fn publish(io: Io, path: []const u8, parts: []const []const u8, mode: enum { temporary, explicit, cache, syntax }, output: std.builtin.OutputMode) !void {
    var file = try Dir.cwd().createFileAtomic(io, path, .{
        // Syntax snapshots include source text. Keep them private.
        .permissions = if (mode == .syntax) .fromMode(0o600) else if (output == .Exe) .executable_file else .default_file,
        .replace = mode != .temporary,
        .make_path = mode != .explicit,
    });
    defer file.deinit(io);
    // On ext4, replacing a file can force delayed allocation of the entire
    // new image or manifest. Reserve its blocks on the private inode first.
    // Unsupported filesystems still take the ordinary checked write path.
    if (builtin.os.tag == .linux and (mode == .explicit or mode == .cache)) {
        var size: usize = 0;
        for (parts) |part| size += part.len;
        if (size >= 1 << 20) _ = std.os.linux.fallocate(file.file.handle, 0, 0, @intCast(size));
    }
    for (parts) |part| try file.file.writeStreamingAll(io, part);
    if (mode == .temporary) try file.link(io) else try file.replace(io);
}

// Check the root and first import immediately, then space checks farther
// apart as the application gives way to library inputs.
fn checkpoint(count: usize) ?usize {
    return switch (count) {
        1 => 0,
        2 => 1,
        8 => 2,
        32 => 3,
        else => null,
    };
}

const Revision = struct {
    arena: Allocator,
    root: []const u8,
    syntax: ?*SyntaxStore = null,
    graph: cli.Graph = .empty,
    compiler: ?[]const u8 = null,
    zig_lib_dir: ?[]const u8 = null,
    reading: ?[]const u8,
    inputs: std.ArrayList(u8),
    input_hash: ?std.Build.Cache.HashHelper = null,
    hashed_inputs: usize = 0,
    prefixes: [4][4]u8 = @splat(@splat(0)),
    restored: ?executable_cache.Entry.Verified = null,
    declarations: []const u8 = &.{},
    previous_inputs: []const u8 = &.{},
    cc_errors: Io.Writer.Allocating,
    objects: []const Session.LinkInput = &.{},
    archives: []const Session.LinkInput = &.{},

    fn init(arena: Allocator, root: []const u8) Revision {
        return .{ .arena = arena, .root = root, .reading = null, .inputs = .empty, .cc_errors = .init(arena) };
    }

    fn path(r: *Revision, name: []const u8) ![]const u8 {
        if (Session.library(name)) |lib| return Dir.path.join(r.arena, &.{ r.zig_lib_dir orelse "", lib.directory, lib.relative });
        const root, const relative = r.graph.source(r.root, name);
        const parent = Dir.path.dirname(root) orelse return r.arena.dupe(u8, relative);
        return Dir.path.join(r.arena, &.{ parent, relative });
    }

    // Keep AstGen order. Present Sema errors by source location without
    // changing the session's demand order or moving the trailing log.
    fn diagnostics(r: *Revision, session: *const Session) ![]const Diagnostic {
        var list: std.ArrayList(Diagnostic) = .empty;
        if (is_core) {
            for (session.diagnostics) |diag| try list.append(r.arena, try r.resolvePaths(diag));
            return list.items;
        }
        while (session.diagnosticAt(list.items.len)) |diag| try list.append(r.arena, try r.resolvePaths(diag));
        try Diagnostic.sort(list.items[session.frontend_count..], r.arena);
        return list.items;
    }

    fn resolvePaths(r: *Revision, diag: Diagnostic) !Diagnostic {
        var d = diag;
        d.file = try r.path(diag.file);
        const notes = try r.arena.dupe(Diagnostic.Note, diag.notes);
        for (notes) |*note| {
            if (note.file) |file| note.file = try r.path(file);
        }
        d.notes = notes;
        return d;
    }

    fn watch(r: *Revision, input: []const u8) !void {
        if (r.inputs.items.len != 0) try r.inputs.append(r.arena, 0);
        try r.inputs.append(r.arena, executable_cache.cwd_prefix);
        try r.inputs.appendSlice(r.arena, input);
    }

    fn hashSource(r: *Revision, input: []const u8, digest: std.Build.Cache.BinDigest) void {
        const hash = &r.input_hash.?;
        hash.addBytes(input);
        hash.add(digest);
        r.hashed_inputs += 1;
        if (checkpoint(r.hashed_inputs)) |i| r.prefixes[i] = hash.peekBin()[0..4].*;
    }

    fn readInput(r: *Revision, io: Io, name: []const u8, listen: bool) !Session.LinkInput {
        if (listen) try r.watch(name);
        r.reading = name;
        const bytes = try Dir.cwd().readFileAlloc(io, name, r.arena, .limited(1 << 28));
        r.reading = null;
        return .{ .name = name, .bytes = bytes };
    }

    fn analyze(r: *Revision, host: anytype, session: *Session, command: cli.Command) !void {
        const opts = switch (command) {
            .build_exe, .build_obj, .build_lib, .run, .@"test" => |*b| b,
            else => unreachable,
        };
        const listen = opts.listen != null;
        if (listen) for (opts.c_sources) |source| try r.watch(source.path);
        if (r.root.len == 0) return host.linkInputs(r, opts, .Lib);
        if (is_core) return r.analyzeCore(host, session, command, opts);
        const basename = Dir.path.basename(r.root);
        session.collect_object_errors = command == .build_obj;
        var requested: ?[]const u8 = switch (command) {
            .@"test" => |t| tests: {
                const cwd = try host.currentPath(r.arena);
                const directory = try Dir.path.resolveAlloc(r.arena, &.{ cwd, Dir.path.dirname(r.root) orelse "." });
                if (std.mem.endsWith(u8, directory, "/std") or std.mem.find(u8, directory, "/std/") != null) {
                    const lib = try host.library(r, t.zig_lib_dir);
                    r.zig_lib_dir = lib;
                    const standard = try Dir.path.resolveAlloc(r.arena, &.{ cwd, lib, "std" });
                    if (std.mem.cutPrefix(u8, directory, standard)) |suffix| {
                        if (suffix.len == 0 and std.mem.eql(u8, basename, "std.zig"))
                            break :tests try session.requestSelectedTests("std:std.zig", .{ .filters = t.filters });
                        if (suffix.len == 0 or suffix[0] == '/') {
                            const first = try session.requestTests(basename, t.filters);
                            errdefer session.cancel();
                            try session.setOverlappingRoots(directory, standard);
                            break :tests first;
                        }
                    }
                }
                break :tests try session.requestTests(basename, t.filters);
            },
            .build_obj => try session.request(basename, null),
            .build_lib => try session.requestLibrary(basename),
            // -fentry selects a linker symbol. A check still analyzes Zig's main.
            .build_exe, .run => |b| if (b.entry != null and !command.checkOnly()) try session.request(basename, b.entry.?) else try session.requestMain(basename),
            else => unreachable,
        };
        // supply rolls back its own failures and leaves the diagnostic for us.
        errdefer if (session.state != .idle) session.cancel();
        r.graph = opts.graph;
        session.setModules(r.graph.modules);
        if (r.input_hash != null) {
            // Direct commands keep the manifest in the process arena. A
            // listener frees its revision arena after sending the reply.
            if (opts.listen == null) session.restorePersistentDeclarations(r.declarations) else session.restoreDeclarations(r.declarations);
        }
        if (opts.listen != null and opts.listen.?.docs != null and r.zig_lib_dir == null)
            r.zig_lib_dir = try host.library(r, opts.zig_lib_dir);
        // Startup diagnostics can refer to std even for a self-contained root.
        errdefer if (session.diagnostic) |d| if (r.zig_lib_dir == null and Session.library(d.file) != null) {
            r.zig_lib_dir = host.library(r, opts.zig_lib_dir) catch null;
        };
        var slots: Session.SyntaxCache.Slots = .{};
        var prefetched_prefix = false;
        var batch: Session.Candidates = .{};
        const cold_start = r.declarations.len == 0 and r.previous_inputs.len == 0;
        var cold: ColdImports = .{};
        defer session.candidates = null;
        // Supply borrows raw bytes only for the call. Keep storage for the
        // next read, but don't pin a large embed through the whole revision.
        var scratch = std.heap.ArenaAllocator.init(session.gpa);
        defer scratch.deinit();
        while (requested) |name| {
            if (r.zig_lib_dir == null and Session.library(name) != null) {
                r.zig_lib_dir = try host.library(r, opts.zig_lib_dir);
            }
            const input = try r.path(name);
            if (listen or r.input_hash != null) try r.watch(input);
            const buffer = if (r.input_hash != null and !command.checkOnly()) try session.validationBuffer() else null;
            const bytes = host.readSource(scratch.allocator(), input, buffer) catch |err| {
                if (err != error.OutOfMemory) try session.failRead(name, err);
                return err;
            };
            defer _ = scratch.reset(.{ .retain_with_limit = 1 << 20 });
            const prefix = r.syntax != null and session.wantsPrefixSyntax();
            const candidates = r.syntax != null and session.wantsCandidates();
            // Replay validates some sources without fetching syntax. Reserve
            // their slots so later collisions resolve just as on a cold build.
            if (r.syntax != null and buffer != null) _ = slots.take(name, bytes.len);
            const slot = if (prefix or candidates) slots.take(name, bytes.len) else null;
            // Captured methods can suspend well after the application window.
            // Allow one more bounded prediction before the library tail.
            if (candidates and r.previous_inputs.len != 0 and r.zig_lib_dir != null and (!prefix or !prefetched_prefix)) {
                batch = .{};
                r.syntax.?.prefetch(r, input, slots, if (prefix) 32 else 8, &batch) catch {
                    batch.len = 0;
                };
                if (prefix) prefetched_prefix = true else r.previous_inputs = &.{};
                if (batch.len != 0) session.candidates = &batch;
            }
            if (candidates and prefix and cold_start and r.zig_lib_dir != null and r.syntax.?.maps.items.len == 0) {
                cold.fill(r, session, &batch) catch {
                    cold.remaining = 0;
                };
                if (batch.len != 0) session.candidates = &batch;
            }
            const before = batch.consumed;
            const buffered = buffer != null and bytes.ptr == buffer.?.ptr;
            var digest: std.Build.Cache.BinDigest = undefined;
            const next = if (buffered)
                session.supplyBuffered(bytes.len, &digest)
            else if (slot) |entry|
                r.syntax.?.supply(session, name, bytes, entry)
            else if (command.checkOnly()) session.supply(bytes) else session.supplyAndGenerate(bytes);
            if (r.input_hash) |*hash| {
                if (command.checkOnly()) {
                    hash.addBytes(input);
                    hash.addBytes(bytes);
                } else r.hashSource(input, if (buffered) digest else Session.sourceDigest(bytes));
            }
            // A failed analysis must report its actual watches too.
            for (batch.items[before..batch.consumed]) |item| {
                const consumed = try r.path(item.path);
                const source = switch (item.input) {
                    .bytes => |raw| raw,
                    .syntax => |parsed| parsed.tree.source,
                };
                try r.watch(consumed);
                r.hashSource(consumed, Session.sourceDigest(source));
                const entry = slots.take(item.path, source.len) orelse continue;
                if (!cold_start) continue;
                _ = next catch continue;
                r.syntax.?.save(session, item.path, entry);
            }
            requested = try next;
        }
        if (opts.objects.len + opts.archives.len + opts.c_sources.len != 0) try host.linkInputs(r, opts, outputMode(command));
    }

    /// The core pulls archive members while it analyzes, so it takes the
    /// link inputs first. A file the driver cannot read is the compiler's
    /// to report, at its import.
    fn analyzeCore(r: *Revision, host: anytype, session: *Session, command: cli.Command, opts: anytype) !void {
        r.graph = opts.graph;
        r.zig_lib_dir = try host.library(r, opts.zig_lib_dir);
        if (opts.objects.len + opts.archives.len + opts.c_sources.len != 0) try host.linkInputs(r, opts, outputMode(command));
        errdefer session.cancel();
        var requested = try session.start(.{
            .root = Dir.path.basename(r.root),
            .output = outputMode(command),
            .entry = opts.entry,
            .tests = if (command == .@"test") opts.filters else null,
            .modules = r.graph.modules,
            .objects = r.objects,
            .archives = r.archives,
        });
        var scratch = std.heap.ArenaAllocator.init(session.gpa);
        defer scratch.deinit();
        while (requested) |name| {
            const input = try r.path(name);
            if (opts.listen != null) try r.watch(input);
            requested = if (host.readSource(scratch.allocator(), input, null)) |bytes| try session.supply(bytes) else |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => try session.fail(err),
            };
            _ = scratch.reset(.{ .retain_with_limit = 1 << 20 });
        }
    }

    fn link(r: *Revision, host: anytype, session: *Session, command: cli.Command) ![]u8 {
        if (!session.link_libc or outputMode(command) != .Exe) return r.emit(session);
        const opts = switch (command) {
            .build_exe, .run, .@"test" => |*b| b,
            else => unreachable,
        };
        const obj = try session.finish();
        defer session.gpa.free(obj);
        return host.linkLibc(r, opts, .{
            .program = obj,
            .objects = r.objects,
            .archives = r.archives,
            .math = if (is_core) null else Session.mathObject(session.committed.?.math),
        });
    }

    fn emit(r: *Revision, session: *Session) ![]u8 {
        if (r.root.len == 0) return Session.writeArchive(session.gpa, null, r.objects);
        if (is_core) return session.finish();
        const image = try session.finishWithInputs(r.objects, r.archives);
        if (r.input_hash != null) {
            const limit = executable_cache.Entry.remaining(r.inputs.items);
            r.declarations = session.saveDeclarations(r.arena, limit) catch &.{};
        }
        return image;
    }

    /// The reply belongs to this update's arena, including any diagnostic
    /// copied from the session before the next request clears it.
    fn update(r: *Revision, host: anytype, session: *Session, command: cli.Command) !protocol.Result {
        var result: protocol.Result = .empty;
        if (r.compile(host, session, command)) |digest| {
            result.artifact = .{ .digest = digest, .cache_hit = false };
        } else |err| {
            result.errors = try r.failure(session, err);
        }
        result.file_system_inputs = r.inputs.items;
        return result;
    }

    fn compile(r: *Revision, host: anytype, session: *Session, command: cli.Command) !std.Build.Cache.BinDigest {
        // Zig reports a digest even for a successful check with no output file.
        const opts = command.listener().?;
        if (command.checkOnly()) {
            r.input_hash = .{};
            const hash = &r.input_hash.?;
            hash.addBytes(@tagName(command));
            hash.addBytes(opts.name);
            hash.addBytes(session.cpu.name);
            hash.add(session.single_threaded);
            hash.add(session.link_libc);
            hash.add(session.pie);
            const options = switch (command) {
                .build_exe, .build_obj, .build_lib, .@"test" => |*b| b,
                else => unreachable,
            };
            const modules = options.graph.modules;
            hash.add(modules.count());
            for (modules.keys(), modules.values()) |name, module| {
                hash.addBytes(name);
                hash.add(module.single_threaded orelse session.single_threaded);
            }
            hash.addBytes(options.target);
            if (command == .@"test") hash.addListOfBytes(options.filters) else hash.addOptionalBytes(options.entry);
        }
        try r.analyze(host, session, command);
        errdefer if (is_core or session.state != .idle) session.cancel();
        if (command.checkOnly()) {
            const hash = &r.input_hash.?;
            session.cancel();
            for ([_][]const Session.LinkInput{ r.objects, r.archives }) |inputs| {
                for (inputs) |input| {
                    if (input.objects_before) |position| hash.add(position);
                    hash.addBytes(input.name);
                    hash.addBytes(input.bytes);
                }
            }
            if (opts.docs != null) return host.publishDocs(r, opts, hash.peekBin());
            return hash.peekBin();
        }
        const image = try r.link(host, session, command);
        defer session.gpa.free(image);
        var digest = imageDigest(image);
        if (opts.docs != null) digest = try host.publishDocs(r, opts, digest);
        const output = try cacheOutput(r.arena, opts.cache_dir, opts.name, digest);
        // Linking committed reusable work, but Maker may only see a digest
        // after publication. Even an unchanged retry must publish again.
        try host.publishCache(output, image, outputMode(command));
        return digest;
    }

    fn linkHint(r: *const Revision, err: anyerror) ?[]const u8 {
        for (r.objects) |input| {
            if (c_sources.linkHint(input.name, err)) |hint| return hint;
        }
        return null;
    }

    fn sourceLocation(src_path: std.zig.ErrorBundle.String, item: anytype) std.zig.ErrorBundle.SourceLocation {
        return .{
            .src_path = src_path,
            .line = item.location.line - 1,
            .column = item.location.column - 1,
            .span_start = item.span.start,
            .span_main = item.span.main,
            .span_end = item.span.end,
        };
    }

    fn failure(r: *Revision, session: *Session, err: anyerror) !std.zig.ErrorBundle {
        var wip = try std.zig.ErrorBundle.Wip.init(r.arena);
        defer wip.deinit();
        var log: []const u8 = "";
        if (hasDiagnostics(session)) {
            for (try r.diagnostics(session)) |d| {
                log = d.compile_log;
                var text: Io.Writer.Allocating = .init(r.arena);
                try d.writeMessage(&text.writer);
                const src_path = try wip.addString(d.file);
                const notes = try r.arena.alloc(std.zig.ErrorBundle.ErrorMessage, d.notes.len);
                for (notes, d.notes) |*dest, note| dest.* = .{
                    .msg = try wip.addString(note.message),
                    .src_loc = try wip.addSourceLocation(sourceLocation(if (note.file) |file| try wip.addString(file) else src_path, note)),
                };
                try wip.addRootErrorMessageWithNotes(.{
                    // Only the final newline belongs to writeMessage, not @compileError.
                    .msg = try wip.addString(std.mem.cutSuffix(u8, text.written(), "\n").?),
                    .notes_len = @intCast(notes.len),
                    .src_loc = try wip.addSourceLocation(sourceLocation(src_path, d)),
                }, notes);
            }
        } else if ((err == error.CCompilationFailed or err == error.LibcLinkFailed) and r.cc_errors.written().len != 0) {
            try wip.addRootErrorMessage(.{ .msg = try wip.addString(std.mem.trimEnd(u8, r.cc_errors.written(), "\n")) });
        } else if (r.linkHint(err)) |hint| {
            try wip.addRootErrorMessage(.{ .msg = try wip.addString(try r.arena.print("{t}: {s}", .{ err, hint })) });
        } else {
            const message = if (r.reading) |input| try r.arena.print("cannot read {f}: {t}", .{ std.zig.fmtString(input), err }) else @errorName(err);
            try wip.addRootErrorMessage(.{ .msg = try wip.addString(message) });
        }
        return wip.toOwnedBundle(log);
    }
};

const Host = struct {
    process: std.process.Init,
    history: ?*c_sources.History = null,
    // Direct build-exe owns a persistent output. Run always publishes the
    // verified bytes itself, even when given an explicit destination.
    published: ?[]const u8 = null,

    fn currentPath(h: Host, arena: Allocator) ![]const u8 {
        return std.process.currentPathAlloc(h.process.io, arena);
    }

    fn library(h: Host, r: *Revision, flag: ?[]const u8) ![]const u8 {
        if (try toolchain.libraryOverride(flag, h.process.environ_map.get("ZIG_LIB_DIR"))) |lib| return lib;
        var env: toolchain.Env = undefined;
        r.compiler = try c_sources.discover(r.arena, h.process.io, h.process.environ_map, &env);
        return env.lib_dir;
    }

    fn readSource(h: Host, gpa: Allocator, input: []const u8, buffer: ?[]u8) ![:0]const u8 {
        const io = h.process.io;
        const limit = 1 << 28;
        const buf = buffer orelse return Dir.cwd().readFileAllocOptions(io, input, gpa, .limited(limit), .of(u8), 0);
        const file = try Dir.cwd().openFile(io, input, .{});
        defer file.close(io);
        var reader = file.reader(io, &.{});
        const n = reader.interface.readSliceShort(buf) catch return reader.err.?;
        if (n < buf.len) {
            buf[n] = 0;
            return buf[0..n :0];
        }
        // The file grew. Continue from the same open file and keep the
        // extra byte we already read, even if the path has been replaced.
        var all: std.ArrayList(u8) = .empty;
        defer all.deinit(gpa);
        try all.appendSlice(gpa, buf);
        reader.mode = reader.mode.toSimple();
        reader.interface.appendRemaining(gpa, &all, .limited(limit - n)) catch |err| switch (err) {
            error.ReadFailed => return reader.err.?,
            else => return err,
        };
        return all.toOwnedSliceSentinel(gpa, 0);
    }

    fn linkInputs(h: Host, r: *Revision, b: *const cli.Build, mode: std.builtin.OutputMode) !void {
        const io = h.process.io;
        const listen = b.listen != null;
        const objects = try r.arena.alloc(Session.LinkInput, b.objects.len + b.c_sources.len);
        const archives = try r.arena.alloc(Session.LinkInput, b.archives.len);
        var next: usize = 0;
        for (archives, b.archives) |*input, ar| {
            while (next < ar.objects_before) : (next += 1) objects[next] = try r.readInput(io, b.objects[next], listen);
            input.* = try r.readInput(io, ar.path, listen);
            input.objects_before = next;
        }
        while (next < b.objects.len) : (next += 1) objects[next] = try r.readInput(io, b.objects[next], listen);
        if (b.c_sources.len != 0) {
            const zig = r.compiler orelse try c_sources.discover(r.arena, io, h.process.environ_map, null);
            r.compiler = zig;
            const triple = if (std.mem.eql(u8, b.target, "native")) "x86_64-linux-" ++ @tagName(builtin.abi) else b.target;
            const cache = if (b.listen) |listener| listener.cache_dir else try Dir.path.join(r.arena, &.{ b.cache_dir, "bs2" });
            var headers: std.ArrayList([]const u8) = .empty;
            const batch = c_sources.compile(r.arena, io, zig, .{ .triple = triple, .cpu = b.cpu, .host = &builtin.target }, b.c_sources, b.c_options, cache, &r.cc_errors.writer, &headers, h.history);
            if (listen) for (headers.items) |header| try r.watch(header);
            for (objects[b.objects.len..], b.c_sources, try batch) |*input, source, bytes| {
                const name = if (mode == .Lib) try r.arena.print("{s}.o", .{Dir.path.stem(source.path)}) else source.path;
                input.* = .{ .name = name, .bytes = bytes };
            }
        }
        r.objects = objects;
        r.archives = archives;
    }

    fn linkLibc(h: Host, r: *Revision, b: *const cli.Build, inputs: libc.Inputs) ![]u8 {
        const zig = r.compiler orelse try c_sources.discover(r.arena, h.process.io, h.process.environ_map, null);
        return inputs.link(h.process.gpa, r.arena, h.process.io, zig, b, &r.cc_errors.writer);
    }

    fn publishCache(h: Host, path: []const u8, image: []const u8, output: std.builtin.OutputMode) !void {
        try publish(h.process.io, path, &.{image}, .cache, output);
    }

    /// A comment or an unimported file can change the docs without changing
    /// the image. Hash the archive as we write it, before naming either output.
    fn publishDocs(h: Host, r: *Revision, opts: cli.Listen, image: std.Build.Cache.BinDigest) !std.Build.Cache.BinDigest {
        const io = h.process.io;
        const arena = r.arena;
        const docs = opts.docs.?;
        const lib = r.zig_lib_dir.?;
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

        var cache = try Dir.cwd().createDirPathOpen(io, opts.cache_dir, .{});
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
        const path = try Dir.path.join(arena, &.{ opts.cache_dir, out });
        for (names, assets) |name, asset| try publish(io, try Dir.path.join(arena, &.{ path, name }), &.{asset}, .cache, .Obj);
        try publish(io, try Dir.path.join(arena, &.{ path, "main.wasm" }), &.{viewer}, .cache, .Exe);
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

    const Hit = union(enum) { published, image: []u8, maker: protocol.Result };

    fn readChecked(h: Host, scratch: *std.ArrayList(u8), path: []const u8, size: u64) !?[]const u8 {
        if (size >= 1 << 28) return null;
        // Read one byte past the reported size so growth cannot hide a suffix.
        scratch.clearRetainingCapacity();
        try scratch.resize(h.process.gpa, @intCast(size + 1));
        const bytes = try Dir.cwd().readFile(h.process.io, path, scratch.items);
        return if (bytes.len == size) bytes else null;
    }

    fn validate(h: Host, r: *Revision, opts: *const cli.Build, entry: executable_cache.Entry) !?Hit {
        const arena = r.arena;
        const io = h.process.io;
        const cwd = Dir.cwd();
        var hash: std.Build.Cache.HashHelper = .{};
        var scratch: std.ArrayList(u8) = .empty;
        defer scratch.deinit(h.process.gpa);
        var count: usize = 0;
        var paths = std.mem.splitScalar(u8, entry.inputs, 0);
        while (paths.next()) |input| {
            // An old import may no longer be needed. Never wait for a pipe
            // or consume a device just to check the previous watch list.
            const stat = try cwd.statFile(io, input[1..], .{});
            if (stat.kind != .file) return null;
            const bytes = try h.readChecked(&scratch, input[1..], stat.size) orelse return null;
            hash.addBytes(input[1..]);
            hash.add(Session.sourceDigest(bytes));
            count += 1;
            if (checkpoint(count)) |i| {
                if (!std.mem.eql(u8, hash.peekBin()[0..4], &entry.prefixes[i])) return null;
            }
        }
        if (entry.uses_library) hash.addBytes(try h.library(r, opts.zig_lib_dir));
        if (!std.mem.eql(u8, &hash.peekBin(), &entry.sources)) return null;
        const output = h.published orelse try cacheOutput(arena, opts.cache_dir, if (opts.listen) |l| l.name else "exe", entry.output);
        const stat = try cwd.statFile(io, output, .{ .follow_symlinks = false });
        if (stat.kind != .file) return null;
        try cwd.access(io, output, .{ .execute = true });
        if (h.published != null) {
            const bytes = try h.readChecked(&scratch, output, stat.size) orelse return null;
            if (!std.mem.eql(u8, &directDigest(bytes), &entry.output)) return null;
            return .published;
        }
        if (opts.listen != null) {
            const exe = try cwd.openFile(io, output, .{});
            defer exe.close(io);
            const actual = try digestFile(io, exe, std.crypto.hash.Blake3.init(.{}));
            if (!std.mem.eql(u8, &actual, &entry.output)) return null;
            return .{ .maker = .{ .file_system_inputs = entry.inputs, .errors = .empty, .artifact = .{ .digest = entry.output, .cache_hit = true } } };
        }
        // Publish exactly the bytes we verified, never reopen the path.
        const image = try cwd.readFileAlloc(io, output, h.process.gpa, .limited(1 << 28));
        if (std.mem.eql(u8, &directDigest(image), &entry.output)) return .{ .image = image };
        h.process.gpa.free(image);
        return null;
    }

    // Read the declaration payload from the same open file only on a miss,
    // including a missing input or a missing or damaged cached executable.
    fn reuse(h: Host, r: *Revision, opts: *const cli.Build, path: []const u8) !?Hit {
        const Entry = executable_cache.Entry;
        const io = h.process.io;
        const stat = try Dir.cwd().statFile(io, path, .{ .follow_symlinks = false });
        if (stat.kind != .file or stat.size > executable_cache.base_limit) return null;
        const total: usize = @intCast(stat.size);
        const file = try Dir.cwd().openFile(io, path, .{});
        defer file.close(io);
        var header: [Entry.header]u8 = undefined;
        if (try file.readPositionalAll(io, &header, 0) != header.len) return null;
        const end = Entry.indexSize(&header, total) orelse return null;
        const index = try r.arena.alloc(u8, end);
        @memcpy(index[0..header.len], &header);
        const inputs = index[header.len..];
        if (try file.readPositionalAll(io, inputs, header.len) != inputs.len) return null;
        const base = Entry.decodeIndex(path, index, total) orelse return null;
        const edit = h.readEdit(r.arena, path, &header, total - end) catch null;
        const entry = if (edit) |updated| updated.entry else base;
        var hit = false;
        defer if (!hit and end < total) {
            r.restored = h.readDeclarations(r, file, &header, end, total) catch null;
            if (r.restored) |old| if (edit) |updated| {
                r.restored = updated.apply(r.arena, old) catch old;
            };
            r.declarations = if (r.restored) |old| old.bytes else &.{};
            if (r.declarations.len != 0) r.previous_inputs = entry.inputs;
        };
        const result = try h.validate(r, opts, entry);
        hit = result != null;
        return result;
    }

    fn readEdit(h: Host, arena: Allocator, path: []const u8, header: *const [executable_cache.Entry.header]u8, payload_len: usize) !?executable_cache.Entry.Edit {
        const io = h.process.io;
        const name = try arena.print("{s}.edit", .{path});
        const stat = try Dir.cwd().statFile(io, name, .{ .follow_symlinks = false });
        if (stat.kind != .file or stat.size > executable_cache.edit_limit) return null;
        const bytes = try Dir.cwd().readFileAlloc(io, name, arena, .limited(executable_cache.edit_limit));
        return executable_cache.Entry.decodeEdit(header, bytes, payload_len);
    }

    fn readDeclarations(h: Host, r: *Revision, file: Io.File, header: *const [executable_cache.Entry.header]u8, end: usize, total: usize) !?executable_cache.Entry.Verified {
        // As with syntax, publish replaces the inode. Size the open file
        // rather than trusting the path observed before open.
        if (r.syntax) |store| if (total >= 4096 and total < store.remaining) {
            if (try file.length(h.process.io) != total) return null;
            var map = try store.mapFile(file, total);
            const verified = executable_cache.Entry.verify(header, map.memory[end..]) orelse {
                map.destroy(h.process.io);
                return null;
            };
            store.maps.appendAssumeCapacity(map);
            return verified;
        };
        const bytes = try r.arena.alloc(u8, total - end + 1);
        if (try file.readPositionalAll(h.process.io, bytes, end) != total - end) return null;
        return executable_cache.Entry.verify(header, bytes[0 .. total - end]);
    }

    /// The manifest is an optional hint. Only the bytes supplied to a successful
    /// build describe its image, even if a source changed during publication.
    fn update(h: Host, r: *Revision, session: *Session, command: cli.Command, manifest: ?[]const u8) !protocol.Result {
        if (is_core) return r.update(h, session, command);
        const path = manifest orelse return r.update(h, session, command);
        if (h.reuse(r, &command.build_exe, path) catch null) |hit| return hit.maker;
        r.input_hash = .{};
        const result = try r.update(h, session, command);
        const artifact = result.artifact orelse return result;
        h.storeManifest(r, path, artifact.digest) catch return result;
        return result;
    }

    fn storeDirect(h: Host, r: *Revision, opts: *const cli.Build, path: []const u8, image: []const u8) void {
        const digest = directDigest(image);
        if (h.published == null) {
            const output = cacheOutput(r.arena, opts.cache_dir, "exe", digest) catch return;
            h.publishCache(output, image, .Exe) catch return;
        }
        h.storeManifest(r, path, digest) catch return;
    }

    fn storeManifest(h: Host, r: *Revision, path: []const u8, digest: std.Build.Cache.BinDigest) !void {
        const hash = &r.input_hash.?;
        if (r.zig_lib_dir) |lib| hash.addBytes(lib);
        const entry: executable_cache.Entry = .{
            .output = digest,
            .sources = hash.peekBin(),
            .prefixes = r.prefixes,
            .uses_library = r.zig_lib_dir != null,
            .inputs = r.inputs.items,
            .declarations = r.declarations,
        };
        if (try entry.encodeEdit(r.arena, r.restored)) |edit| {
            return publish(h.process.io, try r.arena.print("{s}.edit", .{path}), &.{edit}, .cache, .Obj);
        }
        const index = try entry.encodeIndex(r.arena, path, r.restored);
        try publish(h.process.io, path, &.{ index, entry.declarations }, .cache, .Obj);
    }
};

// Only the compiler-scoped manifest consumes this digest. Maker still
// publishes a BLAKE3 digest that it can verify by streaming the file.
fn directDigest(image: []const u8) std.Build.Cache.BinDigest {
    if (!std.crypto.core.aes.has_hardware_support) return imageDigest(image);
    var hash: std.Build.Cache.HashHelper = .{};
    executable_cache.hashContent(&hash, image);
    return hash.peekBin();
}

fn imageDigest(image: []const u8) std.Build.Cache.BinDigest {
    var digest: std.Build.Cache.BinDigest = undefined;
    std.crypto.hash.Blake3.hash(image, &digest, .{});
    return digest;
}

fn cacheOutput(arena: Allocator, dir: []const u8, name: []const u8, digest: std.Build.Cache.BinDigest) ![]const u8 {
    return arena.print("{s}/o/{x}/{s}", .{ dir, &digest, name });
}

fn digestFile(io: Io, file: Io.File, initial: anytype) !std.Build.Cache.BinDigest {
    var hash = initial;
    var buffer: [64 * 1024]u8 = undefined;
    while (true) {
        const n = file.readStreaming(io, &.{&buffer}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        hash.update(buffer[0..n]);
    }
    var digest: std.Build.Cache.BinDigest = undefined;
    hash.final(&digest);
    return digest;
}

fn reusableExecutable(command: cli.Command) bool {
    const b = switch (command) {
        .build_exe, .run => |*b| b,
        else => return false,
    };
    if (b.listen) |listener| if (listener.docs != null or b.zig_lib_dir == null) return false;
    // The executable manifest does not describe the target's CRT or libc.
    return !command.checkOnly() and !b.link_libc and b.c_sources.len + b.objects.len + b.archives.len == 0;
}

fn compilerId(io: Io) !std.Build.Cache.BinDigest {
    const exe = try std.process.openExecutable(io, .{});
    defer exe.close(io);
    if (builtin.os.tag == .linux) {
        if (try stamp.read(io, exe)) |id| return id;
    }
    return digestFile(io, exe, std.Build.Cache.hasher_init);
}

test {
    _ = stamp;
}

// Wait for a third application suspension before reading ahead. Only demanded files
// are parsed, watched, hashed and assigned syntax slots, in that order.
const ColdImports = struct {
    skip: usize = 2,
    cursor: usize = 0,
    paths: std.array_hash_map.String(void) = .empty,
    remaining: usize = 3 << 20,

    fn fill(c: *ColdImports, r: *Revision, session: *Session, batch: *Session.Candidates) !void {
        if (c.skip != 0) {
            c.skip -= 1;
            return;
        }
        if (c.remaining == 0 or c.paths.count() == batch.items.len) return;
        const first = c.paths.count();
        try session.candidateImports(&c.cursor, &c.paths, r.arena, batch.items.len);
        for (c.paths.keys()[first..]) |name| {
            const input = try r.path(name);
            const bytes = try r.syntax.?.readCandidate(r.arena, input, &c.remaining, 128 << 10) orelse continue;
            // Watch recording can outlive the attempt on a failed supply.
            batch.items[batch.len] = .{ .path = try r.arena.dupe(u8, name), .input = .{ .bytes = bytes } };
            batch.len += 1;
        }
    }
};

const SyntaxStore = struct {
    io: Io,
    arena: Allocator,
    dir: []const u8,
    compiler: std.Build.Cache.BinDigest,
    // A failed update can leave the session borrowing syntax. Retain both
    // syntax and declaration mappings within the same session budget.
    maps: std.ArrayList(Io.File.MemoryMap) = .empty,
    remaining: usize = 64 << 20,

    fn deinit(store: *SyntaxStore) void {
        for (store.maps.items) |*map| map.destroy(store.io);
        store.maps.deinit(store.arena);
        store.* = undefined;
    }

    fn mapFile(store: *SyntaxStore, file: Io.File, size: usize) !Io.File.MemoryMap {
        try store.maps.ensureUnusedCapacity(store.arena, 1);
        const map = try file.createMemoryMap(store.io, .{ .len = size, .protection = .{ .read = true } });
        store.remaining -= size + 1;
        return map;
    }

    // A previous watch carries no module identity. Only offer names that
    // map back to that exact path in today's graph. With shared directories
    // a wrong guess simply goes unused.
    fn candidateName(r: *Revision, prefix: []const u8, input: []const u8) !?[]const u8 {
        if (!std.mem.endsWith(u8, input, ".zig")) return null;
        if (std.mem.cutPrefix(u8, input, prefix)) |relative| {
            if (std.mem.find(u8, relative, "..") != null) return null;
            const name = try r.arena.print("std:{s}", .{relative});
            return name;
        }
        for (r.graph.roots.items, r.graph.modules.keys(), 0..) |root, id, i| {
            if (i == 0) continue;
            const dir = root[0 .. root.len - Dir.path.basename(root).len];
            if (dir.len == 0) continue;
            const relative = std.mem.cutPrefix(u8, input, dir) orelse continue;
            if (std.mem.find(u8, relative, "..") != null) return null;
            const name = try r.arena.print("mod:{s}:{s}", .{ id, relative });
            return name;
        }
        return null;
    }

    // The old watch list predicts paths only. Read a bounded window of
    // regular files without reserving real syntax slots.
    fn prefetch(store: *SyntaxStore, r: *Revision, current: []const u8, used: Session.SyntaxCache.Slots, window: usize, batch: *Session.Candidates) !void {
        var paths = std.mem.splitScalar(u8, r.previous_inputs, 0);
        while (paths.next()) |p| {
            if (std.mem.eql(u8, p[1..], current)) break;
        } else return;
        const prefix = try Dir.path.join(r.arena, &.{ r.zig_lib_dir.?, "std/" });
        var slots = used;
        var budget: usize = 1 << 20;
        for (0..window) |_| {
            const input = (paths.next() orelse break)[1..];
            const name = try candidateName(r, prefix, input) orelse continue;
            const source = try store.readCandidate(r.arena, input, &budget, budget) orelse continue;
            const item = &batch.items[batch.len];
            item.path = name;
            if (slots.take(name, source.len)) |slot| {
                const path = try r.arena.print("{s}/bs2/syntax/{d}", .{ store.dir, slot.index });
                const parsed = (store.read(path, source, slot.limit) catch null) orelse continue;
                const syntax = try r.arena.create(Session.Syntax);
                syntax.* = parsed;
                item.input = .{ .syntax = syntax };
            } else item.input = .{ .bytes = source };
            batch.len += 1;
        }
    }

    fn readCandidate(store: *SyntaxStore, arena: Allocator, input: []const u8, budget: *usize, limit: usize) !?[:0]const u8 {
        const stat = Dir.cwd().statFile(store.io, input, .{ .follow_symlinks = false }) catch return null;
        if (stat.kind != .file or stat.size >= @min(budget.*, limit)) return null;
        const n: usize = @intCast(stat.size);
        budget.* -= n + 1;
        const buf = try arena.alloc(u8, n + 1);
        const source = Dir.cwd().readFile(store.io, input, buf) catch return null;
        if (source.len != n) return null;
        buf[n] = 0;
        return buf[0..n :0];
    }

    fn read(store: *SyntaxStore, path: []const u8, bytes: []const u8, limit: usize) !?Session.Syntax {
        const cwd = Dir.cwd();
        // Avoid opening special files such as FIFOs. Size only the opened
        // inode: publish replaces the name, never truncates that inode.
        if ((try cwd.statFile(store.io, path, .{ .follow_symlinks = false })).kind != .file) return null;
        const file = try cwd.openFile(store.io, path, .{ .follow_symlinks = false });
        defer file.close(store.io);
        const size = try file.length(store.io);
        if (size <= bytes.len or size > limit or size >= store.remaining) return null;
        var map = try store.mapFile(file, @intCast(size));
        const parsed = Session.SyntaxCache.decode(store.compiler, bytes, map.memory) orelse {
            map.destroy(store.io);
            return null;
        };
        store.maps.appendAssumeCapacity(map);
        return parsed;
    }

    fn supply(store: *SyntaxStore, session: *Session, name: []const u8, bytes: [:0]const u8, slot: Session.SyntaxCache.Slot) !?[]const u8 {
        if (bytes.len >= store.remaining) return session.supplyAndGenerate(bytes);
        var buf: [Dir.max_path_bytes]u8 = undefined;
        const path = std.mem.print(&buf, "{s}/bs2/syntax/{d}", .{ store.dir, slot.index }) catch return session.supplyAndGenerate(bytes);
        if (store.read(path, bytes, slot.limit) catch null) |parsed| return session.supplySyntaxAndGenerate(&parsed);

        const next = try session.supplyAndGenerate(bytes);
        store.save(session, name, slot);
        return next;
    }

    fn save(store: *SyntaxStore, session: *Session, name: []const u8, slot: Session.SyntaxCache.Slot) void {
        const parsed = session.suppliedSyntax(name) orelse return;
        var buf: [Dir.max_path_bytes]u8 = undefined;
        const path = std.mem.print(&buf, "{s}/bs2/syntax/{d}", .{ store.dir, slot.index }) catch return;
        const data = (Session.SyntaxCache.encode(session.gpa, store.compiler, parsed, slot.limit) catch null) orelse return;
        defer session.gpa.free(data);
        publish(store.io, path, &.{data}, .syntax, .Obj) catch return;
    }
};

const Caches = struct { manifest: []const u8, syntax: SyntaxStore };

fn caches(init: std.process.Init, session: *const Session, command: cli.Command) !?Caches {
    if (!reusableExecutable(command)) return null;
    const arena = init.arena.allocator();
    const opts = if (command == .run) &command.run else &command.build_exe;
    const args = try init.minimal.args.toSlice(arena);
    const end = args.len - opts.run_args.len;
    const invocation: executable_cache.Invocation = .{
        .compiler = try compilerId(init.io),
        .args = args[0..if (command == .run and std.mem.eql(u8, args[end - 1], "--")) end - 1 else end],
        .cwd = try std.process.currentPathAlloc(init.io, arena),
        .cpu = session.cpu.name,
        .abi = session.abi,
        .linux_range = session.linux_range,
    };
    return .{
        .manifest = try arena.print("{s}/bs2/{s}", .{ opts.cache_dir, invocation.key() }),
        .syntax = .{ .arena = arena, .io = init.io, .dir = opts.cache_dir, .compiler = invocation.compiler },
    };
}

fn serve(init: std.process.Init, session: *Session, command: cli.Command, root: []const u8, cache: ?*Caches) !void {
    const io = init.io;
    var history: c_sources.History = .init(session.gpa);
    defer history.deinit();
    var wire: protocol.Session = .empty;
    var buf: [4096]u8 = undefined;
    const stdout = Io.File.stdout();
    try stdout.writeStreamingAll(io, try wire.handshake(.{ .flags = .{
        .output_mode = outputMode(command),
        .link_mode = Session.linkMode(if (is_core) session.target.abi else session.abi, session.link_libc, outputMode(command)),
        .link_libc = session.link_libc,
        .link_libcpp = false,
        .link_libunwind = false,
        .pie = session.pie,
    } }, &buf));
    const host: Host = .{ .process = init, .history = &history };
    const manifest = if (cache) |c| c.manifest else null;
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
            var revision: Revision = .init(scratch.allocator(), root);
            if (!is_core and session.committed == null) if (cache) |c| {
                revision.syntax = &c.syntax;
            };
            const result = try host.update(&revision, session, command, manifest);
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

test "only pure Zig executable builds and runs can reuse a manifest" {
    var pool = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const serve_args = [_][]const u8{ "app.zig", "--zig-lib-dir", "lib", "--listen=-" };
    inline for (.{ "build-exe", "build-obj", "build-lib", "test" }) |cmd| {
        const command = try cli.parse(arena, &(.{cmd} ++ serve_args));
        try std.testing.expectEqual(command == .build_exe, reusableExecutable(command));
    }
    inline for (.{ "-fno-emit-bin", "-femit-docs", "helper.c", "helper.o", "libhelper.a" }) |extra| {
        try std.testing.expect(!reusableExecutable(try cli.parse(arena, &(.{ "build-exe", extra } ++ serve_args))));
    }
    try std.testing.expect(!reusableExecutable(try cli.parse(arena, &.{ "build-exe", "app.zig", "--listen=-" })));
    inline for (.{ "build-exe", "run" }) |cmd| {
        try std.testing.expect(reusableExecutable(try cli.parse(arena, &.{ cmd, "app.zig", "--cache-dir", "cache" })));
        inline for (.{ "-fno-emit-bin", "helper.c", "helper.o", "libhelper.a" }) |extra| {
            try std.testing.expect(!reusableExecutable(try cli.parse(arena, &.{ cmd, "app.zig", extra })));
        }
    }
}

test "fresh sessions borrow std syntax, miss on damage or edit and match clean images" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const root = try Dir.path.join(arena, &.{ dir, "app.zig" });
    const command = try cli.parse(arena, &.{ "build-exe", root, "--zig-lib-dir", dir });
    var process: std.process.Init = undefined;
    process.io = io;
    process.environ_map = try arena.create(std.process.Environ.Map);
    process.environ_map.* = try testing.environ.createMap(arena);
    const host: Host = .{ .process = process };
    try tmp.dir.createDir(io, "std", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "std/std.zig", .data = "pub const n = @import(\"value.zig\").n + @import(\"other.zig\").m;" });
    try tmp.dir.writeFile(io, .{ .sub_path = "std/other.zig", .data = "pub const m = 3;" });
    const watches = try arena.print("\x01{s}\x00\x01{s}/std/std.zig\x00\x01{s}/std/value.zig\x00\x01{s}/std/other.zig", .{ root, dir, dir, dir });
    // The old order is reversed and includes a broken and a missing file.
    try tmp.dir.writeFile(io, .{ .sub_path = "std/stale.zig", .data = "pub const n = ;" });
    const stale = try arena.print("\x01{s}\x00\x01{s}/std/std.zig\x00\x01{s}/std/stale.zig\x00\x01{s}/std/other.zig\x00\x01{s}/std/gone.zig\x00\x01{s}/std/value.zig", .{ root, dir, dir, dir, dir, dir });
    var declarations: []const u8 = &.{};
    const padding = "//" ++ @as([2048]u8, @splat('x')) ++ "\n";
    const path = "std:value.zig";
    var slots: Session.SyntaxCache.Slots = .{};
    const entry = try arena.print("bs2/syntax/{d}", .{slots.take(path, padding.len).?.index});
    const Step = enum { cold, edit_root, damage, repaired, edit_std, hit, compiler, budget };
    for (std.enums.values(Step)) |step| {
        const changed = @backingInt(step) >= @backingInt(Step.edit_std);
        const lib = if (changed) padding ++ "pub const n = 27;" else padding ++ "pub const n = 26;";
        const app: []const u8 = if (step == .cold) padding ++ "pub fn main() u8 { return @import(\"std\").n + 0; }" else padding ++ "pub fn main() u8 { return @import(\"std\").n + 1; }";
        try tmp.dir.writeFile(io, .{ .sub_path = "std/value.zig", .data = lib });
        try tmp.dir.writeFile(io, .{ .sub_path = "app.zig", .data = app });
        if (step == .damage) {
            const data = try tmp.dir.readFileAlloc(io, entry, arena, .limited(1 << 20));
            data[64] ^= 1;
            try tmp.dir.writeFile(io, .{ .sub_path = entry, .data = data });
        }
        var store: SyntaxStore = .{ .io = io, .arena = arena, .dir = dir, .compiler = @splat(if (step == .compiler or step == .budget) 2 else 1) };
        defer store.deinit();
        if (step == .budget) store.remaining = 1;
        var session = Session.init(testing.allocator);
        defer session.deinit();
        var revision: Revision = .init(arena, root);
        revision.syntax = &store;
        revision.input_hash = .{};
        revision.declarations = declarations;
        if (step != .cold) revision.previous_inputs = stale;
        try revision.analyze(host, &session, command);
        try testing.expectEqualStrings(watches, revision.inputs.items);
        if (step == .repaired) {
            // Evict a live slot before emission. New readers must miss on a
            // short record while this session still sees the old contents.
            const slot = try Dir.path.join(arena, &.{ dir, entry });
            const data = try tmp.dir.readFileAlloc(io, entry, arena, .limited(1 << 20));
            const count = store.maps.items.len;
            try testing.expect(count > 0);
            try publish(io, slot, &.{data[0 .. data.len - 1]}, .syntax, .Obj);
            try testing.expect(try store.read(slot, lib, 1 << 20) == null);
            try testing.expectEqual(count, store.maps.items.len);
        }
        const image = try revision.emit(&session);
        defer testing.allocator.free(image);
        declarations = revision.declarations;
        const p = &session.committed.?.files.by_path.get(path).?.program;
        try testing.expectEqual(step == .edit_root or step == .repaired or step == .hit, p.syntax_allocator == null);
        try testing.expectEqualStrings(lib, p.tree.source);
        const main_file = &session.committed.?.files.by_path.values()[0].program;
        try testing.expectEqual(step == .damage or step == .repaired or step == .edit_std or step == .hit, main_file.syntax_allocator == null);
        try testing.expectEqualStrings(app, main_file.tree.source);

        var clean = Session.init(testing.allocator);
        defer clean.deinit();
        var fresh: Revision = .init(arena, root);
        fresh.input_hash = .{};
        try fresh.analyze(host, &clean, command);
        try testing.expectEqual(fresh.input_hash.?.peekBin(), revision.input_hash.?.peekBin());
        try testing.expectEqual(fresh.prefixes, revision.prefixes);
        const expected = try fresh.emit(&clean);
        defer testing.allocator.free(expected);
        try testing.expectEqualSlices(u8, expected, image);
    }
}

test "a skipped syntax read still reserves its slot before a colliding reader" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const root = try Dir.path.join(arena, &.{ dir, "app.zig" });
    const command = try cli.parse(arena, &.{ "build-exe", root, "-fentry=start", "--zig-lib-dir", dir });
    var process: std.process.Init = undefined;
    process.io = io;
    process.environ_map = try arena.create(std.process.Environ.Map);
    process.environ_map.* = try testing.environ.createMap(arena);
    const host: Host = .{ .process = process };
    const padding = "//" ++ @as([2048]u8, @splat('x')) ++ "\n";
    var a: Session.SyntaxCache.Slots = .{};
    var b: Session.SyntaxCache.Slots = .{};
    try testing.expectEqual(a.take("std:crypto.zig", padding.len), b.take("std:fmt.zig", padding.len));
    try tmp.dir.createDir(io, "std", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "std/std.zig", .data =
        \\pub const unused = @import("unused.zig");
        \\pub const second = @import("fmt.zig");
        \\pub const first = @import("crypto.zig");
        \\pub const base = @import("base.zig");
    });
    try tmp.dir.writeFile(io, .{ .sub_path = "std/base.zig", .data = "pub const n: u8 = 1;" });
    try tmp.dir.writeFile(io, .{ .sub_path = "std/unused.zig", .data = "pub const broken = ;" });
    const watches = try arena.print("\x01{s}\x00\x01{s}/std/std.zig\x00\x01{s}/std/base.zig\x00\x01{s}/std/crypto.zig\x00\x01{s}/std/fmt.zig", .{ root, dir, dir, dir, dir });
    try tmp.dir.writeFile(io, .{ .sub_path = "std/crypto.zig", .data = padding ++ "pub const x: u8 = 5;" });
    try tmp.dir.writeFile(io, .{ .sub_path = "std/fmt.zig", .data = padding ++ "pub const n: u8 = 2;" });
    const body =
        \\const lib = @import("std");
        \\fn read() u8 { return label[0] + lib.second.n; }
        \\export fn start() u8 { return lib.base.n + lib.first.x + lib.second.n + read(); }
    ;
    var declarations: []const u8 = &.{};
    for ([_][]const u8{ "const label = \"!\";\n" ++ body, "const label = \"#\";\n" ++ body }, 0..) |source, i| {
        try tmp.dir.writeFile(io, .{ .sub_path = "app.zig", .data = source });
        var store: SyntaxStore = .{ .io = io, .arena = arena, .dir = dir, .compiler = @splat(1) };
        defer store.deinit();
        var session = Session.init(testing.allocator);
        defer session.deinit();
        var revision: Revision = .init(arena, root);
        revision.syntax = &store;
        revision.input_hash = .{};
        revision.declarations = declarations;
        try revision.analyze(host, &session, command);
        // A cold prediction must not reserve the colliding slot or watch
        // the broken file just because both imports precede the first use.
        try testing.expectEqualStrings(watches, revision.inputs.items);
        const image = try revision.emit(&session);
        defer testing.allocator.free(image);
        declarations = revision.declarations;
        try testing.expectEqual(i, session.committed.?.reused);
        try testing.expectEqual(i, store.maps.items.len);
    }
}

test "a previous source length never truncates a changed file" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    const path = try Dir.path.join(testing.allocator, &.{ dir, "input" });
    defer testing.allocator.free(path);
    var process: std.process.Init = undefined;
    process.io = io;
    const host: Host = .{ .process = process };
    var buffer: [5]u8 = undefined;
    for ([_][]const u8{ "", "ab", "ab\x00d", "abcde", "abcdefg" }) |source| {
        try tmp.dir.writeFile(io, .{ .sub_path = "input", .data = source });
        var pool = std.heap.ArenaAllocator.init(testing.allocator);
        defer pool.deinit();
        const bytes = try host.readSource(pool.allocator(), path, &buffer);
        try testing.expectEqualSlices(u8, source, bytes);
        try testing.expectEqual(0, bytes[bytes.len]);
        try testing.expectEqual(source.len < buffer.len, bytes.ptr == buffer[0..].ptr);
    }
}

test "direct hits verify the selected library and return only the original bytes" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const root = try Dir.path.join(arena, &.{ dir, "app.zig" });
    const manifest = try Dir.path.join(arena, &.{ dir, "manifest" });
    const command = try cli.parse(arena, &.{ "run", root, "--cache-dir", dir });
    var process: std.process.Init = undefined;
    process.io = io;
    process.gpa = testing.allocator;
    process.environ_map = try arena.create(std.process.Environ.Map);
    process.environ_map.* = try testing.environ.createMap(arena);
    const host: Host = .{ .process = process };
    try process.environ_map.put("ZIG_LIB_DIR", dir);
    try tmp.dir.createDir(io, "std", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "std/std.zig", .data = "pub const n = 26;" });
    try tmp.dir.writeFile(io, .{ .sub_path = "app.zig", .data = "pub fn main() u8 { return @import(\"std\").n; }" });
    var session = Session.init(testing.allocator);
    defer session.deinit();
    var revision: Revision = .init(arena, root);
    revision.input_hash = .{};
    try revision.analyze(host, &session, command);
    const image = try revision.emit(&session);
    defer testing.allocator.free(image);
    revision.declarations = &@as([8192]u8, @splat('d'));
    host.storeDirect(&revision, &command.run, manifest, image);

    var fresh: Revision = .init(arena, root);
    const hit = try host.reuse(&fresh, &command.run, manifest) orelse return error.ExpectedHit;
    defer testing.allocator.free(hit.image);
    try testing.expectEqualSlices(u8, image, hit.image);
    try testing.expectEqual(0, fresh.declarations.len);

    // The same manifest can verify the published image without taking the
    // run copy. A same-size overwrite with the original mtime must miss.
    const path = try Dir.path.join(arena, &.{ dir, "app" });
    const build_host: Host = .{ .process = process, .published = path };
    var store: SyntaxStore = .{ .io = io, .arena = arena, .dir = dir, .compiler = @splat(1) };
    defer store.deinit();
    var published: Revision = .init(arena, root);
    published.syntax = &store;
    const exe = try tmp.dir.createFile(io, "app", .{ .permissions = .executable_file });
    defer exe.close(io);
    try exe.writeStreamingAll(io, image);
    const stamp_before = (try exe.stat(io)).mtime;
    try testing.expect((try build_host.reuse(&published, &command.run, manifest)).? == .published);
    try testing.expectEqual(0, store.maps.items.len);
    try exe.writePositionalAll(io, &.{image[image.len - 1] ^ 1}, image.len - 1);
    try exe.setTimestamps(io, .{ .modify_timestamp = .{ .new = stamp_before } });
    try testing.expect(try build_host.reuse(&published, &command.run, manifest) == null);
    try testing.expectEqualStrings(revision.declarations, published.declarations);
    try testing.expectEqual(1, store.maps.items.len);
    const mapped = store.maps.items[0].memory;
    try testing.expectEqual(mapped[mapped.len - published.declarations.len ..].ptr, published.declarations.ptr);

    try tmp.dir.writeFile(io, .{ .sub_path = "std/std.zig", .data = "pub const n = 27;" });
    // A same-size edit to the second input should reject the old list
    // before touching a later import that has since disappeared.
    const obsolete = try arena.print("{s}\x00\x01{s}/gone.zig", .{ revision.inputs.items, dir });
    try testing.expect(try host.validate(&fresh, &command.run, .{
        .inputs = obsolete,
        .prefixes = revision.prefixes,
        .sources = revision.input_hash.?.peekBin(),
        .output = directDigest(image),
    }) == null);
    try testing.expect(try host.reuse(&fresh, &command.run, manifest) == null);
    try testing.expectEqualStrings(revision.declarations, fresh.declarations);
    try tmp.dir.writeFile(io, .{ .sub_path = "std/std.zig", .data = "pub const n = 26;" });
    // Matching checkpoints alone must never authorize an image hit.
    try testing.expect(try host.validate(&fresh, &command.run, .{
        .inputs = revision.inputs.items,
        .prefixes = revision.prefixes,
        .uses_library = true,
        .sources = @splat(0),
        .output = directDigest(image),
    }) == null);
    // The old files still exist and match, but no longer describe this build.
    try process.environ_map.put("ZIG_LIB_DIR", "elsewhere");
    try testing.expect(try host.reuse(&fresh, &command.run, manifest) == null);
    try process.environ_map.put("ZIG_LIB_DIR", dir);
    const output = try cacheOutput(arena, dir, "exe", directDigest(image));
    image[image.len - 1] ^= 1;
    try Dir.cwd().writeFile(io, .{ .sub_path = output, .data = image });
    fresh = .init(arena, root);
    try testing.expect(try host.reuse(&fresh, &command.run, manifest) == null);
    try testing.expectEqualStrings(revision.declarations, fresh.declarations);

    // A changed root must miss before even statting its obsolete imports.
    try tmp.dir.deleteFile(io, "std/std.zig");
    fresh = .init(arena, root);
    try testing.expectError(error.FileNotFound, host.reuse(&fresh, &command.run, manifest));
    try testing.expectEqualStrings(revision.declarations, fresh.declarations);
    const edited = "pub fn main() u8 { return 0; }";
    try tmp.dir.writeFile(io, .{ .sub_path = "app.zig", .data = edited });
    fresh = .init(arena, root);
    try testing.expect(try host.reuse(&fresh, &command.run, manifest) == null);
    try testing.expectEqualStrings(revision.declarations, fresh.declarations);

    // Publishing a new watch list must leave the bulk record in place.
    const before = try tmp.dir.statFile(io, "manifest", .{});
    try fresh.watch(root);
    fresh.input_hash = .{};
    fresh.hashSource(root, Session.sourceDigest(edited));
    const specialized = try std.mem.concat(arena, u8, &.{ fresh.declarations[0..4096], "recent", fresh.declarations[4096..] });
    fresh.declarations = specialized;
    host.storeDirect(&fresh, &command.run, manifest, "edited image");
    try testing.expectEqual(before.inode, (try tmp.dir.statFile(io, "manifest", .{})).inode);
    fresh = .init(arena, root);
    const changed = try host.reuse(&fresh, &command.run, manifest) orelse return error.ExpectedHit;
    defer testing.allocator.free(changed.image);
    try testing.expectEqualStrings("edited image", changed.image);
    try tmp.dir.writeFile(io, .{ .sub_path = "app.zig", .data = edited ++ "\n" });
    fresh = .init(arena, root);
    try testing.expect(try host.reuse(&fresh, &command.run, manifest) == null);
    try testing.expectEqualStrings(specialized, fresh.declarations);
    try tmp.dir.writeFile(io, .{ .sub_path = "manifest.edit", .data = "partial" });
    fresh = .init(arena, root);
    try testing.expect(try host.reuse(&fresh, &command.run, manifest) == null);
    try testing.expectEqualStrings(revision.declarations, fresh.declarations);

    const damaged = try Dir.cwd().readFileAlloc(io, manifest, arena, .limited(executable_cache.max_size));
    damaged[damaged.len - 1] ^= 1;
    try publish(io, manifest, &.{damaged}, .cache, .Obj);
    // Replacing the path cannot invalidate a previous revision's borrow.
    try testing.expectEqualStrings(revision.declarations, published.declarations);
    fresh = .init(arena, root);
    fresh.syntax = &store;
    try testing.expect(try host.reuse(&fresh, &command.run, manifest) == null);
    try testing.expectEqual(0, fresh.declarations.len);
    try testing.expectEqual(1, store.maps.items.len);
}

test "a failed declaration write leaves the previous manifest intact" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "manifest", .data = "previous" });
    const path = try tmp.dir.realPathFileAlloc(io, "manifest", testing.allocator);
    defer testing.allocator.free(path);

    var vtable = io.vtable.*;
    vtable.operate = struct {
        fn operate(_: ?*anyopaque, op: Io.Operation) Io.Cancelable!Io.Operation.Result {
            if (op == .file_write_streaming and op.file_write_streaming.data[0].len == 1 << 20)
                return .{ .file_write_streaming = error.NoSpaceLeft };
            return testing.io.operate(op);
        }
    }.operate;
    var failing = io;
    failing.vtable = &vtable;
    const payload = try testing.allocator.alloc(u8, 1 << 20);
    defer testing.allocator.free(payload);
    @memset(payload, 1);
    try testing.expectError(error.NoSpaceLeft, publish(failing, path, &.{ "index", payload }, .cache, .Obj));
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("previous", try tmp.dir.readFile(io, "manifest", &buf));
}

test "fresh Maker sessions revalidate the watched files and the published executable" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const root = try Dir.path.join(arena, &.{ dir, "app.zig" });
    const manifest = try Dir.path.join(arena, &.{ dir, "manifest" });
    const command = try cli.parse(arena, &.{ "build-exe", root, "--listen=-", "--cache-dir", dir, "--zig-lib-dir", dir });
    var process: std.process.Init = undefined;
    process.io = io;
    process.gpa = testing.allocator;
    process.environ_map = try arena.create(std.process.Environ.Map);
    process.environ_map.* = try testing.environ.createMap(arena);
    const host: Host = .{ .process = process };
    const app =
        \\pub fn main() u8 { return @import("lib.zig").value + stable(); }
        \\fn stable() u8 { return 7; }
    ;
    try tmp.dir.writeFile(io, .{ .sub_path = "app.zig", .data = app });
    const leaf = "pub const value = 42;";
    try tmp.dir.writeFile(io, .{ .sub_path = "lib.zig", .data = leaf });
    const Change = enum { initial, unchanged, edit, missing, restore, corrupt, remove, permissions, manifest };
    var output: []const u8 = undefined;
    var original: std.Build.Cache.BinDigest = undefined;
    const watches = try arena.print("\x01{s}\x00\x01{s}/lib.zig", .{ root, dir });
    for ([_]Change{ .initial, .unchanged, .edit, .unchanged, .missing, .restore, .corrupt, .remove, .permissions, .manifest, .unchanged }) |change| {
        switch (change) {
            .initial, .unchanged => {},
            .edit => try tmp.dir.writeFile(io, .{ .sub_path = "lib.zig", .data = "pub const value = 12;" }),
            .missing => try tmp.dir.deleteFile(io, "lib.zig"),
            .restore => try tmp.dir.writeFile(io, .{ .sub_path = "lib.zig", .data = leaf }),
            .corrupt => try tmp.dir.writeFile(io, .{ .sub_path = output, .data = "damaged" }),
            .remove => try tmp.dir.deleteFile(io, output),
            .permissions => try tmp.dir.setFilePermissions(io, output, .default_file, .{}),
            .manifest => try tmp.dir.writeFile(io, .{ .sub_path = "manifest", .data = "partial" }),
        }
        var session = Session.init(testing.allocator);
        defer session.deinit();
        var revision: Revision = .init(arena, root);
        const result = try host.update(&revision, &session, command, manifest);
        try testing.expectEqualStrings(watches, result.file_system_inputs);
        if (change == .missing) {
            try testing.expect(result.artifact == null and result.errors.errorMessageCount() == 1);
            continue;
        }
        const artifact = result.artifact orelse return error.MissingArtifact;
        try testing.expectEqual(change == .unchanged, artifact.cache_hit);
        try testing.expectEqual(artifact.cache_hit, session.committed == null);
        if (artifact.cache_hit) try testing.expectEqual(0, revision.declarations.len);
        if (session.committed) |snapshot| {
            const reuse = change != .initial and change != .manifest;
            try testing.expectEqual(@as(usize, @intFromBool(reuse)), snapshot.reused);
        }
        if (change == .initial) original = artifact.digest;
        if (change == .edit) try testing.expect(!std.mem.eql(u8, &original, &artifact.digest));
        if (change == .restore) try testing.expectEqual(original, artifact.digest);
        output = try arena.print("o/{x}/app", .{&artifact.digest});
        try tmp.dir.access(io, output, .{ .execute = true });
    }
}

test "a test root under std conflicts only when both modules claim the same source" {
    const testing = std.testing;
    const Replay = struct {
        const Self = @This();

        expect_std: bool,

        fn currentPath(_: Self, _: Allocator) ![]const u8 {
            return "/work";
        }

        fn library(_: Self, _: *Revision, _: ?[]const u8) ![]const u8 {
            return "/work/lib";
        }

        fn readSource(h: Self, gpa: Allocator, path: []const u8, _: ?[]u8) ![:0]const u8 {
            if (!h.expect_std and std.mem.startsWith(u8, path, "/work/lib/std/")) return error.UnexpectedLibraryRead;
            if (std.mem.eql(u8, path, "/work/lib/std/std.zig"))
                return gpa.dupeSentinel(u8, "pub const leaf = @import(\"./leaf.zig\");", 0);
            if (std.mem.eql(u8, path, "/work/lib/std/leaf.zig"))
                return gpa.dupeSentinel(u8, "const inner = @import(\"sub/deep/inner.zig\"); const unused = @import(\"sub/deep/common.zig\");", 0);
            if (std.mem.endsWith(u8, path, "/suite.zig"))
                return gpa.dupeSentinel(u8, "const unused = @import(\"./common.zig\");", 0);
            if (std.mem.endsWith(u8, path, "/common.zig"))
                return gpa.dupeSentinel(u8, "const inner = @import(\"inner.zig\");", 0);
            return gpa.dupeSentinel(u8, "test \"hidden\" { @compileError(\"filtered\"); }", 0);
        }

        fn linkInputs(_: Self, _: *Revision, _: *const cli.Build, _: std.builtin.OutputMode) !void {
            unreachable;
        }
    };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var session = Session.init(testing.allocator);
    defer session.deinit();
    const Case = struct { root: []const u8, conflict: ?[]const u8 = null, expect_std: bool = true };
    for ([_]Case{
        .{ .root = "lib/std/leaf.zig", .conflict = "/work/lib/std/leaf.zig" },
        .{ .root = "lib/std/sub/deep/suite.zig", .conflict = "/work/lib/std/sub/deep/common.zig" },
        .{ .root = "lib/std/other.zig" },
        .{ .root = "lib/std/sub/suite.zig" },
        .{ .root = "src/std/leaf.zig", .expect_std = false },
        .{ .root = "lib/std-copy/sub/deep/suite.zig", .expect_std = false },
    }) |case| {
        const root = case.root;
        const host: Replay = .{ .expect_std = case.expect_std };
        const command = try cli.parse(arena.allocator(), &.{ "test", root, "--test-filter", "none", "-fno-emit-bin" });
        var revision: Revision = .init(arena.allocator(), root);
        if (case.conflict) |conflict| {
            try testing.expectError(error.ModuleConflict, revision.analyze(host, &session, command));
            try testing.expectEqualStrings("file exists in modules 'test' and 'std'", session.diagnostic.?.reason.lowering);
            try testing.expectEqualStrings(conflict, try revision.path(session.diagnostic.?.file));
        } else {
            try revision.analyze(host, &session, command);
            session.cancel();
        }
    }
}

test "listener retries publication after an edit, independent of earlier diagnostics" {
    const testing = std.testing;
    const Digest = std.Build.Cache.BinDigest;
    const Replay = struct {
        const Self = @This();

        leaf: ?[]const u8,
        root: []const u8 = "pub fn main() u8 { return @import(\"lib.zig\").leaf(); }",
        full: bool = false,
        attempted: ?Digest = null,

        fn readSource(h: *Self, gpa: Allocator, path: []const u8, _: ?[]u8) ![:0]const u8 {
            if (std.mem.eql(u8, path, "src/app.zig")) {
                return gpa.dupeSentinel(u8, h.root, 0);
            }
            try testing.expectEqualStrings("src/lib.zig", path);
            return gpa.dupeSentinel(u8, h.leaf orelse return error.FileNotFound, 0);
        }

        fn publishDocs(_: *Self, _: *Revision, _: cli.Listen, _: Digest) !Digest {
            unreachable;
        }

        fn publishCache(h: *Self, path: []const u8, image: []const u8, output: std.builtin.OutputMode) !void {
            try testing.expect(h.attempted == null);
            try testing.expectEqual(.Exe, output);
            var digest: Digest = undefined;
            std.crypto.hash.Blake3.hash(image, &digest, .{});
            var buf: [64]u8 = undefined;
            try testing.expectEqualStrings(try std.mem.print(&buf, "cache/o/{x}/app", .{&digest}), path);
            h.attempted = digest;
            if (h.full) return error.NoSpaceLeft;
        }

        fn currentPath(_: *Self, _: Allocator) ![]const u8 {
            unreachable;
        }

        fn library(_: *Self, _: *Revision, _: ?[]const u8) ![]const u8 {
            unreachable;
        }

        fn linkInputs(_: *Self, _: *Revision, _: *const cli.Build, _: std.builtin.OutputMode) !void {
            unreachable;
        }

        fn linkLibc(_: *Self, _: *Revision, _: *const cli.Build, _: libc.Inputs) ![]u8 {
            unreachable;
        }
    };
    var args = std.heap.ArenaAllocator.init(testing.allocator);
    defer args.deinit();
    const command = try cli.parse(args.allocator(), &.{ "build-exe", "src/app.zig", "--listen=-", "--cache-dir", "cache" });
    var session = Session.init(testing.allocator);
    defer session.deinit();
    const original = "pub fn leaf() u8 { return 42; }";
    const edit = "pub fn leaf() u8 { return 7; }";
    var attempts: std.ArrayList(Digest) = .empty;
    const Note = struct { message: []const u8, line: u32, column: u32, offset: u32 };
    for ([_]struct { leaf: ?[]const u8, message: ?[]const u8 = null, column: ?u32 = null, notes: []const Note = &.{}, full: bool = false }{
        .{ .leaf = original },
        .{ .leaf = "const a = 1;\nconst a = 2;", .message = "duplicate struct member name 'a'", .column = 6, .notes = &.{
            .{ .message = "duplicate name here", .line = 1, .column = 6, .offset = 19 },
            .{ .message = "struct declared here", .line = 0, .column = 0, .offset = 0 },
        } },
        .{ .leaf = "pub fn leaf() u8 { return (; }", .message = "expected expression, found ';'", .column = 27 },
        .{ .leaf = null, .message = "unable to load \"lib.zig\": FileNotFound", .column = 0, .notes = &.{
            .{ .message = "file imported here", .line = 0, .column = 34, .offset = 34 },
        } },
        .{ .leaf = "pub fn leaf() ?u256 { return 1; }", .message = "UnsupportedSignature while analyzing expression", .column = 14 },
        .{ .leaf = "pub fn leaf() u8 { @compileError(\"stop\"); }", .message = "stop", .column = 19 },
        .{ .leaf = "pub fn leaf() u8 { @compileError(\"stop\\n\\n\"); }", .message = "stop\n\n", .column = 19 },
        .{ .leaf = "pub fn leaf() u8 { return 256; }", .message = "type 'u8' cannot represent integer value '256'", .column = 26 },
        .{ .leaf = edit, .full = true, .message = "NoSpaceLeft" },
        .{ .leaf = edit },
        .{ .leaf = original },
    }) |step| {
        var scratch = std.heap.ArenaAllocator.init(testing.allocator);
        defer scratch.deinit();
        var revision: Revision = .init(scratch.allocator(), command.build_exe.root);
        var host: Replay = .{ .leaf = step.leaf, .full = step.full };
        const result = try revision.update(&host, &session, command);
        try testing.expect(session.state == .idle);
        try testing.expectEqualStrings("\x01src/app.zig\x00\x01src/lib.zig", result.file_system_inputs);
        if (host.attempted) |digest| try attempts.append(args.allocator(), digest);
        const errors = result.errors;
        if (step.message) |message| {
            try testing.expect(result.artifact == null);
            try testing.expectEqual(1, errors.errorMessageCount());
            const err = errors.getErrorMessage(errors.getMessages()[0]);
            try testing.expectEqualStrings(message, errors.nullTerminatedString(err.msg));
            const notes = errors.getNotes(errors.getMessages()[0]);
            try testing.expectEqual(step.notes.len, notes.len);
            for (step.notes, notes) |expected, index| {
                const note = errors.getErrorMessage(index);
                try testing.expectEqualStrings(expected.message, errors.nullTerminatedString(note.msg));
                const loc = errors.getSourceLocation(note.src_loc);
                try testing.expectEqualStrings(if (step.leaf == null) "src/app.zig" else "src/lib.zig", errors.nullTerminatedString(loc.src_path));
                try testing.expectEqual(expected.line, loc.line);
                try testing.expectEqual(expected.column, loc.column);
                try testing.expectEqual(expected.offset, loc.span_main);
            }
            if (step.column) |column| {
                const loc = errors.getSourceLocation(err.src_loc);
                try testing.expectEqualStrings("src/lib.zig", errors.nullTerminatedString(loc.src_path));
                try testing.expectEqual(column, loc.column);
            } else try testing.expect(err.src_loc == .none);
            try testing.expectEqual(step.full, host.attempted != null);
        } else {
            try testing.expectEqual(0, errors.errorMessageCount());
            const digest = result.artifact.?.digest;
            try testing.expectEqual(digest, host.attempted.?);
            if (std.mem.eql(u8, step.leaf.?, edit)) try testing.expectEqual(0, session.committed.?.files.parsed);
        }
    }
    try testing.expectEqual(4, attempts.items.len);
    const first, const failed, const retry, const reverted = attempts.items[0..4].*;
    try testing.expect(!std.mem.eql(u8, &first, &failed));
    try testing.expectEqual(failed, retry);
    try testing.expectEqual(first, reverted);

    // A failed object update must leave the previous executable intact.
    const object = try cli.parse(args.allocator(), &.{ "build-obj", "src/app.zig", "--listen=-", "--cache-dir", "cache" });
    var revision: Revision = .init(args.allocator(), object.build_obj.root);
    var host: Replay = .{ .leaf = null, .root =
        \\export fn first() u8 { return bad; }
        \\export fn good() u8 { return 7; }
        \\export fn duplicate() u8 { return bad; }
        \\export fn second() u8 { return 256; }
        \\const bad = @compileError("apple");
    };
    const result = try revision.update(&host, &session, object);
    try testing.expect(result.artifact == null and host.attempted == null);
    try testing.expect(session.state == .idle and session.committed.?.output == .implicit);
    session.cancel(); // The bundle belongs to the revision.
    const errors = result.errors;
    try testing.expectEqual(2, errors.errorMessageCount());
    for (errors.getMessages(), [_][]const u8{ "type 'u8' cannot represent integer value '256'", "apple" }, [_]u32{ 3, 4 }) |index, message, line| {
        const err = errors.getErrorMessage(index);
        try testing.expectEqualStrings(message, errors.nullTerminatedString(err.msg));
        try testing.expectEqual(line, errors.getSourceLocation(err.src_loc).line);
    }
}

test "check-only replies replace watches across failed updates and hash bytes after NUL" {
    const testing = std.testing;
    const Replay = struct {
        const Self = @This();

        lib: enum { missing, broken, plain, embeds, named } = .embeds,
        blob: ?[]const u8 = "\x00\xff",
        cpu: *const std.Target.Cpu.Model = &std.Target.x86.cpu.x86_64,
        single_threaded: bool = false,
        lib_single_threaded: bool = false,

        fn readSource(h: Self, gpa: Allocator, path: []const u8, _: ?[]u8) ![:0]const u8 {
            if (std.mem.eql(u8, path, "src/app.zig"))
                return gpa.dupeSentinel(u8, "pub fn main() u8 { return @import(\"lib\").first(); }", 0);
            if (std.mem.eql(u8, path, "vendor/lib.zig")) return gpa.dupeSentinel(u8, switch (h.lib) {
                .missing => return error.FileNotFound,
                .broken => "pub fn first() u8 { @compileError(\"stop\"); }",
                .plain => "pub fn first() u8 { return 0; }",
                .named => "pub fn first() u8 { return @embedFile(\"payload\")[0]; }",
                .embeds =>
                \\const data = @embedFile("assets/data.bin");
                \\pub fn first() u8 { return data[0]; }
                ,
            }, 0);
            try testing.expectEqualStrings(if (h.lib == .named) "generated/data.bin" else "vendor/assets/data.bin", path);
            return gpa.dupeSentinel(u8, h.blob orelse return error.FileNotFound, 0);
        }

        fn publishDocs(_: Self, _: *Revision, _: cli.Listen, _: std.Build.Cache.BinDigest) !std.Build.Cache.BinDigest {
            unreachable;
        }

        fn publishCache(_: Self, _: []const u8, _: []const u8, _: std.builtin.OutputMode) !void {
            unreachable;
        }

        fn currentPath(_: Self, _: Allocator) ![]const u8 {
            unreachable;
        }

        fn library(_: Self, _: *Revision, _: ?[]const u8) ![]const u8 {
            unreachable;
        }

        fn linkInputs(_: Self, _: *Revision, _: *const cli.Build, _: std.builtin.OutputMode) !void {
            unreachable;
        }

        fn linkLibc(_: Self, _: *Revision, _: *const cli.Build, _: libc.Inputs) ![]u8 {
            unreachable;
        }
    };
    var args = std.heap.ArenaAllocator.init(testing.allocator);
    defer args.deinit();
    const command = try cli.parse(args.allocator(), &.{
        "build-exe",  "--dep",         "lib",                  "-Mapp=src/app.zig",
        "--dep",      "payload=asset", "-Mlib=vendor/lib.zig", "-Masset=generated/data.bin",
        "--listen=-", "-fno-emit-bin",
    });
    try command.build_exe.graph.locate(args.allocator(), "/work");
    var session = Session.init(testing.allocator);
    defer session.deinit();
    var wire: protocol.Session = .empty;
    var buf: [1024]u8 = undefined;
    _ = try wire.handshake(.{ .flags = .{
        .output_mode = .Exe,
        .link_mode = .static,
        .link_libc = false,
        .link_libcpp = false,
        .link_libunwind = false,
        .pie = false,
    } }, &buf);
    const revisions = [_]Replay{
        .{},
        .{ .lib = .missing },
        .{ .lib = .broken },
        .{},
        .{ .blob = null },
        .{ .lib = .plain, .blob = null },
        .{ .lib = .named, .blob = null },
        .{ .lib = .named, .blob = "\x00\xfe" },
        .{ .blob = null },
        .{ .blob = "\x00\xfe" },
        .{ .cpu = &std.Target.x86.cpu.x86_64_v2 },
        .{ .single_threaded = true },
        .{ .lib_single_threaded = true },
        .{},
    };
    const updates: [revisions.len][8]u8 = @splat(.{ 1, 0, 0, 0, 0, 0, 0, 0 });
    const stream = updates ++ [1][8]u8{@splat(0)};
    var input: []const u8 = std.mem.asBytes(&stream);
    var original: ?std.Build.Cache.BinDigest = null;
    for (revisions) |host| {
        session.cpu = host.cpu;
        session.single_threaded = host.single_threaded;
        command.build_exe.graph.modules.getPtr("lib").?.single_threaded = host.lib_single_threaded;
        // Predict dependencies from the logical files, never from observed reads.
        const sources = "\x01src/app.zig\x00\x01vendor/lib.zig";
        const watches = switch (host.lib) {
            .embeds => sources ++ "\x00\x01vendor/assets/data.bin",
            .named => sources ++ "\x00\x01generated/data.bin",
            else => sources,
        };
        const failure: ?[]const u8 = switch (host.lib) {
            .missing => "unable to load \"lib.zig\": FileNotFound",
            .broken => "stop",
            .plain => null,
            .named => if (host.blob == null) "failed opening \"payload\": FileNotFound" else null,
            .embeds => if (host.blob == null) "failed opening \"assets/data.bin\": FileNotFound" else null,
        };
        try testing.expectEqual(protocol.Request.update, try wire.next(&input));
        var scratch = std.heap.ArenaAllocator.init(testing.allocator);
        defer scratch.deinit();
        var revision: Revision = .init(scratch.allocator(), command.build_exe.root);
        const result = try revision.update(host, &session, command);
        try testing.expect(session.state == .idle);
        try testing.expect(session.committed == null);
        try testing.expectEqual(failure == null, result.artifact != null);
        // Run out of space just after the watch frame. Retry without recompiling.
        try testing.expectError(error.WriteFailed, wire.respond(result, buf[0 .. 8 + watches.len]));
        try testing.expectError(error.InvalidOrder, wire.next(&input));
        var reader = Io.Reader.fixed(try wire.respond(result, &buf));
        const client: std.zig.Client = .{ .in = &reader, .out = undefined };
        const paths = try client.receiveMessage();
        try testing.expectEqual(.file_system_inputs, paths.tag);
        try testing.expectEqualStrings(watches, try reader.take(paths.bytes_len));
        if (failure == null) {
            const emit = try client.receiveMessage();
            try testing.expectEqual(.emit_digest, emit.tag);
            try testing.expectEqual(1 + std.Build.Cache.bin_digest_len, emit.bytes_len);
            try testing.expectEqual(0, try reader.takeByte());
            const digest = (try reader.takeArray(std.Build.Cache.bin_digest_len)).*;
            // All successes return zero, but only identical inputs restore the digest.
            if (original == null) original = digest;
            const same = !host.single_threaded and !host.lib_single_threaded and host.cpu == revisions[0].cpu and host.lib == .embeds and std.mem.eql(u8, host.blob.?, "\x00\xff");
            try testing.expectEqual(same, std.mem.eql(u8, &original.?, &digest));
        }
        const end = try client.receiveMessage();
        try testing.expectEqual(.error_bundle, end.tag);
        const errors = try std.zig.Server.allocErrorBundle(scratch.allocator(), try reader.take(end.bytes_len));
        if (failure) |message| {
            try testing.expectEqual(1, errors.errorMessageCount());
            const err = errors.getErrorMessage(errors.getMessages()[0]);
            try testing.expectEqualStrings(message, errors.nullTerminatedString(err.msg));
            const loc = errors.getSourceLocation(err.src_loc);
            try testing.expectEqualStrings("vendor/lib.zig", errors.nullTerminatedString(loc.src_path));
            if (host.lib == .named) try testing.expectEqual(38, loc.column);
            if (host.lib == .embeds) try testing.expectEqual(24, loc.column);
        } else try testing.expectEqual(0, errors.errorMessageCount());
        try testing.expectEqual(0, reader.bufferedLen());
    }
    try testing.expectEqual(protocol.Request.exit, try wire.next(&input));
    try testing.expectEqual(0, input.len);
}
