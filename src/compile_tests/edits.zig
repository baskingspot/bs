//! Tests of the cache (src/Incremental.zig): programs built again after an
//! edit, in this process (`Project`). What a build linked runs as a child.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const linux = std.os.linux;
const testing = std.testing;

const cases = @import("cases");
const core = @import("core");
const stub = @import("stub_lib");

const symbols = @import("edit_model.zig").symbols;
const Project = @import("Project.zig");
const expectContains = Project.expectContains;
const with = Project.with;

fn fileOf(comptime path: []const u8) []const u8 {
    for (stub.files) |f| if (std.mem.eql(u8, f.path, path)) return f.bytes;
    unreachable;
}

/// What a test/run program's header lines say of its result.
fn checkResult(arena: Allocator, source: []const u8, result: std.process.RunResult) !void {
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "//! ")) return;
        const key, const rest = std.mem.cutScalar(u8, line[4..], ':') orelse continue;
        const value = std.mem.trim(u8, rest, " ");
        if (std.mem.eql(u8, key, "exit")) try testing.expectEqual(std.process.Child.Term{ .exited = try std.fmt.parseInt(u8, value, 10) }, result.term);
        if (std.mem.eql(u8, key, "stdout")) try testing.expectEqualStrings(try std.zig.string_literal.parseAlloc(arena, value), result.stdout);
        if (std.mem.eql(u8, key, "stderr")) try testing.expectEqualStrings(try std.zig.string_literal.parseAlloc(arena, value), result.stderr);
    }
}

/// Runs `check` on each of the cases that `wanted` picks, dealt to a child
/// process per core: a build of so small a program keeps one core busy, and
/// takes the process's stderr and working directory.
fn eachCase(wanted: []const []const u8, comptime check: fn (*Project, []const u8, []const u8, []const u8) anyerror!void) !void {
    var children: [4]i32 = undefined;
    for (&children, 0..) |*child, n| {
        child.* = @intCast(linux.fork());
        if (child.* == 0) {
            var failed: u8 = 0;
            for (cases.edits, 0..) |case, i| {
                if (i % children.len != n) continue;
                checkCase(case[0], case[1], wanted, check) catch |err| {
                    print("in {s}: {t}\n", .{ case[0], err });
                    failed = 1;
                };
            }
            linux.exit_group(failed);
        }
    }
    var failed: u32 = 0;
    for (children) |child| {
        var status: i32 = undefined;
        while (linux.errno(linux.wait4(child, &status, 0, null)) == .INTR) {}
        if (status != 0) failed += 1;
    }
    try testing.expectEqual(0, failed);
}

fn checkCase(name: []const u8, source: []const u8, wanted: []const []const u8, comptime check: fn (*Project, []const u8, []const u8, []const u8) anyerror!void) !void {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const before = try earlierVersion(arena, source, wanted) orelse return;
    var project: Project = undefined;
    try project.init(arena);
    defer project.deinit();
    try project.write("rt.zig", cases.rt);
    try check(&project, name, source, before);
}

/// A program without, or with an earlier form of, the texts its header lines
/// named `keys` give, or null if it has none.
fn earlierVersion(arena: Allocator, source: []const u8, keys: []const []const u8) !?[]const u8 {
    var body: usize = 0;
    while (std.mem.startsWith(u8, source[body..], "//! ")) body = std.mem.findScalarPos(u8, source, body, '\n').? + 1;
    var earlier: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, source[0..body], '\n');
    while (lines.next()) |line| for (keys) |key| {
        const texts = std.mem.cutPrefix(u8, line, key) orelse continue;
        const end = if (std.mem.findPos(u8, texts, 1, "\" \"")) |quote| quote + 1 else texts.len;
        const code = earlier orelse source;
        const now = try std.zig.string_literal.parseAlloc(arena, texts[0..end]);
        const then = if (end == texts.len) "" else try std.zig.string_literal.parseAlloc(arena, texts[end + 1 ..]);
        const start = std.mem.findPos(u8, code, body, now) orelse return error.EditTextNotFound;
        earlier = try std.mem.concat(arena, u8, &.{ code[0..start], then, code[start + now.len ..] });
    };
    return earlier;
}

// The builds build.zig's `rebuild-without` names.
test "edit builds of programs with an earlier version" {
    try eachCase(&.{ "//! rebuild-without: ", "//! rebuild-replace: " }, struct {
        fn check(p: *Project, name: []const u8, source: []const u8, before: []const u8) !void {
            for ([_]struct { []const u8, bool }{
                .{ before, false }, .{ source, true }, .{ before, true }, .{ source, false }, .{ before, false }, .{ source, true }, .{ source, false },
            }, 0..) |step, n| {
                try p.write(name, step[0]);
                const result = try p.result(name, .{ .verify = step[1] });
                if (n >= 5) try checkResult(p.arena, source, result);
            }
        }
    }.check);
}

// A program's first build replays a donor: the last build of another
// version of it at the same path, lazily.
test "first builds that replay a donor built at the same path" {
    try eachCase(&.{"//! donor-here-without: "}, struct {
        fn check(p: *Project, name: []const u8, source: []const u8, before: []const u8) !void {
            try p.write(name, before);
            _ = try p.result(name, .{ .local = "a" });
            try p.write(name, source);
            try checkResult(p.arena, source, try p.result(name, .{ .local = "b" }));
            try p.expectLog("replaying donor");
            try p.expectLog("the walk reached");
        }
    }.check);
}

// A donor in another directory is replayed eagerly if it was built by
// absolute paths and lazily if by relative ones, after which the next build
// must find this build's paths in the log, and nothing changed.
test "first builds that replay a donor built at another path" {
    try eachCase(&.{"//! donor-without: "}, struct {
        fn check(p: *Project, name: []const u8, source: []const u8, before: []const u8) !void {
            for ([_][]const u8{ "a", "b", "c" }) |dir| {
                try p.write(try p.arena.print("{s}/rt.zig", .{dir}), cases.rt);
                try p.write(try p.arena.print("{s}/{s}", .{ dir, name }), if (dir[0] == 'a') before else source);
            }
            _ = try p.result(try p.arena.print("a/{s}", .{name}), .{ .local = "la" });
            try checkResult(p.arena, source, try p.result(try p.arena.print("b/{s}", .{name}), .{ .local = "lb" }));
            try p.expectLog("replaying the donor eagerly");
            _ = try p.result(name, .{ .cwd = "a", .local = "la2" });
            const moved: Project.Options = .{ .cwd = "c", .local = "lc" };
            try checkResult(p.arena, source, try p.result(name, moved));
            try p.expectLog("the walk reached");
            _ = try p.result(name, moved);
            try p.expectLog("no input changed");
        }
    }.check);
}

// Every build took the embedded file of a module with `--dep`s for another
// program's: its input key lacked them (`Incremental.inputKey`).
test "edit of a module with --deps that embeds a file" {
    try with(struct {
        fn check(p: *Project) !void {
            const options: Project.Options = .{ .deps = &.{"lib"}, .modules = &.{.{ .name = "lib", .path = "lib.zig", .deps = &.{} }} };
            try p.write("m.zig",
                \\const lib = @import("lib");
                \\const data = @embedFile("data.txt");
                \\pub fn main() u8 {
                \\    return data.len + lib.v;
                \\}
                \\
            );
            try p.write("data.txt", "hello");
            try p.write("lib.zig", "pub const v = 3;\n");
            try p.expectExit("m.zig", options, 8);
            try p.write("lib.zig", "pub const v = 4;\n");
            try p.expectExit("m.zig", options, 9);
            try p.expectLog("; 1 inputs changed, ");
            try p.write("data.txt", "hello!");
            try p.expectExit("m.zig", options, 10);
        }
    }.check);
}

// Upstream's test/incremental change_embed_file: after the build that
// removes the last reference to a deleted file, the manifest still lists it.
test "edits around a deleted embedded file" {
    try with(struct {
        fn main(p: *Project, len: []const u8) !void {
            try p.write("m.zig", try p.arena.print("const string = @embedFile(\"string.txt\");\npub fn main() u8 {{\n    return {s};\n}}\n", .{len}));
        }

        fn check(p: *Project) !void {
            const gone = "failed opening \"string.txt\": FileNotFound";
            try main(p, "string.len");
            try p.write("string.txt", "Hello");
            try p.expectExit("m.zig", .{}, 5);
            try p.delete("string.txt");
            try p.expectErrors("m.zig", .{}, gone);
            try main(p, "3");
            try p.expectExit("m.zig", .{}, 3);
            try main(p, "string.len");
            try p.expectErrors("m.zig", .{}, gone);
            try p.write("string.txt", "We're back");
            try p.expectExit("m.zig", .{}, 10);
        }
    }.check);
}

// The file is an input of the last build that read it.
test "after an edit that stops reading a file, its changes make nothing" {
    try with(struct {
        fn check(p: *Project) !void {
            const options: Project.Options = .{ .verify = false, .donors = false };
            const files = [_][]const u8{ "f.zig", "s.txt" };
            const texts = [_][2][]const u8{ .{ "pub noinline fn f() u8 { return 1; }\n", "pub noinline fn f() u8 { return 2; }\n" }, .{ "a", "bc" } };
            const reads = [_][]const u8{ "@import(\"f.zig\").f()", "@embedFile(\"s.txt\").len" };
            for (files, texts, reads) |file, text, read| {
                const program = try p.arena.print("pub fn main() u8 {{ return {s}; }}\n", .{read});
                try p.write("m.zig", program);
                try p.write(file, text[0]);
                try p.expectExit("m.zig", options, 1);
                try p.write("m.zig", "pub fn main() u8 { return 7; }\n");
                try p.delete(file);
                try p.expectExit("m.zig", options, 7);
                for ([_][]const u8{ text[1], text[0], "" }) |t| {
                    if (t.len != 0) try p.write(file, t) else try p.delete(file);
                    try p.expectExit("m.zig", options, 7);
                    try p.expectLog("no input changed");
                }
                for (text, 1..) |t, value| {
                    try p.write("m.zig", program);
                    try p.write(file, t);
                    try p.expectExit("m.zig", options, @intCast(value));
                    try p.expectLazy(true);
                    try p.write("m.zig", "pub fn main() u8 { return 7; }\n");
                    try p.expectExit("m.zig", options, 7);
                }
            }
        }
    }.check);
}

// The import of a deleted ZON file fails though nothing analyzes it, so
// the cache must have the file as an input (`Frontend.zon_imports`).
test "edits to a ZON file that nothing analyzes" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig", "const message: []const u8 = @import(\"message.zon\");\npub fn main() u8 {\n    return 3;\n}\n");
            try p.write("message.zon", "\"hello\"\n");
            try p.expectExit("m.zig", .{}, 3);
            try p.delete("message.zon");
            try p.expectErrors("m.zig", .{}, "message.zon");
            for ([_][]const u8{ "\"hello\"\n", "\"bye\"\n" }) |text| {
                try p.write("message.zon", text);
                try p.expectExit("m.zig", .{}, 3);
            }
            try p.delete("message.zon");
            try p.expectErrors("m.zig", .{}, "message.zon");
        }
    }.check);
}

// Zig, ZON and embedded files that the program leaves alone, imports or reads,
// at one of two versions or missing. What a build gives follows from these. A
// build that verifies would hide a record that is wrong for the next one.
test "inputs that come and go" {
    try with(struct {
        const Use = enum { none, imported, read };
        const inputs = [_]struct { file: u8, import: []const u8, read: []const u8, embedded: bool = false }{
            .{ .file = 0, .import = "const a = @import(\"a.zig\");\n", .read = " + a.n()" },
            .{ .file = 1, .import = "const z: u8 = @import(\"z.zon\");\n", .read = " + z * 3" },
            .{ .file = 2, .import = "const e = @embedFile(\"e.txt\");\n", .read = " + (e[0] - '0') * 9", .embedded = true },
            .{ .file = 1, .import = "const y = @embedFile(\"z.zon\");\n", .read = " + (y[0] - '0') * 27", .embedded = true },
        };
        const files = [_][]const u8{ "a.zig", "z.zon", "e.txt" };

        // Of the first 71 seeds, three that between them find each rule for
        // such inputs left out of `recordDelta`.
        fn check(p: *Project) !void {
            for ([_]u64{ 28, 34, 37 }) |seed| {
                try p.delete("local");
                try walk(p, seed);
            }
        }

        fn walk(p: *Project, seed: u64) !void {
            var rng: std.Random.DefaultPrng = .init(seed);
            const r = rng.random();
            var uses: [inputs.len]Use = @splat(.read);
            // 0 is a missing file.
            var versions: [files.len]u8 = @splat(1);
            var about: usize = 0;
            var failed = false;
            var replayed: usize = 0;
            for (0..48) |step| {
                if (step != 0) {
                    // Some edits in a row are mostly about one input.
                    if (step % 16 == 0) {
                        uses = @splat(.none);
                        about = r.uintLessThan(usize, inputs.len);
                    }
                    const i = if (r.uintLessThan(u8, 4) == 0) r.uintLessThan(usize, inputs.len) else about;
                    const version = &versions[inputs[i].file];
                    if (failed and version.* == 0) version.* = 1 else if (r.boolean()) uses[i] = r.enumValue(Use) else version.* = r.uintLessThan(u8, 3);
                }
                errdefer print("seed {d}, step {d}: uses {any}, versions {any}\n", .{ seed, step, uses, versions });
                for (files, versions) |name, version| {
                    if (version == 0) try p.delete(name) else try p.write(name, try p.arena.print("{s}{d}{s}", if (std.mem.eql(u8, name, "a.zig")) .{ "pub noinline fn n() u8 {\n    return ", version, ";\n}\n" } else .{ "", version, "\n" }));
                }
                var imports: []const u8 = "";
                var sum: []const u8 = "0";
                var code: u8 = 0;
                var missing: ?[]const u8 = null;
                for (inputs, uses, [_]u8{ 1, 3, 9, 27 }) |input, use, factor| {
                    if (use == .none) continue;
                    imports = try p.arena.print("{s}{s}", .{ imports, input.import });
                    if (use == .read) {
                        sum = try p.arena.print("{s}{s}", .{ sum, input.read });
                        code += versions[input.file] * factor;
                    }
                    // An embedded file is looked for only when it is read.
                    if (versions[input.file] == 0 and (use == .read or !input.embedded)) missing = missing orelse files[input.file];
                }
                try p.write("m.zig", try p.arena.print("{s}pub fn main() u8 {{\n    return {s};\n}}\n", .{ imports, sum }));
                failed = missing != null;
                if (missing) |name| {
                    try p.expectErrors("m.zig", .{ .verify = false }, name);
                    continue;
                }
                try p.expectExit("m.zig", .{ .verify = false }, code);
                replayed += @intFromBool(p.redone != null);
                try p.expectExit("m.zig", .{ .verify = false }, code);
                try p.expectLog("no input changed");
            }
            try testing.expect(replayed > 10);
        }
    }.check);
}

