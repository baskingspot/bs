const std = @import("std");
const testing = std.testing;

const ir = @import("ir");
const memory = @import("memory");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "boolean switch results preserve range endpoints and select only one value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\extern fn check(x: u8) u8;
        \\export fn classify(x: u8) bool {
        \\    const upper = switch (x) { 'A'...'Z' => true, else => false };
        \\    return switch (x) {
        \\        0, 255 => check(x) != 0,
        \\        '0'...'9' => x != '5',
        \\        else => upper,
        \\    };
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const replay = try f.prepareReplay();
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    for (0..256) |n| {
        const x: u8 = @intCast(n);
        const expected = std.ascii.isUpper(x) or (std.ascii.isDigit(x) and x != '5') or x == 255;
        const calls = [_]ir.Call{.{ .arguments = &.{x}, .result = @intFromBool(x == 255) }};
        const count: usize = @intFromBool(x == 0 or x == 255);
        try testing.expectEqual(@intFromBool(expected), try replay.execute(&.{x}, calls[0..count], scratch, 32));
    }
}

test "switch error fallback skips checked arms and the continuation" {
    const source =
        \\fn digit(c: u8, base: u8) !u8 {
        \\    const v = switch (c) {
        \\        '0'...'9' => c - '0',
        \\        'A'...'Z' => c - 'A' + 10,
        \\        'a'...'z' => c - 'a' + 10,
        \\        else => return error.InvalidCharacter,
        \\    };
        \\    if (c == 0) unreachable;
        \\    if (v >= base) return error.InvalidCharacter;
        \\    return v;
        \\}
        \\export fn read(c: u8, base: u8) u8 { return digit(c, base) catch 255; }
        \\export fn answer() u8 {
        \\    const ok = comptime read('F', 16);
        \\    const bad = comptime read(0, 16);
        \\    if (bad != 255 or read(0, 10) != 255) return 1;
        \\    return ok + read('9', 10) + read('i', 36);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "answer");
    var frames: [4]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [4]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "read", &mem);
    for (0..256) |c| for ([_]u8{ 10, 16, 36 }) |base| {
        const expected = std.fmt.charToDigit(@intCast(c), base) catch 255;
        try testing.expectEqual(expected, try graph.execute(&.{ c, base }, &frames, &scratch, .{ .blocks = 32 }, &mem));
    };
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "sparse enum arms read tuple elements inside a type info capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\const Mode = enum(u8) { a = 3, b = 17, c = 209 };
        \\fn score(comptime T: type, xs: anytype) u16 {
        \\    const key: Mode = @fromBackingInt(xs[0]);
        \\    return switch (@typeInfo(T)) {
        \\        .int => |info| switch (key) {
        \\            Mode.a => info.bits,
        \\            .b, .c => info.bits + xs[1],
        \\        },
        \\        else => @compileError("unused"),
        \\    };
        \\}
        \\fn check(x: u8) u16 { return score(i16, .{ x, 7 }); }
        \\export fn answer() u16 { return check(3) + check(17) + check(209); }
    , "answer");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 62 });
}

test "selected integer captures follow imported type edits and leave other arms lazy" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const T = @import("types.zig").Number;
        \\fn score(comptime U: type) u16 {
        \\    const width = switch (@typeInfo(U)) {
        \\        .int => |info| info.bits,
        \\        .bool => 3,
        \\        else => @compileError("inactive"),
        \\    };
        \\    return switch (@typeInfo(U)) {
        \\        .int => |info| switch (info.signedness) {
        \\            .signed => width + 1,
        \\            .unsigned => width,
        \\        },
        \\        .bool => width,
        \\        else => @compileError("inactive"),
        \\    };
        \\}
        \\export fn answer() u16 { return score(T); }
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ .{ "u8", 8 }, .{ "i8", 9 }, .{ "i32", 33 }, .{ "bool", 3 }, .{ "u8", 8 } }) |edit| {
        const files = [_]Session.Source{ root, .{ .path = "types.zig", .bytes = "pub const Number = " ++ edit[0] ++ ";" } };
        const image = try s.compileFiles(&files, "answer");
        defer testing.allocator.free(image);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        const clean = try fresh.compileFiles(&files, "answer");
        defer testing.allocator.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
        if (tests.native) try tests.execute(image, .{ .exited = edit[1] });
    }
}

