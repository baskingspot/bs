const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "target namespace replay follows the selected import across edits and ABI changes" {
    const router =
        \\const b = @import("builtin");
        \\const arch = b.cpu.arch;
        \\const abi = b.abi;
        \\const bits = switch (arch) {
        \\    .x86_64 => switch (abi) {
        \\        .gnux32, .muslx32, .x32 => @import("missing.zig"),
        \\        .gnu => @import("gnu.zig"),
        \\        else => @import("other.zig"),
        \\    },
        \\    else => @compileError("wrong arch"),
        \\};
        \\const api = if (arch.isThumb()) @import("thumb.zig") else bits;
        \\pub const run = api.run;
    ;
    const original = "pub fn run() u8 { return 17; }";
    const edited = "pub fn run() u8 { return 31; }";
    const unrelated = router ++ "\nconst unrelated = 5;";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]struct { std.Target.Abi, [:0]const u8, [:0]const u8, u8, usize }{
        .{ .musl, router, original, 17, 0 },
        .{ .musl, unrelated, original, 17, 2 },
        .{ .musl, unrelated, edited, 31, 1 },
        .{ .gnu, unrelated, edited, 42, 0 },
        .{ .musl, unrelated, edited, 31, 0 },
    }) |edit| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = "export fn answer() u8 { return @import(\"std\").run(); }" },
            .{ .path = "std:std.zig", .bytes = edit[1] },
            .{ .path = "std:gnu.zig", .bytes = "pub fn run() u8 { return 42; }" },
            .{ .path = "std:other.zig", .bytes = edit[2] },
        };
        s.abi = edit[0];
        const image = try s.compileFiles(&files, "answer");
        defer s.gpa.free(image);
        try testing.expectEqual(edit[4], s.committed.?.reused);
        try testing.expectEqual(3, s.committed.?.files.by_path.count());
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        fresh.abi = edit[0];
        try fresh.beginFiles(&files, "answer");
        try tests.checkScalarRevision(&fresh, image, edit[3], if (edit[0] == .gnu) "std:gnu.zig:run" else "std:other.zig:run");
    }
}

test "a target predicate cannot survive replacing its receiver with a user namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller = "export fn answer() u8 { return if (arch.isThumb()) 19 else 3; }";
    try tests.checkSource(&s, "const arch = @import(\"builtin\").cpu.arch;" ++ caller, "answer", 3);
    try tests.checkSource(&s, "const arch = struct { pub fn isThumb() bool { return true; } };" ++ caller, "answer", 19);
}

test "hasDecl uses the selected struct rather than the enclosing switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = switch (@import("builtin").cpu.arch) {
        \\    .x86_64 => struct { pub const item = 7; },
        \\    else => struct {},
        \\};
        \\export fn answer() u8 { return if (@hasDecl(Box, "item")) 23 else 5; }
    , "answer", 23);
}

test "static calls follow re-exports, private siblings and edits without resolving fields" {
    const caller = "export fn answer() u8 { return @import(\"api.zig\").Hash.mix(6); }";
    const api = "pub const Hash = @import(\"lib.zig\").";
    const first = "pub const A = struct { comptime {} pub fn mix(v: u8) u8 { return step(v); } fn step(v: u8) u8 { return v * ";
    const second = "pub const B = struct { x: @compileError(\"unused field\"), pub fn mix(v: u8) u8 { return v + 5; } };";
    const original = first ++ "7; } };" ++ second;
    const edited = first ++ "4; } };" ++ second;
    const failing = first ++ "4; }\ncomptime { @compileError(\"bad mix\"); } };" ++ second;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]struct { [:0]const u8, [:0]const u8, error{ PrivateFunction, ComptimeError }!u8, usize }{
        .{ api ++ "A;", original, 42, 0 },
        .{ api ++ "A;", edited, 24, 2 },
        .{ api ++ "A;", failing, error.ComptimeError, 0 },
        .{ api ++ "A;", edited, 24, 3 },
        .{ api ++ "A;", "pub const A = struct { fn mix(v: u8) u8 { return v; } };", error.PrivateFunction, 0 },
        .{ api ++ "A;", edited, 24, 3 },
        .{ api ++ "B;", failing, 11, 1 },
    }) |edit| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "api.zig", .bytes = edit[0] },
            .{ .path = "lib.zig", .bytes = edit[1] },
        };
        const expected = edit[2] catch |err| {
            try testing.expectError(err, s.beginFiles(&files, "answer"));
            switch (err) {
                error.PrivateFunction => try testing.expectEqualStrings("mix", s.diagnostic.?.reason.lookup.name),
                error.ComptimeError => {
                    try testing.expectEqualStrings("lib.zig", s.diagnostic.?.file);
                    try testing.expectEqual(2, s.diagnostic.?.location.line);
                    try testing.expectEqualStrings("bad mix", s.diagnostic.?.reason.lowering);
                },
            }
            continue;
        };
        try tests.checkFiles(&s, &files, "answer", expected);
        try testing.expectEqual(null, s.diagnostic);
        try testing.expectEqual(edit[3], s.committed.?.reused);
    }
}

