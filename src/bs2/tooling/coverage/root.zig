//! Compile each Zig file as a separate test root. Only --execute runs code.
//! zig build coverage-bs2 -- [--individual|--execute [--jsonl]] [directory [subtree]]
//! Use --std [subtree] instead of directory to keep std-relative imports and names.
//! --execute --jsonl [--std] --file <path under upstream/test or upstream/lib/std> [exact file-local name]
//! --execute --jsonl [--std] --exact <path> <exact file-local name> [<path> <name> ...]
//! tools/conformance/bs2.py compares the sweep and supplemental roots with Zig.
//! With a subtree, directory is the module directory. Otherwise each file stands alone.
//! --jsonl replaces the summary with one JSON object per inventoried test.
//! Compare (path relative to the sweep, runner name). If ZIR discovery fails,
//! #N identifies the zero-based top-level test in source order instead.

const std = @import("std");
const builtin = @import("builtin");

const frontend = @import("frontend");
const import_path = @import("import_path");
const Session = @import("session").Session;
const runner = @import("test_runner");

const native = builtin.os.tag == .linux and builtin.cpu.arch == .x86_64;
const Io = std.Io;
const Dir = Io.Dir;
const Allocator = std.mem.Allocator;
const testing = std.testing;

fn inventory(tree: frontend.Ast) ?usize {
    if (tree.errors.len != 0) return null;
    var count: usize = 0;
    for (tree.rootDecls()) |node| count += @intFromBool(tree.nodeTag(node) == .test_decl);
    return count;
}

const Blocker = struct {
    files: usize = 0,
    tests: usize = 0,
    example: []const u8,
};

const Outcome = enum { pass, fail, skip, trap, timeout, invalid };

// Standalone startup writes one byte and exits with its failure bit.
fn classify(term: std.process.Child.Term, bytes: []const u8) Outcome {
    if (term == .signal) return .trap;
    if (term != .exited or bytes.len != 1 or term.exited != bytes[0] & 1) return .invalid;
    return switch (bytes[0]) {
        0 => .pass,
        1 => .fail,
        2 => .skip,
        else => .invalid,
    };
}

// A concurrent fork can inherit a writable app descriptor and make exec
// fail with ETXTBSY. Keep native execution serial while roots compile.
var execution: Io.Mutex = .init;