// A generic function's type has no parameter or return type that depends on an
// argument: a call evaluates it. An edit to one of those types alone left the
// callers with the instance of the old types.
test "edits to a generic function's prototype" {
    try with(struct {
        fn check(p: *Project) !void {
            for ([_]bool{ false, true }) |eager| for ([_]struct { []const u8, []const u8, []const u8, u8, []const u8 }{
                .{ "@Int(.unsigned, @bitSizeOf(T))", "!T", "x", 1, "" },
                .{ "@Int(.unsigned, @bitSizeOf(T) * 2)", "!T", "@intCast(x)", 2, "m.direct m.passed" },
                .{ "@Int(.unsigned, @bitSizeOf(T) * 2)", "error{ Odd, Even }!T", "@intCast(x)", 2, "m.direct m.passed" },
                // The body alone: no caller of it.
                .{ "@Int(.unsigned, @bitSizeOf(T) * 2)", "error{ Odd, Even }!T", "@intCast(x + 0)", 2, "" },
            }, 0..) |step, n| {
                const param, const ret, const value, const size, const callers = step;
                try p.write("m.zig", try p.arena.print(
                    \\pub fn main() u8 {{
                    \\    var x: u8 = 3;
                    \\    _ = &x;
                    \\    return direct(x) * 10 + passed(x);
                    \\}}
                    \\noinline fn direct(x: u8) u8 {{
                    \\    return (size(u8, x) catch 0) - x;
                    \\}}
                    \\noinline fn passed(x: u8) u8 {{
                    \\    return through(size, x);
                    \\}}
                    \\inline fn through(comptime f: anytype, x: u8) u8 {{
                    \\    return (f(u8, x) catch 0) - x;
                    \\}}
                    \\noinline fn size(comptime T: type, x: {s}) {s} {{
                    \\    return @as(T, {s}) + @sizeOf(@TypeOf(x));
                    \\}}
                    \\
                , .{ param, ret, value }));
                try p.expectExit("m.zig", .{ .eager = eager, .verify = false }, size * 11);
                if (n == 0) continue;
                for ([_][]const u8{ "m.direct", "m.passed" }) |name| {
                    const again = for (p.redone.?) |r| {
                        if (std.mem.eql(u8, r, name)) break true;
                    } else false;
                    try testing.expectEqual(std.mem.find(u8, callers, name) != null, again);
                }
                try p.verify("m.zig", .{ .eager = eager });
            };
        }
    }.check);
}

// `f`'s inline decision keeps its node and result when its type changes. A
// lazy build that left the node's subject naming the old function made the
// next build crash.
test "edits after a function's type changed" {
    try with(struct {
        fn check(p: *Project) !void {
            const main =
                \\fn callF() u32 {
                \\    if (@typeInfo(@TypeOf(f)).@"fn".param_types.len == 0) return f();
                \\    return f(3);
                \\}
                \\pub fn main() u8 {
                \\    return @intCast(callF());
                \\}
                \\
            ;
            for ([_]struct { []const u8, u8, bool }{
                .{ "noinline fn f() u32 {\n    return 7;\n}\n", 7, false },
                .{ "noinline fn f(a: u32) u32 {\n    return a + 4;\n}\n", 7, false },
                .{ "noinline fn f(a: u32) u32 {\n    return a + 5;\n}\n", 8, true },
            }) |step| {
                try p.write("m.zig", try std.mem.concat(p.arena, u8, &.{ step[0], main }));
                try p.expectExit("m.zig", .{ .verify = step[2] }, step[1]);
            }
        }
    }.check);
}

// Callers know that `f`'s result is `n` long, until an edit after which it
// is not, in a build where no caller of `f` is analyzed. A later build that
// analyzes one read the old length, and left out the check of `r[at]`.
test "edits after a function's result length was known" {
    try with(struct {
        fn write(p: *Project, len: []const u8, callee: []const u8) !void {
            try p.write("m.zig", try p.arena.print(
                \\var lost: usize = 0;
                \\const all: [*]const u8 = "abcdefgh";
                \\var t: *const fn (usize) []const u8 = &f;
                \\pub fn main() u8 {{
                \\    return get(8, 6);
                \\}}
                \\noinline fn get(n: usize, at: usize) u8 {{
                \\    const r = {s}(n);
                \\    if (at < n) return r[at];
                \\    return 1;
                \\}}
                \\noinline fn f(n: usize) []const u8 {{
                \\    return all[0..{s}];
                \\}}
                \\
            , .{ callee, len }));
        }

        fn check(p: *Project) !void {
            try write(p, "n", "t");
            try p.expectExit("m.zig", .{ .verify = false }, 'g');
            try write(p, "n -% 3 -% lost", "t");
            const checked = try p.result("m.zig", .{ .verify = false });
            try testing.expect(!std.meta.eql(checked.term, std.process.Child.Term{ .exited = 'g' }));
            try write(p, "n -% 3 -% lost", "f");
            const result = try p.result("m.zig", .{ .verify = false });
            try testing.expectEqual(checked.term, result.term);
        }
    }.check);
}

// `get` has the code of `next`, which the backend inlines, and with it that
// of `last`, which Sema does. `verify` compares the lines the build kept.
test "edit that only moves the lines of a function inlined two levels down" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig",
                \\const a = @import("a.zig");
                \\pub fn main() u8 {
                \\    return get(5);
                \\}
                \\noinline fn get(x: u8) u8 {
                \\    return next(x) *% 3;
                \\}
                \\fn next(x: u8) u8 {
                \\    return a.last(x) +% 1;
                \\}
                \\
            );
            const last =
                \\pub inline fn last(x: u8) u8 {
                \\    var r = x;
                \\    r = r *% 3 +% 6;
                \\    return r;
                \\}
                \\
            ;
            try p.write("a.zig", last);
            try p.expectExit("m.zig", .{}, 66);
            try p.write("a.zig", "\n" ++ last);
            try p.expectExit("m.zig", .{}, 66);
        }
    }.check);
}

// `pick` calls `changed` only while `failing` has one error, and `main` no
// longer does. An edit that adds an error to `failing` also changes
// `changed`, which the first build recorded first: comparing `pick`'s
// dependencies in that order analyzed and linked it, though nothing calls it.
test "edit of a function that the same edit makes unused" {
    try with(struct {
        fn write(p: *Project, first: []const u8, add: u8, more: []const u8) !void {
            try p.write("m.zig", try p.arena.print(
                \\pub fn main() u8 {{
                \\    var x: u8 = 5;
                \\    _ = &x;
                \\    return {s}(x) +% pick(x);
                \\}}
                \\noinline fn pick(x: u8) u8 {{
                \\    if (comptime names(failing) == 1) return changed(x) +% 100;
                \\    return x;
                \\}}
                \\inline fn names(comptime func: anytype) usize {{
                \\    return @typeInfo(@typeInfo(@typeInfo(@TypeOf(func)).@"fn".return_type.?).error_union.error_set).error_set.error_names.?.len;
                \\}}
                \\noinline fn kept(x: u8) u8 {{
                \\    return x;
                \\}}
                \\noinline fn changed(x: u8) u8 {{
                \\    return x *% 3 +% {d};
                \\}}
                \\fn failing(x: u8) !u8 {{
                \\    if (x == 9) return error.One;
                \\    {s}
                \\    return x;
                \\}}
                \\
            , .{ first, add, more }));
        }

        fn check(p: *Project) !void {
            try write(p, "changed", 1, "");
            try p.expectExit("m.zig", .{ .eager = true }, 132);
            try write(p, "kept", 2, "if (x == 8) return error.Two;");
            try p.expectExit("m.zig", .{ .eager = true }, 10);
        }
    }.check);
}

// As above with a constant, `read`, that `pick` no longer reads once `k`
// changes: bringing it up to date to compare it entered `data`, which
// `main` no longer reads either. A first build that replays a donor linked
// `data` for that.
test "a constant that the edit since the donor makes unused" {
    try with(struct {
        fn write(p: *Project, k: u8, read: []const u8, main: []const u8) !void {
            try p.write("m.zig", try p.arena.print(
                \\pub fn main() u8 {{
                \\    var x: u8 = 1;
                \\    _ = &x;
                \\    return {s} +% pick(x);
                \\}}
                \\noinline fn pick(x: u8) u8 {{
                \\    if (k == 1) return read +% x;
                \\    return x;
                \\}}
                \\const k: u8 = {d};
                \\const read: u8 = {s};
                \\const data: [3]u8 = .{{ 1, 2, 3 }};
                \\
            , .{ main, k, read }));
        }

        fn check(p: *Project) !void {
            try write(p, 1, "data[0]", "read +% data[x]");
            try p.expectExit("m.zig", .{ .local = "la" }, 5);
            try write(p, 2, "(data[0])", "x");
            try p.expectExit("m.zig", .{ .local = "lb" }, 2);
            try p.expectLog("replaying donor");
        }
    }.check);
}

// Each `get` has a pointer to `x`'s data in its code, from its comptime
// argument, and depends on nothing of `x`: an edit of `x` takes it as it was
// without walking it, and must still lower the data it names again
// (`Replay.assumeReached`), here into a variable and into a constant.
test "edit of data that an unchanged generic instance points to" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig",
                \\const a = @import("a.zig");
                \\const b = @import("b.zig");
                \\pub fn main() u8 {
                \\    return a.get(&b.x) +% a.at(b.s);
                \\}
                \\
            );
            try p.write("a.zig",
                \\pub noinline fn get(comptime ptr: *u8) u8 {
                \\    return load(ptr);
                \\}
                \\noinline fn load(ptr: *u8) u8 {
                \\    return ptr.*;
                \\}
                \\pub noinline fn at(comptime s: []const u8) u8 {
                \\    var i: usize = 1;
                \\    _ = &i;
                \\    return s[i];
                \\}
                \\
            );
            for ([_][2]u8{ .{ 2, 10 }, .{ 5, 10 }, .{ 5, 40 } }) |v| {
                try p.write("b.zig", try p.arena.print(
                    \\pub var x: u8 = {d};
                    \\pub const s: []const u8 = &y;
                    \\const y: [2]u8 = .{{ 1, {d} }};
                    \\
                , .{ v[0], v[1] }));
                try p.expectExit("m.zig", .{}, v[0] + v[1]);
            }
        }
    }.check);
}

// `useAir` takes `thing`'s address, so an edit that breaks `thing` leaves
// `useAir` as it was, and a lazy build enters `thing` from it. But `create`,
// its only referrer, now fails first, so a full build never reaches `thing`
// and reports no error in it (`Replay.traced`).
test "edit with an error in a function no longer reached" {
    try with(struct {
        fn leaf(p: *Project, sentinel: u8) !void {
            try p.write("leaf.zig", try p.arena.print("pub const sentinel: u8 = {d};\n", .{sentinel}));
        }

        fn main(p: *Project, first: []const u8) !void {
            try p.write("m.zig", try p.arena.print("const mid = @import(\"mid.zig\");\npub fn main() u8 {{\n    return create(1);\n}}\nfn create(n: u8) u8 {{\n    {s}\n    return mid.useAir(k);\n}}\n", .{first}));
        }

        fn check(p: *Project) !void {
            try p.write("air.zig",
                \\const leaf = @import("leaf.zig");
                \\pub fn thing(k: u8) u8 {
                \\    const s: [:leaf.sentinel]const u8 = "hi";
                \\    return s[k] - 'a';
                \\}
                \\
            );
            try p.write("mid.zig",
                \\const air = @import("air.zig");
                \\pub fn useAir(k: u8) u8 {
                \\    var f: *const fn (u8) u8 = &air.thing;
                \\    _ = &f;
                \\    return f(k);
                \\}
                \\
            );
            try leaf(p, 0);
            try main(p, "const k: u8 = n;");
            try p.expectExit("m.zig", .{}, 8);
            try leaf(p, 1);
            try main(p, "const k: u8 = \"x\"; _ = n;");
            const errors = try p.build("m.zig", .{}) orelse return error.Compiled;
            try expectContains(errors, "m.zig:6:19: error[type-mismatch]");
            try testing.expectEqual(null, std.mem.find(u8, errors, "air.zig"));
            try main(p, "const k: u8 = n;");
            try p.expectErrors("m.zig", .{}, "air.zig:3:41: error[type-mismatch]");
            try leaf(p, 0);
            try p.expectExit("m.zig", .{}, 8);
        }
    }.check);
}

