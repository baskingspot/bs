//! Small legal Zig programs. Each family has a fixed operation and a set of
//! independent complications. Clearing any subset still gives a legal program.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const ProgramFamily = @import("ProgramFamily.zig");
const File = ProgramFamily.File;
const Program = ProgramFamily.Program;

pub const Family = enum {
    value,
    method,
    returned,
    projected,
    singleton,
    absent,
    failure,
    present,
    recovery,
    pop,
    bucket,
    cleanup,
    saved,
    reflected,
    destructure,
    guarded,
    join,
    retry,
    rows,
    accessor,

    fn Options(comptime family: Family) type {
        return switch (family) {
            .value, .method, .returned, .projected => Reflection,
            .singleton => Singleton,
            .absent, .failure, .present => Fallible,
            .recovery => Recovery,
            .pop => Pop,
            .bucket => Bucket,
            .cleanup => Cleanup,
            .saved => Saved,
            .reflected => Reflected,
            .destructure => Destructure,
            .guarded => Guarded,
            .join => Join,
            .retry => Retry,
            .rows => Rows,
            .accessor => Accessor,
        };
    }

    pub fn render(comptime family: Family, a: Allocator, mask: @Int(.unsigned, @bitSizeOf(family.Options()))) !Program {
        const options: family.Options() = @bitCast(mask);
        return options.render(a, family);
    }
};

fn single(a: Allocator, source: *Io.Writer.Allocating, expected: u8) !Program {
    const files = try a.alloc(File, 1);
    files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
    return .{ .files = files, .expected = expected };
}

// revo collects functions by reflecting on declarations. Ziggy exposes
// methods through a field of a type returned by a generic function.
const Reflection = packed struct(u4) {
    tagged: bool,
    quoted: bool,
    bind: bool,
    iterate: bool,

    fn render(r: Reflection, a: Allocator, family: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        switch (family) {
            .returned => try w.writeAll("fn make(comptime U: type) fn(U) u8 { return struct { fn f(_: U) u8 { return 9; } }.f; }\n"),
            .projected => try w.writeAll("fn Make(comptime U: type) type { return struct { pub fn f(_: U) u8 { return 9; } }; }\n"),
            .method, .value => {},
            else => unreachable,
        }
        try w.writeAll(if (r.tagged) "const Impl = union(enum) { a, b, " else "const Impl = struct { ");
        const name = if (r.quoted) "@\"fs.stat\"" else "f";
        if (family == .method) {
            try w.print("pub fn {s}(_: u8) u8 {{ return 9; }}", .{name});
        } else {
            const init = switch (family) {
                .value => "9",
                .returned => "make(u8)",
                .projected => "Make(@This()).f",
                else => unreachable,
            };
            try w.print("pub const {s} = {s};", .{ name, init });
        }
        if (r.iterate) try w.writeAll(" pub const other = 1;");
        try w.writeAll(" };\nfn count(comptime T: type) comptime_int {\n    comptime {\n");
        if (r.iterate) {
            try w.print("        var n: u8 = 0;\n        for (@typeInfo(T).@\"{s}\".decl_names) |name| {{\n", .{if (r.tagged) "union" else "struct"});
        }
        const key = if (r.iterate) "name" else if (r.quoted) "\"fs.stat\"" else "\"f\"";
        const member = try a.print("@field(T, {s})", .{key});
        const indent = if (r.iterate) "            " else "        ";
        if (r.bind) try w.print("{s}const item = {s};\n", .{ indent, member });
        try w.print("{s}{s}(@typeInfo(@TypeOf({s})) == .@\"fn\")", .{ indent, if (r.iterate) "if " else "return @intFromBool", if (r.bind) "item" else member });
        if (r.iterate) try w.writeAll(" n += 1;\n        }\n        return n");
        try w.writeAll(";\n    }\n}\npub fn main() u8 { return count(Impl); }\n");
        return single(a, &source, @intFromBool(family != .value));
    }
};

