//! Upstream zig as bs finds it at run time: the zig whose lib directory bs
//! compiles against (std, compiler_rt, the build runner, translate-c,
//! libc's sources), and whose `zig clang` compiles C (`CSource`). A
//! released bs has no build tree, so the only build-time path here is the
//! last fallback, for development builds (see "Finding upstream zig" in
//! docs/slop/architecture.md).

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");
const build_options = @import("build_options");

const cache = @import("cache.zig");
const diag = @import("diag.zig");

/// The Zig release whose language bs compiles and whose upstream zig it uses.
pub const version = "0.17.1";

pub const Found = struct { found: ?[]const u8, looked: []const u8 };

/// Upstream zig: `BS_ZIG`, else the first `zig` on PATH that is not bs
/// under that name, else where `.agents/setup` installs it.
pub fn findZig(arena: Allocator, io: Io, environ: *const std.process.Environ.Map) Found {
    if (environ.get("BS_ZIG")) |p| return .{ .found = p, .looked = p };
    return onPath(arena, io, environ) orelse installed(arena, io, environ);
}

fn onPath(arena: Allocator, io: Io, environ: *const std.process.Environ.Map) ?Found {
    const path = environ.get("PATH") orelse return null;
    var it = std.mem.tokenizeScalar(u8, path, ':');
    while (it.next()) |dir| {
        const p = Io.Dir.path.join(arena, &.{ dir, "zig" }) catch continue;
        Io.Dir.cwd().access(io, p, .{ .execute = true }) catch continue;
        if (!isBs(arena, io, p)) return .{ .found = p, .looked = p };
    }
    return null;
}

/// Whether `zig` runs bs, which people put on PATH as `zig` too: a link to
/// a `bs`, a copy of this one, or a script that runs one. bs as its own
/// upstream zig cannot compile C, and a script would start bs without end.
fn isBs(arena: Allocator, io: Io, zig: []const u8) bool {
    const cwd = Io.Dir.cwd();
    const real = cwd.realPathFileAlloc(io, zig, arena) catch return false;
    if (std.mem.eql(u8, Io.Dir.path.basename(real), "bs")) return true;
    if (std.process.executablePathAlloc(io, arena)) |self| {
        if (std.mem.eql(u8, real, cwd.realPathFileAlloc(io, self, arena) catch self)) return true;
    } else |_| {}
    var start: [2]u8 = undefined;
    if (!std.mem.eql(u8, cwd.readFile(io, real, &start) catch return false, "#!")) return false;
    // Upstream zig has no `--version`. bs answers it before it looks for zig.
    const res = std.process.run(arena, io, .{ .argv = &.{ zig, "--version" } }) catch return false;
    return std.mem.startsWith(u8, res.stdout, "bs ");
}

fn installed(arena: Allocator, io: Io, environ: *const std.process.Environ.Map) Found {
    const home = environ.get("HOME") orelse return .{ .found = null, .looked = "~/.cache/bs" };
    const host = @tagName(builtin.cpu.arch) ++ "-" ++ @tagName(builtin.os.tag);
    const subs = [_][]const u8{
        arena.print("zig-{s}", .{version}) catch "",
        arena.print("zig-{s}-{s}", .{ host, version }) catch "",
    };
    for (subs) |sub| {
        const p = Io.Dir.path.join(arena, &.{ home, ".cache", "bs", sub, "zig" }) catch continue;
        if (Io.Dir.cwd().access(io, p, .{ .execute = true })) |_| return .{ .found = p, .looked = p } else |_| {}
    }
    return .{ .found = null, .looked = Io.Dir.path.join(arena, &.{ home, ".cache", "bs", subs[1] }) catch "~/.cache/bs" };
}

/// `zig`'s lib directory if it is upstream's `version`, else why not.
const Check = union(enum) { lib_dir: []const u8, bad: []const u8 };

