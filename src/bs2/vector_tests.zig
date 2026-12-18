const std = @import("std");
const testing = std.testing;

const ir = @import("ir");
const memory = @import("memory");

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "anytype masks preserve endpoints and counts for every 16-lane comparison" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn Index(comptime T: type) type {
        \\    return Lane(@typeInfo(T).vector.len);
        \\}
        \\fn Lane(comptime len: comptime_int) type {
        \\    if (len == 16) return u4;
        \\    return u3;
        \\}
        \\fn Count(comptime T: type) type {
        \\    if (@typeInfo(T).vector.len == 16) return u5;
        \\    return u4;
        \\}
        \\fn tally(mask: anytype) Count(@TypeOf(mask)) {
        \\    const T = Count(@TypeOf(mask));
        \\    const ones: @Vector(16, T) = @splat(1);
        \\    const zeros: @Vector(16, T) = @splat(0);
        \\    return @reduce(.Add, @select(T, mask, ones, zeros));
        \\}
        \\fn first(mask: anytype) ?Index(@TypeOf(mask)) {
        \\    if (!@reduce(.Or, mask)) return null;
        \\    const lanes = @Vector(16, u4){ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 };
        \\    const missing: @Vector(16, u4) = @splat(15);
        \\    return @reduce(.Min, @select(u4, mask, lanes, missing));
        \\}
        \\fn last(mask: anytype) ?Index(@TypeOf(mask)) {
        \\    if (!@reduce(.Or, mask)) return null;
        \\    const lanes = @Vector(16, u4){ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 };
        \\    const missing: @Vector(16, u4) = @splat(0);
        \\    return @reduce(.Max, @select(u4, mask, lanes, missing));
        \\}
        \\fn probe(a: []const u8) u16 {
        \\    const V = @Vector(16, u8);
        \\    const matches = @as(V, a[0..16].*) == @as(V, @splat('x'));
        \\    const lo: u16 = first(matches) orelse 16;
        \\    const hi: u16 = last(matches) orelse 16;
        \\    const count: u16 = tally(matches);
        \\    return count * 1024 + lo * 32 + hi;
        \\}
        \\export fn main() u16 { return probe("..x..........x.."); }
    , "main");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:probe")) continue;
        const f = job.input;
        const scratch = try arena.allocator().alloc(u64, f.values.len);
        const replay = try f.prepareReplay();
        const page = if (tests.native) try mapLeaf(job) else undefined;
        defer if (tests.native) std.posix.munmap(page);
        for (0..65536) |bits| {
            var bytes: [16]u8 = undefined;
            var first: u16 = 16;
            var last: u16 = 16;
            var count: u16 = 0;
            for (&bytes, 0..) |*b, lane| {
                b.* = if (bits & (@as(usize, 1) << @intCast(lane)) == 0) '.' else 'x';
                if (b.* != 'x') continue;
                count += 1;
                if (first == 16) first = @intCast(lane);
                last = @intCast(lane);
            }
            const expected = count * 1024 + first * 32 + last;
            var cells: [48]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const ptr = try mem.input(&bytes, 1);
            try testing.expectEqual(expected, try replay.executeMemory(&.{ ptr, 16 }, &.{}, scratch, 32, &mem, &.{}));
            if (tests.native) {
                const run: *const fn ([*]const u8, usize) callconv(.c) u16 = @ptrCast(page.ptr);
                try testing.expectEqual(expected, run(&bytes, 16));
            }
        }
        return;
    }
    return error.MissingSearch;
}

test "minimum of selected u4 indices distinguishes a final match from no match" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn find(a: []const u8, needle: u8) u8 {
        \\    const V = @Vector(16, u8);
        \\    const mask: @Vector(16, bool) = @as(V, a[0..16].*) == @as(V, @splat(needle));
        \\    if (!@reduce(.Or, mask)) return 16;
        \\    const lanes = @Vector(16, u4){ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 };
        \\    const max: @Vector(16, u4) = @splat(~@as(u4, 0));
        \\    const selected = @select(u4, mask, lanes, max);
        \\    return @reduce(.Min, selected);
        \\}
        \\export fn main() u8 {
        \\    const a = "abcdefghejklemnp";
        \\    if (find(a, 'a') != 0) return 1;
        \\    if (find(a, 'p') != 15) return 2;
        \\    if (find(a, 'x') != 16) return 3;
        \\    return find(a, 'e');
        \\}
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 4, image);
    if (tests.native) try tests.execute(image, .{ .exited = 4 });
}