const other_test = "test \"other\" {\n    return error.OtherRan;\n}\n";

// After an edit that stops a file from being imported, its tests must not
// run. Eager builds loaded the last build's `builtin.test_functions`, whose
// pointers to the old tests queued them; lazy ones linked the old list.
test "tests of a file no longer imported" {
    try with(struct {
        fn expect(p: *Project, options: Project.Options, other: bool) !void {
            const result = try p.result("root.zig", options);
            try testing.expectEqualStrings(if (other) "other.test.other: OtherRan\n" else "", result.stderr);
            try testing.expectEqual(std.process.Child.Term{ .exited = @intFromBool(other) }, result.term);
        }

        fn check(p: *Project) !void {
            try p.write("other.zig", other_test);
            for ([_][]const u8{ "comptime", "test" }) |place| {
                try p.write("root.zig", try p.arena.print("const on = @import(\"flag.zig\").flag;\n{s} {{\n    if (on) _ = @import(\"other.zig\");\n}}\ntest \"root\" {{}}\n", .{place}));
                for ([_]bool{ true, false, true }) |on| {
                    try p.write("flag.zig", try p.arena.print("pub const flag = {};\n", .{on}));
                    try expect(p, .{ .command = .@"test", .eager = true, .local = place }, on);
                }
            }
            // The flag in a module whose root moves: a lazy build, the first
            // from the other compilation's donor.
            try p.write("root.zig", "const on = @import(\"opts\").flag;\ncomptime {\n    if (on) _ = @import(\"other.zig\");\n}\ntest \"root\" {}\n");
            try p.write("a.zig", "pub const flag = true;\n");
            for ([_]struct { []const u8, bool }{ .{ "a.zig", true }, .{ "b.zig", false }, .{ "b.zig", true } }) |step| {
                if (step[0][0] == 'b') try p.write("b.zig", try p.arena.print("pub const flag = {};\n", .{step[1]}));
                try expect(p, .{ .command = .@"test", .deps = &.{"opts"}, .modules = &.{.{ .name = "opts", .path = step[0], .deps = &.{} }} }, step[1]);
            }
        }
    }.check);
}

// Tests run in their order in the file. A lazy build kept the old one, and
// kept it still when the edit gave the file's struct a field, which leaves
// its declarations without counterparts.
test "edit that swaps two tests" {
    try with(struct {
        fn check(p: *Project) !void {
            const counts = "    n += 1;\n";
            const first = "    if (n != 0) return error.Second;\n";
            const a_last = [4][]const u8{ "b", counts, "a", first };
            const a_first = [4][]const u8{ "a", first, "b", counts };
            for ([_][4][]const u8{ a_last, a_first, a_last }, [_]u8{ 1, 0, 1 }, [_][]const u8{ "", "", "x: u8," }) |tests, code, field| {
                try p.write("t.zig", try p.arena.print("{s}\nvar n: u32 = 0;\ntest \"{s}\" {{\n{s}}}\ntest \"{s}\" {{\n{s}}}\n", .{ field, tests[0], tests[1], tests[2], tests[3] }));
                const result = try p.result("t.zig", .{ .command = .@"test" });
                try testing.expectEqual(std.process.Child.Term{ .exited = code }, result.term);
            }
        }
    }.check);
}

// The test runner links the error name table through `@errorName`, but no
// node of the edit refers to it: a lazy build linked the old table.
test "edit of a test that adds an error name" {
    try with(struct {
        fn check(p: *Project) !void {
            const source =
                \\pub const Error = error{ Bad, Empty };
                \\pub fn check(n: u32) Error!u32 {
                \\    if (n == 0) return error.Empty;
                \\    if (n > 1000) return error.Bad;
                \\    return n + 1;
                \\}
                \\test "check" {
                \\    if (try check(4) != 5) return error.Bad;
                \\}
                \\
            ;
            try p.write("t.zig", source);
            try p.expectExit("t.zig", .{ .command = .@"test" }, 0);
            try p.write("t.zig", try std.mem.replaceOwned(u8, p.arena, source, "Bad, Empty }", "Bad, Empty, Zz }"));
            try p.expectExit("t.zig", .{ .command = .@"test" }, 0);
        }
    }.check);
}

const remainder =
    \\pub fn main() u8 {
    \\    var a: f64 = 7.5;
    \\    var b: f64 = 2.0;
    \\    _ = .{ &a, &b };
    \\    return if (@rem(a, b) < 1.6) 1 else 2;
    \\}
    \\
;
const fmod = "lib/compiler_rt/fmod.zig";

// compiler_rt's files load only when analysis requests a helper, after a
// lazy build mapped the other inputs.
test "edits of compiler_rt and of a function that calls it" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig", remainder);
            try p.expectExit("m.zig", .{}, 1);
            try p.write("m.zig", try std.mem.replaceOwned(u8, p.arena, remainder, "1.6", "1.2"));
            try p.expectExit("m.zig", .{}, 2);
            try p.expectLog("recorded the edits");
            const source = comptime fileOf("compiler_rt/fmod.zig");
            for ([_][]const u8{ "// moved\n" ++ source, source }) |text| {
                try p.write(fmod, text);
                try p.expectExit("m.zig", .{}, 2);
            }
            // The global cache's maintenance evicts superseded ZIR first:
            // the build cannot map a late file's old instructions.
            try p.delete("global/bs/zir");
            try p.write(fmod, "// moved\n" ++ source);
            try p.expectExit("m.zig", .{}, 2);
            try p.expectLog("no old ZIR to map");
        }
    }.check);
}

test "an edit that calls compiler_rt first gives its function the name of a clean build" {
    try with(struct {
        fn check(p: *Project) !void {
            for ([_][]const u8{ "pub fn main() void {}\n", remainder }) |text| {
                try p.write("m.zig", text);
                _ = try p.result("m.zig", .{ .verify = false });
            }
            try p.expectLog("recorded the edits");
            var names: std.StringHashMapUnmanaged(void) = .empty;
            try symbols(p.arena, try p.read("out"), &names);
            try testing.expect(names.contains("compiler_rt.fmod.fmod") and names.contains("fmod"));
        }
    }.check);
}

test "edits of std" {
    try with(struct {
        fn check(p: *Project) !void {
            const path = "lib/std/std.zig";
            const source = comptime fileOf("std/std.zig");
            const at = comptime std.mem.find(u8, source, "pub const debug = struct {\n").? + "pub const debug = struct {\n".len;
            try p.write("m.zig", "const std = @import(\"std\");\npub fn main() void {\n    std.debug.print(\"{d}\", .{42});\n}\n");
            // One moves the declarations below it, one adds a declaration
            // that nothing uses to a namespace that must still list it.
            for ([_][]const u8{ "", "    // Moved.\n\n", "    pub const Coverage = @import(\"debug/no_panic.zig\");\n", "" }) |text| {
                try p.write(path, try std.mem.concat(p.arena, u8, &.{ source[0..at], text, source[at..] }));
                const result = try p.result("m.zig", .{});
                try testing.expectEqualStrings("42", result.stderr);
            }
        }
    }.check);
}

// `returnError` keeps every register but the scratch ones, which its callers
// rely on, so its own code must follow that rule also in a build that
// analyzes none of them.
test "edit of std.lang.returnError alone" {
    try with(struct {
        fn check(p: *Project) !void {
            const path = "lib/std/lang.zig";
            const source = comptime fileOf("std/lang.zig");
            const old = "    st.index += 1;\n}";
            try testing.expectEqual(1, std.mem.count(u8, source, old));
            try p.write("m.zig",
                \\const std = @import("std");
                \\noinline fn f(x: u32) !u32 {
                \\    return if (x == 3) error.Bad else x + 1;
                \\}
                \\noinline fn sum(n: u32) !u32 {
                \\    return n + try f(n);
                \\}
                \\pub fn main() void {
                \\    std.debug.print("{d} {d}", .{ sum(3) catch 0, sum(5) catch 0 });
                \\}
                \\
            );
            for ([_][]const u8{ old, "    st.index = 1 + st.index;\n}", "    st.index +%= 1;\n}" }) |new| {
                try p.write(path, try std.mem.replaceOwned(u8, p.arena, source, old, new));
                const result = try p.result("m.zig", .{});
                try testing.expectEqualStrings("0 11", result.stderr);
            }
        }
    }.check);
}

// Six programs build in turn into one global cache, more than one donor key
// used to keep. The first one's next first build must replay its own donor,
// and a new program another program's.
test "a program's donor outlives other programs' donors" {
    try with(struct {
        fn build(p: *Project, n: u8) !void {
            const file = try p.arena.print("p{d}/main.zig", .{n});
            const local = try p.arena.print("p{d}/local", .{n});
            try p.write(file, try p.arena.print("pub fn main() u8 {{\n    return {d};\n}}\n", .{n}));
            try p.delete(local);
            try p.expectExit(file, .{ .verify = false, .local = local, .output = try p.arena.print("p{d}/out", .{n}) }, n);
        }

        fn check(p: *Project) !void {
            for ([_]u8{ 0, 1, 2, 3, 4, 5, 0 }) |n| try build(p, n);
            try p.expectLog(", the program's own (");
            try p.expectLog("the walk reached");
            try build(p, 6);
            try p.expectLog(", another program's (");
        }
    }.check);
}

// Two programs swap their modules: `capi`'s `@import("revo")` is the first
// program's root, and in the second, whose donor is the first's, a.zig.
test "a donor whose --deps give an import name another module" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("a.zig", "const capi = @import(\"capi\");\npub const baselib: u8 = 3;\npub fn main() u8 {\n    return capi.get();\n}\n");
            try p.write("b.zig", "const capi = @import(\"capi\");\npub fn main() u8 {\n    return capi.get() + 1;\n}\n");
            try p.write("capi.zig", "const revo = @import(\"revo\");\npub fn get() u8 {\n    return revo.baselib;\n}\n");
            try p.expectExit("a.zig", .{ .local = "la", .deps = &.{"capi"}, .modules = &.{.{ .name = "capi", .path = "capi.zig", .deps = &.{"revo=root"} }} }, 3);
            try p.expectExit("b.zig", .{ .local = "lb", .deps = &.{"capi"}, .modules = &.{
                .{ .name = "capi", .path = "capi.zig", .deps = &.{"revo"} },
                .{ .name = "revo", .path = "a.zig", .deps = &.{"capi"} },
            } }, 4);
            try p.expectLog(", another program's (");
        }
    }.check);
}

// A build script gives two tests one module `value`, each with its own ZON
// file as the root. The donor's file is still there, unchanged.
test "a donor whose module has another ZON file as its root" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig", "const value: u8 = @import(\"value\");\npub fn main() u8 {\n    return value;\n}\n");
            try p.write("a.zon", "3\n");
            try p.write("b.zon", "4\n");
            for ([_][]const u8{ "a.zon", "b.zon" }, [_][]const u8{ "la", "lb" }, [_]u8{ 3, 4 }) |path, local, code| {
                try p.expectExit("m.zig", .{ .local = local, .deps = &.{"value"}, .modules = &.{.{ .name = "value", .path = path, .deps = &.{} }} }, code);
            }
            try p.expectLog("replaying donor");
            // Edited in place, the file is an input like any other.
            try p.write("b.zon", "5\n");
            try p.expectExit("m.zig", .{ .local = "lb", .deps = &.{"value"}, .modules = &.{.{ .name = "value", .path = "b.zon", .deps = &.{} }} }, 5);
        }
    }.check);
}

