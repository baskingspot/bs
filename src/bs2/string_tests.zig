const std = @import("std");
const Io = std.Io;
const testing = std.testing;

const paths = @import("import_path");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "dereferenced strings initialize independent mutable byte arrays" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var plain: [3]u8 = "a\x00b".*;
    var terminated = "a\x00b".*;
    plain[0] = 3;
    terminated[2] = 5;
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var plain: [3]u8 = "a\x00b".*;
        \\    var terminated = "a\x00b".*;
        \\    plain[0] = 3;
        \\    terminated[2] = 5;
        \\    return plain[0] + plain[1] + plain[2] + terminated[0] + terminated[2] + terminated[3];
        \\}
    , "main", plain[0] + plain[1] + plain[2] + terminated[0] + terminated[2] + terminated[3]);
    try tests.checkSource(&s,
        \\export fn main() usize {
        \\    var a: [0]u8 = "".*;
        \\    var b = "".*;
        \\    var c: [0:0]u8 = "".*;
        \\    _ = &a; _ = &b; _ = &c;
        \\    return a.len + b.len + c.len + b[0] + c[0];
        \\}
    , "main", 0);
    try testing.expectError(error.IndexOutOfBounds, s.compile(
        \\export fn main() u8 { var a: [0]u8 = "".*; _ = &a; return a[0]; }
    , "main"));
    try testing.expectError(error.ArrayLengthMismatch, s.compile(
        \\export fn main() u8 { var a: [2]u8 = "x".*; _ = &a; return a[1]; }
    , "main"));
    try testing.expectError(error.TypeMismatch, s.compile(
        \\export fn main() u8 { var a: [1:1]u8 = "x".*; _ = &a; return a[1]; }
    , "main"));
}

test "@src follows the declaration across line and column edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes = "export fn main() u32 { return @import(\"sub/site.zig\").where(); }" };
    const body =
        \\pub fn where() u32 { const loc = @src();
        \\    if (@TypeOf(loc.line) != u32 or @TypeOf(loc.file) != [:0]const u8) return 4;
        \\    if (loc.file.len != 12 or loc.file[3] != '/' or loc.file[loc.file.len] != 0) return 1;
        \\    if (loc.fn_name.len != 5 or loc.fn_name[0] != 'w' or loc.fn_name[5] != 0) return 2;
        \\    if (loc.module.len != 4 or loc.module[0] != 'r' or loc.module[4] != 0) return 3;
        \\    return loc.line * 10 + loc.column;
        \\}
    ;
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ body, 44, 0 },
        .{ "\n" ++ body, 54, 1 },
        .{ "\n   " ++ body, 57, 1 },
        .{ "\n   " ++ body ++ "\n", 57, 2 },
        .{ body, 44, 1 },
    }) |edit| {
        try tests.checkFiles(&s, &.{ root, .{ .path = "sub/site.zig", .bytes = edit[0] } }, "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
}

test "direct @src projections retain distinct columns" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, "export fn main() u32 { return @src().column + @src().column; }", "main", 78);
}

test "@src rebinds the root module even with identical files" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_][]const u8{ "first", "other" }) |name| {
        var modules: paths.Modules = .empty;
        defer modules.deinit(testing.allocator);
        try modules.put(testing.allocator, name, .{ .root = "root.zig", .deps = .empty });
        _ = try s.request("root.zig", "main");
        s.setModules(modules);
        try testing.expectEqual(null, try s.supply("export fn main() u8 { return @src().module[0]; }"));
        try s.generate();
        testing.allocator.free(try s.finish());
        try testing.expectEqualStrings(name, s.committed.?.data.values()[0].bytes[0..name.len]);
    }
}

test "@src uses the generated test function name without its namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.requestTests("site.zig", &.{});
    try testing.expectEqual(null, try s.supply(
        \\const test_0 = 1;
        \\test { if (@src().fn_name.len == 0) unreachable; }
        \\test "a.b" { if (@src().fn_name.len == 0) unreachable; }
    ));
    const data = s.state.building.data.values();
    try testing.expectEqual(2, data.len);
    for ([_][]const u8{ "test_0_0\x00", "test.a.b\x00" }) |expected| {
        for (data) |item| {
            if (std.mem.eql(u8, expected, item.bytes)) break;
        } else return error.MissingTestName;
    }
}

