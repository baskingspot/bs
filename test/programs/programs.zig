//! Runs test/run's programs from one executable, each in a forked child, so
//! that one compile checks them all and a panic or a signal ends only its
//! own program. test/link_input's programs that link C and assembly without
//! libc and test/obj's are among them, all linked at once. The programs that
//! link glibc have an executable of their own, with its shared libraries. A program's `//!` header lines
//! give its expected result (build.zig, `addRunTests` and `addPrograms`).
//! build.zig writes `list.zig`, whose `programs` are `.{ name, source, file }`
//! tuples.
const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;

const programs = @import("list.zig").programs;

comptime {
    if (!builtin.link_libc) _ = @import("stdio.zig");
}

/// Seconds a program may take.
const time_limit = 30;

/// The running program's index in `programs`, once in its child.
var current: usize = programs.len;

/// A program's `panic` is its own only when it is the root file, so the
/// root's calls the one the program names: rt.zig's text without a trace, a
/// handler of its own, or std's.
pub const panic = std.debug.FullPanic(onPanic);

fn onPanic(msg: []const u8, ret_addr: ?usize) noreturn {
    @branchHint(.cold);
    inline for (programs, 0..) |p, i| if (@hasDecl(p[2], "panic")) {
        if (i == current) p[2].panic.call(msg, ret_addr);
    };
    std.debug.defaultPanic(msg, ret_addr);
}

pub fn main(init: std.process.Init) !u8 {
    @setEvalBranchQuota(100_000);
    var failed: usize = 0;
    const args = init.minimal.args.vector;
    inline for (programs, 0..) |p, i| {
        // Arguments name the only programs to run.
        const wanted = args.len == 1 or for (args[1..]) |arg| {
            if (std.mem.eql(u8, std.mem.span(arg), std.Io.Dir.path.stem(p[0]))) break true;
        } else false;
        if (wanted) {
            var out: [2]i32 = undefined;
            for (&out) |*fd| fd.* = @intCast(linux.memfd_create("out", 0));
            defer for (out) |fd| {
                _ = linux.close(fd);
            };
            // glibc's keeps its record of the thread's id right.
            const pid: usize = if (builtin.link_libc) @intCast(std.c.fork()) else linux.fork();
            if (pid == 0) {
                current = i;
                for (out, 1..) |fd, n| _ = linux.dup2(fd, @intCast(n));
                _ = linux.setitimer(@backingInt(linux.ITIMER.REAL), &.{ .it_interval = .{ .sec = 0, .nsec = 0 }, .it_value = .{ .sec = time_limit, .nsec = 0 } }, null);
                std.process.exit(callMain(p[2], init));
            }
            var wait_status: i32 = undefined;
            while (linux.errno(linux.wait4(@intCast(pid), &wait_status, 0, null)) == .INTR) {}
            const arena = init.arena.allocator();
            // qemu adds a line for each process that aborts.
            const stderr = try std.mem.replaceOwned(u8, arena, try contents(arena, out[1]), "qemu: uncaught target signal 6 (Aborted) - core dumped\n", "");
            if (!try check(arena, std.Io.Dir.path.stem(p[0]), p[1], @bitCast(wait_status), try contents(arena, out[0]), stderr)) failed += 1;
        }
    }
    if (failed == 0) return 0;
    std.debug.print("{d} programs failed\n", .{failed});
    return 1;
}

/// Runs a program as std's start code would, or its own `_start`. Inline,
/// as std's `callMain` is, which some programs' traces show.
inline fn callMain(comptime file: type, init: std.process.Init) u8 {
    if (@hasDecl(file, "_start")) {
        asm volatile (if (builtin.cpu.arch == .aarch64) "br %[start]" else "jmp *%[start]"
            :
            : [start] "r" (&file._start),
        );
        unreachable;
    }
    return status(if (@typeInfo(@TypeOf(file.main)).@"fn".param_types.len == 0) file.main() else file.main(init));
}

