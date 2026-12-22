const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const testing = std.testing;

const memory = @import("memory");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "conditional return widens signed arms into an optional wide integer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn signed(x: i64, negative: bool) ?i65 {
        \\    if (x == 0) return null;
        \\    return if (negative) -x else x;
        \\}
        \\export fn start() u8 {
        \\    if (signed(0, true) != null) return 1;
        \\    if ((signed(17, true) orelse return 2) != -17) return 3;
        \\    if ((signed(19, false) orelse return 4) != 19) return 5;
        \\    return 42;
        \\}
    , "start", 42);
}

test "anonymous array element uses an imported float field type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "num.zig", .bytes = "pub const Float = f64;" },
        .{ .path = "root.zig", .bytes =
        \\const Float = @import("num.zig").Float;
        \\export fn start() u8 {
        \\    const cases = [_]struct { scale: Float }{.{ .scale = 42 }};
        \\    return @intFromFloat(cases[0].scale);
        \\}
        },
    }, "start", 42);
}

test "a field default reads an imported constant with a floating point alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "precision.zig", .bytes = "const Float = f32; pub const value: Float = 0.1;" },
        .{ .path = "root.zig", .bytes =
        \\const Options = struct { tolerance: f32 = @import("precision.zig").value };
        \\export fn start() u8 {
        \\    const o: Options = .{};
        \\    return if (o.tolerance == 0.1) 42 else 0;
        \\}
        },
    }, "start", 42);
}

test "method result preserves a floating point alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Float = f64;
        \\const Edge = struct {
        \\    y: Float,
        \\    fn top(self: *const Edge) Float { return self.y; }
        \\};
        \\export fn start() u8 {
        \\    const e: Edge = .{ .y = 42.5 };
        \\    return if (e.top() == 42.5) 42 else 0;
        \\}
    , "start", 42);
}

test "wide file integers preserve high words across edits and reject overflow" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const n: u256 = ";
    const suffix =
        \\;
        \\export fn start() u8 {
        \\    if (@as(u8, @truncate(n)) != 42) return 1;
        \\    if (n >> 255 != 1) return 2;
        \\    return @truncate(n >> 138);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "57896044618658097711785492504343956365778998422107188125197978074871104536618" ++ suffix, "start", 7);
    try tests.checkSource(&s, prefix ++ "57896044618658097711785492504343957062677285876189161298189174095132401598506" ++ suffix, "start", 9);
    try testing.expectError(error.OutOfRange, s.compile(prefix ++ "115792089237316195423570985008687907853269984665640564039457584007913129639936" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "(1 << 255) + (11 << 138) + 42" ++ suffix, "start", 11);
}

test "array literals keep multiword constants through element type aliases" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Wide = u256;
        \\const large: u256 = (37 << 192) + 5;
        \\export fn start() u8 {
        \\    var total: u8 = 0;
        \\    for ([_]
    ;
    const tail =
        \\}) |x| {
        \\        total += @truncate(x >> 192);
        \\        total += @truncate(x);
        \\    }
        \\    return total;
        \\}
    ;
    try tests.checkSource(&s, head ++ "u256{ 1, large - 1 " ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "Wide{ 1, large - 1 " ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Wide{ 1, true " ++ tail, "start"));
}

test "for captures wide integer rows with their full storage stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    var total: u8 = 0;
        \\    for ([_][3]u256{ .{ 1, 2 << 200, 3 }, .{ 4, 5 << 200,
    ;
    const tail =
        \\ } }) |row| {
        \\        if (@TypeOf(row) != [3]u256) return 1;
        \\        total *= 6;
        \\        total += @truncate(row[0]);
        \\        total += @truncate(row[1] >> 200);
        \\        total += @truncate(row[2]);
        \\    }
        \\    return total;
        \\}
    ;
    try tests.checkSource(&s, head ++ " 6" ++ tail, "start", 51);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " true" ++ tail, "start"));
}

test "wide integer rows preserve padded elements through a local alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Row = [2]u129;
        \\    const rows = [_]Row{ .{ 1 << 128, 7 }, .{ 0, 13 }, .{ 1 << 128, 20 } };
        \\    for (&rows, 0..) |*row, i| {
        \\        if (@intFromPtr(row) - @intFromPtr(&rows) != i * 64) return 2;
        \\    }
        \\    var total: u8 = 0;
        \\    for (rows) |row| {
        \\        if (@TypeOf(row) != Row) return 1;
        \\        total += @truncate(row[0] >> 128);
        \\        total += @truncate(row[1]);
        \\    }
        \\    return total;
        \\}
    , "start", 42);
}

test "wide file integers keep signed and non-word widths across imports" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const m: u129 = 42;
        \\export fn start() u8 {
        \\    if (lib.n >> 192 != -1) return 3;
        \\    if (@as(i8, @truncate(lib.n)) != 1) return 4;
        \\    return @truncate(m);
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = "pub const n: i193 = -6277101735386680763835789423207666416102355444464034512895;" },
    }, "start", 42);
}

test "signed initializers evaluate calls inside division and remainder operands" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn offset(x: i32) i32 { return x - 7; }
        \\const width: i16 = 7;
        \\const scale: i32 = 3;
        \\const left: i32 = @mod(offset(5) * scale, width);
        \\const right: i32 = @mod(offset(9) * scale, width);
        \\const remainder: i32 = @rem(offset(5) * scale, width);
        \\const quotient: i32 = @divFloor(-8, offset(10));
        \\export fn start() u8 {
        \\    if (left != 1) return 1;
        \\    if (right != 6) return 2;
        \\    if (remainder != -6) return 3;
        \\    if (quotient != -3) return 4;
        \\    return 0;
        \\}
    , "start", 0);
}

// Run each leaf in memory. Only a trap needs process isolation.
pub fn mapLeaf(job: Session.Job) ![]align(std.heap.page_size_min) u8 {
    if (!tests.native) return error.SkipZigTest;
    const code = (try job.run()).code;
    try testing.expectEqual(0, code.rel32.len);
    const page = try std.posix.mmap(null, code.bytes.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    errdefer std.posix.munmap(page);
    @memcpy(page, code.bytes);
    try std.process.protectMemory(page, .{ .read = true, .execute = true });
    return page;
}

test "a selected type switch block builds both words of a wide result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type, lo: u64, hi: u64) T {
        \\    return switch (@typeInfo(T)) {
        \\        .int, .float => full: {
        \\            var bits: @Int(.unsigned, @bitSizeOf(T)) = lo;
        \\            bits |= @as(@TypeOf(bits), hi) << 64;
        \\            break :full @bitCast(bits);
        \\        },
        \\        else => @compileError("unexpected type"),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (make(u128, 17, 5) != (5 << 64) + 17) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "indirect bitwise results match native Zig across word boundaries" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ u129, i129, u191, i192, u193, i193 }) |T| {
        const a: T = std.math.maxInt(T) - 0x123456789abcdef0123456789abcdef;
        const b: T = std.math.minInt(T) + 0x5555555555555555aaaaaaaaaaaaaaaa;
        const source = try testing.allocator.printSentinel(
            \\noinline fn check(comptime T: type, x: T, y: T) u8 {{
            \\    if ((x & y) != {d}) return 1;
            \\    if ((x | y) != {d}) return 2;
            \\    if (({d} ^ x) != {d}) return 3;
            \\    if (~x != {d}) return 4;
            \\    if (~y != {d}) return 5;
            \\    return 42;
            \\}}
            \\fn known(comptime T: type, comptime x: T, comptime y: T) u8 {{
            \\    if (~y != {d}) return 6;
            \\    if ((x & y) != {d}) return 7;
            \\    if ((x | y) != {d}) return 8;
            \\    if ((x ^ y) != {d}) return 9;
            \\    if (~x != {d}) return 10;
            \\    return check(T, x, y);
            \\}}
            \\export fn start() u8 {{ return known({s}, {d}, {d}); }}
        , .{ a & b, a | b, b, a ^ b, ~a, ~b, ~b, a & b, a | b, a ^ b, ~a, @typeName(T), a, b }, 0);
        defer testing.allocator.free(source);
        try tests.checkSource(&s, source, "start", 42);
    }
}

test "private wrapping calls match Zig across signed and partial top words" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ i127, u128, u129, i129, u159, i191, u192, i192, u257, i257 }) |T| {
        const max: T = std.math.maxInt(T);
        const min: T = std.math.minInt(T);
        const delta: T = 0x123456789abcdef0123456789;
        inline for (.{ max, max - delta, delta }, .{ min, min + delta, max }, .{ @as(T, 1), delta + 7, delta }) |a, b, c| {
            const source = try testing.allocator.printSentinel(
                \\noinline fn add(comptime T: type, x: T, y: T) T {{ return x +% y; }}
                \\noinline fn sub(comptime T: type, x: T, y: T) T {{ return x -% y; }}
                \\fn same(x: anytype, y: @TypeOf(x)) bool {{ return x == y; }}
                \\fn check(comptime T: type, x: T, y: T, z: T) u8 {{
                \\    const sum = add(T, x, z);
                \\    const diff = sub(T, y, z);
                \\    if (!same(sum, {d}) or !same(diff, {d})) return 1;
                \\    if ((comptime add(T, {d}, {d})) != {d}) return 2;
                \\    return 42;
                \\}}
                \\export fn start() u8 {{ return check({s}, {d}, {d}, {d}); }}
            , .{ a +% c, b -% c, a, c, a +% c, @typeName(T), a, b, c }, 0);
            defer testing.allocator.free(source);
            try tests.checkSource(&s, source, "start", 42);
            if (tests.native and T == i257 and c == 1) {
                const image = try s.compile(source, "start");
                defer testing.allocator.free(image);
                try tests.execute(image, .{ .exited = 42 });
            }
        }
    }
}

test "private unsigned parameters and results preserve logical widths across carriers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn widen(a: u9, b: u15) u21 { return if (a > b) a else b; }
        \\fn classify(n: u21) u29 {
        \\    return switch (n) {
        \\        0x10000...0x100ff => 0x1fffffff,
        \\        0x1ff000...0x1fffff => 0,
        \\        else => n,
        \\    };
        \\}
        \\fn high(n: u33, limit: u63) bool { return n < limit; }
        \\fn above(n: u21, other: i16) bool { return -1 < n and n < 0x200000 and n > other; }
        \\export fn start() u8 {
        \\    if (widen(511, 32767) != 32767) return 1;
        \\    if (widen(511, 255) != 511) return 2;
        \\    if (classify(0xffff) != 0xffff) return 3;
        \\    if (classify(0x10000) != 0x1fffffff) return 4;
        \\    if (classify(0x100ff) != 0x1fffffff) return 5;
        \\    if (classify(0x10100) != 0x10100) return 6;
        \\    if (classify(0x1fffff) != 0) return 7;
        \\    if (!high(0x1ffffffff, 0x7fffffffffffffff)) return 8;
        \\    if (high(0x100000000, 0xffffffff)) return 9;
        \\    if (!above(0, -1) or above(5, 6) or !above(0x1fffff, 32767)) return 10;
        \\    return 0;
        \\}
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 0 });
}

test "two-word comparisons accept literals outside the runtime type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn result(ok: bool) u8 { return @intFromBool(!ok); }
        \\fn check(x: u65, y: i128) u8 {
        \\    return result(x != -123 and -123 <= x and !(x < -123) and
        \\        y < 1 << 127 and (1 << 127) > y and !(y == 1 << 127));
        \\}
        \\export fn start() u8 {
        \\    return check(0, (1 << 127) - 1);
        \\}
    , "start", 0);
}