test "imported byte slices relink changed bytes and invalidate changed lengths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const cfg = @import("config.zig");
        \\export fn main() usize { return cfg.label.len + cfg.label[0]; }
    };
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ "pub const label: []const u8 = \"ab\";", 99, 0 },
        .{ "pub const label: []const u8 = \"zb\";", 124, 1 },
        .{ "pub const label: []const u8 = \"zbc\";", 125, 0 },
    }) |edit| {
        try tests.checkFiles(&s, &.{ root, .{ .path = "config.zig", .bytes = edit[0] } }, "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }

    // Coercing the literal to a slice removes access to its trailing zero.
    const last: Session.Source = .{ .path = "root.zig", .bytes = "export fn main() u8 { return @import(\"config.zig\").label[2]; }" };
    try tests.checkFiles(&s, &.{ last, .{ .path = "config.zig", .bytes = "pub const label = \"ab\";" } }, "main", 0);
    try testing.expectError(error.IndexOutOfBounds, s.compileFiles(&.{ last, .{ .path = "config.zig", .bytes = "pub const label: []const u8 = \"ab\";" } }, "main"));
}

test "queued specialization keeps computed bytes while another function requests a file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn read() u8 { return @embedFile("binary")[0]; }
        \\fn second(comptime bytes: []const u8) u8 { return bytes[1]; }
        \\fn run(comptime prefix: []const u8) u8 {
        \\    return read() + second(prefix ++ "!");
        \\}
        \\export fn main() u8 { return run("a"); }
    };
    try tests.checkFiles(&s, &.{ root, .{ .path = "binary", .bytes = "\x09" } }, "main", 42);
}

test "local embedFile rebinds the path when its source moves and checks specialized bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn read(comptime bytes: []const u8) u8 { return bytes[0]; }
        \\export fn main() u8 {
        \\    const local = @embedFile("binary");
        \\    return read(local) + @embedFile("binary")[1];
        \\}
    ;
    for ([_]struct { [:0]const u8, [:0]const u8, usize }{
        .{ body, "\x02\x06", 0 },
        .{ "const earlier = 42;\n" ++ body, "\x02\x06", 2 },
        .{ body, "\x03\x06", 0 },
        .{ body, "\x03\x06", 2 },
    }) |edit| {
        const inputs = [_]Session.Source{ .{ .path = "root.zig", .bytes = edit[0] }, .{ .path = "binary", .bytes = edit[1] } };
        try tests.checkFiles(&s, &inputs, "main", edit[1][0] + edit[1][1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
}

test "a module can shadow an embedded sibling for one revision" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const named = "mod:asset:input.bin";
    var name = named.*;
    var graph = std.heap.ArenaAllocator.init(testing.allocator);
    defer graph.deinit();
    const a = graph.allocator();
    var deps: paths.Deps = .empty;
    try deps.put(a, "payload", "asset");
    var modules: paths.Modules = .empty;
    try modules.put(a, "app", .{ .root = "root.zig", .deps = deps });
    try modules.put(a, "asset", .{ .root = &name, .deps = .empty });
    for ([_]bool{ false, true, false }, 0..) |shadow, i| {
        _ = try s.request("root.zig", "main");
        if (shadow) s.setModules(modules);
        const path = if (shadow) named else "payload";
        const data: [:0]const u8 = if (shadow) "\xff\x00" else "\x0a\x00";
        try testing.expectEqualStrings(path, (try s.supply("export fn main() u8 { return @embedFile(\"payload\")[0]; }")).?);
        try testing.expect(s.wantsBytes());
        try testing.expectEqual(null, try s.supply(data));
        // Discovery has released the borrowed module graph.
        if (shadow) @memset(&name, 0);
        try testing.expectEqualStrings(data, s.state.building.files.embeds.get(path) orelse return error.MissingFile);
        try testing.expectEqualStrings(data, s.state.building.data.values()[0].bytes[0..data.len]);
        try s.generate();
        testing.allocator.free(try s.finish());
        try testing.expectEqual(@as(usize, @intFromBool(i != 0)), s.committed.?.reused);
    }
}

test "embedFile reobserves binary data after edits and a missing file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const unused = @embedFile("absent");
        \\const data = @embedFile("assets/blob.bin");
        \\export fn main() usize { return data.len + data[1] + data[2] + data[data.len]; }
    };
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ "\xff\x00\x19", 28, 0 },
        .{ "\xff\x03\x1a", 32, 1 },
        .{ "\xff\x03\x1a\x07", 33, 0 },
    }, 0..) |edit, i| {
        if (i == 1) try testing.expectError(error.MissingFile, s.compileFiles(&.{root}, "main"));
        const inputs = [_]Session.Source{ root, .{ .path = "assets/blob.bin", .bytes = edit[0] } };
        try tests.checkFiles(&s, &inputs, "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
        try testing.expectEqual(@as(usize, @intFromBool(i == 0)), s.committed.?.files.parsed);
    }
}

