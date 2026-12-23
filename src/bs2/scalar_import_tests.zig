const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const testing = std.testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "an optional integer alias preserves present zero and null in a selected initializer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const opt = @import("group.zig");
        \\fn read(n: ?i32) u8 { return if (n) |x| @intCast(x + 4) else 2; }
        \\export fn start() u8 { return read(opt.group) * 10 + read(opt.absent); }
        },
        .{ .path = "group.zig", .bytes =
        \\const ids = @import("ids.zig");
        \\const win = @import("builtin").os.tag == .windows;
        \\pub const group: ?ids.Id = if (win) null else 0;
        \\pub const absent: ?ids.Id = if (win) 1 else null;
        },
        .{ .path = "ids.zig", .bytes = "pub const Id = i32;" },
    }, "start", 42);
}

test "an imported tagged union member freezes its record constructor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Value = @import("types.zig").Value;
        \\fn read(v: Value) u8 {
        \\    return switch (v) { .none => 0, .item => |p| if (p.tag.kind == .last) 42 else 1 };
        \\}
        \\export fn start() u8 { return read(Value.selected); }
        },
        .{ .path = "types.zig", .bytes =
        \\const Kind = enum { first, last };
        \\const Tag = union(enum) { kind: Kind, none };
        \\const Payload = struct {
        \\    tag: Tag,
        \\    ok: bool,
        \\    fn make(k: Kind) Payload { return .{ .ok = true, .tag = .{ .kind = k } }; }
        \\};
        \\pub const Value = union(enum) {
        \\    none, item: Payload,
        \\    pub const selected: Value = .{ .item = Payload.make(.last) };
        \\};
        },
    }, "start", 42);
}

test "a forwarding factory keeps a captured slice of imported records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const types = @import("model.zig");
        \\fn Inner(comptime Value: type) type {
        \\    return struct {
        \\        items: Value,
        \\        noinline fn read(self: @This(), other: Value) u8 {
        \\            return self.items[0].id + other[1].id;
        \\        }
        \\    };
        \\}
        \\fn Forward(comptime T: type) type { return Inner(T); }
        \\fn Wrap(comptime T: type) type { return struct { map: Forward(T) }; }
        \\export fn start() u8 {
        \\    const rows = [_]types.Edit{ .{ .id = 17 }, .{ .id = 13 } };
        \\    const other = [_]types.Edit{ .{ .id = 10 }, .{ .id = 25 } };
        \\    const m: Wrap([]const types.Edit) = .{ .map = .{ .items = &rows } };
        \\    return m.map.read(&other);
        \\}
        },
        .{ .path = "model.zig", .bytes =
        \\pub const Edit = struct { id: u8 };
        },
    }, "start", 42);
}

test "captured import projects an enum from an inline struct type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const a = @import("a.zig");
        \\const modules = .{a};
        \\export fn start() u8 {
        \\    inline for (modules) |m| {
        \\        if (comptime @tagName(m.meta.name)[0] == 'h') return 42;
        \\    }
        \\    return 0;
        \\}
        },
        .{ .path = "a.zig", .bytes =
        \\pub const meta = struct { name: enum { other, hello } }{ .name = .hello };
        },
    }, "start", 42);
}

test "inline for retains imports in a target-selected tuple across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const builtin = @import("builtin");
        \\const a = @import("a.zig");
        \\const b = @import("b.zig");
        \\const modules = switch (builtin.os.tag) { .wasi => .{b}, else => .{a, b} };
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    inline for (modules) |m| {
        \\        if (comptime m.meta.value != 0) n = 10 * n + m.value;
        \\    }
        \\    return n;
        \\}
        },
        .{ .path = "a.zig", .bytes = "pub const value: u8 = 4; pub const meta = struct { pub const value = 1; };" },
        .{ .path = "b.zig", .bytes = "pub const value: u8 = 2; const Meta = struct { value: u8 }; pub const meta = Meta{ .value = 3 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const value: u8 = 7; pub const meta = struct { pub const value = 1; };";
    try tests.checkFiles(&s, &files, "start", 72);
    files[2].bytes = "pub const value: u8 = 2; const Meta = struct { value: u8 }; pub const meta = Meta{ .value = 0 };";
    try tests.checkFiles(&s, &files, "start", 7);
}

test "file record literal uses both comptime lengths of an imported factory alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Self = @This();
        \\const api = struct { pub const lib = @import("lib.zig"); };
        \\const Pair = api.lib.Pair(2, 5);
        \\pair: Pair,
        \\export fn start() usize {
        \\    const v: Self = .{ .pair = undefined };
        \\    return v.pair.left.len * 10 + v.pair.right.len;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Pair(comptime a: usize, comptime b: usize) type {
        \\    return struct { left: [a]u8, right: [b]u8 };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 25);
}

test "named record default copies a factory constructor result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Cell = @import("lib.zig").Cell(2, 5);
        \\const seed: Cell = Cell.init(35);
        \\const Holder = struct { cell: Cell = seed };
        \\export fn start() u8 {
        \\    const v: Holder = .{};
        \\    return v.cell.value;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Cell(comptime a: u8, comptime b: u8) type {
        \\    return struct {
        \\        value: u8,
        \\        pub fn init(x: u8) @This() { return .{ .value = x + a + b }; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes =
        \\const Cell = @import("lib.zig").Cell(2, 5);
        \\const Other = @import("lib.zig").Cell(5, 2);
        \\const seed: Other = Other.init(35);
        \\const Holder = struct { cell: Cell = seed };
        \\export fn start() u8 { const v: Holder = .{}; return v.cell.value; }
    ;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "file record literal copies a constant with an empty mutable slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Self = @This();
        \\const Table = struct { apply: *const fn (usize) usize };
        \\table: *const Table,
        \\buffer: []u8,
        \\end: usize = 41,
        \\fn next(n: usize) usize { return n + 1; }
        \\pub const empty: Self = .{ .table = &.{ .apply = next }, .buffer = &.{} };
        \\export fn start() usize {
        \\    var w: Self = .empty;
        \\    w.end = w.table.apply(w.end);
        \\    return w.end + w.buffer.len;
        \\}
    , "start", 42);
}

test "container constant shifts by the reflected integer width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = struct {
        \\    const top: usize = 1 << (@typeInfo(usize).int.bits - 1);
        \\};
        \\export fn start() usize { return Flags.top >> 56; }
    , "start", 128);
}

test "integer reflection payload alias supplies imported widths across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\pub const info = @typeInfo(Word).int;
        \\pub const Double = @Int(.unsigned, 2 * info.bits);
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u16 {
        \\    if (lib.info.signedness != .unsigned) return 1;
        \\    return @bitSizeOf(lib.Double) + lib.info.bits;
        \\}
        },
        .{ .path = "lib.zig", .bytes = "const Word = u16;\n" ++ body },
    };
    try tests.checkFiles(&s, &files, "start", 48);
    files[1].bytes = "const Word = u32;\n" ++ body;
    try tests.checkFiles(&s, &files, "start", 96);
    files[1].bytes = "const Word = i32;\n" ++ body;
    try tests.checkFiles(&s, &files, "start", 1);
}

test "field defaults truncate to the declared integer across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Config = struct { mask: u8 = @truncate(seed) };
        \\const config: Config = .{};
        \\export fn main() u8 { return config.mask; }
    ;
    try tests.checkSource(&s, "const seed = 0x1234;\n" ++ body, "main", 52);
    try tests.checkSource(&s, "const seed: u16 = 0x5678;\n" ++ body, "main", 120);
    try testing.expectError(error.TypeMismatch, s.begin("const seed: i16 = 1;\n" ++ body, "main"));
    try tests.checkSource(&s,
        \\const Config = struct { delta: i5 = @truncate(0x3d) };
        \\export fn main() u8 { const c: Config = .{}; return if (c.delta == -3) 17 else 0; }
    , "main", 17);
}

test "a file constructor returning @This() follows imported field layouts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Cursor = @import("Cursor.zig");
        \\export fn main() u8 { const c = Cursor.init("abc"); return c.input[c.pos.index]; }
        },
        .{ .path = "Cursor.zig", .bytes =
        \\const Position = @import("Position.zig");
        \\pos: Position, input: []const u8,
        \\pub fn init(input: []const u8) @This() { return .{ .pos = .{}, .input = input }; }
        },
        .{ .path = "Position.zig", .bytes = "index: u8 = 1," },
    };
    try tests.checkFiles(&s, &files, "main", 'b');
    files[2].bytes = "index: usize = 2,";
    try tests.checkFiles(&s, &files, "main", 'c');
}

test "a fallible file constructor can default a named optional tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Self = @This();
        \\const Piece = union(enum) { raw: []const u8, decoded: []const u8 };
        \\text: []const u8,
        \\part: ?Piece
    ;
    const tail =
        \\,
        \\pub fn parse(input: []const u8) error{Invalid}!Self {
        \\    if (input.len == 0) return error.Invalid;
        \\    return .{ .text = input };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const r = @import("Item.zig").parse("abc") catch return 1;
        \\    if (r.part != null) return 2;
        \\    return r.text[1];
        \\}
        },
        .{ .path = "Item.zig", .bytes = head ++ " = null" ++ tail },
    };
    try tests.checkFiles(&s, &files, "main", 'b');
    files[1].bytes = head ++ tail;
    try testing.expectError(error.MissingMember, s.compileFiles(&files, "main"));
}

test "a selected void field accepts the corresponding void default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const enabled = false;
        \\const State = struct { guard: if (enabled) u32 else void = if (enabled) 99 else {}, code: u8 = 43 };
        \\export fn main() u8 { const state: State = .{}; return state.code; }
    , "main", 43);
}

test "file record literal resolves callback parameter aliases at file scope" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib =
        \\const Self = @This();
        \\const Byte = u8;
        \\const Table = struct { read: *const fn (u8) u8 };
        \\table: *const Table,
        \\pub const ready: Self = .{ .table = &.{ .read = read } };
        \\fn read(n: Byte) u8 { return n + 1; }
    ;
    const root =
        \\const Options = struct { device: @import("device.zig") };
        \\fn run(opts: Options) u8 { return opts.device.table.read(41); }
        \\export fn main() u8 { return run(.{ .device = .ready }); }
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "device.zig", .bytes = lib } }, "main", 42);
}

test "nested defaults preserve the constructor's callback table and surrounding fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib =
        \\pub const Table = struct { read: *const fn () u8 };
        \\fn answer() u8 { return 39; }
        \\pub const Interface = struct { table: *const Table, buffer: []u8 };
        \\pub fn make(buf: []u8) Interface { return .{ .table = &.{ .read = answer }, .buffer = buf }; }
        \\pub const Device = struct { interface: Interface, handle: u8 };
    ;
    const root =
        \\const pkg = @import("device.zig");
        \\const State = struct { device: pkg.Device = .{ .interface = pkg.make(&.{}), .handle = 3 } };
        \\export fn main() u8 { const state: State = .{}; return state.device.interface.table.read() + state.device.handle; }
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "device.zig", .bytes = lib } }, "main", 42);
}

test "record defaults use the selected struct and file's own constants" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib =
        \\const Self = @This();
        \\n: u8,
        \\pub const empty: Self = .{ .n = 17 };
        \\const Selected = switch (@import("builtin").os.tag) {
        \\    .windows => void,
        \\    else => struct {
        \\        n: u8,
        \\        pub const empty: Selected = .{ .n = 25 };
        \\    },
        \\};
        \\pub const Options = struct { selected: Selected = .empty, file: Self = .empty };
    ;
    const root =
        \\export fn start() u8 {
        \\    const opts: @import("lib.zig").Options = .{};
        \\    return opts.selected.n + opts.file.n;
        \\}
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = lib } }, "start", 42);
}

test "projected optional integer keeps its type through orelse return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\export fn start() u64 {
        \\    const n = @import("api.zig").options.size orelse return 7;
        \\    return n;
        \\}
    ;
    const api =
        \\const Options = struct { size: ?u64 = 1 << 18, other: []const u8 = "" };
        \\pub const options: Options =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = api ++ ".{};" },
    };
    try tests.checkFiles(&s, &files, "start", 262144);
    files[1].bytes = api ++ ".{ .size = null };";
    try tests.checkFiles(&s, &files, "start", 7);
    files[1].bytes = api ++ ".{ .size = 0 };";
    try tests.checkFiles(&s, &files, "start", 0);
    files[1].bytes = api ++ ".{ .size = -1 };";
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
}

