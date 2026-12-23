const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const testing = std.testing;

const relocatable = @import("elf_relocatable");

const Seed = @import("LibraryClosure.zig").Seed;
const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "borrowed syntax indexes survive rollback and a later successful edit" {
    const root =
        \\export fn start() u8 {
        \\    var n: u8 = @import("leaf.zig").n;
        \\    const p = &n;
        \\    p.* += 1;
        \\    return n;
        \\}
    ;
    const compiler: std.Build.Cache.BinDigest = @splat(7);
    const bytes = blk: {
        var seed = Session.init(testing.allocator);
        defer seed.deinit();
        _ = try seed.request("root.zig", "start");
        try testing.expectEqualStrings("leaf.zig", (try seed.supplyAndGenerate(root)).?);
        const parsed = seed.suppliedSyntax("root.zig").?;
        break :blk (try Session.SyntaxCache.encode(testing.allocator, compiler, parsed, 8192)).?;
    };
    defer testing.allocator.free(bytes);
    const syntax = Session.SyntaxCache.decode(compiler, root, bytes).?;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]?u8{ null, 42, null, 18 }) |result| {
        _ = try s.request("root.zig", "start");
        try testing.expectEqualStrings("leaf.zig", (try s.supplySyntaxAndGenerate(&syntax)).?);
        const expected = result orelse {
            try testing.expectError(error.Syntax, s.supplyAndGenerate("pub const n = ;"));
            continue;
        };
        const leaf = if (expected == 42) "pub const n = 41;" else "pub const n = 17;";
        try testing.expectEqual(null, try s.supplyAndGenerate(leaf));
        const image = try s.finish();
        defer testing.allocator.free(image);
        const program = &s.committed.?.files.by_path.get("root.zig").?.program;
        try testing.expect(program.lines.newlines.ptr == syntax.indexes.?.lines.newlines.ptr);
        try testing.expect(program.addresses.uses.ptr == syntax.indexes.?.addresses.uses.ptr);
        try tests.checkImage(&.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "leaf.zig", .bytes = leaf } }, "start", expected, image);
    }
}

test "a fresh session reuses only demanded independent leaves after a source edit" {
    const keep = "fn keep(n: u8) u8 {\nreturn n + 3;\n}\n";
    const change = "fn change() u8 { return 7; }\n";
    const observed = "fn observed() u8 { return comptime value(); }\n";
    const start = "export fn start() u8 { return keep(change()) + observed(); }\n";
    const first = start ++ keep ++ change ++ observed ++ "fn value() u8 { return 32; }";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const saved = blk: {
        var seed = Session.init(testing.allocator);
        defer seed.deinit();
        try tests.checkSource(&seed, first, "start", 42);
        break :blk try seed.saveDeclarations(pool.allocator(), 4096);
    };
    const edited = "fn value() u8 { return 13; }\n" ++ start ++ observed;
    for ([_]struct { source: [:0]const u8, reused: usize, result: u8 }{
        .{ .source = edited ++ change ++ keep, .reused = 2, .result = 23 },
        .{ .source = edited ++ keep ++ "fn change() u8 { return 8; }", .reused = 1, .result = 24 },
        .{ .source = "export fn start() u8 { return keep(9); }\n" ++ change ++ keep, .reused = 1, .result = 12 },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        _ = try s.request("root.zig", "start");
        const bytes = try testing.allocator.dupe(u8, saved);
        {
            defer testing.allocator.free(bytes);
            s.restoreDeclarations(bytes);
            try testing.expect(try s.supplyAndGenerate(step.source) == null);
        }
        const actual = try s.finish();
        defer testing.allocator.free(actual);
        try tests.checkImage(&.{.{ .path = "root.zig", .bytes = step.source }}, "start", step.result, actual);
        try testing.expectEqual(step.reused, s.committed.?.reused);
    }
}

fn checkDiskImage(s: *Session, previous: []const u8, inputs: []const Session.Source, expected: u8) !void {
    var request: ?[]const u8 = try s.request("root.zig", "start");
    {
        const bytes = try testing.allocator.dupe(u8, previous);
        defer testing.allocator.free(bytes);
        s.restoreDeclarations(bytes);
        for (inputs) |file| {
            try testing.expectEqualStrings(file.path, request.?);
            request = try s.supplyAndGenerate(file.bytes);
        }
        try testing.expect(request == null);
    }
    const image = try s.finish();
    defer s.gpa.free(image);
    try tests.checkImage(inputs, "start", expected, image);
}

fn diskRevision(arena: std.mem.Allocator, previous: []const u8, inputs: []const Session.Source, expected: u8, reused: usize) ![]const u8 {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkDiskImage(&s, previous, inputs, expected);
    try testing.expectEqual(reused, s.committed.?.reused);
    return s.saveDeclarations(arena, 4096);
}

fn checkPersistent(s: *Session, saved: []const u8, inputs: []const Session.Source, expected: u8) !void {
    var request: ?[]const u8 = try s.request("root.zig", "start");
    s.restorePersistentDeclarations(saved);
    for (inputs) |file| {
        try testing.expectEqualStrings(file.path, request.?);
        request = try s.supplyAndGenerate(file.bytes);
    }
    try testing.expectEqual(null, request);
    const image = try s.finish();
    defer s.gpa.free(image);
    try tests.checkImage(inputs, "start", expected, image);
}

test "persistent reachability rechecks only the readers of changed values" {
    const root =
        \\const opts = @import("opts.zig");
        \\export fn start() u8 { return opts.parse() + @import("std").read(); }
    ;
    const suffix =
        \\,
        \\};
        \\pub fn parse() u8 {
        \\    const options: Options = .{};
        \\    return version[0] + @as(u8, @intFromBool(options.active));
        \\}
    ;
    const a = "const version = \"!\";\nconst Options = struct { active: bool = ";
    const b = "const version = \"#\";\nconst Options = struct { active: bool = ";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8 }{
        .{ a ++ "false" ++ suffix, 40 },
        .{ a ++ "true" ++ suffix, 41 },
        .{ b ++ "true" ++ suffix, 43 },
        .{ b ++ "false" ++ suffix, 42 },
    }, 0..) |step, i| {
        const inputs = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "opts.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = "pub fn read() u8 { return @import(\"leaf.zig\").n; }" },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 7;" },
        };
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkPersistent(&s, saved, &inputs, step[1]);
        if (i != 0) try testing.expectEqual(2, s.committed.?.reused);
        saved = try s.saveDeclarations(pool.allocator(), 64 << 10);
    }
}

test "persistent reachability replaces every reader and treats a short record as a miss" {
    const body =
        \\fn left() u8 { const f: Flags = .{}; return label[0] + @as(u8, @intFromBool(f.on)); }
        \\fn right() u8 { const f: Flags = .{}; return label[0] + 2 * @as(u8, @intFromBool(f.on)); }
        \\fn stable() u8 { return 7; }
        \\export fn start() u8 { return left() + right() + stable(); }
    ;
    const old = "const label = \"!\";\nconst Flags = struct { on: bool = false,\n};\n" ++ body;
    const new = "const label = \"#\";\nconst Flags = struct { on: bool = true,\n};\n" ++ body;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const a = pool.allocator();
    var seed = Session.init(testing.allocator);
    defer seed.deinit();
    try checkPersistent(&seed, &.{}, &.{.{ .path = "root.zig", .bytes = old }}, 73);
    const saved = try seed.saveDeclarations(a, 64 << 10);
    const record = Seed.split(saved).reached;
    try testing.expect(record.len != 0);
    const end = @intFromPtr(record.ptr) - @intFromPtr(saved.ptr) + record.len;
    for ([_]usize{ Seed.header_size - 1, Seed.header_size, end - 1, end, saved.len }) |limit| {
        const bounded = try seed.saveDeclarations(a, limit);
        try testing.expect(bounded.len <= limit);
        try testing.expectEqual(limit >= end, Seed.split(bounded).reached.len != 0);
        var edited = Session.init(testing.allocator);
        defer edited.deinit();
        try checkPersistent(&edited, bounded, &.{.{ .path = "root.zig", .bytes = new }}, 80);
        if (limit >= end) try testing.expectEqual(2, edited.committed.?.reused);
        if (limit == saved.len) continue;
        var truncated = Session.init(testing.allocator);
        defer truncated.deinit();
        try checkPersistent(&truncated, saved[0..limit], &.{.{ .path = "root.zig", .bytes = new }}, 80);
    }
}

test "persistent reachability cannot skip an affected file check" {
    const body =
        \\comptime { if (label[0] == '#') @compileError("changed"); }
        \\fn read() u8 { return label[0]; }
        \\export fn start() u8 { return read(); }
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var seed = Session.init(testing.allocator);
    defer seed.deinit();
    try checkPersistent(&seed, &.{}, &.{.{ .path = "root.zig", .bytes = "const label = \"!\";\n" ++ body }}, 33);
    const saved = try seed.saveDeclarations(pool.allocator(), 64 << 10);
    var edited = Session.init(testing.allocator);
    defer edited.deinit();
    _ = try edited.request("root.zig", "start");
    edited.restorePersistentDeclarations(saved);
    try testing.expectError(error.ComptimeError, edited.supplyAndGenerate("const label = \"#\";\n" ++ body));
    try testing.expectEqualStrings("changed", edited.diagnostic.?.reason.lowering);
    try testing.expect(edited.committed == null);
}

test "persistent reachability follows new calls before requesting the old import" {
    const body =
        \\fn read() u8 { return if (comptime which[0] == 'a') first() else second(); }
        \\fn first() u8 { return @import("std").a(); }
        \\fn second() u8 { return 42; }
        \\export fn start() u8 { return read(); }
    ;
    var seed = Session.init(testing.allocator);
    defer seed.deinit();
    try checkPersistent(&seed, &.{}, &.{
        .{ .path = "root.zig", .bytes = "const which = \"a\";\n" ++ body },
        .{ .path = "std:std.zig", .bytes = "pub fn a() u8 { return 7; }" },
    }, 7);
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const saved = try seed.saveDeclarations(pool.allocator(), 64 << 10);
    try testing.expect(Seed.split(saved).reached.len != 0);
    var edited = Session.init(testing.allocator);
    defer edited.deinit();
    try checkPersistent(&edited, saved, &.{.{ .path = "root.zig", .bytes = "const which = \"b\";\n" ++ body }}, 42);
}

test "persistent reachability requests syntax only for imports visited by a changed reader" {
    const body =
        \\fn read() u8 { return label[0] + @import("std").n; }
        \\export fn start() u8 { return @import("std").extra.x + read(); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const label = \"!\";\n" ++ body },
        .{ .path = "std:std.zig", .bytes = "pub const n: u8 = 2;\npub const extra = @import(\"leaf.zig\");" },
        .{ .path = "std:leaf.zig", .bytes = "pub const x: u8 = 7;" },
    };
    var seed = Session.init(testing.allocator);
    defer seed.deinit();
    try checkPersistent(&seed, &.{}, &files, 42);
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const saved = try seed.saveDeclarations(pool.allocator(), 64 << 10);
    try testing.expect(Seed.split(saved).reached.len != 0);
    files[0].bytes = "const label = \"#\";\n" ++ body;
    for ([_]u8{ 7, 8 }) |x| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        _ = try s.request("root.zig", "start");
        s.restorePersistentDeclarations(saved);
        try testing.expectEqualStrings(files[1].path, (try s.supplyAndGenerate(files[0].bytes)).?);
        try testing.expect(s.wantsPrefixSyntax());
        try testing.expectEqual(null, try s.validationBuffer());
        try testing.expectEqualStrings(files[2].path, (try s.supplyAndGenerate(files[1].bytes)).?);
        try testing.expect(s.wantsBytes());
        const buf = (try s.validationBuffer()).?;
        if (x == 8) files[2].bytes = "pub const x: u8 = 8;";
        @memcpy(buf[0..files[2].bytes.len], files[2].bytes);
        var digest: std.Build.Cache.BinDigest = undefined;
        try testing.expectEqual(null, try s.supplyBuffered(files[2].bytes.len, &digest));
        const image = try s.finish();
        defer s.gpa.free(image);
        try tests.checkImage(&files, "start", 37 + x, image);
        if (x == 7) try testing.expectEqual(1, s.committed.?.reused);
    }
}

