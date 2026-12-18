const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const gpa = testing.allocator;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "factory tables follow record captures and initializer edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const start =
        \\fn Params(comptime T: type) type { return struct { poly: T, reverse: bool }; }
        \\fn Code(comptime T: type, comptime cfg: Params(T)) type {
        \\    return struct {
        \\        const Lane = if (@bitSizeOf(T) < 8) u8 else T;
        \\        fn orient(x: Lane) Lane {
        \\            if (cfg.reverse) return @bitReverse(x) else return x;
        \\        }
        \\        const words = make: {
        \\            @setEvalBranchQuota(
    ;
    const loop =
        \\);
        \\            const divisor = orient(cfg.poly);
        \\            var data: [256]Lane = undefined;
        \\            for (&data, 0..) |*ptr, byte| {
        \\                var v: Lane = byte;
        \\                if (cfg.reverse) {
        \\                    var n: usize = 0;
        \\                    while (n < 8) : (n += 1) { v = (v >> 1) ^ (divisor * (v & 1)); }
        \\                } else {
        \\                    v <<= @bitSizeOf(Lane) - 8;
        \\                    var n: usize = 0;
        \\                    while (n < 8) : (n += 1) { v = (v << 1) ^ (divisor * (v >> (@bitSizeOf(Lane) - 1))); }
        \\                }
        \\                ptr.* = v
    ;
    const prefix = start ++ "2500" ++ loop;
    const suffix =
        \\;
        \\            }
        \\            break :make data;
        \\        };
        \\        inline fn get(index: Lane) Lane { const i: u8 = @truncate(index); return words[i]; }
        \\    };
        \\}
        \\export fn main() u8 { return @truncate(C.get(393)); }
    ;
    const a = "const C = Code(u32, .{ .poly = 0x04c11db7, .reverse = true });";
    const b = "const C = Code(u32, .{ .poly = 0x1edc6f41, .reverse = true });";
    const c = "const C = Code(u32, .{ .poly = 0x1edc6f41, .reverse = false });";
    for ([_]struct { [:0]const u8, u32, bool, u32 }{
        .{ prefix ++ suffix ++ a, 0x04c11db7, true, 0 },
        .{ prefix ++ suffix ++ b, 0x1edc6f41, true, 0 },
        .{ prefix ++ suffix ++ c, 0x1edc6f41, false, 0 },
        .{ prefix ++ " ^ 73" ++ suffix ++ c, 0x1edc6f41, false, 73 },
    }) |edit| {
        const source, const poly, const reverse, const mask = edit;
        const image = try s.compile(source, "main");
        defer gpa.free(image);
        try tests.compareFresh(gpa, source, "main", image);
        const data = s.committed.?.data.values();
        try testing.expectEqual(1, data.len);
        try testing.expectEqual(1024, data[0].bytes.len);
        // Long division in 40 bits, with no truncation during reduction.
        const divisor = (@as(u64, 1) << 32) | poly;
        for (0..256) |index| {
            const byte: u8 = @intCast(index);
            var dividend = @as(u64, if (reverse) @bitReverse(byte) else byte) << 32;
            var bit: u6 = 8;
            while (bit != 0) {
                bit -= 1;
                if (dividend >> (32 + bit) != 0) dividend ^= divisor << bit;
            }
            const remainder: u32 = @intCast(dividend);
            const expected = (if (reverse) @bitReverse(remainder) else remainder) ^ mask;
            try testing.expectEqual(expected, std.mem.readInt(u32, data[0].bytes[index * 4 ..][0..4], .little));
            if (tests.native and index == 137) try tests.execute(image, .{ .exited = @truncate(expected) });
        }
    }
    try testing.expectError(error.BranchQuotaExceeded, s.compile(start ++ "2303" ++ loop ++ suffix ++ c, "main"));
    try testing.expectEqual(2303, s.diagnostic.?.reason.branch_quota);
}

test "factory tables distinguish simultaneous scalar captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Make(comptime T: type, comptime seed: T, comptime flip: bool) type {
        \\    return struct {
        \\        const table = fill: {
        \\            var a: [7]T = undefined;
        \\            for (&a, 0..) |*p, i| {
        \\                var n: T = i;
        \\                if (flip) { n ^= seed; } else { n += seed; }
        \\                p.* = n;
        \\            }
        \\            break :fill a;
        \\        };
        \\        fn get(i: u8) T { return table[i]; }
        \\    };
        \\}
        \\const X = Make(u8, 7, true);
        \\const Y = Make(u8, 7, false);
        \\export fn main() u8 { return X.get(3) + Y.get(5); }
    ;
    try tests.checkSource(&s, source, "main", 16);
}