test "an imported tuple table checks its length before runtime indexing" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const data = @import("data.zig");
        \\fn pick(i: u8) u32 {
        \\    if (i >= data.table.len) return 7;
        \\    const pair = data.table[i];
        \\    return pair[0] + pair[1];
        \\}
        \\export fn start() u32 { return pick(1) + pick(2); }
        },
        .{ .path = "data.zig", .bytes = "pub const table = [2]struct { u32, u5 }{ .{ 9, 1 }, .{ 32, 3 } };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a root constant reads a table's outer length and validates rows on replay" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u8 { return size; }
        \\const size: comptime_int = rows.len;
        \\const rows: [
    ;
    const rows = "][2]u64 = .{ .{ 1, 2 }, .{ 3, 4 }, .{ 5, 6 }";
    try tests.checkSource(&s, head ++ "3" ++ rows ++ " };", "start", 3);
    try testing.expectError(error.ArrayLengthMismatch, s.begin(head ++ "4" ++ rows ++ " };", "start"));
    try testing.expectError(error.OutOfRange, s.begin(head ++ "4" ++ rows ++ ", .{ 7, -1 } };", "start"));
    try testing.expectError(error.ExpressionTooDeep, s.begin(head ++ "size" ++ rows ++ " };", "start"));
    try tests.checkSource(&s, head ++ "4" ++ rows ++ ", .{ 7, 8 } };", "start", 4);
}

test "an optional function constant selects the fallback when the root has no override" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\export fn start() u8 {
        \\    const get = @import("api.zig").Options.get orelse return 42;
        \\    return get();
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes =
        \\const root = @import("root");
        \\const Api = struct { const Result = u8; };
        \\pub const Options = struct {
        \\    pub const get: ?fn () switch (@import("builtin").object_format) {
        \\        .elf => Api.Result,
        \\        else => u16,
        \\    } = if (@hasDecl(root, "custom")) root.custom else null;
        \\};
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "pub const unrelated = 1;";
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(1, s.committed.?.reused);
    files[0].bytes = root ++ "pub fn custom() u8 { return 17; }";
    try tests.checkFiles(&s, &files, "start", 17);
    files[0].bytes = root ++ "pub fn custom() u16 { return 17; }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a method follows a sibling namespace alias through re-exports and edits" {
    const head =
        \\const api = @import("api.zig");
        \\const Impl = struct {
        \\    const platform = api.
    ;
    const tail =
        \\    fn read() u8 { return platform.finish(platform.tls.prepare(platform.tls.size)); }
        \\};
        \\export fn start() u8 { return Impl.read(); }
    ;
    const left = "pub const tls = struct { pub const size = 40; pub fn prepare(n: u8) u8 { return n + 1; } }; ";
    const finish = "fn finish(n: u8) u8 { return n + 1; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "left;" ++ tail },
        .{ .path = "api.zig", .bytes = "pub const left = @import(\"left.zig\"); pub const right = @import(\"right.zig\");" },
        .{ .path = "left.zig", .bytes = left ++ "pub " ++ finish },
        .{ .path = "right.zig", .bytes = "pub const tls = struct { pub const size = 12; pub fn prepare(n: u8) u8 { return n + 2; } }; pub fn finish(n: u8) u8 { return n + 3; }" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "right;" ++ tail;
    try tests.checkFiles(&s, &files, "start", 17);
    files[2].bytes = left ++ finish;
    files[0].bytes = head ++ "left;" ++ tail;
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "an imported constant calls its callback field without an implicit receiver" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\const Make = *const fn ([]const u8) Product;
        \\const Table = struct { make: Make };
        \\const Product = struct {
        \\    n: usize,
        \\    pub fn read(self: Product) u8 { return @intCast(self.n); }
        \\};
        \\fn count(bytes: []const u8) Product { return .{ .n = bytes.len }; }
        \\fn twice(bytes: []const u8) Product { return .{ .n = 2 * bytes.len }; }
        \\pub const table = Table{ .make =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const product = @import("api.zig").table.make("abcde");
        \\export fn start() u8 { return product.read(); }
        },
        .{ .path = "api.zig", .bytes = api ++ " count };" },
    };
    try tests.checkFiles(&s, &files, "start", 5);
    files[1].bytes = api ++ " twice };";
    try tests.checkFiles(&s, &files, "start", 10);
}

test "a selected record constant supplies a callback receiver without a local copy" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\const Service = @import("Service.zig");
        \\pub const Options = struct {
        \\    pub const service: Service = if (@hasDecl(@import("root"), "custom")) @import("root").custom else Service.make();
        \\};
    ;
    const service =
        \\const Self = @This();
        \\pub const Table = struct { apply: *const fn (u8) u8 };
        \\table: *const Table,
        \\arg: u8,
        \\fn add(n: u8) u8 { return n + 5; }
        \\pub fn make() Self { return .{ .table = &.{ .apply = add }, .arg = 37 }; }
    ;
    const root =
        \\const api = @import("api.zig");
        \\export fn start() u8 { return api.Options.service.table.apply(api.Options.service.arg); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = api },
        .{ .path = "Service.zig", .bytes = service },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    var edited: [service.len:0]u8 = undefined;
    _ = std.mem.replace(u8, service, "arg = 37", "arg = 12", &edited);
    files[2].bytes = &edited;
    try tests.checkFiles(&s, &files, "start", 17);

    const custom =
        \\const Service = @import("Service.zig");
        \\fn twice(n: u8) u8 { return n * 2; }
        \\pub const custom: Service = .{ .table = &.{ .apply = twice }, .arg =
    ;
    var overrides = files ++ [_]Session.Source{.{ .path = "provider.zig", .bytes = custom ++ "19 };" }};
    overrides[0].bytes = root ++ "pub const custom = @import(\"provider.zig\").custom;";
    try tests.checkFiles(&s, &overrides, "start", 38);
    overrides[3].bytes = custom ++ "11 };";
    try tests.checkFiles(&s, &overrides, "start", 22);
    try tests.checkFiles(&s, &files, "start", 17);
}

test "a static optional method receiver follows the selected declaration across edits" {
    const root = "const lib = @import(\"lib.zig\"); export fn start() u8 { const result = lib.Options.result; return result.code; }";
    const lib =
        \\const root = @import("root");
        \\pub const Device = @import("Device.zig");
        \\pub const Options = struct {
        \\    const selected: ?*const Device = if (@hasDecl(root, "custom")) root.custom else Device.default;
        \\    pub const result: Device = if (@hasDecl(root, "override")) root.override else selected.?.read();
        \\};
    ;
    const device =
        \\code: u8,
        \\pub fn read(self: *const @This()) @This() { return .{ .code = self.code + 1 }; }
        \\pub const default: *const @This() = &instance;
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib },
        .{ .path = "Device.zig", .bytes = device ++ "const instance: @This() = .{ .code = 16 };" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 17);
    files[0].bytes = "export fn start() u8 { return @import(\"lib.zig\").Options.result.code; }";
    try tests.checkFiles(&s, &files, "start", 17);
    files[2].bytes = device ++ "const instance: @This() = .{ .code = 22 };";
    try tests.checkFiles(&s, &files, "start", 23);
    files[0].bytes = root ++ "const instance: lib.Device = .{ .code = 41 }; pub const custom: *const lib.Device = &instance;";
    files[2].bytes = device ++ "const instance: @This() = @compileError(\"unselected default\");";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "pub const custom: ?*const lib.Device = null;";
    try testing.expectError(error.ComptimeError, s.compileFiles(&files, "start"));
    try testing.expectEqualStrings("lib.zig", s.diagnostic.?.file);
    try testing.expectEqualStrings("unable to unwrap null", s.diagnostic.?.reason.lowering);
    files[0].bytes = root;
    files[2].bytes = device ++ "const instance: @This() = .{ .code = 22 };";
    try tests.checkFiles(&s, &files, "start", 23);
}

test "a namespace record supplies both a callback table and its argument across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\const Table = struct { read: *const fn (u8) u8 };
        \\const Device = struct { table: *const Table, code: u8 };
        \\fn read(code: u8) u8 { return code + 3; }
        \\fn make(code: u8) Device { return .{ .table = &.{ .read = read }, .code = code }; }
        \\pub const Options = struct { pub const device: Device = make(
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u8 { return api.Options.device.table.read(api.Options.device.code); }
        },
        .{ .path = "api.zig", .bytes = api ++ "39); };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = api ++ "14); };";
    try tests.checkFiles(&s, &files, "start", 17);
}

test "a static optional method mutates only the selected global" {
    const root = "const lib = @import(\"lib.zig\"); export fn start() u8 { lib.selected.?.bump(); return lib.read(); }";
    const lib =
        \\pub const Counter = struct {
        \\    n: u8,
        \\    pub fn bump(self: *Counter) void { self.n += 3; }
        \\};
        \\var a: Counter = .{ .n = 7 };
        \\var b: Counter = .{ .n = 7 };
        \\pub fn read() u8 { return a.n; }
        \\pub const selected: ?*Counter =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib ++ " &a;" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 10);
    files[1].bytes = lib ++ " &b;";
    try tests.checkFiles(&s, &files, "start", 7);
    try testing.expect(s.committed.?.reused != 0);
}

test "capturing a selected optional pointer mutates the chosen global across root edits" {
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return lib.run(); }
    ;
    const lib =
        \\const root = @import("root");
        \\pub const Counter = struct {
        \\    n: u8,
        \\    fn bump(self: *Counter) void { self.n += 3; }
        \\};
        \\var a: Counter = .{ .n = 7 };
        \\pub var b: Counter = .{ .n = 7 };
        \\const fallback: *Counter = &a;
        \\const Options = struct {
        \\    const selected: ?*Counter = if (@hasDecl(root, "custom")) root.custom else fallback;
        \\};
        \\pub fn run() u8 {
        \\    if (Options.selected) |p| p.bump();
        \\    return a.n * 10 + b.n;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 107);
    files[0].bytes = root ++ "pub const custom: ?*lib.Counter = &lib.b;";
    try tests.checkFiles(&s, &files, "start", 80);
    try testing.expect(s.committed.?.reused != 0);
    files[0].bytes = root ++ "pub const custom: *const lib.Counter = &lib.b;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = root ++ "pub const custom: ?*lib.Counter = null;";
    try tests.checkFiles(&s, &files, "start", 77);
    files[0].bytes = root;
    try tests.checkFiles(&s, &files, "start", 107);
}

test "method scalar reads replay sibling declarations in the current revision" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn main() u8 { return lib.Table.read(); }
    };
    const prefix =
        \\const offset: u8 = 2;
        \\pub const Table = struct {
        \\    pub fn read() u8 { return value; }
        \\    const value: u8 = base + offset;
    ;
    inline for (.{ "const base: u8 = 40;", "const base: u8 = 11;", "const other = 1; const base: u8 = 11;" }, .{ 42, 13, 13 }, .{ 0, 1, 2 }) |edit, expected, reused| {
        const lib: Session.Source = .{ .path = "lib.zig", .bytes = prefix ++ edit ++ "};" };
        try tests.checkFiles(&s, &.{ root, lib }, "main", expected);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
    const invalid: Session.Source = .{ .path = "lib.zig", .bytes = prefix ++ "const base: u8 = 256; };" };
    try testing.expectError(error.OutOfRange, s.compileFiles(&.{ root, invalid }, "main"));
}

test "a projected constructor rechecks its private splat operand" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const item = @import("lib.zig").bundle.item;
        \\    return item.table[1][2];
        \\}
    };
    const prefix =
        \\const Bundle = struct { item: Item };
        \\pub const bundle = Bundle{ .item = Item.init() };
        \\const Item = struct {
        \\    table: [2][3]u8,
        \\    fn init() Item { return Item{ .table = @splat(@splat(fill)) }; }
        \\    const fill: u8 =
    ;
    inline for (.{ "42", "13" }, .{ 42, 13 }) |edit, expected| {
        const lib: Session.Source = .{ .path = "lib.zig", .bytes = prefix ++ edit ++ "; };" };
        try tests.checkFiles(&s, &.{ root, lib }, "main", expected);
    }
}

test "a sibling enum constant calls its file type's method in a comptime check" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Kind = enum(u8) {
        \\    low, high,
        \\    fn isHigh(k: Kind) bool { return k == .high; }
        \\};
        \\const Options = struct {
        \\    const code = 7;
        \\    comptime { if (!current.isHigh()) @compileError("invalid options"); }
        \\    const current: Kind =
    ;
    const end =
        \\};
        \\export fn start() u8 { return Options.code; }
    ;
    try tests.checkSource(&s, source ++ ".high;" ++ end, "start", 7);
    try testing.expectError(error.ComptimeError, s.begin(source ++ ".low;" ++ end, "start"));
    try testing.expectEqualStrings("invalid options", s.diagnostic.?.reason.lowering);
}

test "a namespace option projects in the selected initializer and field default scopes" {
    const root = "const lib = @import(\"lib.zig\"); export fn start() u8 { return lib.Options.settings.limit; }";
    const lib =
        \\const root = @import("root");
        \\pub const Settings = struct { limit: u8 = base, const base = 11; };
        \\pub const Options = struct {
        \\    const base = 17;
        \\    pub const settings: Settings = if (@hasDecl(root, "custom")) root.custom else .{ .limit = base };
        \\};
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 17);
    files[0].bytes = root ++ "pub const custom: lib.Settings = .{ .limit = base }; const base = 42;";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "pub const custom: lib.Settings = .{};";
    try tests.checkFiles(&s, &files, "start", 11);
    files[0].bytes = root ++ "pub const custom: lib.Settings = .{ .limit = 256 };";
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "start"));
}

