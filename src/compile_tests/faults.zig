//! Builds that are killed, that the disk fails or whose cache is evicted, and
//! the builds after them.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const testing = std.testing;

const core = @import("core");

const driver = @import("driver.zig");
const Faults = @import("Faults.zig");
const Project = @import("Project.zig");
const with = Project.with;

fn write(p: *Project, path: []const u8, value: u8) !void {
    try p.write(path, try p.arena.print(
        \\noinline fn f() u8 {{ return {d}; }}
        \\pub fn main() u8 {{ return f(); }}
    , .{value}));
}

fn expectRuns(p: *Project, options: Project.Options, value: u8) !void {
    errdefer print("{s}\n", .{p.log});
    try testing.expectEqual(value, (try p.result("m.zig", options)).term.exited);
}

test "an edit that the cache failed to record is undone" {
    try with(struct {
        fn check(p: *Project) !void {
            const options: Project.Options = .{ .verify = false, .eager = true };
            try write(p, "m.zig", 1);
            try expectRuns(p, options, 1);
            try write(p, "m.zig", 2);
            var faults: Faults = .init(.fail, 0);
            faults.only = .{ .op = "dirRename", .path = "manifest" };
            p.io = faults.install(p.threaded.io());
            try expectRuns(p, options, 2);
            try testing.expect(faults.count.raw != 0);
            p.io = null;
            try write(p, "m.zig", 1);
            try expectRuns(p, options, 1);
        }
    }.check);
}

test "an update whose compilation is evicted while it waits for the lock has its output and a cache" {
    try with(struct {
        fn check(p: *Project) !void {
            const io = p.threaded.io();
            try p.tmp.dir.createDirPath(io, "local");
            var local = try p.tmp.dir.openDir(io, "local", .{});
            defer local.close(io);
            const root = try p.at("m.zig");
            // The cache cannot take the object, whose build locks its record
            // of inputs.
            for ([_]core.options.Command{ .build_exe, .build_obj }, [_][]const []const u8{ &.{root}, &.{ root, "-fPIC" } }) |command, args| {
                var faults: Faults = .init(.evict, 1);
                faults.only = .{ .op = "dirCreateFile", .path = "lock" };
                faults.local = local;
                p.io = faults.install(io);
                var listener = try driver.listen(p, command, args);
                for ([_]u8{ 1, 2, 2 }, [_]bool{ false, false, true }) |value, hit| {
                    try write(p, "m.zig", value);
                    const reply = try listener.update(.none);
                    try driver.expectNoErrors(reply);
                    try testing.expectEqual(hit, reply.outcome.ok.cache_hit);
                    const bin = reply.output.?.bin.?;
                    if (command == .build_exe) try testing.expectEqual(value, try driver.exitCode(p, bin)) else _ = try Io.Dir.cwd().statFile(io, bin, .{});
                }
                try testing.expect(faults.count.raw > 1);
            }
        }
    }.check);
}