test "selected byte indices preserve the missing value and choose the first match" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn probe(a: []const u8) u8 {
        \\    const V = @Vector(16, u8);
        \\    const matches = @as(V, a[0..16].*) == @as(V, @splat(1));
        \\    const lanes = @Vector(16, u8){ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 };
        \\    const missing: V = @splat(255);
        \\    return @reduce(.Min, @select(u8, matches, lanes, missing));
        \\}
        \\export fn main() u8 { return probe("abcdefghijklmnop"); }
    , "main");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:probe")) continue;
        const f = job.input;
        const scratch = try arena.allocator().alloc(u64, f.values.len);
        const replay = try f.prepareReplay();
        const page = if (tests.native) try mapLeaf(job) else undefined;
        defer if (tests.native) std.posix.munmap(page);
        for ([_]u16{ 0, 1, 0x8000, 0x8100, 0x8080, 0xaaaa, 0xffff }) |bits| {
            const mask: @Vector(16, bool) = @bitCast(bits);
            var bytes: [16]u8 = undefined;
            for (&bytes, 0..) |*b, lane| b.* = @intCast((bits >> @intCast(lane)) & 1);
            const missing: @Vector(16, u8) = @splat(255);
            const expected = @reduce(.Min, @select(u8, mask, std.simd.iota(u8, 16), missing));
            var cells: [48]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const ptr = try mem.input(&bytes, 1);
            try testing.expectEqual(expected, try replay.executeMemory(&.{ ptr, 16 }, &.{}, scratch, 16, &mem, &.{}));
            if (tests.native) {
                const run: *const fn ([*]const u8, usize) callconv(.c) u8 = @ptrCast(page.ptr);
                try testing.expectEqual(expected, run(&bytes, 16));
            }
        }
        return;
    }
    return error.MissingSearch;
}

test "comptime vector stores check each lane and invalidate a previous mask scan" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn lanes(comptime T: type, comptime len: usize) @Vector(len, T) {
        \\    comptime {
        \\        var a: [len]T = undefined;
        \\        for (&a, 0..) |*v, i| v.* = @as(T, @intCast(
    ;
    const suffix =
        \\        ));
        \\        return @as(@Vector(len, T), a);
        \\    }
        \\}
        \\export fn main() u8 {
        \\    const v: @Vector(8, u8) = @splat(42);
        \\    const empty: @Vector(8, u3) = @splat(7);
        \\    return @reduce(.Min, @select(u3, v == v, lanes(u3, 8), empty));
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "i" ++ suffix, "main", 0);
    try testing.expectError(error.UnsupportedVectorValue, s.begin(prefix ++ "7 - i" ++ suffix, "main"));
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "i + 1" ++ suffix, "main"));
}

test "index reductions require ascending indices and a noncompeting broadcast" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn main() u8 {
        \\    const v: @Vector(16, u8) = @splat(1);
        \\    const lanes = @Vector(16, u8){ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13,
    ;
    const suffix = "); return @reduce(.Min, @select(u8, v == v, lanes, missing)); }";
    try testing.expectError(error.UnsupportedVectorValue, s.begin(prefix ++ "15, 14 }; const missing: @Vector(16, u8) = @splat(255" ++ suffix, "main"));
    try testing.expectError(error.UnsupportedVectorValue, s.begin(prefix ++ "14, 15 }; const missing: @Vector(16, u8) = @splat(14" ++ suffix, "main"));
    try testing.expectError(error.UnsupportedVectorValue, s.begin(prefix ++ "14, 15 }; const missing: @Vector(16, u8) = @splat(1); return @reduce(.Max, @select(u8, v == v, lanes, missing)); }", "main"));
}

test "inline local methods compare byte snapshots and splats in lane order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn width() ?comptime_int { return 8; }
        \\export fn main() u8 {
        \\    const Block = if (width()) |n| struct {
        \\        pub const size = n;
        \\        pub const Bytes = @Vector(size, u8);
        \\        pub inline fn differences(a: Bytes, b: Bytes) u8 {
        \\            return @bitCast(a != b);
        \\        }
        \\    } else struct {};
        \\    const data = "aabaaaabaz";
        \\    const left: Block.Bytes = @bitCast(data[0..8].*);
        \\    const right: Block.Bytes = @bitCast(data[1..9].*);
        \\    const fill: Block.Bytes = @splat('a');
        \\    if (Block.differences(left, right) != 0b11000110) return 1;
        \\    if (Block.differences(fill, left) != 0b10000100) return 2;
    ;
    try tests.checkSource(&s, prefix ++ "return Block.differences(right, right); }", "main", 0);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const wide: @Vector(16, u8) = @splat(0); return Block.differences(left, wide); }", "main"));
}