fn execute(io: Io, image: []const u8) !Outcome {
    if (!native) return error.RequiresX86_64Linux;
    try execution.lock(io);
    defer execution.unlock(io);
    const linux = std.os.linux;
    var nonce: [16]u8 = undefined;
    io.random(&nonce);
    var buf: [80]u8 = undefined;
    const path = try std.mem.print(&buf, ".zig-cache/bs2/coverage-{x}", .{&nonce});
    const cwd = Dir.cwd();
    try cwd.createDirPath(io, ".zig-cache/bs2");
    try cwd.createDir(io, path, .default_dir);
    defer cwd.deleteTree(io, path) catch |err| std.log.warn("cannot remove {s}: {t}", .{ path, err });
    const dir = try cwd.openDir(io, path, .{});
    defer dir.close(io);
    try dir.writeFile(io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
    var child = try std.process.spawn(io, .{
        .argv = &.{"./app"},
        .cwd = .{ .dir = dir },
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .ignore,
    });
    defer if (child.id) |pid| {
        _ = linux.kill(pid, .KILL);
        child.kill(io);
    };

    // Bound the process lifetime, not just pipe reads: a test can close stdout
    // before looping. The expected byte fits in the pipe without draining it.
    const fd = linux.pidfd_open(child.id.?, 0);
    if (linux.errno(fd) != .SUCCESS) return error.CannotWatchTest;
    defer _ = linux.close(@intCast(fd));
    var watch = [_]linux.pollfd{.{ .fd = @intCast(fd), .events = linux.POLL.IN }};
    // Match the native runner's per-test budget. Some std tests take more
    // than a second even with upstream Zig's Debug backend.
    if (try std.posix.poll(&watch, 5 * std.time.ms_per_s) == 0) return .timeout;
    if (watch[0].revents & linux.POLL.IN == 0) return error.CannotWatchTest;
    watch[0] = .{ .fd = child.stdout.?.handle, .events = linux.POLL.IN };
    _ = try std.posix.poll(&watch, 0);
    if (watch[0].revents & linux.POLL.HUP == 0) return .invalid;
    var bytes: [2]u8 = undefined;
    const len = child.stdout.?.readStreaming(io, &.{&bytes}) catch |err| switch (err) {
        error.EndOfStream => 0,
        else => return err,
    };
    return classify(try child.wait(io), bytes[0..len]);
}

const Outcomes = std.EnumArray(Outcome, usize);

// The sweep owns these immutable copies. Reread every dependency: only exact
// bytes can share syntax. Paths, imports and diagnostics stay session-local.
const DependencySyntax = struct {
    const per_worker = 64;
    const source_budget = 4 * 1024 * 1024;

    mutex: Io.Mutex = .init,
    entries: [per_worker * max_workers]Session.Syntax = undefined,
    limit: usize = per_worker,
    indexes: std.heap.ArenaAllocator.State = .init,
    len: usize = 0,
    remaining: usize = source_budget,

    fn deinit(cache: *DependencySyntax, gpa: Allocator) void {
        cache.indexes.promote(gpa).deinit();
        for (cache.entries[0..cache.len]) |*entry| {
            const bytes = entry.tree.source;
            entry.zir.deinit(gpa);
            entry.tree.deinit(gpa);
            gpa.free(bytes);
        }
        cache.* = undefined;
    }

    // Publish a complete entry once, even on simultaneous first requests.
    // Borrowers need no lock after lookup.
    fn lookup(cache: *DependencySyntax, io: Io, admit: ?Allocator, source: [:0]const u8) !?*const Session.Syntax {
        try cache.mutex.lock(io);
        defer cache.mutex.unlock(io);
        for (cache.entries[0..cache.len]) |*entry| {
            if (std.mem.eql(u8, entry.tree.source, source)) return entry;
        }
        const gpa = admit orelse return null;
        // Never evict a live session's input. Fall back to ordinary supply.
        if (cache.len == cache.limit or source.len > @min(source_budget, cache.remaining)) return null;
        const bytes = try gpa.dupeSentinel(u8, source, 0);
        errdefer gpa.free(bytes);
        var tree = try frontend.Ast.parse(gpa, bytes, .{ .language = .newest });
        errdefer tree.deinit(gpa);
        var zir = try frontend.AstGen.generateWithoutSourceHashes(gpa, tree);
        errdefer zir.deinit(gpa);
        var indexes = cache.indexes.promote(gpa);
        defer cache.indexes = indexes.state;
        const entry = &cache.entries[cache.len];
        entry.* = try Session.Syntax.indexed(tree, zir, indexes.allocator());
        cache.remaining -= source.len;
        cache.len += 1;
        return entry;
    }
};

const Root = struct {
    gpa: Allocator,
    session: *Session,
    io: Io,
    dir: Dir,
    path: []const u8,
    module_path: ?[]const u8 = null,
    syntax: *const Session.Syntax,
    dependencies: *DependencySyntax,
    outcomes: ?*Outcomes = null,
    jsonl: ?*Io.Writer = null,
    target: ?[]const u8 = null,

    const Site = struct {
        path: []const u8,
        line: u32,
        column: u32,
        kind: enum { diagnostic, declaration },
    };

    fn site(root: Root, buf: []u8) ?Site {
        const file, const loc = if (root.session.failed_decl) |d|
            .{ d.file, d.location }
        else if (root.session.diagnostic) |d|
            if (d.file_only) return null else .{ d.file, d.location }
        else
            return null;
        const path = if (Session.library(file) != null) file else if (root.module_path) |full|
            std.mem.cutPrefix(u8, file, full[0 .. full.len - root.path.len]) orelse file
        else if (Dir.path.dirname(root.path)) |dir|
            std.mem.print(buf, "{s}/{s}", .{ dir, file }) catch return null
        else
            file;
        return .{
            .path = path,
            .line = loc.line,
            .column = loc.column,
            .kind = if (root.session.failed_decl != null) .declaration else .diagnostic,
        };
    }

    fn record(root: Root, name: []const u8, result: []const u8, blocker: ?anyerror) !void {
        const out = root.jsonl orelse return;
        var buf: [Dir.max_path_bytes]u8 = undefined;
        const reason: std.json.Value = if (blocker) |err| .{ .string = @errorName(err) } else .null;
        try std.json.Stringify.value(.{
            .path = root.path,
            .name = name,
            .result = result,
            .blocker = reason,
            .site = if (std.mem.eql(u8, result, "blocked")) root.site(&buf) else null,
        }, .{ .emit_null_optional_fields = false }, out);
        try out.writeByte('\n');
    }

    fn dependency(root: Root, dep: []const u8) ![:0]u8 {
        if (root.module_path) |path| if (import_path.stdRelative(path) != null) {
            if (import_path.stdRelative(dep)) |relative|
                return root.dir.readFileAllocOptions(root.io, relative, root.gpa, .limited(1 << 28), .of(u8), 0);
        };
        const library = Session.library(dep);
        const dir = if (library != null) Dir.cwd() else root.dir;
        if (library == null and root.module_path != null)
            return dir.readFileAllocOptions(root.io, dep, root.gpa, .limited(1 << 28), .of(u8), 0);
        const file = try Dir.path.join(root.gpa, if (library) |lib|
            &.{ "upstream/lib", lib.directory, lib.relative }
        else
            &.{ Dir.path.dirname(root.path) orelse ".", dep });
        defer root.gpa.free(file);
        return dir.readFileAllocOptions(root.io, file, root.gpa, .limited(1 << 28), .of(u8), 0);
    }

    // I/O failures invalidate the measurement. Only compiler errors rank as blockers.
    const Result = union(enum) { linked, blocked: anyerror };

    fn link(root: Root, count: ?usize, selection: Session.TestSelection) !Result {
        const session = root.session;
        const basename = Dir.path.basename(root.path);
        const path = root.module_path orelse basename;
        const name_offset = (import_path.stdRelative(path) orelse path).len - basename.len;
        _ = session.requestSelectedTests(path, selection) catch |err| return .{ .blocked = err };
        var next = session.supplySyntax(root.syntax) catch |err| return .{ .blocked = err };
        while (next) |dep| {
            const source = try root.dependency(dep);
            defer root.gpa.free(source);
            const parsed = if (session.wantsBytes()) null else try root.dependencies.lookup(root.io, root.gpa, source);
            next = (if (parsed) |p| session.supplySyntax(p) else session.supply(source)) catch |err| return .{ .blocked = err };
        }
        session.generate() catch |err| return .{ .blocked = err };
        const image = session.finish() catch |err| return .{ .blocked = err };
        defer root.gpa.free(image);
        const tests = session.committed.?.tests.?;
        switch (selection) {
            .root_decl => |decl| if (tests.len != 1 or !tests[0].isRoot() or tests[0].decl != decl) return error.DiscoveryMismatch,
            .nested_name => {
                if (tests.len != 1 or tests[0].file_index != 0 or
                    !std.mem.eql(u8, tests[0].name[name_offset..], root.target.?))
                    return error.DiscoveryMismatch;
            },
            .filters => {
                var roots: usize = 0;
                for (tests) |t| roots += @intFromBool(t.isRoot());
                if (roots != count) return error.DiscoveryMismatch;
            },
        }
        if (root.outcomes) |outcomes| {
            if (tests.len == 1 and (root.target != null or tests[0].isRoot())) {
                const outcome = try execute(root.io, image);
                outcomes.getPtr(outcome).* += 1;
                // Runner names dot each directory separator. Keep the same
                // file-local inventory key as blocked tests and standalone runs.
                try root.record(tests[0].name[name_offset..], @tagName(outcome), null);
            }
        }
        return .linked;
    }

    fn exact(root: Root, t: runner.Test) !Result {
        const result = try root.link(null, .{ .root_decl = t.decl });
        if (result == .blocked) {
            if (result.blocked == error.TestNotFound) return error.DiscoveryMismatch;
            if (result.blocked == error.OutOfMemory) return error.OutOfMemory;
            try root.record(t.name, "blocked", result.blocked);
        }
        return result;
    }
};

const max_workers = 4;
const parallel_root_bytes = 256 * 1024;

const Retries = struct {
    next: std.atomic.Value(usize) = .init(0),
    tests: []const runner.Test,
    rows: []Row,

    const Row = struct {
        out: Io.Writer.Allocating,
        outcomes: Outcomes = .initFill(0),
        result: Root.Result = undefined,
    };

    fn take(q: *Retries, root: Root) !bool {
        const i = q.next.fetchAdd(1, .monotonic);
        if (i >= q.tests.len) return false;
        const row = &q.rows[i];
        var attempt = root;
        attempt.outcomes = &row.outcomes;
        attempt.jsonl = &row.out.writer;
        row.result = try attempt.exact(q.tests[i]);
        return true;
    }

    fn help(q: *Retries, root: Root) anyerror!void {
        var session = Session.init(root.gpa);
        defer session.deinit();
        var path: [Dir.max_path_bytes]u8 = undefined;
        session.failure_path = &path;
        var attempt = root;
        attempt.session = &session;
        while (try q.take(attempt)) {}
    }

    fn run(q: *Retries, root: Root) !void {
        var workers: [max_workers - 1]Io.Future(anyerror!void) = undefined;
        var started: usize = 0;
        errdefer for (workers[0..started]) |*worker| worker.cancel(root.io) catch continue;
        while (true) {
            // A range may finish while we compile a test. Try again then.
            while (started < workers.len) : (started += 1) {
                workers[started] = root.io.concurrent(help, .{ q, root }) catch break;
            }
            if (!try q.take(root)) break;
        }
        for (workers[0..started]) |*worker| try worker.await(root.io);
    }
};

const Individual = struct {
    linked: usize = 0,
    blocked: usize = 0,
    unisolated: usize = 0,
    blockers: std.array_hash_map.String(struct { count: usize, example: []const u8 }) = .empty,

    fn retry(r: *Individual, arena: Allocator, root: Root, count: usize) !void {
        const zir = &root.syntax.zir;
        var scratch = std.heap.ArenaAllocator.init(root.gpa);
        defer scratch.deinit();
        const tests = try runner.discoverFile(scratch.allocator(), zir, 0, Dir.path.basename(root.path), &.{});
        if (tests.len != count) return error.DiscoveryMismatch;
        // Even a tiny test can reach a large library graph. Let spare
        // workers take exact selections until the last range finishes.
        // Each session retains its own syntax even after a rejected test.
        var rows: []Retries.Row = &.{};
        defer for (rows) |*row| row.out.deinit();
        if (root.jsonl != null and count > 1) {
            rows = try scratch.allocator().alloc(Retries.Row, count);
            for (rows) |*row| row.* = .{ .out = .init(root.gpa) };
            var queue: Retries = .{ .tests = tests, .rows = rows };
            try queue.run(root);
        }
        for (tests, 0..) |t, i| {
            const result = if (rows.len == 0) try root.exact(t) else blk: {
                const row = &rows[i];
                try root.jsonl.?.writeAll(row.out.written());
                for (&root.outcomes.?.values, row.outcomes.values) |*total, n| total.* += n;
                break :blk row.result;
            };
            switch (result) {
                .linked => r.linked += 1,
                .blocked => |err| {
                    r.blocked += 1;
                    const entry = try r.blockers.getOrPut(arena, @errorName(err));
                    if (!entry.found_existing) entry.value_ptr.* = .{
                        .count = 0,
                        .example = try arena.print("{s}: {s}", .{ root.path, t.name }),
                    };
                    entry.value_ptr.count += 1;
                },
            }
        }
    }

    pub fn lessThan(r: *const Individual, a: usize, b: usize) bool {
        return r.blockers.values()[a].count > r.blockers.values()[b].count;
    }
};

const Mode = enum { files, individual, execute };
const Suite = union(enum) { standalone, subtree: []const u8, standard };

const Report = struct {
    dependencies: *DependencySyntax,
    repeat_root: bool = false,
    suite: Suite = .standalone,
    target: ?[]const u8 = null,
    mode: Mode = .files,
    jsonl: ?*Io.Writer = null,
    individual: Individual = .{},
    outcomes: Outcomes = .initFill(0),
    empty: usize = 0,
    unknown: usize = 0,
    compiled: usize = 0,
    blocked: usize = 0,
    tests: usize = 0,
    linked: usize = 0,
    singletons: usize = 0,
    blockers: std.array_hash_map.String(Blocker) = .empty,

    fn block(r: *Report, arena: Allocator, path: []const u8, count: usize, err: anyerror) !void {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        r.blocked += 1;
        const entry = try r.blockers.getOrPut(arena, @errorName(err));
        if (!entry.found_existing) entry.value_ptr.* = .{ .example = path };
        entry.value_ptr.files += 1;
        entry.value_ptr.tests += count;
    }

    fn measure(r: *Report, arena: Allocator, gpa: Allocator, io: Io, dir: Dir, full: []const u8) !void {
        const path = if (r.suite == .subtree) full[r.suite.subtree.len..] else full;
        const bytes = try dir.readFileAllocOptions(io, full, gpa, .limited(1 << 28), .of(u8), 0);
        defer gpa.free(bytes);
        // Even a one-off root may already be present as a dependency.
        const cached = try r.dependencies.lookup(io, if (r.repeat_root) gpa else null, bytes);
        // Session may reject declarations and imports before discovery.
        var tree = if (cached) |p| p.tree else try frontend.Ast.parse(gpa, bytes, .{ .language = .newest });
        defer if (cached == null) tree.deinit(gpa);
        const count = inventory(tree);
        if (count == 0 and r.target == null) {
            r.empty += 1;
            return;
        }
        if (count == null) r.unknown += 1;
        const n = count orelse 0;
        r.tests += n;

        var zir = if (cached) |p| p.zir else try frontend.AstGen.generateWithoutSourceHashes(gpa, tree);
        defer if (cached == null) zir.deinit(gpa);
        var failure_path: [Dir.max_path_bytes]u8 = undefined;
        var session = Session.init(gpa);
        defer session.deinit();
        if (r.jsonl != null) session.failure_path = &failure_path;
        const root: Root = .{
            .gpa = gpa,
            .session = &session,
            .io = io,
            .dir = dir,
            .path = path,
            .module_path = switch (r.suite) {
                .standalone => null,
                .subtree => full,
                .standard => try arena.print(import_path.std_prefix ++ "{s}", .{full}),
            },
            .syntax = cached orelse &.{ .tree = tree, .zir = zir },
            .dependencies = r.dependencies,
            .outcomes = if (r.mode == .execute) &r.outcomes else null,
            .jsonl = r.jsonl,
            .target = r.target,
        };
        if (r.target) |target| {
            // Select a file root by declaration, just as in a sweep. A
            // substring filter would also compile every unnamed sibling.
            if (!zir.hasCompileErrors()) {
                const tests = try runner.discoverFile(arena, &zir, 0, Dir.path.basename(path), &.{});
                for (tests) |t| if (std.mem.eql(u8, t.name, target)) {
                    _ = try root.exact(t);
                    return;
                };
            }
            const stem = Dir.path.stem(path);
            const tail = std.mem.cutPrefix(u8, target, stem) orelse return error.DiscoveryMismatch;
            const name = std.mem.cutPrefix(u8, tail, ".") orelse return error.DiscoveryMismatch;
            switch (try root.link(null, .{ .nested_name = name })) {
                .linked => {},
                .blocked => |err| {
                    if (err == error.OutOfMemory) return error.OutOfMemory;
                    try root.record(target, "blocked", err);
                },
            }
            return;
        }
        // A single root test can import an entire suite. JSONL never runs
        // the batch image, so select the root before compiling its imports.
        if (r.jsonl != null and n != 0 and !zir.hasCompileErrors()) {
            if (n > 1 or zir.extra[@backingInt(frontend.Zir.ExtraIndex.imports)] != 0)
                return r.individual.retry(arena, root, n);
        }
        switch (try root.link(count, .{ .filters = &.{} })) {
            .linked => {
                r.compiled += 1;
                r.linked += n;
                // A singleton already ran, even if unnamed. Never run a batch:
                // one trap would hide the outcomes of every later test.
                if (r.mode != .execute) return;
                if (session.committed.?.tests.?.len == 1) {
                    r.singletons += 1;
                    return;
                }
            },
            .blocked => |err| {
                try r.block(arena, path, n, err);
                if (r.mode == .files or count == null) return;
                if (zir.hasCompileErrors()) {
                    r.individual.unisolated += n;
                    if (r.jsonl != null) for (0..n) |i| {
                        var buf: [32]u8 = undefined;
                        try root.record(try std.mem.print(&buf, "#{d}", .{i}), "unisolated", err);
                    };
                    return;
                }
            },
        }
        try r.individual.retry(arena, root, n);
    }

    fn write(r: *Report, out: *Io.Writer) !void {
        try out.writeAll(if (r.mode == .execute)
            "Recursive .zig files as independent roots (execute isolated tests)\n"
        else
            "Recursive .zig files as independent roots (compile + link only, no execution)\n");
        try out.print("{d} files: {d} without top-level tests (excluded)\n" ++
            "{d}/{d} attempted files compiled, {d} blocked ({d} with unknown test count)\n" ++
            "{d}/{d} discovered top-level tests in fully linked files\n", .{
            r.compiled + r.blocked + r.empty, r.empty, r.compiled, r.compiled + r.blocked, r.blocked, r.unknown, r.linked, r.tests,
        });
        const individual = &r.individual;
        if (r.mode != .files) try out.writeAll("Exact retries select one root declaration. Imported tests count only in their own files.\n");
        if (r.mode == .execute) {
            const o = r.outcomes;
            try out.print("Executed from whole-file singletons: {d}; from exact retries: {d}\n", .{ r.singletons, individual.linked });
            try out.print("Isolated tests: {d}/{d} passed, {d} failed, {d} skipped, {d} trapped, {d} timed out, {d} invalid results\n" ++
                "Not run: {d} blocked, {d} not isolated\n", .{
                o.get(.pass),       r.tests,               o.get(.fail), o.get(.skip), o.get(.trap), o.get(.timeout), o.get(.invalid),
                individual.blocked, individual.unisolated,
            });
        }
        if (r.blocked != 0) try out.writeAll("First blocker per file (tests count the whole file):\n");
        for (r.blockers.keys(), r.blockers.values(), 0..) |reason, b, i| {
            if (i == 10) {
                try out.print("  {d} other blocker kinds omitted\n", .{r.blockers.count() - i});
                break;
            }
            try out.print("  {s}: {d} files, {d} tests (e.g. {f})\n", .{ reason, b.files, b.tests, std.zig.fmtString(b.example) });
        }
        if (r.mode == .individual and r.blocked != 0) {
            try out.print("Blocked files: {d} tests linked individually, {d} blocked, {d} not isolated\n" ++
                "{d}/{d} discovered tests linked in total (no execution)\n", .{
                individual.linked, individual.blocked, individual.unisolated, r.linked + individual.linked, r.tests,
            });
        }
        individual.blockers.sort(individual);
        for (individual.blockers.keys(), individual.blockers.values()) |reason, b| {
            try out.print("  {s}: {d} individual attempts (e.g. {f})\n", .{ reason, b.count, std.zig.fmtString(b.example) });
        }
    }
};

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

const Ranges = struct {
    next: std.atomic.Value(usize) = .init(0),
    buffered: []Io.Writer.Allocating,
    work: []const Range,

    const Range = struct {
        start: usize,
        end: usize,
        index: usize,
        bytes: u64,

        fn larger(_: void, a: Range, b: Range) bool {
            return a.bytes > b.bytes;
        }
    };

    // Give adjacent generated roots separate workers. Start the biggest
    // ranges first so other work can overlap their last slow exact retry.
    fn plan(io: Io, dir: Dir, paths: []const []const u8, storage: []Range) ![]Range {
        if (storage.len == 1) {
            storage[0] = .{ .start = 0, .end = paths.len, .index = 0, .bytes = 0 };
            return storage;
        }
        // Reserve half the slots for extra boundaries at large files.
        const stride = std.math.divCeil(usize, paths.len, storage.len / 2) catch unreachable;
        var n: usize = 0;
        for (paths, 0..) |path, i| {
            const size = (try dir.statFile(io, path, .{})).size;
            if (n == 0 or (n < storage.len and (size >= parallel_root_bytes or i % stride == 0))) {
                storage[n] = .{ .start = i, .end = i, .index = n, .bytes = 0 };
                n += 1;
            }
            storage[n - 1].end = i + 1;
            storage[n - 1].bytes +|= size;
        }
        std.mem.sort(Range, storage[0..n], {}, Range.larger);
        return storage[0..n];
    }
};

test "large neighbors start separately in size order and retain their output slots" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "small", .data = "x" });
    const large: [parallel_root_bytes]u8 = @splat(' ');
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "large", .data = &large });
    const paths = [_][]const u8{ "small", "small", "large", "large", "small", "small", "large", "large" };
    var storage: [4]Ranges.Range = undefined;
    const work = try Ranges.plan(testing.io, tmp.dir, &paths, &storage);
    try testing.expectEqual(4, work.len);
    try testing.expectEqual(3, work[0].index);
    try testing.expectEqual(0, work[3].index);
    const boundaries = [_]usize{ 0, 2, 3, 4, 8 };
    var seen: [storage.len]bool = @splat(false);
    for (work) |range| {
        try testing.expect(!seen[range.index]);
        seen[range.index] = true;
        try testing.expectEqual(boundaries[range.index], range.start);
        try testing.expectEqual(boundaries[range.index + 1], range.end);
    }
}

