//! Per-test hooks selected by the std.testing globals the image reaches.

const std = @import("std");
const testing = std.testing;

pub fn setup() void {
    testing.allocator_instance = std.heap.SafeAllocator.init(std.heap.page_allocator, .{
        .canary = 0xc3a701ba,
        .check_write_after_free = true,
    });
}

pub fn teardown() usize {
    return testing.allocator_instance.deinit();
}

fn environ(env: [:null]const ?[*:0]const u8) std.process.Environ {
    return .{ .block = .{ .slice = env } };
}

pub fn setupEnv(env: [:null]const ?[*:0]const u8) void {
    testing.environ = environ(env);
}

pub fn setupAllocatorEnv(env: [:null]const ?[*:0]const u8) void {
    setupEnv(env);
    setup();
}

pub fn setupIoEnv(env: [:null]const ?[*:0]const u8) void {
    setupEnv(env);
    setupIo(env);
}

pub fn setupIo(env: [:null]const ?[*:0]const u8) void {
    setup();
    // Threaded.Argv0 is empty on Linux.
    testing.io_instance = std.Io.Threaded.init(testing.allocator, .{
        .environ = .{ .block = .{ .slice = env } },
    });
}

pub fn teardownIo() usize {
    testing.io_instance.deinit();
    return teardown();
}