test "comparison eligibility uses source types before lowering to words" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "const x: []const u8 = \"ab\";", "x != x", "!=", "[]const u8" },
        .{ "const x: ?[2]i16 = undefined; const y: [2]i16 = undefined;", "y == x", "==", "?[2]i16" },
        .{ "const x = [2]u8{1, 2};", "x == x", "==", "[2]u8" },
        .{ "const x = P{ .n = 1 };", "x >= x", ">=", "root.P" },
        .{ "const x: *const fn (u32) u32 = &f;", "x < x", "<", "*const fn (u32) u32" },
        .{ "", "true > false", ">", "bool" },
        .{ "", "u32 <= u8", "<=", "type" },
    }) |case| {
        const source = "const P = packed struct { n: u8 };\nfn f(n: u32) u32 { return n; }\nexport fn start() u8 { " ++ case[0] ++ " _ =\n" ++ case[1] ++ "; return 0; }";
        try testing.expectError(error.TypeMismatch, s.begin(source, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("operator " ++ case[2] ++ " not allowed for type '" ++ case[3] ++ "'", d.reason.lowering);
        try testing.expectEqual(4, d.location.line);
        try testing.expectEqual(std.mem.find(u8, case[1], case[2]).? + 1, d.location.column);
        if (std.mem.eql(u8, case[3], "root.P")) {
            try testing.expectEqualStrings("struct declared here", d.notes[0].message);
            try testing.expectEqual(1, d.notes[0].location.line);
        }
    }
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn f() void {}
        \\const bad = f > f;
        \\export fn start() u8 { return @intFromBool(bad); }
    , "start"));
    try testing.expectEqualStrings("operator > not allowed for type 'fn () void'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(2, s.diagnostic.?.location.line);
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { var x: i16 = 3; _ = null != &x; return 0; }", "start"));
    try testing.expectEqualStrings("comparison of '*i16' with null", s.diagnostic.?.reason.lowering);
    const tagged = "const U = union(enum) { n: u8, empty: void };\nexport fn start() u8 { const u = U{ .n = 1 }; ";
    try testing.expectError(error.TypeMismatch, s.begin(tagged ++ "_ = u != u; return 0; }", "start"));
    try testing.expectEqualStrings("operator != not allowed for type 'root.U'", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("union declared here", s.diagnostic.?.notes[0].message);
    try tests.checkSource(&s, tagged ++ "return if (u == .n and u != .empty) 42 else 0; }", "start", 42);
    try tests.checkSource(&s,
        \\const P = packed struct { a: u4, b: u4 };
        \\fn f() void {}
        \\fn g() void {}
        \\const same = f == f;
        \\export fn start() u8 {
        \\    const x = P{ .a = 1, .b = 2 };
        \\    const y = P{ .a = 2, .b = 1 };
        \\    const arr: ?[2]u8 = null;
        \\    const ptr: [*c]u8 = @ptrFromInt(20);
        \\    if (same and f != g and &f == &f and x == x and x != y and arr == null and ptr > 10 and 1.25 < 2 and true != false) return 42;
        \\    return 0;
        \\}
    , "start", 42);
}

test "mixed comparisons need no signed carrier wider than a machine word" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\export fn compare(x: i64, y: u64) u8 {
        \\    if (x < y and y > x and x != y and !(y <= x)) return 1;
        \\    if (x == y and x <= y and y >= x) return 2;
        \\    if (x > y and y < x and y != x and !(x <= y)) return 3;
        \\    return 0;
        \\}
        \\export fn start() u8 { return compare(0, 0); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const page = try mapLeaf(job);
    defer std.posix.munmap(page);
    const compare: *const fn (i64, u64) callconv(.c) u8 = @ptrCast(page.ptr);
    for ([_]i64{ std.math.minInt(i64), -1, 0, 1, std.math.maxInt(i64) }) |x| {
        for ([_]u64{ 0, 1, std.math.maxInt(i64), 1 << 63, std.math.maxInt(u64) }) |y| {
            const expected: u8 = if (x < y) 1 else if (x == y) 2 else 3;
            try testing.expectEqual(expected, compare(x, y));
        }
    }
}

test "dependent integer arithmetic agrees with Zig at both word and type limits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ i65, u65, i90, u127, i128, u128 }) |T| {
        const signed = @typeInfo(T).int.signedness == .signed;
        const Carrier = if (signed) i128 else u128;
        const high = @as(T, 1) << 64;
        const inputs = [_]T{
            std.math.minInt(T),            std.math.minInt(T) + 1,
            0,                             1,
            2,                             63,
            64,                            65,
            127,                           128,
            high -% 1,                     high,
            high + 3,                      std.math.maxInt(T) - 1,
            std.math.maxInt(T),            if (signed) -1 else 3,
            if (signed) -(1 << 64) else 7,
        };
        // Use exact integers: upstream Debug x86_64 can lose the carry at
        // bit 128 before saturating (2^64 + 3) * (2^64 - 1) to i90.
        const answers = comptime blk: {
            @setEvalBranchQuota(30000);
            const min = std.math.minInt(T);
            const max = std.math.maxInt(T);
            var table: [inputs.len][inputs.len][10]?T = undefined;
            for (inputs, &table) |a, *row| for (inputs, row) |b, *cell| {
                const x: comptime_int = a;
                const y: comptime_int = b;
                for (.{ x + y, x - y, x * y }, 0..) |n, i| {
                    cell[i] = @mod(n - min, max - min + 1) + min;
                    cell[i + 3] = @max(min, @min(max, n));
                    cell[i + 6] = if (n < min or n > max) null else n;
                }
                // Shift counts interpret the same two input words as u128.
                const count: u128 = @bitCast(@as(Carrier, b));
                cell[9] = @max(min, @min(max, x << @min(count, 128)));
            };
            break :blk table;
        };
        for ([_][]const u8{ "+%", "-%", "*%", "+|", "-|", "*|", "+", "-", "*", "<<|" }, 0..) |op, index| {
            var arena = std.heap.ArenaAllocator.init(s.gpa);
            defer arena.deinit();
            const source = try arena.allocator().printSentinel(
                \\fn check(comptime T: type, a: T, b: {2s}, expected: T) u8 {{
                \\    return @intFromBool(a {0s} b == expected);
                \\}}
                \\export fn start() u8 {{ return check({1s}, 0, 0, 0); }}
            , .{ op, @typeName(T), if (index == 9) "u128" else "T" }, 0);
            try s.begin(source, "start");
            const job = while (try s.next(arena.allocator())) |job| {
                if (job.input.values[0].kind == .parameter) break job;
            } else return error.MissingSpecialization;
            const replay = try job.input.prepareReplay();
            const scratch = try arena.allocator().alloc(u64, job.input.values.len);
            const page = if (tests.native) try mapLeaf(job) else null;
            defer if (tests.native) std.posix.munmap(page);
            for (inputs, &answers) |a, *row| for (inputs, row) |b, *cell| {
                const expected = cell[index] orelse {
                    const args: [6]u64 = @bitCast([_]Carrier{ a, b, 0 });
                    try testing.expectError(error.Overflow, replay.execute(&args, &.{}, scratch, 16));
                    continue;
                };
                for ([_]T{ expected, expected ^ 1, expected ^ high }, 0..) |candidate, n| {
                    const args: [6]u64 = @bitCast([_]Carrier{ a, b, candidate });
                    const match: u8 = @intFromBool(n == 0);
                    errdefer print("{s}: {d} {s} {d} == {d}, candidate {d}\n", .{ @typeName(T), a, op, b, expected, candidate });
                    try testing.expectEqual(match, try replay.execute(&args, &.{}, scratch, 16));
                    if (tests.native) {
                        const run: *const fn (u64, u64, u64, u64, u64, u64) callconv(.c) u8 = @ptrCast(page.ptr);
                        try testing.expectEqual(match, run(args[0], args[1], args[2], args[3], args[4], args[5]));
                    }
                }
            };
            s.cancel();
        }
    }
    try tests.checkSource(&s,
        \\fn multiply(x: i128, y: i128) i128 { return x * y; }
        \\export fn start() i64 { return @truncate(multiply(-(1 << 127), -1)); }
    , "start", error.Overflow);
}

test "bitCast reads nine bytes into signed and unsigned word pairs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: *const [9]u8) u8 {
        \\    const x: u72 = @bitCast(p.*);
        \\    const y: i72 = @bitCast(p.*);
        \\    if (@byteSwap(x) != 0x123456789abcdef0fe) return 1;
        \\    if (y >> 64 != -2) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 { return read(&.{0x12,0x34,0x56,0x78,0x9a,0xbc,0xde,0xf0,0xfe}); }
    , "start", 42);
}

test "bitCast returns integer array lanes in little endian order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn join(lo: u32, hi: u32)
    ;
    const tail =
        \\ {
        \\    const pair = [2]u32{ lo, hi };
        \\    return @bitCast(pair);
        \\}
        \\export fn start() u8 {
        \\    const word = join(0x12345678, 0x9abcdef0);
        \\    return if (word == 0x9abcdef012345678) 42 else 0;
        \\}
    ;
    try tests.checkSource(&s, head ++ " u64" ++ tail, "start", 42);
    try testing.expectError(error.InvalidBitCast, s.begin(head ++ " u65" ++ tail, "start"));
    const split =
        \\fn split(x: i64) u8 {
        \\    const pair: [2]u32 = @bitCast(x);
        \\    return @intCast(pair[0] + (pair[1] >> 28));
        \\}
        \\export fn start() u8 { return split(-0x2000000000000000 + 28); }
    ;
    try tests.checkSource(&s, split, "start", 42);
}

test "bitCast packs array fields across words and preserves a partial top word" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const State = struct {
        \\    xs: [5]u32,
        \\    fn step(self: *State) void {
        \\        var x:
    ;
    const tail =
        \\ = 0x8000000000000000000000008000000000000000;
        \\        x ^= @bitCast(self.xs);
        \\        self.xs = @bitCast(x);
        \\    }
        \\};
        \\export fn start() u64 {
        \\    var a = State{ .xs = .{ 40, 2, 3, 1, 7 } };
        \\    a.step();
        \\    if (a.xs[1] != 0x80000002 or a.xs[4] != 0x80000007) return 1;
        \\    return a.xs[0] + 2;
        \\}
    ;
    try tests.checkSource(&s, head ++ " u160" ++ tail, "start", 42);
    try testing.expectError(error.InvalidBitCast, s.begin(head ++ " u161" ++ tail, "start"));
}

test "integer bitCast in record defaults reinterprets both signs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct {
        \\    a: u8 = @as(u8, @bitCast(@as(i8, -3))),
        \\    b: i8 = @as(i8, @bitCast(@as(u8, 241))),
        \\};
        \\export fn start() u8 { const r = R{}; return r.a +% @as(u8, @intCast(-r.b)); }
    , "start", 12);
}

test "bitCast changes the sign padding without changing either logical word" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bits(comptime n: usize, x: @Int(.signed, n)) @Int(.unsigned, n) { return @bitCast(x); }
        \\fn signed(comptime n: usize, x: @Int(.unsigned, n)) @Int(.signed, n) { return @bitCast(x); }
        \\export fn start() u8 {
        \\    const widths = [_]usize{ 1, 27, 65, 73, 125, 128 };
        \\    inline for (widths) |n| {
        \\        if (bits(n, -1) != (1 << n) - 1) return 1;
        \\        if (signed(n, 1 << (n - 1)) != -(1 << (n - 1))) return 2;
        \\    }
        \\    if (bits(73, -0x123456789abcdef01) != 0x1fedcba9876543210ff) return 3;
        \\    if (signed(73, 0x1fedcba9876543210ff) != -0x123456789abcdef01) return 4;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.InvalidBitCast, s.begin("export fn start() u16 { return @as(u10, @bitCast(@as(i9, -1))); }", "start"));
    try testing.expectError(error.InvalidBitCast, s.begin("fn bad(x: i73) u74 { return @bitCast(x); } export fn start() u8 { return @truncate(bad(-1)); }", "start"));
}

test "wide private returns preserve the sign and check every bit discarded by intCast" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn widen(n: i8) i65 { return n; }
        \\fn signed(n: i128) i8 { return @intCast(n); }
        \\fn unsigned(n: i128) u64 { return @intCast(n); }
    ;
    try tests.checkSource(&s, prefix ++ "export fn start() u8 { return @intFromBool(widen(-42) == -42 and signed(-128) == -128); }", "start", 1);
    try tests.checkSource(&s, prefix ++ "export fn start() i8 { return signed(-(1 << 64)); }", "start", error.OutOfRange);
    try tests.checkSource(&s, prefix ++ "export fn start() u64 { return unsigned((1 << 64) - 1); }", "start", std.math.maxInt(u64));
    try tests.checkSource(&s, prefix ++ "export fn start() u64 { return unsigned(-1); }", "start", error.OutOfRange);
}

test "indirect integer conversions preserve logical bits across word boundaries" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const a: u257 = (1 << 256) | 42;
        \\    const b: u129 = @truncate(a);
        \\    if (b != 42) return 1;
        \\    return @truncate(b);
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\fn check(comptime C: type, comptime D: type, a: i8, b: u128, c: C, d: D) u8 {
        \\    const x: i140 = @intCast(a);
        \\    const y: i255 = @intCast(b);
        \\    const z: i256 = @truncate(c);
        \\    const low: u140 = @truncate(d);
        \\    if (x != -128 or y != (1 << 128) - 1) return 1;
        \\    if (z != -(1 << 139) or low != (1 << 139) + 129) return 2;
        \\    const back: i140 = @intCast(z);
        \\    const byte: i8 = @truncate(x);
        \\    const pair: u128 = @intCast(y);
        \\    const small: u7 = @truncate(d);
        \\    if (back != c or byte != -128 or pair != b or small != 1) return 3;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(i140, u257, -128, (1 << 128) - 1, -(1 << 139), (1 << 256) + (1 << 139) + 129); }
    , "start", 42);
}

test "private calls widen integer words without retyping extended floats" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn pass(comptime T: type, x: T) T { return x; }
        \\noinline fn check(x: i129, a: f80, b: f128, y: i193) u8 {
        \\    if (pass(f80, a) != -3.5 or pass(f128, b) != 2.25) return 1;
        \\    if (pass(i129, x) +% y != (1 << 192) - 3) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(-2, -3.5, 2.25, (1 << 192) - 1); }
    , "start", 42);
    try tests.checkSource(&s,
        \\noinline fn pass(x: i193) i193 { return x; }
        \\noinline fn widen(x: i129) i257 { return @intCast(x); }
        \\noinline fn check(x: i129, z: i64, u: u128) u8 {
        \\    if (@as(i257, x) -% z != -5) return 3;
        \\    if (pass(u) != (1 << 128) - 1) return 4;
        \\    if (widen(-(1 << 128)) != -(1 << 128)) return 5;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(-2, 3, (1 << 128) - 1); }
    , "start", 42);
}