test "persistent reachability recovers from a failed suffix and never commits speculative reads" {
    const body =
        \\fn read() u8 { return label[0] + @import("std").n; }
        \\export fn start() u8 { return @import("std").extra() + read(); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const label = \"!\";\n" ++ body },
        .{ .path = "std:std.zig", .bytes = "pub const n: u8 = 2;\npub fn extra() u8 { return @import(\"leaf.zig\").x; }" },
        .{ .path = "std:leaf.zig", .bytes = "pub const x: u8 = 7;" },
    };
    var seed = Session.init(testing.allocator);
    defer seed.deinit();
    try checkPersistent(&seed, &.{}, &files, 42);
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const saved = try seed.saveDeclarations(pool.allocator(), 64 << 10);
    const std_file = &seed.committed.?.files.by_path.get(files[1].path).?.program;
    files[0].bytes = "const label = \"#\";\n" ++ body;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]enum { cancel, missing, syntax, commit }{ .cancel, .missing, .syntax, .commit }) |action| {
        _ = try s.request("root.zig", "start");
        s.restorePersistentDeclarations(saved);
        try testing.expectEqualStrings(files[1].path, (try s.supplyAndGenerate(files[0].bytes)).?);
        try testing.expect(s.wantsPrefixSyntax());
        try testing.expectEqual(null, try s.validationBuffer());
        try testing.expectEqualStrings(files[2].path, (try s.supplySyntaxAndGenerate(&.{ .tree = std_file.tree, .zir = std_file.zir })).?);
        try testing.expect(s.wantsBytes());
        const buf = (try s.validationBuffer()).?;
        try testing.expectEqual(files[2].bytes.len + 1, buf.len);
        try testing.expectEqual(buf.ptr, (try s.validationBuffer()).?.ptr);
        try testing.expectEqual(1, s.state.discovering.snapshot.files.parsed);
        try testing.expectError(error.Pending, s.finish());
        switch (action) {
            .cancel => s.cancel(),
            .missing => {
                try s.failRead(files[2].path, error.FileNotFound);
                try testing.expectEqualStrings(files[2].path, s.diagnostic.?.file);
                try testing.expectEqualStrings(files[1].path, s.diagnostic.?.notes[0].file.?);
                try testing.expectEqual(2, s.diagnostic.?.notes[0].location.line);
            },
            .syntax => {
                const invalid = "pub const x = ;";
                @memcpy(buf[0..invalid.len], invalid);
                var digest: std.Build.Cache.BinDigest = undefined;
                try testing.expectError(error.Syntax, s.supplyBuffered(invalid.len, &digest));
                try testing.expectEqual(Session.sourceDigest(invalid), digest);
                try testing.expectEqualStrings(files[2].path, s.diagnostic.?.file);
            },
            .commit => {
                @memcpy(buf[0..files[2].bytes.len], files[2].bytes);
                var digest: std.Build.Cache.BinDigest = undefined;
                try testing.expectEqual(null, try s.supplyBuffered(files[2].bytes.len, &digest));
                try testing.expectEqual(Session.sourceDigest(files[2].bytes), digest);
                const image = try s.finish();
                defer s.gpa.free(image);
                try tests.checkImage(&files, "start", 44, image);
                try testing.expectEqual(2, s.committed.?.reused);
                try testing.expectEqualSlices(u8, saved, try s.saveDeclarations(testing.failing_allocator, saved.len));
                break;
            },
        }
        try testing.expect(s.state == .idle and s.committed == null);
    }
    files[2].bytes = "pub const x: u8 = 8;";
    try tests.checkFiles(&s, &files, "start", 45);
}

test "disk graph rebuilds readers of an inferred union pointer default" {
    const head =
        \\const Kind = union(enum) { num: u8, c };
        \\const inferred = Holder{ .n = 5 };
        \\var cell: Holder = .{};
        \\fn read(k: ?*const Kind) u8 { return if (k) |p| switch (p.*) { .num => |n| n, .c => 30 } else 50; }
        \\fn byInferred() u8 { return read(inferred.k); }
        \\fn byCell() u8 { return read(cell.k); }
        \\fn plain() u8 { return inferred.n; }
        \\fn other() u8 { return 1; }
        \\export fn start() u8 { return byInferred() + byCell() + plain() + other(); }
        \\const Holder = struct { n: u8 = 1, k: ?*const Kind =
        \\
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    inline for (.{
        .{ "&.{ .num = 4 } };", 14, 0 },
        .{ "&.{ .num = 6 } };", 18, 2 },
        .{ "&.c };", 66, 2 },
        .{ "null };", 106, 2 },
        .{ "&base };\nvar base: Kind = .{ .num = 7 };", 20, 2 },
        .{ "&.{ .num = 4 } };", 14, 2 },
    }) |step| saved = try diskRevision(pool.allocator(), saved, &.{.{ .path = "root.zig", .bytes = head ++ step[0] }}, step[1], step[2]);
}

test "disk graph separates runtime calls from transitive constant reads" {
    const entry = "export fn start() u8 { return adjust(input()); }\n";
    const adjust = "fn adjust(n: u8) u8 { return n + bias; }\n";
    const input = "fn input() u8 { return 7; }\n";
    const changed = "fn input() u8 { return 9; }\n";
    const alias = "const bias = extra;\n";
    const first = "const extra: u8 = 35;\n";
    const second = "const extra: u8 = 30;\n";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ entry ++ adjust ++ input ++ alias ++ first, 42, 0 },
        .{ changed ++ alias ++ first ++ entry ++ adjust, 44, 2 },
        .{ changed ++ alias ++ second ++ entry ++ adjust, 39, 2 },
        .{ entry ++ adjust ++ changed ++ alias ++ second, 39, 3 },
        .{ entry ++ "fn adjust(value: u8) u8 { return value + bias; }\n" ++ changed ++ alias ++ second, 39, 2 },
        // Changing a signature must invalidate the caller even with the
        // same symbol. The unused input is no longer demanded after the edit.
        .{ entry ++ "fn adjust(n: u16) u8 { return @intCast(n + 1); }\n" ++ changed, 10, 1 },
        .{ "export fn start() u8 { return 12; }\n" ++ changed, 12, 0 },
    }) |step| {
        saved = try diskRevision(pool.allocator(), saved, &.{.{ .path = "root.zig", .bytes = step[0] }}, step[1], step[2]);
    }
}

test "disk graph matches aliases by decoded declaration name" {
    const source =
        \\export fn start() u8 { return x; }
        \\const x = @"k";
        \\const @"@\"k\"" = 4;
        \\const k: u8 =
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const first = try diskRevision(pool.allocator(), &.{}, &.{.{ .path = "root.zig", .bytes = source ++ "1;" }}, 1, 0);
    const next = try diskRevision(pool.allocator(), first, &.{.{ .path = "root.zig", .bytes = source ++ "2;" }}, 2, 0);
    _ = try diskRevision(pool.allocator(), next, &.{.{ .path = "root.zig", .bytes = source ++ "2;" }}, 2, 1);
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", "start");
    s.restoreDeclarations(next);
    try testing.expectError(error.OutOfRange, s.supplyAndGenerate(source ++ "300;"));
}

test "disk graph separates imported bodies, signatures, values and import bindings" {
    const entry = "export fn start() u8 { return values.read(7) + @import(\"a.zig\").bias; }";
    const left = "const values = @import(\"a.zig\"); const other = @import(\"b.zig\"); " ++ entry;
    const right = "const other = @import(\"a.zig\"); const values = @import(\"b.zig\"); " ++ entry;
    const a = "pub fn read(n: u8) u8 { return n + 2; } ";
    const b = "pub fn read(n: u8) u8 { return n + 9; } ";
    const bias = "pub const bias = extra; const extra: u8 = ";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, [:0]const u8, [:0]const u8, u8, usize }{
        .{ left, a ++ bias ++ "1;", a, 10, 0 },
        .{ left, b ++ bias ++ "1;", a, 17, 1 },
        .{ left, b ++ bias ++ "4;", a, 20, 1 },
        .{ right, b ++ bias ++ "4;", a, 13, 0 },
        .{ right, bias ++ "4;" ++ a, a, 13, 2 },
        .{ right, bias ++ "4;" ++ a, "pub fn read(n: u16) u8 { return @intCast(n * 2); }", 18, 0 },
    }) |step| {
        saved = try diskRevision(pool.allocator(), saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "a.zig", .bytes = step[1] },
            .{ .path = "b.zig", .bytes = step[2] },
        }, step[3], step[4]);
    }
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", "start");
    s.restoreDeclarations(saved);
    _ = try s.supplyAndGenerate(right);
    _ = try s.supplyAndGenerate(bias ++ "4;" ++ a);
    try testing.expectError(error.PrivateFunction, s.supplyAndGenerate("fn read(n: u16) u8 { return @intCast(n * 2); }"));
}

test "a broad namespace needs two supplied children, not its parent or the outstanding request" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", "start");
    s.restoreDeclarations(&.{});
    _ = try s.supplyAndGenerate("export fn start() u8 { return @import(\"std\").lib.n; }");
    _ = try s.supplyAndGenerate("pub const lib = @import(\"lib.zig\");");
    _ = try s.supplyAndGenerate(
        \\const parent = @import("std.zig");
        \\const unused = @import("unused.zig");
        \\pub const n = @import("a.zig").x + @import("b.zig").x + @import("c.zig").x;
    );
    for ([_][]const u8{ "std:b.zig", "std:c.zig" }, 0..) |next, count| {
        try testing.expectEqualStrings(next, (try s.supplyAndGenerate("pub const x = 1;")).?);
        var cursor: usize = 0;
        var paths: std.array_hash_map.String(void) = .empty;
        defer paths.deinit(testing.allocator);
        try s.candidateImports(&cursor, &paths, testing.allocator, 8);
        try testing.expectEqual(count, paths.count());
        if (count != 0) try testing.expect(paths.contains("std:unused.zig"));
    }
}

test "application imports resume only for unavailable library inputs" {
    const inputs = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "export fn start() u8 { return @import(\"std\").a + @import(\"std\").b; }" },
        .{ .path = "std:std.zig", .bytes = "pub const a = @import(\"a.zig\").n; pub const b = @import(\"b.zig\").n;" },
        .{ .path = "std:a.zig", .bytes = "pub const n = 17;" },
        .{ .path = "std:b.zig", .bytes = "pub const n = 25;" },
    };
    var batch: Session.Candidates = .{ .len = 3 };
    batch.items[0] = .{ .path = inputs[3].path, .input = .{ .bytes = "pub const n = ;" } };
    batch.items[1] = .{ .path = "std:obsolete.zig", .input = .{ .bytes = "@compileError(\"stale\");" } };
    batch.items[2] = .{ .path = inputs[2].path, .input = .{ .bytes = inputs[2].bytes } };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", "start");
    s.restoreDeclarations(&.{});
    try testing.expectEqualStrings(inputs[1].path, (try s.supplyAndGenerate(inputs[0].bytes)).?);
    try testing.expect(s.wantsCandidates());
    s.candidates = &batch;
    try testing.expectEqualStrings(inputs[3].path, (try s.supplyAndGenerate(inputs[1].bytes)).?);
    try testing.expectEqual(1, batch.consumed);
    try testing.expectEqualStrings(inputs[2].path, batch.items[0].path);
    try testing.expect(s.diagnostic == null);
    try testing.expect(try s.supplyAndGenerate(inputs[3].bytes) == null);
    const image = try s.finish();
    defer s.gpa.free(image);
    try tests.checkImage(&inputs, "start", 42, image);
}

test "a changed specialization consumes predicted files without certifying the shorter prefix" {
    const root = "export fn start() u8 { const lib = @import(\"std\"); return lib.value(\"";
    const lib =
        \\pub fn value(comptime str: []const u8) u8 {
        \\    return str[0] + @import("a.zig").n + @import("b.zig").n + other();
        \\}
        \\fn other() u8 { return @import("leaf.zig").n; }
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var inputs = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "A\"); }" },
        .{ .path = "std:std.zig", .bytes = lib },
        .{ .path = "std:a.zig", .bytes = "pub const n: u8 = 1;" },
        .{ .path = "std:b.zig", .bytes = "pub const n: u8 = 2;" },
        .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 4;" },
    };
    const seed = try diskRevision(pool.allocator(), &.{}, &inputs, 72, 0);
    inputs[0].bytes = root ++ "B\"); }";
    inputs[3].bytes = "pub const n: u8 = 3;";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", "start");
    s.restoreDeclarations(seed);
    for (inputs[0..2], inputs[1..3]) |input, next| {
        try testing.expectEqualStrings(next.path, (try s.supplyAndGenerate(input.bytes)).?);
    }
    try testing.expect(s.wantsCandidates());
    var batch: Session.Candidates = .{ .len = 1 };
    batch.items[0] = .{ .path = inputs[3].path, .input = .{ .bytes = inputs[3].bytes } };
    s.candidates = &batch;
    try testing.expectEqualStrings(inputs[4].path, (try s.supplyAndGenerate(inputs[2].bytes)).?);
    try testing.expectEqual(1, batch.consumed);
    try testing.expectEqual(null, try s.supplyAndGenerate(inputs[4].bytes));
    const image = try s.finish();
    defer s.gpa.free(image);
    try tests.checkImage(&inputs, "start", 74, image);
    const saved = try s.saveDeclarations(pool.allocator(), 16384);
    var serial = Session.init(testing.allocator);
    defer serial.deinit();
    try checkDiskImage(&serial, seed, &inputs, 74);
    try testing.expectEqualSlices(u8, try serial.saveDeclarations(pool.allocator(), 16384), saved);
    inputs[3].bytes = "pub const n: u8 = 11;";
    var next = Session.init(testing.allocator);
    defer next.deinit();
    try checkDiskImage(&next, saved, &inputs, 82);
}

