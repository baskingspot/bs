const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const gpa = testing.allocator;

const ir = @import("ir");
const memory = @import("memory");
const objects = @import("objects");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "a replayed sentinel check requires a generic panic method" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "pub const panic = struct { pub fn call(_: []const u8, _: ?usize) noreturn { @trap(); } pub fn sentinelMismatch(";
    const tail = ") noreturn { @trap(); } }; export fn check(p: *const [3]u8) void { _ = p[0..2 :7]; }";
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supplyAndGenerate(head ++ "_: anytype, _: anytype" ++ tail));
    gpa.free(try s.finish());
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(head ++ "_: u8, _: u8" ++ tail));
    try testing.expectEqualStrings("non-generic function cannot cast into a generic function", s.diagnostic.?.notes[0].message);
}

test "checked arithmetic demands the root panic call signature" {
    var s = Session.init(gpa);
    defer s.deinit();
    const bad = "pub const panic = struct { pub fn call(_: []const u8, _: usize) noreturn { @trap(); } };";
    const checked = "export fn foo(a: u8) void { _ = a + 1; }";
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(bad ++ checked));
    try testing.expectEqualStrings("expected type 'fn ([]const u8, ?usize) noreturn', found 'fn ([]const u8, usize) noreturn'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(1, s.diagnostic.?.notes.len);
    try testing.expectEqualStrings("parameter 1 'usize' cannot cast into '?usize'", s.diagnostic.?.notes[0].message);
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(bad ++ "export fn foo(a: u8) void { _ = a +% 1; }"));
    s.cancel();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(bad ++ "export fn foo(a: u8) void { @setRuntimeSafety(false); _ = a + 1; }"));
    s.cancel();
    const valid = "pub const panic = struct { pub fn call(_: []const u8, _: ?usize) noreturn { @compileError(\"call reached\"); } };";
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(valid ++ checked));
    try s.generate();
    gpa.free(try s.finish());
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(bad ++ checked));
    _ = try s.request("root.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(valid ++ "export fn foo() void { @panic(\"stop\"); }"));
    try testing.expectEqualStrings("call reached", s.diagnostic.?.reason.lowering);
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(valid ++ "\nexport fn foo() void { const e = error.Bad; @panic(e); }"));
    try testing.expectEqualStrings("expected type '[]const u8', found 'error{Bad}'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(2, s.diagnostic.?.location.line);
    try testing.expectEqual(52, s.diagnostic.?.location.column);
}

test "explicit panic reaches the legacy handler at its own source location" {
    var s = Session.init(gpa);
    defer s.deinit();
    const handler =
        \\pub fn panic(_: []const u8, _: ?*anyopaque, _: ?usize) noreturn {
        \\    @compileError("handler reached");
        \\}
        \\
    ;
    const trigger = "export fn foo() void { @panic(\"stop\"); }";
    _ = try s.request("root.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(handler ++ trigger));
    try testing.expectEqualStrings("handler reached", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(2, s.diagnostic.?.location.line);
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(handler ++ "fn unused() void { @panic(\"stop\"); } export fn foo() void {}"));
    s.cancel();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply("pub fn panic(_: []const u8, _: ?*anyopaque, _: ?usize) noreturn { @trap(); }" ++ trigger));
}

fn executable(s: *Session, source: [:0]const u8) ![]u8 {
    _ = try s.requestMain("root.zig");
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    return s.finish();
}

test "bounded copy retries short writes and closes once after the last operation" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\extern fn read(fd: i32, limit: usize) usize;
        \\extern fn write(fd: i32, pos: usize, len: usize) usize;
        \\extern fn close(fd: i32) usize;
        \\export fn start() u8 {
        \\    var remaining: usize = 6;
        \\    defer _ = close(7);
        \\    while (remaining != 0) {
        \\        const n = read(7, @min(remaining, 4));
        \\        if (n == 0) break;
        \\        if (n > remaining or n > 4) return 3;
        \\        var pos: usize = 0;
        \\        while (pos < n) {
        \\            const written = write(1, pos, n - pos);
        \\            if (written == 0 or written > n - pos) return 4;
        \\            pos += written;
        \\        }
        \\        remaining -= n;
        \\    }
        \\    return 0;
        \\}
    , "start");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    const scratch = try worker.allocator().alloc(u64, job.input.values.len);
    const replay = try job.input.prepareReplay();
    const close: ir.Call = .{ .arguments = &.{7}, .result = 0 };
    const first = [_]ir.Call{
        .{ .arguments = &.{ 7, 4 }, .result = 4 },
        .{ .arguments = &.{ 1, 0, 4 }, .result = 1 },
        .{ .arguments = &.{ 1, 1, 3 }, .result = 3 },
    };
    try testing.expectEqual(0, try replay.execute(&.{}, &(first ++ [_]ir.Call{
        .{ .arguments = &.{ 7, 2 }, .result = 2 },
        .{ .arguments = &.{ 1, 0, 2 }, .result = 2 },
        close,
    }), scratch, 128));
    try testing.expectEqual(3, try replay.execute(&.{}, &(first ++ [_]ir.Call{
        .{ .arguments = &.{ 7, 2 }, .result = 3 }, close,
    }), scratch, 128));
    try testing.expectEqual(4, try replay.execute(&.{}, &.{ first[0], first[1], .{ .arguments = &.{ 1, 1, 3 }, .result = 0 }, close }, scratch, 128));
}