// Zitron's parsers declare a union so, to read a field after storing another.
// The setting is part of the union's identity (`Sema.no_safety_tag`): the
// types' own source does not change with it.
test "a union declared under @setRuntimeSafety(false) has no safety tag" {
    try with(struct {
        fn check(p: *Project) !void {
            for ([_]bool{ false, true, false }, [_]u8{ 4 + 4 + 4 + 8 + 1, 8 + 8 + 8 + 8 + 1, 4 + 4 + 4 + 8 + 1 }) |safety, code| {
                try p.write("m.zig", try p.arena.print(
                    \\const Block = blk: {{
                    \\    @setRuntimeSafety({0});
                    \\    break :blk union {{ a: u32, b: f32 }};
                    \\}};
                    \\fn Generic(comptime T: type) type {{
                    \\    @setRuntimeSafety({0});
                    \\    return union {{ a: T, b: f32 }};
                    \\}}
                    \\fn Reified(comptime T: type) type {{
                    \\    @setRuntimeSafety({0});
                    \\    return @Union(.auto, null, &.{{ "a", "b" }}, &.{{ T, f32 }}, &.{{ .{{}}, .{{}} }});
                    \\}}
                    \\fn Nested() type {{
                    \\    @setRuntimeSafety({0});
                    \\    return struct {{ const U = union {{ a: u32, b: f32 }}; }};
                    \\}}
                    \\noinline fn read(u: *Block) u32 {{
                    \\    if ({0}) u.* = .{{ .a = 1 }} else u.a = 1;
                    \\    return u.a;
                    \\}}
                    \\pub fn main() u8 {{
                    \\    var u: Block = .{{ .b = 0 }};
                    \\    return @intCast(@sizeOf(Block) + @sizeOf(Generic(u32)) + @sizeOf(Reified(u32)) + @sizeOf(Nested().U) + read(&u));
                    \\}}
                    \\
                , .{safety}));
                try p.expectExit("m.zig", .{}, code);
            }
        }
    }.check);
}

// As above for a file that is embedded by its module's name. A Zig file's
// bytes are embedded, comments too, which are no change to its code.
test "a donor whose module has another embedded file as its root" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig", "const data = @embedFile(\"data\");\npub fn main() u8 {\n    return data[2] - '0';\n}\n");
            for ([_][]const u8{ ".tsv", ".zig" }) |ext| {
                const a = try p.arena.print("a{s}", .{ext});
                const b = try p.arena.print("b{s}", .{ext});
                try p.write(a, "//3\n");
                try p.write(b, "//4\n");
                for ([_][]const u8{ a, b }, [_]u8{ 3, 4 }) |path, code| {
                    try p.expectExit("m.zig", .{ .local = try p.arena.print("l{s}", .{path}), .deps = &.{"data"}, .modules = &.{.{ .name = "data", .path = path, .deps = &.{} }} }, code);
                }
                try p.expectLog("replaying donor");
                try p.write(b, "//5\n");
                try p.expectExit("m.zig", .{ .local = try p.arena.print("l{s}", .{b}), .deps = &.{"data"}, .modules = &.{.{ .name = "data", .path = b, .deps = &.{} }} }, 5);
            }
            // The module is imported as well, so its file is an input twice.
            try p.write("m.zig", "const data = @embedFile(\"data\");\npub fn main() u8 {\n    return data[2] - '0' + @import(\"data\").n;\n}\n");
            for ([_]u8{ '5', '6', '7' }) |digit| {
                try p.write("b.zig", try p.arena.print("//{c}\npub const n = 1;\n", .{digit}));
                try p.expectExit("m.zig", .{ .local = "both", .deps = &.{"data"}, .modules = &.{.{ .name = "data", .path = "b.zig", .deps = &.{} }} }, digit - '0' + 1);
            }
        }
    }.check);
}

// `Sema.checkExternLibName` reads the libraries of the command line, and
// nothing records that it did.
test "a donor linked with a library that this build does not name" {
    try with(struct {
        fn check(p: *Project) !void {
            for ([_][]const u8{ "x86_64-linux-gnu", "x86_64-linux-musl" }) |target| {
                for ([_][3][]const u8{ .{ "c++", "-lc++", "libc++" }, .{ "unwind", "-lunwind", "libunwind" }, .{ "c", "-lc", "libc" } }) |lib| {
                    const with_libc = [_][]const u8{"-lc"};
                    const with_lib = with_libc ++ .{lib[1]};
                    const without: []const []const u8 = if (lib[0].len == 1) &.{} else &with_libc;
                    try p.write("m.zig", try p.arena.print("extern \"{s}\" fn getpid() c_int;\nexport fn f() c_int {{\n    return getpid();\n}}\n", .{lib[0]}));
                    for ([_][]const []const u8{ &with_lib, without }, [_]bool{ true, false }) |flags, named| {
                        const errors = try p.build("m.zig", .{ .command = .build_obj, .target = target, .flags = flags, .local = try p.arena.print("{s}{s}{}", .{ target, lib[0], named }), .verify = false });
                        try testing.expectEqual(named, errors == null);
                        if (errors) |text| try expectContains(text, try p.arena.print("dependency on {s} must be explicitly specified", .{lib[2]}));
                    }
                }
            }
        }
    }.check);
}

// Code reaches a thread-local of an input object by its slot's key, which
// is bound only where there are inputs. The test's std sets up no thread
// pointer, so the program does not read it.
test "a donor whose object defines a thread-local that this build exports" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig", "comptime {\n    _ = @import(\"def.zig\");\n}\nextern threadlocal var c_tls: c_int;\npub fn main() u8 {\n    var x: u8 = 7;\n    _ = &x;\n    return if (x == 7) x else @intCast(c_tls);\n}\n");
            for ([_][]const u8{ "", "export threadlocal var c_tls: c_int = 9;\n" }, [_]?[]const u8{ cases.edit, null }, [_][]const u8{ "a", "b" }) |def, object, local| {
                try p.write("def.zig", def);
                try p.expectExit("m.zig", .{ .object = object, .local = local }, 7);
            }
        }
    }.check);
}

test "a changed response file" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig", "pub fn main() u8 {\n    return @intFromBool(@import(\"builtin\").single_threaded);\n}\n");
            const flag = try p.arena.print("@{s}", .{try p.at("args.rsp")});
            for ([_][]const u8{ "", "-fsingle-threaded", "" }) |args| {
                try p.write("args.rsp", args);
                try p.expectExit("m.zig", .{ .flags = &.{flag} }, @intFromBool(args.len != 0));
            }
        }
    }.check);
}

test "modules rooted at ZON and plain files, and one that imports the root by its name" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("app.zig",
                \\const config = @import("config");
                \\pub const base: u8 = 30;
                \\pub fn main() u8 {
                \\    const c: struct { level: u8 } = @import("config");
                \\    return config.level + c.level + @embedFile("version")[0] + @import("back").level();
                \\}
                \\
            );
            try p.write("config.zon", ".{ .level = 3 }\n");
            try p.write("version", "0.17");
            try p.write("back.zig", "pub fn level() u8 {\n    return @import(\"app\").base + 1;\n}\n");
            try p.expectExit("app.zig", .{ .name = "app", .deps = &.{ "config", "version", "back" }, .modules = &.{
                .{ .name = "config", .path = "config.zon", .deps = &.{} },
                .{ .name = "version", .path = "version", .deps = &.{} },
                .{ .name = "back", .path = "back.zig", .deps = &.{"app"} },
            } }, 3 + 3 + '0' + 31);
        }
    }.check);
}

// bs has modules of its own for compiler_rt and `builtin.zig`.
test "a project's modules named compiler_rt and builtin" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("app.zig", "pub fn main() u8 {\n    return @import(\"compiler_rt\").n + @import(\"b\").n + @src().module.len;\n}\n");
            try p.write("b.zig", "pub const n: u8 = 20;\n");
            for ([_]u8{ 1, 2 }) |n| {
                try p.write("c.zig", try p.arena.print("pub const n: u8 = {d};\n", .{n}));
                try p.expectExit("app.zig", .{ .deps = &.{ "compiler_rt", "b=builtin" }, .modules = &.{
                    .{ .name = "compiler_rt", .path = "c.zig", .deps = &.{} },
                    .{ .name = "builtin", .path = "b.zig", .deps = &.{} },
                } }, n + 20 + 4);
            }
        }
    }.check);
}

test "imports and embeds by paths that leave the module's directory and return" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m/b.zig", "pub const b: u8 = 5;\n");
            try p.write("m/c.zon", ".{ .c = 6 }\n");
            try p.write("m/d", "d");
            for ([_][]const u8{ "../m", try p.at("m") }) |dir| {
                try p.write("m/app.zig", try p.arena.print(
                    \\const c: struct {{ c: u8 }} = @import("{0s}/c.zon");
                    \\pub fn main() u8 {{
                    \\    return @import("{0s}/b.zig").b + c.c + @embedFile("{0s}/d")[0];
                    \\}}
                    \\
                , .{dir}));
                try p.expectExit("m/app.zig", .{}, 5 + 6 + 'd');
                try p.full("m/app.zig", .{});
            }
            try p.write("m/app.zig", "pub fn main() void {\n    _ = @import(\"../b.zig\");\n}\n");
            try testing.expect(std.mem.find(u8, (try p.build("m/app.zig", .{})).?, "import of file outside module path") != null);
        }
    }.check);
}

test "@src names the root module, also after a donor whose root has another name" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("a.zig", "pub fn main() u8 {\n    return @src().module.len;\n}\n");
            try p.expectExit("a.zig", .{ .local = "la", .name = "app" }, 3);
            try p.expectExit("a.zig", .{ .local = "lb", .name = "other" }, 5);
        }
    }.check);
}

// `--dep self=root` names the module under test, not the test runner that
// `@import("root")` is, and "main", its role, may name another module.
test "tests in a module that imports itself by name" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("a.zig", "pub const answer: u8 = 42;\ntest \"self\" {\n    if (@import(\"self\").answer != 42 or @import(\"main\").seven != 7) return error.Wrong;\n}\n");
            try p.write("seven.zig", "pub const seven: u8 = 7;\n");
            const options: Project.Options = .{ .command = .@"test", .deps = &.{ "self=root", "main" }, .modules = &.{.{ .name = "main", .path = "seven.zig", .deps = &.{} }} };
            const passed = try p.result("a.zig", options);
            try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, passed.term);
            try p.write("seven.zig", "pub const seven: u8 = 8;\n");
            const failed = try p.result("a.zig", options);
            try testing.expect(!std.meta.eql(failed.term, std.process.Child.Term{ .exited = 0 }));
        }
    }.check);
}

// `get` takes `&vtable`, whose value the donor resolved: the new code must
// still depend on `VTable`'s layout, as in a full build.
test "a donor that resolved a value whose type's layout new code needs" {
    try with(struct {
        fn check(p: *Project) !void {
            const source =
                \\const VTable = struct { get: *const fn (u8) u8, extra: u32 = 0 };
                \\const Writer = struct { vtable: *const VTable, n: u8 };
                \\const vtable: VTable = .{ .get = twice };
                \\fn twice(n: u8) u8 {
                \\    return n * 2;
                \\}
                \\fn init() Writer {
                \\    return .{ .vtable = &vtable, .n = 4 };
                \\}
                \\fn initCapacity(n: u8) Writer {
                \\    return .{ .vtable = &vtable, .n = n };
                \\}
                \\pub fn main() u8 {
                \\    const w = init();
                \\    return w.vtable.get(w.n);
                \\}
                \\
            ;
            try p.write("a/m.zig", source);
            try p.write("b/m.zig", try std.mem.replaceOwned(u8, p.arena, source, "w = init()", "w = initCapacity(5)"));
            try p.expectExit("a/m.zig", .{ .local = "la" }, 8);
            try p.expectExit("b/m.zig", .{ .local = "lb" }, 10);
            try p.expectLog("replaying the donor eagerly");
        }
    }.check);
}

// struct_defaults.zig: errors an edit build must find from layouts it keeps.
test "errors in an edit of a program that compiled" {
    try with(struct {
        fn check(p: *Project) !void {
            const name = "struct_defaults.zig";
            const source = for (cases.diag) |case| {
                if (std.mem.eql(u8, case[0], name)) break case[1];
            } else unreachable;
            const block = std.mem.findLast(u8, source, "\n// error\n").?;
            var code = source[0..block];
            var want: std.ArrayList(u8) = .empty;
            var lines = std.mem.splitScalar(u8, source[block + "\n// error\n".len ..], '\n');
            while (lines.next()) |line| if (std.mem.cutPrefix(u8, line, "// edit-from: ")) |texts| {
                const end = std.mem.findPos(u8, texts, 1, "\" \"").? + 1;
                const now = try std.zig.string_literal.parseAlloc(p.arena, texts[0..end]);
                const at = std.mem.find(u8, code, now).?;
                code = try std.mem.concat(p.arena, u8, &.{ code[0..at], try std.zig.string_literal.parseAlloc(p.arena, texts[end + 1 ..]), code[at + now.len ..] });
            } else if (line.len > 3) try want.print(p.arena, "{s}\n", .{line[3..]});
            try p.write(name, code);
            if (try p.build(name, .{})) |errors| {
                print("{s}\n", .{errors});
                return error.CompileErrors;
            }
            try p.write(name, source);
            const errors = try p.build(name, .{}) orelse return error.Compiled;
            const dir = errors[0..std.mem.find(u8, errors, name).?];
            try expectContains(try std.mem.replaceOwned(u8, p.arena, errors, dir, ""), want.items);
        }
    }.check);
}