test "array initialization publishes one complete table and charges each back edge once" {
    var s = Session.init(gpa);
    defer s.deinit();
    const begin = "const lookup = blk: { @setEvalBranchQuota(";
    const loop =
        \\);
        \\    var table: [256]u32 = undefined;
        \\    for (&table, 0..) |*e, i| {
        \\        var crc: u32 = i;
        \\        var j: usize = 0;
        \\        while (j < 8) : (j += 1) {
        \\            crc = (crc >> 1) ^ ((crc & 1) * poly);
        \\        }
        \\        e.* = crc;
    ;
    const end =
        \\    }
        \\    break :blk table;
        \\};
        \\export fn main() u8 { return @truncate(lookup[137] ^ lookup[255]); }
    ;
    const first = "const poly = 0xedb88320;";
    const second = "const poly = 0x82f63b78;";
    for ([_]struct { [:0]const u8, u32 }{
        .{ first ++ begin ++ "2304" ++ loop ++ end, 0x04c11db7 },
        .{ second ++ begin ++ "2304" ++ loop ++ end, 0x1edc6f41 },
    }) |edit| {
        // Divide the reversed input polynomial MSB first, then reflect the remainder.
        var expected: [256]u32 = undefined;
        for (&expected, 0..) |*word, index| {
            var n: u32 = @bitReverse(@as(u32, @intCast(index)));
            for (0..8) |_| n = (n << 1) ^ (if (n >> 31 != 0) edit[1] else 0);
            word.* = @bitReverse(n);
        }
        const image = try s.compile(edit[0], "main");
        defer gpa.free(image);
        try tests.compareFresh(gpa, edit[0], "main", image);
        if (tests.native) try tests.execute(image, .{ .exited = @truncate(expected[137] ^ expected[255]) });

        try testing.expectError(error.ReachedUnreachable, s.compile(first ++ begin ++ "2500" ++ loop ++ "if (i == 137) unreachable;" ++ end, "main"));
        try testing.expectError(error.BranchQuotaExceeded, s.compile(first ++ begin ++ "2303" ++ loop ++ end, "main"));
        try testing.expectEqual(2303, s.diagnostic.?.reason.branch_quota);
        // Neither failed attempt may replace or mutate the last good table.
        const data = s.committed.?.data.values();
        try testing.expectEqual(1, data.len);
        try testing.expectEqual(.rodata, data[0].kind);
        try testing.expectEqual(1024, data[0].bytes.len);
        for (expected, 0..) |word, i| try testing.expectEqual(word, std.mem.readInt(u32, data[0].bytes[i * 4 ..][0..4], .little));
    }
}

test "array block snapshots before cleanup and rejects missing storage bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const use = "export fn main() u16 { return items[5]; }";
    const start = "const items = make: { var a: [7]u16 = undefined; for (&a, 0..) |*x, i| { ";
    const end = "x.* = @intCast(i * i * 301 + 17); } defer a[5] = 0; break :make a; };" ++ use;
    try tests.checkSource(&s, "const items = [_]u16{ 1, 2, 3, 4, 5, 6, 7 };" ++ use, "main", 6);
    try testing.expectError(error.Uninitialized, s.begin(start ++ "if (i != 3) " ++ end, "main"));
    try tests.checkSource(&s, start ++ end, "main", 7542);
    try testing.expectEqual(0, s.committed.?.reused);
}

test "comptime byte concatenation checks every initializer and retains interior zeros" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn main() u8 {
        \\    const table = comptime t: {
        \\        const a: [3]u8 = @splat(7);
        \\        const b: [2]u8 = .{ 0,
    ;
    const suffix =
        \\        };
        \\        break :t a ++ b;
        \\    };
        \\    return table[2] + table[3] + table[4];
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "11" ++ suffix, "main", 18);
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "256" ++ suffix, "main"));
    try tests.checkSource(&s, prefix ++ "31" ++ suffix, "main", 38);
}