test "mutable slice cursor follows the taken edge" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try executable(&s,
        \\fn tail(buf: []const u8, skip: bool) u8 {
        \\    var start = buf;
        \\    if (skip) start = buf[1..];
        \\    return start[0];
        \\}
        \\pub fn main() u8 { return tail("ab", true); }
    );
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 'b' });
}

fn supplyMain(s: *Session, source: [:0]const u8, alias: [:0]const u8) !void {
    _ = try s.requestMain("tool.zig");
    try testing.expectEqualStrings("std:std.zig", (try s.supply(source)).?);
    try testing.expectEqualStrings("std:platform.zig", (try s.supply("pub const process = @import(\"platform.zig\");")).?);
    try testing.expectEqual(null, try s.supply(alias));
}

test "Init startup owns the interfaces through main and unwinds on success and error" {
    // Model the std owners, not the wrapper. Each destructor writes one byte
    // so even a missing final cleanup changes the observed result.
    const modules = std.StaticStringMap([:0]const u8).initComptime(.{
        .{
            "std:std.zig",
            \\pub const heap = @import("heap.zig");
            \\pub const Io = @import("Io.zig");
            \\pub const log = @import("log.zig");
            \\pub const process = @import("process.zig");
        },
        .{
            "std:log.zig",
            \\pub fn err(comptime _: []const u8, args: anytype) void {
            \\    @import("root").event(@errorName(args[0]));
            \\}
        },
        .{
            "std:heap.zig",
            \\const event = @import("root").event;
            \\pub const page_allocator: usize = 17;
            \\pub const Options = struct { a: u8 = 0 };
            \\pub const SafeAllocator = struct {
            \\    state: usize,
            \\    pub fn init(page: usize, _: Options) SafeAllocator { return .{ .state = page + 1 }; }
            \\    pub fn allocator(self: *SafeAllocator) usize { return self.state; }
            \\    pub fn deinit(_: *SafeAllocator) usize { event("G"); return 1; }
            \\};
            \\pub const ArenaAllocator = struct {
            \\    state: usize,
            \\    pub fn init(page: usize) ArenaAllocator { return .{ .state = page + 3 }; }
            \\    pub fn allocator(self: *ArenaAllocator) usize { return self.state; }
            \\    pub fn deinit(_: *ArenaAllocator) void { event("A"); }
            \\};
        },
        .{
            "std:Io.zig",
            \\const std = @import("std");
            \\const Io = @This();
            \\ptr: *Threaded,
            \\pub const Threaded = struct {
            \\    count: usize,
            \\    pub fn init(g: usize, opts: Options) Threaded { return .{ .count = g + opts.argv0.n + opts.environ.block.slice.len }; }
            \\    pub fn io(t: *Threaded) Io { return .{ .ptr = t }; }
            \\    pub fn deinit(_: *Threaded) void { @import("root").event("I"); }
            \\};
            \\pub const Options = struct { argv0: Argv0, environ: std.process.Environ };
            \\pub const Argv0 = struct { n: usize, pub fn init(args: std.process.Args) Argv0 { return .{ .n = args.vector.len }; } };
        },
        .{
            "std:process.zig",
            \\const std = @import("std");
            \\pub const Args = @import("Args.zig");
            \\pub const Environ = @import("Environ.zig");
            \\pub const Init = struct {
            \\    pub const Minimal = struct { environ: Environ, args: Args };
            \\    minimal: Minimal, arena: *std.heap.ArenaAllocator, gpa: usize,
            \\    io: std.Io, environ_map: *Environ.Map, preopens: Preopens,
            \\};
            \\pub const Preopens = struct {
            \\    a: usize,
            \\    pub fn init(a: usize) !Preopens { if (a == 0) return error.Bad; return .{ .a = a }; }
            \\};
            \\pub fn fatal(comptime _: []const u8, _: anytype) noreturn { unreachable; }
        },
        .{ "std:Args.zig", "vector: []const [*:0]const u8," },
        .{
            "std:Environ.zig",
            \\const Environ = @This();
            \\block: Block,
            \\pub const Block = struct { slice: [:null]const ?[*:0]const u8 };
            \\pub const Map = struct { n: usize, pub fn deinit(_: *Map) void { @import("root").event("E"); } };
            \\pub fn createMap(env: Environ, g: usize) !Map { if (g != 18) return error.Bad; return .{ .n = env.block.slice.len }; }
        },
    });
    const app =
        \\pub fn event(msg: []const u8) void {
        \\    _ = asm volatile ("syscall"
        \\        : [ret] "={rax}" (-> u64),
        \\        : [nr] "{rax}" (@as(usize, 1)), [fd] "{rdi}" (@as(usize, 1)),
        \\          [buf] "{rsi}" (@intFromPtr(msg.ptr)), [len] "{rdx}" (msg.len),
        \\        : .{ .rcx = true, .r11 = true, .memory = true });
        \\}
        \\pub fn main(init: Context)
    ;
    const root = "const Context = @import(\"std\").process.Init;" ++ app;
    const body =
        \\ {
        \\    if (init.gpa != 18 or init.arena.state != 20 or init.preopens.a != 20) unreachable;
        \\    if (init.environ_map.n != init.minimal.environ.block.slice.len) unreachable;
        \\    if (init.io.ptr.count != 19 + init.environ_map.n) unreachable;
        \\    if (init.minimal.args.vector[0][0] != '.') unreachable;
        \\    event("M");
    ;
    // A new process can skip failed attempts, but a changed heap must make
    // its own next request before any of the old wrapper's later imports.
    {
        var pool = std.heap.ArenaAllocator.init(gpa);
        defer pool.deinit();
        var saved: []const u8 = &.{};
        for (0..3) |pass| {
            var disk = Session.init(gpa);
            defer disk.deinit();
            _ = try disk.requestMain("app.zig");
            disk.restoreDeclarations(saved);
            const before = disk.state.discovering.snapshot.seed.startup.len;
            if (pass != 0) try testing.expect(before > 0);
            var next = try disk.supplyAndGenerate(if (pass == 0) root ++ "!void" ++ body ++ "}" else root ++ "!void" ++ body ++ "return error.Bad; }");
            while (next) |path| {
                if (std.mem.eql(u8, path, "std:heap.zig") and pass != 0) {
                    const left = disk.state.discovering.snapshot.seed.startup.len;
                    try testing.expect(left > 0 and left < before);
                    if (pass == 2) {
                        const missing = try disk.supplyAndGenerate("pub const SafeAllocator = @import(\"other.zig\");");
                        try testing.expectEqualStrings("std:other.zig", missing.?);
                        try disk.failRead(missing.?, error.FileNotFound);
                        try testing.expectEqualStrings("std:heap.zig", disk.diagnostic.?.notes[0].file.?);
                        break;
                    }
                }
                next = try disk.supplyAndGenerate(modules.get(path) orelse return error.UnexpectedInput);
            } else {
                try testing.expect(pass != 2);
                const image = try disk.finish();
                defer gpa.free(image);
                if (tests.native) try tests.executeOutput(image, .{ .exited = @intCast(pass) }, if (pass == 1) "MBadEIAG" else "MEIAG");
                saved = try disk.saveDeclarations(pool.allocator(), 65536);
            }
        }
    }
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8 }{
        .{ root ++ "!void" ++ body ++ "}", 0 },
        .{ root ++ "!void" ++ body ++ "}", 0 },
        .{ root ++ "!void" ++ body ++ "return error.Bad; }", 1 },
        .{
            root ++ "!void" ++ body ++
                \\    while (next(init.minimal.args.vector.len) catch |err| {
                \\        return err;
                \\    }) |_| unreachable;
                \\}
                \\const Item = struct { id: u8 };
                \\fn next(n: usize) error{Bad,Missing}!?Item {
                \\    if (n == 0) return error.Missing;
                \\    return error.Bad;
                \\}
            ,
            1,
        },
        .{ root ++ "u8" ++ body ++ "return 251; }", 251 },
        .{ root ++ "!u8" ++ body ++ "return 62; }", 62 },
        .{ root ++ "!u8" ++ body ++ "return error.Bad; }", 1 },
        .{ root ++ "!noreturn" ++ body ++ "return error.Bad; }", 1 },
        .{ root ++ "void" ++ body ++ "}", 0 },
    }, 0..) |edit, i| {
        _ = try s.requestMain("app.zig");
        var need = try s.supply(edit[0]);
        while (need) |path| need = try s.supply(modules.get(path) orelse return error.UnexpectedInput);
        if (i == 1) try testing.expect(s.state == .relink);
        try s.generate();
        const image = try s.finish();
        defer s.gpa.free(image);
        if (tests.native) try tests.executeOutput(image, .{ .exited = edit[1] }, if (edit[1] == 1) "MBadEIAG" else "MEIAG");
    }

    // The declaration text stays identical while its alias changes ABI.
    const read = app ++ "u8 { return @intCast(init.args.vector.len); }";
    _ = try s.requestMain("app.zig");
    var need = try s.supply("const Context = @import(\"std\").process.Init.Minimal;" ++ read);
    while (need) |path| need = try s.supply(modules.get(path) orelse return error.UnexpectedInput);
    try s.generate();
    const minimal = try s.finish();
    defer s.gpa.free(minimal);
    _ = try s.requestMain("app.zig");
    need = try s.supply("const Context = @import(\"std\").process.Init;" ++ read);
    while (need) |path| {
        need = s.supply(modules.get(path) orelse return error.UnexpectedInput) catch |err| {
            try testing.expectEqual(error.MissingMember, err);
            return;
        };
    }
    return error.ReusedMinimal;
}