test "library closure keeps its own literal positions across private function edits" {
    const lib =
        \\pub fn compute(comptime text: []const u8, index: usize) u8 { return value(text, index) + leaf(); }
        \\fn value(text: []const u8, index: usize) u8 { return text[index]; }
        \\fn leaf() u8 { return @import("leaf.zig").n; }
    ;
    const start = "export fn start() u8 { return @import(\"std\").compute(\"AB\", 1) + ";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8 }{
        .{ start ++ "1; }", 74 },
        .{ start ++ "helper(); } fn helper() u8 { return 2; }", 75 },
        .{ start ++ "helper(); } fn helper() u8 { return last(); } fn last() u8 { return 3; }", 76 },
        .{ start ++ "4; }", 77 },
    }, 0..) |step, i| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 7;" },
        }, step[1]);
        try testing.expectEqual(i != 0, s.committed.?.cached != null);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure leaves private array storage to the current caller" {
    const root = "const bytes: *const [64]u8 = &@splat(";
    const call = "); export fn start() u8 { return @import(\"std\").read(bytes); }";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8 }{
        .{ root ++ "12" ++ call, 19 },
        .{ root ++ "35" ++ call, 42 },
        .{ root ++ "0" ++ call, 7 },
    }, 0..) |step, i| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = "pub fn read(data: []const u8) u8 { return data[63] + @import(\"leaf.zig\").n; }" },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 7;" },
        }, step[1]);
        try testing.expectEqual(i != 0, s.committed.?.cached != null);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure leaves named string storage to the current caller" {
    const lib =
        \\pub fn read(a: []const u8, b: []const u8, comptime c: []const u8) u8 {
        \\    return a[1] + @as(u8, @intFromBool(a.ptr == b.ptr)) + (c[1] - 'a') + leaf();
        \\}
        \\fn leaf() u8 { return @import("leaf.zig").n; }
    ;
    const start = "export fn start() u8 { return @import(\"std\").read(";
    const zon = "const extra = \".zon\"; " ++ start;
    const txt = "const extra = \".txt\"; " ++ start;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8 }{
        .{ start ++ "\".zig\", \".zig\", \".a\"); }", 'z' + 8 },
        .{ zon ++ "extra, extra, \".a\"); }", 'z' + 8 },
        .{ txt ++ "extra, extra, \".a\"); }", 't' + 8 },
        .{ txt ++ "extra, \".txt\", \".a\"); }", 't' + 7 },
        .{ zon ++ "extra, extra, extra); }", 'z' + 8 + 25 },
        .{ txt ++ "extra, extra, extra); }", 't' + 8 + 19 },
        .{ start ++ "\".zig\", \".zig\", \".a\"); }", 'z' + 8 },
    }, 0..) |step, i| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 7;" },
        }, step[1]);
        try testing.expectEqual(i != 0, s.committed.?.cached != null);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure distinguishes equal length array pointers passed as comptime slices" {
    const first = "const a: *const [64]u8 = &@splat(";
    const second = "); const b: *const [64]u8 = &@splat(";
    const call = "); export fn start() u8 { const lib = @import(\"std\"); return lib.read(a) + 2 * lib.read(b); }";
    const lib =
        \\pub fn read(comptime data: []const u8) u8 {
        \\    return data[0] + data[63] + @as(u8, @intCast(data.len)) + tail();
        \\}
        \\fn tail() u8 { return @import("leaf.zig").n; }
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8 }{
        .{ first ++ "2" ++ second ++ "9" ++ call, 235 },
        .{ first ++ "7" ++ second ++ "9" ++ call, 245 },
        .{ first ++ "7" ++ second ++ "0" ++ call, 209 },
        .{ first ++ "0" ++ second ++ "7" ++ call, 223 },
    }, 0..) |step, i| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 1;" },
        }, step[1]);
        try testing.expectEqual(i != 0, s.committed.?.cached != null);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure survives reordered application calls without reordering execution" {
    const lib =
        \\pub fn first() u8 { return @import("leaf.zig").n; }
        \\pub fn second() u8 { return 3; }
    ;
    const root = "const lib = @import(\"std\"); export fn start() u8 { return ";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, bool }{
        .{ root ++ "lib.first() * 10 + lib.second(); }", 73, false },
        .{ root ++ "lib.second() * 10 + lib.first(); }", 37, true },
        .{ root ++ "lib.first() * 10 + lib.first(); }", 77, false },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 7;" },
        }, step[1]);
        try testing.expectEqual(step[2], s.committed.?.cached != null);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure skips lazy parsing only while the ordered reads still match" {
    const root = "export fn start() u8 { return @import(\"std\").sum() + ";
    const lib = "pub fn sum() u8 { return @import(\"a.zig\").read() + @import(\"b.zig\").read(); }";
    const first = "pub fn read() u8 { return @import(\"c.zig\").n; }";
    const second = "pub fn read() u8 { return 7; }";
    const third = "pub const n: u8 = 11;";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, [:0]const u8, [:0]const u8, u8, usize }{
        .{ root ++ "1; }", first, third, 19, 5 },
        .{ root ++ "2; }", first, third, 20, 2 },
        .{ root ++ "3; }", first, third, 21, 2 },
        .{ root ++ "3; }", first, "pub const n: u8 = 12;", 22, 5 },
        .{ root ++ "4; }", second, third, 18, 4 },
        .{ root ++ "5; }", second, third, 19, 2 },
        .{ root ++ "5; } const unused = 42;", second, third, 19, 2 },
        .{ root ++ "5; } pub fn panic(_: []const u8, _: ?*anyopaque, _: ?usize) noreturn { @trap(); }", second, third, 19, 4 },
    }) |step| {
        const inputs = [_]Session.Source{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:a.zig", .bytes = step[1] },
            .{ .path = "std:b.zig", .bytes = second },
            .{ .path = "std:c.zig", .bytes = step[2] },
        };
        const used = inputs[0..if (std.mem.eql(u8, first, step[1])) @as(usize, 5) else 4];
        var session = Session.init(testing.allocator);
        defer session.deinit();
        try checkDiskImage(&session, saved, used, step[3]);
        try testing.expectEqual(step[4], session.committed.?.files.parsed);
        if (step[4] == 2) try testing.expectEqual(3, session.committed.?.reused);
        saved = try session.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure reconstructs failed imports and never relinks a partial snapshot" {
    const inputs = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "export fn start() u8 { return @import(\"std\").sum() + 1; }" },
        .{ .path = "std:std.zig", .bytes = "pub fn sum() u8 { return @import(\"a.zig\").read(); }" },
        .{ .path = "std:a.zig", .bytes = "pub fn read() u8 {\n    return @import(\"b.zig\").n;\n}" },
        .{ .path = "std:b.zig", .bytes = "pub const n: u8 = 41;" },
    };
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const saved = try diskRevision(pool.allocator(), &.{}, &inputs, 42, 0);
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]enum { cancel, missing, syntax, retry }{ .cancel, .missing, .syntax, .retry }) |action| {
        var path: ?[]const u8 = try s.request("root.zig", "start");
        s.restorePersistentDeclarations(saved);
        for (inputs[0..3], 0..) |file, i| {
            try testing.expectEqualStrings(file.path, path.?);
            try testing.expectEqual(i < 2, s.wantsPrefixSyntax());
            try testing.expectEqual(i == 2, s.wantsBytes());
            const buf = try s.validationBuffer();
            try testing.expectEqual(i == 2, buf != null);
            if (buf) |storage| {
                @memcpy(storage[0..file.bytes.len], file.bytes);
                var digest: std.Build.Cache.BinDigest = undefined;
                path = try s.supplyBuffered(file.bytes.len, &digest);
            } else path = try s.supplyAndGenerate(file.bytes);
        }
        try testing.expectEqualStrings(inputs[3].path, path.?);
        try testing.expectEqual(2, s.state.discovering.snapshot.files.parsed);
        try testing.expectError(error.Pending, s.finish());
        switch (action) {
            .cancel => s.cancel(),
            .missing => {
                try s.failRead(path.?, error.FileNotFound);
                const d = s.diagnostic.?;
                try testing.expectEqualStrings(inputs[3].path, d.file);
                try testing.expectEqualStrings("unable to load \"b.zig\": FileNotFound", d.reason.lowering);
                try testing.expectEqual(1, d.notes.len);
                try testing.expectEqualStrings(inputs[2].path, d.notes[0].file.?);
                try testing.expectEqualStrings("file imported here", d.notes[0].message);
                try testing.expectEqual(2, d.notes[0].location.line);
            },
            .syntax => {
                try testing.expectError(error.Syntax, s.supplyAndGenerate("pub const n = ;"));
                try testing.expectEqualStrings(inputs[3].path, s.diagnostic.?.file);
            },
            .retry => {
                try testing.expectEqual(null, try s.supplyAndGenerate(inputs[3].bytes));
                try testing.expect(s.mayPerformIo());
                const image = try s.finish();
                defer s.gpa.free(image);
                try tests.checkImage(&inputs, "start", 42, image);
                try testing.expectEqualSlices(u8, saved, try s.saveDeclarations(testing.failing_allocator, saved.len));
                const shorter = try s.saveDeclarations(pool.allocator(), saved.len - 1);
                try testing.expect(shorter.len < saved.len);
                break;
            },
        }
        try testing.expect(s.state == .idle and s.committed == null);
    }
    // The snapshot after a hit has syntax only for root and std. Identical
    // prefix bytes alone cannot justify reusing the previous library image.
    var changed = inputs;
    changed[3].bytes = "pub const n: u8 = 8;";
    try tests.checkFiles(&s, &changed, "start", 9);
}

test "library closure preserves root membership through declaration replay" {
    const root = "export fn start() u8 { return @import(\"std\").flag() + @import(\"std\").read(); }";
    // The starter library observes nine distinct names across many bodies.
    // The last observation still has to invalidate an otherwise matching hit.
    const lib =
        \\const app = @import("root");
        \\pub fn flag() u8 {
        \\    if (@hasDecl(app, "a") or @hasDecl(app, "b") or @hasDecl(app, "c")) return 2;
        \\    if (@hasDecl(app, "d") or @hasDecl(app, "e")) return 3;
        \\    if (@hasDecl(app, "f") or @hasDecl(app, "g")) return 4;
        \\    return if (@hasDecl(app, "flag")) 8 else 1;
        \\}
        \\pub fn read() u8 { return @import("leaf.zig").read(); }
    ;
    const leaf = "pub fn read() u8 { return if (@hasDecl(@import(\"root\"), \"other\")) 20 else 3; }";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, [:0]const u8, u8, bool }{
        .{ root, leaf, 4, false },
        .{ root ++ "const unused = 7;", leaf, 4, true },
        // Rebuild the group using the individual transcript for flag().
        .{ root ++ "const flag = true;", "\n" ++ leaf, 4, false },
        .{ root ++ "const flag = false;", "\n" ++ leaf, 4, true },
        .{ root ++ "pub const flag = true;", "\n" ++ leaf, 11, false },
        .{ root ++ "pub const flag = false;", "\n" ++ leaf, 11, true },
        .{ root ++ "pub const flag = false; pub const other = 0;", "\n" ++ leaf, 28, false },
        .{ root ++ "pub const other = 0;", "\n" ++ leaf, 21, false },
    }, 0..) |step, i| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = step[1] },
        }, step[2]);
        try testing.expectEqual(step[3], s.committed.?.cached != null);
        if (i == 2) try testing.expect(s.committed.?.reused != 0);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure starts again after a public panic override and guards root reads" {
    const root =
        \\pub const panic = @import("std").handler;
        \\export fn start() u8 { return @import("app.zig").value() +% @import("std").call("abc"); }
    ;
    const lib =
        \\pub fn handler() noreturn { unreachable; }
        \\const bytes: *const [64]u8 = &@splat(3);
        \\pub fn call(comptime label: []const u8) u8 { _ = label; return read(bytes); }
        \\pub fn read(data: []const u8) u8 { return data[63] +% @import("root").bias +% @import("leaf.zig").n; }
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { u8, []const u8, u8, u8, bool }{
        .{ 1, "2", 10, 16, false },
        .{ 5, "2", 10, 20, true },
        .{ 5, "9", 10, 27, false },
        .{ 5, "9", 20, 37, false },
        .{ 5, "@import(\"app.zig\").n", 20, 33, false },
        .{ 7, "@import(\"app.zig\").n", 20, 37, false },
    }) |step| {
        const a = pool.allocator();
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = try a.printSentinel("{s}\npub const bias: u8 = {s};", .{ root, step[1] }, 0) },
            .{ .path = "app.zig", .bytes = try a.printSentinel("pub const n: u8 = {d}; pub fn value() u8 {{ return n; }}", .{step[0]}, 0) },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = try a.printSentinel("pub const n: u8 = {d};", .{step[2]}, 0) },
        }, step[3]);
        try testing.expectEqual(step[4], s.committed.?.cached != null);
        // The private array came from the replayed specialization, whose
        // original Sema dependencies are no longer available at the cut.
        if (step[4]) try testing.expectEqual(2, s.committed.?.reused);
        saved = try s.saveDeclarations(a, 4096);
    }
}

test "library closure checks root values even after a bare namespace binding" {
    const lib =
        \\pub fn get() u8 {
        \\    const app = @import("root");
        \\    return app.bias + @import("leaf.zig").n;
        \\}
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]u8{ 1, 2, 7 }) |n| {
        const root = try pool.allocator().printSentinel("pub const bias: u8 = {d}; export fn start() u8 {{ return @import(\"std\").get(); }}", .{n}, 0);
        saved = try diskRevision(pool.allocator(), saved, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 17;" },
        }, 17 + n, 0);
    }
}