// An object changed or moved its symbols: the build binds the last one's
// extern slots to it again and relinks, unless that needs code or data that
// the last build did not generate.
test "edits of a linked object" {
    try with(struct {
        const source =
            \\extern var c_y: c_int;
            \\extern threadlocal var c_tls: c_int;
            \\extern fn c_fn(c_long) c_long;
            \\extern const __start_edit_set: c_int;
            \\extern const __stop_edit_set: c_int;
            \\pub fn main() u8 {
            \\    return @intCast(c_y + c_tls + c_fn(2) + @as(c_long, @intCast(@intFromPtr(&__stop_edit_set) - @intFromPtr(&__start_edit_set))));
            \\}
            \\
        ;

        fn check(p: *Project) !void {
            const relinked = "1 link inputs changed and nothing else; relinked";
            const other = "not relinking: the changed objects need other";
            try p.write("m.zig", source);
            for ([_]struct { []const u8, []const u8 }{
                .{ cases.edit, "no manifest" },
                .{ cases.edit, "not relinking" },
                .{ cases.edit_code, relinked },
                .{ cases.edit_moved, relinked },
                .{ cases.edit_helper, other },
                .{ cases.edit_moved, other },
                .{ cases.edit_code, relinked },
            }) |step| try p.expectFull("m.zig", .{ .object = step[0] }, step[1]);
            try p.delete("out");
            try p.expectFull("m.zig", .{ .object = cases.edit_code }, "no input changed; relinked");
            // The relink did not record the slots it bound: the next edit
            // records them eagerly, and the one after it is lazy.
            const edited = try std.mem.replaceOwned(u8, p.arena, source, "c_fn(2)", "c_fn(3)");
            try p.write("m.zig", edited);
            try p.expectFull("m.zig", .{ .object = cases.edit_code }, "replaying eagerly: the last relink bound the extern slots");
            try p.write("m.zig", source);
            try p.expectFull("m.zig", .{ .object = cases.edit_code }, "from the manifest");
        }
    }.check);
}

// Addresses in an object that a declaration's data or a function's constant
// holds: only the constant's are slots that a relink binds.
test "edits of a program whose data names an object's" {
    try with(struct {
        const source =
            \\extern var c_y: c_int;
            \\extern fn c_fn(c_long) c_long;
            \\const c_msg: [*c]const u8 = @extern([*c]const u8, .{ .name = "c_msg" });
            \\var refs: struct { y: *c_int, msg: [*c]const u8 } = .{ .y = &c_y, .msg = c_msg + 7 };
            \\pub fn main() u8 {
            \\    var i: usize = 0;
            \\    _ = &i;
            \\    const strs = [_][*c]const u8{ c_msg, c_msg + 7 };
            \\    const fns = [_]*const fn (c_long) callconv(.c) c_long{ &c_fn, &c_fn };
            \\    return strs[i + 1][0] +% refs.msg[0] +% @as(u8, @intCast(refs.y.* + fns[i](1)));
            \\}
            \\
        ;

        fn check(p: *Project) !void {
            try p.write("m.zig", source);
            try p.expectFull("m.zig", .{ .object = cases.edit }, "no manifest");
            try p.expectFull("m.zig", .{ .object = cases.edit_moved }, "not relinking: UndefinedSymbol");
            var now: []const u8 = source;
            for ([_][3][]const u8{
                .{ "fns[i](1)", "fns[i](2)", "from the manifest" },
                .{ "{ c_msg, c_msg + 7 }", "{ c_msg, c_msg + 8 }", "from the manifest" },
                .{ ".msg = c_msg + 7", ".msg = c_msg + 6", "a declaration's data takes the address of an external symbol" },
                .{ "{ &c_fn, &c_fn }", "{ &c_fn, @extern(*const fn (c_long) callconv(.c) c_long, .{ .name = \"c_other\" }) }", "external symbols changed" },
            }) |edit| {
                now = try std.mem.replaceOwned(u8, p.arena, now, edit[0], edit[1]);
                try p.write("m.zig", now);
                // A lazy build may place constants in another order.
                const got = try p.result("m.zig", .{ .object = cases.edit_moved });
                try p.expectLog(edit[2]);
                try p.full("m.zig", .{ .object = cases.edit_moved, .output = "full" });
                const want = try std.process.run(p.arena, p.threaded.io(), .{ .argv = &.{try p.at("full")} });
                try testing.expectEqual(want.term, got.term);
            }
        }
    }.check);
}

// `mid.f` calls `leaf.f`. Each edit has its own way to leave the old `mid.f`
// in the cache: made inline, or no longer called.
test "an edit reuses nothing that earlier edits made out of date while no code reached it" {
    try with(struct {
        fn check(p: *Project) !void {
            const plain = "";
            const assembly = "comptime { asm (\"\"); }\n";
            for ([_]struct { head: []const u8, call: bool, mid: []const u8, leaf: []const u8, k: u8, exit: u8 }{
                .{ .head = plain, .call = true, .mid = "", .leaf = "", .k = 1, .exit = 28 },
                .{ .head = plain, .call = true, .mid = "inline", .leaf = "inline", .k = 2, .exit = 29 },
                .{ .head = plain, .call = true, .mid = "", .leaf = "inline", .k = 2, .exit = 29 },
                .{ .head = plain, .call = false, .mid = "", .leaf = "inline", .k = 3, .exit = 5 },
                // The new assembly makes this build give up on the quick replay.
                .{ .head = assembly, .call = true, .mid = "", .leaf = "inline", .k = 3, .exit = 30 },
            }) |step| {
                try p.write("a.zig", try p.arena.print(
                    \\{s}pub fn main() u8 {{
                    \\    var x: u8 = 5;
                    \\    _ = &x;
                    \\    return if ({}) @import("top.zig").f(x) +% @import("leaf.zig").f(x) else x;
                    \\}}
                    \\
                , .{ step.head, step.call }));
                try p.write("top.zig", "const mid = @import(\"mid.zig\");\npub fn f(x: u8) u8 {\n    return mid.f(x +% mid.k);\n}\n");
                try p.write("mid.zig", try p.arena.print("const leaf = @import(\"leaf.zig\");\npub const k: u8 = 7;\nconst n: u8 = leaf.k;\npub {s} fn f(x: u8) u8 {{\n    return leaf.f(x +% n);\n}}\n", .{step.mid}));
                try p.write("leaf.zig", try p.arena.print("pub const k: u8 = {d};\npub {s} fn f(x: u8) u8 {{\n    return x +% 5;\n}}\n", .{ step.k, step.leaf }));
                try p.expectExit("a.zig", .{ .verify = false }, step.exit);
            }
        }
    }.check);
}

// Emit resolves the entry once, so another's donor must not decide it.
test "a build with another entry point" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig",
                \\pub const _start = {};
                \\export fn foo() callconv(.naked) noreturn {
                \\    asm volatile ("syscall" : : [n] "{rax}" (60), [c] "{rdi}" (7));
                \\}
                \\export fn bar() callconv(.naked) noreturn {
                \\    asm volatile ("syscall" : : [n] "{rax}" (60), [c] "{rdi}" (9));
                \\}
                \\
            );
            try p.expectExit("m.zig", .{ .local = "a", .flags = &.{"-fentry=foo"} }, 7);
            try p.expectExit("m.zig", .{ .local = "b", .flags = &.{"-fentry=bar"} }, 9);
        }
    }.check);
}

test "a custom test runner imports the tested module's modules" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig", "pub const n = 7;\n");
            try p.write("t.zig", "test {}\n");
            try p.write("r.zig", "const m = @import(\"m\");\npub fn main() u8 {\n    return m.n;\n}\n");
            try p.expectExit("t.zig", .{ .command = .@"test", .deps = &.{"m"}, .modules = &.{.{ .name = "m", .path = "m.zig", .deps = &.{} }}, .flags = &.{ "--test-runner", try p.at("r.zig") } }, 7);
        }
    }.check);
}

test "a program's own memcpy is called for a copy, and makes the compiler start again" {
    try with(struct {
        fn check(p: *Project) !void {
            const source = cases.runs.memcpy_own;
            try p.write("m.zig", source);
            try checkResult(p.arena, source, try p.result("m.zig", .{}));
        }
    }.check);
}

// The other CPU bs compiles for, whose code uses SSSE3 and SSE4.
test "a program for x86_64_v2" {
    try with(struct {
        fn check(p: *Project) !void {
            const source = cases.runs.shuffle_same_operand;
            try p.write("m.zig", source);
            try checkResult(p.arena, source, try p.result("m.zig", .{ .cpu = "x86_64_v2" }));
        }
    }.check);
}

// test/run's programs whose header lines have flags. `inline_trace` imports a
// module that does not trace errors, which the other half of its flags says.
test "programs with flags" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("rt.zig", cases.rt);
            try p.write("dep.zig", cases.runs.inline_trace_dep);
            for ([_]struct { []const u8, Project.Options }{
                .{ cases.runs.strip, .{ .flags = &.{"-fstrip"} } },
                .{ cases.runs.no_error_trace, .{ .flags = &.{ "-fno-error-tracing", "-fno-valgrind" } } },
                .{ cases.runs.inline_trace, .{ .deps = &.{"dep"}, .modules = &.{.{ .name = "dep", .path = "dep.zig", .deps = &.{} }}, .module_flags = &.{"-fno-error-tracing"} } },
            }) |case| {
                try p.write("m.zig", case[0]);
                try checkResult(p.arena, case[0], try p.result("m.zig", case[1]));
            }
        }
    }.check);
}

// CodeGen on worker threads writes what the Sema thread alone does, for
// programs with compiler_rt's helpers, error names and generics.
test "one thread and four build the same" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("rt.zig", cases.rt);
            for ([_][]const u8{ remainder, cases.runs.errors, cases.runs.std_patterns }) |source| {
                try p.write("m.zig", source);
                try p.full("m.zig", .{ .threads = "1", .output = "serial" });
                try p.full("m.zig", .{ .threads = "4", .output = "parallel" });
                if (!std.mem.eql(u8, try p.read("serial"), try p.read("parallel"))) return error.OutputDiffers;
            }
        }
    }.check);
}

// The order in which analysis finds exports does not order the symbols.
test "analysis in another order builds the same" {
    try with(struct {
        fn check(p: *Project) !void {
            var text: Io.Writer.Allocating = .init(p.arena);
            for (0..8) |n| try text.writer.print("comptime {{\n    @export(&f{0d}, .{{ .name = \"exported{1d}\" }});\n}}\nfn f{0d}() callconv(.c) u8 {{\n    return {0d};\n}}\nexport var x{1d}: u32 = {0d};\n", .{ n, n * 5 % 8 });
            try text.writer.writeAll("pub fn main() void {}\n");
            try p.write("m.zig", text.written());
            try testing.expectEqual(null, try p.build("m.zig", .{}));
            const in_order = try p.read("out");
            for ([_][]const u8{ "sema:1", "sema:2", "sema:3" }) |schedule| {
                try p.verify("m.zig", .{ .schedule = schedule });
                if (!std.mem.eql(u8, in_order, try p.read("out"))) return error.OutputDiffers;
            }
        }
    }.check);
}

// A relink parses the library again for the dynamic tables, and another
// version of it replays the last build eagerly.
test "edits of a linked shared library" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.addLibc();
            const source = "export fn seen() void {}\nextern fn shared_get() c_int;\nextern fn shared_twice(c_int) c_int;\npub fn main() u8 {\n    return @intCast(shared_get() + shared_twice(21));\n}\n";
            var options: Project.Options = .{ .target = "x86_64-linux-gnu", .flags = &.{ "-lc", "-rdynamic", "-rpath", "/lib/x" }, .library = cases.shared };
            try p.write("m.zig", source);
            try p.expectFull("m.zig", options, "no manifest");
            try p.delete("out");
            try p.expectFull("m.zig", options, "no input changed; relinked");
            try p.write("m.zig", try std.mem.replaceOwned(u8, p.arena, source, "21", "22"));
            try p.expectFull("m.zig", options, "inputs changed");
            try p.expectLazy(true);
            options.library = cases.shared_code;
            try p.expectFull("m.zig", options, "inputs changed");
            try p.expectLazy(false);
            options.library = cases.shared_gone;
            try p.expectErrors("m.zig", options, "shared_twice");
            // From 1 MiB on, a stat stands for the bytes: a touch is a change,
            // and `compile` writes the library for each build.
            options.library = try std.mem.concat(p.arena, u8, &.{ cases.shared, try p.arena.alloc(u8, 1 << 20) });
            options.settled = true;
            options.verify = false;
            try p.expectFull("m.zig", options, "inputs changed");
            try p.expectFull("m.zig", options, "inputs changed");
            // An object's first strong reference makes the library needed.
            const linked: Project.Options = .{ .target = options.target, .flags = options.flags, .library = cases.shared, .sources = &.{"c.c"}, .local = "weak", .donors = false };
            try p.write("m.zig", "extern fn c_fn() c_int;\npub fn main() u8 {\n    return @intCast(c_fn());\n}\n");
            for ([_]struct { []const u8, []const u8 }{ .{ "__attribute__((weak)) ", "no manifest" }, .{ "", "imports" } }) |step| {
                try p.write("c.c", try p.arena.print("{s}int shared_get(void);\nint c_fn(void) {{ return shared_get ? shared_get() : 0; }}\n", .{step[0]}));
                try p.expectFull("m.zig", linked, step[1]);
            }
        }
    }.check);
}