test "a projected record rejects an edit that breaks only its unread fields" {
    const valid = .{ "pub const limit = 7;", "pub const Tag = enum { p, q };", "pub const Kind = union(enum) { num: u8, c };" };
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const lib = @import(\"lib.zig\"); export fn start() u8 { return lib.settings.n; }" },
        .{ .path = "lib.zig", .bytes =
        \\const types = @import("types.zig");
        \\pub const Settings = struct { a: u8, tag: types.Tag = .p, k: *const types.Kind, n: u8 };
        \\pub const settings: Settings = .{ .a = types.limit, .tag = .q, .k = &.{ .num = types.limit }, .n = 5 };
        },
        .{ .path = "types.zig", .bytes = valid[0] ++ valid[1] ++ valid[2] },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "pub const limit = 300;" ++ valid[1] ++ valid[2], error.OutOfRange },
        .{ valid[0] ++ "pub const Tag = enum { p, r };" ++ valid[2], error.MissingMember },
        .{ valid[0] ++ "pub const Tag = enum { q, r };" ++ valid[2], error.MissingMember },
        .{ valid[0] ++ valid[1] ++ "pub const Kind = union(enum) { num: u2, c };", error.OutOfRange },
        .{ valid[0] ++ valid[1] ++ "pub const Kind = union(enum) { other: u8, c };", error.MissingMember },
    }) |edit| {
        files[2].bytes = valid[0] ++ valid[1] ++ valid[2];
        try tests.checkFiles(&s, &files, "start", 5);
        files[2].bytes = edit[0];
        try testing.expectError(edit[1], s.compileFiles(&files, "start"));
    }
    files[2].bytes = "pub const limit = 8;" ++ valid[1] ++ valid[2];
    try tests.checkFiles(&s, &files, "start", 5);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "readers of one record constant follow dependency edits and ignore unrelated ones" {
    const readers =
        \\const lib = @import("lib.zig");
        \\fn first() u8 { return lib.settings.n; }
        \\fn second() u8 { return lib.settings.a; }
        \\fn third() u8 { return lib.settings.n + 1; }
        \\
    ;
    const all = readers ++ "export fn start() u8 { return first() + second() + third(); }";
    const last = readers ++ "export fn start() u8 { return third(); }";
    const limits = "pub const limit: u16 = 7; pub const small: u8 = 4; ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = all },
        .{ .path = "lib.zig", .bytes =
        \\const types = @import("types.zig");
        \\const Settings = struct { a: u8, b: u8 = types.small, k: *const types.Kind = &.{ .num = 1 }, n: u8 };
        \\const other: Settings = .{ .a = 1, .n = types.limit };
        \\pub const settings: Settings = .{ .a = 9, .b = other.b, .n = 5 };
        },
        .{ .path = "types.zig", .bytes = limits ++ "pub const Kind = union(enum) { num: u8 };" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 20);
    // The constant still checks, so all four functions keep their code.
    for ([_][:0]const u8{
        limits ++ "pub const Kind = union(enum) { num: u8 }; pub const unrelated: u8 = 3;",
        "pub const limit: u16 = 8; pub const small: u8 = 6; pub const Kind = union(enum) { c, num: u16 };",
    }) |bytes| {
        files[2].bytes = bytes;
        try tests.checkFiles(&s, &files, "start", 20);
        try testing.expectEqual(4, s.committed.?.reused);
    }
    inline for (.{
        .{ "pub const limit: u16 = 256; pub const small: u8 = 4; pub const Kind = union(enum) { num: u8 };", error.OutOfRange },
        .{ "pub const limit: u16 = 7; pub const small = 256; pub const Kind = union(enum) { num: u8 };", error.OutOfRange },
        .{ limits ++ "pub const Kind = union(enum) { word: u8 };", error.MissingMember },
    }) |edit| {
        const valid = files[2].bytes;
        files[2].bytes = edit[0];
        for ([_][:0]const u8{ all, last, all }) |root| {
            files[0].bytes = root;
            try testing.expectError(edit[1], s.compileFiles(&files, "start"));
        }
        files[2].bytes = valid;
        try tests.checkFiles(&s, &files, "start", 20);
        try testing.expectEqual(4, s.committed.?.reused);
    }
}

test "an edit can close and repair a dependency loop between unread fields" {
    const diamond = "const s = @import(\"s.zig\"); const H = @import(\"root.zig\").H; pub const l: H = .{ .a = s.s.n }; pub const r: H = .{ .b = s.s.n };";
    const open = "const lib = @import(\"lib.zig\"); const H = @import(\"root.zig\").H; pub const s: H = .{ .a = 7 };";
    const closed = "const lib = @import(\"lib.zig\"); const H = @import(\"root.zig\").H; pub const s: H = .{ .a = lib.r.n };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\pub const H = struct { a: u8 = 1, b: u8 = 2, n: u8 = 5 };
        \\const h: H = .{ .a = lib.l.n, .b = lib.r.n };
        \\fn first() u8 { return h.n; }
        \\fn second() u8 { return lib.r.n; }
        \\export fn start() u8 { return first() + second(); }
        },
        .{ .path = "lib.zig", .bytes = diamond },
        .{ .path = "s.zig", .bytes = closed },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    // Closed from the start, then repaired, closed and repaired again.
    try testing.expectError(error.DependencyLoop, s.compileFiles(&files, "start"));
    for (0..2) |i| {
        files[2].bytes = open;
        try tests.checkFiles(&s, &files, "start", 10);
        if (i != 0) try testing.expectEqual(3, s.committed.?.reused);
        files[2].bytes = closed;
        try testing.expectError(error.DependencyLoop, s.compileFiles(&files, "start"));
        try testing.expectError(error.DependencyLoop, s.compileFiles(&files, "start"));
    }
}

test "an unread field loads the library file that declares its type" {
    const root = "const S = struct { tag: @import(\"std\").kinds.Tag, n: u8 }; const settings: S = .{ .tag = .q, .n = 5 }; var bytes: [settings.n]u8 = undefined; export fn start() u8 { return bytes.len; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "std:std.zig", .bytes = "pub const kinds = @import(\"kinds.zig\");" },
        .{ .path = "std:kinds.zig", .bytes = "pub const Tag = enum { p, q };" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 5);
    files[2].bytes = "pub const Tag = enum { p, r };";
    try testing.expectError(error.MissingMember, s.compileFiles(&files, "start"));
}

test "a runtime failure reads the whole namespace record selected by a root override" {
    const root =
        \\const lib = @import("lib.zig");
        \\var events: u8 = 0;
        \\fn check(ok: bool) !void {
        \\    if (!ok) {
        \\        const config = lib.Options.config;
        \\        events += config.code;
        \\        return error.Bad;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    check(true) catch return 2;
        \\    if (events != 0) return 3;
        \\    check(false) catch return events;
        \\    return 4;
        \\}
    ;
    const lib =
        \\const root = @import("root");
        \\pub const Config = @import("Config.zig");
        \\pub const Options = struct {
        \\    const fallback = 17;
        \\    pub const config: Config = if (@hasDecl(root, "custom")) root.custom else Config.init(fallback);
        \\};
    ;
    const config =
        \\code: u8,
        \\pub fn init(code: u8) @This() { return .{ .code = code }; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib },
        .{ .path = "Config.zig", .bytes = config },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 17);
    files[0].bytes = root ++ "pub const custom: lib.Config = .{ .code = 42 };";
    files[2].bytes = "code: u8,"; // The override no longer needs init.
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(1, s.committed.?.reused);
    files[0].bytes = root ++ "pub const custom: lib.Config = .{ .code = 256 };";
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "start"));
    files[0].bytes = root;
    files[2].bytes = config;
    try tests.checkFiles(&s, &files, "start", 17);
}

test "scalar projection replays the selected initializer and declaration default" {
    const root = "const lib = @import(\"lib.zig\"); export fn start() u8 { return lib.settings.limit; }";
    const lib =
        \\const root = @import("root");
        \\pub const Settings = struct { limit: u8 = base, enabled: bool = false };
        \\pub const settings: Settings = if (@hasDecl(root, "custom")) root.custom else .{};
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib ++ "const base = 17;" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 17);
    files[0].bytes = root ++ "pub const custom: lib.Settings = .{ .limit = base }; const base = 42;";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = lib ++ "const base = 256;";
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "start"));
    files[1].bytes = lib ++ "const base = 23;";
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(1, s.committed.?.reused);
    files[0].bytes = root ++ "pub const custom: lib.Settings = .{ .enabled = if (base > 3) true else false }; const base = 9;";
    try tests.checkFiles(&s, &files, "start", 23);
    files[0].bytes = root ++ "pub const custom: lib.Settings = .{ .limit = if (base > 3) 9 else 8 }; const base = 2;";
    try tests.checkFiles(&s, &files, "start", 8);
    files[0].bytes = root;
    try tests.checkFiles(&s, &files, "start", 23);
}

test "reflected record address checks the selected initializer without a runtime layout" {
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { lib.check(); return lib.settings.limit; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes =
        \\const root = @import("root");
        \\fn noop() void {}
        \\fn visit(comptime T: type) void { _ = &@field(T, "settings"); }
        \\pub fn check() void { visit(@This()); }
        \\pub const Settings = struct { limit: u8 = 7, hook: fn () void = noop };
        \\pub const settings: Settings = if (@hasDecl(root, "custom")) root.custom else .{};
        },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 7);
    files[0].bytes = root ++ "pub const custom: lib.Settings = .{ .limit = 42 };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++
        \\pub const custom: lib.Settings = .{ .limit = 42, .hook = bad };
        \\fn bad() u8 { return 1; }
    ;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "explicit comptime reads imported and local constants across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const options = @import("opts.zig");
        \\const local = options.enabled;
        \\export fn start() u8 {
        \\    if (comptime options.enabled) return 42;
        \\    if (comptime local) return 5;
        \\    return 13;
        \\}
        },
        .{ .path = "opts.zig", .bytes = "pub const enabled: bool = true;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const enabled: bool = false;";
    try tests.checkFiles(&s, &files, "start", 13);
}

test "projected enum fields select target switch arms in the declaring file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const cfg = @import("lib.zig").cfg;
        \\export fn start() u8 { return if (cfg.a == .high and cfg.b == .low) 42 else 1; }
        },
        .{ .path = "lib.zig", .bytes =
        \\const builtin = @import("builtin");
        \\const Level = enum { low, high };
        \\const Config = struct { a: Level, b: Level };
        \\pub const cfg: Config = .{
        \\    .a = switch (builtin.os.tag) { .linux => .high, else => @compileError("inactive") },
        \\    .b = switch (builtin.os.tag) { .windows => .high, else => .low },
        \\};
        },
    }, "start", 42);
}

test "projected enum follows qualified mode default and root override" {
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return @backingInt(lib.settings.level); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes =
        \\const root = @import("root");
        \\const log = @import("log.zig");
        \\pub const Settings = struct { level: log.Level = log.default_level };
        \\pub const settings: Settings = if (@hasDecl(root, "custom")) root.custom else .{};
        },
        .{ .path = "log.zig", .bytes =
        \\const builtin = @import("builtin");
        \\pub const Level = enum(u8) { quiet = 3, normal = 7, verbose = 19 };
        \\pub const default_level: Level = switch (builtin.mode) {
        \\    .debug => .verbose,
        \\    .safe, .fast, .small => .normal,
        \\};
        },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 19);
    const alias =
        \\const lib = @import("lib.zig");
        \\const level = lib.settings.level;
        \\const enabled = level != .quiet;
        \\export fn start() u8 { return if (enabled) @backingInt(level) else 0; }
    ;
    files[0].bytes = alias;
    try tests.checkFiles(&s, &files, "start", 19);
    files[2].bytes =
        \\pub const Level = enum(u8) { quiet = 3, normal = 7, verbose = 19 };
        \\pub const default_level = .normal;
    ;
    try tests.checkFiles(&s, &files, "start", 7);
    const override = "pub const custom: lib.Settings = .{ .level = .quiet };";
    files[0].bytes = alias ++ override;
    try tests.checkFiles(&s, &files, "start", 0);
    files[0].bytes = root ++ override;
    try tests.checkFiles(&s, &files, "start", 3);
    files[0].bytes = root ++ "pub const custom: lib.Settings = .{ .level = if (@import(\"builtin\").is_test) .quiet else .verbose };";
    try tests.checkFiles(&s, &files, "start", 19);
    files[0].bytes = root ++ override;
    files[2].bytes =
        \\pub const Level = enum(u8) { quiet = 3, normal = 7, verbose = 19 };
        \\const Other = enum(u8) { verbose = 19 };
        \\pub const default_level: Other = .verbose;
    ;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "projected function fields select imported defaults and private root overrides" {
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return lib.options.write(.warn, .net, "x", @as(u8, 5)); }
    ;
    const custom = root ++
        \\pub const custom: lib.Options = .{ .write = override };
        \\fn override(comptime level: lib.log.Level, comptime scope: @EnumLiteral(), comptime fmt: []const u8, arg: anytype) u8 {
        \\    _ = level; _ = scope; _ = fmt;
        \\    return arg + 37;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes =
        \\const root = @import("root");
        \\pub const log = @import("log.zig");
        \\pub const Options = struct {
        \\    write: fn (comptime level: log.Level, comptime scope: @EnumLiteral(), comptime fmt: []const u8, arg: anytype) u8 = log.write,
        \\};
        \\pub const options: Options = if (@hasDecl(root, "custom")) root.custom else .{};
        },
        .{ .path = "log.zig", .bytes =
        \\pub const Level = enum { warn, info };
        \\pub fn write(comptime level: Level, comptime scope: @EnumLiteral(), comptime fmt: []const u8, arg: anytype) u8 {
        \\    _ = level; _ = scope; _ = fmt;
        \\    return arg + 12;
        \\}
        },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 17);
    files[0].bytes = custom;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++
        \\pub const custom: lib.Options = .{ .write = override };
        \\const Other = enum { warn, info };
        \\fn override(comptime level: Other, comptime scope: @EnumLiteral(), comptime fmt: []const u8, arg: anytype) u8 {
        \\    _ = level; _ = scope; _ = fmt;
        \\    return arg + 37;
        \\}
    ;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[0].bytes = root ++ "pub const custom: lib.Options = .{};";
    try tests.checkFiles(&s, &files, "start", 17);
}