test "type info selects only the specialized expression or statement body" {
    const source =
        \\fn score(comptime T: type, x: u8) u8 {
        \\    return switch (@typeInfo(T)) {
        \\        .float, .int => x + 2,
        \\        .pointer => |p| @compileError(@tagName(p.size)),
        \\        else => x - 3,
        \\    };
        \\}
        \\fn same(comptime T: type, a: T, b: T) bool {
        \\    return switch (@typeInfo(T)) { .int, .bool => a == b, else => @compileError("bad") };
        \\}
        \\fn choose(comptime T: type, x: u8) u8 {
        \\    switch (@typeInfo(T)) {
        \\        .float, .bool => { if (x != 0) return x + 1; },
        \\        .int => return x - 1,
        \\        else => @compileError("bad"),
        \\    }
        \\    return 9;
        \\}
        \\export fn answer() u8 {
        \\    if (!same(i16, -2, -2)) return 1;
        \\    if (same(bool, false, true)) return 2;
        \\    if (choose(bool, 0) != 9) return 3;
        \\    if (choose(u32, 6) != 5) return 4;
        \\    return score(i8, 20) + score(bool, 12) + choose(bool, 10);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(source, "answer");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "type info leaves no runtime dispatch or calls from pruned arms" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn cold() u8 { @compileError("unreachable"); }
        \\fn pick(comptime T: type, x: u8) u8 {
        \\    const add = switch (@typeInfo(T)) { .bool => true, else => false };
        \\    switch (@typeInfo(T)) {
        \\        .int => return cold(),
        \\        else => return if (add) x + 3 else x - 1,
        \\    }
        \\}
        \\export fn answer() u8 { return pick(bool, 39); }
    , "answer");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var checked: usize = 0;
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "answer")) {
            const scratch = try arena.allocator().alloc(u64, job.input.values.len);
            try testing.expectEqual(42, try job.input.execute(&.{39}, &.{}, scratch, 1));
            checked += 1;
        }
        try testing.expect(try s.accept(try job.run()));
    }
    try testing.expectEqual(1, checked);
}

test "signed switch includes both endpoints and crosses zero without overflow" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\export fn pick(x: i8) u8 {
        \\    return switch (x) {
        \\        -128, -7...3, 90...94 => 5,
        \\        127 => 13,
        \\        -127...-90 => 19,
        \\        else => 2,
        \\    };
        \\}
        \\export fn answer() u8 { return pick(-128) + pick(-90) + pick(3) + pick(127) + pick(95); }
    , "answer");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    for (0..256) |bits| {
        const x: i8 = @bitCast(@as(u8, @intCast(bits)));
        const expected: u8 = switch (x) {
            -128, -7...3, 90...94 => 5,
            127 => 13,
            -127...-90 => 19,
            else => 2,
        };
        try testing.expectEqual(expected, try job.input.execute(&.{bits}, &.{}, scratch, 32));
    }
    try testing.expect(try s.accept(try job.run()));
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 44 });
}

test "const switch evaluates the operand once before the selected call and reuses the join" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn key(x: u8) u8 { return x +% 1; }
        \\fn divide(x: u8) u8 { return 100 / x; }
        \\export fn pick(x: u8) u8 {
        \\    const y = switch (key(x)) { 1, 3 => 7, 128...255 => x, else => divide(x) };
        \\    const alias = y;
        \\    return alias +% y;
        \\}
        \\export fn answer() u8 { return pick(0) +% pick(5) +% pick(128); }
    , "answer");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    for (0..256) |bits| {
        const x: u8 = @intCast(bits);
        const key = x +% 1;
        const y: u8 = switch (key) {
            1, 3 => 7,
            128...255 => x,
            else => 100 / x,
        };
        const calls = [_]ir.Call{ .{ .arguments = &.{x}, .result = key }, .{ .arguments = &.{x}, .result = y } };
        const count: usize = if (x == 0 or x == 2 or (x >= 127 and x < 255)) 1 else 2;
        try testing.expectEqual(y +% y, try job.input.execute(&.{x}, calls[0..count], scratch, 32));
    }
    try testing.expect(try s.accept(try job.run()));
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 54 });
}

test "wide switches preserve signed peers, typed locals and constant selection" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn classify(x: i64, a: i8) i16 {
        \\    const y = switch (x) {
        \\        -9223372036854775808...1 => a,
        \\        2 => -300,
        \\        else => @as(i16, 17),
        \\    };
        \\    return y;
        \\}
        \\fn high(x: u64) u8 {
        \\    const y: u8 = switch (x) { 9223372036854775808...18446744073709551615 => 42, else => 7 };
        \\    return y;
        \\}
        \\export fn answer() u8 {
        \\    if (classify(-9223372036854775808, -7) != -7) return 1;
        \\    if (classify(1, -5) != -5) return 2;
        \\    if (classify(2, 4) != -300) return 3;
        \\    if (high(0) != 7) return 4;
        \\    return switch (@as(u8, 9)) { 9 => high(18446744073709551615), else => 1 / 0 };
        \\}
    , "answer");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "switch checks every label before selecting a constant arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn answer() u8 { return switch (@as(i8, 1)) { 1 => 7, ";
    const suffix = " => 8, else => 9 }; }";
    inline for (.{ "1", "2, 2", "-3...1", "2...6, 6...9", "9...2", "-128...0, 2...127" }) |labels| {
        try testing.expectError(error.UnsupportedExpression, s.compile(prefix ++ labels ++ suffix, "answer"));
    }
    inline for (.{ "-129", "128", "2...128", "-129...-2" }) |labels| {
        try testing.expectError(error.OutOfRange, s.compile(prefix ++ labels ++ suffix, "answer"));
    }
    var labels: std.ArrayList(u8) = .empty;
    defer labels.deinit(testing.allocator);
    try labels.appendSlice(testing.allocator, prefix);
    for (2..64) |n| try labels.print(testing.allocator, "{d}, ", .{n});
    try labels.appendSlice(testing.allocator, "64" ++ suffix);
    const source = try labels.toOwnedSliceSentinel(testing.allocator, 0);
    defer testing.allocator.free(source);
    try testing.expectError(error.ExpressionTooDeep, s.compile(source, "answer"));
}
