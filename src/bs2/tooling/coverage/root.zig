//! Compile each behavior file as a separate test root. Never run the images.
//! zig build coverage-bs2 -- [--individual] [behavior-directory]

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const frontend = @import("frontend");
const Session = @import("session");
const runner = @import("test_runner");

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

const Root = struct {
    gpa: Allocator,
    session: *Session,
    io: Io,
    dir: Dir,
    path: []const u8,
    bytes: [:0]const u8,

    fn dependency(root: Root, dep: []const u8) ![:0]u8 {
        const relative = Session.stdRelative(dep);
        const dir = if (relative != null) Dir.cwd() else root.dir;
        const file = try Dir.path.join(root.gpa, if (relative) |name|
            &.{ "upstream/lib/std", name }
        else
            &.{ Dir.path.dirname(root.path) orelse ".", dep });
        defer root.gpa.free(file);
        return dir.readFileAllocOptions(root.io, file, root.gpa, .limited(1 << 28), .of(u8), 0);
    }

    // I/O failures invalidate the measurement. Only compiler errors rank as blockers.
    const Result = union(enum) { linked, unisolated, blocked: anyerror };

    fn link(root: Root, count: ?usize, target: ?[]const u8) !Result {
        const session = root.session;
        const filters: []const []const u8 = if (target) |name| &.{name} else &.{};
        _ = session.requestTests(Dir.path.basename(root.path), filters) catch |err| return .{ .blocked = err };
        var next = session.supply(root.bytes) catch |err| return .{ .blocked = err };
        while (next) |dep| {
            const source = try root.dependency(dep);
            defer root.gpa.free(source);
            next = session.supply(source) catch |err| return .{ .blocked = err };
        }
        session.generate() catch |err| return .{ .blocked = err };
        const image = session.finish() catch |err| return .{ .blocked = err };
        defer root.gpa.free(image);
        const tests = session.committed.?.tests.?;
        if (target) |name| {
            if (tests.len != 1 or tests[0].file_index != 0 or !std.mem.eql(u8, tests[0].name, name)) return .unisolated;
        } else {
            var roots: usize = 0;
            for (tests) |t| roots += @intFromBool(t.file_index == 0);
            if (roots != count) return error.DiscoveryMismatch;
        }
        return .linked;
    }
};