test "private multiword calls preserve signed high bits and independent results" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn flip(comptime T: type, x: T) T { return ~x; }
        \\noinline fn pass(comptime T: type, x: T) T { return x; }
        \\fn check(x: i140) i140 { return pass(i140, flip(i140, x)); }
        \\export fn start() u8 {
        \\    const a = check(-(1 << 139) + 7);
        \\    const b = check(-2);
        \\    if (a != (1 << 139) - 8 or b != 1) return 1;
        \\    if (pass(u256, 1 << 255) != 1 << 255) return 2;
        \\    const folded = comptime flip(i140, (1 << 139) - 8);
        \\    if (folded != -(1 << 139) + 7) return 3;
        \\    return 42;
        \\}
    , "start", 42);
    const root = "export fn start() u8 { return check(-1); }";
    try tests.checkSource(&s, root ++ "fn check(_: i140) u8 { return 42; }", "start", 42);
    try testing.expectError(error.ArgumentOutOfRange, s.begin(root ++ "fn check(_: u140) u8 { return 42; }", "start"));
    try tests.checkSource(&s, root ++ "fn check(_: i140) u8 { return 42; }", "start", 42);
}

test "a conditional multiword argument evaluates only the selected arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn high(n: u256) u8 { return @truncate(n >> 192); }
        \\fn choose(flag: bool, x: u256) u8 {
        \\    return high(if (flag) (45 << 192) - x else
    ;
    const tail =
        \\);
        \\}
        \\export fn start() u8 {
        \\    if (choose(true, 3 << 192) != 42) return 1;
        \\    return choose(false, 60 << 192);
        \\}
    ;
    // The subtraction would underflow on the second call.
    try tests.checkSource(&s, head ++ " x" ++ tail, "start", 60);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " true" ++ tail, "start"));
}

test "typed multiword assignment snapshots the old value and clears padding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type, a: T) u8 {
        \\    var x: i129 = a;
        \\    const before = x;
        \\    x = ~x;
        \\    if (before != -2 or a != -2 or x != 1) return 1;
        \\    x = @bitReverse(x);
        \\    if (x != -(1 << 128)) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(i129, -2); }
    , "start", 42);
}

test "indirect intCast checks sign and every discarded word in Debug" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "i257", "i140", "-(1 << 139)", "-(1 << 139) - 1" },
        .{ "i257", "i140", "(1 << 139) - 1", "1 << 139" },
        .{ "u257", "u128", "(1 << 128) - 1", "1 << 192" },
        .{ "u140", "i128", "(1 << 127) - 1", "1 << 127" },
        .{ "i140", "u64", "(1 << 64) - 1", "-1" },
        .{ "i140", "i7", "-64", "-65" },
        .{ "i140", "u256", "1 << 138", "-1" },
        .{ "i127", "u140", "1 << 125", "-1" },
        .{ "u257", "i140", "(1 << 139) - 1", "1 << 139" },
        .{ "i8", "u140", "0", "-1" },
    }) |case| {
        const prefix = "fn check(comptime S: type, n: S, comptime D: type, expected: D) u8 { const x: D = @intCast(n); return @intFromBool(x == expected); } export fn start() u8 { return check(" ++ case[0] ++ ", ";
        const suffix = ", " ++ case[1] ++ ", " ++ case[2] ++ "); }";
        try tests.checkSource(&s, prefix ++ case[2] ++ suffix, "start", 1);
        const bad = prefix ++ case[3] ++ suffix;
        try tests.checkSource(&s, bad, "start", error.OutOfRange);
        if (tests.native) {
            const image = try s.compile(bad, "start");
            defer testing.allocator.free(image);
            try tests.execute(image, .{ .signal = .ILL });
        }
    }
}

test "a mask narrows each spilled comptime integer before the word store" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn split(out: []u64, comptime n: comptime_int) void {
        \\    comptime var left = @abs(n);
        \\    comptime var i = 0;
        \\    inline while (true) : (i += 1) {
        \\        out[i] = left & ((1 << 64) - 1);
        \\        left >>= 64;
        \\        if (left == 0) break;
        \\    }
        \\}
        \\export fn entry() u8 {
        \\    var words: [3]u64 = undefined;
        \\    split(&words, -0x1234_0000000000000000_fedcba9876543210);
        \\    return @intFromBool(words[0] == 0xfedcba9876543210 and words[1] == 0 and words[2] == 0x1234);
        \\}
    , "entry", 1);
}

test "generic truncate keeps the low bits of a spilled comptime integer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn low(comptime T: type) T {
        \\    const n: T = @truncate(0x1_8000000000000001_ffffffffffffffff_800000000000002a);
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    if (low(u0) != 0 or low(u64) != 0x800000000000002a) return 0;
        \\    if (low(i65) != -0x7fffffffffffffd6 or low(u129) != 0x1_ffffffffffffffff_800000000000002a) return 2;
        \\    return @intFromBool(low(comptime_int) == 0x1_8000000000000001_ffffffffffffffff_800000000000002a);
        \\}
    , "start", 1);
}

test "wide casts and mixed arithmetic use the logical high word" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn widen(x: i65) i128 { return x; }
        \\fn low(x: i128) i65 { return @truncate(x); }
        \\fn checked(x: i128) u65 { return @intCast(x); }
        \\fn wrap(x: u65, y: i66) @TypeOf(x, y) { return x +% y; }
        \\fn sat(comptime T: type, x: T, y: u65) @TypeOf(x, y) { return x +| y; }
        \\fn mix(x: u65, y: i66) u8 {
        \\    if (@TypeOf(x + y) != i66) return 2;
        \\    if (wrap(x, y) != -(1 << 65) or sat(i66, y, x) != (1 << 65) - 1) return 3;
        \\    return @intFromBool(widen(low(1 << 64)) == -(1 << 64));
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "export fn start() u8 { return mix(checked((1 << 65) - 1), 1); }", "start", 1);
    try tests.checkSource(&s, prefix ++ "export fn start() u64 { return @truncate(checked(1 << 65)); }", "start", error.OutOfRange);
    try tests.checkSource(&s, prefix ++ "export fn start() u64 { return @truncate(checked(-1)); }", "start", error.OutOfRange);
}

test "comptime_int compound assignment grows and shrinks without a fixed width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn twice(comptime x: comptime_int) comptime_int { return x + x; }
        \\export fn start() u8 {
        \\    const y = comptime twice(1 << 200);
        \\    return if (y == twice(1 << 200) and y == 1 << 201) 42 else 1;
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\fn check(comptime T: type, a: T, b: T) u8 {
        \\    var x = a;
        \\    x *%= b;
        \\    if (x != -(1 << 270)) return 1;
        \\    x +|= 1 << 270;
        \\    return if (x == 0) 42 else 2;
        \\}
        \\export fn start() u8 { return comptime check(comptime_int, 1 << 140, -(1 << 130)); }
    , "start", 42);
}

test "wide locals accumulate across inline iterations and reject masked inputs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pack(x: u32) u8 {
        \\    var bits: u128 = 0;
        \\    inline for (0..4) |i| {
        \\        var part: u128 = x;
        \\        part |= i;
        \\        if ((part & 0xff000000) != 0) return 2;
        \\        bits |= part << (24 * i);
        \\    }
        \\    if (bits != 0xabcdefabcdeeabcdedabcdec) return 3;
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    if (pack(0xff000000) != 2) return 1;
        \\    return pack(0xabcdec);
        \\}
    , "start", 0);
}

test "inferred wide locals snapshot both words before conditional updates" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(x: u64, n: u7) u8 {
        \\    var a = @as(u128, x);
        \\    a <<= n;
        \\    const saved = a;
        \\    a ^= x;
        \\    a = x | a;
        \\    if (n == 64) a >>= 64;
        \\    if (a != x) return 1;
        \\    if (saved >> 64 != x) return 2;
        \\    return 0;
        \\}
        \\export fn start() u8 { return check(0x8123456789abcdef, 64); }
    , "start", 0);
}

test "truncate takes the low bits of a comptime integer larger than two words" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const n = 0x1234_abcdef0123456789_10203040506071ff;
        \\    const low: u64 = @truncate(n);
        \\    const signed: i9 = @truncate(n);
        \\    const pair: u128 = @truncate(n);
        \\    if (low != 0x10203040506071ff or signed != -1) return 1;
        \\    if (pair != 0xabcdef0123456789_10203040506071ff) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "truncate widens padded integers of the same signedness" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn widen(x: i3, y: u5) u8 {
        \\    const a: i9 = @truncate(x);
        \\    const b: u9 = @truncate(y);
        \\    if (a != -3 or b != 31) return 1;
        \\    const folded: i5 = @truncate(@as(i3, -4));
        \\    if (folded != -4) return 2;
        \\    return 0;
        \\}
        \\export fn start() u8 { return widen(-3, 31); }
    , "start", 0);
}

test "padded casts check and truncate at the logical boundary in IR and machine code" {
    inline for (.{ u9, u15, u17, u21, u29, u31, u33, u63 }) |T| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try s.begin(comptime std.fmt.comptimePrint(
            \\export fn f(x: u64, y: u64) u64 {{
            \\    const low: {0s} = @truncate(x);
            \\    const limit: {0s} = @intCast(y);
            \\    if (low > limit) return @clz(limit);
            \\    return low;
            \\}}
            \\export fn start() u64 {{ return f(0, 0); }}
        , .{@typeName(T)}), "start");
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const job = (try s.next(arena.allocator())).?;
        const replay = try job.input.prepareReplay();
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const page = try mapLeaf(job);
        defer std.posix.munmap(page);
        const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(page.ptr);
        const max: u64 = std.math.maxInt(T);
        for ([_]u64{ max, max + 1, max + 4, std.math.maxInt(u64) }) |x| {
            const low: T = @truncate(x);
            for ([_]T{ 0, 1, std.math.maxInt(T) }) |y| {
                const expected: u64 = if (low > y) @clz(y) else low;
                try testing.expectEqual(expected, try replay.execute(&.{ x, y }, &.{}, scratch, 4));
                try testing.expectEqual(expected, run(x, y));
            }
        }
        try testing.expectError(error.OutOfRange, replay.execute(&.{ 0, max + 1 }, &.{}, scratch, 4));
    }
}

test "byte swaps reverse only logical bytes and extend the new sign in IR and machine code" {
    inline for (.{ u24, i24, u40, i40, u48, i48, u56, i56 }) |T| {
        const bits = @bitSizeOf(T);
        const signed = @typeInfo(T).int.signedness == .signed;
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try s.begin(comptime std.fmt.comptimePrint(
            \\export fn f(input: u64) {0s} {{
            \\    const x: u{1d} = @truncate(input);
            \\    const y: {2s} = @bitCast(x);
            \\    return @byteSwap(y);
            \\}}
            \\export fn start() {0s} {{ return f(0); }}
        , .{ if (signed) "i64" else "u64", bits, @typeName(T) }), "start");
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const job = (try s.next(arena.allocator())).?;
        const replay = try job.input.prepareReplay();
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const page = try mapLeaf(job);
        defer std.posix.munmap(page);
        const run: *const fn (u64) callconv(.c) u64 = @ptrCast(page.ptr);
        const edges = [_]u64{ 0, 0x7f, 0x80, 0xff, 0x8123456789abcdef, std.math.maxInt(u64) };
        for (0..bits + edges.len) |i| {
            const x = if (i < bits) @as(u64, 1) << @intCast(i) else edges[i - bits];
            var expected: u64 = if (signed and x & 0x80 != 0) std.math.maxInt(u64) else 0;
            for (0..bits / 8) |j| expected = expected *% 256 + ((x >> @intCast(j * 8)) & 255);
            try testing.expectEqual(expected, try replay.execute(&.{x}, &.{}, scratch, 1));
            try testing.expectEqual(expected, run(x));
        }
    }
}

test "equal-width signed and unsigned byte swaps have distinct specializations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn swap(comptime T: type, x: T) T { return @byteSwap(x); }
        \\export fn start() u8 {
        \\    if (swap(u24, 128) != 8388608) return 1;
        \\    if (swap(i24, 128) != -8388608) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "signed byte swaps fold constants and preserve logical signs across private calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn swap(x: i24) i24 { return @byteSwap(x); }
        \\fn check(x: i32) u8 {
        \\    const y: i24 = @truncate(x);
        \\    if (y != -8388608) return 1;
        \\    if (swap(y) != 128) return 2;
        \\    if (@as(u24, @bitCast(swap(128))) != 0x800000) return 3;
        \\    const folded: i8 = @byteSwap(@as(i48, -1));
        \\    if (folded != -1) return 4;
        \\    if (@byteSwap(@as(i24, 128)) != -8388608) return 5;
        \\    return 0;
        \\}
        \\export fn start() u8 { return check(8388608); }
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 0 });
}