test "embedFile resolves relative to the declaring file and never parses byte demands" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", "main");
    try testing.expectEqualStrings("sub/lib.zig", (try s.supply(
        \\const data = @embedFile("blob.zig");
        \\export fn main() usize { return data.len + @import("sub/lib.zig").read(); }
    )).?);
    try testing.expect(!s.wantsBytes());
    try testing.expectEqualStrings("blob.zig", (try s.supply(
        \\const data = @embedFile("./blob.zig");
        \\const other = @embedFile("../blob.zig");
        \\pub fn read() usize { return data.len + data[0] + other[0]; }
    )).?);
    try testing.expect(s.wantsBytes());
    try testing.expectEqualStrings("sub/blob.zig", (try s.supply("")).?);
    try testing.expect(s.wantsBytes());
    try testing.expectEqual(null, try s.supply("\x11\xff"));
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 19 });
}

test "an import and embedFile share one observation in either demand order" {
    const read = "@import(\"dep.zig\").value()";
    const size = "@embedFile(\"dep.zig\").len";
    inline for (.{ false, true }) |bytes_first| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        _ = try s.request("root.zig", "main");
        try testing.expectEqualStrings("std:std.zig", (try s.supply("export fn main() usize { return @import(\"std\").read(); }")).?);
        const expr = if (bytes_first) size ++ " + " ++ read else read ++ " + " ++ size;
        try testing.expectEqualStrings("std:dep.zig", (try s.supply("pub fn read() usize { return " ++ expr ++ "; }")).?);
        try testing.expectEqual(bytes_first, s.wantsBytes());
        try testing.expectEqual(null, try s.supply("pub fn value() usize { return 17; }"));
        try testing.expectEqual(3, s.state.building.files.parsed);
        try testing.expectEqual(1, s.state.building.files.embeds.count());
    }
}

test "string bytes match every hex escape, embedded zero and UTF-8 before codegen" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var buf: [1200]u8 = undefined;
    var out = Io.Writer.fixed(&buf);
    try out.writeAll("export fn main() usize { return \"");
    var expected: [256]u8 = undefined;
    for (&expected, 0..) |*byte, i| {
        byte.* = @intCast(i);
        try out.print("\\x{x:0>2}", .{i});
    }
    try out.writeAll("\\n\\u{1f600}\\x00\".len; }\x00");
    try s.begin(buf[0 .. out.end - 1 :0], "main");
    const data = s.state.building.data.values();
    try testing.expectEqual(1, data.len);
    try testing.expectEqualSlices(u8, &expected, data[0].bytes[0..256]);
    try testing.expectEqualSlices(u8, "\n😀\x00\x00", data[0].bytes[256..]);
}

test "string bindings replay across new files and recheck named lengths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn sum(xs: []const u8) usize {
        \\    var total: usize = xs.len;
        \\    for (xs) |x| total += x;
        \\    return total;
        \\}
        \\export fn main() usize {
        \\    const local = "\x01\x00\n";
        \\    const alias = word;
        \\    var n: usize = local.len;
        \\    for (local) |c| n += c;
        \\    return n + sum(alias) + sum("A") + sum("") + local[1..][2] + ""[0];
        \\}
    ;
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ "const word = \"B\";" ++ body, 147, 0 },
        .{ "const word = \"\\x43\";" ++ body, 148, 2 },
        .{ "const word = \"D\";" ++ body, 149, 2 },
        .{ "const word = \"DE\";" ++ body, 219, 1 },
    }) |case| {
        try tests.checkSource(&s, case[0], "main", case[1]);
        try testing.expectEqual(case[2], s.committed.?.reused);
    }
}

test "string iteration omits the sentinel and explicit bounds can include it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\const text = "abc";
        \\fn pick(xs: []const u8) u8 { return xs[1]; }
        \\export fn main() usize {
        \\    var n: usize = text.len;
        \\    for ("\x01\x00\x02") |c| n += c + 1;
        \\    return n + pick(text) + text[2..4].len + text[2..4][1] + text[1..3][2] + "!"[0];
        \\}
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 142 });
}

test "string sentinel is accessible only until coercion to a plain slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.IndexOutOfBounds, s.compile("export fn main() u8 { return \"x\"[2]; }", "main"));
    try testing.expectError(error.IndexOutOfBounds, s.compile("export fn main() u8 { return \"xy\"[0..1][1]; }", "main"));
    try testing.expectError(error.TypeMismatch, s.compile("fn f(x: []const u16) usize { return x.len; } export fn main() usize { return f(\"x\"); }", "main"));
    const image = try s.compile(
        \\fn at(xs: []const u8, i: usize) u8 { return xs[i]; }
        \\export fn main() u8 { return at("x", 1); }
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .signal = .ILL });
}
