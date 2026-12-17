//! Compile each behavior file as a separate test root. Never run the images.

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const frontend = @import("frontend");
const Session = @import("session");

// Session may reject a declaration or import before it reaches discovery.
// Count independently so those files' tests stay in the denominator.
fn inventory(gpa: Allocator, bytes: [:0]const u8) !?usize {
    var tree = try frontend.Ast.parse(gpa, bytes, .{ .language = .newest });
    defer tree.deinit(gpa);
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

const Report = struct {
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
        const name = Dir.path.basename(path);
        const bytes = try dir.readFileAllocOptions(io, path, gpa, .limited(1 << 28), .of(u8), 0);
        defer gpa.free(bytes);
        const count = try inventory(gpa, bytes);
        if (count == 0) {
            r.empty += 1;
            return;
        }
        if (count == null) r.unknown += 1;
        const n = count orelse 0;
        r.tests += n;

        var session = Session.init(gpa);
        defer session.deinit();
        _ = session.requestTests(name, &.{}) catch |err| return r.block(arena, path, n, err);
        var next = session.supply(bytes) catch |err| return r.block(arena, path, n, err);
        while (next) |dep| {
            const file = try Dir.path.join(gpa, &.{ Dir.path.dirname(path) orelse ".", dep });
            defer gpa.free(file);
            const source = try dir.readFileAllocOptions(io, file, gpa, .limited(1 << 28), .of(u8), 0);
            defer gpa.free(source);
            next = session.supply(source) catch |err| return r.block(arena, path, n, err);
        }
        session.generate() catch |err| return r.block(arena, path, n, err);
        const image = session.finish() catch |err| return r.block(arena, path, n, err);
        defer gpa.free(image);
        var roots: usize = 0;
        for (session.committed.?.tests.?) |t| roots += @intFromBool(t.file_index == 0);
        if (roots != count) return error.DiscoveryMismatch;
        r.compiled += 1;
        r.linked += n;
    }

    fn write(r: Report, out: *Io.Writer) !void {
        try out.print("Recursive .zig files as independent roots (compile + link only, no execution)\n" ++
            "{d} files: {d} without top-level tests (excluded)\n" ++
            "{d}/{d} attempted files compiled, {d} blocked ({d} with unknown test count)\n" ++
            "{d}/{d} discovered top-level tests in fully linked files\n", .{
            r.compiled + r.blocked + r.empty, r.empty, r.compiled, r.compiled + r.blocked, r.blocked, r.unknown, r.linked, r.tests,
        });
        if (r.blocked == 0) return;
        try out.writeAll("First blocker per file (tests count the whole file):\n");
        for (r.blockers.keys(), r.blockers.values(), 0..) |reason, b, i| {
            if (i == 10) return out.print("  {d} other blocker kinds omitted\n", .{r.blockers.count() - i});
            try out.print("  {s}: {d} files, {d} tests (e.g. {f})\n", .{ reason, b.files, b.tests, std.zig.fmtString(b.example) });
        }
    }
};

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len > 2) return error.ExpectedBehaviorDirectory;
    const dir = try Dir.cwd().openDir(init.io, if (args.len == 2) args[1] else "upstream/test/behavior", .{ .iterate = true });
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
    var report: Report = .{};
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