test "library closure rechecks comptime callbacks and factory arguments" {
    const lib =
        \\pub fn Box(comptime n: u8) type {
        \\    return struct {
        \\        pub fn read(comptime f: anytype) u8 {
        \\            return n + (comptime f()) + @import("leaf.zig").n;
        \\        }
        \\    };
        \\}
    ;
    const before = "export fn start() u8 { return @import(\"std\").Box(";
    const middle = ").read((struct { fn get() u8 { return ";
    const after = "; } }).get); }";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ before ++ "5" ++ middle ++ "2" ++ after, 8, 3 },
        .{ before ++ "5" ++ middle ++ "2" ++ after ++ "\n", 8, 2 },
        .{ before ++ "5" ++ middle ++ "4" ++ after, 10, 3 },
        .{ before ++ "8" ++ middle ++ "4" ++ after, 13, 3 },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 1;" },
        }, step[1]);
        try testing.expectEqual(step[2], s.committed.?.files.parsed);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure replays only the guarded runtime callback" {
    const start = "export fn start() u8 { ";
    const method = "return @import(\"std\").apply((struct { fn add(n: u8) u8 { ";
    const call = method ++ "return n + ";
    const before = start ++ call;
    const after = "; } }).add) + other(); }\n";
    const other = "fn other() u8 { return 1; }";
    const root = before ++ "2" ++ after;
    const lib = "pub fn apply(comptime f: anytype) u8 { return f(@import(\"leaf.zig\").n); }";
    const leaf = "pub const n: u8 = 10;";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, [:0]const u8, u8, bool }{
        .{ root ++ other, leaf, 13, false },
        .{ root ++ "fn other() u8 { return 4; }", leaf, 16, true },
        .{ "\n" ++ root ++ other, leaf, 13, false },
        .{ " " ++ root ++ other, leaf, 13, false },
        .{ before ++ "3" ++ after ++ other, leaf, 14, false },
        .{ root ++ other, "pub const n: u8 = 11;", 14, false },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = step[1] },
        }, step[2]);
        try testing.expectEqual(step[3], s.committed.?.cached != null);
        if (saved.len == 0) saved = try s.saveDeclarations(pool.allocator(), 4096);
    }

    // Keep the method text fixed while changing what it reads.
    const capture = call ++ "bias" ++ after ++ other;
    const nested = "const std = @import(\"std\"); " ++ before ++ "std.read()" ++ after ++ other ++ "pub const bias: u8 = ";
    for ([_]struct { [:0]const u8, [:0]const u8, [:0]const u8 }{
        .{ start ++ "const bias = 2; " ++ capture, start ++ "const bias = 3; " ++ capture, lib },
        .{ nested ++ "2;", nested ++ "3;", lib ++ "pub fn read() u8 { return @import(\"root\").bias; }" },
    }) |pair| {
        var prior: []const u8 = &.{};
        for ([_][:0]const u8{ pair[0], pair[1] }, [_]u8{ 13, 14 }) |source, expected| {
            var s = Session.init(testing.allocator);
            defer s.deinit();
            try checkDiskImage(&s, prior, &.{
                .{ .path = "root.zig", .bytes = source },
                .{ .path = "std:std.zig", .bytes = pair[2] },
                .{ .path = "std:leaf.zig", .bytes = leaf },
            }, expected);
            try testing.expect(s.committed.?.cached == null);
            prior = try s.saveDeclarations(pool.allocator(), 4096);
        }
    }

    for ([_][]const u8{ &.{}, saved }) |prior| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        _ = try s.request("root.zig", "start");
        s.restoreDeclarations(prior);
        _ = try s.supplyAndGenerate(start ++ method ++ "if (true) @compileError(\"bad callback\"); return n + 2" ++ after ++ other);
        _ = try s.supplyAndGenerate(lib);
        try testing.expectError(error.ComptimeError, s.supplyAndGenerate(leaf));
        try testing.expectEqualStrings("root.zig", s.diagnostic.?.file);
        try testing.expectEqualStrings("bad callback", s.diagnostic.?.reason.lowering);

        _ = try s.request("root.zig", "start");
        s.restoreDeclarations(prior);
        _ = try s.supplyAndGenerate(root ++ other);
        _ = try s.supplyAndGenerate(lib);
        try testing.expectError(error.ComptimeError, s.supplyAndGenerate(leaf ++ "comptime { @compileError(\"bad leaf\"); }"));
        try testing.expectEqualStrings("std:leaf.zig", s.diagnostic.?.file);
        try testing.expectEqualStrings("bad leaf", s.diagnostic.?.reason.lowering);
    }
}

test "library closure checks error numbering and shared string storage" {
    const lib =
        \\pub fn read(s: []const u8) u8 {
        \\    const other: []const u8 = "xy";
        \\    const code: u8 = @intCast(@intFromError(error.Alpha));
        \\    return code + @import("leaf.zig").n + @as(u8, if (s.ptr == other.ptr) 10 else 20);
        \\}
    ;
    const call = "export fn start() u8 { return @import(\"std\").read(";
    const ab = "const E = error{Alpha,Beta};" ++ call;
    const ba = "const E = error{Beta,Alpha};" ++ call;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ ab ++ "\"xy\"); }", 18, 3 },
        .{ ab ++ "\"xy\"); }\n", 18, 2 },
        .{ ba ++ "\"xy\"); }", 19, 3 },
        .{ ba ++ "\"xz\"); }", 29, 2 },
        .{ ba ++ "\"z\\x00y\"); }", 29, 2 },
        .{ ba ++ "\"other\"); }", 29, 2 },
        .{ ba ++ "\"xy\"); }", 19, 2 },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 7;" },
        }, step[1]);
        try testing.expectEqual(step[2], s.committed.?.files.parsed);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure rechecks which argument owns a shared literal" {
    const call = "export fn start() u8 { return @import(\"std\").read(";
    const lib =
        \\pub fn read(a: []const u8, b: []const u8) u8 {
        \\    const s: []const u8 = "xy";
        \\    return @import("leaf.zig").n + @as(u8, if (a.ptr == s.ptr) 10 else if (b.ptr == s.ptr) 20 else 30);
        \\}
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, bool }{
        .{ call ++ "\"xy\", \"a\"); }", 17, false },
        .{ call ++ "\"xy\", \"b\"); }", 17, true },
        .{ call ++ "\"b\", \"xy\"); }", 27, true },
        .{ call ++ "\"a\", \"xy\"); }", 27, true },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 7;" },
        }, step[1]);
        try testing.expectEqual(step[2], s.committed.?.cached != null);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure keeps both probes and checks new and lost literal aliases" {
    const call = "export fn start() u8 { return @import(\"std\").render(";
    const lib =
        \\pub fn render(comptime fmt: []const u8, n: u8) u8 {
        \\    return read(fmt) + n + @import("middle.zig").n;
        \\}
        \\fn read(s: []const u8) u8 {
        \\    const other: []const u8 = "x";
        \\    return s[0] + @import("leaf.zig").n + @as(u8, if (s.ptr == other.ptr) 10 else 0);
        \\}
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ call ++ "\"a\", 1); }", 103, 4 },
        .{ call ++ "\"a\", 2); }", 104, 2 },
        .{ call ++ "\"b\", 2); }", 105, 3 },
        .{ call ++ "\"b\", 4); }", 107, 2 },
        .{ call ++ "\"a\", 3); }", 105, 2 },
        .{ call ++ "\"b\", 5); }", 108, 2 },
        .{ call ++ "\"x\", 1); }", 136, 3 },
        .{ call ++ "\"x\", 2); }", 137, 2 },
        .{ call ++ "\"c\", 1); }", 105, 3 },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        var inputs = [_]Session.Source{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:middle.zig", .bytes = "pub const n: u8 = 2;" },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 3;" },
        };
        try checkDiskImage(&s, saved, &inputs, step[1]);
        try testing.expectEqual(step[2], s.committed.?.files.parsed);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
        if (step[2] == 3) {
            // After a partial hit the retained session has no syntax for leaf.
            // The same prefix must still demand it and rebind the shared literal.
            try testing.expect(s.committed.?.cached != null);
            inputs[3].bytes = "pub const n: u8 = 7;";
            try tests.checkFiles(&s, &inputs, "start", step[1] + 4);
            inputs[0].bytes = call ++ "\"x\", 2); }";
            try tests.checkFiles(&s, &inputs, "start", 141);
        }
    }
}

test "library closure rechecks alternate membership and moves a shared literal back to the specialization" {
    const call = "export fn start() u8 { return @import(\"std\").render(";
    const original = call ++ "\"a\", \"a\"); }";
    const shared = call ++ "\"b\", \"b\"); }";
    const moved = call ++ "\"b\", \"a\"); }";
    const flag = "pub const flag = 0;";
    const lib =
        \\pub fn render(comptime fmt: []const u8, arg: []const u8) u8 {
        \\    const extra: u8 = if (fmt[0] == 'b' and @hasDecl(@import("root"), "flag")) 20 else 0;
        \\    return read(fmt, arg) + extra + @import("middle.zig").n;
        \\}
        \\fn read(s: []const u8, arg: []const u8) u8 {
        \\    const other: []const u8 = "b";
        \\    return s[0] + @import("leaf.zig").n + @as(u8, if (s.ptr == other.ptr) 10 else 0) + @as(u8, if (arg.ptr == s.ptr) 5 else 0);
        \\}
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ original, 107, 4 },
        .{ shared, 118, 3 },
        // The alternate borrowed "b" from the application. Its fallback
        // must now supply both the specialization and the original tail.
        .{ moved, 113, 2 },
        .{ original, 107, 2 },
        .{ shared, 118, 2 },
        .{ moved ++ flag, 133, 3 },
        .{ shared ++ flag, 138, 2 },
        .{ moved, 113, 3 },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:middle.zig", .bytes = "pub const n: u8 = 2;" },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 3;" },
        }, step[1]);
        try testing.expectEqual(step[2], s.committed.?.files.parsed);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure reanalyzes changed enum arguments and callbacks before the shared tail" {
    const lib =
        \\pub const Mode = enum { a, b };
        \\pub fn apply(comptime mode: Mode, comptime f: anytype) u8 {
        \\    return f(if (mode == .a) @as(u8, 3) else @as(u8, 7)) + other();
        \\}
        \\fn other() u8 { return @import("leaf.zig").n; }
    ;
    const before = "export fn start() u8 { return @import(\"std\").apply(.";
    const method = ", (struct { fn add(n: u8) u8 { return n + ";
    const end = "; } }).add); }";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, [:0]const u8, u8, bool }{
        .{ before ++ "a" ++ method ++ "1" ++ end, "10", 14, false },
        .{ before ++ "b" ++ method ++ "1" ++ end, "10", 18, true },
        .{ before ++ "b" ++ method ++ "2" ++ end, "10", 19, true },
        .{ before ++ "a" ++ method ++ "2" ++ end, "20", 25, false },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        const leaf = try pool.allocator().printSentinel("pub const n: u8 = {s};", .{step[1]}, 0);
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = leaf },
        }, step[2]);
        try testing.expectEqual(step[3], s.committed.?.cached != null);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure reanalyzes local layouts but reuses the independent tail" {
    const lib =
        \\pub fn width(comptime T: type) u8 { return @sizeOf(T) + tail(); }
        \\fn tail() u8 { return @import("leaf.zig").n; }
    ;
    const head = "export fn start() u8 { const T = struct { x: ";
    const end = " }; return @import(\"std\").width(T); }";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8 }{
        .{ head ++ "u8" ++ end, 11 },
        .{ head ++ "u16" ++ end, 12 },
        .{ head ++ "u32" ++ end, 14 },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 10;" },
        }, step[1]);
        if (saved.len != 0) {
            const hit = s.committed.?.cached orelse return error.MissingTail;
            try testing.expectEqual(1, hit.group.image.atoms.len);
            try testing.expectEqualStrings("std:std.zig:tail", hit.group.image.atoms[0].name);
        }
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure reuses the tail after a coerced callback edit" {
    const lib =
        \\pub fn apply(comptime f: anytype) u8 { var n: u8 = 3; return f(&n) + other(); }
        \\fn other() u8 { return @import("leaf.zig").n; }
    ;
    const head = "export fn start() u8 { const f: fn(*u8) u8 = (struct { fn get(p: *const u8) u8 { return p.* + ";
    const end = "; } }).get; return @import(\"std\").apply(f); }";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, bool }{
        .{ head ++ "1" ++ end, 14, false },
        .{ head ++ "2" ++ end, 15, true },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 10;" },
        }, step[1]);
        try testing.expectEqual(step[2], s.committed.?.cached != null);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure reuses pending generics with spare inherited quota in either direction" {
    const lib =
        \\pub fn format(comptime label: []const u8) u8 {
        \\    @setEvalBranchQuota(label.len * 4000);
        \\    return other() + convert(u8, label.len);
        \\}
        \\fn other() u8 { return @import("leaf.zig").n; }
        \\fn convert(comptime T: type, n: T) T { return n + 1; }
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    inline for (.{ "four", "longer", "xyz", "ab" }, 0..) |label, i| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = "export fn start() u8 { return @import(\"std\").format(\"" ++ label ++ "\"); }" },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 10;" },
        }, 11 + label.len);
        try testing.expectEqual(i == 1 or i == 2, s.committed.?.cached != null);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure rejects insufficient pending quota even through another generic" {
    const head = "export fn start() u8 { return @import(\"std\").format(";
    const loop = "inline for (0..8193) |_| {} return n;";
    inline for (.{ loop, "return inner(T, n);" }) |body| {
        const lib =
            \\pub fn format(comptime label: []const u8) u8 {
            \\    @setEvalBranchQuota(8191 + label.len);
            \\    return other() + convert(u8, label.len);
            \\}
            \\fn other() u8 { return @import("leaf.zig").n; }
            \\fn convert(comptime T: type, n: T) T {
        ++ body ++ " } fn inner(comptime T: type, n: T) T { " ++ loop ++ " }";
        var seed = Session.init(testing.allocator);
        defer seed.deinit();
        const leaf = "pub const n: u8 = 10;";
        try checkDiskImage(&seed, &.{}, &.{
            .{ .path = "root.zig", .bytes = head ++ "\"abc\"); }" },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = leaf },
        }, 13);
        var pool = std.heap.ArenaAllocator.init(testing.allocator);
        defer pool.deinit();
        const saved = try seed.saveDeclarations(pool.allocator(), 4096);
        // The exact grant still admits a new specialization with the same length.
        var same = Session.init(testing.allocator);
        defer same.deinit();
        try checkDiskImage(&same, saved, &.{
            .{ .path = "root.zig", .bytes = head ++ "\"xyz\"); }" },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = leaf },
        }, 13);
        try testing.expect(same.committed.?.cached != null);
        for ([_][]const u8{ &.{}, saved }) |previous| {
            var s = Session.init(testing.allocator);
            defer s.deinit();
            _ = try s.request("root.zig", "start");
            s.restoreDeclarations(previous);
            _ = try s.supplyAndGenerate(head ++ "\"a\"); }");
            try testing.expectEqualStrings("std:leaf.zig", (try s.supplyAndGenerate(lib)).?);
            try testing.expectError(error.BranchQuotaExceeded, s.supplyAndGenerate(leaf));
            try testing.expectEqual(8192, s.diagnostic.?.reason.branch_quota);
        }
    }
}