test "widened lanes keep unsigned snapshots across a generic call and an aliasing write" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn hold(comptime T: type, x: T) T { return x; }
        \\fn widen(comptime start: usize, dst: []u16, src: []u8) void {
        \\    const bytes: @Vector(8, u8) = src[0..8].*;
        \\    const words = hold(@Vector(8, u16), bytes);
        \\    src[1] = 0;
        \\    dst[start..][0..8].* = words;
        \\}
        \\export fn main() u8 {
        \\    var src = [_]u8{ 0, 255, 2, 3, 4, 5, 6, 128 };
        \\    var dst: [10]u16 = undefined;
        \\    dst[0] = 11;
        \\    dst[9] = 13;
        \\    widen(1, &dst, &src);
        \\    if (dst[2] != 255 or dst[8] != 128) return 1;
        \\    return @intCast(dst[0] + dst[9] + dst[7]);
        \\}
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 30, image);
    if (tests.native) try tests.execute(image, .{ .exited = 30 });
}

test "byte vector and preserves separate snapshots and both ends of the mask" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn probe(a: []const u8, mask: u8) u8 {
        \\    const V = @Vector(8, u8);
        \\    const left: V = a[0..8].*;
        \\    const right: V = a[8..16].*;
        \\    const keep: V = @splat(mask);
        \\    const both = left & right;
        \\    const matches = keep & both == keep;
        \\    return @bitCast(matches);
        \\}
        \\export fn main() u8 { return probe("CAACCDBGGGCCAAAC", 3); }
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 0x89, image);
    if (tests.native) try tests.execute(image, .{ .exited = 0x89 });
}