test "mutable padded accumulators keep their logical width at each store" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn accumulate(bytes: []const u8) u21 {
        \\    var x: u21 = bytes[0] & 7;
        \\    x <<= 6;
        \\    x |= bytes[1] & 63;
        \\    x *= 64;
        \\    x += bytes[2] & 63;
        \\    x <<= 6;
        \\    x |= bytes[3] & 63;
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    var x = accumulate(&.{0xf4, 0x8f, 0xbf, 0xbf});
        \\    if (x != 0x10ffff) return 1;
        \\    x >>= 16;
        \\    if (x != 16) return 2;
        \\    x -%= 17;
        \\    if (x != 0x1fffff) return 3;
        \\    x +%= 43;
        \\    return @intCast(x);
        \\}
    ;
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.NarrowingReturn, s.begin("fn f(y: u22) u32 { var x: u21 = 1; x += y; return x; } export fn start() u32 { return f(2); }", "start"));
    try tests.checkSource(&s, "export fn start() u32 { var x: u21 = 0x100000; x += 1; return @as(u20, @intCast(x)); }", "start", error.OutOfRange);
    const shift = "fn step(x: u21, y: u5) u21 { return x << y; } export fn start() u32 { return step(3, ";
    try tests.checkSource(&s, shift ++ "20); }", "start", 0x100000);
    try tests.checkSource(&s, shift ++ "21); }", "start", error.OutOfBounds);
    try testing.expectError(error.OutOfRange, s.begin("export fn start() u32 { return @as(u21, 1) >> 21; }", "start"));
}

test "padded arithmetic checks both logical and carrier overflow before widening" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ u9, u21, u33, u63 }) |T| {
        const max = std.fmt.comptimePrint("{d}", .{std.math.maxInt(T)});
        const prefix = "export fn start() u64 { var x: " ++ @typeName(T) ++ " = " ++ max ++ "; ";
        try testing.expectError(error.Overflow, s.begin("export fn start() u64 { return @as(" ++ @typeName(T) ++ ", " ++ max ++ ") + 1; }", "start"));
        inline for (.{ "x += 1;", "x *= 2;", "x *= x;", "x = 0; x -= 1;" }) |operation| {
            try tests.checkSource(&s, prefix ++ operation ++ " return x; }", "start", error.Overflow);
        }
        // Squaring this value leaves zero in the low half of the product.
        const half = 1 << (@sizeOf(T) * 4);
        const square = std.fmt.comptimePrint("x = {d}; x *= x; return x; }}", .{half});
        const trap = try s.compile(prefix ++ square, "start");
        defer s.gpa.free(trap);
        if (tests.native) try tests.execute(trap, .{ .signal = .ILL });

        try s.begin(comptime std.fmt.comptimePrint(
            \\export fn product(a: u64, b: u64) u64 {{
            \\    var x: {0s} = @truncate(a);
            \\    const y: {0s} = @truncate(b);
            \\    x *|= y;
            \\    if (x == {1s}) return x;
            \\    x *%= x;
            \\    x -|= 2;
            \\    x +|= 42;
            \\    return x;
            \\}}
            \\export fn start() u64 {{ return product(0, 0); }}
        , .{ @typeName(T), max }), "start");
        var arena = std.heap.ArenaAllocator.init(s.gpa);
        defer arena.deinit();
        const job = (try s.next(arena.allocator())).?;
        const replay = try job.input.prepareReplay();
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const page = if (tests.native) try mapLeaf(job) else null;
        defer if (tests.native) std.posix.munmap(page);
        const limit = std.math.maxInt(T);
        const inputs = [_]u64{ 0, 1, 2, half - 1, half, limit / 2, limit - 1, limit };
        for (inputs) |a| for (inputs) |b| {
            const product = @as(u128, a) * b;
            const expected: u64 = if (product >= limit) limit else @min(((product * product) & limit) -| 2 + 42, limit);
            try testing.expectEqual(expected, try replay.execute(&.{ a, b }, &.{}, scratch, 4));
            if (tests.native) {
                const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(page.ptr);
                try testing.expectEqual(expected, run(a, b));
            }
        };
        s.cancel();
    }
}

test "signed arithmetic agrees with unbounded products, sums and differences across every padded width" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for (1..64) |bits| {
        if (bits == 8 or bits == 16 or bits == 32) continue;
        var arena = std.heap.ArenaAllocator.init(s.gpa);
        defer arena.deinit();
        const source = try arena.allocator().printSentinel(
            \\export fn calc(a: i64, b: i64, op: u8) i64 {{
            \\    const x: i{0d} = @intCast(a);
            \\    const y: i{0d} = @intCast(b);
            \\    switch (op) {{
            \\        0 => return x + y, 1 => return x +% y, 2 => return x +| y,
            \\        3 => return x - y, 4 => return x -% y, 5 => return x -| y,
            \\        6 => return x * y, 7 => return x *% y, else => return x *| y,
            \\    }}
            \\}}
            \\export fn start() i64 {{ return calc(0, 0, 0); }}
        , .{bits}, 0);
        try s.begin(source, "start");
        const job = (try s.next(arena.allocator())).?;
        const replay = try job.input.prepareReplay();
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const page = if (tests.native) try mapLeaf(job) else null;
        defer if (tests.native) std.posix.munmap(page);
        const half = @as(i64, 1) << @intCast(bits - 1);
        const inputs = [_]i64{ -half, -half + 1, -half >> 1, -1, 0, half >> 1, half - 1 };
        for (inputs) |a| for (inputs) |b| {
            const wide: i128 = a;
            for ([_]i128{ wide + b, wide - b, wide * b }, 0..) |n, i| {
                const clamped = std.math.clamp(n, -half, half - 1);
                const wrapped = @mod(n + half, 2 * @as(i128, half)) - half;
                for ([_]i128{ n, wrapped, clamped }, 0..) |value, mode| {
                    const op: u8 = @intCast(i * 3 + mode);
                    const result = replay.execute(&.{ @bitCast(a), @bitCast(b), op }, &.{}, scratch, 32);
                    if (mode == 0 and n != clamped) {
                        try testing.expectError(error.Overflow, result);
                        continue;
                    }
                    const expected: i64 = @intCast(value);
                    try testing.expectEqual(expected, @as(i64, @bitCast(try result)));
                    if (tests.native) {
                        const run: *const fn (i64, i64, u8) callconv(.c) i64 = @ptrCast(page.ptr);
                        try testing.expectEqual(expected, run(a, b, op));
                    }
                }
            }
        };
        for ([_]i64{ -half - 1, half }) |bad| try testing.expectError(error.OutOfRange, replay.execute(&.{ @bitCast(bad), 0, 0 }, &.{}, scratch, 32));
        s.cancel();
    }
}

test "signed padded arithmetic checks, wraps and saturates at the logical sign bit" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ i4, i9, i21, i33, i63 }) |T| {
        const prefix = "fn f(x: " ++ @typeName(T) ++ ") i64 { return ";
        const call = std.fmt.comptimePrint("; }} export fn start() i64 {{ return f({d}); }}", .{std.math.minInt(T)});
        try tests.checkSource(&s, prefix ++ "x - 1" ++ call, "start", error.Overflow);
        try tests.checkSource(&s, prefix ++ "x -% 1" ++ call, "start", std.math.maxInt(T));
        try tests.checkSource(&s, prefix ++ "x *| -1" ++ call, "start", std.math.maxInt(T));
        try tests.checkSource(&s, prefix ++ "x *% 2" ++ call, "start", 0);
    }
}

test "scalar reversal crosses word boundaries in private calls and typed constants" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bits(comptime T: type, x: T, expected: T) bool { return @bitReverse(x) == expected; }
        \\fn bytes(comptime T: type, x: T, expected: T) bool { return @byteSwap(x) == expected; }
        \\export fn start() u8 {
        \\    if (!bits(i95, 1, -1 << 94)) return 1;
        \\    if (!bits(i140, -1 << 139, 1)) return 2;
        \\    if (!bits(u129, 1 << 64, 1 << 64)) return 3;
        \\    if (!bytes(i144, 1 << 64, 1 << 72)) return 4;
        \\    if (!bytes(u256, 1 << 120, 1 << 128)) return 5;
        \\    if (@bitReverse(@as(i140, 1)) != -1 << 139) return 6;
        \\    if (@byteSwap(@as(u144, 1 << 136)) != 1) return 7;
        \\    return 0;
        \\}
    , "start", 0);
    try testing.expectError(error.UnsupportedExpression, s.begin("export fn start() u8 { return if (@byteSwap(@as(u140, 1)) == 0) 1 else 0; }", "start"));
}

test "padded integers cannot inherit overflow flags or external ABI from their carrier" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const call = "export fn start() u32 { return f(1); }";
    try tests.checkSource(&s, "fn f(x: u24) u24 { return ~x; }" ++ call, "start", 0xfffffe);
    try tests.checkSource(&s, "fn f(x: i24) i24 { return ~x; } export fn start() i32 { return f(1); }", "start", 0xfffffffe);
    try tests.checkSource(&s, "fn f(x: u24) u24 { return x << 1; }" ++ call, "start", 2);
    try tests.checkSource(&s, "fn f(x: u24) u24 { return x + 1; }" ++ call, "start", 2);
    try tests.checkSource(&s, "fn f(x: u24) u24 { return x -% 1; }" ++ call, "start", 0);
    try tests.checkSource(&s, "fn f(x: u24) u24 { return x *| 2; }" ++ call, "start", 2);
    try tests.checkSource(&s, "fn f(x: u24) u24 { return @addWithOverflow(x, 0xffffff)[0]; }" ++ call, "start", 0);
    try tests.checkSource(&s, "fn f(x: u24) u24 { return @intFromFloat(@as(f32, @floatFromInt(x))); }" ++ call, "start", 1);
    try tests.checkSource(&s, "fn f(x: f32) u24 { return @intFromFloat(x); } export fn start() u32 { return f(0x1p24); }", "start", error.OutOfRange);
    inline for (.{ "u1", "u23", "u25", "u47", "u63" }) |ty| {
        try testing.expectError(error.UnsupportedExpression, s.begin("fn f(x: " ++ ty ++ ") u64 { return @byteSwap(x); } export fn start() u64 { return f(1); }", "start"));
    }
    try testing.expectError(error.UnsupportedSignature, s.begin("extern fn f(u21) u32;" ++ call, "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin("extern fn f(i24) u32;" ++ call, "start"));
    try tests.checkSource(&s, "fn f(x: i32) i24 { return @intCast(x); } export fn start() i32 { return f(-8388609); }", "start", error.OutOfRange);
    try testing.expectError(error.UnsupportedSignature, s.begin("extern fn f(i12) callconv(.c) u32;" ++ call, "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin("export fn f(x: i12) callconv(.c) u32 { return @intCast(x); }" ++ call, "start"));
    try tests.checkSource(&s, "fn f(x: i3) i3 { return @addWithOverflow(x, 1)[0]; } export fn start() i32 { return f(3); }", "start", 0xfffffffc);
    try testing.expectError(error.UnsupportedSignature, s.begin("export fn f(x: u32) u29 { return @truncate(x); }" ++ call, "start"));
    try tests.checkSource(&s, "fn f(x: u65) u32 { return @truncate(x); }" ++ call, "start", 1);
    try tests.checkSource(&s, "fn f(x: u129) u32 { return @truncate(x); }" ++ call, "start", 1);
    try testing.expectError(error.UnsupportedSignature, s.begin("extern fn f(u129) u32;" ++ call, "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin("export fn f(x: u129) u32 { return @truncate(x); }" ++ call, "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin("extern fn f(u32) u129;" ++ call, "start"));
    try tests.checkSource(&s, "fn f(x: i21) u32 { return @intCast(x); }" ++ call, "start", 1);
    try testing.expectError(error.NarrowingReturn, s.begin("fn f(x: u22) u21 { return x; }" ++ call, "start"));
    try testing.expectError(error.ArgumentOutOfRange, s.begin("fn f(x: u21) u32 { return x; } export fn start() u32 { return f(0x200000); }", "start"));
    const dependent = "fn f(comptime n: usize, x: @Int(.unsigned, n * 7)) u64 { return x; } export fn start() u64 { return f(";
    inline for (.{ "0, 1", "1, -1", "1, 128", "3, 0x200000", "9, 0x8000000000000000" }) |args| {
        try testing.expectError(error.ArgumentOutOfRange, s.begin(dependent ++ args ++ "); }", "start"));
    }
    const trap = try s.compile("fn f(x: u32) u21 { return @intCast(x); } export fn start() u32 { return f(0x200000); }", "start");
    defer testing.allocator.free(trap);
    if (tests.native) try tests.execute(trap, .{ .signal = .ILL });
}

test "C integer conversions check sign changes even at equal width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.NarrowingReturn, s.begin("fn f(x: c_uint) c_int { return x; } export fn start() c_int { return f(0); }", "start"));
    try testing.expectError(error.NarrowingReturn, s.begin("fn f(x: c_int) c_uint { return x; } export fn start() c_uint { return f(0); }", "start"));
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\export fn sum(a: c_int, b: c_uint, c: c_char, d: c_ushort) c_long {
        \\    return @as(c_long, @as(c_uint, @intCast(a))) + @as(c_int, @intCast(b)) + c + d;
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    try testing.expectEqual(2 * 0x7fffffff - 128 + 65535, try f.execute(&.{ 0x7fffffff, 0x7fffffff, 0x80, 65535 }, &.{}, scratch, 1));
    try testing.expectError(error.OutOfRange, f.execute(&.{ 0xffffffff, 0, 0, 0 }, &.{}, scratch, 1));
    try testing.expectError(error.OutOfRange, f.execute(&.{ 0, 0x80000000, 0, 0 }, &.{}, scratch, 1));
}

test "C calls extend narrow arguments and exported results by declared sign" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\extern fn leaf(c_char, c_ushort, c_short) callconv(.c) c_short;
        \\export fn relay(x: c_char) c_short { return leaf(x, 65535, -321); }
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    try testing.expectEqual(.signed, f.result_extension.?);
    const call = f.values[f.values.len - 1].kind.call;
    try testing.expect(call.abi.signed.isSet(0));
    try testing.expect(!call.abi.signed.isSet(1));
    try testing.expect(call.abi.signed.isSet(2));
}

test "signed bit interpretation and unsigned magnitude agree with Zig Debug" {
    inline for (.{ u8, u16, u32, u64 }) |U| {
        const T = @Int(.signed, @bitSizeOf(U));
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try s.begin(comptime std.fmt.comptimePrint(
            \\export fn magnitude(bits: {0s}) {0s} {{
            \\    const x: {1s} = @bitCast(bits);
            \\    return @abs(x);
            \\}}
            \\export fn start() {0s} {{ return magnitude(0); }}
        , .{ @typeName(U), @typeName(T) }), "start");
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const job = (try s.next(arena.allocator())).?;
        const page = try mapLeaf(job);
        defer std.posix.munmap(page);
        const run: *const fn (U) callconv(.c) U = @ptrCast(page.ptr);
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const sign = @as(U, 1) << (@bitSizeOf(U) - 1);
        for (0..256) |i| {
            const bits: U = @as(U, @intCast(i)) * (std.math.maxInt(U) / 255);
            for ([_]U{ bits, sign +% bits }) |x| {
                const expected = @abs(@as(T, @bitCast(x)));
                try testing.expectEqual(expected, try job.input.execute(&.{x}, &.{}, scratch, 1));
                try testing.expectEqual(expected, run(x));
            }
        }
    }
}

test "bit casts and abs preserve known values, inferred destinations and checked effects" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn bits(x: i8) u8 { return @bitCast(x); }
        \\export fn start() u8 {
        \\    const a: u8 = @abs(@as(i16, -128));
        \\    const b: i8 = @as(i16, @bitCast(@as(u16, 65535)));
        \\    if (a != 128 or b != -1 or @abs(-42) != 42) return 1;
        \\    if (@as(u64, @bitCast(@as(i64, -1))) != 18446744073709551615) return 2;
        \\    return @abs(bits(@bitCast(a)));
        \\}
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 128 });
    const trap = try s.compile("fn f(x: u8) u0 { return @abs(@as(u0, @bitCast(@as(u0, @intCast(x))))); } export fn start() u8 { return f(1); }", "start");
    defer testing.allocator.free(trap);
    if (tests.native) try tests.execute(trap, .{ .signal = .ILL });
}