test "library closure validates a shared specialization separately from an edited one" {
    const lib =
        \\pub const Kind = enum { x, y, z };
        \\pub fn value(comptime kind: Kind) u8 { return switch (kind) { .x => 1, .y => 2, .z => 4 }; }
        \\pub fn other() u8 { return value(.x) + @import("leaf.zig").n; }
    ;
    const head = "export fn start() u8 { const lib = @import(\"std\"); return lib.other() + lib.value(.";
    const mid = ") + lib.value(.";
    const end = "); }";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, bool }{
        .{ head ++ "x" ++ mid ++ "y" ++ end, 14, false },
        .{ head ++ "x" ++ mid ++ "z" ++ end, 16, true },
        .{ head ++ "y" ++ mid ++ "z" ++ end, 17, false },
        .{ head ++ "x" ++ mid ++ "z" ++ end, 16, false },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 10;" },
        }, step[1]);
        try testing.expectEqual(step[2], s.committed.?.cached != null);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure keeps a shared enum label local to each caller" {
    const lib =
        \\pub const Kind = enum {
        \\    a, b, c,
        \\    pub fn text(comptime self: Kind) []const u8 {
        \\        return switch (self) { .a => "alpha", .b => "beta", .c => "gamma" };
        \\    }
        \\};
        \\pub fn other() u8 { return Kind.b.text()[0] + @import("leaf.zig").n; }
    ;
    const call = "export fn start() u8 { const lib = @import(\"std\"); return lib.other() + lib.Kind.";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    for ([_]bool{ false, true }) |reverse| {
        var saved: []const u8 = &.{};
        for ([_]bool{ false, true }, 0..) |next, i| {
            var s = Session.init(testing.allocator);
            defer s.deinit();
            const shared = next != reverse;
            try checkDiskImage(&s, saved, &.{
                .{ .path = "root.zig", .bytes = if (shared) call ++ "b.text()[0]; }" else call ++ "a.text()[0]; }" },
                .{ .path = "std:std.zig", .bytes = lib },
                .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 1;" },
            }, if (shared) 197 else 196);
            try testing.expectEqual(i != 0, s.committed.?.cached != null);
            saved = try s.saveDeclarations(pool.allocator(), 4096);
        }
    }
}

test "library closure rejects a string specialization moving into or out of the saved tail" {
    const lib =
        \\pub fn letter(comptime s: []const u8) u8 { return s[0]; }
        \\pub fn other() u8 { return letter("b") + @import("leaf.zig").n; }
    ;
    const call = "export fn start() u8 { const lib = @import(\"std\"); return lib.other() + lib.letter(";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, bool }{
        .{ call ++ "\"a\"); }", 196, false },
        .{ call ++ "\"c\"); }", 198, true },
        .{ call ++ "\"b\"); }", 197, false },
        .{ call ++ "\"a\"); }", 196, false },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 1;" },
        }, step[1]);
        try testing.expectEqual(step[2], s.committed.?.cached != null);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure survives adding and removing a private import before std" {
    const direct = "export fn start() u8 { return @import(\"std\").read(); }";
    const indirect = "export fn start() u8 { return @import(\"a.zig\").mark(); }";
    const mark = "pub fn mark() u8 { return @import(\"std\").read() +% 10; }";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { ?[:0]const u8, u8, bool }{
        .{ null, 1, false },
        .{ mark, 11, true },
        .{ null, 1, true },
        .{ "const E = error{Earlier};" ++ mark, 12, false },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        var inputs = [_]Session.Source{
            .{ .path = "root.zig", .bytes = indirect },
            .{ .path = "a.zig", .bytes = step[0] orelse "" },
            .{ .path = "std:std.zig", .bytes = "pub fn read() u8 { return @import(\"leaf.zig\").code(); }" },
            .{ .path = "std:leaf.zig", .bytes = "pub fn code() u8 { return @intCast(@intFromError(error.Alpha)); }" },
        };
        if (step[0] == null) inputs[1] = .{ .path = "root.zig", .bytes = direct };
        try checkDiskImage(&s, saved, inputs[@intFromBool(step[0] == null)..], step[1]);
        try testing.expectEqual(step[2], s.committed.?.cached != null);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure reuses the tail when a private specialization stops owning a string" {
    const lib =
        \\pub fn extra(comptime text: []const u8) u8 { return byte(text); }
        \\pub fn shared(comptime text: []const u8) u8 { return Table.base() + byte(text); }
        \\const Table = struct { fn base() u8 { return @import("leaf.zig").n; } };
        \\fn byte(s: []const u8) u8 { return s[0]; }
    ;
    const head = "export fn start() u8 { return @import(\"std\").shared(\"b\")";
    const with = head ++ " + @import(\"a.zig\").mark(); }";
    const without = head ++ "; }";
    const mark = "pub fn mark() u8 { return @import(\"std\").extra(\"a\"); }";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]bool{ true, false }) |imported| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        var inputs: std.ArrayList(Session.Source) = .empty;
        const a = pool.allocator();
        try inputs.append(a, .{ .path = "root.zig", .bytes = if (imported) with else without });
        if (imported) try inputs.append(a, .{ .path = "a.zig", .bytes = mark });
        try inputs.append(a, .{ .path = "std:std.zig", .bytes = lib });
        try inputs.append(a, .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 1;" });
        try checkDiskImage(&s, saved, inputs.items, if (imported) 196 else 99);
        if (imported) {
            saved = try s.saveDeclarations(a, 4096);
        } else {
            try testing.expect(s.committed.?.cached != null);
            try testing.expectEqual(2, s.committed.?.cached.?.group.image.atoms.len);
        }
    }
}

test "library closure rebinds private imports and checks the remaining sources" {
    const lib =
        \\pub fn render(comptime s: []const u8) u8 { return s[0] + other(); }
        \\fn other() u8 { return @import("leaf.zig").n; }
    ;
    const call = "export fn start() u8 { return @import(\"";
    const end = "\").mark(); }";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, []const u8, [:0]const u8, [:0]const u8, u8, bool }{
        .{ call ++ "a.zig" ++ end, "a.zig", "a", "1", 98, false },
        .{ call ++ "b.zig" ++ end, "b.zig", "b", "1", 99, true },
        .{ call ++ "c.zig" ++ end, "c.zig", "c", "2", 101, false },
    }) |step| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        const mark = try pool.allocator().printSentinel("pub fn mark() u8 {{ return @import(\"std\").render(\"{s}\"); }}", .{step[2]}, 0);
        const leaf = try pool.allocator().printSentinel("pub const n: u8 = {s};", .{step[3]}, 0);
        try checkDiskImage(&s, saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = step[1], .bytes = mark },
            .{ .path = "std:std.zig", .bytes = lib },
            .{ .path = "std:leaf.zig", .bytes = leaf },
        }, step[4]);
        try testing.expectEqual(step[5], s.committed.?.cached != null);
        saved = try s.saveDeclarations(pool.allocator(), 4096);
    }
}

test "library closure yields a short manifest to independent leaves" {
    const inputs = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "fn local() u8 { return 3; } export fn start() u8 { return local() + @import(\"std\").read(); }" },
        .{ .path = "std:std.zig", .bytes = "pub fn read() u8 { return @import(\"leaf.zig\").n; }" },
        .{ .path = "std:leaf.zig", .bytes = "pub const n: u8 = 7;" },
    };
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var seed = Session.init(testing.allocator);
    defer seed.deinit();
    try checkDiskImage(&seed, &.{}, &inputs, 10);
    const a = pool.allocator();
    const saved = try seed.saveDeclarations(a, 4096);
    const header = Seed.header_size;
    const end = header + @as(usize, std.mem.readInt(u32, saved[0..4], .little));
    try testing.expect(end > header and end < saved.len);
    for ([_]usize{ 0, 1, 3, 4, 7, 8, header - 1, header, end - 1, end, saved.len }) |limit| {
        const limited = try seed.saveDeclarations(a, limit);
        try testing.expect(limited.len <= limit);
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try checkDiskImage(&s, limited, &inputs, 10);
        try testing.expectEqual(if (limit >= end) @as(usize, 2) else 3, s.committed.?.files.parsed);
        if (limit == end - 1) {
            // Changing the lazy constant leaves only local() reusable.
            var changed = inputs;
            changed[2].bytes = "pub const n: u8 = 11;";
            _ = try diskRevision(a, limited, &changed, 14, 1);
        }
    }
    _ = try diskRevision(a, saved[0 .. end - 1], &inputs, 10, 0);
}

test "library replay follows method calls and rebinds literals after application edits" {
    const lib =
        \\const Box = struct {
        \\    fn read(s: []const u8, i: usize) u8 { return s[i]; }
        \\};
        \\pub fn letter(i: usize) u8 { return Box.read("ab", i); }
        \\pub fn extra() u8 { return if (@hasDecl(@import("root"), "flag")) 9 else 3; }
        \\pub fn count() u8 { return @import("root").n; }
    ;
    const root = "const std = @import(\"std\"); export fn start() u8 { return std.letter(1) + std.extra() + std.count(); }";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, [:0]const u8, u8, usize }{
        .{ root ++ "pub const n: u8 = 2;", lib, 103, 0 },
        .{ root ++ "pub const n: u8 = 6;", lib, 107, 3 },
        .{ root ++ "pub const n: u8 = 7; pub const flag = false;", lib, 114, 2 },
        .{ root ++ "pub const n: u8 = 8; pub const flag = true;", lib, 115, 3 },
        .{ root ++ "pub const n: u8 = 8;", "\n" ++ lib, 109, 0 },
    }) |step| {
        const source, const library, const expected, const reused = step;
        const inputs = [_]Session.Source{ .{ .path = "root.zig", .bytes = source }, .{ .path = "std:std.zig", .bytes = library } };
        saved = try diskRevision(pool.allocator(), saved, &inputs, expected, reused);
    }
    _ = try diskRevision(pool.allocator(), saved, &.{
        .{ .path = "root.zig", .bytes = "const num = @import(\"num.zig\");" ++ root ++ "pub const n = num.n;" },
        .{ .path = "num.zig", .bytes = "pub const n: u8 = 10;" },
        .{ .path = "std:std.zig", .bytes = "\n" ++ lib },
    }, 111, 3);
}

test "library replay survives reordered files but not changed inputs or folded error numbers" {
    const lib =
        \\pub const a = @import("a.zig");
        \\pub const b = @import("b.zig");
        \\pub fn read() u8 { return a.n * 2 + b.n; }
    ;
    const head = "const std = @import(\"std\"); export fn start() u8 { return ";
    const tail = " + std.read() + @as(u8, @intCast(std.a.folded())); }";
    const folded = "pub fn folded() u16 { return @intFromError(error.Alpha); }";
    const a: Session.Source = .{ .path = "std:a.zig", .bytes = folded ++ "pub const n: u8 = 3;" };
    const b: Session.Source = .{ .path = "std:b.zig", .bytes = "const E = error{Beta}; pub const n: u8 = 7;" };
    const changed: Session.Source = .{ .path = a.path, .bytes = folded ++ "pub const n: u8 = 5;" };
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, Session.Source, Session.Source, u8, usize }{
        .{ head ++ "std.a.n + std.b.n" ++ tail, a, b, 24, 0 },
        .{ head ++ "std.b.n + std.a.n" ++ tail, b, a, 25, 1 },
        .{ head ++ "std.a.n + std.b.n" ++ tail, changed, b, 30, 0 },
        // The same source bytes assigned to different paths change read().
        .{ head ++ "std.a.n + std.b.n + std.read(); }", .{ .path = a.path, .bytes = b.bytes }, .{ .path = b.path, .bytes = changed.bytes }, 31, 0 },
    }) |step| {
        saved = try diskRevision(pool.allocator(), saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
            step[1],
            step[2],
        }, step[3], step[4]);
    }
}

test "library replay rebinds runtime errors but recomputes folded codes" {
    const lib =
        \\fn letter(e: anyerror) u8 { return @errorName(e)[0]; }
        \\pub fn initial(x: bool) u8 {
        \\    if (x) return letter(error.Alpha);
        \\    return letter(error.Beta);
        \\}
        \\pub fn folded() u16 { return @intFromError(error.Alpha); }
    ;
    const root = "const std = @import(\"std\"); export fn start() u8 { return @as(u8, @intCast(std.folded())) + std.initial(";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ "const E = error{Alpha,Beta};" ++ root ++ "true); }", 'A' + 1, 0 },
        .{ "const E = error{Beta,Alpha};" ++ root ++ "true); }", 'A' + 2, 2 },
        .{ "const E = error{Other,Beta,Alpha};" ++ root ++ "false); }", 'B' + 3, 2 },
    }) |step| {
        saved = try diskRevision(pool.allocator(), saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
        }, step[1], step[2]);
    }
}

test "library replay restores separate method instances and follows only demanded specializations" {
    const lib =
        \\const Box = struct {
        \\    fn plus(comptime T: type, comptime bias: T, x: T) T { return x + bias; }
        \\};
        \\pub fn pair(x: u8) u8 { return Box.plus(u8, 2, x) + Box.plus(u8, 7, x); }
        \\pub fn single(comptime bias: u8, x: u8) u8 { return Box.plus(u8, bias, x); }
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ "pair(10)", 29, 0 },
        .{ "pair(14)", 37, 3 },
        .{ "single(7, 8)", 15, 1 },
        .{ "single(7, 11)", 18, 2 },
        .{ "single(2, 11)", 13, 0 },
    }) |step| {
        const call, const expected, const reused = step;
        const root = try pool.allocator().printSentinel("export fn start() u8 {{ return @import(\"std\").{s}; }}", .{call}, 0);
        saved = try diskRevision(pool.allocator(), saved, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "std:std.zig", .bytes = lib },
        }, expected, reused);
    }
}

test "library replay restores an unqueued closed factory method" {
    const lib =
        \\const Kind = enum { sequence, scalar };
        \\fn Iterator(comptime T: type, comptime kind: Kind) type {
        \\    return struct {
        \\        buffer: []const T,
        \\        index: ?usize,
        \\        delimiter: switch (kind) { .sequence => []const T, .scalar => T },
        \\        const Self = @This();
        \\        fn next(self: *Self) T { return self.buffer[self.index.?] + self.delimiter[0]; }
        \\    };
        \\}
        \\pub fn run(i: usize) u8 {
        \\    var it: Iterator(u8, .sequence) = .{ .buffer = "ab", .index = i, .delimiter = "!" };
        \\    return it.next();
        \\}
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_][:0]const u8{ "0", "1" }, 0..) |index, i| {
        const root = try pool.allocator().printSentinel("export fn start() u8 {{ return @import(\"std\").run({s}); }}", .{index}, 0);
        saved = try diskRevision(pool.allocator(), saved, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "std:std.zig", .bytes = lib },
        }, @intCast(130 + i), 2 * i);
    }
}

