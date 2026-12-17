//! Test roots in one main-module file. Sema decides which other namespaces to visit.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;

pub const Test = struct {
    name: []const u8,
    decl: Zir.Inst.Index,
};

/// Pass successfully lowered Zig ZIR and the file's fully qualified namespace.
/// The arena owns the result, names and scratch space, including on failure.
/// Declaration indices refer only to this ZIR snapshot.
pub fn discover(
    arena: Allocator,
    zir: *const Zir,
    namespace: []const u8,
    filters: []const []const u8,
) Allocator.Error![]const Test {
    const decls = zir.getStructDecl(.main_struct_inst).decls;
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

    var selected: std.ArrayList(Test) = .empty;
    var unnamed: usize = 0;
    for (decls) |i| {
        const decl = zir.getDeclaration(i);
        var name = switch (decl.kind) {
            .unnamed_test => blk: {
                const n = unnamed;
                unnamed += 1;
                break :blk try arena.print("{s}.test_{d}", .{ namespace, n });
            },
            .@"test", .decltest => |kind| try arena.print("{s}.{s}.{s}", .{
                namespace, @tagName(kind), zir.nullTerminatedString(decl.name),
            }),
            else => continue,
        };
        var suffix: usize = 0;
        while ((try seen.getOrPut(arena, name[namespace.len + 1 ..])).found_existing) : (suffix += 1) {
            name = try arena.print("{s}_{d}", .{ name, suffix });
        }
        if (decl.kind != .unnamed_test and filters.len != 0) {
            for (filters) |filter| {
                if (std.mem.find(u8, name, filter) != null) break;
            } else continue;
        }
        try selected.append(arena, .{ .name = name, .decl = i });
    }
    return selected.items;
}

pub fn report(out: *Io.Writer, tests: []const Test, statuses: []const u8) !bool {
    if (statuses.len != tests.len) return error.InvalidTestResults;
    var failed: usize = 0;
    var skipped: usize = 0;
    for (tests, statuses, 1..) |t, status, i| {
        const label: []const u8 = switch (status) {
            0 => "OK",
            1 => blk: {
                failed += 1;
                break :blk "FAIL";
            },
            2 => blk: {
                skipped += 1;
                break :blk "SKIP";
            },
            else => return error.InvalidTestResults,
        };
        try out.print("{d}/{d} {s}...{s}\n", .{ i, tests.len, t.name, label });
    }
    if (failed == 0 and skipped == 0) {
        try out.print("All {d} tests passed.\n", .{tests.len});
    } else {
        try out.print("{d} passed; {d} skipped; {d} failed.\n", .{ tests.len - failed - skipped, skipped, failed });
    }
    return failed == 0;
}

test "all passing includes an empty selection" {
    const tests = [_]Test{.{ .name = "t", .decl = .main_struct_inst }};
    var buf: [128]u8 = undefined;
    var out = Io.Writer.fixed(&buf);
    try testing.expect(try report(&out, &.{}, ""));
    try testing.expect(try report(&out, &tests, "\x00"));
    try testing.expectEqualStrings("All 0 tests passed.\n1/1 t...OK\nAll 1 tests passed.\n", out.buffered());
}

test "only a complete report without failures succeeds" {
    const tests: [2]Test = @splat(.{ .name = "t", .decl = .main_struct_inst });
    var out = Io.Writer.Discarding.init(&.{});
    try testing.expect(try report(&out.writer, &tests, "\x00\x02"));
    try testing.expect(!try report(&out.writer, &tests, "\x01\x00"));
    for ([_][]const u8{ "", "\x00", "\x00\x00\x00", "\x00\x03" }) |bytes| {
        try testing.expectError(error.InvalidTestResults, report(&out.writer, &tests, bytes));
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
    ;
    const gpa = testing.allocator;
    var tree = try frontend.Ast.parse(gpa, source, .{ .language = .newest });
    defer tree.deinit(gpa);
    var zir = try frontend.AstGen.generate(gpa, tree);
    defer zir.deinit(gpa);
    try testing.expect(!zir.hasCompileErrors());
    const decls = zir.getStructDecl(.main_struct_inst).decls;
    const expected = [_]Test{
        .{ .name = "sample.test.zebra_0", .decl = decls[0] },
        .{ .name = "sample.test_0_0_1", .decl = decls[1] },
        .{ .name = "sample.decltest.Item", .decl = decls[3] },
        .{ .name = "sample.test.a b", .decl = decls[4] },
        .{ .name = "sample.test_1", .decl = decls[5] },
    };
    const Case = struct { filters: []const []const u8, indices: []const usize };
    for ([_]Case{
        .{ .filters = &.{}, .indices = &.{ 0, 1, 2, 3, 4 } },
        .{ .filters = &.{"ZEBRA"}, .indices = &.{ 1, 4 } },
        .{ .filters = &.{ "decltest", "sample.test.z" }, .indices = &.{ 0, 1, 2, 4 } },
        .{ .filters = &.{"sample."}, .indices = &.{ 0, 1, 2, 3, 4 } },
    }) |case| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const actual = try discover(arena.allocator(), &zir, "sample", case.filters);
        try testing.expectEqual(case.indices.len, actual.len);
        for (actual, case.indices) |item, index| {
            try testing.expectEqualStrings(expected[index].name, item.name);
            try testing.expectEqual(expected[index].decl, item.decl);
        }
    }
}
