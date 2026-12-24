//! Runs a test executable's tests in a process per CPU, each of which takes
//! the next one: bs's tests on Linux, which a single process runs three times
//! as long (build.zig). Upstream's runner reports to the build runner one
//! test at a time. This one prints only what failed, with what it wrote to
//! stderr, and with `BS_TEST_TIMES` set the slowest tests.

const std = @import("std");
const linux = std.os.linux;
const testing = std.testing;
const builtin = @import("builtin");

pub const std_options: std.Options = .{ .logFn = log };

const max_tests = 4096;
const max_workers = 64;
const none = std.math.maxInt(u32);

const Status = enum(u8) { waiting, passed, skipped, failed };

/// What the processes share.
const Shared = struct {
    next: std.atomic.Value(u32),
    /// The test each worker is in, or `none`.
    running: [max_workers]u32,
    status: [max_tests]Status,
    ns: [max_tests]u64,
};

const Worker = struct { pid: i32, stderr: i32 };

/// Whether the running test logged an error, which fails it.
var logged_error: bool = false;

pub fn main(init: std.process.Init.Minimal) u8 {
    const tests = builtin.test_functions;
    if (tests.len > max_tests) @panic("more tests than max_tests");
    const map = linux.mmap(null, @sizeOf(Shared), .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED, .ANONYMOUS = true }, -1, 0);
    if (linux.errno(map) != .SUCCESS) @panic("unable to map the workers' shared memory");
    const shared: *Shared = @ptrFromInt(map);
    var workers: [max_workers]Worker = undefined;
    const n = @min(tests.len, max_workers, std.Thread.getCpuCount() catch 1);
    for (workers[0..n], 0..) |*w, i| w.* = spawn(init, shared, i);
    var left = n;
    while (left != 0) {
        var status: u32 = undefined;
        const pid = linux.wait4(-1, @ptrCast(&status), 0, null);
        switch (linux.errno(pid)) {
            .SUCCESS => {},
            .INTR => continue,
            else => @panic("a worker is lost"),
        }
        for (workers[0..n], 0..) |*w, i| if (w.pid == pid) {
            const test_index = shared.running[i];
            if (test_index == none) {
                left -= 1;
            } else {
                // It ended inside a test: a panic, a signal or an exit.
                shared.status[test_index] = .failed;
                report(tests[test_index].name, "crashed", w.stderr);
                _ = linux.close(w.stderr);
                w.* = spawn(init, shared, i);
            }
        };
    }
    var counts: std.EnumArray(Status, usize) = .initFill(0);
    for (shared.status[0..tests.len]) |s| counts.getPtr(s).* += 1;
    const failed = counts.get(.passed) + counts.get(.skipped) != tests.len;
    const times = init.environ.getPosix("BS_TEST_TIMES") != null;
    if (times) printTimes(shared);
    // The build runner shows a step that wrote anything.
    if (failed or times) std.debug.print("{d} passed; {d} skipped; {d} failed\n", .{ counts.get(.passed), counts.get(.skipped), counts.get(.failed) + counts.get(.waiting) });
    return @intFromBool(failed);
}

fn spawn(init: std.process.Init.Minimal, shared: *Shared, index: usize) Worker {
    shared.running[index] = none;
    const stderr = linux.memfd_create("stderr", linux.MFD.CLOEXEC);
    const pid = linux.fork();
    if (linux.errno(stderr) != .SUCCESS or linux.errno(pid) != .SUCCESS) @panic("unable to start a worker");
    if (pid == 0) {
        work(init, shared, index, @intCast(stderr));
        linux.exit_group(0);
    }
    return .{ .pid = @intCast(pid), .stderr = @intCast(stderr) };
}

fn work(init: std.process.Init.Minimal, shared: *Shared, index: usize, stderr: i32) void {
    const tests = builtin.test_functions;
    // A killed run leaves no workers.
    _ = linux.prctl(@backingInt(linux.PR.SET_PDEATHSIG), @backingInt(linux.SIG.KILL), 0, 0, 0);
    const real: i32 = @intCast(linux.fcntl(2, linux.F.DUPFD_CLOEXEC, 3));
    _ = linux.dup2(stderr, 2);
    testing.environ = init.environ;
    testing.log_level = .warn;
    while (true) {
        const i = shared.next.fetchAdd(1, .monotonic);
        if (i >= tests.len) break;
        shared.running[index] = i;
        const start = now();
        testing.allocator_instance = .init(std.heap.page_allocator, .{ .canary = 0xc3a701ba, .check_write_after_free = true });
        testing.io_instance = .init(testing.allocator, .{ .argv0 = .init(init.args), .environ = init.environ });
        logged_error = false;
        var status: Status = .passed;
        var why: []const u8 = "";
        if (tests[i].func()) |_| {} else |err| if (err == error.SkipZigTest) {
            status = .skipped;
        } else {
            status = .failed;
            why = @errorName(err);
            if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
        }
        testing.io_instance.deinit();
        const leaked = testing.allocator_instance.deinit() != 0;
        if (status != .failed and (leaked or logged_error)) {
            status = .failed;
            why = if (leaked) "leaked memory" else "logged an error";
        }
        shared.ns[i] = now() - start;
        if (status == .failed) {
            _ = linux.dup2(real, 2);
            report(tests[i].name, why, stderr);
            _ = linux.dup2(stderr, 2);
        }
        _ = linux.ftruncate(stderr, 0);
        _ = linux.lseek(stderr, 0, linux.SEEK.SET);
        shared.status[i] = status;
        shared.running[index] = none;
    }
}

/// Prints a failed test with what it wrote.
fn report(name: []const u8, why: []const u8, stderr: i32) void {
    const len = linux.lseek(stderr, 0, linux.SEEK.END);
    const text = std.heap.page_allocator.alloc(u8, len) catch @panic("OOM");
    defer std.heap.page_allocator.free(text);
    const read = if (len == 0) 0 else linux.pread(stderr, text.ptr, len, 0);
    std.debug.print("FAIL {s} ({s})\n{s}\n", .{ name, why, text[0..@min(read, len)] });
}

fn printTimes(shared: *const Shared) void {
    var buf: [max_tests]usize = undefined;
    const order = buf[0..builtin.test_functions.len];
    for (order, 0..) |*o, i| o.* = i;
    std.mem.sortUnstable(usize, order, shared, struct {
        fn slower(s: *const Shared, a: usize, b: usize) bool {
            return s.ns[a] > s.ns[b];
        }
    }.slower);
    for (order[0..@min(20, order.len)]) |i| std.debug.print("{d:>6} ms {s}\n", .{ shared.ns[i] / std.time.ns_per_ms, builtin.test_functions[i].name });
}

fn now() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

fn log(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    if (level == .err) logged_error = true;
    if (@backingInt(level) <= @backingInt(testing.log_level)) std.debug.print("[" ++ @tagName(scope) ++ "] (" ++ @tagName(level) ++ "): " ++ format ++ "\n", args);
}