test "inferred bit casts and signed abs evaluate each operand once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\extern fn read(u8) u8;
        \\export fn start() u8 {
        \\    var x: i8 = @bitCast(read(1));
        \\    const first = @abs(x);
        \\    x = @bitCast(read(2));
        \\    return first + @abs(x) + @abs(@as(i8, @bitCast(read(3))));
        \\}
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    try testing.expectEqual(134, try f.execute(&.{}, &.{
        .{ .arguments = &.{1}, .result = 128 },
        .{ .arguments = &.{2}, .result = 5 },
        .{ .arguments = &.{3}, .result = 255 },
    }, scratch, 1));
}

test "byte array bit casts snapshot the bytes in target order and evaluate initializers once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\extern fn read(u8) u8;
        \\fn decode(x: u8) i16 {
        \\    var bytes = [_]u8{ x, 0x80 };
        \\    const before: i16 = @bitCast(bytes);
        \\    bytes[1] = 1;
        \\    if (@as(u16, @bitCast(bytes)) != 0x123) unreachable;
        \\    return before;
        \\}
        \\export fn start() u32 {
        \\    const signed = comptime decode(0x23);
        \\    if (signed != -32733) return 0;
        \\    const bytes = [_]i8{ -1, -2 };
        \\    if (@as(u16, @bitCast(bytes)) != 0xfeff) return 0;
        \\    return @bitCast([_]u8{ read(1), 0x56, 0x34, read(2) });
        \\}
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    var cells: [6]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const bytes = s.state.building.data.values()[0];
    const address = try mem.input(bytes.bytes, bytes.alignment);
    try testing.expectEqual(0x92345678, try f.executeMemory(&.{}, &.{
        .{ .arguments = &.{1}, .result = 0x78 },
        .{ .arguments = &.{2}, .result = 0x92 },
    }, scratch, 8, &mem, &.{address}));
}

test "nested array bit casts concatenate logical bits in row order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bits(a: [2][3]bool) u6 { return @bitCast(a); }
        \\export fn start() u8 {
        \\    const a: [2][3]bool = .{ .{ true, false, false }, .{ false, true, true } };
        \\    const result = comptime bits(a);
        \\    if (result != 0b110_001) return 0;
        \\    return bits(a);
        \\}
    , "start", 0b110_001);
    try testing.expectError(error.InvalidBitCast, s.begin(
        \\export fn start() u16 {
        \\    const a: [1][2]bool = .{.{ true, false }};
        \\    return @bitCast(a);
        \\}
    , "start"));
    try tests.checkSource(&s,
        \\fn check() bool {
        \\    const a: [2][1][3]u12 = .{
        \\        .{.{ 0x321, 0x654, 0x987 }},
        \\        .{.{ 0xcba, 0xfed, 0x81a }},
        \\    };
        \\    const n: u72 = @bitCast(a);
        \\    const signed: i72 = @bitCast(a);
        \\    return n == 0x81a_fed_cba_987_654_321 and signed < 0;
        \\}
        \\export fn start() u8 {
        \\    if (!comptime check()) return 0;
        \\    return @intFromBool(check());
        \\}
    , "start", 1);
}

test "padded integer bit casts load only the bytes in the array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(x: u8) u24 { return @bitCast([_]u8{x, 0x56, 0x34}); }
        \\fn signed(x: u8) i24 { return @bitCast([_]u8{1, 0, x}); }
        \\fn wide(x: u8) u56 { return @bitCast([_]u8{1, 2, 3, 4, 5, 6, x}); }
        \\export fn start() u8 {
        \\    const small = comptime read(0x12);
        \\    const big = comptime wide(0xf7);
        \\    if (small != 0x345612 or read(0x12) != small) return 1;
        \\    if (big != 0xf7060504030201 or wide(0xf7) != big) return 2;
        \\    if (signed(128) != -8388607 or signed(127) != 8323073) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "array bit casts regroup disjoint rows and split a wide product" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn read(input: []const u8) bool {
        \\    const words: Words = @bitCast([_][4]u8{ input[0..4].*, input[input.len - 4 ..][0..4].* });
        \\    return words[0] == 0x67452301 and words[1] == 0xefcdab89;
        \\}
        \\export fn start() u8 { return @intFromBool(read(&.{ 1, 35, 69, 103, 0, 137, 171, 205, 239 })); }
    ;
    try tests.checkSource(&s, "const Words = [2]u32;\n" ++ source, "start", 1);
    try testing.expectError(error.InvalidBitCast, s.begin("const Words = [3]u32;\n" ++ source, "start"));
    try tests.checkSource(&s,
        \\fn fold(a: u64, b: u64) u64 {
        \\    const words: [2]u64 = @bitCast(@as(u128, a) *% b);
        \\    return words[0] + words[1] * 10;
        \\}
        \\export fn start() u8 { return @intCast(fold(0x8000000000000001, 4)); }
    , "start", 24);
}

test "array bit casts regroup native bytes into independent storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(bytes: [12]u8) u8 {
        \\    const words: [3]u32 = @bitCast(bytes);
        \\    if (words[0] != 0x12345678 or words[1] != 0xabcdef00) return 1;
        \\    return @truncate(words[2]);
        \\}
        \\export fn start() u8 {
        \\    var a = [3]u32{ 0x12345678, 0xabcdef00, 42 };
        \\    const bytes: [12]u8 = @bitCast(a);
        \\    a[0] = 0;
        \\    if (bytes[0] != 0x78 or bytes[7] != 0xab) return 2;
        \\    return read(bytes);
        \\}
    , "start", 42);
}

test "scalar bit casts initialize independent byte arrays once in native order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(p: *u8) u32 {
        \\    p.* += 1;
        \\    return 0xf1ab2300 | @as(u32, p.*);
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 6;
        \\    const a: [4]u8 = @bitCast(next(&n));
        \\    var b: [4]u8 = a;
        \\    var c: [4]u8 = @bitCast(next(&n));
        \\    if (n != 8 or b[0] != 7 or c[0] != 8) return 1;
        \\    b[1] = 0;
        \\    c[0] = 0;
        \\    if (a[0] != 7 or a[1] != 0x23 or a[2] != 0xab or a[3] != 0xf1) return 2;
        \\    const odd: [3]u8 = @bitCast(@as(i24, -4660));
        \\    if (odd[0] != 0xcc or odd[1] != 0xed or odd[2] != 0xff) return 3;
        \\    const f: [4]u8 = @bitCast(@as(f32, -1.5));
        \\    if (f[2] != 0xc0 or f[3] != 0xbf) return 4;
        \\    return 42;
        \\}
    , "start", 42);
    inline for (.{ "u25", "i31", "u16", "u64" }) |ty| {
        try testing.expectError(error.InvalidBitCast, s.begin("export fn start() u8 { const a: [4]u8 = @bitCast(@as(" ++ ty ++ ", 1)); return a[0]; }", "start"));
    }
}

test "byte array bit casts require the exact destination bit count" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "[1]u8{1}", "[3]u8{1,2,3}" }) |expr| {
        try testing.expectError(error.InvalidBitCast, s.begin("export fn start() u16 { return @bitCast(" ++ expr ++ "); }", "start"));
    }
    try testing.expectError(error.InvalidBitCast, s.begin("export fn start() u8 { return @as(u7, @bitCast([1]u8{1})); }", "start"));
    try testing.expectError(error.InvalidBitCast, s.begin("export fn start() u16 { const a = [_]u8{1,2}; return @bitCast(a[0..]); }", "start"));
    try s.begin("export fn start() u8 { return @as(u0, @bitCast([0]u8{})); }", "start");
}

test "bitCast blames the operand for invalid sources and the call for invalid destinations and widths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const packed_decl = "const P = packed struct { x: u7 }; ";
    for ([_]struct { [:0]const u8, []const u8 }{
        .{ "export fn start() u8 { return @bitCast(1); }", "root.zig:1:40: error: cannot @bitCast from 'comptime_int'\n" },
        .{ "export fn start() u8 { const x: error{} = undefined; return @bitCast(x); }", "root.zig:1:70: error: cannot @bitCast from 'error{}'\n" },
        .{ "export fn start() u8 { const x: void = undefined; return @bitCast(x); }", "root.zig:1:58: error: @bitCast size mismatch: destination type 'u8' has 8 bits but source type 'void' has 0 bits\n" },
        .{ "export fn start() void { _ = @as(comptime_int, @bitCast(@as(u8, 1))); }", "root.zig:1:48: error: cannot @bitCast to 'comptime_int'\n" },
        .{ "export fn start(x: *u8) usize { return @bitCast(x); }", "root.zig:1:49: error: cannot @bitCast from '*u8'\nroot.zig:1:49: note: use @intFromPtr to cast to 'usize'\n" },
        .{ "export fn start(x: usize) void { const p: *u8 = @bitCast(x); _ = p; }", "root.zig:1:49: error: cannot @bitCast to '*u8'\nroot.zig:1:49: note: use @ptrFromInt to cast from 'usize'\n" },
        .{ packed_decl ++ "export fn start() u8 { return @bitCast(P{ .x = 3 }); }", "root.zig:1:66: error: @bitCast size mismatch: destination type 'u8' has 8 bits but source type 'root.P' has 7 bits\nroot.zig:1:18: note: struct declared here\n" },
        .{ packed_decl ++ "export fn start() u8 { const p: P = @bitCast(@as(u8, 1)); return p.x; }", "root.zig:1:72: error: @bitCast size mismatch: destination type 'root.P' has 7 bits but source type 'u8' has 8 bits\nroot.zig:1:18: note: struct declared here\n" },
    }) |case| {
        _ = try s.requestLibrary("root.zig");
        try testing.expectError(error.InvalidBitCast, s.supply(case[0]));
        var buf: [256]u8 = undefined;
        var w = std.Io.Writer.fixed(&buf);
        try s.diagnostic.?.write(&w);
        try testing.expectEqualStrings(case[1], w.buffered());
    }
    try tests.checkSource(&s, packed_decl ++ "export fn start() u8 { const p: P = @bitCast(@as(u7, 71)); return @as(u7, @bitCast(p)); }", "start", 71);
}

test "bitCast checks explicit enum tags only on reached paths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const E = enum(u8) { a = 1, b = 9 }; export fn start() u8 { ";
    try testing.expectError(error.InvalidEnumTag, s.begin(head ++ "const e: E = @bitCast(@as(u8, 0)); return @backingInt(e); }", "start"));
    try testing.expectEqualStrings("enum 'root.E' has no tag with value '0'", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "const e: E = @bitCast(@as(u8, undefined)); return @backingInt(e); }", "start"));
    try testing.expectEqual(head.len + "const e: E = @bitCast(".len + 1, s.diagnostic.?.location.column);
    try tests.checkSource(&s, head ++ "if (false) { _ = @as(E, @bitCast(@as(u8, 0))); } const e: E = @bitCast(@as(u8, 9)); return @backingInt(e); }", "start", 9);
    try tests.checkSource(&s, "const E = enum(u8) { a = 1, _ }; export fn start() u8 { const e: E = @bitCast(@as(u8, 31)); return @backingInt(e); }", "start", 31);
}

