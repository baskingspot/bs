//! Builds that are killed, that the disk fails or whose cache is evicted, and
//! the builds after them.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const linux = std.os.linux;
const testing = std.testing;

const cases = @import("cases");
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

/// Builds in a child process that is killed at operation `at`. Returns
/// whether the build was done before.
fn killed(p: *Project, options: Project.Options, at: u32) !bool {
    const status = try buildWith(p, "m.zig", options, .init(.kill, at));
    if (status == 0) return true;
    try testing.expectEqual(Faults.killed << 8, status);
    return false;
}

/// Builds in a child process with `faults`. Returns its exit status.
pub fn buildWith(p: *Project, program: []const u8, options: Project.Options, with_faults: Faults) !i32 {
    const child: i32 = @intCast(linux.fork());
    if (child == 0) {
        // One that hangs dies of it.
        _ = linux.syscall1(.alarm, 10);
        // The parent's threads are not in this process.
        p.threaded = .init(std.heap.smp_allocator, .{ .stack_size = Project.stack_size });
        var faults = with_faults;
        p.io = faults.install(p.threaded.io());
        const errors = p.build(program, options) catch linux.exit_group(1);
        linux.exit_group(@intFromBool(errors != null));
    }
    var status: i32 = undefined;
    while (linux.errno(linux.wait4(child, &status, 0, null)) == .INTR) {}
    return status;
}

test "after an edit build killed at any operation, the next build is right and leaves nothing of it" {
    try with(struct {
        fn check(p: *Project) !void {
            const io = p.threaded.io();
            const options: Project.Options = .{ .verify = false };
            try write(p, "m.zig", 0);
            try expectRuns(p, options, 0);
            var at: u32 = 0;
            while (true) : (at += 1) {
                errdefer print("killed at operation {d}\n", .{at});
                const value: u8 = @intCast(at % 200 + 1);
                try write(p, "m.zig", value);
                const done = try killed(p, options, at);
                try expectRuns(p, options, value);
                if (done) break;
            }
            try write(p, "m.zig", 0);
            try expectRuns(p, options, 0);
            try p.expectLazy(true);
            var dir = try p.tmp.dir.openDir(io, "local/bs/c", .{ .iterate = true });
            defer dir.close(io);
            var it = try dir.walk(p.arena);
            while (try it.next(io)) |e| if (e.kind == .file) try testing.expect(e.basename.len != 16);
        }
    }.check);
}

test "after a first build killed at any operation, the next build is not the donor's program" {
    try with(struct {
        fn check(p: *Project) !void {
            try write(p, "a/m.zig", 1);
            try expectRuns(p, .{ .verify = false, .cwd = "a", .local = "a" }, 1);
            try write(p, "b/m.zig", 2);
            var at: u32 = 0;
            while (true) : (at += 1) {
                errdefer print("killed at operation {d}\n", .{at});
                var options: Project.Options = .{ .verify = false, .cwd = "b", .local = try p.arena.print("b{d}", .{at}) };
                const done = try killed(p, options, at);
                // The next one has the same program to replay as this one.
                options.donors = false;
                try expectRuns(p, options, 2);
                if (done) break;
            }
        }
    }.check);
}

test "an object put back after a build that was killed or could not record it is linked again" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("m.zig",
                \\extern var c_y: c_int;
                \\extern fn c_fn(c_long) c_long;
                \\pub fn main() u8 {
                \\    return @intCast(c_y + c_fn(2));
                \\}
            );
            const first: Project.Options = .{ .verify = false, .object = cases.edit };
            var second = first;
            second.object = cases.edit_code;
            const value = (try p.result("m.zig", first)).term.exited;
            try testing.expect(value != (try p.result("m.zig", second)).term.exited);
            var operations: u32 = std.math.maxInt(u32);
            for ([_]Faults.Kind{ .kill, .fail }) |kind| {
                for (0..operations) |i| {
                    const at: u32 = @intCast(i);
                    errdefer print("{t} at operation {d}\n", .{ kind, at });
                    try expectRuns(p, first, value);
                    if (try buildWith(p, "m.zig", second, .init(kind, at)) == 0 and kind == .kill) operations = at;
                    try expectRuns(p, first, value);
                    if (at >= operations) break;
                }
            }
        }
    }.check);
}

