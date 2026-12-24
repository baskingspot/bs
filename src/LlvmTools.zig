//! Runs LLVM's tools for the release modes (`Release.zig`): `opt` optimizes the IR that
//! src/llvm_ir/ writes, `llc` makes an object of it.

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const cache = @import("cache.zig");

pub const version = "23.1.8";

const LlvmTools = @This();

/// The directory of `opt` and `llc`.
dir: []const u8,

/// `BS_LLVM` names a directory with the tools; otherwise they are where
/// `.agents/setup` puts them (`defaultDir`).
pub fn find(arena: Allocator, io: Io, environ: *const std.process.Environ.Map, errors: *Io.Writer) !LlvmTools {
    const dir = environ.get("BS_LLVM") orelse try defaultDir(arena, environ);
    const opt = try Dir.path.join(arena, &.{ dir, "opt" });
    const run = std.process.run(arena, io, .{ .argv = &.{ opt, "--version" } }) catch |err| {
        // A build that failed meanwhile, not the tools.
        if (err == error.Canceled) return error.Canceled;
        try errors.print("the release modes need LLVM " ++ version ++ "'s opt and llc: cannot run '{s}': {t}; set BS_LLVM to their directory\n", .{ opt, err });
        return error.NoLlvm;
    };
    if (std.mem.find(u8, run.stdout, "LLVM version " ++ version ++ "\n") == null) {
        try errors.print("the release modes need LLVM " ++ version ++ ", and '{s}' is another version\n", .{opt});
        return error.NoLlvm;
    }
    return .{ .dir = dir };
}

fn defaultDir(arena: Allocator, environ: *const std.process.Environ.Map) ![]const u8 {
    return Dir.path.join(arena, &.{ environ.get("HOME") orelse "", ".cache/bs/llvm-" ++ version, "bin" });
}

/// Names the installed tools by their files, or null without them.
pub fn identity(arena: Allocator, io: Io, environ: *const std.process.Environ.Map) !?cache.Hash {
    const dir = environ.get("BS_LLVM") orelse try defaultDir(arena, environ);
    var id: std.ArrayList(u8) = .empty;
    try id.print(arena, "{s}\x00{s}", .{ version, dir });
    for ([_][]const u8{ "opt", "llc" }) |tool| {
        const st = Dir.cwd().statFile(io, try Dir.path.join(arena, &.{ dir, tool }), .{}) catch return null;
        try id.print(arena, "\x00{d}\x00{d}\x00{d}", .{ st.inode, st.size, st.ctime.toNanoseconds() });
    }
    return cache.hash(0, id.items);
}

/// Whether somebody installed the tools or says where they are. Without
/// them upstream zig compiles the release modes.
pub fn installed(arena: Allocator, io: Io, environ: *const std.process.Environ.Map) !bool {
    if (environ.get("BS_LLVM") != null) return true;
    Dir.cwd().access(io, try Dir.path.join(arena, &.{ try defaultDir(arena, environ), "opt" }), .{}) catch return false;
    return true;
}

pub const Options = struct {
    /// Code for a fixed address.
    static: bool,
    /// A section per function, so that a link can drop some.
    sections: bool,
    /// Prefer small code (ReleaseSmall).
    small: bool,
};

/// Compiles `ir` to an object at `path`, unless an earlier call did, and
/// returns its bytes. `path` must name the contents of `ir` and `options`.
pub fn compile(tools: LlvmTools, arena: Allocator, io: Io, ir: []const u8, path: []const u8, options: Options, errors: *Io.Writer) ![]const u8 {
    const cwd = Dir.cwd();
    if (cwd.readFileAlloc(io, path, arena, .limited(1 << 30))) |bytes| return bytes else |_| {}
    try cwd.createDirPath(io, Dir.path.dirname(path).?);
    var nonce: [8]u8 = undefined;
    io.random(&nonce);
    const source = try arena.print("{s}.{x}.ll", .{ path, &nonce });
    const object = try arena.print("{s}.{x}.o", .{ path, &nonce });
    try cwd.writeFile(io, .{ .sub_path = source, .data = ir });
    // Failed runs leave the IR, which the error names.
    try tools.optimize(arena, io, source, object, options, errors);
    try cwd.deleteFile(io, source);
    try cwd.rename(object, cwd, path, io);
    return cwd.readFileAlloc(io, path, arena, .limited(1 << 30));
}

/// Compiles the IR in the file `source` to an object at `object`.
pub fn optimize(tools: LlvmTools, arena: Allocator, io: Io, source: []const u8, object: []const u8, options: Options, errors: *Io.Writer) !void {
    const optimized = try arena.print("{s}.bc", .{object});
    // As upstream's ReleaseSmall, whose functions all have these attributes.
    const passes: []const []const u8 = if (options.small)
        &.{ "-passes=forceattrs,default<O2>", "-force-attribute=optsize", "-force-attribute=minsize" }
    else
        &.{"-passes=default<O3>"};
    const opt = try std.mem.concat(arena, []const u8, &.{ &.{try Dir.path.join(arena, &.{ tools.dir, "opt" })}, passes, &.{ source, "-o", optimized } });
    try tools.exec(arena, io, opt, errors);
    defer Dir.cwd().deleteFile(io, optimized) catch {}; // ziglint-ignore: Z026 -- a leftover file in the cache is harmless
    try tools.exec(arena, io, &.{
        try Dir.path.join(arena, &.{ tools.dir, "llc" }),
        "-O3",
        "-filetype=obj",
        if (options.static) "-relocation-model=static" else "-relocation-model=pic",
        if (options.sections) "-function-sections=true" else "-function-sections=false",
        optimized,
        "-o",
        object,
    }, errors);
}

fn exec(_: LlvmTools, arena: Allocator, io: Io, argv: []const []const u8, errors: *Io.Writer) !void {
    const result = try std.process.run(arena, io, .{ .argv = argv });
    if (result.term.success()) return;
    try errors.print("LLVM rejected bs's IR, a bug in bs ({s}):\n{s}", .{ try std.mem.join(arena, " ", argv), result.stderr[0..@min(result.stderr.len, 4096)] });
    return error.LlvmFailed;
}

test "a canceled build does not say that LLVM is missing" {
    const S = struct {
        fn run(io: Io, said: *Io.Writer.Allocating) anyerror!void {
            io.sleep(.fromSeconds(60), .awake) catch |err| switch (err) {
                error.Canceled => io.recancel(),
            };
            var environ: std.process.Environ.Map = .init(testing.allocator);
            defer environ.deinit();
            try environ.put("BS_LLVM", "no-such-directory");
            var arena: std.heap.ArenaAllocator = .init(testing.allocator);
            defer arena.deinit();
            _ = try find(arena.allocator(), io, &environ, &said.writer);
        }
    };
    const io = testing.io;
    var said: Io.Writer.Allocating = .init(testing.allocator);
    defer said.deinit();
    var future = try io.concurrent(S.run, .{ io, &said });
    try testing.expectError(error.Canceled, future.cancel(io));
    try testing.expectEqualStrings("", said.written());
}
