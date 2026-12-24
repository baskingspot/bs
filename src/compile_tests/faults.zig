//! Builds that are killed, that the disk fails or whose cache is evicted, and
//! the builds after them.

const std = @import("std");
const print = std.debug.print;
const testing = std.testing;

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