test "inline iteration projects default and overridden slices of comptime records" {
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return lib.lookup(.red) * 10 + lib.lookup(.blue); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes =
        \\const root = @import("root");
        \\const Level = enum(u8) { low = 2, high = 4 };
        \\pub const Entry = struct { key: @EnumLiteral(), level: Level };
        \\pub const Settings = struct { levels: []const Entry = &.{} };
        \\const settings: Settings = if (@hasDecl(root, "custom")) root.custom else .{};
        \\pub fn lookup(comptime key: @EnumLiteral()) u8 {
        \\    inline for (settings.levels) |entry| {
        \\        if (entry.key == key) return @backingInt(entry.level);
        \\    }
        \\    return 1;
        \\}
        },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 11);
    files[0].bytes = root ++ "pub const custom: lib.Settings = .{ .levels = &.{ .{ .level = .low, .key = .blue }, .{ .key = .red, .level = .high } } };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "pub const custom: lib.Settings = .{ .levels = &.{ .{ .key = .red, .level = .low } } };";
    try tests.checkFiles(&s, &files, "start", 21);
    files[0].bytes = root ++ "pub const custom: lib.Settings = .{ .levels = &[_]lib.Entry{ .{ .key = .blue, .level = .high } } };";
    try tests.checkFiles(&s, &files, "start", 14);
    files[0].bytes = root ++
        \\const config = @import("config.zig");
        \\pub const custom: lib.Settings = .{ .levels = &[_]lib.Entry{
        \\    .{ .key = .red, .level = @fromBackingInt(@intCast(config.level)) },
        \\    .{ .key = .blue, .level = .low },
        \\} };
    ;
    var configured = files ++ [_]Session.Source{.{ .path = "config.zig", .bytes = "pub const level: u16 = 4;" }};
    try tests.checkFiles(&s, &configured, "start", 42);
    configured[2].bytes = "pub const level: u16 = 2;";
    try tests.checkFiles(&s, &configured, "start", 22);
    configured[2].bytes = "pub const level: u16 = 3;";
    try testing.expectError(error.InvalidEnumTag, s.compileFiles(&configured, "start"));
    files[0].bytes = root ++ "pub const custom: lib.Settings = .{ .levels = &[1]lib.Settings{ .{ .key = .blue, .level = .high } } };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[0].bytes = root ++ "pub const custom: lib.Settings = .{ .levels = &[2]lib.Entry{ .{ .key = .blue, .level = .high } } };";
    try testing.expectError(error.ArrayLengthMismatch, s.compileFiles(&files, "start"));
    files[0].bytes = root ++ "pub const custom: lib.Settings = .{ .levels = &.{} };";
    try tests.checkFiles(&s, &files, "start", 11);
}

test "sibling and qualified calls share the nested method's namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Outer = struct {
        \\    fn read() u8 { return Inner.get(); }
        \\    const Inner = struct {
    ;
    const tail =
        \\    };
        \\};
        \\export fn start() u8 { return Outer.read() + Outer.Inner.get(); }
    ;
    try tests.checkSource(&s, head ++ "fn get() u8 { return 21; }" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "fn get() u8 { return 18; }" ++ tail, "start", 36);
    try testing.expectError(error.UnknownFunction, s.compile(head ++ tail ++ "fn get() u8 { return 9; }", "start"));
}

test "a nested method follows edits to an imported namespace alias in its parent" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const lib = @import("lib.zig");
        \\const Pool = struct {
        \\    const api = lib.
    ;
    const tail =
        \\;
        \\    const Header = struct {
        \\        fn read(x: u8) u8 { return api.add(x); }
        \\    };
        \\};
        \\export fn start() u8 { return Pool.Header.read(35); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "A" ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\pub const A = struct { pub fn add(x: u8) u8 { return x + 7; } };
        \\pub const B = struct { pub fn add(x: u8) u8 { return x + 2; } };
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "B" ++ tail;
    try tests.checkFiles(&s, &files, "start", 37);
}

test "enum namespace constructor supplies a receiver through a comptime type parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Palette(comptime T: type) type {
        \\    return struct {
        \\        value: u8,
        \\        pub fn init(v: T) @This() { return .{ .value = @intFromEnum(v) }; }
        \\        pub fn read(self: @This()) T { return if (self.value == 2) .green else .red; }
        \\    };
        \\}
        \\const Color = enum {
        \\    red, blue, green,
        \\    pub const palette = Palette(Color).init(.green);
        \\};
        \\fn selected(comptime E: type) E { return E.palette.read(); }
        \\export fn start() u8 { return @intFromEnum(selected(Color)) + @as(u8, @intFromEnum(Color.palette.read())); }
    , "start", 4);
}

test "nested enum namespace calls distinguish types from tag receivers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Clock = enum {
        \\    tick,
        \\    const alias: Clock = .tick;
        \\    fn now(_: Clock, x: u32) u32 { return x + 3; }
        \\    const Stamp = struct {
        \\        n: u32,
        \\        fn now(x: u32) Clock.Stamp { return .{ .n = x + 17 }; }
        \\    };
        \\};
        \\export fn start() u32 {
        \\    const stamp = Clock.Stamp.now(11);
        \\    return stamp.n + Clock.alias.now(11);
        \\}
    , "start", 42);
}

test "optional results and value receivers distinguish sibling Stamp methods across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Clock = enum {
        \\    tick,
        \\    const Stamp = struct {
        \\        n: u32,
        \\        fn fromNow(x: u32) Clock.Stamp { return .{ .n = x + 3 }; }
        \\        fn read(self: Clock.Stamp) u32 { return self.n + 17; }
        \\    };
        \\};
        \\const Timer = enum {
        \\    tick,
        \\    const Stamp = struct {
        \\        n: u32,
        \\        fn fromNow(x: u32) Timer.Stamp { return .{ .n = x + 29 }; }
        \\        fn read(self: Timer.Stamp) u32 { return self.n +
    ;
    const tail =
        \\; }
        \\    };
        \\};
        \\fn stamp(x: u32) ?Clock.Stamp { return .fromNow(x); }
        \\fn other(x: u32) ?Timer.Stamp { return .fromNow(x); }
        \\export fn start() u32 {
        \\    const a = stamp(5) orelse return 0;
        \\    const b = other(8) orelse return 1;
        \\    return a.read() * 1000 + b.read();
        \\}
    ;
    try tests.checkSource(&s, head ++ " 53" ++ tail, "start", 25090);
    try tests.checkSource(&s, head ++ " 61" ++ tail, "start", 25098);
}

test "a quoted method and a nested method have distinct symbols" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = struct {
        \\    inner: Inner,
        \\    fn @"Inner:read"(b: Box) u8 { return b.inner.x + 1; }
        \\    const Inner = struct {
        \\        x: u8,
        \\        fn init() Inner { return .{ .x = 3 }; }
        \\        fn read(i: Inner) u8 { return i.x + 2; }
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const b = Box{ .inner = .init() };
        \\    return b.@"Inner:read"() * 10 + b.inner.read();
        \\}
    , "start", 45);
}

test "file result replays the defining module's private alias after a redirect" {
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "export fn start() u8 { return @import(\"lib.zig\").make().n; }" },
        .{ .path = "lib.zig", .bytes =
        \\const R = @import("route.zig").Record;
        \\pub fn make() R { return .fixed(); }
        },
        .{ .path = "route.zig", .bytes = "pub const Record = @import(\"a.zig\");" },
        .{ .path = "a.zig", .bytes = "const Self = @This(); n: u8, pub fn fixed() Self { return .{ .n = 17 }; }" },
        .{ .path = "b.zig", .bytes = "const Self = @This(); n: u8, pub fn fixed() Self { return .{ .n = 42 }; }" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 17);
    files[2].bytes = "pub const Record = @import(\"b.zig\");";
    try tests.checkFiles(&s, &files, "start", 42);
    files[3].bytes = "n: usize,";
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(3, s.committed.?.reused);
    files[2].bytes = "const Record = @import(\"b.zig\");";
    try testing.expectError(error.PrivateFunction, s.compileFiles(&files, "start"));
}

test "typed import locals use the file's contextual constructor and nominal identity" {
    const record = "const Self = @This(); n: u8, pub fn fixed() Self { return .{ .n = 41 }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\export fn start() u8 {
        \\    var x: @import("route.zig").R = .fixed();
        \\    x.n += 1;
        \\    return x.n;
        \\}
        },
        .{ .path = "route.zig", .bytes = "pub const R = @import(\"a.zig\");" },
        .{ .path = "a.zig", .bytes = record },
        .{ .path = "b.zig", .bytes = record },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "const Self = @This(); n: u8, fn fixed() Self { return .{ .n = 41 }; }";
    try testing.expectError(error.PrivateFunction, s.compileFiles(&files, "start"));
    files[2].bytes = record;
    files[0].bytes =
        \\export fn start() u8 {
        \\    const x: @import("a.zig") = @import("b.zig").fixed();
        \\    return x.n;
        \\}
    ;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "inferred and qualified factories use the selected imported record and its result" {
    const writer =
        \\buffer: []u8,
        \\end: usize,
        \\pub fn fixed(buffer: []u8) Writer { return .{ .buffer = buffer, .end = 3 }; }
        \\pub const Discarding = struct {
        \\    count: usize,
        \\    writer: Writer,
    ;
    const init = "fn init(buffer: []u8) Discarding { return .{ .count = buffer.len, .writer = .{ .buffer = buffer, .end = ";
    const tail = " } }; } }; const Writer = @This();";
    inline for (.{ "", "lib.Writer" }, .{ "", "Writer.Discarding" }) |file, named| {
        const root =
            \\const lib = @import("lib.zig");
            \\const Writer = lib.Writer;
            \\fn run(buffer: []u8) usize {
            \\    var w: lib.Writer =
        ++ file ++ ".fixed(buffer);\n" ++
            \\    w.end += 1;
            \\    var d: Writer.Discarding =
        ++ named ++ ".init(w.buffer);\n" ++
            \\    d.count += 1;
            \\    return w.end + d.count + d.writer.end;
            \\}
            \\export fn start() usize { var buf: [5]u8 = undefined; return run(&buf); }
        ;
        var files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "lib.zig", .bytes = "pub const Writer = @import(\"a.zig\");" },
            .{ .path = "a.zig", .bytes = writer ++ "pub " ++ init ++ "7" ++ tail },
            .{ .path = "b.zig", .bytes = writer ++ "pub " ++ init ++ "32" ++ tail },
        };
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try tests.checkFiles(&s, &files, "start", 17);
        files[1].bytes = "pub const Writer = @import(\"b.zig\");";
        try tests.checkFiles(&s, &files, "start", 42);
        files[2].bytes = "";
        try tests.checkFiles(&s, &files, "start", 42);
        try testing.expectEqual(4, s.committed.?.reused);
        files[3].bytes = writer ++ init ++ "32" ++ tail;
        try testing.expectError(error.PrivateFunction, s.compileFiles(&files, "start"));
        files[2].bytes = writer ++ "pub " ++ init ++ "7" ++ tail;
        files[3].bytes = writer ++ "pub fn init(buffer: []u8) @import(\"a.zig\").Discarding { return @import(\"a.zig\").Discarding.init(buffer); } }; const Writer = @This();";
        try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    }
}

test "union capture selects the nested record method in the defining file" {
    const head = "pub const Outer = struct { pub const Item = struct { n: u32, ";
    const method = "fn read(d: Outer.Item) u32 { return d.n + ";
    const tail = "; } }; };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Outer = @import("alias.zig").Outer;
        \\const U = union(enum) { none, data: Outer.Item };
        \\fn read(u: U) u32 {
        \\    return switch (u) { .none => 0, .data => |d| d.read() };
        \\}
        \\const Table = struct { call: *const fn (U) u32 };
        \\export fn start() u32 {
        \\    const t = Table{ .call = read };
        \\    return t.call(.{ .data = .{ .n = 39 } });
        \\}
        },
        .{ .path = "alias.zig", .bytes = "pub const Outer = @import(\"a.zig\").Outer;" },
        .{ .path = "a.zig", .bytes = head ++ "pub " ++ method ++ "3" ++ tail },
        .{ .path = "b.zig", .bytes = head ++ "pub " ++ method ++ "8" ++ tail },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Outer = @import(\"b.zig\").Outer;";
    try tests.checkFiles(&s, &files, "start", 47);
    files[3].bytes = head ++ method ++ "8" ++ tail;
    try testing.expectError(error.PrivateFunction, s.compileFiles(&files, "start"));
}