test "scalar declaration saves a labeled break before cleanup and binds the switch operand" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const answer = switch (out: { var n = ";
    const suffix = "; defer n = 91; break :out n; }) { else => |v| v + 10 };" ++
        "export fn start() u8 { return answer; }";
    try tests.checkSource(&s, prefix ++ "0" ++ suffix, "start", 10);
    try tests.checkSource(&s, prefix ++ "-7" ++ suffix, "start", 3);
    try testing.expectError(error.ComptimeError, s.begin(prefix ++ "-7" ++ suffix ++
        "comptime { if (answer != 4) @compileError(\"wrong result\"); }", "start"));
    try tests.checkSource(&s, prefix ++ "23" ++ suffix, "start", 33);
    try tests.checkSource(&s, "const a: u8 = b: { var x: u8 = 6; defer x = 8; x += 3; break :b x; };" ++
        "export fn start() u8 { return a; }", "start", 9);
    try tests.checkSource(&s, "fn check(n: u8) void { if (n != 7) unreachable; }" ++
        "const a: u8 = switch (b: { var n = 4; defer check(n); defer n = 7; break :b n; }) { else => |v| v };" ++
        "comptime { if (a != 4) @compileError(\"wrong result\"); } export fn start() u8 { return a; }", "start", 4);
    try testing.expectError(error.ReachedUnreachable, s.begin("fn fail() void { unreachable; }" ++
        "const a = b: { defer fail(); break :b 5; }; export fn start() u8 { return a; }", "start"));
}

test "a scalar edit introducing deferred work cannot replay the old declaration reads" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const n: u8 = 11;
        \\    if (lib.scale != 1.25) unreachable;
        \\    return lib.a + n;
        \\}
    };
    const block = "pub const scale: f32 = out: { break :out 1.25; };" ++
        "pub const a: u8 = out: { var n = seed; defer n = 92; break :out n; };";
    for ([_]struct { [:0]const u8, u8 }{
        .{ "pub const scale: f32 = 1.25; pub const a: u8 = 4;", 15 },
        .{ block ++ "const seed = 4;", 15 },
        .{ block ++ "const seed = 7;", 18 },
    }) |edit| {
        try tests.checkFiles(&s, &.{ root, .{ .path = "lib.zig", .bytes = edit[0] } }, "start", edit[1]);
        try testing.expectEqual(0, s.committed.?.reused);
    }
}

test "comptime slice assignment updates only the selected elements" {
    const source =
        \\fn check(ok: bool) void { @disableInstrumentation(); if (!ok) unreachable; }
        \\comptime {
        \\    var dst: [4]u16 = .{ 77, 88, 99, 111 };
        \\    var src = [2]u16{ 321, 456 };
        \\    _ = .{ &dst, &src };
        \\    dst[1..3].* = src;
        \\    check(dst[0] == 77);
        \\    check(dst[1] == 321);
        \\    check(dst[2] == 456);
        \\    check(dst[3] == 111);
        \\    dst[2..].* = dst[1..3].*;
        \\    check(dst[2] == 321);
        \\    check(dst[3] == 456);
        \\}
        \\export fn start() u8 { return 1; }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(source, "start");
    defer gpa.free(image);
}

test "comptime tuple discards preserve effects and slice assignment checks array length" {
    const prefix =
        \\fn fail() u8 { unreachable; }
        \\fn check(ok: bool) void { @disableInstrumentation(); if (!ok) unreachable; }
        \\export fn start() u8 { return 1; }
        \\comptime {
        \\    var dst = [3]u8{ 1, 2, 3 };
        \\    var src = [2]u8{ 4, 5 };
        \\
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.ReachedUnreachable, s.begin(prefix ++ "_ = .{ &dst, fail(), &src }; }", "start"));
    try testing.expectError(error.ReachedUnreachable, s.begin(prefix ++ "_ = .{ &dst, &src }; dst[0..2].* = src; check(dst[1] == 2); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "_ = .{ &dst, &src }; dst[0..1].* = src; }", "start"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "_ = .{ &dst, &src }; dst[2..4].* = src; }", "start"));
}