test "startup follows the reachable std auxv cell across replay and redirects" {
    var s = Session.init(gpa);
    defer s.deinit();
    const cell = "pub var elf_aux_maybe: ?[*]usize = null;";
    const root =
        \\export fn start() u8 {
        \\    if (@import("os/linux.zig").elf_aux_maybe != null) return 2;
        \\    return @intFromBool(@import("std").linux.elf_aux_maybe != null);
        \\}
    ;
    for ([_]bool{ true, true, false, true }, 0..) |canonical, i| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "os/linux.zig", .bytes = cell },
            .{ .path = "std:std.zig", .bytes = if (canonical) "pub const linux = @import(\"os/linux.zig\");" else "pub const linux = @import(\"other/linux.zig\");" },
            .{ .path = "std:os/linux.zig", .bytes = if (i == 1) "\n" ++ cell else cell },
            .{ .path = "std:other/linux.zig", .bytes = cell },
        };
        const image = try s.compileFiles(&files, "start");
        defer gpa.free(image);
        if (i == 1) try testing.expectEqual(1, s.committed.?.reused);
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        const expected = try fresh.compileFiles(&files, "start");
        defer gpa.free(expected);
        try testing.expectEqualSlices(u8, expected, image);
        if (tests.native) try tests.execute(image, .{ .exited = @intFromBool(canonical) });
    }
}