test "nested constructors and mutable methods follow the selected record across edits" {
    const lib =
        \\pub fn open(n: u8) !Box { return .create(n); }
        \\const Box = struct {
        \\    mark: usize,
        \\    state: State,
        \\    fn create(n: u8) Box { return .{ .mark = 5, .state = .create(n) }; }
        \\    pub fn read(b: *Box) usize { return b.mark + b.state.step(); }
        \\    const Counter = struct {
        \\        n: u8,
        \\        fn create(n: u8) Counter { return .{ .n = n }; }
        \\        fn step(c: *Counter) u8 { c.n += 1; return c.n; }
        \\    };
        \\    const Other = struct {
        \\        n: u8,
        \\        fn create(n: u8) Other { return .{ .n = n }; }
        \\        fn step(c: *Other) u8 { c.n += 2; return c.n; }
        \\    };
        \\    const State = switch (@import("builtin").os.tag) { .windows => void, else =>
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\export fn start() usize {
        \\    const initial = @import("lib.zig").open(3) catch return 1;
        \\    var b = initial;
        \\    const saved = b;
        \\    const first = b.read();
        \\    var copy = saved;
        \\    return first * 10 + b.read() + copy.read();
        \\}
        },
        .{ .path = "lib.zig", .bytes = undefined },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "Counter", "Other", "Other", "Counter" }, .{ 109, 122, 122, 109 }, 0..) |name, expected, i| {
        const prefix = if (i >= 2) "const unrelated = 9;\n" else "";
        files[1].bytes = prefix ++ lib ++ " " ++ name ++ " }; };";
        try tests.checkFiles(&s, &files, "start", expected);
        if (i == 2) try testing.expectEqual(s.committed.?.units.count(), s.committed.?.reused);
    }
}

test "imported views return private iterators with optional padded integers" {
    const root =
        \\const V = @import("lib.zig").View;
        \\export fn start() usize {
        \\    const view = V.init("\x00\xff");
        \\    var it = view.iterator();
        \\    var total: usize = 0;
        \\    while (it.next()) |n| total += n + 1;
        \\    return total;
        \\}
    ;
    const lib =
        \\pub const View = struct {
        \\    bytes: []const u8,
        \\    pub fn init(bytes: []const u8) View { return .{ .bytes = bytes }; }
        \\    pub fn iterator(v: View) Iter { return .{ .bytes = v.bytes, .i = 0 }; }
        \\};
        \\const Iter = struct {
        \\    bytes: []const u8, i: usize,
    ;
    const next =
        \\fn next(it: *Iter) ?u21 {
        \\        if (it.i >= it.bytes.len) return null;
        \\        const n: u21 = it.bytes[it.i];
        \\        it.i += 1;
        \\        return n << 13;
        \\    }
        \\};
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib ++ "pub " ++ next },
    };
    try tests.checkFiles(&s, &files, "start", 0x1fe002);
    files[1].bytes = "const unrelated = 123;" ++ lib ++ "pub " ++ next;
    try tests.checkFiles(&s, &files, "start", 0x1fe002);
    try testing.expectEqual(4, s.committed.?.reused);
    files[1].bytes = lib ++ next;
    try testing.expectError(error.PrivateFunction, s.compileFiles(&files, "start"));
}

test "file pointer receivers mutate the caller and compare slice ends" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Window = @import("window.zig");
        \\export fn start() usize {
        \\    var buf: [7]u8 = undefined;
        \\    var w = Window.init(&buf);
        \\    w.advance(5);
        \\    if (!w.endsAt(buf[2..5]) or w.endsAt(buf[2..6])) return 0;
        \\    return w.pos + w.items.len;
        \\}
    ;
    const lib =
        \\const Self = @This();
        \\pos: usize, items: []u8,
        \\pub fn init(items: []u8) Self { return .{ .pos = 0, .items = items }; }
        \\pub fn advance(self: *Self, n: usize) void { self.pos += n; }
        \\pub fn endsAt(self: *const Self, part: []u8) bool {
        \\    return part.ptr + part.len == self.items.ptr + self.pos;
        \\}
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "window.zig", .bytes = lib } }, "start", 12);
}

test "fallible file record keeps a guarded field and validates each captured slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const V = @import("v.zig");
        \\fn read(input: []const u8) usize {
        \\    const v = V.parse(input) catch return 7;
        \\    const rest = v.rest orelse return 9;
        \\    return v.n + rest.len;
        \\}
        \\export fn start() usize { return read("abc") + read("a!c") * 10 + read("") * 100; }
    ;
    const lib =
        \\const Self = @This();
        \\n: usize, rest: ?[]const u8 = null,
        \\fn nonempty(x: []const u8) ?[]const u8 { if (x.len == 0) return null; return x; }
        \\fn size(x: []const u8) usize { return x.len; }
        \\pub fn parse(x: []const u8) !Self {
        \\    var v = Self{ .n = size(nonempty(x) orelse return error.Empty) };
        \\    v.rest = x[1..];
        \\    while (v.rest) |text| {
        \\        const ok = for (text) |c| { if (c == '!') break false; } else true;
        \\        if (!ok) return error.Invalid;
        \\        v.rest = null;
        \\    }
        \\    v.set(x);
        \\    return v;
        \\}
        \\fn set(v: *Self, x: []const u8) void { v.rest =
    ;
    inline for (.{ "x[1..]", "x" }, .{ 775, 776 }) |tail, expected| {
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "v.zig", .bytes = lib ++ tail ++ "; }" } }, "start", expected);
    }
    try testing.expectEqual(5, s.committed.?.reused);
}

test "an imported record default initializes omitted children without replacing overrides" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Options = @import("options.zig");
        \\fn read(opts: Options) u32 { return opts.child.value + opts.extra; }
        \\export fn start() u32 {
        \\    const a = read(.{});
        \\    const b = read(.{ .child = .{ .value = 17 } });
        \\    return a * 100 + b;
        \\}
        },
        .{ .path = "options.zig", .bytes = "child: @import(\"child.zig\") = .{}, extra: u32 = 3," },
        .{ .path = "child.zig", .bytes = "value: u32 = 9," },
    };
    try tests.checkFiles(&s, &files, "start", 1220);
    files[2].bytes = "value: u32 = 23,";
    try tests.checkFiles(&s, &files, "start", 2620);
}

test "a qualified default preserves the child layout when copying a file record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Target = @import("options.zig");
        \\fn change(input: Target) Target {
        \\    var result = input;
        \\    result.address.len += 1;
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    const a: Target = .{};
        \\    const b = change(.{ .address = .{ .bytes = undefined, .len = 21 } });
        \\    return a.address.len * 10 + b.address.len;
        \\}
    ;
    const options =
        \\address: Address = Address.empty,
        \\pub const Address = struct {
        \\    bytes: [11]u8,
        \\    len: u8,
        \\    pub const empty: Address = .{ .bytes = undefined, .len =
    ;
    inline for (.{ "2", "5" }, .{ 42, 72 }) |len, expected| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "options.zig", .bytes = options ++ len ++ " }; };" },
        }, "start", expected);
    }
    // An override still demands a well-typed default, even at the same layout.
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const One = struct { len: u8 };
        \\const Two = struct { len: u8, pub const empty: Two = .{ .len = 8 }; };
        \\const Options = struct { address: One = Two.empty };
        \\export fn start() u8 {
        \\    const b = Options{ .address = .{ .len = 21 } };
        \\    return b.address.len;
        \\}
    , "start"));
}

test "by-value file parameters replay imported handle layouts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const File = @import("file.zig");
        \\fn forward(f: File) u64 { return f.number(); }
        \\export fn start() u64 { return forward(.{ .handle = 39, .flags = .{ .extra = 3 } }); }
        },
        .{ .path = "file.zig", .bytes =
        \\const File = @This();
        \\const Handle = @import("types.zig").Handle;
        \\const Flags = struct { extra: u32 };
        \\handle: Handle,
        \\flags: Flags,
        \\pub fn number(f: File) u64 { return f.handle + f.flags.extra; }
        },
        .{ .path = "types.zig", .bytes = undefined },
    };
    inline for (.{ "u64", "u8", "u8; const unrelated = 4" }, .{ 0, 0, 3 }) |ty, reused| {
        files[2].bytes = "pub const Handle = " ++ ty ++ ";";
        try tests.checkFiles(&s, &files, "start", 42);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
}

test "a nested file value snapshots its imported fields across layout edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Parent = @import("parent.zig");
        \\fn read(p: Parent) u64 {
        \\    const file = p.file;
        \\    return file.handle + p.count + @sizeOf(@TypeOf(file));
        \\}
        \\export fn start() u64 { return read(.{ .file = .{ .handle = 31 }, .count = 3 }); }
        },
        .{ .path = "parent.zig", .bytes = "file: @import(\"file.zig\"), count: u32," },
        .{ .path = "file.zig", .bytes = "handle: @import(\"types.zig\").Handle," },
        .{ .path = "types.zig", .bytes = "pub const Handle = u64;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[3].bytes = "pub const Handle = u8;";
    try tests.checkFiles(&s, &files, "start", 35);
}

test "a union payload accepts a by-value alias of the same file record across layout edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const file =
        \\const Handle = @import("types.zig").Handle;
        \\const Flags = struct { extra: u32 };
        \\handle: Handle,
        \\flags: Flags,
    ;
    const op = "pub const Op = union(enum) { none, write: Write, pub const Write = struct { file: Alias }; };";
    const api = "const Alias = @import(\"file.zig\");" ++ op;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const File = @import("file.zig");
        \\fn take(op: api.Op) u64 { return op.write.file.handle + op.write.file.flags.extra; }
        \\fn send(f: File) u64 { return take(.{ .write = .{ .file = f } }); }
        \\export fn start() u64 { return send(.{ .handle = 39, .flags = .{ .extra = 3 } }) + @sizeOf(File); }
        },
        .{ .path = "api.zig", .bytes = api },
        .{ .path = "file.zig", .bytes = file },
        .{ .path = "other.zig", .bytes = file },
        .{ .path = "types.zig", .bytes = "pub const Handle = u64;" },
    };
    try tests.checkFiles(&s, &files, "start", 58);
    files[4].bytes = "pub const Handle = u8;";
    try tests.checkFiles(&s, &files, "start", 50);
    files[1].bytes = "const Alias = @import(\"other.zig\");" ++ op;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = api;
    try tests.checkFiles(&s, &files, "start", 50);
}

test "file records bind methods to the defining file and replay layout edits" {
    const version =
        \\const Self = @This();
        \\pub fn init(n: u8) Self { return .{ .major = n, .minor = 2 }; }
    ;
    const method = "fn number(self: Self) usize { return self.major * 10 + self.minor; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const V = @import("lib.zig").Version;
        \\export fn start() usize {
        \\    const v: V = V.init(4);
        \\    return v.number();
        \\}
        },
        .{ .path = "lib.zig", .bytes = "pub const Version = @import(\"version.zig\");" },
        .{ .path = "version.zig", .bytes = undefined },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "major: u8, minor: usize,", "major: usize, minor: u8,", "major: usize, minor: u8, const unrelated = 9;" }, .{ 0, 0, 3 }) |fields, reused| {
        files[2].bytes = fields ++ "\n" ++ version ++ "\npub " ++ method;
        try tests.checkFiles(&s, &files, "start", 42);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
    files[2].bytes = "major: usize, minor: u8,\n" ++ version ++ "\n" ++ method;
    try testing.expectError(error.PrivateFunction, s.compileFiles(&files, "start"));
    files[2].bytes = "major: usize, minor: u8,\n" ++ version ++ "\npub " ++ method;
    files[0].bytes =
        \\const V = @import("lib.zig").Version;
        \\export fn start() usize {
        \\    const v = V{ .major = 6, .minor = 7 };
        \\    return v.number();
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 67);
}

test "private integer results follow imported aliases through redirects and failed coercions" {
    inline for (.{ "", "?" }, .{ "", ".?" }) |wrapper, unwrap| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        const original = "pub const fd_t = i32;";
        var files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = "export fn start() u8 { return @intCast(@import(\"lib.zig\").input()" ++ unwrap ++ "); }" },
            .{ .path = "lib.zig", .bytes = "const linux = @import(\"std\").os.linux; pub fn input() " ++ wrapper ++ "linux.fd_t { return 142; }" },
            .{ .path = "std:std.zig", .bytes = "pub const os = @import(\"os.zig\");" },
            .{ .path = "std:os.zig", .bytes = "pub const linux = @import(\"a.zig\");" },
            .{ .path = "std:a.zig", .bytes = original },
            .{ .path = "std:b.zig", .bytes = original },
        };
        try tests.checkFiles(&s, &files, "start", 142);
        files[3].bytes = "pub const linux = @import(\"b.zig\");";
        files[4].bytes = "pub const fd_t = i8;";
        try tests.checkFiles(&s, &files, "start", 142);
        try testing.expectEqual(2, s.committed.?.reused);
        files[5].bytes = "pub const fd_t = i8;";
        try testing.expectError(error.OutOfRange, s.compileFiles(&files, "start"));
        files[5].bytes = "pub const fd_t = enum(i32) { value = 142 };";
        try testing.expectError(if (wrapper.len == 0) error.UnsupportedExpression else error.TypeMismatch, s.compileFiles(&files, "start"));
        files[5].bytes = original;
        try tests.checkFiles(&s, &files, "start", 142);
        try testing.expectEqual(2, s.committed.?.reused);
        files[5].bytes = "pub const fd_t = i16;";
        try tests.checkFiles(&s, &files, "start", 142);
        try testing.expectEqual(0, s.committed.?.reused);
    }
}