test "compileError in an imported guard depends on whether the argument is comptime" {
    const lib =
        \\pub fn pick(x: u8) u8 {
        \\    if (x == 1) @compileError("bad\x21");
        \\    return 7;
        \\}
    ;
    const skipped = "export fn start() u8 { return comptime @import(\"lib.zig\").pick(0); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = skipped },
        .{ .path = "lib.zig", .bytes = lib },
    };
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compileFiles(&files, "start"));
    for ([_][:0]const u8{
        "export fn start() u8 { return comptime @import(\"lib.zig\").pick(1); }",
        "export fn start() u8 { return @import(\"lib.zig\").pick(0); }",
    }) |source| {
        files[0].bytes = source;
        try testing.expectError(error.ComptimeError, s.beginFiles(&files, "start"));
        const d = s.diagnostic.?;
        var buf: [100]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        try d.write(&w);
        try testing.expectEqualStrings("lib.zig:2:17: error: bad!\n", w.buffered());
        try testing.expectEqualStrings("@compileError(\"bad\\x21\")", lib[d.span.start..d.span.end]);
    }
    files[0].bytes = skipped;
    gpa.free(try s.compileFiles(&files, "start"));
    try testing.expectEqual(null, s.diagnostic);
}

test "only the interpreter knows which compileError follows a nested call" {
    const source =
        \\fn flag() u8 { return 1; }
        \\fn pick() u8 {
        \\    if (flag() == 0) @compileError("first");
        \\    const n = if (flag() < 4) 7 else @compileError("local");
        \\    if (flag() == 2 and @compileError("rhs")) unreachable;
        \\    return if (flag() == 1) n else @compileError("second");
        \\}
        \\export fn start() u8 { return comptime pick(); }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compile(source, "start"));
    var edited = source.*;
    for ("0423", [_][]const u8{ "first", "local", "rhs", "second" }, 3..) |value, message, line| {
        edited[std.mem.findScalar(u8, source, '1').?] = value;
        try testing.expectError(error.ComptimeError, s.compile(&edited, "start"));
        try testing.expectEqualStrings(message, s.diagnostic.?.reason.lowering);
        try testing.expectEqual(line, s.diagnostic.?.location.line);
    }
}

test "compileError is demanded in function bodies and selected expression arms" {
    var s = Session.init(gpa);
    defer s.deinit();
    const cold = "fn cold() u8 { @compileError(\"unused\"); }\n";
    gpa.free(try s.compile(cold ++ "export fn start() u8 { return if (true) 7 else @compileError(\"dead\"); }", "start"));
    gpa.free(try s.compile("export fn start() u8 { return switch (@as(u8, 0)) { 1 => @compileError(\"dead\"), else => 7 }; }", "start"));
    inline for (.{
        "@compileError(\"stop\");",
        "comptime @compileError(\"stop\");",
        "return comptime @compileError(\"stop\");",
        "return switch (@as(u8, 1)) { 1 => @compileError(\"stop\"), else => 7 };",
        "return switch (@typeInfo(u8)) { .int => @compileError(\"stop\"), else => 7 };",
        "return if (false) 7 else @compileError(\"stop\");",
        "const x = if (true) @compileError(\"stop\") else 7; return x;",
        "if (true and @compileError(\"stop\")) return 1; return 2;",
    }) |body| {
        const source = cold ++ "export fn start() u8 { " ++ body ++ " }";
        try testing.expectError(error.ComptimeError, s.compile(source, "start"));
        try testing.expectEqualStrings("stop", s.diagnostic.?.reason.lowering);
    }
}