test "bitCast checks the nominal destination and lowers the same operand once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct { x: u7 };
        \\fn next(count: *u8) u7 {
        \\    count.* += 1;
        \\    return 71;
        \\}
        \\export fn start() u8 {
        \\    var count: u8 = 0;
        \\    const p: P = @bitCast(next(&count));
        \\    return count + p.x;
        \\}
    , "start", 72);
}

test "bit cast in a labeled switch arm uses the generic result type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn convert(T: type, x: u1) T {
        \\    return switch (@typeInfo(T)) {
        \\        .bool, .int => result: {
        \\            var int: u1 = 0;
        \\            int |= x;
        \\            break :result @bitCast(int);
        \\        },
        \\        else => false,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return if (convert(bool, 1) and !convert(bool, 0)) 42 else 0;
        \\}
    , "start", 42);
}

test "array field defaults evaluate each element before storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct { a: [2]u32 = .{ 1 << 29, 6 * 7 } };
        \\    const s: S = .{};
        \\    return if (s.a[0] == 0x20000000) @intCast(s.a[1]) else 0;
        \\}
    , "start", 42);
}

test "enum field defaults check the backing integer against the field type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn start() u8 { const S = struct { tag: enum(u16) { a";
    const suffix =
        \\ } = @fromBackingInt(@intCast(999)) };
        \\    const s: S = .{};
        \\    return if (@backingInt(s.tag) == 999) 42 else 0;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ ", _" ++ suffix, "start", 42);
    try testing.expectError(error.InvalidEnumTag, s.begin(prefix ++ suffix, "start"));
}

test "a reflected tagged union result carries its tag and payload into a field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type, n: u64) T {
        \\    return @unionInit(T, "b", n);
        \\}
        \\export fn start() u8 {
        \\    const S = struct { u: union(enum(u2)) { a: u64, b: u64, c: noreturn } };
        \\    var s: S = undefined;
        \\    inline for (@typeInfo(S).@"struct".field_names, @typeInfo(S).@"struct".field_types) |name, T| {
        \\        @field(s, name) = make(T, 42);
        \\    }
        \\    if (@backingInt(s.u) != 1) return 0;
        \\    return @intCast(s.u.b);
        \\}
    , "start", 42);
}

test "inline union defaults with a byte-sized backing and uninhabited arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct { u: union(enum(u1)) { a: noreturn, b: void } = .{ .b = {} }, x: u8 = 41 };
        \\    const s: S = .{};
        \\    if (@sizeOf(S) != 1 or s.u == .a or s.u != .b) return 0;
        \\    return s.x + @as(u8, @backingInt(s.u));
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct { u: union(enum(u1)) { a: void, b: void } = .{ .b = {} }, x: u8 = 41 };
        \\    const s: S = .{};
        \\    if (@sizeOf(S) != 2 or s.u == .a or s.u != .b) return 0;
        \\    return s.x + @as(u8, @backingInt(s.u));
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const U = union(enum(u1)) { a: void, b: void };
        \\fn read(comptime T: type, u: T) u8 { return @backingInt(u); }
        \\export fn start() u8 {
        \\    const S = struct { u: union(enum(u1)) { a: noreturn, b: void } = .{ .b = {} } };
        \\    const s: S = .{};
        \\    return read(U, s.u);
        \\}
    , "start"));
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct { u: union(enum(u2)) { a: u64, b: u64, c: noreturn } = .{ .b = 42 } };
        \\    const s: S = .{};
        \\    if (@backingInt(s.u) != 1) return 0;
        \\    return @intCast(s.u.b);
        \\}
    , "start", 42);
}

test "packed field defaults use the declared backing layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        flags: packed struct(u8) { n: u5, kind: enum(u3) { a, b } } = .{ .n = 10, .kind = .b },
        \\        bits: packed union { n: u16, x: f16 } = .{ .x = 1.5 },
        \\    };
        \\    const s: S = .{};
        \\    if (@as(u16, @bitCast(s.bits)) != 0x3e00) return 0;
        \\    return @bitCast(s.flags);
        \\}
    , "start", 42);
}

test "wide field defaults preserve both words" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "lib.zig", .bytes = "pub const File = struct { fd: i32 };" },
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Runtime = struct { wall: i96 = -5, file: ?lib.File = null };
        \\fn read(r: Runtime) u8 { return if (r.wall == -5) 43 else 0; }
        \\export fn start() u8 { return read(.{}); }
        },
    }, "start", 43);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct { tag: enum(u128) { a, b = 1 << 90, _ } = .b };
        \\    var s: S = .{};
        \\    if (@backingInt(s.tag) != 1 << 90) return 0;
        \\    const copy = s;
        \\    s.tag = .a;
        \\    return if (@backingInt(s.tag) == 0 and @backingInt(copy.tag) == 1 << 90) 42 else 1;
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct { x: f80 = -1.5 };
        \\    const s: S = .{};
        \\    return if (@as(u80, @bitCast(s.x)) == 0xbfffc000000000000000) 42 else 0;
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct { n: u128 = (1 << 80) | 23 };
        \\    const s: S = .{};
        \\    return if (s.n == 0x100000000000000000017) 42 else 0;
        \\}
    , "start", 42);
    const read =
        \\fn read(comptime xs: []const union(enum) { n: u64, bytes: []const u8 }) u64 {
        \\    return xs[0].n + 2 * xs[1].n;
        \\}
    ;
    try tests.checkSource(&s, read ++
        \\export fn start() u64 {
        \\    const S = struct { n: u128 = (17 << 64) | 8 };
        \\    const s: S = .{};
        \\    return read(&.{ .{ .n = @truncate(s.n) }, .{ .n = @intCast(s.n >> 64) } });
        \\}
    , "start", 42);
    try testing.expectError(error.RuntimeArgument, s.compile(read ++
        \\fn run(n: u64) u64 {
        \\    const S = struct { n: u128 };
        \\    const s: S = .{ .n = n };
        \\    return read(&.{ .{ .n = @truncate(s.n) }, .{ .n = 1 } });
        \\}
        \\export fn start() u64 { return run(40); }
    , "start"));
}

test "comptime projections of mixed record defaults keep the active union field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn read(comptime xs: []const union(enum) { n: u64, bytes: []const u8 }) u64 {
        \\    return xs[0].n + xs[1].n + xs[2].n + xs[3].n + xs[4].n + xs[5].n;
        \\}
        \\export fn start() u64 {
        \\    const S = struct {
        \\        a: [2]u32 = .{ 99, 3 },
        \\        v: @Vector(2, u32) = .{ 5, 88 },
        \\        r: struct { q: u64 } = .{ .q = 7 },
        \\        p: packed struct(u8) { x: u5, y: u3 } = .{ .x = 17, .y = 6 },
        \\        u: union(enum(u2)) { a: u64, b: u64, c: noreturn } = .{ .b = 20 },
        \\    };
        \\    const s: S = .{};
        \\    return read(&.{ .{ .n = s.a[1] }, .{ .n = s.v[0] }, .{ .n = s.r.q },
        \\        .{ .n = s.p.y }, .{ .n = @backingInt(s.u) }, .{ .n = s.u.
    ;
    try tests.checkSource(&s, source ++ "b } }); }", "start", 42);
    try testing.expectError(error.InactiveUnionField, s.compile(source ++ "a } }); }", "start"));
}

test "integer bit casts require equal logical widths and abs returns unsigned" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "1", "false", "@as(u0, 0)", "@as(u7, 1)", "@as(i16, 1)" }) |expr| {
        try testing.expectError(error.InvalidBitCast, s.begin("export fn start() u8 { return @bitCast(" ++ expr ++ "); }", "start"));
    }
    try tests.checkSource(&s, "export fn start() u8 { return @as(u1, @bitCast(true)); }", "start", 1);
    try tests.checkSource(&s, "export fn start() u8 { const b: bool = @bitCast(@as(i1, -1)); _ = @as(void, @bitCast(@as(u0, 0))); return @intFromBool(b); }", "start", 1);
    try testing.expectError(error.UnsupportedExpression, s.begin("export fn start() u8 { return @abs(true); }", "start"));
    try testing.expectError(error.NarrowingReturn, s.begin("fn f(x: i8) i8 { return @abs(x); } export fn start() i8 { return f(1); }", "start"));
}

test "sub-byte locals do not inherit byte ranges or operations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.OutOfRange, s.begin("export fn start() u8 { var x: u5 = 32; _ = &x; return x; }", "start"));
    try testing.expectError(error.NarrowingReturn, s.begin("fn f(a: u8) u8 { var x: u3 = a; _ = &x; return x; } export fn start() u8 { return f(1); }", "start"));
    try tests.checkSource(&s, "export fn start() u8 { var x: u3 = 7; _ = &x; return ~x; }", "start", 0);
    try tests.checkSource(&s, "export fn start() u8 { var x: u3 = 7; _ = &x; return x << 1; }", "start", 6);
    try testing.expectError(error.UnsupportedExpression, s.begin("export fn start() u8 { var x: u3 = 7; _ = &x; return @byteSwap(x); }", "start"));
}

test "bit reversal moves each input bit within the logical width" {
    inline for (0..8) |bits| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try s.begin(comptime std.fmt.comptimePrint(
            \\export fn f(input: u8) u8 {{
            \\    var x: u{0d} = @truncate(input);
            \\    x = @bitReverse(x);
            \\    return x;
            \\}}
            \\export fn start() u8 {{ return f(0); }}
        , .{bits}), "start");
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const job = (try s.next(arena.allocator())).?;
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const replay = try job.input.prepareReplay();
        for (0..1 << bits) |x| {
            var expected: usize = 0;
            for (0..bits) |i| expected = expected * 2 + ((x >> @intCast(i)) & 1);
            try testing.expectEqual(expected, try replay.execute(&.{x}, &.{}, scratch, 1));
        }
    }
}

test "bit reversal preserves count types and folds typed constants" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn f(x: u64) u8 {
        \\    const a: u7 = @bitReverse(@popCount(x));
        \\    if (@clz(a) != 1) return 1;
        \\    const b: u2 = @bitReverse(@as(u5, 16));
        \\    if (b != 1) return 2;
        \\    const z: u0 = @byteSwap(@bitReverse(@as(u0, 0)));
        \\    if (z != 0) return 3;
        \\    return a;
        \\}
        \\export fn start() u8 { return f(9); }
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 32 });
}

test "sub-byte compound assignments agree with wider arithmetic and Zig for every pair" {
    inline for (.{ u1, u2, u3, u4, u5, u6, u7 }) |T| try checkSubbyte(T);
}

fn checkSubbyte(comptime T: type) !void {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const max = std.math.maxInt(T);
    inline for (.{ "+", "-", "*", "+%", "-%", "*%", "+|", "-|", "*|" }, 0..) |symbol, op| {
        var s = Session.init(heap.allocator());
        defer s.deinit();
        try s.begin(comptime std.fmt.comptimePrint(
            \\export fn calc(a: u8, b: u8) u16 {{
            \\    var x: {0s} = @intCast(a);
            \\    const y: {0s} = @intCast(b);
            \\    x {1s}= y;
            \\    return x;
            \\}}
            \\export fn start() u16 {{ return calc(0, 0); }}
        , .{ @typeName(T), symbol }), "start");
        var arena = std.heap.ArenaAllocator.init(s.gpa);
        defer arena.deinit();
        const job = (try s.next(arena.allocator())).?;
        const replay = try job.input.prepareReplay();
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const page = if (tests.native) try mapLeaf(job) else null;
        defer if (tests.native) std.posix.munmap(page);
        for (0..max + 1) |a| for (0..max + 1) |b| {
            const x: T = @intCast(a);
            const y: T = @intCast(b);
            const exact: i16 = switch (op % 3) {
                0 => @as(i16, x) + y,
                1 => @as(i16, x) - y,
                2 => @as(i16, x) * y,
                else => unreachable,
            };
            const actual = replay.execute(&.{ a, b }, &.{}, scratch, 1);
            if (op < 3 and (exact < 0 or exact > max)) {
                try testing.expectError(error.Overflow, actual);
                continue;
            }
            const expected: u16 = @intCast(if (op < 6) @mod(exact, max + 1) else std.math.clamp(exact, 0, max));
            const zig: T = switch (op) {
                0 => x + y,
                1 => x - y,
                2 => x * y,
                3 => x +% y,
                4 => x -% y,
                5 => x *% y,
                6 => x +| y,
                7 => x -| y,
                8 => x *| y,
                else => unreachable,
            };
            try testing.expectEqual(expected, zig);
            try testing.expectEqual(expected, try actual);
            if (tests.native) {
                const run: *const fn (u8, u8) callconv(.c) u16 = @ptrCast(page.ptr);
                try testing.expectEqual(expected, run(x, y));
            }
        };
    }
}

test "sub-byte subtraction evaluates each operand once in source order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\extern fn read(u8) u8;
        \\export fn start() u8 {
        \\    return @as(u3, @intCast(read(1))) -% @as(u5, @intCast(read(2)));
        \\}
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    try testing.expectEqual(17, try f.execute(&.{}, &.{
        .{ .arguments = &.{1}, .result = 3 },
        .{ .arguments = &.{2}, .result = 18 },
    }, scratch, 1));
}