test "scalar if rechecks declaration visibility and demands only the selected value" {
    const caller = "export fn main() u8 { return @import(\"lib.zig\").answer; }";
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\const root = @import("root");
        \\pub const answer: u8 = if (@hasDecl(root, "choice")) root.choice else 7;
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ caller, 7, 0 },
        .{ caller ++ "const choice = 9;", 7, 1 },
        .{ caller ++ "pub const choice = 42;", 42, 0 },
    }) |edit| {
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = edit[0] }, lib }, "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
}

test "lazy builtin conditions replay in the declaring namespace" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const platform = @import("builtin");
        \\export fn main() u8 { return if (@import("std").enabled) 42 else 7; }
    };
    const flags =
        \\const builtin = @import("builtin");
        \\const vectors = switch (builtin.zig_backend) {
        \\    .stage2_aarch64, .stage2_spirv => false,
        \\    else => true,
        \\};
        \\pub const enabled = vectors and !platform.fuzz;
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ flags ++ "const platform = builtin;", 42, 0 },
        .{ "pub const enabled = @import(\"builtin\").mode.runtimeSafety();", 42, 1 },
        .{ flags ++ "const platform = @import(\"other.zig\");", 7, 0 },
        .{ "pub const enabled = @import(\"builtin\").mode != .debug and @import(\"missing.zig\").flag;", 7, 1 },
        .{ "pub const enabled = .stage2_x86_64 == @import(\"builtin\").zig_backend or @compileError(\"dead\");", 42, 0 },
        .{ flags ++ "const platform = builtin;", 42, 1 },
    }) |edit| {
        const files = [_]Session.Source{
            root,
            .{ .path = "std:std.zig", .bytes = edit[0] },
            .{ .path = "std:other.zig", .bytes = "pub const fuzz = true;" },
        };
        const image = try s.compileFiles(&files, "main");
        defer gpa.free(image);
        try testing.expectEqual(edit[2], s.committed.?.reused);
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        try fresh.beginFiles(&files, "main");
        try tests.checkScalarRevision(&fresh, image, edit[1], null);
    }
}

test "a target type helper selects an imported namespace or void across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const std = @import("std");
        \\const b = @import("builtin");
        \\const os = b.os.tag;
        \\const arch = b.cpu.arch;
        \\const Selected = choose(arch, os);
        \\fn choose(a: std.Target.Cpu.Arch, o: std.Target.Os.Tag) type {
        \\    return switch (std.Target.ObjectFormat.default(o, a)) {
        \\        .elf => switch (o) { .linux =>
    ;
    const tail =
        \\        , else => void },
        \\        else => void,
        \\    };
        \\}
        \\const U = union(enum) { value: if (Selected != void and Selected.yes) u64 else u8, none };
        \\fn get() U { return .{ .value = 42 }; }
        \\export fn start() u8 { const val = get(); return @intCast(val.value + @sizeOf(@TypeOf(val.value))); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ " @import(\"leaf.zig\")" ++ tail },
        .{ .path = "leaf.zig", .bytes = "pub const yes = true;" },
    };
    try tests.checkFiles(&s, &files, "start", 50);
    files[0].bytes = head ++ " void" ++ tail;
    try tests.checkFiles(&s, &files, "start", 43);
}

test "a sibling enum constant selects the union payload in either operand order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const U = union(enum) { value: if (";
    const tail =
        \\) u64 else u8, none,
        \\    const Mode = enum { ideal, unsafe };
        \\    const mode: Mode = switch (@import("builtin").target.cpu.arch) { .x86_64 => .unsafe, else => .ideal };
        \\};
        \\fn get() U { return .{ .value = 42 }; }
        \\export fn start() u8 { const val = get(); return @intCast(val.value + @sizeOf(@TypeOf(val.value))); }
    ;
    try tests.checkSource(&s, head ++ "mode != .ideal" ++ tail, "start", 50);
    try tests.checkSource(&s, head ++ ".ideal == mode" ++ tail, "start", 43);
    try testing.expectError(error.MissingMember, s.begin(head ++ "mode != .invalid" ++ tail, "start"));
}

test "selected qualified payloads use the same type for access, return and layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const api = struct { pub const Context = struct { n: ";
    const body =
        \\ }; };
        \\const U = union(enum) {
        \\    ctx: if (mode != .ideal)
    ;
    const tail =
        \\ else noreturn,
        \\    val: u8,
        \\    const Mode = enum { ideal, unsafe };
        \\    const mode: Mode = switch (@import("builtin").target.cpu.arch) { .x86_64 => .unsafe, else => .ideal };
        \\};
        \\fn get() U { return .{ .ctx = .{ .n = 42 } }; }
        \\export fn start() u8 { const v = get(); return @intCast(v.ctx.n + @sizeOf(U) + @alignOf(U)); }
    ;
    try tests.checkSource(&s, head ++ "u64" ++ body ++ "api.Context" ++ tail, "start", 66);
    try tests.checkSource(&s, head ++ "u16" ++ body ++ "api.Context" ++ tail, "start", 48);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "u16" ++ body ++ "@as(u8, 42)" ++ tail, "start"));
}

test "a target-selected slice validates all members before folding a search" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const std = @import("std");
        \\const b = @import("builtin");
        \\const found: bool = out: {
        \\    const items: []const std.Target.Cpu.Arch = switch (b.target.os.tag) {
        \\        .linux => &.{
    ;
    const tail =
        \\        },
        \\        else => &.{ .x86_64, .arm },
        \\    };
        \\    for (items) |item| {
        \\        if (b.target.cpu.arch == item) break :out true;
        \\    }
        \\    break :out false;
        \\};
        \\const U = union(enum) { value: if (found) u64 else u8, none };
        \\fn get() U { return .{ .value = 42 }; }
        \\export fn start() u8 { const val = get(); return @intCast(val.value + @sizeOf(@TypeOf(val.value))); }
    ;
    try tests.checkSource(&s, head ++ ".aarch64, .x86_64" ++ tail, "start", 50);
    try tests.checkSource(&s, head ++ ".aarch64, .x86" ++ tail, "start", 43);
    try testing.expectError(error.InvalidBackendMember, s.begin(head ++ ".x86_64, .invalid" ++ tail, "start"));
}

test "imported target switches replay only the selected scalar" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const flags = @import("std").flags;
        \\export fn main() u8 { return if (flags.enabled) flags.number else 3; }
    };
    const prefix =
        \\const b = @import("builtin");
        \\const platform = b;
        \\pub const enabled = switch (platform.zig_backend) {
        \\    .stage2_aarch64, .stage2_spirv => false,
        \\    else => !false,
        \\};
        \\pub const number: u8 = switch (@import("builtin").target.cpu.arch) {
        \\    .aarch64 => @compileError("inactive"),
        \\    .x86, .x86_64 => @import("leaf.zig").n + 2,
        \\    else =>
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, [:0]const u8, u8, usize }{
        .{ prefix ++ " @import(\"missing.zig\").n };", "pub const n = 11;", 13, 0 },
        .{ prefix ++ " 99 };", "pub const n = 11;", 13, 1 },
        .{ prefix ++ " 99 };", "pub const n = 40;", 42, 0 },
        .{ "pub const enabled = switch (@import(\"builtin\").zig_backend) { .stage2_x86_64 => false, else => true };", "", 3, 0 },
        .{ prefix ++ " 99 };", "pub const n = 11;", 13, 0 },
    }) |edit| {
        const files = [_]Session.Source{
            root,
            .{ .path = "std:std.zig", .bytes = "pub const flags = @import(\"flags.zig\");" },
            .{ .path = "std:flags.zig", .bytes = edit[0] },
            .{ .path = "std:leaf.zig", .bytes = edit[1] },
        };
        const image = try s.compileFiles(&files, "main");
        defer gpa.free(image);
        try testing.expectEqual(edit[3], s.committed.?.reused);
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        try fresh.beginFiles(&files, "main");
        try tests.checkScalarRevision(&fresh, image, edit[2], null);
    }
}

test "imported predicates select function aliases lazily across edits" {
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const run = if (api.enabled) api.left else api.right;
        \\export fn start() u8 { return run(); }
        },
        .{ .path = "api.zig", .bytes =
        \\const b = @import("builtin");
        \\pub const enabled = b.os.tag == .linux and @import("flags.zig").active;
        \\pub fn left() u8 { return 42; }
        \\pub fn right() u8 { return 17; }
        },
        .{ .path = "flags.zig", .bytes = undefined },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "b.link_libc and b.abi.isGnu()", "true", "false" }, .{ 17, 42, 17 }) |flag, expected| {
        files[2].bytes = "const b = @import(\"builtin\"); pub const active = " ++ flag ++ ";";
        try tests.checkFiles(&s, &files, "start", expected);
    }
}

test "a selector replays its predicate namespace after the selected import suspends" {
    const enabled = "pub const active = true;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "export fn start() u8 { return @import(\"std\").run(); }" },
        .{ .path = "std:std.zig", .bytes =
        \\const flags = @import("flags.zig");
        \\pub const run = if (flags.active) @import("a.zig").read else @import("b.zig").read;
        },
        .{ .path = "std:flags.zig", .bytes = enabled },
        .{ .path = "std:a.zig", .bytes = "pub fn read() u8 { return 42; }" },
        .{ .path = "std:b.zig", .bytes = "pub fn read() u8 { return 17; }" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "pub const active = false; comptime { @compileError(\"bad flags\"); }";
    try testing.expectError(error.ComptimeError, s.beginFiles(&files, "start"));
    try testing.expectEqualStrings("std:flags.zig", s.diagnostic.?.file);
    files[2].bytes = "pub const active = false;";
    try tests.checkFiles(&s, &files, "start", 17);
    try testing.expectEqual(1, s.committed.?.reused);
    files[2].bytes = enabled;
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "optional many pointers follow target-selected integer aliases across edits" {
    const prefix =
        \\const lib = @import("width.zig");
        \\export fn start() u8 {
        \\    var a = [_]
    ;
    const suffix =
        \\{ 17, 1025 };
        \\    const items: ?[*]lib.Index = &a;
        \\    const ptr = items orelse return 1;
        \\    return @intCast(ptr[0] + ptr[1] - 1000);
        \\}
    ;
    const select =
        \\const arch = @import("builtin").cpu.arch;
        \\pub const Index = switch (arch) { .alpha, .s390x => u16, else =>
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = prefix ++ "u32" ++ suffix },
        .{ .path = "width.zig", .bytes = select ++ " u32 };" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = select ++ " i32 };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = select ++ " enum(u32) { a, b } };";
    try testing.expectError(error.UnsupportedSignature, s.compileFiles(&files, "start"));
    files[1].bytes = select ++ " u64 };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[0].bytes = prefix ++ "u64" ++ suffix;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "target-selected namespace aliases replay equal-width integer types" {
    const prefix =
        \\const b = @import("builtin");
        \\const os = b.os.tag;
        \\const choose = b.link_libc or switch (os) {
        \\    .windows,
    ;
    const suffix =
        \\ => true, else => false };
        \\const api = if (choose) @import("unsigned.zig") else switch (os) {
        \\    .linux => @import("signed.zig"), else => @compileError("unused"),
        \\};
        \\const Handle = api.Handle;
        \\fn check(x: Handle) u8 { return if (x < 0) 42 else 17; }
        \\export fn start() u8 { return check(@bitCast(@as(u32, 0xffffffff))); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = undefined },
        .{ .path = "signed.zig", .bytes = "pub const Handle = i32;" },
        .{ .path = "unsigned.zig", .bytes = "pub const Handle = u32;" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ ".wasi", ".linux", ".wasi", ".wasi" }, .{ 42, 17, 42, 42 }) |tag, expected| {
        files[0].bytes = prefix ++ tag ++ suffix;
        try tests.checkFiles(&s, &files, "start", expected);
    }
    try testing.expectEqual(s.committed.?.units.count(), s.committed.?.reused);
}

test "namespace selectors short-circuit chained boolean operands" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const a = false;
        \\const b = true;
        \\const X = if (a or a or a) struct { const bit = 1; } else struct { const bit = 4; };
        \\const Y = if (b and a and @compileError("dead")) struct { const bit = 2; } else struct { const bit = 8; };
        \\const Z = if (a or b or @compileError("dead")) struct { const bit = 16; } else struct { const bit = 32; };
        \\export fn start() u32 { return X.bit | Y.bit | Z.bit; }
    , "start", 28);
}

test "a scalar predicate rebinds a file-level conditional import across edits" {
    const root =
        \\const opts = @import("options.zig");
        \\const enabled = @backingInt(opts.level) >= @backingInt(@as(@TypeOf(opts.level), .second));
        \\const api = if (enabled) @import("left.zig") else @import("right.zig");
        \\export fn start() u8 { return api.read(); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "options.zig", .bytes = undefined },
        .{ .path = "left.zig", .bytes = "pub fn read() u8 { return 42; }" },
        .{ .path = "right.zig", .bytes = "pub fn read() u8 { return 17; }" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "second", "first", "third", "third" }, .{ 42, 17, 42, 42 }) |level, expected| {
        files[1].bytes = "pub const Level = enum { first, second, third }; pub const level: Level = ." ++ level ++ ";";
        try tests.checkFiles(&s, &files, "start", expected);
    }
    try testing.expectEqual(s.committed.?.units.count(), s.committed.?.reused);
}