fn measureRanges(io: Io, dir: Dir, paths: []const []const u8, initial: Report, ranges: ?*Ranges, out: *Io.Writer) anyerror!void {
    const gpa = std.heap.smp_allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var report = initial;
    if (ranges) |queue| {
        while (true) {
            const i = queue.next.fetchAdd(1, .monotonic);
            if (i >= queue.work.len) return;
            const range = queue.work[i];
            report.jsonl = if (range.index == 0) out else &queue.buffered[range.index - 1].writer;
            for (paths[range.start..range.end]) |path| try report.measure(arena.allocator(), gpa, io, dir, path);
        }
    }
    for (paths) |path| try report.measure(arena.allocator(), gpa, io, dir, path);
    try report.write(out);
}

// Only JSONL concatenates without merging counters and blocker examples.
// Stream the first range and buffer the rest in path order. Pool the workers'
// syntax budgets and keep all entries alive until every borrower has joined.
fn sweep(io: Io, dir: Dir, suite: Suite, paths: []const []const u8, mode: Mode, jsonl: bool, out: *Io.Writer) !void {
    var dependencies: DependencySyntax = .{};
    defer dependencies.deinit(std.heap.smp_allocator);
    const initial: Report = .{ .mode = mode, .suite = suite, .dependencies = &dependencies };
    if (!jsonl) return measureRanges(io, dir, paths, initial, null, out);
    var storage: [max_workers]Io.Future(anyerror!void) = undefined;
    const count: usize = @min(paths.len, std.Thread.getCpuCount() catch 1, storage.len);
    const per_worker = 4;
    var buffers: [storage.len * per_worker - 1]Io.Writer.Allocating = undefined;
    var jobs: [storage.len * per_worker]Ranges.Range = undefined;
    const work = try Ranges.plan(io, dir, paths, jobs[0..if (count == 1) 1 else count * per_worker]);
    var queue: Ranges = .{ .buffered = buffers[0 .. work.len - 1], .work = work };
    dependencies.limit *= count;
    dependencies.remaining *= count;
    for (queue.buffered) |*rows| rows.* = .init(std.heap.smp_allocator);
    defer for (queue.buffered) |*rows| rows.deinit();
    const workers = storage[0..count];
    for (workers) |*worker| worker.* = io.async(measureRanges, .{ io, dir, paths, initial, &queue, out });
    errdefer for (workers) |*worker| worker.cancel(io) catch continue;
    for (workers) |*worker| try worker.await(io);
    for (queue.buffered) |*rows| try out.writeAll(rows.written());
}

