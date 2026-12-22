//! Standalone Debug experiment. Neither the compiler nor these tests load LLVM.
const std = @import("std");
const Session = @import("session");
const reduction = @import("reduction.zig");
const testing = std.testing;
const dot = @embedFile("dot.zig");
const distance = @embedFile("distance.zig");

fn input(arena: std.mem.Allocator, source: [:0]const u8) !Session.Job {
    var s = Session.init(std.heap.page_allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    if (try s.supply(source) != null) return error.UnexpectedImport;
    const job = try s.next(arena) orelse return error.NoFunction;
    if (try s.next(arena) != null) return error.ExtraFunction;
    return job;
}

pub fn main(init: std.process.Init) !void {
    const job = try input(init.arena.allocator(), dot);
    const loop = try reduction.recognize(job.input);
    const row = try input(init.arena.allocator(), distance);
    const pixels = try reduction.recognize(row.input);
    inline for (.{
        .{ "exact", "@as(u64, a[i]) * b[i] + 512" },
        .{ "over", "@as(u64, a[i]) * b[i] + 513" },
        .{ "trapmul", "(@as(u64, a[i]) * 18446744073709551615) * 0 + b[i]" },
        .{ "trapadd", "@as(u64, a[i]) * b[i] + 18446744073709551615" },
    }) |example| {
        const extra = try input(init.arena.allocator(), head ++ example[1] ++ tail);
        const shape = try reduction.recognize(extra.input);
        var text = std.Io.Writer.Allocating.init(init.arena.allocator());
        shape.emit(&text.writer, .proved) catch |err| switch (err) {
            error.OutOfRange, error.Overflow => try shape.emit(&text.writer, .checked),
            else => return err,
        };
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = example[0] ++ ".ll", .data = text.written() });
    }
    inline for (std.enums.values(reduction.Mode)) |mode| {
        var out = std.Io.Writer.Allocating.init(init.arena.allocator());
        try loop.emit(&out.writer, mode);
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = @tagName(mode) ++ ".ll", .data = out.written() });
        var image = std.Io.Writer.Allocating.init(init.arena.allocator());
        try pixels.emit(&image.writer, mode);
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = "ssd_" ++ @tagName(mode) ++ ".ll", .data = image.written() });
    }
}

test "prove a signed byte difference squared for a runtime length" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = try input(arena.allocator(), distance);
    const loop = try reduction.recognize(job.input);
    try testing.expectError(error.Overflow, loop.maxSum());
    var text = std.Io.Writer.Allocating.init(arena.allocator());
    try loop.emit(&text.writer, .proved);
    for ([_][]const u8{ "icmp ule i64 %n, 66051\n", "sub nsw i32", "mul nsw i32", "add nuw i32 %sum", "sext i32", "mul nsw i64", "@llvm.uadd.with.overflow.i64(i64 %sum" }) |part| {
        try testing.expect(std.mem.indexOf(u8, text.written(), part) != null);
    }
}

test "a product of distinct differences can fail the unsigned cast" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = try input(arena.allocator(), head ++
        "@as(u64, @intCast(@as(i64, @as(i32, a[i]) - @as(i32, b[i])) * @as(i64, @as(i32, b[i]) - @as(i32, a[i]))))" ++ tail);
    try testing.expectError(error.UnsupportedReduction, reduction.recognize(job.input));
}