test "local method lookup cannot skip the container's comptime effects" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.UnsupportedDeclaration, s.begin(
        \\export fn answer() u8 {
        \\    const Local = struct {
        \\        fn run() u8 { return 42; }
        \\        comptime { @compileError("local check"); }
        \\    };
        \\    return Local.run();
        \\}
    , "answer"));
}

test "import equality follows the resolved file across alias edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_][:0]const u8{
        "pub const target = @import(\"a.zig\");",
        "pub const target = @import(\"b.zig\");",
    }, [_]u8{ 19, 3 }) |router, expected| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes =
            \\const chosen = @import("router.zig").target;
            \\export fn answer() u8 {
            \\    if (@import("a.zig") != @import("./a.zig")) return 0;
            \\    return if (chosen == @import("a.zig")) 19 else 3;
            \\}
            },
            .{ .path = "router.zig", .bytes = router },
            .{ .path = "a.zig", .bytes = "" },
            .{ .path = "b.zig", .bytes = "" },
        };
        try tests.checkFiles(&s, &files, "answer", expected);
    }
}

test "@hasDecl on a direct import reaches only the selected namespace" {
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\export fn answer() u8 {
        \\    return if (@hasDecl(@import("api.zig"), "Box"))
        \\        if (@hasDecl(@import("api.zig").Box, "pick")) 19 else 3
        \\    else @import("dead.zig").run();
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const Box = struct { pub fn pick() void { @compileError(\"unused\"); } };" },
        .{ .path = "dead.zig", .bytes = "comptime { @compileError(\"unselected\"); }" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compileFiles(&files, "answer");
    defer s.gpa.free(image);
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try fresh.beginFiles(&files, "answer");
    try tests.checkScalarRevision(&fresh, image, 19, null);
}

test "@hasDecl rebinds the namespace and reuses only unchanged answers" {
    const caller =
        \\const chosen = @import("router.zig").target;
        \\export fn answer() u8 {
        \\    const alias = chosen;
        \\    return if (@hasDecl(alias, "flag")) 42 else 7;
        \\}
    ;
    const a = "pub const target = @import(\"a.zig\");";
    const b = "pub const target = @import(\"b.zig\");";
    const present = "pub const flag = @compileError(\"not demanded\");";
    const hidden = "const flag = 1;";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]struct { router: [:0]const u8, lib: [:0]const u8, answer: ?u8, reused: usize }{
        .{ .router = a, .lib = "", .answer = 7, .reused = 0 },
        .{ .router = a, .lib = hidden, .answer = 7, .reused = 1 },
        .{ .router = a, .lib = present, .answer = 42, .reused = 0 },
        .{ .router = b, .lib = present, .answer = 42, .reused = 1 },
        .{ .router = b, .lib = "", .answer = 7, .reused = 0 },
        .{ .router = "const target = @import(\"a.zig\");", .lib = present, .answer = null, .reused = 0 },
        .{ .router = b, .lib = "", .answer = 7, .reused = 1 },
        .{ .router = a, .lib = present, .answer = 42, .reused = 0 },
    }) |edit| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "router.zig", .bytes = edit.router },
            .{ .path = if (std.mem.eql(u8, edit.router, b)) "b.zig" else "a.zig", .bytes = edit.lib },
        };
        const expected = edit.answer orelse {
            try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "answer"));
            continue;
        };
        const image = try s.compileFiles(&files, "answer");
        defer s.gpa.free(image);
        try testing.expectEqual(edit.reused, s.committed.?.reused);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try fresh.beginFiles(&files, "answer");
        try tests.checkScalarRevision(&fresh, image, expected, null);
    }
}

const root =
    \\const chosen = @import("router.zig").target;
    \\const alias = chosen;
    \\test { const local = alias; _ = local; _ = @import("cycle.zig"); _ = @import("cycle.zig"); }
    \\test "gate" { _ = @import("extra.zig"); }
    \\const unused = @import("dead.zig");
;

fn build(s: *Session, router: [:0]const u8, filters: []const []const u8) ![]u8 {
    var next: ?[]const u8 = try s.requestTests("root.zig", filters);
    while (next) |path| {
        const source: [:0]const u8 = if (std.mem.eql(u8, path, "root.zig"))
            root
        else if (std.mem.eql(u8, path, "router.zig"))
            router
        else if (std.mem.eql(u8, path, "cycle.zig"))
            "test { _ = @import(\"root.zig\"); }"
        else
            "test \"keep\" {}";
        next = try s.supply(source);
    }
    try s.generate();
    return s.finish();
}