// zx exposes a pointer to a file-level struct whose field type comes
// from a different file. Each alias must resolve in its defining scope.
const Singleton = packed struct(u4) {
    imported: bool,
    alias: bool,
    read_only: bool,
    bind: bool,

    fn render(r: Singleton, a: Allocator, _: Family) !Program {
        const files = try a.alloc(File, if (r.imported) 3 else 2);
        files[0] = .{ .path = "root.zig", .bytes = if (r.bind)
            "const S = @import(\"single.zig\");\npub fn main() u8 { return S.global.get(); }\n"
        else
            "pub fn main() u8 { return @import(\"single.zig\").global.get(); }\n" };
        if (r.imported) files[2] = .{ .path = "num.zig", .bytes = "pub const N = u8;\n" };
        const ty = if (r.imported) "@import(\"num.zig\").N" else "u8";
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        if (r.alias) try w.print("const Number = {s};\n", .{ty});
        try w.print(
            \\const S = @This();
            \\n: {0s},
            \\var instance: S = .{{ .n = 42 }};
            \\pub const global: {1s} = &instance;
            \\pub fn get(self: {1s}) u8 {{ return self.n; }}
            \\
        , .{ if (r.alias) "Number" else ty, if (r.read_only) "*const S" else "*S" });
        files[1] = .{ .path = "single.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        return .{ .files = files, .expected = 42 };
    }
};

// zwasm returns a nullable tagged payload through an error union. Keep
// error, null and a present payload observable even after shrinking.
const Fallible = packed struct(u4) {
    tagged: bool,
    mutable: bool,
    propagate: bool,
    forward: bool,

    fn render(r: Fallible, a: Allocator, family: Family) !Program {
        const input: u8, const expected: u8 = switch (family) {
            .absent => .{ 0, 5 },
            .failure => .{ 1, 2 },
            .present => .{ 42, 42 },
            else => unreachable,
        };
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.tagged) "const T = union(enum) { n: u8, empty };\n" else "const T = struct { n: u8 };\n");
        if (r.propagate) try w.writeAll("fn get(n: u8) error{Bad}!T { if (n == 1) return error.Bad; return .{ .n = n }; }\n");
        try w.writeAll("fn read(n: u8) error{Bad}!?T {\n");
        if (!r.propagate) try w.writeAll("    if (n == 1) return error.Bad;\n");
        const value = if (r.propagate) "try get(n)" else "T{ .n = n }";
        if (r.mutable) {
            try w.print("    var out: ?T = null;\n    if (n != 0) out = {s};\n    return out;\n", .{value});
        } else {
            try w.print("    if (n == 0) return null;\n    return {s};\n", .{value});
        }
        try w.writeAll("}\n");
        if (r.forward) try w.writeAll("fn forward(n: u8) error{Bad}!?T { return read(n); }\n");
        try w.print(
            \\pub fn main() u8 {{
            \\    const v = {s}({d}) catch return 2;
            \\    const item = v orelse return 5;
            \\    return item.n;
            \\}}
            \\
        , .{ if (r.forward) "forward" else "read", input });
        return single(a, &source, expected);
    }
};

