//! Static Linux Debug specialization of std.start.callMain, Zig 0.17.1.
//! Copyright (c) Zig contributors. MIT license, see LICENSE-ZIG.

const std = @import("std");
const Io = std.Io;
const root = @import("root");

// The allocator interface borrows this state for the entire process.
var safe_allocator: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{});

pub fn start(minimal: std.process.Init.Minimal) u8 {
    const gpa = safe_allocator.allocator();
    defer _ = safe_allocator.deinit();

    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();

    var threaded: Io.Threaded = .init(gpa, .{
        .argv0 = .init(minimal.args),
        .environ = minimal.environ,
    });
    defer threaded.deinit();

    var environ_map = std.process.Environ.createMap(minimal.environ, gpa) catch |err| {
        std.process.fatal("failed to parse environment variables: {t}", .{err});
        unreachable;
    };
    defer environ_map.deinit();

    const preopens = std.process.Preopens.init(arena.allocator()) catch |err| {
        std.process.fatal("failed to init preopens: {t}", .{err});
        unreachable;
    };

    const init: std.process.Init = .{
        .minimal = .{ .args = minimal.args, .environ = minimal.environ },
        .arena = &arena,
        .gpa = gpa,
        .io = threaded.io(),
        .environ_map = &environ_map,
        .preopens = preopens,
    };

    // The session supplies these constants from the checked main signature.
    // Convert the result before unwinding the owners, as std.start.wrapMain does.
    if (fallible) return callMain(init);
    if (status) return root.main(init);
    root.main(init);
    return 0;
}

fn callMain(init: std.process.Init) u8 {
    if (status) return root.main(init) catch |err| {
        std.log.err("{t}", .{err});
        return 1;
    };
    root.main(init) catch |err| {
        std.log.err("{t}", .{err});
        return 1;
    };
    return 0;
}
