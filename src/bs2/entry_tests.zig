const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const gpa = testing.allocator;

const memory = @import("memory");
const objects = @import("objects");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

fn executable(s: *Session, source: [:0]const u8) ![]u8 {
    _ = try s.requestMain("root.zig");
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    return s.finish();
}

test "mutable slice cursor follows the taken edge" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try executable(&s,
        \\fn tail(buf: []const u8, skip: bool) u8 {
        \\    var start = buf;
        \\    if (skip) start = buf[1..];
        \\    return start[0];
        \\}
        \\pub fn main() u8 { return tail("ab", true); }
    );
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 'b' });
}

fn supplyMain(s: *Session, source: [:0]const u8, alias: [:0]const u8) !void {
    _ = try s.requestMain("tool.zig");
    try testing.expectEqualStrings("std:std.zig", (try s.supply(source)).?);
    try testing.expectEqualStrings("std:platform.zig", (try s.supply("pub const process = @import(\"platform.zig\");")).?);
    try testing.expectEqual(null, try s.supply(alias));
}

test "main follows the Minimal declaration through aliases and rechecks it before reuse" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Context = @import("std").process.Selected;
        \\pub fn main(ctx: Context) u8 { return @intCast(ctx.args.vector.len); }
    ;
    const types =
        \\pub const Init = struct { pub const Minimal = struct {}; };
        \\pub const Other = struct { pub const Minimal = struct {}; };
        \\pub const Selected =
    ;
    try supplyMain(&s, source, types ++ " Init.Minimal;");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var scratch: [32]u64 = undefined;
    for ([_]u64{ 0, 1, 19, 255 }) |argc| {
        try testing.expectEqual(argc, try job.input.execute(&.{ 0x1000, argc, 0, 0 }, &.{}, &scratch, 8));
    }
    try testing.expectError(error.OutOfRange, job.input.execute(&.{ 0x1000, 256, 0, 0 }, &.{}, &scratch, 8));
    try testing.expect(try s.accept(try job.run()));
    const image = try s.finish();
    defer gpa.free(image);
    try testing.expectError(error.UnsupportedEntry, supplyMain(&s, source, types ++ " Other.Minimal;"));
    try testing.expectError(error.UnsupportedEntry, executable(&s,
        \\const Init = struct { pub const Minimal = struct {}; };
        \\pub fn main(_: Init.Minimal) void {}
    ));
}

test "argv checks the pointer index before reading a sentinel-terminated argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try supplyMain(&s,
        \\inline fn second(path: [*:0]const u8) u8 { return path[1]; }
        \\pub fn main(input: @import("std").process.Init.Minimal) u8 {
        \\    const argv = input.args.vector;
        \\    return second(argv[1]);
        \\}
    , "pub const Init = struct { pub const Minimal = struct {}; };");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var scratch: [64]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const argv = try mem.alloc(16, 8);
    try mem.store(argv + 8, 8, try mem.input("az\x00", 1));
    try testing.expectEqual('z', try job.input.executeMemory(&.{ argv, 2, 0, 0 }, &.{}, &scratch, 16, &mem, &.{}));
    try testing.expectError(error.OutOfBounds, job.input.executeMemory(&.{ argv, 1, 0, 0 }, &.{}, &scratch, 16, &mem, &.{}));
}

test "Minimal borrows a null-terminated environment independently of argv" {
    var s = Session.init(gpa);
    defer s.deinit();
    try supplyMain(&s,
        \\const Context = @import("std").process.Init.Minimal;
        \\pub fn main(ctx: Context) u8 {
        \\    const env = ctx.environ.block.slice;
        \\    if (env[env.len] != null) return 1;
        \\    if (env.len == 0) return 2;
        \\    return env[ctx.args.vector.len].?[2];
        \\}
    , "pub const Init = struct { pub const Minimal = struct {}; };");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const env = try mem.alloc(24, 8);
    try mem.store(env, 8, try mem.input("A=a\x00", 1));
    try mem.store(env + 8, 8, try mem.input("B=z\x00", 1));
    try mem.store(env + 16, 8, 0);
    try testing.expectEqual('z', try job.input.executeMemory(&.{ 0, 1, env, 2 }, &.{}, &scratch, 32, &mem, &.{}));
    try testing.expectEqual(2, try job.input.executeMemory(&.{ 0, 1, env + 16, 0 }, &.{}, &scratch, 32, &mem, &.{}));
    try testing.expectError(error.ReachedUnreachable, job.input.executeMemory(&.{ 0, 2, env, 2 }, &.{}, &scratch, 32, &mem, &.{}));
    try testing.expectError(error.OutOfBounds, job.input.executeMemory(&.{ 0, 3, env, 2 }, &.{}, &scratch, 32, &mem, &.{}));
}