test "a scalar read reaches the imported struct's tests without resolving its fields, including on replay" {
    const names = [_][]const u8{ "root.test_0", "lib.test_0", "lib.Box.test_0", "lib.Box.test.inner" };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_][]const u8{ "absent", "inner" }, 0..) |filter, i| {
        _ = try s.requestTests("root.zig", &.{filter});
        try testing.expectEqualStrings("lib.zig", (try s.supply(
            \\test { if (@import("lib.zig").Box.n != 3) return error.Bad; }
        )).?);
        try testing.expectEqual(null, try s.supply(
            \\pub const Box = struct {
            \\    value: @compileError("unused field type"),
            \\    pub const n: u8 = 3;
            \\    test {}
            \\    test "inner" {}
            \\};
            \\test {}
        ));
        try s.generate();
        s.gpa.free(try s.finish());
        const selected = s.committed.?.tests.?;
        try testing.expectEqual(3 + i, selected.len);
        for (selected, names[0..selected.len]) |t, name| try testing.expectEqualStrings(name, t.name);
        if (i == 1) try testing.expectEqual(3, s.committed.?.reused);
    }
}

test "discarding a public alias discovers the defining struct's tests on replay" {
    const owners =
        \\const A = struct { test {} };
        \\const B = struct { test {} };
        \\pub const target =
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_][:0]const u8{ owners ++ " A;", owners ++ " B;" }, 0..) |router, i| {
        const image = try build(&s, router, &.{"none"});
        defer s.gpa.free(image);
        const selected = s.committed.?.tests.?;
        try testing.expectEqual(3, selected.len);
        try testing.expectEqualStrings(if (i == 0) "router.A.test_0" else "router.B.test_0", selected[1].name);
        if (i == 1) try testing.expectEqual(2, s.committed.?.reused);
    }
}

test "namespace discards follow only selected tests and rebind aliases on replay" {
    const a = "pub const target = @import(\"a.zig\"); test \"keep\" {}";
    const b = "pub const target = @import(\"b.zig\"); test \"keep\" {}";
    const scalar = "pub const target: u8 = 7; test \"keep\" {}";
    const Edit = struct { router: [:0]const u8, filters: []const []const u8, reused: usize };
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_]Edit{
        .{ .router = a, .filters = &.{}, .reused = 0 },
        .{ .router = a, .filters = &.{"keep"}, .reused = 4 },
        .{ .router = b, .filters = &.{"keep"}, .reused = 3 },
        .{ .router = b, .filters = &.{"keep"}, .reused = 4 },
        .{ .router = scalar, .filters = &.{"keep"}, .reused = 2 },
        .{ .router = b, .filters = &.{"keep"}, .reused = 2 },
        .{ .router = b, .filters = &.{"none"}, .reused = 2 },
        .{ .router = a, .filters = &.{}, .reused = 2 },
    }) |edit| {
        const image = try build(&s, edit.router, edit.filters);
        defer s.gpa.free(image);
        var clean = Session.init(s.gpa);
        defer clean.deinit();
        const expected_image = try build(&clean, edit.router, edit.filters);
        defer s.gpa.free(expected_image);
        try testing.expectEqualSlices(u8, expected_image, image);

        // Zig 0.17.1 analyzes gate first if selected. Only the two unnamed
        // tests survive a nonmatching filter. The unused file never joins.
        var expected: std.ArrayList([]const u8) = .empty;
        defer expected.deinit(s.gpa);
        try expected.append(s.gpa, "root.test_0");
        if (edit.filters.len == 0) try expected.appendSlice(s.gpa, &.{ "root.test.gate", "extra.test.keep" });
        if (edit.filters.len == 0 or std.mem.eql(u8, edit.filters[0], "keep")) {
            try expected.append(s.gpa, "router.test.keep");
            if (!std.mem.eql(u8, edit.router, scalar)) {
                try expected.append(s.gpa, if (std.mem.eql(u8, edit.router, a)) "a.test.keep" else "b.test.keep");
            }
        }
        try expected.append(s.gpa, "cycle.test_0");
        const actual = s.committed.?.tests.?;
        try testing.expectEqual(expected.items.len, actual.len);
        for (expected.items, actual) |name, t| try testing.expectEqualStrings(name, t.name);
        try testing.expectEqual(edit.reused, s.committed.?.reused);
    }
    try testing.expectError(error.PrivateFunction, build(&s, "const target = @import(\"a.zig\");", &.{}));
    try testing.expectError(error.UnsupportedExpression, build(&s, "pub const target: u8 = @import(\"a.zig\");", &.{}));
    const restored = try build(&s, a, &.{});
    defer s.gpa.free(restored);
    try testing.expectEqual(6, s.committed.?.reused);
}