test "library replay misses a factory method when an application field changes transitively" {
    const lib =
        \\pub fn Box(comptime T: type) type {
        \\    return struct {
        \\        key: u8,
        \\        pub fn read(self: *@This(), item: T) u8 { return self.key + item.tag; }
        \\    };
        \\}
    ;
    const root =
        \\const lib = @import("std");
        \\const Item = struct { a: Word, b: Word, c: Word, tag: u8 };
        \\export fn start() u8 {
        \\    var box: lib.Box(Item) = .{ .key = 1 };
        \\    return box.read(.{ .a = 1, .b = 2, .c = 3, .tag = 41 });
        \\}
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_][:0]const u8{ root ++ "const Word = u32;", root ++ "const Word = u64;" }) |source| {
        saved = try diskRevision(pool.allocator(), saved, &.{
            .{ .path = "root.zig", .bytes = source },
            .{ .path = "std:std.zig", .bytes = lib },
        }, 42, 0);
    }
}

test "library replay rebinds named record arguments and invalidates changed layouts" {
    const lib =
        \\const Item = struct { value: Word };
        \\pub fn width(comptime T: type) u8 { return @sizeOf(T); }
        \\fn read(item: anytype) u8 { return @intCast(item.value); }
        \\pub fn run(n: u8) u8 { return width(Item) + read(Item{ .value = n }); }
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, [:0]const u8, u8, usize }{
        .{ "10", lib ++ "const Word = u16;", 12, 0 },
        .{ "13", lib ++ "const Word = u16;", 15, 3 },
        .{ "14", lib ++ "const Word = u32;", 18, 0 },
    }) |step| {
        const n, const library, const expected, const reused = step;
        const root = try pool.allocator().printSentinel("export fn start() u8 {{ return @import(\"std\").run({s}); }}", .{n}, 0);
        saved = try diskRevision(pool.allocator(), saved, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "std:std.zig", .bytes = library },
        }, expected, reused);
    }
    const app = "export fn start() u8 { return @import(\"std\").width(Item); }";
    for ([_][:0]const u8{ app ++ "const Item = struct { value: u16 };", app ++ "const Item = struct { value: u32 };" }, [_]u8{ 2, 4 }) |root, expected| {
        saved = try diskRevision(pool.allocator(), saved, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "std:std.zig", .bytes = lib ++ "const Word = u32;" },
        }, expected, 0);
    }
}

test "library replay checks each public root name and keeps value reads broad" {
    const lib =
        \\const root = @import("root");
        \\pub fn flags() u8 {
        \\    const a: u8 = if (@hasDecl(root, "panic")) 8 else 1;
        \\    return a + @as(u8, if (@hasDecl(root, "options")) 4 else 2);
        \\}
        \\pub fn value() u8 { return if (@hasDecl(root, "options")) root.options else 0; }
    ;
    const root = "const std = @import(\"std\"); export fn start() u8 { return std.flags() + std.value(); }";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ root, 3, 0 },
        .{ root ++ "const options: u8 = 7;", 3, 2 },
        .{ root ++ "pub const options: u8 = 7;", 12, 0 },
        .{ root ++ "pub const options: u8 = 9;", 14, 1 },
        .{ root ++ "pub const options: u8 = 9; pub const panic = false;", 21, 0 },
        .{ root ++ "pub const options: u8 = 9; const panic = false;", 14, 0 },
    }) |step| {
        saved = try diskRevision(pool.allocator(), saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "std:std.zig", .bytes = lib },
        }, step[1], step[2]);
    }
}

test "library replay guards root options for generic calls with byte string tuples" {
    const lib =
        \\pub fn format(comptime fmt: []const u8, args: anytype) u8 {
        \\    return @import("root").depth + @as(u8, @intCast(fmt.len + args[0].len));
        \\}
    ;
    const root = "export fn start() u8 { return @import(\"app.zig\").run(); } pub const depth: u8 = ";
    const app = "pub fn run() u8 { return @import(\"std\").format(\"{s}\", .{\"abc\"}) + ";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, [:0]const u8, u8, usize }{
        .{ root ++ "7;", app ++ "1; }", 14, 0 },
        // The entry reads only run's prototype. The formatter reads depth.
        .{ root ++ "7;", app ++ "2; }", 15, 2 },
        .{ root ++ "9;", app ++ "2; }", 17, 1 },
    }) |step| {
        saved = try diskRevision(pool.allocator(), saved, &.{
            .{ .path = "root.zig", .bytes = step[0] },
            .{ .path = "app.zig", .bytes = step[1] },
            .{ .path = "std:std.zig", .bytes = lib },
        }, step[2], step[3]);
    }
}

test "library replay guards root values read only by an unread field" {
    const lib =
        \\const S = struct { a: u8, n: u8 };
        \\const settings: S = .{ .a = @import("root").depth, .n = 5 };
        \\pub fn first() u8 { return settings.n; }
        \\pub fn second() u8 { return settings.n + 1; }
    ;
    const both = "export fn start() u8 { return @import(\"std\").first() + @import(\"std\").second(); } pub const depth = ";
    const one = "export fn start() u8 { return @import(\"std\").second(); } pub const depth = ";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const library: Session.Source = .{ .path = "std:std.zig", .bytes = lib };
    const saved = try diskRevision(pool.allocator(), &.{}, &.{ .{ .path = "root.zig", .bytes = both ++ "7;" }, library }, 11, 0);
    // The second reader reused the first one's check, not its dependencies.
    for ([_][:0]const u8{ both ++ "300;", one ++ "300;" }) |root| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        _ = try s.request("root.zig", "start");
        s.restoreDeclarations(saved);
        try testing.expectEqualStrings(library.path, (try s.supplyAndGenerate(root)).?);
        try testing.expectError(error.OutOfRange, s.supplyAndGenerate(lib));
    }
    _ = try diskRevision(pool.allocator(), saved, &.{ .{ .path = "root.zig", .bytes = one ++ "8;" }, library }, 6, 0);
}

test "library replay restores aggregate literals and private callbacks in binding order" {
    const lib =
        \\const T = struct { a: *const fn() u8 = left, b: *const fn() u8, n: u8 };
        \\const R = struct { ops: *const T };
        \\fn left() u8 { return 19; }
        \\fn right() u8 { return 83; }
        \\fn ops() R { return .{ .ops = &T{ .n = 2, .b = &right } }; }
        \\fn names() []const []const u8 { return &.{ "a", "a\x00b" }; }
        \\pub fn read(i: usize, text: []const u8) u8 {
        \\    const p = ops().ops;
        \\    const s = names()[i];
        \\    if (s.ptr != text.ptr) return 1;
        \\    return p.b() - p.a() + p.n + @as(u8, @intCast(s.len));
        \\}
    ;
    const root = "const std = @import(\"std\"); export fn start() u8 { return std.read(";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ root ++ "0, \"a\"); }", 67, 0 },
        .{ root ++ "1, \"a\\x00b\"); }", 69, 5 },
        .{ root ++ "0, \"a\"); }", 67, 5 },
    }) |step| {
        const source, const expected, const reused = step;
        saved = try diskRevision(pool.allocator(), saved, &.{
            .{ .path = "root.zig", .bytes = source },
            .{ .path = "std:std.zig", .bytes = lib },
        }, expected, reused);
    }
    _ = try diskRevision(pool.allocator(), saved, &.{
        .{ .path = "root.zig", .bytes = root ++ "0, \"a\"); }" },
        .{ .path = "std:std.zig", .bytes = "\n" ++ lib },
    }, 67, 2);
}

test "library replay inserts named children before their table and shares later literals" {
    const lib =
        \\const R = struct { n: u8, name: []const u8 };
        \\const Items = struct {
        \\    pub const a: R = .{ .n = 42, .name = "xyz" };
        \\    pub const b: R = .{ .n = 4, .name = "abc" };
        \\};
        \\fn list(comptime T: type) []const *const R {
        \\    const names = @typeInfo(T).@"struct".decl_names;
        \\    var ptrs: [names.len]*const R = undefined;
        \\    for (names, 0..) |name, i| ptrs[i] = &@field(T, name);
        \\    const final = ptrs;
        \\    return &final;
        \\}
        \\pub fn read(i: usize) u8 {
        \\    const rows = comptime list(Items);
        \\    if (rows[0] != &Items.a) return 0;
        \\    if (rows[1].name.ptr != "abc".ptr) return 1;
        \\    return rows[i].n + rows[i].name[2];
        \\}
    ;
    const root = "export fn start() u8 { return @import(\"std\").read(";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ root ++ "0); }", 164, 0 },
        .{ root ++ "1); }", 103, 1 },
    }) |step| {
        const source, const expected, const hits = step;
        saved = try diskRevision(pool.allocator(), saved, &.{
            .{ .path = "root.zig", .bytes = source },
            .{ .path = "std:std.zig", .bytes = lib },
        }, expected, hits);
    }
}

test "library replay keeps callback order when the first table user disappears" {
    const lib =
        \\const T = struct { get: *const fn () u8 };
        \\const table: T = .{ .get = read };
        \\fn read() u8 { return 19; }
        \\fn more() u8 { return 4; }
        \\pub fn first() u8 { return table.get(); }
        \\pub fn second() u8 { return table.get() + more(); }
    ;
    const root = "const std = @import(\"std\"); export fn start() u8 { return ";
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const saved = try diskRevision(pool.allocator(), &.{}, &.{
        .{ .path = "root.zig", .bytes = root ++ "std.first() + std.second(); }" },
        .{ .path = "std:std.zig", .bytes = lib },
    }, 42, 0);
    _ = try diskRevision(pool.allocator(), saved, &.{
        .{ .path = "root.zig", .bytes = root ++ "std.second(); }" },
        .{ .path = "std:std.zig", .bytes = lib },
    }, 23, 3);
}

test "library replay remembers root reads before lazy imports restart analysis" {
    const read =
        \\const root = @import("root");
        \\pub fn read() u8 {
        \\    const E = @Enum(u8, .exhaustive, labels: {
        \\        var names: [2][]const u8 = undefined;
        \\        names[0] = if (root.flip) "b" else "a";
        \\        names[1] = if (root.flip) "a" else "b";
        \\        break :labels &names;
        \\    }, &.{ 9, 33 });
        \\    return @backingInt(E.a) + @import("a.zig").n + @import("b.zig").n;
        \\}
    ;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    inline for (.{ true, false }) |flip| {
        const flag = if (flip) "true" else "false";
        saved = try diskRevision(pool.allocator(), saved, &.{
            .{ .path = "root.zig", .bytes = "pub const flip = " ++ flag ++ "; export fn start() u8 { return @import(\"std\").read(); }" },
            .{ .path = "std:std.zig", .bytes = read },
            .{ .path = "std:a.zig", .bytes = "pub const n: u8 = 2;" },
            .{ .path = "std:b.zig", .bytes = "pub const n: u8 = 3;" },
        }, if (flip) 38 else 14, 0);
    }
}

