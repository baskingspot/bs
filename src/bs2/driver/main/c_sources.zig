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
        error.MissingSymbol => "use extern \"C\" interfaces and -lc for libc; bs2 does not link the C++ runtime",
        error.UnsupportedObject, error.UnsupportedRelocation => "freestanding C++ only; give function templates internal linkage (static) and avoid dynamic initialization",
        else => null,
    };
}

/// The selected path borrows env or arena. When the caller needs Zig's
/// directories, a successful `zig env` also establishes the version.
pub fn discover(arena: Allocator, io: Io, env: *const std.process.Environ.Map, dirs_out: ?*toolchain.Env) ![]const u8 {
    if (env.get("BS_ZIG")) |path| {
        const candidate = try probe(arena, io, env, path, dirs_out);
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
        // Avoid spawning a child for each missing PATH entry.
        Dir.cwd().access(io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => continue,
            error.Canceled => return err,
            else => {},
        };
        const candidate = try probe(arena, io, env, path, dirs_out);
        switch (toolchain.select(null, &.{candidate})) {
            .found => |zig| return zig,
            .not_found => continue,
            else => unreachable,
        }
    }
    return error.ZigNotFound;
}

// Remember only that the selected executable confirmed these paths and
// release. Never take a path from the cache. Repeat Zig's own directory
// search so a moved installation or a nearer lib/zig takes effect at once.
const EnvMemo = struct {
    marker: []const u8,
    real: []const u8,
    dirs: toolchain.Env,

    fn init(arena: Allocator, io: Io, env: *const std.process.Environ.Map, zig: []const u8) !?EnvMemo {
        if (env.get("ZIG_LIB_DIR") != null or !Dir.path.isAbsolute(zig)) return null;
        const cwd = Dir.cwd();
        try cwd.access(io, zig, .{ .execute = true });
        const real = try cwd.realPathFileAlloc(io, zig, arena);
        const stat = try cwd.statFile(io, real, .{});
        if (stat.kind != .file) return null;
        // Always run scripts, even if they synthesize a native-looking env.
        const file = try cwd.openFile(io, real, .{});
        defer file.close(io);
        var magic: [4]u8 = undefined;
        if (try file.readPositionalAll(io, &magic, 0) != magic.len or !std.mem.eql(u8, &magic, "\x7fELF")) return null;
        const here = try std.zig.getResolvedCwd(io, arena);
        const lib = try std.zig.findZigLibDirFromSelfExe(arena, io, here, real);
        defer lib.handle.close(io);
        const global = try std.zig.resolvePath(arena, here, &.{try std.zig.resolveGlobalCacheDir(arena, env)});
        // Zig reports caches below cwd as relative paths. Only cwd itself
        // is empty, which would put the marker under /bs2 instead.
        if (global.len == 0) return null;
        const dirs: toolchain.Env = .{ .version = toolchain.version, .lib_dir = lib.path orelse return null, .global_cache_dir = global };
        var key: std.Build.Cache.HashHelper = .{};
        key.addListOfBytes(&.{ real, dirs.version, dirs.lib_dir, global });
        key.add(stat.inode);
        key.add(stat.size);
        key.add(stat.mtime.toNanoseconds());
        key.add(stat.ctime.toNanoseconds());
        // Zig prints these too. A changed value can exceed the probe limit.
        inline for (@typeInfo(std.zig.EnvVar).@"enum".field_names) |name| key.addOptionalBytes(env.get(name));
        return .{ .marker = try arena.print("{s}/bs2/zig/{s}", .{ global, key.final() }), .real = real, .dirs = dirs };
    }

    fn remember(m: EnvMemo, arena: Allocator, io: Io, output: []const u8, dirs: toolchain.Env) !void {
        // A version manager may forward to a different Zig on every call.
        // Recognize only the pinned release's own self path and layout.
        const prefix = try arena.print(".{{\n    .zig_exe = \"{f}\",\n", .{std.zig.fmtString(m.real)});
        if (!std.mem.startsWith(u8, output, prefix) or !std.mem.eql(u8, dirs.lib_dir, m.dirs.lib_dir) or
            !std.mem.eql(u8, dirs.global_cache_dir, m.dirs.global_cache_dir)) return;
        try Dir.cwd().createDirPath(io, Dir.path.dirname(m.marker).?);
        const file = try Dir.cwd().createFile(io, m.marker, .{ .exclusive = true });
        file.close(io);
    }
};

fn zigEnv(arena: Allocator, io: Io, env: *const std.process.Environ.Map, zig: []const u8) !toolchain.Env {
    const memo = EnvMemo.init(arena, io, env, zig) catch |err| switch (err) {
        error.Canceled => return err,
        else => null,
    };
    if (memo) |m| {
        if (Dir.cwd().access(io, m.marker, .{})) |_| return m.dirs else |err| if (err == error.Canceled) return err;
    }
    const result = try std.process.run(arena, io, .{
        .argv = &.{ zig, "env" },
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(4096),
    });
    if (!result.term.success()) return error.ZigEnvFailed;
    const dirs = try toolchain.parseEnv(arena, try arena.dupeSentinel(u8, result.stdout, 0));
    if (memo) |m| m.remember(arena, io, result.stdout, dirs) catch |err| {
        if (err == error.Canceled) return err;
    };
    return dirs;
}