test "Minimal in the last four words" {
    var s = Session.init(gpa);
    defer s.deinit();
    const platform = "pub const Init = struct { pub const Minimal = struct {}; };";
    inline for (.{ false, true }) |generic| {
        inline for (.{ false, true, false }) |overflow| {
            const source = "const Context = @import(\"std\").process.Init.Minimal; fn read(" ++
                (if (generic) "comptime _: usize, " else "") ++ (if (overflow) "_: u8, " else "") ++
                tests.repeat("_: Context, ", 15) ++ "ctx: Context) u8 { return if (ctx.args.vector.len == 0) 3 else 42; } pub fn main(ctx: Context) u8 { return read(" ++
                (if (generic) "9, " else "") ++ (if (overflow) "1, " else "") ++ tests.repeat("ctx, ", 15) ++ "ctx); }";
            if (overflow) {
                try testing.expectError(error.UnsupportedSignature, supplyMain(&s, source, platform));
            } else {
                try supplyMain(&s, source, platform);
                try s.generate();
                const image = try s.finish();
                defer gpa.free(image);
                if (tests.native) try tests.execute(image, .{ .exited = 42 });
            }
        }
    }
}

test "main follows the Minimal declaration through aliases and rechecks it before reuse" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Context = @import("std").process.Selected;
        \\pub fn main(ctx: Context) u8 { return @intCast(ctx.args.vector.len); }
    ;
    const types =
        \\pub const Init = struct { pub const Minimal = struct {}; };
        \\pub const Other = struct { pub const Minimal = struct {}; };
        \\pub const Selected =
    ;
    try supplyMain(&s, source, types ++ " Init.Minimal;");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var scratch: [32]u64 = undefined;
    for ([_]u64{ 0, 1, 19, 255 }) |argc| {
        try testing.expectEqual(argc, try job.input.execute(&.{ 0x1000, argc, 0, 0 }, &.{}, &scratch, 8));
    }
    try testing.expectError(error.OutOfRange, job.input.execute(&.{ 0x1000, 256, 0, 0 }, &.{}, &scratch, 8));
    try testing.expect(try s.accept(try job.run()));
    const image = try s.finish();
    defer gpa.free(image);
    try testing.expectError(error.UnsupportedEntry, supplyMain(&s, source, types ++ " Other.Minimal;"));
    try testing.expectError(error.UnsupportedEntry, executable(&s,
        \\const Init = struct { pub const Minimal = struct {}; };
        \\pub fn main(_: Init.Minimal) void {}
    ));
}

test "for over the argument tail visits empty and repeated strings in order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try supplyMain(&s,
        \\pub fn main(ctx: @import("std").process.Init.Minimal) u8 {
        \\    return hash(ctx.args.vector[1..]);
        \\}
        \\fn hash(args: []const [*:0]const u8) u8 {
        \\    var h: u8 = 0;
        \\    for (args) |arg| {
        \\        h = h *% 3 +% arg[0];
        \\    }
        \\    return h;
        \\}
    , "pub const Init = struct { pub const Minimal = struct {}; };");
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const argv = try mem.alloc(32, 8);
    const a = try mem.input("a\x00", 1);
    try mem.store(argv + 8, 8, a);
    try mem.store(argv + 16, 8, try mem.input("\x00", 1));
    try mem.store(argv + 24, 8, a);
    const graph = try tests.prepareGraph(&s, "tool.zig:main", &mem);
    var stack: [2]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    try testing.expectError(error.OutOfBounds, graph.execute(&.{ argv, 0, 0, 0 }, &stack, &scratch, .{ .blocks = 32 }, &mem));
    try testing.expectEqual(0, try graph.execute(&.{ argv, 1, 0, 0 }, &stack, &scratch, .{ .blocks = 32 }, &mem));
    try testing.expectEqual(35, try graph.execute(&.{ argv, 3, 0, 0 }, &stack, &scratch, .{ .blocks = 32 }, &mem));
    try testing.expectEqual(202, try graph.execute(&.{ argv, 4, 0, 0 }, &stack, &scratch, .{ .blocks = 32 }, &mem));
}

test "startup table methods follow the declared field type and read both words" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestMain("tool.zig");
    try testing.expectEqualStrings("std:std.zig", (try s.supply(
        \\pub fn main(ctx: @import("std").process.Init.Minimal) u8 {
        \\    return ctx.args.second();
        \\}
    )).?);
    try testing.expectEqualStrings("std:platform.zig", (try s.supply("pub const process = @import(\"platform.zig\");")).?);
    try testing.expectEqualStrings("std:table.zig", (try s.supply(
        \\const Table = @import("table.zig");
        \\pub const Init = struct { pub const Minimal = struct { args: Table }; };
    )).?);
    try testing.expectEqual(null, try s.supply(
        \\const Table = @This();
        \\items: []const [*:0]const u8,
        \\pub fn second(t: Table) u8 {
        \\    if (t.items.len < 2) return 42;
        \\    return t.items[1][0];
        \\}
    ));
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const argv = try mem.alloc(16, 8);
    try mem.store(argv + 8, 8, try mem.input("K\x00", 1));
    const graph = try tests.prepareGraph(&s, "tool.zig:main", &mem);
    var stack: [2]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    try testing.expectEqual(42, try graph.execute(&.{ argv, 1, 0, 0 }, &stack, &scratch, .{ .blocks = 16 }, &mem));
    try testing.expectEqual('K', try graph.execute(&.{ argv, 2, 0, 0 }, &stack, &scratch, .{ .blocks = 16 }, &mem));
}