test "vector loads snapshot before aliasing calls and subsequent writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const V = @Vector(16, u8);
        \\fn mutate(a: []u8) usize { a[1] = 0; return 1; }
        \\fn check(a: []u8) u8 {
        \\    const S = struct { pub const Chunk = @Vector(16, u8); };
        \\    const saved = a[1..17].*;
        \\    const chunk: S.Chunk = @bitCast(a[1..17].*);
        \\    const before: V = a[1..17].*;
        \\    const after = @as(V, a[mutate(a)..][0..16].*);
        \\    const copy: @Vector(16, u8) = @bitCast(saved);
        \\    if (!@reduce(.And, chunk == before)) return 6;
        \\    if (!@reduce(.And, copy == before)) return 7;
        \\    if (@reduce(.And, before == after)) return 1;
        \\    if (!@reduce(.Or, before == after)) return 2;
        \\    @memset(a, 0);
        \\    const zero: @Vector(16, u8) = a[0..16].*;
        \\    if (@reduce(.Or, before == zero)) return 3;
        \\    if (!@reduce(.Or, after == zero)) return 4;
        \\    const same = @reduce(.And, zero == @as(V, a[1..17].*));
        \\    if (!same) return 5;
        \\    return 42;
        \\}
        \\export fn main() u8 {
        \\    var a = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 255 };
        \\    return check(&a);
        \\}
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "a runtime byte search keeps one mask across an aliasing call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const V = @Vector(16, u8);
        \\fn wipe(a: []u8) void { @memset(a, 0); }
        \\fn search(a: []u8, needle: u8) u8 {
        \\    const chunk: V = a[1..17].*;
        \\    const wanted: V = @splat(needle);
        \\    const matches: @Vector(16, bool) = chunk == wanted;
        \\    wipe(a);
        \\    if (!@reduce(.Or, matches)) return 1;
        \\    if (@reduce(.And, matches)) return 2;
        \\    const bits: u16 = @bitCast(matches);
        \\    if (bits != 0x8024) return 3;
        \\    if (@reduce(.Or, @as(V, @splat(needle)) == @as(V, a[1..17].*))) return 4;
        \\    return 42;
        \\}
        \\export fn main() u8 {
        \\    var a = [_]u8{ 255, 1, 2, 255, 4, 5, 255, 7, 8, 9, 10, 11, 12, 13, 14, 15, 255 };
        \\    return search(&a, 255);
        \\}
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "bounded search returns the first matching lane or scans the remaining bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn find(a: []const u8, needle: u8) usize {
        \\    const V = @Vector(16, u8);
        \\    const wanted: V = @splat(needle);
        \\    var i: usize = 0;
        \\    while (i + 16 <= a.len) : (i += 16) {
        \\        const matches = @as(V, a[i..][0..16].*) == wanted;
        \\        if (@reduce(.Or, matches)) {
        \\            const bits: u16 = @bitCast(matches);
        \\            return i + @ctz(bits);
        \\        }
        \\    }
        \\    while (i < a.len) : (i += 1) {
        \\        if (a[i] == needle) return i;
        \\    }
        \\    return a.len;
        \\}
        \\export fn main() u8 {
        \\    const a = "abcdefghijklmnopqrstuuvwxabcdefgxyz";
        \\    if (find("", 'x') != 0) return 1;
        \\    if (find(a, 'a') != 0) return 2;
        \\    if (find(a, 'p') != 15) return 3;
        \\    if (find(a, 'u') != 20) return 4;
        \\    if (find(a, 'z') != 34) return 5;
        \\    if (find("hi", '!') != 2) return 6;
        \\    return 42;
        \\}
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "a scoped mask exit reads the updated padded accumulator before the back edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn scan(a: []const u8, needle: u8) u21 {
        \\    const V = @Vector(16, u8);
        \\    const wanted: V = @splat(needle);
        \\    var i: usize = 0;
        \\    var x: u21 = 0x100001;
        \\    while (i + 16 <= a.len) : (i += 16) {
        \\        const matches = @as(V, a[i..][0..16].*) == wanted;
        \\        x <<= 1;
        \\        if (@reduce(.Or, matches)) {
        \\            const bits: u16 = @bitCast(matches);
        \\            const lane = @ctz(bits);
        \\            return x + lane;
        \\        }
        \\        x += 16;
        \\    }
        \\    return x;
        \\}
        \\export fn main() u8 {
        \\    const a = "abcdefghijklmnop0123456789abcdef";
        \\    if (scan(a, 'p') != 17) return 1;
        \\    if (scan(a, 0) != 52) return 2;
        \\    return @intCast(scan(a, '6'));
        \\}
    , "main", 42);
}

test "byte search packs lane zero first and shares one comparison for all three uses" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn probe(a: []const u8, needle: u8) u32 {
        \\    const V = @Vector(16, u8);
        \\    const matches = @as(V, a[0..16].*) == @as(V, @splat(needle));
        \\    const bits: u16 = @bitCast(matches);
        \\    var result: u32 = bits;
        \\    if (@reduce(.Or, matches)) result += 65536;
        \\    if (@reduce(.And, matches)) result += 131072;
        \\    return result;
        \\}
        \\export fn main() u32 { return probe("abcdefghijklmnop", 0); }
    , "main");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:probe")) continue;
        const f = job.input;
        var comparisons: usize = 0;
        for (f.values) |v| switch (v.kind) {
            .eq_bytes => comparisons += 1,
            .load => return error.ScalarizedVector,
            else => {},
        };
        try testing.expectEqual(1, comparisons);
        const scratch = try arena.allocator().alloc(u64, f.values.len);
        const replay = try f.prepareReplay();
        for (0..256) |n| {
            const needle: u8 = @intCast(n);
            for (0..18) |lane| {
                var bytes: [16]u8 = @splat(if (lane == 17) needle else needle ^ 1);
                if (lane < 16) bytes[lane] = needle;
                var cells: [48]memory.Cell = undefined;
                var mem = memory.Memory.init(&cells);
                const ptr = try mem.input(&bytes, 1);
                const expected: u32 = switch (lane) {
                    16 => 0,
                    17 => 0x3ffff,
                    else => 0x10000 | (@as(u32, 1) << @intCast(lane)),
                };
                try testing.expectEqual(expected, try replay.executeMemory(&.{ ptr, 16, needle }, &.{}, scratch, 16, &mem, &.{}));
            }
        }
        return;
    }
    return error.MissingSearch;
}