test "file comptime follows reached namespaces through cycles and failed edits" {
    const root =
        \\const unused = @import("bad.zig");
        \\comptime {}
        \\comptime {
        \\    if (@import("lib.zig").read() != 42) @compileError("wrong answer");
        \\}
        \\export fn main() u8 { return 17; }
        \\test "root" {}
    ;
    const lib = "pub fn read() u8 { return 42; } comptime { _ = @import(\"leaf.zig\"); } test \"library\" {}";
    const leaf = "comptime { _ = @import(\"lib.zig\"); } test \"leaf\" {}";
    var sources = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib },
        .{ .path = "leaf.zig", .bytes = leaf },
        .{ .path = "bad.zig", .bytes = "comptime { @compileError(\"unreached\"); }" },
    };
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compileFiles(&sources, "main");
    defer gpa.free(image);
    try testing.expectEqual(1, s.committed.?.units.count());
    sources[1].bytes = "pub fn read() u8 { return 41; }";
    try testing.expectError(error.ComptimeError, s.beginFiles(&sources, "main"));
    try testing.expectEqualStrings("wrong answer", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(4, s.diagnostic.?.location.line);
    sources[1].bytes = lib;
    sources[2].bytes = "comptime { @compileError(\"reached\"); }";
    try testing.expectError(error.ComptimeError, s.beginFiles(&sources, "main"));
    try testing.expectEqualStrings("leaf.zig", s.diagnostic.?.file);
    try testing.expectEqualStrings("reached", s.diagnostic.?.reason.lowering);
    sources[2].bytes = leaf ++ "\n";
    const recovered = try s.compileFiles(&sources, "main");
    defer gpa.free(recovered);
    try testing.expectEqual(null, s.diagnostic);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectEqualSlices(u8, image, recovered);

    const names = [_][]const u8{ "root.test.root", "lib.test.library", "leaf.test.leaf" };
    for ([_][]const []const u8{ &.{}, &.{"leaf"} }, 0..) |filters, i| {
        var next: ?[]const u8 = try s.requestTests("root.zig", filters);
        while (next) |path| {
            for (sources) |src| {
                if (std.mem.eql(u8, src.path, path)) {
                    next = try s.supply(src.bytes);
                    break;
                }
            } else return error.UnexpectedFile;
        }
        const expected = if (i == 0) &names else names[2..];
        const selected = s.state.building.tests.?;
        try testing.expectEqual(expected.len, selected.len);
        for (expected, selected) |name, t| try testing.expectEqualStrings(name, t.name);
        s.cancel();
    }
}

test "a file comptime block can suspend for a library without registering its tests" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqualStrings("std:std.zig", (try s.supply("comptime { _ = @import(\"std\").lib; } test {}")).?);
    try testing.expectEqualStrings("std:lib.zig", (try s.supply("pub const lib = @import(\"lib.zig\");")).?);
    try testing.expectEqualStrings("std:check.zig", (try s.supply("test {} comptime { _ = @import(\"check.zig\"); }")).?);
    try testing.expectEqual(null, try s.supply("test {}"));
    try testing.expectEqual(1, s.state.building.tests.?.len);
    try testing.expectEqual(1, s.state.building.units.count());
}

test "changing a comptime argument stops demanding a broken transitive body" {
    const taken = "export fn main() u8 { const n = comptime @import(\"helper.zig\").pick(1); return n; }";
    const skipped = "export fn main() u8 { const n = comptime @import(\"helper.zig\").pick(0); return n; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = taken },
        .{ .path = "helper.zig", .bytes = "pub fn pick(x: u8) u8 { return if (x == 0) 17 else @import(\"leaf.zig\").read(); }" },
        .{ .path = "leaf.zig", .bytes = "pub fn read() u8 { return 4; }" },
    };
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compileFiles(&files, "main"));
    files[2].bytes = "pub fn read() u8 { return @import(\"root\").missing(); }";
    try testing.expectError(error.UnknownFunction, s.beginFiles(&files, "main"));
    files[0].bytes = skipped;
    try s.beginFiles(&files, "main");
    try testing.expectEqual(null, s.diagnostic);
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var slots: [8]u64 = undefined;
    try testing.expectEqual(17, try job.input.execute(&.{}, &.{}, &slots, 1));
    try testing.expectEqual(null, try s.next(worker.allocator()));
}

test "an extern reached through a computed branch fails only when executed" {
    const source =
        \\extern fn outside() u8;
        \\fn calculate(x: u8) u8 { return x + 1; }
        \\fn choose(x: u8) u8 { return if (calculate(x) == 42) 17 else outside(); }
        \\
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.ComptimeExtern, s.begin(source ++ "export fn main() u8 { return comptime choose(7); }", "main"));
    try s.begin(source ++ "export fn main() u8 { return comptime choose(41); }", "main");
    try testing.expectEqual(0, s.state.building.units.get("main").?.relocations.len);
}

test "comptime scalar operands prune an invalid expression without sharing the first call's values" {
    const prefix =
        \\fn guarded(x: u8, valid: bool) u8 {
        \\    return if (valid) x + 1 else @import("root").missing();
        \\}
        \\fn twice() u8 { return guarded(17, true) + guarded(23, true); }
        \\
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnknownFunction, s.begin(prefix ++ "export fn main() u8 { return comptime guarded(6, false); }", "main"));
    try testing.expectError(error.UnknownFunction, s.begin(prefix ++ "export fn main() u8 { return twice(); }", "main"));
    try s.begin(prefix ++ "export fn main() u8 { return comptime twice(); }", "main");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var slots: [8]u64 = undefined;
    try testing.expectEqual(42, try job.input.execute(&.{}, &.{}, &slots, 1));
}