test "an evaluated caller keeps its relocations across callee pointer stores" {
    const caller =
        \\const Sink = struct { saved: []const u8 };
        \\export fn start() u8 {
        \\    var sink = Sink{ .saved = "" };
        \\    return lend(&sink);
        \\}
        \\fn lend(sink: *Sink) u8 {
        \\    var bytes = [_]u8{ 7, comptime value() };
        \\    return read(sink, &bytes);
        \\}
    ;
    const read = "fn read(sink: *Sink, bytes: []const u8) u8 {";
    const safe = caller ++ read ++ "_ = sink; return bytes[1]; }";
    const first = "fn value() u8 { return 42; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, safe ++ first, "start", 42);
    const unit = s.committed.?.units.get("root.zig:lend").?;
    try testing.expect(unit.evaluated);
    try testing.expectEqual(1, unit.relocations.len);
    try testing.expectEqual(0, unit.dependencies.len);
    try tests.checkSource(&s, caller ++ read ++ "sink.saved = bytes; return sink.saved[0]; }" ++ first, "start", 7);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, safe ++ first, "start", 42);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, safe ++ first, "start", 42);
    try testing.expectEqual(3, s.committed.?.reused);
    try tests.checkSource(&s, safe ++ "fn value() u8 { return 13; }", "start", 13);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "a suspended namespace check retains its owner across edits and cancellation" {
    const local = "const Local = struct { const Word = ";
    const body =
        \\; fn read() u8 { return @sizeOf(Word) * 10; } };
        \\export fn start() u8 { return Local.read() + @import("lib.zig").Remote.read(); }
    ;
    const remote = "pub const Remote = struct { ";
    const check =
        \\comptime { if (@import("std").limit < @sizeOf(Word)) @compileError("too wide"); }
        \\pub fn read() u8 { return @sizeOf(Word); }
    ;
    const narrow = remote ++ "const Word = u16;" ++ check ++ "};";
    const wide = remote ++ check ++ "const Word = u32; };";
    const limit = "pub const limit: u8 = 2;";
    const first = local ++ "u8" ++ body;
    const second = local ++ "u16" ++ body;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const original = [_]Session.Source{
        .{ .path = "root.zig", .bytes = first },
        .{ .path = "lib.zig", .bytes = narrow },
        .{ .path = "std:std.zig", .bytes = limit },
    };
    try tests.checkFiles(&s, &original, "start", 12);
    try testing.expectEqual(0, s.committed.?.reused);
    const old = s.committed.?;
    var files = original;
    files[0].bytes = second;
    files[1].bytes = wide;
    for ([_]error{ MissingFile, Canceled, ComptimeError }{ error.MissingFile, error.Canceled, error.ComptimeError }) |err| {
        if (err == error.Canceled) {
            _ = try s.request("root.zig", "start");
            try testing.expectEqualStrings("lib.zig", (try s.supply(second)).?);
            try testing.expectEqualStrings("std:std.zig", (try s.supply(wide)).?);
            s.cancel();
        } else {
            const inputs = if (err == error.MissingFile) files[0..2] else &files;
            var fresh = Session.init(s.gpa);
            defer fresh.deinit();
            try testing.expectError(err, fresh.beginFiles(inputs, "start"));
            try testing.expectError(err, s.beginFiles(inputs, "start"));
            try testing.expectEqualDeep(fresh.diagnostic, s.diagnostic);
        }
        try testing.expect(s.state == .idle);
        try testing.expectEqual(old.units.values().ptr, s.committed.?.units.values().ptr);
        try testing.expectEqual(old.reused, s.committed.?.reused);
        for (original) |src| try testing.expectEqualStrings(src.bytes, s.committed.?.files.by_path.get(src.path).?.program.tree.source);
    }
    try testing.expectEqualStrings("too wide", s.diagnostic.?.reason.lowering);
    try tests.checkFiles(&s, &original, "start", 12);
    try testing.expectEqual(null, s.diagnostic);
    try testing.expectEqual(3, s.committed.?.reused);
    files[1].bytes = narrow;
    try tests.checkFiles(&s, &files, "start", 22);
    try testing.expectEqual(2, s.committed.?.reused);
    files[1].bytes = wide;
    files[2].bytes = "pub const limit: u8 = 4;";
    try tests.checkFiles(&s, &files, "start", 24);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "lazy replay stops at the changed importer and keeps only eager exports" {
    // The unused eager import supplies the entry. The lazy export would collide.
    const prefix = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const unused = @import(\"entry.zig\");" },
        .{ .path = "entry.zig", .bytes = "export fn main() u8 { return @import(\"std\").api.read(); }" },
        .{ .path = "std:std.zig", .bytes =
        \\export fn main() u8 { return 99; }
        \\pub const api = @import("middle.zig");
        },
    };
    const source = "pub fn read() u8 { return @import(\"leaf.zig\").value; }";
    const embedded = "pub fn read() u8 { return @embedFile(\"data.zig\")[0]; }";
    const leaf: Session.Source = .{ .path = "std:leaf.zig", .bytes = "pub const value: u8 = 17;" };
    const data: Session.Source = .{ .path = "std:data.zig", .bytes = "\x00" };
    const Step = struct {
        last: Session.Source,
        action: enum { build, missing, cancel, relink } = .build,
        reused: usize = 0,
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    steps: for ([_]Step{
        .{ .last = leaf },
        .{ .last = leaf, .action = .missing },
        .{ .last = data, .action = .cancel },
        .{ .last = leaf, .action = .relink, .reused = 2 },
        .{ .last = data, .reused = 1 },
        .{ .last = .{ .path = data.path, .bytes = "\xff" }, .reused = 2 },
    }) |step| {
        const bytes = std.mem.eql(u8, step.last.path, data.path);
        const files = prefix ++ [_]Session.Source{
            .{ .path = "std:middle.zig", .bytes = if (bytes) embedded else source },
            step.last,
        };
        if (step.action == .missing) {
            try testing.expectError(error.MissingFile, s.beginFiles(files[0 .. files.len - 1], "main"));
            continue;
        }
        var request: ?[]const u8 = try s.request("root.zig", "main");
        for (files, 0..) |file, i| {
            const last = i == files.len - 1;
            try testing.expectEqualStrings(file.path, request.?);
            try testing.expectEqual(bytes and last, s.wantsBytes());
            if (step.action == .relink) try testing.expectEqual(0, s.state.discovering.snapshot.units.count());
            if (step.action == .cancel and last) {
                s.cancel();
                continue :steps;
            }
            request = try s.supplyAndGenerate(file.bytes);
        }
        try testing.expectEqual(null, request);
        try testing.expectEqual(step.action == .relink, s.state == .relink);
        const image = try s.finish();
        defer s.gpa.free(image);
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        const clean = try fresh.compileFiles(&files, "main");
        defer s.gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
        try testing.expectEqual(step.reused, s.committed.?.reused);
    }
}

test "conditional record defaults resolve the selected declaration literal" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const disabled = false;
        \\const Parent = struct {
        \\    child: if (disabled) void else Child = if (disabled) {} else .init,
        \\};
        \\export fn start() u8 {
        \\    var p: Parent = .{};
        \\    p.child.n += 1;
        \\    return p.child.n;
        \\}
    ;
    try tests.checkSource(&s, "const Child = struct { n: u8, pub const init: Child = .{ .n = 42 }; };" ++ body, "start", 43);
    try testing.expectError(error.MissingMember, s.compile("const Child = struct { n: u8 };" ++ body, "start"));
}

test "copying a conditional field skips void and preserves the selected nested record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Child = struct {
        \\    n: if (disabled) u16 else u8,
        \\    pub const init: Child = .{ .n = 26 };
        \\};
        \\const Parent = struct {
        \\    child: if (disabled) void else Child = if (disabled) {} else .init,
        \\    x: u8,
        \\};
        \\fn snapshot(p: anytype) u8 { return consume(p.*); }
        \\fn consume(copy: anytype) u8 {
        \\    return copy.x + (if (disabled) 0 else copy.child.n);
        \\}
        \\export fn start() u8 {
        \\    var p: Parent = .{ .x = 16 };
        \\    return snapshot(&p);
        \\}
    ;
    try tests.checkSource(&s, "const disabled = true;" ++ body, "start", 16);
    try tests.checkSource(&s, "const disabled = false;" ++ body, "start", 42);
}

test "conditional record copies preserve scalar fields alongside local pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "[]u8", "&.{}", "[_]u8{26}", "[0]" },
        .{ "*u8", "undefined", "@as(u8, 26)", ".*" },
    }) |case| {
        const head = "const Child = struct { bytes: " ++ case[0] ++ ", pub const init: Child = .{ .bytes = " ++ case[1] ++ " }; };\n" ++
            \\const disabled = false;
            \\const Parent = struct {
            \\    child: if (disabled) void else Child = if (disabled) {} else .init,
            \\    x: u8,
            \\};
        ;
        const local = "var bytes = " ++ case[2] ++ "; var p: Parent = .{ .child = .{ .bytes = &bytes }, .x = 16 };";
        try tests.checkSource(&s, head ++ "export fn start() u8 {" ++ local ++ "return snapshot(&p); }" ++
            "fn snapshot(p: anytype) u8 { return consume(p.*); }" ++
            "fn consume(copy: anytype) u8 { return copy.x + copy.child.bytes" ++ case[3] ++ "; }", "start", 42);
        try tests.checkSource(&s, head ++
            "export fn start() u8 { var out: Parent = undefined; publish(&out); return out.x; }" ++
            "fn publish(out: *Parent) void {" ++ local ++ "out.* = (&p).*; }", "start", 16);
    }
}

test "a double pointer accepts an edited lookup returning a local record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Lib = @import("lib.zig");
        \\fn slot(raw: *usize) **Lib.Box(u32) { return @ptrCast(raw); }
        \\fn update(raw: *usize, saved: *u32) void {
        \\    const out = slot(raw);
        \\    var key: u32 = 17;
        \\    const next = lookup(&key, saved);
        \\    out.* = next;
        \\}
        \\export fn start() u32 {
        \\    var raw: usize = 0;
        \\    var saved: u32 = 42;
        \\    update(&raw, &saved);
        \\    return slot(&raw).*.n;
        \\}
        \\fn lookup(key: *u32, saved: *u32) *Lib.Box(u32) {
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = body ++ "_ = key; return @ptrCast(saved); }" },
        .{ .path = "lib.zig", .bytes = "pub fn Box(comptime T: type) type { return extern struct { n: T }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = body ++ "_ = saved; return @ptrCast(key); }";
    testing.allocator.free(try s.compileFiles(&files, "start"));
}

test "a fallible lookup can return its stack argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Node = struct { n: u32 };
        \\const Holder = struct { current: ?*Node = null, bytes: [@sizeOf(Node)]u8 };
        \\var saved = Node{ .n = 42 };
        \\fn update(h: *Holder) !void {
        \\    var key = Node{ .n = 17 };
        \\    const next = try lookup(&key);
        \\    h.current = next;
        \\}
        \\export fn start() u32 {
        \\    var h: Holder = undefined;
        \\    update(&h) catch return 0;
        \\    return h.current.?.n;
        \\}
        \\fn lookup(key: *Node) error{Missing}!*Node {
        \\    if (key.n == 0) return error.Missing;
    ;
    try tests.checkSource(&s, body ++ "return &saved; }", "start", 42);
    testing.allocator.free(try s.compile(body ++ "return key; }", "start"));
}

test "a nested method result compiles identically after pointer source edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Leaf = struct { n: u32 };
        \\const Node = struct {
        \\    leaf: Leaf,
        \\    fn get(self: *Node) *Leaf { return &self.leaf; }
        \\};
        \\const View = struct { ptr: *Leaf };
        \\const Holder = struct { header: u64, view: View, bytes: [@sizeOf(Node)]u8 };
        \\var saved = Node{ .leaf = .{ .n = 42 } };
        \\var published: usize = 0;
        \\fn update(h: *Holder) !void {
        \\    var key = Node{ .leaf = .{ .n = 17 } };
        \\    const next = try lookup(&key);
        \\    h.view = .{ .ptr = next.get() };
        \\}
        \\export fn start() u32 {
        \\    var h: Holder = undefined;
        \\    update(&h) catch return 0;
        \\    return h.view.ptr.n;
        \\}
        \\fn lookup(key: *Node) error{Missing}!*Node {
        \\    if (key.leaf.n == 0) return error.Missing;
    ;
    try tests.checkSource(&s, body ++ "return &saved; }", "start", 42);
    inline for (.{ "return key; }", "published = @intFromPtr(key); return &saved; }" }) |edit| {
        try tests.checkCompileOnly(&s, body ++ edit, "start");
    }
    try tests.checkSource(&s, body ++ "return &saved; }", "start", 42);
}

test "a dereferenced record copy compiles identically after slice source edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const View = struct { bytes: []const u8 };
        \\const Box = struct { ptr: *View };
        \\fn update(out: *View) void {
        \\    var bytes = [_]u8{17};
        \\    var view = View{ .bytes = choose(&bytes) };
        \\    const box = Box{ .ptr = &view };
        \\    out.* = box.ptr.*;
        \\}
        \\export fn start() u8 {
        \\    var out: View = undefined;
        \\    update(&out);
        \\    return out.bytes[0];
        \\}
        \\fn choose(bytes: []const u8) []const u8 {
        \\    if (bytes.len == 0) return "";
    ;
    try tests.checkSource(&s, body ++ "return \"*\"; }", "start", 42);
    inline for (.{ "return bytes; }", "return if (bytes[0] == 17) bytes else \"*\"; }" }) |edit| {
        try tests.checkCompileOnly(&s, body ++ edit, "start");
    }
    try tests.checkSource(&s, body ++ "return \"!\"; }", "start", 33);
}

test "borrow a writable slice descriptor without copying its bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn advance(p: *[]u8, n: usize) void { p.* = p.*[n..]; }
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 12, 4, 37, 9, 2 };
        \\    var view: []u8 = &buf;
        \\    advance(&view, 2);
        \\    if (view.len != 3) return 0;
        \\    view[0] += 5;
        \\    return buf[2];
        \\}
    ;
    try tests.checkSource(&s, body, "start", 42);
}

test "reassign a writable record slice descriptor to a subslice or local storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Item = struct { id: usize };
        \\export fn start() u8 {
        \\    var buf = [_]Item{ .{ .id = 7 }, .{ .id = 42 } };
        \\    var items: []Item = &buf;
        \\    trim(&items);
        \\    if (items.len != 1) return 0;
        \\    var box = Box{ .items = &buf };
        \\    trim(&box.items);
        \\    if (box.items.len != 1 or items[0].id != 42) return 0;
        \\    return @intCast(box.items[0].id);
        \\}
        \\const Box = struct { items: []Item };
        \\fn trim(items: *[]Item) void {
    ;
    try tests.checkSource(&s, body ++ "items.* = items.*[1..]; }", "start", 42);
    try tests.checkCompileOnly(&s, body ++ "var local = [_]Item{.{ .id = 9 }}; items.* = &local; }", "start");
}

test "borrow a field projected through a caller's tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Leaf = struct { n: u32 };
        \\const Data = struct { header: u64, leaf: Leaf };
        \\const U = union(enum) { data: Data, none };
        \\fn get(u: *U) *Leaf { return &u.data.leaf; }
        \\export fn start() u32 {
        \\    var u: U = .{ .data = .{ .header = 17, .leaf = .{ .n = 21 } } };
        \\    const v = get(&u);
        \\    v.n *= 2;
        \\    if (u.data.header != 17) return 0;
        \\    return u.data.leaf.n;
        \\}
    , "start", 42);
}

test "store a borrowed pointer in a tagged union without discarding const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Leaf = struct { n: u32 };
        \\const U = union(enum) { data: *Leaf, none };
        \\var obj = Leaf{ .n = 38 };
        \\export fn start() u32 {
        \\    var out: U = .none;
        \\    set(&out, &obj);
        \\    const leaf = out.data;
        \\    leaf.n += 4;
        \\    return obj.n;
        \\}
    ;
    try tests.checkSource(&s, body ++ "fn set(u: *U, p: *Leaf) void { u.* = .{ .data = p }; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(body ++ "fn set(u: *U, p: *const Leaf) void { u.* = .{ .data = p }; }", "start"));
}

test "conditional scalar defaults select one arm and respect explicit fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const R = struct { frames: usize = if (enabled) 7 else 0 };
        \\var global: R = .{};
        \\export fn start() u8 {
        \\    const a = R{};
        \\    const b = R{ .frames = 3 };
        \\    if (global.frames != a.frames) return 1;
        \\    return @intCast(a.frames * 10 + b.frames);
        \\}
    ;
    try tests.checkSource(&s, "const enabled = true;" ++ body, "start", 73);
    try tests.checkSource(&s, "const enabled = false;" ++ body, "start", 3);
    try testing.expectError(error.OutOfRange, s.compile(
        \\const R = struct { frames: u8 = if (true) 256 else 0 };
        \\export fn start() u8 {
        \\    const r = R{ .frames = 3 };
        \\    return r.frames;
        \\}
    , "start"));
}