test "eight-byte snapshots preserve every lane mask across writes at a page boundary" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn probe(a: []u8, needle: u8) u32 {
        \\    const V = @Vector(8, u8);
        \\    const before: V = a[0..8].*;
        \\    a[0] = needle;
        \\    const matches: @Vector(8, bool) = before == @as(V, @splat(needle));
        \\    const bits: u8 = @bitCast(matches);
        \\    const lanes = @Vector(8, u3){ 0, 1, 2, 3, 4, 5, 6, 7 };
        \\    const max: @Vector(8, u3) = @splat(7);
        \\    const first: u32 = @reduce(.Min, @select(u3, matches, lanes, max));
        \\    const ones: @Vector(8, u4) = @splat(1);
        \\    const zeros: @Vector(8, u4) = @splat(0);
        \\    const count: u32 = @reduce(.Add, @select(u4, matches, ones, zeros));
        \\    var result: u32 = count * 8192 + first * 1024 + bits;
        \\    if (@reduce(.Or, matches)) result += 256;
        \\    if (@reduce(.And, matches)) result += 512;
        \\    return result;
        \\}
        \\export fn main() u32 {
        \\    var a = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7 };
        \\    return probe(&a, 0);
        \\}
    , "main");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:probe")) continue;
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const page_size = std.heap.pageSize();
        const pages = if (tests.native) try std.posix.mmap(null, 2 * page_size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0) else undefined;
        defer if (tests.native) std.posix.munmap(pages);
        if (tests.native) try std.process.protectMemory(@alignCast(pages[page_size..]), .{});
        const code = if (tests.native) try mapLeaf(job) else undefined;
        defer if (tests.native) std.posix.munmap(code);
        const replay = try job.input.prepareReplay();
        for (0..256) |mask| {
            const needle: u8 = @intCast(255 - mask);
            const flags: u32 = if (mask == 0) 0 else if (mask == 255) 0x3ff else @intCast(256 + mask);
            const first: u32 = @min(7, @ctz(mask));
            var count: u32 = 0;
            var cells: [32]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const ptr = try mem.alloc(8, 8);
            for (0..8) |lane| {
                const byte = if (mask & (@as(usize, 1) << @intCast(lane)) != 0) needle else needle ^ 1;
                if (byte == needle) count += 1;
                try mem.store(ptr + lane, 1, byte);
                if (tests.native) pages[page_size - 8 + lane] = byte;
            }
            const expected = count * 8192 + first * 1024 + flags;
            try testing.expectEqual(expected, try replay.executeMemory(&.{ ptr, 8, needle }, &.{}, scratch, 16, &mem, &.{}));
            try testing.expectEqual(needle, try mem.load(ptr, 1));
            if (tests.native) {
                const run: *const fn ([*]u8, usize, u8) callconv(.c) u32 = @ptrCast(code.ptr);
                try testing.expectEqual(expected, run(pages.ptr + page_size - 8, 8, needle));
                try testing.expectEqual(needle, pages[page_size - 8]);
            }
        }
        return;
    }
    return error.MissingSearch;
}

