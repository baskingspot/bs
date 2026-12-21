//! Give each process a disjoint slice of the same Debug binary's tests.
//! Zig's runner still owns the protocol, allocator checks and diagnostics.

const std = @import("std");
const builtin = @import("builtin");

const runner = @import("zig_test_runner");

pub const fuzz = runner.fuzz;
pub const std_options = runner.std_options;

// Recycle backing blocks between tests. Zig's runner still creates and
// checks a separate SafeAllocator for each test, including stack traces.
pub const os = struct {
    pub const heap = struct {
        pub const page_allocator = std.heap.smp_allocator;
    };
};

pub fn main(init: std.process.Init.Minimal) !void {
    const argv = init.args.vector;
    if (argv.len < 2) return runner.main(init);
    const shard = std.mem.cutPrefix(u8, std.mem.span(argv[1]), "--shard=") orelse return runner.main(init);
    const parts = std.mem.cutScalar(u8, shard, '/') orelse return error.InvalidShard;
    const number = try std.fmt.parseUnsigned(usize, parts[0], 10);
    const count = try std.fmt.parseUnsigned(usize, parts[1], 10);
    if (number == 0 or number > count) return error.InvalidShard;

    // Keep expensive fixtures on the same shard when unrelated tests move.
    const allocator = std.heap.page_allocator;
    const all = builtin.test_functions;
    const tests = try allocator.alloc(std.lang.TestFn, all.len);
    defer allocator.free(tests);
    var len: usize = 0;
    for (all) |test_fn| {
        // Fixed seed chosen to balance measured execution time across four shards.
        if (std.hash.Wyhash.hash(310, test_fn.name) % count != number - 1) continue;
        tests[len] = test_fn;
        len += 1;
    }
    builtin.test_functions = tests[0..len];

    const args = try allocator.dupe([*:0]const u8, argv[1..]);
    defer allocator.free(args);
    args[0] = argv[0];
    runner.main(.{ .args = .{ .vector = args }, .environ = init.environ });
}