test "comptime calls fold the transitive body without emitting its code" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const math = @import("math.zig");
        \\export fn start() u8 {
        \\    const n: u8 = 6;
        \\    const sum = comptime math.sum(n);
        \\    return sum + offset();
        \\}
        \\fn offset() u8 { return 20; }
    };
    const lib: Session.Source = .{ .path = "math.zig", .bytes =
        \\pub fn sum(n: u8) u8 {
        \\    return if (n == 0) @import("base.zig").first() else n + sum(n - 1);
        \\}
    };
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8 }{
        .{ "pub fn first() u8 { return 1; }", 42 },
        .{ "pub fn first() u8 { return 19; }", 60 },
        .{ "pub fn first() u8 { return 0; }", 41 },
    }, 0..) |case, i| {
        const sources = [_]Session.Source{ root, lib, .{ .path = "base.zig", .bytes = case[0] } };
        const image = try s.compileFiles(&sources, "start");
        defer gpa.free(image);
        try testing.expectEqual(2, s.committed.?.units.count());
        try testing.expectEqual(@as(usize, @intFromBool(i != 0)), s.committed.?.reused);
        const calls = s.committed.?.units.get("start").?.relocations;
        try testing.expectEqual(1, calls.len);
        try testing.expectEqualStrings("root.zig:offset", calls[0].target);
        var clean = Session.init(gpa);
        defer clean.deinit();
        try clean.beginFiles(&sources, "start");
        var worker = std.heap.ArenaAllocator.init(gpa);
        defer worker.deinit();
        while (try clean.next(worker.allocator())) |job| {
            if (std.mem.eql(u8, clean.state.building.units.keys()[job.ticket.index], "start")) {
                var scratch: [16]u64 = undefined;
                try testing.expectEqual(case[1], try job.input.execute(&.{}, &.{.{ .arguments = &.{}, .result = 20 }}, &scratch, 2));
            }
            try testing.expect(try clean.accept(try job.run()));
        }
        const fresh = try clean.finish();
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
        if (i == 0 and tests.native) try tests.execute(image, .{ .exited = case[1] });
    }
}

test "comptime try unwraps now and try comptime propagates from the test" {
    const helpers =
        \\fn good() !void {}
        \\fn fail() !void { return error.Failure; }
        \\fn skip() !void { return error.SkipZigTest; }
        \\fn nothing() void {}
        \\
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ComptimeError, s.supply(helpers ++ "test { comptime try fail(); }"));
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(helpers ++
        \\test "pass" {
        \\    const S = struct { fn run() !void { try good(); } };
        \\    try comptime S.run();
        \\    comptime try good();
        \\    comptime nothing();
        \\}
        \\test "fail" { try comptime fail(); }
        \\test "skip" { try comptime skip(); }
    ));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    try testing.expectEqual(3, s.committed.?.units.count());
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x01\x02");
}

test "statement blocks run on the temporary graph in functions and tests" {
    const helpers =
        \\fn twice(x: u8) u8 { return x * 2; }
        \\fn check(x: u8) !void { if (x != 42) return error.Bad; }
        \\fn touch(x: u8) void { if (x != 40) unreachable; }
        \\
    ;
    const block =
        \\    const seed: u8 = 20;
        \\    comptime {
        \\        const x = twice(seed);
        \\        touch(x);
        \\        var y: u8 = x;
        \\        y += 2;
        \\        var z = twice(seed);
        \\        z += 2;
        \\        const ok = y == z;
        \\        if (!ok) @compileError("wrong sum");
        \\        if (x == y) unreachable;
        \\        try check(y);
        \\    }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(helpers ++ "export fn start() u8 {" ++ block ++ " return 17; }", "start");
    defer gpa.free(image);
    try testing.expectEqual(1, s.committed.?.units.count());
    try testing.expectEqual(0, s.committed.?.units.get("start").?.relocations.len);
    if (tests.native) try tests.execute(image, .{ .exited = 17 });
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(helpers ++ "test {" ++ block ++ "}"));
    try s.generate();
    const suite = try s.finish();
    defer gpa.free(suite);
    try testing.expectEqual(1, s.committed.?.units.count());
    if (tests.native) try tests.executeOutput(suite, .{ .exited = 0 }, "\x00");
}