test "contextual constructor and options take both startup tables by value" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestMain("tool.zig");
    try testing.expectEqualStrings("std:std.zig", (try s.supply(
        \\const process = @import("std").process;
        \\pub fn main(ctx: process.Init.Minimal) u8 {
        \\    if (ctx.environ.count() != 1) return 2;
        \\    return process.read(.{ .item = .make(ctx.args), .env = ctx.environ });
        \\}
    )).?);
    try testing.expectEqualStrings("std:platform.zig", (try s.supply("pub const process = @import(\"platform.zig\");")).?);
    try testing.expectEqualStrings("std:env.zig", (try s.supply(
        \\const Table = @import("table.zig");
        \\const Env = @import("env.zig");
        \\pub const Init = struct { pub const Minimal = struct { args: Table, environ: Env }; };
        \\const Item = switch (@import("builtin").os.tag) {
        \\    .windows => void,
        \\    else => struct {
        \\        n: u8,
        \\        pub fn make(t: Table) Item { return .{ .n = @intCast(t.items.len) }; }
        \\    },
        \\};
        \\pub const Options = struct { env: Env, item: Item };
        \\pub fn read(opts: Options) u8 {
        \\    const entries = opts.env.block.slice;
        \\    if (entries.len != 1) return 1;
        \\    return entries[0].?[2] + opts.item.n;
        \\}
    )).?);
    try testing.expectEqualStrings("std:table.zig", (try s.supply(
        \\const Env = @This();
        \\block: Block,
        \\const Block = struct { slice: [:null]const ?[*:0]const u8 };
        \\pub fn count(self: Env) usize { return self.block.slice.len; }
    )).?);
    try testing.expectEqual(null, try s.supply(
        \\items: []const [*:0]const u8,
    ));
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const env = try mem.alloc(16, 8);
    try mem.store(env, 8, try mem.input("A=%\x00", 1));
    try mem.store(env + 8, 8, 0);
    const graph = try tests.prepareGraph(&s, "tool.zig:main", &mem);
    var stack: [3]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    try testing.expectEqual(42, try graph.execute(&.{ 0, 5, env, 1 }, &stack, &scratch, .{ .blocks = 32 }, &mem));
}

test "named pointer receivers advance a target-selected string table without mutating copies" {
    var s = Session.init(gpa);
    defer s.deinit();
    try supplyMain(&s,
        \\const os = @import("builtin").os.tag;
        \\const Table = switch (os) {
        \\    .windows => []const u16,
        \\    .freestanding, .other => void,
        \\    else => []const [*:0]const u8,
        \\};
        \\const Cursor = struct {
        \\    rest: Table,
        \\    fn advance(self: *Cursor) bool {
        \\        if (self.rest.len == 0) return false;
        \\        self.rest = self.rest[1..];
        \\        return true;
        \\    }
        \\};
        \\pub fn main(ctx: @import("std").process.Init.Minimal) u8 {
        \\    const original = Cursor{ .rest = ctx.args.vector };
        \\    var it = original;
        \\    if (!it.advance()) return 1;
        \\    if (!it.advance()) return 2;
        \\    if (it.rest.len == 0) return 3;
        \\    return original.rest[1][0] + it.rest[0][0];
        \\}
    , "pub const Init = struct { pub const Minimal = struct {}; };");
    var cells: [256]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const argv = try mem.alloc(24, 8);
    try mem.store(argv + 8, 8, try mem.input("\x00", 1));
    try mem.store(argv + 16, 8, try mem.input("Z\x00", 1));
    const graph = try tests.prepareGraph(&s, "tool.zig:main", &mem);
    var stack: [2]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    for ([_]u8{ 1, 2, 3, 'Z' }, 0..) |expected, argc| {
        try testing.expectEqual(expected, try graph.execute(&.{ argv, argc, 0, 0 }, &stack, &scratch, .{ .blocks = 32 }, &mem));
    }
}

test "generic calls keep Minimal, borrowed record fields and enum results distinct after failed edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const platform = "pub const Init = struct { pub const Minimal = struct {}; };";
    const prefix =
        \\const Context = @import("std").process.Init.Minimal;
        \\const Code = enum(u8) { ok = 17, missing = 3 };
        \\const Other = enum(u8) { ok = 17, missing = 3 };
        \\const Window = struct { dst:
    ;
    const body =
        \\};
        \\fn fill(comptime index: usize, ctx: Context, w: Window) Code {
        \\    if (ctx.args.vector.len <= index) return .missing;
        \\    w.dst[0] = ctx.args.vector[index][0];
        \\    return
    ;
    const end =
        \\.ok;
        \\}
        \\pub fn main(ctx: Context) u8 {
        \\    var a = [_]u8{ 5, 7 };
        \\    const code = fill(1, ctx, .{ .dst = a[1..] });
        \\    if (code == .missing) return 3;
        \\    return a[1] + @backingInt(code);
        \\}
    ;
    const valid = prefix ++ " []u8" ++ body ++ " Code" ++ end;
    try supplyMain(&s, valid, platform);
    try s.generate();
    const before = try s.finish();
    defer gpa.free(before);
    try testing.expectError(error.TypeMismatch, supplyMain(&s, prefix ++ " []u8" ++ body ++ " Other" ++ end, platform));
    try testing.expectError(error.UnsupportedBody, supplyMain(&s, prefix ++ " []const u8" ++ body ++ " Code" ++ end, platform));
    try supplyMain(&s, valid, platform);
    try s.generate();
    const after = try s.finish();
    defer gpa.free(after);
    try testing.expectEqualSlices(u8, before, after);
}

