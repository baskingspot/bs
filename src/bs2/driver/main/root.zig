//! The process boundary. Only read files the session asks for, and never
//! expose a partially written image to the caller or the child process.

const std = @import("std");
const assert = std.debug.assert;
const Io = std.Io;
const Dir = Io.Dir;
const builtin = @import("builtin");

const cli = @import("cli");
const Session = @import("session");
const target = @import("target");
const toolchain = @import("toolchain");

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var buf: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(init.io, &buf);
    const w = &stderr.interface;
    const command = cli.parse(args[1..]) catch |err| {
        try w.print("bs2: {t}\n{s}", .{ err, cli.usage });
        try w.flush();
        return 1;
    };
    const status = execute(init, command, w) catch |err| failed: {
        try w.print("bs2: {t}\n", .{err});
        break :failed 1;
    };
    try w.flush();
    return status;
}

fn execute(init: std.process.Init, command: cli.Command, errors: *Io.Writer) !u8 {
    const io = init.io;
    const build = switch (command) {
        .help, .version => {
            try Io.File.stdout().writeStreamingAll(io, if (command == .help) cli.usage else toolchain.version ++ "\n");
            return 0;
        },
        .build_exe, .run => |b| b,
    };
    const platform = try target.resolve(build.target, &builtin.target);
    if (platform.cpu.arch != .x86_64 or platform.os.tag != .linux) return error.UnsupportedBackend;
    if (command == .run and (builtin.cpu.arch != .x86_64 or builtin.os.tag != .linux)) return error.CannotRunTarget;

    const cwd = Dir.cwd();
    const parent = Dir.path.dirname(build.root) orelse ".";
    const dir = try cwd.openDir(io, parent, .{});
    defer dir.close(io);
    var session = Session.init(init.gpa);
    defer session.deinit();
    var requested: ?[]const u8 = try session.request(Dir.path.basename(build.root), build.entry);
    while (requested) |name| {
        const bytes = dir.readFileAllocOptions(io, name, init.gpa, .limited(1 << 28), .of(u8), 0) catch |err| {
            try errors.print("bs2: cannot read {f}: {t}\n", .{ std.zig.fmtString(name), err });
            return 1;
        };
        defer init.gpa.free(bytes);
        requested = session.supply(bytes) catch |err| {
            var d = session.diagnostic orelse return err;
            if (Dir.path.dirname(build.root) != null) d.file = try Dir.path.join(init.arena.allocator(), &.{ parent, d.file });
            try d.write(errors);
            return 1;
        };
    }
    while (session.next()) |job| assert(session.accept(job.run()));
    const image = try session.finish();
    defer init.gpa.free(image);

    if (command == .build_exe) {
        const path = build.output orelse Dir.path.stem(build.root);
        if (std.mem.endsWith(u8, path, ".zig")) return error.InvalidOutput;
        var file = try cwd.createFileAtomic(io, path, .{ .permissions = .executable_file, .replace = true });
        defer file.deinit(io);
        try file.file.writeStreamingAll(io, image);
        try file.replace(io);
        return 0;
    }

    var nonce: [16]u8 = undefined;
    io.random(&nonce);
    const path = try init.arena.allocator().print(".zig-cache/bs2/run/{x}", .{&nonce});
    var file = try cwd.createFileAtomic(io, path, .{ .permissions = .executable_file, .make_path = true });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, image);
    try file.link(io);
    defer cwd.deleteFile(io, path) catch |err| std.log.warn("cannot remove {s}: {t}", .{ path, err });
    var child = try std.process.spawn(io, .{ .argv = &.{path} });
    return switch (try child.wait(io)) {
        .exited => |code| code,
        else => |term| {
            try errors.print("bs2: program terminated: {any}\n", .{term});
            return 1;
        },
    };
}