// Share only immutable syntax. Each request gets its own session
// and image, even when consecutive names belong to the same file.
fn measureFiles(gpa: Allocator, io: Io, dir: Dir, standard: bool, args: []const [:0]const u8, out: *Io.Writer) !void {
    const files = args[1..];
    if (std.mem.eql(u8, args[0], "--exact")) {
        if (files.len == 0 or files.len % 2 != 0) return error.ExpectedFileAndName;
    } else if (files.len == 0 or files.len > 2) return error.ExpectedBehaviorFile;

    var dependencies: DependencySyntax = .{};
    defer dependencies.deinit(gpa);
    if (files.len <= 2) {
        // A single Debug expansion can outgrow the main stack. Unlike
        // async, concurrent guarantees the worker stack configured in main.
        var worker = try io.concurrent(measureFile, .{ gpa, io, dir, standard, files, &dependencies, out });
        return worker.await(io);
    }

    // Bound both live sessions and buffered rows, even for a long inventory.
    const count: usize = @min(files.len / 2, std.Thread.getCpuCount() catch 1, max_workers);
    dependencies.limit *= count;
    dependencies.remaining *= count;
    var remaining = files;
    while (remaining.len != 0) {
        var rows: [max_workers]Io.Writer.Allocating = undefined;
        var workers: [max_workers]Io.Future(anyerror!void) = undefined;
        const n = @min(count, remaining.len / 2);
        for (0..n) |i| {
            rows[i] = .init(gpa);
            workers[i] = io.async(measureFile, .{ gpa, io, dir, standard, remaining, &dependencies, &rows[i].writer });
            remaining = remaining[2..];
        }
        defer for (rows[0..n]) |*row| row.deinit();
        errdefer for (workers[0..n]) |*worker| worker.cancel(io) catch continue;
        for (workers[0..n], rows[0..n]) |*worker, *row| {
            try worker.await(io);
            try out.writeAll(row.written());
        }
    }
}

