//! Compiled into the test image when it owns std.testing.allocator_instance.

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