test "private calls forward both Minimal vectors and rebind an imported alias" {
    const root =
        \\const helper = @import("helper.zig");
        \\pub fn main(ctx: @import("std").process.Init.Minimal) u8 {
        \\    return helper.read(1, ctx, 2);
        \\}
    ;
    const helper =
        \\const Context = @import("types.zig").Context;
        \\pub fn read(i: usize, ctx: Context, offset: usize) u8 {
        \\    if (ctx.args.vector.len <= i) return 7;
        \\    return argByte(ctx.args.vector.ptr, i) + envByte(ctx, offset);
        \\}
        \\fn argByte(argv: [*]const [*:0]const u8, i: usize) u8 {
        \\    return argv[i][1];
        \\}
        \\inline fn envByte(ctx: Context, offset: usize) u8 {
        \\    const env = ctx.environ.block.slice;
        \\    if (env[env.len] != null) unreachable;
        \\    if (env.len == 0) return 0;
        \\    return env[0].?[offset];
        \\}
    ;
    const types = "pub const Context = @import(\"std\").process.";
    var s = Session.init(gpa);
    defer s.deinit();
    for (0..3) |revision| {
        _ = try s.requestMain("tool.zig");
        try testing.expectEqualStrings("helper.zig", (try s.supply(root)).?);
        try testing.expectEqualStrings("types.zig", (try s.supply(helper)).?);
        const alias = switch (revision) {
            0 => types ++ "Init.Minimal;",
            1 => types ++ "Other.Minimal;",
            else => types ++ "Init.Minimal;\n",
        };
        try testing.expectEqualStrings("std:std.zig", (try s.supply(alias)).?);
        try testing.expectEqualStrings("std:platform.zig", (try s.supply("pub const process = @import(\"platform.zig\");")).?);
        const platform =
            \\pub const Init = struct { pub const Minimal = struct {}; };
            \\pub const Other = struct { pub const Minimal = struct {}; };
        ;
        if (revision == 1) {
            try testing.expectError(error.TypeMismatch, s.supply(platform));
            continue;
        }
        try testing.expectEqual(null, try s.supply(platform));
        if (revision == 0) {
            var cells: [64]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const argv = try mem.alloc(16, 8);
            try mem.store(argv + 8, 8, try mem.input("xa\x00", 1));
            const env = try mem.alloc(16, 8);
            try mem.store(env, 8, try mem.input("K=Z\x00", 1));
            try mem.store(env + 8, 8, 0);
            const graph = try tests.prepareGraph(&s, "tool.zig:main", &mem);
            var stack: [3]ir.Frame = undefined;
            var scratch: [128]u64 = undefined;
            try testing.expectEqual('a' + 'Z', try graph.execute(&.{ argv, 2, env, 1 }, &stack, &scratch, .{ .blocks = 32 }, &mem));
            try testing.expectEqual('a', try graph.execute(&.{ argv, 2, env + 8, 0 }, &stack, &scratch, .{ .blocks = 32 }, &mem));
            try testing.expectEqual(7, try graph.execute(&.{ argv, 1, env, 1 }, &stack, &scratch, .{ .blocks = 32 }, &mem));
        }
        try s.generate();
        const image = try s.finish();
        defer gpa.free(image);
        if (revision == 2) try testing.expectEqual(2, s.committed.?.reused);
    }
}

test "argv checks the pointer index before reading a sentinel-terminated argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try supplyMain(&s,
        \\inline fn second(path: [*:0]const u8) u8 { return path[1]; }
        \\pub fn main(input: @import("std").process.Init.Minimal) u8 {
        \\    const argv = input.args.vector;
        \\    return second(argv[1]);
        \\}
    , "pub const Init = struct { pub const Minimal = struct {}; };");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var scratch: [64]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const argv = try mem.alloc(16, 8);
    try mem.store(argv + 8, 8, try mem.input("az\x00", 1));
    try testing.expectEqual('z', try job.input.executeMemory(&.{ argv, 2, 0, 0 }, &.{}, &scratch, 16, &mem, &.{}));
    try testing.expectError(error.OutOfBounds, job.input.executeMemory(&.{ argv, 1, 0, 0 }, &.{}, &scratch, 16, &mem, &.{}));
}