fn measureFile(gpa: Allocator, io: Io, dir: Dir, standard: bool, args: []const [:0]const u8, dependencies: *DependencySyntax, out: *Io.Writer) anyerror!void {
    const full = args[0];
    if (!import_path.isMain(full) or !import_path.canonical(full) or !std.mem.endsWith(u8, full, ".zig"))
        return error.ExpectedBehaviorFile;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var report: Report = .{
        .dependencies = dependencies,
        // Look ahead one worker window. Don't serialize parsing unrelated
        // roots under the cache lock or spend its budget on one-offs.
        .repeat_root = for (1..@min(max_workers + 1, (args.len + 1) / 2)) |i| {
            if (std.mem.eql(u8, full, args[2 * i])) break true;
        } else false,
        .mode = .execute,
        .jsonl = out,
        .suite = if (standard) .standard else if (std.mem.startsWith(u8, full, "behavior/")) .{ .subtree = "behavior/" } else .standalone,
        .target = if (args.len == 1) null else args[1],
    };
    try report.measure(arena.allocator(), gpa, io, dir, full);
}

pub fn main(init: std.process.Init) !void {
    // Match the compiler's worker stack. Nested Debug expansions can
    // exhaust the default worker stack before Sema reaches its depth limit.
    @as(*Io.Threaded, @ptrCast(@alignCast(init.io.userdata.?))).stack_size = 60 << 20;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const first = if (args.len > 1) args[1] else "";
    const mode: Mode = if (std.mem.eql(u8, first, "--execute")) .execute else if (std.mem.eql(u8, first, "--individual")) .individual else .files;
    if (mode == .execute and !native) return error.RequiresX86_64Linux;
    var rest = args[1 + @as(usize, @intFromBool(mode != .files)) ..];
    const jsonl = rest.len != 0 and std.mem.eql(u8, rest[0], "--jsonl");
    if (jsonl) {
        if (mode != .execute) return error.ExpectedExecute;
        rest = rest[1..];
    }
    const standard = rest.len != 0 and std.mem.eql(u8, rest[0], "--std");
    if (standard) rest = rest[1..];
    const base = if (standard) "upstream/lib/std" else "upstream/test";
    if (jsonl and rest.len != 0 and (std.mem.eql(u8, rest[0], "--file") or std.mem.eql(u8, rest[0], "--exact"))) {
        const dir = try Dir.cwd().openDir(init.io, base, .{});
        defer dir.close(init.io);
        var buf: [4096]u8 = undefined;
        var stdout = Io.File.stdout().writerStreaming(init.io, &buf);
        try measureFiles(std.heap.smp_allocator, init.io, dir, standard, rest, &stdout.interface);
        return stdout.interface.flush();
    }
    if (rest.len > 2 or (standard and rest.len > 1)) return error.ExpectedBehaviorDirectory;
    const directory = if (standard or rest.len == 0) base else rest[0];
    const subtree = if (standard) if (rest.len == 1) rest[0] else "" else switch (rest.len) {
        0 => "behavior",
        1 => "",
        else => rest[1],
    };
    if (subtree.len != 0 and (!import_path.isMain(subtree) or !import_path.canonical(subtree))) return error.InvalidSubtree;
    const dir = try Dir.cwd().openDir(init.io, directory, .{});
    defer dir.close(init.io);
    const prefix = if (subtree.len == 0) "" else try arena.print("{s}/", .{subtree});
    const scan = try dir.openDir(init.io, if (prefix.len == 0) "." else subtree, .{ .iterate = true });
    defer scan.close(init.io);
    var paths: std.ArrayList([]const u8) = .empty;
    var walker = try scan.walk(init.gpa);
    defer walker.deinit();
    while (try walker.next(init.io)) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.basename, ".zig"))
            try paths.append(arena, try std.mem.concat(arena, u8, &.{ prefix, entry.path }));
    }
    if (paths.items.len == 0) return error.NoZigFiles;
    std.mem.sort([]const u8, paths.items, {}, lessThan);
    var buf: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(init.io, &buf);
    // File ranges and exact retries draw from the same four-worker budget.
    const limit: Io.Limit = .limited(@min(std.Thread.getCpuCount() catch 1, max_workers));
    var pool = Io.Threaded.init(init.gpa, .{ .async_limit = limit, .concurrent_limit = limit });
    defer pool.deinit();
    const suite: Suite = if (standard) .standard else if (prefix.len == 0) .standalone else .{ .subtree = prefix };
    try sweep(pool.io(), dir, suite, paths.items, mode, jsonl, &stdout.interface);
    try stdout.interface.flush();
}

test "only linked nonempty roots contribute tests, even when discovery precedes rejection" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dependencies: DependencySyntax = .{};
    var report: Report = .{ .dependencies = &dependencies };
    defer report.dependencies.deinit(testing.allocator);
    // This test belongs to the dependency's inventory, not ok.zig's.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "dep.zig", .data = "pub fn f() u8 { return 1; } test {}" });
    const cases = [_]Session.Source{
        .{ .path = "lib.zig", .bytes = "const Nested = struct { test {} };" },
        .{ .path = "ok.zig", .bytes = "const dep = @import(\"dep.zig\"); test { if (dep.f() == 1) return error.Fail; }" },
        .{ .path = "blocked.zig", .bytes = "const other = @import(\"../other.zig\"); test {} test {}" },
        .{ .path = "invalid.zig", .bytes = "test {" },
    };
    for (cases) |case| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = case.path, .data = case.bytes });
        try report.measure(arena.allocator(), testing.allocator, testing.io, tmp.dir, case.path);
    }
    try testing.expectEqual(1, report.empty);
    try testing.expectEqual(1, report.compiled);
    try testing.expectEqual(2, report.blocked);
    try testing.expectEqual(1, report.unknown);
    try testing.expectEqual(3, report.tests);
    try testing.expectEqual(1, report.linked);
    try testing.expectEqual(2, report.blockers.get("UnsupportedImport").?.tests);
    try report.measure(arena.allocator(), testing.allocator, testing.io, tmp.dir, "dep.zig");
    try testing.expectEqual(2, report.linked);
}