// An error set can shrink without requiring callers to remove labels whose
// entire prong is `comptime unreachable`. Exercise both possible outcomes.
const Recovery = packed struct(u4) {
    extra: bool,
    grouped: bool,
    capture: bool,
    fallback: bool,

    fn render(r: Recovery, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(
            \\fn read(n: u8) error{A,B}!u8 {
            \\    if (n == 0) return error.A;
            \\    if (n == 1) return error.B;
            \\    return n;
            \\}
            \\fn run(n: u8) u8 {
            \\
        );
        try w.writeAll(if (r.capture) "    return if (read(n)) |v| v else |err| switch (err) {\n" else "    return read(n) catch |err| switch (err) {\n");
        if (r.extra) try w.writeAll("        error.C => comptime unreachable,\n");
        try w.writeAll("        error.A => 13,\n");
        if (r.grouped) try w.writeAll("        error.D, error.E => comptime unreachable,\n");
        try w.writeAll(if (r.fallback) "        else => 27,\n" else "        error.B => 27,\n");
        try w.writeAll("    };\n}\npub fn main() u8 { return run(0) + run(1) + run(2); }\n");
        return single(a, &source, 42);
    }
};

// revo pops a nullable pointer. A missing element and a present null must
// survive the return boundary as different values, even when T is captured.
const Pop = packed struct(u4) {
    record: bool,
    factory: bool,
    read_only: bool,
    bind: bool,

    fn render(r: Pop, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        if (r.record) try w.writeAll("const Item = struct { x: u8 };\n");
        const ty = try a.print("?*{s}{s}", .{ if (r.read_only) "const " else "", if (r.record) "Item" else "u8" });
        if (r.factory) try w.writeAll("fn Box(comptime T: type) type { return struct {\n");
        try w.print("fn get(v: {0s}, yes: bool) ?{0s} {{\n    if (!yes) return null;\n", .{if (r.factory) "T" else ty});
        try w.writeAll(if (r.bind) "    const item = v;\n    return item;\n}\n" else "    return v;\n}\n");
        if (r.factory) try w.print("}}; }}\nconst B = Box({s});\n", .{ty});
        try w.print(
            \\pub fn main() u8 {{
            \\    {0s} n{1s};
            \\    if ({2s}get(&n, false) != null) return 1;
            \\    const empty = {2s}get(null, true) orelse return 2;
            \\    if (empty != null) return 3;
            \\    const some = {2s}get(&n, true) orelse return 4;
            \\    return some.?.{3s};
            \\}}
            \\
        , .{ if (r.read_only) "const" else "var", if (r.record) " = Item{ .x = 43 }" else ": u8 = 43", if (r.factory) "B." else "", if (r.record) "x" else "*" });
        return single(a, &source, 43);
    }
};

// revo grows a table by filling a slice of buckets with their defaults.
// Read two independent rows so clearing the storage or copying only the
// first field cannot mimic a successful fill.
const Bucket = packed struct(u7) {
    external: bool,
    constructor: bool,
    status: bool,
    slice: bool,
    imported: bool,
    nested: bool,
    reinsert: bool,

    fn render(r: Bucket, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        var def: Io.Writer.Allocating = .init(a);
        const v = &def.writer;
        try v.writeAll(if (r.external) "pub const Value = extern struct {\n" else "pub const Value = struct {\n");
        try v.writeAll("    bits: u64,\n");
        if (r.constructor) try v.writeAll("    pub const new = struct { pub fn nil() Value { return .{ .bits = 17 }; } };\n");
        try v.writeAll("};\n");
        try w.writeAll(if (r.imported) "const Value = @import(\"memory.zig\").Value;\n" else def.written());
        if (r.nested) try w.writeAll("const Table = struct {\n");
        try w.writeAll("const Row = struct {\n");
        if (r.status) try w.writeAll("    status: enum(u8) { occupied, empty } = .empty,\n");
        try w.print("    key: Value = {s},\n    next: u32 = 25,\n}};\n", .{if (r.constructor) "Value.new.nil()" else ".{ .bits = 17 }"});
        const run = if (r.nested) "fn run() u8 {\n" else "pub fn main() u8 {\n";
        const storage = "    var rows: [3]Row = undefined;\n";
        if (r.slice) {
            try w.writeAll("fn fill(rows: []Row) void {\n    @memset(rows, .{});\n");
        } else {
            try w.writeAll(run);
            try w.writeAll(storage ++ "    @memset(&rows, .{});\n");
        }
        if (r.reinsert) try w.writeAll(
            \\    rows[0].key.bits = 23;
            \\    const old = &rows[0];
            \\    rows[2] = .{ .key = old.key, .next = 19 };
            \\    rows[0].key.bits = 7;
            \\
        );
        if (r.slice) {
            try w.writeAll("}\n");
            try w.writeAll(run);
            try w.writeAll(storage ++ "    fill(&rows);\n");
        }
        if (r.status) try w.writeAll("    if (rows[1].status != .empty) return 1;\n");
        try w.print("    return @intCast(rows[2].key.bits + rows[{d}].next);\n}}\n", .{@as(u8, if (r.reinsert) 2 else 0)});
        if (r.nested) try w.writeAll("};\npub fn main() u8 { return Table.run(); }\n");
        if (!r.imported) return single(a, &source, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "memory.zig", .bytes = try def.toOwnedSliceSentinel(0) };
        return .{ .files = files, .expected = 42 };
    }
};

// zx unwinds several scopes while setting up a child process. Record the
// cleanup order as digits, with distinct traces for each way out of the loop.
const Cleanup = packed struct(u4) {
    inner: bool,
    loop: bool,
    outer: bool,
    braced: bool,

    fn render(r: Cleanup, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(
            \\fn step(mode: u8) error{Stop}!u32 {
            \\    if (mode == 1) return error.Stop;
            \\    return 4;
            \\}
            \\fn run(mode: u8, out: *u32) !void {
            \\    var n: u32 = 0;
            \\    defer out.* = n;
            \\
        );
        if (r.outer) try w.writeAll("    errdefer n = n * 10 + 9;\n");
        try w.writeAll("    outer: while (true) {\n        defer n = n * 10 + 6;\n");
        if (r.loop) try w.writeAll("        errdefer n = n * 10 + 5;\n");
        try w.writeAll("        const x = blk: {\n            defer n = n * 10 + 3;\n");
        if (r.inner) try w.writeAll("            errdefer n = n * 10 + 2;\n");
        try w.writeAll(if (r.braced) "            defer { n = n * 10 + 1; }\n" else "            defer n = n * 10 + 1;\n");
        try w.writeAll(
            \\            if (mode == 2) break :outer;
            \\            break :blk try step(mode);
            \\        };
            \\        n = n * 10 + x;
            \\        break;
            \\    }
            \\    n = n * 10 + 7;
            \\}
            \\pub fn main() u8 {
            \\    var n: u32 = 0;
            \\    run(0, &n) catch return 1;
            \\    if (n != 13467) return 2;
            \\    if (run(1, &n)) |_| return 3 else |_| {}
            \\
        );
        try w.print("    if (n != 1{s}3{s}6{s}) return 4;\n", .{ if (r.inner) "2" else "", if (r.loop) "5" else "", if (r.outer) "9" else "" });
        try w.writeAll("    run(2, &n) catch return 5;\n    return if (n == 1367) 42 else 6;\n}\n");
        return single(a, &source, 42);
    }
};