const Individual = struct {
    linked: usize = 0,
    blocked: usize = 0,
    unisolated: usize = 0,
    blockers: std.array_hash_map.String(struct { count: usize, example: []const u8 }) = .empty,

    fn retry(r: *Individual, arena: Allocator, root: Root, tree: frontend.Ast, count: usize) !void {
        var zir = try frontend.AstGen.generate(root.gpa, tree);
        defer zir.deinit(root.gpa);
        if (zir.hasCompileErrors()) {
            r.unisolated += count;
            return;
        }
        var scratch = std.heap.ArenaAllocator.init(root.gpa);
        defer scratch.deinit();
        const tests = try runner.discoverFile(scratch.allocator(), &zir, 0, Dir.path.basename(root.path), &.{});
        if (tests.len != count) return error.DiscoveryMismatch;
        // Unnamed tests ignore every filter, so no selection is isolated.
        for (tests) |t| if (zir.getDeclaration(t.decl).kind == .unnamed_test) {
            r.unisolated += count;
            return;
        };
        // Only successful links retain syntax. NUL cannot occur in a discovered
        // name, so prime this root with no selected tests. If even that fails,
        // still run each real filter: only those attempts count.
        if (count > 1) {
            const prime = try root.link(count, "\x00");
            if (prime == .blocked and prime.blocked == error.OutOfMemory) return error.OutOfMemory;
        }
        // A full name can still be a substring of another name.
        outer: for (tests) |t| {
            for (tests) |other| {
                if (other.decl != t.decl and std.mem.find(u8, other.name, t.name) != null) {
                    r.unisolated += 1;
                    continue :outer;
                }
            }
            switch (try root.link(count, t.name)) {
                .linked => r.linked += 1,
                .unisolated => r.unisolated += 1,
                .blocked => |err| {
                    if (err == error.OutOfMemory) return error.OutOfMemory;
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

const Report = struct {
    individual: ?Individual = null,
    empty: usize = 0,
    unknown: usize = 0,
    compiled: usize = 0,
    blocked: usize = 0,
    tests: usize = 0,
    linked: usize = 0,
    blockers: std.array_hash_map.String(Blocker) = .empty,

    fn block(r: *Report, arena: Allocator, path: []const u8, count: usize, err: anyerror) !void {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        r.blocked += 1;
        const entry = try r.blockers.getOrPut(arena, @errorName(err));
        if (!entry.found_existing) entry.value_ptr.* = .{ .example = path };
        entry.value_ptr.files += 1;
        entry.value_ptr.tests += count;
    }

    fn measure(r: *Report, arena: Allocator, gpa: Allocator, io: Io, dir: Dir, path: []const u8) !void {
        const bytes = try dir.readFileAllocOptions(io, path, gpa, .limited(1 << 28), .of(u8), 0);
        defer gpa.free(bytes);
        // Session may reject declarations and imports before discovery.
        var tree = try frontend.Ast.parse(gpa, bytes, .{ .language = .newest });
        defer tree.deinit(gpa);
        const count = inventory(tree);
        if (count == 0) {
            r.empty += 1;
            return;
        }
        if (count == null) r.unknown += 1;
        const n = count orelse 0;
        r.tests += n;

        var session = Session.init(gpa);
        defer session.deinit();
        const root: Root = .{ .gpa = gpa, .session = &session, .io = io, .dir = dir, .path = path, .bytes = bytes };
        switch (try root.link(count, null)) {
            .linked => {
                r.compiled += 1;
                r.linked += n;
            },
            .unisolated => unreachable,
            .blocked => |err| {
                try r.block(arena, path, n, err);
                if (r.individual) |*individual| {
                    if (count) |known| try individual.retry(arena, root, tree, known);
                }
            },
        }
    }

    fn write(r: *Report, out: *Io.Writer) !void {
        try out.print("Recursive .zig files as independent roots (compile + link only, no execution)\n" ++
            "{d} files: {d} without top-level tests (excluded)\n" ++
            "{d}/{d} attempted files compiled, {d} blocked ({d} with unknown test count)\n" ++
            "{d}/{d} discovered top-level tests in fully linked files\n", .{
            r.compiled + r.blocked + r.empty, r.empty, r.compiled, r.compiled + r.blocked, r.blocked, r.unknown, r.linked, r.tests,
        });
        if (r.blocked == 0) return;
        try out.writeAll("First blocker per file (tests count the whole file):\n");
        for (r.blockers.keys(), r.blockers.values(), 0..) |reason, b, i| {
            if (i == 10) {
                try out.print("  {d} other blocker kinds omitted\n", .{r.blockers.count() - i});
                break;
            }
            try out.print("  {s}: {d} files, {d} tests (e.g. {f})\n", .{ reason, b.files, b.tests, std.zig.fmtString(b.example) });
        }
        if (r.individual) |*individual| {
            try out.print("Blocked files: {d} tests linked individually, {d} blocked, {d} not isolated\n" ++
                "{d}/{d} discovered tests linked in total (no execution)\n", .{
                individual.linked, individual.blocked, individual.unisolated, r.linked + individual.linked, r.tests,
            });
            individual.blockers.sort(individual);
            for (individual.blockers.keys(), individual.blockers.values()) |reason, b| {
                try out.print("  {s}: {d} individual attempts (e.g. {f})\n", .{ reason, b.count, std.zig.fmtString(b.example) });
            }
        }
    }
};

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const individual = args.len > 1 and std.mem.eql(u8, args[1], "--individual");
    const rest = args[1 + @as(usize, @intFromBool(individual)) ..];
    if (rest.len > 1) return error.ExpectedBehaviorDirectory;
    const dir = try Dir.cwd().openDir(init.io, if (rest.len == 1) rest[0] else "upstream/test/behavior", .{ .iterate = true });
    defer dir.close(init.io);
    var paths: std.ArrayList([]const u8) = .empty;
    var walker = try dir.walk(init.gpa);
    defer walker.deinit();
    while (try walker.next(init.io)) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.basename, ".zig"))
            try paths.append(arena, try arena.dupe(u8, entry.path));
    }
    if (paths.items.len == 0) return error.NoZigFiles;
    std.mem.sort([]const u8, paths.items, {}, lessThan);
    var report: Report = .{ .individual = if (individual) .{} else null };
    for (paths.items) |path| try report.measure(arena, std.heap.smp_allocator, init.io, dir, path);
    var buf: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(init.io, &buf);
    try report.write(&stdout.interface);
    try stdout.interface.flush();
}

test "only linked nonempty roots contribute tests, even when discovery precedes rejection" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var report: Report = .{};
    // This test belongs to the dependency's inventory, not ok.zig's.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "dep.zig", .data = "pub fn f() u8 { return 1; } test {}" });
    const cases = [_]Session.Source{
        .{ .path = "lib.zig", .bytes = "const Nested = struct { test {} };" },
        .{ .path = "ok.zig", .bytes = "const dep = @import(\"dep.zig\"); test { if (dep.f() == 1) return error.Fail; }" },
        .{ .path = "blocked.zig", .bytes = "const other = @import(\"other\"); test {} test {}" },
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
}

test "individual retries keep file totals separate and exclude ambiguous selections" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var report: Report = .{ .individual = .{} };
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
    const individual = report.individual.?;
    try testing.expectEqual(1, individual.linked);
    try testing.expectEqual(3, individual.unisolated);
    try testing.expectEqual(1, individual.blocked);
    try testing.expectEqualStrings("mixed.zig: mixed.test.bad", individual.blockers.get("UnsupportedTest").?.example);
}

test "a failed retry preserves syntax; zero matches and extra dependency tests earn no credit" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "dep.zig", .data = "pub fn f() u8 { return 1; } test {}" });
    var session = Session.init(testing.allocator);
    defer session.deinit();
    const root: Root = .{
        .gpa = testing.allocator,
        .session = &session,
        .io = testing.io,
        .dir = tmp.dir,
        .path = "a.zig",
        .bytes =
        \\const dep = @import("dep.zig");
        \\test "bad" { @compileError("blocked"); }
        \\test "one" { if (dep.f() == 1) return error.Fail; }
        ,
    };
    var tree = try frontend.Ast.parse(root.gpa, root.bytes, .{ .language = .newest });
    defer tree.deinit(root.gpa);
    var arena = std.heap.ArenaAllocator.init(root.gpa);
    defer arena.deinit();
    var individual: Individual = .{};
    try individual.retry(arena.allocator(), root, tree, 2);
    try testing.expectEqual(1, individual.blocked);
    try testing.expectEqual(1, individual.unisolated);
    try testing.expectEqual(0, individual.linked);
    try testing.expectEqual(2, session.committed.?.tests.?.len);
    try testing.expectEqual(0, session.committed.?.files.parsed);
    try testing.expect(try root.link(2, "a.test.none") == .unisolated);
}
