//! Small legal Zig programs. Each family has a fixed operation and a set of
//! independent complications. Clearing any subset still gives a legal program.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Program = struct { files: []const File, expected: u8 };
const File = struct { path: []const u8, bytes: [:0]const u8 };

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
    flag,
    child,
    offset,
    widen,
    specialize,
    cursor,
    descend,
    defaults,
    levels,
    descriptors,
    paths,
    buffer,
    duration,
    fatal,
    state,
    counter,
    parents,
    fill,
    variant,
    recover,
    many,
    lane,
    cell,
    fetched,
    bulk,
    frozen,
    region,
    view,
    converted,
    peer,
    amount,
    captured,
    waiting,
    project,
    selected,
    slots,
    replace,
    context,
    tasks,
    options,
    dispatch,
    snapshot,
    receiver,
    recursive,
    wrapper,
    kinds,
    queried,
    children,
    delimiter,
    decode,
    host,
    prong,
    config,
    selection,
    grow,
    member,
    rollback,
    resolve,
    condition,
    conjoined,
    alternative,
    ordinal,
    registry,
    managed,
    primitive,
    routing,
    packet,
    pending,
    compared,
    parcel,
    constructed,
    issue,
    catalog,
    ledger,
    overwrite,
    reply,
    addressed,
    unwrapped,
    reexported,
    columns,
    lookup,
    linked,
    prepared,
    local_instance,
    fragment,
    arguments,
    results,
    derived_instance,
    backing,
    accumulator,
    stored,
    overridden,
    opened,
    pointed,
    nullable_arg,
    fallback,
    carried,
    tested,
    operand,
    leaving,
    splat,
    wrapped_instance,
    zon_pointer,
    enum_address,
    type_argument,
    forwarded_union,
    recursive_tag,
    direct_instance,
    handler,
    named_error,
    union_pointer,
    namespace_call,
    returned_union,
    shaped,
    yielding,
    escaping,
    recovering,
    enum_catch,
    written_catch,
    expanded_catch,
    converting,
    anchored,
    chosen,
    redispatch,
    accessed,
    nullable,
    packed_write,
    address,
    assigned,
    replaced,
    assigned_exit,
    located,
    static_array,
    static_field,
    comptime_view,
    comptime_rows,
    comptime_overlap,
    inline_rows,
    headings,
    attributes,
    measured,
    allocated,
    listed,
    private,
    rebound,
    anonymous_arg,
    slice_address,
    optional_default,
    inferred,
    unread,
    mutual,
    widened,
    settled,
    borrowed,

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
            .flag => Flag,
            .child => Child,
            .offset => Offset,
            .widen => Widen,
            .specialize => Specialize,
            .cursor => Cursor,
            .descend => Descend,
            .defaults => Defaults,
            .levels => Levels,
            .fatal => Fatal,
            .descriptors => Descriptors,
            .paths => Paths,
            .buffer => Buffer,
            .duration => Duration,
            .state => State,
            .counter => Counter,
            .parents => Parents,
            .fill => Fill,
            .variant => Variant,
            .recover => Recover,
            .many => Many,
            .lane => Lane,
            .cell => Cell,
            .fetched => Fetched,
            .bulk => Bulk,
            .frozen => Frozen,
            .region => Region,
            .view => View,
            .converted => Converted,
            .peer => Peer,
            .amount => Amount,
            .captured => Captured,
            .waiting => Waiting,
            .project => Project,
            .selected => Selected,
            .slots => Slots,
            .replace => Replace,
            .context => Context,
            .tasks => Tasks,
            .options => OptionsPair,
            .dispatch => Dispatch,
            .snapshot => Snapshot,
            .receiver => Receiver,
            .recursive => Recursive,
            .wrapper => Wrapper,
            .kinds => Kinds,
            .queried => Queried,
            .children => Children,
            .delimiter => Delimiter,
            .decode => Decode,
            .host => Host,
            .prong => Prong,
            .config => Config,
            .selection => Selection,
            .grow => Grow,
            .member => Member,
            .rollback => Rollback,
            .resolve => Resolve,
            .condition, .conjoined, .alternative => Condition,
            .ordinal => Ordinal,
            .registry, .managed, .primitive => Registry,
            .routing => Routing,
            .packet => Packet,
            .pending => Pending,
            .compared => Compared,
            .parcel => Parcel,
            .constructed => Constructed,
            .issue => Issue,
            .catalog => Catalog,
            .ledger => Ledger,
            .overwrite => Overwrite,
            .reply => Reply,
            .addressed => Addressed,
            .unwrapped => Unwrapped,
            .reexported => Reexported,
            .columns => Columns,
            .lookup => Lookup,
            .linked => Linked,
            .prepared => Prepared,
            .local_instance => LocalInstance,
            .fragment => Fragment,
            .arguments => Arguments,
            .results => Results,
            .derived_instance => DerivedInstance,
            .backing => Backing,
            .accumulator => Accumulator,
            .stored => Stored,
            .overridden => Overridden,
            .opened => Opened,
            .pointed => Pointed,
            .nullable_arg => NullableArg,
            .fallback => Fallback,
            .carried => Carried,
            .tested => Tested,
            .operand => Operand,
            .leaving => Leaving,
            .splat => Splat,
            .wrapped_instance => WrappedInstance,
            .zon_pointer => ZonPointer,
            .enum_address => EnumAddress,
            .type_argument => TypeArgument,
            .forwarded_union => ForwardedUnion,
            .recursive_tag => RecursiveTag,
            .direct_instance => DirectInstance,
            .handler => Handler,
            .named_error => NamedError,
            .union_pointer => UnionPointer,
            .namespace_call => NamespaceCall,
            .returned_union => ReturnedUnion,
            .shaped => Shaped,
            .yielding => Yielding,
            .escaping => Escaping,
            .recovering => Recovering,
            .enum_catch => EnumCatch,
            .written_catch => WrittenCatch,
            .expanded_catch => ExpandedCatch,
            .converting => Converting,
            .anchored => Anchored,
            .chosen => Chosen,
            .redispatch => Redispatch,
            .accessed => Accessed,
            .nullable => Nullable,
            .packed_write => PackedWrite,
            .address => Address,
            .assigned => Assigned,
            .replaced => Replaced,
            .assigned_exit => AssignedExit,
            .located => Located,
            .static_array => StaticArray,
            .static_field => StaticField,
            .comptime_view => ComptimeView,
            .comptime_rows => ComptimeRows,
            .comptime_overlap => ComptimeOverlap,
            .inline_rows => InlineRows,
            .headings => Headings,
            .attributes => Attributes,
            .measured => Measured,
            .allocated => Allocated,
            .listed => Listed,
            .private => Private,
            .rebound => Rebound,
            .anonymous_arg => AnonymousArg,
            .slice_address => SliceAddress,
            .optional_default => OptionalDefault,
            .inferred => Inferred,
            .unread => Unread,
            .mutual => Mutual,
            .widened => Widened,
            .settled => Settled,
            .borrowed => Borrowed,
        };
    }

    pub fn render(comptime family: Family, a: Allocator, mask: @Int(.unsigned, @bitSizeOf(family.Options()))) !Program {
        const options: family.Options() = @bitCast(mask);
        return options.render(a, family);
    }
};

// A length reads `n` alone, so Zig checks `a` without giving it storage.
const Unread = packed struct(u7) {
    field: enum(u4) { byte, optional, float, tag, record, tagged, pointer, record_pointer, union_pointer, slice, records, array, callback, nested, empty, wide },
    named: bool,
    inferred: bool,
    default: bool,

    fn render(r: Unread, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty: []const u8, const literal: []const u8, const name: []const u8 = switch (r.field) {
            .byte => .{ "u8", "255", "small" },
            .optional => .{ "?u8", "null", "maybe" },
            .float => .{ "f32", "1", "ratio" },
            .tag => .{ "Tag", ".x", ".last" },
            .record => .{ "Point", ".{ .z = small }", "point" },
            .tagged => .{ "Kind", ".{ .num = 3 }", ".eight" },
            .pointer => .{ "*const u8", "&3", "&cell" },
            .record_pointer => .{ "?*const Point", "&.{}", "&point" },
            .union_pointer => .{ "*const Kind", "&.c", "&Kind.eight" },
            .slice => .{ "[]const u8", "&.{ 1, small }", "text" },
            .records => .{ "[]const Point", "&.{ .{}, point }", "&points" },
            .array => .{ "[2]u8", ".{ 1, small }", "pair" },
            .callback => .{ "*const fn () u8", "&get", "get" },
            .nested => .{ "struct { p: Point = .{}, k: ?*const Kind }", ".{ .k = null }", ".{ .p = point, .k = &.eight }" },
            .empty => .{ "[0]Point", ".{}", "undefined" },
            .wide => .{ "u128", "1 << 127", "small" },
        };
        const value = if (r.named) name else literal;
        try w.writeAll(
            \\const Tag = enum { x, y, const last: Tag = .y; };
            \\const Point = struct { z: u8 = 1 };
            \\const Kind = union(enum) { num: u8, c, const eight: Kind = .{ .num = 8 }; };
            \\const small: u16 = 30;
            \\const maybe: ?u8 = 4;
            \\const ratio: f64 = 1.5;
            \\const point = Point{ .z = 2 };
            \\const points = [1]Point{point};
            \\const pair = [2]u8{ 1, 2 };
            \\const text: []const u8 = "hey";
            \\var cell: u8 = 7;
            \\fn get() u8 { return 1; }
            \\
        );
        try w.print("const Holder = struct {{ a: {s}{s}{s}, n: u8 }};\n", .{ ty, if (r.default) " = " else "", if (r.default) value else "" });
        try w.print("const h{s}{{ {s}{s}{s}.n = 42 }};\n", .{
            if (r.inferred) " = Holder" else ": Holder = .",
            if (r.default) "" else ".a = ",
            if (r.default) "" else value,
            if (r.default) "" else ", ",
        });
        try w.writeAll("var bytes: [h.n]u8 = undefined;\npub fn main() u8 {\n    return bytes.len;\n}\n");
        return single(a, &source, 42);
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

// zx stores a global pointer to a factory specialization. Its identity
// must agree at the declaration, the setter and the later dereference.
const Flag = packed struct(u4) {
    generic: bool,
    imported: bool,
    nested: bool,
    read_only: bool,

    fn render(r: Flag, a: Allocator, _: Family) !Program {
        const api = if (r.generic)
            "pub fn Cell(comptime T: type) type { return extern struct { value: T }; }\n"
        else
            "pub const Cell = extern struct { value: bool };\n";
        const ty = try a.print("{s}Cell{s}", .{ if (r.imported) "api." else "", if (r.generic) "(bool)" else "" });
        const ptr = try a.print("*{s}{s}", .{ if (r.read_only) "const " else "", ty });
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.imported) "const api = @import(\"api.zig\");\n" else api);
        try w.print("var val: {s} = .{{ .value = true }};\n", .{ty});
        if (r.nested) try w.writeAll("const State = struct {\n");
        try w.print(
            \\var flag: ?{0s} = null;
            \\fn set(p: {0s}) void {{ flag = p; }}
            \\fn check() bool {{ const p = flag orelse return false; return p.value; }}
            \\fn reset() void {{ flag = null; }}
            \\
        , .{ptr});
        if (r.nested) try w.writeAll("};\n");
        try w.print(
            \\pub fn main() u8 {{
            \\    {0s}set(&val);
            \\    if (!{0s}check()) return 1;
            \\    {0s}reset();
            \\    return if ({0s}check()) 2 else 42;
            \\}}
            \\
        , .{if (r.nested) "State." else ""});
        if (!r.imported) return single(a, &source, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "api.zig", .bytes = api };
        return .{ .files = files, .expected = 42 };
    }
};

// A const pointer prevents replacing the parent's field, not following
// the mutable pointer it stores. Exercise both the empty and live paths.
const Child = packed struct(u4) {
    read_only: bool,
    optional: bool,
    bind: bool,
    add: bool,

    fn render(r: Child, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("const Item = struct { n: u8 };\nconst Parent = struct { child: *Item };\n");
        try w.print("fn update(arg: {s}*{s}Parent) void {{\n", .{ if (r.optional) "?" else "", if (r.read_only) "const " else "" });
        try w.writeAll(if (r.optional) "    const p = arg orelse return;\n" else "    const p = arg;\n");
        if (r.bind) try w.writeAll("    const c = p.child;\n");
        try w.print("    {s}.n {s};\n}}\npub fn main() u8 {{\n", .{ if (r.bind) "c" else "p.child", if (r.add) "+= 35" else "= 42" });
        try w.print("    var item: Item = .{{ .n = 7 }};\n    {s} parent: Parent = .{{ .child = &item }};\n", .{if (r.read_only) "const" else "var"});
        if (r.optional) try w.writeAll("    update(null);\n");
        try w.writeAll("    update(&parent);\n    return item.n;\n}\n");
        return single(a, &source, 42);
    }
};

// Nested optional tags have a payload and a separate presence byte. A
// write must account for both offsets without disturbing either neighbor.
const Offset = packed struct(u4) {
    nested: bool,
    wide: bool,
    tagged: bool,
    through_call: bool,

    fn render(r: Offset, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const int = if (r.wide) "u32" else "u8";
        try w.print("const Index = {s}{s}{s};\n", .{ if (r.tagged) "enum(" else "", int, if (r.tagged) ") { _ }" else "" });
        try w.writeAll("const Cycle = struct { tag: u32 = 9, step: ?Index = null };\n");
        try w.writeAll(if (r.nested) "const State = struct { id: u64 = 7, cycle: Cycle = .{} };\n" else "const State = Cycle;\n");
        const field = if (r.nested) "cycle." else "";
        if (r.through_call) try w.print("fn set(p: *State, i: Index) void {{ p.{0s}step = i; }}\nfn clear(p: *State) void {{ p.{0s}step = null; }}\n", .{field});
        const value = if (r.tagged) "@fromBackingInt(42)" else "42";
        try w.writeAll("pub fn main() u8 {\n    var s: State = .{};\n");
        if (r.through_call) try w.print("    set(&s, {s});\n", .{value}) else try w.print("    s.{s}step = {s};\n", .{ field, value });
        try w.print("    const v = s.{s}step orelse return 1;\n", .{field});
        if (r.through_call) try w.writeAll("    clear(&s);\n") else try w.print("    s.{s}step = null;\n", .{field});
        if (r.nested) try w.writeAll("    if (s.id != 7) return 2;\n");
        try w.print("    if (s.{0s}step != null or s.{0s}tag != 9) return 3;\n", .{field});
        try w.print("    return @intCast({s});\n}}\n", .{if (r.tagged) "@backingInt(v)" else "v"});
        return single(a, &source, 42);
    }
};

// Changing the callback's error set must preserve both slice descriptors.
// Check the error name and the bytes in the caller's original buffer.
const Widen = packed struct(u4) {
    inferred: bool,
    open: bool,
    read_only: bool,
    optional: bool,

    fn render(r: Widen, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const slice = if (r.read_only) "[]const u8" else "[]u8";
        try w.print(
            \\fn copy(buf: []u8, src: []const u8) {s}!{s} {{
            \\    if (src.len == 0) return error.Empty;
            \\    buf[0] = src[0];
            \\    return buf[0..1];
            \\}}
            \\
        , .{ if (r.inferred) "" else "error{Empty}", slice });
        try w.print("fn run(buf: []u8, src: []const u8, f: fn ([]u8, []const u8) {0s}!{1s}) !{2s}{1s} {{ return try f(buf, src); }}\n", .{ if (r.open) "anyerror" else "error{Empty}", slice, if (r.optional) "?" else "" });
        try w.writeAll(
            \\pub fn main() u8 {
            \\    var buf: [2]u8 = .{ 9, 11 };
            \\    if (run(&buf, "", copy)) |_| return 1 else |e| if (e != error.Empty) return 2;
            \\    if (buf[0] != 9) return 3;
            \\    const out = run(&buf, "*", copy) catch return 4;
            \\    if (buf[0] != 42 or buf[1] != 11) return 5;
            \\
        );
        try w.print("    return {s}[0];\n}}\n", .{if (r.optional) "(out orelse return 6)" else "out"});
        return single(a, &source, 42);
    }
};

// std.math.add has a result type that is only known once the caller
// supplies T. Passing the callback and invoking it are distinct checks.
const Specialize = packed struct(u4) {
    dependent: bool,
    widen: bool,
    signed: bool,
    invoke: bool,

    fn render(r: Specialize, a: Allocator, _: Family) !Program {
        const ty = if (r.signed) "i32" else "u8";
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("fn id(comptime T: type, x: T) error{{Overflow}}!{s} {{ return x; }}\n", .{if (r.dependent) "T" else ty});
        try w.print("fn use(comptime {s}: fn (comptime type, {s}) {s}!{s}) u8 {{\n", .{ if (r.invoke) "f" else "_", ty, if (r.widen) "error{Overflow,Other}" else "error{Overflow}", ty });
        if (r.invoke) {
            try w.print("    return @intCast(f({s}, 42) catch return 1);\n", .{ty});
        } else try w.writeAll("    return 42;\n");
        try w.writeAll("}\npub fn main() u8 { return use(id); }\n");
        return single(a, &source, 42);
    }
};

// Opaque types have a namespace but no value layout. Re-exporting the
// type must leave both qualified calls and method syntax usable.
const Cursor = packed struct(u4) {
    opaque_type: bool,
    reexport: bool,
    method: bool,
    read_only: bool,

    fn render(r: Cursor, a: Allocator, _: Family) !Program {
        const files = try a.alloc(File, if (r.reexport) 3 else 2);
        const path = if (r.reexport) "api.zig" else "cursor.zig";
        files[0] = .{ .path = "root.zig", .bytes = try a.printSentinel(
            \\const api = @import("{s}");
            \\pub fn main() u8 {{ const p = api.Cursor.create(); return {s}; }}
            \\
        , .{ path, if (r.method) "p.value()" else "api.Cursor.value(p)" }, 0) };
        files[1] = .{ .path = "cursor.zig", .bytes = try a.printSentinel(
            \\pub const Cursor = {0s} {{
            \\    pub fn create() *{1s}Cursor {{ return @ptrFromInt(8); }}
            \\    pub fn value(self: *{1s}Cursor) u8 {{ return @intCast(@intFromPtr(self) + 34); }}
            \\}};
            \\
        , .{ if (r.opaque_type) "opaque" else "struct", if (r.read_only) "const " else "" }, 0) };
        if (r.reexport) files[2] = .{ .path = "api.zig", .bytes = "pub const Cursor = @import(\"cursor.zig\").Cursor;\n" };
        return .{ .files = files, .expected = 42 };
    }
};

// A recursive decoder must share a runtime specialization even when its
// result names the slice element through another file.
const Descend = packed struct(u4) {
    generic: bool,
    recursive: bool,
    imported: bool,
    padded: bool,

    fn render(r: Descend, a: Allocator, _: Family) !Program {
        const rows = try a.printSentinel(
            \\pub const Row = struct {{ {s}n: u8 }};
            \\pub const rows = [_]Row{{ .{{ .n = 39 }}, .{{ .n = 11 }} }};
            \\
        , .{if (r.padded) "pad: u64 = 7, " else ""}, 0);
        const data = if (r.imported) "data." else "";
        const slice = try a.print("[]const {s}Row", .{data});
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.imported) "const data = @import(\"rows.zig\");\n" else rows);
        try w.print("fn descend({s}{s}n: u8) error{{Missing,Empty}}!{s} {{\n", .{ if (r.generic) "comptime T: type, " else "", if (r.recursive) "depth: u8, " else "", if (r.generic) "T" else slice });
        if (r.recursive) try w.print("    if (depth != 0) return descend({s}depth - 1, n);\n", .{if (r.generic) "T, " else ""});
        try w.print(
            \\    if (n == 1) return error.Missing;
            \\    if (n == 2) return error.Empty;
            \\    return &{s}rows;
            \\}}
            \\fn read(n: u8) u8 {{
            \\    const value = descend({s}{s}n) catch |err| return if (err == error.Empty) 2 else 1;
            \\    if (value.len != 2 or value[1].n != 11) return 4;
            \\    return value[0].n;
            \\}}
            \\pub fn main() u8 {{
            \\    if (read(1) != 1 or read(2) != 2) return 7;
            \\    return read(0) + 3;
            \\}}
            \\
        , .{ data, if (r.generic) try a.print("{s}, ", .{slice}) else "", if (r.recursive) "2, " else "" });
        if (!r.imported) return single(a, &source, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "rows.zig", .bytes = rows };
        return .{ .files = files, .expected = 42 };
    }
};

// zx puts computed paths in a different file from the options that use them.
const Defaults = packed struct(u4) {
    concat: bool,
    call: bool,
    padded: bool,
    bind: bool,

    fn render(r: Defaults, a: Allocator, _: Family) !Program {
        const files = try a.alloc(File, 3);
        files[0] = .{ .path = "root.zig", .bytes = try a.printSentinel(
            \\const api = @import("api.zig");
            \\pub fn main() u8 {{ {s}return api.read({s}); }}
            \\
        , .{ if (r.bind) "const opts: api.Options = .{}; " else "", if (r.bind) "opts" else ".{}" }, 0) };
        files[1] = .{ .path = "api.zig", .bytes = try a.printSentinel(
            \\const paths = @import("paths.zig");
            \\pub const Options = struct {{ {s}dir: []const u8 = paths.path }};
            \\pub fn read(opts: Options) u8 {{
            \\    if (opts.dir.len != 5 or opts.dir[2] != 'c') return 1;
            \\    return opts.dir[4];
            \\}}
            \\
        , .{if (r.padded) "enabled: bool = true, " else ""}, 0) };
        const expr = if (r.concat) "\"ab\" ++ \"c/*\"" else "\"abc/*\"";
        files[2] = .{ .path = "paths.zig", .bytes = if (r.call)
            try a.printSentinel("pub const path = make();\nfn make() *const [5]u8 {{ return {s}; }}\n", .{expr}, 0)
        else
            try a.printSentinel("pub const path = {s};\n", .{expr}, 0) };
        return .{ .files = files, .expected = '*' };
    }
};

// The ZON decoder visits a nested slice and its row in the same call tree.
// The two instantiations return the same ABI pair but take different paths.
const Levels = packed struct(u4) {
    nested: bool,
    recursive: bool,
    both: bool,
    imported: bool,

    fn render(r: Levels, a: Allocator, _: Family) !Program {
        const files = try a.alloc(File, if (r.imported) 2 else 1);
        const row = "pub const Row = struct { n: u8 };\n";
        if (r.imported) files[1] = .{ .path = "data.zig", .bytes = row };
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.imported) "const Row = @import(\"data.zig\").Row;\n" else row);
        try w.print("fn descend(comptime T: type{s}) error{{Missing}}!T {{\n", .{if (r.recursive) ", depth: u8" else ""});
        if (r.recursive) try w.writeAll("    if (depth != 0) return descend(T, depth - 1);\n");
        try w.writeAll(
            \\    if (@typeInfo(@typeInfo(T).pointer.child) == .@"struct") return error.Missing;
            \\    return &.{};
            \\}
            \\pub fn main() u8 {
            \\
        );
        const depth = if (r.recursive) ", 2" else "";
        const outer = try a.print("    const rows = descend([]const []const Row{s}) catch return 1;\n    if (rows.len != 0) return 2;\n", .{depth});
        const inner = try a.print("    if (descend([]const Row{s})) |_| return 3 else |_| {{}}\n", .{depth});
        try w.writeAll(if (r.nested) outer else inner);
        if (r.both) try w.writeAll(if (r.nested) inner else outer);
        try w.writeAll("    return 42;\n}\n");
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        return .{ .files = files, .expected = 42 };
    }
};

// zx fills an argv buffer through a pointer to an array of slices. Read the
// untouched row too: copying the array or using the wrong stride changes it.
const Descriptors = packed struct(u4) {
    write_call: bool,
    read_call: bool,
    loop: bool,
    reverse: bool,

    fn render(r: Descriptors, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        if (r.read_call) try w.writeAll("fn read(rows: *const [3][]const u8, i: usize) u8 { return rows[i][rows[i].len - 1]; }\n");
        if (r.write_call) try w.writeAll("fn copy(dst: *[3][]const u8, src: []const []const u8) void {\n") else try w.writeAll("pub fn main() u8 {\n    var dst: [3][]const u8 = undefined;\n    dst[2] = \"!\";\n");
        const rows = if (r.reverse) "&.{ \"abc*\", \"x\" }" else "&.{ \"x\", \"abc*\" }";
        if (!r.write_call) try w.print("    const src: []const []const u8 = {s};\n", .{rows});
        try w.writeAll(if (r.loop) "    for (src, 0..) |row, i| dst[i] = row;\n" else "    dst[0] = src[0];\n    dst[1] = src[1];\n");
        if (r.write_call) try w.print("}}\npub fn main() u8 {{\n    var dst: [3][]const u8 = undefined;\n    dst[2] = \"!\";\n    copy(&dst, {s});\n", .{rows});
        const ix: u8 = @intFromBool(!r.reverse);
        if (r.read_call) {
            try w.print("    if (read(&dst, 2) != '!' or read(&dst, {d}) != 'x') return 1;\n    return read(&dst, {d});\n", .{ 1 - ix, ix });
        } else try w.print("    if (dst[2][0] != '!' or dst[{d}][0] != 'x') return 1;\n    return dst[{d}][3];\n", .{ 1 - ix, ix });
        try w.writeAll("}\n");
        return single(a, &source, '*');
    }
};

// File-level ignore lists include computed paths in either row. Keep the
// backing bytes visible, not just the lengths in the frozen descriptors.
const Paths = packed struct(u4) {
    concat: bool,
    imported: bool,
    reverse: bool,
    iterate: bool,

    fn render(r: Paths, a: Allocator, _: Family) !Program {
        const sep = if (r.imported) "@import(\"sep.zig\").sep" else "\"/\"";
        const path = if (r.concat) try a.print("\"a\" ++ {s} ++ \"*\"", .{sep}) else if (r.imported) "@import(\"sep.zig\").path" else "\"a/*\"";
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const rows = [_][]const u8{{ {s}, {s} }};\npub fn main() u8 {{\n", .{ if (r.reverse) "\"x\"" else path, if (r.reverse) path else "\"x\"" });
        if (r.iterate) {
            try w.writeAll("    for (rows) |row| if (row.len == 3 and row[1] == '/') return row[2];\n    return 1;\n");
        } else try w.print("    const row = rows[{d}];\n    if (row.len != 3 or row[1] != '/') return 2;\n    return row[2];\n", .{@intFromBool(r.reverse)});
        try w.writeAll("}\n");
        if (!r.imported) return single(a, &source, '*');
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "sep.zig", .bytes = "pub const sep = \"/\";\npub const path = \"a/*\";\n" };
        return .{ .files = files, .expected = '*' };
    }
};

// std.Progress defaults to a shared buffer. Mutate after constructing the
// options so an accidental snapshot can never agree with an actual borrow.
const Buffer = packed struct(u4) {
    default: bool,
    read_only: bool,
    padded: bool,
    bind: bool,

    fn render(r: Buffer, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("var buffer: [3]u8 = undefined;\nconst Options = struct {{ {s}buf: []{s}u8{s} }};\n", .{ if (r.padded) "flag: u32 = 123, " else "", if (r.read_only) "const " else "", if (r.default) " = &buffer" else "" });
        try w.writeAll("fn use(opts: Options) u8 {\n    buffer[2] = 40;\n    if (opts.buf.len != 3 or opts.buf[2] != 40) return 1;\n");
        if (r.padded) try w.writeAll("    if (opts.flag != 123) return 2;\n");
        try w.writeAll(if (r.read_only) "    buffer[2] += 2;\n    return opts.buf[2];\n" else "    opts.buf[2] += 2;\n    return buffer[2];\n");
        try w.writeAll("}\npub fn main() u8 {\n    buffer[2] = 7;\n");
        const opts = if (r.default) ".{}" else ".{ .buf = &buffer }";
        if (r.bind) try w.print("    const o: Options = {s};\n    return use(o);\n", .{opts}) else try w.print("    return use({s});\n", .{opts});
        try w.writeAll("}\n");
        return single(a, &source, 42);
    }
};

// std.Progress constructs a duration in a field default. An i96 needs two
// words even when the argument fits in one. Check the sign and both halves.
const Duration = packed struct(u4) {
    high: bool,
    negative: bool,
    qualified: bool,
    bind: bool,

    fn render(r: Duration, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const sign = if (r.negative) "-" else "";
        try w.print(
            \\const D = struct {{
            \\    ns: i96,
            \\    pub fn from(x: i64) D {{ return .{{ .ns = @as(i96, x) * {s} }}; }}
            \\}};
            \\const Options = struct {{ duration: D = {s}.from({s}21) }};
            \\fn get(opts: Options) u8 {{ return if (opts.duration.ns == {s}{s}) 42 else 1; }}
            \\pub fn main() u8 {{
            \\    {s}
            \\}}
            \\
        , .{ if (r.high) "0x10000000000000003" else "2", if (r.qualified) "D" else "", sign, sign, if (r.high) "0x15000000000000003f" else "42", if (r.bind) "const opts: Options = .{}; return get(opts);" else "return get(.{});" });
        return single(a, &source, 42);
    }
};

// A mutable global initialized from a type member owns its own copy, even
// when the type and the member's initializer depend on a factory capture.
const State = packed struct(u4) {
    factory: bool,
    typed: bool,
    rows: bool,
    second: bool,

    fn render(r: State, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.factory) "fn make(comptime n: u8) type { return struct {\n" else "const T = struct {\n");
        if (r.rows) {
            try w.print("    rows: [{s}][]const u8,\n    pub const init: @This() = .{{ .rows = undefined }};\n", .{if (r.factory) "n" else "3"});
        } else {
            try w.print("    value: u8,\n    pub const init: @This() = .{{ .value = {s} }};\n", .{if (r.factory) "n" else "41"});
        }
        try w.writeAll("};\n");
        if (r.factory) try w.print("}}\nconst T = make({d});\n", .{if (r.rows) @as(u8, 3) else 41});
        const annotation = if (r.typed) ": T" else "";
        try w.print("var first{s} = T.init;\n", .{annotation});
        if (r.second) try w.print("var other{s} = T.init;\n", .{annotation});
        try w.writeAll("pub fn main() u8 {\n");
        if (r.rows) {
            try w.writeAll("    first.rows[2] = \"a*\";\n");
            if (r.second) try w.writeAll("    other.rows[2] = \"xx\";\n");
            try w.writeAll("    return first.rows[2][1];\n");
        } else {
            try w.writeAll("    first.value += 1;\n");
            if (r.second) try w.writeAll("    if (other.value != 41) return 2;\n");
            try w.writeAll("    return first.value;\n");
        }
        try w.writeAll("}\n");
        return single(a, &source, 42);
    }
};

// A progress counter chooses its index type from a captured switch. Use
// both specializations so accidentally reusing the first layout is visible.
const Counter = packed struct(u4) {
    sibling: bool,
    typed: bool,
    reverse: bool,
    wide_first: bool,

    fn render(r: Counter, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("fn make(comptime on: bool) type { return struct {\n");
        if (r.sibling) try w.writeAll("    const enabled = on;\n");
        try w.print("    const Index = if ({s}) {s};\n", .{ if (r.sibling) "enabled" else "on", if (r.reverse) "u16 else u8" else "u8 else u16" });
        try w.writeAll("    index: Index,\n    pub const init: @This() = .{ .index = 41 };\n}; }\n");
        for (0..2) |i| {
            const wide = (i == 0) == r.wide_first;
            const ty = if (wide) "Wide" else "Narrow";
            try w.print("const {s} = make({});\nvar {s}{s} = {s}.init;\n", .{ ty, wide == r.reverse, if (wide) "wide" else "narrow", if (r.typed) try a.print(": {s}", .{ty}) else "", ty });
        }
        try w.writeAll("pub fn main() u8 {\n    wide.index += 256;\n    if (wide.index != 297 or @sizeOf(Narrow) != 1) return 1;\n    narrow.index += 1;\n    return narrow.index;\n}\n");
        return single(a, &source, 42);
    }
};

// The parent array in std.Progress stores non-exhaustive enum values, not
// declaration indices. Check both ends of the fill and its neighboring field.
const Parents = packed struct(u4) {
    qualified: bool,
    global: bool,
    wide: bool,
    second: bool,

    fn render(r: Parents, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        if (r.qualified) try w.writeAll("const Node = struct { ");
        try w.print("const Parent = enum({s}) {{ unused = {s}, none = 253, _ }};\n", .{ if (r.wide) "u16" else "u8", if (r.wide) "510" else "254" });
        if (r.qualified) try w.writeAll("};\n");
        try w.print("const State = struct {{ parents: [3]{s}Parent, n: u8 }};\n", .{if (r.qualified) "Node." else ""});
        const state = "var state: State = undefined;\n";
        if (r.global) try w.writeAll(state);
        try w.writeAll("pub fn main() u8 {\n");
        if (!r.global) try w.writeAll(state);
        try w.print("    state.n = 42;\n    @memset(&state.parents, .{0s});\n    if (state.parents[0] != .{0s} or state.parents[2] != .{0s}) return 1;\n    return state.n;\n}}\n", .{if (r.second) "none" else "unused"});
        return single(a, &source, 42);
    }
};

const Fill = packed struct(u4) {
    inferred: bool,
    padding: bool,
    global: bool,
    subrange: bool,

    fn render(r: Fill, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("const Flags = packed struct(u8) { active: bool, padding: u3 = 0, count: u4 };\n");
        const storage = "var flags: [3]Flags = undefined;\n";
        if (r.global) try w.writeAll(storage);
        try w.writeAll("pub fn main() u8 {\n");
        if (!r.global) try w.writeAll(storage);
        if (r.subrange) try w.writeAll("    flags[0] = .{ .active = false, .count = 1 };\n");
        try w.print("    @memset({s}, {s}{{ .active = true, {s}.count = 3 }});\n", .{ if (r.subrange) "flags[1..]" else "&flags", if (r.inferred) "." else "Flags", if (r.padding) ".padding = 5, " else "" });
        const byte: u8 = if (r.padding) 59 else 49;
        try w.print("    if (@as(u8, @bitCast(flags[0])) != {d}) return 1;\n    return if (@as(u8, @bitCast(flags[2])) == {d}) 42 else 2;\n}}\n", .{ if (r.subrange) 16 else byte, byte });
        return single(a, &source, 42);
    }
};

const Variant = packed struct(u4) {
    global: bool,
    initial_payload: bool,
    padded: bool,
    reset: bool,

    fn render(r: Variant, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const Mode = union(enum) {{ off, on, value: u32 }};\nconst State = struct {{ {s}mode: Mode }};\n", .{if (r.padded) "n: u64 = 42, " else ""});
        const state = try a.print("var state: State = .{{ .mode = {s} }};\n", .{if (r.initial_payload) ".{ .value = 123 }" else ".off"});
        if (r.global) try w.writeAll(state);
        try w.writeAll("pub fn main() u8 {\n");
        if (!r.global) try w.writeAll(state);
        try w.writeAll("    state.mode = .on;\n    if (state.mode != .on) return 1;\n");
        if (r.reset) try w.writeAll("    state.mode = .off;\n    if (state.mode != .off) return 2;\n");
        if (r.padded) try w.writeAll("    if (state.n != 42) return 3;\n");
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// zx recovers missing-file metadata but forwards other errors. The success
// and recovery arms join ordinary records, with no optional tag between them.
const Recover = packed struct(u4) {
    fallback: bool,
    explicit: bool,
    typed: bool,
    call: bool,

    fn render(r: Recover, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(
            \\const Info = struct { size: u64, kind: u8 };
            \\fn read(n: u8) error{Missing,Denied}!Info {
            \\    if (n == 0) return error.Missing;
            \\    if (n == 1) return error.Denied;
            \\    return .{ .size = n, .kind = 2 };
            \\}
            \\
        );
        const literal = "Info{ .size = 0, .kind = 40 }";
        if (r.call) try w.print("fn missing() Info {{ return {s}; }}\n", .{literal});
        try w.print("fn get(n: u8) {s}!u8 {{\n    const info{s} = read(n) catch |err| switch (err) {{\n", .{ if (r.explicit) "error{Missing,Denied}" else "", if (r.typed) ": Info" else "" });
        const value = if (r.call) "missing()" else literal;
        if (r.fallback) {
            try w.print("        error.Denied => return err,\n        else => {s},\n", .{value});
        } else try w.print("        error.Missing => {s},\n        else => return err,\n", .{value});
        try w.writeAll(
            \\    };
            \\    if (info.size != n) return 3;
            \\    return info.kind;
            \\}
            \\pub fn main() u8 {
            \\    if (get(1)) |_| return 1 else |err| if (err != error.Denied) return 2;
            \\    return (get(0) catch return 4) + (get(2) catch return 5);
            \\}
            \\
        );
        return single(a, &source, 42);
    }
};

// A hash table both indexes its values and hands out pointers to them. The
// optional tag is part of the element, not a second independent allocation.
const Many = packed struct(u4) {
    wide: bool,
    borrow: bool,
    generic: bool,
    reverse: bool,

    fn render(r: Many, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty = if (r.wide) "?u32" else "?u8";
        try w.print("fn put(p: {s}, i: usize, v: {s}) void {{\n", .{ if (r.generic) "anytype" else try a.print("[*]{s}", .{ty}), ty });
        try w.writeAll(if (r.borrow) "    const q = &p[i];\n    q.* = v;\n" else "    p[i] = v;\n");
        try w.print("}}\npub fn main() u8 {{\n    var slots = [_]{s}{{ 17, null, 99 }};\n    const p = slots[0..].ptr;\n", .{ty});
        const set = "    put(p, 1, 25);\n";
        const clear = "    put(p, 2, null);\n";
        try w.writeAll(if (r.reverse) clear ++ set else set ++ clear);
        try w.writeAll("    if (slots[2] != null) return 1;\n    return @intCast(slots[0].? + slots[1].?);\n}\n");
        return single(a, &source, 42);
    }
};

const Lane = packed struct(u4) {
    array: bool,
    generic: bool,
    wide: bool,
    clear: bool,

    fn render(r: Lane, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("fn Entry(comptime T: type) type { return struct { p: *T }; }\n");
        if (r.generic) try w.writeAll("fn put(comptime T: type, e: Entry(T), v: T) void { e.p.* = v; }\n");
        const ty = if (r.wide) "?u32" else "?u8";
        try w.writeAll("pub fn main() u8 {\n");
        if (r.array) {
            try w.print("    var slots = [_]{s}{{ 17, null, 99 }};\n", .{ty});
        } else try w.print("    var slot: {s} = null;\n", .{ty});
        const target = if (r.array) "slots[1]" else "slot";
        try w.print("    const e = Entry({s}){{ .p = &{s} }};\n", .{ ty, target });
        const store = if (r.generic) try a.print("put({s}, e, ", .{ty}) else "e.p.* = ";
        const end = if (r.generic) ");\n" else ";\n";
        if (r.clear) try w.print("    {0s}7{1s}    {0s}null{1s}    if ({2s} != null) return 1;\n", .{ store, end, target });
        try w.print("    {s}42{s}", .{ store, end });
        if (r.array) try w.writeAll("    if (slots[0].? != 17 or slots[2].? != 99) return 2;\n");
        try w.print("    return @intCast({s} orelse return 3);\n}}\n", .{target});
        return single(a, &source, 42);
    }
};

// A hash table can fill a run of empty slots or copy several at once.
// Check both sides of the run so using the payload width as stride is visible.
const Bulk = packed struct(u5) {
    copy: bool,
    clear: bool,
    wide: bool,
    slice: bool,
    direct: bool,

    fn render(r: Bulk, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const optional = if (r.wide) "?u32" else "?u8";
        const ty = if (r.direct) optional else "T";
        if (!r.direct) try w.print("const T = {s};\n", .{optional});
        try w.print("fn fill(out: {s}{s}, n: {s}) void {{\n", .{ if (r.slice) "[]" else "*[2]", ty, ty });
        if (r.copy) {
            try w.print("    const src = [2]{s}{{ n, 17 }};\n    @memcpy(out, &src);\n", .{ty});
        } else try w.writeAll("    @memset(out, n);\n");
        const value = if (r.clear) "null" else if (r.wide) "65578" else "42";
        try w.print("}}\npub fn main() u8 {{\n    var a = [_]{s}{{ 13, 31, 32, 81 }};\n    fill(a[1..3], {s});\n", .{ ty, value });
        try w.writeAll("    if (a[0].? != 13 or a[3].? != 81) return 1;\n");
        try w.print("    if (a[1] != {s} or a[2] != {s}) return 2;\n    return 42;\n}}\n", .{ value, if (r.copy) "17" else value });
        return single(a, &source, 42);
    }
};

// A comptime row is copied to runtime memory. Present zero must stay
// distinct from null, including in the second row of a nested array.
const Frozen = packed struct(u4) {
    nested: bool,
    wide: bool,
    reversed: bool,
    named: bool,

    fn render(r: Frozen, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const R = struct {{ slots: {s}[3]?{s}, tail: u8 }};\n", .{ if (r.nested) "[2]" else "", if (r.wide) "u32" else "u8" });
        const row = if (r.reversed) ".{ null, 0, 25 }" else ".{ 0, null, 25 }";
        try w.print("fn make() R {{ return .{{ .slots = {s}, .tail = 17 }}; }}\n", .{if (r.nested) try a.print(".{{ .{{ 5, 7, null }}, {s} }}", .{row}) else row});
        if (r.named) try w.writeAll("const table = make();\n");
        try w.print("fn read(r: R) u8 {{\n    const slots = r.slots{s};\n", .{if (r.nested) "[1]" else ""});
        if (r.nested) try w.writeAll("    if (r.slots[0][1].? != 7) return 1;\n");
        try w.print("    if (slots[{d}] != 0 or slots[{d}] != null) return 2;\n", .{ @intFromBool(r.reversed), @intFromBool(!r.reversed) });
        try w.print("    return @as(u8, @intCast(slots[2].?)) + r.tail;\n}}\npub fn main() u8 {{ return read({s}); }}\n", .{if (r.named) "table" else "comptime make()"});
        return single(a, &source, 42);
    }
};

// zwasm's memory region stores an aligned many pointer. The alignment
// describes the backing bytes, not the pointer field or the enclosing type.
const Region = packed struct(u4) {
    named: bool,
    imported: bool,
    writable: bool,
    wide: bool,

    fn render(r: Region, a: Allocator, _: Family) !Program {
        const elem = if (r.wide) "u16" else "u8";
        const decl = try a.printSentinel("{s}pub const Region = struct {{ base: [*]align({s}) {s}{s}, len: usize }};\n", .{
            if (r.named) "const alignment = 16;\n" else "", if (r.named) "alignment" else "16", if (r.writable) "" else "const ", elem,
        }, 0);
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.imported) "const Region = @import(\"api.zig\").Region;\n" else decl);
        try w.writeAll("fn read(p: *const Region) u8 {\n");
        if (r.writable) try w.writeAll("    p.base[p.len - 1] += 1;\n");
        try w.print("    return @intCast(p.base[p.len - 1]{s});\n}}\n", .{if (r.wide) " - 256" else ""});
        try w.print("pub fn main() u8 {{\n    var data: [2]{s} align(16) = .{{ 11, {d} }};\n", .{ elem, @as(u16, if (r.wide) 298 else 42) - @intFromBool(r.writable) });
        try w.writeAll("    const p = Region{ .base = &data, .len = data.len };\n    if (@alignOf(Region) != @alignOf(usize)) return 1;\n    return read(&p);\n}\n");
        if (!r.imported) return single(a, &source, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "api.zig", .bytes = decl };
        return .{ .files = files, .expected = 42 };
    }
};

// A local view may hold a null slice, a present empty slice or a run of
// tagged items. All three take different paths without reading a payload.
const View = packed struct(u4) {
    imported: bool,
    local: bool,
    receiver: bool,
    capture: bool,

    fn render(r: View, a: Allocator, _: Family) !Program {
        const item = "pub const Item = union(enum) { n: u8, other: void };\n";
        const ty = if (r.imported) "api.Item" else "Item";
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.imported) "const api = @import(\"api.zig\");\n" else item);
        const header = try a.print("fn run(items: []const {s}, present: bool) u8 {{\n", .{ty});
        if (r.local) try w.writeAll(header);
        try w.print("const View = struct {{\n    slice: ?[]const {s},\n    fn read(s: {s}@This()) u8 {{\n", .{ ty, if (r.receiver) "*const " else "" });
        try w.writeAll(if (r.capture) "        if (s.slice) |v| return @intCast(v.len);\n        return 40;\n" else "        const v = s.slice orelse return 40;\n        return @intCast(v.len);\n");
        try w.writeAll("    }\n};\n");
        if (!r.local) try w.writeAll(header);
        try w.writeAll(
            \\    const v = View{ .slice = if (present) items else null };
            \\    return v.read();
            \\}
            \\pub fn main() u8 {
            \\    if (run(&.{.other}, false) != 40 or run(&.{}, true) != 0) return 1;
            \\    return 40 + run(&.{ .other, .other }, true);
            \\}
            \\
        );
        if (!r.imported) return single(a, &source, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "api.zig", .bytes = item };
        return .{ .files = files, .expected = 42 };
    }
};

// zwasm populates an optional tagged field with a fallible conversion.
// Observe all three exits: payload, null and conversion failure.
const Converted = packed struct(u4) {
    slot: bool,
    sibling: bool,
    caught: bool,
    wide: bool,

    fn render(r: Converted, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const U = union(enum) {{ n: {s}, other: void }};\n", .{if (r.wide) "u32" else "u8"});
        try w.print("const Row = struct {{ {s}payload: ?U }};\n", .{if (r.sibling) "name: []const u8, " else ""});
        try w.writeAll(
            \\fn convert(n: u8) error{Bad}!U {
            \\    if (n == 0) return error.Bad;
            \\    return .{ .n = n };
            \\}
            \\fn run(c: ?u8) error{Bad}!u8 {
            \\
        );
        try w.writeAll(if (r.slot) "    var row: Row = undefined;\n    const p = &row;\n    p.* = .{ " else "    const row = Row{ ");
        if (r.sibling) try w.writeAll(".name = \"ab\", ");
        try w.writeAll(".payload = if (c) |n| ");
        try w.writeAll(if (r.caught) "convert(n) catch return 1" else "try convert(n)");
        try w.writeAll(" else null };\n");
        if (r.sibling) try w.writeAll("    if (row.name.len != 2) return 8;\n");
        try w.writeAll(
            \\    const value = row.payload orelse return 2;
            \\    return @intCast(value.n);
            \\}
            \\pub fn main() u8 {
            \\    if ((run(null) catch 0) != 2) return 3;
            \\
        );
        try w.print("    if ((run(0) catch 7) != {d}) return 4;\n", .{@as(u8, if (r.caught) 1 else 7)});
        try w.writeAll("    return run(42) catch 5;\n}\n");
        return single(a, &source, 42);
    }
};

// revo's nested conditionals leave a null peer opposite a scalar.
// The other paths return before the join, including in the inner branch.
const Peer = packed struct(u4) {
    wide: bool,
    explicit: bool,
    inverted: bool,
    capture: bool,

    fn render(r: Peer, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty = if (r.wide) "usize" else "u8";
        try w.print("fn pick(a: ?{0s}, b: ?{0s}) u8 {{\n    const m", .{ty});
        if (r.explicit) try w.print(": ?{s}", .{ty});
        try w.writeAll(" = if (a) |x|\n        ");
        try w.writeAll(if (r.inverted) "if (x != 0) return 3 else null" else "if (x == 0) null else return 3");
        try w.writeAll("\n    else if (b) |y| y else return 5;\n");
        try w.writeAll(if (r.capture) "    if (m) |v| return @intCast(v);\n    return 4;\n" else "    return @intCast(m orelse 4);\n");
        try w.writeAll(
            \\}
            \\pub fn main() u8 {
            \\    if (pick(0, 99) != 4 or pick(1, 8) != 3 or pick(null, null) != 5) return 1;
            \\    return pick(null, 42);
            \\}
            \\
        );
        return single(a, &source, 42);
    }
};

const Amount = packed struct(u4) {
    wide: bool,
    method: bool,
    optional: bool,
    signed: bool,

    fn render(r: Amount, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const float = if (r.wide) "f64" else "f32";
        const int = if (r.signed) "i32" else "usize";
        const ty = try a.print("{s}{s}", .{ if (r.optional) "?" else "", float });
        try w.print("const Data = struct {{ x: {s}, ", .{if (r.method) float else ty});
        if (r.method) try w.print("fn num(d: Data) {s} {{ return d.x; }}", .{ty});
        try w.writeAll(" };\nconst U = union(enum) { ok: Data, failed };\n");
        try w.print("fn read(u: U) {0s} {{\n    const v = switch (u) {{\n        .ok => |d| @as({0s}, @intFromFloat(d.{1s}{2s})),\n", .{ int, if (r.method) "num()" else "x", if (r.optional) ".?" else "" });
        try w.writeAll(
            \\        else => return 7,
            \\    };
            \\    return v;
            \\}
            \\pub fn main() u8 {
            \\    if (read(.failed) != 7) return 1;
            \\    return @intCast(read(.{ .ok = .{ .x = 42.75 } }));
            \\}
            \\
        );
        return single(a, &source, 42);
    }
};

// revo captures a tagged argument in a type factory, then reflects on it
// through another function. The factory may live in a namespace.
const Captured = packed struct(u4) {
    nested: bool,
    typed: bool,
    other: bool,
    inline_query: bool,

    fn render(r: Captured, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("const Kind = union(enum) { yes, no };\n");
        if (r.nested) try w.writeAll("const N = struct {\n");
        try w.print("fn Item(comptime k: Kind, comptime n: {s}) type {{\n", .{if (r.typed) "u8" else "anytype"});
        try w.writeAll("    return struct { pub const tag = k; pub const size = n; value: u8 };\n}\n");
        if (r.nested) try w.writeAll("};\n");
        if (r.inline_query) try w.writeAll("inline ");
        try w.writeAll("fn hasTag(comptime T: type) bool { return @hasDecl(T, \"tag\"); }\npub fn main() u8 {\n");
        try w.print("    const T = {s}Item(.{s}, 42);\n", .{ if (r.nested) "N." else "", if (r.other) "no" else "yes" });
        try w.writeAll("    return if (comptime hasTag(T)) 42 else 1;\n}\n");
        return single(a, &source, 42);
    }
};

// A single call produces the destination. Repeating it during assignment
// would update the counter twice even if the payload is correct.
const Waiting = packed struct(u4) {
    wide: bool,
    receiver: bool,
    tagged: bool,
    use_again: bool,

    fn render(r: Waiting, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty = if (r.wide) "usize" else "u8";
        try w.print("const Wait = {s}send: {s} }};\n", .{ if (r.tagged) "union(enum) { none, " else "struct { ", ty });
        try w.writeAll("const State = struct { wait: Wait, calls: u8 = 0,\n");
        if (!r.receiver) try w.writeAll("};\n");
        try w.writeAll("fn current(s: *State) *State { s.calls += 1; return s; }\n");
        if (r.receiver) try w.writeAll("};\n");
        try w.print("pub fn main() u8 {{\n    var state = State{{ .wait = {s} }};\n", .{if (r.tagged) ".none" else ".{ .send = 3 }"});
        try w.print("    const ptr = {s};\n    ptr.wait = .{{ .send = 41 }};\n", .{if (r.receiver) "state.current()" else "current(&state)"});
        try w.print("    return @as(u8, @intCast({s}.wait.send)) + state.calls;\n}}\n", .{if (r.use_again) "ptr" else "state"});
        return single(a, &source, 42);
    }
};

const Project = packed struct(u4) {
    named: bool,
    sibling: bool,
    reversed: bool,
    edit: bool,

    fn render(r: Project, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        if (r.named) try w.writeAll("const Mode = enum { script, other };\n");
        const mode = if (r.named) "Mode" else "enum { script, other }";
        try w.print("const Project = struct {{ {s}mode: {s}{s} }};\n", .{ if (r.reversed) "root: []const u8, " else "", mode, if (r.reversed) "" else ", root: []const u8" });
        try w.writeAll("const Session = struct { project: Project = .{ .mode = .script, .root = \"*abc\" }, ");
        if (r.sibling) try w.writeAll("other: Project = .{ .mode = .other, .root = \"\" }, ");
        try w.writeAll("};\npub fn main() u8 {\n");
        try w.writeAll(if (r.edit) "    var x = Session{};\n    x.project.mode = .other;\n" else "    const x = Session{};\n");
        try w.print("    if (x.project.mode != .{s}) return 1;\n", .{if (r.edit) "other" else "script"});
        if (r.sibling) try w.writeAll("    if (x.other.root.len != 0) return 2;\n");
        try w.writeAll("    return x.project.root[0];\n}\n");
        return single(a, &source, 42);
    }
};

// zwasm selects an optional union from two different variant payloads.
// One path returns early, the others must distinguish null from a value.
const Selected = packed struct(u4) {
    imported: bool,
    tagged: bool,
    declared: bool,
    capture: bool,

    fn render(r: Selected, a: Allocator, _: Family) !Program {
        const types =
            \\pub const Value = union(enum) { n: u8, other: void };
            \\const A = struct { payload: ?Value };
            \\const B = struct { payload: ?Value };
            \\pub const Kind = union(enum) { a: A, b: B, other: void };
            \\pub const Row = struct { kind: Kind };
            \\
        ;
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.imported) "const api = @import(\"api.zig\");\n" else types);
        const ns = if (r.imported) "api." else "";
        if (r.tagged) {
            try w.print("fn read(row: {s}Row) u8 {{\n", .{ns});
        } else try w.print("fn read(n: u8, a: ?{0s}Value, b: ?{0s}Value) u8 {{\n", .{ns});
        try w.writeAll("    const value");
        if (r.declared) try w.print(": ?{s}Value", .{ns});
        try w.writeAll(if (r.tagged) " = switch (row.kind) { .a => |a| a.payload, .b => |b| b.payload, " else " = switch (n) { 0 => a, 1 => b, ");
        try w.writeAll("else => return 1 };\n");
        try w.writeAll(if (r.capture) "    if (value) |v| return v.n;\n    return 2;\n" else "    const v = value orelse return 2;\n    return v.n;\n");
        try w.writeAll("}\npub fn main() u8 {\n");
        if (r.tagged) {
            try w.writeAll(
                \\    if (read(.{ .kind = .other }) != 1) return 3;
                \\    if (read(.{ .kind = .{ .b = .{ .payload = null } } }) != 2) return 4;
                \\    return read(.{ .kind = .{ .a = .{ .payload = .{ .n = 42 } } } });
                \\
            );
        } else try w.writeAll("    if (read(2, null, null) != 1 or read(1, .{ .n = 6 }, null) != 2) return 5;\n    return read(0, .{ .n = 42 }, null);\n");
        try w.writeAll("}\n");
        if (!r.imported) return single(a, &source, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "api.zig", .bytes = types };
        return .{ .files = files, .expected = 42 };
    }
};

// zwasm reaches a qualified extern union through std.Io.Threaded.PosixAddress.
// Never read an uninitialized lane, even in the smallest case.
const Cell = packed struct(u4) {
    imported: bool,
    alias: bool,
    whole: bool,
    wide: bool,

    fn render(r: Cell, a: Allocator, _: Family) !Program {
        const decl = "pub const Cell = extern union { small: u8, word: u32 };\n";
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.imported) "const lib = @import(\"types.zig\");\n" else "const lib = struct { " ++ decl ++ "};\n");
        if (r.alias) try w.writeAll("const T = lib.Cell;\n");
        try w.print("pub fn main() u8 {{\n    var v: {s} = undefined;\n", .{if (r.alias) "T" else "lib.Cell"});
        const assignment = if (r.wide) ".word = 298" else ".small = 42";
        try w.print("    v{s}{s}{s};\n", .{ if (r.whole) " = .{ " else "", assignment, if (r.whole) " }" else "" });
        try w.writeAll(if (r.wide) "    return @intCast(v.word - 256);\n}\n" else "    return v.small;\n}\n");
        if (!r.imported) return single(a, &source, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "types.zig", .bytes = decl };
        return .{ .files = files, .expected = 42 };
    }
};

// The switch must fetch the original union exactly once per call, and the
// pointer capture must keep referring to its payload after error propagation.
const Fetched = packed struct(u4) {
    in_place: bool,
    nested: bool,
    fail: bool,
    empty: bool,

    fn render(r: Fetched, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(
            \\const Item = struct { n: u8 };
            \\const U = union(enum) { item: Item, empty };
            \\var calls: u8 = 0;
            \\fn fetch(p: *U, fail: bool) error{Bad}!*U {
            \\    calls += 1;
            \\    if (fail) return error.Bad;
            \\    return p;
            \\}
            \\fn update(p: *U, fail: bool) error{Bad}!void {
            \\
        );
        const operand = if (r.nested) "try fetch(try fetch(p, fail), false)" else "try fetch(p, fail)";
        if (!r.in_place) try w.print("    const q = {s};\n", .{operand});
        try w.print("    switch (({s}).*) {{\n        .item => |*it| it.n = 42,\n        else => {{}},\n    }}\n}}\n", .{if (r.in_place) operand else "q"});
        try w.print("pub fn main() u8 {{\n    var u: U = {s};\n    update(&u, {}) catch {{\n        if (calls != 1) return 3;\n", .{ if (r.empty) ".empty" else ".{ .item = .{ .n = 1 } }", r.fail });
        try w.writeAll(if (r.empty) "        if (u != .empty) return 4;\n" else "        if (u.item.n != 1) return 4;\n");
        try w.print("        return 7;\n    }};\n    if (calls != {d}) return 5;\n", .{if (r.nested) @as(u8, 2) else 1});
        try w.writeAll(if (r.empty) "    return if (u == .empty) 13 else 6;\n}\n" else "    return u.item.n;\n}\n");
        return single(a, &source, if (r.fail) 7 else if (r.empty) 13 else 42);
    }
};

// std.zon.parse recovers one error with a noreturn method. A method that
// returns a record instead must supply a value on precisely the same edge.
const Fatal = packed struct(u4) {
    method: bool,
    typed: bool,
    fallback: bool,
    returns: bool,

    fn render(r: Fatal, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(
            \\const Info = struct { n: u8 };
            \\fn read(n: u8) error{Missing,Denied}!Info {
            \\    if (n == 0) return error.Missing;
            \\    if (n == 1) return error.Denied;
            \\    return .{ .n = n };
            \\}
            \\
        );
        if (r.method) try w.writeAll("const Handler = struct { bias: u8,\n");
        try w.print("fn handle({s}) {s} {{ {s} }}\n", .{
            if (r.method) (if (r.returns) "h: *const Handler" else "_: *const Handler") else "",
            if (r.returns) "Info" else "noreturn",
            if (!r.returns) "unreachable;" else if (r.method) "return .{ .n = h.bias };" else "return .{ .n = 40 };",
        });
        if (r.method) try w.writeAll("};\n");
        try w.writeAll("fn get(n: u8) !u8 {\n");
        if (r.method) try w.writeAll("    const h = Handler{ .bias = 40 };\n");
        try w.print("    const info{s} = read(n) catch |err| switch (err) {{\n        error.Denied => return err,\n        {s} => {s}handle(),\n    }};\n    return info.n;\n}}\n", .{
            if (r.typed) ": Info" else "", if (r.fallback) "else" else "error.Missing", if (r.method) "h." else "",
        });
        try w.writeAll("pub fn main() u8 {\n    if (get(1)) |_| return 1 else |err| if (err != error.Denied) return 2;\n");
        try w.writeAll(if (r.returns) "    return (get(0) catch return 3) + (get(2) catch return 4);\n}\n" else "    return get(42) catch return 5;\n}\n");
        return single(a, &source, 42);
    }
};

// zwasm visits nullable slots through a slice. Exercise both ways of
// getting an element address and distinguish an absent slot from zero.
const Slots = packed struct(u5) {
    wide: bool,
    indexed: bool,
    generic: bool,
    replace: bool,
    capture: bool,

    fn render(r: Slots, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty = if (r.wide) "u64" else "u8";
        if (r.generic) {
            try w.writeAll("fn List(comptime T: type) type { return struct { items: []T,\n    fn visit(self: *@This()) u64 {\n    const items = self.items;\n");
        } else try w.print("fn visit(items: []?{s}) u64 {{\n", .{ty});
        try w.writeAll("    var sum: u64 = 0;\n");
        try w.writeAll(if (r.indexed) "    for (0..items.len) |i| {\n        const p = &items[i];\n" else "    for (items) |*p| {\n");
        try w.writeAll(if (r.capture) "        if (p.*) |v| sum += v else sum += 2;\n" else "        sum += p.* orelse 2;\n");
        if (r.replace) try w.writeAll("        p.* = if (p.*) |v| v + 1 else 9;\n");
        try w.writeAll("    }\n    return sum;\n}\n");
        if (r.generic) try w.writeAll("}; }\n");
        try w.print("pub fn main() u8 {{\n    var a = [_]?{s}{{ 9, null, 0, {s} }};\n", .{ ty, if (r.wide) "(1 << 40) + 31" else "31" });
        if (r.generic) try w.print("    var list = List(?{s}){{ .items = &a }};\n", .{ty});
        try w.print("    const n = {s};\n", .{if (r.generic) "list.visit()" else "visit(&a)"});
        if (r.replace) try w.writeAll("    if (a[0] != 10 or a[1] != 9 or a[2] != 1) return 1;\n");
        try w.print("    return @intCast(n{s});\n}}\n", .{if (r.wide) " - (1 << 40)" else ""});
        return single(a, &source, 42);
    }
};

// revo stores a conditional result through a pointer to a nullable scalar.
// Select both arms and reread from the original storage between calls.
const Replace = packed struct(u4) {
    signed: bool,
    clear: bool,
    field: bool,
    record: bool,

    fn render(r: Replace, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty = if (r.signed) "?i16" else "?u8";
        const x = if (r.signed) "-5" else "5";
        const y = if (r.clear) "null" else if (r.signed) "300" else "99";
        if (r.record) try w.print("const Ref = struct {{ p: *{s} }};\n", .{ty});
        try w.print("fn set({s}, first: bool) void {{ {s}p.* = if (first) {s} else {s}; }}\n", .{
            if (r.record) "r: Ref" else try a.print("p: *{s}", .{ty}), if (r.record) "r." else "", x, y,
        });
        try w.writeAll("pub fn main() u8 {\n");
        if (r.field) {
            try w.print("    var box = struct {{ v: {s}, n: u8 }}{{ .v = 3, .n = 71 }};\n", .{ty});
        } else try w.print("    var v: {s} = 3;\n", .{ty});
        const slot = if (r.field) "box.v" else "v";
        const arg = if (r.record) try a.print(".{{ .p = &{s} }}", .{slot}) else try a.print("&{s}", .{slot});
        try w.print("    set({0s}, false);\n    if ({1s} != {2s}) return 1;\n    set({0s}, true);\n    if ({1s} != {3s}) return 2;\n", .{ arg, slot, y, x });
        if (r.field) try w.writeAll("    if (box.n != 71) return 3;\n");
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

const Context = packed struct(u4) {
    global: bool,
    wide: bool,
    array: bool,
    alias: bool,

    fn render(r: Context, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty = if (r.wide) "u32" else "u8";
        if (r.alias) try w.print("const Item = {s};\n", .{ty});
        try w.print("const Ctx = struct {{ n: u8, last: *?{s} }};\n", .{if (r.alias) "Item" else ty});
        if (r.global) try w.writeAll("var ctx: ?Ctx = null;\n");
        try w.print("fn step({s}) void {{\n    const c = ctx orelse return;\n    c.last.* = (c.last.* orelse 30) + c.n;\n}}\n", .{if (r.global) "" else "ctx: ?Ctx"});
        try w.writeAll("pub fn main() u8 {\n");
        if (r.array) {
            try w.print("    var a = [_]?{s}{{ 7, null, 11 }};\n    var i: usize = 1;\n    _ = &i;\n", .{ty});
        } else try w.print("    var v: ?{s} = null;\n", .{ty});
        const slot = if (r.array) "a[i]" else "v";
        try w.print("    {s}ctx = Ctx{{ .n = 6, .last = &{s} }};\n", .{ if (r.global) "" else "const ", slot });
        try w.writeAll(if (r.global) "    step();\n    step();\n    ctx = null;\n    step();\n" else "    step(ctx);\n    step(ctx);\n    step(null);\n");
        if (r.array) try w.writeAll("    if (a[0] != 7 or a[2] != 11) return 1;\n");
        try w.print("    return @intCast({s}.?);\n}}\n", .{slot});
        return single(a, &source, 42);
    }
};

// zwasm reuses task slots. The outer tag, inner result and adjacent slots
// must survive a write through a pointer to the unwrapped task.
const Tasks = packed struct(u5) {
    table: bool,
    result: bool,
    pointer: bool,
    recycle: bool,
    narrow: bool,

    fn render(r: Tasks, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const Task = struct {{ cb: {s}, set: u8 = 0, {s} }};\n", .{
            if (r.narrow) "u8" else "u32", if (r.result) "result: ?u32 = null," else "",
        });
        if (r.table) try w.writeAll("const Table = struct { items: []?Task };\n");
        const param = if (r.table) "t: *Table" else "items: []?Task";
        const items = if (r.table) "t.items" else "items";
        try w.print("fn put({s}, i: u32, v: Task) void {{ {s}[i] = v; }}\n", .{ param, items });
        if (r.pointer) try w.print("fn get({s}, i: u32) *Task {{ return &{s}[i].?; }}\n", .{ param, items });
        if (r.recycle) try w.print("fn clear({s}, i: u32) void {{ {s}[i] = null; }}\n", .{ param, items });
        try w.writeAll("pub fn main() u8 {\n    var slots: [3]?Task = .{ null, null, null };\n");
        if (r.table) try w.writeAll("    var t: Table = .{ .items = &slots };\n");
        const arg = if (r.table) "&t" else "&slots";
        try w.print("    put({s}, 2, .{{ .cb = 9, .set = 7 }});\n", .{arg});
        if (r.recycle) try w.print("    put({0s}, 1, .{{ .cb = 1, .set = 8 }});\n    clear({0s}, 1);\n    if (slots[1] != null) return 1;\n", .{arg});
        try w.print("    put({s}, 1, .{{ .cb = 20, {s} }});\n", .{ arg, if (r.result) ".result = 5," else "" });
        try w.print("    {s}.cb += 17;\n", .{if (r.pointer) try a.print("get({s}, 1)", .{arg}) else "slots[1].?"});
        try w.writeAll("    if (slots[0] != null or slots[2].?.cb != 9 or slots[2].?.set != 7) return 2;\n    if (slots[1].?.set != 0) return 3;\n");
        if (r.result) try w.writeAll("    if (slots[2].?.result != null or slots[1].?.result != 5) return 4;\n");
        try w.writeAll("    return @intCast(slots[1].?.cb + 5);\n}\n");
        return single(a, &source, 42);
    }
};

// revo chooses a typed options literal or its defaults at runtime. Read
// both edges so compiling just the first literal cannot pass.
const OptionsPair = packed struct(u4) {
    optional: bool,
    named: bool,
    reverse: bool,
    explicit: bool,

    fn render(r: OptionsPair, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const Opts = struct {{ scope: bool = false, name: {s}, level: u8 = 40 }};\n", .{if (r.optional) "?[]const u8 = null" else "[]const u8 = \"\""});
        const ty = if (r.named) "Opts" else ".";
        const set = try a.print("{s}{{ .scope = true, .name = \"xy\" }}", .{ty});
        const empty = try a.print("{s}{{{s}}}", .{ ty, if (r.explicit) " .level = 40 " else "" });
        try w.print("fn pick(c: bool) u8 {{\n    const opts: Opts = if ({s}c) {s} else {s};\n", .{
            if (r.reverse) "!" else "", if (r.reverse) empty else set, if (r.reverse) set else empty,
        });
        try w.writeAll("    if (opts.scope != c) return 0;\n");
        if (r.optional) {
            try w.writeAll("    if (c) return @intCast(opts.name.?.len + opts.level);\n    return if (opts.name == null) opts.level else 1;\n");
        } else try w.writeAll("    return @intCast(opts.name.len + opts.level);\n");
        try w.writeAll("}\npub fn main() u8 {\n    if (pick(false) != 40) return 2;\n    return pick(true);\n}\n");
        return single(a, &source, 42);
    }
};

// ZLS asks whether a runtime value supplies a method before calling it.
// A declaration of the right name is not necessarily a function.
const Dispatch = packed struct(u5) {
    tagged: bool,
    guarded: bool,
    mutable: bool,
    member: enum(u2) { method, external, factory, data },

    fn render(r: Dispatch, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("inline fn hasFn(comptime T: type, comptime name: []const u8) bool {\n");
        if (r.guarded) try w.writeAll("    switch (@typeInfo(T)) { .@\"struct\", .@\"union\", .@\"enum\", .@\"opaque\" => {}, else => return false }\n");
        try w.writeAll(
            \\    if (!@hasDecl(T, name)) return false;
            \\    return @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
            \\}
            \\fn write(value: anytype) u8 {
            \\    if (hasFn(@TypeOf(value), "show")) return value.show();
            \\    return 3;
            \\}
            \\
        );
        if (r.member == .external) try w.writeAll("fn render(v: Item) u8 { return v.n + 20; }\n");
        if (r.member == .factory or r.member == .data) try w.writeAll("fn Methods(comptime T: type) type { return struct { pub fn render(v: T) u8 { return v.n + 20; } pub const other: u8 = 7; }; }\n");
        try w.writeAll(if (r.tagged) "const Item = union(enum) { absent, n: u8, " else "const Item = struct { n: u8, ");
        try w.writeAll(switch (r.member) {
            .method => "pub fn show(v: @This()) u8 { return v.n + 20; }",
            .external => "pub const show = render;",
            .factory => "pub const show = Methods(@This()).render;",
            .data => "pub const show = Methods(@This()).other;",
        });
        try w.writeAll(" };\npub fn main() u8 {\n");
        try w.writeAll(if (r.mutable) "    var v: Item = .{ .n = 21 };\n    v.n += 1;\n    return write(v);\n" else "    return write(Item{ .n = 22 });\n");
        try w.writeAll("}\n");
        return single(a, &source, if (r.member == .data) 3 else 42);
    }
};

// A block result must snapshot the chosen union before defers run and
// before later writes to the source. Check both exits independently.
const Snapshot = packed struct(u4) {
    cleanup: bool,
    extra: bool,
    known: bool,
    wide: bool,

    fn render(r: Snapshot, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const State = union(enum) {{ empty, value: {s} }};\nfn get({s}key: u8) u8 {{\n", .{ if (r.wide) "u32" else "u8", if (r.known) "comptime " else "" });
        try w.writeAll("    var outer: State = .{ .value = 20 };\n    const saved: State = blk: {\n        if (key == 0) break :blk outer;\n");
        try w.writeAll(if (r.cleanup) "        var inner: State = .{ .value = 22 };\n        defer inner = .{ .value = 99 };\n" else "        const inner: State = .{ .value = 22 };\n");
        if (r.extra) try w.writeAll("        if (key == 2) break :blk .empty;\n");
        try w.writeAll("        break :blk inner;\n    };\n    outer = .{ .value = 77 };\n    return switch (saved) { .value => |v| @intCast(v), .empty => 9 };\n}\npub fn main() u8 {\n");
        if (r.extra) try w.writeAll("    if (get(2) != 9) return 1;\n");
        try w.writeAll("    if (get(0) != 20) return 2;\n    return get(1);\n}\n");
        return single(a, &source, 22);
    }
};

// TinyVG passes a pointer to a function-local sink through a generic renderer.
// Two renderers can have the same layout and still need different methods.
const Receiver = packed struct(u5) {
    capture: bool,
    forward: bool,
    loop: bool,
    inferred: bool,
    second: bool,

    fn render(r: Receiver, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const result = if (r.inferred) "!void" else "error{Full}!void";
        try w.print("fn draw(sink: anytype) {s} {{\n", .{result});
        try w.writeAll(if (r.loop) "    for (0..2) |_| try sink.append(3);\n" else "    try sink.append(6);\n");
        try w.writeAll("}\n");
        if (r.forward) try w.print("fn send(sink: anytype) {s} {{ try draw(sink); }}\n", .{result});
        for (0..@as(usize, if (r.second) 2 else 1)) |i| {
            try w.print("fn render{d}(out: *u8) {s} {{\n    const Sink = struct {{\n        n: {s},\n", .{ i, result, if (r.capture) "@TypeOf(out)" else "*u8" });
            try w.print("        fn append(self: *@This(), v: u8) {s} {{ self.n.* {s}= v; }}\n", .{ result, if (i == 0) "+" else "-" });
            try w.print("    }};\n    var sink: Sink = .{{ .n = out }};\n    try {s}(&sink);\n}}\n", .{if (r.forward) "send" else "draw"});
        }
        try w.writeAll("pub fn main() u8 {\n    var out: u8 = 36;\n    render0(&out) catch return 1;\n");
        if (r.second) try w.writeAll("    if (out != 42) return 2;\n    render1(&out) catch return 3;\n");
        try w.writeAll("    return out;\n}\n");
        return single(a, &source, if (r.second) 36 else 42);
    }
};

// Recursive union slices can be literal-backed. Follow the child tag at
// each level until the leaf signals the expected error.
const Recursive = packed struct(u5) {
    local: bool,
    inferred: bool,
    extra: bool,
    capture: bool,
    empty: bool,

    fn render(r: Recursive, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const entry = "pub fn main() u8 {\n";
        if (r.local) try w.writeAll(entry);
        try w.writeAll("const Tree = union(enum) {\n    children: []const @This(), leaf,\n");
        try w.print("    fn walk(node: @This()) {s}!void {{\n", .{if (r.inferred) "" else "error{Found}"});
        if (r.empty) try w.writeAll("        if (node.children.len == 0) return error.Found;\n");
        try w.writeAll("        switch (node.children[0]) {\n");
        try w.writeAll(if (r.capture) "            .children => |items| return try walk(.{ .children = items }),\n" else "            .children => return try walk(node.children[0]),\n");
        try w.writeAll(if (r.empty) "            .leaf => return,\n" else "            .leaf => return error.Found,\n");
        try w.writeAll("        }\n    }\n};\n");
        if (!r.local) try w.writeAll(entry);
        try w.writeAll("    const root = Tree{ .children = &[1]Tree{");
        if (r.extra) try w.writeAll(".{ .children = &[1]Tree{");
        try w.writeAll(if (r.empty) ".{ .children = &[0]Tree{} }" else ".{ .children = &[1]Tree{.{ .leaf = {} }} }");
        if (r.extra) try w.writeAll("} }");
        try w.writeAll("} };\n    Tree.walk(root) catch |err| return if (err == error.Found) 42 else 1;\n    return 2;\n}\n");
        return single(a, &source, 42);
    }
};

// zx's option parser stores an optional payload behind a factory declaration.
// A present zero is different from no value, even through the alias.
const Wrapper = packed struct(u5) {
    alias: bool,
    missing: bool,
    capture: bool,
    payload: enum(u2) { number, tag, record, slice },

    fn render(r: Wrapper, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty, const literal, const read = switch (r.payload) {
            .number => .{ "u32", "0", "@intCast(x + 42)" },
            .tag => .{ "Kind", ".second", "@backingInt(x) + 32" },
            .record => .{ "Point", ".{ .x = 13, .y = 29 }", "x.x + x.y" },
            .slice => .{ "[]const u8", "\"abc\"", "@intCast(x.len + 39)" },
        };
        try w.writeAll("const Kind = enum(u8) { first = 9, second };\nconst Point = struct { x: u8, y: u8 };\n");
        try w.print("fn Opt(comptime V: type) type {{ return struct {{ value: ?{s}, pub const Value = V; }}; }}\n", .{if (r.alias) "Value" else "V"});
        try w.print("const Row = struct {{ option: Opt({s}) }};\nfn read(row: Row) u8 {{\n", .{ty});
        if (r.capture) {
            try w.print("    if (row.option.value) |x| return {s};\n    return 7;\n", .{read});
        } else try w.print("    const x = row.option.value orelse return 7;\n    return {s};\n", .{read});
        try w.print("}}\npub fn main() u8 {{ return read(.{{ .option = .{{ .value = {s} }} }}); }}\n", .{if (r.missing) "null" else literal});
        return single(a, &source, if (r.missing) 7 else 42);
    }
};

// revo initializes a comptime table of payload-free unions, then selects
// entries with both known and runtime indices. A local copy may change tag.
const Kinds = packed struct(u5) {
    tagged: bool,
    block: bool,
    member: bool,
    known: bool,
    rewrite: bool,

    fn render(r: Kinds, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const Kind = {s} {{ a, b, c }};\n", .{if (r.tagged) "union(enum)" else "enum"});
        if (r.member) try w.writeAll("const Table = struct {\n");
        try w.writeAll("const kinds: [3]Kind = ");
        try w.writeAll(if (r.block) "blk: { var t: [3]Kind = undefined; t[0] = .a; t[1] = .c; t[2] = .b; break :blk t; };\n" else ".{ .a, .c, .b };\n");
        if (r.member) try w.writeAll("};\n");
        try w.print("fn at({s}i: usize) u8 {{\n    {s} k = {s}kinds[i];\n", .{ if (r.known) "comptime " else "", if (r.rewrite) "var" else "const", if (r.member) "Table." else "" });
        if (r.rewrite) try w.writeAll("    if (k == .a) k = .b;\n");
        try w.writeAll("    return switch (k) { .a => 1, .b => 2, .c => 39 };\n}\npub fn main() u8 { return at(0) + at(1) + at(2); }\n");
        return single(a, &source, if (r.rewrite) 43 else 42);
    }
};

// zwasm's union accessors name the payload without evaluating a value.
// Exercise both spellings of the query and both arms of the accessor.
const Queried = packed struct(u5) {
    imported: bool,
    typeof: bool,
    capture: bool,
    payload: enum(u2) { signed, tag, record, slice },

    fn render(r: Queried, a: Allocator, _: Family) !Program {
        const ty, const literal, const read = switch (r.payload) {
            .signed => .{ "i16", "-300", "@intCast(v + 342)" },
            .tag => .{ "Tag", ".second", "@backingInt(v) + 32" },
            .record => .{ "struct { n: u8, name: []const u8 }", ".{ .n = 39, .name = \"abc\" }", "@intCast(v.n + v.name.len)" },
            .slice => .{ "[]const u8", "\"xyz\"", "@intCast(v.len + 39)" },
        };
        const types = try a.printSentinel("const Tag = enum(u8) {{ first = 9, second }};\npub const Item = union(enum) {{ value: {s}, other }};\n", .{ty}, 0);
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.imported) "const api = @import(\"api.zig\");\n" else types);
        const item = if (r.imported) "api.Item" else "Item";
        try w.print("fn get(it: {s}) ?", .{item});
        if (r.typeof) {
            try w.print("@TypeOf(@as({s}, undefined).value)", .{item});
        } else try w.print("@FieldType({s}, \"value\")", .{item});
        try w.writeAll(" { return switch (it) { .value => |v| v, .other => null }; }\npub fn main() u8 {\n    if (get(.other) != null) return 1;\n");
        if (r.capture) {
            try w.print("    if (get(.{{ .value = {s} }})) |v| return {s};\n    return 2;\n", .{ literal, read });
        } else try w.print("    const v = get(.{{ .value = {s} }}) orelse return 2;\n    return {s};\n", .{ literal, read });
        try w.writeAll("}\n");
        if (!r.imported) return single(a, &source, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "api.zig", .bytes = types };
        return .{ .files = files, .expected = 42 };
    }
};

// DocumentScope in ZLS mutates a child in the union's inline storage.
// A write to a captured array must reach the field, not a temporary copy.
const Children = packed struct(u4) {
    member: bool,
    tagged: bool,
    dynamic: bool,
    capture: bool,

    fn render(r: Children, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("const Id = enum(u32) { none = 0xffffffff, _ };\nconst Nodes = union(enum) {\n");
        try w.print("    data: [{s}]{s}, empty,\n", .{ if (r.member) "capacity" else "3", if (r.tagged) "Id" else "u32" });
        if (r.member) try w.writeAll("    const capacity = 3;\n");
        const absent = if (r.tagged) ".none" else "0xffffffff";
        const value = if (r.tagged) "@fromBackingInt(42)" else "42";
        try w.print("}};\nfn set(nodes: *Nodes{s}) void {{\n", .{if (r.dynamic) ", index: usize" else ""});
        const index = if (r.dynamic) "index" else "1";
        if (r.capture) {
            try w.print("    switch (nodes.*) {{ .data => |*items| items[{s}] = {s}, .empty => unreachable }}\n", .{ index, value });
        } else try w.print("    nodes.data[{s}] = {s};\n", .{ index, value });
        try w.print("}}\npub fn main() u8 {{\n    var nodes = Nodes{{ .data = @splat({s}) }};\n    set(&nodes{s});\n", .{ absent, if (r.dynamic) ", 1" else "" });
        try w.print("    if (nodes.data[0] != {0s} or nodes.data[2] != {0s}) return 1;\n", .{absent});
        try w.print("    return @intCast({s});\n}}\n", .{if (r.tagged) "@backingInt(nodes.data[1])" else "nodes.data[1]"});
        return single(a, &source, 42);
    }
};

// revo reads a slice and the delimiter that followed it. Absence, a
// present zero and a failed read must remain distinct across the call.
const Delimiter = packed struct(u5) {
    optional: bool,
    wide: bool,
    unpack: bool,
    propagate: bool,
    alias: bool,

    fn render(r: Delimiter, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const pair = try a.print("struct {{ []const u8, {s}{s} }}", .{ if (r.optional) "?" else "", if (r.wide) "u32" else "u8" });
        if (r.alias) try w.print("const Pair = {s};\n", .{pair});
        try w.print("fn until(data: []const u8, len: usize) error{{Short}}!{s} {{\n", .{if (r.alias) "Pair" else pair});
        try w.writeAll("    if (len > data.len) return error.Short;\n");
        try w.print("    if (len == data.len) return .{{ data, {s} }};\n", .{if (r.optional) "null" else "7"});
        try w.writeAll("    return .{ data[0..len], data[len] };\n}\nfn read(len: usize) error{Short}!u8 {\n");
        try w.writeAll(if (r.unpack) "    const data, const sep = " else "    const pair = ");
        if (r.propagate) try w.writeAll("try ");
        try w.writeAll("until(\"ab\\x00\\x1c\", len)");
        if (!r.propagate) try w.writeAll(" catch return error.Short");
        try w.writeAll(";\n");
        if (!r.unpack) try w.writeAll("    const data = pair[0];\n    const sep = pair[1];\n");
        try w.print("    return @intCast(data.len + {s});\n}}\n", .{if (r.optional) "(sep orelse 7)" else "sep"});
        try w.writeAll(
            \\pub fn main() u8 {
            \\    if (read(5)) |_| return 1 else |err| if (err != error.Short) return 2;
            \\    if ((read(2) catch return 3) != 2) return 4;
            \\    return (read(3) catch return 5) + (read(4) catch return 6);
            \\}
            \\
        );
        return single(a, &source, 42);
    }
};

// The JSON decoder mixes successful record literals and calls that can
// propagate an error. A scalar payload and a recursive arm share the join.
const Decode = packed struct(u4) {
    literal: bool,
    external: bool,
    recursive: bool,
    inferred: bool,

    fn render(r: Decode, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const Value = {s}struct {{ bits: u64 }};\n", .{if (r.external) "extern " else ""});
        try w.writeAll("const Item = union(enum) { num: u32, pair: u32, empty };\nfn make(n: u32) Value { return .{ .bits = n }; }\n");
        try w.writeAll("fn pair(n: u32) error{Deep}!Value {\n    if (n > 20) return error.Deep;\n");
        try w.writeAll(if (r.recursive) "    const child = try decode(.{ .num = n });\n" else "    const child = make(n);\n");
        try w.writeAll("    return .{ .bits = child.bits * 2 };\n}\n");
        try w.print("fn decode(item: Item) {s}!Value {{\n    return switch (item) {{\n", .{if (r.inferred) "" else "error{Deep}"});
        try w.writeAll(if (r.literal) "        .num => |n| .{ .bits = n }, .empty => .{ .bits = 2 },\n" else "        .num => |n| make(n), .empty => make(2),\n");
        try w.writeAll(
            \\        .pair => |n| try pair(n),
            \\    };
            \\}
            \\pub fn main() u8 {
            \\    if (decode(.{ .pair = 21 })) |_| return 1 else |err| if (err != error.Deep) return 2;
            \\    const a = decode(.empty) catch return 3;
            \\    const b = decode(.{ .pair = 19 }) catch return 4;
            \\    const c = decode(.{ .num = 2 }) catch return 5;
            \\    return @intCast(a.bits + b.bits + c.bits);
            \\}
            \\
        );
        return single(a, &source, 42);
    }
};

// A host-function table can hold a plain callback or the method of a
// generated adapter. Observe the runtime index, argument and error path.
const Host = packed struct(u4) {
    adapter: bool,
    named: bool,
    nested: bool,
    dynamic: bool,

    fn render(r: Host, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty = "*const fn (u32) anyerror!Out";
        try w.writeAll("const Value = extern struct { bits: u64 };\n");
        try w.print("const Out = struct {{ ok: bool, value: {s} }};\n", .{if (r.nested) "Value" else "u64"});
        try w.print("fn get(n: u32) anyerror!Out {{\n    if (n == 0) return error.Missing;\n    return .{{ .ok = true, .value = {s} }};\n}}\n", .{if (r.nested) ".{ .bits = n }" else "n"});
        try w.writeAll("fn other(_: u32) anyerror!Out { return error.Wrong; }\n");
        if (r.named) try w.print("const Callback = {s};\n", .{ty});
        const callback = if (r.named) "Callback" else ty;
        if (r.adapter) try w.print("fn wrap(comptime f: anytype) {s} {{\n    return struct {{ fn call(n: u32) anyerror!Out {{ return f(n); }} }}.call;\n}}\n", .{callback});
        try w.print("const Entry = struct {{ name: []const u8, call: {s} }};\n", .{callback});
        try w.print("const table = [_]Entry{{ .{{ .name = \"other\", .call = other }}, .{{ .name = \"get\", .call = {s} }} }};\n", .{if (r.adapter) "wrap(get)" else "get"});
        try w.print("fn run({s}) u8 {{\n", .{if (r.dynamic) "i: usize" else ""});
        const index = if (r.dynamic) "i" else "1";
        try w.print("    if (table[{s}].call(0)) |_| return 1 else |err| if (err != error.Missing) return 2;\n", .{index});
        try w.print("    const result = table[{s}].call(42) catch return 3;\n    if (!result.ok) return 4;\n", .{index});
        try w.print("    return @intCast(result.value{s});\n}}\npub fn main() u8 {{ return run({s}); }}\n", .{ if (r.nested) ".bits" else "", if (r.dynamic) "1" else "" });
        return single(a, &source, 42);
    }
};

// Observe the write as well as the value of a switch arm. Either a block
// around the switch or an arm inside it can choose the value at the join.
const Prong = packed struct(u5) {
    byte: bool,
    tagged: bool,
    assign: bool,
    early: bool,
    outer: bool,

    fn render(r: Prong, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const Key = {s} {{ left, right }};\n", .{if (r.tagged) "union(enum)" else "enum"});
        try w.writeAll("const Mark = enum(u8) { none = 1, other = 3, chosen = 9 };\nfn pick(mode: u8, key: Key) u8 {\n    var seen: u8 = mode;\n");
        const ty = if (r.byte) "u8" else "Mark";
        if (r.assign) try w.print("    var out: {s} = undefined;\n    out = ", .{ty}) else try w.print("    const out: {s} = ", .{ty});
        try w.writeAll("block: {\n");
        if (r.early) try w.print("        if (mode == 1) break :block {s};\n", .{if (r.byte) "1" else ".none"});
        try w.writeAll("        break :block switch (key) {\n            .left => arm: {\n                seen = 20;\n");
        const other = if (r.byte) "3" else ".other";
        if (r.outer) try w.print("                if (mode == 2) break :block {s};\n", .{other});
        try w.print("                break :arm {s};\n            }},\n            .right => {s},\n        }};\n    }};\n", .{ if (r.byte) "9" else ".chosen", other });
        try w.print("    return seen + {s};\n}}\n", .{if (r.byte) "out" else "@backingInt(out)"});
        try w.writeAll("pub fn main() u8 {\n    if (pick(0, .left) != 29) return 1;\n    if (pick(0, .right) != 3) return 2;\n");
        try w.print("    if (pick(1, .left) != {d}) return 3;\n    if (pick(2, .left) != {d}) return 4;\n", .{ @as(u8, if (r.early) 2 else 29), @as(u8, if (r.outer) 23 else 29) });
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// SuperHTML's known-folders dependency omits a comptime record beside
// a runtime pointer. Its default comes from the application's namespace.
const Config = packed struct(u6) {
    typed: bool,
    imported: bool,
    conditional: bool,
    generic: bool,
    override: bool,
    address: bool,

    fn render(r: Config, a: Allocator, _: Family) !Program {
        const settings = try a.printSentinel(
            \\pub const Options = struct {{ force: bool = false, n: u8 = 3 }};
            \\pub const options{s} = {s}{{ .force = true{s} }};
            \\
        , .{ if (r.typed) ": Options" else "", if (r.typed) "." else "Options", if (r.override) ", .n = 9" else "" }, 0);
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        if (r.imported) {
            try w.writeAll("const root = @import(\"settings.zig\");\nconst Options = root.Options;\n");
        } else {
            try w.writeAll(settings);
            if (r.conditional) try w.writeAll("const root = @This();\n");
        }
        try w.writeAll("const System = struct {\n    comptime config: Options = ");
        if (r.conditional) {
            try w.writeAll("if (@hasDecl(root, \"options\")) root.options else .{}");
        } else try w.writeAll(if (r.imported) "root.options" else "options");
        try w.writeAll(",\n    env: *const u8,\n    fn get(s: *System) u8 { return s.env.*; }\n};\n");
        try w.print("fn read({s}, take: bool) u8 {{\n", .{if (r.generic) "comptime S: type, s: *S" else "s: *System"});
        if (r.address) try w.writeAll("    const config = &s.config;\n");
        const access = if (r.address) "config" else "s.config";
        try w.print("    if ({0s}.force and take) return s.get() + {0s}.n;\n    return {0s}.n;\n}}\npub fn main() u8 {{\n", .{access});
        try w.writeAll("    const n: u8 = 30;\n    var s = System{ .env = &n };\n");
        const args = if (r.generic) "System, &s" else "&s";
        const expected: u8 = if (r.override) 9 else 3;
        try w.print("    if (read({s}, false) != {d}) return 1;\n    return read({s}, true);\n}}\n", .{ args, expected, args });
        if (!r.imported) return single(a, &source, 30 + expected);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "settings.zig", .bytes = settings };
        return .{ .files = files, .expected = 30 + expected };
    }
};

// ZLS selects a payload from a union field. One arm can either supply
// the local value or leave the entire function without a result.
const Selection = packed struct(u5) {
    field: bool,
    terminal_return: bool,
    typed: bool,
    grouped: bool,
    indirect: bool,

    fn render(r: Selection, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const V = union(enum) {{ a: u8, b: u8{s} }};\n", .{if (r.grouped) ", c: u8" else ""});
        if (r.field) try w.writeAll("const D = struct { v: V };\n");
        const ty = if (r.field) "D" else "V";
        try w.print("fn pick(d: {s}{s}) ?u8 {{\n", .{ if (r.indirect) "*const " else "", ty });
        try w.print("    const result{s} = switch ({s}) {{\n        .a => |x| x,\n", .{ if (r.typed) ": u8" else "", if (r.field) "d.v" else if (r.indirect) "d.*" else "d" });
        try w.print("        .b{s} => |y| blk: {{\n", .{if (r.grouped) ", .c" else ""});
        if (r.terminal_return) {
            try w.writeAll("            if (y == 4) break :blk y;\n            return null;\n");
        } else try w.writeAll("            if (y != 4) return null;\n            break :blk y;\n");
        try w.writeAll("        },\n    };\n    return result + 1;\n}\npub fn main() u8 {\n");
        const open = if (r.field) "{ .v = .{" else "{";
        const close = if (r.field) "} }" else "}";
        const prefix = if (r.indirect) "&" else "";
        try w.print("    if (pick({s}{s}{s} .a = 3 {s}).? != 4) return 1;\n", .{ prefix, ty, open, close });
        try w.print("    if (pick({s}{s}{s} .b = 4 {s}).? != 5) return 2;\n", .{ prefix, ty, open, close });
        try w.print("    if (pick({s}{s}{s} .{s} = 8 {s}) != null) return 3;\n", .{ prefix, ty, open, if (r.grouped) "c" else "b", close });
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// Revo grows a slice next to an inline array of the same element type.
// The slice borrows its input while the sibling field owns a copy.
const Grow = packed struct(u5) {
    array: bool,
    record: bool,
    compound: bool,
    reversed: bool,
    readback: bool,

    fn render(r: Grow, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const V = {s};\nconst S = struct {{\n", .{if (r.record) "struct { x: u8 }" else "u8"});
        const items = "    items: []V,\n";
        if (!r.reversed) try w.writeAll(items);
        try w.print("    buf: {s}V,\n", .{if (r.array) "[1]" else ""});
        if (r.reversed) try w.writeAll(items);
        try w.print("    fn grow(s: *S) void {{ s.items.len {s} 1; }}\n}};\npub fn main() u8 {{\n", .{if (r.compound) "+=" else "="});
        try w.print("    var b = [1]V{{{s}}};\n    var s: S = .{{ .items = b[0..0], .buf = {s} }};\n", .{ if (r.record) ".{ .x = 9 }" else "9", if (r.array) "b" else "b[0]" });
        try w.writeAll("    s.grow();\n    if (s.items.len != 1) return 1;\n");
        if (r.readback) {
            const x = if (r.record) ".x" else "";
            try w.print("    b[0]{0s} = 33;\n    return s.items[0]{0s} + s.buf{1s}{0s};\n", .{ x, if (r.array) "[0]" else "" });
        } else try w.writeAll("    return 42;\n");
        try w.writeAll("}\n");
        return single(a, &source, 42);
    }
};

// zwasm passes a constant declared inside a tagged union as `.funcref`.
// An actual tag still denotes the variant and must not read a declaration.
const Member = packed struct(u5) {
    declared: bool,
    self: bool,
    imported: bool,
    expanded: bool,
    qualified: bool,

    fn render(r: Member, a: Allocator, _: Family) !Program {
        const types = try a.printSentinel("pub const V = union(enum) {{ n: u8, empty, pub const answer: {s} = .{{ .n = 42 }}; }};\n", .{if (r.self) "@This()" else "V"}, 0);
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.imported) "const V = @import(\"types.zig\").V;\n" else types);
        if (r.expanded) try w.writeAll("inline ");
        try w.writeAll("fn read(v: V) u8 { return switch (v) { .n => |n| n, .empty => 17 }; }\n");
        try w.print("pub fn main() u8 {{ return read({s}.{s}); }}\n", .{ if (r.qualified) "V" else "", if (r.declared) "answer" else "empty" });
        const expected: u8 = if (r.declared) 42 else 17;
        if (!r.imported) return single(a, &source, expected);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "types.zig", .bytes = types };
        return .{ .files = files, .expected = expected };
    }
};

// zwasm rolls back allocations when decoding fails in the middle of a loop.
// The empty and successful paths both leave the block without rolling back.
const Rollback = packed struct(u4) {
    qualified: bool,
    early: bool,
    cleanup: bool,
    braced: bool,

    fn render(r: Rollback, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("const E = error{Bad, Worse};\nvar undone: u8 = 0;\nfn undo() void { undone += 1; }\n");
        try w.writeAll("fn fill(out: []u8, input: []const u8) E![]u8 {\n    const result: []u8 = blk: {\n");
        if (r.early) try w.writeAll("        if (input.len == 0) break :blk out;\n");
        if (r.cleanup) try w.writeAll("        errdefer undo();\n");
        try w.writeAll("        for (input, 0..) |x, i| {\n            if (x >= 9) ");
        if (r.braced) try w.writeAll("{ ");
        try w.writeAll(if (r.qualified) "return E.Bad;" else "return error.Bad;");
        if (r.braced) try w.writeAll(" }");
        try w.writeAll(
            \\
            \\            out[i] = x + 1;
            \\        }
            \\        break :blk out;
            \\    };
            \\    return result;
            \\}
            \\pub fn main() u8 {
            \\    var buf = [2]u8{ 2, 3 };
            \\    const empty = fill(&buf, &.{}) catch return 1;
            \\    if (empty[0] != 2 or undone != 0) return 2;
            \\    const ok = fill(&buf, &.{ 4, 5 }) catch return 3;
            \\    if (ok[1] != 6 or undone != 0) return 4;
            \\    if (fill(&buf, &.{ 7, 9 })) |_| return 5 else |_| {}
            \\    if (buf[0] != 8 or buf[1] != 6) return 6;
            \\    return 41 + undone;
            \\}
            \\
        );
        return single(a, &source, if (r.cleanup) 42 else 41);
    }
};

// ZLS resolves an optional type inside a loop in a switch arm. A missing
// candidate resumes the loop, a hit leaves the arm, and errors leave the caller.
const Resolve = packed struct(u7) {
    fallible: bool,
    record: bool,
    skipped: bool,
    first: bool,
    temporary: bool,
    tagged: bool,
    method: bool,

    fn render(r: Resolve, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const err = if (r.fallible) "error{Bad}!" else "";
        const attempt = if (r.fallible) "try " else "";
        const field = if (r.record) ".n" else "";
        try w.writeAll("const P = struct { items: []const u8, start: u8 };\n");
        if (r.tagged) try w.writeAll("const D = union(enum) { node: u8, pay: P, bad };\n");
        if (r.record) try w.writeAll("const Ty = struct { n: u8, is_enum: bool };\n");
        try w.print("fn resolve(n: u8) {s}?{s} {{\n", .{ err, if (r.record) "Ty" else "u8" });
        if (r.fallible) try w.writeAll("    if (n == 99) return error.Bad;\n");
        try w.print("    return if (n < 2) null else {s};\n}}\n", .{if (r.record) ".{ .n = n, .is_enum = n == 40 }" else "n"});
        if (r.method) try w.print("const H = struct {{ decl: {s},\n", .{if (r.tagged) "D" else "P"});
        try w.print("fn pick({s}) {s}?u8 {{\n", .{ if (r.method) "self: H" else if (r.tagged) "d: D" else "p: P", err });
        if (r.method and !r.tagged) try w.writeAll("    const p = self.decl;\n");
        try w.writeAll("    const r = ");
        if (r.tagged) try w.print("switch ({s}) {{\n    .node => |n| {s}resolve(n),\n    .bad => return null,\n    .pay => |p| ", .{ if (r.method) "self.decl" else "d", attempt });
        try w.writeAll("blk: {\n");
        if (r.first) {
            try w.print("        const t = {s}resolve(p.start) orelse return null;\n", .{attempt});
            try w.print("        if ({s}) break :blk t;\n", .{if (r.record) "t.is_enum" else "t == 40"});
        }
        try w.writeAll("        for (p.items) |i| {\n");
        if (r.skipped) try w.writeAll("            if (i == 7) continue;\n");
        try w.print("            {s}({s}resolve(i)) orelse continue;\n", .{ if (r.temporary) "const v = " else "break :blk ", attempt });
        if (r.temporary) try w.writeAll("            break :blk v;\n");
        try w.writeAll("        }\n        return null;\n    }");
        if (r.tagged) try w.writeAll(",\n    } orelse return null");
        try w.print(";\n    return r{s};\n}}\n", .{field});
        if (r.method) try w.writeAll("};\n");
        const caught = if (r.fallible) " catch return 91" else "";
        const call = if (r.method) "(H{ .decl = " else "pick(";
        const end = if (r.method) " }).pick()" else ")";
        try w.print("fn score(p: P) u8 {{ return ({s}{s}{s}{s}) orelse 44; }}\n", .{ call, if (r.tagged) ".{ .pay = p }" else "p", end, caught });
        try w.writeAll("pub fn main() u8 {\n");
        try w.print("    if (score(.{{ .items = &.{{ 0, 7, 21, 5 }}, .start = 3 }}) != {d}) return 1;\n", .{@as(u8, if (r.skipped) 21 else 7)});
        try w.writeAll("    if (score(.{ .items = &.{ 0, 1 }, .start = 3 }) != 44) return 2;\n");
        if (r.first) try w.writeAll("    if (score(.{ .items = &.{99}, .start = 40 }) != 40) return 3;\n");
        if (r.fallible) try w.writeAll("    if (score(.{ .items = &.{ 0, 99, 3 }, .start = 3 }) != 91) return 4;\n");
        if (r.tagged) {
            try w.print("    if ((({s}.{{ .node = 17 }}{s}{s}) orelse 0) != 17) return 5;\n", .{ call, end, caught });
            try w.print("    if ((({s}.{{ .node = 0 }}{s}{s}) orelse 42) != 42) return 6;\n", .{ call, end, caught });
            try w.print("    if ((({s}.bad{s}{s}) orelse 42) != 42) return 7;\n", .{ call, end, caught });
        }
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// ZLS advances the next match inside a loop condition. Observe the last
// failed test as well as the visits, including a skipped right operand.
const Condition = packed struct(u5) {
    inside: bool,
    stepped: bool,
    skipped: bool,
    early: bool,
    optional: bool,

    fn score(c: Condition, family: Family, limit: u32) u32 {
        var cursor: u32 = 0;
        var sum: u32 = 0;
        var count: u32 = 0;
        for (0..6) |turn| {
            if (family == .conjoined and cursor >= 7) break;
            if (family != .alternative or turn != 0) {
                if (c.optional and cursor == 9) break;
                cursor += 3;
                if (cursor >= limit) break;
            }
            const stop = c.early and cursor == 6;
            if (!stop or !c.stepped) count += 1;
            if (stop) break;
            if (!c.skipped or cursor != 3) sum += cursor;
        }
        return count * 1000 + sum * 20 + cursor;
    }

    fn render(c: Condition, a: Allocator, family: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        if (c.optional) try w.writeAll("fn next(j: u32) ?u32 { return if (j == 9) null else j + 2; }\n");
        try w.writeAll(
            \\fn scan(limit: u32) u32 {
            \\    var j: u32 = 0;
            \\    var sum: u32 = 0;
            \\    var count: u32 = 0;
            \\
        );
        const prefix = switch (family) {
            .condition => "",
            .conjoined => "j < 7 and ",
            .alternative => "count == 0 or ",
            else => unreachable,
        };
        const update = if (c.optional) "j = (next(j) orelse break :b false) + 1;" else "j += 3;";
        const test_expr = try a.print("{s}b: {{ {s} break :b j < limit; }}", .{ prefix, update });
        try w.print("    while ({s}){s} {{\n", .{ if (c.inside) "count < 6" else test_expr, if (c.stepped) " : (count += 1)" else "" });
        if (c.inside) try w.print("        if (!({s})) break;\n", .{test_expr}) else try w.writeAll("        if (count == 6) return 9999;\n");
        if (!c.stepped) try w.writeAll("        count += 1;\n");
        if (c.skipped) try w.writeAll("        if (j == 3) continue;\n");
        if (c.early) try w.writeAll("        if (j == 6) break;\n");
        try w.writeAll("        sum += j;\n    }\n    return count * 1000 + sum * 20 + j;\n}\npub fn main() u8 {\n");
        for ([_]u32{ 0, 7, 14 }, 1..) |limit, i| try w.print("    if (scan({d}) != {d}) return {d};\n", .{ limit, c.score(family, limit), i });
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// ZLS turns a runtime index into a node enum through a namespaced alias.
// Named tags are sparse; only a non-exhaustive enum admits the gap.
const Ordinal = packed struct(u7) {
    alias: bool,
    open: bool,
    signed: bool,
    small: bool,
    annotated: bool,
    wide: bool,
    opposite: bool,

    fn render(r: Ordinal, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const sign = if (r.signed) "i" else "u";
        const tag = if (r.signed and !r.opposite) "-3" else "3";
        try w.print("const Index = enum({s}{s}) {{ root, leaf = {s}, last = 15{s} }};\n", .{ sign, if (r.small) "5" else "32", tag, if (r.open) ", _" else "" });
        if (r.alias) try w.writeAll("const Ast = struct { const Node = Index; };\n");
        const name = if (r.alias) "Ast.Node" else "Index";
        try w.print("noinline fn node(i: {s}{s}) {s} {{\n", .{ if (r.signed != r.opposite) "i" else "u", if (r.wide) "128" else "size", name });
        if (r.annotated) try w.print("    const n: {s} = @enumFromInt(i);\n    return n;\n", .{name}) else try w.writeAll("    return @enumFromInt(i);\n");
        try w.writeAll("}\npub fn main() u8 {\n    if (node(0) != .root) return 1;\n");
        try w.print("    if (node({s}) != .leaf) return 2;\n", .{tag});
        if (r.open) try w.writeAll("    if (@backingInt(node(6)) != 6) return 3;\n");
        try w.writeAll("    if (node(15) != .last) return 4;\n    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// revo's Workspace returns a map whose slot refers back to a type from
// the caller. The map can reach the same factory through a wrapper.
const Registry = packed struct(u6) {
    pointer: bool,
    read_only: bool,
    alias: bool,
    wrapper: bool,
    imported: bool,
    fallible: bool,

    fn render(r: Registry, a: Allocator, family: Family) !Program {
        const managed = family != .registry;
        const factory: [:0]const u8 = if (managed)
            \\fn Table(comptime K: type, comptime V: type) type {
            \\    return struct {
            \\        slots: ?[*]Slot = null, used: u8,
            \\        const Slot = struct { key: K, value: V };
            \\        const empty: @This() = .{ .used = 0 };
            \\    };
            \\}
            \\pub fn Map(comptime K: type, comptime V: type) type {
            \\    return struct {
            \\        const Inner = Table(K, V);
            \\        inner: Inner, count: u8,
            \\        pub fn init(n: u8) @This() { return .{ .inner = .empty, .count = n }; }
            \\    };
            \\}
            \\pub fn Strings(comptime V: type) type { return Map([]const u8, V); }
            \\
        else
            \\pub fn Map(comptime K: type, comptime V: type) type {
            \\    return struct {
            \\        slots: ?[*]Slot = null, count: u8,
            \\        const Slot = struct { key: K, value: V };
            \\    };
            \\}
            \\pub fn Strings(comptime V: type) type { return Map([]const u8, V); }
            \\
        ;
        const files = try a.alloc(File, if (r.imported) 2 else 1);
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        if (r.imported) {
            files[1] = .{ .path = "map.zig", .bytes = factory };
            try w.writeAll("const lib = @import(\"map.zig\");\n");
        } else {
            try w.writeAll(factory);
            try w.writeAll("const lib = @This();\n");
        }
        if (family != .primitive) try w.writeAll("const Symbol = struct { code: u8 };\n");
        const value = try a.print("{s}{s}{s}", .{ if (r.pointer) "*" else "[]", if (r.read_only) "const " else "", if (family == .primitive) "u16" else "Symbol" });
        if (r.alias) try w.print("const Value = {s};\n", .{value});
        try w.print("const Workspace = struct {{ map: lib.{s}{s}), next: u8 }};\n", .{ if (r.wrapper) "Strings(" else "Map(u32, ", if (r.alias) "Value" else value });
        try w.print("fn make(n: u8) {s}Workspace {{\n", .{if (r.fallible) "error{Full}!" else ""});
        if (r.fallible) try w.writeAll("    if (n == 255) return error.Full;\n");
        try w.print("    return .{{ .map = {s}, .next = n + 1 }};\n}}\npub fn main() u8 {{\n", .{if (managed) ".init(n)" else ".{ .count = n }"});
        try w.print("    const ws = make(20){s};\n", .{if (r.fallible) " catch return 1" else ""});
        if (managed) try w.writeAll("    if (ws.map.inner.used != 0) return 3;\n");
        try w.writeAll("    if (ws.map.count != 20 or ws.next != 21) return 2;\n    return 42;\n}\n");
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        return .{ .files = files, .expected = 42 };
    }
};

const scan_errors =
    \\fn scan(n: u8) anyerror!void {
    \\    if (n == 1) return error.Mid;
    \\    if (n == 2) return error.Zed;
    \\    if (n == 3) return error.Low;
    \\}
    \\fn code(e: anyerror) u8 {
    \\    return if (e == error.Zed) 2 else if (e == error.Mid) 3 else if (e == error.Low) 4 else 8;
    \\}
    \\
;

// A hexdump-style catch switch can narrow a captured prong, but the next
// prong must still see the original error, including an indirect callee's.
const Routing = packed struct(u7) {
    indirect: bool,
    saved: bool,
    annotated: bool,
    grouped: bool,
    capture: bool,
    fallback: bool,
    bind: bool,

    fn render(r: Routing, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(scan_errors);
        try w.print("fn read({s}n: u8) anyerror!u8 {{ try {s}(n); return 42; }}\n", .{ if (r.indirect) "f: *const fn (u8) anyerror!void, " else "", if (r.indirect) "f" else "scan" });
        try w.writeAll("fn route(n: u8) u8 {\n");
        if (r.indirect) try w.writeAll("    var f: *const fn (u8) anyerror!void = &scan; _ = &f;\n");
        const call = if (r.indirect) "read(f, n)" else "read(n)";
        if (r.saved) try w.print("    const result{s} = {s};\n", .{ if (r.annotated) ": anyerror!u8" else "", call });
        const value = if (r.saved) "result" else if (r.annotated) try a.print("@as(anyerror!u8, {s})", .{call}) else call;
        try w.print("    {s} {s} catch |e| switch (e) {{\n", .{ if (r.bind) "const value =" else "return", value });
        try w.print("        error.Mid{s} => {s} + 10,\n", .{ if (r.grouped) ", error.Zed" else "", if (r.capture) "|x| code(x)" else "code(e)" });
        try w.print("        else => {s} + 20,\n    }};\n", .{if (r.fallback) "|y| code(y)" else "code(e)"});
        try w.writeAll(if (r.bind) "    return value;\n}\n" else "}\n");
        try w.writeAll("pub fn main() u8 {\n    if (route(0) != 42) return 1;\n    if (route(1) != 13) return 2;\n");
        try w.print("    if (route(2) != {d}) return 3;\n", .{if (r.grouped) @as(u8, 12) else 22});
        try w.writeAll("    if (route(3) != 24) return 4;\n    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// Saving a read result must preserve both an unknown error and all payload
// bits, even if another read or a store follows before the result is used.
const Packet = packed struct(u6) {
    wide: bool,
    indirect: bool,
    joined: bool,
    annotated: bool,
    copied: bool,
    caught: bool,

    fn render(r: Packet, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(scan_errors);
        const ty = if (r.wide) "u64" else "u32";
        const shift = if (r.wide) "40" else "8";
        try w.print("fn show(v: anyerror!{s}) u8 {{\n", .{ty});
        if (r.caught) {
            try w.print("    const x = v catch |e| return code(e);\n    return @intCast(x >> {s});\n", .{shift});
        } else try w.print("    return if (v) |x| @intCast(x >> {s}) else |e| code(e);\n", .{shift});
        try w.print("}}\nfn read({s}n: u8) anyerror!{s} {{\n", .{ if (r.indirect) "f: *const fn (u8) anyerror!void, " else "", ty });
        const call = if (r.indirect) "f(n)" else "scan(n)";
        if (r.joined) {
            try w.print("    const result: anyerror!{s} = if ({s}) 42 << {s} else |e| e;\n    return result;\n", .{ ty, call, shift });
        } else try w.print("    try {s};\n    return 42 << {s};\n", .{ call, shift });
        try w.writeAll("}\nfn run(n: u8) u8 {\n");
        if (r.indirect) try w.writeAll("    var f: *const fn (u8) anyerror!void = &scan; _ = &f;\n");
        try w.print("    {s} value", .{if (r.copied) "var" else "const"});
        if (r.annotated) try w.print(": anyerror!{s}", .{ty});
        try w.print(" = read({s}n);\n", .{if (r.indirect) "f, " else ""});
        if (r.copied) {
            try w.writeAll("    const saved = value;\n    value = error.Later;\n    if (show(value) != 8) return 1;\n    return show(saved);\n");
        } else try w.writeAll("    return show(value);\n");
        try w.writeAll(
            \\}
            \\pub fn main() u8 {
            \\    if (run(0) != 42) return 1;
            \\    if (run(1) != 3) return 2;
            \\    if (run(2) != 2) return 3;
            \\    if (run(3) != 4) return 4;
            \\    return 42;
            \\}
            \\
        );
        return single(a, &source, 42);
    }
};

// The first iteration's handler must recognize the names introduced by
// later stores. A copy still holds the old value after the next assignment.
const Pending = packed struct(u5) {
    wide: bool,
    success: bool,
    copied: bool,
    switched: bool,
    called: bool,

    fn render(r: Pending, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty = if (r.wide) "u64" else "u32";
        const shift = if (r.wide) "40" else "8";
        try w.writeAll(scan_errors);
        if (r.called) try w.print("fn read(n: u8) anyerror!{s} {{ try scan(n); return 5 << {s}; }}\n", .{ ty, shift });
        try w.print("pub fn main() u8 {{\n    var value: anyerror!{s} = ", .{ty});
        if (r.success) try w.print("6 << {s};\n", .{shift}) else try w.writeAll("error.Mid;\n");
        try w.writeAll("    var seen: u32 = 0;\n    for (0..4) |i| {\n");
        const store = if (r.called)
            "        value = read(if (i == 0) 2 else if (i == 1) 0 else 3);\n"
        else
            try a.print("        if (i == 0) value = error.Zed else if (i == 1) value = 5 << {s} else value = error.Low;\n", .{shift});
        if (r.copied) {
            try w.writeAll("        const saved = value;\n");
            try w.writeAll(store);
        }
        const failure = if (r.switched) "switch (e) { error.Zed => 7, else => |other| code(other) }" else "code(e)";
        try w.print("        const digit: u8 = if ({s}) |x| @intCast(x >> {s}) else |e| {s};\n", .{ if (r.copied) "saved" else "value", shift, failure });
        try w.writeAll("        seen = seen * 10 + digit;\n");
        if (!r.copied) try w.writeAll(store);
        try w.print("    }}\n    return if (seen == {s}{s}54) 42 else 1;\n}}\n", .{ if (r.success) "6" else "3", if (r.switched) "7" else "2" });
        return single(a, &source, 42);
    }
};

// An open error set may have no static entry for the name being tested.
// Check success, the requested error and a different error separately.
const Compared = packed struct(u7) {
    direct: bool,
    wide: bool,
    saved: bool,
    argument: bool,
    reversed: bool,
    unequal: bool,
    capture: bool,

    fn render(r: Compared, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(scan_errors);
        const ty = if (r.wide) "anyerror!u64" else "anyerror!u32";
        try w.print("fn read({s}n: u8) {s} {{ try {s}(n); return 9; }}\n", .{ if (r.direct) "" else "f: *const fn (u8) anyerror!void, ", ty, if (r.direct) "scan" else "f" });
        try w.writeAll("fn run(n: u8) bool {\n");
        if (!r.direct) try w.writeAll("    var f: *const fn (u8) anyerror!void = &scan; _ = &f;\n");
        const call = if (r.direct) "read(n)" else "read(f, n)";
        if (r.saved) try w.print("    var saved: {s} = error.Later;\n    saved = {s};\n", .{ ty, call });
        const value = if (r.saved) "saved" else call;
        if (r.argument) try w.print("    return testValue({s});\n}}\nfn testValue(v: {s}) bool {{\n", .{ value, ty });
        const result = if (r.argument) "v" else value;
        try w.writeAll("    return ");
        if (r.capture) try w.print("if ({s}) |_| {any} else |e| ", .{ result, r.unequal });
        const operand = if (r.capture) "e" else result;
        try w.print("{s} {s} {s};\n}}\n", .{ if (r.reversed) "error.Zed" else operand, if (r.unequal) "!=" else "==", if (r.reversed) operand else "error.Zed" });
        try w.print("pub fn main() u8 {{\n    if (run(0) != {any}) return 1;\n    if (run(1) != {any}) return 2;\n    if (run(2) != {any}) return 3;\n    return 42;\n}}\n", .{ r.unequal, r.unequal, !r.unequal });
        return single(a, &source, 42);
    }
};

// A parameter can supply a record literal's type even when the caller
// instantiates a generic parameter with the entire optional type.
const Parcel = packed struct(u7) {
    concrete: bool,
    boxed: bool,
    nested: bool,
    defaults: bool,
    explicit: bool,
    alias: bool,
    imported: bool,

    fn render(r: Parcel, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("pub const Point = struct { n: u32 = 37 };\n");
        if (r.nested) try w.writeAll("pub const Pair = struct { data: Point = .{} };\n");
        const record = if (r.nested) "Pair" else "Point";
        const optional = try a.print("?{s}", .{record});
        if (r.alias) try w.print("pub const Maybe = {s};\n", .{optional});
        const ty = if (r.alias) "Maybe" else optional;
        if (r.boxed) try w.writeAll("fn Box(comptime T: type) type { return struct { v: T }; }\n");
        try w.print("pub fn send({s}) u32 {{\n", .{if (r.concrete) try a.print("v: {s}", .{ty}) else "comptime T: type, v: T"});
        if (r.boxed) try w.print("    const box: Box({s}) = .{{ .v = v }};\n", .{if (r.concrete) ty else "T"});
        const v = if (r.boxed) "box.v" else "v";
        try w.print("    if ({0s} == null) return 9;\n    return {0s}.?.{1s}n;\n}}\n", .{ v, if (r.nested) "data." else "" });
        const files = try a.alloc(File, if (r.imported) 2 else 1);
        if (r.imported) {
            files[1] = .{ .path = "api.zig", .bytes = try source.toOwnedSliceSentinel(0) };
            try w.writeAll("const api = @import(\"api.zig\");\n");
        }
        const prefix = if (r.imported) "api." else "";
        const args = if (r.concrete) "" else try a.print("{s}{s}{s}, ", .{ if (r.alias) "" else "?", prefix, if (r.alias) "Maybe" else record });
        const fields = if (r.defaults) "" else if (r.nested) " .data = .{ .n = 41 } " else " .n = 41 ";
        const literal = if (r.explicit) try a.print("{s}{s}", .{ prefix, record }) else ".";
        try w.print("pub fn main() u8 {{\n    if ({0s}send({1s}null) != 9) return 1;\n    if ({0s}send({1s}{2s}{{{3s}}}) != {4d}) return 2;\n    return 42;\n}}\n", .{ prefix, args, literal, fields, if (r.defaults) @as(u8, 37) else 41 });
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        return .{ .files = files, .expected = 42 };
    }
};

// Each frame evaluates a file's @Union again. V and W share a schema: they
// are one type from one call site, but two types from two. X differs only
// in a payload, and U only in how it was declared.
const Constructed = packed struct(u6) {
    tagged: bool,
    factory: bool,
    negated: bool,
    bind: bool,
    query: enum(u2) { direct, parameter, forwarded, prong },

    fn render(r: Constructed, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("const Tag = enum { a, b };\n");
        if (r.factory) try w.writeAll("fn Make(comptime P: type) type { return ");
        const tag = if (r.tagged) "Tag" else "null";
        for ([_][]const u8{ "V", "W", "X" }, [_][]const u8{ "bool", "bool", "u8" }, 0..) |name, payload, i| {
            if (!r.factory) try w.print("const {s} = ", .{name});
            if (!r.factory or i == 0) try w.print("@Union(.auto, {s}, &.{{ \"a\", \"b\" }}, &.{{ u32, {s} }}, &@splat(.{{}}));{s}\n", .{ tag, if (r.factory) "P" else payload, if (r.factory) " }" else "" });
            if (r.factory) try w.print("const {s} = Make({s});\n", .{ name, payload });
        }
        try w.print("const U = union{s} {{ a: u32, b: bool }};\n", .{if (r.tagged) "(Tag)" else ""});
        const op = if (r.negated) "!=" else "==";
        const on, const off = if (r.negated) .{ @as(u8, 0), @as(u8, 1) } else .{ @as(u8, 1), @as(u8, 0) };
        if (r.query == .forwarded) try w.print("fn same(comptime L: type, comptime R: type) u8 {{ return if (L {s} R) {d} else {d}; }}\n", .{ op, on, off });
        if (r.query != .direct) {
            try w.writeAll("fn is(comptime T: type) u8 {\n");
            if (r.bind) try w.writeAll("    const K = T;\n");
            const key = if (r.bind) "K" else "T";
            switch (r.query) {
                .direct => unreachable,
                // One type cannot label two prongs.
                .prong => try w.print("    return switch ({s}) {{ X => 4, {s}V => 1, U => 8, else => 0 }};\n", .{ key, if (r.factory) "" else "W => 2, " }),
                .parameter => try w.print("    return @as(u8, if ({0s} {1s} V) {2d} else {3d}) + 2 * @as(u8, if ({0s} {1s} W) {2d} else {3d}) + 4 * @as(u8, if ({0s} {1s} X) {2d} else {3d}) + 8 * @as(u8, if ({0s} {1s} U) {2d} else {3d});\n", .{ key, op, on, off }),
                .forwarded => try w.print("    return same({0s}, V) + 2 * same({0s}, W) + 4 * same({0s}, X) + 8 * same({0s}, U);\n", .{key}),
            }
            try w.writeAll("}\n");
        }
        try w.writeAll("pub fn main() u8 {\n");
        const shared: u8 = if (r.query == .prong) 1 else 3;
        for ([_][]const u8{ "V", "W", "X", "U", "bool" }, [_]u8{ if (r.factory) shared else 1, if (r.factory) shared else 2, 4, 8, 0 }, 1..) |name, expected, code| {
            if (r.query != .direct) {
                try w.print("    if (is({s}) != {d}) return {d};\n", .{ name, expected, code });
                continue;
            }
            if (r.bind) try w.print("    const K{d} = {s};\n", .{ code, name });
            const key = if (r.bind) try a.print("K{d}", .{code}) else name;
            for ([_][]const u8{ "V", "W", "X", "U" }, 0..) |other, bit| {
                const equal = expected >> @intCast(bit) & 1 != 0;
                try w.print("    if (({s} {s} {s}) != {}) return {d};\n", .{ key, op, other, equal != r.negated, code });
            }
        }
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// &.tag can supply a pointer to a const union. The literal is constant,
// so every use shares one address that outlives the frame naming it.
const Addressed = packed struct(u6) {
    optional: bool,
    returned: bool,
    declared: bool,
    payload: bool,
    typed: bool,
    method: bool,

    fn render(r: Addressed, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ptr = if (r.optional) "?*const Kind" else "*const Kind";
        const value = if (r.optional) "(k orelse return 0).*" else "k.*";
        try w.writeAll("const Kind = union(enum) {\n    num: u32,\n    c,\n");
        if (r.declared) try w.writeAll("    const eight: @This() = .{ .num = 8 };\n");
        if (r.method) try w.print("    fn pick(self: *const Kind, k: {s}) u8 {{\n        if (self.* != .num) return 1;\n", .{ptr}) else try w.print("}};\nfn pick(k: {s}) u8 {{\n", .{ptr});
        try w.print("    return switch ({s}) {{ .num => |n| @intCast(n), .c => 43 }};\n}}\n", .{value});
        if (r.method) try w.writeAll("};\n");
        const Check = struct { name: []const u8, plain: []const u8, typed: []const u8, expected: u8 };
        const checks = [_]Check{
            .{ .name = "tag", .plain = "&.c", .typed = "&@as(Kind, .c)", .expected = 43 },
            .{ .name = "decl", .plain = "&.eight", .typed = "&@as(Kind, .eight)", .expected = 8 },
            .{ .name = "num", .plain = "&.{ .num = 9 }", .typed = "&Kind{ .num = 9 }", .expected = 9 },
        };
        const enabled = [_]bool{ true, r.declared, r.payload };
        if (r.returned) {
            for (checks, enabled) |c, on| if (on) try w.print("fn {s}() {s} {{ return {s}; }}\n", .{ c.name, ptr, if (r.typed) c.typed else c.plain });
            // Nested frames cannot share a stack slot, but they must share the constant.
            try w.print("fn keep(k: {0s}) {0s} {{ return k; }}\n", .{ptr});
            for (checks, enabled) |c, on| if (on) {
                try w.print("fn stable_{0s}(outer: ?*const Kind) bool {{\n    const p = keep({1s});\n    return if (outer) |o| o == p else stable_{0s}(p);\n}}\n", .{ c.name, if (r.typed) c.typed else c.plain });
            };
        }
        try w.writeAll("pub fn main() u8 {\n");
        if (r.method) try w.writeAll("    const base: Kind = .{ .num = 1 };\n");
        if (r.returned) {
            for (checks, enabled) |c, on| if (on) try w.print("    if (!stable_{0s}(null)) return 2;\n    const p_{0s} = {0s}();\n", .{c.name});
        }
        for (checks, enabled) |c, on| if (on) {
            const arg = if (r.returned) try a.print("p_{s}", .{c.name}) else if (r.typed) c.typed else c.plain;
            try w.print("    if ({s}pick({s}) != {d}) return 3;\n", .{ if (r.method) "base." else "", arg, c.expected });
        };
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// Revo re-exports instances of one generic struct as the payloads of an
// optional error union. Each alias and argument belongs to its own scope.
const Reexported = packed struct(u9) {
    arg: enum(u2) { tag, record, tagged, scalar },
    alias: enum(u2) { direct, chained, nested, local },
    imported: bool,
    qualified: bool,
    slice: bool,
    optional: bool,
    active: bool,

    fn render(r: Reexported, a: Allocator, _: Family) !Program {
        var lib: Io.Writer.Allocating = .init(a);
        var root: Io.Writer.Allocating = .init(a);
        const path = if (r.imported) "lib.zig" else "root.zig";
        const decls = if (r.imported) &lib.writer else &root.writer;
        const w = &root.writer;
        try w.print("const lib = @import(\"{s}\");\n", .{path});
        if (r.imported) try decls.print("const lib = @import(\"{s}\");\n", .{path});
        const kind, const value, const test_kind = switch (r.arg) {
            .tag => .{ "enum { bad, worse }", ".worse", "d.kind == .worse" },
            .record => .{ "struct { n: u8 }", ".{ .n = 7 }", "d.kind.n == 7" },
            .tagged => .{ "union(enum) { none, n: u8 }", ".{ .n = 7 }", "d.kind.n == 7" },
            .scalar => .{ "u8", "7", "d.kind == 7" },
        };
        const text, const bytes, const test_text = if (r.slice)
            .{ "[]const u8", "\"abc\"", "d.text.len == 3 and d.text[1] == 'b'" }
        else
            .{ "u32", "300", "d.text == 300" };
        const call = if (r.qualified) "lib.Diag(lib.Kind)" else "Diag(Kind)";
        try decls.print(
            \\pub fn Diag(comptime K: type) type {{
            \\    return struct {{ kind: K, text: {s} }};
            \\}}
            \\pub const Kind = {s};
            \\pub const Failure = {s};
            \\
        , .{ text, kind, call });
        switch (r.alias) {
            .direct, .local => {},
            .chained => try decls.writeAll("pub const Again = lib.Failure;\n"),
            .nested => try decls.print("pub const Scope = struct {{\n    pub const Failure = {s};\n}};\n", .{call}),
        }
        const payload = switch (r.alias) {
            .direct => "lib.Failure",
            .chained => "lib.Again",
            .nested => "lib.Scope.Failure",
            .local => "Own",
        };
        if (r.alias == .local) try w.writeAll("const Own = lib.Failure;\n");
        try w.print("const Error = union(enum) {{ parse: {s}, other: u32 }};\n", .{payload});
        try w.print("const Entry = struct {{ version: u32, diag: {s} }};\n", .{if (r.optional) "?Error = null" else "Error = .{ .other = 9 }"});
        try w.writeAll("fn make(n: u32) Entry {\n    if (n == 0) return .{ .version = 1 };\n    return .{ .version = n, .diag = ");
        if (r.active) try w.print(".{{ .parse = .{{ .kind = {s}, .text = {s} }} }}", .{ value, bytes }) else try w.writeAll(".{ .other = n }");
        try w.writeAll(" };\n}\npub fn main() u8 {\n    const empty = make(0);\n    const full = make(4);\n");
        try w.print("    if ({s}) return 1;\n", .{if (r.optional) "empty.diag != null" else "empty.diag.other != 9"});
        try w.print(
            \\    return switch (full.diag{s}) {{
            \\        .parse => |d| if ({s} and {s}) {d} else 2,
            \\        .other => |n| if (n == 4) {d} else 3,
            \\    }};
            \\}}
            \\
        , .{ if (r.optional) ".?" else "", test_kind, test_text, @as(u8, if (r.active) 42 else 4), @as(u8, if (r.active) 5 else 42) });
        if (!r.imported) return single(a, &root, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try root.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = path, .bytes = try lib.toOwnedSliceSentinel(0) };
        return .{ .files = files, .expected = 42 };
    }
};

// A nullable pointer to a type argument must keep null apart from an address
// in every branch, and a write through it must reach the caller's value.
const NullableArg = packed struct(u9) {
    shape: enum(u2) { record, tagged, foreign, bits },
    branch: enum(u2) { capture, fallback, compared, copied },
    source: enum(u2) { literal, selected, stored, forwarded },
    returned: bool,
    read_only: bool,
    inlined: bool,

    fn render(r: NullableArg, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const body = if (r.inlined) "fn" else "noinline fn";
        const ty = if (r.read_only) "?*const T" else "?*T";
        try w.print("const H = {s};\n", .{switch (r.shape) {
            .record => "struct { tail: u64 = 1, n: u16 }",
            .tagged => "union(enum) { none, n: u16 }",
            .foreign => "extern struct { n: u16, m: u32 = 2 }",
            .bits => "packed struct { a: u4 = 1, n: u12 }",
        }});
        // A packed field cannot be written through a nullable pointer yet.
        const writes = !r.read_only and r.shape != .bits;
        const read = if (!writes) "return v.n" else "v.n += 1; return v.n";
        try w.print("{s} read(comptime T: type, p: {s}) u32 {{\n", .{ body, ty });
        switch (r.branch) {
            .capture => try w.print("    if (p) |v| {{ {s}; }} else return 1;\n", .{read}),
            .fallback => try w.print("    const v = p orelse return 1;\n    {s};\n", .{read}),
            .compared => try w.print("    if (p == null) return 1;\n    const v = p.?;\n    {s};\n", .{read}),
            .copied => try w.print("    const q: {s} = p;\n    if (q) |v| {{ {s}; }}\n    return 1;\n", .{ ty, read }),
        }
        try w.writeAll("}\n");
        if (r.returned) try w.print("{0s} same(comptime T: type, p: {1s}) {1s} {{ return p; }}\n", .{ body, ty });
        const name = if (r.source == .forwarded) "forward" else "read";
        if (r.source == .forwarded) try w.print("{s} forward(comptime T: type, p: {s}) u32 {{ return read(T, p); }}\n", .{ body, ty });
        try w.writeAll("pub fn main() u8 {\n    var h: H = .{ .n = 39 };\n    var k: u32 = 0;\n    _ = .{ &h, &k };\n");
        const some, const none = switch (r.source) {
            .literal, .forwarded => .{ "&h", "null" },
            .selected => .{ "if (k == 0) &h else null", "if (k == 1) &h else null" },
            .stored => .{ "some", "none" },
        };
        if (r.source == .stored) try w.writeAll("    var some: ?*H = null;\n    const none = some;\n    some = &h;\n");
        const open, const close = if (r.returned) .{ "same(H, ", ")" } else .{ "", "" };
        try w.print(
            \\    if ({0s}(H, {1s}{3s}{2s}) != 1) return 1;
            \\    if ({0s}(H, {1s}{4s}{2s}) != {5d}) return 2;
            \\    h.n = 41;
            \\    return @intCast({0s}(H, {1s}{4s}{2s}){6s});
            \\}}
            \\
        , .{ name, open, close, none, some, @as(u8, if (writes) 40 else 39), if (!writes) " + 1" else "" });
        return single(a, &source, 42);
    }
};

// In revo a union variant names a generic diagnostic through the module
// that also defines the factory. Even the other variant needs its layout.
const Issue = packed struct(u6) {
    qualified_factory: bool,
    qualified_result: bool,
    enumerated: bool,
    parse: bool,
    imported: bool,
    optional: bool,

    fn render(r: Issue, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const path = if (r.imported) "lib.zig" else "root.zig";
        if (r.qualified_factory or r.qualified_result) try w.print("const lib = @import(\"{s}\");\n", .{path});
        try w.writeAll("pub fn Diag(comptime K: type) type { return struct { kind: K, line: u32 }; }\n");
        try w.print("pub const Kind = {s};\n", .{if (r.enumerated) "enum { bad, worse }" else "u8"});
        try w.print("pub const Failure = {s}Diag(Kind);\n", .{if (r.qualified_factory) "lib." else ""});
        try w.print("pub const Problem = union(enum) {{ parse: {s}Failure, other: u32 }};\n", .{if (r.qualified_result) "lib." else ""});
        const files = try a.alloc(File, if (r.imported) 2 else 1);
        if (r.imported) {
            files[1] = .{ .path = path, .bytes = try source.toOwnedSliceSentinel(0) };
            try w.writeAll("const Problem = @import(\"lib.zig\").Problem;\n");
        }
        try w.print("const Entry = struct {{ version: u32, diag: {s} }};\nfn make(n: u32) Entry {{\n", .{if (r.optional) "?Problem = null" else "Problem"});
        if (r.optional) try w.writeAll("    if (n == 0) return .{ .version = 1 };\n");
        try w.writeAll("    return .{ .version = n, .diag = .{ ");
        if (r.parse) try w.print(".parse = .{{ .kind = {s}, .line = n + 1 }}", .{if (r.enumerated) ".worse" else "7"}) else try w.writeAll(".other = n + 1");
        try w.writeAll(" } };\n}\npub fn main() u8 {\n");
        if (r.optional) try w.writeAll("    if (make(0).diag != null) return 1;\n");
        try w.print("    const e = make(41);\n    if (e.version != 41) return 2;\n    return @intCast(e.diag{s}.{s});\n}}\n", .{ if (r.optional) ".?" else "", if (r.parse) "parse.line" else "other" });
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        return .{ .files = files, .expected = 42 };
    }
};

// The callback and caller agree on a result declared by the caller, even
// when the callback itself is declared in a different file.
const Reply = packed struct(u7) {
    optional: bool,
    imported: bool,
    alias: bool,
    local: bool,
    bound: bool,
    scratch: enum(u2) { scalar, slice, empty, maybe },

    fn render(r: Reply, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const field = switch (r.scratch) {
            .scalar => "u16 = 0",
            .slice => "[]const u16",
            .empty => "[]const u16 = &.{}",
            .maybe => "?[]const u16 = null",
        };
        try w.print("pub const Result = struct {{ scratch: {s}, n: u8 }};\n", .{field});
        const pointer = "*const fn (x: u8) Result";
        if (r.alias) try w.print("pub const Fn = {s};\n", .{pointer});
        const opt = if (r.optional) "?" else "";
        try w.print("pub fn run(f: {s}{s}, x: u8) u8 {{\n", .{ opt, if (r.alias) "Fn" else pointer });
        if (r.optional) try w.writeAll("    const g = f orelse return 1;\n");
        const call = if (r.optional) "g(x)" else "f(x)";
        if (r.local) try w.print("    const result = {s};\n", .{call});
        try w.print("    return {s}.n;\n}}\n", .{if (r.local) "result" else call});
        const files = try a.alloc(File, if (r.imported) 2 else 1);
        if (r.imported) {
            files[1] = .{ .path = "api.zig", .bytes = try source.toOwnedSliceSentinel(0) };
            try w.writeAll("const api = @import(\"api.zig\");\n");
        }
        const prefix = if (r.imported) "api." else "";
        try w.print("fn twice(x: u8) {s}Result {{ return .{{ {s}.n = x * 2 }}; }}\n", .{ prefix, if (r.scratch == .slice) ".scratch = &.{}, " else "" });
        if (r.bound) try w.print("const callback: {s}{s}{s}{s} = &twice;\n", .{ opt, if (r.alias) "" else "*const fn (x: u8) ", prefix, if (r.alias) "Fn" else "Result" });
        try w.writeAll("pub fn main() u8 {\n");
        if (r.optional) try w.print("    if ({s}run(null, 13) != 1) return 2;\n", .{prefix});
        try w.print("    return {s}run({s}, 21);\n}}\n", .{ prefix, if (r.bound) "callback" else "&twice" });
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        return .{ .files = files, .expected = 42 };
    }
};

// Unwrapping a parenthesized node returns through a switch over an optional
// pointer from a capture, null or the original node, one per prong.
const Unwrapped = packed struct(u8) {
    captured: bool,
    nested: bool,
    direct: bool,
    absent: bool,
    local: bool,
    argument: bool,
    mutable: bool,
    by_value: bool,

    fn render(r: Unwrapped, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ptr = if (r.mutable) "*Node" else "*const Node";
        const tag = if (r.direct) ".*" else ".kind";
        const kind = try a.print("union(enum) {{ ident, num: u32, paren: {s} }}", .{ptr});
        const named = r.by_value and !r.direct;
        if (named) try w.print("const Kind = {s};\n", .{kind});
        if (r.direct) try w.print("const Node = {s};\n", .{kind}) else try w.print("const Node = struct {{ kind: {s} }};\n", .{if (named) "Kind" else kind});
        if (r.argument) try w.print("fn keep(n: ?{0s}) ?{0s} {{ return n; }}\n", .{ptr});
        if (r.by_value) {
            try w.print("fn unwrap(n: {0s}) ?{0s} {{ return choose(n{1s}, n); }}\n", .{ ptr, tag });
            try w.print("fn choose(k: {0s}, n: {1s}) ?{1s} {{\n    ", .{ if (r.direct) "Node" else "Kind", ptr });
        } else try w.print("fn unwrap(n: {0s}) ?{0s} {{\n    ", .{ptr});
        if (r.local) try w.print("const result: ?{s} =", .{ptr}) else try w.writeAll("return");
        try w.print(" {s}switch ({s}{s}) {{\n", .{ if (r.argument) "keep(" else "", if (r.by_value) "k" else "n", if (r.by_value) "" else tag });
        const inner = if (r.captured) "inner" else if (r.by_value) "k.paren" else if (r.direct) "n.paren" else "n.kind.paren";
        try w.print("        .paren => {s}", .{if (r.captured) "|inner| " else ""});
        if (r.nested) try w.print("if ({0s}{1s} == .paren) null else {0s},\n", .{ inner, tag }) else try w.print("{s},\n", .{inner});
        if (r.absent) try w.writeAll("        .ident => null,\n");
        try w.print("        else => n,\n    }}{s};\n", .{if (r.argument) ")" else ""});
        if (r.local) try w.writeAll("    return result;\n");
        try w.writeAll("}\npub fn main() u8 {\n");
        const open = if (r.direct) "" else ".{ .kind = ";
        const close = if (r.direct) "" else " }";
        const nodes = [_][2][]const u8{ .{ "ident", ".ident" }, .{ "num", ".{ .num = 5 }" }, .{ "once", ".{ .paren = &num }" }, .{ "twice", ".{ .paren = &once }" } };
        for (nodes) |n| {
            try w.print("    {s} {s}: Node = {s}{s}{s};\n", .{ if (r.mutable) "var" else "const", n[0], open, n[1], close });
        }
        try w.print("    if (unwrap(&ident) != {s}) return 1;\n", .{if (r.absent) "null" else "&ident"});
        try w.writeAll("    if (unwrap(&num) != &num) return 2;\n    if (unwrap(&once) != &num) return 3;\n");
        // A literal tag can select its prong before any branch is lowered.
        if (r.by_value) try w.writeAll("    if (choose(.{ .paren = &num }, &ident) != &num) return 5;\n");
        try w.print("    if (unwrap(&twice) != {s}) return 4;\n    return 42;\n}}\n", .{if (r.nested) "null" else "&once"});
        return single(a, &source, 42);
    }
};

// A comptime call in the body needs the slice from this iteration's row.
// Both columns contain empty, singleton and longer views in different orders.
const Columns = packed struct(u6) {
    enumerated: bool,
    named: bool,
    reflected: bool,
    unrolled: bool,
    right: bool,
    indexed: bool,

    fn render(r: Columns, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        if (r.enumerated) try w.writeAll("const Kind = enum(u4) { a = 5, b = 1, c = 4 };\n");
        const elem = if (r.enumerated) "Kind" else "u16";
        const many = if (r.enumerated) ".c, .b, .a" else "4, 1, 5";
        const one = if (r.enumerated) ".a" else "5";
        if (r.named) try w.print("const list = [_]{s}{{ {s} }};\n", .{ elem, many });
        const view = if (r.named) "&list" else try a.print("&.{{ {s} }}", .{many});
        try w.print("const Row = struct {{ left: []const {0s} = &.{{}}, right: []const {0s} = &.{{}} }};\n", .{elem});
        try w.print("const rows = [_]Row{{ .{{ .left = {0s} }}, .{{ .right = &.{{{1s}}} }}, .{{ .left = &.{{{1s}}}, .right = {0s} }} }};\n", .{ view, one });
        try w.print("fn count(comptime items: []const {s}) u8 {{\n    var n: u8 = 0;\n    for (items) |k| {{ if ({s}) n += 1; }}\n    return n;\n}}\n", .{ elem, if (r.enumerated) "k == .a or k == .c" else "k == 5 or k == 4" });
        const field = if (r.right) "right" else "left";
        const row = if (r.indexed) "rows[i]" else "row";
        const arg = if (r.reflected) try a.print("@field({s}, name)", .{row}) else try a.print("{s}.{s}", .{ row, field });
        try w.print("fn table({s}) [3]u8 {{\n    var out: [3]u8 = undefined;\n    {s}for ({s}) |{s}i| out[i] = count({s});\n    return out;\n}}\n", .{ if (r.reflected) "comptime name: []const u8" else "", if (r.unrolled) "inline " else "", if (r.indexed) "0..3" else "rows, 0..", if (r.indexed) "" else "row, ", arg });
        try w.print("const values = table({s});\npub fn main() u8 {{ return 100 * values[0] + 10 * values[1] + values[2]; }}\n", .{if (r.reflected) try a.print("\"{s}\"", .{field}) else ""});
        return single(a, &source, if (r.right) 12 else 201);
    }
};

// A fallible node lookup must keep a missing edge, the original node, a
// different node and a lookup error distinct, even through a result binding.
const Lookup = packed struct(u6) {
    tagged: bool,
    early: bool,
    bound: bool,
    mutable: bool,
    closed: bool,
    forwarded: bool,

    fn render(r: Lookup, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ptr = if (r.mutable) "*Node" else "*const Node";
        const errors = "error{Invalid}";
        if (r.tagged) {
            try w.print("const Node = struct {{ kind: union(enum) {{ bad, leaf, empty, edge: ?{s} }} }};\n", .{ptr});
        } else try w.print("const Node = struct {{ kind: enum {{ bad, leaf, empty, edge }}, next: ?{s} = null }};\n", .{ptr});
        if (r.forwarded) try w.print("fn keep(n: ?{0s}) ?{0s} {{ return n; }}\n", .{ptr});
        try w.print("fn lookup(n: {0s}) {1s}!?{0s} {{\n", .{ ptr, if (r.closed) errors else "" });
        if (r.early) try w.writeAll("    if (n.kind == .bad) return error.Invalid;\n");
        if (r.bound) try w.print("    const result: {s}?{s} = ", .{ if (r.early) "" else errors ++ "!", ptr }) else try w.writeAll("    return ");
        try w.writeAll("switch (n.kind) {\n");
        if (!r.early) try w.writeAll("        .bad => error.Invalid,\n");
        try w.print("        .edge => {s}{s}{s}{s},\n", .{ if (r.tagged) "|inner| " else "", if (r.forwarded) "keep(" else "", if (r.tagged) "inner" else "n.next", if (r.forwarded) ")" else "" });
        try w.writeAll("        .empty => null,\n        else => n,\n    };\n");
        if (r.bound) try w.writeAll("    return result;\n");
        try w.writeAll("}\npub fn main() u8 {\n");
        const binding = if (r.mutable) "var" else "const";
        for ([_][]const u8{ "leaf", "bad", "empty" }) |name| try w.print("    {0s} {1s}: Node = .{{ .kind = .{1s} }};\n", .{ binding, name });
        for ([_][2][]const u8{ .{ "edge", "&leaf" }, .{ "missing", "null" } }) |n| {
            try w.print("    {s} {s}: Node = .{{ .kind = {s} }};\n", .{ binding, n[0], if (r.tagged) try a.print(".{{ .edge = {s} }}", .{n[1]}) else try a.print(".edge, .next = {s}", .{n[1]}) });
        }
        try w.writeAll(
            \\    if ((lookup(&leaf) catch return 1) != &leaf) return 2;
            \\    if ((lookup(&edge) catch return 3) != &leaf) return 4;
            \\    if ((lookup(&missing) catch return 5) != null) return 6;
            \\    if ((lookup(&empty) catch return 7) != null) return 8;
            \\    if (lookup(&bad)) |_| return 9 else |err| if (err != error.Invalid) return 10;
            \\    return 42;
            \\}
            \\
        );
        return single(a, &source, 42);
    }
};

// libffi's type record holds a null-terminated list of itself. A C pointer
// needs no optional type for null, and its default precedes the layout.
const Linked = packed struct(u7) {
    single: bool,
    aliased: bool,
    explicit: bool,
    imported: bool,
    global: bool,
    borrowed: bool,
    assigned: bool,

    fn render(r: Linked, a: Allocator, _: Family) !Program {
        const ty = if (r.single) "[*c]T" else "[*c][*c]T";
        const alias = if (r.aliased) try a.print("const List = {s};\n", .{ty}) else "";
        const default = if (r.explicit) "" else " = null";
        const decl = try a.printSentinel("{s}pub const T = extern struct {{ size: usize, elements: {s}{s} }};\n", .{ alias, if (r.aliased) "List" else ty, default }, 0);
        const tail = if (r.explicit) ", .elements = null" else "";
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.imported) "const T = @import(\"c.zig\").T;\n" else decl);
        const node = try a.print("var node: T = .{{ .size = 40{s} }};\n", .{tail});
        const last = try a.print("var last: T = .{{ .size = 2{s} }};\n", .{tail});
        if (r.global) try w.writeAll(node);
        if (r.global and r.assigned) try w.writeAll(last);
        const read = if (r.assigned)
            try a.print("    if (v.elements == null) return 2;\n    return @intCast(v.size + v.elements{s}.size);\n", .{if (r.single) ".*" else ".*.*"})
        else
            "    return @intCast(v.size + 2);\n";
        if (r.borrowed) try w.print("fn read(v: *const T) u8 {{\n{s}}}\n", .{read});
        try w.writeAll("pub fn main() u8 {\n");
        if (!r.global) try w.print("    {s}", .{node});
        try w.writeAll("    const v = &node;\n    if (v.elements != null) return 1;\n");
        if (r.assigned) {
            if (!r.global) try w.print("    {s}", .{last});
            if (!r.single) try w.writeAll("    var link: [*c]T = &last;\n");
            try w.print("    v.elements = &{s};\n", .{if (r.single) "last" else "link"});
        }
        try w.writeAll(if (r.borrowed) "    return read(v);\n}\n" else read);
        if (!r.borrowed) try w.writeAll("}\n");
        if (!r.imported) return single(a, &source, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "c.zig", .bytes = decl };
        return .{ .files = files, .expected = 42 };
    }
};

// ffi_prep_cif fills a caller's record from an array of type addresses. Each
// store must reach its own field, and a second call must replace them all.
const Prepared = packed struct(u8) {
    boxed: bool,
    defaults: bool,
    selected: bool,
    convention: bool,
    foreign: bool,
    summed: bool,
    checked: bool,
    narrowed: bool,

    fn render(r: Prepared, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const null_default, const zero = if (r.defaults) .{ " = null", " = 0" } else .{ "", "" };
        try w.print(
            \\const T = extern struct {{ size: usize, kind: c_ushort }};
            \\const Cif = extern struct {{ abi: c_uint{1s}, nargs: c_uint{1s}, types: [*c][*c]T{0s}, rtype: [*c]T{0s}, bytes: c_uint{1s} }};
            \\
        , .{ null_default, zero });
        try w.print("{0s} small: T = .{{ .size = 4, .kind = 1 }};\n{0s} large: T = .{{ .size = 9, .kind = 2 }};\n", .{if (r.selected) "const" else "var"});
        if (r.selected) try w.writeAll(
            \\const Kind = enum(u8) { small, large };
            \\fn find(k: Kind) *T {
            \\    return @constCast(switch (k) { .small => &small, .large => &large });
            \\}
            \\
        );
        try w.print("fn prep(cif: {s}Cif, n: c_uint, rtype: {s}T, types: {s}T) {s}{s} {{\n", .{
            if (r.foreign) "[*c]" else "*",
            if (r.foreign) "[*c]" else "*",
            if (r.foreign) "[*c][*c]" else "[*]const *",
            if (r.convention) "callconv(.c) " else "",
            if (r.checked) "c_uint" else "void",
        });
        if (r.checked) try w.writeAll("    if (n > 2) return 1;\n");
        const cif = if (r.foreign) "cif.*" else "cif";
        try w.print("    {0s}.nargs = n;\n    {0s}.rtype = rtype;\n", .{cif});
        const size = if (r.foreign) "*.size" else "size";
        if (r.summed) {
            try w.print("    {s}.bytes = 0;\n    var i: usize = 0;\n    while (i < n) : (i += 1) {0s}.bytes += @intCast(types[i].{s});\n", .{ cif, size });
        } else try w.print("    {s}.bytes = @intCast(types[0].{1s} + types[n - 1].{1s});\n", .{ cif, size });
        if (r.checked) try w.writeAll("    return 0;\n");
        try w.writeAll("}\n");
        const cif_default = if (r.defaults) ".{}" else "undefined";
        if (r.boxed) try w.print("const Box = struct {{ n: usize = 0, args: [2]*T = undefined, cif: Cif = {s} }};\n", .{cif_default});
        const args, const place = if (r.boxed) .{ "box.args", "box.cif" } else .{ "args", "cif" };
        const first, const second = if (r.selected) .{ "find(.small)", "find(.large)" } else .{ "&small", "&large" };
        try w.writeAll("pub fn main() u8 {\n");
        if (r.boxed)
            try w.writeAll("    var box: Box = .{ .n = 2 };\n")
        else
            try w.print("    var args: [2]*T = undefined;\n    var cif: Cif = {s};\n", .{cif_default});
        if (r.defaults) try w.print("    if ({0s}.rtype != null or {0s}.types != null or {0s}.bytes != 0) return 1;\n", .{place});
        try w.print("    {0s}[0] = {1s};\n    {0s}[1] = {2s};\n", .{ args, first, second });
        for ([_][2][]const u8{ .{ "1", second }, .{ if (r.boxed) "@intCast(box.n)" else "2", first } }, [_]u8{ 2, 5 }) |call, code| {
            const expr = try a.print("prep(&{s}, {s}, {s}, @ptrCast(&{s}))", .{ place, call[0], call[1], args });
            if (r.checked) try w.print("    if ({s} != 0) return {d};\n", .{ expr, code }) else try w.print("    {s};\n", .{expr});
            const first_call = code == 2;
            const bytes: u8 = if (!first_call) 13 else if (r.summed) 4 else 8;
            try w.print("    if ({0s}.nargs != {1d} or {0s}.bytes != {2d}) return {3d};\n", .{ place, @as(u8, if (first_call) 1 else 2), bytes, code + 1 });
            try w.print("    if ({s}.rtype.*.kind != {d}) return {d};\n", .{ place, @as(u8, if (first_call) 2 else 1), code + 2 });
        }
        if (r.checked) try w.print("    if (prep(&{0s}, 3, {1s}, @ptrCast(&{2s})) != 1 or {0s}.nargs != 2) return 8;\n", .{ place, second, args });
        if (r.narrowed) try w.print("    const result: *const T = {s}.rtype;\n", .{place});
        const result = if (r.narrowed) "result" else try a.print("{s}.rtype.*", .{place});
        try w.print("    return @intCast({s}.bytes * 3 + {s}.size - 1);\n}}\n", .{ place, result });
        return single(a, &source, 42);
    }
};

// A recursive call compares the type its caller declared with its own. The
// declaration and its captures decide, whether or not a field shows them. V
// closes over the same values as U and is still another type.
const LocalInstance = packed struct(u6) {
    structure: bool,
    field: bool,
    capture: enum(u2) { type, integer, literal, local },
    query: enum(u2) { equal, unequal, optional, forwarded },

    fn render(r: LocalInstance, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty, const first, const second = switch (r.capture) {
            .type, .local => .{ "type", "u8", "u16" },
            .integer => .{ "u8", "3", "4" },
            .literal => .{ "comptime_int", "3", "300" },
        };
        const value = if (r.capture == .local) "P" else "n";
        const field = if (!r.field) "u32" else switch (r.capture) {
            .type => "n",
            .local => "P",
            .integer, .literal => "[n]u8",
        };
        if (r.query == .forwarded) try w.writeAll("fn same(comptime L: type, comptime R: type) bool { return L == R; }\n");
        try w.print("fn read(comptime Outer: type, comptime n: {0s}, comptime next: {0s}) u8 {{\n", .{ty});
        if (r.capture == .local) try w.writeAll("    const P = struct { x: n };\n");
        for ([_][]const u8{ "U", "V" }) |name|
            try w.print("    const {s} = {s} {{ a: {s}, b: bool, const k = {s}; }};\n", .{ name, if (r.structure) "struct" else "union(enum)", field, value });
        try w.writeAll("    if (Outer == void) return read(U, next, next);\n");
        const open, const close = switch (r.query) {
            .equal => .{ "Outer == ", "" },
            .unequal => .{ "!(Outer != ", ")" },
            .optional => .{ "?Outer == ?", "" },
            .forwarded => .{ "same(Outer, ", ")" },
        };
        try w.print("    if ({s}V{s}) return 3;\n    return if ({0s}U{1s}) 1 else 2;\n}}\n", .{ open, close });
        try w.print(
            \\pub fn main() u8 {{
            \\    if (read(void, {0s}, {0s}) != 1) return 1;
            \\    if (read(void, {0s}, {1s}) != 2) return 2;
            \\    return 42;
            \\}}
            \\
        , .{ first, second });
        return single(a, &source, 42);
    }
};

// Writer.print copies the characters between two braces into an array
// and passes its address to a second comptime call.
const Fragment = packed struct(u5) {
    nested: bool,
    empty: bool,
    offset: bool,
    bound: bool,
    computed: bool,

    fn render(r: Fragment, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(
            \\fn decode(comptime text: []const u8) u8 {
            \\    if (text.len == 0) return 17;
            \\    if (text.len != 1) return 1;
            \\    return text[0];
            \\}
            \\fn read(comptime bytes: []const u8) u8 {
            \\
        );
        const first: u8 = @intFromBool(r.offset);
        const last = first + @as(u8, @intFromBool(!r.empty));
        if (r.computed) try w.print("    comptime var i = {d};\n    inline while (i < {d}) : (i += 1) {{}}\n", .{ first, last });
        const end = if (r.computed) "i" else try a.print("{d}", .{last});
        const part = try a.print("bytes[{d}..{s}]", .{ first, end });
        if (r.bound) try w.print("    const view = {s};\n", .{part});
        try w.print("    const copy = {s}.*;\n    return comptime decode(&copy);\n}}\n", .{if (r.bound) "view" else part});
        try w.print("pub fn main() u8 {{ return {s}read(\"x*y\"); }}\n", .{if (r.nested) "comptime " else ""});
        return single(a, &source, if (r.empty) 17 else if (r.offset) '*' else 'x');
    }
};

// revo finds a function by name, wraps its result in an error union and adds
// the receiver to a caller's tuple. A comptime-known argument may be wider
// than its parameter because it stays known through both tuples.
const Arguments = packed struct(u8) {
    wide: bool,
    runtime: bool,
    value: bool,
    constant: bool,
    pointer: bool,
    fallible: bool,
    empty: bool,
    paired: bool,

    fn render(r: Arguments, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const receiver = if (r.value and r.constant) "" else if (r.value) "h: H, " else if (r.constant) "h: *const H, " else "h: *H, ";
        const base = if (receiver.len == 0) "5" else "h.n";
        try w.print("var seen: u32 = 0;\nconst H = struct {{\n    n: u32,\n    pub fn {s}({s}k: u32{s}) {s}{s} {{\n", .{
            if (r.pointer) "impl" else "run",
            receiver,
            if (r.paired) ", extra: ?u8" else "",
            if (r.fallible) "error{Big}!" else "",
            if (r.empty) "void" else "u32",
        });
        if (r.fallible) try w.writeAll("        if (k > 9) return error.Big;\n");
        try w.print("        {s} {s} + k * 3{s};\n    }}\n", .{ if (r.empty) "seen =" else "return", base, if (r.paired) " + (extra orelse 1)" else "" });
        if (r.pointer) try w.writeAll("    pub const run = &impl;\n");
        try w.writeAll(
            \\};
            \\fn Result(comptime T: type, comptime name: []const u8) type {
            \\    const func = @field(T, name);
            \\    const Func = switch (@typeInfo(@TypeOf(func))) {
            \\        .pointer => |info| switch (info.size) {
            \\            .one => info.child,
            \\            .many, .slice, .c => @TypeOf(func),
            \\        },
            \\        else => @TypeOf(func),
            \\    };
            \\    const Return = switch (@typeInfo(Func)) {
            \\        .@"fn" => |info| info.return_type.?,
            \\        else => @compileError("not a function"),
            \\    };
            \\    return switch (@typeInfo(Return)) {
            \\        .error_union, .error_set => Return,
            \\        else => error{}!Return,
            \\    };
            \\}
            \\fn call(ptr: anytype, comptime name: []const u8, args: anytype) Result(@TypeOf(ptr.*), name) {
            \\    const T = @TypeOf(ptr.*);
            \\    const func = @field(T, name);
            \\    const info = switch (@typeInfo(@TypeOf(func))) {
            \\        .pointer => |info| switch (info.size) {
            \\            .one => @typeInfo(info.child).@"fn",
            \\            .many, .slice, .c => comptime unreachable,
            \\        },
            \\        .@"fn" => |info| info,
            \\        else => comptime unreachable,
            \\    };
            \\    if (info.param_types.len >= 1) switch (info.param_types[0].?) {
            \\        T, *T, *const T => {},
            \\        else => return @call(.auto, func, args),
            \\    } else return @call(.auto, func, args);
            \\    return switch (info.param_types[0].?) {
            \\        T => @call(.auto, func, .{ptr.*} ++ args),
            \\        *T, *const T => @call(.auto, func, .{ptr} ++ args),
            \\        else => comptime unreachable,
            \\    };
            \\}
            \\pub fn main() u8 {
            \\    var h: H = .{ .n = 5 };
            \\    _ = &h;
            \\
        );
        // A runtime argument can only be narrower.
        const ty = if (r.runtime) (if (r.wide) "u16" else "u32") else (if (r.wide) "u64" else "u32");
        if (r.runtime) try w.print("    var small: {0s} = 6;\n    var big: {0s} = 10;\n    _ = .{{ &small, &big }};\n", .{ty});
        const tail = if (r.paired) ", 2" else "";
        const small = if (r.runtime) "small" else try a.print("@as({s}, 6)", .{ty});
        const big = if (r.runtime) "big" else try a.print("@as({s}, 10)", .{ty});
        const first: u8 = if (r.paired) 25 else 23;
        if (r.empty) {
            try w.print("    if (call(&h, \"run\", .{{{s}{s}}})) |x| {{\n        if (@TypeOf(x) != void) return 1;\n    }} else |_| return 2;\n    if (seen != {d}) return 3;\n", .{ small, tail, first });
        } else try w.print("    if (call(&h, \"run\", .{{{s}{s}}})) |x| {{\n        if (x != {d}) return 1;\n    }} else |_| return 2;\n", .{ small, tail, first });
        try w.print("    if (call(&h, \"run\", .{{{s}{s}}})) |{s}| ", .{ big, tail, if (r.fallible or r.empty) "_" else "x" });
        if (r.fallible) {
            try w.writeAll("return 4 else |e| if (e != error.Big) return 5;\n");
        } else if (r.empty) {
            try w.print("{{}} else |_| return 4;\n    if (seen != {d}) return 5;\n", .{first + 12});
        } else try w.print("{{\n        if (x != {d}) return 4;\n    }} else |_| return 5;\n", .{first + 12});
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// The other half of revo's call: a type call computes the wrapper's whole
// error union, from a payload type or from the target's own signature.
const Results = packed struct(u6) {
    payload: enum(u3) { int, tag, tagged, record, array, receiver, field, optional },
    open: bool,
    reflected: bool,
    switched: bool,

    fn render(r: Results, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty, const value, const check = switch (r.payload) {
            .int => .{ "u8", "7", "x == 7" },
            .tag => .{ "E", ".c", "x == .c" },
            .tagged => .{ "U", ".{ .a = 9 }", "x.a == 9" },
            .record => .{ "P", ".{ .x = 1, .y = 2 }", "x.x + x.y == 3" },
            .array => .{ "[3]u8", ".{ 1, 2, 3 }", "x[2] == 3" },
            .receiver => .{ "*H", "h", "x.n == 5" },
            .field => .{ "*u32", "&h.n", "x.* == 5" },
            .optional => .{ "?*H", "h", "x.?.n == 5" },
        };
        const set = if (r.open) "anyerror" else "error{ Zed, Mid, Big }";
        try w.print(
            \\const H = struct {{ n: u32 }};
            \\const E = enum {{ a, b, c }};
            \\const U = union(enum) {{ a: u32, b }};
            \\const P = struct {{ x: u8, y: u32 }};
            \\fn impl(h: *H, k: u32) {0s}!{1s} {{
            \\    if (k > 9) return error.Big;
            \\    if (k > 7) return error.Mid;
            \\    h.n += 1;
            \\    return {2s};
            \\}}
            \\
        , .{ set, ty, value });
        if (r.reflected) {
            try w.writeAll("fn Result(comptime f: anytype) type {\n    return @typeInfo(@TypeOf(f)).@\"fn\".return_type.?;\n}\nfn call(comptime f: anytype, h: *H, k: u32) Result(f) {\n    return @call(.auto, f, .{ h, k });\n}\n");
        } else try w.print("fn Result(comptime T: type) type {{\n    return {s}!T;\n}}\nfn call(comptime T: type, h: *H, k: u32) Result(T) {{\n    return impl(h, k);\n}}\n", .{set});
        const target = if (r.reflected) "impl" else ty;
        try w.print("fn code(h: *H, k: u32) u8 {{\n    ", .{});
        if (r.switched) {
            try w.print("const x = call({s}, h, k) catch |e| return switch (e) {{\n        error.Big => 1,\n        error.Mid => 2,\n        {s} => 3,\n    }};\n    return if ({s}) 5 else 4;\n}}\n", .{ target, if (r.open) "else" else "error.Zed", check });
        } else try w.print("if (call({s}, h, k)) |x| return if ({s}) 5 else 4 else |e| {{\n        if (e == error.Big) return 1;\n        return if (e == error.Mid) 2 else 3;\n    }}\n}}\n", .{ target, check });
        try w.writeAll(
            \\pub fn main() u8 {
            \\    var h: H = .{ .n = 4 };
            \\    if (code(&h, 10) != 1) return 1;
            \\    if (code(&h, 9) != 2) return 2;
            \\    if (h.n != 4) return 3;
            \\    if (code(&h, 3) != 5) return 4;
            \\    return 42;
            \\}
            \\
        );
        return single(a, &source, 42);
    }
};

// The third argument repeats the first one's value under another type. A
// parameter's type can come from an earlier argument, and a constant belongs
// to one instance of its container, so an equal value is not enough.
const DerivedInstance = packed struct(u6) {
    structure: bool,
    query: enum(u2) { equal, unequal, forwarded, prong },
    capture: enum(u3) { given_tag, given_integer, given_type, computed_tag, computed_integer, computed_bool, computed_type, computed_call },

    fn render(r: DerivedInstance, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const given = @backingInt(r.capture) < @backingInt(@as(@TypeOf(r.capture), .computed_tag));
        const args: [3][]const u8 = switch (r.capture) {
            .given_tag => .{ "E, .x", "E, .y", "F, .x" },
            .given_integer => .{ "u8, 3", "u8, 4", "u16, 3" },
            .given_type => .{ "type, u8", "type, u16", "comptime_int, 8" },
            else => .{ "u8", "u16", "i8" },
        };
        try w.writeAll("const E = enum { x, y };\nconst F = enum { x, y };\nfn triple(comptime n: comptime_int) comptime_int { return 3 * n; }\n");
        if (r.query == .forwarded) try w.writeAll("fn same(comptime L: type, comptime R: type) bool { return L == R; }\n");
        if (given) {
            try w.writeAll("fn read(comptime Outer: type, comptime Q: type, comptime K: Q, comptime R: type, comptime next: R) u8 {\n");
        } else try w.print("fn Holder(comptime Z: type) type {{ return struct {{\nconst K = {s};\nfn read(comptime Outer: type, comptime Next: type) u8 {{\n", .{switch (r.capture) {
            .computed_tag => "@as(E, if (@sizeOf(Z) == 1) .x else .y)",
            .computed_integer => "@as(u8, @sizeOf(Z)) + 1",
            .computed_bool => "@sizeOf(Z) == 1",
            .computed_type => "[@sizeOf(Z)]u8",
            .computed_call => "triple(@sizeOf(Z))",
            else => unreachable,
        }});
        for ([_][]const u8{ "U", "V" }) |name|
            try w.print("    const {s} = {s} {{ a: u32, b: bool, const k = K; }};\n", .{ name, if (r.structure) "struct" else "union(enum)" });
        try w.print("    if (Outer == void) return {s};\n", .{if (given) "read(U, R, next, R, next)" else "Holder(Next).read(U, Next)"});
        try w.writeAll(switch (r.query) {
            .equal => "    return if (Outer == V) 3 else if (Outer == U) 1 else 2;\n}\n",
            .unequal => "    return if (Outer != V) if (Outer != U) 2 else 1 else 3;\n}\n",
            .forwarded => "    return if (same(Outer, V)) 3 else if (same(Outer, U)) 1 else 2;\n}\n",
            .prong => "    return switch (Outer) { V => 3, U => 1, else => 2 };\n}\n",
        });
        if (!given) try w.writeAll("}; }\n");
        try w.writeAll("pub fn main() u8 {\n");
        for (args, [_]u8{ 1, 2, 2 }, 1..) |next, expected, code| {
            if (given)
                try w.print("    if (read(void, {s}, {s}) != {d}) return {d};\n", .{ args[0], next, expected, code })
            else
                try w.print("    if (Holder({s}).read(void, {s}) != {d}) return {d};\n", .{ args[0], next, expected, code });
        }
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// revo converts numbers to enum values using an alias of the reflected tag.
// The alias must mean the same type in a signature, local and type comparison.
const Backing = packed struct(u6) {
    shape: enum(u2) { implicit, sparse, negative, large },
    qualified: bool,
    floating: bool,
    returned: bool,
    compared: bool,

    fn render(r: Backing, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const decl, const ty, const n = switch (r.shape) {
            .implicit => .{ "enum { a, b, c }", "u2", "1" },
            .sparse => .{ "enum(u12) { a = 1, b = 4000, _ }", "u12", "4000" },
            .negative => .{ "enum(i8) { a = 1, b = -23 }", "i8", "-23" },
            .large => .{ "enum(u32) { a, b = 70000, _ }", "u32", "70000" },
        };
        if (r.qualified) try w.writeAll("const K = struct { ");
        try w.print("const E = {s};", .{decl});
        if (r.qualified) try w.writeAll(" };");
        const name = if (r.qualified) "K.E" else "E";
        try w.print("\nconst Tag = @typeInfo({s}).@\"enum\".tag_type;\n", .{name});
        if (r.returned) try w.print("fn read(e: {s}) Tag {{ return @backingInt(e); }}\n", .{name});
        try w.print("fn convert(n: {s}) {s} {{\n    const raw: Tag = {s};\n    return @fromBackingInt(raw);\n}}\n", .{
            if (r.floating) "f64" else "Tag", name, if (r.floating) "@intFromFloat(n)" else "n",
        });
        try w.writeAll("pub fn main() u8 {\n");
        if (r.compared) try w.print("    if (Tag != {s}) return 1;\n", .{ty});
        try w.print("    const e = convert({s});\n    if (e != .b) return 2;\n", .{n});
        try w.print("    if ({s}(e) != {s}) return 3;\n", .{ if (r.returned) "read" else "@backingInt", n });
        if (r.shape == .sparse or r.shape == .large) try w.writeAll("    if (@backingInt(convert(77)) != 77) return 4;\n");
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// revo lazily initializes a counter inside another record. Mutating through
// the optional must update the original, including after a reset to null.
const Accumulator = packed struct(u6) {
    nested: bool,
    array: bool,
    capture: bool,
    ready: bool,
    reset: bool,
    separate: bool,

    fn render(r: Accumulator, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const init = if (r.array) ".{ .s = .{ 1, 14 } }" else ".{ .n = 1, .delta = 14 }";
        const ready = if (r.array) ".{ .s = .{ 6, 3 } }" else ".{ .n = 6, .delta = 3 }";
        try w.print("const P = struct {{\n    {s},\n    fn next(p: *P) u64 {{ {s} }}\n}};\n", .{
            if (r.array) "s: [2]u64" else "n: u64, delta: u64",
            if (r.array) "p.s[0] += p.s[1]; return p.s[0];" else "p.n += p.delta; return p.n;",
        });
        const field = if (r.nested) "r.p" else "p";
        try w.print("const State = struct {{ pad: u64 = 77, {s}p: ?P = {s}{s} }};\n", .{
            if (r.nested) "r: struct { " else "", if (r.ready) ready else "null", if (r.nested) " } = .{}" else "",
        });
        if (r.separate) try w.writeAll("fn call(p: *P) u64 { return p.next(); }\n");
        try w.print("fn step(vm: *State) u64 {{\n    if (vm.{0s} == null) vm.{0s} = {1s};\n", .{ field, init });
        if (r.capture) {
            try w.print("    if (vm.{s}) |*p| return {s};\n    return 0;\n", .{ field, if (r.separate) "call(p)" else "p.next()" });
        } else if (r.separate) {
            try w.print("    return call(&vm.{s}.?);\n", .{field});
        } else try w.print("    return vm.{s}.?.next();\n", .{field});
        try w.writeAll("}\npub fn main() u8 {\n    var vm: State = .{};\n");
        try w.print("    if (step(&vm) != {d}) return 1;\n", .{@as(u8, if (r.ready) 9 else 15)});
        if (r.reset) try w.print("    vm.{s} = null;\n", .{field});
        const second: u8 = if (r.reset) 15 else if (r.ready) 12 else 29;
        const third: u8 = if (r.reset) 29 else if (r.ready) 15 else 43;
        try w.print("    if (step(&vm) != {d}) return 2;\n    if (step(&vm) != {d}) return 3;\n", .{ second, third });
        try w.writeAll("    if (vm.pad != 77) return 4;\n    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// A const union pointer can live in a local, a field, a var or a const. It
// must outlast the frame that set it, and a twin union with the same members
// in another order must keep its own tags.
const Stored = packed struct(u7) {
    storage: enum(u2) { local, field, global, constant },
    literal: enum(u2) { tag, payload, declared, named },
    changed: bool,
    aliased: bool,
    optional: bool,

    fn render(r: Stored, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ptr = if (r.optional) "?*const Kind" else "*const Kind";
        const Value = struct { text: []const u8, expected: u8 };
        const values = [_]Value{
            .{ .text = "&.c", .expected = 43 },
            .{ .text = "&.{ .num = 9 }", .expected = 9 },
            .{ .text = "&.eight", .expected = 8 },
            .{ .text = "&named", .expected = 17 },
        };
        const literal: usize = @backingInt(r.literal);
        const first: Value = if (r.aliased) .{ .text = "&cell", .expected = 5 } else values[literal];
        const next = values[(literal + 1) % values.len];
        try w.writeAll("const Kind = union(enum) {\n    num: u32,\n    c,\n    const eight: @This() = .{ .num = 8 };\n};\n");
        try w.writeAll("const Twin = union(enum) {\n    c,\n    num: u32,\n    const eight: @This() = .{ .num = 80 };\n};\n");
        if (r.literal == .named or std.mem.eql(u8, next.text, "&named")) try w.writeAll("const named: Kind = .{ .num = 17 };\n");
        if (r.aliased) try w.writeAll("var cell: Kind = .c;\n");
        try w.print("fn read(k: {s}) u8 {{\n    return switch ({s}) {{ .num => |n| @intCast(n), .c => 43 }};\n}}\n", .{ ptr, if (r.optional) "(k orelse return 0).*" else "k.*" });
        try w.writeAll("fn readTwin(t: *const Twin) u8 {\n    return switch (t.*) { .num => |n| @intCast(n), .c => 50 };\n}\n");
        // Reuse the stack that a dangling pointer would name.
        try w.writeAll("fn noise(n: u32) u32 {\n    var k: [8]u32 = @splat(n);\n    _ = &k;\n    return if (n == 0) 0 else noise(n - 1) + k[n % 8];\n}\n");
        const twin = switch (r.literal) {
            .tag, .named => "&.c",
            .payload => "&.{ .num = 90 }",
            .declared => "&.eight",
        };
        const name = if (r.storage == .field) "h.k" else "saved";
        const twin_name = if (r.storage == .field) "h.t" else "twin";
        switch (r.storage) {
            .local => {},
            .field => try w.print("const Holder = struct {{ k: {s}, t: *const Twin }};\n", .{ptr}),
            .global, .constant => try w.print("{0s} saved: {1s} = {2s};\n{0s} twin: *const Twin = {3s};\n", .{ if (r.storage == .global) "var" else "const", ptr, first.text, twin }),
        }
        if (r.changed) {
            if (r.storage == .constant) try w.print("const later: {s} = {s};\n", .{ ptr, next.text });
            if (r.storage == .global) try w.print("fn change() void {{\n    saved = {s};\n}}\n", .{next.text}) else try w.print("fn change() {s} {{\n    return {s};\n}}\n", .{ ptr, if (r.storage == .constant) "later" else next.text });
        }
        if (r.storage == .field) try w.print("fn make() Holder {{\n    return .{{ .k = {s}, .t = {s} }};\n}}\n", .{ first.text, twin });
        try w.writeAll("pub fn main() u8 {\n");
        switch (r.storage) {
            .local => try w.print("    var saved: {s} = {s};\n    const twin: *const Twin = {s};\n    _ = &saved;\n", .{ ptr, first.text, twin }),
            .field => try w.writeAll("    var h = make();\n    _ = &h;\n"),
            .global, .constant => {},
        }
        try w.writeAll("    if (noise(3) != 6) return 1;\n");
        if (r.aliased) try w.print("    if (read({s}) != 43) return 2;\n    cell = .{{ .num = 5 }};\n", .{name});
        try w.print("    const before = {0s};\n    if (read({0s}) != {1d}) return 3;\n", .{ name, first.expected });
        if (r.changed) {
            const last = if (r.storage == .constant) "change()" else name;
            if (r.storage == .global) try w.writeAll("    change();\n") else if (r.storage != .constant) try w.print("    {s} = change();\n", .{name});
            try w.print("    if (noise(3) != 6) return 4;\n    if (read({0s}) != {1d}) return 5;\n    if (before == {0s}) return 6;\n", .{ last, next.expected });
        } else try w.print("    if (before != {s}) return 6;\n", .{name});
        try w.print("    if (read(before) != {d}) return 7;\n", .{first.expected});
        const twin_value: u8 = switch (r.literal) {
            .tag, .named => 50,
            .payload => 90,
            .declared => 80,
        };
        try w.print("    if (readTwin({s}) != {d}) return 8;\n    return 42;\n}}\n", .{ twin_name, twin_value });
        return single(a, &source, 42);
    }
};

const Overridden = packed struct(u5) {
    storage: enum(u2) { local, constant, global, nested },
    literal: enum(u2) { tag, payload, declared, named },
    supplied: bool,

    fn render(r: Overridden, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const default: []const u8, const value: u8 = switch (r.literal) {
            .tag => .{ "&.c", 43 },
            .payload => .{ "&.{ .num = 4 }", 4 },
            .declared => .{ "&.eight", 8 },
            .named => .{ "&named", 17 },
        };
        const init = if (r.supplied) ".{ .k = &.{ .num = 9 } }" else ".{ .n = 1 }";
        try w.writeAll("const Kind = union(enum) {\n    num: u8,\n    c,\n    const eight: @This() = .{ .num = 8 };\n};\n");
        if (r.literal == .named) try w.writeAll("const named: Kind = .{ .num = 17 };\n");
        try w.print("const Holder = struct {{ k: *const Kind = {s}, n: u8 = 1 }};\n", .{default});
        try w.writeAll("fn read(k: *const Kind) u8 {\n    return switch (k.*) { .num => |n| n, .c => 43 };\n}\n");
        switch (r.storage) {
            .local => {},
            .constant => try w.print("const h: Holder = {s};\n", .{init}),
            .global => try w.print("var h: Holder = {s};\n", .{init}),
            .nested => try w.print("const Outer = struct {{ h: Holder, m: u8 }};\nvar outer: Outer = .{{ .h = {s}, .m = 3 }};\n", .{init}),
        }
        try w.writeAll("pub fn main() u8 {\n");
        switch (r.storage) {
            .local => try w.print("    var h: Holder = {s};\n    _ = &h;\n    const p = &h;\n", .{init}),
            .constant, .global => try w.writeAll("    const p = &h;\n"),
            .nested => try w.writeAll("    if (outer.m != 3) return 1;\n    const p = &outer.h;\n"),
        }
        try w.print("    if (p.n != 1) return 2;\n    return if (read(p.k) == {d}) 42 else 3;\n}}\n", .{if (r.supplied) 9 else value});
        return single(a, &source, 42);
    }
};

// A noinline body returns `anyerror`, so its caller learns each error's
// identity from the call. Two saved results must keep separate identities.
const Opened = packed struct(u7) {
    payload: enum(u2) { byte, none, word, record },
    inlined: bool,
    declared: bool,
    saved: bool,
    forwarded: bool,
    switched: bool,

    fn render(r: Opened, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty, const value, const code = switch (r.payload) {
            .byte => .{ "u8", "7", "x" },
            .none => .{ "void", "{}", "@as(u8, if (@TypeOf(x) == void) 7 else 8)" },
            .word => .{ "u64", "1 << 40", "@as(u8, if (x == 1 << 40) 7 else 8)" },
            .record => .{ "P", ".{ .a = 3, .b = 4 }", "@as(u8, @intCast(x.a + x.b))" },
        };
        try w.writeAll("const P = struct { a: u8, b: u64 };\nfn Result(comptime T: type) type {\n    return anyerror!T;\n}\n");
        if (r.forwarded) try w.print("fn source(k: u32) anyerror!{s} {{\n    if (k > 9) return error.Big;\n    if (k > 7) return error.Mid;\n    return {s};\n}}\n", .{ ty, value });
        try w.print("{s}fn call(comptime T: type, k: u32) {s} {{\n", .{ if (r.inlined) "" else "noinline ", if (r.declared) "anyerror!T" else "Result(T)" });
        if (r.forwarded) try w.writeAll("    return source(k);\n}\n") else try w.print("    if (k > 9) return error.Big;\n    if (k > 7) return error.Mid;\n    return {s};\n}}\n", .{value});
        if (r.switched) try w.writeAll("fn rank(e: anyerror) u8 {\n    return switch (e) {\n        error.Big => 1,\n        error.Mid => 2,\n        else => 3,\n    };\n}\n");
        try w.writeAll("fn code(a: u32, b: u32) u8 {\n");
        if (r.saved) try w.print("    const first = call({0s}, a);\n    const second = call({0s}, b);\n", .{ty});
        for ([_][]const u8{ "second", "first" }, [_][]const u8{ "b", "a" }, [_][]const u8{ "low", "high" }) |saved, arg, out| {
            const operand = if (r.saved) saved else try a.print("call({s}, {s})", .{ ty, arg });
            const failed = if (r.switched) "rank(e)" else "if (e == error.Big) 1 else if (e == error.Mid) 2 else 3";
            try w.print("    const {s}: u8 = if ({s}) |x| {s} else |e| {s};\n", .{ out, operand, code, failed });
        }
        try w.writeAll(
            \\    return high * 10 + low;
            \\}
            \\pub fn main() u8 {
            \\    if (code(10, 1) != 17) return 1;
            \\    if (code(1, 8) != 72) return 2;
            \\    if (code(8, 10) != 21) return 3;
            \\    if (code(2, 3) != 77) return 4;
            \\    return 42;
            \\}
            \\
        );
        return single(a, &source, 42);
    }
};

// A fallback can leave a label directly, writing the record into the same
// result location as the normal exit. Record call and cleanup order too.
const Fallback = packed struct(u6) {
    fallible: bool,
    call: bool,
    typed: bool,
    cleanup: bool,
    block: bool,
    loop: bool,

    fn render(r: Fallback, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("const Pair = struct { a: u32, b: u32 };\nvar trace: u32 = 0;\n");
        if (r.call) try w.writeAll("fn mark() u32 { trace = trace * 10 + 7; return 7; }\n");
        try w.print("fn find(n: u32) {s}u32 {{ return if (n == 2) {s} else n + 4; }}\n", .{
            if (r.fallible) "error{Missing}!" else "?", if (r.fallible) "error.Missing" else "null",
        });
        if (r.loop) {
            try w.writeAll("pub fn main() u8 {\n    var sum: u32 = 0;\n    var n: u32 = 1;\n    while (n <= 3) : (n += 1) {\n");
        } else try w.writeAll("fn read(n: u32) u32 {\n");
        try w.writeAll("    const v: Pair = done: {\n");
        if (r.cleanup) try w.writeAll("        defer trace = trace * 10 + n;\n");
        try w.print("        const y = find(n) {s} {s}break :done {s}{{ .a = {s}, .b = n + 10 }}{s};\n", .{
            if (r.fallible) "catch" else "orelse", if (r.block) "{ " else "", if (r.typed) "Pair" else ".", if (r.call) "mark()" else "7", if (r.block) "; }" else "",
        });
        try w.writeAll("        break :done .{ .a = y, .b = 4 };\n    };\n");
        if (r.loop) {
            try w.writeAll("        sum += v.a * 10 + v.b;\n    }\n    if (sum != 210) return 1;\n");
        } else try w.writeAll("    return v.a * 10 + v.b;\n}\npub fn main() u8 {\n    if (read(1) != 54 or read(2) != 82 or read(3) != 74) return 1;\n");
        const trace: u32 = if (r.cleanup) (if (r.call) 1723 else 123) else if (r.call) 7 else 0;
        try w.print("    return if (trace == {d}) 42 else 2;\n}}\n", .{trace});
        return single(a, &source, 42);
    }
};

// A prong can write an outer variable before supplying the switch's value.
// Every exit must carry that write to the rest of the loop. The model
// below follows the source without knowing how a compiler joins them.
const Carried = packed struct(u7) {
    captured: bool,
    guarded: bool,
    early: bool,
    fallible: bool,
    search: bool,
    transfer: bool,
    bound: bool,

    const failing = 2;
    const sought = 5;

    fn render(r: Carried, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.captured) "const Op = union(enum) { skip, add: u32, stop };\n" else "const Op = enum { skip, add, stop };\n");
        if (r.fallible) try w.print("fn check(n: u32) !u32 {{ return if (n == {d}) error.Bad else n; }}\n", .{failing});
        try w.print("fn run(ops: []const Op{s}) u32 {{\n    var hits: u32 = 0;\n    var sum: u32 = 0;\n    for (ops, 0..) |op, i| {{\n", .{if (r.search) ", seen: []const u32" else ""});
        try w.writeAll(if (r.bound) "        const hit = " else "        if (");
        try w.writeAll("switch (op) {\n            .skip => i > 3,\n");
        try w.writeAll(if (r.captured) "            .add => |n| arm: {\n" else "            .add => arm: {\n                const n: u32 = @intCast(i);\n");
        if (r.early) try w.writeAll("                if (n == 1) break :arm true;\n");
        if (r.fallible) try w.writeAll("                const m = check(n) catch break :arm false;\n");
        const n = if (r.fallible) "m" else "n";
        try w.print("                {s}sum += {s};\n", .{ if (r.guarded) "if (n > 2) " else "", n });
        if (r.search) try w.writeAll(
            \\                for (seen) |x| {
            \\                    sum += 2;
            \\                    if (x == n) break :arm true;
            \\                }
            \\
        );
        try w.print("                break :arm {s} == 3;\n            }},\n", .{n});
        try w.writeAll(if (r.transfer) "            .stop => {\n                sum += 10;\n                continue;\n            },\n" else "            .stop => false,\n");
        try w.writeAll(if (r.bound) "        };\n        if (hit) hits += 1;\n" else "        }) hits += 1;\n");
        try w.writeAll("        sum += 1;\n    }\n    return sum * 5 + hits;\n}\npub fn main() u8 {\n    const ops = [_]Op{ .skip, ");
        for (1..4) |i| if (r.captured) try w.print(".{{ .add = {d} }}, ", .{i}) else try w.writeAll(".add, ");
        try w.writeAll(".stop, ");
        try w.writeAll(if (r.captured) ".{ .add = 5 }" else ".add");
        try w.print(", .skip }};\n    return @intCast(run(&ops{s}));\n}}\n", .{if (r.search) try a.print(", &.{{ 9, {d}, 9 }}", .{sought}) else ""});
        return single(a, &source, r.model());
    }

    fn model(r: Carried) u8 {
        var hits: u8 = 0;
        var sum: u8 = 0;
        for (0..7) |i| {
            if (i == 4 and r.transfer) {
                sum += 10;
                continue;
            }
            sum += 1;
            if (i == 6) hits += 1;
            if (i == 0 or i == 4 or i == 6) continue;
            if (i == 1 and r.early) {
                hits += 1;
                continue;
            }
            if (i == failing and r.fallible) continue;
            if (i > 2 or !r.guarded) sum += @intCast(i);
            if (r.search) sum += if (i == sought) 4 else 6;
            if (i == 3 or (i == sought and r.search)) hits += 1;
        }
        return sum * 5 + hits;
    }
};

// A loop's test writes a variable in an arm of an if or in a catch. The
// next test, the body and every way out of the loop must read that write,
// including the write of the test that ends the loop.
const Tested = packed struct(u5) {
    caught: bool,
    wide: bool,
    shape: enum(u3) { plain, returns, breaks, continues, falls, yields, nested, inside },

    fn render(r: Tested, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty = if (r.wide) "u64" else "u32";
        if (r.caught) try w.print("fn read(n: {s}) error{{Bad}}!bool {{ return if (n % 3 == 1) error.Bad else n < 6; }}\n", .{ty});
        try w.print("fn run(n: {0s}) {0s} {{\n    var k: {0s} = n * 3 + 1;\n    var i: {0s} = 0;\n    ", .{ty});
        const write = "blk: { k += 4; break :blk k < 8; }";
        const loop = if (r.caught) "while (read(i + n) catch " ++ write ++ ")" else "while (if ((i + n) % 3 == 1) " ++ write ++ " else i + n < 6)";
        switch (r.shape) {
            .plain => try w.print("{s} i += 1;", .{loop}),
            .returns => try w.print("{s} {{ i += 1; if (i == 3) return k + i; }}", .{loop}),
            .breaks => try w.print("{s} {{ i += 1; if (i == 3) break; k += 1; }}", .{loop}),
            .continues => try w.print("{s} : (i += 1) {{ if (i % 2 == 1) continue; if (i == 4) break; k += 1; }}", .{loop}),
            .falls => try w.print("{s} {{ i += 1; if (i == 3) break; }} else k += 7;", .{loop}),
            .yields => try w.print("const found = {s} {{ i += 1; if (i == 3) break k; }} else k + 7;\n    i += found;", .{loop}),
            .nested => try w.print("while (i < 6) : (i += 2) {{ {s} {{ i += 1; if (i == 4) break; }} k = k / 2; }}", .{loop}),
            .inside => try w.print("if (n != 1) {{ {s} i += 1; }} else k += 3;", .{loop}),
        }
        try w.writeAll("\n    return i * 3 + k;\n}\npub fn main() u8 { return @intCast(run(0) + run(1) + run(2)); }\n");
        return single(a, &source, r.model(0) + r.model(1) + r.model(2));
    }

    fn model(r: Tested, n: u8) u8 {
        var k = n * 3 + 1;
        var i: u8 = 0;
        if (r.shape == .inside and n == 1) return k + 3;
        while (r.shape != .nested or i < 6) {
            const broke = while (true) {
                const holds = if ((i + n) % 3 == 1) blk: {
                    k += 4;
                    break :blk k < 8;
                } else i + n < 6;
                if (!holds) break false;
                if (r.shape == .continues) {
                    if (i == 4) break true;
                    k += 1 - i % 2;
                }
                i += 1;
                if (r.shape == .nested and i == 4) break true;
                if (i != 3) {
                    if (r.shape == .breaks) k += 1;
                } else switch (r.shape) {
                    .returns => return k + 3,
                    .breaks, .falls, .yields => break true,
                    else => {},
                }
            };
            switch (r.shape) {
                .falls => if (!broke) {
                    k += 7;
                },
                .yields => i += if (broke) k else k + 7,
                .nested => {
                    k /= 2;
                    i += 2;
                    continue;
                },
                else => {},
            }
            break;
        }
        return i * 3 + k;
    }
};

// The right operand of `and` or `or` can be the return itself, so only the
// edge that skips it has a value. A successful return must still leave the
// function, run its cleanups and keep the writes made before it.
const Operand = packed struct(u9) {
    either: bool,
    expanded: bool,
    cleanup: bool,
    result: enum(u3) { plain, wide, optional, nothing, explicit, inferred, explicit_void, inferred_void },
    place: enum(u3) { discarded, condition, negated, nested, argument, prong, body, loop },

    fn render(r: Operand, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty = switch (r.result) {
            .plain => "u32",
            .wide => "u64",
            .optional => "?u32",
            .nothing => "void",
            .explicit => "error{ Low, High }!u32",
            .inferred => "!u32",
            .explicit_void => "error{ Low, High }!void",
            .inferred_void => "!void",
        };
        const value = switch (r.result) {
            .nothing, .explicit_void, .inferred_void => "",
            .wide => " @as(u64, k) << 32",
            else => " k",
        };
        const failure = switch (r.result) {
            .plain, .wide => " 9",
            .optional => " null",
            .nothing => "",
            else => " error.High",
        };
        try w.writeAll("var log: u32 = 0;\n");
        if (r.place == .argument) try w.writeAll("fn pick(x: bool) u32 { return if (x) 5 else 7; }\n");
        try w.print("{s}fn run(n: u32) {s} {{\n    var k: u32 = n + 1;\n    defer log += k;\n", .{ if (r.expanded) "inline " else "", ty });
        if (r.cleanup) try w.writeAll(if (r.fallible()) "    errdefer log += 3;\n" else "    defer log *= 2;\n");
        if (r.fallible()) try w.writeAll("    if (n == 4) return error.Low;\n");
        const op = if (r.either) "or" else "and";
        const test_op = if (r.either) "!=" else "==";
        const looped = r.place == .body or r.place == .loop;
        const first = try a.print("{s} {s} 2 {s} return{s}", .{ if (looped) "n * i" else "n", test_op, op, value });
        const second = try a.print("{s} {s} {s} {s} return{s}", .{ if (looped) "n * i" else "n", test_op, if (looped) "6" else "3", op, failure });
        const other = if (r.either) "and" else "or";
        switch (r.place) {
            .discarded => try w.print("    _ = {s};\n    k += 5;\n    _ = {s};\n", .{ first, second }),
            .condition => try w.print("    if ({s}) k += 5 else k += 7;\n    if ({s}) k += 1;\n", .{ first, second }),
            .negated => try w.print("    if (!({s})) k += 5;\n    const t = !({s});\n    if (t) k += 1;\n", .{ first, second }),
            .nested => try w.print("    const t = n {s} 1 {s} (({s}) {s} ({s}));\n    if (t) k += 5 else k += 7;\n", .{ if (r.either) "<=" else ">", op, first, other, second }),
            .argument => try w.print("    k += pick({s});\n    k += pick({s});\n", .{ first, second }),
            .prong => try w.print("    switch (n) {{\n        0 => k += 5,\n        2 => if ({s}) {{ k += 1; }},\n        else => {{ k += 2; _ = {s}; }},\n    }}\n", .{ first, second }),
            .body => try w.print("    var i: u32 = 0;\n    while (i < 3) : (i += 1) {{\n        if ({s}) k += 2;\n        _ = {s};\n        k += 1;\n    }}\n", .{ first, second }),
            .loop => try w.print("    var i: u32 = 0;\n    while (i < 3 and {s}(({s}) {s} ({s}))) : (i += 1) k += 2;\n", .{ if (r.either) "" else "!", first, other, second }),
        }
        const call = switch (r.result) {
            .plain => "run(n)",
            .wide => "@intCast(run(n) >> 32)",
            .optional => "run(n) orelse 2",
            .nothing => "{ run(n); return 1; }",
            .explicit, .inferred => "if (run(n)) |v| v else |e| if (e == error.Low) 3 else 4",
            .explicit_void, .inferred_void => "if (run(n)) |_| 1 else |e| if (e == error.Low) 3 else 4",
        };
        try w.print("    k += 1;\n    return{s};\n}}\nfn one(n: u32) u32 {s}\n", .{ value, if (r.result == .nothing) call else try a.print("{{ return {s}; }}", .{call}) });
        try w.writeAll("pub fn main() u8 {\n    var sum: u32 = 0;\n    var n: u32 = 0;\n    while (n < 5) : (n += 1) sum = sum * 3 + one(n);\n    return @intCast((sum + log) % 251);\n}\n");
        return single(a, &source, r.model());
    }

    fn fallible(r: Operand) bool {
        return switch (r.result) {
            .explicit, .inferred, .explicit_void, .inferred_void => true,
            else => false,
        };
    }

    const Exit = enum { value, failure, low };

    fn model(r: Operand) u8 {
        var sum: u32 = 0;
        var log: u32 = 0;
        for (0..5) |n| {
            var k: u32 = @intCast(n + 1);
            const exit: Exit = if (r.fallible() and n == 4) .low else r.walk(@intCast(n), &k);
            if (r.cleanup) {
                if (!r.fallible()) log *= 2 else if (exit != .value) log += 3;
            }
            log += k;
            sum = sum * 3 + switch (r.result) {
                .nothing => 1,
                .plain => if (exit == .failure) 9 else k,
                .wide => if (exit == .failure) 0 else k,
                .optional => if (exit == .failure) 2 else k,
                .explicit, .inferred => switch (exit) {
                    .value => k,
                    .low => 3,
                    .failure => @as(u32, 4),
                },
                .explicit_void, .inferred_void => switch (exit) {
                    .value => 1,
                    .low => 3,
                    .failure => @as(u32, 4),
                },
            };
        }
        return @intCast((sum + log) % 251);
    }

    fn walk(r: Operand, n: u32, k: *u32) Exit {
        const skipped: u32 = if (r.either) 1 else 0;
        switch (r.place) {
            .discarded => {
                if (n == 2) return .value;
                k.* += 5;
            },
            .condition => {
                if (n == 2) return .value;
                k.* += 7 - 2 * skipped;
                if (n == 3) return .failure;
                k.* += skipped;
            },
            .negated => {
                if (n == 2) return .value;
                k.* += 5 - 5 * skipped;
                if (n == 3) return .failure;
                k.* += 1 - skipped;
            },
            .nested => {
                if (n == 2) return .value;
                if (n == 3) return .failure;
                k.* += 7 - 2 * skipped;
            },
            .argument => {
                if (n == 2) return .value;
                k.* += 7 - 2 * skipped;
                if (n == 3) return .failure;
                k.* += 7 - 2 * skipped;
            },
            .prong => {
                if (n == 2) return .value;
                k.* += if (n == 0) 5 else 2;
            },
            .body, .loop => for (0..3) |i| {
                if (n * i == 2) return .value;
                if (r.place == .loop) {
                    if (n * i == 6) return .failure;
                    k.* += 2;
                    continue;
                }
                k.* += 2 * skipped;
                if (n * i == 6) return .failure;
                k.* += 1;
            },
        }
        if (n == 3 and r.place != .body and r.place != .loop) return .failure;
        k.* += 1;
        return .value;
    }
};

// A switch in a condition can leave the loop around it, while its other
// prongs write variables that the rest of that loop reads. Running the same
// source at comptime must not change which writes each exit carries.
const Leaving = packed struct(u7) {
    place: enum(u2) { alone, right_of_and, right_of_or, repeated },
    exit: enum(u2) { returns, leaves, advances, leaves_outer },
    stores: bool,
    captured: bool,
    evaluated: bool,

    const most = 4;
    const Op = union(enum) { skip, add: u8, stop };
    const ops = [_]Op{ .{ .add = 2 }, .skip, .{ .add = 1 }, .stop, .{ .add = 4 } };

    fn render(r: Leaving, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.captured) "const Op = union(enum) { skip, add: u32, stop };\n" else "const Op = enum { skip, add, stop };\n");
        try w.print("fn run(ops: []const Op) u32 {{\n    var hits: u32 = 0;\n    var sum: u32 = 0;\n    {s}for (0..2) |round| {{\n        {s}for (ops, 0..) |op, i| {{\n            ", .{
            if (r.exit == .leaves_outer) "rounds: " else "",
            if (r.exit == .leaves or r.exit == .advances) "each: " else "",
        });
        try w.writeAll(switch (r.place) {
            .alone => "if (",
            .right_of_and => "if (i > 0 and ",
            .right_of_or => "if (i == 2 or ",
            .repeated => std.fmt.comptimePrint("while (hits < {d} and ", .{most}),
        });
        try w.writeAll("switch (op) {\n                .skip => i == 9,\n                .add => ");
        try w.writeAll(if (r.captured) "|n| arm: {\n" else "arm: {\n                    const n: u32 = @intCast(i);\n");
        try w.print("                    sum += n;\n                    break :arm sum % 2 == 0;\n                }},\n                .stop => {{\n{s}                    {s};\n                }},\n            }}) hits += 1;\n", .{
            if (r.stores) "                    sum += 5;\n" else "",
            switch (r.exit) {
                .returns => "return 90 + sum",
                .leaves => "break :each",
                .advances => "continue :each",
                .leaves_outer => "break :rounds",
            },
        });
        try w.writeAll("            sum += 1;\n        }\n        hits += @intCast(round + 1);\n        sum += 10;\n    }\n    return sum * 2 + hits;\n}\npub fn main() u8 {\n");
        try w.print("    return @intCast({s}run(&.{{ ", .{if (r.evaluated) "comptime " else ""});
        for (ops) |op| if (r.captured and op == .add) try w.print(".{{ .add = {d} }}, ", .{op.add}) else try w.print(".{t}, ", .{op});
        try w.writeAll("}));\n}\n");
        return single(a, &source, r.model());
    }

    fn model(r: Leaving) u8 {
        var hits: u8 = 0;
        var sum: u8 = 0;
        rounds: for (0..2) |round| {
            each: for (ops, 0..) |op, i| {
                const tested = switch (r.place) {
                    .alone => true,
                    .right_of_and => i > 0,
                    .right_of_or => i != 2,
                    .repeated => hits < most,
                };
                if (tested and op == .stop) {
                    if (r.stores) sum += 5;
                    switch (r.exit) {
                        .returns => return 90 + sum,
                        .leaves => break :each,
                        .advances => continue :each,
                        .leaves_outer => break :rounds,
                    }
                }
                const n: u8 = if (op != .add) 1 else if (r.captured) op.add else @intCast(i);
                if (r.place == .right_of_or and i == 2) hits += 1;
                if (tested and op == .add) while (r.place != .repeated or hits < most) {
                    sum += n;
                    if (sum % 2 != 0) break;
                    hits += 1;
                    if (r.place != .repeated) break;
                };
                sum += 1;
            }
            hits += @intCast(round + 1);
            sum += 10;
        }
        return sum * 2 + hits;
    }
};

// Revo starts with a buffer of unused operations and moves the middle
// operation before writing two markers. Both edges must keep the fill.
const Splat = packed struct(u6) {
    payload: bool,
    typed: bool,
    call: bool,
    wide: bool,
    dynamic: bool,
    slice: bool,

    fn render(r: Splat, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const Op = union(enum) {{ left, unused, right, char: {s} }};\n", .{if (r.wide) "u32" else "u8"});
        const item = if (r.payload) (if (r.typed) "Op{ .char = 17 }" else ".{ .char = 17 }") else if (r.typed) "Op.unused" else ".unused";
        if (r.call) try w.print("var calls: u8 = 0;\nfn seed() Op {{ calls += 1; return {s}; }}\n", .{item});
        const move = "    ops[i + 1] = ops[i];\n    ops[i] = .left;\n    ops[i + 2] = .right;\n";
        if (r.slice) try w.print("fn wrap(ops: []Op, i: usize) void {{\n{s}}}\n", .{move});
        try w.print("pub fn main() u8 {{\n    var ops: [5]Op = @splat({s});\n    ops[1] = .{{ .char = 9 }};\n", .{if (r.call) "seed()" else item});
        try w.writeAll(if (r.dynamic) "    var i: usize = 1;\n    _ = &i;\n" else "    const i: usize = 1;\n");
        try w.writeAll(if (r.slice) "    wrap(&ops, i);\n" else move);
        if (r.call) try w.writeAll("    if (calls != 1) return 1;\n");
        try w.writeAll(if (r.payload) "    if (ops[0] != .char or ops[0].char != 17 or ops[4] != .char or ops[4].char != 17) return 2;\n" else "    if (ops[0] != .unused or ops[4] != .unused) return 2;\n");
        try w.writeAll("    if (ops[1] != .left or ops[3] != .right) return 3;\n    if (ops[2] != .char or ops[2].char != 9) return 4;\n    return 43;\n}\n");
        return single(a, &source, 43);
    }
};

// std.testing.Smith asks the same generic function for a different result
// type. The tag's backing integer must survive the second specialization.
const RecursiveTag = packed struct(u9) {
    tag: enum(u2) { inferred, narrow, byte, word },
    wide: bool,
    separate: bool,
    literal: bool,
    assigned: bool,
    sole: bool,
    named: bool,
    signed: bool,

    fn render(r: RecursiveTag, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const int = if (r.wide) "u64" else "u8";
        const tag, const number: i64 = if (r.signed) switch (r.tag) {
            .inferred => .{ "enum(i32)", -65539 },
            .narrow => .{ "enum(i4)", -7 },
            .byte => .{ "enum(i8)", -117 },
            .word => .{ "enum(i16)", -513 },
        } else switch (r.tag) {
            .inferred => .{ if (r.assigned) "enum(u32)" else "enum", 65539 },
            .narrow => .{ "enum(u2)", 3 },
            .byte => .{ "enum(u8)", 219 },
            .word => .{ "enum(u16)", 513 },
        };
        const init = if (r.literal) "T{ .b = n }" else "@unionInit(T, \"b\", n)";
        const value = if (r.assigned) try a.print(" = {d}", .{number}) else "";
        if (r.named) try w.print("const Tag = {s} {{ {s}b{s} }};\n", .{ tag, if (r.sole) "" else "a, ", value });
        try w.print("const U = union({s}) {{ ", .{if (r.named) "Tag" else tag});
        if (!r.sole) try w.print("a: {s}, ", .{int});
        try w.print("b: {s}{s} }};\n", .{ int, if (r.named) "" else value });
        if (r.separate) try w.print("fn make(T: type, n: {s}) T {{ return {s}; }}\n", .{ int, init });
        try w.print("fn value(T: type, n: {0s}) T {{\n    if (T == {0s}) {{\n        const v = {1s}(U, n);\n", .{ int, if (r.separate) "make" else "value" });
        try w.print("        if (@intFromEnum(v) != {d}) return 0;\n        return v.b;\n    }}\n    return {s};\n}}\n", .{ if (r.assigned) number else @intFromBool(!r.sole), init });
        try w.print("pub fn main() u8 {{ return if (value({s}, 37) == 37) 42 else 1; }}\n", .{int});
        return single(a, &source, 42);
    }
};

// Both Ziggy and SuperHTML wrap another module's message factory. Forwarding
// the type must preserve its methods and the original specialization.
const ForwardedUnion = packed struct(u5) {
    imported: bool,
    pair: bool,
    nested: bool,
    alias: bool,
    compare: bool,

    fn render(r: ForwardedUnion, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("pub fn Message(comptime A: type{s}) type {{\n    return union(enum) {{\n", .{if (r.pair) ", comptime B: type" else ""});
        if (r.nested) {
            try w.writeAll("        first: First, second: Second,\n        pub const First = struct { params: A };\n");
            try w.print("        pub const Second = struct {{ params: {s} }};\n", .{if (r.pair) "B" else "u8"});
        } else try w.print("        first: A, second: {s},\n", .{if (r.pair) "B" else "u8"});
        try w.writeAll("        pub fn code() u8 { return 42; }\n    };\n}\n");
        const files = try a.alloc(File, if (r.imported) 2 else 1);
        if (r.imported) {
            files[1] = .{ .path = "msg.zig", .bytes = try source.toOwnedSliceSentinel(0) };
            try w.writeAll("const msg = @import(\"msg.zig\");\n");
        }
        const factory = if (r.imported) "msg.Message" else "Message";
        const second = if (r.pair) ", u8" else "";
        try w.writeAll("fn Pick(comptime T: type) type {\n");
        try w.print("    {s}{s}(T{s});\n", .{ if (r.alias) "const U = " else "return ", factory, second });
        if (r.alias) try w.writeAll("    return U;\n");
        try w.writeAll("}\npub fn main() u8 {\n    const M = Pick(u32);\n");
        if (r.compare) try w.print("    if (M != {s}(u32{s})) return 1;\n    if (M == Pick(u16)) return 2;\n", .{ factory, second });
        try w.writeAll("    return M.code();\n}\n");
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        return .{ .files = files, .expected = 42 };
    }
};

// Like std.fs.path's iterator: the call is the result location of its
// argument. Resolving a branch's destination must not evaluate that call.
const TypeArgument = packed struct(u6) {
    selection: enum(u2) { labeled, conditional, dispatch, nested },
    second: bool,
    imported: bool,
    explicit: bool,
    enumeration: bool,

    fn render(r: TypeArgument, a: Allocator, _: Family) !Program {
        const factory = try a.printSentinel(
            \\{s}pub fn It({s}k: {s}) type {{
            \\    return struct {{
            \\        n: usize,
            \\        pub fn init() @This() {{ return .{{ .n = {s} }}; }}
            \\    }};
            \\}}
            \\
        , .{
            if (r.enumeration) "const K = enum(u8) { first = 3, other = 11 };\n" else "",
            if (r.explicit) "comptime " else "",
            if (r.enumeration) "K" else "u8",
            if (r.enumeration) "@intFromEnum(k)" else "k",
        }, 0);
        const first = if (r.enumeration) ".first" else "3";
        const other = if (r.enumeration) ".other" else "11";
        const arg = switch (r.selection) {
            .labeled => try a.print("blk: {{ break :blk {s}; }}", .{if (!r.enumeration) "n" else if (r.second) other else first}),
            .conditional => try a.print("if (n == 3) {s} else {s}", .{ first, other }),
            .dispatch => try a.print("switch (n) {{ 3 => {s}, else => {s} }}", .{ first, other }),
            .nested => try a.print("blk: {{ break :blk if (n == 3) {s} else {s}; }}", .{ first, other }),
        };
        const n: u8 = if (r.second) 11 else 3;
        var source: Io.Writer.Allocating = .init(a);
        try source.writer.writeAll(if (r.imported) "const api = @import(\"it.zig\");\n" else factory);
        try source.writer.print(
            \\const n: u8 = {d};
            \\const I = {s}It({s});
            \\pub fn main() u8 {{ return @intCast(I.init().n); }}
            \\
        , .{ n, if (r.imported) "api." else "", arg });
        if (!r.imported) return single(a, &source, n);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "it.zig", .bytes = factory };
        return .{ .files = files, .expected = n };
    }
};

// Like a hash map entry: the container and a method's result resolve K in
// different scopes. Its address must still name the original field.
const EnumAddress = packed struct(u6) {
    wide: bool,
    open: bool,
    read_only: bool,
    compare: bool,
    imported: bool,
    plain: bool,

    fn render(r: EnumAddress, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const decl = try a.printSentinel("pub const E = enum({s}) {{ empty = 0, full = 42{s} }};\n", .{ if (r.wide) "u32" else "u8", if (r.open) ", _" else "" }, 0);
        try w.writeAll(if (r.imported) "const E = @import(\"types.zig\").E;\n" else decl);
        const qualifier = if (r.read_only) "const " else "";
        const args = .{ qualifier, if (r.read_only) "const" else "var" };
        if (r.plain) try w.print(
            \\const Entry = struct {{ p: *{0s}E }};
            \\const Map = struct {{ k: E }};
            \\pub fn main() u8 {{
            \\    {1s} m: Map = .{{ .k = .empty }};
            \\    const entry: Entry = .{{ .p = &m.k }};
            \\
        , args) else try w.print(
            \\fn Map(K: type) type {{
            \\    return struct {{
            \\        k: K,
            \\        const Entry = struct {{ p: *{0s}K }};
            \\        fn get(self: *{0s}@This()) Entry {{ return .{{ .p = &self.k }}; }}
            \\    }};
            \\}}
            \\pub fn main() u8 {{
            \\    {1s} m: Map(E) = .{{ .k = .empty }};
            \\    const entry = m.get();
            \\
        , args);
        if (r.compare) try w.writeAll("    if (entry.p != &m.k) return 1;\n");
        try w.writeAll("    if (entry.p.* != .empty) return 2;\n");
        if (r.read_only) try w.writeAll("    return 42;\n}\n") else try w.writeAll("    entry.p.* = .full;\n    return if (m.k == .full) 42 else 3;\n}\n");
        if (!r.imported) return single(a, &source, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "types.zig", .bytes = decl };
        return .{ .files = files, .expected = 42 };
    }
};

// std.zon.parse.fromSlice writes a generic result through a second call.
// A field can name an enclosing local type without specializing the record.
const ZonPointer = packed struct(u5) {
    inner: enum(u2) { byte, record, enumeration, optional },
    read_only: bool,
    forward: bool,
    fail: bool,

    fn render(r: ZonPointer, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const field = switch (r.inner) {
            .byte => "u8",
            .record => "struct { n: u8 }",
            .enumeration => "enum { a, b }",
            .optional => "?u16",
        };
        try w.writeAll(
            \\fn read(T: type, out: *T, fail: bool) error{Bad, Empty}!void {
            \\    if (fail) return error.Bad;
            \\    out.* = null;
            \\}
            \\fn make(T: type, fail: bool) error{Bad, Empty}!T {
            \\    var value: T = undefined;
            \\    try read(T, &value, fail);
            \\    return value;
            \\}
            \\
        );
        if (r.forward) try w.writeAll("fn parse(T: type, fail: bool) error{Bad, Empty}!T { return make(T, fail); }\n");
        try w.print("pub fn main() u8 {{\n    const Inner = {s};\n    const Outer = struct {{ v: Inner }};\n", .{field});
        try w.print("    const value = {s}(?*{s}Outer, {}) catch |err| return if (err == error.Bad) 17 else 2;\n", .{ if (r.forward) "parse" else "make", if (r.read_only) "const " else "", r.fail });
        try w.writeAll("    return if (value == null) 42 else 1;\n}\n");
        return single(a, &source, if (r.fail) 17 else 42);
    }
};

// One optional or pointer around a type with captures. Equality and a type
// switch must agree, wherever the type was declared and wrapped.
const WrappedInstance = packed struct(u6) {
    structure: bool,
    prong: bool,
    wrapper: enum(u2) { optional, pointer, const_pointer, optional_pointer },
    // `own` wraps in the declaring frame, `caller` in the frame it calls.
    // `made` wraps a factory's result, and `inside` wraps in the factory.
    place: enum(u2) { own, caller, made, inside },

    fn render(r: WrappedInstance, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const wrapper = switch (r.wrapper) {
            .optional => "?",
            .pointer => "*",
            .const_pointer => "*const ",
            .optional_pointer => "?*",
        };
        const other = if (r.wrapper == .pointer) "*const " else "*";
        const kind = if (r.structure) "struct" else "union(enum)";
        const left = if (r.place == .own or r.place == .inside) "" else wrapper;
        const right = if (r.place == .inside) "" else wrapper;
        const local = r.place == .own or r.place == .caller;
        if (local) {
            try w.print("fn read(comptime Outer: type, comptime T: type, comptime Next: type) u8 {{\n    const U = {0s} {{ a: T, b: bool }};\n    const V = {0s} {{ a: T, b: bool }};\n", .{kind});
            try w.print("    if (Outer == void) return read({s}U, Next, Next);\n", .{if (r.place == .own) wrapper else ""});
        } else {
            for ([_][]const u8{ "Make", "Other" }) |name|
                try w.print("fn {s}(comptime T: type) type {{ const U = {s} {{ a: T, b: bool }}; return {s}U; }}\n", .{ name, kind, if (r.place == .inside) wrapper else "" });
            try w.writeAll("fn read(comptime Outer: type, comptime U: type, comptime V: type) u8 {\n");
        }
        if (r.prong) {
            try w.print("    return switch ({s}Outer) {{ {s}V => 3, {1s}U => 1, ", .{ left, right });
            if (r.place != .inside) try w.print("{s}U => 4, ", .{other});
            try w.writeAll("else => 2 };\n}\n");
        } else {
            if (r.place != .inside) try w.print("    if ({s}Outer == {s}U) return 4;\n", .{ left, other });
            try w.print("    return if ({s}Outer == {s}V) 3 else if ({0s}Outer == {1s}U) 1 else 2;\n}}\n", .{ left, right });
        }
        try w.writeAll(if (local)
            \\pub fn main() u8 {
            \\    if (read(void, u8, u8) != 1) return 1;
            \\    if (read(void, u8, u16) != 2) return 2;
            \\    return 42;
            \\}
            \\
        else
            \\pub fn main() u8 {
            \\    if (read(Make(u8), Make(u8), Other(u8)) != 1) return 1;
            \\    if (read(Make(u8), Make(u16), Other(u8)) != 2) return 2;
            \\    if (read(Other(u8), Make(u8), Other(u8)) != 3) return 3;
            \\    return 42;
            \\}
            \\
        );
        return single(a, &source, 42);
    }
};

// `switch (Make(T))` with no name for the called type. Each switch must pick
// its prong by the arguments and the function that made the type.
const DirectInstance = packed struct(u6) {
    structure: bool,
    named: bool,
    wrapper: enum(u2) { plain, optional, pointer, optional_pointer },
    place: enum(u2) { function, generic, method, sibling },

    fn render(r: DirectInstance, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const wrapper = switch (r.wrapper) {
            .plain => "",
            .optional => "?",
            .pointer => "*",
            .optional_pointer => "?*",
        };
        const kind = if (r.structure) "struct" else "union(enum)";
        if (r.place == .sibling) try w.writeAll("const N = struct {\n");
        for ([_][]const u8{ "Make", "Other" }) |name|
            try w.print("fn {s}(comptime T: type) type {{ {s} {s} {{ a: T, b: bool }};{s} }}\n", .{ name, if (r.named) "const U =" else "return", kind, if (r.named) " return U;" else "" });
        const cases = [_]struct { []const u8, []const u8 }{ .{ "Make", "u8" }, .{ "Make", "u16" }, .{ "Other", "u8" }, .{ "Make", "i8" } };
        if (r.place == .method) try w.writeAll("fn Pick(comptime T: type) type { return struct {\n");
        const generic = r.place == .generic or r.place == .method;
        for (cases, 1..) |case, prong| {
            try w.print("fn pick{d}({s}) u8 {{\n    return switch ({s}{s}({s})) {{", .{ prong, if (r.place == .generic) "comptime T: type" else "", wrapper, case[0], if (generic) "T" else case[1] });
            for (cases[0..3], 1..) |label, n| try w.print(" {s}{s}({s}) => {d},", .{ wrapper, label[0], label[1], n });
            try w.writeAll(" else => 4 };\n}\n");
        }
        if (r.place == .method) try w.writeAll("}; }\n");
        if (r.place == .sibling) try w.writeAll("};\n");
        try w.writeAll("pub fn main() u8 {\n");
        for (cases, 1..) |case, prong| switch (r.place) {
            .function => try w.print("    if (pick{0d}() != {0d}) return {0d};\n", .{prong}),
            .generic => try w.print("    if (pick{0d}({1s}) != {0d}) return {0d};\n", .{ prong, case[1] }),
            .method => try w.print("    if (Pick({1s}).pick{0d}() != {0d}) return {0d};\n", .{ prong, case[1] }),
            .sibling => try w.print("    if (N.pick{0d}() != {0d}) return {0d};\n", .{prong}),
        };
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// A handler's prongs write locals before they choose a value. Those writes
// must reach the statement after an if and, when a loop's test fails, the
// statement after the loop. Each prong adds a different amount.
const Handler = packed struct(u5) {
    loop: bool,
    bind: bool,
    guard: bool,
    returns: bool,
    fallback: bool,

    fn render(r: Handler, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(
            \\fn read(n: u8) error{A,B,C}!bool {
            \\    if (n == 0) return error.A;
            \\    if (n == 1) return error.B;
            \\    if (n == 2) return error.C;
            \\    return n == 3;
            \\}
            \\fn run(n: u8) u8 {
            \\    var k: u8 = 1;
            \\    var i: u8 = 0;
            \\
        );
        const wrapped = r.bind and !r.loop;
        try w.writeAll(if (wrapped) "    const c = " else if (r.loop) "    while (" else "    if (");
        if (r.guard) try w.writeAll("n + i != 3 and ");
        try w.writeAll(
            \\(read(n + i) catch |e| switch (e) {
            \\        error.A => blk: { k += 4; break :blk true; },
            \\
        );
        try w.writeAll(if (r.returns) "        error.B => return k + 20,\n" else "        error.B => false,\n");
        try w.print("        {s} => blk: {{ k += 2; break :blk k < 8; }},\n    }})", .{if (r.fallback) "else" else "error.C"});
        if (wrapped) try w.writeAll(";\n    if (c") else if (r.loop and r.bind) try w.writeAll(") {\n        i += 1;\n        if (i == 1) break;\n        k += 1;\n    }\n");
        if (!(r.loop and r.bind)) try w.writeAll(") i += 1;\n");
        // From 0 and 2 a loop meets every value, within the replay budget.
        try w.print("    return i * 10 + k;\n}}\npub fn main() u8 {{ return {s}run(0) + run(2); }}\n", .{if (r.loop) "" else "run(1) + run(3) + run(4) + "});
        var expected = r.run(0) + r.run(2);
        if (!r.loop) expected += r.run(1) + r.run(3) + r.run(4);
        return single(a, &source, expected);
    }

    fn run(r: Handler, n: u8) u8 {
        var k: u8 = 1;
        var i: u8 = 0;
        while (!r.guard or n + i != 3) {
            switch (n + i) {
                0 => k += 4,
                1 => if (r.returns) return k + 20 else break,
                2 => {
                    k += 2;
                    if (k >= 8) break;
                },
                3 => {},
                else => break,
            }
            i += 1;
            if (!r.loop or r.bind) break;
        }
        return i * 10 + k;
    }
};

// A parser can abbreviate a long error name at file scope. The producer
// and consumer need not spell it the same way, even across a module edge.
const NamedError = packed struct(u6) {
    imported: bool,
    indirect: bool,
    compare: bool,
    closed: bool,
    empty: bool,
    branch: bool,

    fn render(r: NamedError, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const names = "pub const Bad = error.BadString;\npub const End = error.EarlyEnd;\n";
        try w.writeAll(if (r.imported) "const E = @import(\"names.zig\");\n" else names);
        const bad = if (r.imported) "E.Bad" else "Bad";
        const end = if (r.imported) "E.End" else "End";
        if (r.indirect) try w.print("const Problem = {s};\nconst Done = {s};\n", .{ bad, end });
        const first = if (r.indirect) "Problem" else bad;
        const second = if (r.indirect) "Done" else end;
        try w.print("fn read(x: u8) {s}!{s} {{\n", .{ if (r.closed) "error{EarlyEnd,BadString}" else "", if (r.empty) "void" else "u8" });
        try w.print("    if (x == 1) return {s};\n    if (x == 2) return {s};\n", .{ if (r.compare) "error.BadString" else first, if (r.compare) "error.EarlyEnd" else second });
        if (!r.empty) try w.writeAll("    return x + 5;\n");
        try w.writeAll("}\nfn check(x: u8) u8 {\n    ");
        if (r.branch) {
            try w.writeAll(if (r.empty) "if (read(x)) |_| return 8 else |err| {\n" else "if (read(x)) |v| return v else |err| {\n");
        } else {
            if (!r.empty) try w.writeAll("const v = ");
            try w.writeAll("read(x) catch |err| {\n");
        }
        try w.print("        if (err == {s}) return 11;\n        if ({s} == err) return 23;\n        return 1;\n    }}", .{ if (r.compare) first else "error.BadString", if (r.compare) second else "error.EarlyEnd" });
        if (!r.branch) try w.writeAll(if (r.empty) ";\n    return 8;" else ";\n    return v;");
        try w.writeAll("\n}\npub fn main() u8 {\n    if (check(1) != 11) return 1;\n    if (check(2) != 23) return 2;\n    return check(3) + 35;\n}\n");
        if (!r.imported) return single(a, &source, 43);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "names.zig", .bytes = names };
        return .{ .files = files, .expected = 43 };
    }
};

// A ?*U value of a local tagged union that captures T. Its type must name
// this instance of U, not another declaration or argument of one layout.
const UnionPointer = packed struct(u6) {
    writable: bool,
    present: bool,
    variable: bool,
    // The payload ignores T, so only the capture tells instances apart.
    phantom: bool,
    use: enum(u2) { equality, selected, forwarded, inferred },

    fn render(r: UnionPointer, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ptr = if (r.writable) "?*" else "?*const ";
        const fields = if (r.phantom) "a: u8, b: bool, const tag = T;" else "a: T, b: bool";
        // The outer frame passes its pointer, or its type, to the inner one.
        const outer = switch (r.use) {
            .equality, .selected => "",
            .forwarded => "comptime Outer: type, comptime Next: type, ",
            .inferred => "outer: anytype, comptime Next: type, ",
        };
        try w.print("fn read({s}comptime T: type) u8 {{\n    const U = union(enum) {{ {s} }};\n    const V = union(enum) {{ {s} }};\n", .{ outer, fields, fields });
        try w.print("    var x: U = .{{ .a = 7 }};\n    {s} p: {s}U = {s};\n    _ = .{{ &x, &p }};\n", .{ if (r.variable) "var" else "const", ptr, if (r.present) "&x" else "null" });
        try w.print("    if (p) |q| {{\n        if (@TypeOf(q) != {s}U or q.* != .a or q.a != 7) return 90;\n    }} else if ({}) return 91;\n", .{ ptr[1..], r.present });
        switch (r.use) {
            .equality => try w.print("    if (@TypeOf(p) == {s}V or @TypeOf(p) == {s}U) return 2;\n    return if (@TypeOf(p) == {s}U) 1 else 3;\n", .{ ptr, ptr[1..], ptr }),
            .selected => try w.print("    return switch (@TypeOf(p)) {{ {s}V => 2, {s}U => 3, {s}U => 1, else => 4 }};\n", .{ ptr, ptr[1..], ptr }),
            .forwarded => try w.print("    if (Outer == void) return read(@TypeOf(p), Next, Next);\n    return switch (Outer) {{ {s}V => 3, {s}U => 1, else => 2 }};\n", .{ ptr, ptr }),
            .inferred => try w.print("    if (@TypeOf(outer) == void) return read(p, Next, Next);\n    return if (@TypeOf(outer) == {s}V) 3 else if (@TypeOf(outer) == @TypeOf(p)) 1 else 2;\n", .{ptr}),
        }
        try w.writeAll("}\npub fn main() u8 {\n");
        const calls: []const struct { []const u8, u8 } = switch (r.use) {
            .equality, .selected => &.{ .{ "u8", 1 }, .{ "i8", 1 } },
            .forwarded => &.{ .{ "void, u8, u8", 1 }, .{ "void, i8, u8", 2 }, .{ "void, u16, u8", 2 } },
            .inferred => &.{ .{ "{}, u8, u8", 1 }, .{ "{}, i8, u8", 2 }, .{ "{}, u16, u8", 2 } },
        };
        for (calls, 0..) |call, i| try w.print("    const r{d} = read({s});\n    if (r{d} != {d}) return r{d} + {d};\n", .{ i, call[0], i, call[1], i, 10 * i });
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// `switch (N.Make(T))` through a namespace. A runtime call spelled the same
// way still runs once.
const NamespaceCall = packed struct(u6) {
    structure: bool,
    generic: bool,
    wrapper: enum(u2) { plain, optional, pointer, optional_pointer },
    path: enum(u2) { container, nested, alias, file },

    fn render(r: NamespaceCall, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const wrapper = switch (r.wrapper) {
            .plain => "",
            .optional => "?",
            .pointer => "*",
            .optional_pointer => "?*",
        };
        const open, const close, const path = switch (r.path) {
            .container => .{ "const N = struct {\n", "};\n", "N" },
            .nested => .{ "const O = struct {\npub const N = struct {\n", "};\n};\n", "O.N" },
            .alias => .{ "const O = struct {\npub const N = struct {\n", "};\n};\nconst A = O.N;\n", "A" },
            .file => .{ "", "const Self = @This();\n", "Self" },
        };
        try w.writeAll(open);
        for ([_][]const u8{ "Make", "Other" }) |name|
            try w.print("pub fn {s}(comptime T: type) type {{ return {s} {{ a: T, b: bool }}; }}\n", .{ name, if (r.structure) "struct" else "union(enum)" });
        try w.print("var calls: u8 = 0;\npub fn next() u8 {{\n    calls += 1;\n    return calls;\n}}\npub fn count() u8 {{\n    return calls;\n}}\n{s}", .{close});
        const cases = [_]struct { []const u8, []const u8 }{ .{ "Make", "u8" }, .{ "Make", "u16" }, .{ "Other", "u8" }, .{ "Make", "i8" } };
        for (cases, 1..) |case, prong| {
            try w.print("fn pick{d}({s}) u8 {{\n    return switch ({s}{s}.{s}({s})) {{", .{ prong, if (r.generic) "comptime T: type" else "", wrapper, path, case[0], if (r.generic) "T" else case[1] });
            for (cases[0..3], 1..) |label, n| try w.print(" {s}{s}.{s}({s}) => {d},", .{ wrapper, path, label[0], label[1], n });
            try w.writeAll(" else => 4 };\n}\n");
        }
        try w.writeAll("pub fn main() u8 {\n");
        for (cases, 1..) |case, prong| try w.print("    if (pick{0d}({1s}) != {0d}) return {0d};\n", .{ prong, if (r.generic) case[1] else "" });
        try w.print("    const first: u8 = switch ({0s}.next()) {{ 1 => 1, else => 2 }};\n    if (first != 1 or {0s}.count() != 1) return 5;\n    return 42;\n}}\n", .{path});
        return single(a, &source, 42);
    }
};

const Shaped = packed struct(u7) {
    shape: enum(u3) { defaulted, branched, selected, record, array, nested, untagged, alias },
    storage: enum(u2) { local, field, global, constant },
    changed: bool,
    optional: bool,

    fn render(r: Shaped, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const Value = struct { text: []const u8, expected: u8 };
        const Shape = struct { before: []const u8 = "", first: Value, next: Value };
        const nine: Value = .{ .text = "&.{ .num = 9 }", .expected = 9 };
        const eight: Value = .{ .text = "&.eight", .expected = 8 };
        const shape: Shape = switch (r.shape) {
            .defaulted => .{
                .before = "const Holder = struct { k: *const Kind = &.{ .num = 9 }, n: u8 = 1 };\nconst holder: Holder = .{ .n = 2 };\nconst other: Holder = .{ .k = &.eight };\n",
                .first = .{ .text = "holder.k", .expected = 9 },
                .next = .{ .text = "other.k", .expected = 8 },
            },
            .branched => .{
                .before = "var flag: bool = true;\n",
                .first = nine,
                .next = .{ .text = "if (flag) &.eight else &.{ .num = 1 }", .expected = 8 },
            },
            .selected => .{
                .before = "var index: u8 = 1;\n",
                .first = nine,
                .next = .{ .text = "switch (index) { 0 => &.eight, 1 => &.{ .pair = .{ .a = 5, .b = 6 } }, else => &.c }", .expected = 11 },
            },
            .record => .{
                .first = .{ .text = "&.{ .pair = .{ .a = 3, .b = 4 } }", .expected = 7 },
                .next = .{ .text = "&.{ .pair = .{ .a = 5, .b = 6 } }", .expected = 11 },
            },
            .array => .{
                .first = .{ .text = "&.{ .list = .{ 1, 2, 3 } }", .expected = 6 },
                .next = .{ .text = "&.{ .list = .{ 4, 5, 6 } }", .expected = 15 },
            },
            .nested => .{
                .first = .{ .text = "&.{ .inner = .{ .pair = .{ .a = 1, .b = 2 } } }", .expected = 3 },
                .next = .{ .text = "&.{ .inner = .{ .small = 12 } }", .expected = 12 },
            },
            .untagged => .{ .first = nine, .next = .{ .text = "&.{ .num = 17 }", .expected = 17 } },
            .alias => .{
                .before = "const base: *const Kind = &.{ .num = 9 };\nconst alias = base;\n",
                .first = .{ .text = "alias", .expected = 9 },
                .next = eight,
            },
        };
        const ptr = if (r.optional) "?*const Kind" else "*const Kind";
        try w.writeAll("const Pair = struct { a: u8, b: u32 };\n");
        if (r.shape == .untagged) {
            try w.writeAll("const Kind = union { num: u32, pair: Pair };\n");
        } else {
            try w.writeAll("const Inner = union(enum) { small: u8, pair: Pair };\n");
            try w.writeAll("const Kind = union(enum) {\n    num: u32,\n    c,\n    pair: Pair,\n    list: [3]u64,\n    inner: Inner,\n    const eight: @This() = .{ .num = 8 };\n};\n");
        }
        try w.writeAll(shape.before);
        try w.print("fn read(p: {s}) u8 {{\n    const k = {s};\n", .{ ptr, if (r.optional) "p orelse return 0" else "p" });
        if (r.shape == .untagged) try w.writeAll("    return @intCast(k.num);\n}\n") else try w.writeAll(
            \\    return switch (k.*) {
            \\        .num => |n| @intCast(n),
            \\        .c => 43,
            \\        .pair => |pair| @intCast(pair.a + pair.b),
            \\        .list => |list| @intCast(list[0] + list[1] + list[2]),
            \\        .inner => |*inner| switch (inner.*) { .small => |n| n, .pair => |pair| @intCast(pair.a + pair.b) },
            \\    };
            \\}
            \\
        );
        // Reuse the stack that a dangling pointer would name.
        try w.writeAll("fn noise(n: u32) u32 {\n    var k: [8]u32 = @splat(n);\n    _ = &k;\n    return if (n == 0) 0 else noise(n - 1) + k[n % 8];\n}\n");
        const name = if (r.storage == .field) "slot.k" else "saved";
        switch (r.storage) {
            .local => try w.print("fn make() {s} {{\n    return {s};\n}}\n", .{ ptr, shape.first.text }),
            .field => try w.print("const Slot = struct {{ k: {s} }};\nfn make() Slot {{\n    return .{{ .k = {s} }};\n}}\n", .{ ptr, shape.first.text }),
            .global, .constant => try w.print("{s} saved: {s} = {s};\n", .{ if (r.storage == .global) "var" else "const", ptr, shape.first.text }),
        }
        if (r.changed) try w.print("fn change() {s} {{\n    var p: {s} = {s};\n    p = {s};\n    return p;\n}}\n", .{ ptr, ptr, shape.first.text, shape.next.text });
        try w.writeAll("pub fn main() u8 {\n");
        switch (r.storage) {
            .local => try w.writeAll("    var saved = make();\n    _ = &saved;\n"),
            .field => try w.writeAll("    var slot = make();\n    _ = &slot;\n"),
            .global, .constant => {},
        }
        try w.print("    if (noise(3) != 6) return 1;\n    const before = {0s};\n    if (read({0s}) != {1d}) return 2;\n", .{ name, shape.first.expected });
        if (r.changed) {
            if (r.storage == .constant) {
                try w.writeAll("    const later = change();\n");
            } else {
                try w.print("    {s} = change();\n", .{name});
            }
            const last = if (r.storage == .constant) "later" else name;
            try w.print("    if (noise(3) != 6) return 3;\n    if (read({0s}) != {1d}) return 4;\n    if (before == {0s}) return 5;\n", .{ last, shape.next.expected });
        } else try w.print("    if (before != {s}) return 5;\n", .{name});
        try w.print("    if (read(before) != {d}) return 6;\n    return 42;\n}}\n", .{shape.first.expected});
        return single(a, &source, 42);
    }
};

// A condition can leave its loop with the loop's value, or leave the block
// around the loop. That edge skips the rest of the condition, and its operand
// is never the condition's own result.
const Yielding = packed struct(u7) {
    exit: enum(u2) { loop_value, block_value, block, block_or_loop },
    source: enum(u2) { payload, tag, recovery, fallback },
    guarded: bool,
    stores: bool,
    /// Run at comptime. Zig rejects a store from a recovery's prong there, so
    /// a recovery reads a saved error union at run time instead.
    varied: bool,

    const Op = union(enum) { skip, add: u8, stop };
    const ops = [_]Op{ .{ .add = 2 }, .skip, .{ .add = 1 }, .stop, .{ .add = 4 } };

    fn render(r: Yielding, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.source == .payload) "const Op = union(enum) { skip, add: u32, stop };\n" else "const Op = enum { skip, add, stop };\n");
        switch (r.source) {
            .payload, .tag => {},
            .recovery => try w.writeAll("fn read(op: Op) error{ Add, Stop }!bool {\n    return switch (op) {\n        .skip => false,\n        .add => error.Add,\n        .stop => error.Stop,\n    };\n}\n"),
            .fallback => try w.writeAll("fn find(op: Op, n: u32) ?u32 {\n    return switch (op) {\n        .skip => 0,\n        .add => n,\n        .stop => null,\n    };\n}\n"),
        }
        try w.writeAll("fn run(ops: []const Op) u32 {\n    var hits: u32 = 0;\n    var sum: u32 = 0;\n    ");
        try w.writeAll(switch (r.exit) {
            .loop_value => "const result: u32 = ",
            .block_value => "const result: u32 = out: {\n    ",
            .block, .block_or_loop => "out: {\n    ",
        });
        const saved = r.varied and r.source == .recovery;
        const indexed = r.guarded or r.source != .payload or r.exit == .block_or_loop;
        try w.print("for (ops{s}| {{\n{s}{s}        if ({s}(", .{
            if (indexed) ", 0..) |op, i" else ") |op",
            if (r.exit == .block_or_loop) "        if (ops.len == 3 and i == 2) break;\n" else "",
            if (saved) "        const got = read(op);\n" else "",
            if (r.guarded) "i > 0 and " else "",
        });
        const leave = try a.print("{{\n{s}                {s};\n            }}", .{
            if (r.stores) "                sum += 5;\n" else "",
            switch (r.exit) {
                .loop_value => "break sum + 30",
                .block_value => "break :out sum + 30",
                .block, .block_or_loop => "break :out",
            },
        });
        const add = "sum += n;\n                break :arm sum % 2 == 0;\n            }";
        const index = "const n: u32 = @intCast(i);\n                ";
        switch (r.source) {
            .payload => try w.print("switch (op) {{\n            .skip => false,\n            .add => |n| arm: {{\n                {s},\n            .stop => {s},\n        }}", .{ add, leave }),
            .tag => try w.print("switch (op) {{\n            .skip => false,\n            .add => arm: {{\n                {s}{s},\n            .stop => {s},\n        }}", .{ index, add, leave }),
            .recovery => try w.print("{s} catch |err| switch (err) {{\n            error.Add => arm: {{\n                {s}{s},\n            error.Stop => {s},\n        }}", .{ if (saved) "got" else "read(op)", index, add, leave }),
            .fallback => try w.print("arm: {{\n                const n = find(op, @intCast(i)) orelse {s};\n                {s}", .{ leave, add }),
        }
        try w.writeAll(")) hits += 1;\n        sum += 1;\n    }");
        try w.writeAll(switch (r.exit) {
            .loop_value => " else 40;\n    return sum * 2 + hits + result;\n",
            .block_value => "\n    break :out 40;\n    };\n    return sum * 2 + hits + result;\n",
            .block, .block_or_loop => "\n    hits += 9;\n    }\n    return sum * 2 + hits;\n",
        });
        const call = if (r.varied and !saved) "comptime run" else "run";
        try w.print("}}\npub fn main() u8 {{\n    const whole = {s}(&.{{ ", .{call});
        try r.list(w, &ops);
        try w.print("}});\n    const part = {s}(&.{{ ", .{call});
        try r.list(w, ops[0..3]);
        try w.writeAll("});\n    return @truncate(whole * 3 + part);\n}\n");
        return single(a, &source, @truncate(r.model(&ops) * 3 + r.model(ops[0..3])));
    }

    fn list(r: Yielding, w: *Io.Writer, items: []const Op) !void {
        for (items) |op| if (r.source == .payload and op == .add) try w.print(".{{ .add = {d} }}, ", .{op.add}) else try w.print(".{t}, ", .{op});
    }

    fn model(r: Yielding, items: []const Op) u32 {
        const yields = r.exit == .loop_value or r.exit == .block_value;
        var hits: u32 = 0;
        var sum: u32 = 0;
        for (items, 0..) |op, i| {
            if (r.exit == .block_or_loop and items.len == 3 and i == 2) break;
            if (i > 0 or !r.guarded) switch (op) {
                .skip => hits += @intFromBool(r.source == .fallback and sum % 2 == 0),
                .add => |n| {
                    sum += if (r.source == .payload) n else @as(u32, @intCast(i));
                    hits += @intFromBool(sum % 2 == 0);
                },
                .stop => {
                    if (r.stores) sum += 5;
                    return sum * 2 + hits + if (yields) sum + 30 else 0;
                },
            };
            sum += 1;
        }
        return sum * 2 + hits + @as(u32, if (yields) 40 else 9);
    }
};

// Returned blocks leave through a guard before their final break. Their
// result type can be the only peer that makes the exits agree.
const Nullable = packed struct(u8) {
    kind: enum(u3) { word, wide, flag, choice, float, bytes, record, address },
    last: enum(u2) { value, call, literal, chosen },
    present: bool,
    stores: bool,
    bound: bool,

    fn render(r: Nullable, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        // Every literal equals make(1).
        const ty, const value, const literal, const code = switch (r.kind) {
            .word => .{ "u32", "n + 10", "11", "v" },
            .wide => .{ "u64", "@as(u64, n + 10) << 40", "11 << 40", "@as(u32, @intCast(v >> 40))" },
            .flag => .{ "bool", "n > 2", "false", "@as(u32, @intFromBool(v))" },
            .choice => .{ "E", "@fromBackingInt(@as(u8, @intCast(n)))", ".b", "@as(u32, @backingInt(v))" },
            .float => .{ "f32", "@as(f32, @floatFromInt(n)) + 0.5", "1.5", "@as(u32, @intFromFloat(v * 2))" },
            .bytes => .{ "[]const u8", "text[n..]", "\"bcdefgh\"", "@as(u32, @intCast(v.len))" },
            .record => .{ "R", ".{ .x = n, .y = n + 5 }", ".{ .x = 1, .y = 6 }", "v.x + @as(u32, @intCast(v.y))" },
            .address => .{ "*const R", "&rows[n]", "&rows[1]", "v.x + @as(u32, @intCast(v.y))" },
        };
        try w.writeAll(
            \\const E = enum(u8) { a, b, c, d };
            \\const R = struct { x: u32, y: u64 };
            \\const rows = [_]R{ .{ .x = 0, .y = 5 }, .{ .x = 1, .y = 6 }, .{ .x = 2, .y = 7 }, .{ .x = 3, .y = 8 } };
            \\const text: []const u8 = "abcdefgh";
            \\var gate: u32 = 0;
            \\
        );
        try w.print("fn make(n: u32) {s} {{ return {s}; }}\n", .{ ty, value });
        try w.print("fn maybe(n: u32) ?{s} {{ return if (n == 3) null else make(n); }}\n", .{ty});
        try w.print("fn code(x: ?{s}) u32 {{ const v = x orelse return 0; return 1 + {s}; }}\n", .{ ty, code });
        try w.print("fn pick(n: u32) ?{s} {{\n    ", .{ty});
        if (r.bound) try w.print("const r: ?{s} = blk: {{\n", .{ty}) else try w.writeAll("return blk: {\n");
        const first = if (r.present) "make(2)" else "null";
        if (r.stores) try w.print("        if (n == 0) {{\n            gate += 7;\n            break :blk {s};\n        }}\n", .{first}) else try w.print("        if (n == 0) break :blk {s};\n", .{first});
        try w.print("        break :blk {s};\n    }};\n", .{switch (r.last) {
            .value => "make(n)",
            .call => "maybe(n)",
            .literal => literal,
            .chosen => try a.print("if (n > 2) make(n) else {s}", .{literal}),
        }});
        if (r.bound) try w.writeAll("    return r;\n");
        const made: [4]u8 = switch (r.kind) {
            .word, .wide => .{ 11, 12, 13, 14 },
            .flag => .{ 1, 1, 1, 2 },
            .choice => .{ 1, 2, 3, 4 },
            .float => .{ 2, 4, 6, 8 },
            .bytes => .{ 9, 8, 7, 6 },
            .record, .address => .{ 6, 8, 10, 12 },
        };
        try w.print(
            \\}}
            \\pub fn main() u8 {{
            \\    gate = 0;
            \\    if (code(pick(0)) != {d}) return 1;
            \\    if (code(pick(1)) != {d}) return 2;
            \\    if (code(pick(3)) != {d}) return 3;
            \\    return if (gate == {d}) 42 else 4;
            \\}}
            \\
        , .{ if (r.present) made[2] else 0, made[1], switch (r.last) {
            .value, .chosen => made[3],
            .call => 0,
            .literal => made[1],
        }, @as(u8, if (r.stores) 7 else 0) });
        return single(a, &source, 42);
    }
};

// Null, the address of a global and an optional pointer from a call meet at
// one label. No arm but the call names the optional.
const Address = packed struct(u6) {
    place: enum(u2) { inferred, typed, returned, loop },
    call_first: bool,
    stores: bool,
    writable: bool,
    null_last: bool,

    fn render(r: Address, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty = if (r.writable) "*R" else "*const R";
        try w.print(
            \\const R = struct {{ x: u32, y: u64 }};
            \\var rows = [_]R{{ .{{ .x = 1, .y = 5 }}, .{{ .x = 2, .y = 6 }}, .{{ .x = 3, .y = 7 }}, .{{ .x = 4, .y = 8 }} }};
            \\var gate: u32 = 0;
            \\fn find(n: u32) ?{0s} {{ return if (n == 2) null else &rows[n]; }}
            \\fn pick(n: u32) ?{0s} {{
            \\
        , .{ty});
        switch (r.place) {
            .inferred => try w.writeAll("    const p = blk: {\n"),
            .typed => try w.print("    const p: ?{s} = blk: {{\n", .{ty}),
            .returned => try w.writeAll("    return blk: {\n"),
            .loop => try w.print("    var last: ?{s} = null;\n    for (0..2) |_| {{\n    const p = blk: {{\n", .{ty}),
        }
        try w.writeAll("        if (n == 0) break :blk null;\n");
        if (r.stores) try w.writeAll("        gate += n;\n");
        // The pointer peer keeps the fields' mutability from its declared type.
        const direct = try a.print("@as({s}, &rows[1])", .{ty});
        try w.print("        if (n == 1) break :blk {s};\n", .{if (r.call_first) "find(n)" else direct});
        const last = if (r.call_first) direct else "find(n)";
        if (r.null_last) try w.print("        if (n == 3) break :blk {s};\n        break :blk null;\n", .{last}) else try w.print("        break :blk {s};\n", .{last});
        try w.writeAll(switch (r.place) {
            .inferred, .typed => "    };\n    return p;\n}\n",
            .returned => "    };\n}\n",
            .loop => "    } orelse break;\n    last = p;\n    }\n    return last;\n}\n",
        });
        const last_row: u8 = if (r.call_first) 1 else 3;
        try w.writeAll("fn row(n: u32) u32 {\n    const p = pick(n) orelse return 0;\n");
        if (r.writable) try w.writeAll("    p.y += 1;\n");
        try w.print(
            \\    return p.x;
            \\}}
            \\pub fn main() u8 {{
            \\    gate = 0;
            \\    if (row(0) != 0) return 1;
            \\    if (row(1) != 2) return 2;
            \\    if (row(2) != {d}) return 3;
            \\    if (row(3) != {d}) return 4;
            \\
        , .{ @as(u8, if (r.call_first and !r.null_last) 2 else 0), last_row + 1 });
        // A loop repeats each store unless the null leaves on the first trip.
        const passes: u8 = if (r.place != .loop) 6 else if (r.call_first and !r.null_last) 12 else 10;
        try w.print("    if (gate != {d}) return 5;\n", .{if (r.stores) passes else 0});
        try w.print("    return if (rows[0].y + rows[1].y + rows[2].y + rows[3].y == {d}) 42 else 6;\n}}\n", .{@as(u8, 26) + if (!r.writable) 0 else if (r.call_first and !r.null_last) @as(u8, 3) else 2});
        return single(a, &source, 42);
    }
};

// ZLS returns slices of comptime-known local arrays. Zig gives such a
// const static storage, so its elements must survive the frame. A runtime
// element or initializer would leave the slice dangling, so none appears.
const StaticArray = packed struct(u9) {
    record: bool,
    typed: bool,
    joined: bool,
    copied: bool,
    guarded: bool,
    view: bool,
    linked: bool,
    aligned: bool,
    global: bool,

    fn render(r: StaticArray, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        // Elements that point to another local constant must share its address.
        // bs cannot yet join bare slices or encode slices of a file constant.
        const record = r.record or r.linked;
        const global = r.global and !r.linked;
        const scalar = if (r.linked) "[]const u32" else "u32";
        if (record) try w.print("const R = struct {{ x: {s}, name: []const u8 }};\n", .{scalar});
        const elem = if (record) "R" else scalar;
        const values: [2][]const u8 = if (r.linked) .{ "&k", "k[1..]" } else if (record) .{ "7", "40" } else .{ "7", "42" };
        const first = if (record) try a.print(".{{ .x = {s}, .name = \"q\" }}", .{values[0]}) else values[0];
        const last = if (record) try a.print(".{{ .x = {s}, .name = \"ab\" }}", .{values[1]}) else values[1];
        const k = try a.print("const k = [_]u32{{ 7, {s} }};\n", .{if (record) "40" else "42"});
        const pad = if (r.guarded) "        " else "    ";
        if (global)
            try w.print("const tail = [_]{s}{{ {s}, {s} }};\n", .{ elem, first, last });
        // The callee's frame covers the storage a dangling slice would name.
        try w.print("fn clobber(n: u32) u32 {{ var a: [64]u32 = @splat(n); a[n] += 1; return a[n]; }}\nconst View = struct {{ s: []const {s} }};\nfn make(n: u32) View {{\n", .{elem});
        if (r.guarded) try w.writeAll("    if (n == 1) {\n");
        if (r.linked) try w.print("{s}{s}", .{ pad, k });
        const len: usize = if (r.joined and global) 3 else 2;
        try w.print("{s}const r{s}{s} = ", .{ pad, if (r.typed) try a.print(": [{d}]{s}", .{ len, elem }) else "", if (r.aligned) " align(64)" else "" });
        if (r.joined) try w.print("[_]{s}{{{s}}} ++ ", .{ elem, first });
        if (global)
            try w.writeAll("tail;\n")
        else if (r.joined)
            try w.print("[_]{s}{{{s}}};\n", .{ elem, last })
        else
            try w.print("{s}{{ {s}, {s} }};\n", .{ if (r.typed) "." else try a.print("[_]{s}", .{elem}), first, last });
        if (r.copied) try w.print("{s}const q = r;\n", .{pad});
        const name = if (r.copied) "q" else "r";
        const bad = "return .{ .s = &.{} };\n";
        const x = if (record) ".x" else "";
        if (r.aligned) try w.print("{s}if (@intFromPtr(&r) % 64 != 0) {s}", .{ pad, bad });
        if (r.linked) try w.print("{s}if ({s}[n + {d}]{s}.ptr != k[1..].ptr) {s}", .{ pad, name, len - 2, x, bad });
        if (r.view) try w.print("{s}const p = &{s};\n", .{ pad, name });
        try w.print("{s}return .{{ .s = {s}[n + {d} ..] }};\n", .{ pad, if (r.view) "p" else name, len - 2 });
        if (r.guarded) try w.print("    }}\n    {s}", .{bad});
        try w.writeAll("}\npub fn main() u8 {\n    const s = make(1).s;\n    if (clobber(3) != 4 or s.len != 1) return 1;\n    const v = s[0];\n");
        try w.print("    return @intCast(v{s}{s}{s});\n}}\n", .{ x, if (r.linked) "[0]" else "", if (record) " + v.name.len" else "" });
        return single(a, &source, 42);
    }
};

// A record or union literal that contains a constant array is static too,
// whether the array is spelled out or repeats one element.
const StaticField = packed struct(u6) {
    tagged: bool,
    nested: bool,
    splat: bool,
    long: bool,
    record: bool,
    named: bool,

    fn render(r: StaticField, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const len: usize = if (r.long) 20 else 4;
        // bs cannot yet put an array of records in a union, or list records
        // or a union's elements in the initializer of a typed constant.
        const record = r.record and !r.tagged;
        const named = r.named and (r.splat or !(record or (r.tagged and !r.nested)));
        const elem = if (record) "E" else "u16";
        const item = if (record) ".{ .x = 21 }" else "21";
        const x = if (record) ".x" else "";
        try w.writeAll("const E = struct { x: u32 };\n");
        if (r.tagged)
            try w.print("const T = union(enum) {{ a: [{d}]{s}, b: u8 }};\n", .{ len, elem })
        else
            try w.print("const T = struct {{ a: [{d}]{s}, b: u8 = 1 }};\n", .{ len, elem });
        if (r.nested) try w.writeAll("const V = struct { t: T, n: u8 };\n");
        const ty = if (r.nested) "V" else "T";
        try w.writeAll("fn clobber(n: u32) u32 { var a: [64]u32 = @splat(n); a[n] += 1; return a[n]; }\n");
        try w.print("fn make() *const {s} {{ {s}", .{ ty, if (named) try a.print("const v: {s} = .", .{ty}) else "return &." });
        if (r.nested) try w.writeAll("{ .n = 1, .t = .");
        try w.writeAll("{ .a = ");
        if (r.splat) try w.print("@splat({s})", .{item}) else {
            try w.writeAll(".{");
            for (0..len) |i| try w.print("{s}{s}", .{ if (i == 0) " " else ", ", item });
            try w.writeAll(" }");
        }
        try w.print(" }}{s};{s} }}\n", .{ if (r.nested) " }" else "", if (named) " return &v;" else "" });
        try w.print("pub fn main() u8 {{\n    const p = make();\n    if (clobber(3) != 4) return 1;\n    return @intCast(p{0s}.a[0]{1s} + p{0s}.a[{2d}]{1s});\n}}\n", .{ if (r.nested) ".t" else "", x, len - 1 });
        return single(a, &source, 42);
    }
};

// A slice returned from a comptime call points into the constant it was
// taken from. Equal bytes elsewhere are not enough, so compare addresses.
const ComptimeView = packed struct(u7) {
    elem: enum(u2) { byte, word, record, tag },
    view: enum(u2) { all, tail, middle, end },
    source: enum(u3) { local, file, member, chained, table, slice, loop, nested },

    fn render(r: ComptimeView, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const items = switch (r.elem) {
            .byte, .word => "{ 7, 8, 9, 10 }",
            .record => "{ .{ .x = 7 }, .{ .x = 8 }, .{ .x = 9 }, .{ .x = 10 } }",
            .tag => "{ .a, .b, .c, .d }",
        };
        const range = switch (r.view) {
            .all => "",
            .tail => "[1..]",
            .middle => "[1..3]",
            .end => "[4..]",
        };
        const offset: usize = switch (r.view) {
            .all => 0,
            .tail, .middle => 1,
            .end => 4,
        };
        const len: usize = switch (r.view) {
            .all => 4,
            .tail => 3,
            .middle => 2,
            .end => 0,
        };
        const elem = switch (r.elem) {
            .byte => "u8",
            .word => "u32",
            .record => "struct { x: u32 }",
            .tag => "enum { a, b, c, d }",
        };
        try w.print("const T = {s};\n", .{elem});
        // bs cannot yet pass a file array of an aliased integer to a comptime call.
        const child = if (r.elem == .byte or r.elem == .word) elem else "T";
        try w.print("fn view(s: []const T) []const T {{ return s{s}; }}\n", .{range});
        const array = try a.print("const k: [4]{s} = .{s};\n", .{ child, items });
        if (r.source == .file) try w.writeAll(array);
        if (r.source == .member) try w.print("const S = struct {{ {s} }};\nfn get() []const T {{ return view(&S.k); }}\n", .{array});
        if (r.source == .table) try w.writeAll("const Row = struct { s: []const T };\nfn last(rows: []const Row) []const T { return view(rows[1].s); }\n");
        if (r.source == .nested) try w.writeAll("fn outer(s: []const T) []const T { const t = s[0..]; return view(t); }\n");
        try w.writeAll("pub fn main() u8 {\n");
        switch (r.source) {
            .file, .member => {},
            .slice => try w.print("const k: []const T = &[_]T{s};\n", .{items}),
            .table => try w.print("const rows: [2]Row = .{{ .{{ .s = &[_]T{0s} }}, .{{ .s = &[_]T{0s} }} }};\nconst k = rows[1].s;\n", .{items}),
            .local => try w.print("const j: [4]T = .{s};\n{s}", .{ items, array }),
            else => try w.writeAll(array),
        }
        if (r.source == .local) try w.print("const q = comptime view(&j);\nif (q.ptr != j[{d}..].ptr) return 3;\n", .{offset});
        if (r.source == .chained) try w.writeAll("const first = comptime same(&k);\n");
        const loop = r.source == .loop;
        if (loop) try w.writeAll("var n: u8 = 0;\nwhile (n < 2) : (n += 1) {\n");
        try w.print("const r = comptime {s};\n", .{switch (r.source) {
            .slice => "view(k)",
            .table => "last(&rows)",
            .chained => "view(first)",
            .member => "get()",
            .nested => "outer(&k)",
            else => "view(&k)",
        }});
        try w.print("if (r.len != {d}) return 1;\nif (r.ptr != {s}k[{d}..].ptr) return 2;\n", .{ len, if (r.source == .member) "S." else "", offset });
        if (len != 0) try w.print("if (r[{d}]{s} != {s}) return 4;\n", .{
            len - 1,
            if (r.elem == .record) ".x" else "",
            if (r.elem == .tag) ([_][]const u8{ ".a", ".b", ".c", ".d" })[offset + len - 1] else ([_][]const u8{ "7", "8", "9", "10" })[offset + len - 1],
        });
        if (loop) try w.writeAll("}\n");
        try w.writeAll("return 42;\n}\n");
        if (r.source == .chained) try w.writeAll("fn same(s: []const T) []const T { return s; }\n");
        return single(a, &source, 42);
    }
};

// An array returned by value holds slices of other constants. Every element
// keeps its source address, even when both sources have the same bytes.
const ComptimeRows = packed struct(u7) {
    shape: enum(u3) { bytes, words, byte_rows, word_rows, record_rows, tag_rows, nested, unions },
    source: enum(u3) { twin, file, member, same, chained, element, loop, file_result },
    empty: bool,

    fn render(r: ComptimeRows, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const elem, const items, const last = switch (r.shape) {
            .bytes, .byte_rows, .unions => .{ "u8", "{ 7, 8, 9, 10 }", " != 10" },
            .words, .word_rows, .nested => .{ "u32", "{ 7, 8, 9, 10 }", " != 10" },
            .record_rows => .{ "struct { x: u32 }", "{ .{ .x = 7 }, .{ .x = 8 }, .{ .x = 9 }, .{ .x = 10 } }", ".x != 10" },
            .tag_rows => .{ "enum { a, b, c, d }", "{ .a, .b, .c, .d }", " != .d" },
        };
        // bs cannot yet pass a file array of an aliased integer to a comptime call.
        const child = if (elem[0] == 'u') elem else "T";
        const row, const open, const close, const path = switch (r.shape) {
            .bytes, .words => .{ try a.print("[]const {s}", .{child}), "", "", "" },
            .byte_rows, .word_rows, .record_rows, .tag_rows => .{ "S", ".{ .n = 3, .s = ", " }", ".s" },
            .nested => .{ "N", ".{ .m = 5, .i = .{ .n = 3, .s = ", " } }", ".i.s" },
            .unions => .{ "S", ".{ .n = 3, .u = .{ .s = ", " } }", ".u.s" },
        };
        const left: usize, const right: usize = if (r.empty) .{ 4, 4 } else .{ 1, 2 };
        try w.print("const T = {s};\n", .{elem});
        switch (r.shape) {
            .bytes, .words => {},
            .unions => try w.writeAll("const S = struct { n: u8, u: union(enum) { n: u8, s: []const T } };\n"),
            else => try w.writeAll("const S = struct { n: u8, s: []const T };\n"),
        }
        if (r.shape == .nested) try w.writeAll("const N = struct { m: u8, i: S };\n");
        try w.print("fn pair(a: []const {0s}, b: []const {0s}) [2]{1s} {{ return .{{ {2s}a[{4d}..]{3s}, {2s}b[{5d}..]{3s} }}; }}\n", .{ child, row, open, close, left, right });
        const j = try a.print("const j: [4]{s} = .{s};\n", .{ child, items });
        const k = try a.print("const k: [4]{s} = .{s};\n", .{ child, items });
        const one = if (r.source == .member) "M.j" else "j";
        const two = if (r.source == .same) "j" else "k";
        const call = try a.print("pair(&{s}, &{s})", .{ one, two });
        switch (r.source) {
            .member => try w.print("const M = struct {{ {s} }};\n{s}", .{ j, k }),
            .file, .file_result => try w.print("{s}{s}", .{ j, k }),
            .chained => try w.print("fn flip(v: [2]{0s}) [2]{0s} {{ return .{{ v[1], v[0] }}; }}\n", .{row}),
            .element => try w.print("fn second(v: [2]{s}) []const {s} {{ return v[1]{s}; }}\n", .{ row, child, path }),
            else => {},
        }
        if (r.source == .file_result) try w.print("const r = {s};\n", .{call});
        try w.writeAll("pub fn main() u8 {\n");
        switch (r.source) {
            .member, .file, .file_result => {},
            .same => try w.writeAll(j),
            else => try w.print("{s}{s}", .{ j, k }),
        }
        if (r.source == .loop) try w.writeAll("var n: u8 = 0;\nwhile (n < 2) : (n += 1) {\n");
        switch (r.source) {
            .file_result => {},
            .chained => try w.print("const v = comptime {s};\nconst r = comptime flip(v);\n", .{call}),
            .element => try w.print("const v = comptime {s};\nconst r = comptime second(v);\n", .{call}),
            else => try w.print("const r = comptime {s};\n", .{call}),
        }
        if (r.source == .element) {
            try w.print("if (r.ptr != k[{d}..].ptr or r.len != {d}) return 1;\n", .{ right, 4 - right });
        } else {
            const first: u8, const second: u8 = if (r.source == .chained) .{ 1, 0 } else .{ 0, 1 };
            try w.print("if (r[{d}]{s}.ptr != {s}[{d}..].ptr) return 1;\n", .{ first, path, one, left });
            try w.print("if (r[{d}]{s}.ptr != {s}[{d}..].ptr) return 2;\n", .{ second, path, two, right });
            try w.print("if (r[{0d}]{2s}.len != {3d} or r[{1d}]{2s}.len != {4d}) return 3;\n", .{ first, second, path, 4 - left, 4 - right });
            if (!r.empty) try w.print("if (r[{d}]{s}[2]{s}) return 4;\n", .{ first, path, last });
        }
        if (r.source == .loop) try w.writeAll("}\n");
        try w.writeAll("return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// Two views of one unnamed array come back from one call. The distance between
// them is the same as in the array, also when they do not touch.
const ComptimeOverlap = packed struct(u7) {
    shape: enum(u3) { bytes, words, byte_rows, word_rows, record_rows, tag_rows, byte_fields, nested },
    views: enum(u2) { whole, crossing, apart, end },
    source: enum(u2) { argument, forwarded, local, file_result },

    fn render(r: ComptimeOverlap, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const elem, const items, const last = switch (r.shape) {
            .bytes, .byte_rows, .byte_fields => .{ "u8", "7, 8, 9, 10", " != 10" },
            .words, .word_rows => .{ "u32", "7, 8, 9, 10", " != 10" },
            .record_rows, .nested => .{ "struct { x: u32 }", ".{ .x = 7 }, .{ .x = 8 }, .{ .x = 9 }, .{ .x = 10 }", ".x != 10" },
            .tag_rows => .{ "enum { a, b, c, d }", ".a, .b, .c, .d", " != .d" },
        };
        const child = if (elem[0] == 'u') elem else "T";
        const result, const open, const middle, const close, const left, const right = switch (r.shape) {
            .bytes, .words => .{ try a.print("[2][]const {s}", .{child}), ".{ ", ", ", " }", "r[0]", "r[1]" },
            .byte_fields => .{ "P", ".{ .a = ", ", .b = ", " }", "r.a", "r.b" },
            .nested => .{ "[1]P", ".{.{ .a = ", ", .b = ", " }}", "r[0].a", "r[0].b" },
            else => .{ "[2]S", ".{ .{ .s = ", ", .n = 3 }, .{ .s = ", ", .n = 4 } }", "r[0].s", "r[1].s" },
        };
        const first, const second, const distance: usize = switch (r.views) {
            .whole => .{ "v[1..]", "v", 1 },
            .crossing => .{ "v[2..]", "v[1..3]", 1 },
            .apart => .{ "v[2..]", "v[0..1]", 2 },
            .end => .{ "v[4..]", "v[1..]", 3 },
        };
        const full, const len: usize = switch (r.views) {
            .whole => .{ left, 3 },
            .crossing, .apart => .{ left, 2 },
            .end => .{ right, 3 },
        };
        try w.print("const T = {s};\n", .{elem});
        switch (r.shape) {
            .bytes, .words => {},
            .byte_fields, .nested => try w.writeAll("const P = struct { a: []const T, b: []const T };\n"),
            else => try w.writeAll("const S = struct { n: u8, s: []const T };\n"),
        }
        const value = try a.print("return {s}{s}{s}{s}{s};", .{ open, first, middle, second, close });
        const call = switch (r.source) {
            .local => "views()",
            .forwarded => try a.print("outer(&.{{ {s} }})", .{items}),
            .argument, .file_result => try a.print("views(&.{{ {s} }})", .{items}),
        };
        if (r.source == .local) {
            try w.print("fn views() {s} {{ const v: []const {s} = &.{{ {s} }}; {s} }}\n", .{ result, child, items, value });
        } else try w.print("fn views(v: []const {s}) {s} {{ {s} }}\n", .{ child, result, value });
        if (r.source == .forwarded) try w.print("fn outer(v: []const {s}) {s} {{ return views(v); }}\n", .{ child, result });
        if (r.source == .file_result) try w.print("const r = {s};\n", .{call});
        try w.writeAll("pub fn main() u8 {\n");
        if (r.source != .file_result) try w.print("const r = comptime {s};\n", .{call});
        try w.print("if (@intFromPtr({s}.ptr) != @intFromPtr({s}.ptr) + {d} * @sizeOf(T)) return 1;\n", .{ left, right, distance });
        try w.print("if ({0s}.len != {1d} or {0s}[{2d}]{3s}) return 2;\nreturn 42;\n}}\n", .{ full, len, len - 1, last });
        return single(a, &source, 42);
    }
};

// SuperHTML builds the heading entries in its enum table by copying h1 and
// changing the tag. Mutating the copy must not detach its slice from h1.
const Headings = packed struct(u5) {
    copied: bool,
    suffix: bool,
    named: bool,
    indexed: bool,
    reversed: bool,

    fn render(r: Headings, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("const Kind = enum { h1, h2 };\nconst Element = struct { tag: Kind, desc: []const u8 };\n");
        if (r.named) try w.writeAll("const label = [_]u8{ 'h', 'e', 'a', 'd', 'i', 'n', 'g' };\n");
        try w.print("const h1: Element = .{{ .tag = .h1, .desc = {s} }};\n", .{if (r.named) "&label" else "\"heading\""});
        if (r.copied) {
            try w.writeAll("const h2 = blk: { var h = h1; h.tag = .h2; ");
            if (r.suffix) try w.writeAll("h.desc = h.desc[2..]; ");
            try w.writeAll("break :blk h; };\n");
        } else try w.print("const h2: Element = .{{ .tag = .h2, .desc = h1.desc{s} }};\n", .{if (r.suffix) "[2..]" else ""});
        try w.writeAll("const Table = struct {\n    values: [2]Element,\n    fn init(v: struct { a: Element, b: Element }) Table {\n");
        if (r.indexed) {
            try w.writeAll("        var t: Table = undefined; t.values[0] = v.a; t.values[1] = v.b; return t;\n");
        } else try w.writeAll("        return .{ .values = .{ v.a, v.b } };\n");
        try w.writeAll("    }\n    fn get(t: *const Table, i: usize) Element { return t.values[i]; }\n};\n");
        try w.print("const all: Table = .init(.{{ .a = {s}, .b = {s} }});\n", .{ if (r.reversed) "h2" else "h1", if (r.reversed) "h1" else "h2" });
        try w.print("pub fn main() u8 {{\n    var i: usize = {d}; _ = &i;\n", .{@intFromBool(r.reversed)});
        try w.writeAll("    const x = all.get(i); const y = all.get(1 - i);\n    if (x.tag != .h1 or y.tag != .h2 or x.desc.len != 7 or x.desc[0] != 'h') return 1;\n");
        const offset: usize = if (r.suffix) 2 else 0;
        try w.print("    if (y.desc.len != {d} or y.desc[0] != '{c}') return 2;\n", .{ 7 - offset, "heading"[offset] });
        try w.print("    if (x.desc.ptr + {d} != y.desc.ptr) return 3;\n", .{offset});
        if (r.named) try w.writeAll("    if (x.desc.ptr != label[0..].ptr) return 4;\n");
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// SuperHTML keeps the original rows alongside an index built from their
// names. The index may get storage before the rows or after them.
const Attributes = packed struct(u5) {
    slice: bool,
    first: bool,
    reversed: bool,
    numeric: bool,
    explicit: bool,

    fn render(r: Attributes, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const Map = struct {{ keys: {s}const []const u8, len: usize }};\n", .{if (r.slice) "[]" else "[*]"});
        try w.print("const Item = struct {{ label: {s} }};\n", .{if (r.numeric) "u32" else "[]const u8"});
        try w.writeAll("const Named = struct { name: []const u8, items: []const Item = &.{} };\nconst Set = struct {\n");
        try w.writeAll(if (r.first) "    map: Map, list: []const Named,\n" else "    list: []const Named, map: Map,\n");
        try w.writeAll(
            \\    fn init(list: []const Named) Set {
            \\        var names: [list.len][]const u8 = undefined;
            \\        for (list, &names) |entry, *n| n.* = entry.name;
            \\        const done = names;
            \\        return .{ .list = list, .map = .{ .keys = &done, .len = done.len } };
            \\    }
            \\};
            \\const global: Set = .init(&.{
            \\
        );
        const empty = if (r.explicit) "    .{ .name = \"id\", .items = &.{} },\n" else "    .{ .name = \"id\" },\n";
        if (!r.reversed) try w.writeAll(empty);
        try w.print("    .{{ .name = \"cap\", .items = &.{{ .{{ .label = {s} }}, .{{ .label = {s} }} }} }},\n", .{ if (r.numeric) "17" else "\"on\"", if (r.numeric) "301" else "\"off\"" });
        if (r.reversed) try w.writeAll(empty);
        try w.print("}});\npub fn main() u8 {{\n    var k: usize = {d}; _ = &k;\n", .{@intFromBool(!r.reversed)});
        try w.writeAll("    if (global.map.len != 2 or global.map.keys[k].len != 3 or global.map.keys[1-k][1] != 'd') return 1;\n");
        try w.writeAll("    if (global.list[1-k].items.len != 0 or global.list[k].items.len != 2) return 2;\n");
        try w.print("    return if (global.list[k].items[1].label{s}) 42 else 3;\n}}\n", .{if (r.numeric) " == 301" else "[2] == 'f'"});
        return single(a, &source, 42);
    }
};

// A list keeps pointers in memory that a generic allocator returned through
// two calls. Each signature can spell the element type in its own way.
const Allocated = packed struct(u7) {
    elem: enum(u2) { pointer, constant, optional, value },
    alignment: enum(u2) { inferred, natural, fixed, selected },
    expanded: bool,
    listed: bool,
    imported: bool,

    fn render(r: Allocated, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const selected = r.alignment == .selected;
        const param, const forward, const given = if (selected) .{ ", comptime a: ?Align", ", a", ", null" } else .{ "", "", "" };
        const alignment = switch (r.alignment) {
            .inferred => "",
            .natural => "align(@alignOf(T)) ",
            .fixed => "align(8) ",
            .selected => "align(if (a) |x| x.bytes() else @alignOf(T)) ",
        };
        const base = if (r.imported) "dep.Rec" else "Rec";
        const elem = try a.print("{s}{s}", .{ switch (r.elem) {
            .pointer => "*",
            .constant => "*const ",
            .optional => "?*",
            .value => "",
        }, base });
        try w.writeAll(if (r.imported) "const dep = @import(\"dep.zig\");\n" else "const Rec = struct { v: u8 };\n");
        if (selected) try w.writeAll(
            \\const Align = enum(u8) {
            \\    one = 0,
            \\    eight = 3,
            \\    fn bytes(a: Align) usize {
            \\        return @as(usize, 1) << @backingInt(a);
            \\    }
            \\    fn of(comptime T: type) Align {
            \\        return if (@alignOf(T) == 1) .one else .eight;
            \\    }
            \\};
            \\
        );
        try w.print(
            \\const Error = error{{OutOfMemory}};
            \\var cells: [16]u8 align(8) = undefined;
            \\const Mem = struct {{
            \\    room: usize,
            \\    fn alloc(m: Mem, comptime T: type{0s}, n: usize) Error![]{1s}T {{
            \\        return m.inner(T{2s}, n);
            \\    }}
            \\    {3s}fn inner(m: Mem, comptime T: type{0s}, n: usize) Error![]{1s}T {{
            \\{4s}        const ptr: [*]{5s}T = @ptrCast(@alignCast(try m.raw(n * @sizeOf(T))));
            \\        return ptr[0..n];
            \\    }}
            \\    fn raw(m: Mem, size: usize) Error![*]u8 {{
            \\        if (size > m.room) return error.OutOfMemory;
            \\        return &cells;
            \\    }}
            \\}};
            \\
        , .{ param, alignment, forward, if (r.expanded) "inline " else "", if (selected) "        const k: Align = a orelse comptime .of(T);\n" else "", if (selected) "align(k.bytes()) " else alignment });
        if (r.listed) try w.print(
            \\fn List(comptime T: type) type {{
            \\    return struct {{
            \\        const Self = @This();
            \\        items: []T,
            \\        room: usize,
            \\        const empty: Self = .{{ .items = &.{{}}, .room = 0 }};
            \\        fn append(l: *Self, m: Mem, item: T) Error!void {{
            \\            const new = try m.alloc(T{s}, 2);
            \\            l.items = new;
            \\            l.items[1] = item;
            \\        }}
            \\    }};
            \\}}
            \\
        , .{given});
        try w.print("pub fn main() u8 {{\n    var r: {s} = .{{ .v = 40 }};\n    r.v += 1;\n    const small: Mem = .{{ .room = 1 }};\n    const m: Mem = .{{ .room = 16 }};\n", .{base});
        const item = if (r.elem == .value) "r" else "&r";
        if (r.listed) {
            try w.print("    var l: List({0s}) = .empty;\n    if (l.append(small, {1s})) |_| return 1 else |_| {{}}\n    if (l.items.len != 0) return 2;\n    l.append(m, {1s}) catch return 3;\n    const s = l.items;\n", .{ elem, item });
        } else {
            try w.print("    if (small.alloc({0s}{1s}, 2)) |_| return 1 else |_| {{}}\n    const s = m.alloc({0s}{1s}, 2) catch return 3;\n    s[1] = {2s};\n", .{ elem, given, item });
        }
        // A stored pointer sees the later write. A stored value does not.
        try w.print("    r.v += 1;\n    return s[1]{s}.v{s};\n}}\n", .{ if (r.elem == .optional) ".?" else "", if (r.elem == .value) " + 1" else "" });
        if (!r.imported) return single(a, &source, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "dep.zig", .bytes = "pub const Rec = struct { v: u8 };\n" };
        return .{ .files = files, .expected = 42 };
    }
};

// A generic list starts with an empty slice from a field default or a
// constant, then stores values or pointers of each container kind.
const Listed = packed struct(u8) {
    pointee: enum(u2) { record, enumeration, tagged, bare },
    shape: enum(u2) { value, pointer, constant, returned },
    empty: enum(u2) { default, constant_default, constant, literal },
    optional: bool,
    imported: bool,

    fn render(options: Listed, a: Allocator, _: Family) !Program {
        // Not supported yet: by-value lists of optional enums or unions, and
        // of an untagged union from another file. Test the simpler list there.
        var r = options;
        if (r.shape == .value and r.pointee != .record) r.optional = false;
        if (r.shape == .value and r.pointee == .bare) r.imported = false;
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const decl = switch (r.pointee) {
            .record => "const P = struct { v: u8 };\n",
            .enumeration => "const P = enum(u8) { low = 1, high = 42, _ };\n",
            .tagged => "const P = union(enum) { v: u8, none };\n",
            .bare => "const P = union { v: u8, w: u16 };\n",
        };
        if (r.imported) try w.writeAll("const P = @import(\"dep.zig\").P;\n") else try w.writeAll(decl);
        const elem = try a.print("{s}{s}P", .{ if (r.optional) "?" else "", switch (r.shape) {
            .value => "",
            .pointer, .returned => "*",
            .constant => "*const ",
        } });
        const defaulted = r.empty == .default or r.empty == .constant_default;
        try w.print(
            \\fn List(comptime T: type) type {{
            \\    return struct {{
            \\        const Self = @This();
            \\        items: []T{s},
            \\        len: usize = 0,
            \\
        , .{if (defaulted) " = &.{}" else ""});
        if (r.empty == .constant or r.empty == .constant_default) try w.print("        const empty: Self = .{{{s}}};\n", .{if (defaulted) "" else " .items = &.{} "});
        try w.writeAll(
            \\        fn reset(l: *Self, room: []T) void {
            \\            l.items = room;
            \\            l.len = 0;
            \\        }
            \\        fn append(l: *Self, item: T) error{Full}!void {
            \\            if (l.len == l.items.len) return error.Full;
            \\            l.items[l.len] = item;
            \\            l.len += 1;
            \\        }
            \\        fn last(l: *const Self) T {
            \\            return l.items[l.len - 1];
            \\        }
            \\    };
            \\}
            \\
        );
        if (r.shape == .returned) try w.writeAll(
            \\var cells: [32]u8 align(8) = undefined;
            \\fn take(comptime T: type, n: usize) error{Full}![]T {
            \\    if (n * @sizeOf(T) > cells.len) return error.Full;
            \\    const raw: [*]u8 = &cells;
            \\    const ptr: [*]T = @ptrCast(@alignCast(raw));
            \\    return ptr[0..n];
            \\}
            \\
        );
        const first, const second = if (r.pointee == .enumeration) .{ ".low", ".low" } else .{ ".{ .v = 1 }", ".{ .v = 2 }" };
        const change = if (r.pointee == .enumeration) "b = .high" else "b.v += 40";
        const address = if (r.shape == .value) "" else "&";
        const start = switch (r.empty) {
            .default => ".{}",
            .constant, .constant_default => ".empty",
            .literal => ".{ .items = &.{} }",
        };
        try w.print(
            \\pub fn main() u8 {{
            \\    var a: P = {0s};
            \\    var b: P = {1s};
            \\    _ = &a;
            \\    var l: List({2s}) = {3s};
            \\    if (l.items.len != 0 or l.len != 0) return 3;
            \\    if (l.append({4s}a)) |_| return 4 else |_| {{}}
            \\
        , .{ first, second, elem, start, address });
        if (r.shape == .returned)
            try w.print("    l.reset(take({s}, 2) catch return 5);\n", .{elem})
        else
            try w.print("    var room: [2]{s} = undefined;\n    l.reset(&room);\n", .{elem});
        try w.print("    l.append({s}a) catch return 6;\n", .{address});
        // A pointer sees this write after it is stored. A value must see it before.
        if (r.shape == .value) try w.print("    {s};\n", .{change});
        try w.print("    l.append({s}b) catch return 7;\n    if (l.append({s}a)) |_| return 8 else |_| {{}}\n", .{ address, address });
        if (r.shape != .value) try w.print("    {s};\n", .{change});
        try w.print("    const p = l.last(){s};\n", .{if (r.optional) " orelse return 9" else ""});
        try w.print("    return {s};\n}}\n", .{if (r.pointee == .enumeration) (if (r.shape == .value) "@backingInt(p)" else "@backingInt(p.*)") else "p.v"});
        if (!r.imported) return single(a, &source, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "dep.zig", .bytes = try a.printSentinel("pub {s}", .{decl}, 0) };
        return .{ .files = files, .expected = 42 };
    }
};

// A type function takes the length of a constant array. The array can stand
// beside the type, in a container reached through @This(), or in another file.
const Measured = packed struct(u7) {
    scope: enum(u2) { file, member, self, imported },
    use: enum(u2) { literal, sized, parameter, returned },
    computed: bool,
    bytes: bool,
    scaled: bool,

    fn render(r: Measured, a: Allocator, _: Family) !Program {
        var types: Io.Writer.Allocating = .init(a);
        var source: Io.Writer.Allocating = .init(a);
        const imported = r.scope == .imported;
        const w = if (imported) &types.writer else &source.writer;
        try w.writeAll("const Cell = struct { n: u8 };\n");
        if (!r.bytes) try w.writeAll("fn Row(comptime len: usize) type {\n    return [len]Cell;\n}\n");
        try w.print("fn Table(comptime len: usize) type {{\n    return struct {{ {s}, pad: usize = 0 }};\n}}\n", .{
            if (r.bytes) "bytes: [len]u8 = @splat(19)" else "header: ?Row(len) = null",
        });
        const contained = r.scope == .member or r.scope == .self;
        if (contained) try w.writeAll("const Loc = struct {\n");
        if (r.scope == .self) try w.writeAll("    const Self = @This();\n");
        const access = if (imported) "pub " else "";
        try w.print("{s}const header = {s};\n{s}const T = Table({s}header.len{s});\n", .{
            access,
            if (r.computed)
                "b: {\n    var h: [3]Cell = undefined;\n    for (0..3) |i| h[i] = .{ .n = i * 9 + 1 };\n    break :b h;\n}"
            else
                "[_]Cell{ .{ .n = 1 }, .{ .n = 10 }, .{ .n = 19 } }",
            access,
            if (r.scope == .self) "Self." else "",
            if (r.scaled) " * 5" else "",
        });
        if (contained) try w.writeAll("};\n");
        const out = &source.writer;
        if (imported) try out.writeAll("const dep = @import(\"dep.zig\");\n");
        const path = if (imported) "dep." else if (contained) "Loc." else "";
        // A scaled row can't hold the header, so its length shows in its size.
        const filled = !r.bytes and !r.scaled;
        const init = if (filled) try a.print(".{{ .header = {s}header, .pad = 23 }}", .{path}) else ".{ .pad = 23 }";
        const read = if (r.bytes) "t.bytes[n]" else if (r.scaled) "(if (t.header == null) 19 else n)" else "t.header.?[n].n";
        switch (r.use) {
            .parameter => try out.print("fn read(t: {s}T, n: usize) usize {{\n    return t.pad + {s};\n}}\n", .{ path, read }),
            .returned => try out.print("fn make(n: usize) {s}T {{\n    var t: {s}T = {s};\n    t.pad += n;\n    return t;\n}}\n", .{ path, path, init }),
            .literal, .sized => {},
        }
        try out.writeAll("pub fn main() u8 {\n    var n: usize = 2;\n    _ = &n;\n");
        const size: u8 = if (r.scaled) 24 else 16;
        switch (r.use) {
            .literal => try out.print("    const t: {s}T = {s};\n    return @intCast(t.pad + {s});\n}}\n", .{ path, init, read }),
            .sized => try out.print("    return if (@sizeOf({s}T) == {d} and @alignOf({s}T) == 8) 42 else 1;\n}}\n", .{ path, size, path }),
            .parameter => try out.print("    return @intCast(read({s}, n));\n}}\n", .{init}),
            .returned => try out.print("    const t = make(n);\n    if (@sizeOf(@TypeOf(t)) != {d}) return 2;\n    return @intCast(t.pad + {s} - n);\n}}\n", .{ size, read }),
        }
        if (!imported) return single(a, &source, 42);
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "dep.zig", .bytes = try types.toOwnedSliceSentinel(0) };
        return .{ .files = files, .expected = 42 };
    }
};

// An `inline for` captures each row by value. Its slices have the addresses
// that indexing the array gives, and two views of one backing keep their
// distance. `k` and `j` hold equal bytes at different addresses.
const InlineRows = packed struct(u7) {
    shape: enum(u2) { partial, whole, optional, nested },
    source: enum(u2) { unnamed, literal, named, mixed },
    use: enum(u2) { distance, index, argument, repeated },
    returned: bool,

    fn render(r: InlineRows, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const fields, const second = switch (r.shape) {
            .partial, .whole => .{ "a: []const u8, b: []const u8", ".b" },
            .optional => .{ "a: []const u8, b: ?[]const u8", ".b.?" },
            .nested => .{ "a: []const u8, i: struct { b: []const u8 }", ".i.b" },
        };
        const row = switch (r.shape) {
            .partial, .optional => ".{ .a = v[0..2], .b = v[3..] }",
            .whole => ".{ .a = v, .b = v[3..] }",
            .nested => ".{ .a = v[0..2], .i = .{ .b = v[3..] } }",
        };
        const one, const two = switch (r.source) {
            // bs cannot yet view unnamed bytes that are not a string as an optional.
            .unnamed => if (r.shape == .optional) .{ "t", "u" } else .{ "&.{ 7, 8, 9, 10, 11 }", "&.{ 1, 2, 3, 4, 5 }" },
            .literal => .{ "\"ab=cd\"", "\"x=yzw\"" },
            .named => .{ "&k", "&j" },
            .mixed => .{ "&k", "\"x=yzw\"" },
        };
        try w.print("const P = struct {{ {s} }};\n", .{fields});
        try w.writeAll("const k: [5]u8 = .{ 7, 8, 9, 10, 11 };\nconst j: [5]u8 = .{ 7, 8, 9, 10, 11 };\nconst t = \"ab=cd\";\nconst u = \"x=yzw\";\n");
        try w.print("fn row(v: []const u8) P {{ return {s}; }}\n", .{row});
        if (r.returned) {
            try w.print("fn rows() [2]P {{ return .{{ row({s}), row({s}) }}; }}\n", .{ one, two });
            // Another table holds the same literals first.
            try w.writeAll("fn names() [2][]const u8 { return .{ \"ab=cd\", \"x=yzw\" }; }\n");
        } else try w.print("const r = [_]P{{ row({s}), row({s}) }};\n", .{ one, two });
        if (r.use == .argument) try w.writeAll("fn known(comptime v: []const u8) usize { return v.len; }\n");
        try w.writeAll("pub fn main() u8 {\n");
        if (r.returned) try w.writeAll("const n = comptime names();\nif (n[1].len != 5) return 9;\nconst r = comptime rows();\n");
        switch (r.use) {
            .distance => try w.print("inline for (r) |p| if (p{s}.ptr != p.a.ptr + 3) return 1;\n", .{second}),
            .index => try w.print("inline for (r, 0..) |p, i| if (p.a.ptr != r[i].a.ptr or p{0s}.ptr != r[i]{0s}.ptr) return 1;\n", .{second}),
            .argument => try w.print("inline for (r, 0..) |p, i| if (known(p.a) != {d} or p.a.ptr != r[i].a.ptr) return 1;\n", .{@as(u8, if (r.shape == .whole) 5 else 2)}),
            .repeated => try w.writeAll(
                \\var q: [2][*]const u8 = undefined;
                \\inline for (r, 0..) |p, i| q[i] = p.a.ptr;
                \\for (r, q) |p, x| if (p.a.ptr != x) return 1;
                \\
            ),
        }
        if (r.source == .named or r.source == .mixed) try w.writeAll("inline for (r, 0..) |p, i| if (i == 0 and p.a.ptr != k[0..].ptr) return 2;\n");
        if (r.source == .named) try w.writeAll("inline for (r, 0..) |p, i| if (i == 1 and p.a.ptr != j[0..].ptr) return 3;\n");
        try w.writeAll("return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// Each call owns an array with a runtime element, and each variable owns its
// copy of a constant. Neither may share the constant's static storage.
const Private = packed struct(u4) {
    record: bool,
    runtime: bool,
    copied: bool,
    typed: bool,

    fn render(r: Private, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print("const T = {s};\n", .{if (r.record) "struct { x: u32 }" else "u32"});
        const x = if (r.record) ".x" else "";
        try w.print("fn sum(s: []const T) u32 {{ return s[0]{0s} + s[1]{0s}; }}\n", .{x});
        try w.writeAll("fn run(n: u32) u32 {\n");
        const head = if (r.runtime) "n + 1" else "3";
        const items = if (r.record) try a.print(".{{ .x = {s} }}, .{{ .x = 5 }}", .{head}) else try a.print("{s}, 5", .{head});
        try w.print("    const r{s} = {s}{{ {s} }};\n", .{ if (r.typed) ": [2]T" else "", if (r.typed) "." else "[_]T", items });
        if (r.copied) try w.print("    var m = r;\n    m[1]{s} += n;\n", .{x});
        // The inner calls build and change their own arrays before this read.
        try w.writeAll("    const inner = if (n == 0) 0 else run(n - 1);\n");
        try w.print("    return inner + sum(&r){s};\n}}\npub fn main() u8 {{ return @intCast(run(2)); }}\n", .{if (r.copied) " + sum(&m)" else ""});
        var expected: u8 = 0;
        for (0..3) |n| {
            const total: u8 = @intCast(if (r.runtime) n + 6 else 8);
            expected += total;
            if (r.copied) expected += total + @as(u8, @intCast(n));
        }
        return single(a, &source, expected);
    }
};

// An inferred `var r = &h` holds h's address, never a copy of h. Writes show
// through both names, and assigning r moves the variable, not the struct.
const Rebound = packed struct(u8) {
    form: enum(u2) { plain, ext, nested, generic },
    use: enum(u2) { field, copy, call, inferred },
    rebind: enum(u2) { none, direct, branch, swap },
    constant: bool,
    saved: bool,

    fn render(r: Rebound, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(switch (r.form) {
            .plain => "const T = struct { pad: u8 = 1, x: u32 };\n",
            .ext => "const T = extern struct { pad: u8 = 1, x: u32 };\n",
            .nested => "const T = struct { pad: u8 = 1, i: struct { x: u32 } };\n",
            .generic => "fn Make(comptime X: type) type { return struct { pad: u8 = 1, x: X }; }\nconst T = Make(u32);\n",
        });
        const x = if (r.form == .nested) "i.x" else "x";
        try w.print("noinline fn call(p: *const T) u32 {{ return p.{0s}; }}\nfn inferred(p: anytype) u32 {{ return p.{0s}; }}\n", .{x});
        try w.writeAll("fn run(n: u32) u32 {\n");
        const init = if (r.form == .nested) ".i = .{ .x = n + " else ".x = n + ";
        const end = if (r.form == .nested) " }" else "";
        const kind = if (r.constant) "const" else "var";
        try w.print("    {0s} h: T = .{{ {1s}2{2s} }};\n    {0s} k: T = .{{ {1s}9{2s} }};\n", .{ kind, init, end });
        try w.writeAll("    var r = &h;\n");
        if (r.rebind == .none) try w.writeAll("    _ = &r;\n");
        if (r.saved) try w.writeAll("    const t = r;\n");
        if (!r.constant) try w.print("    r.{0s} += 10;\n    h.{0s} += 1;\n    k.{0s} += 1;\n", .{x});
        try w.writeAll(switch (r.rebind) {
            .none => "",
            .direct => "    r = &k;\n",
            .branch => "    if (n == 3) r = &k;\n",
            .swap => "    var q = &k;\n    const old = r;\n    r = q;\n    q = old;\n",
        });
        if (!r.constant) try w.print("    r.{s} += 2;\n", .{x});
        try w.writeAll("    const got = ");
        switch (r.use) {
            .field => try w.print("r.{s};\n", .{x}),
            .copy => try w.print("(r.*).{s};\n", .{x}),
            .call => try w.writeAll("call(r);\n"),
            .inferred => try w.writeAll("inferred(r);\n"),
        }
        try w.print("    return got + h.{0s} * 3 + k.{0s} * 5", .{x});
        if (r.saved) try w.print(" + t.{s} * 7", .{x});
        if (r.rebind == .swap) try w.print(" + q.{s} * 11", .{x});
        try w.writeAll(";\n}\npub fn main() u8 { return @truncate(run(3) * 13 + run(4)); }\n");
        return single(a, &source, @truncate(r.model(3) * 13 + r.model(4)));
    }

    fn model(r: Rebound, n: u32) u32 {
        const moved = switch (r.rebind) {
            .none => false,
            .direct, .swap => true,
            .branch => n == 3,
        };
        const change: u32 = if (r.constant) 0 else 1;
        const h = n + 2 + change * @as(u32, if (moved) 11 else 13);
        const k = n + 9 + change * @as(u32, if (moved) 3 else 1);
        var sum = (if (moved) k else h) + h * 3 + k * 5;
        if (r.saved) sum += h * 7;
        if (r.rebind == .swap) sum += h * 11;
        return sum;
    }
};

// A type query reads the fields of a literal that another call's frame wrote.
// A field known at comptime takes no space, even when a `var` holds the same
// constants and does.
const AnonymousArg = packed struct(u8) {
    field: enum(u3) { array, optional_enum, optional, tagged, slice, callback, nested, enumeration },
    known: bool,
    second: bool,
    evaluated: bool,
    use: enum(u2) { direct, named, forwarded, field },

    const Field = struct { ty: []const u8, init: []const u8, read: []const u8, size: u32, alignment: u32 };

    fn info(r: AnonymousArg) Field {
        return switch (r.field) {
            .array => .{ .ty = ": [2]u16", .init = ".{ 7, 9 }", .read = "v.b[1] == 9", .size = 4, .alignment = 2 },
            .optional_enum => .{ .ty = ": ?E", .init = ".c", .read = "v.b.? == .c", .size = 2, .alignment = 1 },
            .optional => .{ .ty = ": ?u32", .init = "6", .read = "v.b.? == 6", .size = 8, .alignment = 4 },
            // A payload read at run time keeps the whole union a runtime field.
            .tagged => .{ .ty = ": U", .init = ".{ .n = q }", .read = "v.b.n == 5", .size = 8, .alignment = 4 },
            .slice => .{ .ty = ": []const S", .init = "&rows", .read = "v.b.len == 2 and v.b[1].x == 5", .size = 16, .alignment = 8 },
            .callback => .{ .ty = ": *const fn () u32", .init = "&two", .read = "@as(*const fn () u32, v.b)() == 2", .size = 8, .alignment = 8 },
            .nested => if (r.known)
                .{ .ty = "", .init = ".{ .c = @as(u32, 5), .d = @as(u8, 3) }", .read = "v.b.c == 5 and v.b.d == 3", .size = 8, .alignment = 4 }
            else
                .{ .ty = "", .init = ".{ .c = q, .d = w }", .read = "v.b.c == 5 and v.b.d == 3", .size = 8, .alignment = 4 },
            .enumeration => .{ .ty = ": E", .init = ".b", .read = "v.b == .b", .size = 1, .alignment = 1 },
        };
    }

    fn render(r: AnonymousArg, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const item = r.info();
        try w.writeAll(
            \\const E = enum(u8) { a, b, c };
            \\const U = union(enum) { n: u32, none };
            \\const S = struct { x: u16, y: u16 = 3 };
            \\fn two() u32 { return 2; }
            \\fn measure(comptime T: type) usize {
            \\    return @sizeOf(T) * 100 + @alignOf(T) * 10 + @typeInfo(T).@"struct".field_names.len;
            \\}
            \\fn outer(comptime T: type) usize { return measure(T); }
            \\fn field(comptime T: type) usize { return @sizeOf(@FieldType(T, "b")) * 100 + @alignOf(@FieldType(T, "b")); }
            \\pub fn main() u8 {
            \\    var q: u32 = 5; _ = &q; var w: u8 = 3; _ = &w;
            \\
        );
        if (r.field == .slice) try w.writeAll("    var rows: [2]S = .{ .{ .x = 4 }, .{ .x = 5 } }; _ = &rows;\n");
        // Nested literals have no name to spell, so they stay in place.
        const operand = if (r.field == .nested) item.init else "r";
        if (r.field != .nested) try w.print("    {s} r{s} = {s};{s}\n", .{ if (r.known) "const" else "var", item.ty, item.init, if (r.known) "" else " _ = &r;" });
        try w.print("    const v = .{{ .b = {s}{s} }};\n", .{ operand, if (r.second) ", .a = w" else "" });
        if (r.use == .named) try w.writeAll("    const T = @TypeOf(v);\n");
        const call = switch (r.use) {
            .direct => "measure(@TypeOf(v))",
            .named => "measure(T)",
            .forwarded => "outer(@TypeOf(v))",
            .field => "field(@TypeOf(v))",
        };
        const fixed = r.known and r.field != .tagged and r.field != .slice;
        const extra: u32 = @intFromBool(r.second);
        const alignment: u32 = if (fixed) 1 else item.alignment;
        const size: u32 = if (fixed) extra else std.mem.alignForward(u32, item.size + extra, item.alignment);
        // The type of a field stays the same whether or not its value is known.
        const nested_known = r.field == .nested and fixed;
        const expected: u32 = if (r.use != .field)
            size * 100 + alignment * 10 + 1 + extra
        else if (nested_known) 1 else item.size * 100 + item.alignment;
        try w.print("    if ({s}{s} != {d}) return 1;\n    if (!({s})) return 2;\n    return 42;\n}}\n", .{ if (r.evaluated) "comptime " else "", call, expected, item.read });
        return single(a, &source, 42);
    }
};

// Revo passes the address of its register slice to a helper. The slice comes
// from a field in the file that re-exports the element, so the field and the
// helper's parameter can hold different views of one declaration.
const SliceAddress = packed struct(u8) {
    element: enum(u2) { record, ext, tagged, cyclic },
    origin: enum(u2) { local, alias, twice, beside },
    source: enum(u2) { range, tail, field, copy },
    use: enum(u2) { replace, read, loop, swap },

    fn render(r: SliceAddress, a: Allocator, _: Family) !Program {
        const value = switch (r.element) {
            .record => "pub const Value = struct { bits: u64 };\n",
            .ext => "pub const Value = extern struct { bits: u64 };\n",
            .tagged => "pub const Value = union(enum) { bits: u64, none };\n",
            .cyclic => "pub const Value = extern struct {\n    bits: u64,\n    pub fn first(v: Value, f: *vm.Fiber) bool { return f.r[0].bits == v.bits; }\n};\n",
        };
        const fiber = "pub const Fiber = struct { r: []Value, len: usize };\n";
        const step = switch (r.use) {
            .replace => "pub fn step(p: *[]Value) void { p.* = p.*[1..]; }\n",
            .read => "pub fn step(p: *const []Value) u64 { return p.len * 10 + p.*[1].bits; }\n",
            .loop => "pub fn step(p: *[]Value) ?Value {\n    if (p.len == 0) return null;\n    const v = p.*[0];\n    p.* = p.*[1..];\n    return v;\n}\n",
            .swap => "pub fn step(p: *[]Value, q: *[]Value) void {\n    const t = p.*;\n    p.* = q.*;\n    q.* = t;\n}\n",
        };
        var root: Io.Writer.Allocating = .init(a);
        const w = &root.writer;
        if (r.origin == .local) {
            try w.print("{s}const vm = struct {{ {s} }};\n", .{ value, std.mem.trimEnd(u8, fiber, "\n") });
        } else try w.writeAll("const vm = @import(\"vm.zig\");\nconst Value = vm.Value;\n");
        const call = if (r.origin == .beside) "vm.step" else "step";
        if (r.origin != .beside) try w.writeAll(step);
        try w.writeAll("fn run(f: *vm.Fiber) u64 {\n");
        const regs = if (r.source == .field) "f.r" else "regs";
        try w.writeAll(switch (r.source) {
            .range => "    var regs = f.r[0..f.len];\n",
            .tail => "    var regs = f.r[1..];\n",
            .field => "",
            .copy => "    const g = f.*;\n    var regs = g.r;\n",
        });
        switch (r.use) {
            .replace => try w.print("    {s}(&{1s});\n    return {1s}.len * 10 + {1s}[0].bits;\n", .{ call, regs }),
            .read => try w.print("    const got = {s}(&{1s});\n    {1s} = {1s}[1..];\n    return got + {1s}.len;\n", .{ call, regs }),
            .loop => try w.print("    var sum: u64 = 0;\n    while ({s}(&{s})) |v| sum = sum * 3 + v.bits;\n    return sum;\n", .{ call, regs }),
            .swap => try w.print("    var other = f.r[2..];\n    {s}(&{1s}, &other);\n    return {1s}.len * 100 + other.len * 10 + {1s}[0].bits;\n", .{ call, regs }),
        }
        try w.writeAll("}\npub fn main() u8 {\n    var b = [_]Value{ .{ .bits = 1 }, .{ .bits = 2 }, .{ .bits = 4 } };\n    var f: vm.Fiber = .{ .r = &b, .len = 3 };\n    return @intCast(run(&f));\n}\n");
        const items: []const u8 = if (r.source == .tail) &.{ 2, 4 } else &.{ 1, 2, 4 };
        const count: u8 = @intCast(items.len);
        const expected: u8 = switch (r.use) {
            .replace => (count - 1) * 10 + items[1],
            .read => count * 10 + items[1] + count - 1,
            .loop => sum: {
                var sum: u8 = 0;
                for (items) |item| sum = sum * 3 + item;
                break :sum sum;
            },
            .swap => 100 + count * 10 + 4,
        };
        if (r.origin == .local) return single(a, &root, expected);
        const mem = try a.printSentinel("{s}{s}", .{ if (r.element == .cyclic) "const vm = @import(\"vm.zig\");\n" else "", value }, 0);
        const vm = try a.printSentinel("pub const Value = @import(\"{s}.zig\").Value;\n{s}{s}", .{ if (r.origin == .twice) "names" else "mem", fiber, if (r.origin == .beside) step else "" }, 0);
        return .{ .files = try a.dupe(File, &.{
            .{ .path = "root.zig", .bytes = try root.toOwnedSliceSentinel(0) },
            .{ .path = "vm.zig", .bytes = vm },
            .{ .path = "names.zig", .bytes = "pub const Value = @import(\"mem.zig\").Value;\n" },
            .{ .path = "mem.zig", .bytes = mem },
        }), .expected = expected };
    }
};

// One loop can both stop on its own and leave the block around it. Only a stop
// or exhaustion reaches the rest of the block, and only exhaustion runs an
// else. The exit can cross an enclosing loop, and every edge runs the block's
// cleanup once.
const Escaping = packed struct(u7) {
    result: enum(u2) { none, scalar, record, absent },
    nested: bool,
    stops: bool,
    otherwise: bool,
    cleanup: bool,
    evaluated: bool,

    // 9 stops the loop and 5 leaves the block.
    const inputs = [_][]const u8{ &.{ 1, 5, 9 }, &.{ 2, 9, 5 }, &.{1} };
    const rounds = 2;

    fn render(r: Escaping, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        if (r.result == .record) try w.writeAll("const Pair = struct { a: u32, b: u32 };\n");
        try w.writeAll("fn run(items: []const u8) u32 {\n    var sum: u32 = 0;\n    var hits: u32 = 0;\n    hits += 1;\n    ");
        try w.writeAll(switch (r.result) {
            .none => "out: {\n",
            .scalar => "const got: u32 = out: {\n",
            .record => "const got: Pair = out: {\n",
            .absent => "const got: ?u32 = out: {\n",
        });
        // The enclosing cleanup must see the writes of whichever exit ran. A
        // record's exits do not support one yet, so the caller's scope has it.
        const inside = r.cleanup and r.result != .record;
        if (inside) try w.writeAll("        defer hits += 3;\n");
        if (r.nested) try w.print("        for (0..{d}) |round| {{\n", .{rounds});
        try w.writeAll("        for (items) |item| {\n");
        if (r.stops) try w.writeAll("            if (item == 9) break;\n");
        try w.print("            if (item == 5) break :out{s};\n            sum += item;\n        }}", .{switch (r.result) {
            .none => "",
            .scalar => " sum + 40",
            .record => " .{ .a = sum, .b = 30 }",
            .absent => " sum",
        }});
        try w.writeAll(if (r.otherwise) " else {\n            hits += 5;\n        }\n" else "\n");
        if (r.nested) try w.writeAll("        sum += @intCast(round + 1);\n        }\n");
        try w.writeAll(switch (r.result) {
            .none => "    }\n",
            .scalar => "        break :out sum * 2;\n    };\n",
            .record => "        break :out .{ .a = 7, .b = sum };\n    };\n",
            .absent => "        break :out null;\n    };\n",
        });
        if (r.cleanup and !inside) try w.writeAll("    hits += 3;\n");
        try w.print("    return sum + hits * 2{s};\n}}\npub fn main() u8 {{\n    var total: u32 = 0;\n", .{switch (r.result) {
            .none => "",
            .scalar => " + got",
            .record => " + got.a * 2 + got.b",
            .absent => " + (got orelse 50)",
        }});
        for (inputs) |items| {
            try w.print("    total = total * 3 + {s}run(&.{{ ", .{if (r.evaluated) "comptime " else ""});
            for (items) |item| try w.print("{d}, ", .{item});
            try w.writeAll("});\n");
        }
        try w.writeAll("    return @truncate(total);\n}\n");
        var total: u32 = 0;
        for (inputs) |items| total = total * 3 + r.model(items);
        return single(a, &source, @truncate(total));
    }

    fn model(r: Escaping, items: []const u8) u32 {
        var sum: u32 = 0;
        var hits: u32 = 1;
        const left = out: {
            for (0..if (r.nested) rounds else 1) |round| {
                const stopped = for (items) |item| {
                    if (r.stops and item == 9) break true;
                    if (item == 5) break :out true;
                    sum += item;
                } else false;
                if (r.otherwise and !stopped) hits += 5;
                if (r.nested) sum += @intCast(round + 1);
            }
            break :out false;
        };
        if (r.cleanup) hits += 3;
        return sum + hits * 2 + switch (r.result) {
            .none => 0,
            .scalar => if (left) sum + 40 else sum * 2,
            .record => if (left) sum * 2 + 30 else 14 + sum,
            .absent => if (left) sum else 50,
        };
    }
};

// Values and pointers of a tagged union that a type function returns. Two
// instances share one declaration, so their payloads must not mix.
const ReturnedUnion = packed struct(u6) {
    payload: bool,
    path: enum(u2) { call, constant, namespace, named },
    use: enum(u3) { local, pointer, literal, value_parameter, pointer_parameter, literal_parameter, result, method },

    fn render(r: ReturnedUnion, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const open, const close = if (r.path == .named) .{ "const U = ", "    return U;\n" } else .{ "return ", "" };
        if (r.path == .namespace) try w.writeAll("const N = struct {\n");
        try w.print("pub fn G(comptime T: type) type {{\n    {s}union(enum) {{\n        a: T,\n        b,\n", .{open});
        try w.writeAll("        pub fn get(u: @This()) T {\n            return switch (u) { .a => |n| n, .b => 1 };\n        }\n");
        try w.print("        pub fn set(u: *@This(), n: T) void {{\n            u.* = .{{ .a = n }};\n        }}\n    }};\n{s}}}\n", .{close});
        if (r.path == .namespace) try w.writeAll("};\n");
        const instances = [_]struct { []const u8, u16 }{ .{ "u8", 40 }, .{ "u16", 400 } };
        for (instances) |instance| {
            const int, const number = instance;
            const call = try a.print("{s}G({s})", .{ if (r.path == .namespace) "N." else "", int });
            const ty = if (r.path == .constant) try a.print("A_{s}", .{int}) else call;
            if (r.path == .constant) try w.print("const {s} = {s};\n", .{ ty, call });
            const value = if (r.payload) try a.print(".{{ .a = {d} }}", .{number}) else ".b";
            const other = if (r.payload) ".b" else ".{ .a = 9 }";
            const arms = "{ .a => |n| n, .b => 1 }";
            switch (r.use) {
                .value_parameter => try w.print("fn view_{s}(u: {s}) {0s} {{\n    return switch (u) {s};\n}}\n", .{ int, ty, arms }),
                .literal_parameter => try w.print("fn view_{s}(p: *const {s}) {0s} {{\n    return switch (p.*) {s};\n}}\n", .{ int, ty, arms }),
                .pointer_parameter => try w.print("fn put_{s}(p: *{s}) void {{\n    p.* = {s};\n}}\n", .{ int, ty, value }),
                .result => try w.print("fn make_{s}() {s} {{\n    return {s};\n}}\n", .{ int, ty, value }),
                else => {},
            }
            try w.print("fn read_{s}() {0s} {{\n", .{int});
            switch (r.use) {
                .local => try w.print("    var x: {s} = {s};\n    x = {s};\n    const y = x;\n    x = {1s};\n    return switch (y) {s};\n", .{ ty, other, value, arms }),
                .pointer => try w.print("    var x: {s} = {s};\n    const p: *{0s} = &x;\n    x = {s};\n    return switch (p.*) {s};\n", .{ ty, other, value, arms }),
                .literal => try w.print("    const p: *const {s} = &{s};\n    return switch (p.*) {s};\n", .{ ty, value, arms }),
                .value_parameter => try w.print("    return view_{s}({s});\n", .{ int, value }),
                .literal_parameter => try w.print("    return view_{s}(&{s});\n", .{ int, value }),
                .pointer_parameter => try w.print("    var x: {s} = {s};\n    put_{s}(&x);\n    return switch (x) {s};\n", .{ ty, other, int, arms }),
                .result => try w.print("    const x: {s} = make_{s}();\n    return switch (x) {s};\n", .{ ty, int, arms }),
                .method => try w.print("    var x: {s} = .b;\n{s}    return x.get();\n", .{ ty, if (r.payload) try a.print("    x.set({d});\n", .{number}) else "    _ = &x;\n" }),
            }
            try w.writeAll("}\n");
        }
        try w.writeAll("pub fn main() u8 {\n");
        for (instances, 1..) |instance, n| try w.print("    if (read_{s}() != {d}) return {d};\n", .{ instance[0], if (r.payload) instance[1] else 1, n });
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// A guarded break can supply its block's value with another conditional whose
// recovery stores to an outer variable. The store happens only on that path,
// so every join on the way out carries it beside the value.
const Recovering = packed struct(u7) {
    outer: enum(u2) { failure, absence, always, branch },
    inner: enum(u2) { failure, absence, block, guarded },
    last: bool,
    optional: bool,
    chained: bool,

    // One modulo 4 fails or is absent. Only inputs below 8 take the first break.
    const inputs = [_]u32{ 1, 2, 5, 9, 13 };

    fn render(r: Recovering, a: Allocator, _: Family) !Program {
        const storing = switch (r.inner) {
            .failure => "read(b + 4) catch inner: { sum += 3; break :inner sum; }",
            .absence => "find(b + 4) orelse inner: { sum += 3; break :inner sum; }",
            .block => "inner: { sum += 3; break :inner sum; }",
            .guarded => "read(b + 4) catch inner: { if (b == 5) break :inner 2; sum += 3; break :inner sum; }",
        };
        const plain = if (r.optional) "null" else "7";
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(
            \\fn read(n: u32) error{Odd}!u32 {
            \\    return if (n % 4 == 1) error.Odd else n;
            \\}
            \\fn find(n: u32) ?u32 {
            \\    return if (n % 4 == 1) null else n;
            \\}
            \\fn run(b: u32) u32 {
            \\    var sum: u32 = 1;
            \\
        );
        try w.print("    const got: {s}u32 = {s}outer: {{\n        if (b < 8) break :outer {s};\n", .{
            if (r.optional) "?" else "",
            switch (r.outer) {
                .failure => "read(b) catch ",
                .absence => "find(b) orelse ",
                .always => "",
                .branch => "if (b % 4 == 1) ",
            },
            if (r.last) plain else storing,
        });
        if (r.chained) try w.writeAll("        if (b == 13) break :outer 4;\n");
        try w.print("        break :outer {s};\n    }}{s};\n    return sum * 5 + {s};\n}}\n", .{
            if (r.last) storing else plain,
            if (r.outer == .branch) " else b" else "",
            if (r.optional) "(got orelse 50)" else "got",
        });
        try w.writeAll("pub fn main() u8 {\n    var total: u32 = comptime run(5) + run(9);\n    for ([_]u32{ ");
        for (inputs) |b| try w.print("{d}, ", .{b});
        try w.writeAll("}) |b| total = total * 3 + run(b);\n    return @truncate(total);\n}\n");
        var total = r.model(5) + r.model(9);
        for (inputs) |b| total = total * 3 + r.model(b);
        return single(a, &source, @truncate(total));
    }

    fn model(r: Recovering, b: u32) u32 {
        const odd = b % 4 == 1;
        if (r.outer != .always and !odd) return 5 + b;
        const first = b < 8;
        if (r.chained and b == 13) return 5 + 4;
        if (first == r.last) return 5 + @as(u32, if (r.optional) 50 else 7);
        return switch (r.inner) {
            .failure, .absence => if (odd) 4 * 5 + 4 else 5 + b + 4,
            .block => 4 * 5 + 4,
            .guarded => if (!odd) 5 + b + 4 else if (b == 5) 5 + 2 else 4 * 5 + 4,
        };
    }
};

// A catch can break with an enum or leave the function. A known-false
// condition removes the only value break without changing the success path.
const EnumCatch = packed struct(u6) {
    guard: enum(u2) { never, runtime, known, field },
    generic: bool,
    local: bool,
    qualified: bool,
    wide: bool,

    fn render(r: EnumCatch, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(if (r.wide) "const E = enum(u16) { x = 3, y = 513 };\n" else "const E = enum { x, y };\n");
        try w.writeAll("const S = struct { b: E };\n");
        try w.print("fn get({s}n: u8) !{s} {{\n", .{ if (r.generic) "T: type, " else "", if (r.generic) "T" else "E" });
        try w.writeAll("    if (n > 5) return error.End;\n    return if (n == 2) .y else .x;\n}\n");
        try w.print("fn run({s}n: u8) !{s} {{\n", .{ if (r.generic) "T: type, " else "", if (r.generic) "T" else "S" });
        if (r.local) try w.writeAll("    const b: E = ") else try w.print("    var v: {s} = undefined;\n    v.b = ", .{if (r.generic) "T" else "S"});
        try w.print("get({s}n) catch |err| blk: {{\n        if ({s}) break :blk {s}x;\n        return err;\n    }};\n", .{
            if (r.generic) "E, " else "",
            switch (r.guard) {
                .never => "false",
                .runtime => "n == 6",
                .known => "true",
                .field => "@hasField(S, \"missing\")",
            },
            if (r.qualified) "E." else ".",
        });
        try w.writeAll(if (r.local) "    return .{ .b = b };\n}\n" else "    return v;\n}\n");
        try w.print("fn check(n: u8) u8 {{\n    const v = run({s}n) catch |e| return if (e == error.End) 7 else 9;\n", .{if (r.generic) "S, " else ""});
        try w.writeAll("    return if (v.b == .y) 2 else 1;\n}\npub fn main() u8 { return check(2) + 3 * check(6) + 11 * check(7); }\n");
        const six: u8 = if (r.guard == .runtime or r.guard == .known) 1 else 7;
        const seven: u8 = if (r.guard == .known) 1 else 7;
        return single(a, &source, 2 + 3 * six + 11 * seven);
    }
};

// A handler writes an outer variable, then guards decide between breaking
// with a value and leaving the function. A defer reads the write on both exits.
const WrittenCatch = packed struct(u7) {
    payload: enum(u2) { integer, tag, boolean, wider },
    guards: enum(u2) { one, two, spaced, trailing },
    captured: bool,
    bound: bool,
    observed: bool,

    // Above 5 fails, 7 takes the first guard and 8 the second.
    const inputs = [_]u32{ 2, 6, 7, 8 };

    fn render(r: WrittenCatch, a: Allocator, _: Family) !Program {
        return r.write(a, "");
    }

    fn write(r: WrittenCatch, a: Allocator, modifier: []const u8) !Program {
        const ty, const present, const early, const late, const value = switch (r.payload) {
            .integer, .wider => .{ "u32", "1", "3", "4", if (r.payload == .wider) "@as(u32, @intCast(e))" else "e" },
            .tag => .{ "E", ".x", ".y", ".z", "@backingInt(e)" },
            .boolean => .{ "bool", "false", "true", "true", "@intFromBool(e)" },
        };
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        if (r.payload == .tag) try w.writeAll("const E = enum(u32) { x = 1, y = 3, z = 4 };\n");
        if (r.observed) try w.writeAll("var log: u32 = 0;\n");
        try w.print("fn get(n: u32) !{s} {{\n    if (n > 5) return error.End;\n    return {s};\n}}\n", .{ ty, present });
        try w.print("{s}fn run(n: u32) !u32 {{\n    var w: u32 = 1;\n", .{modifier});
        if (r.observed) try w.writeAll("    defer log = log * 3 + w;\n");
        try w.print("    const e: {s} = get(n) catch {s}brk: {{\n", .{ if (r.payload == .wider) "u64" else ty, if (r.captured) "|err| " else "" });
        try w.writeAll(if (r.bound) "        const k = n + 1;\n        w += k;\n" else "        w = n + 2;\n");
        try w.print("        if (n == 7) break :brk {s};\n", .{early});
        if (r.guards == .spaced or r.guards == .trailing) try w.writeAll("        w += 5;\n");
        if (r.guards == .two or r.guards == .spaced) try w.print("        if (n == 8) break :brk {s};\n", .{late});
        try w.print("        return {s};\n    }};\n    return w * 5 + {s};\n}}\n", .{ if (r.captured) "err" else "error.Lost", value });
        try w.writeAll("fn check(n: u32) u32 {\n    return run(n) catch |e| if (e == error.End) 2 else 6;\n}\npub fn main() u8 {\n    var total: u32 = 0;\n");
        for (inputs) |n| try w.print("    total = total * 3 + check({d});\n", .{n});
        try w.print("    return @truncate(total{s});\n}}\n", .{if (r.observed) " * 3 + log" else ""});
        return single(a, &source, r.model());
    }

    fn model(r: WrittenCatch) u8 {
        var total: u32 = 0;
        var log: u32 = 0;
        for (inputs) |n| {
            const second = r.guards == .two or r.guards == .spaced;
            var written: u32 = 1;
            var got: ?u32 = 1;
            if (n > 5) {
                written = n + 2;
                if (n != 7 and (r.guards == .spaced or r.guards == .trailing)) written += 5;
                got = if (n == 7) 3 else if (n == 8 and second) 4 else null;
            }
            if (r.payload == .boolean) if (got) |v| {
                got = @intFromBool(v != 1);
            };
            total = total * 3 + (if (got) |v| written * 5 + v else @as(u32, if (r.captured) 2 else 6));
            log = log * 3 + written;
        }
        return @truncate(if (r.observed) total * 3 + log else total);
    }
};

// An inline call has no frame to return from. The handler's return crosses
// the catch as a flag, next to the variable it wrote and the live value.
const ExpandedCatch = packed struct(u5) {
    tag: bool,
    trailing: bool,
    captured: bool,
    bound: bool,
    observed: bool,

    fn render(r: ExpandedCatch, a: Allocator, _: Family) !Program {
        const written: WrittenCatch = .{
            .payload = if (r.tag) .tag else .integer,
            .guards = if (r.trailing) .trailing else .one,
            .captured = r.captured,
            .bound = r.bound,
            .observed = r.observed,
        };
        return written.write(a, "inline ");
    }
};

// A typed destination converts both the payload and whatever a captured
// error's handler yields. The handler can be any expression, not only a block.
const Converting = packed struct(u7) {
    dest: enum(u2) { same, wider, optional, boolean },
    handler: enum(u2) { branch, call, block, nested },
    place: enum(u2) { local, operand, repeated, arm },
    evaluated: bool,

    // One modulo 4 fails, as Late above 12 and Early below.
    const inputs = [_]u32{ 1, 2, 5, 13 };
    const rounds = 3;

    fn render(r: Converting, a: Allocator, _: Family) !Program {
        const boolean = r.dest == .boolean;
        const dest = switch (r.dest) {
            .same => "u32",
            .wider => "u64",
            .optional => "?u32",
            .boolean => "bool",
        };
        const early, const late = if (boolean) .{ "false", "true" } else .{ if (r.dest == .optional) "null" else "3", "4" };
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.print(
            \\const Error = error{{ Early, Late }};
            \\fn read(n: u32) Error!{0s} {{
            \\    if (n % 4 == 1) return if (n > 12) error.Late else error.Early;
            \\    return {1s};
            \\}}
            \\fn rate(err: Error) {0s} {{
            \\    return {2s};
            \\}}
            \\fn run(start: u32) u32 {{
            \\    var sum: u32 = 0;
            \\    var hits: u32 = 0;
            \\    hits += 1;
            \\    for (0..{3d}) |round| {{
            \\        const n = start + @as(u32, @intCast(round));
            \\
        , .{
            if (boolean) "bool" else "u32",
            if (boolean) "n > 5" else "n",
            if (boolean) "err == error.Late" else "if (err == error.Late) 6 else 5",
            @as(u32, if (r.place == .repeated) rounds else 1),
        });
        switch (r.place) {
            .operand => try w.print("        const got = @as({s}, ", .{dest}),
            .arm => try w.print("        const got: {s} = if (n != 2) (", .{dest}),
            else => try w.print("        const got: {s} = ", .{dest}),
        }
        try w.writeAll("read(n) catch |err| ");
        switch (r.handler) {
            .branch => try w.print("if (err == error.Early) {s} else {s}", .{ early, late }),
            .call => try w.writeAll("rate(err)"),
            .block => try w.print("found: {{\n            if (err == error.Early) break :found {s};\n            hits += 2;\n            break :found {s};\n        }}", .{ early, late }),
            .nested => try w.print("if (err == error.Late) {s} else read(n + 8) catch |again| if (again == error.Late) {s} else {s}", .{ early, late, early }),
        }
        switch (r.place) {
            .operand => try w.writeAll(")"),
            .arm => try w.print(") else {s}", .{late}),
            else => {},
        }
        try w.print(";\n        sum = sum * 3 + {s};\n    }}\n    return sum * 5 + hits;\n}}\npub fn main() u8 {{\n    var total: u32 = 0;\n", .{switch (r.dest) {
            .same => "got",
            .wider => "@as(u32, @intCast(got))",
            .optional => "(got orelse 50)",
            .boolean => "@intFromBool(got)",
        }});
        var total: u32 = 0;
        for (inputs) |n| {
            try w.print("    total = total * 3 + {s}run({d});\n", .{ if (r.evaluated) "comptime " else "", n });
            total = total * 3 + r.model(n);
        }
        try w.writeAll("    return @truncate(total);\n}\n");
        return single(a, &source, @truncate(total));
    }

    fn model(r: Converting, start: u32) u32 {
        const boolean = r.dest == .boolean;
        const early: u32 = if (boolean) 0 else if (r.dest == .optional) 50 else 3;
        const late: u32 = if (boolean) 1 else 4;
        var sum: u32 = 0;
        var hits: u32 = 1;
        for (0..if (r.place == .repeated) rounds else 1) |round| {
            const n = start + @as(u32, @intCast(round));
            const got = if (r.place == .arm and n == 2)
                late
            else if (n % 4 != 1)
                if (boolean) @intFromBool(n > 5) else n
            else switch (r.handler) {
                .branch => if (n > 12) late else early,
                .call => if (boolean) @intFromBool(n > 12) else @as(u32, if (n > 12) 6 else 5),
                .block => blk: {
                    if (n <= 12) break :blk early;
                    hits += 2;
                    break :blk late;
                },
                .nested => if (n > 4 and n <= 12) late else early,
            };
            sum = sum * 3 + got;
        }
        return sum * 5 + hits;
    }
};

// A labeled block replaces an optional that already has a value. The store
// supplies the result type, and an exit can still read the old value.
const Assigned = packed struct(u8) {
    kind: enum(u3) { word, wide, small, flag, float, record, mixed, address },
    exits: Exits,
    place: Place,

    const Exits = enum(u3) { pair, literal, folded, capture, keep, loop, prongs, cleanup };
    const Place = enum(u2) { local, field, pointer, element };
    const Kind = enum { word, wide, small, flag, float, record, mixed, address, choice, double, bytes, words };

    fn render(r: Assigned, a: Allocator, _: Family) !Program {
        return replacement(a, switch (r.kind) {
            inline else => |kind| @field(Kind, @tagName(kind)),
        }, r.exits, r.place);
    }

    fn replacement(a: Allocator, kind: Kind, exits: Exits, place: Place) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        // Every literal equals make(1). The numbers are code(make(n)).
        const ty, const value, const literal, const code, const made: [4]u8 = switch (kind) {
            .word => .{ "u32", "n + 10", "11", "v", .{ 11, 12, 13, 14 } },
            .wide => .{ "u64", "@as(u64, n + 10) << 40", "11 << 40", "@as(u32, @intCast(v >> 40))", .{ 11, 12, 13, 14 } },
            .small => .{ "u7", "@as(u7, @intCast(n + 90))", "91", "@as(u32, v)", .{ 91, 92, 93, 94 } },
            .flag => .{ "bool", "n > 2", "false", "@as(u32, @intFromBool(v))", .{ 1, 1, 1, 2 } },
            .choice => .{ "E", "@fromBackingInt(@as(u8, @intCast(n)))", ".b", "@as(u32, @backingInt(v))", .{ 1, 2, 3, 4 } },
            .float => .{ "f32", "@as(f32, @floatFromInt(n)) + 0.5", "1.5", "@as(u32, @intFromFloat(v * 2))", .{ 2, 4, 6, 8 } },
            .double => .{ "f64", "@as(f64, @floatFromInt(n)) + 0.25", "1.25", "@as(u32, @intFromFloat(v * 4))", .{ 2, 6, 10, 14 } },
            .bytes => .{ "[]const u8", "text[n..]", "\"bcdefgh\"", "@as(u32, @intCast(v.len))", .{ 9, 8, 7, 6 } },
            .words => .{ "[]const u32", "numbers[n..]", "&.{ 20, 30, 40 }", "v[0] + @as(u32, @intCast(v.len))", .{ 15, 24, 33, 42 } },
            .record => .{ "R", ".{ .x = n, .y = n + 5 }", ".{ .x = 1, .y = 6 }", "v.x + @as(u32, @intCast(v.y))", .{ 6, 8, 10, 12 } },
            .mixed => .{ "M", ".{ .name = text[n..], .id = n }", ".{ .name = \"bcdefgh\", .id = 1 }", "v.id * 10 + @as(u32, @intCast(v.name.len))", .{ 9, 18, 27, 36 } },
            .address => .{ "*const R", "&rows[n]", "&rows[1]", "v.x + @as(u32, @intCast(v.y))", .{ 6, 8, 10, 12 } },
        };
        try w.writeAll(
            \\const E = enum(u8) { a, b, c, d };
            \\const R = struct { x: u32, y: u64 };
            \\const M = struct { name: []const u8, id: u32 };
            \\const rows = [_]R{ .{ .x = 0, .y = 5 }, .{ .x = 1, .y = 6 }, .{ .x = 2, .y = 7 }, .{ .x = 3, .y = 8 } };
            \\const text: []const u8 = "abcdefgh";
            \\const numbers = [_]u32{ 10, 20, 30, 40 };
            \\var gate: u32 = 0;
            \\
        );
        try w.print("fn make(n: u32) {s} {{ return {s}; }}\n", .{ ty, value });
        try w.print("fn maybe(n: u32) ?{s} {{ return if (n == 3) null else make(n); }}\n", .{ty});
        try w.print("fn code(x: ?{s}) u32 {{ const v = x orelse return 0; return 1 + {s}; }}\n", .{ ty, code });
        const target = switch (place) {
            .local => "r",
            .field => "s.item",
            .pointer => "p.*",
            .element => "xs[1]",
        };
        switch (place) {
            .local => try w.print("fn pick(n: u32) ?{0s} {{\n    var r: ?{0s} = make(2);\n", .{ty}),
            .field => try w.print("const S = struct {{ before: u32, item: ?{s}, after: u32 }};\nfn set(s: *S, n: u32) void {{\n", .{ty}),
            .pointer => try w.print("fn set(p: *?{s}, n: u32) void {{\n", .{ty}),
            .element => try w.print("fn set(xs: []?{s}, n: u32) void {{\n", .{ty}),
        }
        try w.print("    {s} = blk: {{\n", .{target});
        switch (exits) {
            .pair => try w.writeAll("        if (n == 0) break :blk null;\n        break :blk make(n);\n"),
            .literal => try w.print("        if (n == 0) break :blk {s};\n        break :blk maybe(n);\n", .{literal}),
            .folded => try w.writeAll("        if (n == 0) break :blk null;\n        if (n == 1) break :blk maybe(3);\n        break :blk make(n);\n"),
            .capture => try w.print("        if (maybe(n)) |x| {{\n            if (n == 1) break :blk null;\n            break :blk x;\n        }}\n        break :blk {s};\n", .{literal}),
            .keep => try w.print("        if (n == 0) break :blk {s};\n        if (n == 1) break :blk null;\n        break :blk make(n);\n", .{target}),
            .loop => try w.writeAll("        for (0..4) |i| {\n            if (i == n) break :blk maybe(n);\n        }\n        break :blk null;\n"),
            .prongs => try w.print("        switch (n) {{\n            0 => break :blk null,\n            1 => {{\n                gate += 2;\n                break :blk {s};\n            }},\n            2 => break :blk maybe(n),\n            else => {{}},\n        }}\n        break :blk make(n);\n", .{literal}),
            .cleanup => try w.print("        defer gate += 1;\n        const x = maybe(n) orelse {{\n            gate += 4;\n            break :blk {s};\n        }};\n        break :blk x;\n", .{literal}),
        }
        try w.writeAll("    };\n");
        switch (place) {
            .local => try w.writeAll("    return r;\n}\n"),
            .field => try w.print("}}\nfn pick(n: u32) ?{s} {{\n    var s: S = .{{ .before = 3, .item = make(2), .after = 4 }};\n    set(&s, n);\n    if (s.before != 3 or s.after != 4) gate += 100;\n    return s.item;\n}}\n", .{ty}),
            .pointer => try w.print("}}\nfn pick(n: u32) ?{0s} {{\n    var r: ?{0s} = make(2);\n    set(&r, n);\n    return r;\n}}\n", .{ty}),
            .element => try w.print("}}\nfn pick(n: u32) ?{0s} {{\n    var xs = [_]?{0s}{{ null, make(2), null }};\n    set(&xs, n);\n    if (xs[0] != null or xs[2] != null) gate += 100;\n    return xs[1];\n}}\n", .{ty}),
        }
        const want: [4]u8 = switch (exits) {
            .pair, .prongs => .{ 0, made[1], made[2], made[3] },
            .literal => .{ made[1], made[1], made[2], 0 },
            .folded => .{ 0, 0, made[2], made[3] },
            .capture => .{ made[0], 0, made[2], made[1] },
            .keep => .{ made[2], 0, made[2], made[3] },
            .loop => .{ made[0], made[1], made[2], 0 },
            .cleanup => .{ made[0], made[1], made[2], made[1] },
        };
        try w.writeAll("pub fn main() u8 {\n    gate = 0;\n");
        for (want, 0..) |n, i| try w.print("    if (code(pick({d})) != {d}) return {d};\n", .{ i, n, i + 1 });
        try w.print("    return if (gate == {d}) 42 else 5;\n}}\n", .{@as(u8, switch (exits) {
            .prongs => 2,
            .cleanup => 8,
            else => 0,
        })});
        return single(a, &source, 42);
    }
};

// The kinds that a pointer or a slice element cannot hold yet.
const Replaced = packed struct(u6) {
    kind: enum(u2) { choice, double, bytes, words },
    exits: Assigned.Exits,
    field: bool,

    fn render(r: Replaced, a: Allocator, _: Family) !Program {
        return Assigned.replacement(a, switch (r.kind) {
            inline else => |kind| @field(Assigned.Kind, @tagName(kind)),
        }, r.exits, if (r.field) .field else .local);
    }
};

// Each way to leave a block that assigns a record literal. A break stores
// the literal through the destination instead of giving the block a value.
const AssignedExit = packed struct(u7) {
    form: enum(u4) { missing, failed, failure, named, chain, checked, known, arms, all_arms, scan, unrolled, drained, deferred, only, certain, exchange },
    optional: bool,
    place: enum(u2) { local, pointer, element, loop },

    fn render(r: AssignedExit, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(
            \\const R = struct { x: u32, name: []const u8 };
            \\const Mode = enum { a, b };
            \\const mode: Mode = .a;
            \\var gate: u32 = 0;
            \\fn bump(n: u32) bool { gate = gate *% 3 +% n +% 1; return n == 2; }
            \\fn fail(n: u32) !u32 { if (n == 1) return error.One; if (n == 3) return error.Three; return n; }
            \\fn maybe(n: u32) ?R { return if (n == 3) null else make(n); }
            \\fn make(n: u32) R { return .{ .x = n + 5, .name = "abcdef"[n..] }; }
            \\
        );
        const ty = if (r.optional) "?R" else "R";
        const old = if (r.optional) ".?" else "";
        const target = switch (r.place) {
            .local, .loop => "r",
            .pointer => "p.*",
            .element => "xs[n & 1]",
        };
        switch (r.place) {
            .local, .loop => try w.print("fn pick(n: u32) {s} {{\n    var r: {s} = make(4);\n", .{ ty, ty }),
            .pointer => try w.print("fn set(p: *{s}, n: u32) void {{\n", .{ty}),
            .element => try w.print("fn set(xs: []{s}, n: u32) void {{\n", .{ty}),
        }
        if (r.place == .loop) try w.writeAll("    for (0..1) |_| {\n");
        try w.print("    {s} = blk: {{\n        ", .{target});
        const lit = ".{ .x = 1, .name = \"wxyz\" }";
        switch (r.form) {
            .missing => try w.print("const v = maybe(n) orelse break :blk {s};\n        if (bump(n)) break :blk v;\n        break :blk make(n + 1);\n", .{lit}),
            .failed => try w.print("const v = fail(n) catch break :blk {0s};\n        if (bump(v)) break :blk make(v);\n        break :blk {0s};\n", .{lit}),
            .failure => try w.print("const v = fail(n) catch |e| {{\n            gate += if (e == error.One) 3 else 4;\n            break :blk {s};\n        }};\n        break :blk make(v);\n", .{lit}),
            .named => try w.print("const v = fail(n) catch |e| switch (e) {{\n            error.One => break :blk {s},\n            error.Three => 2,\n        }};\n        break :blk make(v);\n", .{lit}),
            .chain => try w.print("if (bump(n)) {{\n            break :blk {s};\n        }} else if (n == 1) {{\n            gate += 1;\n            break :blk make(3);\n        }} else {{\n            break :blk make(1);\n        }}\n", .{lit}),
            .checked => try w.print("if (fail(n)) |v| {{\n            break :blk make(v);\n        }} else |e| {{\n            if (e == error.One) break :blk {s};\n        }}\n        break :blk make(4);\n", .{lit}),
            .known => try w.print("gate += n;\n        switch (mode) {{\n            .a => break :blk {s},\n            .b => {{}},\n        }}\n        break :blk make(n);\n", .{lit}),
            .arms => try w.print("switch (n) {{\n            0 => break :blk {s},\n            1, 2 => |v| {{\n                if (bump(v)) break :blk make(1);\n            }},\n            else => break :blk make(0),\n        }}\n        gate += 4;\n        break :blk make(n);\n", .{lit}),
            .all_arms => try w.print("switch (n) {{\n            0 => break :blk {0s},\n            1, 2 => |v| break :blk make(v),\n            else => {{\n                gate += 4;\n                break :blk {0s};\n            }},\n        }}\n", .{lit}),
            .scan => try w.print("var i: u32 = 0;\n        while (i < 4) : (i += 1) {{\n            if (bump(i)) continue;\n            if (i == n) break :blk {s};\n        }}\n        break :blk make(n);\n", .{lit}),
            .unrolled => try w.print("inline for (0..3) |i| {{\n            if (i == n) break :blk {s};\n        }}\n        break :blk make(n);\n", .{lit}),
            .drained => try w.print("var m: ?u32 = n;\n        while (m) |v| {{\n            if (v == 1) break :blk {s};\n            m = if (v == 0) null else v - 2;\n            if (v == 3) break :blk make(2);\n        }}\n        break :blk make(n);\n", .{lit}),
            .deferred => try w.print("defer gate = gate *% 2 +% 1;\n        {{\n            defer gate += 5;\n            if (bump(n)) break :blk {s};\n        }}\n        break :blk make(n);\n", .{lit}),
            .only => try w.print("gate += n;\n        break :blk {s};\n", .{lit}),
            .certain => try w.print("if (n < 9) break :blk {s};\n        unreachable;\n", .{lit}),
            .exchange => try w.print("if (n == 0) break :blk .{{ .x = {0s}{1s}.x + 1, .name = {0s}{1s}.name[{0s}{1s}.x - 10 ..] }};\n        break :blk {2s};\n", .{ target, old, lit }),
        }
        try w.writeAll("    };\n");
        switch (r.place) {
            .local => try w.writeAll("    return r;\n}\n"),
            .loop => try w.writeAll("    }\n    return r;\n}\n"),
            .pointer => try w.print("}}\nfn pick(n: u32) {0s} {{\n    var r: {0s} = make(4);\n    set(&r, n);\n    return r;\n}}\n", .{ty}),
            .element => try w.print("}}\nfn pick(n: u32) {0s} {{\n    var xs = [_]{0s}{{ make(4), make(4) }};\n    set(&xs, n);\n    return xs[n & 1];\n}}\n", .{ty}),
        }
        const want: [2]u32 = switch (r.form) {
            .missing => .{ 48053, 18 },
            .failed => .{ 21941, 6 },
            .failure => .{ 46517, 7 },
            .named => .{ 46523, 0 },
            .chain => .{ 47963, 67 },
            .checked => .{ 46523, 0 },
            .known => .{ 21845, 6 },
            .arms => .{ 23483, 21 },
            .all_arms => .{ 23477, 4 },
            .scan => .{ 21941, 96610 },
            .unrolled => .{ 21851, 0 },
            .drained => .{ 46523, 0 },
            .deferred => .{ 47963, 3469 },
            .only => .{ 21845, 6 },
            .certain => .{ 21845, 0 },
            .exchange => .{ 50517, 0 },
        };
        try w.print(
            \\pub fn main() u8 {{
            \\    gate = 0;
            \\    var sum: u32 = 0;
            \\    for (0..4) |i| {{
            \\        const v: ?R = pick(@intCast(i));
            \\        sum = sum * 16 + v.?.x + @as(u32, @intCast(v.?.name.len));
            \\    }}
            \\    if (sum != {d}) return 1;
            \\    return if (gate == {d}) 42 else 2;
            \\}}
            \\
        , .{ want[0], want[1] });
        return single(a, &source, 42);
    }
};

// A labeled block assigned to an element or a field whose index, slice or
// pointer changes while the block runs. The store keeps the first location.
const Located = packed struct(u10) {
    kind: enum(u3) { word, small, signed, large, flag, double, choice, record },
    exits: enum(u3) { literals, made, missing, failed, chain, prongs, counted, old },
    place: enum(u2) { element, slice, field, nested },
    move: enum(u2) { none, store, hidden, loop },

    fn render(r: Located, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ty, const first, const second, const made = switch (r.kind) {
            .word => .{ "u32", "9", "7", "n + 20" },
            .small => .{ "u8", "9", "7", "@truncate(n + 20)" },
            .signed => .{ "i16", "-9", "7", "@intCast(n + 20)" },
            .large => .{ "u64", "9 << 40", "7", "n + 20" },
            .flag => .{ "bool", "false", "true", "n > 2" },
            .double => .{ "f64", "9.5", "7", "@floatFromInt(n)" },
            .choice => .{ "E", ".c", ".d", "if (n > 2) .a else .b" },
            .record => .{ "R", ".{ .x = 9, .y = 1 }", ".{ .x = 7, .y = 5 }", ".{ .x = n, .y = 6 }" },
        };
        const start = switch (r.kind) {
            .flag => "true",
            .choice => ".a",
            .record => ".{ .x = 1, .y = 2 }",
            else => "1",
        };
        try w.writeAll(
            \\const E = enum(u8) { a, b, c, d };
            \\const R = struct { x: u32, y: u64 };
            \\var gate: u32 = 0;
            \\fn maybe(n: u32) ?u32 { return if (n == 1) null else n; }
            \\fn fail(n: u32) !u32 { return if (n == 1) error.One else n; }
            \\
        );
        try w.print("const T = {s};\nconst H = struct {{ v: T, w: []T }};\n", .{ty});
        try w.writeAll(
            \\fn step(i: *usize) void { i.* = 2; }
            \\fn same(x: T, y: T) u32 {
            \\
        );
        try w.print("    return {s};\n}}\n", .{if (r.kind == .record) "@as(u32, @intFromBool(x.x == y.x)) & @intFromBool(x.y == y.y)" else "@intFromBool(x == y)"});
        try w.writeAll("fn set(h: *H, g: *H, n: u32) void {\n    if (h == g) return;\n");
        const setup, const moved, const hidden, const target = switch (r.place) {
            .element => .{ "var i: usize = 1;\n    const q = h.w;", "i = 2;", "step(&i);", "q[i]" },
            .slice => .{ "var q: []T = h.w;", "q = g.w;", "if (n != 9) q = g.w;", "q[1]" },
            .field => .{ "var p: *H = h;", "p = g;", "if (n != 9) p = g;", "p.v" },
            .nested => .{ "var i: usize = 1;", "i = 2;", "step(&i);", "h.w[i]" },
        };
        try w.print("    {s}\n", .{setup});
        if (r.move == .loop) try w.writeAll("    for (0..1) |_| {\n");
        try w.print("    {s} = blk: {{\n", .{target});
        if (r.exits == .old) try w.print("        const old = {s};\n", .{target});
        if (r.move != .none) try w.print("        {s}\n", .{if (r.move == .hidden) hidden else moved});
        switch (r.exits) {
            .literals => try w.print("        if (n == 0) break :blk {s};\n        break :blk {s};\n", .{ first, second }),
            .made => try w.print("        if (n == 0) break :blk {s};\n        break :blk {s};\n", .{ first, made }),
            .missing => try w.print("        const v = maybe(n) orelse break :blk {s};\n        if (v == 0) break :blk {s};\n        break :blk {s};\n", .{ first, second, made }),
            .failed => try w.print("        const v = fail(n) catch break :blk {s};\n        if (v == 0) break :blk {s};\n        break :blk {s};\n", .{ first, second, made }),
            .chain => try w.print("        if (n == 0) {{\n            break :blk {s};\n        }} else if (n == 1) {{\n            break :blk {s};\n        }} else {{\n            break :blk {s};\n        }}\n", .{ first, second, made }),
            .prongs => try w.print("        switch (n) {{\n            0 => break :blk {s},\n            1 => break :blk {s},\n            else => break :blk {s},\n        }}\n", .{ first, second, made }),
            .counted => try w.print("        if (n == 0) {{\n            gate += 1;\n            break :blk {s};\n        }}\n        gate += 2;\n        break :blk {s};\n", .{ first, made }),
            .old => try w.print("        if (n == 0) break :blk old;\n        break :blk {s};\n", .{second}),
        }
        try w.writeAll("    };\n");
        if (r.move == .loop) try w.writeAll("    }\n");
        if (r.move == .none) try w.print("    {s}\n", .{moved});
        // The destination holds the chosen value and every other slot its first one.
        try w.print("}}\nfn check(n: u32, want: T) bool {{\n    const start: T = {s};\n", .{start});
        try w.print("    var a: [3]T = .{{ {0s}, {0s}, {0s} }};\n    var b: [3]T = .{{ {0s}, {0s}, {0s} }};\n", .{start});
        try w.writeAll("    var h: H = .{ .v = a[0], .w = &a };\n    var g: H = .{ .v = b[0], .w = &b };\n    set(&h, &g, n);\n");
        try w.print("    const chosen = same({s}, want);\n", .{if (r.place == .field) "h.v" else "a[1]"});
        try w.print("    const other = same({s}, start);\n", .{if (r.place == .field) "a[1]" else "h.v"});
        try w.writeAll("    return chosen + other + same(a[0], start) + same(a[2], start) + same(b[1], start) + same(g.v, start) == 6;\n}\n");
        try w.print("fn make(n: u32) T {{ return {s}; }}\npub fn main() u8 {{\n    gate = 0;\n", .{made});
        for (0..4) |n| {
            const literal: ?[]const u8 = switch (r.exits) {
                .literals => if (n == 0) first else second,
                .made, .counted => if (n == 0) first else null,
                .missing, .failed => if (n == 0) second else if (n == 1) first else null,
                .chain, .prongs => if (n == 0) first else if (n == 1) second else null,
                .old => if (n == 0) start else second,
            };
            if (literal) |value| {
                try w.print("    if (!check({d}, {s})) return {d};\n", .{ n, value, n + 1 });
            } else try w.print("    if (!check({0d}, make({0d}))) return {1d};\n", .{ n, n + 1 });
        }
        try w.print("    return if (gate == {d}) 42 else 5;\n}}\n", .{@as(u8, if (r.exits == .counted) 7 else 0)});
        return single(a, &source, 42);
    }
};

// The members differ in order, so a pointer to the wrong union misreads its tag.
const union_fields =
    \\const Kind = union(enum) {
    \\    num: u8,
    \\    c,
    \\    const eight: @This() = .{ .num = 8 };
    \\};
    \\const Twin = union(enum) {
    \\    c,
    \\    num: u8,
    \\    const eight: @This() = .{ .num = 80 };
    \\};
    \\fn read(k: ?*const Kind) u8 {
    \\    return if (k) |p| switch (p.*) { .num => |n| n, .c => 43 } else 99;
    \\}
    \\fn readTwin(t: ?*const Twin) u8 {
    \\    return if (t) |p| switch (p.*) { .num => |n| n, .c => 50 } else 98;
    \\}
    \\fn noise(n: u32) u32 {
    \\    var k: [8]u32 = @splat(n);
    \\    _ = &k;
    \\    return if (n == 0) 0 else noise(n - 1) + k[n % 8];
    \\}
    \\
;

const OptionalDefault = packed struct(u7) {
    literal: enum(u2) { tag, payload, declared, cell },
    storage: enum(u2) { local, constant, global, nested },
    supplied: enum(u2) { omitted, absent, payload, named },
    changed: bool,

    fn render(r: OptionalDefault, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const default: []const u8, const default_value: u8 = switch (r.literal) {
            .tag => .{ "&.c", 43 },
            .payload => .{ "&.{ .num = 4 }", 4 },
            .declared => .{ "&.eight", 8 },
            .cell => .{ "&cell", 17 },
        };
        const init: []const u8, const value: u8 = switch (r.supplied) {
            .omitted => .{ ".{ .n = 3 }", default_value },
            .absent => .{ ".{ .k = null, .n = 3 }", 99 },
            .payload => .{ ".{ .k = &.{ .num = 9 }, .n = 3 }", 9 },
            .named => .{ ".{ .k = &named, .n = 3 }", 23 },
        };
        try w.writeAll(union_fields);
        try w.writeAll("const named: Kind = .{ .num = 23 };\n");
        if (r.literal == .cell) try w.writeAll("var cell: Kind = .{ .num = 16 };\n");
        try w.print("const Holder = struct {{ n: u8 = 1, k: ?*const Kind = {s}, t: ?*const Twin = &.eight }};\nconst plain: Holder = .{{}};\n", .{default});
        switch (r.storage) {
            .local => try w.print("fn make() Holder {{\n    return {s};\n}}\n", .{init}),
            .constant => try w.print("const h: Holder = {s};\n", .{init}),
            .global => try w.print("var h: Holder = {s};\n", .{init}),
            .nested => try w.print("const Outer = struct {{ m: u8, h: Holder }};\nvar outer: Outer = .{{ .m = 3, .h = {s} }};\n", .{init}),
        }
        try w.writeAll("pub fn main() u8 {\n");
        if (r.storage == .local) try w.writeAll("    var h = make();\n");
        const by_value = r.storage == .constant and r.literal == .cell;
        try w.print("    const p = {s}{s};\n    if (noise(3) != 6) return 1;\n", .{ if (by_value) "" else "&", if (r.storage == .nested) "outer.h" else "h" });
        // A default that names a variable must see this write.
        if (r.literal == .cell) try w.writeAll("    cell = .{ .num = 17 };\n");
        try w.print("    const before = p.k;\n    if (p.n != 3 or read(before) != {d} or readTwin(p.t) != 80) return 2;\n", .{value});
        try w.print("    if ((before == null) != {} or (before == plain.k) != {}) return 3;\n", .{ r.supplied == .absent, r.supplied == .omitted });
        if (r.changed and r.storage != .constant) {
            try w.print("    p.k = if (before == null) plain.k else null;\n    if (read(p.k) != {d}) return 4;\n    p.k = before;\n    p.t = null;\n    if (readTwin(p.t) != 98 or readTwin(plain.t) != 80) return 5;\n", .{if (r.supplied == .absent) default_value else 99});
        } else if (r.changed) {
            try w.print("    var copy = p{s};\n    copy.k = null;\n    if (read(copy.k) != 99) return 4;\n", .{if (by_value) "" else ".*"});
        } else if (r.storage == .local) try w.writeAll("    h.n += 1;\n");
        try w.print("    if (read(plain.k) != {d}) return 6;\n    return if (p.k == before and read(p.k) == {d}) 42 else 7;\n}}\n", .{ default_value, value });
        return single(a, &source, 42);
    }
};

const Inferred = packed struct(u7) {
    storage: enum(u2) { constant, global, member, local },
    literal: enum(u2) { empty, scalar, pointer, both },
    use: enum(u2) { field, copy, address, method },
    optional: bool,

    fn render(r: Inferred, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const init = switch (r.literal) {
            .empty => "Holder{}",
            .scalar => "Holder{ .n = 3 }",
            .pointer => "Holder{ .k = &.{ .num = 9 } }",
            .both => "Holder{ .n = 3, .k = &.{ .num = 9 } }",
        };
        const value: u8 = if (r.literal == .empty or r.literal == .scalar) 8 else 9;
        const n: u8 = if (r.literal == .empty or r.literal == .pointer) 2 else 3;
        try w.writeAll(union_fields);
        try w.print("const Holder = struct {{\n    n: u8 = 2,\n    k: {s}*const Kind = &.eight,\n    t: *const Twin = &.eight,\n    fn sum(self: Holder) u8 {{\n        return read(self.k) + self.n;\n    }}\n    fn count(self: *const Holder) u8 {{\n        return self.n;\n    }}\n}};\n", .{if (r.optional) "?" else ""});
        switch (r.storage) {
            .constant => try w.print("const h = {s};\nvar row: [h.n]u8 = undefined;\n", .{init}),
            .global => try w.print("var h = {s};\n", .{init}),
            .member => try w.print("const Scope = struct {{\n    const h = {s};\n}};\n", .{init}),
            .local => {},
        }
        try w.writeAll("pub fn main() u8 {\n");
        if (r.storage == .local) try w.print("    const h = {s};\n", .{init});
        const name = if (r.storage == .member) "Scope.h" else "h";
        try w.writeAll("    if (noise(3) != 6) return 1;\n");
        if (r.storage == .constant) try w.print("    if (row.len != {d}) return 2;\n", .{n});
        switch (r.use) {
            .field => try w.print("    if ({0s}.n != {1d} or read({0s}.k) != {2d} or readTwin({0s}.t) != 80) return 3;\n", .{ name, n, value }),
            .copy => try w.print("    var copy = {0s};\n    copy.n += 1;\n    if (copy.k != {0s}.k or copy.n != {1d} or {0s}.n != {2d} or read(copy.k) != {3d}) return 3;\n", .{ name, n + 1, n, value }),
            .address => try w.print("    const p = &{0s};\n    if (p.k != {0s}.k or p.n != {1d} or read(p.k) != {2d} or readTwin(p.t) != 80) return 3;\n", .{ name, n, value }),
            .method => try w.print("    if ({0s}.sum() != {1d} or {0s}.count() != {2d}) return 3;\n", .{ name, value + n, n }),
        }
        if (r.storage == .global) try w.writeAll("    const before = h.k;\n    h.k = &.c;\n    if (read(h.k) != 43 or h.k == before) return 4;\n");
        try w.writeAll("    return 42;\n}\n");
        return single(a, &source, 42);
    }
};

// zwasm walks tables of opcodes and specializes a call for each. The loop's
// function can also take ordinary arguments, evaluated or truly runtime.
const Catalog = packed struct(u6) {
    enumerated: bool,
    rows: bool,
    imported: bool,
    arguments: bool,
    runtime: bool,
    guarded: bool,

    fn render(r: Catalog, a: Allocator, _: Family) !Program {
        const ty = if (r.enumerated) "Op" else "u8";
        const one, const four, const nine = if (r.enumerated) .{ ".one", ".four", ".nine" } else .{ "1", "4", "9" };
        const open, const row = if (r.rows) .{ "&.{ ", "[]const " } else .{ "", "" };
        const between, const close = if (r.rows) .{ " }, &.{}, &.{ ", " }" } else .{ ", ", "" };
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        if (r.enumerated) try w.writeAll("pub const Op = enum(u8) { one = 1, four = 4, nine = 9 };\n");
        try w.print("pub const list = [_]{s}{s}{{ {s}{s}, {s}{s}{s}{s} }};\n", .{ row, ty, open, one, four, between, nine, close });
        const files = try a.alloc(File, if (r.imported) 2 else 1);
        if (r.imported) {
            files[1] = .{ .path = "ops.zig", .bytes = try source.toOwnedSliceSentinel(0) };
            try w.writeAll("const list = @import(\"ops.zig\").list;\n");
            if (r.enumerated) try w.writeAll("const Op = @import(\"ops.zig\").Op;\n");
        }
        try w.print("fn cost(comptime op: {s}) u8 {{ return @sizeOf([{s}]u8); }}\n", .{ ty, if (r.enumerated) "@backingInt(op)" else "op" });
        try w.print("fn sum({s}{s}{s}) u8 {{\n    var n: u8 = {s};\n", .{
            if (r.arguments) "start: u8" else "",
            if (r.arguments and r.guarded) ", skip: " else "",
            if (r.arguments and r.guarded) ty else "",
            if (r.arguments) "start" else "3",
        });
        const loop = if (r.runtime) "inline for" else "for";
        if (r.rows) try w.print("    {s} (list) |ops| {{\n", .{loop});
        try w.print("    {s}{s} ({s}) |op| {{ ", .{ if (r.rows) "    " else "", loop, if (r.rows) "ops" else "list" });
        if (r.guarded) {
            if (r.arguments) try w.writeAll("if (op != skip) ") else try w.print("if (op != @as({s}, {s})) ", .{ ty, four });
        }
        try w.print("n = n * 2 + cost(op); }}\n{s}    return n;\n}}\n", .{if (r.rows) "    }\n" else ""});
        const skipped = if (!r.guarded) "" else if (r.runtime) ", skip" else try a.print(", {s}", .{four});
        const input = if (!r.arguments) "" else try a.print("{s}{s}", .{ if (r.runtime) "start" else "3", skipped });
        if (!r.runtime) {
            try w.print("const total = sum({s});\npub fn main() u8 {{ return total; }}\n", .{input});
        } else {
            try w.writeAll("pub fn main() u8 {\n");
            if (r.arguments) try w.writeAll("    var start: u8 = 3;\n    _ = &start;\n");
            if (r.arguments and r.guarded) try w.print("    var skip: {s} = {s};\n    _ = &skip;\n", .{ ty, four });
            try w.print("    return sum({s});\n}}\n", .{input});
        }
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        // 3 -> 7 -> 18 -> 45, or 3 -> 7 -> 23 when the guard skips four.
        return .{ .files = files, .expected = if (r.guarded) 23 else 45 };
    }
};

// Tables of fixed rows. Each element specializes a call, however the table
// was declared and whether its rows are literals or named constants.
const Ledger = packed struct(u7) {
    element: enum(u2) { unsigned, signed, enumerated, boolean },
    home: enum(u2) { file, imported, namespace, local },
    named: bool,
    cube: bool,
    runtime: bool,

    fn render(r: Ledger, a: Allocator, _: Family) !Program {
        const ty = switch (r.element) {
            .unsigned => "u16",
            .signed => "i8",
            .enumerated => "Op",
            .boolean => "bool",
        };
        const one, const four, const nine = switch (r.element) {
            .unsigned, .signed => .{ "1", "4", "9" },
            .enumerated => .{ ".one", ".four", ".nine" },
            .boolean => .{ "true", "false", "true" },
        };
        const number: [3]u8 = if (r.element == .boolean) .{ 1, 0, 1 } else .{ 1, 4, 9 };
        const row = if (r.cube) try a.print("[2][2]{s}", .{ty}) else try a.print("[2]{s}", .{ty});
        const first = if (r.cube)
            try a.print(".{{ .{{ {s}, {s} }}, .{{ {s}, {s} }} }}", .{ one, four, nine, four })
        else
            try a.print(".{{ {s}, {s} }}", .{ one, four });
        const second = if (r.cube)
            try a.print(".{{ .{{ {s}, {s} }}, @splat({s}) }}", .{ four, nine, one })
        else
            try a.print(".{{ {s}, {s} }}", .{ nine, four });
        const order: []const u8 = if (r.cube) &.{ 0, 1, 2, 1, 1, 2, 0, 0 } else &.{ 0, 1, 2, 1 };

        var table: Io.Writer.Allocating = .init(a);
        if (r.named) try table.writer.print("const first: {s} = {s};\n", .{ row, first });
        try table.writer.print("{s}const list = [_]{s}{{ {s}, {s} }};\n", .{
            if (r.home == .imported or r.home == .namespace) "pub " else "", row, if (r.named) "first" else first, second,
        });
        const enumeration = "pub const Op = enum(u8) { one = 1, four = 4, nine = 9 };\n";

        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const files = try a.alloc(File, if (r.home == .imported) 2 else 1);
        if (r.home == .imported) {
            files[1] = .{ .path = "ops.zig", .bytes = try a.printSentinel("{s}{s}", .{ if (r.element == .enumerated) enumeration else "", table.written() }, 0) };
            try w.writeAll("const ops = @import(\"ops.zig\");\n");
            if (r.element == .enumerated) try w.writeAll("const Op = ops.Op;\n");
        } else if (r.element == .enumerated) try w.writeAll(enumeration);
        switch (r.home) {
            .file => try w.writeAll(table.written()),
            .namespace => try w.print("const ops = struct {{\n{s}}};\n", .{table.written()}),
            .imported, .local => {},
        }
        try w.print("fn cost(comptime op: {s}) u8 {{ return @sizeOf([{s}]u8); }}\nfn sum(start: u8) u8 {{\n", .{ ty, switch (r.element) {
            .unsigned, .signed => "op",
            .enumerated => "@backingInt(op)",
            .boolean => "@intFromBool(op)",
        } });
        if (r.home == .local) try w.writeAll(table.written());
        const loop = if (r.runtime) "inline for" else "for";
        const list = if (r.home == .file or r.home == .local) "list" else "ops.list";
        try w.print("    var n = start;\n    {s} ({s}) |row| {{ ", .{ loop, list });
        if (r.cube)
            try w.print("{s} (row) |ops_row| {{ {s} (ops_row) |op| {{ n = n *% 2 +% cost(op); }} }}", .{ loop, loop })
        else
            try w.print("{s} (row) |op| {{ n = n *% 2 +% cost(op); }}", .{loop});
        try w.writeAll(" }\n    return n;\n}\n");
        try w.writeAll(if (r.runtime)
            "pub fn main() u8 {\n    var start: u8 = 3;\n    _ = &start;\n    return sum(start);\n}\n"
        else
            "const total = sum(3);\npub fn main() u8 { return total; }\n");
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        var expected: u8 = 3;
        for (order) |index| expected = expected *% 2 +% number[index];
        return .{ .files = files, .expected = expected };
    }
};

// Reads through a const view must see each write to the variable behind it,
// even though an expanded loop knows every index.
const Overwrite = packed struct(u6) {
    view: enum(u2) { pointer, slice, row, captured },
    field: bool,
    loop: bool,
    late: bool,
    whole: bool,

    fn render(r: Overwrite, a: Allocator, _: Family) !Program {
        const storage = if (r.field) "box.rows" else "rows";
        const literal = ".{ .{ 1, 2 }, .{ 3, 4 } }";
        const write = try a.print("    {s}{s};\n", .{ storage, if (r.whole) "[0] = .{ x, x }" else "[0][1] = x" });
        const view = switch (r.view) {
            .pointer => try a.print("    const view: *const [2][2]u8 = &{s};\n", .{storage}),
            .slice => try a.print("    const view: []const [2]u8 = &{s};\n", .{storage}),
            .row => try a.print("    const view = &{s}[0];\n", .{storage}),
            .captured => if (r.field) "    const owner = &box;\n    const view = &owner.rows;\n" else "    const view = &rows;\n",
        };
        const read = if (r.view == .row)
            if (r.loop) "    inline for (view) |v| n = n *% 2 +% v;\n" else "    inline for (0..2) |i| n = n *% 2 +% view[i];\n"
        else if (r.loop)
            "    inline for (0..2) |i| {\n        inline for (view[i]) |v| n = n *% 2 +% v;\n    }\n"
        else
            "    inline for (0..2) |i| {\n        inline for (0..2) |j| n = n *% 2 +% view[i][j];\n    }\n";
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        if (r.field) try w.writeAll("const Box = struct { rows: [2][2]u8, tail: u8 };\n");
        try w.writeAll("fn sum(x: u8) u8 {\n");
        if (r.field)
            try w.print("    var box: Box = .{{ .rows = {s}, .tail = 0 }};\n", .{literal})
        else
            try w.print("    var rows: [2][2]u8 = {s};\n", .{literal});
        // A late write follows a first read of the same elements.
        try w.print("{s}    var n: u8 = 0;\n{s}{s}{s}    return n;\n}}\npub fn main() u8 {{ return sum(7); }}\n", .{ view, if (r.late) read else "", write, read });
        const files = try a.alloc(File, 1);
        files[0] = .{ .path = "root.zig", .bytes = try source.toOwnedSliceSentinel(0) };
        const before = [_]u8{ 1, 2, 3, 4 };
        const after = [_]u8{ if (r.whole) 7 else 1, 7, 3, 4 };
        const count: usize = if (r.view == .row) 2 else 4;
        var expected: u8 = 0;
        if (r.late) for (before[0..count]) |v| {
            expected = expected *% 2 +% v;
        };
        for (after[0..count]) |v| expected = expected *% 2 +% v;
        return .{ .files = files, .expected = expected };
    }
};

// The index of a family's program is the feature mask, so every subset has
// an independently checked result. Upstream runs the same suite before bs:
// a generator error or wrong prediction must not get bs any blame.
pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    var dir = try Io.Dir.cwd().createDirPathOpen(init.io, args[1], .{});
    defer dir.close(init.io);
    var suite: Io.Writer.Allocating = .init(a);
    inline for (comptime std.enums.values(Family)) |family| {
        for (0..1 << @bitSizeOf(family.Options())) |mask| {
            const name = try a.print("{t}-{d}", .{ family, mask });
            const program = try family.render(a, @intCast(mask));
            try dir.createDirPath(init.io, name);
            for (program.files) |file| try dir.writeFile(init.io, .{ .sub_path = try a.print("{s}/{s}", .{ name, file.path }), .data = file.bytes });
            try suite.writer.print("test \"{0s}\" {{ try @import(\"std\").testing.expectEqual(@as(u8, {1d}), @import(\"{0s}/root.zig\").main()); }}\n", .{ name, program.expected });
        }
    }
    try dir.writeFile(init.io, .{ .sub_path = "suite.zig", .data = suite.written() });
}

// A noinline specialization keeps its own frame. Pass a declared type, or a
// pointer to one, as the type argument, and name the error of the result
// after a second body has saved and returned it.
const Pointed = packed struct(u8) {
    shape: enum(u2) { writable, read_only, optional, value },
    errors: enum(u2) { inferred, open, closed, none },
    tagged: bool,
    inlined: bool,
    saved: bool,
    passed: bool,

    fn render(r: Pointed, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const body = if (r.inlined) "fn" else "noinline fn";
        const ty = switch (r.shape) {
            .value => "H",
            .writable => "*H",
            .read_only => "*const H",
            .optional => "?*H",
        };
        const set = switch (r.errors) {
            .none => "",
            .inferred => "!",
            .open => "anyerror!",
            .closed => "error{ Mid, Big }!",
        };
        const address = if (r.shape == .value) "held" else "&held";
        const read = if (r.shape == .optional) "p.?.n" else "p.n";
        try w.writeAll(if (r.tagged) "const H = union(enum) { n: u8, none };\n" else "const H = struct { n: u8, tail: u64 = 1 };\n");
        try w.print("var held: H = .{{ .n = 7 }};\n{s} pick(comptime T: type, x: T, k: u32) {s}T {{\n", .{ body, set });
        if (r.errors != .none) try w.writeAll("    if (k > 9) return error.Mid;\n    if (k > 7) return error.Big;\n");
        if (r.passed) {
            try w.print("{s}    return x;\n}}\n", .{if (r.errors == .none) "    _ = k;\n" else ""});
        } else {
            try w.print("    _ = x;\n{s}    return {s};\n}}\n", .{ if (r.errors == .none) "    _ = k;\n" else "", address });
        }
        if (r.saved) try w.print("{s} call(comptime T: type, x: T, k: u32) {s}T {{\n    const out = pick(T, x, k);\n    return out;\n}}\n", .{ body, set });
        const name = if (r.saved) "call" else "pick";
        try w.writeAll("fn code(k: u32) u8 {\n");
        if (r.errors == .none) {
            try w.print("    const p = {s}({s}, {s}, k);\n    return {s};\n}}\n", .{ name, ty, address, read });
        } else {
            try w.print("    const out = {s}({s}, {s}, k);\n    return if (out) |p| {s} else |e| if (e == error.Mid) 1 else if (e == error.Big) 2 else 3;\n}}\n", .{ name, ty, address, read });
        }
        try w.print(
            \\pub fn main() u8 {{
            \\    if (code(10) != {d}) return 1;
            \\    if (code(8) != {d}) return 2;
            \\    if (code(0) != 7) return 3;
            \\    held = .{{ .n = 42 }};
            \\    return code(1);
            \\}}
            \\
        , .{ @as(u8, if (r.errors == .none) 7 else 1), @as(u8, if (r.errors == .none) 7 else 2) });
        return single(a, &source, 42);
    }
};

// A file record keeps the address of another global. The address can come
// from a literal, a field default or a pointer global that already holds it.
const Anchored = packed struct(u8) {
    c: bool,
    mutable: bool,
    implicit: bool,
    relayed: bool,
    copied: bool,
    borrowed: bool,
    absent: bool,
    written: bool,

    fn render(r: Anchored, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ptr, const read = if (r.c) .{ "[*c]T", ".*.size" } else .{ "?*T", ".?.size" };
        const storage = if (r.mutable) "var" else "const";
        try w.print(
            \\const T = extern struct {{ size: usize, kind: c_ushort = 0 }};
            \\var g: T = .{{ .size = 38, .kind = 2 }};
            \\const R = extern struct {{ n: c_uint = 3, rtype: {s} = {s} }};
            \\{s} k: R = .{{{s}}};
            \\
        , .{ ptr, if (r.implicit) "&g" else "null", storage, if (r.implicit) "" else " .rtype = &g " });
        if (r.absent) try w.print("{s} z: R = .{{ .n = 1{s} }};\n", .{ storage, if (r.implicit) ", .rtype = null" else "" });
        if (r.relayed) try w.print("var p: {s} = &g;\n", .{ptr});
        if (r.borrowed) try w.print("fn total(r: *const R) usize {{\n    return r.rtype{s} + r.n;\n}}\n", .{read});
        try w.writeAll("pub fn main() u8 {\n");
        if (r.absent) try w.writeAll("    if (z.rtype != null or z.n != 1) return 1;\n");
        if (r.relayed) try w.print("    if (p != k.rtype) return 2;\n    p{s} += 2;\n", .{read}) else try w.writeAll("    g.size += 2;\n");
        if (r.copied) try w.writeAll("    const c = k;\n");
        const obj = if (r.copied) "c" else "k";
        if (r.written) {
            try w.print("    {s}.rtype{s} += 1;\n    if (g.size != 41) return 3;\n", .{ obj, read });
        } else try w.writeAll("    g.size += 1;\n");
        if (r.borrowed)
            try w.print("    return @intCast(total(&{s}) - 2 + g.kind);\n}}\n", .{obj})
        else
            try w.print("    return @intCast({0s}.rtype{1s} + {0s}.n);\n}}\n", .{ obj, read });
        return single(a, &source, 44);
    }
};

// A branch selects the address of a global. The result location decides
// whether the arms join as *T, ?*T or [*c]T.
const Chosen = packed struct(u8) {
    c: bool,
    nullable: bool,
    conditional: bool,
    returned: bool,
    saved: bool,
    fielded: bool,
    passed: bool,
    written: bool,

    fn render(r: Chosen, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const ptr, const read = if (r.c) .{ "[*c]T", ".*.size" } else if (r.nullable) .{ "?*T", ".?.size" } else .{ "*T", ".size" };
        try w.writeAll(
            \\const Kind = enum(u8) { small, large, none };
            \\const T = struct { size: usize };
            \\var small: T = .{ .size = 4 };
            \\var large: T = .{ .size = 40 };
            \\
        );
        const last = if (r.nullable) "null" else "&small";
        const choice = if (r.conditional)
            try a.print("if (k == .large) &large else {s}", .{last})
        else
            try a.print("switch (k) {{ .small => &small, .large => &large, .none => {s} }}", .{last});
        if (r.returned) try w.print("fn find(k: Kind) {s} {{\n    return {s};\n}}\n", .{ ptr, choice });
        if (r.saved) try w.print("var slot: {s} = &small;\n", .{ptr});
        if (r.fielded) try w.print("const R = struct {{ n: usize = 1, p: {s} }};\n", .{ptr});
        if (r.passed) try w.print("fn load(p: {s}) usize {{\n    return p{s};\n}}\n", .{ ptr, read });
        try w.writeAll("pub fn main() u8 {\n    var k: Kind = .large;\n    _ = &k;\n");
        var expr: []const u8 = if (r.returned) "find(k)" else choice;
        if (r.saved) {
            try w.print("    if (slot{s} != 4) return 1;\n    slot = {s};\n", .{ read, expr });
            expr = "slot";
        }
        if (r.fielded) {
            try w.print("    const r: R = .{{ .p = {s} }};\n    if (r.n != 1) return 2;\n", .{expr});
            expr = "r.p";
        }
        if (!r.saved and !r.fielded and (r.written or !r.passed)) {
            try w.print("    const p: {s} = {s};\n", .{ ptr, expr });
            expr = "p";
        }
        if (r.written) try w.print("    {s}{s} += 2;\n", .{ expr, read }) else try w.writeAll("    large.size += 2;\n");
        if (r.passed) try w.print("    return @intCast(load({s}));\n}}\n", .{expr}) else try w.print("    return @intCast({s}{s});\n}}\n", .{ expr, read });
        return single(a, &source, 42);
    }
};

// ZLS follows a type through the payload pointers of a tagged union. The
// next key is read through a capture, so it must be copied before dispatch.
const Redispatch = packed struct(u8) {
    operand: enum(u2) { value, pointer, key, copied },
    next: enum(u3) { field, whole, bound, variable, call, pointer, literal, branch },
    conditional: bool,
    returned: bool,
    nullable: bool,

    fn render(r: Redispatch, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const unwrap = if (r.nullable) ".?" else "";
        try w.print(
            \\const Ty = struct {{ data: Data, val: bool }};
            \\const Data = union(enum) {{
            \\    ptr: struct {{ elem: {0s}*const Ty, one: bool }},
            \\    array: struct {{ elem: {0s}*const Ty, len: ?u64 }},
            \\    other: u32,
            \\}};
            \\
        , .{if (r.nullable) "?" else ""});
        if (r.next == .call) try w.writeAll("fn load(p: *const Ty) Data {\n    return p.data;\n}\n");
        const param, const key, const arg = switch (r.operand) {
            .value => .{ "t: Ty", "t.data", "" },
            .pointer => .{ "t: *const Ty", "t.data", "&" },
            .key => .{ "d: Data", "d", "" },
            .copied => .{ "t: *const Ty", "d", "&" },
        };
        try w.print("fn elem({s}) ?*const Ty {{\n", .{param});
        if (r.operand == .copied) try w.writeAll("    const d = t.data;\n");
        const setup, const operand = switch (r.next) {
            .field => .{ "", try a.print("info.elem{s}.data", .{unwrap}) },
            .whole => .{ try a.print("const next = info.elem{s}.*; ", .{unwrap}), "next.data" },
            .bound => .{ try a.print("const next = info.elem{s}.data; ", .{unwrap}), "next" },
            .variable => .{ try a.print("var next = info.elem{s}.data; _ = &next; ", .{unwrap}), "next" },
            .call => .{ "", try a.print("load(info.elem{s})", .{unwrap}) },
            .pointer => .{ try a.print("const next = info.elem{s}; ", .{unwrap}), "next.data" },
            .literal => .{ "", ".{ .array = .{ .elem = info.elem, .len = 3 } }" },
            .branch => .{ "", try a.print("if (info.one) info.elem{s}.data else .{{ .other = 1 }}", .{unwrap}) },
        };
        const redispatch = if (setup.len == 0)
            try a.print("continue :sw {s}", .{operand})
        else
            try a.print("{{ {s}continue :sw {s}; }}", .{ setup, operand });
        try w.print("    {s} sw: switch ({s}) {{\n", .{ if (r.returned) "return" else "const e =", key });
        if (r.conditional) {
            try w.print(
                \\        .ptr => |info| {{
                \\            if (!info.one) break :sw info.elem;
                \\            if (info.elem{s}.data == .other) return null;
                \\            {s}continue :sw {s};
                \\        }},
                \\
            , .{ unwrap, setup, operand });
        } else try w.print(
            \\        .ptr => |info| switch (info.one) {{
            \\            true => switch (info.elem{s}.data) {{
            \\                .array, .ptr => {s},
            \\                else => return null,
            \\            }},
            \\            false => break :sw info.elem,
            \\        }},
            \\
        , .{ unwrap, redispatch });
        try w.writeAll("        .array => |info| break :sw info.elem,\n        .other => return null,\n    };\n");
        if (!r.returned) try w.writeAll("    return e;\n");
        const field = if (r.operand == .key) ".data" else "";
        // The literal wraps the first element instead of following it.
        const end, const link = if (r.next == .literal) .{ "arr", "one" } else .{ "base", "base" };
        try w.print(
            \\}}
            \\pub fn main() u8 {{
            \\    const base: Ty = .{{ .data = .{{ .other = 7 }}, .val = true }};
            \\    const arr: Ty = .{{ .data = .{{ .array = .{{ .elem = &base, .len = 3 }} }}, .val = false }};
            \\    const one: Ty = .{{ .data = .{{ .ptr = .{{ .elem = &arr, .one = true }} }}, .val = false }};
            \\    const two: Ty = .{{ .data = .{{ .ptr = .{{ .elem = &one, .one = true }} }}, .val = false }};
            \\    const many: Ty = .{{ .data = .{{ .ptr = .{{ .elem = &arr, .one = false }} }}, .val = false }};
            \\    const bad: Ty = .{{ .data = .{{ .ptr = .{{ .elem = &base, .one = true }} }}, .val = false }};
            \\    if (elem({0s}base{1s}) != null or elem({0s}bad{1s}) != null) return 1;
            \\    if (elem({0s}one{1s}).? != &{2s}) return 2;
            \\    if (elem({0s}two{1s}).? != &{3s}) return 3;
            \\    return if (elem({0s}many{1s}).? == &arr) 42 else 4;
            \\}}
            \\
        , .{ arg, field, end, link });
        return single(a, &source, 42);
    }
};

// A write through a nullable pointer to a packed struct must keep the
// neighbors in its carrier, and a copy must not follow later writes.
const PackedWrite = packed struct(u9) {
    shape: enum(u2) { word, nested, wide, indirect },
    branch: enum(u2) { capture, fallback, checked, copied },
    action: enum(u3) { field, compound, alias, typed, copy_back, snapshot, forwarded, address },
    generic: bool,
    inlined: bool,

    fn render(r: PackedWrite, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        const body = if (r.inlined) "fn" else "noinline fn";
        const params = if (r.generic) "comptime T: type, " else "";
        const ty = if (r.generic) "T" else "H";
        const arg = if (r.generic) "H, " else "";
        try w.print("const H = {s};\n", .{switch (r.shape) {
            .word => "packed struct { a: u4 = 1, n: u8, z: i4 = -3 }",
            .nested => "packed struct(u32) { a: u4 = 1, n: u13, m: packed struct { lo: u4, hi: u7 } = .{ .lo = 5, .hi = 6 }, z: i4 = -3 }",
            .wide => "packed struct(u64) { z: i4 = -3, b: bool = true, n: u40, a: u4 = 1, pad: u15 = 0 }",
            // The field crosses a word boundary.
            .indirect => "packed struct(u160) { a: u4 = 1, pad: u58 = 5, n: u24, z: i4 = -3, rest: u70 = 1 }",
        }});
        if (r.action == .forwarded) try w.print("{s} put({s}p: ?*{s}) void {{ if (p) |v| v.n += 2; }}\n", .{ body, params, ty });
        try w.print("{s} write({s}p: ?*{s}) void {{\n", .{ body, params, ty });
        try w.writeAll(switch (r.branch) {
            .capture => "    if (p) |v| {\n",
            .fallback => "    const v = p orelse return;\n    {\n",
            .checked => "    if (p == null) return;\n    {\n",
            .copied => "    const q = p;\n    if (q) |v| {\n",
        });
        const v = if (r.branch == .checked) "p.?" else "v";
        switch (r.action) {
            .field => try w.print("        {s}.n = 42;\n", .{v}),
            .compound => try w.print("        {s}.n += 2;\n", .{v}),
            // Each field sees the ones stored before it.
            .alias => try w.print("        {0s}.* = .{{ .a = @truncate({0s}.n), .n = @as(u8, {0s}.a) + 34 }};\n", .{v}),
            .typed => try w.print("        {0s}.* = {1s}{{ .a = {0s}.a, .n = {0s}.n + 2 }};\n", .{ v, ty }),
            .copy_back => try w.print("        var c = {0s}.*;\n        c.n += 2;\n        {0s}.* = c;\n", .{v}),
            .snapshot => try w.print("        const c: {1s} = {0s}.*;\n        {0s}.a = 0;\n        {0s}.z = 0;\n        {0s}.n = 9;\n        {0s}.* = c;\n        {0s}.n = c.n + 2;\n", .{ v, ty }),
            .forwarded => try w.print("        put({s}{s});\n", .{ if (r.generic) "T, " else "", v }),
            .address => try w.print("        const n = &{s}.n;\n        n.* += 2;\n", .{v}),
        }
        try w.print(
            \\    }}
            \\}}
            \\pub fn main() u8 {{
            \\    var h: H = .{{ .a = 3, .n = 40, .z = 7 }};
            \\    write({0s}null);
            \\    if (h.a != 3 or h.n != 40 or h.z != 7) return 1;
            \\    write({0s}&h);
            \\    if (h.a != {1d} or h.z != {2d}) return 2;
            \\    return @intCast(h.n);
            \\}}
            \\
        , .{ arg, @as(u8, if (r.action == .alias) 8 else 3), @as(i8, if (r.action == .alias or r.action == .typed) -3 else 7) });
        return single(a, &source, 42);
    }
};

// A redispatching switch follows a type's elements while an inner switch
// reads a second union, whose variant a call can make known.
const Accessed = packed struct(u8) {
    subject: enum(u2) { param, local, pointer, field },
    arms: enum(u2) { returns, captures, redispatches, fallback },
    guarded: bool,
    known: bool,
    recursive: bool,
    fallible: bool,

    const accesses = [_][]const u8{
        ".{ .single = 3 }",
        ".{ .single = 4 }",
        ".{ .open = 2 }",
        ".{ .range = .{ .bounds = .{ 2, 5 }, .len = 3 } }",
        ".{ .range = .{ .bounds = null, .len = 3 } }",
    };

    fn found(r: Accessed) [accesses.len]bool {
        return switch (r.arms) {
            .returns, .redispatches => .{ false, false, true, true, false },
            .captures => .{ true, false, true, true, false },
            .fallback => .{ false, false, true, false, false },
        };
    }

    fn render(r: Accessed, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(
            \\const Ty = struct { data: Data };
            \\const Data = union(enum) {
            \\    ptr: struct { elem: *const Ty, one: bool },
            \\    array: struct { elem: *const Ty, len: ?u64 },
            \\    other: u32,
            \\};
            \\const Access = union(enum) {
            \\    single: u64,
            \\    open: u32,
            \\    range: struct { bounds: ?struct { u64, u64 }, len: u32 },
            \\};
            \\const Holder = struct { pad: u8, access: Access };
            \\var steps: u32 = 0;
            \\
        );
        const param, const subject = switch (r.subject) {
            .param => .{ "rhs: Access", "rhs" },
            .local => .{ "rhs: Access", "held" },
            .pointer => .{ "rhs: *const Access", "rhs.*" },
            .field => .{ "rhs: Holder", "rhs.access" },
        };
        try w.print("fn elem(t: Ty, {s}, depth: u32) {s}?*const Ty {{\n", .{ param, if (r.fallible) "error{Deep}!" else "" });
        if (r.fallible) try w.writeAll("    if (depth > 9) return error.Deep;\n") else if (!r.recursive) try w.writeAll("    steps += depth;\n");
        if (r.recursive) try w.writeAll("    if (depth != 0) return elem(t, rhs, depth - 1);\n");
        if (r.subject == .local) try w.writeAll("    const held = rhs;\n");
        try w.writeAll("    const e = sw: switch (t.data) {\n");
        try w.writeAll(if (r.guarded)
            "        .ptr => |info| switch (info.one) {\n            true => continue :sw info.elem.data,\n            false => break :sw info.elem,\n        },\n"
        else
            "        .ptr => |info| continue :sw info.elem.data,\n");
        try w.print("        .array => |info| switch ({s}) {{\n", .{subject});
        const range =
            \\            .range => |span| {
            \\                const lo, const hi = span.bounds orelse return null;
            \\                if (hi - lo != span.len) return null;
            \\                break :sw info.elem;
            \\            },
            \\
        ;
        switch (r.arms) {
            .returns => try w.writeAll("            .single => return null,\n            .open => break :sw info.elem,\n" ++ range),
            .captures => try w.writeAll(
                "            .single => |n| break :sw if (n == 3) info.elem else null,\n" ++
                    "            .open => |n| {\n                if (n == 0) return null;\n                steps += n;\n                break :sw info.elem;\n            },\n" ++ range,
            ),
            .redispatches => try w.writeAll("            .single => continue :sw .{ .other = 1 },\n            .open => break :sw info.elem,\n" ++ range),
            .fallback => try w.writeAll("            .open => break :sw info.elem,\n            else => return null,\n"),
        }
        try w.writeAll(
            \\        },
            \\        .other => return null,
            \\    };
            \\    steps += 1;
            \\    return e;
            \\}
            \\
        );
        const expected = r.found();
        const arg = switch (r.subject) {
            .param, .local => .{ "", "" },
            .pointer => .{ "&", "" },
            .field => .{ ".{ .pad = 1, .access = ", " }" },
        };
        // Each known variant gets a frame of its own.
        if (r.known) for (accesses, expected, 0..) |access, hit, n| {
            const value = if (r.subject == .pointer) try a.print("Access{s}", .{access[1..]}) else access;
            try w.print("fn check{d}(t: Ty, base: *const Ty) bool {{\n    const e = elem(t, {s}{s}{s}, {d}){s};\n    return {s};\n}}\n", .{
                n,                                                             arg[0], value, arg[1], n % 2, if (r.fallible) " catch return false" else "",
                if (hit) "e == base" else "e == null and base.data == .other",
            });
        };
        try w.writeAll(
            \\pub fn main() u8 {
            \\    const base: Ty = .{ .data = .{ .other = 7 } };
            \\    const arr: Ty = .{ .data = .{ .array = .{ .elem = &base, .len = 3 } } };
            \\    const one: Ty = .{ .data = .{ .ptr = .{ .elem = &arr, .one = true } } };
            \\
        );
        if (r.known) {
            for (0..accesses.len) |n| try w.print("    if (!check{0d}(one, &base)) return {0d};\n", .{n});
        } else {
            try w.writeAll("    const accesses = [_]Access{\n");
            for (accesses) |access| try w.print("        {s},\n", .{access});
            try w.writeAll("    };\n    var hits: u32 = 0;\n");
            try w.print("    for (0..accesses.len) |n| {{\n        const e = elem(one, {s}accesses[n]{s}, @intCast(n % 2)){s};\n", .{ arg[0], arg[1], if (r.fallible) " catch return 9" else "" });
            try w.writeAll("        if (e) |p| {\n            if (p != &base) return 8;\n            hits |= @as(u32, 1) << @intCast(n);\n        }\n    }\n");
            var hits: u32 = 0;
            for (expected, 0..) |hit, n| hits |= @as(u32, @intFromBool(hit)) << @intCast(n);
            try w.print("    if (hits != {d}) return 10;\n", .{hits});
        }
        var count: u32 = if (r.fallible or r.recursive) 0 else accesses.len / 2;
        for (expected) |hit| count += @intFromBool(hit);
        // A null break still reaches the code after the switch.
        if (r.arms == .captures) count += 1 + 2;
        try w.print("    return if (steps == {d}) 42 else 7;\n}}\n", .{count});
        return single(a, &source, 42);
    }
};

// lnako's interpreter functions call each other, and one of them returns
// `anyerror`: its inferred error set is that, and needs no other function's.
const Mutual = packed struct(u5) {
    /// The function that `main` calls has the `anyerror`.
    outer: bool,
    wrapped: bool,
    pointer: bool,
    caught: bool,
    /// The call of the other function comes before the `anyerror`.
    early: bool,

    fn render(r: Mutual, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("fn check(n: u8) anyerror!void {\n    if (n == 0) return error.Zero;\n    if (n == 9) return error.Nine;\n}\n");
        if (r.pointer) try w.writeAll("var hook: *const fn (u8) anyerror!void = &check;\n");
        const check = if (r.pointer) "hook(n)" else "check(n)";
        const handler = if (r.caught) " catch |e| return e" else "";
        const attempt = if (r.caught) "" else "try ";
        const next = if (r.wrapped) "wrap" else "second";
        if (r.wrapped) try w.writeAll("fn wrap(n: u8) !u8 {\n    return second(n);\n}\n");
        // The one with `anyerror` returns the other's result as it is; the
        // other one looks for an error, which needs the first one's set.
        const names = if (r.outer) [_][]const u8{ "first", next, "second", "first" } else [_][]const u8{ "second", "first", "first", next };
        const step = if (r.outer) [_][]const u8{ " - 1", "" } else [_][]const u8{ "", " - 1" };
        try w.print("fn {s}(n: u8) !u8 {{\n", .{names[0]});
        if (r.early) try w.print("    if (n != 0 and n != 9) return {s}(n{s});\n", .{ names[1], step[0] });
        try w.print("    {s}{s}{s};\n", .{ attempt, check, handler });
        try w.print("    return {s};\n}}\n", .{if (r.early) "1" else try a.print("{s}(n{s})", .{ names[1], step[0] })});
        try w.print("fn {s}(n: u8) !u8 {{\n    if (n == 200) return error.Large;\n", .{names[2]});
        if (!r.outer) try w.writeAll("    if (n == 0) return error.Zero;\n");
        try w.print("    const v = {s}{s}(n{s}){s};\n    return v;\n}}\n", .{ attempt, names[3], step[1], handler });
        try w.writeAll(
            \\pub fn main() u8 {
            \\    if (first(3)) |_| return 1 else |e| if (e != error.Zero) return 2;
            \\    if (first(12)) |_| return 3 else |e| if (e != error.Nine) return 4;
            \\    return 42;
            \\}
            \\
        );
        return single(a, &source, 42);
    }
};

// zurl looks each error of a set up in a table of `anyerror` at comptime,
// through functions of a file that is shorter than their caller's.
const Widened = packed struct(u4) {
    kind: enum(u2) { value, optional, result, array },
    nested: bool,
    /// The caller's file is the longer one.
    long: bool,

    fn render(r: Widened, a: Allocator, _: Family) !Program {
        const narrow: []const u8, const wide: []const u8, const passed: []const u8, const got: []const u8 = switch (r.kind) {
            .value => .{ "Set", "anyerror", "e", "x" },
            .optional => .{ "?Set", "?anyerror", "e", "x orelse return 0" },
            .result => .{ "Set!u8", "anyerror!u8", "e", "if (x) |v| return v else |e| e" },
            .array => .{ "[1]Set", "[1]anyerror", ".{e}", "x[0]" },
        };
        var lib: Io.Writer.Allocating = .init(a);
        try lib.writer.writeAll(
            \\pub const Set = error{ A, B, C, D, E, F, G, H };
            \\const table = [_]anyerror{ error.A, error.B, error.C, error.D, error.E, error.F, error.G, error.H };
            \\
        );
        try lib.writer.print("pub fn code(x: {s}) u8 {{\n    return {s}(x);\n}}\n", .{ narrow, if (r.nested) "same" else "find" });
        if (r.nested) try lib.writer.print("fn same(x: {s}) u8 {{\n    return find(x);\n}}\n", .{narrow});
        try lib.writer.print("fn find(x: {s}) u8 {{\n    const wanted = {s};\n    for (table, 1..) |e, n| if (e == wanted) return n;\n    return 0;\n}}\n", .{ wide, got });

        var root: Io.Writer.Allocating = .init(a);
        if (r.long) for (0..200) |n| try root.writer.print("const unused{d} = {d};\n", .{ n, n });
        try root.writer.print(
            \\const lib = @import("lib.zig");
            \\const total = blk: {{
            \\    @setEvalBranchQuota(10_000);
            \\    var sum: u8 = 0;
            \\    for ([_]lib.Set{{ error.A, error.B, error.C, error.D, error.E, error.F, error.G, error.H }}) |e| sum += lib.code({s});
            \\    break :blk sum;
            \\}};
            \\pub fn main() u8 {{
            \\    return total + 6;
            \\}}
            \\
        , .{passed});
        const files = try a.alloc(File, 2);
        files[0] = .{ .path = "root.zig", .bytes = try root.toOwnedSliceSentinel(0) };
        files[1] = .{ .path = "lib.zig", .bytes = try lib.toOwnedSliceSentinel(0) };
        return .{ .files = files, .expected = 42 };
    }
};

// quicksilver maps a tag to a union at comptime. One arm fills the result in
// place, and the others store a whole one, whose errors are not all known yet.
const Settled = packed struct(u6) {
    /// What the first arm returns: a tag alone, a record, a constant, an error.
    first: enum(u2) { tag, record, constant, failure },
    inferred: bool,
    optional: bool,
    branches: bool,
    at_comptime: bool,

    fn render(r: Settled, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll("const Kind = union(enum) { plain, sized: struct { n: u8, k: u16 = 2 } };\nconst ready: Kind = .{ .sized = .{ .n = 30 } };\n");
        try w.print("fn pick(t: u8) {s}!{s}Kind {{\n", .{ if (r.inferred) "" else "error{ Odd, Late }", if (r.optional) "?" else "" });
        const first = switch (r.first) {
            .tag => ".plain",
            .record => ".{ .sized = .{ .n = 30 } }",
            .constant => "ready",
            .failure => "error.Odd",
        };
        if (r.branches)
            try w.print("    return if (t == 0) {s} else if (t == 1) .{{ .sized = .{{ .n = 5 }} }} else error.Late;\n}}\n", .{first})
        else
            try w.print("    return switch (t) {{\n        0 => {s},\n        1 => .{{ .sized = .{{ .n = 5 }} }},\n        else => error.Late,\n    }};\n}}\n", .{first});
        try w.print("fn weigh(t: u8) u8 {{\n    const kind = pick(t) catch |e| return if (e == error.Odd) 30 else 3;\n    return switch (kind{s}) {{\n        .plain => 30,\n        .sized => |s| s.n + @as(u8, @intCast(s.k - 2)),\n    }};\n}}\n", .{if (r.optional) ".?" else ""});
        try w.print("fn total() u8 {{\n    return weigh(0) + weigh(1) + weigh(2);\n}}\n{s}pub fn main() u8 {{\n    return 4 + {s};\n}}\n", .{
            if (r.at_comptime) "const known = total();\n" else "",
            if (r.at_comptime) "known" else "total()",
        });
        return single(a, &source, 42);
    }
};

// zigware checks its map after an insertion through a local pointer to a field.
// The map is passed by value, read from the field when the call is made, after
// the key was computed: the parent's address has to stay in its register.
const Borrowed = packed struct(u6) {
    /// What else keeps the parent's address alive until the call.
    parent: enum(u2) { nothing, field, address, both },
    /// Where the key comes from.
    key: enum(u2) { load, copy, sum, call },
    nested: bool,
    direct: bool,

    fn render(r: Borrowed, a: Allocator, _: Family) !Program {
        var source: Io.Writer.Allocating = .init(a);
        const w = &source.writer;
        try w.writeAll(
            \\const Key = struct {
            \\    pad: [6]u64 = @splat(0),
            \\    v: u64,
            \\    fn view(self: Key) u64 {
            \\        return self.v;
            \\    }
            \\    noinline fn read(self: *const Key) u64 {
            \\        return self.v;
            \\    }
            \\};
            \\const Map = struct {
            \\    a: u64,
            \\    b: u64,
            \\    c: u64,
            \\    noinline fn add(self: *Map, n: u64) void {
            \\        self.a += n;
            \\    }
            \\    noinline fn sum(self: Map, key: u64) u64 {
            \\        return self.a + self.b * 2 + self.c * 3 + key;
            \\    }
            \\};
            \\
        );
        const field = if (r.nested) "inner.map" else "map";
        if (r.nested) try w.writeAll("const Inner = struct { pad: [2]u64 = @splat(0), map: Map };\n");
        try w.print("const Parent = struct {{\n    n: u64,\n    pad: [4]u64 = @splat(0),\n    {s},\n    noinline fn keep(self: *Parent, key: *const Key) u64 {{\n", .{if (r.nested) "inner: Inner" else "map: Map"});
        const map = if (r.direct) try std.fmt.allocPrint(a, "self.{s}", .{field}) else "map";
        if (!r.direct) try w.print("        const map = &self.{s};\n", .{field});
        try w.print("        {s}.add(1);\n", .{map});
        if (r.parent == .field or r.parent == .both) try w.print("        {s}.add(self.n);\n", .{map});
        if (r.parent == .address or r.parent == .both) try w.print("        self.{s}.add(2);\n", .{field});
        try w.print("        return {s}.sum({s});\n    }}\n}};\n", .{ map, switch (r.key) {
            .load => "key.v",
            .copy => "key.view()",
            .sum => "key.v ^ key.pad[1]",
            .call => "key.read()",
        } });
        const added: u64 = 1 + @as(u64, if (r.parent == .field or r.parent == .both) 4 else 0) + @as(u64, if (r.parent == .address or r.parent == .both) 2 else 0);
        const init = ".{ .a = 3, .b = 5, .c = 7 }";
        try w.print("pub fn main() u8 {{\n    var p: Parent = .{{ .n = 4, .{s} }};\n    return @intCast(p.keep(&.{{ .v = {d} }}));\n}}\n", .{
            if (r.nested) "inner = .{ .map = " ++ init ++ " }" else "map = " ++ init,
            42 - (3 + added + 10 + 21),
        });
        return single(a, &source, 42);
    }
};