test "record defaults follow enum and null aliases through failed edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\const E = enum(u8) { a = 4, b };
        \\const F = enum(u8) { a = 8, b };
        \\const pick = selected;
        \\const R = struct { tag: Alias = pick, n: ?u8 = initial };
        \\export fn start() u8 {
        \\    const r = R{};
        \\    return @backingInt(r.tag) + (r.n orelse 10);
        \\}
    ;
    const first = "const Alias = E; const initial = null;";
    const second = "const Alias = F; const initial = 0;";
    const typed = "const selected: E = .b;" ++ body;
    const qualified = "const selected = Alias.b;" ++ body;
    try tests.checkSource(&s, first ++ typed, "start", 15);
    try testing.expectError(error.TypeMismatch, s.compile(second ++ typed, "start"));
    try tests.checkSource(&s, first ++ typed, "start", 15);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, first ++ qualified, "start", 15);
    try tests.checkSource(&s, second ++ qualified, "start", 9);
}

test "a missing re-export rolls back the namespace gate and its reader together" {
    const root =
        \\const lib = @import("std");
        \\fn read() u8 { return lib.api.value; }
        \\export fn main() u8 { return if (@hasDecl(lib, "enabled")) read() else 3; }
    ;
    const Edit = struct {
        enabled: bool = true,
        right: bool = false,
        value: ?u8 = null,
    };
    const edits = [_]Edit{
        .{ .value = 17 },
        .{ .right = true },
        .{ .right = true, .value = 17 },
        .{ .right = true },
        .{ .right = true, .value = 41 },
        .{ .enabled = false },
        .{},
        .{ .enabled = false, .right = true },
        .{ .right = true },
        .{ .right = true, .value = 41 },
    };
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    var last_gate: ?bool = null;
    var last_read: ?u8 = null;
    for (edits, 0..) |edit, step| {
        errdefer print("step {d}: {any}\n", .{ step, edit });
        var lib: [96]u8 = undefined;
        var leaf: [48]u8 = undefined;
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "std:std.zig", .bytes = try std.mem.printSentinel(&lib,
                \\{s}const enabled = true;
                \\pub const api = @import("{s}");
            , .{ if (edit.enabled) "pub " else "", if (edit.right) "b.zig" else "a.zig" }, 0) },
            .{ .path = if (edit.right) "std:b.zig" else "std:a.zig", .bytes = if (edit.value) |v| try std.mem.printSentinel(&leaf, "pub const value: u8 = {d};", .{v}, 0) else "" },
        };
        const sources = if (edit.value == null) files[0..2] else &files;
        if (edit.enabled and edit.value == null) {
            try testing.expectError(error.MissingFile, s.beginFiles(sources, "main"));
            try testing.expect(s.state == .idle);
            continue;
        }

        try s.beginFiles(sources, "main");
        const snapshot = &s.state.building;
        const reader = "root.zig:read";
        const units: usize = if (edit.enabled) 2 else 1;
        try testing.expectEqual(units, snapshot.units.count());
        try testing.expectEqual(edit.enabled, snapshot.units.contains(reader));
        try testing.expectEqual(edit.enabled, snapshot.files.by_path.contains(files[2].path));
        try testing.expectEqual(units + 1, snapshot.files.by_path.count());
        const main_hit = snapshot.units.get("main").?.state == .done;
        const read_hit = edit.enabled and snapshot.units.get(reader).?.state == .done;
        try s.generate();
        const image = try s.finish();
        defer s.gpa.free(image);
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        try fresh.beginFiles(sources, "main");
        try tests.checkScalarRevision(&fresh, image, if (edit.enabled) edit.value.? else 3, if (edit.enabled) reader else null);

        // Only the last successful gate and its live value can supply code.
        // An equal redirect changes file demand without changing either unit.
        try testing.expectEqual(last_gate == edit.enabled, main_hit);
        try testing.expectEqual(edit.enabled and last_read == edit.value, read_hit);
        last_gate = edit.enabled;
        last_read = if (edit.enabled) edit.value else null;
    }
}

const Generic = struct {
    right: bool,
    wide: bool = false,
    increment: u8 = 1,
    offset: u8 = 0,
    bias: u8 = 7,
    action: enum { publish, cancel, bad_type } = .publish,

    fn result(r: Generic) u8 {
        const wrapped = (31 + r.increment) % @as(u8, if (r.wide) 64 else 32);
        return wrapped + r.offset + r.bias + @as(u8, if (r.right) 80 else 0);
    }

    // main passes a function value, so recheck it on every changed input.
    // apply depends on type, callback, offset and body. Only op reads bias.
    fn reuse(r: Generic, committed: ?Generic) [3]bool {
        const old = committed orelse return @splat(false);
        const same = r.right == old.right;
        return .{
            std.meta.eql(r, old),
            same and r.wide == old.wide and r.offset == old.offset and r.increment == old.increment,
            same and r.bias == old.bias,
        };
    }
};

test "generic revision model follows imported callbacks across rollback" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    for ([_]bool{ false, true }) |side| {
        const edits = [_]Generic{
            .{ .right = side },
            .{ .right = side, .bias = 11 },
            .{ .right = !side, .bias = 11 },
            .{ .right = !side, .bias = 11, .wide = true },
            .{ .right = !side, .bias = 11, .wide = true, .increment = 3 },
            .{ .right = !side, .bias = 11, .wide = true, .increment = 3, .offset = 5 },
            .{ .right = side, .action = .cancel },
            .{ .right = !side, .bias = 13, .wide = true, .increment = 3, .offset = 5, .action = .bad_type },
            .{ .right = !side, .bias = 13, .wide = true, .increment = 3, .offset = 5 },
            .{ .right = !side, .bias = 13, .wide = true, .increment = 3, .offset = 5 },
            .{ .right = side },
        };
        var s = Session.init(gpa);
        defer s.deinit();
        var worker = std.heap.ArenaAllocator.init(gpa);
        defer worker.deinit();
        var late: ?Session.Job = null;
        var committed: ?Generic = null;
        for (edits, 0..) |r, step| {
            errdefer print("side {}, step {d}: {any}\n", .{ side, step, r });
            const path = if (r.right) "b.zig" else "a.zig";
            var root: [320]u8 = undefined;
            var leaf: [80]u8 = undefined;
            const files = [_]Session.Source{
                .{ .path = "root.zig", .bytes = try std.mem.printSentinel(&root,
                    \\const lib = @import("{s}");
                    \\const T = {s};
                    \\fn apply(comptime U: type, comptime f: fn (u8) u8, x: U, comptime k: u8) u8 {{ return f(x +% {d}) + k; }}
                    \\export fn main() u8 {{ return apply(T, lib.op, 31, {d}); }}
                , .{ path, if (r.wide) "u6" else "u5", r.increment, r.offset }, 0) },
                .{ .path = path, .bytes = try std.mem.printSentinel(&leaf,
                    \\pub fn op(x: u8) {s} {{ return x + {d} + {s}; }}
                , .{ if (r.action == .bad_type) "u16" else "u8", r.bias, if (r.right) "80" else "0" }, 0) },
            };
            if (r.action == .bad_type) {
                try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "main"));
                try testing.expect(s.state == .idle);
                continue;
            }
            try s.beginFiles(&files, "main");
            const reuse = r.reuse(committed);
            const units = if (s.state == .relink) &s.committed.?.units else &s.state.building.units;
            try testing.expectEqual(3, units.count());
            var symbol: []const u8 = "main";
            var reused: usize = 0;
            for (reuse, 0..) |hit, depth| {
                errdefer print("unit {s}\n", .{symbol});
                const unit = units.get(symbol) orelse return error.MissingUnit;
                try testing.expectEqual(hit, unit.state == .done);
                reused += @intFromBool(hit);
                if (depth == 2) {
                    try testing.expectEqualStrings(if (r.right) "b.zig:op" else "a.zig:op", symbol);
                    try testing.expectEqual(0, unit.relocations.len);
                    break;
                }
                try testing.expectEqual(1, unit.relocations.len);
                try testing.expectEqual(.call, unit.relocations[0].kind);
                symbol = unit.relocations[0].target;
            }
            if (r.action == .cancel) {
                late = (try s.next(worker.allocator())).?;
                const partial = (try s.next(worker.allocator())).?;
                try testing.expect(try s.accept(try partial.run()));
                s.cancel();
                continue;
            }
            if (late) |job| {
                const current = (try s.next(worker.allocator())).?;
                try testing.expectEqual(job.ticket.index, current.ticket.index);
                try testing.expect(!try s.accept(try job.run()));
                try testing.expect(try s.accept(try current.run()));
                late = null;
            }
            try s.generate();
            const image = try s.finish();
            defer gpa.free(image);
            try testing.expectEqual(reused, s.committed.?.reused);
            try tests.checkImage(&files, "main", r.result(), image);
            committed = r;
        }
    }
}

const Revision = struct {
    right: bool,
    wide: bool,
    value: u8,
    action: enum { publish, cancel, missing } = .publish,

    // main -> pick -> imported leaf. A redirect changes pick's relocation,
    // but only a different return width changes its instructions.
    fn demand(r: Revision, committed: ?Revision) u3 {
        const old = committed orelse return 0b111;
        if (r.wide != old.wide) return 0b110;
        if (r.right != old.right or r.value != old.value) return 0b100;
        return 0;
    }
};

test "import revision demand survives cancellation, failed links and replacement objects" {
    var heap = std.heap.SafeAllocator.init(std.heap.smp_allocator, .{ .stack_trace_frames = 0 });
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    // Cross both signature directions with delivery before or after link failure.
    for (0..4) |case| {
        const seed = 0xb520 + case;
        var rng: std.Random.DefaultPrng = .init(seed);
        const random = rng.random();
        const side = random.boolean();
        const wide = case % 2 == 0;
        const value: u8 = random.int(u6);
        const edits = [_]Revision{
            .{ .right = side, .wide = wide, .value = value },
            .{ .right = !side, .wide = wide, .value = value },
            .{ .right = !side, .wide = wide, .value = value + 1 },
            .{ .right = !side, .wide = !wide, .value = value, .action = .cancel },
            .{ .right = side, .wide = !wide, .value = value + 2, .action = .missing },
            .{ .right = side, .wide = !wide, .value = value + 2 },
            .{ .right = side, .wide = !wide, .value = value + 2 },
            .{ .right = side, .wide = wide, .value = value + 2 },
        };
        var s = Session.init(gpa);
        defer s.deinit();
        var worker = std.heap.ArenaAllocator.init(gpa);
        defer worker.deinit();
        var late: ?Session.Job = null;
        var committed: ?Revision = null;
        for (edits, 0..) |r, step| {
            errdefer print("seed {x}, step {d}: {any}\n", .{ seed, step, r });
            const path = if (r.right) "b.zig" else "a.zig";
            var root: [192]u8 = undefined;
            var leaf: [64]u8 = undefined;
            const files = [_]Session.Source{
                .{ .path = "root.zig", .bytes = try std.mem.printSentinel(&root,
                    \\const lib = @import("{s}");
                    \\extern fn bias() u32;
                    \\fn pick() u32 {{ return lib.leaf(); }}
                    \\export fn main() u32 {{ return pick() + bias(); }}
                , .{path}, 0) },
                .{ .path = path, .bytes = try std.mem.printSentinel(&leaf, "pub fn leaf() {s} {{ return {d}; }}", .{ if (r.wide) "u16" else "u8", r.value }, 0) },
            };
            try s.beginFiles(&files, "main");
            var jobs: [3]Session.Job = undefined;
            var count: usize = 0;
            var pending = r.demand(committed);
            while (try s.next(worker.allocator())) |job| {
                const name = s.state.building.units.keys()[job.ticket.index];
                const bit: u3 = if (std.mem.eql(u8, name, "main")) 1 else if (std.mem.eql(u8, name, "root.zig:pick")) 2 else blk: {
                    try testing.expectEqualStrings(if (r.right) "b.zig:leaf" else "a.zig:leaf", name);
                    break :blk 4;
                };
                try testing.expect(pending & bit != 0);
                pending &= ~bit;
                jobs[count] = job;
                count += 1;
            }
            try testing.expectEqual(0, pending);
            random.shuffle(Session.Job, jobs[0..count]);
            if (r.action == .cancel) {
                try testing.expect(try s.accept(try jobs[0].run()));
                late = jobs[1];
                s.cancel();
                continue;
            }
            // Deliver while both slots are issued again, so the generation matters.
            if (late != null and (case < 2 or r.action != .missing)) {
                try testing.expect(!try s.accept(try late.?.run()));
                late = null;
            }
            for (jobs[0..count]) |job| try testing.expect(try s.accept(try job.run()));
            var fresh = Session.init(gpa);
            defer fresh.deinit();
            try fresh.beginFiles(&files, "main");
            try fresh.generate();
            if (r.action == .missing) {
                try testing.expectError(error.MissingSymbol, s.finish());
                try testing.expectError(error.MissingSymbol, fresh.finish());
                continue;
            }
            const code = [_]u8{ 0xb8, @intCast(step), 0, 0, 0, 0xc3 };
            const obj = try relocatable.link(gpa, &.{.{ .name = "bias", .code = &code, .calls = &.{}, .file = "bias.s", .line = 1 }}, &.{});
            defer gpa.free(obj);
            const inputs = [_]Session.LinkInput{.{ .name = "bias.o", .bytes = obj }};
            const image = try s.finishWithInputs(&inputs, &.{});
            defer gpa.free(image);
            const clean = try fresh.finishWithInputs(&inputs, &.{});
            defer gpa.free(clean);
            try testing.expectEqualSlices(u8, clean, image);
            try testing.expect(std.mem.find(u8, image, &code) != null);
            try testing.expectEqual(3 - count, s.committed.?.reused);
            committed = r;
        }
    }
}