test "a build keeps the output only if no other wrote it since" {
    try with(struct {
        fn check(p: *Project) !void {
            const a: Project.Options = .{ .verify = false, .eager = true, .cwd = "a" };
            const b: Project.Options = .{ .verify = false, .eager = true, .cwd = "b" };
            for ([_]Project.Options{ a, b, a, b }, 1..) |o, i| {
                try write(p, try p.arena.print("{s}/m.zig", .{o.cwd.?}), @intCast(i));
                try expectRuns(p, o, @intCast(i));
            }
            // a's edit build stops once it has linked, for b's to write the
            // output, or to wait for its turn.
            try write(p, "a/m.zig", 5);
            const linked = try Io.Threaded.pipe2(.{});
            const go = try Io.Threaded.pipe2(.{});
            var faults: Faults = .init(.wait, 0);
            faults.only = .{ .op = "dirRename", .path = "manifest" };
            faults.wait = .{ linked[1], go[0] };
            const other: i32 = @intCast(linux.fork());
            if (other == 0) {
                var byte: [1]u8 = undefined;
                _ = linux.read(linked[0], &byte, 1);
                const status = buildWith(p, "m.zig", b, .init(.kill, std.math.maxInt(u32))) catch 1;
                _ = linux.write(go[1], &byte, 1);
                linux.exit_group(@intFromBool(status != 0));
            }
            try testing.expectEqual(0, try buildWith(p, "m.zig", a, faults));
            var status: i32 = undefined;
            while (linux.errno(linux.wait4(other, &status, 0, null)) == .INTR) {}
            try testing.expectEqual(0, status);
            for (linked ++ go) |fd| _ = linux.close(fd);
            try expectRuns(p, a, 5);
            try expectRuns(p, b, 4);
        }
    }.check);
}

test "an output that cannot be written is an error, of a first build and of an edit" {
    try with(struct {
        fn check(p: *Project) !void {
            const options: Project.Options = .{ .verify = false };
            for ([_]u8{ 1, 2 }) |value| {
                try write(p, "m.zig", value);
                try p.delete("out");
                var faults: Faults = .init(.fail, 0);
                faults.only = .{ .op = "dirCreateFile", .path = "out" };
                p.io = faults.install(p.threaded.io());
                try p.expectErrors("m.zig", options, try p.arena.print("error[link-failed]: unable to link '{s}': NoSpaceLeft\n", .{try p.at("out")}));
                p.io = null;
                if (value == 2) try p.expectLog("cache: replayed ");
                try expectRuns(p, options, value);
            }
            // The archive is written after the link of its object.
            var faults: Faults = .init(.fail, 0);
            faults.only = .{ .op = "dirCreateFileAtomic", .path = "lib.a" };
            p.io = faults.install(p.threaded.io());
            try p.expectErrors("m.zig", .{ .command = .build_lib, .output = "lib.a", .verify = false }, try p.arena.print("error[link-failed]: unable to write '{s}': NoSpaceLeft\n", .{try p.at("lib.a")}));
            p.io = null;
            // The link would replace the device, which root may.
            try p.tmp.dir.symLink(p.threaded.io(), "/dev/null", "null", .{});
            try p.expectErrors("m.zig", .{ .output = "null" }, "null': it is not a regular file\n");
        }
    }.check);
}