test "sub-byte overflow traps before widening and rejects overflowing constants" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "127 + x", "0 - x", "16 * x" }) |expr| {
        try testing.expectError(error.Overflow, s.begin("export fn start() u8 { const x: u7 = 16; return " ++ expr ++ "; }", "start"));
        const trap = try s.compile("export fn start() u8 { var x: u7 = 16; _ = &x; return " ++ expr ++ "; }", "start");
        defer testing.allocator.free(trap);
        if (tests.native) try tests.execute(trap, .{ .signal = .ILL });
    }
    const image = try s.compile(
        \\export fn start() u8 {
        \\    var x: u5 = 30;
        \\    x += 1;
        \\    if (x != 31 or @clz(x +% 1) != 5) return 1;
        \\    const y = @as(u3, 7) +% 1;
        \\    return (x - y) +| 1;
        \\}
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 31 });
}

test "signed operations agree with Zig on every byte pair and wider boundaries" {
    inline for (.{ i8, i16, i32, i64 }) |T| try checkSigned(T);
}

fn checkSigned(comptime T: type) !void {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const U = @Int(.unsigned, @bitSizeOf(T));
    const edges = [_]T{ std.math.minInt(T), -7, -3, -1, 0, 1, 3, 7, @bitSizeOf(T) - 1, std.math.maxInt(T) };
    const inputs = if (T == i8) blk: {
        var all: [256]i8 = undefined;
        for (&all, 0..) |*v, i| v.* = @bitCast(@as(u8, @intCast(i)));
        break :blk all;
    } else edges;
    inline for (.{ "x +| y", "x -| y", "x *| y", "x << @intCast(y)", "x >> @intCast(y)", "@divTrunc(x,y)", "@divFloor(x,y)", "@rem(x,y)", "@mod(x,y)", "@divCeil(x,y)" }, 0..) |expr, op| {
        var s = Session.init(heap.allocator());
        defer s.deinit();
        try s.begin("export fn calc(x: " ++ @typeName(T) ++ ", y: " ++ @typeName(T) ++ ") i64 { return " ++ expr ++ "; } export fn start() i64 { return calc(1, 1); }", "start");
        var arena = std.heap.ArenaAllocator.init(s.gpa);
        defer arena.deinit();
        const job = (try s.next(arena.allocator())).?;
        const replay = try job.input.prepareReplay();
        const page = try mapLeaf(job);
        defer std.posix.munmap(page);
        const run: *const fn (T, T) callconv(.c) i64 = @ptrCast(page.ptr);
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        for (inputs) |x| for (inputs) |y| {
            if ((op == 3 or op == 4) and (y < 0 or y >= @bitSizeOf(T))) continue;
            const args = [_]u64{ @as(U, @bitCast(x)), @as(U, @bitCast(y)) };
            if (op >= 5 and (y == 0 or (x == std.math.minInt(T) and y == -1))) {
                try testing.expectError(if (y == 0) error.DivisionByZero else error.Overflow, replay.execute(&args, &.{}, scratch, 1));
                continue;
            }
            const expected: i64 = switch (op) {
                0 => x +| y,
                1 => x -| y,
                2 => x *| y,
                3 => x << @intCast(y),
                4 => x >> @intCast(y),
                5 => @divTrunc(x, y),
                6 => @divFloor(x, y),
                7 => @rem(x, y),
                8 => @mod(x, y),
                9 => @intCast(-@divFloor(-@as(i128, x), y)),
                else => unreachable,
            };
            if (T != i8) try testing.expectEqual(@as(u64, @bitCast(expected)), try replay.execute(&args, &.{}, scratch, 1));
            try testing.expectEqual(expected, run(x, y));
        };
    }
}

test "inline comptime shift counts fit the Debug compiler stack" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn a() comptime_int { return 2; }
        \\inline fn b() comptime_int { return 1 << (a() - 1); }
        \\inline fn c() comptime_int { return 1 << (b() + 0); }
        \\inline fn d() comptime_int { return 1 << (c() - 2); }
        \\inline fn e() comptime_int { return 1 << (d() - 1); }
        \\inline fn f() comptime_int { return 1 << (e() - 5); }
        \\inline fn g() comptime_int { return 1 << (f() - 1); }
        \\export fn answer() u16 { return g(); }
    , "answer", 128);
}

test "nested counts drive signed shifts, saturation and division before widening" {
    inline for (.{ i8, i16, i32, i64, isize }) |T| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        const source = comptime std.fmt.comptimePrint(
            \\export fn calc(x: {0s}, y: {0s}) i64 {{
            \\    const n = @clz(@popCount(y));
            \\    const a = (x +| y) -| (x >> n);
            \\    const b = (a *| y) << @ctz(@popCount(x));
            \\    return @divFloor(b, y);
            \\}}
            \\export fn start() i64 {{ return calc(1, 1); }}
        , .{@typeName(T)});
        try s.begin(source, "start");
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const job = (try s.next(arena.allocator())).?;
        const page = try mapLeaf(job);
        defer std.posix.munmap(page);
        const run: *const fn (T, T) callconv(.c) i64 = @ptrCast(page.ptr);
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const U = @Int(.unsigned, @bitSizeOf(T));
        const inputs = [_]T{ std.math.minInt(T), -71, -3, 0, 1, 7, std.math.maxInt(T) };
        for (inputs) |x| for (inputs) |y| {
            if (y == 0) continue;
            const a = (x +| y) -| (x >> @clz(@popCount(y)));
            const b = (a *| y) << @ctz(@popCount(x));
            const expected: i64 = @divFloor(b, y);
            const result = try job.input.execute(&.{ @as(U, @bitCast(x)), @as(U, @bitCast(y)) }, &.{}, scratch, 1);
            try testing.expectEqual(@as(u64, @bitCast(expected)), result);
            try testing.expectEqual(expected, run(x, y));
        };
    }
}

test "word pair division checks both limbs in replay and linked code" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ i65, i128, u128 }) |T| {
        const signed = @typeInfo(T).int.signedness == .signed;
        const Carrier = if (signed) i128 else u128;
        const min = std.math.minInt(T);
        const max = std.math.maxInt(T);
        const word = 1 << 64;
        const inputs = [_]T{
            min,                      min + 1,                      0,                                            1,                              3,                                 max - 1, max,
            if (signed) -1 else word, if (signed) -2 else word + 2, if (T == i128) -(3 * word + 2) else word - 1, if (T == i65) -3 else word + 1, if (T == i128) -(word + 1) else 2,
        };
        // Exact integers keep min / -1 and the negation in ceil representable.
        const answers = comptime blk: {
            @setEvalBranchQuota(10000);
            const Answer = error{ DivisionByZero, Overflow, UnexpectedRemainder }!T;
            var table: [inputs.len][inputs.len][6]Answer = undefined;
            for (inputs, &table) |a, *row| for (inputs, row) |b, *cell| {
                const x: comptime_int = a;
                const y: comptime_int = b;
                if (y == 0) {
                    @memset(cell, error.DivisionByZero);
                    continue;
                }
                for (.{ @divTrunc(x, y), @divFloor(x, y), -@divFloor(-x, y), @rem(x, y), @mod(x, y), @divTrunc(x, y) }, 0..) |v, n| {
                    cell[n] = if (v < min or v > max) error.Overflow else if (n == 5 and v * y != x) error.UnexpectedRemainder else v;
                }
            };
            break :blk table;
        };
        for ([_][]const u8{ "@divTrunc(x,y)", "@divFloor(x,y)", "@divCeil(x,y)", "@rem(x,y)", "@mod(x,y)", "@divExact(x,y)" }, 0..) |op, index| {
            var arena = std.heap.ArenaAllocator.init(s.gpa);
            defer arena.deinit();
            const source = try arena.allocator().printSentinel(
                \\fn check(x: {0s}, y: {0s}, expected: {0s}) u8 {{ return @intFromBool({1s} == expected); }}
                \\export fn start() u8 {{ return check(1, 1, 1); }}
            , .{ @typeName(T), op }, 0);
            try s.begin(source, "start");
            defer s.cancel();
            const job = while (try s.next(arena.allocator())) |job| {
                if (job.input.values[0].kind == .parameter) break job;
            } else return error.MissingFunction;
            const replay = try job.input.prepareReplay();
            const scratch = try arena.allocator().alloc(u64, job.input.values.len);
            var cells: [16]memory.Cell = undefined;
            for (inputs, &answers) |x, *row| for (inputs, row) |y, *cell| {
                errdefer print("{s} {s}, x={d}, y={d}\n", .{ @typeName(T), op, x, y });
                const expected = cell[index];
                const args: [6]u64 = @bitCast([_]Carrier{ x, y, expected catch 0 });
                var mem = memory.Memory.init(&cells);
                const result = replay.executeMemory(&args, &.{}, scratch, 16, &mem, &.{});
                if (expected) |_| try testing.expectEqual(1, try result) else |err| try testing.expectError(err, result);
            };
        }
    }
    // One linked image checks both return registers, the out pointer and
    // live arguments across successive compiler-rt calls.
    const example =
        \\fn check(x: u128, y: u128, a: i128, b: i128) u8 {
        \\    if (x / y != 0x10000000000000001) return 1;
        \\    if (x % (y + 3) != 3) return 2;
        \\    if (@divCeil(x, y + 1) != 0x10000000000000000) return 3;
        \\    if (@divExact(x, y + 2) != y) return 4;
        \\    if (@rem(a, b) != -0x10000000000000000) return 5;
        \\    if (@divFloor(a, b) != -3 or @divCeil(a, -b) != 3) return 6;
        \\    return 0;
        \\}
        \\export fn start() u8 { return check(0xffffffffffffffffffffffffffffffff, 0xffffffffffffffff, -0x30000000000000002, 0x10000000000000001); }
    ;
    const image = try s.compile(example, "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 0 });
    const zero = "fn f(x: u128) u8 { return @truncate(1 / x); } export fn start() u8 { return f(0); }";
    const trap = try s.compile(zero, "start");
    defer s.gpa.free(trap);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = zero }}, "start", error.DivisionByZero, trap);
    if (tests.native) try tests.execute(trap, .{ .signal = .ILL });
    try testing.expectError(error.DivisionByZero, s.begin("export fn start() u8 { var x:u128 = 1; _=&x; return @intFromBool(x % 0 == 0); }", "start"));
    try testing.expectError(error.UnexpectedRemainder, s.begin("export fn start() u8 { return @intFromBool(@divExact(@as(i128,-7), 3) == 0); }", "start"));
    try testing.expectError(error.Overflow, s.begin("export fn start() u8 { return @intFromBool(@divTrunc(@as(i128,-0x80000000000000000000000000000000), -1) == 0); }", "start"));
}

test "indirect arithmetic widens either operand before reading the words" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(a: i129, b: i201, c: u8, d: i96) u8 {
        \\    if (@divFloor(a, b) != -2) return 1;
        \\    if (@divTrunc(b, c) != 2) return 2;
        \\    if (@rem(d, b) != -4) return 3;
        \\    const sum = @addWithOverflow(a, b);
        \\    if (sum[0] != -1 or sum[1] != 0) return 4;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(-7, 6, 3, -10); }
    , "start", 42);
}

test "widening products use both halves of one unsigned multiply" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\noinline fn probe(a: u64, b: u64) u64 {
        \\    const p = @as(u128, a) * b;
        \\    return @truncate(p ^ (p >> 64));
        \\}
        \\export fn main() u64 { return probe(3, 5); }
    , "main");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:probe")) continue;
        const code = (try job.run()).code;
        try testing.expectEqual(1, std.mem.count(u8, code.bytes, "\x48\xf7\xe1")); // mul rcx
        return;
    }
    return error.MissingProbe;
}

test "widening products retain cross terms and check the logical high word" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(a: u64, b: u128) u8 {
        \\    const p = @mulWithOverflow(b, a);
        \\    if (p[0] != (1 << 65) + 6 or p[1] != 1) return 1;
        \\    if (@as(u128, a) *% b != p[0]) return 2;
        \\    if (b *| a != (1 << 128) - 1) return 3;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(2, (1 << 127) + (1 << 64) + 3); }
    , "start", 42);
    const prefix = "fn f(x: u64, y: u64) u8 { return @truncate(@as(u65, x) * y); } export fn start() u8 { return f((1 << 64) - 1, ";
    try tests.checkSource(&s, prefix ++ "2); }", "start", 254);
    try tests.checkSource(&s, prefix ++ "3); }", "start", error.Overflow);
}

test "widening products cross the pair and indirect integer boundaries" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Double(comptime T: type) type { return @Int(@typeInfo(T).int.signedness, 2 * @bitSizeOf(T)); }
        \\noinline fn product(comptime T: type, x: T, y: T) Double(T) { return @as(Double(T), x) * y; }
        \\export fn start() u8 {
        \\    if (product(u65, (1 << 65) - 1, (1 << 65) - 1) != (1 << 130) - (1 << 66) + 1) return 1;
        \\    if (product(i128, -(1 << 127), -1) != 1 << 127) return 2;
        \\    if (product(i129, -(1 << 128), 3) != -(3 << 128)) return 3;
        \\    if (product(u1025, (1 << 1024) + 7, (1 << 1024) - 7) != (1 << 2048) - 49) return 4;
        \\    if (product(u64, (1 << 64) - 1, (1 << 64) - 1) != (1 << 128) - (1 << 65) + 1) return 5;
        \\    return 42;
        \\}
    ;
    const image = try s.compile(source, "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });

    const prefix = "noinline fn f(x: u129, y: u129) u8 { return @intFromBool(x * y == 1 << 128); } export fn start() u8 { return f(1 << 64,";
    try tests.checkSource(&s, prefix ++ "1 << 64); }", "start", 1);
    try tests.checkSource(&s, prefix ++ "1 << 65); }", "start", error.Overflow);
}

