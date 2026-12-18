const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const memory = @import("memory");

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "atomic effects alias ordinary accesses and return the old value at runtime and comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\comptime {
        \\    var n = @as(u32, 1);
        \\    @atomicStore(u32, &n, 3, .release);
        \\    n += 1;
        \\    if (@atomicLoad(u32, &n, .acquire) != 4) unreachable;
        \\}
        \\fn run() u8 {
        \\    var x: u8 = 12;
        \\    @atomicStore(u8, &x, 254, .seq_cst);
        \\    const old = @atomicRmw(u8, &x, .Add, 5, .acq_rel);
        \\    if (old != 254 or x != 3) return 1;
        \\    _ = @atomicRmw(u8, &x, .Sub, 5, .release);
        \\    if (@atomicLoad(u8, &x, .acquire) != 254) return 2;
        \\    if (@atomicRmw(u8, &x, .Xchg, 21, .monotonic) != 254) return 3;
        \\    return x;
        \\}
        \\export fn start() u8 { return run() + (comptime run()); }
    , "start", 42);
}

test "atomic order restrictions and pointer identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{
        .{ "_ = @atomicLoad(u32, &x, .", "release" },
        .{ "_ = @atomicLoad(u32, &x, .", "acq_rel" },
        .{ "@atomicStore(u32, &x, 1, .", "acquire" },
        .{ "@atomicStore(u32, &x, 1, .", "acq_rel" },
        .{ "_ = @atomicRmw(u32, &x, .Add, 1, .", "unordered" },
    }) |bad| {
        const prefix = "export fn start() u32 { var x: u32 = 0; " ++ bad[0];
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ bad[1] ++ "); return x; }", "start"));
        try testing.expectEqual(prefix.len + 1, s.diagnostic.?.location.column);
    }
    inline for (.{
        "_ = @atomicLoad(i32, &x, .monotonic);",
        "@atomicStore(u16, &x, 1, .monotonic);",
        "_ = @atomicRmw(i32, &x, .Sub, 1, .monotonic);",
        "@atomicStore(u32, &y, 1, .seq_cst);",
        "_ = @atomicRmw(u32, &y, .Xchg, 1, .seq_cst);",
    }) |bad| {
        const src = "export fn start() u32 { var x: u32 = 0; x += 1; const y: u32 = 2; " ++ bad ++ " return x + y; }";
        try testing.expectError(error.TypeMismatch, s.begin(src, "start"));
    }
}

test "sequential stores fence later loads and discarded fetches stay locked" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\export fn start() u32 {
        \\    var x: u32 = 0;
        \\    @atomicStore(u32, &x, 3, .release);
        \\    @atomicStore(u32, &x, 5, .seq_cst);
        \\    _ = @atomicRmw(u32, &x, .Add, 7, .monotonic);
        \\    return @atomicLoad(u32, &x, .seq_cst);
        \\}
    , "start");
    defer gpa.free(image);
    try testing.expectEqual(1, std.mem.count(u8, image, "\x89\x01\x0f\xae\xf0")); // mov [rcx], eax; mfence
    try testing.expectEqual(1, std.mem.count(u8, image, "\xf0\x0f\xc1\x01")); // lock xadd [rcx], eax
}

test "mixed atomic histories agree with Zig Debug and leave neighbors intact" {
    inline for (.{ u8, i8, u16, i16, u32, i32, u64, i64 }) |T| try history(T);
}

fn history(comptime T: type) !void {
    const U = @Int(.unsigned, @bitSizeOf(T));
    const ty = @typeName(T);
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        "export fn step(p: *" ++ ty ++ ", v: " ++ ty ++ ", op: u8) " ++ ty ++ " {" ++
            "if (op == 0) return @atomicLoad(" ++ ty ++ ", p, .unordered);" ++
            "if (op == 1) { @atomicStore(" ++ ty ++ ", p, v, .release); return p.*; }" ++
            "if (op == 2) return @atomicRmw(" ++ ty ++ ", p, .Xchg, v, .seq_cst);" ++
            "if (op == 3) return @atomicRmw(" ++ ty ++ ", p, .Add, v, .monotonic);" ++
            "return @atomicRmw(" ++ ty ++ ", p, .Sub, v, .acquire); }",
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const replay = try job.input.prepareReplay();
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    const page = if (tests.native) try mapLeaf(job) else undefined;
    defer if (tests.native) std.posix.munmap(page);
    var cells: [@sizeOf(T)]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const ptr = try mem.alloc(cells.len, cells.len);
    try testing.expectError(error.Uninitialized, replay.executeMemory(&.{ ptr, 42, 3 }, &.{}, scratch, 16, &mem, &.{}));
    try testing.expectError(error.Uninitialized, mem.load(ptr, cells.len));
    // Unlike an RMW, a store can initialize an unobserved cell.
    try testing.expectEqual(0, try replay.executeMemory(&.{ ptr, 0, 1 }, &.{}, scratch, 16, &mem, &.{}));
    var model: T = 0;
    var oracle: T = 0;
    var actual = [_]T{ 17, 0, 29 };
    var random = std.Random.DefaultPrng.init(0xb52);
    for (0..512) |i| {
        const op: u8 = if (i == 0) 4 else random.random().uintLessThan(u8, 5);
        const bits: U = if (i == 0) 1 << (@bitSizeOf(T) - 1) else random.random().int(U);
        const v: T = @bitCast(bits);
        const expected = if (op == 1) v else model;
        model = switch (op) {
            0 => model,
            1, 2 => v,
            3 => model +% v,
            else => model -% v,
        };
        const observed = switch (op) {
            0 => @atomicLoad(T, &oracle, .unordered),
            1 => blk: {
                @atomicStore(T, &oracle, v, .release);
                break :blk oracle;
            },
            2 => @atomicRmw(T, &oracle, .Xchg, v, .seq_cst),
            3 => @atomicRmw(T, &oracle, .Add, v, .monotonic),
            else => @atomicRmw(T, &oracle, .Sub, v, .acquire),
        };
        try testing.expectEqual(expected, observed);
        try testing.expectEqual(model, oracle);
        const old = try replay.executeMemory(&.{ ptr, bits, op }, &.{}, scratch, 16, &mem, &.{});
        try testing.expectEqual(@as(U, @bitCast(expected)), old);
        try testing.expectEqual(@as(U, @bitCast(model)), try mem.load(ptr, cells.len));
        if (tests.native) {
            const step: *const fn (*T, T, u8) callconv(.c) T = @ptrCast(page.ptr);
            try testing.expectEqual(expected, step(&actual[1], v, op));
            try testing.expectEqualSlices(T, &.{ 17, model, 29 }, &actual);
        }
    }
}
