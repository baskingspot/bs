const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const Session = @import("Session.zig");

test "a redirected alias diagnoses the failing segment after library demand and rollback" {
    const root =
        \\const lib = @import("std");
        \\fn wrap(x: u8) u8 { return x; }
        \\export fn answer() u8 {
        \\    return wrap(lib.api.pick());
        \\}
    ;
    const left = "pub const api = @import(\"a.zig\");";
    const right = "pub const api = @import(\"b.zig\");";
    const good = "pub fn pick() u8 { return 7; }";
    var s = Session.init(gpa);
    defer s.deinit();
    const initial = try s.compileFiles(&.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "std:std.zig", .bytes = left },
        .{ .path = "std:a.zig", .bytes = good },
    }, "answer");
    defer gpa.free(initial);
    for ([_]struct { [:0]const u8, [:0]const u8, anyerror, []const u8 }{
        .{ right, "fn pick() u8 { return 8; }", error.PrivateFunction, "root.zig:4:25: error: 'pick' is not marked 'pub'\n" },
        .{ right, "", error.UnknownFunction, "root.zig:4:25: error: unknown function 'pick'\n" },
        .{ "", "", error.UnknownNamespace, "root.zig:4:21: error: unknown namespace 'api'\n" },
        .{ "pub const api = 42;", "", error.ExpectedNamespace, "root.zig:4:21: error: expected namespace, found 'api'\n" },
        .{ "pub const api = @import(\"b.zig\").other;", "", error.UnknownNamespace, "std\\x3astd.zig:1:34: error: unknown namespace 'other'\n" },
    }) |case| {
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        for ([_]*Session{ &s, &fresh }) |session| {
            _ = try session.request("root.zig", "answer");
            try testing.expectEqual(null, session.diagnostic);
            try testing.expectEqualStrings("std:std.zig", (try session.supply(root)).?);
            if (std.mem.find(u8, case[0], "b.zig") != null) {
                try testing.expectEqualStrings("std:b.zig", (try session.supply(case[0])).?);
                try testing.expectEqual(null, session.diagnostic);
                try testing.expectError(case[2], session.supply(case[1]));
            } else try testing.expectError(case[2], session.supply(case[0]));
            const d = session.diagnostic orelse return error.ExpectedDiagnostic;
            var buf: [128]u8 = undefined;
            var w = std.Io.Writer.fixed(&buf);
            try d.write(&w);
            try testing.expectEqualStrings(case[3], w.buffered());
            const source = if (std.mem.eql(u8, d.file, "root.zig")) root else case[0];
            try testing.expectEqualStrings(d.reason.lookup.name, source[d.span.start..d.span.end]);
        }
    }
    s.cancel();
    try testing.expectEqual(null, s.diagnostic);
    const restored = try s.compileFiles(&.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "std:std.zig", .bytes = left },
        .{ .path = "std:a.zig", .bytes = good },
    }, "answer");
    defer gpa.free(restored);
    try testing.expectEqualSlices(u8, initial, restored);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "lookup points at the source spelling in tests, field reads and namespace probes" {
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, anyerror, []const u8 }{
        .{ "const lib = @import(\"root.zig\"); test { if (lib.@\"not here\"() != 1) return error.Bad; }", error.UnknownFunction, "@\"not here\"" },
        .{ "const lib = @import(\"root.zig\"); export fn f() u8 { return lib(); }", error.ExpectedFunction, "lib" },
        .{ "const X = struct {}; export fn f() u8 { return X.missing; }", error.MissingMember, "missing" },
        .{ "const X = 1; export fn f() u8 { return X.y; }", error.ExpectedNamespace, "X" },
        .{ "const X = 1; export fn f() u8 { return if (@hasDecl(X, \"y\")) 1 else 0; }", error.ExpectedNamespace, "X" },
    }) |case| {
        _ = try s.requestTests("root.zig", &.{});
        try testing.expectError(case[1], s.supply(case[0]));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings(case[2], d.reason.lookup.name);
        try testing.expectEqual(std.mem.findLast(u8, case[0], case[2]).?, d.span.main);
    }
}

test "canonical requests collapse aliases and cycles without admitting package escapes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnsupportedImport, s.request("sub/app.zig", "answer"));
    const root =
        \\const a = @import("./sub//lib.zig");
        \\const b = @import("sub/x/../lib.zig");
        \\export fn answer() u8 { return a.leaf() + b.leaf(); }
    ;
    for ([_][:0]const u8{ "../../outside.zig", "/abs.zig", "std:std.zig", "unknown" }) |bad| {
        _ = try s.request("app.zig", "answer");
        try testing.expectEqualStrings("sub/lib.zig", (try s.supply(root)).?);
        const src = try gpa.printSentinel("const bad = @import(\"{s}\");", .{bad}, 0);
        defer gpa.free(src);
        try testing.expectError(error.UnsupportedImport, s.supply(src));
    }
    _ = try s.request("app.zig", "answer");
    try testing.expectEqualStrings("sub/lib.zig", (try s.supply(root)).?);
    try testing.expectEqual(null, try s.supply(
        \\const app = @import("../app.zig");
        \\const builtin = @import("builtin");
        \\pub fn leaf() u8 { return 7; }
    ));
}