// The first transfer must snapshot the payload before clearing the source.
// Transferring an empty source again must clear the destination as well.
const Saved = packed struct(u4) {
    global: bool,
    nested: bool,
    wide: bool,
    clear: bool,

    fn render(r: Saved, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const File = struct {{ n: {s} }};\n", .{if (r.wide) "u32" else "u8"});
        try w.writeAll("const Child = struct { input: ?File };\n");
        if (r.nested) try w.writeAll("const State = struct {\n");
        const saved = "    var saved: ?File = null;\n";
        if (r.global) try w.writeAll(saved);
        try w.writeAll("fn run() u8 {\n");
        if (!r.global) try w.writeAll(saved);
        try w.writeAll(
            \\    var child = Child{ .input = .{ .n = 42 } };
            \\    saved = child.input;
            \\    child.input = null;
            \\    if (child.input != null) return 1;
            \\    const result = saved.?.n;
            \\
        );
        if (r.clear) try w.writeAll("    saved = child.input;\n    if (saved != null) return 2;\n");
        try w.writeAll("    return @intCast(result);\n}\n");
        if (r.nested) try w.writeAll("};\n");
        try w.print("pub fn main() u8 {{ return {s}run(); }}\n", .{if (r.nested) "State." else ""});
        return single(a, &source, 42);
    }
};

// The two switches number prongs independently. A grouped inner prong
// must still refer to its own source even if the outer order changes.
const Reflected = packed struct(u4) {
    many: bool,
    group: bool,
    extra: bool,
    guard: bool,

    fn render(r: Reflected, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("fn name(comptime T: type) [:0]const u8 {\n    return switch (@typeInfo(T)) {\n");
        if (r.extra) try w.writeAll("        .int => \"number\",\n");
        try w.writeAll("        .pointer => |p| switch (p.size) {\n");
        const label = if (r.group) ".slice, .many" else if (r.many) ".many" else ".slice";
        try w.print("            {s} => {s},\n", .{ label, if (r.guard) "if (p.child == u8) \"string\" else comptime unreachable" else "\"string\"" });
        try w.writeAll("            else => \"single\",\n        },\n        else => \"value\",\n    };\n}\n");
        try w.print("pub fn main() u8 {{ return if (name([{s}]const u8)[1] == 't') 42 else 1; }}\n", .{if (r.many) "*" else ""});
        return single(a, &source, 42);
    }
};

