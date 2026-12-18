//! Test roots in one main-module file. Sema decides which other namespaces to visit.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;

pub const Test = struct {
    name: []const u8,
    /// Offset of the generated function name, including any collision suffix.
    function_start: u32,
    decl: Zir.Inst.Index,
    /// Index in the snapshot's file table. ZIR indices are local to this file.
    file_index: u32,
    container: Zir.Inst.Index,

    pub fn isRoot(t: Test) bool {
        return t.file_index == 0 and t.container == .main_struct_inst;
    }
};

/// Call once per reached main-module file, with its normalized module-relative path.
/// The arena owns the names and result. Declaration indices refer only to this ZIR.
pub fn discoverFile(
    arena: Allocator,
    zir: *const Zir,
    file_index: usize,
    path: []const u8,
    filters: []const []const u8,
) Allocator.Error![]const Test {
    return discoverNamespace(arena, zir, file_index, path, .main_struct_inst, null, filters);
}

pub fn discoverNamespace(
    arena: Allocator,
    zir: *const Zir,
    file_index: usize,
    path: []const u8,
    container: Zir.Inst.Index,
    owner: ?[]const u8,
    filters: []const []const u8,
) Allocator.Error![]const Test {
    return discover(arena, zir, file_index, path, container, owner, filters, null);
}

pub fn discoverRoot(arena: Allocator, zir: *const Zir, path: []const u8, index: Zir.Inst.Index) ![]const Test {
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    if (std.mem.findScalar(Zir.Inst.Index, decls, index) == null) return error.TestNotFound;
    const tests = try discover(arena, zir, 0, path, .main_struct_inst, null, &.{}, index);
    if (tests.len == 0) return error.TestNotFound;
    return tests;
}

fn discover(
    arena: Allocator,
    zir: *const Zir,
    file_index: usize,
    path: []const u8,
    container: Zir.Inst.Index,
    owner: ?[]const u8,
    filters: []const []const u8,
    exact: ?Zir.Inst.Index,
) Allocator.Error![]const Test {
    var namespace = path[0 .. path.len - Io.Dir.path.extension(path).len];
    if (std.mem.findAny(u8, namespace, "/\\") != null) {
        const dotted = try arena.dupe(u8, namespace);
        for (dotted) |*byte| {
            if (byte.* == '/' or byte.* == '\\') byte.* = '.';
        }
        namespace = dotted;
    }
    if (owner) |name| namespace = try arena.print("{s}.{s}", .{ namespace, name });
    const decls = zir.typeDecls(container);
    // Explicit names win even when declared after a test. Reserve generated
    // names before filtering so changing filters cannot rename another test.
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (decls) |i| {
        const decl = zir.getDeclaration(i);
        switch (decl.kind) {
            .@"const", .@"var" => try seen.put(arena, zir.nullTerminatedString(decl.name), {}),
            else => {},
        }
    }

    const target = if (exact) |i| zir.getDeclaration(i) else null;
    // Renaming appends _0, then _1 and so on. Even indirect collisions
    // preserve the prefix before the first _0: z_0 can push z onto z_0_1.
    const prefix = if (target) |t| switch (t.kind) {
        .@"test", .decltest => blk: {
            const raw = zir.nullTerminatedString(t.name);
            break :blk raw[0 .. std.mem.find(u8, raw, "_0") orelse raw.len];
        },
        else => "",
    } else "";
    var selected: std.ArrayList(Test) = .empty;
    var unnamed: usize = 0;
    for (decls) |i| {
        const decl = zir.getDeclaration(i);
        var name = switch (decl.kind) {
            .unnamed_test => blk: {
                const n = unnamed;
                unnamed += 1;
                if (exact != null and exact != i) continue;
                break :blk try arena.print("{s}.test_{d}", .{ namespace, n });
            },
            .@"test", .decltest => |kind| blk: {
                const raw = zir.nullTerminatedString(decl.name);
                if (target) |t| {
                    if (kind != t.kind or !std.mem.startsWith(u8, raw, prefix)) continue;
                }
                break :blk try arena.print("{s}.{s}.{s}", .{ namespace, @tagName(kind), raw });
            },
            else => continue,
        };
        var suffix: usize = 0;
        while ((try seen.getOrPut(arena, name[namespace.len + 1 ..])).found_existing) : (suffix += 1) {
            name = try arena.print("{s}_{d}", .{ name, suffix });
        }
        if (exact != null and exact != i) continue;
        if (decl.kind != .unnamed_test and filters.len != 0) {
            for (filters) |filter| {
                if (std.mem.find(u8, name, filter) != null) break;
            } else continue;
        }
        try selected.append(arena, .{ .name = name, .function_start = @intCast(namespace.len + 1), .decl = i, .file_index = @intCast(file_index), .container = container });
        if (exact != null) break;
    }
    return selected.items;
}