test "main edits change startup without changing the status of other entries" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const other = "export fn other() u8 { return 2; }";
    const edits = [_]struct { [:0]const u8, u8 }{
        .{ other ++ "pub fn main() void {}", 0 },
        .{ other ++ "pub fn main() u8 { return 253; }", 253 },
        .{ other ++ "pub fn main() !void {}", 0 },
        .{ other ++ "pub fn main() !void { return error.Oops; }", 1 },
        .{ other ++ "pub fn main() !void { try fail(); } fn fail() !void { return error.SkipZigTest; }", 1 },
        .{ other ++ "pub fn main() !u8 { return 255; }", 255 },
        .{ other ++ "pub fn main() !u8 { return try get(); } fn get() !u8 { return error.SkipZigTest; }", 1 },
        .{ other ++ "pub fn main() anyerror!void {}", 0 },
        .{ other ++ "pub fn main() anyerror!u8 { return 37; }", 37 },
        .{ other ++ "pub fn main() anyerror!u8 { return error.Bad; }", 1 },
        .{ other ++ "export fn main() u32 { return 258; }", 2 },
        .{ other ++ "pub fn main() u8 { return other(); }", 2 },
    };
    for (edits, 0..) |edit, i| {
        const image = try executable(&s, edit[0]);
        defer s.gpa.free(image);
        if (i != 0) try testing.expectEqual(1, s.committed.?.reused);
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        const clean = try executable(&fresh, edit[0]);
        defer fresh.gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
        if (tests.native) try tests.execute(image, .{ .exited = edit[1] });
    }
    const source = edits[4][0];
    const explicit = try s.compile(source, "other");
    defer s.gpa.free(explicit);
    if (tests.native) try tests.execute(explicit, .{ .exited = 2 });
    const implicit = try executable(&s, source);
    defer s.gpa.free(implicit);
    try testing.expectError(error.MissingEntry, s.compile(source, "main"));
    try testing.expectError(error.MissingEntry, s.compile(source, "root.zig:main"));
    const again = try executable(&s, source);
    defer s.gpa.free(again);
    try testing.expectEqual(0, s.committed.?.files.parsed);
    try testing.expectEqual(3, s.committed.?.reused);
    try testing.expectEqualSlices(u8, implicit, again);
    if (tests.native) try tests.execute(again, .{ .exited = 1 });
}

test "only a public root main with a supported signature is an implicit Zig entry" {
    var s = Session.init(gpa);
    defer s.deinit();
    const good = try executable(&s, "pub fn main() u8 { return 4; }");
    defer gpa.free(good);
    try testing.expectError(error.MissingEntry, executable(&s, "fn main() u8 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() u32 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() !i8 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() !bool { return true; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() anyerror!u16 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() i8 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() bool { return true; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main(x: u8) u8 { return x; }"));
    _ = try s.requestMain("root.zig");
    try testing.expectEqualStrings("lib.zig", (try s.supply("const lib = @import(\"lib.zig\");")).?);
    try testing.expectError(error.MissingEntry, s.supply("pub fn main() u8 { return 42; }"));
}

test "objects demand public main and relocate startup without exporting the Zig function" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedEntry, s.supply("pub fn main() u16 { return 42; }"));
    _ = try s.request("root.zig", null);
    try testing.expectError(error.OutOfRange, s.supply("pub fn main() u8 { return 300; }"));
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply("fn main() u8 { return 300; }"));
    s.cancel();

    const source = "pub fn main() u8 { return 42; }";
    const exe = try executable(&s, source);
    defer gpa.free(exe);
    for (0..2) |_| {
        _ = try s.request("root.zig", null);
        try testing.expectEqual(null, try s.supply(source));
        try s.generate();
        const obj = try s.finish();
        defer gpa.free(obj);
        try testing.expectEqual(1, s.committed.?.reused);
        const inputs = [_]Session.LinkInput{.{ .name = "root.o", .bytes = obj }};
        var linked = try objects.resolve(gpa, &.{}, &inputs, &.{}, "_start");
        defer linked.deinit();
        try testing.expectError(error.MissingSymbol, objects.resolve(gpa, &.{}, &inputs, &.{}, "main"));
    }
}