inline fn status(result: anytype) u8 {
    const value = if (@typeInfo(@TypeOf(result)) == .error_union) result catch |err| {
        std.log.err("{t}", .{err});
        if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
        return 1;
    } else result;
    return switch (@TypeOf(value)) {
        noreturn => unreachable,
        void => 0,
        else => value,
    };
}

fn contents(arena: std.mem.Allocator, fd: i32) ![]const u8 {
    const buf = try arena.alloc(u8, @intCast(linux.lseek(fd, 0, linux.SEEK.END)));
    if (buf.len != 0 and linux.pread(fd, buf.ptr, buf.len, 0) != buf.len) return error.ShortRead;
    return buf;
}

/// Compares a finished program with its headers.
fn check(arena: std.mem.Allocator, name: []const u8, source: []const u8, wait_status: u32, stdout: []const u8, stderr: []const u8) !bool {
    var ok = true;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "//! ")) break;
        const key, const value = std.mem.cutScalar(u8, line[4..], ':') orelse continue;
        const text = std.mem.trim(u8, value, " ");
        if (std.mem.eql(u8, key, "exit")) {
            const want = try std.fmt.parseInt(u8, text, 10);
            if (linux.W.IFEXITED(wait_status) and linux.W.EXITSTATUS(wait_status) == want) continue;
        } else if (std.mem.eql(u8, key, "signal")) {
            const want = std.meta.stringToEnum(linux.SIG, text).?;
            if (linux.W.IFSIGNALED(wait_status) and linux.W.TERMSIG(wait_status) == want) continue;
        } else if (std.mem.eql(u8, key, "stdout")) {
            if (std.mem.eql(u8, stdout, try std.zig.string_literal.parseAlloc(arena, text))) continue;
        } else if (std.mem.eql(u8, key, "stderr")) {
            if (std.mem.eql(u8, stderr, try std.zig.string_literal.parseAlloc(arena, text))) continue;
        } else if (std.mem.eql(u8, key, "stderr-contains")) {
            var want: []const u8 = try std.zig.string_literal.parseAlloc(arena, text);
            // glibc calls std's start code at another line.
            if (builtin.link_libc and std.mem.startsWith(u8, want, "start.zig:")) continue;
            // A frame names its compile unit's root file: here this one, also
            // for the start code's `callMain`.
            for ([_][]const u8{ try arena.print("({s}.zig)", .{name}), "callMain (std.zig)" }, [_][]const u8{ "(programs.zig)", "callMain (programs.zig)" }) |alone, here| {
                want = try std.mem.replaceOwned(u8, arena, want, alone, here);
            }
            if (std.mem.find(u8, stderr, want) != null) continue;
        } else if (std.mem.eql(u8, key, "frames")) {
            if (std.mem.eql(u8, try frames(arena, name, stderr), text)) continue;
        } else continue;
        std.debug.print("{s}: expected {s}\n", .{ name, line[4..] });
        ok = false;
    }
    if (!ok) std.debug.print("{s}: wait status 0x{x}, stdout:\n{s}\nstderr:\n{s}\n", .{ name, wait_status, stdout, stderr });
    return ok;
}

/// The frames of the program's own file in its stack or error return trace,
/// as `function:line:column`. Calls inlined into others have theirs too.
fn frames(arena: std.mem.Allocator, name: []const u8, stderr: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    const file = try arena.print("/{s}.zig:", .{name});
    var lines = std.mem.splitScalar(u8, stderr, '\n');
    while (lines.next()) |line| {
        const at = std.mem.find(u8, line, file) orelse continue;
        const position, const rest = std.mem.cut(u8, line[at + file.len ..], ": 0x") orelse continue;
        const function = rest[(std.mem.find(u8, rest, " in ") orelse continue) + " in ".len ..];
        if (out.written().len != 0) try out.writer.writeByte(' ');
        try out.writer.print("{s}:{s}", .{ std.mem.cutScalar(u8, function, ' ').?[0], position });
    }
    return out.written();
}