pub const Report = struct {
    tests: []const Test,
    completed: usize,
    failed: usize,
    skipped: usize,

    pub fn init(tests: []const Test) Report {
        return .{ .tests = tests, .completed = 0, .failed = 0, .skipped = 0 };
    }

    pub fn next(r: Report, out: *Io.Writer) !bool {
        if (r.completed == r.tests.len) return false;
        try out.print("{d}/{d} {s}...", .{ r.completed + 1, r.tests.len, r.tests[r.completed].name });
        return true;
    }

    pub fn accept(r: *Report, out: *Io.Writer, status: u8) !void {
        if (r.completed == r.tests.len) return error.InvalidTestResults;
        const label: []const u8 = switch (status) {
            0 => "OK",
            1 => blk: {
                r.failed += 1;
                break :blk "FAIL";
            },
            2 => blk: {
                r.skipped += 1;
                break :blk "SKIP";
            },
            else => return error.InvalidTestResults,
        };
        r.completed += 1;
        try out.print("{s}\n", .{label});
    }

    pub fn finish(r: Report, out: *Io.Writer, exit_code: u8) !void {
        if (r.completed != r.tests.len or exit_code != @intFromBool(r.failed != 0)) return error.InvalidTestResults;
        if (r.failed == 0 and r.skipped == 0) {
            try out.print("All {d} tests passed.\n", .{r.completed});
        } else {
            try out.print("{d} passed; {d} skipped; {d} failed.\n", .{ r.completed - r.failed - r.skipped, r.skipped, r.failed });
        }
    }
};

fn report(out: *Io.Writer, tests: []const Test, statuses: []const u8, exit_code: u8) !void {
    var r: Report = .init(tests);
    for (statuses) |status| {
        _ = try r.next(out);
        try r.accept(out, status);
    }
    try r.finish(out, exit_code);
}

fn topLevel(name: []const u8, decl: Zir.Inst.Index, file: u32) Test {
    const start = std.mem.find(u8, name, ".test") orelse std.mem.find(u8, name, ".decltest");
    return .{ .name = name, .function_start = if (start) |i| @intCast(i + 1) else 0, .decl = decl, .file_index = file, .container = .main_struct_inst };
}

test "all passing includes an empty selection" {
    const tests = [_]Test{topLevel("t", .main_struct_inst, 0)};
    var buf: [128]u8 = undefined;
    var out = Io.Writer.fixed(&buf);
    try report(&out, &.{}, "", 0);
    try report(&out, &tests, "\x00", 0);
    try testing.expectEqualStrings("All 0 tests passed.\n1/1 t...OK\nAll 1 tests passed.\n", out.buffered());
}

test "a failure follows the test's own stderr" {
    const tests = [_]Test{topLevel("t", .main_struct_inst, 0)};
    var buf: [128]u8 = undefined;
    var out = Io.Writer.fixed(&buf);
    var r: Report = .init(&tests);
    try testing.expect(try r.next(&out));
    try out.writeAll("detail\n");
    try r.accept(&out, 1);
    try testing.expect(!try r.next(&out));
    try r.finish(&out, 1);
    try testing.expectEqualStrings("1/1 t...detail\nFAIL\n0 passed; 0 skipped; 1 failed.\n", out.buffered());
}

test "only a complete report consistent with the exit code is valid" {
    const tests: [2]Test = @splat(topLevel("t", .main_struct_inst, 0));
    var out = Io.Writer.Discarding.init(&.{});
    try report(&out.writer, &tests, "\x00\x02", 0);
    try report(&out.writer, &tests, "\x01\x00", 1);
    try testing.expectError(error.InvalidTestResults, report(&out.writer, &tests, "\x00\x02", 1));
    try testing.expectError(error.InvalidTestResults, report(&out.writer, &tests, "\x01\x00", 0));
    for ([_][]const u8{ "", "\x00", "\x00\x00\x00", "\x00\x03" }) |bytes| {
        try testing.expectError(error.InvalidTestResults, report(&out.writer, &tests, bytes, 0));
    }
}