test "Minimal borrows a null-terminated environment independently of argv" {
    var s = Session.init(gpa);
    defer s.deinit();
    try supplyMain(&s,
        \\const Context = @import("std").process.Init.Minimal;
        \\pub fn main(ctx: Context) u8 {
        \\    const env = ctx.environ.block.slice;
        \\    if (env[env.len] != null) return 1;
        \\    if (env.len == 0) return 2;
        \\    return env[ctx.args.vector.len].?[2];
        \\}
    , "pub const Init = struct { pub const Minimal = struct {}; };");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const env = try mem.alloc(24, 8);
    try mem.store(env, 8, try mem.input("A=a\x00", 1));
    try mem.store(env + 8, 8, try mem.input("B=z\x00", 1));
    try mem.store(env + 16, 8, 0);
    try testing.expectEqual('z', try job.input.executeMemory(&.{ 0, 1, env, 2 }, &.{}, &scratch, 32, &mem, &.{}));
    try testing.expectEqual(2, try job.input.executeMemory(&.{ 0, 1, env + 16, 0 }, &.{}, &scratch, 32, &mem, &.{}));
    try testing.expectError(error.ReachedUnreachable, job.input.executeMemory(&.{ 0, 2, env, 2 }, &.{}, &scratch, 32, &mem, &.{}));
    try testing.expectError(error.OutOfBounds, job.input.executeMemory(&.{ 0, 3, env, 2 }, &.{}, &scratch, 32, &mem, &.{}));
}

test "for captures optional environment entries but excludes the null sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    try supplyMain(&s,
        \\pub fn main(ctx: @import("std").process.Init.Minimal) u8 {
        \\    const env = ctx.environ.block.slice;
        \\    var h: u8 = 0;
        \\    for (env) |opt| {
        \\        const entry = opt orelse return 99;
        \\        h = h *% 3 +% entry[2];
        \\    }
        \\    return h;
        \\}
    , "pub const Init = struct { pub const Minimal = struct {}; };");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const env = try mem.alloc(24, 8);
    try mem.store(env, 8, try mem.input("A=1\x00", 1));
    try mem.store(env + 8, 8, try mem.input("B=2\x00", 1));
    try mem.store(env + 16, 8, 0);
    try testing.expectEqual('1' * 3 + '2', try job.input.executeMemory(&.{ 0, 0, env, 2 }, &.{}, &scratch, 32, &mem, &.{}));
    try testing.expectEqual(0, try job.input.executeMemory(&.{ 0, 0, env + 16, 0 }, &.{}, &scratch, 32, &mem, &.{}));
    try mem.store(env + 8, 8, 0);
    try testing.expectEqual(99, try job.input.executeMemory(&.{ 0, 0, env, 2 }, &.{}, &scratch, 32, &mem, &.{}));
}

test "main edits change startup without changing the status of other entries" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const other = "export fn other() u8 { return 2; }";
    const edits = [_]struct { [:0]const u8, u8 }{
        .{ other ++ "pub fn main() void {}", 0 },
        .{ other ++ "pub fn main() u8 { return 253; }", 253 },
        .{ other ++ "pub fn main() !void {}", 0 },
        .{ other ++ "pub fn main() !void { return error.Oops; }", 1 },
        .{ other ++ "pub fn main() !void { try fail(); } fn fail() !void { return error.SkipZigTest; }", 1 },
        .{ other ++ "pub fn main() !u8 { return 255; }", 255 },
        .{ other ++ "pub fn main() !u8 { return try get(); } fn get() !u8 { return error.SkipZigTest; }", 1 },
        .{ other ++ "pub fn main() anyerror!void {}", 0 },
        .{ other ++ "pub fn main() anyerror!u8 { return 37; }", 37 },
        .{ other ++ "pub fn main() anyerror!u8 { return error.Bad; }", 1 },
        .{ other ++ "export fn main() u32 { return 258; }", 2 },
        .{ other ++ "pub fn main() u8 { return other(); }", 2 },
    };
    for (edits, 0..) |edit, i| {
        const image = try executable(&s, edit[0]);
        defer s.gpa.free(image);
        if (i != 0) try testing.expectEqual(1, s.committed.?.reused);
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        const clean = try executable(&fresh, edit[0]);
        defer fresh.gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
        if (tests.native) try tests.execute(image, .{ .exited = edit[1] });
    }
    const source = edits[4][0];
    const explicit = try s.compile(source, "other");
    defer s.gpa.free(explicit);
    if (tests.native) try tests.execute(explicit, .{ .exited = 2 });
    const implicit = try executable(&s, source);
    defer s.gpa.free(implicit);
    try testing.expectError(error.MissingEntry, s.compile(source, "main"));
    try testing.expectError(error.MissingEntry, s.compile(source, "root.zig:main"));
    const again = try executable(&s, source);
    defer s.gpa.free(again);
    try testing.expectEqual(0, s.committed.?.files.parsed);
    try testing.expectEqual(3, s.committed.?.reused);
    try testing.expectEqualSlices(u8, implicit, again);
    if (tests.native) try tests.execute(again, .{ .exited = 1 });
}

test "startup follows a re-exported main in its declaring file" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root = "const impl = @import(\"impl.zig\"); pub const main = impl.run;";
    _ = try s.requestMain("root.zig");
    try testing.expectEqualStrings("impl.zig", (try s.supply(root)).?);
    try testing.expectEqual(null, try s.supply("pub fn run() u8 { return 13; }"));
    try s.generate();
    const plain = try s.finish();
    defer gpa.free(plain);
    if (tests.native) try tests.execute(plain, .{ .exited = 13 });

    _ = try s.requestMain("root.zig");
    try testing.expectEqualStrings("impl.zig", (try s.supply(root)).?);
    try testing.expectEqualStrings("std:std.zig", (try s.supply(
        \\const Context = @import("std").process.Init.Minimal;
        \\pub fn run(ctx: Context) u8 { return if (ctx.args.vector.len == 0) 3 else 42; }
    )).?);
    try testing.expectEqual(null, try s.supply("pub const process = struct { pub const Init = struct { pub const Minimal = struct {}; }; };"));
    try s.generate();
    const minimal = try s.finish();
    defer gpa.free(minimal);
    if (tests.native) try tests.execute(minimal, .{ .exited = 42 });
}