/// Asks `zig` for its version and lib directory (`zig version`, then
/// `zig env`), once per binary: its lib directory is kept in
/// `<global cache>/bs/zig/<hash>`, keyed by the binary's real path, inode,
/// size, mtime and ctime, so that a build reads one small file instead of
/// running zig (2–5 ms).
fn check(arena: Allocator, io: Io, environ: *const std.process.Environ.Map, global_cache: []const u8, zig: []const u8) !Check {
    const cwd = Io.Dir.cwd();
    const memo: ?[]const u8 = memo: {
        const real = cwd.realPathFileAlloc(io, zig, arena) catch break :memo null;
        const st = cwd.statFile(io, real, .{}) catch break :memo null;
        const key = try arena.print("{s}\x00{d}\x00{d}\x00{d}\x00{d}", .{ real, st.inode, st.size, st.mtime.toNanoseconds(), st.ctime.toNanoseconds() });
        break :memo try arena.print("{s}/bs/zig/{x:0>32}", .{ global_cache, cache.hash(0, key) });
    };
    // `zig` may be a version manager's shim that picks another zig later,
    // but the lib directory it named is still `version`'s while it exists.
    if (memo) |m| if (cwd.readFileAlloc(io, m, arena, .limited(4096))) |lib| {
        if (cwd.access(io, try Io.Dir.path.join(arena, &.{ lib, "std", "std.zig" }), .{})) |_| return .{ .lib_dir = lib } else |_| {}
    } else |_| {};

    const ver = std.process.run(arena, io, .{ .argv = &.{ zig, "version" } }) catch |err|
        return .{ .bad = try arena.print("unable to run '{s}': {t}", .{ zig, err }) };
    const got = std.mem.trim(u8, ver.stdout, " \r\n");
    if (!ver.term.success() or !std.mem.eql(u8, got, version))
        return .{ .bad = try arena.print("'{s}' is version '{s}'", .{ zig, got }) };
    // Its own lib directory, not one ZIG_LIB_DIR names.
    var env = try environ.clone(arena);
    _ = env.swapRemove("ZIG_LIB_DIR");
    const res = std.process.run(arena, io, .{ .argv = &.{ zig, "env" }, .environ_map = &env }) catch |err|
        return .{ .bad = try arena.print("unable to run '{s} env': {t}", .{ zig, err }) };
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    const parsed = std.zon.parse.fromSlice(struct { lib_dir: []const u8 }, .{
        .gpa = arena,
        .arena = arena,
        .source = try arena.dupeSentinel(u8, res.stdout, 0),
        .diagnostics = &diagnostics,
        .ignore_unknown_fields = true,
    }) catch return .{ .bad = try arena.print("'{s} env' printed no lib directory", .{zig}) };
    if (memo) |m| write: {
        cwd.createDirPath(io, Io.Dir.path.dirname(m).?) catch break :write;
        var atomic = cwd.createFileAtomic(io, m, .{ .replace = true }) catch break :write;
        defer atomic.deinit(io);
        atomic.file.writeStreamingAll(io, parsed.lib_dir) catch break :write;
        atomic.replace(io) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
    }
    return .{ .lib_dir = parsed.lib_dir };
}

/// The zig lib directory a compilation uses: `override` (`--zig-lib-dir`,
/// `--zig-lib=`), else ZIG_LIB_DIR, else the default. Exits with an error
/// when that directory holds no std. Its files are checked for
/// edits like the program's: people edit std too (owner, 2026-12-23).
pub fn libDir(arena: Allocator, io: Io, environ: *const std.process.Environ.Map, global_cache: []const u8, override: ?[]const u8) ![]const u8 {
    const named = override orelse environ.get("ZIG_LIB_DIR") orelse switch (try defaultLibDir(arena, io, environ, global_cache)) {
        .path => |p| return p,
        .missing => |msg| diag.fatal("{s}", .{msg}),
    };
    Io.Dir.cwd().access(io, try Io.Dir.path.join(arena, &.{ named, "std", "std.zig" }), .{}) catch |err|
        diag.fatal("no zig lib directory at '{s}', which {s} names: unable to open its std/std.zig: {t}", .{ named, if (override != null) "the command line" else "ZIG_LIB_DIR", err });
    return named;
}

/// The lib directory of upstream zig (`findZig`), else the one bs was
/// built with, if it is still there. Otherwise why there is none, for the user.
fn defaultLibDir(arena: Allocator, io: Io, environ: *const std.process.Environ.Map, global_cache: []const u8) !union(enum) { path: []const u8, missing: []const u8 } {
    const zig = findZig(arena, io, environ);
    const bad: ?[]const u8 = if (zig.found) |p| switch (try check(arena, io, environ, global_cache, p)) {
        .lib_dir => |lib| return .{ .path = lib },
        .bad => |why| why,
    } else null;
    const built = try Io.Dir.path.join(arena, &.{ build_options.zig_lib_dir, "std", "std.zig" });
    if (Io.Dir.cwd().access(io, built, .{})) |_| return .{ .path = build_options.zig_lib_dir } else |_| {}
    const need = try arena.print("bs needs upstream zig {s}, whose std library it compiles", .{version});
    const fix = try arena.print("install zig {s} and put it on PATH (or set BS_ZIG to it), or pass --zig-lib-dir <its lib directory>", .{version});
    return .{ .missing = if (bad) |why|
        try arena.print("{s}, and {s}; {s}", .{ need, why, fix })
    else
        try arena.print("{s}, and found no zig in BS_ZIG, on PATH, or at {s}; {s}", .{ need, zig.looked, fix }) };
}

test "bs on PATH as zig is not upstream zig" {
    const testing = std.testing;
    const io = testing.io;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const self = try std.process.executablePathAlloc(io, arena);
    for ([_][]const u8{ "bs", "link", "self", "upstream" }) |d| try tmp.dir.createDirPath(io, d);
    for ([_][]const u8{ "bs/bs", "upstream/zig" }) |f| {
        const file = try tmp.dir.createFile(io, f, .{ .permissions = .executable_file });
        file.close(io);
    }
    try tmp.dir.symLink(io, "../bs/bs", "link/zig", .{});
    try tmp.dir.symLink(io, self, "self/zig", .{});
    var environ: std.process.Environ.Map = .init(arena);
    try environ.put("PATH", try arena.print("{0s}/link:{0s}/self:{0s}/upstream", .{root}));
    try testing.expectEqualStrings(try arena.print("{s}/upstream/zig", .{root}), findZig(arena, io, &environ).found.?);
    // One the user names is used as it is.
    const named = try arena.print("{s}/link/zig", .{root});
    try environ.put("BS_ZIG", named);
    try testing.expectEqualStrings(named, findZig(arena, io, &environ).found.?);
}