// ZLS passes a destructured location on to another function. The two fields
// must remain independent values, even when one is discarded.
const Destructure = packed struct(u4) {
    optional: bool,
    discard: bool,
    pair: bool,
    wide: bool,

    fn render(r: Destructure, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const number = if (r.wide) "usize" else "u8";
        try w.print("const Loc = struct {{ n: {s} }};\n", .{number});
        try w.print("fn get(n: u8) {s}struct {{ {s}, Loc }} {{\n", .{ if (r.optional) "?" else "", if (r.pair) "Loc" else number });
        if (r.optional) try w.writeAll("    if (n == 0) return null;\n");
        try w.print("    return .{{ {s}, .{{ .n = 42 - n }} }};\n}}\n", .{if (r.pair) ".{ .n = n }" else "n"});
        try w.writeAll("fn end(loc: Loc) u8 { return @intCast(loc.n); }\nfn read(n: u8) u8 {\n");
        try w.print("    {s}, const loc = get(n){s};\n", .{ if (r.discard) "_" else "const start", if (r.optional) " orelse return 1" else "" });
        const first = if (r.discard) "" else if (r.pair) "end(start) + " else "@as(u8, @intCast(start)) + ";
        try w.print("    return {s}end(loc);\n}}\npub fn main() u8 {{\n", .{first});
        if (r.optional) try w.writeAll("    if (read(0) != 1) return 2;\n");
        try w.writeAll("    return read(7);\n}\n");
        return single(a, &source, if (r.discard) 35 else 42);
    }
};

// The hover result can fail, be absent, or carry a slice. The initializer
// supplies the destination type even when the guard exits the function.
const Guarded = packed struct(u4) {
    nested: bool,
    literal: bool,
    guard: bool,
    forward: bool,

    fn render(r: Guarded, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.nested) "const Row = struct { data: union(enum) { yes: struct { bytes: []const u8 }, no } };\n" else "const Row = struct { bytes: []const u8 };\n");
        try w.writeAll(
            \\fn get(n: u8) error{Bad}!?[]const u8 {
            \\    if (n == 0) return error.Bad;
            \\    if (n == 1) return null;
            \\    return "abc";
            \\}
            \\
        );
        if (r.forward) try w.writeAll("fn fetch(n: u8) error{Bad}!?[]const u8 { return get(n); }\n");
        try w.writeAll("fn choose(n: u8) error{Bad}!?Row {\n");
        const guard = if (r.forward) "(try fetch(n)) orelse return null" else "(try get(n)) orelse return null";
        if (!r.guard) try w.print("    const bytes = {s};\n", .{guard});
        try w.print("    return {s}{{ {s}.bytes = {s}{s} }};\n}}\n", .{ if (r.literal) "Row" else ".", if (r.nested) ".data = .{ .yes = .{ " else "", if (r.guard) guard else "bytes", if (r.nested) " } }" else "" });
        try w.writeAll("fn read(n: u8) u8 {\n    const row = (choose(n) catch return 10) orelse return 29;\n");
        try w.print("    return @intCast(row.{s}bytes.len);\n}}\n", .{if (r.nested) "data.yes." else ""});
        try w.writeAll("pub fn main() u8 { return read(0) + read(1) + read(2); }\n");
        return single(a, &source, 42);
    }
};