// The link from the manifest alone has every option and symbol that the
// link of the first build had from Emit.
test "a relink writes the first build's bytes, whatever the command line" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig",
                \\extern fn no_weak() void;
                \\const weak = @extern(?*const fn () callconv(.c) void, .{ .name = "no_weak", .linkage = .weak });
                \\extern const __ehdr_start: u8;
                \\var code: u16 = 2;
                \\var x: f64 = 7;
                \\export threadlocal var t: u8 = 1;
                \\fn plain() callconv(.c) u8 {
                \\    return 3;
                \\}
                \\fn other() callconv(.c) u8 {
                \\    return 4;
                \\}
                \\comptime {
                \\    @export(&plain, .{ .name = "weak_fn", .linkage = .weak });
                \\    @export(&other, .{ .name = "hidden_fn", .visibility = .hidden });
                \\    @export(&other, .{ .name = "protected_fn", .visibility = .protected });
                \\}
                \\pub fn main() u8 {
                \\    if (weak) |f| f();
                \\    const name = @errorName(@errorFromInt(code));
                \\    return @as(u8, @truncate(@intFromPtr(&__ehdr_start))) + name[0] + t + @as(u8, @intFromFloat(@rem(x, 4)));
                \\}
                \\
            );
            try p.write("o.zig",
                \\extern threadlocal var other_t: c_int;
                \\extern fn strong() void;
                \\const weak = @extern(?*const fn () callconv(.c) void, .{ .name = "weak", .linkage = .weak });
                \\export fn f() c_int {
                \\    strong();
                \\    if (weak) |w| w();
                \\    const hidden = @extern(*const u8, .{ .name = "hidden", .visibility = .hidden, .relocation = .pcrel });
                \\    return other_t + hidden.*;
                \\}
                \\
            );
            try p.write("a.zig",
                \\pub fn main() void {
                \\    asm volatile (
                \\        \\ nop
                \\        \\ .globl label
                \\        \\label:
                \\        \\ nop
                \\    );
                \\}
                \\
            );
            try p.write("c.zig",
                \\extern var c_y: c_int;
                \\extern fn c_fn(c_long) c_long;
                \\var placed: u8 linksection("placed") = 1;
                \\var code: u16 = 2;
                \\export fn seen() void {}
                \\pub fn main() u8 {
                \\    return @as(u8, @intCast(c_y + c_fn(2))) + placed + @errorName(@errorFromInt(code))[0];
                \\}
                \\
            );
            for ([_]struct { []const u8, Project.Options }{
                .{ "c.zig", .{ .object = cases.edit, .flags = &.{ "--stack", "1048576" } } },
                .{ "c.zig", .{ .object = cases.edit, .flags = &.{"-fstrip"} } },
                .{ "a.zig", .{ .target = "aarch64-linux" } },
                .{ "m.zig", .{} },
                .{ "m.zig", .{ .flags = &.{ "--stack", "1048576" } } },
                .{ "m.zig", .{ .flags = &.{"-fstrip"} } },
                .{ "m.zig", .{ .command = .build_obj } },
                .{ "o.zig", .{ .command = .build_obj } },
                .{ "o.zig", .{ .command = .build_lib } },
                .{ "a.zig", .{ .command = .build_obj, .target = "aarch64-linux" } },
            }) |case| {
                errdefer print("{s} {t} {s} {any}\n", .{ case[0], case[1].command, case[1].target, case[1].flags });
                try p.expectFull(case[0], case[1], "manifest");
                try p.delete("out");
                try p.expectFull(case[0], case[1], "no input changed; relinked");
            }
        }
    }.check);
}

test "objects and archives built again after edits" {
    try with(struct {
        fn check(p: *Project) !void {
            const source = cases.obj_lib;
            try p.write("c.c", "const char *member_text(void);\nint c_two(void) { return member_text()[0]; }\n");
            // An archive of one member, which only the C source needs.
            try p.write("member.zig", "export fn member_text() [*:0]const u8 { return \"text of the member\"; }\n");
            try p.full("member.zig", .{ .command = .build_lib, .output = "libmember.a" });
            const edited = try std.mem.replaceOwned(u8, p.arena, source, "return counter + calls;", "return counter + calls + 1;");
            const unlinked = try std.mem.replaceOwned(u8, p.arena, source, "return viaTable(x) + 1;", "return x + 1;");
            const weak = try std.mem.replaceOwned(u8, p.arena, source, "return viaTable(x) + 1;", "return @extern(?*const fn (u32) callconv(.c) u32, .{ .name = \"c_twice\", .linkage = .weak }).?(x) + 1;");
            for ([_]core.options.Command{ .build_obj, .build_lib }) |command| for ([_]bool{ false, true }) |merges| {
                // With other objects, an object merges them, and an archive has them as members.
                const name = try p.arena.print("{t}-{}", .{ command, merges });
                const options: Project.Options = .{ .command = command, .local = name, .donors = false, .output = "lib.a", .object = if (merges) cases.edit else null, .sources = if (merges) &.{"c.c"} else &.{}, .flags = if (merges) &.{try p.at("libmember.a")} else &.{} };
                const Step = struct { []const u8, []const u8 };
                for ([_]Step{
                    .{ source, "no manifest" },
                    .{ source, "relinked" },
                    .{ edited, "from the manifest" },
                    .{ unlinked, "external symbols changed" },
                    .{ source, "replayed" },
                    .{ weak, "external symbols changed" },
                    .{ weak, "relinked" },
                }) |step| {
                    try p.write("lib.zig", step[0]);
                    if (std.mem.eql(u8, step[1], "relinked")) try p.delete("lib.a");
                    try p.expectFull("lib.zig", options, step[1]);
                }
                if (!merges) continue;
                const built = try p.read("lib.a");
                for ([_][]const u8{ "bs_add", "c_two", "c_fn" }) |symbol| try expectContains(built, symbol);
                // As upstream, a library leaves the archive to the final link.
                try testing.expectEqual(command == .build_obj, std.mem.find(u8, built, "text of the member") != null);
            };
        }
    }.check);
}

// The edit is not in what exports: a constant it reads, or an import of its
// file. Until this was checked, the last build's export stayed, as a symbol of
// the function if something still linked it and as an undefined one if not.
test "edits that take an export away" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("a.zig", "pub noinline fn f() callconv(.c) u8 { return 7; }\n");
            try p.write("b.zig", "export fn direct() void {}\n");
            for ([_]core.options.Command{ .build_exe, .build_obj }) |command| for ([_][]const u8{ "return 0;", "return @import(\"a.zig\").f();" }) |body| {
                const program =
                    \\export fn kept() void {{}}
                    \\const c = @import("c.zig");
                    \\comptime {{ if (c.on) @export(&@import("a.zig").f, .{{ .name = "exported" }}); }}
                    \\comptime {{ if (c.file) _ = @import("b.zig"); }}
                    \\pub fn main() u8 {{ {s} }}
                    \\
                ;
                try p.write("m.zig", try p.arena.print(program, .{body}));
                const options: Project.Options = .{ .command = command, .local = try p.arena.print("{t}-{d}", .{ command, body.len }), .donors = false };
                for ([_][3][]const u8{
                    .{ "true", "true", "no manifest" },
                    .{ "false", "true", "building again eagerly" },
                    .{ "false", "false", "building again eagerly" },
                    .{ "true", "false", "building again eagerly" },
                }) |step| {
                    try p.write("c.zig", try p.arena.print("pub const on = {s};\npub const file = {s};\n", .{ step[0], step[1] }));
                    try p.expectFull("m.zig", options, step[2]);
                }
            };
        }
    }.check);
}

test "an edit with an error beside an export whose name an unchanged file exports" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("other.zig",
                \\export fn declared() void {}
                \\comptime {
                \\    @export(&two, .{ .name = "called" });
                \\}
                \\pub fn two() callconv(.c) void {}
                \\
            );
            try p.write("keeps.zig", "pub fn two() void {\n    @import(\"other.zig\").two();\n}\n");
            try p.write("m.zig", "pub fn main() void {\n    @import(\"keeps.zig\").two();\n    @import(\"edited.zig\").one();\n}\n");
            for ([_][]const u8{
                "export fn declared() void {}\n",
                "export fn called() void {}\n",
                "comptime {\n    @export(&one, .{ .name = \"declared\" });\n}\n",
                "comptime {\n    @export(&one, .{ .name = \"called\" });\n}\n",
            }) |added| for ([_][]const u8{
                "pub fn one() callconv(.c) void {\n    _ = @as(u8, 256);\n}\n",
                // An error that needs no analysis.
                "pub fn one() callconv(.c) void {}\nfn unused() void {\n    undeclared;\n}\n",
            }) |mistake| {
                try p.write("edited.zig", "pub fn one() callconv(.c) void {}\n");
                try testing.expectEqual(null, try p.build("m.zig", .{}));
                try p.write("edited.zig", try std.mem.concat(p.arena, u8, &.{ mistake, added }));
                const errors = try p.build("m.zig", .{}) orelse return error.Compiled;
                try expectContains(errors, "exported symbol collision");
                p.quiet = true;
                try testing.expectError(error.CompileErrors, p.full("m.zig", .{}));
                p.quiet = false;
                try testing.expectEqualStrings(p.errors, errors);
            };
        }
    }.check);
}

// Code reaches these externs without a slot that the link writes, so it holds
// the export itself, which no dependency of the function names. Until such a
// function was analyzed again, it kept a variable that was no longer exported.
test "edits of an export that code reaches without a slot" {
    try with(struct {
        fn check(p: *Project) !void {
            for ([_][2][]const u8{ .{ "", ".relocation = .pcrel, .visibility = .hidden" }, .{ "threadlocal ", ".is_thread_local = true" } }) |kind| {
                const program =
                    \\{s}{s}var x: u8 = 5;
                    \\var y: u8 = 9;
                    \\{s}
                    \\noinline fn get() u8 {{
                    \\    return @extern(*u8, .{{ .name = "x", {s} }}).*;
                    \\}}
                    \\pub fn main() u8 {{
                    \\    return get() + 2 * x + y;
                    \\}}
                    \\
                ;
                const options: Project.Options = .{ .local = if (kind[0].len == 0) "pcrel" else "tls", .donors = false, .verify = false };
                try p.write("m.zig", try p.arena.print(program, .{ "export ", kind[0], "", kind[1] }));
                try testing.expectEqual(null, try p.build("m.zig", options));
                try p.write("m.zig", try p.arena.print(program, .{ "", kind[0], "", kind[1] }));
                try p.expectErrors("m.zig", options, "undefined symbol: x");
                // A thread-local is not comptime-known, as `@export` wants.
                if (kind[0].len != 0) continue;
                try p.write("m.zig", try p.arena.print(program, .{ "export ", kind[0], "", kind[1] }));
                try p.expectExit("m.zig", options, 24);
                try p.write("m.zig", try p.arena.print(program, .{ "", kind[0], "comptime { @export(&y, .{ .name = \"x\" }); }", kind[1] }));
                try p.expectExit("m.zig", options, 28);
            }
            // The first such code, in a build that has no other use of the
            // file with the export.
            try p.write("x.zig", "export var x: u8 = 5;\n");
            for ([_][]const u8{ "3", "@extern(*u8, .{ .name = \"x\", .relocation = .pcrel, .visibility = .hidden }).*" }, [_]u8{ 3, 5 }) |value, code| {
                try p.write("m.zig", try p.arena.print("comptime {{\n    _ = @import(\"x.zig\");\n}}\nnoinline fn get() u8 {{\n    return {s};\n}}\npub fn main() u8 {{\n    return get();\n}}\n", .{value}));
                try p.expectExit("m.zig", .{ .donors = false, .verify = false }, code);
            }
            // The same of data, which binds without a slot too.
            for ([_][]const u8{ "&y", "@extern(*u8, .{ .name = \"x\" })" }, [_]u8{ 9, 5 }) |value, code| {
                try p.write("m.zig", try p.arena.print("comptime {{\n    _ = @import(\"x.zig\");\n}}\nvar y: u8 = 9;\nvar ptr: *u8 = {s};\npub fn main() u8 {{\n    return ptr.*;\n}}\n", .{value}));
                try p.expectExit("m.zig", .{ .donors = false, .verify = false }, code);
            }
        }
    }.check);
}

// Its lines name the columns of the declaration's own line.
test "edit that moves an exported function along its line" {
    try with(struct {
        fn check(p: *Project) !void {
            for ([_]bool{ false, true }) |eager| {
                const options: Project.Options = .{ .eager = eager, .donors = false, .local = if (eager) "eager" else "lazy" };
                for ([_][]const u8{ "", "comptime { _ = &entry; } ", "comptime { _ = &entry; }    " }, 0..) |before, n| {
                    try p.write("m.zig", try p.arena.print("var entry: u8 = 1;\n{s}export fn f() u8 {{ return entry; }}\npub fn main() u8 {{ return f(); }}\n", .{before}));
                    try p.expectFull("m.zig", options, if (n == 0) "no manifest" else "replayed");
                }
            }
        }
    }.check);
}