test "rebinding an imported call to builtin cannot reuse the old implementation" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body = "export fn answer() u8 { return lib.leaf(); }";
    const image = try s.compileFiles(&.{
        .{ .path = "root.zig", .bytes = "const lib = @import(\"builtin.zig\");" ++ body },
        .{ .path = "builtin.zig", .bytes = "pub fn leaf() u8 { return 7; }" },
    }, "answer");
    defer gpa.free(image);
    try testing.expectError(error.UnsupportedImport, s.compile("const lib = @import(\"builtin\");" ++ body, "answer"));
}

test "backend guards read the builtin namespace through aliases, never its spelling" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn answer() u8 {
        \\    if (.stage2_llvm == @import("builtin").zig_backend or platform.zig_backend != .stage2_x86_64) return bad();
        \\    return 42;
        \\}
        \\fn bad() u8 { return 256; }
    ;
    const direct = "const platform = @import(\"builtin\");\n" ++ body;
    const alias = "const platform = info; const info = @import(\"builtin\");\n" ++ body;
    const initial = try s.compile(direct, "answer");
    defer gpa.free(initial);
    try testing.expectEqual(1, s.committed.?.units.count());
    const redirected = try s.compile(alias, "answer");
    defer gpa.free(redirected);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectEqualSlices(u8, initial, redirected);
    try testing.expectError(error.MissingMember, s.begin("const platform = struct {};\n" ++ body, "answer"));
    try testing.expectError(error.InvalidBackendMember, s.begin("export fn answer() u8 { return if (@import(\"builtin\").zig_backend == .missing) 1 else 0; }", "answer"));
    const restored = try s.compile(direct, "answer");
    defer gpa.free(restored);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectEqualSlices(u8, initial, restored);
}

test "reused nested calls track a sibling, a redirect and edits after the old files are released" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body = "pub fn pick() u8 { return lib.leaf(); }";
    const sibling = "const lib = @import(\"leaf.zig\");" ++ body;
    const parent = "const lib = @import(\".././leaf.zig\");" ++ body;
    const one = "pub fn leaf() u8 { return 1; }";
    const two = "pub fn leaf() u8 { return 2; }";
    const edits = [_]struct { [:0]const u8, []const u8, [:0]const u8 }{
        .{ sibling, "sub/leaf.zig", one },
        .{ sibling, "sub/leaf.zig", two },
        .{ parent, "leaf.zig", one },
        .{ parent, "leaf.zig", two },
        .{ sibling, "sub/leaf.zig", one },
    };
    for (edits, 0..) |edit, i| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes =
            \\const sub = @import("./sub/lib.zig");
            \\export fn answer() u8 { return sub.pick(); }
            },
            .{ .path = "sub/lib.zig", .bytes = edit[0] },
            .{ .path = edit[1], .bytes = edit[2] },
        };
        const image = try s.compileFiles(&files, "answer");
        defer gpa.free(image);
        if (i != 0) try testing.expectEqual(2, s.committed.?.reused);
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        const clean = try fresh.compileFiles(&files, "answer");
        defer gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
    }
}

test "test discovery follows selected callers and replays nested calls in namespace order" {
    const sources = std.StaticStringMap([:0]const u8).initComptime(.{
        .{
            "root.zig",
            \\const inner = @import("inner.zig");
            \\const outer = @import("sub/outer.zig");
            \\const other = @import("other.zig");
            \\const dead = @import("dead.zig");
            \\pub fn base() u8 { return 1; }
            \\test "keep" { if (outer.id(inner.one()) != 1) return error.Bad; }
            \\test "other" { if (other.one() != 1) return error.Bad; }
        },
        .{
            "sub/outer.zig",
            \\const app = @import("../root.zig");
            \\pub fn id(x: u8) u8 { return x; }
            \\test "keep" { if (app.base() != 1) return error.Bad; }
        },
        .{
            "inner.zig",
            \\const leaf = @import("sub/leaf.zig");
            \\pub fn one() u8 { return leaf.one(); }
            \\test "keep" {}
        },
        .{ "sub/leaf.zig", "pub fn one() u8 { return 1; } test \"keep\" {}" },
        .{
            "other.zig",
            \\const inner = @import("inner.zig");
            \\pub fn one() u8 { return 1; }
            \\test "keep" { if (inner.one() != 1) return error.Bad; }
        },
        .{ "dead.zig", "export fn bad() u8 { @compileError(\"unused\"); } test \"keep\" { @compileError(\"unused\"); }" },
    });
    const all = &.{ "root.test.keep", "root.test.other", "other.test.keep", "sub.outer.test.keep", "inner.test.keep", "sub.leaf.test.keep" };
    const keep = &.{ "root.test.keep", "sub.outer.test.keep", "inner.test.keep", "sub.leaf.test.keep" };
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { []const []const u8, []const []const u8, usize }{
        .{ &.{}, all, 0 },
        .{ &.{}, all, 11 },
        // The three imported tests keep their identities when their slots move.
        .{ &.{"keep"}, keep, 8 },
        .{ &.{"keep"}, keep, 8 },
        .{ &.{"sub.leaf"}, &.{}, 0 },
    }) |case| {
        var path: ?[]const u8 = try s.requestTests("root.zig", case[0]);
        while (path) |name| path = try s.supply(sources.get(name).?);
        try s.generate();
        gpa.free(try s.finish());
        const tests = s.committed.?.tests.?;
        try testing.expectEqual(case[1].len, tests.len);
        for (case[1], tests) |expected, actual| try testing.expectEqualStrings(expected, actual.name);
        try testing.expectEqual(case[2], s.committed.?.reused);
    }
}