test "indirect division checks exactness before returning a fresh result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn check(comptime T: type, x: T, y: T) u8 {
        \\    const q = @divExact(x, y);
        \\    if (@divExact(x, q) != y) return 2;
        \\    return @intFromBool(q == -(1 << 100));
        \\}
        \\fn rounded(comptime T: type, x: T, y: T) u8 {
        \\    if (@divFloor(x, y) != -0x59b73b3384bb4f53e) return 3;
        \\    if (@mod(x, y) != 0xa865030ba89db75eb8fe0ad75721808bc) return 4;
        \\    return check(i200, -(1 << 180), 1 << 80);
        \\}
        \\export fn start() u8 {
        \\    return rounded(i200, -0x66139af77cd9aafe12345678bcaafe2947c09f71a330be1234, 0x123456789abcdeff001122334455667788);
        \\}
    ;
    const image = try s.compile(source, "start");
    defer s.gpa.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", 1, image);
    if (tests.native) try tests.execute(image, .{ .exited = 1 });
    const prefix = "fn f(comptime T:type,x:T,y:T) u8 { return @intFromBool(@divExact(x,y) == 0); } export fn start() u8 { return f(i200,";
    const inexact = prefix ++ "1 << 128, 1 << 129); }";
    const trap = try s.compile(inexact, "start");
    defer s.gpa.free(trap);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = inexact }}, "start", error.UnexpectedRemainder, trap);
    if (tests.native) try tests.execute(trap, .{ .signal = .ILL });
    try tests.checkSource(&s, prefix ++ "0,0); }", "start", error.DivisionByZero);
    try tests.checkSource(&s, prefix ++ "-(1 << 199),-1); }", "start", error.Overflow);
    try testing.expectError(error.UnexpectedRemainder, s.begin("export fn start() u8 { return @truncate(@divExact(@as(u200, 1 << 128), 1 << 129)); }", "start"));
    try testing.expectError(error.Overflow, s.begin("export fn start() u8 { return @intFromBool(@divTrunc(@as(i200,-(1 << 199)), -1) == 0); }", "start"));
    try testing.expectError(error.DivisionByZero, s.begin("fn f(comptime T:type,x:T) u8 { return @truncate(x / 0); } export fn start() u8 { return f(u200,1); }", "start"));
}

test "signed division distinguishes constant results and runtime faults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "divTrunc", "divFloor", "divCeil", "rem", "mod" }, .{ -2, -3, -2, 1, -2 }, 0..) |op, expected, i| {
        const expr = "@" ++ op;
        const prefix = "export fn start() i8 { return " ++ expr;
        try testing.expectError(error.DivisionByZero, s.compile(prefix ++ "(-1,0); }", "start"));
        try testing.expectError(error.DivisionByZero, s.compile("fn f(x:i8) i8 { return " ++ expr ++ "(x,@as(i8,-1)+1); } export fn start() i8 { return f(1); }", "start"));
        try testing.expectEqual(.division_by_zero, s.diagnostic.?.reason);
        if (i < 3) try testing.expectError(error.Overflow, s.compile(prefix ++ "(@as(i8,-128),-1); }", "start"));
        try s.begin(comptime std.fmt.comptimePrint(
            \\export fn f(x: i8) u8 {{
            \\    if ({0s}(7,-3) != {1d}) return 1;
            \\    if ({0s}(@as(i8,7),-3) != {1d}) return 2;
            \\    if ({0s}(x,-3) != {1d}) return 3;
            \\    return 0;
            \\}}
            \\export fn start() u8 {{ return f(7); }}
        , .{ expr, expected }), "start");
        defer s.cancel();
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const page = try mapLeaf((try s.next(arena.allocator())).?);
        defer std.posix.munmap(page);
        const run: *const fn (i8) callconv(.c) u8 = @ptrCast(page.ptr);
        try testing.expectEqual(0, run(7));
    }
    const bad = try s.compile("fn f(a:i8,b:i8) i8 { return @rem(a,b); } export fn start() i8 { return f(-128,-1); }", "start");
    defer testing.allocator.free(bad);
    if (tests.native) try tests.execute(bad, .{ .signal = .ILL });
    const inexact = try s.compile("fn f(a:i5,b:i5) i8 { return @divExact(a,b); } export fn start() i8 { return f(-7,3); }", "start");
    defer testing.allocator.free(inexact);
    if (tests.native) try tests.execute(inexact, .{ .signal = .ILL });
}

test "padded division checks the quotient only when it is the result" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\const n = @divExact(@as(i5, -12), -3);
        \\export fn start() u8 { return comptime @divExact(@as(u7, 100), @as(u7, n)); }
    , "start", 25);
    try testing.expectError(error.UnexpectedRemainder, s.begin("export fn start() i8 { return @divExact(@as(i5, -7), -2); }", "start"));
    try testing.expectEqual(.unexpected_remainder, s.diagnostic.?.reason);
    try testing.expectError(error.Overflow, s.begin("export fn start() i8 { return @divExact(@as(i5, -16), -1); }", "start"));
    try testing.expectEqual(5, s.diagnostic.?.reason.overflow.bits);
    try s.begin(
        \\export fn calc(a: i8, b: i8, op: u8) i16 {
        \\    const x: i5 = @intCast(a);
        \\    const y: i5 = @intCast(b);
        \\    switch (op) {
        \\        0 => return @divTrunc(x, y),
        \\        1 => return @divFloor(x, y),
        \\        2 => return @divCeil(x, y),
        \\        3 => return @divExact(x, y),
        \\        4 => return @rem(x, y),
        \\        5 => return @mod(x, y),
        \\        else => return @divExact(@as(u5, @bitCast(x)), @as(u5, @bitCast(y))),
        \\    }
        \\}
        \\export fn start() i16 { return calc(-16, -1, 4); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(s.gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const replay = try job.input.prepareReplay();
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    const page = if (tests.native) try mapLeaf(job) else null;
    defer if (tests.native) std.posix.munmap(page);
    for (0..32) |i| for (0..32) |j| {
        const x: i8 = @as(i8, @intCast(i)) - 16;
        const y: i8 = @as(i8, @intCast(j)) - 16;
        for (0..7) |op| {
            const result = replay.execute(&.{ @as(u8, @bitCast(x)), @as(u8, @bitCast(y)), op }, &.{}, scratch, 16);
            if (y == 0) {
                try testing.expectError(error.DivisionByZero, result);
                continue;
            }
            if (op < 4 and x == -16 and y == -1) {
                try testing.expectError(error.Overflow, result);
                continue;
            }
            const a: i16 = if (op == 6) x & 31 else x;
            const b: i16 = if (op == 6) y & 31 else y;
            const trunc = @divTrunc(a, b);
            const floor = @divFloor(a, b);
            if ((op == 3 or op == 6) and trunc * b != a) {
                try testing.expectError(error.UnexpectedRemainder, result);
                continue;
            }
            const expected: i16 = switch (op) {
                1 => floor,
                2 => -@divFloor(-a, b),
                4 => a - trunc * b,
                5 => a - floor * b,
                else => trunc,
            };
            try testing.expectEqual(@as(u16, @bitCast(expected)), try result);
            if (tests.native) {
                const run: *const fn (i8, i8, u8) callconv(.c) i16 = @ptrCast(page.ptr);
                try testing.expectEqual(expected, run(x, y, @intCast(op)));
            }
        }
    };
}

test "decimal digits use the old remainder before each checked compound division" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\extern fn digit(pos: usize, ch: u8) void;
        \\export fn emit(count: usize, capacity: usize, divisor: usize) usize {
        \\    var pos = capacity;
        \\    var n = count;
        \\    while (true) {
        \\        pos -= 1;
        \\        digit(pos, '0' + @as(u8, @intCast(n % 10)));
        \\        n /= divisor;
        \\        if (n == 0) break;
        \\    }
        \\    return pos;
        \\}
        \\export fn start() usize { return emit(0, 1, 10); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(s.gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    const replay = try job.input.prepareReplay();
    try testing.expectEqual(1, try replay.execute(&.{ 102, 4, 10 }, &.{
        .{ .arguments = &.{ 3, '2' }, .result = 0 },
        .{ .arguments = &.{ 2, '0' }, .result = 0 },
        .{ .arguments = &.{ 1, '1' }, .result = 0 },
    }, scratch, 32));
    try testing.expectError(error.Overflow, replay.execute(&.{ 1, 0, 10 }, &.{}, scratch, 32));
    try testing.expectError(error.DivisionByZero, replay.execute(&.{ 9, 1, 0 }, &.{
        .{ .arguments = &.{ 0, '9' }, .result = 0 },
    }, scratch, 32));
}

test "ceiling division folds page counts and checks a runtime divisor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const pages = @divCeil(@as(u32, 0xffffffff), 4096);
        \\fn count(size: u32, divisor: u32) u32 {
        \\    return switch (divisor) {
        \\        4096 => @divCeil(size, 4096),
        \\        else => @divCeil(size, divisor),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (pages != 1048576 or count(4097, 4096) != 2) return 1;
        \\    return @intCast(count(1, 0));
        \\}
    ;
    const trap = try s.compile(source, "start");
    defer testing.allocator.free(trap);
    if (tests.native) try tests.execute(trap, .{ .signal = .ILL });
}

test "unsigned ceiling division rounds without overflowing the dividend" {
    inline for (.{ u8, u16, u32, u64 }) |T| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        const name = @typeName(T);
        try s.begin("export fn calc(x: " ++ name ++ ", y: " ++ name ++ ") u64 { return @divCeil(x,y); } export fn start() u64 { return calc(1,1); }", "start");
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const job = (try s.next(arena.allocator())).?;
        const replay = try job.input.prepareReplay();
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const page = try mapLeaf(job);
        defer std.posix.munmap(page);
        const run: *const fn (T, T) callconv(.c) u64 = @ptrCast(page.ptr);
        const max = std.math.maxInt(T);
        const step = @min(max, 4096);
        for ([_]T{ 0, 1, step - 1, step, max - 1, max }) |x| {
            try testing.expectError(error.DivisionByZero, replay.execute(&.{ x, 0 }, &.{}, scratch, 1));
            for ([_]T{ 1, 2, 3, step, max }) |y| {
                const expected = (@as(u128, x) + y - 1) / y;
                try testing.expectEqual(expected, try replay.execute(&.{ x, y }, &.{}, scratch, 1));
                try testing.expectEqual(expected, run(x, y));
            }
        }
    }
}

test "arithmetic diagnostics keep operand types and distinguish operator and operand spans" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "export fn f(x:i16) i16 { return x / 3; }", 35, "division with 'i16' and 'comptime_int': signed integers must use @divTrunc, @divFloor, @divCeil, or @divExact", error.UnsupportedSignedDivision },
        .{ "export fn f(x:f32) f32 { return x % 3; }", 33, "remainder division with 'f32' and 'comptime_int': signed integers and floats must use @rem or @mod", error.UnsupportedSignedDivision },
        .{ "export fn f(x:f64) u32 { return @popCount(x); }", 43, "expected integer or vector, found 'f64'", error.TypeMismatch },
        .{ "const T=struct{}; const n=T{} + T{}; export fn f() usize { return @sizeOf(@TypeOf(n)); }", 31, "invalid operands to binary expression: 'struct' and 'struct'", error.TypeMismatch },
    }) |case| {
        _ = try s.request("tmp.zig", null);
        try testing.expectError(case[3], s.supply(case[0]));
        try testing.expectEqual(case[1], s.diagnostic.?.location.column);
        try testing.expectEqualStrings(case[2], s.diagnostic.?.reason.lowering);
    }
}

test "signed operators fold known quotients but require exact negative remainders" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\export fn start() u8 {
        \\    if (-5 / -3 != 1 or -5 / 3 != -1) return 1;
        \\    if (@as(i8, 5) / -3 != -1 or @as(i8, 5) % 3 != 2) return 2;
        \\    if (-6 % 3 != 0 or @as(i8, -128) % -1 != 0) return 3;
        \\    return 0;
        \\}
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    try testing.expectEqual(0, try f.execute(&.{}, &.{}, scratch, 1));
    s.cancel();
    inline for (.{ "-5 % 3", "@as(i8, -5) % -3", "5 % -3" }) |expr| {
        try testing.expectError(error.UnsupportedSignedDivision, s.begin("export fn start() i8 { return " ++ expr ++ "; }", "start"));
    }
    try testing.expectError(error.Overflow, s.begin("export fn start() i8 { return @as(i8, -128) / -1; }", "start"));
    try testing.expectError(error.UnsupportedSignedDivision, s.begin("fn f(x:i8) i8 { return x % 3; } export fn start() i8 { return f(1); }", "start"));
}
