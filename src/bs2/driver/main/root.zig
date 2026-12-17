//! The process boundary. Only read files the session asks for, and never
//! expose a partially written image to the caller or the child process.

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const builtin = @import("builtin");

const cli = @import("cli");
const Session = @import("session");
const target = @import("target");
const runner = @import("test_runner");
const toolchain = @import("toolchain");

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var buf: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(init.io, &buf);
    const w = &stderr.interface;
    const command = cli.parse(init.arena.allocator(), args[1..]) catch |err| {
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
    const root, const triple, const run = switch (command) {
        .help, .version => {
            try Io.File.stdout().writeStreamingAll(io, if (command == .help) cli.usage else toolchain.version ++ "\n");
            return 0;
        },
        .build_exe, .run => |b| .{ b.root, b.target, command == .run },
        .@"test" => |t| .{ t.root, t.target, t.emit != .none and !t.no_exec },
    };
    const platform = try target.resolve(triple, &builtin.target);
    if (platform.cpu.arch != .x86_64 or platform.os.tag != .linux) return error.UnsupportedBackend;
    if (run and (builtin.cpu.arch != .x86_64 or builtin.os.tag != .linux)) return error.CannotRunTarget;

    const cwd = Dir.cwd();
    const parent = Dir.path.dirname(root) orelse ".";
    const dir = try cwd.openDir(io, parent, .{});
    defer dir.close(io);
    var session = Session.init(init.gpa);
    defer session.deinit();
    const basename = Dir.path.basename(root);
    var requested: ?[]const u8 = switch (command) {
        .@"test" => |t| try session.requestTests(basename, t.filters),
        .build_exe, .run => |b| try session.request(basename, b.entry),
        else => unreachable,
    };
    while (requested) |name| {
        const bytes = dir.readFileAllocOptions(io, name, init.gpa, .limited(1 << 28), .of(u8), 0) catch |err| {
            try errors.print("bs2: cannot read {f}: {t}\n", .{ std.zig.fmtString(name), err });
            return 1;
        };
        defer init.gpa.free(bytes);
        requested = session.supply(bytes) catch |err| {
            var d = session.diagnostic orelse return err;
            if (Dir.path.dirname(root) != null) d.file = try Dir.path.join(init.arena.allocator(), &.{ parent, d.file });
            try d.write(errors);
            return 1;
        };
    }
    // The final supply analyzed all selected roots and their dependencies.
    if (command == .@"test" and command.@"test".emit == .none) return 0;
    try session.generate();
    const image = try session.finish();
    defer init.gpa.free(image);

    const output: ?[]const u8 = switch (command) {
        .build_exe => |b| b.output orelse Dir.path.stem(root),
        .@"test" => |t| if (t.emit == .path) t.emit.path else null,
        else => null,
    };
    const path = output orelse blk: {
        if (!run) return 0;
        var nonce: [16]u8 = undefined;
        io.random(&nonce);
        break :blk try init.arena.allocator().print(".zig-cache/bs2/run/{x}", .{&nonce});
    };
    if (std.mem.endsWith(u8, path, ".zig")) return error.InvalidOutput;
    var file = try cwd.createFileAtomic(io, path, .{ .permissions = .executable_file, .replace = output != null, .make_path = output == null });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, image);
    if (output != null) try file.replace(io) else try file.link(io);
    defer if (output == null) cwd.deleteFile(io, path) catch |err| std.log.warn("cannot remove {s}: {t}", .{ path, err });
    if (!run) return 0;
    if (command == .@"test") {
        const tests = session.committed.?.tests.?;
        const exe = if (Dir.path.dirname(path) == null) try init.arena.allocator().print("./{s}", .{path}) else path;
        const result = try std.process.run(init.gpa, io, .{ .argv = &.{exe}, .stdout_limit = .limited(tests.len), .stderr_limit = .limited(4096) });
        defer init.gpa.free(result.stdout);
        defer init.gpa.free(result.stderr);
        if (result.term != .exited or result.term.exited > 1) {
            if (result.stdout.len < tests.len) try errors.print("{s}: ", .{tests[result.stdout.len].name});
            try errors.print("test runner terminated: {any}\n{s}", .{ result.term, result.stderr });
            return 1;
        }
        const passed = try runner.report(errors, tests, result.stdout);
        if (passed != (result.term.exited == 0)) return error.InvalidTestResults;
        return result.term.exited;
    }
    var child = try std.process.spawn(io, .{ .argv = &.{path} });
    return switch (try child.wait(io)) {
        .exited => |code| code,
        else => |term| {
            try errors.print("bs2: program terminated: {any}\n", .{term});
            return 1;
        },
    };
}