test "an edit that the cache failed to record is undone" {
    try with(struct {
        fn check(p: *Project) !void {
            // A record, a log's first record, and a log that became a base.
            for ([_]bool{ true, false, false }, [_][]const u8{ "manifest", "manifest.log", "manifest" }, [_]u8{ 1, 1, 100 }) |eager, path, edits| {
                const options: Project.Options = .{ .verify = false, .eager = eager, .donors = false, .local = try p.arena.print("{}{s}{d}", .{ eager, path, edits }) };
                try write(p, "m.zig", 0);
                try expectRuns(p, options, 0);
                var faults: Faults = .init(.fail, 0);
                faults.only = .{ .op = "dirRename", .path = path };
                p.io = faults.install(p.threaded.io());
                var value: u8 = 0;
                while (faults.count.raw == 0) {
                    value += 1;
                    try testing.expect(value <= edits);
                    try write(p, "m.zig", value);
                    try expectRuns(p, options, value);
                }
                p.io = null;
                try write(p, "m.zig", value - 1);
                try expectRuns(p, options, value - 1);
            }
        }
    }.check);
}

// A crash of the system can keep the manifest, a hard link, and lose what was
// written to the log.
test "a first build whose log is lost or torn is not the donor's program" {
    try with(struct {
        fn check(p: *Project) !void {
            const io = p.threaded.io();
            try write(p, "a/m.zig", 1);
            try expectRuns(p, .{ .verify = false, .cwd = "a", .local = "a" }, 1);
            try write(p, "b/m.zig", 2);
            for ([_]?u64{ null, 0, 100 }, [_][]const u8{ "lost", "empty", "torn" }) |left, local| {
                const options: Project.Options = .{ .verify = false, .cwd = "b", .local = local };
                try expectRuns(p, options, 2);
                try p.expectLazy(true);
                try p.delete("out");
                const log = log: {
                    var dir = try p.tmp.dir.openDir(io, local, .{ .iterate = true });
                    defer dir.close(io);
                    var it = try dir.walk(p.arena);
                    while (try it.next(io)) |e| if (std.mem.eql(u8, e.basename, "manifest.log")) break :log try p.arena.print("{s}/{s}", .{ local, e.path });
                    return error.TestUnexpectedResult;
                };
                if (left) |n| try p.write(log, (try p.read(log))[0..@intCast(n)]) else try p.delete(log);
                try expectRuns(p, options, 2);
            }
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

test "an edit build that runs out of memory ends, and the next build is right" {
    try with(struct {
        fn source(p: *Project, value: u8) !void {
            // Most of the build's memory is for `f`, which it analyzes to
            // decide whether `main`, unchanged, still inlines it.
            var text: std.ArrayList(u8) = .empty;
            try text.print(p.arena, "fn f(a: *u8) void {{\n    a.* += {d};\n", .{value});
            for (0..60) |i| try text.print(p.arena, "    if (a.* == {d}) a.* += 1;\n", .{i + 100});
            try text.appendSlice(p.arena, "}\npub fn main() u8 { var a: u8 = 0; f(&a); return a; }\n");
            try p.write("m.zig", text.items);
        }
        fn check(p: *Project) !void {
            const options: Project.Options = .{ .verify = false };
            p.quiet = true;
            try source(p, 1);
            try expectRuns(p, options, 1);
            var memory: Faults.Memory = .init(std.math.maxInt(u32));
            p.gpa = memory.allocator();
            try source(p, 2);
            try expectRuns(p, options, 2);
            const total = memory.count.raw;
            const points = 16;
            for (1..points) |i| {
                const at: u32 = @intCast(total * i / points);
                errdefer print("allocation {d} of {d}\n", .{ at, total });
                p.gpa = std.heap.smp_allocator;
                try source(p, 1);
                try expectRuns(p, options, 1);
                try source(p, 2);
                memory = .init(at);
                p.gpa = memory.allocator();
                const status = try buildWith(p, "m.zig", options, .init(.fail, std.math.maxInt(u32)));
                try testing.expect(status != @backingInt(linux.SIG.ALRM));
                p.gpa = std.heap.smp_allocator;
                try expectRuns(p, options, 2);
            }
        }
    }.check);
}