test "comptime record assignment reads the old fields before replacing the value" {
    const prefix =
        \\fn check(ok: bool) void {
        \\    @disableInstrumentation();
        \\    if (!ok) unreachable;
        \\}
        \\comptime {
        \\    const Pair = struct { x: comptime_int, y: comptime_int };
        \\    var pair: Pair = undefined;
        \\    pair = Pair{ .y = 17, .x = 3 };
        \\    check(pair.x == 3);
        \\    pair = Pair{ .x = pair.y, .y = pair.x };
        \\    check(pair.y == 3);
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ReachedUnreachable, s.supply(prefix ++ "check(pair.x == 3); } test {}"));
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(prefix ++ "check(pair.x == 17); } test {}"));
    s.cancel();
}

test "only the executed failure escapes a comptime block" {
    const prefix =
        \\fn n() u8 { return 7; }
        \\fn fail() !void { return error.Bad; }
        \\test { comptime {
        \\
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ComptimeError, s.supply(prefix ++
        \\    if (n() != 7) @compileError("first");
        \\    if (n() == 7) { @compileError("second"); }
        \\    unreachable;
        \\} }
    ));
    try testing.expectEqualStrings("second", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(5, s.diagnostic.?.location.line);
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ComptimeError, s.supply(prefix ++ "try fail(); unreachable; } }"));
    try testing.expect(s.diagnostic.?.reason == .comptime_error);
    try testing.expectEqual(4, s.diagnostic.?.location.line);
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ReachedUnreachable, s.supply(prefix ++ "if (n() > 6) unreachable; } }"));
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ReachedUnreachable, s.supply("test { comptime { unreachable; } }"));
}

test "comptime blocks cannot replay runtime values or return from the caller" {
    const prefix = "fn n() u8 { return 7; } export fn start() u8 { ";
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "const x = n(); comptime { if (x != 7) unreachable; } return 1; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "var x: u8 = 6; x += 1; comptime { if (x != 7) unreachable; } return 1; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "comptime { if (false) return 9; } return 1; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "var x: u8 = 6; comptime { x = 1; } return x; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "comptime { if (n() == 7) { _ = n(); unreachable; } } return 1; }", "start"));
}

test "comptime refuses runtime captures and bounds recursive work" {
    const id = "fn id(n: u8) u8 { return n; }\n";
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.RuntimeArgument, s.begin(id ++
        "export fn start() u8 { const x = id(42); const y = comptime id(x); return y; }", "start"));
    try testing.expectError(error.BranchQuotaExceeded, s.begin(
        \\fn spin() u8 { return spin(); }
        \\export fn start() u8 { const n = comptime spin(); return n; }
    , "start"));
    try testing.expectError(error.BranchQuotaExceeded, s.begin(
        \\fn spin(n: u8) u8 { var i: u8 = 0; while (i < n) { i +%= 2; } return i; }
        \\export fn start() u8 { const n = comptime spin(255); return n; }
    , "start"));
    try s.begin(id ++ "export fn start() u8 { const x = comptime id(42); return x; }", "start");
    s.cancel();
    try testing.expectEqual(null, s.committed);
}

test "comptime ranges check discarded prototypes and charge each repeat" {
    var s = Session.init(gpa);
    defer s.deinit();
    const entry = "export fn start() u8 { return 1; }";
    try s.begin(entry ++
        \\comptime {
        \\    for (0..2) |_| _ = fn (void) void;
        \\    for (2..2) |_| _ = fn (123) void;
        \\    var n: usize = 0;
        \\    for (3..8) |_| n += 1;
        \\    if (n != 5) @compileError("wrong count");
        \\    for (0..993) |_| _ = fn (u8, bool) usize;
        \\}
    , "start");
    s.cancel();
    const loop = "for (0..1001) |_| _ = fn (void) void; }";
    try testing.expectError(error.BranchQuotaExceeded, s.begin(entry ++ "comptime { " ++ loop, "start"));
    try testing.expectEqual(1000, s.diagnostic.?.reason.branch_quota);
    try s.begin(entry ++ "comptime { @setEvalBranchQuota(1001); " ++ loop, "start");
    s.cancel();
    const prefix = entry ++ "comptime { for (0..2) |_| _ = fn (void, ";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "123) void; }", "start"));
    try testing.expectEqual(prefix.len, s.diagnostic.?.span.start);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "u8) false; }", "start"));
    try testing.expectEqual(prefix.len + 4, s.diagnostic.?.span.start);
}