// Only the break edges reach the join. Check sign extension and widening in
// either direction as well as both exits that bypass the joined value.
const Join = packed struct(u4) {
    first_wide: bool,
    second_wide: bool,
    signed: bool,
    inlined: bool,

    fn render(r: Join, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const wide = if (r.signed) "i64" else "u64";
        const small = if (r.signed) "i16" else "u21";
        const first = if (r.first_wide) wide else small;
        try w.print("const A = union(enum) {{ some: {s}, none }};\n", .{first});
        try w.print("const B = union(enum) {{ some: {s}, none }};\n", .{if (r.second_wide) wide else small});
        const value = if (r.signed) try a.print("-@as({s}, n)", .{first}) else "n";
        try w.print("fn left(n: u8) A {{ if (n == 0) return .none; return .{{ .some = {s} }}; }}\n", .{value});
        try w.writeAll("fn right(n: u8) B { if (n == 0) return .none; return .{ .some = n }; }\n");
        try w.writeAll(if (r.inlined) "inline " else "noinline ");
        try w.writeAll(
            \\fn pick(a: bool, n: u8) ?u8 {
            \\    const v = blk: {
            \\        if (a) {
            \\            switch (left(n)) { .some => |x| break :blk x, else => return null }
            \\        }
            \\        switch (right(n)) { .some => |x| break :blk x + 10, else => return null }
            \\    };
            \\
        );
        try w.print("    return @intCast({s} + 1);\n}}\n", .{if (r.signed) "@abs(v)" else "v"});
        try w.writeAll(
            \\fn run(a: bool, n: u8) u8 { return pick(a, n) orelse 1; }
            \\pub fn main() u8 {
            \\    if (run(true, 0) != 1 or run(false, 0) != 1) return 2;
            \\    if (run(true, 8) != 9) return 3;
            \\    return run(false, 31);
            \\}
            \\
        );
        return single(a, &source, 42);
    }
};

// zx retries a fallible load. An error must leave the destination alone,
// both before and after a successful load has supplied the payload.
const Retry = packed struct(u4) {
    caught: bool,
    nested: bool,
    slice: bool,
    forward: bool,

    fn render(r: Retry, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const Inner = struct {{ value: {s} }};\n", .{if (r.slice) "[]const u8" else "u8"});
        try w.writeAll(if (r.nested) "const Item = struct { inner: Inner };\n" else "const Item = Inner;\n");
        try w.writeAll("const State = struct { item: ?Item = null };\nfn load(ok: bool) error{Bad}!Item {\n    if (!ok) return error.Bad;\n");
        try w.print("    return .{{ {s}.value = {s}{s} }};\n}}\n", .{ if (r.nested) ".inner = .{ " else "", if (r.slice) "\"*\"" else "42", if (r.nested) " }" else "" });
        if (r.forward) try w.writeAll("fn fetch(ok: bool) error{Bad}!Item { return load(ok); }\n");
        const call = if (r.forward) "fetch(ok)" else "load(ok)";
        try w.print("fn set(s: *State, ok: bool) void {{ {s}{s} catch return;{s} }}\n", .{ if (r.caught) "s.item = " else "const value = ", call, if (r.caught) "" else " s.item = value;" });
        try w.writeAll(
            \\pub fn main() u8 {
            \\    var s: State = .{};
            \\    set(&s, false);
            \\    if (s.item != null) return 1;
            \\    set(&s, true);
            \\    set(&s, false);
            \\
        );
        try w.print("    return s.item.?.{s}value{s};\n}}\n", .{ if (r.nested) "inner." else "", if (r.slice) "[0]" else "" });
        return single(a, &source, 42);
    }
};

// A table's two slices have independent element types. Distinguish
// nominally different rows even when both have the same layout.
const Rows = packed struct(u4) {
    generic: bool,
    read_only: bool,
    bind: bool,
    slice: bool,

    fn render(r: Rows, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const elem = if (r.slice) "[]const u8" else "u8";
        try w.print("const Entry = struct {{ value: {0s} }};\nconst Other = struct {{ value: {0s} }};\n", .{elem});
        const outer = if (r.read_only) "[]const " else "[]";
        if (r.generic) try w.print("fn Table(comptime R: type) type {{ return {s}R; }}\n", .{outer});
        try w.writeAll("fn inspect(comptime T: type) u8 {\n");
        if (r.bind) try w.writeAll("    const row = @typeInfo(T).pointer.child;\n");
        try w.print("    return if (@typeInfo({s}).pointer.child == Entry) 42 else 1;\n}}\npub fn main() u8 {{\n", .{if (r.bind) "row" else "@typeInfo(T).pointer.child"});
        try w.print("    if (inspect({0s}[]const Other{1s}) != 1) return 2;\n    return inspect({0s}[]const Entry{1s});\n}}\n", .{ if (r.generic) "Table(" else outer, if (r.generic) ")" else "" });
        return single(a, &source, 42);
    }
};

// The handle hides its owner behind an opaque pointer. A callback can
// return the address of a field, even when its type lives in another file.
const Accessor = packed struct(u4) {
    imported: bool,
    nullable: bool,
    read_only: bool,
    bind: bool,

    fn render(r: Accessor, a: Allocator, _: Family) !Program {
        const item = "pub const Item = struct { n: u8 };\n";
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.imported) "const api = @import(\"api.zig\");\n" else item);
        const ty = if (r.imported) "api.Item" else "Item";
        const ptr = if (r.nullable) "?*anyopaque" else "*anyopaque";
        const result = try a.print("*{s}{s}", .{ if (r.read_only) "const " else "", ty });
        try w.print(
            \\const VTable = struct {{ get: *const fn ({0s}) {1s} }};
            \\const Box = struct {{ ptr: {0s}, vtable: *const VTable }};
            \\const State = struct {{ item: {2s} }};
            \\fn get(ctx: {0s}) {1s} {{
            \\    const s: *State = @ptrCast(@alignCast(ctx));
            \\    return &s.item;
            \\}}
            \\
        , .{ ptr, result, ty });
        try w.writeAll(
            \\fn box(s: *State) Box { return .{ .ptr = s, .vtable = &.{ .get = &get } }; }
            \\pub fn main() u8 {
            \\    var s = State{ .item = .{ .n = 41 } };
            \\    const b = box(&s);
            \\
        );
        if (r.bind) try w.writeAll("    const p = b.vtable.get(b.ptr);\n");
        const access = if (r.bind) "p" else "b.vtable.get(b.ptr)";
        if (r.read_only) {
            try w.print("    s.item.n += 1;\n    return {s}.n;\n}}\n", .{access});
        } else {
            try w.print("    {s}.n += 1;\n    return s.item.n;\n}}\n", .{access});
        }
        if (!r.imported) return single(a, &source, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "api.zig", .bytes = item };
        return .{ .files = files, .expected = 42 };
    }
};

// Compile the same files together under upstream Debug. A generator error
// or wrong prediction must stop the sweep before bs2 gets any blame.
pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    var dir = try Io.Dir.cwd().createDirPathOpen(init.io, args[1], .{});
    defer dir.close(init.io);
    var suite: Io.Writer.Allocating = .init(a);
    const families = std.enums.values(Family);
    var groups: [families.len]ProgramFamily = undefined;
    inline for (families, &groups) |family, *group| {
        const programs = try a.alloc(Program, 1 << @bitSizeOf(family.Options()));
        group.* = .{ .name = @tagName(family), .programs = programs };
        for (programs, 0..) |*program, mask| {
            const name = try a.print("{t}-{d}", .{ family, mask });
            program.* = try family.render(a, @intCast(mask));
            try dir.createDirPath(init.io, name);
            for (program.files) |file| try dir.writeFile(init.io, .{ .sub_path = try a.print("{s}/{s}", .{ name, file.path }), .data = file.bytes });
            try suite.writer.print("test \"{0s}\" {{ try @import(\"std\").testing.expectEqual(@as(u8, {1d}), @import(\"{0s}/root.zig\").main()); }}\n", .{ name, program.expected });
        }
    }
    try dir.writeFile(init.io, .{ .sub_path = "oracle.zig", .data = suite.written() });
    // Pass the same inputs as data so editing a generator cannot rebuild Sema.
    var cases: Io.Writer.Allocating = .init(a);
    try std.json.Stringify.value(&groups, .{}, &cases.writer);
    try dir.writeFile(init.io, .{ .sub_path = "cases.json", .data = cases.written() });
}
