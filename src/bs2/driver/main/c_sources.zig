//! Compile explicit C and C++ inputs in the driver's cwd. No files escape the batch.

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const Allocator = std.mem.Allocator;

const cc = @import("cc");
const depfile = @import("depfile");
const toolchain = @import("toolchain");

pub fn isSourceOrHeader(path: []const u8) bool {
    for ([_][]const u8{ ".h", ".hh", ".hpp", ".hxx" }) |ext| {
        if (std.mem.endsWith(u8, path, ext)) return true;
    }
    return cc.language(path) != null;
}

pub fn linkHint(path: []const u8, err: anyerror) ?[]const u8 {
    if (cc.language(path) != .cpp) return null;
    return switch (err) {
        error.MissingSymbol => "use extern \"C\" interfaces; bs2 links neither libc nor the C++ runtime",
        error.UnsupportedObject, error.UnsupportedRelocation => "freestanding C++ only; give function templates internal linkage (static) and avoid dynamic initialization",
        else => null,
    };
}

/// Probe once per revision with C inputs. The result borrows env or arena.
pub fn discover(arena: Allocator, io: Io, env: *const std.process.Environ.Map) ![]const u8 {
    if (env.get("BS_ZIG")) |path| {
        const candidate = try probe(arena, io, path);
        return switch (toolchain.select(candidate, &.{})) {
            .found => |zig| zig,
            .override_missing => error.ZigOverrideMissing,
            .override_failed => error.ZigOverrideFailed,
            .override_wrong_version => error.ZigOverrideWrongVersion,
            else => unreachable,
        };
    }
    var dirs = std.mem.splitScalar(u8, env.get("PATH") orelse return error.ZigNotFound, Dir.path.delimiter);
    while (dirs.next()) |dir| {
        const path = try Dir.path.join(arena, &.{ if (dir.len == 0) "." else dir, "zig" });
        // Avoid spawning a child for each missing PATH entry. Only the
        // version probe can establish that a candidate is usable.
        Dir.cwd().access(io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => continue,
            error.Canceled => return err,
            else => {},
        };
        const candidate = try probe(arena, io, path);
        switch (toolchain.select(null, &.{candidate})) {
            .found => |zig| return zig,
            .not_found => continue,
            else => unreachable,
        }
    }
    return error.ZigNotFound;
}

fn probe(arena: Allocator, io: Io, path: []const u8) !toolchain.Candidate {
    if (path.len == 0) return .{ .path = path, .observation = .missing };
    const result = std.process.run(arena, io, .{
        .argv = &.{ path, "version" },
        .stdout_limit = .limited(4096),
        .stderr_limit = .limited(4096),
    }) catch |err| return switch (err) {
        error.Canceled, error.OutOfMemory => err,
        error.FileNotFound => .{ .path = path, .observation = .missing },
        else => .{ .path = path, .observation = .failed },
    };
    return .{ .path = path, .observation = if (result.term == .exited and result.term.exited == 0)
        .{ .version_output = result.stdout }
    else
        .failed };
}

pub const History = depfile.History;

/// Return one ELF image per source. Keep headers and diagnostics even when
/// compilation fails so Maker can watch the files needed to fix the error.
pub fn compile(arena: Allocator, io: Io, zig: []const u8, target: cc.Target, sources: []const cc.Source, options: []const cc.Option, cache_dir: []const u8, errors: *Io.Writer, headers: *std.ArrayList([]const u8), history: ?*History) ![]const []const u8 {
    const cwd = Dir.cwd();
    try cwd.createDirPath(io, cache_dir);
    var nonce: [16]u8 = undefined;
    io.random(&nonce);
    const scratch = try arena.print("{s}/cc-{x}", .{ cache_dir, &nonce });
    try cwd.createDir(io, scratch, .fromMode(0o700));
    defer cwd.deleteTree(io, scratch) catch |err| std.log.warn("cannot remove {s}: {t}", .{ scratch, err });

    const objects = try arena.alloc([]const u8, sources.len);
    var max_flags: usize = 0;
    for (sources) |source| max_flags = @max(max_flags, source.flags.len);
    const storage = try arena.alloc([]const u8, cc.max_fixed_args + 2 * options.len + max_flags);
    var batch_failed = false;
    for (sources, objects, 0..) |source, *bytes, i| {
        const object = try arena.print("{s}/{d}.o", .{ scratch, i });
        const deps = try arena.print("{s}/{d}.d", .{ scratch, i });
        const argv = try cc.plan(storage, .{
            .zig = zig,
            .target = target,
            .language = cc.language(source.path) orelse return error.UnsupportedSource,
            .source = source.path,
            .extra_flags = source.flags,
            .object = object,
            .depfile = deps,
            .options = options,
        });
        const result = try std.process.run(arena, io, .{
            .argv = argv,
            .stdout_limit = .limited(4096),
            .stderr_limit = .limited(1 << 20),
        });
        try errors.writeAll(result.stderr);
        const failed = result.term != .exited or result.term.exited != 0;
        const rule = cwd.readFileAlloc(io, deps, arena, .limited(1 << 24)) catch |err|
            if (failed and err == error.FileNotFound) null else return err;
        const start = headers.items.len;
        History.collect(history, i, rule, arena, headers) catch |err| {
            if (!failed or err != error.InvalidDepFile) return err;
            try History.collect(history, i, null, arena, headers);
        };
        // Replay the rule, never stale observations of missing directories.
        if (history != null) {
            const candidates = try cc.shadows(arena, argv, headers.items[start..]);
            for (candidates) |candidate| try headers.append(arena, try watchable(io, candidate));
        }
        if (failed and history == null) return error.CCompilationFailed;
        batch_failed = batch_failed or failed;
        if (batch_failed) continue;
        bytes.* = try cwd.readFileAlloc(io, object, arena, .limited(1 << 28));
    }
    if (batch_failed) return error.CCompilationFailed;
    return objects;
}