test "individual retries keep file totals separate and isolate overlapping and unnamed tests" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var dependencies: DependencySyntax = .{};
    var report: Report = .{ .dependencies = &dependencies, .mode = .individual };
    defer report.dependencies.deinit(testing.allocator);
    const cases = [_]Session.Source{
        .{ .path = "whole.zig", .bytes = "test {}" },
        .{ .path = "mixed.zig", .bytes =
        \\test "prefix" {}
        \\test "prefix longer" { return error.SkipZigTest; }
        \\test "bad" { @compileError("blocked"); }
        },
        .{ .path = "unnamed.zig", .bytes = "test {} test \"bad\" { @compileError(\"blocked\"); }" },
    };
    for (cases) |case| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = case.path, .data = case.bytes });
        try report.measure(arena.allocator(), testing.allocator, testing.io, tmp.dir, case.path);
    }
    try testing.expectEqual(1, report.compiled);
    try testing.expectEqual(2, report.blocked);
    try testing.expectEqual(6, report.tests);
    try testing.expectEqual(1, report.linked);
    const individual = report.individual;
    try testing.expectEqual(3, individual.linked);
    try testing.expectEqual(0, individual.unisolated);
    try testing.expectEqual(2, individual.blocked);
    try testing.expectEqualStrings("mixed.zig: mixed.test.bad", individual.blockers.get("ComptimeError").?.example);
}

test "dependency syntax owns exact bytes across failed sessions and stops admitting at capacity" {
    const gpa = testing.allocator;
    var cache: DependencySyntax = .{};
    defer cache.deinit(gpa);
    var source = "test {".*;
    try testing.expect(try cache.lookup(testing.io, null, &source) == null);
    var other = testing.io.async(DependencySyntax.lookup, .{ &cache, testing.io, gpa, &source });
    defer _ = other.cancel(testing.io) catch null;
    const bad = (try cache.lookup(testing.io, gpa, &source)).?;
    try testing.expect(bad == (try other.await(testing.io)).?);
    try testing.expectEqual(1, cache.len);
    source[5] = '}';
    try testing.expect(bad != (try cache.lookup(testing.io, gpa, &source)).?);
    for ([_][]const u8{ "a.zig", "b.zig" }) |path| {
        var session = Session.init(gpa);
        defer session.deinit();
        _ = try session.requestTests(path, &.{});
        try testing.expectError(error.Syntax, session.supplySyntax(bad));
        try testing.expectEqualStrings(path, session.diagnostic.?.file);
        try testing.expectEqualStrings("test {", bad.tree.source);
    }
    for (0..cache.limit - cache.len) |i| {
        var buf: [32]u8 = undefined;
        _ = (try cache.lookup(testing.io, gpa, try std.mem.printSentinel(&buf, "// {d}", .{i}, 0))).?;
    }
    try testing.expect(try cache.lookup(testing.io, gpa, "test {}") == null);
    try testing.expect(bad == (try cache.lookup(testing.io, gpa, "test {")).?);

    var small: DependencySyntax = .{ .remaining = 4 };
    defer small.deinit(gpa);
    const first = (try small.lookup(testing.io, gpa, "// a")).?;
    try testing.expect(try small.lookup(testing.io, gpa, "// b") == null);
    try testing.expect(first == (try small.lookup(testing.io, gpa, "// a")).?);
}

test "a failed retry preserves syntax; exact selection keeps imported code without imported tests" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "dep.zig", .data = "pub fn f() u8 { return 1; } test {}" });
    var cache: DependencySyntax = .{};
    defer cache.deinit(testing.allocator);
    const syntax = (try cache.lookup(testing.io, testing.allocator,
        \\const dep = @import("dep.zig");
        \\const Box = struct { test "nested" {} };
        \\comptime { _ = Box; }
        \\test "bad" { @compileError("blocked"); }
        \\test "one" { var x = dep.f(); const ptr = &x; ptr.* = 2; if (x == 1) return error.Fail; }
    )).?;
    var session = Session.init(testing.allocator);
    defer session.deinit();
    const root: Root = .{
        .gpa = testing.allocator,
        .session = &session,
        .io = testing.io,
        .dir = tmp.dir,
        .path = "a.zig",
        .syntax = syntax,
        .dependencies = &cache,
    };
    var arena = std.heap.ArenaAllocator.init(root.gpa);
    defer arena.deinit();
    var individual: Individual = .{};
    try individual.retry(arena.allocator(), root, 2);
    try testing.expectEqual(1, individual.blocked);
    try testing.expectEqual(0, individual.unisolated);
    try testing.expectEqual(1, individual.linked);
    try testing.expectEqual(1, session.committed.?.tests.?.len);
    try testing.expectEqualStrings("a.test.one", session.committed.?.tests.?[0].name);
    try testing.expectEqual(0, session.committed.?.files.parsed);
    const program = &session.committed.?.files.by_path.get("a.zig").?.program;
    const indexes = syntax.indexes.?;
    try testing.expect(program.lines.newlines.ptr == indexes.lines.newlines.ptr);
    const uses = program.addresses.uses;
    try testing.expect(!std.mem.allEqual(@TypeOf(uses[0]), uses, .absent));
    try testing.expect(uses.ptr == indexes.addresses.uses.ptr);
    try testing.expectEqual(error.TestNotFound, (try root.link(2, .{ .root_decl = .main_struct_inst })).blocked);
}

test "only an exact standalone status and matching exit code count" {
    for (0..256) |i| {
        const bytes = [_]u8{@intCast(i)};
        const success: Outcome = switch (i) {
            0 => .pass,
            2 => .skip,
            else => .invalid,
        };
        try testing.expectEqual(success, classify(.{ .exited = 0 }, &bytes));
        try testing.expectEqual(if (i == 1) Outcome.fail else Outcome.invalid, classify(.{ .exited = 1 }, &bytes));
    }
    try testing.expectEqual(.invalid, classify(.{ .exited = 0 }, ""));
    try testing.expectEqual(.invalid, classify(.{ .exited = 0 }, "\x00\x00"));
    try testing.expectEqual(.invalid, classify(.{ .exited = 2 }, "\x02"));
}

test "isolated type names are relative to each root's directory" {
    if (!native) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(testing.io, "sub", .default_dir);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "sub/model.zig", .data =
        \\const std = @import("std");
        \\const file = @typeName(@This());
        \\const name = @typeName(Outer.Inner);
        \\const ptr: [*:0]const u8 = name;
        \\pub const Outer = struct {
        \\    pub const Inner = struct {};
        \\    fn check() !void {
        \\        try std.testing.expect(std.mem.eql(u8, "model", file));
        \\        try std.testing.expect(std.mem.eql(u8, "model.Outer.Inner", ptr[0..name.len]));
        \\        try std.testing.expect(std.mem.eql(u8, "model.Outer", @typeName(@This())));
        \\    }
        \\};
        \\test "root" { try Outer.check(); }
    });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "app.zig", .data =
        \\const std = @import("std");
        \\const name = @typeName(@import("sub/model.zig").Outer.Inner);
        \\test "import" { try std.testing.expect(std.mem.eql(u8, "sub.model.Outer.Inner", name)); }
    });
    var rows = Io.Writer.Allocating.init(testing.allocator);
    defer rows.deinit();
    try sweep(testing.io, tmp.dir, .standalone, &.{ "app.zig", "sub/model.zig" }, .execute, true, &rows.writer);
    try testing.expectEqualStrings(
        \\{"path":"app.zig","name":"app.test.import","result":"pass","blocker":null}
        \\{"path":"sub/model.zig","name":"model.test.root","result":"pass","blocker":null}
        \\
    , rows.written());
}