test "dot maximum and emitted widths" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = try input(arena.allocator(), dot);
    const loop = try reduction.recognize(job.input);
    var expected: u64 = 0;
    for (0..65535) |_| expected += 255 * 255;
    try testing.expectEqual(expected, try loop.maxSum());
    var text = std.Io.Writer.Allocating.init(arena.allocator());
    try loop.emit(&text.writer, .proved);
    for ([_][]const u8{ "phi i32", "icmp ult i16 %i, %n", "ptr %a0, i64 %offset", "ptr %a1, i64 %offset", "mul nuw i32", "add nuw i32 %sum", "zext i32 %sum to i64" }) |part| {
        try testing.expect(std.mem.indexOf(u8, text.written(), part) != null);
    }
    try testing.expect(std.mem.indexOf(u8, text.written(), "trap") == null);
    var plain = std.Io.Writer.Allocating.init(arena.allocator());
    try loop.emit(&plain.writer, .unchecked);
    try testing.expect(std.mem.indexOf(u8, plain.written(), "mul i64") != null);
    try testing.expect(std.mem.indexOf(u8, plain.written(), "nuw") == null);
    var flags = std.Io.Writer.Allocating.init(arena.allocator());
    try loop.emit(&flags.writer, .flags);
    try testing.expect(std.mem.indexOf(u8, flags.written(), "mul nuw i64") != null);
    try testing.expect(std.mem.indexOf(u8, flags.written(), "add nuw i64 %sum") != null);
    const stripped = try std.mem.replaceOwned(u8, arena.allocator(), flags.written(), "nuw ", "");
    try testing.expectEqualStrings(plain.written(), stripped);
}

const head = "export fn kernel(a: [*]const u8, b: [*]const u8, n: u16) u64 { var i: u16 = 0; var sum: u64 = 0; while (i < n) : (i += 1) { sum += ";
const tail = "; } return sum; }";

test "do not lift narrow products or hide overflowing intermediates" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    inline for (.{ "a[i] * b[i]", "@as(u16, a[i]) * b[i]", "@as(u32, a[i]) * b[i]" }) |expr| {
        const narrow = try input(a, head ++ expr ++ tail);
        try testing.expectError(error.UnsupportedReduction, reduction.recognize(narrow.input));
    }
    const hidden = try input(a, head ++ "(@as(u64, a[i]) * 4294967295) * 0 + b[i]" ++ tail);
    try testing.expectError(error.Overflow, (try reduction.recognize(hidden.input)).maxSum());
}

test "largest term that fits, then one more" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const exact = try input(arena.allocator(), head ++ "@as(u64, a[i]) * b[i] + 512" ++ tail);
    try testing.expectEqual(std.math.maxInt(u32), try (try reduction.recognize(exact.input)).maxSum());
    const wide = try input(arena.allocator(), head ++ "@as(u64, a[i]) * b[i] + 513" ++ tail);
    const loop = try reduction.recognize(wide.input);
    var out = std.Io.Writer.Allocating.init(arena.allocator());
    try testing.expectError(error.Overflow, loop.emit(&out.writer, .flags));
    try testing.expectError(error.Overflow, loop.emit(&out.writer, .proved));
    try testing.expectEqual(0, out.written().len);
    try loop.emit(&out.writer, .checked);
    try testing.expect(std.mem.indexOf(u8, out.written(), "@llvm.uadd.with.overflow.i64(i64 %sum") != null);
}

test "reject unsupported arithmetic and malformed references" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const sub = try input(arena.allocator(), head ++ "@as(u64, a[i]) - b[i]" ++ tail);
    try testing.expectError(error.UnsupportedReduction, reduction.recognize(sub.input));
    var bad = (try input(arena.allocator(), dot)).input;
    const args = try arena.allocator().dupe(u32, bad.arguments);
    args[0] = std.math.maxInt(u32);
    bad.arguments = args;
    try testing.expectError(error.InvalidRef, reduction.recognize(bad));
}

test "valid IR with a different guard, stride or memory effect is not this reduction" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = (try input(a, dot)).input;
    const blocks = try a.dupe(@TypeOf(f.blocks[0]), f.blocks);
    f.blocks = blocks;
    blocks[1].exit.branch.op = .lte;
    try testing.expectError(error.UnsupportedReduction, reduction.recognize(f));
    blocks[1].exit.branch.op = .lt;
    const values = try a.dupe(@TypeOf(f.values[0]), f.values);
    f.values = values;
    for (values) |*v| {
        const saved = v.*;
        defer v.* = saved;
        switch (v.kind) {
            .load => |*load| load.is_volatile = true,
            .constant => |*n| if (n.* == 1) {
                n.* = 2;
            } else continue,
            else => continue,
        }
        try testing.expectError(error.UnsupportedReduction, reduction.recognize(f));
    }
}
