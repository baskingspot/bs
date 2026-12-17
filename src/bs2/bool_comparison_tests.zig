const testing = @import("std").testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "boolean equality and inequality encode all four truth table rows" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn id(x: bool) bool { return x; }
        \\fn row(a: bool, b: bool) u8 {
        \\    const x = id(a);
        \\    const alias = x;
        \\    const y = if (b) true else false;
        \\    const same = alias == y;
        \\    const different = (if (a) id(true) else false) != (b and id(b));
        \\    if (same != (a == b)) return 0;
        \\    if (different == (!a != b)) return 0;
        \\    const low: u8 = if (same) 1 else 0;
        \\    const high: u8 = if (different) 2 else 0;
        \\    return low + high;
        \\}
        \\export fn answer() u8 {
        \\    if (true == false or false != false) return 0;
        \\    return row(false, false) + 4 * row(false, true) + 16 * row(true, false) + 64 * row(true, true);
        \\}
    , "answer");
    defer testing.allocator.free(image);
    // Two bits per row, high to low: TT, TF, FT, FF. Bit 0 is ==, bit 1 is !=.
    if (tests.native) try tests.execute(image, .{ .exited = 0b01_10_10_01 });
}

test "comparison calls bind once in evaluation order and replay after edits" {
    const body =
        \\fn take(x: bool) bool { return x; }
        \\fn first() bool { return true; }
        \\export fn answer() u8 {
        \\    const x = first();
        \\    const alias = x;
        \\    return if (take(alias == flag) != last(take(true))) 7 else 3;
        \\}
    ;
    const on = "const flag = true;";
    const off = "const flag = false;";
    const yes = "fn last(b: bool) bool { return b; }";
    const no = "fn last(b: bool) bool { return !b; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ body ++ on ++ yes, 3, 0 },
        .{ body ++ on ++ no, 7, 3 },
        .{ body ++ off ++ no, 3, 3 },
    }) |step| {
        const image = try s.compile(step[0], "answer");
        defer testing.allocator.free(image);
        try testing.expectEqual(step[2], s.committed.?.reused);
        const unit = s.committed.?.units.get("answer").?;
        try testing.expectEqual(1, unit.scalars.len);
        try testing.expectEqualStrings("flag", unit.scalars[0].target.start.decl);
        try testing.expectEqual(2, unit.scalars[0].order);
        try testing.expectEqual(4, unit.bindings.len);
        for (unit.bindings, [_][]const u8{ "first", "take", "take", "last" }, [_]u32{ 0, 1, 4, 3 }) |binding, name, order| {
            try testing.expectEqualStrings(name, binding.target.?.start.decl);
            try testing.expectEqual(order, binding.order);
        }
        if (tests.native) try tests.execute(image, .{ .exited = step[1] });
    }
    try testing.expectError(error.TypeMismatch, s.compile(body ++ off ++ "fn last(b: bool) u8 { return if (b) 1 else 0; }", "answer"));
}

test "boolean comparison rejects integer peers and ordering" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "true == 1", "@as(u8, 0) != false", "false < true" }) |condition| {
        try testing.expectError(error.TypeMismatch, s.compile("export fn answer() u8 { return if (" ++ condition ++ ") 1 else 0; }", "answer"));
    }
}