test "only a public root main with a supported signature is an implicit Zig entry" {
    var s = Session.init(gpa);
    defer s.deinit();
    const good = try executable(&s, "pub fn main() u8 { return 4; }");
    defer gpa.free(good);
    try testing.expectError(error.MissingEntry, executable(&s, "fn main() u8 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() u32 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() !i8 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() !bool { return true; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() anyerror!u16 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() i8 { return 4; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main() bool { return true; }"));
    try testing.expectError(error.UnsupportedEntry, executable(&s, "pub fn main(x: u8) u8 { return x; }"));
    _ = try s.requestMain("root.zig");
    try testing.expectEqualStrings("lib.zig", (try s.supply("const lib = @import(\"lib.zig\");")).?);
    try testing.expectError(error.MissingEntry, s.supply("pub fn main() u8 { return 42; }"));
}

test "implicit startup distinguishes missing and private main across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestMain("widget.zig");
    try testing.expectError(error.MissingEntry, s.supply("// no declarations\n"));
    const missing = s.diagnostic orelse return error.NoDiagnostic;
    try testing.expectEqualStrings("root source file struct 'widget' has no member named 'main'", missing.reason.lowering);
    try testing.expectEqualStrings("struct declared here", missing.notes[0].message);
    try testing.expectEqual(2, missing.notes[0].location.line);
    _ = try s.requestMain("widget.zig");
    try testing.expectError(error.MissingEntry, s.supply("const n = 2;\n  inline fn main() void {}"));
    const private = s.diagnostic orelse return error.NoDiagnostic;
    try testing.expectEqual(error.PrivateFunction, private.reason.lookup.err);
    try testing.expectEqualStrings("declared here", private.notes[0].message);
    try testing.expectEqual(2, private.notes[0].location.line);
    try testing.expectEqual(10, private.notes[0].location.column);
    try testing.expectEqual(3, private.notes.len);
    _ = try s.request("widget.zig", null);
    try testing.expectEqual(null, try s.supply("fn main() void {}"));
    try testing.expect(s.diagnostic == null);
}

test "test returns diagnose the operand against the test signature" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ .{ "42", "comptime_int" }, .{ "true", "bool" }, .{ "@as(u8, 3)", "u8" } }) |case| {
        _ = try s.requestTests("widget.zig", &.{});
        try testing.expectError(error.TypeMismatch, s.supply("test {\n  return " ++ case[0] ++ ";\n}"));
        const d = s.diagnostic.?;
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings("expected type 'anyerror!void', found '" ++ case[1] ++ "'", d.reason.lowering);
        try testing.expectEqual(2, d.location.line);
        try testing.expectEqual(10, d.location.column);
    }
}

test "libc objects provide one main for the CRT and leave _start to it" {
    var s = Session.init(gpa);
    defer s.deinit();
    s.link_libc = true;
    for ([_][:0]const u8{
        "pub fn main() !u8 { return 42; }",
        "pub export fn main(argc: c_int, argv: *usize) c_int { return if (argv.* == 0) 1 else argc; }",
        "test { }",
    }, 0..) |source, i| {
        if (i == 2) {
            _ = try s.requestTests("root.zig", &.{});
        } else {
            _ = try s.requestMain("root.zig");
        }
        try testing.expectEqual(null, try s.supplyAndGenerate(source));
        const obj = try s.finish();
        defer gpa.free(obj);
        const inputs = [_]Session.LinkInput{.{ .name = "root.o", .bytes = obj }};
        var linked = try objects.resolve(gpa, &.{}, &inputs, &.{}, "main");
        defer linked.deinit();
        try testing.expectError(error.MissingSymbol, objects.resolve(gpa, &.{}, &inputs, &.{}, "_start"));
    }
}

test "objects demand public main and relocate startup without exporting the Zig function" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedEntry, s.supply("pub fn main() u16 { return 42; }"));
    _ = try s.request("root.zig", null);
    try testing.expectError(error.OutOfRange, s.supply("pub fn main() u8 { return 300; }"));
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply("fn main() u8 { return 300; }"));
    s.cancel();

    const source = "pub fn main() u8 { return 42; }";
    const exe = try executable(&s, source);
    defer gpa.free(exe);
    for (0..2) |_| {
        _ = try s.request("root.zig", null);
        try testing.expectEqual(null, try s.supply(source));
        try s.generate();
        const obj = try s.finish();
        defer gpa.free(obj);
        try testing.expectEqual(1, s.committed.?.reused);
        const inputs = [_]Session.LinkInput{.{ .name = "root.o", .bytes = obj }};
        var linked = try objects.resolve(gpa, &.{}, &inputs, &.{}, "_start");
        defer linked.deinit();
        try testing.expectError(error.MissingSymbol, objects.resolve(gpa, &.{}, &inputs, &.{}, "main"));
    }
}
