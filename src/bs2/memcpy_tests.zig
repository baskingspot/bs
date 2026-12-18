const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const memory = @import("memory");

const Session = @import("Session.zig");

test "two views share writes while an optional snapshot keeps the old byte" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\const N: usize = 2 + 2;
        \\export fn main() u8 {
        \\    var a: [N]u8 = .{ 3, 0, 17, 22 };
        \\    const dst = a[0..2];
        \\    const view = a[1..];
        \\    const old: ?u8 = view[0];
        \\    @memset(dst, 9);
        \\    var sum: u8 = view[0];
        \\    @memcpy(dst, a[2..]);
        \\    sum += view[0];
        \\    return sum + (old orelse 100);
        \\}
    , "main");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    var cells: [4]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    try testing.expectEqual(31, try f.executeMemory(&.{}, &.{}, scratch, 16, &mem, &.{}));
}

test "memcpy and memmove check both ranges before writing and evaluate ordered endpoints once" {
    try checkRanges("@memcpy");
    try checkRanges("@memmove");
}

fn checkRanges(comptime builtin: []const u8) !void {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\extern fn endpoint(id: u8) usize;
        \\export fn main() u8 {
        \\    var a = [_]u8{ 3, 17, 129, 255 };
        \\    const view = a[0..];
    ++ "\n    " ++ builtin ++
        \\(view[endpoint(1)..endpoint(2)], a[endpoint(3)..endpoint(4)]);
        \\    return a[0];
        \\}
    , "main");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    const initial = [_]u8{ 3, 17, 129, 255 };
    const ends = [_]usize{ 0, 1, 2, 3, 4, 5, 1 << 32 };
    for (ends) |d| for (ends) |de| for (ends) |b| for (ends) |be| {
        var cells: [initial.len]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const result = f.executeMemory(&.{}, &.{
            .{ .arguments = &.{1}, .result = d },
            .{ .arguments = &.{2}, .result = de },
            .{ .arguments = &.{3}, .result = b },
            .{ .arguments = &.{4}, .result = be },
        }, scratch, 32, &mem, &.{});
        var expected = initial;
        if (d > de or de > initial.len or b > be or be > initial.len) {
            try testing.expectError(error.OutOfBounds, result);
        } else {
            var alias = false;
            for (d..de) |i| for (b..be) |j| {
                if (i == j) alias = true;
            };
            if ((alias and std.mem.eql(u8, builtin, "@memcpy")) or de - d != be - b) {
                try testing.expectError(error.ReachedUnreachable, result);
            } else {
                for (expected[d..de], initial[b..be]) |*out, in| out.* = in;
                try testing.expectEqual(expected[0], try result);
            }
        }
        for (cells, expected) |cell, byte| try testing.expectEqual(byte, cell.value.?);
    };
}

test "wide elements trap on memcpy overlap and move from a snapshot with memmove" {
    try checkWords("@memcpy");
    try checkWords("@memmove");
}

fn checkWords(comptime builtin: []const u8) !void {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\export fn copy(d: usize, b: usize) i32 {
        \\    var a = [_]i32{ -513, 0x10002, 0x12345678, -4 };
    ++ "\n    " ++ builtin ++
        \\(a[d..d + 2], a[b..b + 2]);
        \\    return a[d];
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    const initial = [_]u32{ 0xfffffdff, 0x10002, 0x12345678, 0xfffffffc };
    const starts = [_]usize{ 0, 1, 2, std.math.maxInt(usize) };
    for (starts) |d| for (starts) |b| {
        var cells: [16]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const result = f.executeMemory(&.{ d, b }, &.{}, scratch, 32, &mem, &.{});
        var expected = initial;
        if (d > 2 or b > 2) {
            try testing.expectError(error.Overflow, result);
        } else if (std.mem.eql(u8, builtin, "@memmove") or d + 2 <= b or b + 2 <= d) {
            @memcpy(expected[d..][0..2], initial[b..][0..2]);
            try testing.expectEqual(expected[d], try result);
        } else try testing.expectError(error.ReachedUnreachable, result);
        for (expected, 0..) |word, i| try testing.expectEqual(word, try mem.load(mem.base + 4 * i, 4));
    };
}

test "memmove shifts a literal in both directions at comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn main() u8 {
        \\    comptime {
        \\        var a: [4]u8 = undefined;
        \\        @memmove(&a, "abcd");
        \\        @memmove(a[1..], a[0..3]);
        \\        @memmove(a[0..3], a[1..]);
        \\        if (a[0] != 'a') unreachable;
        \\        if (a[1] != 'b') unreachable;
        \\        if (a[2] != 'c') unreachable;
        \\        if (a[3] != 'c') unreachable;
        \\    }
        \\    return 0;
        \\}
    , "main");
}

test "memcpy reads independent arrays, literals and sentinel bytes in comptime blocks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn main() u8 {
        \\    comptime {
        \\        var a: [4]u8 = undefined;
        \\        var b: [4]u8 = undefined;
        \\        @memcpy(&a, &[_]u8{ 31, 42, 53, 64 });
        \\        @memcpy(&b, &a);
        \\        @memcpy(a[1..], "ab"[0..3]);
        \\        if (a[0] != 31) unreachable;
        \\        if (a[1] != 97) unreachable;
        \\        if (a[2] != 98) unreachable;
        \\        if (a[3] != 0) unreachable;
        \\        if (b[1] != 42) unreachable;
        \\        if (b[3] != 64) unreachable;
        \\    }
        \\    return 0;
        \\}
    , "main");
}

test "bounded copies reject static mismatches and immutable destinations" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() u8 { var a: [2]u8 = undefined; ";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@memmove(&a, \"x\"); return 0; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "const view: []const u8 = &a; @memmove(view, \"ab\"); return 0; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@memcpy(&a, \"x\"); return 0; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@memcpy(&a, &[_]u16{1,2}); return 0; }", "main"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "@memcpy(&a, \"\"[0..2]); return 0; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.begin("export fn main() u8 { const a = [_]u8{1}; @memcpy(a[0..], \"x\"); return a[0]; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "const view: []const u8 = &a; @memcpy(view, \"ab\"); return 0; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "const view = a[0..]; @memcpy(&view, \"ab\"); return 0; }", "main"));
    try testing.expectError(error.ReachedUnreachable, s.begin("export fn main() u8 { comptime { var a = [_]u8{1,2}; @memcpy(&a, &a); } return 0; }", "main"));
}

test "memcpy and memmove use the same loop sizes and scratch for one byte and a million" {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var sizes: [2][3]usize = undefined;
    inline for (.{ "1", "1000000" }, &sizes) |n, *size| {
        var s = Session.init(gpa);
        defer s.deinit();
        try s.begin("export fn main() u8 { var a: [" ++ n ++ "]u8 = undefined; var b: [" ++ n ++ "]u8 = undefined; @memset(&a, 42); @memcpy(&b, &a); @memmove(&a, &b); return a[0]; }", "main");
        const f = (try s.next(arena.allocator())).?.input;
        size.* = .{ f.values.len, f.blocks.len, f.arguments.len };
    }
    try testing.expectEqual(sizes[0], sizes[1]);
}