test "library demand suspends one declaration and rebinds aliases after cancellation and redirects" {
    const root =
        \\const lib = @import("std");
        \\const local = @import("std.zig");
        \\const get = lib.api.pick;
        \\export fn first() u8 { return local.pick(); }
        \\export fn answer() u16 { return get(); }
    ;
    const local = "pub fn pick() u8 { return 17; }";
    const left = "pub const api = @import(\"lib/a.zig\"); const unused = @import(\"no.zig\");";
    const right = "pub const api = @import(\"b.zig\");";
    const narrow = "pub fn pick() u8 { return 42; }";
    const wide = "pub fn pick() u16 { return 999; }";
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, []const u8, [:0]const u8, usize }{
        .{ left, "std:lib/a.zig", narrow, 0 },
        .{ right, "std:b.zig", narrow, 3 },
        .{ right, "std:b.zig", wide, 2 },
        .{ right, "std:b.zig", wide, 4 },
        .{ left, "std:lib/a.zig", narrow, 2 },
    }) |edit| {
        const sources = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "std.zig", .bytes = local },
            .{ .path = "std:std.zig", .bytes = edit[0] },
            .{ .path = edit[1], .bytes = edit[2] },
        };
        try testing.expectError(error.MissingFile, s.beginFiles(sources[0..3], "answer"));
        _ = try s.request("root.zig", "answer");
        try testing.expectEqualStrings("std.zig", (try s.supply(root)).?);
        try testing.expectEqualStrings("std:std.zig", (try s.supply(local)).?);
        try testing.expectEqualStrings(edit[1], (try s.supply(edit[0])).?);
        try testing.expectError(error.Pending, s.finish());
        try testing.expectEqual(null, try s.next(gpa));
        s.cancel();
        const image = try s.compileFiles(&sources, "answer");
        defer gpa.free(image);
        try testing.expectEqual(edit[3], s.committed.?.reused);
        try testing.expectEqual(4, s.committed.?.files.by_path.count());
        try testing.expectEqualStrings(edit[1], s.committed.?.files.by_path.keys()[3]);
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        const clean = try fresh.compileFiles(&sources, "answer");
        defer gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
    }
    _ = try s.request("root.zig", "answer");
    _ = try s.supply(root);
    _ = try s.supply(local);
    try testing.expectError(error.PrivateFunction, s.supply("const api = @import(\"lib/a.zig\");"));
    const unused = "const lib = @import(\"std\"); export fn answer() u8 { return 17; }";
    gpa.free(try s.compile(unused, "answer"));
    try testing.expectEqual(1, s.committed.?.files.by_path.count());
}

test "test discovery visits intermediate aliases in the project and excludes library tests" {
    const sources = std.StaticStringMap([:0]const u8).initComptime(.{
        .{
            "root.zig",
            \\const choose = @import("facade.zig").api.choose;
            \\test "first" { if (choose() != 7) return error.Bad; }
            \\test "second" { try @import("std").testing.expect(choose() == 7); }
        },
        .{ "facade.zig", "pub const api = @import(\"leaf.zig\"); test \"middle\" {}" },
        .{ "leaf.zig", "pub fn choose() u8 { return 7; } test \"last\" {}" },
        .{ "std:std.zig", "pub const testing = @import(\"testing.zig\"); test { @compileError(\"library\"); }" },
        .{ "std:testing.zig", "pub fn expect(ok: bool) !void { if (!ok) return error.Bad; } test \"never\" {}" },
    });
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]usize{ 0, 6 }) |expected_reuse| {
        var requested: ?[]const u8 = try s.requestTests("root.zig", &.{});
        while (requested) |path| requested = try s.supply(sources.get(path).?);
        try s.generate();
        gpa.free(try s.finish());
        const tests = s.committed.?.tests.?;
        try testing.expectEqual(4, tests.len);
        for ([_][]const u8{ "root.test.first", "root.test.second", "facade.test.middle", "leaf.test.last" }, tests) |name, t| {
            try testing.expectEqualStrings(name, t.name);
        }
        try testing.expectEqual(expected_reuse, s.committed.?.reused);
    }
}