test "exact retries keep module paths and file-local inventory names" {
    if (!native) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "suite/sub");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "lib.zig", .data = "pub const Item = struct {}; test { unreachable; }" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "suite/sub/model.zig", .data =
        \\const std = @import("std");
        \\const Kind = enum { a };
        \\test "names" {
        \\    try std.testing.expect(std.mem.eql(u8, "suite.sub.model.Kind", @typeName(Kind)));
        \\    try std.testing.expect(std.mem.eql(u8, "lib.Item", @typeName(@import("../../lib.zig").Item)));
        \\}
        \\test "names blocked" { @compileError("blocked"); }
    });
    var rows = Io.Writer.Allocating.init(testing.allocator);
    defer rows.deinit();
    try sweep(testing.io, tmp.dir, .{ .subtree = "suite/" }, &.{"suite/sub/model.zig"}, .execute, true, &rows.writer);
    try testing.expectEqualStrings(
        \\{"path":"sub/model.zig","name":"model.test.names","result":"pass","blocker":null}
        \\{"path":"sub/model.zig","name":"model.test.names blocked","result":"blocked","blocker":"ComptimeError","site":{"path":"sub/model.zig","line":7,"column":24,"kind":"diagnostic"}}
        \\
    , rows.written());
}

test "std retries share the library root and keep file-local names on failure and success" {
    if (!native) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "sub");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "std.zig", .data = "pub var n: u8 = 1; test { unreachable; }" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "sub/leaf.zig", .data =
        \\test "shared" {
        \\    @import("std").n = 42;
        \\    if (@import("../std.zig").n != 42) return error.Wrong;
        \\}
        \\test "other" { @compileError("blocked"); }
    });
    var rows = Io.Writer.Allocating.init(testing.allocator);
    defer rows.deinit();
    try sweep(testing.io, tmp.dir, .standard, &.{"sub/leaf.zig"}, .execute, true, &rows.writer);
    try testing.expectEqualStrings(
        \\{"path":"sub/leaf.zig","name":"leaf.test.shared","result":"pass","blocker":null}
        \\{"path":"sub/leaf.zig","name":"leaf.test.other","result":"blocked","blocker":"ComptimeError","site":{"path":"std:sub/leaf.zig","line":5,"column":16,"kind":"diagnostic"}}
        \\
    , rows.written());
}

test "JSONL never builds the imported batch for a single root test" {
    if (!native) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "suite.zig", .data = "test { unreachable; }" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "root.zig", .data = "test { _ = @import(\"suite.zig\"); }" });
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var rows = Io.Writer.Allocating.init(arena.allocator());
    var dependencies: DependencySyntax = .{};
    var report: Report = .{ .dependencies = &dependencies, .mode = .execute, .jsonl = &rows.writer };
    defer report.dependencies.deinit(testing.allocator);
    try report.measure(arena.allocator(), testing.allocator, testing.io, tmp.dir, "root.zig");
    try testing.expectEqual(0, report.compiled);
    try testing.expectEqual(1, report.outcomes.get(.pass));
}

test "exact root selection excludes unnamed siblings" {
    if (!native) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "model.zig", .data =
        \\test { unreachable; }
        \\test "selected" {}
    });
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var rows = Io.Writer.Allocating.init(arena.allocator());
    var dependencies: DependencySyntax = .{};
    var report: Report = .{ .dependencies = &dependencies, .mode = .execute, .jsonl = &rows.writer, .target = "model.test.selected" };
    defer report.dependencies.deinit(testing.allocator);
    try report.measure(arena.allocator(), testing.allocator, testing.io, tmp.dir, "model.zig");
    try testing.expectEqualStrings(
        \\{"path":"model.zig","name":"model.test.selected","result":"pass","blocker":null}
        \\
    , rows.written());
}

test "exact lookahead admits repeated roots but rereads even same-size edits" {
    if (!native) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var cache: DependencySyntax = .{};
    defer cache.deinit(testing.allocator);
    var rows = Io.Writer.Allocating.init(testing.allocator);
    defer rows.deinit();
    const args = [_][:0]const u8{ "a.zig", "a.test_0", "b.zig", "b.test_0", "a.zig", "a.test_0" };
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.zig", .data = "test { if (1 == 0) unreachable; }" });
    try measureFile(testing.allocator, testing.io, tmp.dir, false, args[0..4], &cache, &rows.writer);
    try testing.expectEqual(0, cache.len);
    try measureFile(testing.allocator, testing.io, tmp.dir, false, &args, &cache, &rows.writer);
    try testing.expectEqual(1, cache.len);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.zig", .data = "test { if (1 == 1) unreachable; }" });
    try measureFile(testing.allocator, testing.io, tmp.dir, false, args[4..], &cache, &rows.writer);
    try testing.expectEqualStrings(
        \\{"path":"a.zig","name":"a.test_0","result":"pass","blocker":null}
        \\{"path":"a.zig","name":"a.test_0","result":"pass","blocker":null}
        \\{"path":"a.zig","name":"a.test_0","result":"trap","blocker":null}
        \\
    , rows.written());
}

test "namespace selection requires one exact test, not a substring match" {
    if (!native) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "model.zig", .data =
        \\const Inner = struct { test "same" {} };
        \\comptime { _ = Inner; }
        \\test "same" { unreachable; }
    });
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var rows = Io.Writer.Allocating.init(arena.allocator());
    var dependencies: DependencySyntax = .{};
    var report: Report = .{ .dependencies = &dependencies, .mode = .execute, .jsonl = &rows.writer, .target = "model.Inner.test.sam" };
    defer report.dependencies.deinit(testing.allocator);
    try testing.expectError(error.DiscoveryMismatch, report.measure(arena.allocator(), testing.allocator, testing.io, tmp.dir, "model.zig"));
    report.target = "model.Inner.test.same";
    try report.measure(arena.allocator(), testing.allocator, testing.io, tmp.dir, "model.zig");
    try testing.expectEqualStrings(
        \\{"path":"model.zig","name":"model.Inner.test.same","result":"pass","blocker":null}
        \\
    , rows.written());
}

test "std supplements isolate a nested test even when only the suite reaches its owner" {
    if (!native) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(testing.io, "sub", .default_dir);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "sub/model.zig", .data =
        \\pub const Outer = struct {
        \\    pub const Inner = struct {
        \\        test "same" { return error.SkipZigTest; }
        \\        test "same longer" { @compileError("sibling"); }
        \\        test {}
        \\    };
        \\};
        \\test { @compileError("root"); }
    });
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var rows = Io.Writer.Allocating.init(arena.allocator());
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "other.zig", .data = "test { unreachable; }" });
    const args = [_][:0]const u8{
        "--exact",
        "sub/model.zig",
        "model.Outer.Inner.test.same",
        "other.zig",
        "other.test_0",
        "sub/model.zig",
        "model.Outer.Inner.test_0",
        // Keep duplicate requests in order across a short final batch.
        "sub/model.zig",
        "model.Outer.Inner.test.same",
        "sub/model.zig",
        "model.Outer.Inner.test_0",
    };
    try testing.expectError(error.ExpectedFileAndName, measureFiles(testing.allocator, testing.io, tmp.dir, true, args[0..6], &rows.writer));
    try measureFiles(testing.allocator, testing.io, tmp.dir, true, &args, &rows.writer);
    try testing.expectEqualStrings(
        \\{"path":"sub/model.zig","name":"model.Outer.Inner.test.same","result":"skip","blocker":null}
        \\{"path":"other.zig","name":"other.test_0","result":"trap","blocker":null}
        \\{"path":"sub/model.zig","name":"model.Outer.Inner.test_0","result":"pass","blocker":null}
        \\{"path":"sub/model.zig","name":"model.Outer.Inner.test.same","result":"skip","blocker":null}
        \\{"path":"sub/model.zig","name":"model.Outer.Inner.test_0","result":"pass","blocker":null}
        \\
    , rows.written());
}