// `sum`'s body is analyzed again to be inlined, and reads the slice that `C`
// captures. Nothing else in the edit build needs the layout of `R`.
test "edit that inlines a cached body reading a slice a type captures" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig",
                \\const a = @import("a.zig");
                \\var n: u8 = 3;
                \\fn g(x: u8) u8 { return a.sum(a.C, x); }
                \\pub fn main() u8 { return g(n); }
            );
            for ([_][]const u8{ "0", "1" }, [_][]const u8{ "no manifest", "replayed" }) |add, how| {
                try p.write("a.zig", try p.arena.print(
                    \\const R = struct {{ x: u8, y: []const u8 }};
                    \\fn Codec(comptime rs: ?[]const R) type {{ return struct {{ const list = rs; }}; }}
                    \\fn key(comptime Q: type, comptime x: u8) []const u8 {{
                    \\    comptime {{
                    \\        for (Q.list.?) |r| if (r.x == x) return r.y;
                    \\        return "";
                    \\    }}
                    \\}}
                    \\pub const C = Codec(&.{{ .{{ .x = 1, .y = "ab" }}, .{{ .x = 2, .y = "cd" }} }});
                    \\pub fn sum(comptime Q: type, x: u8) u8 {{ return out(comptime key(Q, 1), x) +% out(comptime key(Q, 2), x); }}
                    \\fn out(k: []const u8, x: u8) u8 {{ return k[x % 2] + {s}; }}
                , .{add}));
                try p.expectFull("m.zig", .{}, how);
            }
        }
    }.check);
}

// The cache recorded that `g` was gone, and not where it is when it came
// back with a build that did not need it. The function that calls it since
// was analyzed again by every build after an edit, of any file.
test "a function that came back is not analyzed again by every build" {
    try with(struct {
        fn check(p: *Project) !void {
            const options: Project.Options = .{ .verify = false, .donors = false };
            const program = "const c = @import(\"c.zig\");\npub fn main() u8 {{\n    return f();\n}}\nnoinline fn f() u8 {{\n    return if (c.on) @This().g() else 1;\n}}\n{s}";
            const steps = [_]struct { on: bool, g: []const u8 }{
                .{ .on = true, .g = "noinline fn g() u8 {\n    return h();\n}\nnoinline fn h() u8 {\n    return 2;\n}\n" },
                .{ .on = false, .g = "" },
                .{ .on = false, .g = "noinline fn g() u8 {\n    return 3;\n}\n" },
                .{ .on = true, .g = "noinline fn g() u8 {\n    return 3;\n}\n" },
            };
            try p.write("other.zig", "");
            for (steps, [_]u8{ 2, 1, 1, 3 }) |step, code| {
                try p.write("m.zig", try p.arena.print(program, .{step.g}));
                try p.write("c.zig", try p.arena.print("pub const other = @import(\"other.zig\");\npub const on = {};\n", .{step.on}));
                try p.expectExit("m.zig", options, code);
            }
            try p.write("other.zig", "const unused = 1;\n");
            try p.expectExit("m.zig", options, 3);
            const redone = p.redone orelse return error.NotReplayed;
            try testing.expectEqual(0, redone.len);
        }
    }.check);
}

// Functions that state one `linksection` are placed in source order, which an
// edit that analyzes none of them again can change.
test "edits that move functions of a section" {
    try with(struct {
        fn check(p: *Project) !void {
            const a = "noinline fn a() linksection(\".text.k\") u8 {\n    return 1;\n}\n";
            const b = "noinline fn b() linksection(\".text.k\") u8 {\n    return a() + 1;\n}\n";
            const main = "pub fn main() u8 {\n    return a() + b();\n}\n";
            for ([_]bool{ false, true }) |eager| {
                const options: Project.Options = .{ .eager = eager, .donors = false, .local = if (eager) "eager" else "lazy" };
                for ([_][]const u8{ a ++ b ++ main, "\n" ++ a ++ b ++ main, b ++ a ++ main, "x: u8,\n" ++ a ++ b ++ main, "x: u8,\ny: u8,\n" ++ b ++ a ++ main }, 0..) |program, n| {
                    try p.write("m.zig", program);
                    try p.expectFull("m.zig", options, if (n == 0) "no manifest" else "replayed");
                }
            }
        }
    }.check);
}

// Clang compiles again only what changed, and the build must take the new
// object, at the old one's path, for a changed link input.
test "edits of C, assembly and LLVM IR sources and their headers" {
    try with(struct {
        fn check(p: *Project) !void {
            const zig = "extern fn c_fn(c_int) c_int;\nextern fn s_fn() c_int;\nextern fn i_fn() c_int;\npub fn main() u8 {\n    return @intCast(c_fn(2) + s_fn() + i_fn());\n}\n";
            const c = "#include \"add.h\"\nint c_fn(int x) { return x + ADD; }\n";
            const relinked = "1 link inputs changed and nothing else; relinked";
            const options: Project.Options = .{ .sources = &.{ "c.c", "s.S", "i.ll" } };
            for ([_]struct { []const u8, []const u8, []const u8, u8 }{
                .{ "add.h", "#define ADD 1\n", "", 0 },
                .{ "s.h", "#define S 10\n", "", 0 },
                .{ "s.S", "#include \"s.h\"\n.globl s_fn\ns_fn:\n mov $S, %eax\n ret\n", "", 0 },
                .{ "i.ll", "define i32 @i_fn() {\n  ret i32 5\n}\n", "", 0 },
                .{ "m.zig", zig, "", 0 },
                .{ "c.c", c, "no manifest", 18 },
                // Written again as it was.
                .{ "c.c", c, "not relinking", 18 },
                .{ "c.c", "#include \"add.h\"\nint c_fn(int x) { return 2 * x + ADD; }\n", relinked, 20 },
                .{ "add.h", "#define ADD 2\n", relinked, 21 },
                .{ "s.h", "#define S 20\n", relinked, 31 },
                .{ "m.zig", "extern fn c_fn(c_int) c_int;\nextern fn s_fn() c_int;\nextern fn i_fn() c_int;\npub fn main() u8 {\n    return @intCast(c_fn(3) + s_fn() + i_fn());\n}\n", "replaying eagerly", 33 },
            }) |step| {
                try p.write(step[0], step[1]);
                if (step[2].len == 0) continue;
                try p.expectFull("m.zig", options, step[2]);
                const ran = try std.process.run(p.arena, p.threaded.io(), .{ .argv = &.{try p.at("out")} });
                try testing.expectEqual(std.process.Child.Term{ .exited = step[3] }, ran.term);
            }
        }
    }.check);
}

// Builds that differ only in what `builtin` says share donors and stored
// code, but types that ask it lay out differently: with musl's libc, std's
// `iovec` lengths and signal state do. -fstrip stands in for -lc here, with
// -ferror-tracing, which it turns off and which changes the code.
test "builds whose builtin differs reuse only what is the same in both" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig",
                \\const libc = @import("builtin").strip_debug_info;
                \\const Vec = struct { len: if (libc) u32 else usize, ptr: [*]const u8 };
                \\const State = struct { action: [if (libc) 19 else 4]u64, value: u8 };
                \\var state: State = undefined;
                \\noinline fn addVec(vecs: []Vec, bytes: []const u8) void {
                \\    vecs[0] = .{ .ptr = bytes.ptr, .len = @intCast(bytes.len) };
                \\}
                \\inline fn finish(s: *const State) u8 {
                \\    return s.value;
                \\}
                \\fn Call(comptime T: type) type {
                \\    return struct {
                \\        noinline fn fail(x: T) T {
                \\            return x + finish(&state);
                \\        }
                \\    };
                \\}
                \\pub fn main() u8 {
                \\    var vecs: [2]Vec = undefined;
                \\    addVec(&vecs, "four");
                \\    state.value = 3;
                \\    return Call(u8).fail(@intCast(vecs[0].len));
                \\}
                \\
            );
            for ([_]struct { []const u8, bool, bool }{ .{ "a", false, true }, .{ "b", true, true }, .{ "c", false, true }, .{ "d", true, false }, .{ "e", false, false } }, 0..) |build, i| {
                const options: Project.Options = .{ .local = build[0], .flags = if (build[1]) &.{ "-fstrip", "-ferror-tracing" } else &.{}, .donors = build[2] };
                try p.expectFull("m.zig", options, if (i != 0 and build[2]) "replaying donor" else "");
                const ran = try std.process.run(p.arena, p.threaded.io(), .{ .argv = &.{try p.at("out")} });
                try testing.expectEqual(std.process.Child.Term{ .exited = 7 }, ran.term);
                try p.delete("out");
                try p.expectFull("m.zig", options, "no input changed; relinked");
            }
        }
    }.check);
}

// No aarch64 CPU runs these: `verify` compares each edit's code with a full
// build's, and test/programs runs the same programs built once.
test "edit builds of programs for aarch64-linux" {
    try eachCase(&.{ "//! rebuild-without: ", "//! rebuild-replace: " }, struct {
        fn check(p: *Project, name: []const u8, source: []const u8, before: []const u8) !void {
            if (std.mem.find(u8, source[0 .. std.mem.find(u8, source, "\n\n") orelse source.len], "aarch64-linux") == null) return;
            const options: Project.Options = .{ .target = "aarch64-linux" };
            for ([_][]const u8{ before, source }) |text| {
                try p.write(name, text);
                try p.expectFull(name, options, "");
            }
            try p.delete("out");
            try p.expectFull(name, options, "relinked");
        }
    }.check);
}

// A field added to a file that is a struct leaves the file's type nothing to
// be found by until analysis makes it again, and so what captured it. The walk
// reaches `start` before that, from `spawn`, which stays as it was and takes
// `start`'s address: it must not take `start` for gone.
test "edit that adds a field to a type a generic function captured" {
    try with(struct {
        fn worker(p: *Project, named: bool, fields: []const u8, add: u8) !void {
            const body = try p.arena.print("n: u8,\n{s}\npub fn work(w: *const Worker) u8 {{\n    return w.n + {d};\n}}\n", .{ fields, add });
            try p.write("Worker.zig", if (named)
                try p.arena.print("pub const Worker = struct {{\n{s}}};\n", .{body})
            else
                try p.arena.print("{s}pub const Worker = @This();\n", .{body}));
        }

        fn check(p: *Project) !void {
            try p.write("spawn.zig",
                \\pub fn spawn(function: anytype, context: *const anyopaque) u8 {
                \\    const Erased = struct {
                \\        fn start(c: *const anyopaque) u8 {
                \\            return function(@ptrCast(@alignCast(c)));
                \\        }
                \\    };
                \\    return run(&Erased.start, context);
                \\}
                \\noinline fn run(start: *const fn (*const anyopaque) u8, context: *const anyopaque) u8 {
                \\    return start(context);
                \\}
                \\
            );
            try p.write("m.zig",
                \\const Worker = @import("Worker.zig").Worker;
                \\const spawn = @import("spawn.zig").spawn;
                \\pub fn main() u8 {
                \\    const w: *const Worker = &.{ .n = 3 };
                \\    return spawn(Worker.work, w);
                \\}
                \\
            );
            for ([_]bool{ false, true }) |named| {
                try worker(p, named, "", 1);
                try p.expectExit("m.zig", .{}, 4);
                try worker(p, named, "extra: u64 = 0,\n", 1);
                try p.expectExit("m.zig", .{}, 4);
                try p.expectExit("m.zig", .{}, 4);
                try worker(p, named, "", 2);
                try p.expectExit("m.zig", .{}, 5);
            }
        }
    }.check);
}

// A union's generated tag enum is the same item whatever its fields. The build
// after the one that changed them reads them from the cache.
test "edits after a union's fields or its tag's values changed" {
    try with(struct {
        fn check(p: *Project) !void {
            const main = "const U = @import(\"u.zig\").U;\nconst k = @import(\"k.zig\");\nvar u: U = .{{ .a = 3 }};\n" ++
                "noinline fn get(x: U) u8 {{\n    return switch (x) {{\n        .a => |n| n,\n        else => 9,\n    }};\n}}\n" ++
                "fn is(x: U) bool {{\n    return x == .{s};\n}}\n" ++
                "pub fn main() u8 {{\n    return get(u) + @intFromBool(is(u)) + @backingInt(@as(@typeInfo(U).@\"union\".tag_type.?, u)) + {d};\n}}\n";
            const no_c = "const k = @import(\"k.zig\");\npub const U = union(enum(u8)) { a: u8 = k.a, b: u16 = 90 };\n";
            const with_c = "const k = @import(\"k.zig\");\npub const U = union(enum(u8)) { c, a: u8 = k.a, b: u16 = 90 };\n";
            for ([_]bool{ false, true }) |eager| {
                const options: Project.Options = .{ .eager = eager, .donors = false, .local = if (eager) "eager" else "lazy" };
                for ([_]struct { []const u8, []const u8, []const u8, u8, u8 }{
                    .{ no_c, "pub const a = 10;\n", "b", 0, 13 },
                    .{ with_c, "pub const a = 10;\n", "b", 0, 13 },
                    .{ with_c, "pub const a = 10;\n", "c", 1, 14 },
                    .{ with_c, "pub const a = 20;\n", "c", 1, 24 },
                    .{ with_c, "pub const a = 20;\n", "a", 2, 26 },
                }) |step| {
                    try p.write("u.zig", step[0]);
                    try p.write("k.zig", step[1]);
                    try p.write("m.zig", try p.arena.print(main, .{ step[2], step[3] }));
                    try p.expectExit("m.zig", options, step[4]);
                }
            }
        }
    }.check);
}