// Maker skips nonexistent parent directories. Watch the first missing
// component until the directory appears.
fn watchable(io: Io, path: []const u8) ![]const u8 {
    var candidate = path;
    while (Dir.path.dirname(candidate)) |parent| : (candidate = parent) {
        const stat = Dir.cwd().statFile(io, parent, .{}) catch |err| switch (err) {
            error.Canceled => return err,
            else => continue,
        };
        if (stat.kind == .directory) break;
    }
    return candidate;
}

test "zig cc and c++ observe header edits and clean a failed batch before retry" {
    const testing = std.testing;
    const Reader = @import("elf_object").Reader;
    const io = testing.io;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    var env = try testing.environ.createMap(arena);
    const zig = try discover(arena, io, &env);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const cache = try Dir.path.join(arena, &.{ root, "cache" });
    try tmp.dir.createDirPath(io, "include");
    const include = try Dir.path.join(arena, &.{ root, "include" });
    const c_header = try Dir.path.join(arena, &.{ include, "base.h" });
    const cpp_header = try Dir.path.join(arena, &.{ include, "local value.hpp" });
    const early = try Dir.path.join(arena, &.{ root, "early" });
    const shadow = try Dir.path.join(arena, &.{ early, "base.h" });
    const cpp_shadow = try Dir.path.join(arena, &.{ root, "local value.hpp" });
    const options = [_]cc.Option{ .{ .system = include }, .{ .define = "FIRST=first" }, .{ .define = "EXTRA=7" } };
    const sources = [_]cc.Source{
        .{ .path = try Dir.path.join(arena, &.{ root, "first.c" }), .flags = &.{ "-I", early } },
        .{ .path = try Dir.path.join(arena, &.{ root, "second.cpp" }), .flags = &.{try arena.print("-I{s}", .{root})} },
    };
    try tmp.dir.writeFile(io, .{ .sub_path = "first.c", .data = "#include <base.h>\nint FIRST(void) { return BASE; }\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "second.cpp", .data =
        \\#include <local value.hpp>
        \\extern "C" int FIRST(void);
        \\template<class T> static T add(T n) { return n + VALUE + EXTRA; }
        \\extern "C" int NAME(void) { return add(FIRST()); }
    });
    var history: History = .init(testing.allocator);
    defer history.deinit();
    for ([_][]const u8{ "#define NAME before\n#define VALUE 3\n", "#error broken_header\n", "#define NAME after\n#define VALUE 42\n" }, 0..) |contents, i| {
        var diagnostics: Io.Writer.Allocating = .init(arena);
        if (i == 1) try tmp.dir.createDirPath(io, "early");
        try tmp.dir.writeFile(io, .{ .sub_path = "include/base.h", .data = if (i == 1) "#include \"missing.h\"\n" else "#define BASE 1\n" });
        try tmp.dir.writeFile(io, .{ .sub_path = if (i == 2) "local value.hpp" else "include/local value.hpp", .data = contents });
        var headers: std.ArrayList([]const u8) = .empty;
        const result = compile(arena, io, zig, .{ .triple = "x86_64-linux", .cpu = null }, &sources, &options, cache, &diagnostics.writer, &headers, &history);
        const expected: []const []const u8 = switch (i) {
            0 => &.{ c_header, early, cpp_header, cpp_shadow },
            1 => &.{ c_header, shadow, cpp_header, cpp_shadow },
            else => &.{ c_header, shadow, cpp_shadow },
        };
        try testing.expectEqualDeep(expected, headers.items);
        if (i == 1) {
            try testing.expectError(error.CCompilationFailed, result);
            try testing.expect(std.mem.find(u8, diagnostics.written(), "missing.h") != null);
            try testing.expect(std.mem.find(u8, diagnostics.written(), "broken_header") != null);
        } else {
            try testing.expectEqualStrings("", diagnostics.written());
            const objects = try result;
            try testing.expectEqual(2, objects.len);
            for (objects, [_][]const u8{ "first", if (i == 0) "before" else "after" }) |bytes, name| {
                var reader = try Reader.init(bytes);
                try testing.expectEqualStrings(name, (try reader.next()).?.name);
            }
        }
        var dir = try tmp.dir.openDir(io, "cache", .{ .iterate = true });
        defer dir.close(io);
        var it = dir.iterate();
        try testing.expect(try it.next(io) == null);
    }
    try env.put("BS_ZIG", try Dir.path.join(arena, &.{ root, "missing" }));
    try testing.expectError(error.ZigOverrideMissing, discover(arena, io, &env));
}