test "execute isolates linked siblings across traps and retries blocked files" {
    if (!native) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var rows = Io.Writer.Allocating.init(arena.allocator());
    var dependencies: DependencySyntax = .{};
    var report: Report = .{ .dependencies = &dependencies, .mode = .execute, .jsonl = &rows.writer };
    defer report.dependencies.deinit(testing.allocator);
    try tmp.dir.createDir(testing.io, "sub", .default_dir);
    const cases = [_]Session.Source{
        .{ .path = "single.zig", .bytes = "pub fn f() u8 { return 42; } test {}" },
        .{ .path = "sub/single.zig", .bytes =
        \\test { unreachable; }
        \\test { return error.SkipZigTest; }
        \\test "fail\n\"" { return error.Fail; }
        },
        .{ .path = "mixed.zig", .bytes =
        \\const dep = @import("single.zig");
        \\test "prefix" { if (dep.f() != 42) return error.Fail; }
        \\test "prefix longer" {}
        \\test "blocked" { @compileError("blocked"); }
        },
    };
    var serial = Io.Threaded.init(testing.allocator, .{ .concurrent_limit = .nothing });
    defer serial.deinit();
    for (cases) |case| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = case.path, .data = case.bytes });
        try report.measure(arena.allocator(), testing.allocator, serial.io(), tmp.dir, case.path);
    }
    var out = Io.Writer.Allocating.init(arena.allocator());
    try sweep(testing.io, tmp.dir, .standalone, &.{ "single.zig", "sub/single.zig", "mixed.zig" }, .execute, true, &out.writer);
    try testing.expectEqualStrings(rows.written(), out.written());
    out.clearRetainingCapacity();
    try report.write(&out.writer);
    try testing.expect(std.mem.find(u8, out.written(), "Executed from whole-file singletons: 1; from exact retries: 5\n") != null);
    try testing.expect(std.mem.find(u8, out.written(), "3/7 passed, 1 failed, 1 skipped, 1 trapped, 0 timed out, 0 invalid results\nNot run: 1 blocked, 0 not isolated\n") != null);
    try testing.expectEqualStrings(
        \\{"path":"single.zig","name":"single.test_0","result":"pass","blocker":null}
        \\{"path":"sub/single.zig","name":"single.test_0","result":"trap","blocker":null}
        \\{"path":"sub/single.zig","name":"single.test_1","result":"skip","blocker":null}
        \\{"path":"sub/single.zig","name":"single.test.fail\n\"","result":"fail","blocker":null}
        \\{"path":"mixed.zig","name":"mixed.test.prefix","result":"pass","blocker":null}
        \\{"path":"mixed.zig","name":"mixed.test.prefix longer","result":"pass","blocker":null}
        \\{"path":"mixed.zig","name":"mixed.test.blocked","result":"blocked","blocker":"ComptimeError","site":{"path":"mixed.zig","line":4,"column":18,"kind":"diagnostic"}}
        \\
    , rows.written());
}

test "a deferred diagnostic has a source position without a byte span" {
    var session = Session.init(testing.allocator);
    defer session.deinit();
    var rows = Io.Writer.Allocating.init(testing.allocator);
    defer rows.deinit();
    const root: Root = .{
        .gpa = testing.allocator,
        .session = &session,
        .io = testing.io,
        .dir = .cwd(),
        .path = "sub/a.zig",
        .syntax = undefined,
        .dependencies = undefined,
        .jsonl = &rows.writer,
    };
    defer session.diagnostic = null;
    session.diagnostic = .at("std:dep.zig", .{ .line = 7, .column = 12 }, .{ .expression_failure = error.UnsupportedBody });
    try root.record("a.test.call", "blocked", error.UnsupportedBody);
    session.diagnostic = .at("dep.zig", .{ .line = 1, .column = 1 }, .{ .lowering = "invalid value" });
    try root.record("a.test.first", "blocked", error.Uninitialized);
    session.diagnostic = .forFile("dep.zig", .{ .lowering = "module conflict" });
    try root.record("a.test.file", "blocked", error.ModuleConflict);
    try testing.expectEqualStrings(
        \\{"path":"sub/a.zig","name":"a.test.call","result":"blocked","blocker":"UnsupportedBody","site":{"path":"std:dep.zig","line":7,"column":12,"kind":"diagnostic"}}
        \\{"path":"sub/a.zig","name":"a.test.first","result":"blocked","blocker":"Uninitialized","site":{"path":"sub/dep.zig","line":1,"column":1,"kind":"diagnostic"}}
        \\{"path":"sub/a.zig","name":"a.test.file","result":"blocked","blocker":"ModuleConflict"}
        \\
    , rows.written());
}

test "isolated blockers follow the failing declaration across files and reset between retries" {
    if (!native) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(testing.io, "sub", .default_dir);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "sub/dep.zig", .data =
        \\// header
        \\pub fn bad() void {
        \\    @compileError("first");
        \\}
        \\pub fn wide(x: [2]u128) void { _ = x; }
        \\pub fn run(x: f80) f80 {
        \\    return 1.0 +
        \\        @divExact(x, 2);
        \\}
    });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "sub/a.zig", .data =
        \\const dep = @import("dep.zig");
        \\test "import" { dep.bad(); }
        \\test "signature" { dep.wide(1); }
        \\test "local" { @compileError("next"); }
        \\test "expression" { _ = dep.run(4); }
        \\test "ok" {}
    });
    var rows = Io.Writer.Allocating.init(testing.allocator);
    defer rows.deinit();
    try sweep(testing.io, tmp.dir, .standalone, &.{"sub/a.zig"}, .execute, true, &rows.writer);
    try testing.expectEqualStrings(
        \\{"path":"sub/a.zig","name":"a.test.import","result":"blocked","blocker":"ComptimeError","site":{"path":"sub/dep.zig","line":3,"column":5,"kind":"diagnostic"}}
        \\{"path":"sub/a.zig","name":"a.test.signature","result":"blocked","blocker":"UnsupportedSignature","site":{"path":"sub/dep.zig","line":5,"column":16,"kind":"diagnostic"}}
        \\{"path":"sub/a.zig","name":"a.test.local","result":"blocked","blocker":"ComptimeError","site":{"path":"sub/a.zig","line":4,"column":16,"kind":"diagnostic"}}
        \\{"path":"sub/a.zig","name":"a.test.expression","result":"blocked","blocker":"UnsupportedExpression","site":{"path":"sub/dep.zig","line":8,"column":9,"kind":"diagnostic"}}
        \\{"path":"sub/a.zig","name":"a.test.ok","result":"pass","blocker":null}
        \\
    , rows.written());
}