// A lazy build loads `Map(T)`'s functions, which no edit reached, and with
// them the tag type, before the union, which one did. The union was then
// analyzed with the old values.
test "edit of a tag's values from another file, with the tag type loaded first" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("u.zig", "const k = @import(\"k.zig\");\npub const U = union(enum(u8)) { b: u8 = 0, a: u8 = k.n };\npub const T = @typeInfo(U).@\"union\".tag_type.?;\n");
            try p.write("map.zig",
                \\pub fn has(T: type, s: []const u8) bool {
                \\    return Map(T).get(&.{}, s) != null;
                \\}
                \\fn Map(V: type) type {
                \\    return struct {
                \\        values: *const Values = &empty,
                \\        const empty: Values = .{ .v = &.{} };
                \\        const Values = struct { v: []const V };
                \\        fn get(m: *const @This(), s: []const u8) ?V {
                \\            if (m.index(s)) |i| return m.values.v[i];
                \\            return null;
                \\        }
                \\        fn index(m: *const @This(), s: []const u8) ?usize {
                \\            _ = m;
                \\            return if (s.len == 5) 1 else null;
                \\        }
                \\    };
                \\}
                \\
            );
            try p.write("m.zig",
                \\const u = @import("u.zig");
                \\const map = @import("map.zig");
                \\var x: u.U = .{ .a = 7 };
                \\noinline fn d(v: u.U) u8 {
                \\    switch (v) {
                \\        inline else => |_, t| return @backingInt(t),
                \\    }
                \\}
                \\pub fn main() u8 {
                \\    if (map.has(u.T, "b")) return 1;
                \\    return d(x);
                \\}
                \\
            );
            for ([_]u8{ 6, 7, 9, 6 }) |n| {
                try p.write("k.zig", try p.arena.print("pub const n = {d};\n", .{n}));
                try p.expectExit("m.zig", .{}, n);
            }
        }
    }.check);
}

// The type of `.{w}` holds `w`'s value, so `spawn`'s recorded instance names a
// `Worker` with the fields it had. The walk reaches the instance before `main`,
// the only one that names it, is analyzed again, and must not make that value
// of a `Worker` whose field has another type or that has another field.
test "edit that changes a type whose value a generic instance holds" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("spawn.zig",
                \\pub fn spawn(function: anytype, args: anytype) u8 {
                \\    const Args = @TypeOf(args);
                \\    const Erased = struct {
                \\        fn start(context: *const anyopaque) u8 {
                \\            const a: *const Args = @ptrCast(@alignCast(context));
                \\            return function(a.*[0]);
                \\        }
                \\    };
                \\    return run(&Erased.start, @ptrCast(&args));
                \\}
                \\noinline fn run(start: *const fn (*const anyopaque) u8, context: *const anyopaque) u8 {
                \\    return start(context);
                \\}
                \\
            );
            try p.write("m.zig",
                \\const Worker = @import("Worker.zig");
                \\const spawn = @import("spawn.zig").spawn;
                \\pub fn main() u8 {
                \\    const w: *const Worker = &.{ .n = 3 };
                \\    return spawn(Worker.work, .{w});
                \\}
                \\
            );
            for ([_][]const u8{ "extra: []const u8 = \"\",", "extra: u8 = 0,", "", "extra: u8 = 0,", "extra: [3]u8 = @splat(0),", "" }) |field| {
                try p.write("Worker.zig", try p.arena.print("n: u8,\n{s}\nconst Worker = @This();\npub fn work(w: *const Worker) u8 {{\n    return w.n + 1;\n}}\n", .{field}));
                try p.expectExit("m.zig", .{}, 4);
            }
        }
    }.check);
}

// Taking the address of a declaration that states its type reads only the
// type, and of one that does not its value. A reader's dependencies are then
// other ones after an edit that only states or drops the type.
test "edit that states a declaration's type" {
    try with(struct {
        fn check(p: *Project) !void {
            for ([_][]const u8{ "var x = @as(u8, 5);", "var x: u8 = 5;", "var x: u8 = 6;", "var x = @as(u8, 6);", "var x = @as(u8, 7);" }, [_]u8{ 5, 5, 6, 6, 7 }) |decl, code| {
                try p.write("m.zig", try p.arena.print("{s}\npub fn main() u8 {{\n    return get(&x);\n}}\nnoinline fn get(p: *const u8) u8 {{\n    return p.*;\n}}\n", .{decl}));
                try p.expectExit("m.zig", .{}, code);
            }
        }
    }.check);
}

// Taking a declaration's address reads its type and the rest of what it
// declares, but not its value. Until that was in what the cache compares, a
// function wrote to a variable that had become a constant.
test "edit of how a declaration whose address is taken is declared" {
    try with(struct {
        fn check(p: *Project) !void {
            const Step = struct { decl: []const u8, code: u8 = 0, message: ?[]const u8 = null };
            for ([_]Step{
                .{ .decl = "var x: u8 = 5;", .code = 10 },
                .{ .decl = "const x: u8 = 5;", .message = "cannot assign to constant" },
                .{ .decl = "threadlocal var x: u8 = 5;", .message = "unable to resolve comptime value" },
                .{ .decl = "var x: u8 = 5;", .code = 10 },
                .{ .decl = "var x: u8 align(16) = 5;", .code = 25 },
            }) |step| {
                try p.write("m.zig", try p.arena.print("{s}\nconst p = &x;\nnoinline fn set() void {{\n    x = 9;\n}}\nnoinline fn alignment() u8 {{\n    return @typeInfo(@TypeOf(&x)).pointer.attrs.@\"align\" orelse 1;\n}}\npub fn main() u8 {{\n    set();\n    return p.* + alignment();\n}}\n", .{step.decl}));
                if (step.message) |message| try p.expectErrors("m.zig", .{}, message) else try p.expectExit("m.zig", .{}, step.code);
            }
        }
    }.check);
}

// An anonymous type's key numbers its instruction from the start of its
// declaration, or of its field's type. Code put before two such types moves
// the first onto the second's old key for one of these amounts. Neither the
// second's recorded method nor the type under its old key may then stand for
// the first. Only the padding's line changes: a method that moves within its
// line is analyzed again anyway.
test "edit that moves a type to where another one was" {
    try with(struct {
        const amounts = 24;

        fn program(p: *Project, padded: bool, add: u8) !void {
            var text: Io.Writer.Allocating = .init(p.arena);
            const w = &text.writer;
            try w.writeAll("fn Pair(comptime n: anytype, comptime A: type, comptime B: type) type {\n    _ = n;\n    return struct { pub const First = A; pub const Second = B; };\n}\n");
            const first = try p.arena.print("struct {{ a: T, noinline fn get(s: *const @This()) u8 {{ return s.a + {d}; }} }}", .{add});
            const second = "struct { a: T, noinline fn get(s: *const @This()) u8 { return s.a + 2; } }";
            for (0..amounts) |n| {
                var padding: []const u8 = "";
                for (0..if (padded) n else 0) |i| padding = try p.arena.print("{s}{d},", .{ padding, 300 + i });
                try w.print(
                    \\fn Local{0d}(comptime T: type) type {{
                    \\    _ = .{{{1s}}};
                    \\    const A = {2s};
                    \\    const B = {3s};
                    \\    return struct {{ pub const First = A; pub const Second = B; }};
                    \\}}
                    \\fn Field{0d}(comptime T: type) type {{
                    \\    return struct {{ pair: Pair(.{{{1s}}},
                    \\        {2s},
                    \\        {3s},
                    \\    ) }};
                    \\}}
                    \\
                , .{ n, padding, first, second });
                const types = [_][]const u8{ try p.arena.print("Local{d}(u8)", .{n}), try p.arena.print("@FieldType(Field{d}(u8), \"pair\")", .{n}) };
                for (types, [_][]const u8{ "Local", "Field" }) |ty, name| try w.print(
                    \\noinline fn use{s}{d}() u8 {{
                    \\    const P = {s};
                    \\    const a: P.First = .{{ .a = 10 }};
                    \\    const b: P.Second = .{{ .a = 20 }};
                    \\    return a.get() * 5 + b.get();
                    \\}}
                    \\
                , .{ name, n, ty });
            }
            try w.writeAll("pub fn main() u8 {\n    var wrong: u8 = 0;\n");
            for ([_][]const u8{ "Local", "Field" }) |name| for (0..amounts) |n|
                try w.print("    if (use{s}{d}() != {d}) wrong += 1;\n", .{ name, n, (10 + add) * 5 + 22 });
            try w.writeAll("    return wrong;\n}\n");
            try p.write("m.zig", text.written());
        }

        fn check(p: *Project) !void {
            for ([_]bool{ false, true, false }, [_]u8{ 1, 4, 1 }) |padded, add| {
                try program(p, padded, add);
                try p.expectExit("m.zig", .{ .verify = false }, 0);
            }
            try program(p, true, 5);
            try p.expectExit("m.zig", .{}, 0);
        }
    }.check);
}

// As upstream, whether or not code reads or writes it.
test "a variable in a section is linked while the program names it" {
    try with(struct {
        fn check(p: *Project) !void {
            for ([_]struct { []const u8, u8 }{
                .{ "", 0 },
                .{ "comptime { _ = &entry; }", 1 },
                .{ "comptime { _ = @TypeOf(&entry); }", 1 },
                .{ "", 0 },
                .{ "export fn f() u8 { return entry; }", 1 },
                .{ "comptime { _ = &entry; }\nexport fn f() u8 { return entry; }", 1 },
                .{ "comptime { _ = &entry; }", 1 },
            }) |step| {
                try p.write("m.zig", try p.arena.print(
                    \\var entry: u8 linksection("entries") = 1;
                    \\pub fn main() u8 {{
                    \\    return if (@extern(?*const u8, .{{ .name = "__start_entries", .linkage = .weak }})) |e| e.* else 0;
                    \\}}
                    \\{s}
                    \\
                , .{step[0]}));
                try p.expectExit("m.zig", .{}, step[1]);
            }
        }
    }.check);
}

test "a declaration's data is linked while the program refers to it, not to its value" {
    try with(struct {
        fn check(p: *Project) !void {
            const program =
                \\const table: [4]u8 = .{ 1, 2, 3, 4 };
                \\noinline fn len() u8 {
                \\    return table.len;
                \\}
                \\noinline fn first() u8 {
                \\    return for (&table) |*x| {
                \\        if (x.* > 2) break x.*;
                \\    } else 0;
                \\}
                \\
            ;
            for ([_]struct { []const u8, u8 }{
                .{ "len() + first()", 7 },
                .{ "len()", 4 },
                .{ "len() + first()", 7 },
                .{ "9", 9 },
                .{ "len()", 4 },
            }) |step| {
                try p.write("main.zig", try p.arena.print("{s}pub fn main() u8 {{\n    return {s};\n}}\n", .{ program, step[0] }));
                try p.expectExit("main.zig", .{}, step[1]);
            }
        }
    }.check);
}

// The section of a variable or a function is a result of its declaration,
// whatever file its name comes from.
test "edits to the name of a linksection" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig",
                \\const names = @import("names.zig");
                \\export var a: u8 linksection("first") = 1;
                \\export var b: u8 linksection(names.data) = 2;
                \\noinline fn f() linksection(names.code) u8 {
                \\    return 4;
                \\}
                \\extern const __start_first: u8;
                \\extern const __stop_first: u8;
                \\extern const __start_code: u8;
                \\extern const __stop_code: u8;
                \\pub fn main() u8 {
                \\    const len: u8 = @truncate(@intFromPtr(&__stop_first) - @intFromPtr(&__start_first));
                \\    const inside = @intFromPtr(&f) -% @intFromPtr(&__start_code) < @intFromPtr(&__stop_code) - @intFromPtr(&__start_code);
                \\    return len * 10 + f() + @intFromBool(inside);
                \\}
                \\noinline fn g() linksection("code") callconv(.c) void {}
                \\comptime {
                \\    @export(&g, .{ .name = "g" });
                \\}
                \\
            );
            for ([_]struct { []const u8, []const u8, u8 }{
                .{ "first", "code", 25 },
                .{ "second", "code", 15 },
                .{ "second", ".text.other", 14 },
                .{ "first", "code", 25 },
            }) |step| {
                try p.write("names.zig", try p.arena.print("pub const data = \"{s}\";\npub const code = \"{s}\";\n", .{ step[0], step[1] }));
                try p.expectExit("m.zig", .{}, step[2]);
            }
        }
    }.check);
}

test "an edit beside a function that never returns from a large frame" {
    try with(struct {
        fn check(p: *Project) !void {
            // Its stack probes follow no `ret`.
            const forever =
                \\pub const panic = @import("std").debug.no_panic;
                \\noinline fn forever(x: usize) noreturn {
                \\    var bytes: [20000]u8 = undefined;
                \\    @memset(&bytes, @truncate(x));
                \\    while (true) asm volatile ("" :: [b] "r" (&bytes) : .{ .memory = true });
                \\}
                \\
            ;
            for ([_]u8{ 3, 4 }) |code| {
                try p.write("app.zig", try p.arena.print("{s}var n: usize = 0;\npub fn main() u8 {{\n    if (n != 0) forever(n);\n    return {d};\n}}\n", .{ forever, code }));
                try p.expectExit("app.zig", .{}, code);
            }
            try p.expectLazy(true);
        }
    }.check);
}