test "a local conditional namespace rebinds fields and calls across edits" {
    const root =
        \\const api = @import("api.zig");
        \\export fn start() u8 {
        \\    const chosen = if (api.first) api.left else api.right;
        \\    return chosen.add(chosen.base);
        \\}
    ;
    const imports =
        \\pub const left = @import("left.zig");
        \\pub const right = @import("right.zig");
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = undefined },
        .{ .path = "left.zig", .bytes = "pub const base = 40; pub fn add(x: u8) u8 { return x + 2; }" },
        .{ .path = "right.zig", .bytes = "pub const base = 10; pub fn add(x: u8) u8 { return x + 7; }" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "true", "false", "true", "true" }, .{ 42, 17, 42, 42 }) |first, expected| {
        files[1].bytes = imports ++ "pub const first = " ++ first ++ ";";
        try tests.checkFiles(&s, &files, "start", expected);
    }
    try testing.expectEqual(s.committed.?.units.count(), s.committed.?.reused);
}

test "a local alias of a re-exported namespace supplies a record type argument" {
    const root =
        \\const api = @import("api.zig");
        \\fn size(comptime T: type) u8 { return @sizeOf(T); }
        \\export fn start() u8 {
        \\    const sub = api.sub;
        \\    return size(sub.Item);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = "pub const sub = @import(\"sub.zig\");" },
        .{ .path = "sub.zig", .bytes = "pub const Item = struct { n: u32 };" },
    }, "start", 4);
}

test "namespace conditions skip undemanded boolean operands" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const api = if (true or @compileError("unused")) A else @import("std").missing;
        \\const A = struct { pub const T = u8; };
        \\fn identity(x: api.T) u8 { return x; }
        \\export fn start() u8 { return identity(42); }
    , "start", 42);
}

test "target switches evaluate calls in the selected member initializer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const builtin = @import("builtin");
        \\fn scaled(n: usize) usize { return n * 3; }
        \\const S = struct {
        \\    const size = switch (builtin.os.tag) {
        \\        .linux => scaled(@sizeOf(u32)) + scaled(10),
        \\        else => @compileError("inactive"),
        \\    };
        \\};
        \\export fn main() usize { return S.size; }
    , "main", 42);
}

test "target switches require a builtin binding, valid labels and a valid selected result" {
    const binding = "const builtin = @import(\"builtin\");";
    const start = "const n: u8 = switch (builtin.os.tag) { .linux => 7, ";
    const end = "else => 0 }; export fn main() u8 { return n; }";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(binding ++ start ++ end, "main");
    defer gpa.free(image);
    for ([_][:0]const u8{
        "const builtin = struct {};" ++ start ++ end,
        binding ++ start ++ ".x86_64 => 1, " ++ end,
        binding ++ start ++ ".windows, .linux => 1, " ++ end,
        binding ++ "const n: u8 = switch (builtin.os.tag) { .linux => @compileError(\"active\"), " ++ end,
    }) |source| try testing.expectError(error.UnsupportedExpression, s.begin(source, "main"));
    try testing.expectError(error.OutOfRange, s.begin(binding ++ "const n: u8 = switch (builtin.os.tag) { .linux => 256, " ++ end, "main"));
}

test "imported @as constants replay type and value and recover from invalid casts" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const steps = [_]struct { expr: []const u8, result: anyerror!u8, reused: usize = 0 }{
        .{ .expr = "@as(c_int, 42)", .result = 42 },
        .{ .expr = "@as(c_int, 17)", .result = 17 },
        .{ .expr = "@as(c_int, true)", .result = error.TypeMismatch },
        .{ .expr = "@as(bool, 17)", .result = error.TypeMismatch },
        .{ .expr = "@as(c_int, 2147483648)", .result = error.OutOfRange },
        .{ .expr = "@as(c_int, 17)", .result = 17, .reused = 1 },
        .{ .expr = "-@as(c_int, 3) + 20", .result = 17, .reused = 1 },
        .{ .expr = "-@as(c_int, 4) + 20", .result = 16 },
        .{ .expr = "-@as(i8, -128)", .result = error.Overflow },
        .{ .expr = "-true", .result = error.TypeMismatch },
        .{ .expr = "-@as(c_int, 4) + 20", .result = 16, .reused = 1 },
        .{ .expr = "-@as(c_int, 3) + 20", .result = 17 },
        .{ .expr = "@as(u8, 17)", .result = 17 },
        .{ .expr = "@as(u8, 255) +% 2", .result = 1 },
    };
    for (steps) |step| {
        var buf: [96]u8 = undefined;
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = "export fn main() u8 { return @import(\"api.zig\").ANSWER; }" },
            .{ .path = "api.zig", .bytes = try std.mem.printSentinel(&buf, "pub const ANSWER = {s};", .{step.expr}, 0) },
        };
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        const expected = step.result catch |err| {
            try testing.expectError(err, s.beginFiles(&files, "main"));
            try testing.expectError(err, fresh.beginFiles(&files, "main"));
            try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
            continue;
        };
        const image = try s.compileFiles(&files, "main");
        defer gpa.free(image);
        try testing.expectEqual(step.reused, s.committed.?.reused);
        try fresh.beginFiles(&files, "main");
        try tests.checkScalarRevision(&fresh, image, expected, null);
    }
}

test "scalar comparisons short circuit imports and diagnostics across edits" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\test "root" { if (!@import("config.zig").ok) return error.Bad; }
    };
    const leaf: Session.Source = .{ .path = "leaf.zig", .bytes = "pub const n: u8 = 1; test \"leaf\" {}" };
    const read = "@import(\"leaf.zig\").n <= 256";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    var previous: ?bool = null;
    for ([_]struct { expr: []const u8, demand: bool = false, ok: bool = true, failure: ?anyerror = null }{
        .{ .expr = "true or " ++ read },
        .{ .expr = "false or " ++ read, .demand = true },
        .{ .expr = "false or @import(\"leaf.zig\").missing", .failure = error.MissingMember },
        .{ .expr = "true or @import(\"leaf.zig\").missing" },
        .{ .expr = "!(false and @compileError(\"dead\"))" },
        .{ .expr = "@as(i8, -2) < @as(u8, 1) and ((" ++ read ++ ") != false)", .demand = true },
        .{ .expr = "(2 >= 2 and 3 > 2) == true" },
        .{ .expr = "false < true", .failure = error.TypeMismatch },
        .{ .expr = "1 and @import(\"leaf.zig\").missing", .failure = error.TypeMismatch },
        .{ .expr = "false or 1", .failure = error.TypeMismatch },
        .{ .expr = "3 != 3 or 2 > 2", .ok = false },
        .{ .expr = "3 == 3 or 2 > 2" },
    }) |step| {
        errdefer print("expr: {s}\n", .{step.expr});
        var buf: [128]u8 = undefined;
        const files = [_]Session.Source{ root, .{ .path = "config.zig", .bytes = try std.mem.printSentinel(&buf, "pub const ok: bool = {s};", .{step.expr}, 0) }, leaf };
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        if (step.failure) |err| {
            try testing.expectError(err, buildTests(&s, &files));
            try testing.expectError(err, buildTests(&fresh, &files));
            try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
            continue;
        }
        const image = try buildTests(&s, &files);
        defer gpa.free(image);
        const clean = try buildTests(&fresh, &files);
        defer gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
        const selected = s.committed.?.tests.?;
        try testing.expectEqual(@as(usize, if (step.demand) 2 else 1), selected.len);
        if (step.demand) try testing.expectEqualStrings("leaf.test.leaf", selected[1].name);
        // Only the root can be reused: the leaf is never selected twice in a row.
        try testing.expectEqual(@intFromBool(previous == step.ok), s.committed.?.reused);
        previous = step.ok;
        const output = if (step.ok) "\x00\x00" else "\x01\x00";
        if (tests.native) try tests.executeOutput(image, .{ .exited = @intFromBool(!step.ok) }, output[0..selected.len]);
    }
}

const Edit = struct {
    enabled: bool = true,
    right: bool = false,
    wide: bool = false,
    value: u8 = 17,
    private: bool = false,

    // main reads only the switch. Only an enabled revision has a reader
    // for the selected number, regardless of the path to that number.
    fn demand(e: Edit, previous: ?Edit) u2 {
        const old = previous orelse return if (e.enabled) 3 else 1;
        var jobs: u2 = @intFromBool(e.enabled != old.enabled);
        if (e.enabled and (!old.enabled or e.value != old.value or e.wide != old.wide)) jobs |= 2;
        return jobs;
    }
};

test "imported scalars replay the selected facts after redirects, failures and dead edits" {
    const root =
        \\const lib = @import("std");
        \\const disabled = !lib.enabled;
        \\fn read() u16 { const x = lib.api.number; return x; }
        \\export fn main() u16 { return if (disabled) 3 else read(); }
    ;
    const edits = [_]Edit{
        .{},
        .{ .right = true },
        .{ .right = true, .private = true },
        .{ .right = true },
        .{ .wide = true },
        .{ .wide = true, .value = 42 },
        .{ .enabled = false },
        .{ .enabled = false, .private = true, .value = 55 },
        .{ .private = true },
        .{},
    };
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    var previous: ?Edit = null;
    for (edits, 0..) |edit, i| {
        errdefer print("edit {d}: {any}\n", .{ i, edit });
        const path = if (edit.right) "b.zig" else "a.zig";
        var lib: [160]u8 = undefined;
        var leaf: [80]u8 = undefined;
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "std:std.zig", .bytes = try std.mem.printSentinel(&lib, "pub const enabled = {}; pub const api = @import(\"{s}\"); // {d}", .{ edit.enabled, path, i }, 0) },
            .{ .path = if (edit.right) "std:b.zig" else "std:a.zig", .bytes = try std.mem.printSentinel(&leaf, "{s}const number: {s} = {d};", .{ if (edit.private) "" else "pub ", if (edit.wide) "u16" else "u8", edit.value }, 0) },
        };
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        if (edit.enabled and edit.private) {
            try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "main"));
            try testing.expectError(error.PrivateFunction, fresh.beginFiles(&files, "main"));
            continue;
        }
        try s.beginFiles(&files, "main");
        var worker = std.heap.ArenaAllocator.init(s.gpa);
        defer worker.deinit();
        var pending = edit.demand(previous);
        while (try s.next(worker.allocator())) |job| {
            const name = s.state.building.units.keys()[job.ticket.index];
            const bit: u2 = if (std.mem.eql(u8, name, "main")) 1 else 2;
            try testing.expect(pending & bit != 0);
            pending &= ~bit;
            try testing.expect(try s.accept(try job.run()));
        }
        try testing.expectEqual(0, pending);
        const image = try s.finish();
        defer s.gpa.free(image);
        const snapshot = s.committed.?;
        const units: usize = if (edit.enabled) 2 else 1;
        try testing.expectEqual(units, snapshot.units.count());
        try testing.expectEqual(units - @popCount(edit.demand(previous)), snapshot.reused);
        try testing.expectEqual(edit.enabled, snapshot.units.contains("root.zig:read"));
        try testing.expectEqual(units + 1, snapshot.files.by_path.count());
        try testing.expectEqual(edit.enabled, snapshot.files.by_path.contains(files[2].path));
        try fresh.beginFiles(&files, "main");
        try tests.checkScalarRevision(&fresh, image, if (edit.enabled) edit.value else 3, if (edit.enabled) "root.zig:read" else null);
        previous = edit;
    }
}

test "test root follows runner edits while discovery stays in the tested module" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\pub const local = true;
        \\test "probe" {
        \\    if (@hasDecl(@import("root"), "local")) return error.UserRoot;
        \\    if (@import("lib.zig").value != 42) return error.Bad;
        \\}
    };
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\const root = @import("root");
        \\pub const value: u8 = if (@hasDecl(root, "setting")) root.setting else 42;
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "test \"ignored\" {} ";
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ prefix ++ "const setting = 9;", 0, 0 },
        .{ prefix ++ "pub const setting = 9;", 1, 0 },
        .{ prefix ++ "pub const setting = 42;", 0, 0 },
        .{ prefix ++ "pub const setting = 42;", 0, 1 },
    }) |edit| {
        const source, const status, const reused = edit;
        const runner: Session.Source = .{ .path = "compiler:test_runner.zig", .bytes = source };
        const image = try buildTests(&s, &.{ root, lib, runner });
        defer s.gpa.free(image);
        try testing.expectEqual(1, s.committed.?.tests.?.len);
        try testing.expectEqual(reused, s.committed.?.reused);
        if (tests.native) try tests.executeOutput(image, .{ .exited = status }, &.{status});
    }
}