test "a declaration shares the backwards branch quota and can only raise it" {
    const prefix =
        \\fn count(n: u16) u16 {
        \\    var i: u16 = 0;
        \\    while (i < n) : (i += 1) { if (i == 999) break; }
        \\    return i;
        \\}
        \\export fn start() u16 {
        \\    const a = comptime count(1001);
        \\
    ;
    const suffix = "const b = comptime count(0); return a + b; }";
    var s = Session.init(gpa);
    defer s.deinit();
    // The first call and 999 repeats exhaust the default quota. The
    // synthetic edge that implements break is not a source-level repeat.
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ suffix, "start"));
    try testing.expectEqual(1000, s.diagnostic.?.reason.branch_quota);
    try testing.expectEqual(8, s.diagnostic.?.location.line);
    try s.begin(prefix ++ "@setEvalBranchQuota(1001); @setEvalBranchQuota(1);" ++ suffix, "start");
    s.cancel();
    const entry = "fn count(n: u16) u16 {";
    try s.begin(entry ++ "@setEvalBranchQuota(1001);" ++ prefix[entry.len..] ++ suffix, "start");
    s.cancel();
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ suffix, "start"));
}

test "each comptime call owns its storage and only the folded scalar survives" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\const prefix = [_]u8{ 3, 5, 7 };
        \\fn read(xs: []const u8, i: usize) u8 {
        \\    var a = [_]u8{ 2, 4 };
        \\    a[i] = a[i] + xs[i] + prefix[i];
        \\    return a[0] + a[1];
        \\}
        \\export fn main() u8 {
        \\    const a = comptime read("\x07\x09", 1);
        \\    const b = comptime read("\x0d\x03", 0);
        \\    return a + b;
        \\}
    , "main");
    try testing.expectEqual(0, s.state.building.data.count());
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const main = (try s.next(worker.allocator())).?;
    var slots: [8]u64 = undefined;
    try testing.expectEqual(42, try main.input.execute(&.{}, &.{}, &slots, 1));
    try testing.expectEqual(null, try s.next(worker.allocator()));
}

test "comptime imports retain discovery order across a failed transitive edit" {
    const root =
        \\test "root" {
        \\    const a = comptime @import("one.zig").read();
        \\    if (@import("two.zig").read() != a) return error.Wrong;
        \\}
    ;
    const one = "pub fn read() u8 { return @import(\"leaf.zig\").read(); } test \"one\" {}";
    const two = "pub fn read() u8 { return 42; } test \"two\" {}";
    const leaf = "pub fn read() u8 { return 42; } test \"leaf\" {}";
    var s = Session.init(gpa);
    defer s.deinit();
    for (0..3) |i| {
        _ = try s.requestTests("root.zig", &.{});
        try testing.expectEqualStrings("one.zig", (try s.supply(root)).?);
        try testing.expectEqualStrings("two.zig", (try s.supply(one)).?);
        try testing.expectEqualStrings("leaf.zig", (try s.supply(two)).?);
        if (i == 1) {
            try testing.expectError(error.UnknownFunction, s.supply("pub fn read() u8 { return @import(\"root\").missing(); }"));
            try testing.expectEqualStrings("leaf.zig", s.diagnostic.?.file);
            try testing.expectEqualStrings("missing", s.diagnostic.?.reason.lookup.name);
            continue;
        }
        try testing.expectEqual(null, try s.supply(leaf));
        try testing.expectEqual(null, s.diagnostic);
        try s.generate();
        gpa.free(try s.finish());
        const selected = s.committed.?.tests.?;
        const names = [_][]const u8{ "root.test.root", "one.test.one", "leaf.test.leaf", "two.test.two" };
        try testing.expectEqual(names.len, selected.len);
        for (names, selected) |name, actual| try testing.expectEqualStrings(name, actual.name);
        try testing.expectEqual(@as(usize, if (i == 0) 0 else 4), s.committed.?.reused);
    }
}