test "reductions check each unaligned range before evaluating the next operand" {
    const bytes = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 15, 255 };
    const starts = [_]u64{ 0, 1, 2, 3, 18, 19, std.math.maxInt(u64) };
    inline for (.{ ir.Reduce.And, ir.Reduce.Or }) |op| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try s.begin(
            \\extern fn offset(id: u8) usize;
            \\export fn main() u8 {
            \\    const V = @Vector(16, u8);
            \\    const a = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 15, 255 };
        ++ "return @intFromBool(@reduce(." ++ @tagName(op) ++ ", @as(V, a[offset(1)..][0..16].*) == @as(V, a[offset(2)..][0..16].*))); }", "main");
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const f = (try s.next(arena.allocator())).?.input;
        const scratch = try arena.allocator().alloc(u64, f.values.len);
        var reductions: usize = 0;
        var snapshots: usize = 0;
        for (f.values) |v| switch (v.kind) {
            .reduce_mask => reductions += 1,
            .snapshot_bytes => snapshots += 1,
            .load => return error.ScalarizedVector,
            else => {},
        };
        try testing.expectEqual(1, reductions);
        try testing.expectEqual(2, snapshots);
        for (starts) |a| for (starts) |b| {
            var cells: [96]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const calls = [_]ir.Call{
                .{ .arguments = &.{1}, .result = a },
                .{ .arguments = &.{2}, .result = b },
            };
            const result = f.executeMemory(&.{}, if (a > 2) calls[0..1] else &calls, scratch, 16, &mem, &.{});
            if (a > 2 or b > 2) {
                const bad = if (a > 2) a else b;
                try testing.expectError(if (bad == std.math.maxInt(u64)) error.Overflow else error.OutOfBounds, result);
                continue;
            }
            var matches: usize = 0;
            for (0..16) |lane| matches += @intFromBool(bytes[a + lane] == bytes[b + lane]);
            try testing.expectEqual(@intFromBool(if (op == .And) matches == 16 else matches != 0), try result);
        };
    }
}

test "generic fixed array borrows feed vector comparisons at runtime offsets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn equal(comptime n: usize, p: *const [n]u8, q: *const [n]u8) bool {
        \\    const V = @Vector(16, u8);
        \\    return @reduce(.And, @as(V, p.*) == @as(V, q.*));
        \\}
        \\fn probe(a: []const u8, i: usize) u8 {
        \\    const view = a[i..][0..16];
        \\    if (!equal(16, view, a[2..18])) return 1;
        \\    if (equal(16, view, a[1..17])) return 2;
        \\    return 42;
        \\}
        \\export fn main() u8 { return probe("xxabcdefghijklmnop", 2); }
    , "main", 42);
}

test "a vector reduction cannot read adjacent storage or reinterpret other lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn main() u8 { const a = \"abcdefghijklmnop\"; const v: ";
    const suffix = "; return @intFromBool(@reduce(.Or, v == v)); }";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@Vector(16, u8) = a[0..15].*" ++ suffix, "main"));
    try testing.expectError(error.InvalidBitCast, s.begin(prefix ++ "@Vector(16, u8) = @bitCast(a[0..15].*)" ++ suffix, "main"));
    try testing.expectError(error.InvalidBitCast, s.begin(prefix ++ "@Vector(8, u8) = @bitCast(a[0..16].*)" ++ suffix, "main"));
    try testing.expectError(error.UnsupportedVectorValue, s.begin(prefix ++ "@Vector(16, i8) = a[0..16].*" ++ suffix, "main"));
    const mask = "export fn main() u8 { const v: @Vector(16, u8) = @splat(1); const matches = v == v; ";
    try testing.expectError(error.InvalidBitCast, s.begin(mask ++ "return @bitCast(matches); }", "main"));
    try testing.expectError(error.UnsupportedCondition, s.begin(mask ++ "if (matches) return 1; return 0; }", "main"));
    try testing.expectError(error.UnsupportedVectorValue, s.begin("export fn main() u8 { const v: @Vector(4, u8) = @splat(1)" ++ suffix, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@Vector(8, u8) = a[0..7].*" ++ suffix, "main"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn main() u8 { const v: @Vector(8, u8) = @splat(1); return @intFromBool(@reduce(.Or, v == @as(@Vector(16, u8), @splat(1)))); }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(mask ++ "return @bitCast(@as(@Vector(8, bool), matches)); }", "main"));
}
