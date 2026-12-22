//! The pinned Zig toolchain supplies the target C runtime and its linker.
//! It sees only object bytes, never the application's Zig sources. Use the
//! revision's snapshots even if an input path changes during compilation.

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const Allocator = std.mem.Allocator;

const cli = @import("cli");
const Input = @import("session").Session.LinkInput;

pub const Inputs = struct {
    program: []const u8,
    objects: []const Input,
    archives: []const Input,
    math: ?Input,

    /// Borrow the inputs for one link. The driver owns the returned image.
    pub fn link(inputs: Inputs, gpa: Allocator, arena: Allocator, io: Io, zig: []const u8, opts: *const cli.Build, errors: *Io.Writer) ![]u8 {
        const cwd = Dir.cwd();
        const cache = try Dir.path.join(arena, &.{ opts.cache_dir, "bs2" });
        try cwd.createDirPath(io, cache);
        var nonce: [16]u8 = undefined;
        io.random(&nonce);
        const dir = try arena.print("{s}/link-{x}", .{ try cwd.realPathFileAlloc(io, cache, arena), &nonce });
        try cwd.createDir(io, dir, .fromMode(0o700));
        defer cwd.deleteTree(io, dir) catch |err| std.log.warn("cannot remove {s}: {t}", .{ dir, err });
        const output = try Dir.path.join(arena, &.{ dir, "app" });
        var argv: std.ArrayList([]const u8) = .empty;
        const cpu = if (opts.cpu == &std.Target.x86.cpu.x86_64_v2) "x86_64_v2" else "baseline";
        try argv.appendSlice(arena, &.{
            zig,       "build-exe", "-O",    "Debug", "-fno-llvm",   "-fno-lld", "-lc",
            "-target", opts.target, "-mcpu", cpu,     "--cache-dir", dir,        try arena.print("-femit-bin={s}", .{output}),
        });
        if (opts.rdynamic) try argv.append(arena, "-rdynamic");
        if (opts.zig_lib_dir) |lib| try argv.appendSlice(arena, &.{ "--zig-lib-dir", try cwd.realPathFileAlloc(io, lib, arena) });
        const first = argv.items.len;
        try argv.append(arena, try stage(arena, io, dir, 0, "o", inputs.program));
        var next: usize = 0;
        for (inputs.archives) |archive| {
            const end = archive.objects_before orelse inputs.objects.len;
            for (inputs.objects[next..end]) |obj| try argv.append(arena, try stage(arena, io, dir, argv.items.len - first, "o", obj.bytes));
            next = end;
            try argv.append(arena, try stage(arena, io, dir, argv.items.len - first, "a", archive.bytes));
        }
        for (inputs.objects[next..]) |obj| try argv.append(arena, try stage(arena, io, dir, argv.items.len - first, "o", obj.bytes));
        if (inputs.math) |obj| try argv.append(arena, try stage(arena, io, dir, argv.items.len - first, "o", obj.bytes));
        const result = try std.process.run(arena, io, .{
            .argv = argv.items,
            .stdout_limit = .limited(4096),
            .stderr_limit = .limited(1 << 20),
        });
        try errors.writeAll(result.stderr);
        if (result.term != .exited or result.term.exited != 0) return error.LibcLinkFailed;
        return cwd.readFileAlloc(io, output, gpa, .limited(1 << 30));
    }
};

fn stage(arena: Allocator, io: Io, dir: []const u8, index: usize, extension: []const u8, bytes: []const u8) ![]const u8 {
    const path = try arena.print("{s}/{d}.{s}", .{ dir, index, extension });
    try Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
    return path;
}