test "equal scalar aliases redirect test demand in mixed call and argument order" {
    const root =
        \\const config = @import("config.zig");
        \\const check = @import("check.zig");
        \\test "root" {
        \\    const S = struct { fn ok(x: bool) bool { return x; } };
        \\    if (S.ok(config.enabled == true) and check.id(config.n) != 7) return error.Bad;
        \\}
    ;
    const left = "pub const n = @import(\"a.zig\").n;";
    const right = "pub const n = @import(\"b.zig\").n;";
    const prefix = "pub const enabled = true; test \"config\" {} ";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_]bool{ false, true, true, false }, 0..) |b, i| {
        const sources = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "config.zig", .bytes = if (b) prefix ++ right else prefix ++ left },
            .{ .path = "check.zig", .bytes = "pub fn id(x: u8) u8 { return x; } test \"check\" {}" },
            .{ .path = if (b) "b.zig" else "a.zig", .bytes = "pub const n: u8 = 7; test \"leaf\" {}" },
        };
        if (i == 1) {
            // Scalar replay reaches b, then the old call fails to bind.
            var broken = sources;
            broken[2].bytes = "";
            try testing.expectError(error.UnknownFunction, buildTests(&s, &broken));
            try testing.expectEqualStrings("id", s.diagnostic.?.reason.lookup.name);
            try testing.expectEqualStrings("a.test.leaf", s.committed.?.tests.?[3].name);
        }
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        const image = try buildTests(&s, &sources);
        defer s.gpa.free(image);
        const clean = try buildTests(&fresh, &sources);
        defer fresh.gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
        const expected = [_][]const u8{ "root.test.root", "config.test.config", "check.test.check", if (b) "b.test.leaf" else "a.test.leaf" };
        const actual = s.committed.?.tests.?;
        try testing.expectEqual(expected.len, actual.len);
        for (expected, actual) |name, t| try testing.expectEqualStrings(name, t.name);
        const reused: usize = switch (i) {
            0 => 0,
            2 => 6,
            else => 5,
        };
        try testing.expectEqual(reused, s.committed.?.reused);
        if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, "\x00\x00\x00\x00");
    }
}

test "failed scalar redirects diagnose the exact alias segment and preserve the committed reader" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn main() u8 { return if (lib.on) 7 else 3; }
    };
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\const api = @import("mid.zig").inner;
        \\pub const on = !(api.off);
    };
    const mid: Session.Source = .{ .path = "mid.zig", .bytes = "pub const inner = @import(\"leaf.zig\");" };
    const leaf: Session.Source = .{ .path = "leaf.zig", .bytes = "pub const off = false;" };
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compileFiles(&.{ root, lib, mid, leaf }, "main");
    defer gpa.free(image);
    for ([_]struct { [:0]const u8, [:0]const u8, anyerror, []const u8 }{
        .{ mid.bytes, "const off = false;", error.PrivateFunction, "off" },
        .{ mid.bytes, "", error.MissingMember, "off" },
        .{ "const inner = @import(\"leaf.zig\");", leaf.bytes, error.PrivateFunction, "inner" },
        .{ "", leaf.bytes, error.UnknownNamespace, "inner" },
    }) |case| {
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        for ([_]*Session{ &s, &fresh }) |session| {
            try testing.expectError(case[2], session.beginFiles(&.{ root, lib, .{ .path = mid.path, .bytes = case[0] }, .{ .path = leaf.path, .bytes = case[1] } }, "main"));
            const d = session.diagnostic.?;
            try testing.expectEqualStrings(lib.path, d.file);
            try testing.expectEqualStrings(case[3], d.reason.lookup.name);
            try testing.expectEqualStrings(case[3], lib.bytes[d.span.start..d.span.end]);
        }
    }
    const restored = try s.compileFiles(&.{ root, lib, mid, leaf }, "main");
    defer gpa.free(restored);
    try testing.expectEqualSlices(u8, image, restored);
    try testing.expectEqual(1, s.committed.?.reused);
}

fn buildTests(s: *Session, sources: []const Session.Source) ![]u8 {
    var path: ?[]const u8 = try s.requestTests("root.zig", &.{});
    while (path) |name| {
        for (sources) |src| {
            if (std.mem.eql(u8, name, src.path)) {
                path = try s.supply(src.bytes);
                break;
            }
        } else return error.MissingFile;
    }
    try s.generate();
    return s.finish();
}

test "unsupported scalar declarations point to the rejected part across moves and replay" {
    const root: Session.Source = .{ .path = "root.zig", .bytes = "export fn main() u8 { return @import(\"lib.zig\").answer; }" };
    const alias = "pub const answer = n;\n";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var path: [64]u8 = undefined;
    s.failure_path = &path;
    inline for (.{ alias, "const pad = 1;\n\n" ++ alias }, .{ 2, 4 }) |prefix, line| {
        const good: Session.Source = .{ .path = "lib.zig", .bytes = prefix ++ "const n: u8 = 42;" };
        try tests.checkFiles(&s, &.{ root, good }, "main", 42);
        const call: Session.Source = .{ .path = "lib.zig", .bytes = prefix ++ "const n: u8 = get(43); fn get(x: u8) u8 { return x; }" };
        try tests.checkFiles(&s, &.{ root, call }, "main", 43);
        const minimum: Session.Source = .{ .path = "lib.zig", .bytes = prefix ++ "const n: u8 = @min(45, 44);" };
        try tests.checkFiles(&s, &.{ root, minimum }, "main", 44);
        const sum: Session.Source = .{ .path = "lib.zig", .bytes = prefix ++ "const n: u8 = get(41) + 1; fn get(x: u8) u8 { return x; }" };
        try tests.checkFiles(&s, &.{ root, sum }, "main", 42);
        try tests.checkFiles(&s, &.{ root, good }, "main", 42);
        inline for (.{
            .{ "const n: ?[3][]const u8 = undefined;", "?[3][]const u8", 10 },
            .{ "const n: u8 = get(41) +% 1; fn get(x: u8) u8 { return x; }", "get(41)", 18 },
            .{ "const n = switch (@min(1, 2)) {\n 0 => 1,\n else => 2,\n};", "switch", 11 },
        }) |case| {
            const source = prefix ++ case[0];
            try testing.expectError(error.UnsupportedExpression, s.compileFiles(&.{ root, .{ .path = "lib.zig", .bytes = source } }, "main"));
            const d = s.diagnostic orelse return error.ExpectedDiagnostic;
            try testing.expect(s.failed_decl == null);
            try testing.expectEqualStrings("lib.zig", d.file);
            try testing.expectEqual(line, d.location.line);
            try testing.expectEqualStrings(case[1], source[d.span.start..d.span.end]);
            try testing.expectEqual(case[2], d.location.column);
            try testing.expectEqual(prefix.len + case[2] - 1, d.span.main);
            try tests.checkFiles(&s, &.{ root, good }, "main", 42);
            try testing.expectEqual(1, s.committed.?.reused);
            try testing.expect(s.diagnostic == null and s.failed_decl == null);
        }
        const same_value: Session.Source = .{ .path = "lib.zig", .bytes = prefix ++ "const n: u8 = get(42); fn get(x: u8) u8 { return x; }" };
        try tests.checkFiles(&s, &.{ root, same_value }, "main", 42);
    }
}

test "direct imports check each alias and diagnose the defining file after rollback" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn main() u8 { const go = lib.on; return if (go) @import("lib.zig").answer else 0; }
    };
    const body = "const off = false; pub const on = !off; pub const answer: u8 = n;\n";
    const ok: Session.Source = .{ .path = "lib.zig", .bytes = body ++ "const n = 21;" };
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compileFiles(&.{ root, ok }, "main");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 21 });
    for ([_]struct { [:0]const u8, anyerror }{
        .{ "const n: u8 = 256;", error.OutOfRange },
        .{ "const n = true;", error.TypeMismatch },
        .{ "const n = answer;", error.ExpressionTooDeep },
        .{ "var n: u8 = 21;", error.RuntimeArgument },
    }) |bad| {
        const bytes = try gpa.printSentinel(body ++ "{s}", .{bad[0]}, 0);
        defer gpa.free(bytes);
        try testing.expectError(bad[1], s.beginFiles(&.{ root, .{ .path = "lib.zig", .bytes = bytes } }, "main"));
        try testing.expectEqualStrings("lib.zig", s.diagnostic.?.file);
        if (bad[1] == error.RuntimeArgument) {
            const d = s.diagnostic.?;
            try testing.expectEqualStrings("n", bytes[d.span.start..d.span.end]);
            try testing.expectEqual(1, d.location.line);
            try testing.expectEqual(64, d.location.column);
        }
    }
    const restored = try s.compileFiles(&.{ root, ok }, "main");
    defer gpa.free(restored);
    try testing.expectEqualSlices(u8, image, restored);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "a contextual constructor with imported fields calls its parent's helper" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Box = struct {
        \\    const Item = struct {
        \\        n: u8, loc: @import("loc.zig").Loc,
        \\        fn init(n: u8) Item { return .{ .n = add(n), .loc = .{ .offset = 0 } }; }
        \\    };
    ;
    const tail =
        \\};
        \\fn read(x: Box.Item) u8 { return x.n; }
        \\export fn start() u8 { return read(.init(35)); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "fn add(x: u8) u8 { return x + 7; }" ++ tail },
        .{ .path = "loc.zig", .bytes = "pub const Loc = struct { offset: usize };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "fn add(x: u8) u8 { return x + 2; }" ++ tail;
    try tests.checkFiles(&s, &files, "start", 37);
}

test "a loop-local context resolves a slice of an imported scalar alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const api = @import("index.zig");
        \\fn use(ctx: anytype) u8 { return @intCast(ctx.names[1]); }
        \\export fn start() u8 {
        \\    const names = [_]u32{ 11, 42 };
        \\    for (0..1) |_| {
        \\        const Context = struct { names: []const api.Index };
        \\        return use(Context{ .names = &names });
        \\    }
        \\    return 0;
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "index.zig", .bytes = "pub const Index = u32;" },
    }, "start", 42);
}

test "a contextual initializer follows a re-export to its factory call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\fn run() error{Bad}!u8 {
        \\    var v: api.Value = try .init(41);
        \\    v.n += 1;
        \\    return v.n;
        \\}
        \\export fn start() u8 { return run() catch 0; }
    ;
    const factory =
        \\pub fn Box(comptime T: type) type { return struct {
        \\    n: T,
        \\    pub fn init(x: T) error{Bad}!@This() {
        \\        if (x == 0) return error.Bad;
        \\        return .{ .n = x };
        \\    }
        \\}; }
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = "pub const Value = @import(\"impl.zig\").Value;" },
        .{ .path = "impl.zig", .bytes = "const f = @import(\"factory.zig\"); pub const Value = f.Box(u8);" },
        .{ .path = "factory.zig", .bytes = factory },
    }, "start", 42);
}

test "a factory slice reflects its tuple of imported enum and record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const t = @import("types.zig");
        \\fn List(comptime T: type) type { return struct {
        \\    items: []T,
        \\    const empty: @This() = .{ .items = &.{} };
        \\    fn width(self: @This()) usize { return @sizeOf(@typeInfo(@TypeOf(self.items)).pointer.child); }
        \\}; }
        \\export fn start() u8 {
        \\    const list: List(struct { t.Index, t.Loc }) = .empty;
        \\    return @intCast(list.width());
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "types.zig", .bytes = "pub const Index = enum(u32) { root, other, _ }; pub const Loc = struct { start: u32, end: u32 };" },
    }, "start", 12);
}

test "a union payload follows edits through its re-exported generic struct" {
    const gen = "pub fn Diag(comptime K: type) type { return struct { kind: K, text: []const u8 }; }\n";
    const kinds = "pub const Kind = enum { bad, worse };\n";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Error = union(enum) { parse: lib.Failure, other: u32 };
        \\const Entry = struct { version: u8, diag: ?Error = null };
        \\fn make(n: u8) Entry {
        \\    if (n == 0) return .{ .version = 1 };
        \\    return .{ .version = n, .diag = .{ .parse = .{ .kind = .worse, .text = "abc" } } };
        \\}
        \\export fn start() u8 {
        \\    if (make(0).diag != null) return 1;
        \\    return switch (make(4).diag.?) {
        \\        .parse => |d| @as(u8, @backingInt(d.kind)) * 10 + @as(u8, @intCast(d.text.len)),
        \\        .other => 2,
        \\    };
        \\}
        },
        .{ .path = "lib.zig", .bytes = "const gen = @import(\"gen.zig\");\npub const Failure = gen.Failure;\n" },
        .{ .path = "gen.zig", .bytes = gen ++ kinds ++ "pub const Failure = Diag(Kind);\n" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 13);
    inline for (.{
        .{ gen ++ "pub const Kind = enum { bad, middle, worse };\npub const Failure = Diag(Kind);\n", 23 },
        .{ "pub fn Diag(comptime K: type) type { return struct { pad: u64 = 0, text: []const u8, kind: K }; }\n" ++ kinds ++ "pub const Failure = Diag(Kind);\n", 13 },
        .{ gen ++ kinds ++ "const Failure = Diag(Kind);\n", error.PrivateFunction },
        .{ gen ++ kinds ++ "pub const Failure = Diag(u8);\n", null },
        .{ gen ++ kinds ++ "pub const Failure = Diag(Kind);\n", 13 },
    }) |edit| {
        files[2].bytes = edit[0];
        if (@TypeOf(edit[1]) == comptime_int) {
            try tests.checkFiles(&s, &files, "start", edit[1]);
        } else if (s.compileFiles(&files, "start")) |image| {
            s.gpa.free(image);
            return error.TestExpectedError;
        } else |err| if (@TypeOf(edit[1]) != @TypeOf(null)) try testing.expectEqual(edit[1], err);
    }
}