fn probe(arena: Allocator, io: Io, env: *const std.process.Environ.Map, path: []const u8, dirs_out: ?*toolchain.Env) !toolchain.Candidate {
    if (path.len == 0) return .{ .path = path, .observation = .missing };
    if (dirs_out) |dirs| {
        // A valid env already proves the release. On failure distinguish an
        // unrelated PATH candidate from a matching Zig with a broken env.
        dirs.* = zigEnv(arena, io, env, path) catch |err| {
            if (err == error.Canceled or err == error.OutOfMemory) return err;
            const candidate = try probeVersion(arena, io, path);
            if (toolchain.select(null, &.{candidate}) == .found) return err;
            return candidate;
        };
        return .{ .path = path, .observation = .{ .version_output = dirs.version } };
    }
    return probeVersion(arena, io, path);
}

fn probeVersion(arena: Allocator, io: Io, path: []const u8) !toolchain.Candidate {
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

test "discovery distinguishes a shim, a replacement and a nearer standard library" {
    const testing = std.testing;
    const io = testing.io;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    var env: std.process.Environ.Map = .init(arena);
    try env.put("ZIG_GLOBAL_CACHE_DIR", "/global");
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "lib/std");
    try tmp.dir.writeFile(io, .{ .sub_path = "lib/std/std.zig", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "zig", .flags = .{ .permissions = .executable_file }, .data = "#!/bin/sh\n" });
    const zig = try tmp.dir.realPathFileAlloc(io, "zig", arena);
    try testing.expect(try EnvMemo.init(arena, io, &env, zig) == null);
    try tmp.dir.writeFile(io, .{ .sub_path = "zig", .data = "\x7fELF" });
    const first = (try EnvMemo.init(arena, io, &env, zig)).?;
    try tmp.dir.writeFile(io, .{ .sub_path = "zig", .data = "\x7fELF2" });
    const second = (try EnvMemo.init(arena, io, &env, zig)).?;
    try testing.expect(!std.mem.eql(u8, first.marker, second.marker));
    try tmp.dir.createDirPath(io, "lib/zig/std");
    try tmp.dir.writeFile(io, .{ .sub_path = "lib/zig/std/std.zig", .data = "" });
    const third = (try EnvMemo.init(arena, io, &env, zig)).?;
    try testing.expect(!std.mem.eql(u8, second.marker, third.marker));
    try testing.expectStringEndsWith(third.dirs.lib_dir, "lib/zig");

    try env.put("ZIG_GLOBAL_CACHE_DIR", "cache/global");
    const local = (try EnvMemo.init(arena, io, &env, zig)).?;
    try testing.expectEqualStrings("cache/global", local.dirs.global_cache_dir);
    try testing.expectStringStartsWith(local.marker, "cache/global/bs2/zig/");
    try env.put("ZIG_GLOBAL_CACHE_DIR", ".");
    try testing.expect(try EnvMemo.init(arena, io, &env, zig) == null);
}

test "build discovers the release and paths in one env probe and rejects a mismatched env" {
    const testing = std.testing;
    const io = testing.io;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    var env = try testing.environ.createMap(arena);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{
        .sub_path = "zig",
        .flags = .{ .permissions = .executable_file },
        .data =
        \\#!/bin/sh
        \\[ "$1" = env ] || exit 1
        \\echo '.{ .version = "0.17.1", .lib_dir = "my lib", .global_cache_dir = "my cache" }'
        ,
    });
    const zig = try tmp.dir.realPathFileAlloc(io, "zig", arena);
    try env.put("BS_ZIG", zig);
    var dirs: toolchain.Env = undefined;
    try testing.expectEqualStrings(zig, try discover(arena, io, &env, &dirs));
    try testing.expectEqualStrings("my lib", dirs.lib_dir);
    try testing.expectEqualStrings("my cache", dirs.global_cache_dir);
    try tmp.dir.writeFile(io, .{
        .sub_path = "zig",
        .data =
        \\#!/bin/sh
        \\if [ "$1" = version ]; then echo 0.17.1; exit; fi
        \\echo '.{ .version = "0.16.0", .lib_dir = "old", .global_cache_dir = "cache" }'
        ,
    });
    try testing.expectError(error.InvalidZigEnv, discover(arena, io, &env, &dirs));
}

test "zig cc and c++ observe header edits and clean a failed batch before retry" {
    const testing = std.testing;
    const Reader = @import("elf_object").Reader;
    const io = testing.io;
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    var env = try testing.environ.createMap(arena);
    const zig = try discover(arena, io, &env, null);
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
    try testing.expectError(error.ZigOverrideMissing, discover(arena, io, &env, null));
}