test "Zig 0.17.1 Debug names, source order and --test-filter selection" {
    const source =
        \\test "zebra" {}
        \\test {}
        \\const Item = struct { test "nested" {} };
        \\test Item {}
        \\test "a\x20b" {}
        \\test {}
        \\const test_0 = 0;
        \\const test_0_0 = 1;
        \\const @"test.zebra" = 2;
        \\test "zebra_0" {}
    ;
    const gpa = testing.allocator;
    var tree = try frontend.Ast.parse(gpa, source, .{ .language = .newest });
    defer tree.deinit(gpa);
    var zir = try frontend.AstGen.generate(gpa, tree);
    defer zir.deinit(gpa);
    try testing.expect(!zir.hasCompileErrors());
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    const expected = [_]Test{
        topLevel("sample.test.zebra_0", decls[0], 0),
        topLevel("sample.test_0_0_1", decls[1], 0),
        topLevel("sample.decltest.Item", decls[3], 0),
        topLevel("sample.test.a b", decls[4], 0),
        topLevel("sample.test_1", decls[5], 0),
        topLevel("sample.test.zebra_0_0", decls[9], 0),
    };
    for (expected) |item| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const exact = try discoverRoot(arena.allocator(), &zir, "sample.zig", item.decl);
        try testing.expectEqualDeep(@as([]const Test, &.{item}), exact);
    }
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    for ([_]Zir.Inst.Index{ decls[2], .main_struct_inst }) |invalid| {
        try testing.expectError(error.TestNotFound, discoverRoot(scratch.allocator(), &zir, "sample.zig", invalid));
    }
    const Case = struct { filters: []const []const u8, indices: []const usize };
    for ([_]Case{
        .{ .filters = &.{}, .indices = &.{ 0, 1, 2, 3, 4, 5 } },
        .{ .filters = &.{"ZEBRA"}, .indices = &.{ 1, 4 } },
        .{ .filters = &.{"zebra_0_0"}, .indices = &.{ 1, 4, 5 } },
        .{ .filters = &.{ "decltest", "sample.test.z" }, .indices = &.{ 0, 1, 2, 4, 5 } },
        .{ .filters = &.{""}, .indices = &.{ 0, 1, 2, 3, 4, 5 } },
    }) |case| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const actual = try discoverFile(arena.allocator(), &zir, 0, "sample.zig", case.filters);
        try testing.expectEqual(case.indices.len, actual.len);
        for (actual, case.indices) |item, index| {
            try testing.expectEqualStrings(expected[index].name, item.name);
            try testing.expectEqual(expected[index].decl, item.decl);
            try testing.expectEqual(0, item.file_index);
        }
    }
}

test "exact selection accounts for collisions caused by another renamed test" {
    const source =
        \\const @"test.z" = 0;
        \\test "z_0" {}
        \\test "z" {}
        \\test "z_0_1" {}
    ;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tree = try frontend.Ast.parse(a, source, .{ .language = .newest });
    const zir = try frontend.AstGen.generate(a, tree);
    try testing.expect(!zir.hasCompileErrors());
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    const exact = try discoverRoot(a, &zir, "chain.zig", decls[3]);
    try testing.expectEqualStrings("chain.test.z_0_1_0", exact[0].name);
}

test "reached files filter on dotted paths and keep their own ZIR indices" {
    const source =
        \\const @"two words" = 1;
        \\test @"two words" {}
        \\test "two\x20words" {}
        \\test {}
    ;
    const gpa = testing.allocator;
    var tree = try frontend.Ast.parse(gpa, source, .{ .language = .newest });
    defer tree.deinit(gpa);
    var zir = try frontend.AstGen.generate(gpa, tree);
    defer zir.deinit(gpa);
    try testing.expect(!zir.hasCompileErrors());
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const filters = &.{ "sub.a.b.decltest.two words", "root.test.two words" };
    const root = try discoverFile(arena.allocator(), &zir, 0, "root.zig", filters);
    const dep = try discoverFile(arena.allocator(), &zir, 3, "sub/a.b.zig", filters);
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    try testing.expectEqualDeep(@as([]const Test, &.{
        topLevel("root.test.two words", decls[2], 0),
        topLevel("root.test_0", decls[3], 0),
    }), root);
    try testing.expectEqualDeep(@as([]const Test, &.{
        topLevel("sub.a.b.decltest.two words", decls[1], 3),
        topLevel("sub.a.b.test_0", decls[3], 3),
    }), dep);
}
